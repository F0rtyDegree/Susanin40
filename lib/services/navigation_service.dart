import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:mapsforge_flutter_core/model.dart';
import '../config/app_config.dart';
import '../models/gps_models.dart';
import '../models/nav_event.dart';
import '../models/navigation_state.dart';
import '../models/road_models.dart';
import '../utils/geo.dart';
import 'gps_manager.dart';
import 'log_service.dart';
import 'nav_announcer.dart';
import 'nav_event_arbiter.dart';
import 'road_classifier.dart';
import 'route_map_matcher.dart';
import 'route_matcher_engine.dart';
import 'route_service.dart';
import 'settings_service.dart';
import 'track_recorder.dart';

/// Ядро навигации в реальном времени (16-шаговый конвейер, §4.2–§4.6, §8 T3).
class NavigationService {
  final RouteService routeService;
  final RouteMapMatcher mapMatcher;
  final RouteMatcherEngine? testEngine;
  final GpsManager gpsManager;
  final NavAnnouncer announcer;
  final LogService? log;
  final TrackRecorder trackRecorder;
  final SettingsService settingsService;
  final NavEventArbiter _arbiter;
  final ValueNotifier<NavigationState?> _state =
      ValueNotifier<NavigationState?>(null);
  StreamSubscription? _rawFixSub;
  StreamSubscription? _tickSub;
  NavigationPhase _phase = NavigationPhase.waitingGps;
  String? _buildProgressText;
  String? _errorMessage;
  MatchResult? _matchResult;
  bool _buildDone = false;
  final Set _announcedKeys = {};
  ActiveGroup? _activeGroup;
  double? _lastSOnRouteM;
  double _lastGroupAnchorM = 0.0;
  bool _finishArmed = false;
  int _corridorDebounceCounter = 0;
  bool? _onRouteStable;
  int _gpsLostCounter = 0;
  bool _gpsLostAnnounced = false;
  DateTime? _lastOffRouteMsgTime;
  bool _offRouteRepeatDone = false;
  bool _otherBranchMsgDone = false;
  double _currentSOnRouteM = 0.0;
  double _distanceToRouteM = 0.0;
  int _passedPoints = 0;
  LatLong? _lastValidCoord;
  double? _lastValidCourseDeg;
  LatLong? _lastProjectedCoord;
  NavigationService({
    required this.routeService,
    required this.mapMatcher,
    this.testEngine,
    required this.gpsManager,
    required this.announcer,
    this.log,
    required this.trackRecorder,
    required this.settingsService,
  }) : _arbiter = NavEventArbiter(log: log);
  ValueListenable<NavigationState?> get state => _state;
  NavigationState? get currentState => _state.value;
  NavigationSettings get _cfg => settingsService.current;

  /// Запускает сессию навигации (§8 T3).
  Future start({
    required String mapLocalPath,
    bool appendTrack = false,
    bool useInternalGpsTimer = true,
  }) async {
    if (!routeService.isLoaded) {
      throw StateError('Маршрут не загружен в RouteService');
    }
    _resetState();
    _phase = NavigationPhase.waitingGps;
    _buildProgressText = 'Подготовка карты...';
    await settingsService.setRecordingTrack(true);
    await trackRecorder.start(append: appendTrack);
    _rawFixSub = gpsManager.rawFixes.listen((GpsFix fix) {
      unawaited(
        trackRecorder.recordPoint(
          fix.lat,
          fix.lon,
          timestamp: fix.timestampUtc,
        ),
      );
    });
    _tickSub = gpsManager.ticks.listen((GpsTick tick) {
      unawaited(processTick(tick));
    });
    _publishState();
    unawaited(_runMapBuild(mapLocalPath));
    try {
      await gpsManager.start(useInternalTimer: useInternalGpsTimer);
    } catch (e) {
      _phase = NavigationPhase.error;
      _errorMessage = 'Ошибка запуска GPS: $e';
      log?.error(_errorMessage!);
      _publishState();
    }
  }

