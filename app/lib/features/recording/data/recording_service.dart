import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../../core/l10n/localized_text.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../map/data/position_provider.dart';
import '../../sensors/application/sensor_hub.dart';
import '../../sensors/domain/sensor_snapshot.dart';
import '../domain/gps_precision.dart';
import '../domain/recording_snapshot.dart';
import '../domain/recording_state.dart';
import '../domain/ride.dart';
import 'recording_engine.dart';
import 'recording_journal.dart';
import 'recording_positions.dart';
import 'recording_task_handler.dart';
import 'ride_repository.dart';

/// A recording service operation failed.
class RecordingException implements LocalizedException {
  /// Creates the exception.
  const RecordingException(this.message);

  /// What the platform said, in English, for the log.
  final String message;

  @override
  String describe(AppLocalizations l10n) => l10n.recordingServiceFailed;

  @override
  String toString() => 'RecordingException: $message';
}

/// Stopping the recorder was not confirmed, so its journal and state file
/// were left in place for recovery.
final class RecordingShutdownException extends RecordingException {
  /// Creates the exception.
  const RecordingShutdownException(super.message);

  @override
  String describe(AppLocalizations l10n) => l10n.recordingStopUnconfirmed;

  @override
  String toString() => 'RecordingShutdownException: $message';
}

/// Everything the recording UI may ask of the recorder.
///
/// One interface, two very different implementations: on Android the recorder
/// lives in a foreground service isolate and this is a remote control; on iOS
/// it runs in this very isolate. The screens cannot tell the difference, and
/// the widget tests use a third implementation that records calls.
abstract class RecordingService {
  /// One snapshot per second while a ride is being recorded.
  Stream<RecordingSnapshot> get snapshots;

  /// The last snapshot seen, so a screen that is rebuilt shows numbers at once.
  RecordingSnapshot? get lastSnapshot;

  /// Whether a recording is under way — on Android also when the app was
  /// restarted while the service kept running.
  Future<bool> get isRunning;

  /// The unfinished recording described by `recording_state.json`, if any.
  Future<RecordingState?> pendingState();

  /// Starts a ride, optionally following the saved route [routeId].
  ///
  /// [notificationTitle] is the first line of the Android notification; it is
  /// passed in because only the UI knows the locale. [precision] is the GPS
  /// profile the ride is recorded at; it travels with the recording state,
  /// which is how it reaches the service isolate.
  Future<void> start({
    required String notificationTitle,
    String? routeId,
    GpsPrecision precision = GpsPrecision.normal,
  });

  /// Suspends journalling.
  Future<void> pause();

  /// Continues journalling.
  Future<void> resume();

  /// Finishes the ride and writes it to the database.
  ///
  /// Returns the saved ride, or `null` when too little was recorded to keep —
  /// the journal and the state file are removed either way. Throws
  /// [RecordingShutdownException] when the recorder could not confirm that it
  /// stopped; nothing is finalised or deleted then.
  Future<Ride?> stop({required String rideName});

  /// Stops the recorder without writing anything, and hands back the
  /// recording that is now waiting for a name.
  ///
  /// The journal and the state file stay on disk, so what is left behind is
  /// an interrupted recording like any other: [finishInterrupted] turns it
  /// into a ride, [discardInterrupted] throws it away, and a crash in between
  /// leaves the launch check to offer the rider the same two choices.
  ///
  /// Returns `null` when nothing was being recorded. Throws
  /// [RecordingShutdownException] when the recorder could not confirm that it
  /// stopped; the journal and the state file stay in place for recovery then.
  Future<RecordingState?> halt();

  /// Re-subscribes to a recorder that outlived the UI. Returns whether one was
  /// still running.
  Future<bool> reattach();

  /// Continues the interrupted recording [state] instead of finishing it.
  Future<void> resumeInterrupted(
    RecordingState state, {
    required String notificationTitle,
    GpsPrecision? precision,
  });

  /// Records onto the already finished ride [ride], continuing its track and
  /// its figures instead of starting a new one.
  ///
  /// Does nothing when a recording is already under way.
  Future<void> continueRide(
    Ride ride, {
    required String notificationTitle,
    GpsPrecision precision = GpsPrecision.normal,
  });

  /// Turns the journal of the interrupted recording [state] into a ride.
  Future<Ride?> finishInterrupted(
    RecordingState state, {
    required String rideName,
  });

