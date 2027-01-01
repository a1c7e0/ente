import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import "package:photos/core/errors.dart";
import 'package:photos/db/ignored_files_db.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/ignored_file.dart';
import 'package:photos/module/metadata/local_file.dart';

class IgnoredFilesService {
  final _logger = Logger("IgnoredFilesService");
  final _db = IgnoredFilesDB.instance;

  IgnoredFilesService._privateConstructor();

  static final IgnoredFilesService instance =
      IgnoredFilesService._privateConstructor();

  Future<Map<String, String>>? _idsToReasonMap;

  Future<Map<String, String>> get idToIgnoreReasonMap async {
    _idsToReasonMap ??= _loadIDsToReasonMap();
    return _idsToReasonMap!;
  }

  Future<void> cacheAndInsert(List<IgnoredFile> ignoredFiles) async {
    final existingIDs = await idToIgnoreReasonMap;
    for (IgnoredFile iFile in ignoredFiles) {
      final id = _idForIgnoredFile(iFile);
      if (id != null) {
        existingIDs[id] = iFile.reason;
      }
    }
    return _db.insertMultiple(ignoredFiles);
  }

  // Only pass rows that already existed with a localID in this device's
  // FilesDB (never raw remote TrashFile IDs, which can collide across Android
  // devices).
  Future<void> ignoreDeletedLocalFiles(
    List<EnteFile> deletedFiles, {
    Future<AssetEntity?> Function(String localID)? assetLoader,
  }) async {
    final ignoredFiles = <IgnoredFile>[];
    final seenIDs = <String>{};

    void addForMeta(String localID, String? title, String? folder) {
      if (Platform.isAndroid &&
          ((title?.isEmpty ?? true) || (folder?.isEmpty ?? true))) {
        return;
      }
      final candidate = IgnoredFile(
        localID,
        title ?? '',
        folder ?? '',
        kIgnoreReasonTrash,
      );
      final id = _idForIgnoredFile(candidate);
      if (id != null && seenIDs.add(id)) {
        ignoredFiles.add(candidate);
      }
    }

    for (final file in deletedFiles) {
      final localID = file.localID;
      if (localID == null || localID.isEmpty) continue;
      addForMeta(localID, file.title, file.deviceFolder);
      if (!Platform.isAndroid) continue;
      try {
        final asset = await (assetLoader ?? AssetEntity.fromId)(localID);
        if (asset != null) {
          addForMeta(
            localID,
            (asset.title?.isNotEmpty ?? false) ? asset.title : file.title,
            deviceFolderNameFromRelativePath(asset.relativePath) ??
                file.deviceFolder,
          );
        }
      } catch (e) {
        _logger.fine(
          "Failed to inspect local asset $localID while recording ignore",
          e,
        );
      }
    }

    if (ignoredFiles.isNotEmpty) {
      await cacheAndInsert(ignoredFiles);
    }
  }

  // The caller supplies a fully loaded map so this remains synchronous.
  bool shouldSkipUpload(Map<String, String> idToReasonMap, EnteFile file) {
    final id = _getIgnoreID(file.localID, file.deviceFolder, file.title);
    if (id != null && id.isNotEmpty) {
      return idToReasonMap.containsKey(id);
    }
    return false;
  }

  String? getUploadSkipReason(
    Map<String, String> idToReasonMap,
    EnteFile file,
  ) {
    final id = _getIgnoreID(file.localID, file.deviceFolder, file.title);
    if (id != null && id.isNotEmpty) {
      return idToReasonMap[id];
    }
    return null;
  }

  Future<bool> shouldSkipUploadAsync(EnteFile file) async {
    final ignoredID = await idToIgnoreReasonMap;
    return shouldSkipUpload(ignoredID, file);
  }

  Future<void> removeIgnoredMappings(List<EnteFile> files) async {
    final List<IgnoredFile> ignoredFiles = [];
    final Set<String> idsToRemoveFromCache = {};
    final Map<String, String> currentlyIgnoredIDs = await idToIgnoreReasonMap;
    for (final file in files) {
      if (!shouldSkipUpload(currentlyIgnoredIDs, file)) {
        continue;
      }
      final id = _getIgnoreID(file.localID, file.deviceFolder, file.title)!;
      idsToRemoveFromCache.add(id);
      ignoredFiles.add(
        IgnoredFile(file.localID, file.title, file.deviceFolder, ""),
      );
    }

    if (ignoredFiles.isNotEmpty) {
      await _db.removeIgnoredEntries(ignoredFiles);
      for (final id in idsToRemoveFromCache) {
        currentlyIgnoredIDs.remove(id);
      }
    }
  }

  Future<void> reset() async {
    await _db.clearTable();
    _idsToReasonMap = null;
  }

  Future<Map<String, String>> _loadIDsToReasonMap() async {
    _logger.info('loading existing IDs');
    final dbResult = await _db.getAll();
    final Map<String, String> result = <String, String>{};
    for (IgnoredFile iFile in dbResult) {
      final id = _idForIgnoredFile(iFile);
      if (id != null) {
        if (Platform.isIOS &&
            iFile.reason == InvalidReason.sourceFileMissing.name) {
          // An unavailable iCloud file may become available later.
          continue;
        }
        result[id] = iFile.reason;
      }
    }
    return result;
  }

  String? _idForIgnoredFile(IgnoredFile ignoredFile) {
    return _getIgnoreID(
      ignoredFile.localID,
      ignoredFile.deviceFolder,
      ignoredFile.title,
    );
  }

  String? getIgnoredIDForFile(EnteFile file) {
    return _getIgnoreID(file.localID, file.deviceFolder, file.title);
  }

  String? _getIgnoreID(String? localID, String? deviceFolder, String? title) {
    if (localID == null || localID.isEmpty) {
      return null;
    }
    if (Platform.isAndroid) {
      if (deviceFolder == null || title == null) {
        return null;
      }
      return '$localID-$deviceFolder-$title';
    } else {
      return localID;
    }
  }
}
