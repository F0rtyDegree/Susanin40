import 'package:flutter_test/flutter_test.dart';
import 'package:susanin40/models/gps_models.dart';
import 'package:susanin40/services/gps_manager.dart';
import 'package:susanin40/services/settings_service.dart';

void main() {
  group('GpsManager', () {
    late FakeGpsPlatformSource source;
    late GpsManager manager;
    late DateTime currentTime;

    setUp(() async {
      currentTime = DateTime.utc(2026, 12, 8, 12, 0, 0);
      source = FakeGpsPlatformSource();
      manager = GpsManager(
        source: source,
        settings: const NavigationSettings(),
        clock: () => currentTime,
      );
      await manager.start(useInternalTimer: false);
    });

    tearDown(() async {
      await manager.dispose();
      await source.dispose();
    });

    Future<GpsTick> pushAndTick(double lat, double lon, {double acc = 3.0}) async {
      source.emitFix(
        GpsFix(
          lat: lat,
          lon: lon,
          accuracyM: acc,
          timestampUtc: currentTime,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      return manager.processTick(currentTime);
    }

    test('окно валидности W требует 3 последовательных тика в радиусе 20 м', () async {
      // Тик 1: окно 1/3 -> невалидно
      final t1 = await pushAndTick(53.00000, 28.00000);
      expect(t1.validFix, isNull);

      // Тик 2 (+1 с, шаг ~1.1 м): окно 2/3 -> невалидно
      currentTime = currentTime.add(const Duration(seconds: 1));
      final t2 = await pushAndTick(53.00001, 28.00000);
      expect(t2.validFix, isNull);

      // Тик 3 (+1 с, шаг ~1.1 м): окно 3/3 -> валидно
      currentTime = currentTime.add(const Duration(seconds: 1));
      final t3 = await pushAndTick(53.00002, 28.00000);
      expect(t3.validFix, isNotNull);
    });

    test('глитч-рестарт окна при скачке > 20 м сбрасывает валидность на 3 тика', () async {
      // Набираем валидное окно (3 тика)
      for (int i = 0; i < 3; i++) {
        currentTime = currentTime.add(const Duration(seconds: 1));
        await pushAndTick(53.00000 + i * 0.00001, 28.00000);
      }

      // Тик 4: телепорт на ~111 м (> 20 м) -> сброс окна в 1/3, невалидно
      currentTime = currentTime.add(const Duration(seconds: 1));
      final t4 = await pushAndTick(53.00100, 28.00000);
      expect(t4.validFix, isNull);

      // Тик 5: шаг ~1.1 м от новой точки -> окно 2/3, всё ещё невалидно
      currentTime = currentTime.add(const Duration(seconds: 1));
      final t5 = await pushAndTick(53.00101, 28.00000);
      expect(t5.validFix, isNull);

      // Тик 6: шаг ~1.1 м -> окно 3/3, снова валидно
      currentTime = currentTime.add(const Duration(seconds: 1));
      final t6 = await pushAndTick(53.00102, 28.00000);
      expect(t6.validFix, isNotNull);
    });

    test('адаптивный курс определяется при медленной ходьбе и отключается при плохой точности', () async {
      // Движение строго на север со скоростью ~1.2 м/с (шаг 0.000011° ~ 1.22 м)
      // Тики 1..3: набор окна валидности
      for (int i = 0; i < 3; i++) {
        currentTime = currentTime.add(const Duration(seconds: 1));
        await pushAndTick(53.00000 + i * 0.000011, 28.00000, acc: 3.0);
      }

      // Тики 4..6: 4-й валидный фикс (смещение за k=3 = 3.66 м >= 3.0 м) -> курс ~ 0° (север)
      GpsTick? tickWithCourse;
      for (int i = 3; i < 6; i++) {
        currentTime = currentTime.add(const Duration(seconds: 1));
        tickWithCourse = await pushAndTick(53.00000 + i * 0.000011, 28.00000, acc: 3.0);
      }
      expect(tickWithCourse?.courseDeg, isNotNull);
      expect(tickWithCourse!.courseDeg!, closeTo(0.0, 2.0));

      // Тик 7: точность упала до 15 м -> порог max(3, 15) = 15 м не достигнут -> курс null
      currentTime = currentTime.add(const Duration(seconds: 1));
      final t7 = await pushAndTick(53.00000 + 6 * 0.000011, 28.00000, acc: 15.0);
      expect(t7.validFix, isNotNull);
      expect(t7.courseDeg, isNull);
    });

    test('не использует фиксы старше course_max_span_sec (15 с) для расчёта курса', () async {
      // Набираем 3 валидных фикса
      for (int i = 0; i < 3; i++) {
        currentTime = currentTime.add(const Duration(seconds: 1));
        await pushAndTick(53.00000 + i * 0.00001, 28.00000, acc: 3.0);
      }

      // Пауза 20 секунд (> 15 с), затем 3 новых валидных фикса на месте (шаг 0.1 м)
      currentTime = currentTime.add(const Duration(seconds: 20));
      GpsTick? lastTick;
      for (int i = 0; i < 3; i++) {
        currentTime = currentTime.add(const Duration(seconds: 1));
        lastTick = await pushAndTick(53.00010 + i * 0.000001, 28.00000, acc: 3.0);
      }

      // Старые фиксы до паузы отсечены по времени -> курс не определён
      expect(lastTick?.validFix, isNotNull);
      expect(lastTick?.courseDeg, isNull);
    });
  });
}