  /// Throws the interrupted recording [state] away.
  Future<void> discardInterrupted(RecordingState state);

  /// Releases the snapshot stream; a running Android service keeps going.
  Future<void> dispose();
}

/// What both implementations share: the store, the finalising and the
/// bookkeeping of the last snapshot.
abstract base class BaseRecordingService implements RecordingService {
  /// Creates the base.
  BaseRecordingService({
    required Future<RecordingStore> store,
    required this.rides,
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _storeFuture = store,
       _uuid = uuid ?? const Uuid(),
       clock = clock ?? DateTime.now;

  /// The rides table.
  final RideRepository rides;

  /// The clock, injected so tests can pin the dates.
  final DateTime Function() clock;

  final Future<RecordingStore> _storeFuture;
  final Uuid _uuid;
  final StreamController<RecordingSnapshot> snapshotSink =
      StreamController<RecordingSnapshot>.broadcast();

  RecordingSnapshot? _lastSnapshot;

  @override
  Stream<RecordingSnapshot> get snapshots => snapshotSink.stream;

  @override
  RecordingSnapshot? get lastSnapshot => _lastSnapshot;

  /// The journal directory, opened once.
  Future<RecordingStore> get store => _storeFuture;

  @override
  Future<RecordingState?> pendingState() async => (await store).readState();

  @override
  Future<Ride?> finishInterrupted(
    RecordingState state, {
    required String rideName,
  }) => finalize(state, rideName: rideName);

  /// Hands [ride] back to the recorder.
  ///
  /// The ride's own track becomes the journal of a recording with the ride's
  /// id, and the state file gets the ride's start, its route and its pauses
  /// plus the seam it is being picked up across. From there this is an
  /// interrupted recording like any other, so the resume machinery — and on
  /// Android the foreground service that reads the very same two files — does
  /// the rest. Finishing it writes the row again, id and all.
  ///
  /// The upload markers go: a continued ride is not the ride that was sent.
  @override
  Future<void> continueRide(
    Ride ride, {
    required String notificationTitle,
    GpsPrecision precision = GpsPrecision.normal,
  }) async {
    if (await isRunning) return;
    final state = await prepareContinuation(ride, precision: precision);
    await resumeInterrupted(
      state,
      notificationTitle: notificationTitle,
      precision: precision,
    );
  }

  /// Writes the journal and the interrupted state that continuing [ride]
  /// starts from, and forgets the ride's uploads. The Android implementation
  /// runs this inside its shutdown critical section before it resumes.
  @protected
  Future<RecordingState> prepareContinuation(
    Ride ride, {
    required GpsPrecision precision,
  }) async {
    final opened = await store;
    await opened.writeJournal(ride.id, ride.points);
    final state = continuationState(ride, precision: precision);
    await opened.writeState(state);
    await rides.clearUploads(ride.id);
    return state;
  }

  /// The recording that continues [ride]; see [continueRide].
  RecordingState continuationState(
    Ride ride, {
    GpsPrecision precision = GpsPrecision.normal,
  }) => RecordingState(
    rideId: ride.id,
    startedAt: ride.startedAt,
    status: RecordingStatus.active,
    routeId: ride.routeId,
    precision: precision,
    pauses: <RidePause>[
      ...ride.pauses,
      RidePause.seam(startedAt: ride.endedAt, endedAt: clock().toUtc()),
    ],
  );

  @override
  Future<void> discardInterrupted(RecordingState state) async {
    final opened = await store;
    await opened.deleteJournal(state.rideId);
    await opened.clearState();
  }

  @override
  Future<void> dispose() async {
    if (!snapshotSink.isClosed) await snapshotSink.close();
  }

  /// Publishes [snapshot] to the UI.
  void publish(RecordingSnapshot snapshot) {
    _lastSnapshot = snapshot.status == RecordingStatus.idle ? null : snapshot;
    if (!snapshotSink.isClosed) snapshotSink.add(snapshot);
  }

  /// The state a recovered recording is resumed with.
  ///
  /// A crash can leave the pause the recorder was sitting in open. Closing it
  /// at the moment the rider picks the recording up keeps the pause boundary
  /// exact when the ride is finished.
  @protected
  RecordingState resumedState(RecordingState state, {GpsPrecision? precision}) {
    final pauses = state.pauses;
    final openPause =
        state.status == RecordingStatus.paused &&
        pauses.isNotEmpty &&
        pauses.last.endedAt == null;
    return state.copyWith(
      status: RecordingStatus.active,
      precision: precision,
      pauses: openPause
          ? <RidePause>[
              ...pauses.take(pauses.length - 1),
              pauses.last.ending(clock().toUtc()),
            ]
          : pauses,
    );
  }

  /// A fresh recording state for a ride that starts now.
  RecordingState newState({
    String? routeId,
    GpsPrecision precision = GpsPrecision.normal,
  }) => RecordingState(
    rideId: _uuid.v4(),
    startedAt: clock().toUtc(),
    status: RecordingStatus.active,
    routeId: routeId,
    precision: precision,
  );

  /// Reads the journal of [state], writes the `rides` row and cleans up.
  ///
  /// A recording with fewer than two fixes is thrown away instead of becoming
  /// a ride of zero metres.
  Future<Ride?> finalize(
    RecordingState state, {
    required String rideName,
  }) async {
    final opened = await store;
    final points = await opened.readJournal(state.rideId);
    if (points.length < 2) {
      await opened.deleteJournal(state.rideId);
      await opened.clearState();
      _lastSnapshot = null;
      return null;
    }
    // A continued ride replaces its own row and keeps what the rider gave it:
    // the name they may have typed and the notes they may have written. Only
    // the uploads are dropped, and those went at the moment it was continued.
    final continued = state.isContinuation
        ? await rides.rideById(state.rideId)
        : null;
    final ride = await rides.finalizeRide(
      rideId: state.rideId,
      name: continued?.name ?? rideName,
      points: points,
      startedAt: state.startedAt,
      endedAt: points.last.time ?? clock().toUtc(),
      routeId: state.routeId,
      pauses: _pausesForFinish(
        state.pauses,
        lastEvidenceAt: points.last.time,
        finishedAt: clock().toUtc(),
      ),
      notes: continued?.notes,
    );
    await opened.deleteJournal(state.rideId);
    await opened.clearState();
    _lastSnapshot = null;
    return ride;
  }

  /// The pauses to store with a finished ride.
  ///
  /// A crash can leave the last one open, and permanent data must not. The end
  /// is bounded by the last journalled evidence rather than by the moment the
  /// rider answers the recovery dialog, which may be hours later: after that
  /// fix there is no proof the old recorder was still alive. A pause that only
  /// began after that evidence is closed at its own start, never backwards;
  /// without a timestamped fix the finish time is the only bound there is.
  List<RidePause> _pausesForFinish(
    List<RidePause> pauses, {
    required DateTime? lastEvidenceAt,
    required DateTime finishedAt,
  }) {
    if (pauses.isEmpty || pauses.last.endedAt != null) return pauses;
    final open = pauses.last;
    final evidence = lastEvidenceAt?.toUtc();
    var end = evidence ?? finishedAt;
    if (end.isBefore(open.startedAt)) end = open.startedAt;
    return <RidePause>[...pauses.take(pauses.length - 1), open.ending(end)];
  }
}

/// The recorder for platforms without a service isolate: iOS, and the desktop
/// builds used while developing.
///
/// The engine runs right here, fed by geolocator. On iOS `UIBackgroundModes
/// location` keeps this isolate alive with the screen off; force-quitting the
/// app ends the recording, which is what the recovery dialog is for.
final class MainIsolateRecordingService extends BaseRecordingService {
  /// Creates the service.
  MainIsolateRecordingService({
    required super.store,
    required super.rides,
    required this.positions,
    super.uuid,
    super.clock,
    this.platform,
    this.sensors,
    this.ticks,
  });

  /// Where the fixes come from.
  final PositionSource positions;

  /// What drives the one-second snapshot and auto-pause events; injected by
  /// the tests so they do not wait on wall-clock time.
  final Stream<DateTime> Function()? ticks;

  /// What the paired sensors are saying; the hub lives in this isolate, so
  /// the engine simply reads it.
  final SensorSnapshot Function()? sensors;

  /// Overrides the platform the location settings are built for; tests only.
  final TargetPlatform? platform;

  RecordingEngine? _engine;
  StreamSubscription<RecordingSnapshot>? _subscription;

  @override
  Future<bool> get isRunning async => _engine != null;

  @override
  Future<void> start({
    required String notificationTitle,
    String? routeId,
    GpsPrecision precision = GpsPrecision.normal,
  }) async {
    if (_engine != null) return;
    await _run(
      newState(routeId: routeId, precision: precision),
      seed: const <TrackPoint>[],
    );
  }

  @override
  Future<void> resumeInterrupted(
    RecordingState state, {
    required String notificationTitle,
    GpsPrecision? precision,
  }) async {
    if (_engine != null) return;
    final opened = await store;
    await _run(
      resumedState(state, precision: precision),
      seed: await opened.readJournal(state.rideId),
    );
  }

  @override
  Future<void> pause() async => _engine?.pause();

  @override
  Future<void> resume() async => _engine?.resume();

  @override
  Future<Ride?> stop({required String rideName}) async {
    final state = await halt();
    return state == null ? null : finalize(state, rideName: rideName);
  }

  @override
  Future<RecordingState?> halt() async {
    final engine = _engine;
    _engine = null;
    await _subscription?.cancel();
    _subscription = null;
    if (engine == null) return pendingState();
    await engine.stop();
    publish(engine.snapshot);
    return engine.state;
  }

  @override
  Future<bool> reattach() async => _engine != null;

  @override
  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    await _engine?.stop();
    _engine = null;
    await super.dispose();
  }

  Future<void> _run(
    RecordingState state, {
    required List<TrackPoint> seed,
  }) async {
    final opened = await store;
    final restarted = state.withInterruptionSeam(
      lastEvidenceAt: seed.isEmpty ? null : seed.last.time,
      restartedAt: clock().toUtc(),
    );
    await opened.writeState(restarted);
    final journal = opened.openJournal(restarted.rideId);
    await journal.open();
    final engine = RecordingEngine(
      store: opened,
      journal: journal,
      initialState: restarted,
      fixes: recordingFixes(
        positions,
        platform: platform,
        precision: state.precision,
      ),
      ticks:
          ticks?.call() ??
          Stream<DateTime>.periodic(const Duration(seconds: 1), (_) => clock()),
      clock: clock,
      sensors: sensors,
    )..seed(seed);
    _subscription = engine.snapshots.listen(publish);
    await engine.start();
    _engine = engine;
  }
}

/// Id of the recording notification, so it is replaced rather than stacked.
const int recordingServiceId = 4711;

/// The main isolate's channel to the Android foreground service.
///
/// Behind an interface because every method is a plugin static that reaches
/// for a platform channel: the service/handler ordering only exists when both
/// sides can run in one test.
abstract interface class ForegroundServiceControl {
  /// Whether the foreground service is running.
  Future<bool> get isRunning;

  /// Starts the foreground service.
  Future<ServiceRequestResult> startService({
    required String notificationTitle,
    required String notificationText,
    void Function()? callback,
  });

  /// Stops the foreground service.
  Future<void> stopService();

  /// Opens the port messages from the service arrive on.
  void initCommunicationPort();

  /// Subscribes [callback] to messages from the service.
  void addTaskDataCallback(void Function(Object data) callback);

  /// Removes [callback].
  void removeTaskDataCallback(void Function(Object data) callback);

  /// Sends [data] to the service isolate.
  void sendDataToTask(Object data);
}

/// [ForegroundServiceControl] over the `FlutterForegroundTask` statics.
final class FlutterForegroundServiceControl
    implements ForegroundServiceControl {
  /// Creates the channel.
  const FlutterForegroundServiceControl();

  @override
  Future<bool> get isRunning => FlutterForegroundTask.isRunningService;

  @override
  Future<ServiceRequestResult> startService({
    required String notificationTitle,
    required String notificationText,
    void Function()? callback,
  }) {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'velorki_recording',
        channelName: notificationTitle,
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        // One event per second drives the snapshot and the auto-pause clock.
        eventAction: ForegroundTaskEventAction.repeat(1000),
        // The CPU has to stay awake with the screen off; this is the wake lock
        // that matters, wakelock_plus only keeps the display on.
        allowWakeLock: true,
        allowWifiLock: false,
        allowAutoRestart: true,
      ),
    );
    return FlutterForegroundTask.startService(
      serviceId: recordingServiceId,
      serviceTypes: const [ForegroundServiceTypes.location],
      notificationTitle: notificationTitle,
      notificationText: notificationText,
      callback: callback,
    );
  }

  @override
  Future<void> stopService() async {
    await FlutterForegroundTask.stopService();
  }

  @override
  void initCommunicationPort() => FlutterForegroundTask.initCommunicationPort();

  @override
  void addTaskDataCallback(void Function(Object data) callback) =>
      FlutterForegroundTask.addTaskDataCallback(callback);

  @override
  void removeTaskDataCallback(void Function(Object data) callback) =>
      FlutterForegroundTask.removeTaskDataCallback(callback);

  @override
  void sendDataToTask(Object data) =>
      FlutterForegroundTask.sendDataToTask(data);
}

