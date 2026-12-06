import 'dart:async';

import 'package:logging/logging.dart';

import 'package:velorki_geo/velorki_geo.dart';

import '../../../core/geo/ride_stats.dart';
import '../../sensors/domain/sensor_snapshot.dart';
import '../domain/recording_snapshot.dart';
import '../domain/recording_state.dart';
import '../domain/ride.dart';
import 'recording_journal.dart';

final Logger _log = Logger('velorki.recording');

/// The recorder itself: fixes in, journal and statistics out.
///
/// Pure Dart with no plugin of its own, because it has to run in two very
/// different places: inside the Android foreground-service isolate, and in the
/// main isolate on iOS. Everything platform-shaped — where the fixes come
/// from, what drives the one-second tick — is injected, which is also what
/// makes it testable with a list of synthetic positions.
class RecordingEngine {
  /// Creates an engine for the recording described by [initialState].
  RecordingEngine({
    required this.store,
    required this.journal,
    required RecordingState initialState,
    required this.fixes,
    required this.ticks,
    DateTime Function()? clock,
    this.autoPauseAfter = const Duration(seconds: 10),
    this.autoPause = true,
    this.sensors,
    RideStatsAccumulator? accumulator,
  }) : _state = initialState,
       _clock = clock ?? DateTime.now,
       _autoPaused =
           initialState.status == RecordingStatus.paused &&
           initialState.pauses.isNotEmpty &&
           initialState.pauses.last.endedAt == null &&
           initialState.pauses.last.automatic == true,
       // A continued ride carries the seam it was picked up across, so the
       // first fix after the hand-over adds no distance and no moving time.
       _accumulator =
           accumulator ??
           RideStatsAccumulator(breaks: initialState.statsBreaks);

  /// Where the state file lives; it is rewritten on every state change.
  final RecordingStore store;

  /// The journal the accepted fixes are appended to.
  final RecordingJournal journal;

  /// How long the rider has to stand still before the recording pauses itself.
  final Duration autoPauseAfter;

  /// Whether auto-pause is armed at all.
  final bool autoPause;

  /// The fixes to record.
  final Stream<TrackPoint> fixes;

  /// One event per second; on Android it is the foreground service's repeat
  /// event, so the clock keeps ticking with the screen off.
  final Stream<DateTime> ticks;

  /// What the paired sensors are saying, asked once per fix and once per
  /// snapshot; `null` when the recorder runs without any.
  ///
  /// A callback rather than a stream because the hub lives in the main isolate
  /// and the recorder may not: on Android the latest snapshot is pushed across
  /// the port and handed back from here, which is the same shape as reading
  /// the provider directly on iOS.
  final SensorSnapshot Function()? sensors;

  final DateTime Function() _clock;
  final RideStatsAccumulator _accumulator;
  final StreamController<RecordingSnapshot> _snapshots =
      StreamController<RecordingSnapshot>.broadcast();

  RecordingState _state;
  StreamSubscription<TrackPoint>? _fixSubscription;
  StreamSubscription<DateTime>? _tickSubscription;
  final List<LatLng> _pending = <LatLng>[];
  DateTime? _lastMovementAt;
  double _speedMps = 0;
  TrackPoint? _lastPoint;
  bool _autoPaused;
  bool _stopped = false;

  /// One snapshot per tick, plus one on every state change.
  Stream<RecordingSnapshot> get snapshots => _snapshots.stream;

  /// The recording this engine is driving.
  RecordingState get state => _state;

  /// Whether the recorder is active or paused.
  RecordingStatus get status => _state.status;

  /// Whether the pause was triggered by standing still rather than by the
  /// rider.
  bool get isAutoPaused => _autoPaused;

  /// The statistics as they stand.
  RideStats get stats => _accumulator.stats;

  /// The latest snapshot, without waiting for the next tick.
  RecordingSnapshot get snapshot => _snapshot(const <LatLng>[]);

  /// Folds fixes that are already in the journal back in, so a resumed ride
  /// continues its statistics instead of starting from zero.
  ///
  /// Must be called before [start] and never journals anything.
  void seed(List<TrackPoint> points) {
    for (final point in points) {
      if (_accumulator.add(point)) _lastPoint = point;
    }
    _lastMovementAt = _accumulator.lastMovingAt ?? _clock();
  }

  /// Subscribes to the fixes and to the tick.
  Future<void> start() async {
    if (_stopped) throw StateError('the recording engine was already stopped');
    _lastMovementAt ??= _clock();
    // A service restarted inside a manual pause cannot know that pause's end
    // yet, so the open interval is not among the state's statistics breaks.
    // Mark it here, after seeding, or the first fix after the eventual resume
    // would ride a straight line across it.
    final pause = _state.pauses.isEmpty ? null : _state.pauses.last;
    if (_state.status == RecordingStatus.paused &&
        pause != null &&
        pause.endedAt == null &&
        pause.automatic == false) {
      _accumulator.endSegment();
    }
    // A failing fix stream must not take the recorder down, but it must not
    // vanish either: a ride that records nothing is worse than a crash.
    _fixSubscription = fixes.listen(
      _onFix,
      onError: (Object error, StackTrace stackTrace) =>
          _log.severe('the fix stream failed', error, stackTrace),
    );
    _tickSubscription = ticks.listen(_onTick);
    await _writeState();
    _emit();
  }

  /// Stops journalling until [resume]; fixes that arrive meanwhile are
  /// dropped, which is what makes the break show up as a gap in the journal.
  Future<void> pause() async {
    if (_stopped || _state.status == RecordingStatus.paused) return;
    _autoPaused = false;
    await _setPaused();
  }