  void _resetState() {
    _arbiter.clearQueue();
    _phase = NavigationPhase.waitingGps;
    _buildProgressText = null;
    _errorMessage = null;
    _matchResult = null;
    _buildDone = false;
    _announcedKeys.clear();
    _activeGroup = null;
    _lastSOnRouteM = null;
    _lastGroupAnchorM = 0.0;
    _finishArmed = false;
    _corridorDebounceCounter = 0;
    _onRouteStable = null;
    _gpsLostCounter = 0;
    _gpsLostAnnounced = false;
    _lastOffRouteMsgTime = null;
    _offRouteRepeatDone = false;
    _otherBranchMsgDone = false;
    _currentSOnRouteM = 0.0;
    _distanceToRouteM = 0.0;
    _passedPoints = 0;
    _lastValidCoord = null;
    _lastValidCourseDeg = null;
    _lastProjectedCoord = null;
  }

  Future _runMapBuild(String mapLocalPath) async {
    try {
      final MatchResult res;
      if (testEngine != null) {
        res = await testEngine!.build(
          route: routeService.points,
          geomTurnsEnabled: _cfg.geomTurnsEnabled,
          onProgress: (msg) {
            _buildProgressText = msg;
            _publishState();
          },
        );
      } else {
        res = await mapMatcher.build(
          route: routeService.points,
          mapLocalPath: mapLocalPath,
          geomTurnsEnabled: _cfg.geomTurnsEnabled,
          onProgress: (msg) {
            _buildProgressText = msg;
            _publishState();
          },
        );
      }
      for (final w in res.warnings) {
        log?.warn('[MapMatcher] $w');
      }
      _matchResult = res;
      _buildDone = true;
      _buildProgressText = null;
      log?.info(
        'Карта подготовлена: узлов=${res.junctions.length}, геом.поворотов=res.geomTurns.length, якорей={res.anchors.length}',
      );
      _publishState();
    } catch (e) {
      if (_phase == NavigationPhase.arrived) return;
      _phase = NavigationPhase.error;
      _errorMessage = e is TimeoutException
          ? 'Подготовка карты заняла слишком много времени'
          : 'Не удалось подготовить карту: $e';
      log?.error(_errorMessage!);
      _publishState();
    }
  }