final class _UnresolvedShutdown {
  _UnresolvedShutdown({required this.rideId, required this.generation});

  final String? rideId;
  final String? generation;
  final Completer<void> terminal = Completer<void>();

  bool accepts(Object? terminalRideId, Object? terminalGeneration) =>
      rideId == terminalRideId && generation == terminalGeneration;
}

/// The recorder on Android: a foreground service with the `location` type.
///
/// This class never touches the GPS itself. It writes `recording_state.json`,
/// starts the service — which reads that file and does the work — and then
/// only relays snapshots and commands.
final class ForegroundTaskRecordingService extends BaseRecordingService {
  /// Creates the service.
  ForegroundTaskRecordingService({
    required super.store,
    required super.rides,
    super.uuid,
    super.clock,
    this.control = const FlutterForegroundServiceControl(),
    Duration? stopSignalTimeout,
    Duration? unresolvedShutdownTimeout,
  }) : _stopSignalTimeout = stopSignalTimeout ?? const Duration(seconds: 3),
       _unresolvedShutdownTimeout =
           unresolvedShutdownTimeout ?? const Duration(seconds: 10);

  /// At most one sensor snapshot this often reaches the service isolate.
  ///
  /// A strap reports several times a second and the fixes arrive at one a
  /// second at best, so anything faster would only cost wake-ups.
  static const Duration sensorInterval = Duration(seconds: 1);

