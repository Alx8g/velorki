import 'dart:math' as math;

import 'package:velorki_geo/velorki_geo.dart';

/// A waypoint nearer than this to the end of the route is the end of the
/// route, and is not asked for twice.
const double _sameSpotM = 10;

/// How far the best match inside the local window may be from the line
/// before the whole line is searched instead.
///
/// This is not the off-route threshold: it only decides whether the windowed
/// answer can be trusted to be the nearest answer at all. Fifteen metres is
/// tight enough that a rider who has jumped onto a parallel leg twenty metres
/// away is searched for everywhere, while ordinary on-road noise usually is
/// not enough to pay for the longer scan.
const double _projectionFallbackMeters = 15;

/// How far behind and ahead of the last match a windowed projection looks,
/// measured along the route rather than counted in segments.
///
/// A rider does sometimes reverse at a junction, so the window reaches a
/// little way back, but the usual case is forward along the route. Five
/// hundred metres ahead absorbs a fast descent or a spell of missing fixes;
/// one hundred behind is enough for a turn-round without making every other
/// pass of a loop look as likely as the one being ridden.
const double _projectionBackwardM = 100;
const double _projectionForwardM = 500;

/// The smallest and largest number of segments those distances are allowed
/// to mean. The floor keeps a very sparse line from degenerating to only the
/// current segment; the ceiling keeps a dense city line from turning the
/// local search back into a scan of the whole route.
const int _projectionMinBackwardSegments = 2;
const int _projectionMaxBackwardSegments = 20;
const int _projectionMinForwardSegments = 5;
const int _projectionMaxForwardSegments = 60;

/// How much a metre backwards along the route weighs against a metre
/// forwards when two overlapping legs fit a fix equally well.
///
/// The bias is what lets an exact out-and-back leave its turnaround: at the
/// same physical point the return leg is a little forward progress and the
/// outward leg the same amount backwards. A backwards jump is still allowed
/// when it is much smaller than the forward alternative, so a rider genuinely
/// turning round early is not forced ahead.
const double _projectionBackwardJumpWeight = 3;

/// How many metres of along-route disagreement a course exactly opposite the
/// segment adds in an equal-distance tie.
const double _projectionHeadingWeightM = 30;

/// How near two segment distances have to be to count as the same place on
/// the route when continuity breaks the tie.
///
/// One centimetre is far below anything GPS or route geometry means, but wide
/// enough to absorb the rounding of two different segment calculations that
/// meet at the same crossing. The same centimetre is the numerical margin for
/// the continuity score, so two calculations of the same endpoint do not
/// overtake one another by rounding alone.
const double _projectionTieMarginM = 0.01;

/// Where a point sits in relation to a route line.
class LineProjection {
  /// Creates a projection.
  const LineProjection({
    required this.distanceM,
    required this.alongM,
    this.segment = -1,
    this.snapped,
  });

  /// How far the point is from the line, in metres.
  final double distanceM;

  /// How far along the line the nearest point of the line is, in metres.
  final double alongM;

  /// The index of the segment the nearest point lies on.
  ///
  /// Segment `i` runs from `line[i]` to `line[i + 1]`; a line of a single
  /// point reports segment `0`, an empty line `-1`.
  final int segment;

  /// The nearest point on the line itself, `null` for an empty line.
  final LatLng? snapped;

  @override
  String toString() =>
      'LineProjection(${distanceM.toStringAsFixed(0)} m from the line, '
      '${alongM.toStringAsFixed(0)} m along)';
}

/// Distance from the start of [line] to each of its points.
List<double> cumulativeDistances(List<LatLng> line) {
  final out = List<double>.filled(line.length, 0);
  for (var i = 1; i < line.length; i++) {
    out[i] = out[i - 1] + haversineMeters(line[i - 1], line[i]);
  }
  return out;
}

