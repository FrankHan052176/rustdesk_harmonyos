import 'dart:io';

import 'package:flutter/material.dart';

import '../common.dart';
import '../common/widgets/dialog.dart';
import '../models/file_model.dart';
import '../models/platform_model.dart';
import 'ohos_path_guard.dart';

enum OhosStorageTarget {
  workspace,
  download,
  other,
}

/// HarmonyOS file-transfer storage switcher, import/export helpers, and
/// controlled-side shared folder picker.
class OhosFiles {
  static bool isPathWithinRoot(String root, String candidate) =>
      isOhosPathWithinRoot(root, candidate);

  static Future<bool> changeLocalStorage(
    FileModel model, {
    required OhosStorageTarget target,
  }) async {
    try {
      final String? path;
      switch (target) {
        case OhosStorageTarget.workspace:
          path = await platformFFI.getOhosWorkspaceDirectory();
          break;
        case OhosStorageTarget.download:
          path = await platformFFI.getOhosDownloadDirectory();
          break;
        case OhosStorageTarget.other:
          path = (await platformFFI.pickOhosFolder())?['path'] as String?;
          break;
      }
      if (path == null || path.isEmpty) return false;
      final previousHome = model.localController.homePath;
      model.localController.homePath = path;
      try {
        if (await model.localController.openDirectory(path, isBack: true)) {
          model.localController.history.clear();
          return true;
        }
        model.localController.homePath = previousHome;
        return false;
      } catch (_) {
        model.localController.homePath = previousHome;
        rethrow;
      }
    } catch (error) {
      showToast(error.toString());
      return false;
    }
  }

  static Future<void> importFiles(
    FileModel model,
    FileController importController,
  ) async {
    var imported = 0;
    var failed = false;
    final importDirectory = importController.directory.value.path;
    final importIsWindows = importController.options.value.isWindows;
    if (importDirectory.isEmpty) return;
    try {
      final selectedFiles = await platformFFI.pickOhosImportFiles();
      if (selectedFiles.isEmpty) return;
      for (final selected in selectedFiles) {
        final uri = selected['uri'] as String?;
        final selectedName = selected['name'] as String?;
        final name = selectedName?.replaceAll('\\', '/').split('/').last;
        if (uri == null ||
            name == null ||
            !PathUtil.validName(name, importIsWindows)) {
          failed = true;
          continue;
        }
        final destination =
            PathUtil.join(importDirectory, name, importIsWindows);
        var overwrite = false;
        if (await File(destination).exists()) {
          final overwriteResult = await model.showFileConfirmDialog(
              translate('Overwrite'), destination, false, false);
          if (overwriteResult == false) break;
          if (overwriteResult != true) continue;
          overwrite = true;
        }
        try {
          final success = await platformFFI.importOhosFile(
            uri: uri,
            path: destination,
            overwrite: overwrite,
          );
          if (success) {
            imported++;
          } else {
            failed = true;
          }
        } catch (e) {
          failed = true;
          debugPrint('Failed to import $name on OHOS: $e');
        }
      }
    } catch (e) {
      failed = true;
      debugPrint('Failed to select files for import on OHOS: $e');
    }
    await importController.refresh();
    if (failed) {
      showToast(translate('Failed'));
    } else if (imported > 0) {
      showToast(translate('Successful'));
    }
  }

  static Future<void> importFolder(
    FileModel model,
    FileController importController,
  ) async {
    final importDirectory = importController.directory.value.path;
    final importIsWindows = importController.options.value.isWindows;
    if (importDirectory.isEmpty) return;
    try {
      final picked = await platformFFI.pickOhosImportDirectory();
      if (picked == null || picked.isEmpty) return;
      final uri = picked['uri'] as String?;
      final name =
          (picked['name'] as String?)?.replaceAll('\\', '/').split('/').last;
      if (uri == null ||
          name == null ||
          name == '.' ||
          name == '..' ||
          !PathUtil.validName(name, importIsWindows)) {
        showToast(translate('Failed'));
        return;
      }
      final destination = PathUtil.join(importDirectory, name, importIsWindows);
      final destinationType = await FileSystemEntity.type(destination);
      var overwrite = false;
      if (destinationType == FileSystemEntityType.directory) {
        final overwriteResult = await model.showFileConfirmDialog(
            translate('Overwrite'), destination, false, false);
        if (overwriteResult != true) return;
        overwrite = true;
      } else if (destinationType != FileSystemEntityType.notFound) {
        showToast(translate('Failed'));
        return;
      }
      final success = await platformFFI.importOhosDirectory(
        uri: uri,
        path: destination,
        overwrite: overwrite,
      );
      showToast(translate(success ? 'Successful' : 'Failed'));
    } catch (e) {
      debugPrint('Failed to import folder on OHOS: $e');
      showToast(translate('Failed'));
    }
    await importController.refresh();
  }

