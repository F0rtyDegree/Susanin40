import 'package:flutter_test/flutter_test.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:susanin40/services/route_simplifier.dart';

void main() {
  group('RouteSimplifier', () {
    test('shouldSimplify срабатывает при шаге < 5 м или количестве точек > 500', () {
      // 3 точки с шагом ~111 м -> не нужно упрощать
      final sparse = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.002, 28.000),
      ];
      expect(RouteSimplifier.shouldSimplify(sparse), isFalse);

      // Плотный трек с шагом ~1.1 м -> нужно упрощать
      final dense = List<LatLong>.generate(
        20,
        (i) => LatLong(53.000 + i * 0.00001, 28.000),
      );
      expect(RouteSimplifier.shouldSimplify(dense), isTrue);

      // > 500 точек даже с большим шагом -> нужно упрощать
      final manyPoints = List<LatLong>.generate(
        505,
        (i) => LatLong(53.000 + i * 0.001, 28.000),
      );
      expect(RouteSimplifier.shouldSimplify(manyPoints), isTrue);
    });

    test('simplify удаляет промежуточные точки в пределах допуска и сохраняет изломы > 5 м', () {
      // Начало (53.000, 28.000), промежуточная точка со смещением ~1 м на восток,
      // угол со смещением ~33 м на восток, конец (53.004, 28.000)
      final points = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.00026), // отклонение ~0.7 м от хорды [0..2] (< 5 м) -> удаляется
        LatLong(53.002, 28.0005),  // отклонение ~33 м от хорды [0..3] (> 5 м) -> сохраняется
        LatLong(53.004, 28.000),
      ];

      final simplified = RouteSimplifier.simplify(points, toleranceM: 5.0);
      expect(simplified.length, 3);
      expect(simplified[0].latitude, 53.000);
      expect(simplified[1].longitude, 28.0005);
      expect(simplified[2].latitude, 53.004);
    });
  });
}
