import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme.dart';

/// Настройки навигации и приложения (§4.11, §8 T21).
class NavigationSettings {
  final String? mapFilePath;
  final String? mapSafUri;
  final String? mapSourceMeta;
  final String? exportDirUri;
  final bool useAllFilesAccess;

  final int gpsIntervalSec;
  final double corridorM;
  final double corridorEnterRatio;
  final int corridorDebounceTicks;
  final double warn1M;
  final double warn2M;
  final bool speedScalingEnabled;
  final double groupRadiusM;
  final double finishRadiusM;
  final double corridorSideThresholdDeg;
  final double projectionWindowM;
  final int gpsValidCount;
  final double gpsValidRadiusM;
  final bool gpsMessagesEnabled;
  final int gpsLostIntervals;
  final int courseLookbackN;
  final int courseMaxLookbackN;
  final double courseMinMoveM;
  final double simplifyToleranceM;
  final bool debugGpxEnabled;
  final bool geomTurnsEnabled;
  final bool ttsEnabled;
  final bool overlayBannerEnabled;
  final AppTheme theme;

  const NavigationSettings({
    this.mapFilePath,
    this.mapSafUri,
    this.mapSourceMeta,
    this.exportDirUri,
    this.useAllFilesAccess = false,
    this.gpsIntervalSec = 1,
    this.corridorM = 30.0,
    this.corridorEnterRatio = 0.8,
    this.corridorDebounceTicks = 2,
    this.warn1M = 70.0,
    this.warn2M = 30.0,
    this.speedScalingEnabled = true,
    this.groupRadiusM = 30.0,
    this.finishRadiusM = 30.0,
    this.corridorSideThresholdDeg = 10.0,
    this.projectionWindowM = 500.0,
    this.gpsValidCount = 3,
    this.gpsValidRadiusM = 20.0,
    this.gpsMessagesEnabled = true,
    this.gpsLostIntervals = 10,
    this.courseLookbackN = 3,
    this.courseMaxLookbackN = 10,
    this.courseMinMoveM = 3.0,
    this.simplifyToleranceM = 5.0,
    this.debugGpxEnabled = false,
    this.geomTurnsEnabled = false,
    this.ttsEnabled = false,
    this.overlayBannerEnabled = true,
    this.theme = AppTheme.white,
  });

  NavigationSettings copyWith({
    String? mapFilePath,
    bool clearMapFilePath = false,
    String? mapSafUri,
    bool clearMapSafUri = false,
    String? mapSourceMeta,
    String? exportDirUri,
    bool clearExportDirUri = false,
    bool? useAllFilesAccess,
    int? gpsIntervalSec,
    double? corridorM,
    double? corridorEnterRatio,
    int? corridorDebounceTicks,
    double? warn1M,
    double? warn2M,
    bool? speedScalingEnabled,
    double? groupRadiusM,
    double? finishRadiusM,
    double? corridorSideThresholdDeg,
    double? projectionWindowM,
    int? gpsValidCount,
    double? gpsValidRadiusM,
    bool? gpsMessagesEnabled,
    int? gpsLostIntervals,
    int? courseLookbackN,
    int? courseMaxLookbackN,
    double? courseMinMoveM,
    double? simplifyToleranceM,
    bool? debugGpxEnabled,
    bool? geomTurnsEnabled,
    bool? ttsEnabled,
    bool? overlayBannerEnabled,
    AppTheme? theme,
  }) {
    return NavigationSettings(
      mapFilePath: clearMapFilePath ? null : (mapFilePath ?? this.mapFilePath),
      mapSafUri: clearMapSafUri ? null : (mapSafUri ?? this.mapSafUri),
      mapSourceMeta: mapSourceMeta ?? this.mapSourceMeta,
      exportDirUri: clearExportDirUri
          ? null
          : (exportDirUri ?? this.exportDirUri),
      useAllFilesAccess: useAllFilesAccess ?? this.useAllFilesAccess,
      gpsIntervalSec: gpsIntervalSec ?? this.gpsIntervalSec,
      corridorM: corridorM ?? this.corridorM,
      corridorEnterRatio: corridorEnterRatio ?? this.corridorEnterRatio,
      corridorDebounceTicks:
          corridorDebounceTicks ?? this.corridorDebounceTicks,
      warn1M: warn1M ?? this.warn1M,
      warn2M: warn2M ?? this.warn2M,
      speedScalingEnabled: speedScalingEnabled ?? this.speedScalingEnabled,
      groupRadiusM: groupRadiusM ?? this.groupRadiusM,
      finishRadiusM: finishRadiusM ?? this.finishRadiusM,
      corridorSideThresholdDeg:
          corridorSideThresholdDeg ?? this.corridorSideThresholdDeg,
      projectionWindowM: projectionWindowM ?? this.projectionWindowM,
      gpsValidCount: gpsValidCount ?? this.gpsValidCount,
      gpsValidRadiusM: gpsValidRadiusM ?? this.gpsValidRadiusM,
      gpsMessagesEnabled: gpsMessagesEnabled ?? this.gpsMessagesEnabled,
      gpsLostIntervals: gpsLostIntervals ?? this.gpsLostIntervals,
      courseLookbackN: courseLookbackN ?? this.courseLookbackN,
      courseMaxLookbackN: courseMaxLookbackN ?? this.courseMaxLookbackN,
      courseMinMoveM: courseMinMoveM ?? this.courseMinMoveM,
      simplifyToleranceM: simplifyToleranceM ?? this.simplifyToleranceM,
      debugGpxEnabled: debugGpxEnabled ?? this.debugGpxEnabled,
      geomTurnsEnabled: geomTurnsEnabled ?? this.geomTurnsEnabled,
      ttsEnabled: ttsEnabled ?? this.ttsEnabled,
      overlayBannerEnabled: overlayBannerEnabled ?? this.overlayBannerEnabled,
      theme: theme ?? this.theme,
    );
  }

