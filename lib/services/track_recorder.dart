import 'dart:io';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:path_provider/path_provider.dart';
import '../config/app_config.dart';
import '../models/track_poi.dart';
import '../utils/geo.dart';
import 'log_service.dart';

/// Действие при старте приложения для восстановления незавершённого трека (§4.7).
enum TrackRecoveryStatus {
  none,
  promptUser,
  archivedOrphan,
}

class TrackRecoveryCheckResult {
  final TrackRecoveryStatus status;
  final int pointCount;
  final String? archivedPath;

  const TrackRecoveryCheckResult({
    required this.status,
    this.pointCount = 0,
    this.archivedPath,
  });
}

/// Абстрактный писатель экспортируемого GPX (SAF / локальный fallback / тесты).
abstract class TrackExportWriter {
  Future<String> writeGpx({
    required String fileName,
    required String gpxContent,
  });
}

/// Писатель GPX напрямую в выбранный каталог (без скрытого fallback).
class DirectoryExportWriter implements TrackExportWriter {
  final String directoryPath;

  const DirectoryExportWriter(this.directoryPath);

  @override
  Future<String> writeGpx({
    required String fileName,
    required String gpxContent,
  }) async {
    final targetDir = Directory(directoryPath);
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    final outFile = File('${targetDir.path}/$fileName');
    await outFile.writeAsString(gpxContent, flush: true);
    return outFile.path;
  }
}

/// Сервис непрерывной записи трека в CSV и экспорта в GPX (§4.7, §7.8).
class TrackRecorder {
  final Directory _supportDir;
  final LogService? _log;
  final DateTime Function() _clock;

  final List<String> _buffer = <String>[];
  final List<String> _poiBuffer = <String>[];
  DateTime? _lastTimestampUtc;
  LatLong? _lastCoord;
  int _pointCount = 0;
  double _recordedDistanceM = 0.0;
  bool _isRecording = false;

  TrackRecorder._(this._supportDir, this._log, this._clock);

  static Future<TrackRecorder> create({
    Directory? customSupportDir,
    LogService? log,
    DateTime Function()? clock,
  }) async {
    final dir = customSupportDir ?? await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return TrackRecorder._(dir, log, clock ?? _defaultUtcClock);
  }

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  Directory get supportDirectory => _supportDir;
  File get csvFile => File('${_supportDir.path}/track.csv');
  File get poiFile => File('${_supportDir.path}/track_poi.jsonl');
  int get pointCount => _pointCount;
  double get recordedDistanceM => _recordedDistanceM;
  bool get isRecording => _isRecording;

  /// Проверка состояния незавершённого трека при запуске приложения (§4.7).
  Future<TrackRecoveryCheckResult> checkRecoveryState(
    bool prefIsRecordingTrack,
  ) async {
    final file = csvFile;
    if (!await file.exists()) {
      return const TrackRecoveryCheckResult(status: TrackRecoveryStatus.none);
    }

    final lines = await _readValidCsvLines(file);
    if (lines.isEmpty) {
      await file.delete();
      return const TrackRecoveryCheckResult(status: TrackRecoveryStatus.none);
    }

    if (prefIsRecordingTrack) {
      return TrackRecoveryCheckResult(
        status: TrackRecoveryStatus.promptUser,
        pointCount: lines.length,
      );
    }

    // CSV существует, а флаг false -> архивируем как orphan (§4.7)
    final now = _clock().toUtc();
    final stamp = _formatFileTimestamp(now);
    final archivePath = '${_supportDir.path}/track_orphan_$stamp.csv';
    await file.rename(archivePath);
    _log?.warn('Обнаружен сирота track.csv при флаге false, переименован в $archivePath');

    return TrackRecoveryCheckResult(
      status: TrackRecoveryStatus.archivedOrphan,
      pointCount: lines.length,
      archivedPath: archivePath,
    );
  }

