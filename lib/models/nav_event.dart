/// Класс события навигации (§2, §8 T2).
enum NavEventClass {
  /// Одноразовые семантические переходы, обязательны к доставке (через очередь).
  state,

  /// Дистанционные события (turn/group), могут отбрасываться.
  proximity,
}

/// Типы событий в строгом порядке убывания приоритета (§8 T2):
/// arrived > gpsLost > turnGroup > offRouteExit > offRouteRepeat > otherBranch > offRouteReturn > gpsOk
enum NavEventType {
  arrived(priority: 100, eventClass: NavEventClass.state),
  gpsLost(priority: 90, eventClass: NavEventClass.state),
  turnGroup(priority: 80, eventClass: NavEventClass.proximity),
  offRouteExit(priority: 70, eventClass: NavEventClass.state),
  offRouteRepeat(priority: 60, eventClass: NavEventClass.state),
  otherBranch(priority: 50, eventClass: NavEventClass.state),
  offRouteReturn(priority: 40, eventClass: NavEventClass.state),
  gpsOk(priority: 30, eventClass: NavEventClass.state);

  final int priority;
  final NavEventClass eventClass;

  const NavEventType({
    required this.priority,
    required this.eventClass,
  });
}

/// Этап предупреждения для proximity-событий (§4.2).
enum ApproachStage {
  approach70,
  approach30,
}

/// Событие навигации для озвучивания или вывода на экран (§8 T2).
class NavEvent {
  final NavEventType type;
  final int priority;
  final String text;
  final double? atM;
  final ApproachStage? stage;
  final int steps;
  final NavEventClass eventClass;
  final int createdTick;

  NavEvent({
    required this.type,
    required this.text,
    this.atM,
    this.stage,
    this.steps = 1,
    this.createdTick = 0,
  })  : priority = type.priority,
        eventClass = type.eventClass;

  @override
  String toString() =>
      'NavEvent(type=${type.name}, priority=$priority, text="$text", atM=$atM, stage=${stage?.name}, tick=$createdTick)';
}