  /// Выполняет 16-шаговый конвейер на одном тике GPS (§8 T3).
  Future<void> processTick(GpsTick tick) async {
    final DateTime nowUtc = tick.tickTimeUtc;
    final List<NavEvent> incomingEvents = <NavEvent>[];

    if (!gpsManager.isRunning && tick.rawFix != null) {
      await trackRecorder.recordPoint(
        tick.rawFix!.lat,
        tick.rawFix!.lon,
        timestamp: tick.rawFix!.timestampUtc,
      );
    }
    if (_phase == NavigationPhase.arrived || _phase == NavigationPhase.error) {
      _publishState();
      return;
    }
    if (!tick.hasValidFix) {
      _checkOffRouteRepeat(nowUtc, tick.tickIndex, incomingEvents);
      _evaluateGpsEvents(
        hasValidFix: false,
        tickIndex: tick.tickIndex,
        out: incomingEvents,
      );
      await _arbitrateAndAnnounce(tick.tickIndex, incomingEvents);
      _publishState();
      return;
    }
    final GpsFix fix = tick.validFix!;
    _lastValidCoord = fix.latLong;
    _lastValidCourseDeg = tick.courseDeg;
    if (_phase == NavigationPhase.waitingGps) {
      if (!_buildDone) {
        _gpsLostCounter = 0;
        _publishState();
        return;
      }
      final globalProj = routeService.projectOnRoute(fix.latLong)!;
      _currentSOnRouteM = globalProj.sOnRouteM;
      _lastSOnRouteM = _currentSOnRouteM;
      _distanceToRouteM = globalProj.distanceToRouteM;
      _lastProjectedCoord = LatLong(
        globalProj.projectedLat,
        globalProj.projectedLon,
      );
      final bool startedOnRoute = _distanceToRouteM <= _cfg.corridorM;
      _onRouteStable = startedOnRoute;
      _corridorDebounceCounter = 0;
      _passedPoints = _countPassedPoints(_currentSOnRouteM);
      _lastGroupAnchorM = _currentSOnRouteM;
      _phase = NavigationPhase.navigating;
      log?.info(
        'Старт навигации: s=${_currentSOnRouteM.toStringAsFixed(1)} м, '
        'd=${_distanceToRouteM.toStringAsFixed(1)} м, onRoute=$startedOnRoute',
      );
      if (!startedOnRoute) {
        _lastOffRouteMsgTime = nowUtc;
        _offRouteRepeatDone = false;
        _otherBranchMsgDone = false;
        incomingEvents.add(
          NavEvent(
            type: NavEventType.offRouteExit,
            text: _formatOffRouteText(
              userPos: fix.latLong,
              projectedPos: _lastProjectedCoord!,
              courseDeg: tick.courseDeg,
              distanceM: _distanceToRouteM,
            ),
            createdTick: tick.tickIndex,
          ),
        );
        _checkOtherBranch(fix.latLong, tick.tickIndex, incomingEvents);
      }
      _applyAheadReset(tick.tickIndex);
      _updateFinishArmed(fix.latLong);
      if (await _checkArrival(
        fix.latLong,
        _currentSOnRouteM,
        tick.tickIndex,
        incomingEvents,
      )) {
        return;
      }
      if (_onRouteStable == true) {
        _evaluateManeuverGroup(tick.tickIndex, incomingEvents);
      }
      await _arbitrateAndAnnounce(tick.tickIndex, incomingEvents);
      _publishState();
      return;
    }
    final ProjectionResult? globalProj = routeService.projectOnRoute(
      fix.latLong,
    );
    if (globalProj == null) {
      _publishState();
      return;
    }
    double sForFinish;
    if (_onRouteStable == true) {
      final stickyProj = routeService.projectInWindow(
        fix.latLong,
        centerS: _lastSOnRouteM ?? _currentSOnRouteM,
        windowHalfM: _cfg.projectionWindowM,
      )!;
      _currentSOnRouteM = stickyProj.sOnRouteM;
      _lastSOnRouteM = _currentSOnRouteM;
      _distanceToRouteM = stickyProj.distanceToRouteM;
      _lastProjectedCoord = LatLong(
        stickyProj.projectedLat,
        stickyProj.projectedLon,
      );
      sForFinish = _currentSOnRouteM;
    } else {
      _distanceToRouteM = globalProj.distanceToRouteM;
      _lastProjectedCoord = LatLong(
        globalProj.projectedLat,
        globalProj.projectedLon,
      );
      sForFinish = globalProj.sOnRouteM;
    }
    final bool prevStable = _onRouteStable ?? true;
    final bool candidateOnRoute = prevStable
        ? (_distanceToRouteM <= _cfg.corridorM)
        : (_distanceToRouteM <= _cfg.corridorEnterRatio * _cfg.corridorM);
    bool newStable = prevStable;
    if (candidateOnRoute != prevStable) {
      _corridorDebounceCounter++;
      if (_corridorDebounceCounter >= _cfg.corridorDebounceTicks) {
        newStable = candidateOnRoute;
        _corridorDebounceCounter = 0;
      }
    } else {
      _corridorDebounceCounter = 0;
    }
    _onRouteStable = newStable;
    if (!prevStable && newStable) {
      final double frozenS = _currentSOnRouteM;
      final double newS = globalProj.sOnRouteM;
      _currentSOnRouteM = newS;
      _lastSOnRouteM = newS;
      _distanceToRouteM = globalProj.distanceToRouteM;
      _lastProjectedCoord = LatLong(
        globalProj.projectedLat,
        globalProj.projectedLon,
      );
      sForFinish = newS;
      if ((newS - frozenS).abs() > AppConfig.branchJumpM) {
        log?.info(
          'Смена ветки при возврате: |${newS.toStringAsFixed(0)} - ${frozenS.toStringAsFixed(0)}| > ${AppConfig.branchJumpM} м, сброс якорей',
        );
        _announcedKeys.clear();
        _activeGroup = null;
        _lastGroupAnchorM = newS;
      }
    }
    if (prevStable && !newStable) {
      _lastOffRouteMsgTime = nowUtc;
      _offRouteRepeatDone = false;
      _otherBranchMsgDone = false;
      incomingEvents.add(
        NavEvent(
          type: NavEventType.offRouteExit,
          text: _formatOffRouteText(
            userPos: fix.latLong,
            projectedPos: _lastProjectedCoord!,
            courseDeg: tick.courseDeg,
            distanceM: _distanceToRouteM,
          ),
          createdTick: tick.tickIndex,
        ),
      );
      _checkOtherBranch(fix.latLong, tick.tickIndex, incomingEvents);
    } else if (!prevStable && newStable) {
      _lastOffRouteMsgTime = null;
      _offRouteRepeatDone = false;
      _otherBranchMsgDone = false;
      incomingEvents.add(
        NavEvent(
          type: NavEventType.offRouteReturn,
          text: 'вы вернулись на маршрут',
          createdTick: tick.tickIndex,
        ),
      );
    } else if (!newStable) {
      _checkOffRouteRepeat(nowUtc, tick.tickIndex, incomingEvents);
    }
    _applyAheadReset(tick.tickIndex);
    if (newStable) {
      final int counted = _countPassedPoints(_currentSOnRouteM);
      if (counted > _passedPoints) {
        _passedPoints = counted;
      }
    }
    _updateFinishArmed(fix.latLong);
    if (await _checkArrival(
      fix.latLong,
      sForFinish,
      tick.tickIndex,
      incomingEvents,
    )) {
      return;
    }
    if (newStable) {
      _evaluateManeuverGroup(tick.tickIndex, incomingEvents);
    }
    _evaluateGpsEvents(
      hasValidFix: true,
      tickIndex: tick.tickIndex,
      out: incomingEvents,
    );
    await _arbitrateAndAnnounce(tick.tickIndex, incomingEvents);
    _publishState();
  }

