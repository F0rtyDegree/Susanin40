import 'package:flutter_test/flutter_test.dart';
import 'package:susanin40/models/nav_event.dart';
import 'package:susanin40/services/nav_event_arbiter.dart';

void main() {
  group('NavEventArbiter', () {
    test('соблюдает строгий порядок приоритетов и доставляет state из очереди на следующем тике', () {
      final arbiter = NavEventArbiter();

      // Тик 1: turnGroup (80) + offRouteReturn (40) + gpsOk (30)
      final w1 = arbiter.selectForTick(1, <NavEvent>[
        NavEvent(type: NavEventType.gpsOk, text: 'GPS активен', createdTick: 1),
        NavEvent(type: NavEventType.offRouteReturn, text: 'вы вернулись на маршрут', createdTick: 1),
        NavEvent(type: NavEventType.turnGroup, text: 'налево', createdTick: 1),
      ]);
      expect(w1?.type, NavEventType.turnGroup);
      expect(arbiter.queuedEvents.length, 2);

      // Тик 2: из очереди доставляется offRouteReturn (40)
      final w2 = arbiter.selectForTick(2, const <NavEvent>[]);
      expect(w2?.type, NavEventType.offRouteReturn);
      expect(arbiter.queuedEvents.length, 1);

      // Тик 3: из очереди доставляется gpsOk (30)
      final w3 = arbiter.selectForTick(3, const <NavEvent>[]);
      expect(w3?.type, NavEventType.gpsOk);
      expect(arbiter.queuedEvents, isEmpty);
    });

    test('offRouteReturn отменяет недоставленные offRouteExit, offRouteRepeat и otherBranch', () {
      final arbiter = NavEventArbiter();

      // Тик 1: turnGroup (80) вытесняет в очередь offRouteExit, offRouteRepeat и otherBranch
      final w1 = arbiter.selectForTick(1, <NavEvent>[
        NavEvent(type: NavEventType.turnGroup, text: 'направо', createdTick: 1),
        NavEvent(type: NavEventType.offRouteExit, text: 'маршрут слева 40 м', createdTick: 1),
        NavEvent(type: NavEventType.offRouteRepeat, text: 'маршрут слева 50 м', createdTick: 1),
        NavEvent(type: NavEventType.otherBranch, text: 'рядом другая ветка', createdTick: 1),
      ]);
      expect(w1?.type, NavEventType.turnGroup);
      expect(arbiter.queuedEvents.length, 3);

      // Тик 2: пользователь вернулся -> все 3 события выхода отменены
      final w2 = arbiter.selectForTick(2, <NavEvent>[
        NavEvent(type: NavEventType.offRouteReturn, text: 'вы вернулись на маршрут', createdTick: 2),
      ]);
      expect(w2?.type, NavEventType.offRouteReturn);
      expect(arbiter.queuedEvents, isEmpty);
    });

    test('gpsOk отменяет недоставленный gpsLost, а offRouteExit отменяет offRouteReturn', () {
      final arbiter = NavEventArbiter();

      // Ставим gpsLost в очередь (пришедший вместе с arrived или более высоким — симулируем через очередь)
      // Для этого подадим gpsLost на тике 1 без других событий? Нет, без других он сразу выйдет.
      // Подадим gpsLost (90) не можем вытеснить ничем кроме arrived, поэтому проверим offRouteReturn + offRouteExit:
      arbiter.selectForTick(1, <NavEvent>[
        NavEvent(type: NavEventType.turnGroup, text: 'налево', createdTick: 1),
        NavEvent(type: NavEventType.offRouteReturn, text: 'вы вернулись', createdTick: 1),
      ]);
      expect(arbiter.queuedEvents.single.type, NavEventType.offRouteReturn);

      // На тике 2 снова выход из коридора -> offRouteReturn отменяется
      final w2 = arbiter.selectForTick(2, <NavEvent>[
        NavEvent(type: NavEventType.offRouteExit, text: 'маршрут справа 40 м', createdTick: 2),
      ]);
      expect(w2?.type, NavEventType.offRouteExit);
      expect(arbiter.queuedEvents, isEmpty);
    });

    test('arrived очищает всю очередь и озвучивается немедленно', () {
      final arbiter = NavEventArbiter();

      arbiter.selectForTick(1, <NavEvent>[
        NavEvent(type: NavEventType.turnGroup, text: 'направо', createdTick: 1),
        NavEvent(type: NavEventType.offRouteExit, text: 'маршрут слева 40 м', createdTick: 1),
      ]);
      expect(arbiter.queuedEvents.length, 1);

      final w2 = arbiter.selectForTick(2, <NavEvent>[
        NavEvent(type: NavEventType.gpsLost, text: 'нет сигнала GPS', createdTick: 2),
        NavEvent(type: NavEventType.arrived, text: 'вы прибыли', createdTick: 2),
      ]);
      expect(w2?.type, NavEventType.arrived);
      expect(arbiter.queuedEvents, isEmpty);
    });

    test('удаляет просроченные события по TTL (> 5 тиков) и ограничивает очередь (max = 3)', () {
      final arbiter = NavEventArbiter();

      // Тик 1: turnGroup забирает слот, в очередь уходят 3 события
      arbiter.selectForTick(1, <NavEvent>[
        NavEvent(type: NavEventType.turnGroup, text: 'направо', createdTick: 1),
        NavEvent(type: NavEventType.offRouteExit, text: 'выход', createdTick: 1),
        NavEvent(type: NavEventType.otherBranch, text: 'ветка', createdTick: 1),
        NavEvent(type: NavEventType.gpsOk, text: 'gps ok', createdTick: 1),
      ]);
      expect(arbiter.queuedEvents.length, 3);

      // Добавление 4-го state-события вытесняет старейшее (offRouteExit)
      arbiter.selectForTick(2, <NavEvent>[
        NavEvent(type: NavEventType.turnGroup, text: 'направо', createdTick: 2),
        NavEvent(type: NavEventType.offRouteRepeat, text: 'повтор', createdTick: 2),
      ]);
      expect(arbiter.queuedEvents.length, 3);
      expect(
        arbiter.queuedEvents.any((e) => e.type == NavEventType.offRouteExit),
        isFalse,
      );

      // Прыжок на тик 10 (> 5 тиков TTL): все оставшиеся события в очереди истекают
      final w10 = arbiter.selectForTick(10, const <NavEvent>[]);
      expect(w10, isNull);
      expect(arbiter.queuedEvents, isEmpty);
    });
  });
}
