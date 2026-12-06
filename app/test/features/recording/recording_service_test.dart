import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/core/db/database.dart';
import 'package:velorki/core/geo/ride_stats.dart';
import 'package:velorki/features/recording/data/recording_journal.dart';
import 'package:velorki/features/recording/data/recording_recovery.dart';
import 'package:velorki/features/recording/data/recording_service.dart';
import 'package:velorki/features/recording/data/recording_task_handler.dart';
import 'package:velorki/features/recording/data/ride_repository.dart';
import 'package:velorki/features/recording/domain/recording_snapshot.dart';
import 'package:velorki/features/recording/domain/recording_state.dart';
import 'package:velorki/features/recording/domain/ride.dart';
import 'package:velorki/features/sensors/domain/sensor_snapshot.dart';
import 'package:velorki_geo/velorki_geo.dart';

import 'support/fakes.dart';

final DateTime _start = DateTime.utc(2026, 9, 12, 10);

SensorSnapshot _reading(int heartRate, int second) => SensorSnapshot(
  heartRateBpm: heartRate,
  heartRateAt: _start.add(Duration(seconds: second)),
);

/// A store whose next state-file write can be held where the service isolate
/// would hold it: after the restart seam is computed, before it is persisted.
class _BlockingWriteStore extends RecordingStore {
  _BlockingWriteStore(super.directory);

  Completer<void>? blockNextWrite;
  int journalReplacements = 0;
  final List<Completer<void>> _waiting = <Completer<void>>[];

  Future<void> nextWrite() {
    final completer = Completer<void>();
    _waiting.add(completer);
    return completer.future;
  }

  @override
  Future<void> writeJournal(String rideId, List<TrackPoint> points) {
    journalReplacements++;
    return super.writeJournal(rideId, points);
  }

  @override
  Future<void> writeState(RecordingState state) async {
    final waiting = List<Completer<void>>.of(_waiting);
    _waiting.clear();
    for (final completer in waiting) {
      completer.complete();
    }
    final blocker = blockNextWrite;
    if (blocker != null) {
      blockNextWrite = null;
      await blocker.future;
    }
    await super.writeState(state);
  }
}

/// Forwards the task's messages into the fake service channel, as the port
/// would between the two isolates.
class _ForwardingHost extends FakeForegroundServiceHost {
  _ForwardingHost(this.control);

  final FakeForegroundServiceControl control;

  @override
  void sendDataToMain(Object data) {
    super.sendDataToMain(data);
    control.emitFromTask(data);
  }
}

/// A shutdown whose last state write is wedged behind the startup write.
///
/// The service's stop command is deliberately not wired to the handler, as the
/// plugin can drop it while a replacement task isolate comes up; only the
/// native destruction fallback reaches the recorder. Releasing
/// [startupBlocker] lets the startup write, the shutdown write and then the
/// terminal message through in their real order.
class _WedgedShutdown {
  _WedgedShutdown({
    required this.directory,
    required this.store,
    required this.fixes,
    required this.service,
    required this.startupBlocker,
    required this.starting,
    required this.destructions,
  });

  final Directory directory;
  final _BlockingWriteStore store;
  final StreamController<TrackPoint> fixes;
  final ForegroundTaskRecordingService service;
  final Completer<void> startupBlocker;
  final Future<void> starting;
  final List<Future<void>> destructions;

  Future<void> close() async {
    await service.dispose();
    await fixes.close();
    if (directory.existsSync()) await directory.delete(recursive: true);
  }
}