  /// Валидация параметров согласно §4.11. Возвращает список ошибок/предупреждений.
  List<String> validate() {
    final List<String> errors = <String>[];

    if (warn2M <= 0 || warn1M <= warn2M) {
      errors.add('Должно выполняться: warn_1_m > warn_2_m > 0');
    }
    if (groupRadiusM > warn2M) {
      errors.add(
        'Радиус группировки (group_radius_m) не должен превышать warn_2_m',
      );
    }
    if (corridorEnterRatio <= 0.0 || corridorEnterRatio >= 1.0) {
      errors.add(
        'Доля входа в коридор (corridor_enter_ratio) должна быть в (0, 1)',
      );
    }
    if (gpsValidCount < 2) {
      errors.add('Окно валидности GPS (gps_valid_count) должно быть >= 2');
    }
    if (gpsIntervalSec < 1 || gpsIntervalSec > 10) {
      errors.add('Интервал GPS (gps_interval_sec) должен быть от 1 до 10 с');
    }
    if (gpsValidRadiusM < 12.0 * gpsIntervalSec) {
      final double maxSpeedKmh = (gpsValidRadiusM / gpsIntervalSec) * 3.6;
      errors.add(
        'Предел скорости валидации GPS (${maxSpeedKmh.toStringAsFixed(0)} км/ч) ниже порога 43 км/ч (gps_valid_radius_m < 12 * gps_interval_sec)',
      );
    }
    if (courseMaxLookbackN < courseLookbackN) {
      errors.add('course_max_lookback_n должно быть >= course_lookback_n');
    }
    if (corridorM <= 0 || finishRadiusM <= 0 || projectionWindowM <= 0) {
      errors.add('Дистанции коридора, финиша и окна проекции должны быть > 0');
    }

    return errors;
  }
}

