import 'nav_event.dart';
import 'road_models.dart';

/// Фаза жизненного цикла навигации (§4.5, §4.9, §8 T3).
enum NavigationPhase {
  waitingGps,
  navigating,
  arrived,
  error,
}

/// Уникальный ключ якоря ведения: (kind: 0=узел / 1=геометрия, index, passIndex) (§4.2).
typedef AnchorKey = (int kind, int index, int passIndex);

/// Активная двухэтапная группа маневров (§4.2).
class ActiveGroup {
  final AnchorKey anchorKey;
  final double anchorSOnRouteM;
  final List<AnchorKey> members;
  final Set<ApproachStage> firedStages;
  final String commandText;
  final int steps;

  ActiveGroup({
    required this.anchorKey,
    required this.anchorSOnRouteM,
    required this.members,
    required this.commandText,
    required this.steps,
    Set<ApproachStage>? firedStages,
  }) : firedStages = firedStages ?? <ApproachStage>{};
}

/// Снимок состояния навигации для UI (§4.9, §8 T3).
class NavigationState {
  final NavigationPhase phase;
  final String? buildProgressText;
  final String? errorMessage;

  final bool onRoute;
  final bool gpsLost;
  final double distanceToRouteM;

  final String nextManeuverText;
  final int passedPoints;
  final int totalPoints;
  final double recordedTrackDistanceM;
  final double remainingDistanceM;

  final MatchResult? matchResult;

  const NavigationState({
    required this.phase,
    this.buildProgressText,
    this.errorMessage,
    required this.onRoute,
    required this.gpsLost,
    required this.distanceToRouteM,
    required this.nextManeuverText,
    required this.passedPoints,
    required this.totalPoints,
    required this.recordedTrackDistanceM,
    required this.remainingDistanceM,
    this.matchResult,
  });
}
