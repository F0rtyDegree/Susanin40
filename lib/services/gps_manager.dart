import 'dart:async';
import 'dart:math';
import 'package:flutter/services.dart';
import '../config/app_config.dart';
import '../models/gps_models.dart';
import '../utils/geo.dart';
import 'log_service.dart';
import 'settings_service.dart';

/// Абстрактный источник сырых координат от платформы или тестов (§8 T1, T25).
abstract class GpsPlatformSource {
  Stream<GpsFix> get fixStream;
  Future<void> start({required int minTimeMs});
  Future<void> stop();
}

/// Нативный источник GPS через Android LocationManager (без Google Play Services, §1).
class AndroidLocationManagerSource implements GpsPlatformSource {
  static const MethodChannel _methodChannel =
      MethodChannel('by.fortydegree.susanin40/gps_control');
  static const EventChannel _eventChannel =
      EventChannel('by.fortydegree.susanin40/gps_stream');

  Stream<GpsFix>? _cachedStream;

  @override
  Stream<GpsFix> get fixStream {
    return _cachedStream ??= _eventChannel.receiveBroadcastStream().map((dynamic event) {
      final map = Map<String, dynamic>.from(event as Map);
      final lat = (map['lat'] as num).toDouble();
      final lon = (map['lon'] as num).toDouble();
      final acc = (map['accuracy'] as num?)?.toDouble() ?? 999.0;
      final timeMs = (map['timeMs'] as num?)?.toInt() ??
          DateTime.now().toUtc().millisecondsSinceEpoch;
      return GpsFix(
        lat: lat,
        lon: lon,
        accuracyM: acc,
        timestampUtc: DateTime.fromMillisecondsSinceEpoch(timeMs, isUtc: true),
      );
    });
  }

  @override
  Future<void> start({required int minTimeMs}) async {
    await _methodChannel.invokeMethod<void>('startGps', <String, dynamic>{
      'minTimeMs': minTimeMs,
    });
  }

  @override
  Future<void> stop() async {
    await _methodChannel.invokeMethod<void>('stopGps');
  }
}

/// Управляемый вручную источник координат для юнит- и replay-тестов (§8 T25).
class FakeGpsPlatformSource implements GpsPlatformSource {
  final StreamController<GpsFix> _controller = StreamController<GpsFix>.broadcast();
  bool isStarted = false;

  @override
  Stream<GpsFix> get fixStream => _controller.stream;

  @override
  Future<void> start({required int minTimeMs}) async {
    isStarted = true;
  }

  @override
  Future<void> stop() async {
    isStarted = false;
  }

  void emitFix(GpsFix fix) {
    if (!_controller.isClosed) {
      _controller.add(fix);
    }
  }

  void emitError(Object error) {
    if (!_controller.isClosed) {
      _controller.addError(error);
    }
  }

  Future<void> dispose() async {
    await _controller.close();
  }
}

/// Менеджер GPS: watchdog-тик, окно валидности W и адаптивный расчёт курса и скорости (§4.4, §4.5, §8 T1).
class GpsManager {
  final GpsPlatformSource _source;
  final NavigationSettings _settings;
  final LogService? _log;
  final DateTime Function() _clock;

  final StreamController<GpsFix> _rawFixController =
      StreamController<GpsFix>.broadcast();
  final StreamController<GpsTick> _tickController =
      StreamController<GpsTick>.broadcast();

  StreamSubscription<GpsFix>? _sourceSub;
  Timer? _tickTimer;

  GpsFix? _pendingFixSinceLastTick;
  final List<GpsFix> _validityWindow = <GpsFix>[];
  final List<GpsFix> _validHistory = <GpsFix>[];

  int _tickCounter = 0;
  bool _running = false;

  GpsManager({
    required GpsPlatformSource source,
    required NavigationSettings settings,
    LogService? log,
    DateTime Function()? clock,
  })  : _source = source,
        _settings = settings,
        _log = log,
        _clock = clock ?? _defaultClock;

  static DateTime _defaultClock() => DateTime.now().toUtc();

  /// Поток всех платформенных фиксов (для непрерывной записи в TrackRecorder, §4.5, §4.7).
  Stream<GpsFix> get rawFixes => _rawFixController.stream;

  /// Поток тиков с фиксированным интервалом [gpsIntervalSec] (§4.5).
  Stream<GpsTick> get ticks => _tickController.stream;

  bool get isRunning => _running;

  Future<void> start({bool useInternalTimer = true}) async {
    if (_running) return;
    _running = true;
    _tickCounter = 0;
    _pendingFixSinceLastTick = null;
    _validityWindow.clear();
    _validHistory.clear();

    _sourceSub = _source.fixStream.listen(
      (GpsFix fix) {
        _pendingFixSinceLastTick = fix;
        if (!_rawFixController.isClosed) {
          _rawFixController.add(fix);
        }
      },
      onError: (Object err) {
        // Ошибка GPS-потока в процессе трактуется как отсутствие фиксов (§4.13)
        _log?.warn('Ошибка потока GPS-платформы: $err');
      },
    );

    try {
      await _source.start(minTimeMs: _settings.gpsIntervalSec * 1000);
    } catch (e) {
      _log?.error('Не удалось запустить GPS-источник: $e');
      rethrow;
    }

    if (useInternalTimer) {
      _tickTimer = Timer.periodic(
        Duration(seconds: _settings.gpsIntervalSec),
        (_) => processTick(),
      );
    }
  }

