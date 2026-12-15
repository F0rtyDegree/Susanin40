import 'dart:math';
import 'package:mapsforge_flutter_core/model.dart';
import '../config/app_config.dart';
import '../models/road_models.dart';
import '../repositories/road_network_repository.dart';
import '../utils/geo.dart';
import 'road_classifier.dart';

/// Чистый движок построения дорожного графа и сопоставления проходов (§7.2, §7.4).
class RouteMatcherEngine {
  final RoadNetworkRepository repository;

  const RouteMatcherEngine(this.repository);

  Future<MatchResult> build({
    required List<LatLong> route,
    bool geomTurnsEnabled = true,
    void Function(String)? onProgress,
  }) async {
    final List<String> warnings = <String>[];

    if (route.length < 2) {
      return MatchResult(
        junctions: const <MapJunction>[],
        geomTurns: const <GeomTurn>[],
        anchors: const <NavAnchor>[],
        coverage: CoverageStats.empty(),
        warnings: warnings,
      );
    }

    final List<double> cumulative = _computeRouteCumulative(route);

    onProgress?.call('Чтение дорожной сети...');
    final rawFragments = await repository.getWaysAlongPolyline(
      route,
      bufferM: MapConfig.bboxBufferM,
    );

    List<MapJunction> junctions = const <MapJunction>[];
    if (rawFragments.isEmpty) {
      warnings.add('Дорожные объекты вдоль маршрута не найдены');
    } else {
      onProgress?.call('Склейка сегментов...');
      final logicalWays = _stitchFragments(rawFragments, warnings);

      onProgress?.call('Построение узлов и рукавов...');
      final rawNodes = _buildNodes(logicalWays, warnings);

      onProgress?.call('Сопоставление проходов маршрута...');
      junctions = _matchJunctionPasses(route, cumulative, logicalWays, rawNodes);
    }

    final List<GeomTurn> geomTurns = geomTurnsEnabled
        ? _detectGeomTurns(route, cumulative, junctions)
        : const <GeomTurn>[];

    final List<NavAnchor> anchors = <NavAnchor>[];
    for (final j in junctions) {
      for (final p in j.passes) {
        anchors.add(
          NavAnchor(
            kind: 0,
            index: j.index,
            passIndex: p.passIndex,
            sOnRouteM: p.sOnRouteM,
            isVoiced: p.isManeuver && p.text.isNotEmpty,
          ),
        );
      }
    }
    for (final gt in geomTurns) {
      anchors.add(
        NavAnchor(
          kind: 1,
          index: gt.index,
          passIndex: 0,
          sOnRouteM: gt.sOnRouteM,
          isVoiced: gt.text.isNotEmpty,
        ),
      );
    }
    anchors.sort((a, b) => a.sOnRouteM.compareTo(b.sOnRouteM));

    final CoverageStats coverage = _buildCoverageStats(route, cumulative, anchors);

    return MatchResult(
      junctions: junctions,
      geomTurns: geomTurns,
      anchors: anchors,
      coverage: coverage,
      warnings: warnings,
    );
  }

  List<double> _computeRouteCumulative(List<LatLong> route) {
    final List<double> cumulative = List<double>.filled(route.length, 0.0);
    for (int i = 1; i < route.length; i++) {
      cumulative[i] =
          cumulative[i - 1] + distanceMeters(route[i - 1], route[i]);
    }
    return cumulative;
  }

  /// Детекция геометрических поворотов маршрута и дедупликация с узлами (§4.2a).
  List<GeomTurn> _detectGeomTurns(
    List<LatLong> route,
    List<double> cumulative,
    List<MapJunction> junctions,
  ) {
    final rawBends = _findRouteBends(
      route: route,
      cumulative: cumulative,
      minAngleDeg: AppConfig.geomTurnDeg,
    );
    if (rawBends.isEmpty) return const <GeomTurn>[];

    // Собираем s всех озвучиваемых узловых проходов (§4.2a)
    final List<double> voicedJunctionS = <double>[];
    for (final j in junctions) {
      for (final p in j.passes) {
        if (p.isManeuver && p.text.isNotEmpty) {
          voicedJunctionS.add(p.sOnRouteM);
        }
      }
    }

    final List<GeomTurn> result = <GeomTurn>[];
    for (final bend in rawBends) {
      final bool suppressedByJunction = voicedJunctionS.any(
        (js) => (js - bend.s).abs() <= AppConfig.geomTurnDedupM,
      );
      if (suppressedByJunction) continue;

      result.add(
        GeomTurn(
          index: result.length,
          sOnRouteM: bend.s,
          angleDeg: bend.angleDeg,
          text: RoadClassifier.formatClockDirection(bend.angleDeg),
        ),
      );
    }

    return result;
  }

