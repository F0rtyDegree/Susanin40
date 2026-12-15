/// Константы работы с векторной картой (§7.3, §7.9).
class MapConfig {
  const MapConfig._();

  static const int zoom = 17;
  static const double bboxBufferM = 50.0;
  static const int tileCacheSize = 64;
}

/// Константы навигационного ядра и матчинга (§7.9).
class AppConfig {
  const AppConfig._();

  // Матчинг и классификация узлов (§4.2, §7.2, §7.4)
  static const double matchDistM = 15.0;
  static const double matchAngleDeg = 30.0;
  static const double matchWindowM = 20.0;
  static const double matchAzimuthWindowM = 15.0;
  static const double matchResampleM = 5.0;
  static const double straightDeg = 15.0;
  static const double sharpTurnDeg = 150.0;
  static const double uTurnMinDeg = 165.0;
  static const double nodeToRouteMaxM = 15.0;
  static const double passSeparationM = 50.0;
  static const double armMergeDeg = 10.0;
  static const double stitchAngleDeg = 15.0;
  static const double armMinBaseM = 2.0;
  static const double minAzimuthWindowM = 10.0;

  // Группировка и сбросы (§4.2)
  static const int groupMax = 3;
  static const double resetAheadM = 200.0;
  static const double branchJumpM = 500.0;

  // Коридор и финиш (§4.3, §4.6)
  static const int offrouteRepeatSec = 60;
  static const double otherBranchDistDiffM = 20.0;
  static const double otherBranchSDiffM = 500.0;
  static const double finishGateM = 100.0;

  // Запись трека и логи (§4.7, §4.12)
  static const int flushEvery = 20;
  static const int logRotateMb = 5;

  // Курс и очередь событий (§4.4, §8 T2)
  static const int courseMaxSpanSec = 15;
  static const int stateQueueMax = 3;
  static const int stateEventTtlTicks = 5;

  // Геометрические повороты (§4.2a)
  static const double geomTurnDeg = 50.0;
  static const double geomTurnBaseM = 15.0;
  static const double geomTurnDedupM = 25.0;
  static const double geomTurnEdgeSkipM = 20.0;

  // Таймаут подготовки карты (§4.5, §7.1)
  static const int buildTimeoutSec = 60;
}
