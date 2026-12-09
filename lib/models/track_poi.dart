import 'dart:convert';

/// Путевая точка (POI) для записи в отладочный GPX-трек (`<wpt>`).
class TrackPoi {
  final double lat;
  final double lon;
  final String name;
  final String description;
  final String symbol;
  final DateTime timestampUtc;

  const TrackPoi({
    required this.lat,
    required this.lon,
    required this.name,
    required this.description,
    required this.symbol,
    required this.timestampUtc,
  });

  String toJsonLine() {
    return jsonEncode(<String, dynamic>{
      'lat': lat,
      'lon': lon,
      'name': name,
      'desc': description,
      'sym': symbol,
      'ts': timestampUtc.toUtc().toIso8601String(),
    });
  }

  static TrackPoi? tryFromJsonLine(String line) {
    try {
      final map = jsonDecode(line) as Map<String, dynamic>;
      final lat = (map['lat'] as num).toDouble();
      final lon = (map['lon'] as num).toDouble();
      final name = map['name'] as String;
      final desc = (map['desc'] as String?) ?? '';
      final sym = (map['sym'] as String?) ?? 'Flag, Blue';
      final ts = DateTime.tryParse((map['ts'] as String?) ?? '') ??
          DateTime.now().toUtc();
      return TrackPoi(
        lat: lat,
        lon: lon,
        name: name,
        description: desc,
        symbol: sym,
        timestampUtc: ts.toUtc(),
      );
    } catch (_) {
      return null;
    }
  }
}
