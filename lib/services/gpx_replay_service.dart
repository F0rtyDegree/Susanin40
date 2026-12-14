import 'dart:io';
import 'dart:math';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';
import '../models/gps_models.dart';
import '../models/nav_event.dart';
import '../models/navigation_state.dart';
import '../utils/geo.dart';
import 'gps_manager.dart';
import 'log_service.dart';
import 'nav_announcer.dart';
import 'navigation_service.dart';
import 'route_map_matcher.dart';
import 'route_service.dart';
import 'settings_service.dart';
import 'storage_picker_service.dart';
import 'track_recorder.dart';

class GpxReplaySummary {
  final String savedGpxPath;
  final int inputPointsCount;
  final int announcedCount;
  final int offRouteCount;

  const GpxReplaySummary({
    required this.savedGpxPath,
    required this.inputPointsCount,
    required this.announcedCount,
    required this.offRouteCount,
  });
}

/// Прогон реального записанного трека (.gpx) через полный конвейер навигации (§8 T25).
class GpxReplayService {
  const GpxReplayService._();

  static Future<GpxReplaySummary> runReplay({
    String? recordedTrackGpxPath,
    required RouteService routeService,
    required String mapLocalPath,
    required SettingsService settingsService,
    required String routeName,
    LogService? log,
    void Function(String status)? onProgress,
  }) async {
    final bool isSynthetic =
        recordedTrackGpxPath == null || recordedTrackGpxPath.isEmpty;

    final List<GpsFix> fixes;
    if (isSynthetic) {
      onProgress?.call('Генерация идеального трека по маршруту...');
      fixes = _generateSyntheticFixes(routeService.points, stepM: 5.0);
    } else {
      onProgress?.call('Чтение записанного трека...');
      fixes = await _parseRecordedFixes(recordedTrackGpxPath);
    }

    if (fixes.length < 3) {
      throw StateError(
        'В тестовом треке слишком мало точек (${fixes.length}, нужно >= 3)',
      );
    }

    // Изолированная директория, чтобы не затронуть рабочий track.csv реальной поездки
    final supportDir = await getApplicationSupportDirectory();
    final replayDir = Directory('${supportDir.path}/replay_tmp');
    if (await replayDir.exists()) {
      await replayDir.delete(recursive: true);
    }
    await replayDir.create(recursive: true);

    DateTime virtualClock = fixes.first.timestampUtc;
    final recorder = await TrackRecorder.create(
      customSupportDir: replayDir,
      log: log,
      clock: () => virtualClock,
    );

    final fakeSource = FakeGpsPlatformSource();
    final gpsManager = GpsManager(
      source: fakeSource,
      settings: settingsService.current,
      log: log,
      clock: () => virtualClock,
    );
    final announcer = RecordingNavAnnouncer();

    // Изолированные настройки в памяти (чтобы не менять флаг pref_is_recording_track)
    final replaySettings = await SettingsService.create();

    final navService = NavigationService(
      routeService: routeService,
      mapMatcher: const RouteMapMatcher(),
      gpsManager: gpsManager,
      announcer: announcer,
      log: log,
      trackRecorder: recorder,
      settingsService: replaySettings,
    );

    try {
      await navService.start(
        mapLocalPath: mapLocalPath,
        appendTrack: false,
        useInternalGpsTimer: false,
      );

      // Ждём завершения подготовки дорожного графа по .map
      while (navService.currentState?.matchResult == null &&
          navService.currentState?.phase != NavigationPhase.error) {
        final progressText = navService.currentState?.buildProgressText;
        if (progressText != null) {
          onProgress?.call(progressText);
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      if (navService.currentState?.phase == NavigationPhase.error) {
        throw StateError(
          navService.currentState?.errorMessage ?? 'Ошибка подготовки карты',
        );
      }

      onProgress?.call('Прогон ${fixes.length} точек...');
      final int intervalSec = settingsService.current.gpsIntervalSec;

      for (int i = 0; i < fixes.length; i++) {
        final fix = fixes[i];
        // Заполняем пропуски времени между точками пустыми тиками (если пауза <= 30 с)
        if (i > 0) {
          final gapSec = fix.timestampUtc.difference(virtualClock).inSeconds;
          if (gapSec > intervalSec && gapSec <= 30) {
            final missedTicks = (gapSec ~/ intervalSec) - 1;
            for (int t = 0; t < missedTicks; t++) {
              virtualClock = virtualClock.add(Duration(seconds: intervalSec));
              gpsManager.processTick(virtualClock);
            }
          }
        }

        virtualClock = fix.timestampUtc;
        fakeSource.emitFix(fix);
        await Future<void>.delayed(Duration.zero);
        gpsManager.processTick(virtualClock);

        if (i % 100 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      await navService.stopAndSave();

      final targetDir = settingsService.current.exportDirUri ??
          StoragePickerService.defaultExportDirPath;
      final exporter = DirectoryExportWriter(targetDir);
      final suffix = isSynthetic ? '_selftest' : '_replay';
      final savedPath = await recorder.exportToGpx(
        routeName: '$routeName$suffix',
        exporter: exporter,
      );

      final offCount = announcer.events
          .where((e) => e.type == NavEventType.offRouteExit)
          .length;

      return GpxReplaySummary(
        savedGpxPath: savedPath,
        inputPointsCount: fixes.length,
        announcedCount: announcer.events.length,
        offRouteCount: offCount,
      );
    } finally {
      await navService.dispose();
      await gpsManager.dispose();
      await fakeSource.dispose();
      await recorder.clear();
    }
  }

  static Future<List<GpsFix>> _parseRecordedFixes(String path) async {
    final content = await File(path).readAsString();
    final document = XmlDocument.parse(content);

    var points = document.findAllElements('trkpt').toList();
    if (points.isEmpty) {
      points = document.findAllElements('rtept').toList();
    }

    final List<GpsFix> result = <GpsFix>[];
    DateTime fallbackTs = DateTime.utc(2026, 1, 1, 12, 0, 0);

    for (final pt in points) {
      final latStr = pt.getAttribute('lat');
      final lonStr = pt.getAttribute('lon');
      if (latStr == null || lonStr == null) continue;

      final lat = double.tryParse(latStr);
      final lon = double.tryParse(lonStr);
      if (lat == null || lon == null) continue;
      if (lat < -90.0 || lat > 90.0 || lon < -180.0 || lon > 180.0) continue;

      DateTime? ts;
      final timeNode = pt.findElements('time').firstOrNull;
      if (timeNode != null) {
        ts = DateTime.tryParse(timeNode.innerText.trim())?.toUtc();
      }
      if (ts == null) {
        ts = fallbackTs;
        fallbackTs = fallbackTs.add(const Duration(seconds: 1));
      } else {
        fallbackTs = ts.add(const Duration(seconds: 1));
      }

      result.add(
        GpsFix(
          lat: lat,
          lon: lon,
          accuracyM: 4.0,
          timestampUtc: ts,
        ),
      );
    }

    return result;
  }

  /// Генерирует равномерный поток GPS-фиксов вдоль полилинии маршрута (шаг [stepM] м, 1 точка/с).
  static List<GpsFix> _generateSyntheticFixes(
    List<LatLong> routePoints, {
    double stepM = 5.0,
  }) {
    if (routePoints.length < 2) return const <GpsFix>[];

    final List<GpsFix> fixes = <GpsFix>[];
    DateTime ts = DateTime.utc(2026, 1, 1, 12, 0, 0);

    void addFix(LatLong pt) {
      fixes.add(
        GpsFix(
          lat: pt.latitude,
          lon: pt.longitude,
          accuracyM: 3.0,
          timestampUtc: ts,
        ),
      );
      ts = ts.add(const Duration(seconds: 1));
    }

    // 2 начальных фикса в стартовой точке, чтобы окно валидности W=3 набралось с начала движения
    addFix(routePoints.first);
    addFix(routePoints.first);

    for (int i = 0; i < routePoints.length - 1; i++) {
      final a = routePoints[i];
      final b = routePoints[i + 1];
      final segLen = distanceMeters(a, b);
      if (segLen <= 0.01) continue;

      final steps = max(1, (segLen / stepM).ceil());
      for (int s = 1; s <= steps; s++) {
        final t = (s / steps).clamp(0.0, 1.0);
        final lat = a.latitude + (b.latitude - a.latitude) * t;
        final lon = a.longitude + (b.longitude - a.longitude) * t;
        addFix(LatLong(lat, lon));
      }
    }

    // Несколько шагов за финиш для гарантированного срабатывания arriving
    final last = routePoints.last;
    addFix(last);
    addFix(last);

    return fixes;
  }
}