/// Projects [point] onto [line], searching the whole line.
///
/// The same flat-earth segment maths the turn navigator snaps a fix with, but
/// without its window around the last match: this answers the odd question
/// about a route the rider is not currently being matched against, where there
/// is no last match to start from.
LineProjection projectOnLine(
  List<LatLng> line,
  LatLng point, {
  List<double>? cumulative,
}) {
  if (line.isEmpty) {
    return const LineProjection(distanceM: double.infinity, alongM: 0);
  }
  if (line.length == 1) {
    return LineProjection(
      distanceM: haversineMeters(point, line.first),
      alongM: 0,
      segment: 0,
      snapped: line.first,
    );
  }
  final cum = cumulative ?? cumulativeDistances(line);
  return _searchSegments(line, point, cum, 0, line.length - 2);
}

/// Projects [point] onto [line], looking around the previous match first.
///
/// This is the projection for a series of fixes along one route: the caller
/// passes the [LineProjection.segment] and [LineProjection.alongM] of the
/// previous fix, and the next one is looked for in a window measured back and
/// forward in metres from there. Measuring the window in metres rather than
/// segments keeps it useful on both dense city geometry and sparse rural
/// geometry; the segment counts only bound its cost.
///
/// The answer is both faster and more correct where a route crosses or
/// overlaps itself: matches that are the same distance within
/// [_projectionTieMarginM] are broken towards a small forward progression
/// from [lastAlongM], with backwards movement weighted heavier rather than
/// forbidden, and with [headingDeg] used as further evidence when a fix
/// carries one. That keeps the rider on the pass they are riding, and lets an
/// exact out-and-back continue onto its return leg instead of walking back
/// down the outward one.
///
/// The whole line is searched when the best match in the window is at least
/// [_projectionFallbackMeters] from the line, or when it sits on either
/// artificial end of the window and a nearer answer may have been cut off.
/// Without a usable [lastSegment] the whole line is searched at once.
/// [cumulative], when passed, must be [cumulativeDistances] of [line].
LineProjection projectOnLineWindowed(
  List<LatLng> line,
  LatLng point, {
  List<double>? cumulative,
  int? lastSegment,
  double? lastAlongM,
  double? headingDeg,
}) {
  if (line.length < 2) return projectOnLine(line, point);
  final cum = cumulative ?? cumulativeDistances(line);
  final segments = line.length - 1;
  final last = lastSegment;
  if (last == null || last < 0 || last >= segments) {
    return _searchSegments(
      line,
      point,
      cum,
      0,
      segments - 1,
      headingDeg: headingDeg,
    );
  }

  var referenceAlongM = cum[last];
  final previousAlongM = lastAlongM;
  if (previousAlongM != null && previousAlongM.isFinite) {
    referenceAlongM = math.min(math.max(previousAlongM, cum.first), cum.last);
  }
  final window = _projectionWindow(cum, last, referenceAlongM);
  var best = _searchSegments(
    line,
    point,
    cum,
    window.from,
    window.to,
    referenceAlongM: referenceAlongM,
    headingDeg: headingDeg,
  );

  final cutOffBehind = best.segment == window.from && window.from > 0;
  final cutOffAhead = best.segment == window.to && window.to < segments - 1;
  if (best.distanceM >= _projectionFallbackMeters ||
      cutOffBehind ||
      cutOffAhead) {
    // The whole-line scan uses the same continuity tie-break and is a
    // superset of the window, so its answer cannot be a worse one. Taking it
    // even when its distance equals the window's is what lets an overlapping
    // leg outside the window win the tie.
    best = _searchSegments(
      line,
      point,
      cum,
      0,
      segments - 1,
      referenceAlongM: referenceAlongM,
      headingDeg: headingDeg,
    );
  }
  return best;
}