  int _countPassedPoints(double s) {
    final cum = routeService.cumulative;
    int count = 0;
    for (int i = 0; i < cum.length; i++) {
      if (s > cum[i]) {
        count++;
      } else {
        break;
      }
    }
    return count;
  }

  void _applyAheadReset(int tickIndex) {
    if (_activeGroup == null &&
        _currentSOnRouteM > _lastGroupAnchorM + AppConfig.resetAheadM) {
      _announcedKeys.clear();
      _lastGroupAnchorM = _currentSOnRouteM;
      log?.debug(
        'Tick #tickIndex: сброс announcedKeys по уходу вперёд (s={_currentSOnRouteM.toStringAsFixed(0)} м)',
      );
    }
  }

  void _updateFinishArmed(LatLong userPos) {
    if (_finishArmed) return;
    final lastPt = routeService.points.last;
    final distToFinish = distanceMeters(userPos, lastPt);
    if (distToFinish > _cfg.finishRadiusM) {
      _finishArmed = true;
      log?.info(
        'FinishArmed установлен (dist=${distToFinish.toStringAsFixed(1)} м)',
      );
    }
  }

  Future _checkArrival(
    LatLong userPos,
    double sForFinish,
    int tickIndex,
    List incomingEvents,
  ) async {
    if (!_finishArmed) return false;
    final lastPt = routeService.points.last;
    final distToFinish = distanceMeters(userPos, lastPt);
    final remainingByLine = routeService.totalLengthM - sForFinish;
    if (distToFinish <= _cfg.finishRadiusM &&
        remainingByLine <= AppConfig.finishGateM) {
      _phase = NavigationPhase.arrived;
      _passedPoints = routeService.points.length;
      _currentSOnRouteM = routeService.totalLengthM;
      _activeGroup = null;
      _arbiter.clearQueue(reason: 'финиш маршрута');
      final arrivedEvent = NavEvent(
        type: NavEventType.arrived,
        text: 'вы прибыли',
        createdTick: tickIndex,
      );
      log?.info(
        'Прибытие на финиш (dist=${distToFinish.toStringAsFixed(1)} м)',
      );
      await announcer.announce(arrivedEvent);
      _publishState();
      return true;
    }
    return false;
  }

  void _checkOffRouteRepeat(
    DateTime nowUtc,
    int tickIndex,
    List incomingEvents,
  ) {
    if (_onRouteStable != false) return;
    if (_offRouteRepeatDone || _lastOffRouteMsgTime == null) return;
    final elapsedSec = nowUtc.difference(_lastOffRouteMsgTime!).inSeconds;
    if (elapsedSec >= AppConfig.offrouteRepeatSec) {
      _offRouteRepeatDone = true;
      final String text =
          (_lastValidCoord != null && _lastProjectedCoord != null)
          ? _formatOffRouteText(
              userPos: _lastValidCoord!,
              projectedPos: _lastProjectedCoord!,
              courseDeg: _lastValidCourseDeg,
              distanceM: _distanceToRouteM,
            )
          : 'маршрут в ${_roundTo10M(_distanceToRouteM)} м';
      incomingEvents.add(
        NavEvent(
          type: NavEventType.offRouteRepeat,
          text: text,
          createdTick: tickIndex,
        ),
      );
    }
  }