  /// Continues journalling after [pause] or after an auto-pause.
  Future<void> resume() async {
    if (_stopped || _state.status == RecordingStatus.active) return;
    _autoPaused = false;
    _lastMovementAt = _clock();
    _state = _state.copyWith(
      status: RecordingStatus.active,
      pauses: _closeLastPause(),
    );
    await _writeState();
    _emit();
  }

  /// Finishes the recording: unsubscribes, flushes and closes the journal.
  ///
  /// The state file is deliberately left behind — only writing the `rides` row
  /// may remove it, so a crash between here and the database still recovers.
  Future<RideStats> stop() async {
    if (_stopped) return _accumulator.stats;
    _stopped = true;
    await _fixSubscription?.cancel();
    await _tickSubscription?.cancel();
    _fixSubscription = null;
    _tickSubscription = null;
    await journal.close();
    _state = _state.copyWith(pauses: _closeLastPause());
    await _writeState();
    _emit(status: RecordingStatus.idle);
    await _snapshots.close();
    return _accumulator.stats;
  }

  void _onFix(TrackPoint rawFix) {
    if (_stopped) return;
    // A manual pause drops fixes outright; an auto-pause keeps listening,
    // because moving again is the only way out of it.
    if (_state.status == RecordingStatus.paused && !_autoPaused) return;
    final fix = _stamped(rawFix);
    if (!_accumulator.add(fix)) return;
    unawaited(journal.append(fix));
    _lastPoint = fix;
    _pending.add(fix.pos);
    _speedMps = _accumulator.lastSegmentSpeedMps;
    if (_speedMps >= movingSpeedThresholdMps) {
      _lastMovementAt = _clock();
      if (_autoPaused) unawaited(resume());
    }
  }

  /// [fix] with whatever the sensors were saying when it was taken.
  ///
  /// The readings are judged against the fix's own timestamp, so a value that
  /// had already gone stale by then is left off rather than freezing onto the
  /// track.
  TrackPoint _stamped(TrackPoint fix) {
    final reported = sensors?.call();
    if (reported == null || reported.isEmpty) return fix;
    final fresh = reported.readingsAt(fix.time ?? _clock());
    if (fresh.isEmpty) return fix;
    return fix.copyWith(
      heartRateBpm: fresh.heartRateBpm,
      cadenceRpm: fresh.cadenceRpm,
      powerW: fresh.powerW,
    );
  }

  void _onTick(DateTime now) {
    if (_stopped) return;
    if (_state.status == RecordingStatus.active && autoPause) {
      final since = _lastMovementAt ?? now;
      if (now.difference(since) >= autoPauseAfter) {
        _speedMps = 0;
        _autoPaused = true;
        unawaited(_setPaused());
        return;
      }
    }
    // With a five-metre distance filter a standing rider produces no fixes at
    // all, so the displayed speed has to decay on its own.
    if (_state.status == RecordingStatus.paused) _speedMps = 0;
    _emit();
  }

  Future<void> _setPaused() async {
    final automatic = _autoPaused;
    if (!automatic) _accumulator.endSegment();
    final startedAt = _clock().toUtc();
    _state = _state.copyWith(
      status: RecordingStatus.paused,
      pauses: <RidePause>[
        ..._closeLastPause(),
        if (automatic)
          RidePause.automatic(startedAt: startedAt)
        else
          RidePause.manual(startedAt: startedAt),
      ],
    );
    await journal.flush();
    await _writeState();
    _emit();
  }

  List<RidePause> _closeLastPause() {
    final pauses = _state.pauses;
    if (pauses.isEmpty || pauses.last.endedAt != null) return pauses;
    return <RidePause>[
      ...pauses.take(pauses.length - 1),
      pauses.last.ending(_clock().toUtc()),
    ];
  }

  /// State writes are serialised: a tick (auto-pause) and a fix (resume) can
  /// both request one in the same event loop turn, and two concurrent
  /// temp-file renames would race. Each write captures the state as it was
  /// when requested, so the last write always reflects the latest state.
  Future<void> _pendingWrite = Future<void>.value();

  Future<void> _writeState() {
    final state = _state;
    _pendingWrite = _pendingWrite
        .catchError((Object _) {})
        .then((_) => store.writeState(state));
    return _pendingWrite;
  }

  void _emit({RecordingStatus? status}) {
    final points = _pending.isEmpty
        ? const <LatLng>[]
        : List<LatLng>.unmodifiable(_pending);
    _pending.clear();
    final snapshot = _snapshot(points, status: status);
    if (!_snapshots.isClosed) _snapshots.add(snapshot);
  }

  RecordingSnapshot _snapshot(
    List<LatLng> newPoints, {
    RecordingStatus? status,
  }) {
    final now = _clock();
    // What the screen shows comes from the hub rather than from the last fix:
    // with a five metre distance filter a standing rider produces no fixes at
    // all, and their heart is still beating.
    final live = sensors?.call().readingsAt(now) ?? SensorSnapshot.empty;
    return RecordingSnapshot.fromStats(
      rideId: _state.rideId,
      status: status ?? _state.status,
      startedAt: _state.startedAt,
      stats: _accumulator.stats,
      elapsed: now.toUtc().difference(_state.startedAt.toUtc()),
      autoPaused: _autoPaused,
      speedMps: _speedMps,
      lastPoint: _lastPoint,
      newPoints: newPoints,
      heartRateBpm: live.heartRateBpm,
      cadenceRpm: live.cadenceRpm,
      powerW: live.powerW,
    );
  }
}
