import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/nav_event.dart';
import 'log_service.dart';

/// Интерфейс озвучивания/отображения событий навигации (§8 T2).
abstract class NavAnnouncer {
  Future<void> announce(NavEvent event);
  Future<void> stop();
}

/// Отладочный оповещатель первой версии: SnackBar при активном экране + журнал (§3 п.11, §8 T2).
class DebugNotifier implements NavAnnouncer {
  final GlobalKey<ScaffoldMessengerState> messengerKey;
  final LogService? _log;
  bool Function() isAppResumed;

  DebugNotifier({
    required this.messengerKey,
    LogService? log,
    bool Function()? isAppResumed,
  })  : _log = log,
        isAppResumed = isAppResumed ?? _defaultIsResumed;

  static bool _defaultIsResumed() {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  Future<void> announce(NavEvent event) async {
    _log?.info('[ANNOUNCE:${event.type.name}] ${event.text}');

    if (!isAppResumed()) {
      return;
    }

    final messenger = messengerKey.currentState;
    if (messenger == null) return;

    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(event.text),
          duration: const Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Future<void> stop() async {
    messengerKey.currentState?.hideCurrentSnackBar();
  }
}

/// Оповещатель с поддержкой минимального TTS за флагом ttsEnabled (§8 T21a).
class TtsNavAnnouncer extends DebugNotifier {
  static const MethodChannel _ttsChannel =
      MethodChannel('by.fortydegree.susanin40/tts');

  final bool Function() isTtsEnabled;

  TtsNavAnnouncer({
    required super.messengerKey,
    required this.isTtsEnabled,
    super.log,
    super.isAppResumed,
  });

  @override
  Future<void> announce(NavEvent event) async {
    await super.announce(event);
    if (!isTtsEnabled()) return;

    try {
      await _ttsChannel.invokeMethod<void>('speak', <String, dynamic>{
        'text': event.text,
      });
    } catch (e) {
      _log?.warn('Ошибка вызова TTS: $e');
    }
  }

  @override
  Future<void> stop() async {
    await super.stop();
    try {
      await _ttsChannel.invokeMethod<void>('stop');
    } catch (_) {}
  }
}

/// Накопительный оповещатель для юнит- и replay-тестов (§8 T25).
class RecordingNavAnnouncer implements NavAnnouncer {
  final List<NavEvent> events = <NavEvent>[];
  bool stopped = false;

  @override
  Future<void> announce(NavEvent event) async {
    events.add(event);
  }

  @override
  Future<void> stop() async {
    stopped = true;
  }

  void clear() {
    events.clear();
    stopped = false;
  }
}
