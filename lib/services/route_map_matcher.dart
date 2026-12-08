import 'dart:async';
import 'dart:isolate';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:mapsforge_flutter_mapfile/mapfile.dart';
import '../config/app_config.dart';
import '../models/road_models.dart';
import '../repositories/mapsforge_road_network_repository.dart';
import 'route_matcher_engine.dart';

/// Сервис подготовки дорожного графа в фоновом worker-изоляте (§4.5, §7.1).
class RouteMapMatcher {
  const RouteMapMatcher();

  Future<MatchResult> build({
    required List<LatLong> route,
    required String mapLocalPath,
    bool geomTurnsEnabled = true,
    void Function(String)? onProgress,
  }) async {
    final ReceivePort receivePort = ReceivePort();
    final ReceivePort errorPort = ReceivePort();
    final Completer<MatchResult> completer = Completer<MatchResult>();

    Isolate? worker;
    Timer? timeoutTimer;

    void cleanup() {
      timeoutTimer?.cancel();
      receivePort.close();
      errorPort.close();
    }

    timeoutTimer = Timer(
      const Duration(seconds: AppConfig.buildTimeoutSec),
      () {
        if (!completer.isCompleted) {
          worker?.kill(priority: Isolate.immediate);
          cleanup();
          completer.completeError(
            TimeoutException('Подготовка карты заняла слишком много времени'),
          );
        }
      },
    );

    errorPort.listen((dynamic errorData) {
      if (!completer.isCompleted) {
        worker?.kill(priority: Isolate.immediate);
        cleanup();
        completer.completeError(
          StateError('Сбой worker-изолята при подготовке карты: $errorData'),
        );
      }
    });

    receivePort.listen((dynamic message) {
      if (message is _WorkerProgress) {
        onProgress?.call(message.text);
      } else if (message is _WorkerSuccess) {
        if (!completer.isCompleted) {
          cleanup();
          completer.complete(message.result);
        }
      } else if (message is _WorkerFailure) {
        if (!completer.isCompleted) {
          cleanup();
          completer.completeError(StateError(message.error));
        }
      }
    });

    try {
      worker = await Isolate.spawn<_WorkerArgs>(
        _workerEntryPoint,
        _WorkerArgs(
          sendPort: receivePort.sendPort,
          route: route,
          mapLocalPath: mapLocalPath,
          geomTurnsEnabled: geomTurnsEnabled,
        ),
        onError: errorPort.sendPort,
      );
    } catch (e) {
      if (!completer.isCompleted) {
        cleanup();
        completer.completeError(e);
      }
    }

    return completer.future;
  }
}

class _WorkerArgs {
  final SendPort sendPort;
  final List<LatLong> route;
  final String mapLocalPath;
  final bool geomTurnsEnabled;

  const _WorkerArgs({
    required this.sendPort,
    required this.route,
    required this.mapLocalPath,
    required this.geomTurnsEnabled,
  });
}

class _WorkerProgress {
  final String text;
  const _WorkerProgress(this.text);
}

class _WorkerSuccess {
  final MatchResult result;
  const _WorkerSuccess(this.result);
}

class _WorkerFailure {
  final String error;
  const _WorkerFailure(this.error);
}

Future<void> _workerEntryPoint(_WorkerArgs args) async {
  Mapfile? mapFile;
  try {
    args.sendPort.send(const _WorkerProgress('Открытие файла карты...'));
    mapFile = await Mapfile.createFromFile(filename: args.mapLocalPath);
    final repository = MapsforgeRoadNetworkRepository(mapFile);
    final engine = RouteMatcherEngine(repository);

    final result = await engine.build(
      route: args.route,
      geomTurnsEnabled: args.geomTurnsEnabled,
      onProgress: (msg) => args.sendPort.send(_WorkerProgress(msg)),
    );

    args.sendPort.send(_WorkerSuccess(result));
  } catch (e) {
    args.sendPort.send(_WorkerFailure('Не удалось подготовить карту: $e'));
  } finally {
    mapFile?.dispose();
  }
}
