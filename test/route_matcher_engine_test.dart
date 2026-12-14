import 'package:flutter_test/flutter_test.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:susanin40/repositories/road_network_repository.dart';
import 'package:susanin40/services/route_matcher_engine.dart';

void main() {
  group('RouteMatcherEngine', () {
    test('склеивает фрагменты с одинаковыми тегами на границе тайлов без создания стыка', () async {
      // Прямая дорога с юга на север из двух фрагментов, стык в (53.001, 28.000)
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 10,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
          ],
          highway: 'track',
          surface: 'ground',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 20,
          points: <LatLong>[
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.000),
          ],
          highway: 'track',
          surface: 'ground',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.002, 28.000),
      ];

      final result = await engine.build(route: route);
      expect(result.junctions, isEmpty);
      expect(result.anchors, isEmpty);
      expect(result.warnings, contains(contains('Выполнено склеек фрагментов ways: 1')));
    });

    test('находит Т-образный перекрёсток (degree=3) и определяет маневр при повороте', () async {
      // Way 1: с юга (53.000, 28.000) на север (53.002, 28.000) через узел (53.001, 28.000)
      // Way 2: ответвление от (53.001, 28.000) на восток (53.001, 28.002)
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.000),
          ],
          highway: 'tertiary',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 2,
          points: <LatLong>[
            LatLong(53.001, 28.000),
            LatLong(53.001, 28.002),
          ],
          highway: 'track',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      // Маршрут идёт с юга и поворачивает направо на восток
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.001, 28.002),
      ];

      final result = await engine.build(route: route);
      expect(result.junctions.length, 1);

      final junction = result.junctions.first;
      expect(junction.degree, 3);
      expect(junction.passes.length, 1);

      final pass = junction.passes.first;
      expect(pass.isManeuver, isTrue);
      expect(pass.text, 'направо');
      expect(pass.wayInWayId, 1);
      expect(pass.wayOutWayId, 2);
      expect(pass.branchArmIndices.length, 1);
      expect(result.anchors.length, 1);
      expect(result.anchors.first.isVoiced, isTrue);
    });

    test('разделяет вхождения с разными layer (мост над дорогой) и не создаёт развилку', () async {
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          layer: 5,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.000),
          ],
          highway: 'tertiary',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 2,
          layer: 6,
          points: <LatLong>[
            LatLong(53.001, 27.998),
            LatLong(53.001, 28.000),
            LatLong(53.001, 28.002),
          ],
          highway: 'primary',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.002, 28.000),
      ];

      final result = await engine.build(route: route);
      expect(result.junctions, isEmpty);
      expect(result.warnings, contains(contains('разными layer')));
    });

    test('объединяет в один рукав ветки с разницей азимутов <= 10 градусов', () async {
      // Узел (53.001, 28.000): вход с юга (180°), выход на север (0°)
      // и дублирующая ветка почти на север (азимут ~4°, разница <= 10°)
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.000),
          ],
          highway: 'track',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 2,
          points: <LatLong>[
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.0001),
          ],
          highway: 'path',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.002, 28.000),
      ];

      final result = await engine.build(route: route);
      // После кластеризации узел имеет 2 рукава (стык, degree=2) и не является маневром
      expect(result.junctions.length, 1);
      expect(result.junctions.first.degree, 2);
      expect(result.junctions.first.passes.first.isManeuver, isFalse);
    });

    test('фиксирует два отдельных прохода узла на петле (> 50 м между проходами)', () async {
      // Узел (53.001, 28.000)
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.000),
          ],
          highway: 'track',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 2,
          points: <LatLong>[
            LatLong(53.001, 27.998),
            LatLong(53.001, 28.000),
            LatLong(53.001, 28.002),
          ],
          highway: 'track',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      // Маршрут: юг -> узел -> восток -> петля на север -> запад -> снова через узел -> на юг
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000), // проход 1 (~111 м)
        LatLong(53.001, 28.001),
        LatLong(53.002, 28.001),
        LatLong(53.002, 28.000),
        LatLong(53.001, 28.000), // проход 2 (~440 м)
        LatLong(53.001, 27.999),
      ];

      final result = await engine.build(route: route);
      expect(result.junctions.length, 1);
      expect(result.junctions.first.passes.length, 2);
      expect(result.anchors.where((a) => a.kind == 0).length, 2);
      expect(result.geomTurns.length, 3);
      expect(
        result.junctions.first.passes[1].sOnRouteM -
            result.junctions.first.passes[0].sOnRouteM,
        greaterThan(50.0),
      );
    });
  });

  group('RouteMatcherEngine — геометрические повороты (T24)', () {
    test('детектирует излом внутри одного way без узла и без нумерации', () async {
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
            LatLong(53.001, 28.002),
          ],
          highway: 'track',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.001, 28.002),
      ];

      final result = await engine.build(route: route);
      expect(result.junctions, isEmpty);
      expect(result.geomTurns.length, 1);
      expect(result.geomTurns.first.text, 'направо');
      expect(result.anchors.length, 1);
      expect(result.anchors.first.kind, 1);
      expect(result.anchors.first.isVoiced, isTrue);
      expect(result.coverage.totalBendsOver30Deg, 1);
      expect(result.coverage.coveredBendsCount, 1);
    });

    test('подавляет геометрический поворот при наличии озвучиваемого узла в 25 м', () async {
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.000),
          ],
          highway: 'track',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 2,
          points: <LatLong>[
            LatLong(53.001, 28.000),
            LatLong(53.001, 28.002),
          ],
          highway: 'track',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.001, 28.002),
      ];

      final result = await engine.build(route: route);
      expect(result.junctions.length, 1);
      expect(result.geomTurns, isEmpty);
      expect(result.anchors.length, 1);
      expect(result.anchors.first.kind, 0);
    });

    test('не подавляет геометрический поворот, если узел в 25 м немой (равнозначный)', () async {
      // Узел без срабатывания маневра, но маршрут ломается на 90° в 10 м после узла
      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          points: <LatLong>[
            LatLong(53.000, 28.000),
            LatLong(53.001, 28.000),
            LatLong(53.002, 28.000),
          ],
          highway: 'track',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 2,
          points: <LatLong>[
            LatLong(53.001, 28.000),
            LatLong(53.001, 27.998),
          ],
          highway: 'track',
        ),
      ];

      final engine = RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments));
      // Маршрут идёт прямо через узел (53.001, 28.000) — маневр отброшен как равнозначный,
      // а через ~11 м (53.0011, 28.000) резко уходит на восток
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.0011, 28.000),
        LatLong(53.0011, 28.002),
      ];

      final result = await engine.build(route: route);
      expect(result.geomTurns.length, 1);
      expect(result.geomTurns.first.text, 'направо');
    });

    test('на коротком маршруте (< 40 м) edge_skip не применяется', () async {
      final engine = const RouteMatcherEngine(InMemoryRoadNetworkRepository(<RawWayFragment>[]));
      // Длина около 30 м (< 40 м): 15 м на север, затем 15 м на восток
      final route = <LatLong>[
        LatLong(53.00000, 28.00000),
        LatLong(53.000135, 28.00000),
        LatLong(53.000135, 28.00022),
      ];

      final result = await engine.build(route: route);
      expect(result.geomTurns.length, 1);
      expect(result.geomTurns.first.text, 'направо');
    });

    test('отключается при geomTurnsEnabled: false', () async {
      final engine = const RouteMatcherEngine(InMemoryRoadNetworkRepository(<RawWayFragment>[]));
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.001, 28.002),
      ];

      final result = await engine.build(route: route, geomTurnsEnabled: false);
      expect(result.geomTurns, isEmpty);
      expect(result.anchors, isEmpty);
    });

    test('распознаёт тупиковый разворот на 180° как команду «разворот»', () async {
      final engine = const RouteMatcherEngine(InMemoryRoadNetworkRepository(<RawWayFragment>[]));
      // Движение на север ~111 м до точки разворота и обратно на юг ~111 м
      final route = <LatLong>[
        LatLong(53.000, 28.000),
        LatLong(53.001, 28.000),
        LatLong(53.000, 28.000),
      ];

      final result = await engine.build(route: route);
      expect(result.geomTurns.length, 1);
      expect(result.geomTurns.first.text, 'разворот');
      expect(result.anchors.single.isVoiced, isTrue);
    });
  });
}