  /// Аудит покрытия изломов > 30° озвучиваемыми якорями (§7.1).
  CoverageStats _buildCoverageStats(
    List<LatLong> route,
    List<double> cumulative,
    List<NavAnchor> anchors,
  ) {
    final bendsOver30 = _findRouteBends(
      route: route,
      cumulative: cumulative,
      minAngleDeg: 30.0,
    );
    if (bendsOver30.isEmpty) return CoverageStats.empty();

    final voicedAnchors = anchors.where((a) => a.isVoiced).toList();
    final List<CoverageBendItem> items = <CoverageBendItem>[];
    int covered = 0;

    for (final bend in bendsOver30) {
      final bool hasAnchor = voicedAnchors.any(
        (a) => (a.sOnRouteM - bend.s).abs() <= AppConfig.geomTurnDedupM,
      );
      if (hasAnchor) covered++;
      items.add(
        CoverageBendItem(
          sOnRouteM: bend.s,
          angleDeg: bend.angleDeg,
          hasVoicedAnchor: hasAnchor,
        ),
      );
    }

    return CoverageStats(
      totalBendsOver30Deg: bendsOver30.length,
      coveredBendsCount: covered,
      items: items,
    );
  }

  /// Поиск изломов полилинии с базой 15 м и не-максимум подавлением 15 м (§4.2a).
  List<({double s, double angleDeg})> _findRouteBends({
    required List<LatLong> route,
    required List<double> cumulative,
    required double minAngleDeg,
  }) {
    if (route.length < 3) return const <({double s, double angleDeg})>[];

    final double totalLengthM = cumulative.last;
    final bool applyEdgeSkip =
        totalLengthM >= 2.0 * AppConfig.geomTurnEdgeSkipM;

    final List<({double s, double angleDeg})> candidates =
        <({double s, double angleDeg})>[];

    for (int i = 1; i < route.length - 1; i++) {
      final double s = cumulative[i];
      if (applyEdgeSkip &&
          (s < AppConfig.geomTurnEdgeSkipM ||
              totalLengthM - s < AppConfig.geomTurnEdgeSkipM)) {
        continue;
      }

      final double inStartS = max(0.0, s - AppConfig.geomTurnBaseM);
      final double outEndS = min(totalLengthM, s + AppConfig.geomTurnBaseM);
      if (s - inStartS <= 0.0 || outEndS - s <= 0.0) continue;

      final LatLong pIn = _interpolateAtS(route, cumulative, inStartS);
      final LatLong pVertex = route[i];
      final LatLong pOut = _interpolateAtS(route, cumulative, outEndS);

      final double azIn = bearingDeg(pIn, pVertex);
      final double azOut = bearingDeg(pVertex, pOut);
      final double angle = normalizeAngle(azOut - azIn);

      if (angle.abs() >= minAngleDeg) {
        candidates.add((s: s, angleDeg: angle));
      }
    }

    if (candidates.isEmpty) return const <({double s, double angleDeg})>[];

    // Не-максимум подавление в пределах geomTurnBaseM (15 м) (§4.2a)
    final List<({double s, double angleDeg})> suppressed =
        <({double s, double angleDeg})>[];
    for (int i = 0; i < candidates.length; i++) {
      final curr = candidates[i];
      bool isLocalMax = true;
      for (int j = 0; j < candidates.length; j++) {
        if (i == j) continue;
        final other = candidates[j];
        if ((other.s - curr.s).abs() <= AppConfig.geomTurnBaseM) {
          if (other.angleDeg.abs() > curr.angleDeg.abs() ||
              (other.angleDeg.abs() == curr.angleDeg.abs() && other.s < curr.s)) {
            isLocalMax = false;
            break;
          }
        }
      }
      if (isLocalMax) {
        suppressed.add(curr);
      }
    }

    return suppressed;
  }


