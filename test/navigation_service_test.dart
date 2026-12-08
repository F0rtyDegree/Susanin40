import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:susanin40/models/gps_models.dart';
import 'package:susanin40/models/nav_event.dart';
import 'package:susanin40/models/navigation_state.dart';
import 'package:susanin40/repositories/road_network_repository.dart';
import 'package:susanin40/services/gps_manager.dart';
import 'package:susanin40/services/nav_announcer.dart';
import 'package:susanin40/services/navigation_service.dart';
import 'package:susanin40/services/route_map_matcher.dart';
import 'package:susanin40/services/route_matcher_engine.dart';
import 'package:susanin40/services/route_service.dart';
import 'package:susanin40/services/settings_service.dart';
import 'package:susanin40/services/track_recorder.dart';

void main() {
  group('NavigationService replay & regression (T25)', () {
    late Directory tempDir;
    late SettingsService settingsService;
    late TrackRecorder trackRecorder;
    late FakeGpsPlatformSource gpsSource;
    late GpsManager gpsManager;
    late RecordingNavAnnouncer announcer;
    late RouteService routeService;
    late DateTime nowUtc;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('susanin_nav_test_');
      SharedPreferences.setMockInitialValues(<String, Object>{});
      settingsService = await SettingsService.create();
      nowUtc = DateTime.utc(2026, 12, 8, 12, 0, 0);
      trackRecorder = await TrackRecorder.create(
        customSupportDir: tempDir,
        clock: () => nowUtc,
      );
      gpsSource = FakeGpsPlatformSource();
      gpsManager = GpsManager(
        source: gpsSource,
        settings: settingsService.current,
        clock: () => nowUtc,
      );
      announcer = RecordingNavAnnouncer();
      routeService = RouteService();
    });

    tearDown(() async {
      await gpsManager.dispose();
      await gpsSource.dispose();
      await trackRecorder.dispose();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<void> pushTick(double lat, double lon, {double acc = 3.0}) async {
      nowUtc = nowUtc.add(const Duration(seconds: 1));
      gpsSource.emitFix(
        GpsFix(lat: lat, lon: lon, accuracyM: acc, timestampUtc: nowUtc),
      );
      await Future<void>.delayed(Duration.zero);
      gpsManager.processTick(nowUtc);
      await Future<void>.delayed(Duration.zero);
    }

    Future<void> pushEmptyTick() async {
      nowUtc = nowUtc.add(const Duration(seconds: 1));
      gpsManager.processTick(nowUtc);
      await Future<void>.delayed(Duration.zero);
    }

    test('двухэтапная группа 70/30 м и отсутствие спама после прохода якоря', () async {
      // Маршрут: с юга на север 200 м до узла (53.0018, 28.000), затем 200 м на восток
      final route = <LatLong>[
        LatLong(53.0000, 28.0000),
        LatLong(53.0018, 28.0000), // s ~ 200 м
        LatLong(53.0018, 28.0030),
      ];
      routeService.load(route);

      final fragments = <RawWayFragment>[
        RawWayFragment.fromLatLongs(
          fragmentId: 1,
          points: <LatLong>[
            LatLong(53.0000, 28.0000),
            LatLong(53.0018, 28.0000),
            LatLong(53.0030, 28.0000),
          ],
          highway: 'track',
        ),
        RawWayFragment.fromLatLongs(
          fragmentId: 2,
          points: <LatLong>[
            LatLong(53.0018, 28.0000),
            LatLong(53.0018, 28.0030),
          ],
          highway: 'track',
        ),
      ];

      final nav = NavigationService(
        routeService: routeService,
        mapMatcher: const RouteMapMatcher(),
        testEngine: RouteMatcherEngine(InMemoryRoadNetworkRepository(fragments)),
        gpsManager: gpsManager,
        announcer: announcer,
        trackRecorder: trackRecorder,
        settingsService: settingsService,
      );

      await nav.start(mapLocalPath: '/unused.map', useInternalGpsTimer: false);
      await Future<void>.delayed(Duration.zero);

      // 3 тика на старте -> валидный фикс, старт навигации
      await pushTick(53.00000, 28.00000);
      await pushTick(53.00002, 28.00000);
      await pushTick(53.00004, 28.00000);
      expect(nav.currentState?.phase, NavigationPhase.navigating);
      expect(announcer.events, isEmpty);

      // Подход на ~60 м до узла (lat=53.00126 -> ~140 м от старта, до узла ~60 м)
      await pushTick(53.00124, 28.00000);
      await pushTick(53.00125, 28.00000);
      await pushTick(53.00126, 28.00000);
      expect(announcer.events.length, 1);
      expect(announcer.events.last.stage, ApproachStage.approach70);
      expect(announcer.events.last.text, 'через 70 м направо');

      // Подход на ~20 м до узла (lat=53.00162 -> до узла ~20 м)
      await pushTick(53.00160, 28.00000);
      await pushTick(53.00161, 28.00000);
      await pushTick(53.00162, 28.00000);
      expect(announcer.events.length, 2);
      expect(announcer.events.last.stage, ApproachStage.approach30);
      expect(announcer.events.last.text, 'направо');

      // Проходим узел и едем дальше на восток -> повторных срабатываний нет
      await pushTick(53.00180, 28.00010);
      await pushTick(53.00180, 28.00020);
      await pushTick(53.00180, 28.00030);
      expect(announcer.events.length, 2);

      await nav.dispose();
    });
    test('старт вне коридора и «рядом другая ветка» из очереди на следующем тике', () async {
      // П-образный маршрут с разносом ветвей ~80 м и длиной > 1200 м
      final route = <LatLong>[
        LatLong(53.0000, 28.0000),
        LatLong(53.0060, 28.0000), // ~666 м
        LatLong(53.0060, 28.0012), // ~80 м на восток
        LatLong(53.0000, 28.0012), // ~666 м обратно на юг
      ];
      routeService.load(route);

      final nav = NavigationService(
        routeService: routeService,
        mapMatcher: const RouteMapMatcher(),
        testEngine: const RouteMatcherEngine(InMemoryRoadNetworkRepository(<RawWayFragment>[])),
        gpsManager: gpsManager,
        announcer: announcer,
        trackRecorder: trackRecorder,
        settingsService: settingsService,
      );

      await nav.start(mapLocalPath: '/unused.map', useInternalGpsTimer: false);
      await Future<void>.delayed(Duration.zero);

      // Старт посередине между ветками (lon=28.0006 -> ~40 м до каждой ветки > 30 м коридора)
      await pushTick(53.00200, 28.00060);
      await pushTick(53.00202, 28.00060);
      await pushTick(53.00204, 28.00060);

      // На тике инициализации выдано стартовое offRouteExit
      expect(announcer.events.length, 1);
      expect(announcer.events.first.type, NavEventType.offRouteExit);
      expect(announcer.events.first.text, contains('40 м'));

      // На следующем тике из очереди доставляется otherBranch
      await pushTick(53.00206, 28.00060);
      expect(announcer.events.length, 2);
      expect(announcer.events[1].type, NavEventType.otherBranch);
      expect(announcer.events[1].text, 'рядом другая ветка');

      await nav.dispose();
    });

    test('кольцевой маршрут и гейт финиша блокируют ложное прибытие на старте и в середине', () async {
      // Кольцевой маршрут: старт и финиш в одной точке (53.0000, 28.0000), длина ~444 м
      final route = <LatLong>[
        LatLong(53.0000, 28.0000),
        LatLong(53.0010, 28.0000),
        LatLong(53.0010, 28.0015),
        LatLong(53.0000, 28.0015),
        LatLong(53.0000, 28.0000),
      ];
      routeService.load(route);

      final nav = NavigationService(
        routeService: routeService,
        mapMatcher: const RouteMapMatcher(),
        testEngine: const RouteMatcherEngine(InMemoryRoadNetworkRepository(<RawWayFragment>[])),
        gpsManager: gpsManager,
        announcer: announcer,
        trackRecorder: trackRecorder,
        settingsService: settingsService,
      );

      await nav.start(mapLocalPath: '/unused.map', useInternalGpsTimer: false);
      await Future<void>.delayed(Duration.zero);

      // 3 тика в точке старта (в 2 м от финиша) -> finishArmed == false, не прибываем
      await pushTick(53.00000, 28.00000);
      await pushTick(53.00001, 28.00000);
      await pushTick(53.00002, 28.00000);
      expect(nav.currentState?.phase, NavigationPhase.navigating);

      // Отходим на > 30 м (lat=53.0005 -> ~55 м от финиша) -> finishArmed становится true
      await pushTick(53.00048, 28.00000);
      await pushTick(53.00049, 28.00000);
      await pushTick(53.00050, 28.00000);
      expect(nav.currentState?.phase, NavigationPhase.navigating);

      // Проходим кольцо к финишной точке (lat=53.0000, lon=28.0001 -> ~7 м от финиша, конец трека)
      await pushTick(53.00000, 28.00020);
      await pushTick(53.00000, 28.00015);
      await pushTick(53.00000, 28.00010);
      expect(nav.currentState?.phase, NavigationPhase.arrived);
      expect(announcer.events.any((e) => e.type == NavEventType.arrived), isTrue);

      await nav.dispose();
    });

    test('потеря GPS (10 тиков) и восстановление сигнала', () async {
      routeService.load(<LatLong>[
        LatLong(53.0000, 28.0000),
        LatLong(53.0050, 28.0000),
      ]);

      final nav = NavigationService(
        routeService: routeService,
        mapMatcher: const RouteMapMatcher(),
        testEngine: const RouteMatcherEngine(InMemoryRoadNetworkRepository(<RawWayFragment>[])),
        gpsManager: gpsManager,
        announcer: announcer,
        trackRecorder: trackRecorder,
        settingsService: settingsService,
      );

      await nav.start(mapLocalPath: '/unused.map', useInternalGpsTimer: false);
      await Future<void>.delayed(Duration.zero);

      // Переходим в navigating
      await pushTick(53.00000, 28.00000);
      await pushTick(53.00001, 28.00000);
      await pushTick(53.00002, 28.00000);
      expect(nav.currentState?.phase, NavigationPhase.navigating);

      // 10 пустых тиков -> на 10-м выдаётся gpsLost
      for (int i = 0; i < 10; i++) {
        await pushEmptyTick();
      }
      expect(announcer.events.length, 1);
      expect(announcer.events.last.type, NavEventType.gpsLost);
      expect(announcer.events.last.text, 'нет сигнала GPS');

      // Восстановление сигнала (3 тика) -> на 3-м выдаётся gpsOk
      await pushTick(53.00003, 28.00000);
      await pushTick(53.00004, 28.00000);
      await pushTick(53.00005, 28.00000);
      expect(announcer.events.length, 2);
      expect(announcer.events.last.type, NavEventType.gpsOk);
      expect(announcer.events.last.text, 'GPS активен');

      await nav.dispose();
    });
  });
}
