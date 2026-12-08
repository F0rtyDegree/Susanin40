import 'package:mapsforge_flutter_core/model.dart';

/// Точка в целых микроградусах (точность формата mapsforge, §7.2).
typedef MicroPoint = (int latMicro, int lonMicro);

/// Сырой фрагмент дороги из тайла карты или синтетической сети (§7.2).
class RawWayFragment {
  final int fragmentId;
  final List<LatLong> points;
  final List<MicroPoint> microPoints;
  final int layer;
  final String? highway;
  final String? surface;
  final String? name;
  final String? ref;

  const RawWayFragment({
    required this.fragmentId,
    required this.points,
    required this.microPoints,
    required this.layer,
    this.highway,
    this.surface,
    this.name,
    this.ref,
  });

  factory RawWayFragment.fromLatLongs({
    required int fragmentId,
    required List<LatLong> points,
    int layer = 5,
    String? highway,
    String? surface,
    String? name,
    String? ref,
  }) {
    final micros = points
        .map((p) => ((p.latitude * 1000000).round(), (p.longitude * 1000000).round()))
        .toList(growable: false);
    return RawWayFragment(
      fragmentId: fragmentId,
      points: points,
      microPoints: micros,
      layer: layer,
      highway: highway,
      surface: surface,
      name: name,
      ref: ref,
    );
  }
}

/// Абстрактный источник фрагментов дорожной сети вдоль маршрута (§8 T17).
abstract class RoadNetworkRepository {
  Future<List<RawWayFragment>> getWaysAlongPolyline(
    List<LatLong> polyline, {
    double bufferM = 50.0,
  });
}

/// Реализация репозитория в памяти для юнит-тестов (§8 T17).
class InMemoryRoadNetworkRepository implements RoadNetworkRepository {
  final List<RawWayFragment> fragments;

  const InMemoryRoadNetworkRepository(this.fragments);

  @override
  Future<List<RawWayFragment>> getWaysAlongPolyline(
    List<LatLong> polyline, {
    double bufferM = 50.0,
  }) async {
    return fragments;
  }
}