  /// Выполняет один тик (вызывается по таймеру или вручную в тестах).
  GpsTick processTick([DateTime? overrideNowUtc]) {
    _tickCounter++;
    final DateTime nowUtc = (overrideNowUtc ?? _clock()).toUtc();
    final GpsFix? fix = _pendingFixSinceLastTick;
    _pendingFixSinceLastTick = null;

    final GpsFix? validFix = _evaluateValidityWindow(fix, nowUtc);
    double? courseDeg;
    double? speedMps;

    if (validFix != null) {
      _validHistory.add(validFix);
      if (_validHistory.length > _settings.courseMaxLookbackN + 2) {
        _validHistory.removeAt(0);
      }
      final motion = _computeAdaptiveMotion(validFix);
      courseDeg = motion.courseDeg;
      speedMps = motion.speedMps;
    }

    final tick = GpsTick(
      tickIndex: _tickCounter,
      tickTimeUtc: nowUtc,
      rawFix: fix,
      validFix: validFix,
      courseDeg: courseDeg,
      speedMps: speedMps,
    );

    _log?.debug(
      'GPS tick #$_tickCounter: raw=${fix != null}, valid=${validFix != null}, '
      'window=${_validityWindow.length}/${_settings.gpsValidCount}, '
      'course=${courseDeg?.toStringAsFixed(1) ?? "null"}, '
      'speed=${speedMps?.toStringAsFixed(1) ?? "null"}',
    );

    if (!_tickController.isClosed) {
      _tickController.add(tick);
    }
    return tick;
  }

  /// Проверка окна валидности W из последних [gpsValidCount] тиковых фиксов (§4.5).
  GpsFix? _evaluateValidityWindow(GpsFix? newFix, DateTime nowUtc) {
    final int maxAgeSec = 2 * _settings.gpsValidCount * _settings.gpsIntervalSec;

    // Удаляем устаревшие фиксы из окна W (§4.5)
    _validityWindow.removeWhere(
      (f) => nowUtc.difference(f.timestampUtc).inSeconds > maxAgeSec,
    );

    if (newFix == null) {
      _log?.warn(
        'GPS tick #$_tickCounter: пустой тик (rawFix == null), окно=${_validityWindow.length}/${_settings.gpsValidCount}',
      );
      return null;
    }

    // Проверка свежести самого нового фикса
    final int ageSec = nowUtc.difference(newFix.timestampUtc).inSeconds;
    if (ageSec > maxAgeSec) {
      _log?.warn(
        'GPS tick #$_tickCounter: фикс отброшен как устаревший (age=${ageSec}s > ${maxAgeSec}s, '
        'fixTs=${newFix.timestampUtc.toIso8601String()}, now=${nowUtc.toIso8601String()}, acc=${newFix.accuracyM.toStringAsFixed(1)}m)',
      );
      return null;
    }

    // Если скачок от последнего элемента окна > gpsValidRadiusM -> рестарт окна с newFix (§4.5)
    if (_validityWindow.isNotEmpty) {
      final double jumpM = distanceMeters(_validityWindow.last.latLong, newFix.latLong);
      if (jumpM > _settings.gpsValidRadiusM) {
        _log?.warn(
          'GPS-глитч: скачок ${jumpM.toStringAsFixed(1)} м > ${_settings.gpsValidRadiusM} м, рестарт окна валидности',
        );
        _validityWindow
          ..clear()
          ..add(newFix);
        return null;
      }
    }

    _validityWindow.add(newFix);
    while (_validityWindow.length > _settings.gpsValidCount) {
      _validityWindow.removeAt(0);
    }

    if (_validityWindow.length < _settings.gpsValidCount) {
      return null;
    }

    // Проверяем все соседние попарные расстояния <= gpsValidRadiusM (§4.5)
    for (int i = 1; i < _validityWindow.length; i++) {
      final d = distanceMeters(
        _validityWindow[i - 1].latLong,
        _validityWindow[i].latLong,
      );
      if (d > _settings.gpsValidRadiusM) {
        _log?.warn(
          'GPS tick #$_tickCounter: разрыв в окне W[$i]: d=${d.toStringAsFixed(1)}м > ${_settings.gpsValidRadiusM}м',
        );
        return null;
      }
    }

    return newFix;
  }

  /// Адаптивный расчёт курса и скорости по валидным фиксам (§4.4, §8 T21).
  ({double? courseDeg, double? speedMps}) _computeAdaptiveMotion(GpsFix current) {
    final int minK = _settings.courseLookbackN;
    final int maxK = _settings.courseMaxLookbackN;
    final double moveThresholdM = max(_settings.courseMinMoveM, current.accuracyM);

    // Ищем наименьшее k in [minK .. maxK] в валидных фиксах
    for (int k = minK; k <= maxK; k++) {
      final int pastIdx = _validHistory.length - 1 - k;
      if (pastIdx < 0) break;

      final GpsFix past = _validHistory[pastIdx];
      final double spanSec =
          current.timestampUtc.difference(past.timestampUtc).inMilliseconds.abs() / 1000.0;
      if (spanSec > AppConfig.courseMaxSpanSec) {
        break;
      }

      final double displacementM = distanceMeters(past.latLong, current.latLong);
      if (displacementM >= moveThresholdM && spanSec > 0) {
        return (
          courseDeg: bearingDeg(past.latLong, current.latLong),
          speedMps: displacementM / spanSec,
        );
      }
    }

    return (courseDeg: null, speedMps: null);
  }

  Future<void> stop() async {
    _running = false;
    _tickTimer?.cancel();
    _tickTimer = null;
    await _sourceSub?.cancel();
    _sourceSub = null;
    await _source.stop();
  }

  Future<void> dispose() async {
    await stop();
    await _rawFixController.close();
    await _tickController.close();
  }
}
