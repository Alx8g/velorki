import 'package:flutter/foundation.dart';
import 'package:velorki_geo/velorki_geo.dart';

/// Below this speed the rider counts as standing still: 1 km/h, the threshold
/// the architecture notes fix for moving time and for auto-pause.
const double movingSpeedThresholdMps = 1000 / 3600;

/// A climb or descent only counts once it exceeds this many metres from the
/// last anchor. Without the hysteresis the noise of a barometer-less GPS adds
/// hundreds of phantom metres to an hour of riding.
const double elevationHysteresisM = 3;

/// Anything faster than this is a GPS jump, not a bicycle: the fix is dropped
/// instead of poisoning distance and maximum speed. 30 m/s is 108 km/h.
const double maxPlausibleSpeedMps = 30;

/// A gap between two fixes longer than this is treated as a break: the segment
/// contributes neither distance nor moving time.
///
/// This is what makes a paused recording add up correctly. The recorder stops
/// journalling while the ride is paused, so the pause shows up as a long gap —
/// and the very same rule runs live in [RideStatsAccumulator] and afterwards in
/// [computeRideStats], so the number on the screen is the number that is saved.
const Duration statsPauseGap = Duration(seconds: 30);

/// A stretch of wall-clock time in which nothing was recorded.
///
/// The recorder knows about breaks the timestamps alone cannot show: the gap
/// between the moment a ride was stopped and the moment it was continued is
/// one, and it may well be shorter than [statsPauseGap]. A segment that
/// crosses such a break contributes neither distance nor moving time, exactly
/// as a long gap does.
@immutable
class StatsBreak {
  /// Creates a break.
  const StatsBreak({required this.startedAt, required this.endedAt});

  /// When the recorder stopped listening.
  final DateTime startedAt;

  /// When it started again.
  final DateTime endedAt;

  /// Whether [from] to [to] runs through this break.
  bool spans(DateTime from, DateTime to) =>
      from.isBefore(endedAt) && startedAt.isBefore(to);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StatsBreak &&
          other.startedAt == startedAt &&
          other.endedAt == endedAt;

  @override
  int get hashCode => Object.hash(startedAt, endedAt);

  @override
  String toString() => 'StatsBreak($startedAt → $endedAt)';
}

/// Everything the `rides` table stores about how a ride went.
@immutable
class RideStats {
  /// Creates a set of statistics.
  const RideStats({
    this.distanceM = 0,
    this.movingTime = Duration.zero,
    this.elapsedTime = Duration.zero,
    this.ascentM = 0,
    this.descentM = 0,
    this.maxSpeedMps = 0,
    this.pointCount = 0,
    this.startedAt,
    this.endedAt,
    this.avgHeartRateBpm,
    this.maxHeartRateBpm,
    this.avgCadenceRpm,
    this.avgPowerW,
  });

  /// A ride that has not started yet.
  static const RideStats empty = RideStats();

  /// Distance travelled in metres.
  final double distanceM;

  /// Time spent above [movingSpeedThresholdMps].
  final Duration movingTime;

  /// Wall-clock time between the first and the last fix.
  final Duration elapsedTime;

  /// Metres climbed, with [elevationHysteresisM] of hysteresis.
  final double ascentM;

  /// Metres descended, with [elevationHysteresisM] of hysteresis.
  final double descentM;

  /// Fastest plausible speed seen, in metres per second.
  final double maxSpeedMps;

  /// How many fixes went into these numbers.
  final int pointCount;

  /// Timestamp of the first fix, if any fix carried one.
  final DateTime? startedAt;

  /// Timestamp of the last fix, if any fix carried one.
  final DateTime? endedAt;

  /// Mean heart rate in beats per minute over the fixes that carried one,
  /// `null` when none did.
  final int? avgHeartRateBpm;

  /// Highest heart rate seen, `null` when no fix carried one.
  final int? maxHeartRateBpm;

  /// Mean cadence in revolutions per minute over the fixes that carried one,
  /// `null` when none did. Freewheeling counts: a zero is a reading.
  final int? avgCadenceRpm;

  /// Mean power in watts over the fixes that carried one, `null` when none
  /// did.
  final int? avgPowerW;

  /// Whether a sensor contributed anything to these figures.
  bool get hasSensors =>
      avgHeartRateBpm != null || avgCadenceRpm != null || avgPowerW != null;

