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

    test('нумерация справа от «назад к прямо» (+120° = первый, +45° = второй)', () {
      final arms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 120.0, // от «назад» первый
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 45.0, // ближе к «прямо» -> второй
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
      expect(resFirst.text, 'направо первый поворот');

      final resSecond = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 2,
        wayInWayId: 1,
        wayOutWayId: 3,
        branchArmIndices: const <int>[1],
      );
      expect(resSecond.isManeuver, isTrue);
      expect(resSecond.text, 'направо второй поворот');
    });

    test('нумерация слева и модификатор «резко» (|a| > 150°)', () {
      final arms = <MapBranch>[
        wayIn,
        const MapBranch(
          wayId: 2,
          memberWayIds: <int>[2],
          azimuthDeg: 200.0, // relAngle = -160° -> резко налево первый
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
        const MapBranch(
          wayId: 3,
          memberWayIds: <int>[3],
          azimuthDeg: 280.0, // relAngle = -80° -> налево второй
          highway: 'track',
          surface: null,
          level: RoadLevel.l5,
        ),
      ];

      final resSharp = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 1,
        wayInWayId: 1,
        wayOutWayId: 2,
        branchArmIndices: const <int>[2],
      );
      expect(resSharp.text, 'резко налево первый поворот');

      final resSecond = RoadClassifier.evaluatePass(
        arms: arms,
        wayInArmIndex: 0,
        wayOutArmIndex: 2,
        wayInWayId: 1,
        wayOutWayId: 3,
        branchArmIndices: const <int>[1],
      );
      expect(resSecond.text, 'налево второй поворот');
    });

    test('граничный угол ±15° считается «прямо» и не участвует в нумерации сторон', () {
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
          azimuthDeg: 90.0, // единственное направление справа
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
      // Так как +15° ушло в сектор «прямо», справа только 1 поворот -> без номера
      expect(resRight.text, 'направо');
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

      // 3. Боковое ответвление L6 хуже L5 -> «молчим» (isManeuver=true, text='')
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
      expect(resWorseSide.isManeuver, isTrue);
      expect(resWorseSide.text, '');
    });
  });
}
