import 'dart:io';
import 'package:filesystem_picker/filesystem_picker.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

class StoragePickResult {
  final String? path;
  final String? error;

  const StoragePickResult({this.path, this.error});
}

/// Единый сервис выбора файлов и каталогов через FilesystemPicker.
class StoragePickerService {
  const StoragePickerService._();

  static const String defaultRootPath = '/storage/emulated/0';
  static const String defaultExportDirPath = '/storage/emulated/0/Download/Susanin40';

  static Future<StoragePickResult> pickFile({
    required BuildContext context,
    required String title,
    List<String>? allowedExtensions,
  }) async {
    return _pick(
      context: context,
      title: title,
      fsType: FilesystemType.file,
      allowedExtensions: allowedExtensions,
    );
  }

  static Future<StoragePickResult> pickDirectory({
    required BuildContext context,
    required String title,
  }) async {
    return _pick(
      context: context,
      title: title,
      fsType: FilesystemType.folder,
    );
  }

  static Future<StoragePickResult> _pick({
    required BuildContext context,
    required String title,
    required FilesystemType fsType,
    List<String>? allowedExtensions,
  }) async {
    final status = await Permission.manageExternalStorage.request();
    if (!context.mounted) return const StoragePickResult();

    if (!status.isGranted) {
      if (status.isPermanentlyDenied) {
        await openAppSettings();
        return const StoragePickResult(
          error: 'Разрешение отклонено навсегда. Включите его в настройках приложения.',
        );
      }
      return const StoragePickResult(
        error: 'Нет разрешения на доступ к файлам.',
      );
    }

    final rootDirectory = Directory(defaultRootPath);
    if (!await rootDirectory.exists()) {
      return const StoragePickResult(
        error: 'Не удалось получить доступ к хранилищу',
      );
    }

    if (!context.mounted) return const StoragePickResult();

    final String? pickedPath = await FilesystemPicker.open(
      title: title,
      context: context,
      rootDirectory: rootDirectory,
      fsType: fsType,
      allowedExtensions: allowedExtensions,
      fileTileSelectMode: FileTileSelectMode.wholeTile,
      pickText: fsType == FilesystemType.folder ? 'Выбрать эту папку' : null,
    );

    return StoragePickResult(path: pickedPath);
  }
}