  /// Distance divided by moving time; zero while nothing has moved.
  double get avgSpeedMps {
    final seconds = movingTime.inMicroseconds / Duration.microsecondsPerSecond;
    return seconds <= 0 ? 0 : distanceM / seconds;
  }

  /// Whether the track carried timestamps at all.
  ///
  /// A file can be a bare list of coordinates; then there is no ride to
  /// measure, only a line on the map.
  bool get hasTime => startedAt != null && endedAt != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RideStats &&
          other.distanceM == distanceM &&
          other.movingTime == movingTime &&
          other.elapsedTime == elapsedTime &&
          other.ascentM == ascentM &&
          other.descentM == descentM &&
          other.maxSpeedMps == maxSpeedMps &&
          other.pointCount == pointCount &&
          other.startedAt == startedAt &&
          other.endedAt == endedAt &&
          other.avgHeartRateBpm == avgHeartRateBpm &&
          other.maxHeartRateBpm == maxHeartRateBpm &&
          other.avgCadenceRpm == avgCadenceRpm &&
          other.avgPowerW == avgPowerW;

  @override
  int get hashCode => Object.hash(
    distanceM,
    movingTime,
    elapsedTime,
    ascentM,
    descentM,
    maxSpeedMps,
    pointCount,
    startedAt,
    endedAt,
    avgHeartRateBpm,
    maxHeartRateBpm,
    avgCadenceRpm,
    avgPowerW,
  );

  @override
  String toString() =>
      'RideStats(${distanceM.toStringAsFixed(1)} m, moving $movingTime, '
      'elapsed $elapsedTime, +${ascentM.toStringAsFixed(1)} '
      '-${descentM.toStringAsFixed(1)} m, $pointCount points)';
}

/// Folds track points into [RideStats], one fix at a time.
///
/// The recorder feeds it live while riding and [computeRideStats] feeds it the
/// whole journal afterwards, which is why the two can never disagree.
class RideStatsAccumulator {
  /// Creates an accumulator; the thresholds are only parameters so the tests
  /// can be written with round numbers.
  RideStatsAccumulator({
    this.pauseGap = statsPauseGap,
    this.movingThresholdMps = movingSpeedThresholdMps,
    this.hysteresisM = elevationHysteresisM,
    this.maxSpeedLimitMps = maxPlausibleSpeedMps,
    this.breaks = const <StatsBreak>[],
  });

  /// A gap longer than this ends a segment; see [statsPauseGap].
  final Duration pauseGap;

  /// Stretches the recorder was not listening in; see [StatsBreak].
  final List<StatsBreak> breaks;

  /// Speed from which a segment counts as moving.
  final double movingThresholdMps;

  /// Elevation hysteresis in metres.
  final double hysteresisM;

  /// Fixes implying a higher speed than this are dropped.
  final double maxSpeedLimitMps;

  double _distanceM = 0;
  int _movingMicros = 0;
  double _ascentM = 0;
  double _descentM = 0;
  double _maxSpeedMps = 0;
  int _pointCount = 0;
  double _lastSegmentSpeedMps = 0;
  TrackPoint? _last;
  DateTime? _firstTime;
  DateTime? _lastTime;
  DateTime? _lastMovingAt;
  double? _elevationAnchor;
  bool _breakBeforeNext = false;
  int _heartRateSum = 0;
  int _heartRateCount = 0;
  int _maxHeartRate = 0;
  int _cadenceSum = 0;
  int _cadenceCount = 0;
  int _powerSum = 0;
  int _powerCount = 0;

  /// The statistics as they stand.
  RideStats get stats {
    final first = _firstTime;
    final last = _lastTime;
    return RideStats(
      distanceM: _distanceM,
      movingTime: Duration(microseconds: _movingMicros),
      elapsedTime: first == null || last == null
          ? Duration.zero
          : last.difference(first),
      ascentM: _ascentM,
      descentM: _descentM,
      maxSpeedMps: _maxSpeedMps,
      pointCount: _pointCount,
      startedAt: first,
      endedAt: last,
      avgHeartRateBpm: _mean(_heartRateSum, _heartRateCount),
      maxHeartRateBpm: _heartRateCount == 0 ? null : _maxHeartRate,
      avgCadenceRpm: _mean(_cadenceSum, _cadenceCount),
      avgPowerW: _mean(_powerSum, _powerCount),
    );
  }

