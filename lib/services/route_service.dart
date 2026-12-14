// RouteService — геометрия маршрута.
// Хранит точки маршрута, умеет проецировать GPS-точку на маршрут
// и возвращать накопленное расстояние sOnRouteM.

import 'package:mapsforge_flutter_core/model.dart';
import '../utils/geo.dart';

class RouteService {
  List<LatLong> _points = [];
  List<double> _cumulative = [];
  bool _loaded = false;

  bool get isLoaded => _loaded;
  List<LatLong> get points => List.unmodifiable(_points);
  List<double> get cumulative => List.unmodifiable(_cumulative);
  double get totalLengthM => _cumulative.isEmpty ? 0.0 : _cumulative.last;

  /// Загружает маршрут из списка координат.
  /// Возвращает false, если точек меньше двух.
  bool load(List<LatLong> rawPoints) {
    if (rawPoints.length < 2) {
      _loaded = false;
      return false;
    }

    _points = List.from(rawPoints);
    _cumulative = List.filled(_points.length, 0.0);

    double total = 0.0;
    _cumulative[0] = 0.0;
    for (int i = 1; i < _points.length; i++) {
      total += distanceMeters(_points[i - 1], _points[i]);
      _cumulative[i] = total;
    }

    _loaded = true;
    return true;
  }

  /// Проецирует точку на маршрут (глобально по всем сегментам).
  ProjectionResult? projectOnRoute(LatLong point) {
    if (!_loaded) return null;
    return _projectInSegmentRange(point, 0, _points.length - 2);
  }

  /// Липкая проекция в окне [centerS - windowHalfM, centerS + windowHalfM] с учётом курса (§4.3).
  ProjectionResult? projectInWindow(
    LatLong point, {
    required double centerS,
    required double windowHalfM,
    double? courseDeg,
  }) {
    if (!_loaded) return null;

    final double minS = centerS - windowHalfM;
    final double maxS = centerS + windowHalfM;

    int startSeg = -1;
    int endSeg = -1;

    for (int i = 0; i < _points.length - 1; i++) {
      final double segStartS = _cumulative[i];
      final double segEndS = _cumulative[i + 1];
      if (segEndS >= minS && segStartS <= maxS) {
        if (startSeg < 0) startSeg = i;
        endSeg = i;
      }
    }

    if (startSeg < 0 || endSeg < startSeg) {
      return projectOnRoute(point);
    }

    return _projectInSegmentRange(
      point,
      startSeg,
      endSeg,
      courseDeg: courseDeg,
    );
  }

  /// Возвращает локальные минимумы расстояния до маршрута, отсортированные по дистанции (§4.3).
  List<ProjectionResult> projectCandidates(LatLong point) {
    if (!_loaded) return const <ProjectionResult>[];

    final List<ProjectionResult> segProjections = <ProjectionResult>[];
    for (int i = 0; i < _points.length - 1; i++) {
      final proj = projectPointOnSegment(point, _points[i], _points[i + 1]);
      final s = _cumulative[i] + distanceMeters(_points[i], proj.point);
      segProjections.add(
        ProjectionResult(
          sOnRouteM: s,
          distanceToRouteM: proj.distanceM,
          projectedLat: proj.point.latitude,
          projectedLon: proj.point.longitude,
        ),
      );
    }

    if (segProjections.isEmpty) return const <ProjectionResult>[];
    if (segProjections.length == 1) return segProjections;

    final List<ProjectionResult> localMinima = <ProjectionResult>[];
    for (int i = 0; i < segProjections.length; i++) {
      final double currD = segProjections[i].distanceToRouteM;
      final double prevD =
          i > 0 ? segProjections[i - 1].distanceToRouteM : double.infinity;
      final double nextD = i + 1 < segProjections.length
          ? segProjections[i + 1].distanceToRouteM
          : double.infinity;

      if (currD <= prevD && currD < nextD) {
        localMinima.add(segProjections[i]);
      } else if (i == segProjections.length - 1 && currD <= prevD) {
        localMinima.add(segProjections[i]);
      }
    }

    localMinima.sort((a, b) => a.distanceToRouteM.compareTo(b.distanceToRouteM));
    return localMinima;
  }

  ProjectionResult? _projectInSegmentRange(
    LatLong point,
    int firstSegment,
    int lastSegment, {
    double? courseDeg,
  }) {
    double bestScore = double.infinity;
    double bestDist = double.infinity;
    int bestSegment = -1;
    LatLong? bestProjection;

    for (int i = firstSegment; i <= lastSegment; i++) {
      final proj = projectPointOnSegment(point, _points[i], _points[i + 1]);
      double penalty = 0.0;
      if (courseDeg != null) {
        final segBearing = bearingDeg(_points[i], _points[i + 1]);
        final diff = normalizeAngle(segBearing - courseDeg).abs();
        // Штрафуем встречную ветку петли, чтобы не перепрыгнуть на неё до разворота
        if (diff > 110.0) {
          penalty = 60.0;
        }
      }
      final score = proj.distanceM + penalty;
      if (score < bestScore) {
        bestScore = score;
        bestDist = proj.distanceM;
        bestSegment = i;
        bestProjection = proj.point;
      }
    }

    if (bestSegment < 0 || bestProjection == null) return null;

    final segmentStart = _points[bestSegment];
    final sOnRoute =
        _cumulative[bestSegment] + distanceMeters(segmentStart, bestProjection);

    return ProjectionResult(
      sOnRouteM: sOnRoute,
      distanceToRouteM: bestDist,
      projectedLat: bestProjection.latitude,
      projectedLon: bestProjection.longitude,
    );
  }
}

/// Результат проекции точки на маршрут.
class ProjectionResult {
  final double sOnRouteM;
  final double distanceToRouteM;
  final double projectedLat;
  final double projectedLon;

  ProjectionResult({
    required this.sOnRouteM,
    required this.distanceToRouteM,
    required this.projectedLat,
    required this.projectedLon,
  });
}