Future<_WedgedShutdown> _wedgedShutdown(
  VelorkiDatabase db,
  FakeForegroundServiceControl control,
) async {
  final directory = await Directory.systemTemp.createTemp(
    'velorki_recording_wedged',
  );
  final fixes = StreamController<TrackPoint>.broadcast();
  final store = _BlockingWriteStore(directory);
  await store.writeState(
    RecordingState(
      rideId: 'ride-1',
      startedAt: _start,
      status: RecordingStatus.active,
      serviceGeneration: 'generation-1',
    ),
  );
  final journal = store.openJournal('ride-1');
  await journal.open();
  await journal.append(_fix(0, 0));
  await journal.append(_fix(1, 10));
  await journal.close();

  final now = _start.add(const Duration(seconds: 4));
  final host = _ForwardingHost(control);
  final handler = RecordingTaskHandler(
    host: host,
    openStore: () async => store,
    fixes: (_) => fixes.stream,
    clock: () => now,
  );
  final service = ForegroundTaskRecordingService(
    store: Future<RecordingStore>.value(store),
    rides: RideRepository(db.ridesDao),
    clock: () => now,
    control: control,
    stopSignalTimeout: const Duration(milliseconds: 20),
    unresolvedShutdownTimeout: const Duration(milliseconds: 200),
  );

  final startupBlocker = Completer<void>();
  store.blockNextWrite = startupBlocker;
  final startupWrite = store.nextWrite();
  final starting = handler.onStart(now, TaskStarter.developer);
  await startupWrite;

  final destructions = <Future<void>>[];
  control.onStopService = () {
    final destroying = handler.onDestroy(now, false);
    destructions.add(destroying);
    return destroying;
  };
  return _WedgedShutdown(
    directory: directory,
    store: store,
    fixes: fixes,
    service: service,
    startupBlocker: startupBlocker,
    starting: starting,
    destructions: destructions,
  );
}

Future<void> _releaseWedgedShutdown(_WedgedShutdown wedged) async {
  if (!wedged.startupBlocker.isCompleted) wedged.startupBlocker.complete();
  if (wedged.destructions.isNotEmpty) {
    await Future.wait(wedged.destructions).timeout(const Duration(seconds: 10));
  }
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 5));

TrackPoint _fix(int seconds, double meters) => TrackPoint(
  LatLng(48 + meters / 111194.9266, 11),
  time: _start.add(Duration(seconds: seconds)),
);