/// Сервис хранения и управления настройками через SharedPreferences (§4.11, §8 T10).
class SettingsService {
  static const String _keyMapFilePath = 'map_file_path';
  static const String _keyMapSafUri = 'map_saf_uri';
  static const String _keyMapSourceMeta = 'map_source_meta';
  static const String _keyExportDirUri = 'export_dir';
  static const String _keyUseAllFilesAccess = 'use_all_files_access';
  static const String _keyGpsIntervalSec = 'gps_interval_sec';
  static const String _keyCorridorM = 'corridor_m';
  static const String _keyCorridorEnterRatio = 'corridor_enter_ratio';
  static const String _keyCorridorDebounceTicks = 'corridor_debounce_ticks';
  static const String _keyWarn1M = 'warn_1_m';
  static const String _keyWarn2M = 'warn_2_m';
  static const String _keySpeedScalingEnabled = 'speed_scaling_enabled';
  static const String _keyGroupRadiusM = 'group_radius_m';
  static const String _keyFinishRadiusM = 'finish_radius_m';
  static const String _keyCorridorSideThresholdDeg =
      'corridor_side_threshold_deg';
  static const String _keyProjectionWindowM = 'projection_window_m';
  static const String _keyGpsValidCount = 'gps_valid_count';
  static const String _keyGpsValidRadiusM = 'gps_valid_radius_m';
  static const String _keyGpsMessagesEnabled = 'gps_messages_enabled';
  static const String _keyGpsLostIntervals = 'gps_lost_intervals';
  static const String _keyCourseLookbackN = 'course_lookback_n';
  static const String _keyCourseMaxLookbackN = 'course_max_lookback_n';
  static const String _keyCourseMinMoveM = 'course_min_move_m';
  static const String _keySimplifyToleranceM = 'simplify_tolerance_m';
  static const String _keyDebugGpxEnabled = 'debug_gpx_enabled';
  static const String _keyGeomTurnsEnabled = 'geom_turns_enabled';
  static const String _keyTtsEnabled = 'tts_enabled';
  static const String _keyOverlayBannerEnabled = 'overlay_banner_enabled';
  static const String _keyTheme = 'app_theme';
  static const String _keyIsRecordingTrack = 'pref_is_recording_track';

  final SharedPreferences _prefs;
  final ValueNotifier<NavigationSettings> notifier;

  SettingsService._(this._prefs, NavigationSettings initial)
    : notifier = ValueNotifier<NavigationSettings>(initial);

  static Future<SettingsService> create([SharedPreferences? prefs]) async {
    final p = prefs ?? await SharedPreferences.getInstance();
    final loaded = _readFromPrefs(p);
    return SettingsService._(p, loaded);
  }

  NavigationSettings get current => notifier.value;

  /// Флаг активной записи трека для восстановления после сбоя (§4.7).
  bool get isRecordingTrack => _prefs.getBool(_keyIsRecordingTrack) ?? false;

  Future<void> setRecordingTrack(bool value) async {
    await _prefs.setBool(_keyIsRecordingTrack, value);
  }

  Future<void> update(NavigationSettings next) async {
    notifier.value = next;

    if (next.mapFilePath != null) {
      await _prefs.setString(_keyMapFilePath, next.mapFilePath!);
    } else {
      await _prefs.remove(_keyMapFilePath);
    }

    if (next.mapSafUri != null) {
      await _prefs.setString(_keyMapSafUri, next.mapSafUri!);
    } else {
      await _prefs.remove(_keyMapSafUri);
    }

    if (next.mapSourceMeta != null) {
      await _prefs.setString(_keyMapSourceMeta, next.mapSourceMeta!);
    } else {
      await _prefs.remove(_keyMapSourceMeta);
    }

    if (next.exportDirUri != null) {
      await _prefs.setString(_keyExportDirUri, next.exportDirUri!);
    } else {
      await _prefs.remove(_keyExportDirUri);
    }

    await _prefs.setBool(_keyUseAllFilesAccess, next.useAllFilesAccess);
    await _prefs.setInt(_keyGpsIntervalSec, next.gpsIntervalSec);
    await _prefs.setDouble(_keyCorridorM, next.corridorM);
    await _prefs.setDouble(_keyCorridorEnterRatio, next.corridorEnterRatio);

    await _prefs.setInt(_keyCorridorDebounceTicks, next.corridorDebounceTicks);
    await _prefs.setDouble(_keyWarn1M, next.warn1M);
    await _prefs.setDouble(_keyWarn2M, next.warn2M);
    await _prefs.setBool(_keySpeedScalingEnabled, next.speedScalingEnabled);
    await _prefs.setDouble(_keyGroupRadiusM, next.groupRadiusM);
    await _prefs.setDouble(_keyFinishRadiusM, next.finishRadiusM);
    await _prefs.setDouble(
      _keyCorridorSideThresholdDeg,
      next.corridorSideThresholdDeg,
    );
    await _prefs.setDouble(_keyProjectionWindowM, next.projectionWindowM);
    await _prefs.setInt(_keyGpsValidCount, next.gpsValidCount);
    await _prefs.setDouble(_keyGpsValidRadiusM, next.gpsValidRadiusM);
    await _prefs.setBool(_keyGpsMessagesEnabled, next.gpsMessagesEnabled);
    await _prefs.setInt(_keyGpsLostIntervals, next.gpsLostIntervals);
    await _prefs.setInt(_keyCourseLookbackN, next.courseLookbackN);
    await _prefs.setInt(_keyCourseMaxLookbackN, next.courseMaxLookbackN);
    await _prefs.setDouble(_keyCourseMinMoveM, next.courseMinMoveM);
    await _prefs.setDouble(_keySimplifyToleranceM, next.simplifyToleranceM);
    await _prefs.setBool(_keyDebugGpxEnabled, next.debugGpxEnabled);
    await _prefs.setBool(_keyGeomTurnsEnabled, next.geomTurnsEnabled);
    await _prefs.setBool(_keyTtsEnabled, next.ttsEnabled);
    await _prefs.setBool(_keyOverlayBannerEnabled, next.overlayBannerEnabled);
    await _prefs.setString(_keyTheme, next.theme.name);
  }