  final Duration _stopSignalTimeout;
  final Duration _unresolvedShutdownTimeout;

  /// The channel this service talks to the foreground service through.
  final ForegroundServiceControl control;

  bool _listening = false;
  Future<void> _entries = Future<void>.value();
  _UnresolvedShutdown? _unresolvedShutdown;
  SensorSnapshot? _sensorsSent;
  SensorSnapshot? _sensorsPending;
  DateTime? _sensorsAt;
  Timer? _sensorsTimer;

  /// Forwards what the sensors are saying to the recorder in the service
  /// isolate, at most once per [sensorInterval].
  ///
  /// A snapshot that arrives inside the interval is held and sent when it
  /// runs out, so the recorder always ends up with the newest one rather than
  /// with whichever happened to fall on the boundary.
  void publishSensors(SensorSnapshot snapshot) {
    if (snapshot == _sensorsSent) return;
    _sensorsPending = snapshot;
    final last = _sensorsAt;
    final waited = last == null ? sensorInterval : clock().difference(last);
    if (waited < sensorInterval) {
      _sensorsTimer ??= Timer(sensorInterval - waited, _flushSensors);
      return;
    }
    _flushSensors();
  }

  void _flushSensors() {
    _sensorsTimer?.cancel();
    _sensorsTimer = null;
    final snapshot = _sensorsPending;
    if (snapshot == null) return;
    _sensorsPending = null;
    _sensorsSent = snapshot;
    _sensorsAt = clock();
    control.sendDataToTask(<String, Object?>{
      recordingMessageKind: recordingSensorsMessage,
      ...snapshot.toMap(),
    });
  }