  static int? _mean(int sum, int count) =>
      count == 0 ? null : (sum / count).round();

  /// Speed of the segment that ended at the last accepted fix, in m/s. Zero
  /// after a break, so a resumed recording does not look like it is moving.
  double get lastSegmentSpeedMps => _lastSegmentSpeedMps;

  /// Timestamp of the last fix that arrived above [movingThresholdMps].
  DateTime? get lastMovingAt => _lastMovingAt;

  /// The last accepted fix.
  TrackPoint? get lastPoint => _last;

  /// How many fixes were accepted.
  int get pointCount => _pointCount;

  /// Ends the ridden segment before the next accepted fix.
  ///
  /// The recorder calls this when a manual pause begins: however short the
  /// pause turns out to be, the straight line across it is not distance ridden.
  void endSegment() {
    if (_last != null) _breakBeforeNext = true;
    _lastSegmentSpeedMps = 0;
  }

  /// Folds [point] in.
  ///
  /// Returns `false` when the fix was rejected — a duplicate or out-of-order
  /// timestamp, or a jump faster than [maxSpeedLimitMps]. A rejected fix
  /// changes nothing and must not be written to the journal either.
  bool add(TrackPoint point) {
    final previous = _last;
    if (previous == null) {
      _last = point;
      _pointCount = 1;
      final time = point.time;
      if (time != null) {
        _firstTime = time;
        _lastTime = time;
      }
      _elevationAnchor = _finite(point.ele);
      _accumulateSensors(point);
      return true;
    }

    final from = previous.time;
    final to = point.time;
    final meters = haversineMeters(previous.pos, point.pos);
    Duration? delta;
    if (from != null && to != null) {
      delta = to.difference(from);
      if (delta <= Duration.zero) return false;
      final seconds = delta.inMicroseconds / Duration.microsecondsPerSecond;
      if (meters / seconds > maxSpeedLimitMps) return false;
    }

    if (_breakBeforeNext ||
        delta == null ||
        delta > pauseGap ||
        _spansBreak(from, to)) {
      // A break: the straight line across it is not a ridden distance, and the
      // height difference across it is not a climb.
      _lastSegmentSpeedMps = 0;
      _elevationAnchor = _finite(point.ele) ?? _elevationAnchor;
    } else {
      final seconds = delta.inMicroseconds / Duration.microsecondsPerSecond;
      final measured = meters / seconds;
      _distanceM += meters;
      if (measured >= movingThresholdMps) {
        _movingMicros += delta.inMicroseconds;
        _lastMovingAt = to;
      }
      final reported = _finite(point.speedMps);
      final speed =
          reported != null && reported >= 0 && reported <= maxSpeedLimitMps
          ? reported
          : measured;
      _lastSegmentSpeedMps = speed;
      if (speed > _maxSpeedMps) _maxSpeedMps = speed;
      _accumulateElevation(point.ele);
    }

    _breakBeforeNext = false;
    _last = point;
    _pointCount++;
    if (to != null) {
      _firstTime ??= to;
      _lastTime = to;
    }
    _accumulateSensors(point);
    return true;
  }

  /// Folds the sensor readings of an accepted fix in.
  ///
  /// A kind is averaged over the fixes that carried it, not over the whole
  /// ride: a heart rate strap that was paired halfway through still reports the
  /// mean of the half it measured, rather than one dragged towards zero by the
  /// fixes it never saw.
  void _accumulateSensors(TrackPoint point) {
    final heartRate = point.heartRateBpm;
    if (heartRate != null) {
      _heartRateSum += heartRate;
      _heartRateCount++;
      if (heartRate > _maxHeartRate) _maxHeartRate = heartRate;
    }
    final cadence = point.cadenceRpm;
    if (cadence != null) {
      _cadenceSum += cadence;
      _cadenceCount++;
    }
    final power = point.powerW;
    if (power != null) {
      _powerSum += power;
      _powerCount++;
    }
  }

  bool _spansBreak(DateTime? from, DateTime? to) {
    if (breaks.isEmpty || from == null || to == null) return false;
    for (final gap in breaks) {
      if (gap.spans(from, to)) return true;
    }
    return false;
  }