  /// Склейка фрагментов через границы тайлов до стабилизации (§7.2 п.2).
  List<_LogicalWay> _stitchFragments(
    List<RawWayFragment> fragments,
    List<String> warnings,
  ) {
    final List<_MutableWay> ways = fragments
        .where((f) => f.points.length >= 2 && f.microPoints.length >= 2)
        .map(
          (f) => _MutableWay(
            wayId: f.fragmentId,
            points: List<LatLong>.of(f.points),
            micros: List<MicroPoint>.of(f.microPoints),
            layer: f.layer,
            highway: f.highway,
            surface: f.surface,
            name: f.name,
            ref: f.ref,
          ),
        )
        .toList();

    bool mergedAny = true;
    int stitchCount = 0;

    while (mergedAny) {
      mergedAny = false;
      for (int i = 0; i < ways.length; i++) {
        final a = ways[i];
        if (a.removed) continue;

        for (int j = i + 1; j < ways.length; j++) {
          final b = ways[j];
          if (b.removed) continue;
          if (!_sameWayAttributes(a, b)) continue;

          final mergeResult = _tryMergeWays(a, b);
          if (mergeResult != null) {
            a.points = mergeResult.points;
            a.micros = mergeResult.micros;
            a.wayId = min(a.wayId, b.wayId);
            b.removed = true;
            mergedAny = true;
            stitchCount++;
            break;
          }
        }
      }
    }

    if (stitchCount > 0) {
      warnings.add('Выполнено склеек фрагментов ways: $stitchCount');
    }

    final result =
        ways
            .where((w) => !w.removed)
            .map(
              (w) => _LogicalWay(
                wayId: w.wayId,
                points: w.points,
                micros: w.micros,
                layer: w.layer,
                highway: w.highway,
                surface: w.surface,
                level: _classifyHighway(w.highway, warnings),
              ),
            )
            .toList()
          ..sort((a, b) => a.wayId.compareTo(b.wayId));

    return result;
  }

  bool _sameWayAttributes(_MutableWay a, _MutableWay b) {
    return a.layer == b.layer &&
        a.highway == b.highway &&
        a.surface == b.surface &&
        a.name == b.name &&
        a.ref == b.ref;
  }

  _MergedGeometry? _tryMergeWays(_MutableWay a, _MutableWay b) {
    final aStart = a.micros.first;
    final aEnd = a.micros.last;
    final bStart = b.micros.first;
    final bEnd = b.micros.last;
    // 1. a.end == b.start
    if (aEnd == bStart && aStart != bEnd) {
      if (_continuationAngleOk(a.points[a.points.length - 2], a.points.last, b.points[0], b.points[1])) {
        return _MergedGeometry(
          points: [...a.points, ...b.points.skip(1)],
          micros: [...a.micros, ...b.micros.skip(1)],
        );
      }
    }

    // 2. b.end == a.start
    if (bEnd == aStart && bStart != aEnd) {
      if (_continuationAngleOk(b.points[b.points.length - 2], b.points.last, a.points[0], a.points[1])) {
        return _MergedGeometry(
          points: [...b.points, ...a.points.skip(1)],
          micros: [...b.micros, ...a.micros.skip(1)],
        );
      }
    }

    // 3. a.end == b.end (разворачиваем b)
    if (aEnd == bEnd && aStart != bStart) {
      final bPtsRev = b.points.reversed.toList();
      final bMicRev = b.micros.reversed.toList();
      if (_continuationAngleOk(a.points[a.points.length - 2], a.points.last, bPtsRev[0], bPtsRev[1])) {
        return _MergedGeometry(
          points: [...a.points, ...bPtsRev.skip(1)],
          micros: [...a.micros, ...bMicRev.skip(1)],
        );
      }
    }

    // 4. a.start == b.start (разворачиваем b)
    if (aStart == bStart && aEnd != bEnd) {
      final bPtsRev = b.points.reversed.toList();
      final bMicRev = b.micros.reversed.toList();
      if (_continuationAngleOk(bPtsRev[bPtsRev.length - 2], bPtsRev.last, a.points[0], a.points[1])) {
        return _MergedGeometry(
          points: [...bPtsRev, ...a.points.skip(1)],
          micros: [...bMicRev, ...a.micros.skip(1)],
        );
      }
    }

    return null;
  }