  static Future<void> exportFile(Entry entry) async {
    try {
      final exported = await platformFFI.exportOhosFile(entry.path);
      if (exported) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export ${entry.name} on OHOS: $e');
      showToast(translate('Failed'));
    }
  }

  static Future<void> exportItems(SelectedItems items) async {
    final paths = items.items.map((e) => e.path).toList();
    if (paths.isEmpty) return;
    if (paths.length == 1 && items.items.single.isFile) {
      await exportFile(items.items.single);
      return;
    }
    await _exportPaths(paths);
  }

  static Future<void> exportLogs() async {
    final paths = <String>[];
    final logDir = platformFFI.getOhosLogDirectory();
    if (logDir.isNotEmpty && Directory(logDir).existsSync()) {
      paths.add(logDir);
    }
    final workspace = await platformFFI.getOhosWorkspaceDirectory();
    if (workspace.isNotEmpty) {
      for (final sub in ['Logs', 'ScreenRecord']) {
        final candidate = PathUtil.join(
            PathUtil.join(workspace, appName, false), sub, false);
        if ((File(candidate).existsSync() ||
                Directory(candidate).existsSync()) &&
            !paths.contains(candidate)) {
          paths.add(candidate);
        }
      }
    }
    if (paths.isEmpty) {
      showToast(translate('Failed'));
      return;
    }
    await _exportPaths(paths, archiveName: 'rustdesk-logs.zip');
  }

  static Future<void> _exportPaths(
    List<String> paths, {
    String archiveName = '',
  }) async {
    try {
      final result = await platformFFI.exportOhosFiles(
        paths,
        archiveName: archiveName,
      );
      final exported = result['exported'] as int? ?? 0;
      final failed = result['failed'] as int? ?? 0;
      if (exported > 0 && failed > 0) {
        showToast('${translate('Successful')}: $exported, '
            '${translate('Failed')}: $failed');
      } else if (failed > 0 || (archiveName.isNotEmpty && exported == 0)) {
        showToast(translate('Failed'));
      } else if (exported > 0) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export paths on OHOS: $e');
      showToast(translate('Failed'));
    }
  }

  /// Prompts the user to pick the controlled-side file-transfer root on
  /// HarmonyOS (`RustDesk storage`, `Download`, or `Other folders…`).
  static Future<String?> selectSharedFolderDialog(
    OverlayDialogManager dialogManager,
  ) async {
    final target = await dialogManager.show<OhosStorageTarget>(
      (_, close, __) => CustomAlertDialog(
        title: Text(translate('Change Path')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(translate('RustDesk storage')),
              onTap: () => close(OhosStorageTarget.workspace),
            ),
            ListTile(
              title: Text(translate('Download')),
              onTap: () => close(OhosStorageTarget.download),
            ),
            ListTile(
              title: Text('${translate('Other folders')}…'),
              onTap: () => close(OhosStorageTarget.other),
            ),
          ],
        ),
      ),
      backDismiss: true,
      clickMaskDismiss: true,
    );
    if (target == null) return null;
    try {
      String? selectedPath;
      switch (target) {
        case OhosStorageTarget.workspace:
          await platformFFI.setOhosSharedFileRoot('');
          selectedPath = await platformFFI.getOhosWorkspaceDirectory();
          break;
        case OhosStorageTarget.download:
          final dir = await platformFFI.getOhosDownloadDirectory();
          await platformFFI.setOhosSharedFileRoot(dir);
          selectedPath = dir;
          break;
        case OhosStorageTarget.other:
          final picked = await platformFFI.pickOhosFolder();
          final dir = picked?['path'] as String?;
          if (dir == null || dir.isEmpty) return null;
          await platformFFI.setOhosSharedFileRoot(dir);
          selectedPath = dir;
          break;
      }
      if (selectedPath.isNotEmpty) {
        showToast(selectedPath);
      }
      return selectedPath;
    } catch (error) {
      showToast(error.toString());
      return null;
    }
  }
}
