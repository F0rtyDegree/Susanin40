import 'package:mapsforge_flutter_core/model.dart';

/// Сырой GPS-фикс от платформы или реплей-источника (§4.4, §4.5).
class GpsFix {
  final double lat;
  final double lon;
  final double accuracyM;
  final DateTime timestampUtc;

  const GpsFix({
    required this.lat,
    required this.lon,
    required this.accuracyM,
    required this.timestampUtc,
  });

  LatLong get latLong => LatLong(lat, lon);

  @override
  String toString() =>
      'GpsFix(lat=$lat, lon=$lon, acc=${accuracyM.toStringAsFixed(1)}m, ts=${timestampUtc.toIso8601String()})';
}

/// Результат одного тика таймера GpsManager (§4.4, §4.5, §8 T1).
class GpsTick {
  final int tickIndex;
  final DateTime tickTimeUtc;

  /// Последний фикс платформы, пришедший с прошлого тика (или null, если фиксов не было).
  final GpsFix? rawFix;

  /// Валидный фикс после проверки окна W из [gpsValidCount] тиковых фиксов (или null).
  final GpsFix? validFix;

  /// Расчётный курс пользователя в градусах [0, 360) или null, если пользователь стоит / мало данных.
  final double? courseDeg;

  /// Скорость движения по адаптивному окну смещения в м/с или null, если пользователь стоит.
  final double? speedMps;

  const GpsTick({
    required this.tickIndex,
    required this.tickTimeUtc,
    required this.rawFix,
    required this.validFix,
    required this.courseDeg,
    this.speedMps,
  });

  bool get hasValidFix => validFix != null;
}