  bool _continuationAngleOk(LatLong p1, LatLong p2, LatLong p3, LatLong p4) {
    final az1 = bearingDeg(p1, p2);
    final az2 = bearingDeg(p3, p4);
    return normalizeAngle(az2 - az1).abs() <= AppConfig.stitchAngleDeg;
  }

  /// Индекс узлов, фильтрация по layer и кластеризация в рукава (§7.2 п.3–7).
  List<_RawNode> _buildNodes(List<_LogicalWay> ways, List<String> warnings) {
    final Map<MicroPoint, List<_NodeOccurrence>> index = {};

    for (final way in ways) {
      for (int vIdx = 0; vIdx < way.micros.length; vIdx++) {
        final key = way.micros[vIdx];
        // В Mapsforge уровень земли закодирован как layer = 5 (0..10).
        // Концевые точки моста/тоннеля (layer != 5) физически примыкают к сети уровня земли (layer = 5),
        // а промежуточные точки остаются на своём layer, чтобы эстакада не пересекала дорогу под ней.
        final bool isBridgeEndpoint =
            way.layer != 5 && (vIdx == 0 || vIdx == way.micros.length - 1);
        final int effectiveLayer = isBridgeEndpoint ? 5 : way.layer;
        index
            .putIfAbsent(key, () => [])
            .add(
              _NodeOccurrence(
                way: way,
                vertexIndex: vIdx,
                layer: effectiveLayer,
              ),
            );
      }
    }

    final List<_RawNode> nodes = [];

    for (final entry in index.entries) {
      final allOccurrences = entry.value;
      if (allOccurrences.length < 2) continue;

      // Разделение по layer (§7.2 п.4)
      final Map<int, List<_NodeOccurrence>> byLayer = {};
      for (final occ in allOccurrences) {
        byLayer.putIfAbsent(occ.layer, () => <_NodeOccurrence>[]).add(occ);
      }

      if (byLayer.length > 1) {
        warnings.add(
          'Координата ${entry.key} содержит вхождения с разными layer: ${byLayer.keys.toList()}',
        );
      }

      for (final layerEntry in byLayer.entries) {
        final occs = layerEntry.value;
        if (occs.length < 2) continue;

        final nodeCoord = occs.first.way.points[occs.first.vertexIndex];
        final List<_HalfSegment> halfSegments = [];

        for (final occ in occs) {
          final pts = occ.way.points;
          final idx = occ.vertexIndex;

          // Направление назад (к idx - 1)
          if (idx > 0) {
            final chord = _computeChordFromVertex(pts, idx, -1);
            if (chord != null && chord.baseM >= AppConfig.armMinBaseM) {
              halfSegments.add(
                _HalfSegment(
                  way: occ.way,
                  azimuthDeg: chord.azimuthDeg,
                  baseM: chord.baseM,
                ),
              );
            }
          }

          // Направление вперёд (к idx + 1)
          if (idx < pts.length - 1) {
            final chord = _computeChordFromVertex(pts, idx, 1);
            if (chord != null && chord.baseM >= AppConfig.armMinBaseM) {
              halfSegments.add(
                _HalfSegment(
                  way: occ.way,
                  azimuthDeg: chord.azimuthDeg,
                  baseM: chord.baseM,
                ),
              );
            }
          }
        }

        if (halfSegments.length < 3) continue;

        final clusters = _clusterHalfSegments(halfSegments, warnings);
        if (clusters.length < 3) continue;

        final incidentWays = <int, _LogicalWay>{};
        for (final occ in occs) {
          incidentWays[occ.way.wayId] = occ.way;
        }

        nodes.add(
          _RawNode(
            latLong: nodeCoord,
            microKey: entry.key,
            arms: clusters.map((c) => c.branch).toList(),
            armHalfSegments: clusters.map((c) => c.members).toList(),
            incidentWays: incidentWays.values.toList(),
          ),
        );
      }
    }

    return nodes;
  }

