import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../config/app_config.dart';

enum LogLevel {
  debug,
  info,
  warn,
  error,
}

/// Сервис файлового логирования в рабочем каталоге с ротацией (§4.12, §8 T7).
class LogService {
  final Directory _logDir;
  final int _maxBytes;
  final DateTime Function() _now;
  final List<String> _recentLines = <String>[];

  LogService._(this._logDir, this._maxBytes, this._now);

  static Future<LogService> create({
    Directory? customLogDir,
    int maxRotateBytes = AppConfig.logRotateMb * 1024 * 1024,
    DateTime Function()? clock,
  }) async {
    final Directory dir;
    if (customLogDir != null) {
      dir = customLogDir;
    } else {
      final supportDir = await getApplicationSupportDirectory();
      dir = Directory('${supportDir.path}/logs');
    }

    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    return LogService._(dir, maxRotateBytes, clock ?? DateTime.now);
  }

  Directory get logDirectory => _logDir;

  List<String> get recentLines => List<String>.unmodifiable(_recentLines);

  void debug(String message) => log(LogLevel.debug, message);
  void info(String message) => log(LogLevel.info, message);
  void warn(String message) => log(LogLevel.warn, message);
  void error(String message) => log(LogLevel.error, message);

  void log(LogLevel level, String message) {
    final DateTime ts = _now();
    final String levelTag = level.name.toUpperCase().padRight(5);
    final String line = '[${ts.toIso8601String()}] [$levelTag] $message';

    _recentLines.add(line);
    if (_recentLines.length > 500) {
      _recentLines.removeAt(0);
    }

    if (kDebugMode) {
      debugPrint(line);
    }

    _writeLineSync(ts, line);
  }

  File currentLogFile([DateTime? at]) {
    final dt = at ?? _now();
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return File('${_logDir.path}/susanin_log_$y$m$d.txt');
  }

  void _writeLineSync(DateTime ts, String line) {
    try {
      final file = currentLogFile(ts);
      if (file.existsSync() && file.lengthSync() >= _maxBytes) {
        final hh = ts.hour.toString().padLeft(2, '0');
        final mm = ts.minute.toString().padLeft(2, '0');
        final ss = ts.second.toString().padLeft(2, '0');
        final y = ts.year.toString().padLeft(4, '0');
        final mo = ts.month.toString().padLeft(2, '0');
        final d = ts.day.toString().padLeft(2, '0');
        final archivePath = '${_logDir.path}/susanin_log_$y$mo${d}_$hh$mm$ss.txt';
        file.renameSync(archivePath);
      }

      file.writeAsStringSync('$line\n', mode: FileMode.append, flush: false);
    } catch (_) {
      // Ошибка записи лога не должна прерывать навигацию
    }
  }

  Future<List<File>> listLogFiles() async {
    if (!await _logDir.exists()) return const <File>[];
    final entities = await _logDir.list().toList();
    final files = entities.whereType<File>().toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  Future<void> clearAll() async {
    _recentLines.clear();
    final files = await listLogFiles();
    for (final f in files) {
      if (await f.exists()) {
        await f.delete();
      }
    }
  }
}