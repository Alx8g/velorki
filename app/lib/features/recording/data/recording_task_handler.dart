import 'dart:async';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:logging/logging.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../map/data/position_provider.dart';
import '../../sensors/domain/sensor_snapshot.dart';
import '../domain/gps_precision.dart';
import '../domain/recording_snapshot.dart';
import 'recording_engine.dart';
import 'recording_journal.dart';
import 'recording_positions.dart';

final Logger _log = Logger('velorki.recording');

/// Entry point of the Android foreground service isolate.
///
/// Has to be a top-level function with the `vm:entry-point` pragma, otherwise
/// tree shaking removes it from the release build and the service starts into
/// nothing.
@pragma('vm:entry-point')
void startRecordingCallback() {
  FlutterForegroundTask.setTaskHandler(RecordingTaskHandler());
}

/// Command that hands the notification's second line to the main isolate for
/// a while, so the two do not write over each other.
const String recordingCommandNotificationLease = 'notificationLease';

/// Key of the lease in milliseconds inside a
/// [recordingCommandNotificationLease] message.
const String recordingNotificationLeaseKey = 'leaseMs';

/// The handful of foreground-service calls the handler makes.
///
/// Behind an interface because all four are plugin statics that reach for a
/// platform channel: in a unit test there is none, so without this seam the
/// throttled notification, the snapshots sent to the UI and the stop
/// acknowledgement — the behaviour worth testing — could not be observed at
/// all.
abstract interface class ForegroundServiceHost {
  /// Stops the service, ending the notification with it.
  Future<void> stopService();

  /// Sends [data] to the UI isolate; a plain map, as the port only takes
  /// primitives.
  void sendDataToMain(Object data);

  /// Replaces the second line of the ongoing notification with [text].
  Future<void> updateNotificationText(String text);

  /// Brings the app back to the front when the rider taps the notification.
  void launchApp();
}

/// [ForegroundServiceHost] over the `FlutterForegroundTask` statics — the real
/// service, used everywhere outside the tests.
class FlutterForegroundServiceHost implements ForegroundServiceHost {
  /// Creates the host.
  const FlutterForegroundServiceHost();

  @override
  Future<void> stopService() => FlutterForegroundTask.stopService();

  @override
  void sendDataToMain(Object data) =>
      FlutterForegroundTask.sendDataToMain(data);

  @override
  Future<void> updateNotificationText(String text) =>
      FlutterForegroundTask.updateService(notificationText: text);

  @override
  void launchApp() => FlutterForegroundTask.launchApp();
}

/// The recorder, running inside the foreground service.
///
/// It owns the GPS stream, the journal and the statistics; the UI isolate only
/// renders the snapshots it sends and sends commands back. That split is what
/// keeps the ride going when the activity is destroyed.
class RecordingTaskHandler extends TaskHandler {
  /// Creates the handler.
  ///
  /// The arguments are the seams the tests need: every default is the
  /// expression the service isolate used to build inline, so the running app
  /// behaves exactly as before, while a test can hand in a temporary store, a
  /// fix stream it controls, a host that only records what it was asked and a
  /// clock that does not run — the notification throttle is measured in
  /// snapshot time, which without a fake clock would mean waiting out real
  /// seconds.
  RecordingTaskHandler({
    this.host = const FlutterForegroundServiceHost(),
    Future<RecordingStore> Function()? openStore,
    Stream<TrackPoint> Function(GpsPrecision precision)? fixes,
    DateTime Function()? clock,
  }) : _openStore = openStore ?? RecordingStore.open,
       _fixes =
           fixes ??
           ((precision) => recordingFixes(
             const GeolocatorPositionSource(),
             precision: precision,
           )),
       _clock = clock ?? DateTime.now;

  /// The foreground service this handler runs in.
  final ForegroundServiceHost host;

  final Future<RecordingStore> Function() _openStore;
  final Stream<TrackPoint> Function(GpsPrecision precision) _fixes;
  final DateTime Function() _clock;

  RecordingEngine? _engine;
  RecordingEngine? _startingEngine;
  Future<void>? _starting;
  final List<Object> _commandsBeforeStart = <Object>[];
  bool _stopQueued = false;
  bool _stopReceived = false;
  Future<void>? _stopping;
  StreamSubscription<RecordingSnapshot>? _snapshots;
  final StreamController<DateTime> _ticks =
      StreamController<DateTime>.broadcast();
  DateTime _lastNotification = DateTime.fromMillisecondsSinceEpoch(0);

  /// Until when the main isolate writes the notification text itself, or
  /// `null` while this isolate is the only writer.
  DateTime? _leasedUntil;

  /// The last sensor snapshot the main isolate pushed across the port.
  ///
  /// This isolate has no sensor hub of its own — the plugins that talk to a
  /// watch or a strap live in the app — so the readings are sent here and the
  /// engine reads them from this field. Staleness still applies, so a value
  /// that stopped arriving stops being stamped onto the fixes even though the
  /// last message is still sitting here.
  SensorSnapshot _sensors = SensorSnapshot.empty;