  _ChordResult? _computeChordFromVertex(
    List<LatLong> points,
    int startIdx,
    int step,
  ) {
    final origin = points[startIdx];
    double accM = 0.0;
    int curr = startIdx;

    while (curr + step >= 0 && curr + step < points.length) {
      final next = curr + step;
      final segLen = distanceMeters(points[curr], points[next]);
      if (accM + segLen >= AppConfig.matchAzimuthWindowM) {
        final remain = AppConfig.matchAzimuthWindowM - accM;
        final t = segLen > 0 ? (remain / segLen).clamp(0.0, 1.0) : 0.0;
        final targetLat =
            points[curr].latitude +
            (points[next].latitude - points[curr].latitude) * t;
        final targetLon =
            points[curr].longitude +
            (points[next].longitude - points[curr].longitude) * t;
        final target = LatLong(targetLat, targetLon);
        return _ChordResult(
          azimuthDeg: bearingDeg(origin, target),
          baseM: AppConfig.matchAzimuthWindowM,
        );
      }
      accM += segLen;
      curr = next;
    }
    if (accM <= 0.0) return null;
    return _ChordResult(
      azimuthDeg: bearingDeg(origin, points[curr]),
      baseM: accM,
    );
  }

  /// Кластеризация полусегментов в рукава по угловым разрывам > 10° (§7.2 п.6).
  List<_ArmCluster> _clusterHalfSegments(
    List<_HalfSegment> segments,
    List<String> warnings,
  ) {
    final sorted = List<_HalfSegment>.of(segments)
      ..sort((a, b) => a.azimuthDeg.compareTo(b.azimuthDeg));
    final int n = sorted.length;
    final List<int> splitIndices = <int>[];
    for (int i = 0; i < n; i++) {
      final curr = sorted[i].azimuthDeg;
      final next = sorted[(i + 1) % n].azimuthDeg;
      final gap = (i + 1 < n) ? (next - curr) : (next + 360.0 - curr);
      if (gap > AppConfig.armMergeDeg) {
        splitIndices.add((i + 1) % n);
      }
    }
    // Если все углы укладываются в 10° по кругу — один кластер
    if (splitIndices.isEmpty) {
      return [_buildArmCluster(sorted, warnings)];
    }
    final List<_ArmCluster> clusters = [];
    final int startOffset = splitIndices.first;
    final List<_HalfSegment> rotated = [
      ...sorted.sublist(startOffset),
      ...sorted.sublist(0, startOffset),
    ];
    List<_HalfSegment> currentGroup = [rotated.first];
    for (int i = 1; i < rotated.length; i++) {
      double gap = rotated[i].azimuthDeg - rotated[i - 1].azimuthDeg;
      if (gap < 0) gap += 360.0;
      if (gap > AppConfig.armMergeDeg) {
        clusters.add(_buildArmCluster(currentGroup, warnings));
        currentGroup = [rotated[i]];
      } else {
        currentGroup.add(rotated[i]);
      }
    }
    clusters.add(_buildArmCluster(currentGroup, warnings));
    return clusters;
  }

  _ArmCluster _buildArmCluster(List<_HalfSegment> members, List<String> warnings) {
    // Представитель с самой длинной базой (тай-брейк — меньший wayId)
    members.sort((a, b) {
      final cmpBase = b.baseM.compareTo(a.baseM);
      if (cmpBase != 0) return cmpBase;
      return a.way.wayId.compareTo(b.way.wayId);
    });
    final representative = members.first;
    final memberIds = members.map((m) => m.way.wayId).toSet().toList()..sort();
    RoadLevel bestLevel = members.first.way.level;
    final Set<RoadLevel> distinctLevels = <RoadLevel>{};
    for (final m in members) {
      distinctLevels.add(m.way.level);
      if (m.way.level.index < bestLevel.index) {
        bestLevel = m.way.level;
      }
    }
    if (distinctLevels.length > 1) {
      warnings.add(
        'Рукав wayId=${memberIds.first} объединил разноуровневые дороги: $distinctLevels',
      );
    }
    return _ArmCluster(
      branch: MapBranch(
        wayId: memberIds.first,
        memberWayIds: memberIds,
        azimuthDeg: representative.azimuthDeg,
        highway: representative.way.highway,
        surface: representative.way.surface,
        level: bestLevel,
      ),
      members: members,
    );
  }

