import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xml/xml.dart';
import 'package:mapsforge_flutter_core/projection.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'screens/help_screen.dart';
import 'screens/info_screen.dart';
import 'screens/log_screen.dart';
import 'screens/navigation_screen.dart';
import 'screens/settings_screen.dart';
import 'services/foreground_nav_service.dart';
import 'services/gps_manager.dart';
import 'services/gpx_replay_service.dart';
import 'services/log_service.dart';
import 'services/map_service.dart';
import 'services/nav_announcer.dart';
import 'services/navigation_service.dart';
import 'services/route_map_matcher.dart';
import 'services/route_service.dart';
import 'services/route_simplifier.dart';
import 'services/settings_service.dart';
import 'services/storage_picker_service.dart';
import 'services/track_recorder.dart';
import 'theme.dart';

void main() {
  runApp(const SusaninApp());
}

class SusaninApp extends StatefulWidget {
  const SusaninApp({super.key});
  @override
  State<SusaninApp> createState() => _SusaninAppState();
}

class _SusaninAppState extends State<SusaninApp> {
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  AppTheme _theme = AppTheme.white;
  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    final prefs = await SharedPreferences.getInstance();
    final themeStr = prefs.getString('app_theme');
    if (themeStr != null) {
      setState(() {
        _theme = AppTheme.values.firstWhere(
          (e) => e.name == themeStr,
          orElse: () => AppTheme.white,
        );
      });
    }
  }

  Future<void> _setTheme(AppTheme theme) async {
    setState(() => _theme = theme);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_theme', theme.name);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Susanin 40°',
      scaffoldMessengerKey: _messengerKey,
      theme: getThemeData(_theme),
      home: MainScreen(
        currentTheme: _theme,
        onThemeChanged: _setTheme,
        messengerKey: _messengerKey,
      ),
    );
  }
}

class MainScreen extends StatefulWidget {
  final AppTheme currentTheme;
  final Function(AppTheme) onThemeChanged;
  final GlobalKey<ScaffoldMessengerState> messengerKey;
  const MainScreen({
    super.key,
    required this.currentTheme,
    required this.onThemeChanged,
    required this.messengerKey,
  });
  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  static const _gpxPathKey = 'gpx_file_path';
  static const _incomingGpxChannel = MethodChannel(
    'by.fortydegree.susanin40/incoming_gpx',
  );
  final RouteService _routeService = RouteService();
  SettingsService? _settingsService;
  LogService? _logService;
  TrackRecorder? _trackRecorder;
  ForegroundNavService? _foregroundService;
  String? _mapPath;
  String? _gpxPath;
  String? _trackName;
  int? _pointCount;
  double? _distanceKm;
  String? _error;
  bool _loading = false;
  bool _startingNav = false;
  bool _replaying = false;
  String? _replayStatus;
  bool _appendPendingTrack = false;
  String? _mapCheckInfo;
  @override
  void initState() {
    super.initState();
    _incomingGpxChannel.setMethodCallHandler(_handleIncomingGpxCall);
    _bootstrapApp();
  }

  Future<dynamic> _handleIncomingGpxCall(MethodCall call) async {
    if (call.method == 'onGpxReceived' && call.arguments is String) {
      await _applyIncomingGpx(call.arguments as String);
    }
  }