  /// Seconds between two notification updates. The rider glances at it; one
  /// redraw per second would only cost battery.
  static const Duration notificationInterval = Duration(seconds: 5);

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) {
    final starting = _start();
    _starting = starting;
    return starting.whenComplete(() {
      if (identical(_starting, starting)) _starting = null;
    });
  }

  Future<void> _start() async {
    final store = await _openStore();
    final state = await store.readState();
    if (state == null) {
      // Nothing to record — the service was restarted without a ride.
      await host.stopService();
      return;
    }

    final existing = await store.readJournal(state.rideId);
    final restarted = state.withInterruptionSeam(
      lastEvidenceAt: existing.isEmpty ? null : existing.last.time,
      restartedAt: _clock().toUtc(),
    );
    final journal = store.openJournal(restarted.rideId);
    await journal.open();

    final engine = RecordingEngine(
      store: store,
      journal: journal,
      initialState: restarted,
      // The GPS profile travels in the state file: this isolate has no
      // preferences of its own.
      fixes: _fixes(state.precision),
      ticks: _ticks.stream,
      clock: _clock,
      sensors: () => _sensors,
    )..seed(existing);
    // start() subscribes to the fixes before its first state write. Keep the
    // engine reachable even while it is only half started, so a stop after
    // that write failed can still cancel those subscriptions and close the
    // journal instead of orphaning them.
    _startingEngine = engine;
    _snapshots = engine.snapshots.listen(_onSnapshot);
    await engine.start();
    _engine = engine;
    _startingEngine = null;
    // A stop can already be waiting in the port while the first state write
    // is still in flight. Commands are ordered, so they are replayed rather
    // than dropped only because the engine did not exist yet.
    final queued = List<Object>.of(_commandsBeforeStart);
    _commandsBeforeStart.clear();
    for (final data in queued) {
      onReceiveData(data);
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) => _ticks.add(timestamp);

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) =>
      _stopAndSignal();

  @override
  void onReceiveData(Object data) {
    if (data is! Map) return;
    if (data[recordingMessageKind] == recordingSensorsMessage) {
      _sensors = SensorSnapshot.fromMap(data);
      return;
    }
    final command = data[recordingCommandKey];
    final pauseOrResume =
        command == recordingCommandPause || command == recordingCommandResume;
    if (_stopReceived && pauseOrResume) return;
    final engine = _engine;
    if (engine == null && _starting != null && command != null) {
      if (_stopQueued && pauseOrResume) return;
      _commandsBeforeStart.add(data);
      if (command == recordingCommandStop) _stopQueued = true;
      return;
    }
    switch (command) {
      case recordingCommandPause:
        if (engine != null) unawaited(engine.pause());
      case recordingCommandResume:
        if (engine != null) unawaited(engine.resume());
      case recordingCommandSync:
        if (engine != null) _send(engine.snapshot);
      case recordingCommandStop:
        _stopReceived = true;
        unawaited(_stopAndSignal());
      case recordingCommandNotificationLease:
        final ms = data[recordingNotificationLeaseKey];
        _leasedUntil = ms is int && ms > 0
            ? _clock().add(Duration(milliseconds: ms))
            : null;
    }
  }

  @override
  void onNotificationPressed() {
    host.launchApp();
  }

  /// Stop exactly once. A command stop and the service's own destruction can
  /// overlap, and the terminal message may only go out after the one engine
  /// shutdown — journal close and last state write included — has finished.
  Future<void> _stopAndSignal() => _stopping ??= _stopAndSignalOnce();

  Future<void> _stopAndSignalOnce() async {
    try {
      final engine = await _stopEngine();
      if (engine == null) return;
      host.sendDataToMain(<String, Object?>{
        recordingMessageKind: recordingStoppedMessage,
        recordingRideIdKey: engine.state.rideId,
        recordingGenerationKey: engine.state.serviceGeneration,
      });
    } catch (error, stackTrace) {
      _log.severe('the recording shutdown failed', error, stackTrace);
    }
  }

  Future<RecordingEngine?> _stopEngine() async {
    final starting = _starting;
    if (starting != null) await starting.catchError((Object _) {});
    final engine = _engine ?? _startingEngine;
    _engine = null;
    _startingEngine = null;
    await _snapshots?.cancel();
    _snapshots = null;
    try {
      await engine?.stop();
    } finally {
      if (!_ticks.isClosed) await _ticks.close();
    }
    return engine;
  }

  void _onSnapshot(RecordingSnapshot snapshot) {
    _send(snapshot);
    // The main isolate writes a richer line — the next turn in front of the
    // figures — while it is alive, and renews its lease with every write. A
    // UI that was destroyed stops renewing, and the lease runs out on its
    // own, so the notification never freezes on a stale turn.
    final leased = _leasedUntil;
    if (leased != null) {
      if (_clock().isBefore(leased)) return;
      _leasedUntil = null;
    }
    final now = snapshot.startedAt.add(snapshot.elapsed);
    if (now.difference(_lastNotification) < notificationInterval) return;
    _lastNotification = now;
    unawaited(host.updateNotificationText(notificationTextFor(snapshot)));
  }

  void _send(RecordingSnapshot snapshot) =>
      host.sendDataToMain(snapshot.toMap());
}

/// The second line of the recording notification: distance and time.
///
/// Formatted here rather than with the app's localisations because the service
/// isolate has no `BuildContext` and no locale; the units are the metric ones
/// the rest of the app uses.
String notificationTextFor(RecordingSnapshot snapshot) {
  final kilometers = (snapshot.distanceM / 1000).toStringAsFixed(1);
  final seconds = snapshot.elapsed.inSeconds;
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final rest = seconds % 60;
  String two(int value) => value.toString().padLeft(2, '0');
  final clock = hours > 0
      ? '$hours:${two(minutes)}:${two(rest)}'
      : '${two(minutes)}:${two(rest)}';
  final suffix = snapshot.status == RecordingStatus.paused ? ' · ⏸' : '';
  return '$kilometers km · $clock$suffix';
}