/// The segment window around [last], measured backwards and forwards from
/// [referenceAlongM] in metres and then bounded to the configured counts.
///
/// The counts count segments before or after [last] exactly as the old fixed
/// window did: the current segment itself is always included as well.
({int from, int to}) _projectionWindow(
  List<double> cumulative,
  int last,
  double referenceAlongM,
) {
  final segments = cumulative.length - 1;
  final lower = math.max(
    cumulative.first,
    referenceAlongM - _projectionBackwardM,
  );
  final upper = math.min(
    cumulative.last,
    referenceAlongM + _projectionForwardM,
  );

  final naturalFrom = _firstSegmentEndingAt(cumulative, lower);
  final farthestFrom = math.max(0, last - _projectionMaxBackwardSegments);
  final nearestFrom = math.max(0, last - _projectionMinBackwardSegments);
  final from = math.min(math.max(naturalFrom, farthestFrom), nearestFrom);

  final naturalTo = _lastSegmentStartingAtOrBefore(cumulative, upper);
  final nearestTo = math.min(
    segments - 1,
    last + _projectionMinForwardSegments,
  );
  final farthestTo = math.min(
    segments - 1,
    last + _projectionMaxForwardSegments,
  );
  final to = math.min(math.max(naturalTo, nearestTo), farthestTo);
  return (from: from, to: to);
}

/// The first segment whose end is at or after [alongM].
int _firstSegmentEndingAt(List<double> cumulative, double alongM) {
  var lo = 0;
  var hi = cumulative.length - 2;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (cumulative[mid + 1] >= alongM) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo;
}