  static NavigationSettings _readFromPrefs(SharedPreferences p) {
    final themeStr = p.getString(_keyTheme);
    final theme = themeStr != null
        ? AppTheme.values.firstWhere(
            (e) => e.name == themeStr,
            orElse: () => AppTheme.white,
          )
        : AppTheme.white;
    return NavigationSettings(
      mapFilePath: p.getString(_keyMapFilePath),
      mapSafUri: p.getString(_keyMapSafUri),
      mapSourceMeta: p.getString(_keyMapSourceMeta),
      exportDirUri: p.getString(_keyExportDirUri),
      useAllFilesAccess: p.getBool(_keyUseAllFilesAccess) ?? false,
      gpsIntervalSec: p.getInt(_keyGpsIntervalSec) ?? 1,
      corridorM: p.getDouble(_keyCorridorM) ?? 30.0,
      corridorEnterRatio: p.getDouble(_keyCorridorEnterRatio) ?? 0.8,
      corridorDebounceTicks: p.getInt(_keyCorridorDebounceTicks) ?? 2,
      warn1M: p.getDouble(_keyWarn1M) ?? 70.0,
      warn2M: p.getDouble(_keyWarn2M) ?? 30.0,
      speedScalingEnabled: p.getBool(_keySpeedScalingEnabled) ?? true,
      groupRadiusM: p.getDouble(_keyGroupRadiusM) ?? 30.0,
      finishRadiusM: p.getDouble(_keyFinishRadiusM) ?? 30.0,
      corridorSideThresholdDeg:
          p.getDouble(_keyCorridorSideThresholdDeg) ?? 10.0,
      projectionWindowM: p.getDouble(_keyProjectionWindowM) ?? 500.0,
      gpsValidCount: p.getInt(_keyGpsValidCount) ?? 3,
      gpsValidRadiusM: p.getDouble(_keyGpsValidRadiusM) ?? 20.0,
      gpsMessagesEnabled: p.getBool(_keyGpsMessagesEnabled) ?? true,
      gpsLostIntervals: p.getInt(_keyGpsLostIntervals) ?? 10,
      courseLookbackN: p.getInt(_keyCourseLookbackN) ?? 3,
      courseMaxLookbackN: p.getInt(_keyCourseMaxLookbackN) ?? 10,
      courseMinMoveM: p.getDouble(_keyCourseMinMoveM) ?? 3.0,
      simplifyToleranceM: p.getDouble(_keySimplifyToleranceM) ?? 5.0,
      debugGpxEnabled: p.getBool(_keyDebugGpxEnabled) ?? false,
      geomTurnsEnabled: p.getBool(_keyGeomTurnsEnabled) ?? false,
      ttsEnabled: p.getBool(_keyTtsEnabled) ?? false,
      overlayBannerEnabled: p.getBool(_keyOverlayBannerEnabled) ?? true,
      theme: theme,
    );
  }
}