  @override
  Future<bool> get isRunning => control.isRunning;

  @override
  Future<void> start({
    required String notificationTitle,
    String? routeId,
    GpsPrecision precision = GpsPrecision.normal,
  }) => _serialized(() async {
    await _awaitShutdownBoundary();
    if (await isRunning) return;
    final opened = await store;
    final state = newState(
      routeId: routeId,
      precision: precision,
    ).copyWith(serviceGeneration: _uuid.v4());
    await opened.deleteJournal(state.rideId);
    await opened.writeState(state);
    await _startService(notificationTitle);
  });

  @override
  Future<void> resumeInterrupted(
    RecordingState state, {
    required String notificationTitle,
    GpsPrecision? precision,
  }) => _serialized(() async {
    await _awaitShutdownBoundary();
    if (await isRunning) return;
    await _startResumedGeneration(
      state,
      notificationTitle: notificationTitle,
      precision: precision,
    );
  });

  @override
  Future<void> continueRide(
    Ride ride, {
    required String notificationTitle,
    GpsPrecision precision = GpsPrecision.normal,
  }) => _serialized(() async {
    await _awaitShutdownBoundary();
    if (await isRunning) return;
    final state = await prepareContinuation(ride, precision: precision);
    await _startResumedGeneration(
      state,
      notificationTitle: notificationTitle,
      precision: precision,
    );
  });

