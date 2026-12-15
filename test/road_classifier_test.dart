import 'package:flutter_test/flutter_test.dart';
import 'package:susanin40/models/road_models.dart';
import 'package:susanin40/services/road_classifier.dart';

void main() {
  group('RoadClassifier.compareRoad', () {
    test('сравнивает сначала по RoadLevel, игнорируя surface', () {
      // L3 (грунт) лучше L5 (асфальт)
      expect(
        RoadClassifier.compareRoad(RoadLevel.l3, 'raw', RoadLevel.l5, 'asphalt'),
        greaterThan(0),
      );
      expect(
        RoadClassifier.compareRoad(RoadLevel.l5, 'asphalt', RoadLevel.l3, 'raw'),
        lessThan(0),
      );
    });

    test('при равном RoadLevel сравнивает по surface (слой A OAM и слой B OSM)', () {
      // Слой A OAM
      expect(
        RoadClassifier.compareRoad(RoadLevel.l4, 'smooth_paved', RoadLevel.l4, 'raw'),
        greaterThan(0),
      );
      // Слой B OSM
      expect(
        RoadClassifier.compareRoad(RoadLevel.l5, 'asphalt', RoadLevel.l5, 'gravel'),
        greaterThan(0),
      );
      // Равные по рангу в разных слоях
      expect(
        RoadClassifier.compareRoad(RoadLevel.l5, 'compacted', RoadLevel.l5, 'fine_gravel'),
        greaterThan(0),
      );
    });

    test('если surface не указан хотя бы у одной дороги — возвращает 0 (равно)', () {
      expect(
        RoadClassifier.compareRoad(RoadLevel.l5, null, RoadLevel.l5, 'asphalt'),
        0,
      );
      expect(
        RoadClassifier.compareRoad(RoadLevel.l5, 'asphalt', RoadLevel.l5, null),
        0,
      );
    });
  });

  group('RoadClassifier.evaluatePass — нумерация и углы', () {
    // Вход с юга на север: wayInArm смотрит на юг (180°), entryHeading = 0°
    final MapBranch wayIn = const MapBranch(
      wayId: 1,
      memberWayIds: <int>[1],
      azimuthDeg: 180.0,
      highway: 'track',
      surface: null,
      level: RoadLevel.l5,
    );

    test('симметричный циферблат справа (+120° = направо 4, +45° = направо 1)', () {
      final arms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 120.0,
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 45.0,
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
      ];

      final resFirst = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 1,
        wayInWayId: 1,
        wayOutWayId: 2,
        branchArmIndices: const <int>[2],
      );
      expect(resFirst.isManeuver, isTrue);
      expect(resFirst.text, 'направо 4');

      final resSecond = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 2,
        wayInWayId: 1,
        wayOutWayId: 3,
        branchArmIndices: const <int>[1],
      );
      expect(resSecond.isManeuver, isTrue);
      expect(resSecond.text, 'направо 1');
    });

    test('симметричный циферблат слева и разворот (|a| > 165° -> назад)', () {
      final arms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 200.0, // relAngle = -160° -> налево 5
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 280.0, // relAngle = -80° -> налево 3
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
      ];

      final resHour5 = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 1,
        wayInWayId: 1,
        wayOutWayId: 2,
        branchArmIndices: const <int>[2],
      );
      expect(resHour5.text, 'налево 5');

      final resHour3 = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 2,
        wayInWayId: 1,
        wayOutWayId: 3,
        branchArmIndices: const <int>[1],
      );
      expect(resHour3.text, 'налево 3');
      expect(RoadClassifier.formatClockDirection(180.0), 'назад');
      expect(RoadClassifier.formatClockDirection(-170.0), 'назад');
    });

    test('граничный угол ±15° считается «прямо», +90° — «направо 3»', () {
      final arms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 15.0, // ровно +15° -> прямо
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 90.0,
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
      ];

      final resRight = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 2,
        wayInWayId: 1,
        wayOutWayId: 3,
        branchArmIndices: const <int>[1],
      );
      expect(resRight.text, 'направо 3');
    });

    test('изгиб главной дороги с примыканием дороги худшего класса отбрасывается (молчим)', () {
      final arms = <MapBranch>[
        const MapBranch(
          wayId: 1,
          memberWayIds: <int>[1],
          azimuthDeg: 180.0,
          highway: 'tertiary',
          surface: null,
          level: RoadLevel.l3,
        ),
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 290.0, // изгиб главной дороги налево на 70°
          highway: 'tertiary',
          surface: null,
          level: RoadLevel.l3,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 45.0, // примыкание тропы худшего класса (L6)
          highway: 'path',
          surface: null,
          level: RoadLevel.l6,
        ),
      ];

      final res = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 1,
        wayInWayId: 1,
        wayOutWayId: 2,
        branchArmIndices: const <int>[2],
      );
      expect(res.isManeuver, isFalse);
      expect(res.text, '');
    });

    test('движение «прямо»: равнозначный отбрасывается, при лучшей боковой — «прямо», при худшей — «молчим»', () {
      // 1. Все L5 (равнозначный перекрёсток) -> отбрасывается
      final equalArms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 0.0,
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 90.0,
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
      ];
      final resEqual = RoadClassifier.evaluatePass(
        arms: equalArms,
        wayInArmIndex: 0,
        wayOutArmIndex: 1,
        wayInWayId: 1,
        wayOutWayId: 2,
        branchArmIndices: const <int>[2],
      );
      expect(resEqual.isManeuver, isFalse);
      expect(resEqual.text, '');

      // 2. Боковое ответвление L3 лучше L5 -> «прямо»
      final betterSideArms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 0.0,
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 90.0,
          highway: 'tertiary',
          surface: null,
          level: RoadLevel.l3,
        ),
      ];
      final resBetterSide = RoadClassifier.evaluatePass(
        arms: betterSideArms,
        wayInArmIndex: 0,
        wayOutArmIndex: 1,
        wayInWayId: 1,
        wayOutWayId: 2,
        branchArmIndices: const <int>[2],
      );
      expect(resBetterSide.isManeuver, isTrue);
      expect(resBetterSide.text, 'прямо');

      // 3. Боковое ответвление L6 хуже L5 при сохранении класса дороги -> отбрасывается (isManeuver=false, text='')
      final worseSideArms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 0.0,
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 90.0,
          highway: 'path',
          surface: null,
          level: RoadLevel.l6,
        ),
      ];
      final resWorseSide = RoadClassifier.evaluatePass(
        arms: worseSideArms,
        wayInArmIndex: 0,
        wayOutArmIndex: 1,
        wayInWayId: 1,
        wayOutWayId: 2,
        branchArmIndices: const <int>[2],
      );
      expect(resWorseSide.isManeuver, isFalse);
      expect(resWorseSide.text, '');
    });

    test('formatGroupCommand сливает однонаправленные маневры при топологическом вливании (canMergeWithPrev)', () {
      // Y-образный съезд (Дубровка): вход 147°, выход 45° -> общий поворот -102° -> «налево 3»
      final merged = RoadClassifier.formatGroupCommand(
        const <String>['налево 2', 'налево 1'],
        distanceM: 70,
        maneuverDistancesM: const <double>[100.0, 127.0],
        maneuverCanMergeWithPrev: const <bool>[false, true],
        maneuverEntryHeadingsDeg: const <double?>[147.0, 87.0],
        maneuverOutAzimuthsDeg: const <double?>[87.0, 45.0],
      );
      expect(merged, '70 налево 3');

      // Съезд с моста (смена класса дороги, canMergeWithPrev = false) -> не сливаются
      final bridge = RoadClassifier.formatGroupCommand(
        const <String>['налево 2', 'налево 3'],
        distanceM: 70,
        maneuverDistancesM: const <double>[100.0, 114.0],
        maneuverCanMergeWithPrev: const <bool>[false, false],
        maneuverEntryHeadingsDeg: const <double?>[253.0, 195.0],
        maneuverOutAzimuthsDeg: const <double?>[195.0, 105.0],
      );
      expect(bridge, '70 налево 2, затем налево 3');
    });
  });
}
