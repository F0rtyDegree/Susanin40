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
    // Отбрасываем, если маршрут не меняет логический way или нет ответвлений (§4.2)
    if (wayInWayId == wayOutWayId || branchArmIndices.isEmpty) {
      return const PassManeuverResult(isManeuver: false, text: '');
    }

    final MapBranch wayInArm = arms[wayInArmIndex];
    final MapBranch wayOutArm = arms[wayOutArmIndex];

    // Направление движения пользователя при входе в узел
    final double entryHeadingDeg = (wayInArm.azimuthDeg + 180.0) % 360.0;
    final double outRelAngle = normalizeAngle(wayOutArm.azimuthDeg - entryHeadingDeg);
    final double absOutAngle = outRelAngle.abs();

    // Проверка «прямо на равнозначном перекрёстке» (§4.2)
    if (absOutAngle <= AppConfig.straightDeg) {
      final bool allEqualLevel = arms.every((arm) => arm.level == wayInArm.level);
      if (allEqualLevel) {
        return const PassManeuverResult(isManeuver: false, text: '');
      }
    }

    // Приоритет 1: «Налево» / «Направо» (|угол| > 15°)
    if (absOutAngle > AppConfig.straightDeg) {
      final bool isLeft = outRelAngle < 0; // [-180, -15) -> левая сторона
      final List<_SideArm> sideArms = <_SideArm>[];

      for (int i = 0; i < arms.length; i++) {
        if (i == wayInArmIndex) continue; // wayIn не участвует в нумерации (§4.2)
        final double rel = normalizeAngle(arms[i].azimuthDeg - entryHeadingDeg);
        if (rel.abs() <= AppConfig.straightDeg) continue; // «прямо» не участвует

        if (isLeft && rel < -AppConfig.straightDeg) {
          sideArms.add(_SideArm(armIndex: i, relAngle: rel, wayId: arms[i].wayId));
        } else if (!isLeft && rel > AppConfig.straightDeg) {
          sideArms.add(_SideArm(armIndex: i, relAngle: rel, wayId: arms[i].wayId));
        }
      }

      // Счёт от «назад» к «прямо» (§4.2):
      // левая: по возрастанию a от -180° (индекс 1) к -15°
      // правая: по убыванию a от +180° (индекс 1) к +15°
      sideArms.sort((a, b) {
        final int cmpAngle = isLeft
            ? a.relAngle.compareTo(b.relAngle)
            : b.relAngle.compareTo(a.relAngle);
        if (cmpAngle != 0) return cmpAngle;
        return a.wayId.compareTo(b.wayId);
      });

      final int positionIndex = sideArms.indexWhere((s) => s.armIndex == wayOutArmIndex);
      final int turnNumber = positionIndex >= 0 ? positionIndex + 1 : 1;

      final String sharpPrefix = absOutAngle > AppConfig.sharpTurnDeg ? 'резко ' : '';
      final String directionWord = isLeft ? 'налево' : 'направо';
      final String numberSuffix = sideArms.length >= 2
          ? ' ${_ordinalTurnPhrase(turnNumber)}'
          : '';

      return PassManeuverResult(
        isManeuver: true,
        text: '$sharpPrefix$directionWord$numberSuffix',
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

  /// Форматирует текст одиночного маневра или группы с префиксом дистанции (§4.2).
  static String formatGroupCommand(List<String> maneuverTexts, {int? distanceM}) {
    if (maneuverTexts.isEmpty) return '';
    // Схлопываем подряд идущие дубли на сложных перекрёстках (например, «направо» + «направо»)
    final List<String> deduplicated = <String>[maneuverTexts.first];
    for (int i = 1; i < maneuverTexts.length; i++) {
      if (maneuverTexts[i] != deduplicated.last) {
        deduplicated.add(maneuverTexts[i]);
      }
    }
    final String body = deduplicated.join(', затем ');
    if (distanceM != null) {
      return 'через $distanceM м $body';
    }
    return body;
  }

  static String _ordinalTurnPhrase(int number) {
    switch (number) {
      case 1:
        return 'первый поворот';
      case 2:
        return 'второй поворот';
      case 3:
        return 'третий поворот';
      case 4:
        return 'четвёртый поворот';
      case 5:
        return 'пятый поворот';
      default:
        return '$number-й поворот';
    }
  }
}

class _SideArm {
  final int armIndex;
  final double relAngle;
  final int wayId;

  const _SideArm({
    required this.armIndex,
    required this.relAngle,
    required this.wayId,
  });
}
