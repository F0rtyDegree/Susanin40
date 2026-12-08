import 'dart:collection';
import 'dart:math';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:mapsforge_flutter_core/projection.dart';
import 'package:mapsforge_flutter_mapfile/mapfile.dart';
import '../config/app_config.dart';
import '../utils/geo.dart';
import 'road_network_repository.dart';

/// Реализация репозитория поверх бинарного файла mapsforge (.map) (§7.2, §7.3).
class MapsforgeRoadNetworkRepository implements RoadNetworkRepository {
  static const Set<String> _excludedHighways = {
    'construction',
    'proposed',
    'raceway',
    'escape',
    'platform',
    'corridor',
    'elevator',
  };

  final Mapfile _mapFile;
  final LinkedHashMap<(int, int), List<Way>> _tileCache = LinkedHashMap();

  MapsforgeRoadNetworkRepository(this._mapFile);

  @override
  Future<List<RawWayFragment>> getWaysAlongPolyline(
    List<LatLong> polyline, {
    double bufferM = MapConfig.bboxBufferM,
  }) async {
    if (polyline.isEmpty) return const [];

    final tiles = _tilesForPolyline(polyline, bufferM);
    // Детерминированный порядок обхода тайлов row-major (§7.2 п.1)
    final sortedTiles = tiles.toList()
      ..sort((a, b) {
        final cmpY = a.tileY.compareTo(b.tileY);
        return cmpY != 0 ? cmpY : a.tileX.compareTo(b.tileX);
      });

    final List<RawWayFragment> result = [];
    int tileOrderIndex = 0;

    for (final tile in sortedTiles) {
      final ways = await _readTileCached(tile);
      for (int wayOffset = 0; wayOffset < ways.length; wayOffset++) {
        final way = ways[wayOffset];
        final hw = way.tags.getTag('highway');
        if (hw == null || _excludedHighways.contains(hw)) continue;

        if (!_wayIntersectsPolylineBuffer(way, polyline, bufferM)) continue;

        final surf = way.tags.getTag('surface');
        final name = way.tags.getTag('name');
        final ref = way.tags.getTag('ref');

        for (int segIdx = 0; segIdx < way.latLongs.length; segIdx++) {
          final segment = way.latLongs[segIdx];
          if (segment.length < 2) continue;

          // Уникальный детерминированный идентификатор фрагмента
          final fragmentId = (tileOrderIndex << 20) | (wayOffset << 4) | (segIdx & 0xF);
          final latLongPoints = segment
              .map((p) => LatLong(p.latitude, p.longitude))
              .toList(growable: false);
          result.add(
            RawWayFragment.fromLatLongs(
              fragmentId: fragmentId,
              points: latLongPoints,
              layer: way.layer,
              highway: hw,
              surface: surf,
              name: name,
              ref: ref,
            ),
          );
        }
      }
      tileOrderIndex++;
    }

    return result;
  }

  Future<List<Way>> _readTileCached(Tile tile) async {
    final key = (tile.tileX, tile.tileY);
    final cached = _tileCache.remove(key);
    if (cached != null) {
      _tileCache[key] = cached;
      return cached;
    }

    final bundle = await _mapFile.readMapDataSingle(tile);
    final ways = bundle.ways;

    if (_tileCache.length >= MapConfig.tileCacheSize) {
      _tileCache.remove(_tileCache.keys.first);
    }
    _tileCache[key] = ways;
    return ways;
  }

  Set<Tile> _tilesForPolyline(List<LatLong> polyline, double bufferM) {
    final proj = MercatorProjection.fromZoomlevel(MapConfig.zoom);
    final Set<Tile> tiles = {};

    if (polyline.length == 1) {
      _addBufferedBboxTiles(tiles, proj, polyline.first, polyline.first, bufferM);
      return tiles;
    }

    for (int i = 0; i < polyline.length - 1; i++) {
      _addBufferedBboxTiles(tiles, proj, polyline[i], polyline[i + 1], bufferM);
    }
    return tiles;
  }

  void _addBufferedBboxTiles(
    Set<Tile> tiles,
    MercatorProjection proj,
    LatLong a,
    LatLong b,
    double bufferM,
  ) {
    final minLat = min(a.latitude, b.latitude);
    final maxLat = max(a.latitude, b.latitude);
    final minLon = min(a.longitude, b.longitude);
    final maxLon = max(a.longitude, b.longitude);

    final midLatRad = toRadians((minLat + maxLat) / 2.0);
    final dLat = bufferM / 111320.0;
    final cosLat = max(0.01, cos(midLatRad));
    final dLon = bufferM / (111320.0 * cosLat);

    final txMin = proj.longitudeToTileX(minLon - dLon);
    final txMax = proj.longitudeToTileX(maxLon + dLon);
    final tyMin = proj.latitudeToTileY(maxLat + dLat);
    final tyMax = proj.latitudeToTileY(minLat - dLat);

    for (int tx = txMin; tx <= txMax; tx++) {
      for (int ty = tyMin; ty <= tyMax; ty++) {
        tiles.add(Tile(tx, ty, MapConfig.zoom, 0));
      }
    }
  }

  bool _wayIntersectsPolylineBuffer(
    Way way,
    List<LatLong> polyline,
    double bufferM,
  ) {
    double wMinLat = double.infinity;
    double wMaxLat = -double.infinity;
    double wMinLon = double.infinity;
    double wMaxLon = -double.infinity;

    for (final seg in way.latLongs) {
      for (final pt in seg) {
        if (pt.latitude < wMinLat) wMinLat = pt.latitude;
        if (pt.latitude > wMaxLat) wMaxLat = pt.latitude;
        if (pt.longitude < wMinLon) wMinLon = pt.longitude;
        if (pt.longitude > wMaxLon) wMaxLon = pt.longitude;
      }
    }

    if (wMinLat > wMaxLat) return false;

    for (int i = 0; i < polyline.length; i++) {
      final a = polyline[i];
      final b = (i + 1 < polyline.length) ? polyline[i + 1] : a;

      final sMinLat = min(a.latitude, b.latitude);
      final sMaxLat = max(a.latitude, b.latitude);
      final sMinLon = min(a.longitude, b.longitude);
      final sMaxLon = max(a.longitude, b.longitude);

      final midLatRad = toRadians((sMinLat + sMaxLat) / 2.0);
      final dLat = bufferM / 111320.0;
      final dLon = bufferM / (111320.0 * max(0.01, cos(midLatRad)));

      final overlapLat = wMaxLat >= (sMinLat - dLat) && wMinLat <= (sMaxLat + dLat);
      final overlapLon = wMaxLon >= (sMinLon - dLon) && wMinLon <= (sMaxLon + dLon);
      if (overlapLat && overlapLon) return true;
    }

    return false;
  }
}