  /// Поиск проходов узлов вдоль маршрута и матчинг wayIn/wayOut (§4.2, §7.4).
  List<MapJunction> _matchJunctionPasses(
    List<LatLong> route,
    List<double> cumulative,
    List<_LogicalWay> ways,
    List<_RawNode> nodes,
  ) {
    final double totalLengthM = cumulative.last;
    final List<_JunctionWithFirstS> matchedJunctions = <_JunctionWithFirstS>[];
    for (final node in nodes) {
      final passSList = _findNodePassesOnRoute(node.latLong, route, cumulative);
      if (passSList.isEmpty) continue;
      final List<JunctionPass> passes = <JunctionPass>[];
      for (int pIdx = 0; pIdx < passSList.length; pIdx++) {
        final sPass = passSList[pIdx];
        final pass = _matchSinglePass(
          passIndex: passes.length,
          sPass: sPass,
          totalLengthM: totalLengthM,
          route: route,
          cumulative: cumulative,
          node: node,
        );
        if (pass != null) {
          passes.add(pass);
        }
      }
      if (passes.isEmpty) continue;
      matchedJunctions.add(
        _JunctionWithFirstS(
          firstS: passes.first.sOnRouteM,
          node: node,
          passes: passes,
        ),
      );
    }
    matchedJunctions.sort((a, b) => a.firstS.compareTo(b.firstS));
    final List<MapJunction> result = <MapJunction>[];
    for (int i = 0; i < matchedJunctions.length; i++) {
      final item = matchedJunctions[i];
      result.add(
        MapJunction(
          latLong: item.node.latLong,
          index: i,
          degree: item.node.arms.length,
          arms: item.node.arms,
          passes: item.passes,
        ),
      );
    }
    return result;
  }

  /// Поиск всех проходов узла (≤ 15 м от маршрута, разделение > 50 м) (§7.4).
  List<double> _findNodePassesOnRoute(
    LatLong nodeCoord,
    List<LatLong> route,
    List<double> cumulative,
  ) {
    final List<({double s, double dist})> candidates = <({double s, double dist})>[];
    for (int i = 0; i < route.length - 1; i++) {
      final proj = projectPointOnSegment(nodeCoord, route[i], route[i + 1]);
      if (proj.distanceM <= AppConfig.nodeToRouteMaxM) {
        final s = cumulative[i] + distanceMeters(route[i], proj.point);
        candidates.add((s: s, dist: proj.distanceM));
      }
    }
    if (candidates.isEmpty) return const <double>[];
    candidates.sort((a, b) => a.s.compareTo(b.s));
    final List<double> passes = <double>[];
    double clusterBestS = candidates.first.s;
    double clusterBestDist = candidates.first.dist;
    for (int i = 1; i < candidates.length; i++) {
      final c = candidates[i];
      if (c.s - clusterBestS > AppConfig.passSeparationM) {
        passes.add(clusterBestS);
        clusterBestS = c.s;
        clusterBestDist = c.dist;
      } else if (c.dist < clusterBestDist) {
        clusterBestS = c.s;
        clusterBestDist = c.dist;
      }
    }
    passes.add(clusterBestS);
    return passes;
  }

