import 'package:mapsforge_flutter_core/model.dart';

/// Уровни качества/значимости дорог (§5.1). L1 — лучший, L6 — худший.
enum RoadLevel {
  l1,
  l2,
  l3,
  l4,
  l5,
  l6,
}

/// Рукав (кластер направлений) в узле дорожной сети (§7.1, §7.2).
class MapBranch {
  final int wayId;
  final List<int> memberWayIds;
  final double azimuthDeg;
  final String? highway;
  final String? surface;
  final RoadLevel level;

  const MapBranch({
    required this.wayId,
    required this.memberWayIds,
    required this.azimuthDeg,
    required this.highway,
    required this.surface,
    required this.level,
  });
}

/// Конкретный проход узла маршрутом (§7.1, §4.2).
class JunctionPass {
  final int passIndex;
  final double sOnRouteM;
  final int wayInArmIndex;
  final int wayOutArmIndex;
  final int wayInWayId;
  final int wayOutWayId;
  final RoadLevel wayInLevel;
  final String? wayInSurface;
  final List<int> branchArmIndices;
  final String text;
  final bool isManeuver;

  const JunctionPass({
    required this.passIndex,
    required this.sOnRouteM,
    required this.wayInArmIndex,
    required this.wayOutArmIndex,
    required this.wayInWayId,
    required this.wayOutWayId,
    required this.wayInLevel,
    required this.wayInSurface,
    required this.branchArmIndices,
    required this.text,
    required this.isManeuver,
  });
}

/// Узел (развилка) дорожной сети (§7.1, §7.2).
class MapJunction {
  final LatLong latLong;
  final int index;
  final int degree;
  final List<MapBranch> arms;
  final List<JunctionPass> passes;

  const MapJunction({
    required this.latLong,
    required this.index,
    required this.degree,
    required this.arms,
    required this.passes,
  });
}

/// Геометрический поворот маршрута (§7.1, §4.2a).
class GeomTurn {
  final int index;
  final double sOnRouteM;
  final double angleDeg;
  final String text;
  final String? debugMapContext;

  const GeomTurn({
    required this.index,
    required this.sOnRouteM,
    required this.angleDeg,
    required this.text,
    this.debugMapContext,
  });
}

/// Элемент плоского отсортированного списка точек ведения (§2, §7.1).
class NavAnchor {
  final int kind; // 0 = узел, 1 = геометрия
  final int index;
  final int passIndex;
  final double sOnRouteM;
  final bool isVoiced;

  const NavAnchor({
    required this.kind,
    required this.index,
    required this.passIndex,
    required this.sOnRouteM,
    required this.isVoiced,
  });
}

/// Элемент отчёта аудита покрытия изломов маршрута (§7.1).
class CoverageBendItem {
  final double sOnRouteM;
  final double angleDeg;
  final bool hasVoicedAnchor;

  const CoverageBendItem({
    required this.sOnRouteM,
    required this.angleDeg,
    required this.hasVoicedAnchor,
  });
}

/// Статистика аудита покрытия изломов > 30° (§7.1).
class CoverageStats {
  final int totalBendsOver30Deg;
  final int coveredBendsCount;
  final List<CoverageBendItem> items;

  const CoverageStats({
    required this.totalBendsOver30Deg,
    required this.coveredBendsCount,
    required this.items,
  });

  factory CoverageStats.empty() => const CoverageStats(
        totalBendsOver30Deg: 0,
        coveredBendsCount: 0,
        items: [],
      );
}

/// Результат подготовки маршрута по карте (§7.1).
class MatchResult {
  final List<MapJunction> junctions;
  final List<GeomTurn> geomTurns;
  final List<NavAnchor> anchors;
  final CoverageStats coverage;
  final List<String> warnings;

  const MatchResult({
    required this.junctions,
    required this.geomTurns,
    required this.anchors,
    required this.coverage,
    required this.warnings,
  });
}