  /// Начинает новую запись или продолжает существующий track.csv (§4.7).
  Future<void> start({bool append = false}) async {
    _buffer.clear();
    _lastTimestampUtc = null;
    _lastCoord = null;
    _pointCount = 0;
    _recordedDistanceM = 0.0;

    final file = csvFile;
    if (append && await file.exists()) {
      final existingLines = await _readValidCsvLines(file);
      for (final line in existingLines) {
        final parsed = _parseCsvLine(line);
        if (parsed != null) {
          _pointCount++;
          if (_lastCoord != null) {
            _recordedDistanceM += distanceMeters(_lastCoord!, parsed.coord);
          }
          _lastCoord = parsed.coord;
          _lastTimestampUtc = parsed.timestampUtc;
        }
      }
      _log?.info('Продолжена запись трека: восстановлено $_pointCount точек');
    } else {
      if (await file.exists()) {
        await file.delete();
      }
      if (await poiFile.exists()) {
        await poiFile.delete();
      }
      _log?.info('Начата новая запись трека в ${file.path}');
    }

    _poiBuffer.clear();
    _isRecording = true;
  }

  /// Добавляет отладочную путевую точку (POI) для включения в итоговый GPX.
  void recordPoi(TrackPoi poi) {
    if (!_isRecording) return;
    _poiBuffer.add(poi.toJsonLine());
  }

  /// Записывает одну GPS-точку платформы без фильтрации (§4.7).
  Future<void> recordPoint(
    double? lat,
    double? lon, {
    DateTime? timestamp,
  }) async {
    if (!_isRecording) return;
    if (lat == null || lon == null || lat.isNaN || lon.isNaN) return;

    DateTime tsUtc = (timestamp ?? _clock()).toUtc();
    // Монотонность времени не убывает (clamp, §4.7)
    if (_lastTimestampUtc != null && tsUtc.isBefore(_lastTimestampUtc!)) {
      tsUtc = _lastTimestampUtc!;
    }
    _lastTimestampUtc = tsUtc;

    final coord = LatLong(lat, lon);
    if (_lastCoord != null) {
      _recordedDistanceM += distanceMeters(_lastCoord!, coord);
    }
    _lastCoord = coord;
    _pointCount++;

    _buffer.add('${tsUtc.toIso8601String()},$lat,$lon');

    if (_buffer.length >= AppConfig.flushEvery) {
      await flush();
    }
  }

  /// Сбрасывает накопленный буфер трека и POI на диск (§4.7).
  Future<void> flush() async {
    if (_buffer.isNotEmpty) {
      final payload = '${_buffer.join('\n')}\n';
      _buffer.clear();
      await csvFile.writeAsString(payload, mode: FileMode.append, flush: true);
    }
    if (_poiBuffer.isNotEmpty) {
      final poiPayload = '${_poiBuffer.join('\n')}\n';
      _poiBuffer.clear();
      await poiFile.writeAsString(poiPayload, mode: FileMode.append, flush: true);
    }
  }

  /// Останавливает запись и сбрасывает буфер без удаления CSV.
  Future<void> stop() async {
    _isRecording = false;
    await flush();
  }

