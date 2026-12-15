import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:mapsforge_flutter_core/model.dart';
import '../config/app_config.dart';
import '../models/gps_models.dart';
import '../models/nav_event.dart';
import '../models/navigation_state.dart';
import '../models/road_models.dart';
import '../models/track_poi.dart';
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
  final Set<AnchorKey> _announcedKeys = <AnchorKey>{};
  final Set<AnchorKey> _everPassedKeys = <AnchorKey>{};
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
  double? _rejoinedAtSM;
  double _currentSOnRouteM = 0.0;
  double _distanceToRouteM = 0.0;
  int _passedPoints = 0;
  LatLong? _lastValidCoord;
  double? _lastValidCourseDeg;
  double? _lastValidSpeedMps;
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
    _everPassedKeys.clear();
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
    _rejoinedAtSM = null;
    _currentSOnRouteM = 0.0;
    _distanceToRouteM = 0.0;
    _passedPoints = 0;
    _lastValidCoord = null;
    _lastValidCourseDeg = null;
    _lastValidSpeedMps = null;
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
        'Карта подготовлена: узлов=${res.junctions.length}, геом.поворотов=${res.geomTurns.length}, якорей=${res.anchors.length}',
      );
      _recordBuildDiagnosticPois(res);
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
    _lastValidSpeedMps = tick.speedMps;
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
      final double effectiveCorridorM =
          _cfg.speedScalingEnabled ? max(_cfg.corridorM, 45.0) : _cfg.corridorM;
      final bool startedOnRoute = _distanceToRouteM <= effectiveCorridorM;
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
    final double effectiveCorridorM =
        _cfg.speedScalingEnabled ? max(_cfg.corridorM, 45.0) : _cfg.corridorM;

    double sForFinish;
    if (_onRouteStable == true) {
      final stickyProj = routeService.projectInWindow(
        fix.latLong,
        centerS: _lastSOnRouteM ?? _currentSOnRouteM,
        windowHalfM: _cfg.projectionWindowM,
        courseDeg: tick.courseDeg,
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
        ? (_distanceToRouteM <= effectiveCorridorM)
        : (_distanceToRouteM <= _cfg.corridorEnterRatio * effectiveCorridorM);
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
      _rejoinedAtSM = _currentSOnRouteM;
      // Сбрасываем активную группу, чтобы пересчитать команду ближайшего узла с учётом реального подхода
      _activeGroup = null;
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
        'Tick #$tickIndex: сброс announcedKeys по уходу вперёд (s=${_currentSOnRouteM.toStringAsFixed(0)} м)',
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
      _everPassedKeys.addAll(currentGroup.members);
      // Помечаем пройденными все сопутствующие якоря (узловые/геометрические дубли) в 25 м
      for (final a in match.anchors) {
        if ((a.sOnRouteM - currentGroup.anchorSOnRouteM).abs() <=
            AppConfig.geomTurnDedupM) {
          final key = (a.kind, a.index, a.passIndex);
          _announcedKeys.add(key);
          _everPassedKeys.add(key);
        }
      }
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
        final AnchorKey anchorKey = (
          nextAnchor.kind,
          nextAnchor.index,
          nextAnchor.passIndex,
        );
        final List<AnchorKey> members = <AnchorKey>[anchorKey];
        final List<String> texts = <String>[_anchorText(match, nextAnchor)];
        final List<double?> angles = <double?>[
          _anchorAngleDeg(match, nextAnchor),
        ];
        final List<double> distances = <double>[nextAnchor.sOnRouteM];
        final List<bool> canMergeFlags = <bool>[
          _canMergeWithPrevious(match, nextAnchor),
        ];
        final List<double?> entryHeadings = <double?>[
          _anchorEntryHeadingDeg(match, nextAnchor),
        ];
        final List<double?> outAzimuths = <double?>[
          _anchorOutAzimuthDeg(match, nextAnchor),
        ];

        for (final a in voicedAnchors) {
          if (members.length >= AppConfig.groupMax) break;
          final AnchorKey k = (a.kind, a.index, a.passIndex);
          if (k == anchorKey || _announcedKeys.contains(k)) continue;
          if (a.sOnRouteM > nextAnchor.sOnRouteM &&
              a.sOnRouteM - nextAnchor.sOnRouteM <= _cfg.groupRadiusM) {
            members.add(k);
            texts.add(_anchorText(match, a));
            angles.add(_anchorAngleDeg(match, a));
            distances.add(a.sOnRouteM);
            canMergeFlags.add(_canMergeWithPrevious(match, a));
            entryHeadings.add(_anchorEntryHeadingDeg(match, a));
            outAzimuths.add(_anchorOutAzimuthDeg(match, a));
          }
        }
        _activeGroup = ActiveGroup(
          anchorKey: anchorKey,
          anchorSOnRouteM: nextAnchor.sOnRouteM,
          members: members,
          commandText: RoadClassifier.formatGroupCommand(
            texts,
            maxMergeGapM: _cfg.groupRadiusM,
            maneuverAnglesDeg: angles,
            maneuverDistancesM: distances,
            maneuverCanMergeWithPrev: canMergeFlags,
            maneuverEntryHeadingsDeg: entryHeadings,
            maneuverOutAzimuthsDeg: outAzimuths,
          ),
          steps: members.length,
        );
      }
    }
    final group = _activeGroup;
    if (group == null) return;
    // Масштабирование дистанции первого предупреждения скоростью (T21): ~10 с упреждения, потолок 150 м
    double effectiveWarn1M = _cfg.warn1M;
    if (_cfg.speedScalingEnabled && _lastValidSpeedMps != null) {
      final double speedScaled = min(
        150.0,
        ((_lastValidSpeedMps! * 10.0) / 10.0).round() * 10.0,
      );
      if (speedScaled > effectiveWarn1M) {
        effectiveWarn1M = speedScaled;
      }
    }
    final double d = group.anchorSOnRouteM - _currentSOnRouteM;
    if (d > _cfg.warn2M &&
        d <= effectiveWarn1M &&
        !group.firedStages.contains(ApproachStage.approach70)) {
      group.firedStages.add(ApproachStage.approach70);
      final int distPrefix = (effectiveWarn1M / 10.0).round() * 10;
      incomingEvents.add(
        NavEvent(
          type: NavEventType.turnGroup,
          text: '$distPrefix ${group.commandText}',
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
      final junction = match.junctions[anchor.index];
      final pass = junction.passes[anchor.passIndex];

      // В первые 150 м после возврата на маршрут пересчитываем входной рукав по реальному курсу (§4.3)
      final rejoinS = _rejoinedAtSM;
      final course = _lastValidCourseDeg;
      if (rejoinS != null &&
          course != null &&
          anchor.sOnRouteM >= rejoinS &&
          anchor.sOnRouteM - rejoinS <= 150.0 &&
          junction.arms.length >= 2) {
        final double expectedEntryArmAzimuth = (course + 180.0) % 360.0;
        int bestEntryArmIdx = pass.wayInArmIndex;
        double bestDiff = double.infinity;

        for (int i = 0; i < junction.arms.length; i++) {
          if (i == pass.wayOutArmIndex) continue;
          final diff =
              normalizeAngle(junction.arms[i].azimuthDeg - expectedEntryArmAzimuth)
                  .abs();
          if (diff < bestDiff) {
            bestDiff = diff;
            bestEntryArmIdx = i;
          }
        }

        if (bestEntryArmIdx != pass.wayInArmIndex && bestDiff <= 45.0) {
          final actualEntryHeading =
              (junction.arms[bestEntryArmIdx].azimuthDeg + 180.0) % 360.0;
          final actualOutAzimuth =
              junction.arms[pass.wayOutArmIndex].azimuthDeg;
          final relAngle = normalizeAngle(actualOutAzimuth - actualEntryHeading);
          return RoadClassifier.formatClockDirection(relAngle);
        }
      }

      return pass.text;
    }
    return match.geomTurns[anchor.index].text;
  }

  double? _anchorAngleDeg(MatchResult match, NavAnchor anchor) {
    if (anchor.kind == 0) {
      final junction = match.junctions[anchor.index];
      final pass = junction.passes[anchor.passIndex];
      final entryHeading =
          (junction.arms[pass.wayInArmIndex].azimuthDeg + 180.0) % 360.0;
      final outAzimuth = junction.arms[pass.wayOutArmIndex].azimuthDeg;
      return normalizeAngle(outAzimuth - entryHeading);
    }
    return match.geomTurns[anchor.index].angleDeg;
  }

  double? _anchorEntryHeadingDeg(MatchResult match, NavAnchor anchor) {
    if (anchor.kind == 0) {
      final junction = match.junctions[anchor.index];
      final pass = junction.passes[anchor.passIndex];
      return (junction.arms[pass.wayInArmIndex].azimuthDeg + 180.0) % 360.0;
    }
    return null;
  }

  double? _anchorOutAzimuthDeg(MatchResult match, NavAnchor anchor) {
    if (anchor.kind == 0) {
      final junction = match.junctions[anchor.index];
      final pass = junction.passes[anchor.passIndex];
      return junction.arms[pass.wayOutArmIndex].azimuthDeg;
    }
    return null;
  }

  /// Топологическое вливание/съезд: на втором узле не меняется класс дороги (wayInLevel == wayOutLevel)
  /// или входная ветка является развязкой (*_link). Съезд с моста (L6 -> L4) возвращает false.
  bool _canMergeWithPrevious(MatchResult match, NavAnchor anchor) {
    if (anchor.kind != 0) return false;
    final junction = match.junctions[anchor.index];
    final pass = junction.passes[anchor.passIndex];
    final inArm = junction.arms[pass.wayInArmIndex];
    final outArm = junction.arms[pass.wayOutArmIndex];
    if (inArm.highway != null && inArm.highway!.endsWith('_link')) {
      return true;
    }
    return pass.wayInLevel == outArm.level;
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
        log?.warn(
          'Сработало «нет сигнала GPS» на tick #$tickIndex '
          '(lostCounter=$_gpsLostCounter, s=${_currentSOnRouteM.toStringAsFixed(0)}м, '
          'всего точек в треке=${trackRecorder.pointCount})',
        );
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
      _recordAnnouncedPoi(selected);
      await announcer.announce(selected);
    }
  }

  void _recordBuildDiagnosticPois(MatchResult res) {
    final now = DateTime.now().toUtc();
    // 1. Немые/отброшенные проходы развилок карты (deg >= 3) -> жёлтые флажки
    for (final j in res.junctions) {
      if (j.degree < 3) continue;
      for (final p in j.passes) {
        if (!p.isManeuver || p.text.isEmpty) {
          final reason = !p.isManeuver
              ? 'отброшен (sameWay или равнозначный)'
              : 'молчим (прямо, нет лучшей боковой)';
          final armsDesc = j.arms
              .map(
                (a) => '${a.azimuthDeg.round()}°(${a.level.name},${a.highway})',
              )
              .join(', ');
          trackRecorder.recordPoi(
            TrackPoi(
              lat: j.latLong.latitude,
              lon: j.latLong.longitude,
              name: '[SILENT_NODE] #${j.index} (deg=${j.degree})',
              description:
                  's=${p.sOnRouteM.round()}m | $reason | arms: $armsDesc',
              symbol: 'Flag, Yellow',
              timestampUtc: now,
            ),
          );
        }
      }
    }
    // 2. Непокрытые изломы маршрута > 30° без якоря -> красные флажки
    for (final item in res.coverage.items) {
      if (!item.hasVoicedAnchor) {
        final pt = _interpolateRouteAtS(item.sOnRouteM);
        trackRecorder.recordPoi(
          TrackPoi(
            lat: pt.latitude,
            lon: pt.longitude,
            name: '[UNCOVERED_BEND] ${item.angleDeg.round()}°',
            description:
                's=${item.sOnRouteM.round()}m | Излом ${item.angleDeg.toStringAsFixed(1)}° без озвучиваемого якоря в 25 м',
            symbol: 'Flag, Red',
            timestampUtc: now,
          ),
        );
      }
    }
  }

  void _recordAnnouncedPoi(NavEvent event) {
    final pos =
        _lastValidCoord ?? _lastProjectedCoord ?? routeService.points.first;
    final String tag;
    switch (event.type) {
      case NavEventType.turnGroup:
        tag = event.stage == ApproachStage.approach70 ? '[70m]' : '[30m]';
        break;
      case NavEventType.offRouteExit:
      case NavEventType.offRouteRepeat:
      case NavEventType.offRouteReturn:
      case NavEventType.otherBranch:
        tag = '[OFF]';
        break;
      case NavEventType.gpsLost:
      case NavEventType.gpsOk:
        tag = '[GPS]';
        break;
      case NavEventType.arrived:
        tag = '[ARRIVED]';
        break;
    }
    trackRecorder.recordPoi(
      TrackPoi(
        lat: pos.latitude,
        lon: pos.longitude,
        name: '$tag ${event.text}',
        description:
            's=${_currentSOnRouteM.round()}m, d_route=${_distanceToRouteM.toStringAsFixed(1)}m, '
            'course=${_lastValidCourseDeg?.round() ?? "null"}',
        symbol: 'Flag, Blue',
        timestampUtc: DateTime.now().toUtc(),
      ),
    );
  }

  void _recordMissedAnchorsOnStop() {
    final match = _matchResult;
    if (match == null) return;
    final now = DateTime.now().toUtc();
    for (final a in match.anchors) {
      if (!a.isVoiced) continue;
      final AnchorKey key = (a.kind, a.index, a.passIndex);
      if (_everPassedKeys.contains(key)) continue;
      final LatLong coord = a.kind == 0
          ? match.junctions[a.index].latLong
          : _interpolateRouteAtS(a.sOnRouteM);
      final String text = _anchorText(match, a);
      trackRecorder.recordPoi(
        TrackPoi(
          lat: coord.latitude,
          lon: coord.longitude,
          name: '[MISSED_ANCHOR] $text',
          description:
              's=${a.sOnRouteM.round()}m, kind=${a.kind} | Не пройден или пропущен (вне коридора / GPS)',
          symbol: 'Flag, Red',
          timestampUtc: now,
        ),
      );
    }
  }

  LatLong _interpolateRouteAtS(double targetS) {
    final pts = routeService.points;
    final cum = routeService.cumulative;
    if (pts.isEmpty) return LatLong(0, 0);
    if (targetS <= 0) return pts.first;
    if (targetS >= cum.last) return pts.last;
    for (int i = 0; i < cum.length - 1; i++) {
      if (targetS >= cum[i] && targetS <= cum[i + 1]) {
        final len = cum[i + 1] - cum[i];
        final t = len > 0 ? ((targetS - cum[i]) / len).clamp(0.0, 1.0) : 0.0;
        return LatLong(
          pts[i].latitude + (pts[i + 1].latitude - pts[i].latitude) * t,
          pts[i].longitude + (pts[i + 1].longitude - pts[i].longitude) * t,
        );
      }
    }
    return pts.last;
  }

  void _publishState() {
    final totalPts = routeService.points.length;
    final remainingM = max(0.0, routeService.totalLengthM - _currentSOnRouteM);
    String nextText = '—';
    if (_phase == NavigationPhase.navigating) {
      final group = _activeGroup;
      if (group != null) {
        final int distToAnchor = max(
          0,
          (group.anchorSOnRouteM - _currentSOnRouteM).round(),
        );
        nextText = '$distToAnchor ${group.commandText}';
      } else if (_matchResult != null) {
        for (final a in _matchResult!.anchors) {
          final key = (a.kind, a.index, a.passIndex);
          if (a.isVoiced &&
              a.sOnRouteM > _currentSOnRouteM &&
              !_announcedKeys.contains(key)) {
            final int dist = max(0, (a.sOnRouteM - _currentSOnRouteM).round());
            nextText = '$dist ${_anchorText(_matchResult!, a)}';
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
    _recordMissedAnchorsOnStop();
    await gpsManager.stop();
    await announcer.stop();
    await trackRecorder.stop();
  }

  Future dispose() async {
    await stopAndSave();
    _state.dispose();
  }
}