/// The last segment whose start is at or before [alongM].
int _lastSegmentStartingAtOrBefore(List<double> cumulative, double alongM) {
  var lo = 0;
  var hi = cumulative.length - 2;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (cumulative[mid] <= alongM) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

/// Searches segments [from] through [to] of [line] for the nearest point to
/// [point].
///
/// With [referenceAlongM] or [headingDeg], distances within
/// [_projectionTieMarginM] count as the same place. Forward progress from the
/// reference is preferred to backwards movement of the same size, a much
/// smaller backwards jump can still win, and a segment pointing nearer the
/// fix's course is preferred. With neither, distance alone decides, which is
/// the full projection's exact behaviour.
LineProjection _searchSegments(
  List<LatLng> line,
  LatLng point,
  List<double> cumulative,
  int from,
  int to, {
  double? referenceAlongM,
  double? headingDeg,
}) {
  final heading = headingDeg != null && headingDeg.isFinite ? headingDeg : null;
  final useTieBreak = referenceAlongM != null || heading != null;
  var bestSegment = from;
  var bestDistance = double.infinity;
  var bestAlong = cumulative[from];
  var bestTieBreak = double.infinity;
  LatLng? bestSnapped;
  for (var i = from; i <= to; i++) {
    final a = line[i];
    final b = line[i + 1];
    final kx = math.cos(a.lat * math.pi / 180);
    final abx = (b.lon - a.lon) * kx;
    final aby = b.lat - a.lat;
    final apx = (point.lon - a.lon) * kx;
    final apy = point.lat - a.lat;
    final lengthSquared = abx * abx + aby * aby;
    final t = lengthSquared == 0
        ? 0.0
        : ((apx * abx + apy * aby) / lengthSquared).clamp(0.0, 1.0);
    final snapped = LatLng(
      a.lat + (b.lat - a.lat) * t,
      a.lon + (b.lon - a.lon) * t,
    );
    final distance = haversineMeters(point, snapped);
    final along = cumulative[i] + (cumulative[i + 1] - cumulative[i]) * t;
    var progression = 0.0;
    if (referenceAlongM != null) {
      final delta = along - referenceAlongM;
      progression = delta >= 0 ? delta : -delta * _projectionBackwardJumpWeight;
    }
    var tieBreak = double.infinity;
    var better = distance < bestDistance;
    if (useTieBreak) {
      final tied = (distance - bestDistance).abs() <= _projectionTieMarginM;
      if (tied) {
        // Bearing maths is wasted on a candidate too far away to win or tie,
        // so only the near enough ones pay for it.
        tieBreak = progression + _headingPenaltyM(heading, a, b);
        better = tieBreak + _projectionTieMarginM < bestTieBreak;
      } else {
        better = distance < bestDistance;
        if (better) tieBreak = progression + _headingPenaltyM(heading, a, b);
      }
    }
    if (better) {
      bestDistance = distance;
      bestSegment = i;
      bestAlong = along;
      bestTieBreak = tieBreak;
      bestSnapped = snapped;
    }
  }
  return LineProjection(
    distanceM: bestDistance,
    alongM: bestAlong,
    segment: bestSegment,
    snapped: bestSnapped,
  );
}

/// How much [headingDeg] disagrees with the course of the segment from [a]
/// to [b], expressed as metres of along-route tie-break penalty.
double _headingPenaltyM(double? headingDeg, LatLng a, LatLng b) {
  if (headingDeg == null || a == b) return 0;
  final difference = (bearingDegrees(a, b) - headingDeg) % 360;
  final angle = difference > 180 ? 360 - difference : difference;
  return angle / 180 * _projectionHeadingWeightM;
}

/// How far along [line] each of [waypoints] is, in order.
///
/// The first is where the line starts and the last where it ends, whatever
/// the projection says: on a loop the two are the same spot, and the finish
/// must not read as already reached. Every stop in between is looked for
/// only from the one before it on, so a route that passes a stop twice
/// places it where the route means to visit it.
List<double> stopAlongs(
  List<LatLng> line,
  List<double> cumulative,
  List<LatLng> waypoints,
) {
  if (waypoints.isEmpty || line.length < 2) return <double>[];
  final total = cumulative.last;
  final out = <double>[];
  var from = 0.0;
  for (var i = 0; i < waypoints.length; i++) {
    if (i == 0) {
      out.add(0);
      continue;
    }
    if (i == waypoints.length - 1) {
      out.add(total);
      break;
    }
    var start = 0;
    while (start < line.length - 2 && cumulative[start + 1] < from) {
      start++;
    }
    final along = projectOnLine(
      line.sublist(start),
      waypoints[i],
      cumulative: cumulative.sublist(start),
    ).alongM;
    from = math.max(from, along);
    out.add(from);
  }
  return out;
}

/// The points a re-route still has to visit, given that the rider last stood
/// [alongM] metres along [line].
///
/// A waypoint counts as done once its place on the line is behind the rider,
/// so a detour heads for the rest of the plan rather than back to a corner
/// that was already ridden. The end of the line is always the last point: a
/// plan with no stored waypoints — a GPX import, say — is guided to its end
/// and nowhere else.
List<LatLng> remainingWaypoints(
  List<LatLng> line,
  List<LatLng> waypoints,
  double alongM,
) {
  if (line.isEmpty) return List<LatLng>.of(waypoints);
  final cumulative = cumulativeDistances(line);
  final ahead = <LatLng>[
    for (final waypoint in waypoints)
      if (projectOnLine(line, waypoint, cumulative: cumulative).alongM > alongM)
        waypoint,
  ];
  // The end of the plan is where the ride is going, whether or not it was
  // stored as a waypoint; a waypoint sitting on it is not asked for twice.
  if (ahead.isEmpty || haversineMeters(ahead.last, line.last) > _sameSpotM) {
    ahead.add(line.last);
  }
  return ahead;
}

/// The point [alongM] metres along [line], between the two points around it;
/// [cumulative] is [cumulativeDistances] of [line]. Before the start is the
/// start, past the end the end.
LatLng pointAlong(List<LatLng> line, List<double> cumulative, double alongM) {
  assert(line.isNotEmpty && cumulative.length == line.length);
  if (alongM <= cumulative.first || line.length == 1) return line.first;
  if (alongM >= cumulative.last) return line.last;
  // The segment lo → lo + 1 that holds alongM.
  var lo = 0;
  var hi = cumulative.length - 1;
  while (hi - lo > 1) {
    final mid = (lo + hi) >> 1;
    if (cumulative[mid] <= alongM) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final span = cumulative[hi] - cumulative[lo];
  final t = span > 0 ? (alongM - cumulative[lo]) / span : 0.0;
  final a = line[lo];
  final b = line[hi];
  return LatLng(a.lat + (b.lat - a.lat) * t, a.lon + (b.lon - a.lon) * t);
}