  void _accumulateElevation(double? elevation) {
    final value = _finite(elevation);
    if (value == null) return;
    final anchor = _elevationAnchor;
    if (anchor == null) {
      _elevationAnchor = value;
      return;
    }
    final delta = value - anchor;
    if (delta >= hysteresisM) {
      _ascentM += delta;
      _elevationAnchor = value;
    } else if (delta <= -hysteresisM) {
      _descentM += -delta;
      _elevationAnchor = value;
    }
  }

  static double? _finite(double? value) =>
      value == null || !value.isFinite ? null : value;
}

/// The statistics of a finished ride, from its track points.
///
/// [breaks] are the stretches the recorder was switched off in, which the
/// timestamps may be too close together to show; see [StatsBreak].
RideStats computeRideStats(
  List<TrackPoint> points, {
  Duration pauseGap = statsPauseGap,
  List<StatsBreak> breaks = const <StatsBreak>[],
}) {
  final accumulator = RideStatsAccumulator(pauseGap: pauseGap, breaks: breaks);
  for (final point in points) {
    accumulator.add(point);
  }
  return accumulator.stats;
}

/// What is left of a track that carries no timestamps: a line and its climb.
///
/// A planned or imported *route* has no ride in it — no times, so no moving
/// time, no speed and no pauses to segment it by. Measuring it with
/// [RideStatsAccumulator] would report zero distance, because the accumulator
/// treats a segment it cannot time as a break; this is the honest answer for
/// that case instead.
@immutable
class RouteGeometryStats {
  /// Creates a set of geometry statistics.
  const RouteGeometryStats({
    this.distanceM = 0,
    this.ascentM = 0,
    this.descentM = 0,
  });

  /// Great-circle length of the line in metres.
  final double distanceM;

  /// Metres climbed, with [elevationHysteresisM] of hysteresis.
  final double ascentM;

  /// Metres descended, with [elevationHysteresisM] of hysteresis.
  final double descentM;

  @override
  String toString() =>
      'RouteGeometryStats(${distanceM.toStringAsFixed(1)} m, '
      '+${ascentM.toStringAsFixed(1)} -${descentM.toStringAsFixed(1)} m)';
}

/// Length and elevation gain of [points], ignoring their timestamps.
///
/// The elevation uses the same anchor-and-hysteresis rule as
/// [RideStatsAccumulator], so a route and a ride over the same line report the
/// same climb. Points without an elevation are skipped rather than read as
/// zero.
RouteGeometryStats computeRouteGeometryStats(
  List<TrackPoint> points, {
  double hysteresisM = elevationHysteresisM,
}) {
  if (points.isEmpty) return const RouteGeometryStats();

  double? anchor;
  var ascent = 0.0;
  var descent = 0.0;
  for (final point in points) {
    final ele = point.ele;
    if (ele == null || !ele.isFinite) continue;
    if (anchor == null) {
      anchor = ele;
      continue;
    }
    final delta = ele - anchor;
    if (delta >= hysteresisM) {
      ascent += delta;
      anchor = ele;
    } else if (delta <= -hysteresisM) {
      descent += -delta;
      anchor = ele;
    }
  }

  return RouteGeometryStats(
    distanceM: polylineLengthMeters(
      points.map((p) => p.pos).toList(growable: false),
    ),
    ascentM: ascent,
    descentM: descent,
  );
}

/// The statistics of a track that came out of a file.
///
/// A file with timestamps is measured exactly like a recorded ride, pause gaps
/// and GPS jumps included, so an imported ride and a recorded one are
/// comparable. A file without timestamps carries no ride at all: its distance
/// and its climb then come from the geometry
/// ([computeRouteGeometryStats]) and every duration stays zero.
RideStats computeImportedStats(List<TrackPoint> points) {
  final ridden = computeRideStats(points);
  if (ridden.hasTime) return ridden;
  final geometry = computeRouteGeometryStats(points);
  return RideStats(
    distanceM: geometry.distanceM,
    ascentM: geometry.ascentM,
    descentM: geometry.descentM,
    pointCount: points.length,
    // The sensors do not need timestamps to mean something, so a file that
    // carries readings but no times keeps them.
    avgHeartRateBpm: ridden.avgHeartRateBpm,
    maxHeartRateBpm: ridden.maxHeartRateBpm,
    avgCadenceRpm: ridden.avgCadenceRpm,
    avgPowerW: ridden.avgPowerW,
  );
}