  /// Сопоставление одного прохода узла с входным и выходным way (§4.2 п.1–5).
  JunctionPass? _matchSinglePass({
    required int passIndex,
    required double sPass,
    required double totalLengthM,
    required List<LatLong> route,
    required List<double> cumulative,
    required _RawNode node,
  }) {
    final double inStart = max(0.0, sPass - AppConfig.matchWindowM);
    final double outEnd = min(totalLengthM, sPass + AppConfig.matchWindowM);
    // Минимум 10 м до и после узла (§4.2 п.1)
    if (sPass - inStart < AppConfig.minAzimuthWindowM ||
        outEnd - sPass < AppConfig.minAzimuthWindowM) {
      return null;
    }
    final inSamples = _resampleRouteWindow(route, cumulative, inStart, sPass);
    final outSamples = _resampleRouteWindow(route, cumulative, sPass, outEnd);
    if (inSamples.length < 2 || outSamples.length < 2) return null;
    final double inAzimuth = bearingDeg(inSamples.first, inSamples.last);
    final double outAzimuth = bearingDeg(outSamples.first, outSamples.last);
    final inMatch = _matchSamplesToIncidentWay(
      samples: inSamples,
      expectedArmAzimuth: (inAzimuth + 180.0) % 360.0,
      node: node,
    );
    final outMatch = _matchSamplesToIncidentWay(
      samples: outSamples,
      expectedArmAzimuth: outAzimuth,
      node: node,
    );
    if (inMatch == null || outMatch == null) return null;
    final List<int> branchArmIndices = <int>[];
    for (int armIdx = 0; armIdx < node.arms.length; armIdx++) {
      if (armIdx != inMatch.armIndex && armIdx != outMatch.armIndex) {
        branchArmIndices.add(armIdx);
      }
    }
    final eval = RoadClassifier.evaluatePass(
      arms: node.arms,
      wayInArmIndex: inMatch.armIndex,
      wayOutArmIndex: outMatch.armIndex,
      wayInWayId: inMatch.way.wayId,
      wayOutWayId: outMatch.way.wayId,
      branchArmIndices: branchArmIndices,
    );
    return JunctionPass(
      passIndex: passIndex,
      sOnRouteM: sPass,
      wayInArmIndex: inMatch.armIndex,
      wayOutArmIndex: outMatch.armIndex,
      wayInWayId: inMatch.way.wayId,
      wayOutWayId: outMatch.way.wayId,
      wayInLevel: inMatch.way.level,
      wayInSurface: inMatch.way.surface,
      branchArmIndices: branchArmIndices,
      text: eval.text,
      isManeuver: eval.isManeuver,
    );
  }

  List<LatLong> _resampleRouteWindow(
    List<LatLong> route,
    List<double> cumulative,
    double fromS,
    double toS,
  ) {
    if (toS <= fromS) return const <LatLong>[];
    final List<LatLong> samples = <LatLong>[];
    double s = fromS;
    while (s < toS) {
      samples.add(_interpolateAtS(route, cumulative, s));
      s += AppConfig.matchResampleM;
    }
    samples.add(_interpolateAtS(route, cumulative, toS));
    return samples;
  }

  LatLong _interpolateAtS(
    List<LatLong> route,
    List<double> cumulative,
    double targetS,
  ) {
    if (targetS <= 0.0) return route.first;
    if (targetS >= cumulative.last) return route.last;
    for (int i = 0; i < cumulative.length - 1; i++) {
      final s0 = cumulative[i];
      final s1 = cumulative[i + 1];
      if (targetS >= s0 && targetS <= s1) {
        final len = s1 - s0;
        final t = len > 0 ? ((targetS - s0) / len).clamp(0.0, 1.0) : 0.0;
        final lat =
            route[i].latitude + (route[i + 1].latitude - route[i].latitude) * t;
        final lon =
            route[i].longitude +
            (route[i + 1].longitude - route[i].longitude) * t;
        return LatLong(lat, lon);
      }
    }
    return route.last;
  }

  _WayArmMatch? _matchSamplesToIncidentWay({
    required List<LatLong> samples,
    required double expectedArmAzimuth,
    required _RawNode node,
  }) {
    _WayArmMatch? best;
    for (final way in node.incidentWays) {
      // Находим лучший рукав для этого way по углу (§4.2 п.5)
      int bestArmIdx = -1;
      double bestAngleDiff = double.infinity;
      for (int armIdx = 0; armIdx < node.arms.length; armIdx++) {
        final arm = node.arms[armIdx];
        if (!arm.memberWayIds.contains(way.wayId)) continue;
        final diff = normalizeAngle(arm.azimuthDeg - expectedArmAzimuth).abs();
        if (diff < bestAngleDiff) {
          bestAngleDiff = diff;
          bestArmIdx = armIdx;
        }
      }
      if (bestArmIdx < 0 || bestAngleDiff > AppConfig.matchAngleDeg) continue;
      final maxDist = _maxDistanceToPolyline(samples, way.points);
      if (maxDist > AppConfig.matchDistM) continue;
      if (best == null ||
          maxDist < best.maxDistM ||
          (maxDist == best.maxDistM && way.wayId < best.way.wayId)) {
        best = _WayArmMatch(way: way, armIndex: bestArmIdx, maxDistM: maxDist);
      }
    }
    return best;
  }