  /// Writes [state] for the service generation that is about to start and
  /// starts it. The caller holds the shutdown boundary and has already found
  /// no service running.
  Future<void> _startResumedGeneration(
    RecordingState state, {
    required String notificationTitle,
    GpsPrecision? precision,
  }) async {
    final opened = await store;
    final restarted = resumedState(
      state,
      precision: precision,
    ).copyWith(serviceGeneration: _uuid.v4());
    await opened.writeState(restarted);
    await _startService(notificationTitle);
  }

  @override
  Future<Ride?> finishInterrupted(
    RecordingState state, {
    required String rideName,
  }) => _serialized(() async {
    await _awaitShutdownBoundary();
    return super.finishInterrupted(state, rideName: rideName);
  });

  @override
  Future<void> discardInterrupted(RecordingState state) =>
      _serialized(() async {
        await _awaitShutdownBoundary();
        await super.discardInterrupted(state);
      });

  @override
  Future<void> pause() async => _command(recordingCommandPause);

  @override
  Future<void> resume() async => _command(recordingCommandResume);

  @override
  Future<Ride?> stop({required String rideName}) => _serialized(() async {
    final state = await _haltCritical();
    return state == null ? null : finalize(state, rideName: rideName);
  });

  @override
  Future<RecordingState?> halt() => _serialized(_haltCritical);

  /// Stops the current generation, resolving an earlier unconfirmed shutdown
  /// first.
  ///
  /// The terminal signal means the journal is closed and the last state write
  /// has landed. Until it arrives the shutdown is a critical section: every
  /// entry that can finalise, delete or start a recording waits here, so the
  /// generation still writing cannot overlap with its replacement. If the
  /// write is truly hung this stays unresolved until the wedged service
  /// process dies; keeping the rider from starting over it is the correct
  /// degradation.
  Future<RecordingState?> _haltCritical() async {
    await _awaitShutdownBoundary();
    if (!await isRunning) return pendingState();

    final current = await pendingState();
    final shutdown = _UnresolvedShutdown(
      rideId: current?.rideId,
      generation: current?.serviceGeneration,
    );
    _unresolvedShutdown = shutdown;
    _attach();
    try {
      _command(recordingCommandStop);
      // flutter_foreground_task does not expose onDestroy's Dart completion:
      // stopService returns when the native running flag flips, which can be
      // before the isolate has closed the journal and written the last state.
      // The terminal message is the only proof of that completion, so the
      // fallback service stop has to be awaited for the same signal too.
      await _terminalWithin(shutdown, _stopSignalTimeout);
      await control.stopService();
      if (!shutdown.terminal.isCompleted) {
        await _terminalWithin(shutdown, _stopSignalTimeout);
      }
      if (!shutdown.terminal.isCompleted) {
        throw const RecordingShutdownException(
          'the terminal stop signal did not arrive',
        );
      }
      // Read after the stop, not before the command: the service may still
      // have been writing its restart seam or a pause already on its way.
      return await pendingState();
    } finally {
      if (shutdown.terminal.isCompleted) {
        _clearUnresolvedShutdown(shutdown);
      }
    }
  }

  /// Waits for the terminal signal of an earlier unconfirmed shutdown.
  ///
  /// A bounded wait, but a generous one: once the signal arrives the files are
  /// consistent again, while replacing the generation before it would make the
  /// late write corrupt or lose the ride. Timing out fails closed through the
  /// same unconfirmed-shutdown error the first stop used.
  Future<void> _awaitShutdownBoundary() async {
    final shutdown = _unresolvedShutdown;
    if (shutdown == null) return;
    _attach();
    if (!await _terminalWithin(shutdown, _unresolvedShutdownTimeout)) {
      throw const RecordingShutdownException(
        'the terminal stop signal did not arrive',
      );
    }
    _clearUnresolvedShutdown(shutdown);
  }