  void _checkOtherBranch(LatLong userPos, int tickIndex, List incomingEvents) {
    if (_otherBranchMsgDone) return;
    final candidates = routeService.projectCandidates(userPos);
    if (candidates.length < 2) return;
    final best = candidates.first;
    for (int i = 1; i < candidates.length; i++) {
      final other = candidates[i];
      final distDiff = (other.distanceToRouteM - best.distanceToRouteM).abs();
      final sDiff = (other.sOnRouteM - best.sOnRouteM).abs();
      if (distDiff < AppConfig.otherBranchDistDiffM &&
          sDiff > AppConfig.otherBranchSDiffM) {
        _otherBranchMsgDone = true;
        incomingEvents.add(
          NavEvent(
            type: NavEventType.otherBranch,
            text: 'рядом другая ветка',
            createdTick: tickIndex,
          ),
        );
        break;
      }
    }
  }

  String _formatOffRouteText({
    required LatLong userPos,
    required LatLong projectedPos,
    required double? courseDeg,
    required double distanceM,
  }) {
    final int distRounded = _roundTo10M(distanceM);
    if (courseDeg == null) {
      return 'маршрут в $distRounded м';
    }
    final double bearingToProj = bearingDeg(userPos, projectedPos);
    final double rel = normalizeAngle(bearingToProj - courseDeg);
    if (rel.abs() < _cfg.corridorSideThresholdDeg) {
      return 'маршрут в $distRounded м';
    }
    final String side = rel > 0 ? 'справа' : 'слева';
    return 'маршрут $side $distRounded м';
  }

  int _roundTo10M(double meters) {
    final rounded = (meters / 10.0).round() * 10;
    return max(10, rounded);
  }

  void _evaluateManeuverGroup(int tickIndex, List incomingEvents) {
    final match = _matchResult;
    if (match == null) return;
    final currentGroup = _activeGroup;
    if (currentGroup != null &&
        _currentSOnRouteM >= currentGroup.anchorSOnRouteM) {
      final bool had30 = currentGroup.firedStages.contains(
        ApproachStage.approach30,
      );
      _announcedKeys.addAll(currentGroup.members);
      _lastGroupAnchorM = currentGroup.anchorSOnRouteM;
      _activeGroup = null;
      log?.info(
        'Группа завершена (s=${currentGroup.anchorSOnRouteM.toStringAsFixed(0)} м)'
        '${had30 ? "" : " без этапа 30 м"}',
      );
    }
    if (_activeGroup == null) {
      final voicedAnchors = match.anchors.where((a) => a.isVoiced).toList();
      NavAnchor? nextAnchor;
      for (final a in voicedAnchors) {
        final AnchorKey key = (a.kind, a.index, a.passIndex);
        if (a.sOnRouteM > _currentSOnRouteM && !_announcedKeys.contains(key)) {
          nextAnchor = a;
          break;
        }
      }
      if (nextAnchor != null) {
        final AnchorKey anchorKey =
            (nextAnchor.kind, nextAnchor.index, nextAnchor.passIndex);
        final List<AnchorKey> members = <AnchorKey>[anchorKey];
        final List<String> texts = <String>[_anchorText(match, nextAnchor)];

        for (final a in voicedAnchors) {
          if (members.length >= AppConfig.groupMax) break;
          final AnchorKey k = (a.kind, a.index, a.passIndex);
          if (k == anchorKey || _announcedKeys.contains(k)) continue;
          if (a.sOnRouteM > nextAnchor.sOnRouteM &&
              a.sOnRouteM - nextAnchor.sOnRouteM <= _cfg.groupRadiusM) {
            members.add(k);
            texts.add(_anchorText(match, a));
          }
        }

        _activeGroup = ActiveGroup(
          anchorKey: anchorKey,
          anchorSOnRouteM: nextAnchor.sOnRouteM,
          members: members,
          commandText: RoadClassifier.formatGroupCommand(texts),
          steps: members.length,
        );
      }
    }
    final group = _activeGroup;
    if (group == null) return;

    final double d = group.anchorSOnRouteM - _currentSOnRouteM;
    if (d > _cfg.warn2M &&
        d <= _cfg.warn1M &&
        !group.firedStages.contains(ApproachStage.approach70)) {
      group.firedStages.add(ApproachStage.approach70);
      final int distPrefix = _cfg.warn1M.round();
      incomingEvents.add(
        NavEvent(
          type: NavEventType.turnGroup,
          text: 'через $distPrefix м ${group.commandText}',

          atM: group.anchorSOnRouteM,
          stage: ApproachStage.approach70,
          steps: group.steps,
          createdTick: tickIndex,
        ),
      );
    } else if (d > 0 &&
        d <= _cfg.warn2M &&
        !group.firedStages.contains(ApproachStage.approach30)) {
      group.firedStages.add(ApproachStage.approach30);
      incomingEvents.add(
        NavEvent(
          type: NavEventType.turnGroup,
          text: group.commandText,
          atM: group.anchorSOnRouteM,
          stage: ApproachStage.approach30,
          steps: group.steps,
          createdTick: tickIndex,
        ),
      );
    }
  }

