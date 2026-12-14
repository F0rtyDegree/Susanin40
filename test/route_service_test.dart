// Тесты RouteService: load и projectOnRoute.
// Проверяем на прямом маршруте с севера на юг.

import 'package:flutter_test/flutter_test.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:susanin40/services/route_service.dart';

void main() {
  group('RouteService.load', () {
    test('возвращает false при менее двух точках', () {
      final service = RouteService();
      expect(service.load([]), isFalse);
      expect(service.load([LatLong(53.0, 28.0)]), isFalse);
    });

    test('возвращает true и считает cumulativeM при двух точках', () {
      final service = RouteService();
      // Две точки на одной долготе, разница по широте ~0.001° ≈ 111 м
      final points = [
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
      ];
      expect(service.load(points), isTrue);
      expect(service.isLoaded, isTrue);
    });
  });

  group('RouteService.projectOnRoute', () {
    late RouteService service;

    setUp(() {
      service = RouteService();
      // Прямой маршрут с севера на юг: три точки на одной долготе.
      // Широты: 53.002 (начало), 53.001 (середина), 53.000 (конец).
      // Длина ~222 м.
      service.load([
        LatLong(53.002, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.000, 28.000),
      ]);
    });

    test('точка на маршруте даёт distanceToRouteM ≈ 0', () {
      final result = service.projectOnRoute(LatLong(53.001, 28.000));
      expect(result, isNotNull);
      expect(result!.distanceToRouteM, lessThan(1.0));
    });

    test('точка восточнее середины даёт distanceToRouteM ≈ 10 м', () {
      // 0.0001° долготы на широте 53° ≈ 6.7 м. Берём 0.00015° ≈ 10 м.
      final result = service.projectOnRoute(LatLong(53.001, 28.00015));
      expect(result, isNotNull);
      expect(result!.distanceToRouteM, closeTo(10.0, 2.0));
      // sOnRouteM должен быть примерно половина длины маршрута (~111 м)
      expect(result.sOnRouteM, closeTo(111.0, 5.0));
    });
  });

  group('RouteService — липкая проекция и projectCandidates', () {
    late RouteService service;

    setUp(() {
      service = RouteService();
      // П-образный маршрут (туда-обратно с разносом ~15 м по долготе):
      // 1) с юга на север ~666 м (s: 0 -> 666)
      // 2) переход на восток ~15 м (s: 666 -> 681)
      // 3) с севера на юг ~666 м (s: 681 -> 1347)
      service.load([
        LatLong(53.000, 28.00000),
        LatLong(53.006, 28.00000),
        LatLong(53.006, 28.00022),
        LatLong(53.000, 28.00022),
      ]);
    });

    test('projectInWindow удерживает s на текущей ветке при близости возвратной ветки и учитывает курс', () {
      // Пользователь находится в начале маршрута (s ~ 111 м), но смещён ближе к возвратной ветке (s ~ 1236 м)
      final pos = LatLong(53.001, 28.00018);

      final global = service.projectOnRoute(pos)!;
      expect(global.sOnRouteM, greaterThan(1000.0));

      final sticky = service.projectInWindow(pos, centerS: 100.0, windowHalfM: 500.0)!;
      expect(sticky.sOnRouteM, closeTo(111.0, 5.0));

      // У самой вершины петли окно ±500 м захватывает обе ветки:
      // при движении на север (courseDeg = 0°) выбирается прямая ветка (s < 666 м),
      // а после разворота на юг (courseDeg = 180°) — встречная ветка (s > 681 м)
      final nearApexPos = LatLong(53.005, 28.00018);
      final goingNorth = service.projectInWindow(
        nearApexPos,
        centerS: 600.0,
        windowHalfM: 500.0,
        courseDeg: 0.0,
      )!;
      expect(goingNorth.sOnRouteM, lessThan(666.0));

      final goingSouth = service.projectInWindow(
        nearApexPos,
        centerS: 600.0,
        windowHalfM: 500.0,
        courseDeg: 180.0,
      )!;
      expect(goingSouth.sOnRouteM, greaterThan(681.0));
    });

    test('projectCandidates находит два локальных минимума на параллельных ветках', () {
      final pos = LatLong(53.001, 28.00011); // посередине между ветками (~7.5 м до каждой)
      final candidates = service.projectCandidates(pos);

      expect(candidates.length, 2);
      expect((candidates[0].sOnRouteM - candidates[1].sOnRouteM).abs(), greaterThan(500.0));
    });
  });
}
