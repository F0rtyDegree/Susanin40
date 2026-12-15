import '../config/app_config.dart';
import '../models/road_models.dart';
import '../utils/geo.dart';

/// Результат оценки маневра на проходе узла (§4.2).
class PassManeuverResult {
  final bool isManeuver;
  final String text;

  const PassManeuverResult({
    required this.isManeuver,
    required this.text,
  });
}

/// Классификация качества дорог и генерация текста команд на узлах (§4.2, §5).
class RoadClassifier {
  const RoadClassifier._();

  // Слой A — адаптированные классы OpenAndroMaps (§5.2)
  static const Map<String, int> _oamSurfaceRanks = <String, int>{
    'asphalt': 100,
    'smooth_paved': 85,
    'rough_paved': 60,
    'compacted': 55,
    'gravel': 45,
    'raw': 25,
    'winter': 5,
  };

  // Слой B — исходные OSM-значения (§5.2)
  static const Map<String, int> _osmSurfaceRanks = <String, int>{
    'asphalt': 100,
    'paved': 95,
    'concrete': 90,
    'concrete:plates': 85,
    'concrete:lanes': 85,
    'paving_stones': 75,
    'sett': 75,
    'bricks': 75,
    'metal': 70,
    'wood': 65,
    'cobblestone': 60,
    'unhewn_cobblestone': 60,
    'compacted': 55,
    'fine_gravel': 50,
    'gravel': 45,
    'pebblestone': 40,
    'rock': 40,
    'ground': 30,
    'dirt': 30,
    'earth': 30,
    'unpaved': 30,
    'grass': 25,
    'grass_paver': 25,
    'sand': 20,
    'mud': 10,
  };

  /// Возвращает числовой ранг покрытия или null, если не указан / неизвестен (§5.2).
  static int? surfaceRank(String? surface) {
    if (surface == null || surface.isEmpty) return null;
    final key = surface.trim().toLowerCase();
    return _oamSurfaceRanks[key] ?? _osmSurfaceRanks[key];
  }

  /// Сравнение дорог a и b (§5.3): > 0 значит a лучше b, < 0 хуже, 0 равно.
  static int compareRoad(
    RoadLevel aLevel,
    String? aSurface,
    RoadLevel bLevel,
    String? bSurface,
  ) {
    if (aLevel != bLevel) {
      // Меньший индекс enum означает более высокий класс (l1 < l6)
      return aLevel.index < bLevel.index ? 1 : -1;
    }
    final rankA = surfaceRank(aSurface);
    final rankB = surfaceRank(bSurface);
    if (rankA == null || rankB == null) return 0;
    if (rankA == rankB) return 0;
    return rankA > rankB ? 1 : -1;
  }

  /// Определяет, является ли проход маневром, и формирует текст команды (§4.2).
  static PassManeuverResult evaluatePass({
    required List<MapBranch> arms,
    required int wayInArmIndex,
    required int wayOutArmIndex,
    required int wayInWayId,
    required int wayOutWayId,
    required List<int> branchArmIndices,
  }) {
    if (branchArmIndices.isEmpty) {
      return const PassManeuverResult(isManeuver: false, text: '');
    }

    final MapBranch wayInArm = arms[wayInArmIndex];
    final MapBranch wayOutArm = arms[wayOutArmIndex];

    // Направление движения пользователя при входе в узел
    final double entryHeadingDeg = (wayInArm.azimuthDeg + 180.0) % 360.0;
    final double outRelAngle = normalizeAngle(wayOutArm.azimuthDeg - entryHeadingDeg);
    final double absOutAngle = outRelAngle.abs();

    // Отбрасываем sameWay только при движении прямо (<= 15°); если в узле с развилкой way поворачивает — озвучиваем
    if (wayInWayId == wayOutWayId && absOutAngle <= AppConfig.straightDeg) {
      return const PassManeuverResult(isManeuver: false, text: '');
    }

    // Если маршрут идёт по дороге своего класса (wayIn.level == wayOut.level),
    // а все примыкающие ответвления строго хуже по классу — это изгиб главной дороги, молчим.
    if (wayInArm.level == wayOutArm.level) {
      final bool allBranchesWorse = branchArmIndices.every(
        (idx) => arms[idx].level.index > wayInArm.level.index,
      );
      if (allBranchesWorse) {
        return const PassManeuverResult(isManeuver: false, text: '');
      }
    }

    // Проверка «прямо на равнозначном перекрёстке» (§4.2)
    if (absOutAngle <= AppConfig.straightDeg) {
      final bool allEqualLevel = arms.every((arm) => arm.level == wayInArm.level);
      if (allEqualLevel) {
        return const PassManeuverResult(isManeuver: false, text: '');
      }
    }

    // Приоритет 1: «Налево 1..5» / «Направо 1..5» / «Назад» (|угол| > 15°)
    if (absOutAngle > AppConfig.straightDeg) {
      return PassManeuverResult(
        isManeuver: true,
        text: formatClockDirection(outRelAngle),
      );
    }

    // Приоритет 2: «Прямо» — только если среди branchArmIndices (исключая wayOut) есть рукав лучше wayIn
    bool hasBetterSideBranch = false;
    for (final int branchIdx in branchArmIndices) {
      final MapBranch branch = arms[branchIdx];
      if (compareRoad(branch.level, branch.surface, wayInArm.level, wayInArm.surface) > 0) {
        hasBetterSideBranch = true;
        break;
      }
    }

    if (hasBetterSideBranch) {
      return const PassManeuverResult(isManeuver: true, text: 'прямо');
    }

    // Приоритет 3: «Молчим» — проход остаётся маневром, текст пустой
    return const PassManeuverResult(isManeuver: true, text: '');
  }