  double _maxDistanceToPolyline(List<LatLong> samples, List<LatLong> polyline) {
    double maxDist = 0.0;
    for (final sample in samples) {
      double minSegDist = double.infinity;
      for (int i = 0; i < polyline.length - 1; i++) {
        final d = projectPointOnSegment(
          sample,
          polyline[i],
          polyline[i + 1],
        ).distanceM;
        if (d < minSegDist) {
          minSegDist = d;
        }
      }
      if (minSegDist > maxDist) {
        maxDist = minSegDist;
      }
    }
    return maxDist;
  }

  /// Базовая классификация highway (§5.1).
  RoadLevel _classifyHighway(String? highway, List<String> warnings) {
    switch (highway) {
      case 'motorway':
      case 'trunk':
        return RoadLevel.l1;
      case 'primary':
      case 'secondary':
      case 'motorway_link':
      case 'trunk_link':
        return RoadLevel.l2;
      case 'tertiary':
      case 'unclassified':
      case 'primary_link':
      case 'secondary_link':
      case 'road':
        return RoadLevel.l3;
      case 'residential':
      case 'living_street':
      case 'service':
      case 'tertiary_link':
      case 'busway':
        return RoadLevel.l4;
      case 'track':
      case 'bridleway':
        return RoadLevel.l5;
      case 'path':
      case 'footway':
      case 'pedestrian':
      case 'steps':
      case 'cycleway':
      case 'via_ferrata':
        return RoadLevel.l6;
      default:
        warnings.add('Неизвестный highway=$highway, применён fallback L5');
        return RoadLevel.l5;
    }
  }
}

class _MutableWay {
  int wayId;
  List<LatLong> points;
  List<MicroPoint> micros;
  final int layer;
  final String? highway;
  final String? surface;
  final String? name;
  final String? ref;
  bool removed = false;
  _MutableWay({
    required this.wayId,
    required this.points,
    required this.micros,
    required this.layer,
    required this.highway,
    required this.surface,
    required this.name,
    required this.ref,
  });
}

class _MergedGeometry {
  final List<LatLong> points;
  final List<MicroPoint> micros;
  const _MergedGeometry({required this.points, required this.micros});
}

class _LogicalWay {
  final int wayId;
  final List<LatLong> points;
  final List<MicroPoint> micros;
  final int layer;
  final String? highway;
  final String? surface;
  final RoadLevel level;
  const _LogicalWay({
    required this.wayId,
    required this.points,
    required this.micros,
    required this.layer,
    required this.highway,
    required this.surface,
    required this.level,
  });
}

class _NodeOccurrence {
  final _LogicalWay way;
  final int vertexIndex;
  final int layer;
  const _NodeOccurrence({
    required this.way,
    required this.vertexIndex,
    required this.layer,
  });
}

class _HalfSegment {
  final _LogicalWay way;
  final double azimuthDeg;
  final double baseM;
  const _HalfSegment({
    required this.way,
    required this.azimuthDeg,
    required this.baseM,
  });
}

class _ChordResult {
  final double azimuthDeg;
  final double baseM;
  const _ChordResult({required this.azimuthDeg, required this.baseM});
}

class _ArmCluster {
  final MapBranch branch;
  final List<_HalfSegment> members;
  const _ArmCluster({required this.branch, required this.members});
}

class _RawNode {
  final LatLong latLong;
  final MicroPoint microKey;
  final List<MapBranch> arms;
  final List<List<_HalfSegment>> armHalfSegments;
  final List<_LogicalWay> incidentWays;
  const _RawNode({
    required this.latLong,
    required this.microKey,
    required this.arms,
    required this.armHalfSegments,
    required this.incidentWays,
  });
}

class _JunctionWithFirstS {
  final double firstS;
  final _RawNode node;
  final List<JunctionPass> passes;
  const _JunctionWithFirstS({
    required this.firstS,
    required this.node,
    required this.passes,
  });
}

class _WayArmMatch {
  final _LogicalWay way;
  final int armIndex;
  final double maxDistM;
  const _WayArmMatch({
    required this.way,
    required this.armIndex,
    required this.maxDistM,
  });
}
