import 'package:mapsforge_flutter_core/model.dart';
import '../utils/geo.dart';

/// Упрощение плотного GPX-маршрута по алгоритму Дугласа–Пекера в метрах (§7.5).
class RouteSimplifier {
  const RouteSimplifier._();

  /// Проверяет, требуется ли упрощение маршрута (точек > 500 или средний шаг < 5 м).
  static bool shouldSimplify(
    List<LatLong> points, {
    int maxPoints = 500,
    double minAvgStepM = 5.0,
  }) {
    if (points.length <= 2) return false;
    if (points.length > maxPoints) return true;

    double totalLengthM = 0.0;
    for (int i = 1; i < points.length; i++) {
      totalLengthM += distanceMeters(points[i - 1], points[i]);
    }
    final double avgStepM = totalLengthM / (points.length - 1);
    return avgStepM < minAvgStepM;
  }

  /// Упрощает полилинию по алгоритму Дугласа–Пекера с допуском [toleranceM] метров.
  static List<LatLong> simplify(
    List<LatLong> points, {
    double toleranceM = 5.0,
  }) {
    if (points.length <= 2 || toleranceM <= 0.0) {
      return List<LatLong>.of(points);
    }

    final List<bool> keep = List<bool>.filled(points.length, false);
    keep[0] = true;
    keep[points.length - 1] = true;

    _douglasPeucker(points, 0, points.length - 1, toleranceM, keep);

    final List<LatLong> result = <LatLong>[];
    for (int i = 0; i < points.length; i++) {
      if (keep[i]) {
        result.add(points[i]);
      }
    }
    return result;
  }

  static void _douglasPeucker(
    List<LatLong> points,
    int firstIdx,
    int lastIdx,
    double toleranceM,
    List<bool> keep,
  ) {
    if (lastIdx <= firstIdx + 1) return;

    double maxDist = -1.0;
    int maxIdx = -1;

    final LatLong start = points[firstIdx];
    final LatLong end = points[lastIdx];

    for (int i = firstIdx + 1; i < lastIdx; i++) {
      final double d = projectPointOnSegment(points[i], start, end).distanceM;
      if (d > maxDist) {
        maxDist = d;
        maxIdx = i;
      }
    }

    if (maxIdx > firstIdx && maxDist > toleranceM) {
      keep[maxIdx] = true;
      _douglasPeucker(points, firstIdx, maxIdx, toleranceM, keep);
      _douglasPeucker(points, maxIdx, lastIdx, toleranceM, keep);
    }
  }
}