  /// Переводит относительный угол [-180, 180) в команду симметричного циферблата 1..5 / назад (§4.2).
  static String formatClockDirection(double relAngleDeg) {
    final double absA = relAngleDeg.abs();
    if (absA <= AppConfig.straightDeg) return 'прямо';
    if (absA > AppConfig.uTurnMinDeg) return 'назад';

    final String side = relAngleDeg < 0 ? 'налево' : 'направо';
    final int hour;
    if (absA <= 45.0) {
      hour = 1;
    } else if (absA <= 75.0) {
      hour = 2;
    } else if (absA <= 105.0) {
      hour = 3;
    } else if (absA <= 135.0) {
      hour = 4;
    } else {
      hour = 5;
    }
    return '$side $hour';
  }

  /// Форматирует текст одиночного маневра или группы с компактным числовым префиксом дистанции (§4.2).
  /// Если второй узел из двух однонаправленных в группе (<= [AppConfig.groupRadiusM]) помечен как
  /// топологическое вливание/съезд ([maneuverCanMergeWithPrev] == true, без смены класса дороги),
  /// они объединяются в один поворот по общему направлению (вход первого -> выход второго).
  static String formatGroupCommand(
    List<String> maneuverTexts, {
    int? distanceM,
    double maxMergeGapM = 30.0,
    List<double?>? maneuverAnglesDeg,
    List<double>? maneuverDistancesM,
    List<bool>? maneuverCanMergeWithPrev,
    List<double?>? maneuverEntryHeadingsDeg,
    List<double?>? maneuverOutAzimuthsDeg,
  }) {
    if (maneuverTexts.isEmpty) return '';

    final List<String> mergedTexts = <String>[];
    final List<double?> mergedAngles = <double?>[];
    final List<double> mergedS = <double>[];
    final List<double?> mergedEntryHeadings = <double?>[];

    for (int i = 0; i < maneuverTexts.length; i++) {
      final String currText = maneuverTexts[i];
      final double? currAngle =
          (maneuverAnglesDeg != null && i < maneuverAnglesDeg.length)
              ? maneuverAnglesDeg[i]
              : null;
      final double currS =
          (maneuverDistancesM != null && i < maneuverDistancesM.length)
              ? maneuverDistancesM[i]
              : 0.0;
      final bool canMerge =
          (maneuverCanMergeWithPrev != null &&
                  i < maneuverCanMergeWithPrev.length)
              ? maneuverCanMergeWithPrev[i]
              : false;
      final double? currEntry =
          (maneuverEntryHeadingsDeg != null &&
                  i < maneuverEntryHeadingsDeg.length)
              ? maneuverEntryHeadingsDeg[i]
              : null;
      final double? currOut =
          (maneuverOutAzimuthsDeg != null &&
                  i < maneuverOutAzimuthsDeg.length)
              ? maneuverOutAzimuthsDeg[i]
              : null;

      if (mergedTexts.isEmpty) {
        mergedTexts.add(currText);
        mergedAngles.add(currAngle);
        mergedS.add(currS);
        mergedEntryHeadings.add(currEntry);
        continue;
      }

      final String prevText = mergedTexts.last;
      final double? prevAngle = mergedAngles.last;
      final double? prevEntry = mergedEntryHeadings.last;
      final double gapM =
          (maneuverDistancesM != null) ? (currS - mergedS.last).abs() : 0.0;

      final bool bothLeft =
          prevText.startsWith('налево ') && currText.startsWith('налево ');
      final bool bothRight =
          prevText.startsWith('направо ') && currText.startsWith('направо ');

      if ((bothLeft || bothRight) &&
          canMerge &&
          gapM <= maxMergeGapM) {
        final double? combinedAngle;
        if (prevEntry != null && currOut != null) {
          combinedAngle = normalizeAngle(currOut - prevEntry);
        } else if (prevAngle != null && currAngle != null) {
          combinedAngle = (prevAngle + currAngle).clamp(-180.0, 180.0);
        } else {
          combinedAngle = null;
        }

        if (combinedAngle != null) {
          mergedTexts[mergedTexts.length - 1] =
              formatClockDirection(combinedAngle);
          mergedAngles[mergedAngles.length - 1] = combinedAngle;
          mergedS[mergedS.length - 1] = currS;
          continue;
        }
      }

      if (currText != prevText) {
        mergedTexts.add(currText);
        mergedAngles.add(currAngle);
        mergedS.add(currS);
        mergedEntryHeadings.add(currEntry);
      }
    }

    final String body = mergedTexts.join(', затем ');
    if (distanceM != null) {
      return '$distanceM $body';
    }
    return body;
  }
}