  Future<bool> _terminalWithin(
    _UnresolvedShutdown shutdown,
    Duration timeout,
  ) async {
    if (shutdown.terminal.isCompleted) return true;
    try {
      await shutdown.terminal.future.timeout(timeout);
      return true;
    } on TimeoutException {
      return shutdown.terminal.isCompleted;
    }
  }

  void _clearUnresolvedShutdown(_UnresolvedShutdown shutdown) {
    if (!identical(_unresolvedShutdown, shutdown)) return;
    _unresolvedShutdown = null;
    _detach();
  }

  /// Runs one persistent recording operation at a time. A timed-out shutdown
  /// leaves only its terminal future behind; because every later entry queues
  /// here and then awaits that future before touching the files, no two
  /// service generations can overlap.
  Future<T> _serialized<T>(Future<T> Function() entry) {
    final completer = Completer<T>();
    _entries = _entries.then((_) async {
      try {
        completer.complete(await entry());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  @override
  Future<bool> reattach() async {
    if (!await isRunning) return false;
    _attach();
    _command(recordingCommandSync);
    return true;
  }

  @override
  Future<void> dispose() async {
    _sensorsTimer?.cancel();
    _sensorsTimer = null;
    _detach();
    await super.dispose();
  }

  Future<void> _startService(String notificationTitle) async {
    _attach();
    final result = await control.startService(
      notificationTitle: notificationTitle,
      notificationText: '0.0 km · 00:00',
      callback: startRecordingCallback,
    );
    if (result is ServiceRequestFailure) {
      _detach();
      final opened = await store;
      await opened.clearState();
      throw RecordingException(result.error.toString());
    }
  }

  void _attach() {
    if (_listening) return;
    _listening = true;
    control.initCommunicationPort();
    control.addTaskDataCallback(_onTaskData);
  }

  void _detach() {
    if (!_listening) return;
    _listening = false;
    control.removeTaskDataCallback(_onTaskData);
  }

  // The plugin hands a command only to the Dart task that exists at that
  // instant, and drops it without an error while the native service is dead
  // or its replacement task isolate is not up yet. There is no durable replay
  // within this architecture: halt()'s service-stop fallback covers a native
  // service that is still alive, but commands sent into that window — pause
  // and resume among them — remain lost.
  void _command(String command) => control.sendDataToTask(<String, Object?>{
    recordingMessageKind: recordingCommandMessage,
    recordingCommandKey: command,
  });

  void _onTaskData(Object data) {
    if (data is! Map) return;
    switch (data[recordingMessageKind]) {
      case recordingSnapshotMessage:
        publish(RecordingSnapshot.fromMap(data));
      case recordingStoppedMessage:
        final shutdown = _unresolvedShutdown;
        if (shutdown != null &&
            !shutdown.terminal.isCompleted &&
            shutdown.accepts(
              data[recordingRideIdKey],
              data[recordingGenerationKey],
            )) {
          shutdown.terminal.complete();
        }
    }
  }
}

/// The journal directory of the running app.
final recordingStoreProvider = Provider<Future<RecordingStore>>((ref) {
  final opening = RecordingStore.open();
  // A platform without `path_provider` — a widget test that forgot the
  // override — must fail where the store is used, not as an unhandled async
  // error somewhere else. Listening once here marks the failure as handled;
  // every `await` on the same future still sees it.
  unawaited(opening.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
  return opening;
});

/// The recorder, picked for the platform the app is running on.
///
/// The sensor hub lives in this isolate either way. On iOS the engine reads it
/// straight through a callback; on Android the recorder is behind an isolate
/// boundary, so every change is pushed across the port instead.
final recordingServiceProvider = Provider<RecordingService>((ref) {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final service = ForegroundTaskRecordingService(
      store: ref.watch(recordingStoreProvider),
      rides: ref.watch(rideRepositoryProvider),
    );
    ref.listen<SensorSnapshot>(
      sensorHubProvider,
      (_, next) => service.publishSensors(next),
    );
    ref.onDispose(service.dispose);
    return service;
  }
  final service = MainIsolateRecordingService(
    store: ref.watch(recordingStoreProvider),
    rides: ref.watch(rideRepositoryProvider),
    positions: ref.watch(positionSourceProvider),
    sensors: () => ref.read(sensorHubProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});