  Future<void> _applyIncomingGpx(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_gpxPathKey, path);
    if (!mounted) return;
    setState(() {
      _error = null;
      _trackName = null;
      _pointCount = null;
      _distanceKm = null;
      _gpxPath = path;
    });
    await _parseGpx(path);
  }

  Future<void> _bootstrapApp() async {
    final settings = await SettingsService.create();
    final log = await LogService.create();
    final recorder = await TrackRecorder.create(log: log);
    final fgService = ForegroundNavService(log: log);
    _settingsService = settings;
    _logService = log;
    _trackRecorder = recorder;
    _foregroundService = fgService;
    await _checkTrackRecovery(recorder, settings);
    await _initMap();
    String? initialIncomingPath;
    try {
      initialIncomingPath = await _incomingGpxChannel.invokeMethod<String>(
        'consumeInitialGpx',
      );
    } catch (_) {}
    if (initialIncomingPath != null &&
        initialIncomingPath.isNotEmpty &&
        await File(initialIncomingPath).exists()) {
      await _applyIncomingGpx(initialIncomingPath);
    } else {
      await _loadSavedGpx();
    }
  }

  Future<void> _checkTrackRecovery(
    TrackRecorder recorder,
    SettingsService settings,
  ) async {
    final recovery = await recorder.checkRecoveryState(
      settings.isRecordingTrack,
    );
    if (recovery.status != TrackRecoveryStatus.promptUser || !mounted) return;
    final String? choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Незавершённый трек'),
        content: Text(
          'Найден незавершённый трек (${recovery.pointCount} точек). Экспортировать в GPX / Удалить / Продолжить запись?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('delete'),
            child: const Text('Удалить'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('continue'),
            child: const Text('Продолжить запись'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop('export'),
            child: const Text('Экспортировать в GPX'),
          ),
        ],
      ),
    );
    if (choice == 'export') {
      try {
        final targetDir =
            settings.current.exportDirUri ??
            StoragePickerService.defaultExportDirPath;
        final exporter = DirectoryExportWriter(targetDir);
        final saved = await recorder.exportToGpx(
          routeName: _trackName ?? 'recovered',
          exporter: exporter,
        );
        await recorder.clear();
        await settings.setRecordingTrack(false);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Трек экспортирован: $saved')));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Ошибка экспорта: $e')));
        }
      }
    } else if (choice == 'delete') {
      await recorder.clear();
      await settings.setRecordingTrack(false);
    } else if (choice == 'continue') {
      _appendPendingTrack = true;
      await settings.setRecordingTrack(true);
    }
  }

  Future<void> _initMap() async {
    final prefs = await SharedPreferences.getInstance();
    final mapPath = prefs.getString('map_file_path');
    if (mapPath != null && await File(mapPath).exists()) {
      final ok = await MapService.instance.open(mapPath);
      if (mounted && ok) {
        setState(() => _mapPath = mapPath);
      }
    } else if (mounted) {
      setState(() => _mapPath = null);
    }
  }

  Future<void> _loadSavedGpx() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_gpxPathKey);
    if (saved != null && saved.isNotEmpty) {
      if (await File(saved).exists()) {
        setState(() => _gpxPath = saved);
        await _parseGpx(saved);
      } else {
        await prefs.remove(_gpxPathKey);
      }
    }
  }

  Future<void> _pickGpx() async {
    setState(() {
      _error = null;
      _trackName = null;
      _pointCount = null;
      _distanceKm = null;
    });
    final pick = await StoragePickerService.pickFile(
      context: context,
      title: 'Выберите файл трека (.gpx)',
      allowedExtensions: const <String>['.gpx'],
    );
    if (!mounted) return;
    if (pick.error != null) {
      setState(() => _error = pick.error);
      return;
    }
    if (pick.path == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_gpxPathKey, pick.path!);
    setState(() => _gpxPath = pick.path);
    await _parseGpx(pick.path!);
  }

  Future<void> _parseGpx(String path) async {
    setState(() {
      _loading = true;
      _error = null;
      _trackName = null;
      _pointCount = null;
      _distanceKm = null;
    });
    try {
      final content = await File(path).readAsString();
      final document = XmlDocument.parse(content);
      String? trackName;
      final trkElements = document.findAllElements('trk');
      if (trkElements.isNotEmpty) {
        final nameNode = trkElements.first.findElements('name').firstOrNull;
        if (nameNode != null) {
          trackName = nameNode.innerText.trim();
        }
      }
      var routeElements = document.findAllElements('trkpt').toList();
      if (routeElements.isEmpty) {
        routeElements = document.findAllElements('rtept').toList();
        if (trackName == null) {
          final rteElements = document.findAllElements('rte');
          if (rteElements.isNotEmpty) {
            trackName = rteElements.first
                .findElements('name')
                .firstOrNull
                ?.innerText
                .trim();
          }
        }
      }
      if (routeElements.isEmpty) {
        setState(
          () => _error =
              'GPX-файл не содержит точек маршрута (<trkpt> или <rtept>)',
        );
        return;
      }
      final List<LatLong> rawPoints = <LatLong>[];
      for (final pt in routeElements) {
        final latStr = pt.getAttribute('lat');
        final lonStr = pt.getAttribute('lon');
        if (latStr == null || lonStr == null) continue;
        final lat = double.tryParse(latStr);
        final lon = double.tryParse(lonStr);
        if (lat == null || lon == null) continue;
        if (lat < -90.0 || lat > 90.0 || lon < -180.0 || lon > 180.0) continue;
        rawPoints.add(LatLong(lat, lon));
      }
      if (rawPoints.length < 2) {
        setState(
          () =>
              _error = 'В маршруте должно быть не менее 2 корректных координат',
        );
        return;
      }
      final double toleranceM =
          _settingsService?.current.simplifyToleranceM ?? 5.0;
      final List<LatLong> activePoints =
          RouteSimplifier.shouldSimplify(rawPoints)
          ? RouteSimplifier.simplify(rawPoints, toleranceM: toleranceM)
          : rawPoints;
      if (activePoints.length != rawPoints.length) {
        _logService?.info(
          'Упрощено точек маршрута: ${rawPoints.length} -> ${activePoints.length}',
        );
      }
      _routeService.load(activePoints);
      String? coverageInfo;
      if (MapService.instance.isLoaded && activePoints.isNotEmpty) {
        coverageInfo = await _checkRouteCoverage(activePoints);
      }
      if (!mounted) return;
      setState(() {
        _trackName = trackName;
        _pointCount = activePoints.length;
        _distanceKm = _routeService.totalLengthM / 1000.0;
        _mapCheckInfo = coverageInfo;
      });
    } on XmlException {
      if (!mounted) return;
      setState(() => _error = 'Файл повреждён или не является корректным GPX');
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Ошибка чтения GPX-файла: $e');
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  /// Предстартовая проверка покрытия маршрута выбранной картой (§4.13, §8 T14).
  Future<String> _checkRouteCoverage(List<LatLong> points) async {
    try {
      final mapFile = MapService.instance.mapFile!;
      final bbox = await mapFile.getBoundingBox();
      final proj = MercatorProjection.fromZoomlevel(17);
      int coveredPoints = 0;
      final Set<Tile> checkedTiles = <Tile>{};
      final Map<Tile, bool> tileHasRoads = <Tile, bool>{};
      for (final pt in points) {
        final inBounds =
            pt.latitude >= bbox.minLatitude &&
            pt.latitude <= bbox.maxLatitude &&
            pt.longitude >= bbox.minLongitude &&
            pt.longitude <= bbox.maxLongitude;
        if (!inBounds) continue;
        final tile = Tile(
          proj.longitudeToTileX(pt.longitude),
          proj.latitudeToTileY(pt.latitude),
          17,
          0,
        );
        if (!checkedTiles.contains(tile)) {
          checkedTiles.add(tile);
          final bundle = await mapFile.readMapDataSingle(tile);
          tileHasRoads[tile] = bundle.ways.any(
            (w) => w.tags.getTag('highway') != null,
          );
        }
        if (tileHasRoads[tile] == true) {
          coveredPoints++;
        }
      }
      final int pct = ((coveredPoints / points.length) * 100).round();
      if (pct >= 95) {
        return 'Покрытие картой: $pct%';
      }
      return 'Предупреждение: карта покрывает $pct% маршрута';
    } catch (e) {
      return 'Не удалось проверить покрытие картой: $e';
    }
  }

  Future<void> _startNavigation() async {
    final settings = _settingsService;
    final recorder = _trackRecorder;
    final fgService = _foregroundService;
    final mapPath = _mapPath;
    if (settings == null ||
        recorder == null ||
        fgService == null ||
        mapPath == null ||
        !_routeService.isLoaded) {
      return;
    }
    setState(() {
      _startingNav = true;
      _error = null;
    });
    final perm = await fgService.ensurePermissions();
    if (!mounted) return;
    if (!perm.granted) {
      setState(() {
        _startingNav = false;
        _error = perm.errorMessage ?? 'Нет разрешения на геолокацию';
      });
      return;
    }
    await fgService.startService();
    final gpsManager = GpsManager(
      source: AndroidLocationManagerSource(),
      settings: settings.current,
      log: _logService,
    );
    final announcer = TtsNavAnnouncer(
      messengerKey: widget.messengerKey,
      isTtsEnabled: () => settings.current.ttsEnabled,
      isOverlayEnabled: () => settings.current.overlayBannerEnabled,
      log: _logService,
    );
    final navService = NavigationService(
      routeService: _routeService,
      mapMatcher: const RouteMapMatcher(),
      gpsManager: gpsManager,
      announcer: announcer,
      log: _logService,
      trackRecorder: recorder,
      settingsService: settings,
    );
    final bool append = _appendPendingTrack;
    _appendPendingTrack = false;
    await navService.start(mapLocalPath: mapPath, appendTrack: append);
    if (!mounted) return;
    setState(() => _startingNav = false);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NavigationScreen(
          navigationService: navService,
          foregroundService: fgService,
          trackRecorder: recorder,
          settingsService: settings,
          debugNotifier: announcer,
          log: _logService,
          routeName: _trackName ?? 'route',
        ),
      ),
    );
  }

  Future<void> _runTrackReplay() async {
    final settings = _settingsService;
    final mapPath = _mapPath;
    if (settings == null || mapPath == null || !_routeService.isLoaded) return;

    final pick = await StoragePickerService.pickFile(
      context: context,
      title: 'Трек (.gpx) или Отмена — тест по маршруту',
      allowedExtensions: const <String>['.gpx'],
    );
    if (!mounted) return;
    if (pick.error != null) {
      setState(() => _error = pick.error);
      return;
    }

    setState(() {
      _replaying = true;
      _replayStatus = 'Запуск теста...';
      _error = null;
    });

    try {
      final summary = await GpxReplayService.runReplay(
        recordedTrackGpxPath: pick.path,
        routeService: _routeService,
        mapLocalPath: mapPath,
        settingsService: settings,
        routeName: _trackName ?? 'route',
        log: _logService,
        onProgress: (msg) {
          if (mounted) setState(() => _replayStatus = msg);
        },
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(
            'Тест завершён (${summary.inputPointsCount} т., команд: ${summary.announcedCount}, сходов: ${summary.offRouteCount}).\n'
            'Сохранено: ${summary.savedGpxPath}',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Ошибка теста по треку: $e');
    } finally {
      if (mounted) {
        setState(() {
          _replaying = false;
          _replayStatus = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool canStart =
        !_loading &&
        !_startingNav &&
        !_replaying &&
        _mapPath != null &&
        _routeService.isLoaded;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Susanin 40°'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(
                    currentTheme: widget.currentTheme,
                    onThemeChanged: widget.onThemeChanged,
                  ),
                ),
              );
              await _initMap();
            },
          ),
          IconButton(
            icon: const Icon(Icons.article_outlined),
            tooltip: 'Журнал',
            onPressed: _logService == null
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => LogScreen(logService: _logService!),
                    ),
                  ),
          ),
          IconButton(
            icon: const Icon(Icons.help_outline),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HelpScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.info_outline),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const InfoScreen()),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ElevatedButton(
              onPressed: (_loading || _replaying) ? null : _pickGpx,
              child: Text(
                _loading ? 'Чтение маршрута...' : 'Выбрать маршрут (.gpx)',
              ),
            ),
            const SizedBox(height: 16),
            if (_routeService.isLoaded)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_trackName != null)
                          Text(_trackName!)
                        else if (_gpxPath != null)
                          Text('Файл: $_gpxPath'),
                        const SizedBox(height: 8),
                        if (_pointCount != null)
                          Text('Точек маршрута: $_pointCount'),
                        if (_distanceKm != null)
                          Text('Длина: ${_distanceKm!.toStringAsFixed(1)} км'),
                        if (_mapCheckInfo != null)
                          Text(
                            _mapCheckInfo!,
                            style: TextStyle(
                              color: _mapCheckInfo!.startsWith('Предупреждение')
                                  ? Colors.deepOrange
                                  : Colors.green,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: canStart ? _runTrackReplay : null,
                    child: Text(_replaying ? 'Тест...' : 'Тест'),
                  ),
                ],
              ),
            if (_replayStatus != null) ...[
              const SizedBox(height: 8),
              Text(
                _replayStatus!,
                style: const TextStyle(color: Colors.blue),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                'Ошибка: $_error',
                style: const TextStyle(color: Colors.red),
              ),
            ],
            const Spacer(),
            if (_mapPath == null)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'Выберите карту (.map) в настройках для запуска навигации',
                  style: TextStyle(color: Colors.orange),
                ),
              ),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: canStart ? _startNavigation : null,
                child: Text(
                  _startingNav ? 'Запуск...' : 'Старт',
                  style: const TextStyle(fontSize: 18),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