  String _anchorText(MatchResult match, NavAnchor anchor) {
    if (anchor.kind == 0) {
      return match.junctions[anchor.index].passes[anchor.passIndex].text;
    }
    return match.geomTurns[anchor.index].text;
  }

  void _evaluateGpsEvents({
    required bool hasValidFix,
    required int tickIndex,
    required List out,
  }) {
    if (!hasValidFix) {
      _gpsLostCounter++;
      if (_phase != NavigationPhase.waitingGps &&
          _cfg.gpsMessagesEnabled &&
          !_gpsLostAnnounced &&
          _gpsLostCounter >= _cfg.gpsLostIntervals) {
        _gpsLostAnnounced = true;
        out.add(
          NavEvent(
            type: NavEventType.gpsLost,
            text: 'нет сигнала GPS',
            createdTick: tickIndex,
          ),
        );
      }
    } else {
      final bool wasLost = _gpsLostAnnounced;
      _gpsLostCounter = 0;
      _gpsLostAnnounced = false;
      if (wasLost &&
          _phase != NavigationPhase.waitingGps &&
          _cfg.gpsMessagesEnabled) {
        out.add(
          NavEvent(
            type: NavEventType.gpsOk,
            text: 'GPS активен',
            createdTick: tickIndex,
          ),
        );
      }
    }
  }
  Future<void> _arbitrateAndAnnounce(
    int tickIndex,
    List<NavEvent> incomingEvents,
  ) async {
    final selected = _arbiter.selectForTick(tickIndex, incomingEvents);
    if (selected != null) {
      await announcer.announce(selected);
    }
  }

  void _publishState() {
    final totalPts = routeService.points.length;
    final remainingM = max(0.0, routeService.totalLengthM - _currentSOnRouteM);

    String nextText = '—';
    if (_phase == NavigationPhase.navigating) {
      final group = _activeGroup;
      if (group != null) {
        final int distToAnchor =
            max(0, (group.anchorSOnRouteM - _currentSOnRouteM).round());
        nextText = 'через $distToAnchor м ${group.commandText}';
      } else if (_matchResult != null) {
        for (final a in _matchResult!.anchors) {
          final key = (a.kind, a.index, a.passIndex);
          if (a.isVoiced &&
              a.sOnRouteM > _currentSOnRouteM &&
              !_announcedKeys.contains(key)) {
            final int dist = max(0, (a.sOnRouteM - _currentSOnRouteM).round());
            nextText = 'через $dist м ${_anchorText(_matchResult!, a)}';
            break;
          }
        }
      }
    }

    _state.value = NavigationState(
      phase: _phase,
      buildProgressText: _buildProgressText,
      errorMessage: _errorMessage,
      onRoute: _onRouteStable ?? true,
      gpsLost: _gpsLostAnnounced || _gpsLostCounter >= _cfg.gpsLostIntervals,
      distanceToRouteM: _distanceToRouteM,
      nextManeuverText: nextText,
      passedPoints: _passedPoints,
      totalPoints: totalPts,
      recordedTrackDistanceM: trackRecorder.recordedDistanceM,
      remainingDistanceM: remainingM,
      matchResult: _matchResult,
    );
  }

  Future stopAndSave() async {
    await _tickSub?.cancel();
    _tickSub = null;
    await _rawFixSub?.cancel();
    _rawFixSub = null;
    await gpsManager.stop();
    await announcer.stop();
    await trackRecorder.stop();
  }

  Future dispose() async {
    await stopAndSave();
    _state.dispose();
  }
}
