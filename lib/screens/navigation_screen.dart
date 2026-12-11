import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/navigation_state.dart';
import '../services/foreground_nav_service.dart';
import '../services/log_service.dart';
import '../services/map_service.dart';
import '../services/nav_announcer.dart';
import '../services/navigation_service.dart';
import '../services/settings_service.dart';
import '../services/storage_picker_service.dart';
import '../services/track_recorder.dart';

/// Экран голосового ведения по маршруту (§3, §4.7, §4.9, §4.10, §8 T4).
class NavigationScreen extends StatefulWidget {
  final NavigationService navigationService;
  final ForegroundNavService foregroundService;
  final TrackRecorder trackRecorder;
  final SettingsService settingsService;
  final DebugNotifier debugNotifier;
  final LogService? log;
  final String routeName;

  const NavigationScreen({
    super.key,
    required this.navigationService,
    required this.foregroundService,
    required this.trackRecorder,
    required this.settingsService,
    required this.debugNotifier,
    required this.routeName,
    this.log,
  });

  @override
  State<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends State<NavigationScreen>
    with WidgetsBindingObserver {
  bool _isResumed = true;
  bool _isExiting = false;
  String _lastNotificationBody = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.debugNotifier.isAppResumed = () => _isResumed;
    widget.navigationService.state.addListener(_onNavStateChanged);
    _onNavStateChanged();
  }

  void _onNavStateChanged() {
    final navState = widget.navigationService.state.value;
    if (navState == null) return;

    final String body;
    switch (navState.phase) {
      case NavigationPhase.waitingGps:
        body = navState.buildProgressText ?? 'Ожидание GPS...';
        break;
      case NavigationPhase.navigating:
        if (navState.gpsLost) {
          body = 'Нет GPS';
        } else if (navState.onRoute) {
          body = navState.nextManeuverText == '—'
              ? 'На маршруте'
              : 'На маршруте • ${navState.nextManeuverText}';
        } else {
          body = 'Вне маршрута ${navState.distanceToRouteM.round()} м';
        }
        break;
      case NavigationPhase.arrived:
        body = 'Навигация завершена';
        break;
      case NavigationPhase.error:
        body = navState.errorMessage ?? 'Ошибка подготовки карты';
        break;
    }

    if (body != _lastNotificationBody) {
      _lastNotificationBody = body;
      unawaited(
        widget.foregroundService.updateNotification(
          title: 'Susanin 40°',
          body: body,
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    _isResumed = resumed;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(widget.trackRecorder.flush());
    }
  }

  @override
  void dispose() {
    widget.navigationService.state.removeListener(_onNavStateChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _confirmAndExit() async {
    if (_isExiting) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Выход'),
        content: const Text('Закрыть программу?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Нет'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Да'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    await _performShutdownWithExport();
  }

  Future<void> _performShutdownWithExport() async {
    setState(() => _isExiting = true);
    await widget.navigationService.stopAndSave();

    bool exportedOrDiscarded = false;
    while (!exportedOrDiscarded && mounted) {
      try {
        if (widget.trackRecorder.pointCount > 0) {
          final targetDir = widget.settingsService.current.exportDirUri ??
              StoragePickerService.defaultExportDirPath;
          final exporter = DirectoryExportWriter(targetDir);
          final savedPath = await widget.trackRecorder.exportToGpx(
            routeName: widget.routeName,
            exporter: exporter,
          );
          widget.log?.info('Экспорт при выходе завершён: $savedPath');
        }
        await widget.trackRecorder.clear();
        await widget.settingsService.setRecordingTrack(false);
        exportedOrDiscarded = true;
      } catch (e) {
        widget.log?.error('Ошибка экспорта GPX при выходе: $e');
        if (!mounted) break;
        final retry = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Ошибка экспорта трека'),
            content: Text(
              'Не удалось сохранить GPX: $e\nРабочий CSV сохранён для восстановления при следующем запуске.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Выйти без экспорта'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Повторить'),
              ),
            ],
          ),
        );
        if (retry != true) {
          exportedOrDiscarded = true;
        }
      }
    }

    await widget.navigationService.dispose();
    await widget.foregroundService.stopService();
    MapService.instance.close();

    if (mounted) {
      Navigator.of(context).pop();
      SystemNavigator.pop();
    }
  }
  String _formatDistance(double meters) {
    if (meters >= 1000.0) {
      return '${(meters / 1000.0).toStringAsFixed(2)} км';
    }
    return '${meters.round()} м';
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, dynamic result) {
        if (!didPop) {
          unawaited(_confirmAndExit());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: const Text('Навигация'),
        ),
        body: ValueListenableBuilder<NavigationState?>(
          valueListenable: widget.navigationService.state,
          builder: (context, navState, _) {
            if (navState == null) {
              return const Center(child: CircularProgressIndicator());
            }

            final String statusTitle;
            final Color statusColor;
            switch (navState.phase) {
              case NavigationPhase.waitingGps:
                statusTitle = navState.buildProgressText ?? 'Ожидание GPS';
                statusColor = Colors.orange;
                break;
              case NavigationPhase.navigating:
                if (navState.gpsLost) {
                  statusTitle = 'Нет GPS';
                  statusColor = Colors.red;
                } else if (navState.onRoute) {
                  statusTitle = 'На маршруте';
                  statusColor = Colors.green;
                } else {
                  statusTitle =
                      'Вне маршрута ${navState.distanceToRouteM.round()} м';
                  statusColor = Colors.deepOrange;
                }
                break;
              case NavigationPhase.arrived:
                statusTitle = 'Навигация завершена';
                statusColor = Colors.blue;
                break;
              case NavigationPhase.error:
                statusTitle = navState.errorMessage ?? 'Ошибка подготовки карты';
                statusColor = Colors.red;
                break;
            }

            return Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Статус',
                            style: TextStyle(fontSize: 13, color: Colors.grey),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            statusTitle,
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: statusColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Следующий маневр',
                            style: TextStyle(fontSize: 13, color: Colors.grey),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            navState.nextManeuverText,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          _MetricRow(
                            label: 'Пройдено точек',
                            value:
                                '${navState.passedPoints} / ${navState.totalPoints}',
                          ),
                          const Divider(),
                          _MetricRow(
                            label: 'Длина трека',
                            value: _formatDistance(
                              navState.recordedTrackDistanceM,
                            ),
                          ),
                          const Divider(),
                          _MetricRow(
                            label: 'До финиша',
                            value: navState.phase == NavigationPhase.arrived
                                ? '0 м'
                                : _formatDistance(navState.remainingDistanceM),
                          ),
                          const Divider(),
                          _MetricRow(
                            label: 'Записано точек трека',
                            value: '${widget.trackRecorder.pointCount}',
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Журнал событий (последние)',
                              style: TextStyle(fontSize: 13, color: Colors.grey),
                            ),
                            const SizedBox(height: 6),
                            Expanded(
                              child: ListView(
                                reverse: true,
                                children: (widget.log?.recentLines ?? const <String>[])
                                    .reversed
                                    .take(25)
                                    .map(
                                      (line) => Padding(
                                        padding: const EdgeInsets.only(bottom: 4),
                                        child: Text(
                                          line,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontFamily: 'monospace',
                                          ),
                                        ),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _isExiting ? null : _confirmAndExit,
                      child: Text(
                        _isExiting ? 'Сохранение трека...' : 'Выход',
                        style: const TextStyle(fontSize: 18),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  final String label;
  final String value;

  const _MetricRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 16)),
          Text(
            value,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}