void main() {
  late VelorkiDatabase db;
  late FakeForegroundServiceControl control;
  late List<Object> sent;

  setUp(() {
    db = VelorkiDatabase.memory();
    control = FakeForegroundServiceControl();
    sent = control.sent;
  });

  tearDown(() => db.close());

  /// The Android service with the port to the task isolate replaced by a list,
  /// on a clock the test winds forward.
  ///
  /// Nothing here opens the store: forwarding the sensors touches neither the
  /// journal nor the database.
  ForegroundTaskRecordingService service(DateTime Function() now) =>
      ForegroundTaskRecordingService(
        store: Future<RecordingStore>.value(
          RecordingStore(Directory(Directory.systemTemp.path)),
        ),
        rides: RideRepository(db.ridesDao),
        clock: now,
        control: control,
      );

  test(
    'resuming a crashed manual pause closes it so post-resume riding counts',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'velorki_recording_service',
      );
      final positions = FakePositionSource();
      try {
        final store = RecordingStore(directory);
        final journal = store.openJournal('ride-1');
        await journal.open();
        await journal.append(TrackPoint(const LatLng(48, 11), time: _start));
        await journal.append(
          TrackPoint(
            const LatLng(48 + 10 / 111194.9266, 11),
            time: _start.add(const Duration(seconds: 1)),
          ),
        );
        await journal.close();

        var now = _start.add(const Duration(seconds: 10));
        final service = MainIsolateRecordingService(
          store: Future<RecordingStore>.value(store),
          rides: RideRepository(db.ridesDao),
          positions: positions,
          clock: () => now,
        );
        final crashed = RecordingState(
          rideId: 'ride-1',
          startedAt: _start,
          status: RecordingStatus.paused,
          pauses: <RidePause>[
            RidePause.manual(startedAt: _start.add(const Duration(seconds: 2))),
          ],
        );

        await service.resumeInterrupted(crashed, notificationTitle: 'Ride');

        final resumed = await store.readState();
        expect(resumed!.status, RecordingStatus.active);
        expect(resumed.pauses, hasLength(2));
        expect(resumed.pauses.first.endedAt, now);
        expect(resumed.pauses.last.seam, isTrue);
        expect(
          resumed.pauses.last.startedAt,
          _start.add(const Duration(seconds: 1)),
        );
        expect(resumed.pauses.last.endedAt, now);

        positions.emit(seconds: 11, meters: 20);
        await Future<void>.delayed(const Duration(milliseconds: 1));
        positions.emit(seconds: 12, meters: 30);
        await Future<void>.delayed(const Duration(milliseconds: 1));

        now = _start.add(const Duration(seconds: 20));
        final ride = await service.stop(rideName: 'Ride');
        expect(ride, isNotNull);
        expect(ride!.stats.distanceM, closeTo(20, 0.1));
        await service.dispose();
      } finally {
        await positions.close();
        if (directory.existsSync()) await directory.delete(recursive: true);
      }
    },
  );

  test('fixes journalled during an automatic pause finish with the live statistics', () async {
    final directory = await Directory.systemTemp.createTemp(
      'velorki_recording_service',
    );
    final positions = FakePositionSource();
    final ticks = StreamController<DateTime>.broadcast();
    final snapshots = <RecordingSnapshot>[];
    StreamSubscription<RecordingSnapshot>? subscription;
    try {
      final store = RecordingStore(directory);
      var now = _start;
      final service = MainIsolateRecordingService(
        store: Future<RecordingStore>.value(store),
        rides: RideRepository(db.ridesDao),
        positions: positions,
        clock: () => now,
        ticks: () => ticks.stream,
      );
      subscription = service.snapshots.listen(snapshots.add);

      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }

      Future<void> tick(int seconds) async {
        final before = snapshots.length;
        now = _start.add(Duration(seconds: seconds));
        ticks.add(now);
        for (var i = 0; i < 100 && snapshots.length == before; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(
          snapshots.length,
          greaterThan(before),
          reason: 'the tick did not produce a snapshot',
        );
      }

      await service.start(notificationTitle: 'Ride');
      positions.emit(seconds: 1, meters: 0);
      await settle();
      positions.emit(seconds: 2, meters: 10);
      await settle();

      await tick(12);
      expect(snapshots.last.status, RecordingStatus.paused);
      expect(snapshots.last.autoPaused, isTrue);

      // The automatic pause keeps listening: both fixes belong in the
      // journal, and the second one carries the ride out of the pause.
      positions.emit(seconds: 13, meters: 10);
      await settle();
      positions.emit(seconds: 14, meters: 20);
      await settle();
      positions.emit(seconds: 15, meters: 30);
      await settle();
      expect(
        await store.readJournal((await service.pendingState())!.rideId),
        hasLength(5),
      );

      await tick(15);
      final live = snapshots.last;
      expect(live.status, RecordingStatus.active);
      expect(live.pointCount, 5);

      now = _start.add(const Duration(seconds: 15));
      final ride = await service.stop(rideName: 'Ride');
      expect(ride, isNotNull);
      expect(ride!.stats.pointCount, live.pointCount);
      expect(ride.stats.distanceM, live.distanceM);
      expect(ride.stats.movingTime, live.moving);
      expect(ride.stats.elapsedTime, const Duration(seconds: 14));
      expect(ride.stats.maxSpeedMps, live.maxSpeedMps);
      expect(ride.stats.ascentM, live.ascentM);
      expect(ride.stats.descentM, live.descentM);
      await service.dispose();
    } finally {
      await subscription?.cancel();
      await positions.close();
      await ticks.close();
      if (directory.existsSync()) await directory.delete(recursive: true);
    }
  });

  test('reported speed reaches auto-pause through the service', () async {
    final directory = await Directory.systemTemp.createTemp(
      'velorki_recording_speed',
    );
    final positions = FakePositionSource();
    final ticks = StreamController<DateTime>.broadcast();
    final snapshots = <RecordingSnapshot>[];
    StreamSubscription<RecordingSnapshot>? subscription;
    try {
      final store = RecordingStore(directory);
      var now = _start;
      final service = MainIsolateRecordingService(
        store: Future<RecordingStore>.value(store),
        rides: RideRepository(db.ridesDao),
        positions: positions,
        clock: () => now,
        ticks: () => ticks.stream,
      );
      subscription = service.snapshots.listen(snapshots.add);

      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }

      Future<void> emit(int seconds, double meters) async {
        now = _start.add(Duration(seconds: seconds));
        positions.emit(seconds: seconds, meters: meters, speed: 3);
        await settle();
      }

      Future<void> tick(int seconds) async {
        now = _start.add(Duration(seconds: seconds));
        ticks.add(now);
        await settle();
      }

      await service.start(notificationTitle: 'Ride');
      // The measured legs are only ten centimetres each, far below 1 km/h;
      // the platform-reported 3 m/s is what keeps the recorder awake.
      await emit(1, 0);
      await emit(2, 0.1);
      await emit(5, 0.2);
      await tick(14);
      expect(snapshots.last.status, RecordingStatus.active);

      await tick(25);
      expect(snapshots.last.status, RecordingStatus.paused);
      expect(snapshots.last.autoPaused, isTrue);

      // Auto-pause keeps listening, and the same reported speed brings the
      // recording back even though the displacement itself is tiny.
      await emit(26, 0.3);
      expect(snapshots.last.status, RecordingStatus.active);
      expect(snapshots.last.autoPaused, isFalse);

      await service.stop(rideName: 'Ride');
      await service.dispose();
    } finally {
      await subscription?.cancel();
      await positions.close();
      await ticks.close();
      if (directory.existsSync()) await directory.delete(recursive: true);
    }
  });

  test('a stop sent before the restart seam write finishes uses the post-stop state', () async {
    final directory = await Directory.systemTemp.createTemp(
      'velorki_recording_race',
    );
    final fixes = StreamController<TrackPoint>.broadcast();
    final store = _BlockingWriteStore(directory);
    try {
      await store.writeState(
        RecordingState(
          rideId: 'ride-1',
          startedAt: _start,
          status: RecordingStatus.active,
        ),
      );
      final journal = store.openJournal('ride-1');
      await journal.open();
      await journal.append(_fix(0, 0));
      await journal.append(_fix(1, 10));
      await journal.close();

      var now = _start.add(const Duration(seconds: 4));
      final host = _ForwardingHost(control);
      final handler = RecordingTaskHandler(
        host: host,
        openStore: () async => store,
        fixes: (_) => fixes.stream,
        clock: () => now,
      );
      control.onSendToTask = handler.onReceiveData;
      final destructions = <Future<void>>[];
      control.onStopService = () {
        final destroying = handler.onDestroy(now, false);
        destructions.add(destroying);
        return destroying;
      };
      final service = ForegroundTaskRecordingService(
        store: Future<RecordingStore>.value(store),
        rides: RideRepository(db.ridesDao),
        clock: () => now,
        control: control,
      );

      // The restart computes the seam from the journal but is held before
      // the startup state write reaches the file.
      final startupBlocker = Completer<void>();
      store.blockNextWrite = startupBlocker;
      final startupWrite = store.nextWrite();
      final starting = handler.onStart(now, TaskStarter.developer);
      await startupWrite;

      // Both fixes are already in the service isolate's engine while the
      // file still holds the pre-seam state.
      now = _start.add(const Duration(seconds: 5));
      fixes.add(_fix(5, 20));
      await Future<void>.delayed(Duration.zero);
      now = _start.add(const Duration(seconds: 6));
      fixes.add(_fix(6, 30));
      await Future<void>.delayed(Duration.zero);

      await service.reattach();
      final stopSent = control.nextMessage();
      final stopping = service.stop(rideName: 'Ride');
      await stopSent;
      expect(
        control.sent.whereType<Map>().last[recordingCommandKey],
        recordingCommandStop,
      );

      startupBlocker.complete();
      await starting;
      now = _start.add(const Duration(seconds: 7));
      final ride = await stopping.timeout(const Duration(seconds: 10));

      expect(ride, isNotNull);
      expect(ride!.stats.distanceM, closeTo(20, 0.1));
      final seams = ride.pauses.where((pause) => pause.seam).toList();
      expect(seams, hasLength(1));
      expect(seams.single.startedAt, _start.add(const Duration(seconds: 1)));
      expect(seams.single.endedAt, _start.add(const Duration(seconds: 4)));
      expect(control.stopServiceCalls, 1);
      expect(destructions, hasLength(1));
      await destructions.single;
      await service.dispose();
    } finally {
      await fixes.close();
      if (directory.existsSync()) await directory.delete(recursive: true);
    }
  });

  test('a lost stop command waits for the destruction write', () async {
    final directory = await Directory.systemTemp.createTemp(
      'velorki_recording_shutdown',
    );
    final fixes = StreamController<TrackPoint>.broadcast();
    final store = _BlockingWriteStore(directory);
    try {
      await store.writeState(
        RecordingState(
          rideId: 'ride-1',
          startedAt: _start,
          status: RecordingStatus.paused,
          pauses: <RidePause>[
            RidePause.manual(startedAt: _start.add(const Duration(seconds: 2))),
          ],
        ),
      );
      final journal = store.openJournal('ride-1');
      await journal.open();
      await journal.append(_fix(0, 0));
      await journal.append(_fix(1, 10));
      await journal.close();

      var now = _start.add(const Duration(seconds: 4));
      final host = _ForwardingHost(control);
      final handler = RecordingTaskHandler(
        host: host,
        openStore: () async => store,
        fixes: (_) => fixes.stream,
        clock: () => now,
      );
      // No onSendToTask wiring: the stop command is the one the plugin drops
      // while the replacement task isolate is not there to receive it.
      final service = ForegroundTaskRecordingService(
        store: Future<RecordingStore>.value(store),
        rides: RideRepository(db.ridesDao),
        clock: () => now,
        control: control,
      );

      final startupBlocker = Completer<void>();
      store.blockNextWrite = startupBlocker;
      final startupWrite = store.nextWrite();
      final starting = handler.onStart(now, TaskStarter.developer);
      await startupWrite;

      await service.reattach();
      now = _start.add(const Duration(seconds: 6));
      final destructions = <Future<void>>[];
      final stopServiceCalled = Completer<void>();
      control.onStopService = () {
        final destroying = handler.onDestroy(now, false);
        destructions.add(destroying);
        if (!stopServiceCalled.isCompleted) stopServiceCalled.complete();
        return destroying;
      };

      final halting = service.halt();
      await stopServiceCalled.future.timeout(const Duration(seconds: 10));
      expect(control.running, isFalse);
      expect(destructions, hasLength(1));

      // stopService has returned by now, as the native running flag has
      // flipped. Dart onDestroy is still behind the startup write, and only
      // its terminal message may release halt().
      startupBlocker.complete();
      await starting;
      final halted = await halting.timeout(const Duration(seconds: 10));

      expect(host.messageKinds, contains(recordingStoppedMessage));
      expect(halted, isNotNull);
      final state = halted!;
      expect(state.pauses, hasLength(2));
      expect(state.pauses.first.seam, isTrue);
      expect(
        state.pauses.first.startedAt,
        _start.add(const Duration(seconds: 1)),
      );
      expect(
        state.pauses.first.endedAt,
        _start.add(const Duration(seconds: 4)),
      );
      expect(state.pauses.last.automatic, isFalse);
      expect(state.pauses.last.endedAt, now);
      expect(control.stopServiceCalls, 1);
      await destructions.single;
      await service.dispose();
    } finally {
      await fixes.close();
      if (directory.existsSync()) await directory.delete(recursive: true);
    }
  });

  test(
    'a terminal signal for another recording does not confirm the stop',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'velorki_recording_wrong_ack',
      );
      try {
        final store = RecordingStore(directory);
        await store.writeState(
          RecordingState(
            rideId: 'ride-1',
            startedAt: _start,
            status: RecordingStatus.active,
          ),
        );
        control.onSendToTask = (data) {
          if (data is Map &&
              data[recordingCommandKey] == recordingCommandStop) {
            control.emitFromTask(<String, Object?>{
              recordingMessageKind: recordingStoppedMessage,
              recordingRideIdKey: 'ride-2',
            });
          }
        };
        final service = ForegroundTaskRecordingService(
          store: Future<RecordingStore>.value(store),
          rides: RideRepository(db.ridesDao),
          clock: () => _start,
          control: control,
          stopSignalTimeout: const Duration(milliseconds: 30),
        );

        await expectLater(
          service.halt(),
          throwsA(isA<RecordingShutdownException>()),
        );
        expect(control.stopServiceCalls, 1);
        await service.dispose();
      } finally {
        if (directory.existsSync()) await directory.delete(recursive: true);
      }
    },
  );

  test('an unacknowledged shutdown leaves the recording recoverable', () async {
    final directory = await Directory.systemTemp.createTemp(
      'velorki_recording_unacked',
    );
    final fixes = StreamController<TrackPoint>.broadcast();
    final store = _BlockingWriteStore(directory);
    try {
      await store.writeState(
        RecordingState(
          rideId: 'ride-1',
          startedAt: _start,
          status: RecordingStatus.active,
        ),
      );
      final journal = store.openJournal('ride-1');
      await journal.open();
      await journal.append(_fix(0, 0));
      await journal.append(_fix(1, 10));
      await journal.close();

      final now = _start.add(const Duration(seconds: 4));
      final host = _ForwardingHost(control);
      final handler = RecordingTaskHandler(
        host: host,
        openStore: () async => store,
        fixes: (_) => fixes.stream,
        clock: () => now,
      );
      // No onSendToTask wiring: the stop command is lost, so only destroying
      // the native service can still stop the recorder.
      final service = ForegroundTaskRecordingService(
        store: Future<RecordingStore>.value(store),
        rides: RideRepository(db.ridesDao),
        clock: () => now,
        control: control,
        stopSignalTimeout: const Duration(milliseconds: 50),
      );

      final startupBlocker = Completer<void>();
      store.blockNextWrite = startupBlocker;
      final startupWrite = store.nextWrite();
      final starting = handler.onStart(now, TaskStarter.developer);
      await startupWrite;

      final destructions = <Future<void>>[];
      final stopServiceCalled = Completer<void>();
      control.onStopService = () {
        final destroying = handler.onDestroy(now, false);
        destructions.add(destroying);
        if (!stopServiceCalled.isCompleted) stopServiceCalled.complete();
        return destroying;
      };

      final stopping = service.stop(rideName: 'Ride');
      await stopServiceCalled.future.timeout(const Duration(seconds: 10));
      await expectLater(stopping, throwsA(isA<RecordingShutdownException>()));

      // Without the terminal signal the ride may not be finalised: the files
      // the still-finishing shutdown needs stay exactly where they are.
      expect(await db.ridesDao.allRides(), isEmpty);
      expect(await store.readJournal('ride-1'), hasLength(2));
      expect((await store.readState())!.pauses, isEmpty);

      // When the write finally unblocks, the shutdown completes behind the
      // already-returned stop call. What it leaves is a recoverable interrupted
      // recording, not a state file whose journal was deleted underneath it.
      startupBlocker.complete();
      await starting;
      await destructions.single.timeout(const Duration(seconds: 10));
      expect(host.messageKinds, contains(recordingStoppedMessage));
      expect(await store.readJournal('ride-1'), hasLength(2));
      final leftBehind = await store.readState();
      expect(leftBehind!.pauses.single.seam, isTrue);
      final recovery = await RecoveryService(
        store: store,
        isServiceRunning: () async => false,
      ).checkOnLaunch();
      expect(recovery, isA<InterruptedRecording>());
      expect(
        (recovery as InterruptedRecording).stats.distanceM,
        closeTo(10, 0.1),
      );
      await service.dispose();
    } finally {
      await fixes.close();
      if (directory.existsSync()) await directory.delete(recursive: true);
    }
  });

  test('a stop retry waits for the terminal and then finishes once', () async {
    final wedged = await _wedgedShutdown(db, control);
    try {
      final first = wedged.service.stop(rideName: 'Ride');
      await expectLater(first, throwsA(isA<RecordingShutdownException>()));
      expect(wedged.destructions, hasLength(1));

      final retry = wedged.service.stop(rideName: 'Ride');
      await _settle();

      // The retry is still behind the terminal signal: nothing has been
      // written to the database, and the files the shutdown needs are intact.
      expect(await db.ridesDao.allRides(), isEmpty);
      expect(await wedged.store.readJournal('ride-1'), hasLength(2));
      expect((await wedged.store.readState())!.pauses, isEmpty);

      wedged.startupBlocker.complete();
      await wedged.starting;
      final ride = await retry.timeout(const Duration(seconds: 10));

      expect(ride, isNotNull);
      expect(ride!.stats.distanceM, closeTo(10, 0.1));
      expect(ride.pauses.single.seam, isTrue);
      expect(await wedged.store.readState(), isNull);
      expect(await wedged.store.journalFile('ride-1').exists(), isFalse);
      expect(
        control.sent.whereType<Map>().where(
          (message) => message[recordingCommandKey] == recordingCommandStop,
        ),
        hasLength(1),
        reason: 'the resolved shutdown is not stopped a second time',
      );
      await wedged.destructions.single.timeout(const Duration(seconds: 10));
    } finally {
      await _releaseWedgedShutdown(wedged);
      await wedged.close();
    }
  });

  test(
    'a new recording waits for the terminal before replacing the state',
    () async {
      final wedged = await _wedgedShutdown(db, control);
      try {
        final first = wedged.service.halt();
        await expectLater(first, throwsA(isA<RecordingShutdownException>()));

        final replacement = wedged.service.start(
          notificationTitle: 'Next ride',
        );
        await _settle();

        expect(control.startServiceCalls, 0);
        final before = await wedged.store.readState();
        expect(before!.rideId, 'ride-1');
        expect(before.serviceGeneration, 'generation-1');
        expect(await wedged.store.readJournal('ride-1'), hasLength(2));

        wedged.startupBlocker.complete();
        await wedged.starting;
        await replacement.timeout(const Duration(seconds: 10));

        expect(control.startServiceCalls, 1);
        expect(control.startedTitles, ['Next ride']);
        final started = await wedged.store.readState();
        expect(started, isNotNull);
        expect(started!.rideId, isNot('ride-1'));
        expect(started.serviceGeneration, isNotNull);
        expect(started.serviceGeneration, isNot('generation-1'));
        await wedged.destructions.single.timeout(const Duration(seconds: 10));
      } finally {
        await _releaseWedgedShutdown(wedged);
        await wedged.close();
      }
    },
  );

  test('an entry with no terminal coming fails closed', () async {
    final wedged = await _wedgedShutdown(db, control);
    try {
      final first = wedged.service.halt();
      await expectLater(first, throwsA(isA<RecordingShutdownException>()));

      await expectLater(
        wedged.service.start(notificationTitle: 'Next ride'),
        throwsA(isA<RecordingShutdownException>()),
      );

      expect(control.startServiceCalls, 0);
      expect(await wedged.store.readJournal('ride-1'), hasLength(2));
      expect(
        (await wedged.store.readState())!.serviceGeneration,
        'generation-1',
      );
    } finally {
      await _releaseWedgedShutdown(wedged);
      await wedged.close();
    }
  });

  test(
    'continuing the same ride waits for the terminal and mints a generation',
    () async {
      final wedged = await _wedgedShutdown(db, control);
      try {
        final first = wedged.service.halt();
        await expectLater(first, throwsA(isA<RecordingShutdownException>()));
        final points = <TrackPoint>[_fix(0, 0), _fix(1, 10)];
        final ride = Ride(
          id: 'ride-1',
          name: 'Ride',
          startedAt: _start,
          endedAt: _start.add(const Duration(seconds: 1)),
          stats: const RideStats(distanceM: 10, pointCount: 2),
          geometry: PackedTrack.encode(points),
        );

        final continuing = wedged.service.continueRide(
          ride,
          notificationTitle: 'Ride',
        );
        await _settle();

        expect(wedged.store.journalReplacements, 0);
        expect(control.startServiceCalls, 0);
        expect(
          (await wedged.store.readState())!.serviceGeneration,
          'generation-1',
        );

        wedged.startupBlocker.complete();
        await wedged.starting;
        await continuing.timeout(const Duration(seconds: 10));

        expect(wedged.store.journalReplacements, 1);
        expect(control.startServiceCalls, 1);
        final continued = await wedged.store.readState();
        expect(continued, isNotNull);
        expect(continued!.rideId, 'ride-1');
        expect(continued.serviceGeneration, isNotNull);
        expect(continued.serviceGeneration, isNot('generation-1'));
        await wedged.destructions.single.timeout(const Duration(seconds: 10));
      } finally {
        await _releaseWedgedShutdown(wedged);
        await wedged.close();
      }
    },
  );

  test('a terminal for another generation of the same ride does not confirm the stop', () async {
    final directory = await Directory.systemTemp.createTemp(
      'velorki_recording_stale_generation',
    );
    try {
      final store = RecordingStore(directory);
      await store.writeState(
        RecordingState(
          rideId: 'ride-1',
          startedAt: _start,
          status: RecordingStatus.active,
          serviceGeneration: 'generation-1',
        ),
      );
      control.onSendToTask = (data) {
        if (data is Map && data[recordingCommandKey] == recordingCommandStop) {
          control.emitFromTask(<String, Object?>{
            recordingMessageKind: recordingStoppedMessage,
            recordingRideIdKey: 'ride-1',
            recordingGenerationKey: 'generation-0',
          });
        }
      };
      final service = ForegroundTaskRecordingService(
        store: Future<RecordingStore>.value(store),
        rides: RideRepository(db.ridesDao),
        clock: () => _start,
        control: control,
        stopSignalTimeout: const Duration(milliseconds: 20),
      );

      await expectLater(
        service.halt(),
        throwsA(isA<RecordingShutdownException>()),
      );
      expect(control.stopServiceCalls, 1);

      control.emitFromTask(<String, Object?>{
        recordingMessageKind: recordingStoppedMessage,
        recordingRideIdKey: 'ride-1',
        recordingGenerationKey: 'generation-1',
      });
      final halted = await service.halt().timeout(const Duration(seconds: 10));

      expect(halted, isNotNull);
      expect(halted!.rideId, 'ride-1');
      expect(halted.serviceGeneration, 'generation-1');
      expect(control.stopServiceCalls, 1);
      await service.dispose();
    } finally {
      if (directory.existsSync()) await directory.delete(recursive: true);
    }
  });

  group('forwarding the sensors to the service isolate', () {
    test('the first snapshot goes out at once', () {
      final now = _start;
      final recorder = service(() => now)..publishSensors(_reading(142, 0));

      expect(sent, hasLength(1));
      expect(
        (sent.single as Map)[recordingMessageKind],
        recordingSensorsMessage,
      );
      expect(SensorSnapshot.fromMap(sent.single as Map).heartRateBpm, 142);
      unawaited(recorder.dispose());
    });

    test('an unchanged snapshot is not sent again', () {
      final now = _start;
      final recorder = service(() => now)
        ..publishSensors(_reading(142, 0))
        ..publishSensors(_reading(142, 0));

      expect(sent, hasLength(1));
      unawaited(recorder.dispose());
    });

    test('at most one message per second, and always the newest', () {
      fakeAsync((async) {
        var now = _start;
        final recorder = service(() => now)..publishSensors(_reading(140, 0));
        expect(sent, hasLength(1));

        // Three more inside the same second: all held, the last one wins.
        for (final beat in [141, 142, 143]) {
          now = now.add(const Duration(milliseconds: 200));
          recorder.publishSensors(_reading(beat, 1));
        }
        expect(sent, hasLength(1), reason: 'still inside the interval');

        now = _start.add(const Duration(seconds: 1));
        async.elapse(const Duration(seconds: 1));

        expect(sent, hasLength(2));
        expect(SensorSnapshot.fromMap(sent.last as Map).heartRateBpm, 143);
        unawaited(recorder.dispose());
      });
    });

    test('a snapshot after the interval goes straight out', () {
      fakeAsync((async) {
        var now = _start;
        final recorder = service(() => now)..publishSensors(_reading(140, 0));

        now = _start.add(const Duration(seconds: 5));
        recorder.publishSensors(_reading(150, 5));

        expect(sent, hasLength(2));
        expect(SensorSnapshot.fromMap(sent.last as Map).heartRateBpm, 150);
        async.flushTimers();
        unawaited(recorder.dispose());
      });
    });

    test('disposing drops the pending message rather than firing later', () {
      fakeAsync((async) {
        var now = _start;
        final recorder = service(() => now)..publishSensors(_reading(140, 0));
        now = now.add(const Duration(milliseconds: 100));
        recorder.publishSensors(_reading(150, 1));

        unawaited(recorder.dispose());
        async.elapse(const Duration(seconds: 5));

        expect(sent, hasLength(1));
      });
    });
  });
}