  /// Формирует GPX и экспортирует через [exporter] (§4.7).
  /// Возвращает путь или URI сохранённого GPX-файла.
  Future<String> exportToGpx({
    required String routeName,
    required TrackExportWriter exporter,
  }) async {
    await flush();

    final file = csvFile;
    if (!await file.exists()) {
      throw StateError('Файл рабочего трека track.csv не найден');
    }

    final lines = await _readValidCsvLines(file);
    if (lines.isEmpty) {
      throw StateError('Трек не содержит ни одной записанной точки');
    }

    final nowUtc = _clock().toUtc();
    final stamp = _formatFileTimestamp(nowUtc);
    final safeBaseName = _sanitizeFileName(
      routeName.trim().isEmpty ? 'route' : routeName.trim(),
    );
    final fileName = '${safeBaseName}_track_$stamp.gpx';
    final trkTitle = '$safeBaseName $stamp';

    final List<TrackPoi> pois = await _readStoredPois();

    final sb = StringBuffer();
    sb.writeln('<?xml version="1.0" encoding="UTF-8"?>');
    sb.writeln(
      '<gpx version="1.1" creator="Susanin40" xmlns="http://topografix.com">',
    );
    for (final poi in pois) {
      sb.writeln('  <wpt lat="${poi.lat}" lon="${poi.lon}">');
      sb.writeln('    <time>${poi.timestampUtc.toIso8601String()}</time>');
      sb.writeln('    <name>${_escapeXml(poi.name)}</name>');
      sb.writeln('    <desc>${_escapeXml(poi.description)}</desc>');
      sb.writeln('    <sym>${_escapeXml(poi.symbol)}</sym>');
      sb.writeln('  </wpt>');
    }
    sb.writeln('  <trk>');
    sb.writeln('    <name>${_escapeXml(trkTitle)}</name>');
    sb.writeln('    <trkseg>');

    for (final line in lines) {
      final parsed = _parseCsvLine(line);
      if (parsed == null) continue;
      sb.writeln(
        '      <trkpt lat="${parsed.coord.latitude}" lon="${parsed.coord.longitude}">',
      );
      sb.writeln('        <time>${parsed.timestampUtc.toIso8601String()}</time>');
      sb.writeln('      </trkpt>');
    }

    sb.writeln('    </trkseg>');
    sb.writeln('  </trk>');
    sb.writeln('</gpx>');

    final exportedLocation = await exporter.writeGpx(
      fileName: fileName,
      gpxContent: sb.toString(),
    );
    _log?.info('Трек экспортирован в GPX: $exportedLocation ($_pointCount точек)');
    return exportedLocation;
  }

  Future<List<TrackPoi>> _readStoredPois() async {
    final file = poiFile;
    if (!await file.exists()) return const <TrackPoi>[];
    final lines = await _readValidCsvLines(file);
    final List<TrackPoi> result = <TrackPoi>[];
    for (final line in lines) {
      final poi = TrackPoi.tryFromJsonLine(line);
      if (poi != null) {
        result.add(poi);
      }
    }
    return result;
  }

  /// Удаляет рабочий CSV и файл POI (вызывается только после успешного экспорта или удаления, §4.7).
  Future<void> clear() async {
    _buffer.clear();
    _poiBuffer.clear();
    _isRecording = false;
    _lastTimestampUtc = null;
    _lastCoord = null;
    _pointCount = 0;
    _recordedDistanceM = 0.0;

    final file = csvFile;
    if (await file.exists()) {
      await file.delete();
    }
    if (await poiFile.exists()) {
      await poiFile.delete();
    }
  }

  /// Завершение работы без удаления track.csv (§7.8).
  Future<void> dispose() async {
    _isRecording = false;
    await flush();
  }

  Future<List<String>> _readValidCsvLines(File file) async {
    final content = await file.readAsString();
    return content
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
  }

  ({DateTime timestampUtc, LatLong coord})? _parseCsvLine(String line) {
    final parts = line.split(',');
    if (parts.length < 3) return null;
    final ts = DateTime.tryParse(parts[0].trim());
    final lat = double.tryParse(parts[1].trim());
    final lon = double.tryParse(parts[2].trim());
    if (ts == null || lat == null || lon == null) return null;
    return (timestampUtc: ts.toUtc(), coord: LatLong(lat, lon));
  }

  String _formatFileTimestamp(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final mo = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final h = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$y$mo${d}_$h$mi$s';
  }

  String _sanitizeFileName(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[^\w\s\-а-яА-ЯёЁ]'), '')
        .trim()
        .replaceAll(RegExp(r'\s+'), '_');
    return cleaned.isEmpty ? 'route' : cleaned;
  }

  String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
