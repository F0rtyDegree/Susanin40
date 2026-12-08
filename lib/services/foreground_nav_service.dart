import 'dart:io';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';
import 'log_service.dart';

@pragma('vm:entry-point')
void _startNavCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveTaskHandler());
}

class _KeepAliveTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

/// Управление разрешениями и foreground-сервисом с wakeLock (§7.6, §8 T5).
class ForegroundNavService {
  final LogService? _log;
  bool _initialized = false;

  ForegroundNavService({LogService? log}) : _log = log;

  /// Проверяет и запрашивает разрешения на геолокацию и уведомления (§7.6).
  Future<({bool granted, String? errorMessage})> ensurePermissions() async {
    if (!Platform.isAndroid) {
      return (granted: true, errorMessage: null);
    }

    var locStatus = await Permission.location.status;
    if (!locStatus.isGranted) {
      locStatus = await Permission.location.request();
    }
    if (!locStatus.isGranted) {
      _log?.warn('Отказ в разрешении ACCESS_FINE_LOCATION: $locStatus');
      return (
        granted: false,
        errorMessage: 'Для работы навигатора необходимо разрешение на геолокацию',
      );
    }

    // POST_NOTIFICATIONS требуется только на Android 13+ (SDK 33+), на Android 7-11 статус granted
    final notifStatus = await Permission.notification.status;
    if (notifStatus.isDenied) {
      await Permission.notification.request();
    }

    return (granted: true, errorMessage: null);
  }

  /// Инициализирует канал уведомлений и параметры wakeLock (§7.6).
  void init() {
    if (_initialized || !Platform.isAndroid) return;
    _initialized = true;

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'susanin40_nav_channel',
        channelName: 'Навигация Susanin 40°',
        channelDescription: 'Поддержание GPS и голосового ведения в фоне',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );
  }

  /// Запускает foreground-сервис при старте навигации.
  Future<void> startService() async {
    if (!Platform.isAndroid) return;
    init();

    if (await FlutterForegroundTask.isRunningService) {
      await updateNotification(
        title: 'Susanin 40°',
        body: 'Ожидание GPS...',
      );
      return;
    }

    await FlutterForegroundTask.startService(
      serviceId: 4001,
      notificationTitle: 'Susanin 40°',
      notificationText: 'Ожидание GPS...',
      callback: _startNavCallback,
    );
    _log?.info('Foreground-сервис навигации запущен (wakeLock=true)');
  }

  /// Обновляет текст постоянного уведомления в шторке.
  Future<void> updateNotification({
    required String title,
    required String body,
  }) async {
    if (!Platform.isAndroid) return;
    if (!await FlutterForegroundTask.isRunningService) return;

    await FlutterForegroundTask.updateService(
      notificationTitle: title,
      notificationText: body,
    );
  }

  /// Останавливает foreground-сервис при выходе из навигации (§4.10).
  Future<void> stopService() async {
    if (!Platform.isAndroid) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
      _log?.info('Foreground-сервис навигации остановлен');
    }
  }
}
