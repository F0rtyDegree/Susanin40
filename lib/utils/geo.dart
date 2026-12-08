import 'dart:math';
import 'package:mapsforge_flutter_core/model.dart';

const double _earthRadiusM = 6371000.0;

double toRadians(double deg) => deg * pi / 180.0;

/// Расстояние по формуле гаверсинусов в метрах.
double distanceMeters(LatLong a, LatLong b) {
  final dLat = toRadians(b.latitude - a.latitude);
  final dLon = toRadians(b.longitude - a.longitude);
  final rLat1 = toRadians(a.latitude);
  final rLat2 = toRadians(b.latitude);

  final h = sin(dLat / 2) * sin(dLat / 2) +
      sin(dLon / 2) * sin(dLon / 2) * cos(rLat1) * cos(rLat2);
  return _earthRadiusM * 2 * atan2(sqrt(h), sqrt(1 - h));
}

/// Начальный азимут от точки [a] к точке [b] в градусах [0, 360).
double bearingDeg(LatLong a, LatLong b) {
  final lat1 = toRadians(a.latitude);
  final lat2 = toRadians(b.latitude);
  final dLon = toRadians(b.longitude - a.longitude);
  final y = sin(dLon) * cos(lat2);
  final x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon);
  final bearing = atan2(y, x) * 180.0 / pi;
  return (bearing + 360.0) % 360.0;
}

/// Нормализует угол в диапазон [-180, 180).
double normalizeAngle(double deg) {
  return (deg + 540.0) % 360.0 - 180.0;
}

/// Результат проекции точки на отрезок [start] — [end].
class SegmentProjection {
  final LatLong point;
  final double distanceM;
  final double t;

  const SegmentProjection({
    required this.point,
    required this.distanceM,
    required this.t,
  });
}

/// Проецирует точку [p] на отрезок [start] — [end] в локальных декартовых координатах.
SegmentProjection projectPointOnSegment(LatLong p, LatLong start, LatLong end) {
  final cosLat = cos(toRadians((start.latitude + end.latitude) / 2));
  final sx = start.longitude * cosLat;
  final sy = start.latitude;
  final ex = end.longitude * cosLat;
  final ey = end.latitude;
  final px = p.longitude * cosLat;
  final py = p.latitude;

  final dx = ex - sx;
  final dy = ey - sy;
  final lenSq = dx * dx + dy * dy;

  double t = 0.0;
  if (lenSq > 0) {
    t = ((px - sx) * dx + (py - sy) * dy) / lenSq;
    t = t.clamp(0.0, 1.0);
  }

  final projLon = (sx + t * dx) / cosLat;
  final projLat = sy + t * dy;
  final projection = LatLong(projLat, projLon);

  return SegmentProjection(
    point: projection,
    distanceM: distanceMeters(p, projection),
    t: t,
  );
}
