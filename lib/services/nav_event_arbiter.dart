import '../config/app_config.dart';
import '../models/nav_event.dart';
import 'log_service.dart';

/// Арбитр событий навигации и FIFO-очередь state-событий (§8 T2).
class NavEventArbiter {
  final LogService? _log;
  final List<NavEvent> _stateQueue = <NavEvent>[];

  NavEventArbiter({LogService? log}) : _log = log;

  List<NavEvent> get queuedEvents => List<NavEvent>.unmodifiable(_stateQueue);

  /// Очищает очередь полностью (вызывается при прибытии и сбросе сессии).
  void clearQueue({String? reason}) {
    if (_stateQueue.isNotEmpty) {
      _log?.debug(
        'Очередь state-событий очищена (${_stateQueue.length} шт.)${reason != null ? ': $reason' : ''}',
      );
      _stateQueue.clear();
    }
  }

  /// Принимает новые события текущего тика [incoming] на тике [currentTick]
  /// и возвращает единственное событие для озвучивания на этом тике (или null).
  NavEvent? selectForTick(int currentTick, List<NavEvent> incoming) {
    // 1. Очистка истёкших по TTL событий из очереди
    _evictExpired(currentTick);

    // 2. Обработка взаимных отмен и постановка новых state-событий в очередь
    final List<NavEvent> proximityCandidates = <NavEvent>[];

    for (final event in incoming) {
      if (event.type == NavEventType.arrived) {
        clearQueue(reason: 'прибытие (arrived)');
        return event;
      }

      if (event.eventClass == NavEventClass.state) {
        _applyCancellationsFor(event.type);
        _enqueueStateEvent(event);
      } else {
        proximityCandidates.add(event);
      }
    }

    // 3. Собираем всех кандидатов: текущая очередь state + proximity этого тика
    final List<_Candidate> all = <_Candidate>[];
    for (int i = 0; i < _stateQueue.length; i++) {
      all.add(_Candidate(event: _stateQueue[i], fromQueueIndex: i));
    }
    for (final prox in proximityCandidates) {
      all.add(_Candidate(event: prox, fromQueueIndex: null));
    }

    if (all.isEmpty) return null;

    // 4. Сортировка по приоритету (убывание), затем по atM (возрастание), затем FIFO
    all.sort((a, b) {
      final cmpPrio = b.event.priority.compareTo(a.event.priority);
      if (cmpPrio != 0) return cmpPrio;

      final aM = a.event.atM ?? double.infinity;
      final bM = b.event.atM ?? double.infinity;
      final cmpM = aM.compareTo(bM);
      if (cmpM != 0) return cmpM;

      return a.event.createdTick.compareTo(b.event.createdTick);
    });

    final _Candidate winner = all.first;

    // Если победитель из очереди — извлекаем его
    if (winner.fromQueueIndex != null) {
      _stateQueue.removeAt(winner.fromQueueIndex!);
    }

    // Логируем отброшенные proximity-события (§8 T2)
    for (int i = 1; i < all.length; i++) {
      final loser = all[i];
      if (loser.event.eventClass == NavEventClass.proximity) {
        _log?.debug(
          'Proximity-событие отброшено (${loser.event.type.name}: "${loser.event.text}"): '
          'вытеснено более приоритетным ${winner.event.type.name}',
        );
      }
    }

    return winner.event;
  }

  void _evictExpired(int currentTick) {
    if (_stateQueue.isEmpty) return;
    _stateQueue.removeWhere((e) {
      final age = currentTick - e.createdTick;
      if (age > AppConfig.stateEventTtlTicks) {
        _log?.warn(
          'State-событие ${e.type.name} ("${e.text}") истекло по TTL ($age > ${AppConfig.stateEventTtlTicks} тиков)',
        );
        return true;
      }
      return false;
    });
  }

  /// Правила отмены устаревших событий при генерации нового (§8 T2).
  void _applyCancellationsFor(NavEventType newType) {
    switch (newType) {
      case NavEventType.offRouteReturn:
        _removeTypes(
          const <NavEventType>{
            NavEventType.offRouteExit,
            NavEventType.offRouteRepeat,
            NavEventType.otherBranch,
          },
          reason: 'возврат на маршрут (offRouteReturn)',
        );
        break;
      case NavEventType.offRouteExit:
        _removeTypes(
          const <NavEventType>{NavEventType.offRouteReturn},
          reason: 'повторный выход из коридора (offRouteExit)',
        );
        break;
      case NavEventType.gpsOk:
        _removeTypes(
          const <NavEventType>{NavEventType.gpsLost},
          reason: 'восстановление GPS (gpsOk)',
        );
        break;
      default:
        break;
    }
  }

  void _removeTypes(Set<NavEventType> typesToRemove, {required String reason}) {
    _stateQueue.removeWhere((e) {
      if (typesToRemove.contains(e.type)) {
        _log?.debug('Отменено недоставленное событие ${e.type.name}: $reason');
        return true;
      }
      return false;
    });
  }

  void _enqueueStateEvent(NavEvent event) {
    // Дедупликация по типу: свежее вытесняет старое, текст обновляется (§8 T2)
    final existingIdx = _stateQueue.indexWhere((e) => e.type == event.type);
    if (existingIdx >= 0) {
      _stateQueue.removeAt(existingIdx);
      _log?.debug('Обновлено state-событие в очереди: ${event.type.name} -> "${event.text}"');
    }

    // Ограничение размера очереди state_queue_max (3) (§8 T2)
    while (_stateQueue.length >= AppConfig.stateQueueMax) {
      final evicted = _stateQueue.removeAt(0);
      _log?.warn(
        'Переполнение очереди state-событий (max=${AppConfig.stateQueueMax}): '
        'вытеснено старейшее ${evicted.type.name} ("${evicted.text}")',
      );
    }

    _stateQueue.add(event);
  }
}

class _Candidate {
  final NavEvent event;
  final int? fromQueueIndex;

  const _Candidate({
    required this.event,
    required this.fromQueueIndex,
  });
}
