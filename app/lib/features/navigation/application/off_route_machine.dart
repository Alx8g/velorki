import 'dart:math' as math;

import 'package:velorki_geo/velorki_geo.dart';

import '../domain/off_route_guidance.dart';
import '../data/navigation_settings.dart';
import 'off_route_thresholds.dart';
import 'route_geometry.dart';

/// How many stray fixes in a row it takes to call the rider off route.
///
/// Two, not one: a single fix thrown out by a bridge or a canyon is not a
/// detour, and the rider should not hear about it.
const int offRouteFixes = 2;

/// ...or, for a receiver that reports rarely, how long straying it takes.
const Duration offRouteAfter = Duration(seconds: 8);

/// How long guiding a rider back goes on before a rejoin is worked out.
///
/// Three quarters of a minute: round a Manhattan block, a long one between
/// two avenues, a rider at eighteen kilometres an hour is off the route for
/// up to thirty-five seconds, and a way back worked out in the last of them
/// is gone again before it is read. A rider further away than a block is
/// caught sooner, by [detourAfterMeters].
const Duration detourAfter = Duration(seconds: 45);

/// ...or how far they get from where they left the route, whichever comes
/// first.
///
/// Measured as the straight-line distance from the last fix that was on the
/// route, not as the sum of the steps since: a phone in a street canyon that
/// throws its fixes about adds up a hundred and fifty metres of steps in a
/// second or two without the rider going anywhere.
const double detourAfterMeters = 150;

/// However far the rider has got, a way back is not worked out before they
/// have been off the route this long.
///
/// Fifteen seconds: the longest run of wild fixes in the replayed rides and
/// the synthetic canyon was ten seconds, and a rider round a one-block
/// detour was back on the route within fourteen, so neither ever costs a
/// routing request, while a real two-block detour still gets its way back
/// before the next corner.
const Duration detourMinTime = Duration(seconds: 15);

/// How far ahead along the plan a rejoin is aimed for.
///
/// Three targets rather than one: near enough to turn round for, a few
/// minutes out, and far enough that a closed road or a one-way street is
/// left well behind. They are tried in that order and the first one that can
/// be reached without a detour of its own wins, because the point of a rejoin
/// is the shortest way back onto the plan, not the shortest way to the
/// finish — the end of the ride is only ever a candidate when it falls inside
/// the two-kilometre window anyway.
const List<double> rejoinTargetsM = <double>[300, 800, 2000];

/// How much longer than the straight line to it a way back onto the plan may
/// be before that candidate is skipped.
///
/// Three times the beeline is a road that bends; much more than that is a
/// river, a motorway or a one-way street between the rider and the target,
/// and the next candidate along is the better question to ask.
const double rejoinDetourFactor = 3;

/// How far ahead of the rider the via point of a rejoin is put.
///
/// BRouter has no heading parameter, so the only way to say "I am going this
/// way" is to ask for a route through a point that way. Short enough that it
/// never sends the rider round a block, long enough to rule out the road
/// behind them.
const double headingViaMeters = 40;

/// Below this speed a heading says nothing, so no via point is asked for.
const double headingViaSpeedMps = 1.5;

/// How often drifting off a rejoin — see [detourDriftMeters] — may ask for
/// another one, so a rider weaving around one is not re-routed on every fix.
const Duration detourRecomputeGap = Duration(seconds: 20);

/// How far a rider has to have got, as the crow flies, from where their way
/// back was worked out before they are given another one.
///
/// A rider who keeps to their own way beside the plan rides away from every
/// way back put up for them. Asking again every twenty seconds only nags:
/// three hundred metres is a minute at cycling speed and a city block or
/// two, far enough for the answer to be different. Measured in a straight
/// line, so no ride between two ways back is shorter than this, and a rider
/// circling one spot is not asked again at all.
const double detourRecomputeMovedM = 300;

/// How much short of a way back's target a rider may be along the plan and
/// still count as having passed it.
const double _targetPassedSlackM = 20;

/// How much further from the plan the rider has to get before the way back
/// is said again. Said once on leaving and once when the detour starts; a
/// rider who left on purpose is not nagged every minute, only told when the
/// gap keeps growing.
const double guidanceRepeatMeters = 300;

/// How much short of the rider's own progress a point may sit and still count
/// as ahead of them. Only rounding: the two distances are added up over
/// different runs of the same line.
const double _aheadSlackM = 2;

/// Within this many degrees of the rider's heading a point counts as ahead.
const double _aheadDegrees = 30;

/// Beyond this many degrees it counts as behind them.
const double _behindDegrees = 150;

/// What one fix leaves the ride needing.
///
/// [state] is where the ride stands; the flags are the things the caller has
/// to go and do, each true for the one fix that asks for it.
class OffRouteDecision {
  /// Creates a decision.
  const OffRouteDecision({
    required this.state,
    this.guidance,
    this.speakGuidance = false,
    this.planDetour = false,
    this.restored = false,
  });

  /// Where the ride stands now.
  final OffRouteState state;

  /// The way back onto the plan, while [state] is [OffRouteState.guiding].
  final OffRouteGuidance? guidance;

  /// Whether [guidance] should be said out loud on this fix.
  final bool speakGuidance;

  /// Whether the ride should do something about the rider being off the
  /// route now: work out a way back onto it, or, with
  /// [RerouteMode.newRoute], a new route from where they are.
  final bool planDetour;

  /// Whether this fix is the one that put the rider back on the plan.
  final bool restored;

  @override
  String toString() =>
      'OffRouteDecision(${state.name}'
      '${guidance != null ? ', $guidance' : ''}'
      '${speakGuidance ? ', speak' : ''}'
      '${planDetour ? ', plan a detour' : ''}'
      '${restored ? ', restored' : ''})';
}

/// Decides what a ride that has left its route should do, fix by fix.
///
/// Pure logic over one plan: it is told where the rider is and how far that
/// is from the plan and from any rejoin in use, and it answers with the state
/// and with the things to do. It holds no router, no clock and no providers —
/// [NavigationController] owns those and acts on what this returns.
///
/// The order it works in is the point of it. A rider who is seventy-five
/// metres out is guided back by the plan they already chose, not sent down a route they
/// have never seen; only a rider who is still off it half a minute later gets
/// a rejoin computed, and only one who is kilometres away for minutes gets
/// the whole ride re-planned.
class OffRouteMachine {
  /// Creates a machine for [line], the plan the rider is being held to.
  OffRouteMachine({required List<LatLng> line})
    : _line = List<LatLng>.unmodifiable(line),
      _cumulative = cumulativeDistances(line);

  final List<LatLng> _line;
  final List<double> _cumulative;

  OffRouteState _state = OffRouteState.onRoute;

  /// Stray fixes in a row, and when the run of them started.
  int _strayCount = 0;
  DateTime? _strayingSince;

  /// When the rider left the route, where they left it, and how far from
  /// there they have got at most.
  DateTime? _offSince;
  LatLng? _leftAt;
  double _offTravelM = 0;

  /// The last fix that was on the route.
  LatLng? _lastOnRoute;

  /// When the way back was last said out loud.
  double? _spokenDistanceM;

  /// When the rejoin in use was computed, where the rider was then, and how
  /// far along the plan it meets it.
  DateTime? _detourAt;
  LatLng? _detourFrom;
  double? _detourTargetAlongM;

  /// Where the ride stands.
  OffRouteState get state => _state;

  /// How far the rider has got from where they left the route, at most, in
  /// metres.
  double get offTravelM => _offTravelM;

  /// Takes one fix in and says what it calls for.
  ///
  /// [distanceFromRouteM] is the nearest geometric distance from the plan,
  /// not the distance to whichever pass continuity matched; [alongM] is how
  /// far along it the rider last was while on it, and [distanceFromDetourM]
  /// the same nearest geometric distance from the rejoin in use, or `null`
  /// while none is.
  /// [mode] is the rider's choice for leaving the route: with
  /// [RerouteMode.off] the ride never gets past [OffRouteState.guiding], and
  /// only with [RerouteMode.guideBack] is a way back followed and
  /// recalculated. [alongNowM] is where the rider is along the plan by
  /// projection, on it or not, which tells whether a way back's target has
  /// fallen behind them.
  /// [accuracyM] is the horizontal accuracy the fix came with, in metres,
  /// which widens every distance threshold here — see [strayThresholdM] and
  /// [snapThresholdM]. Unknown accuracy leaves the base distances standing.
  OffRouteDecision update({
    required LatLng position,
    required double distanceFromRouteM,
    required double alongM,
    required double speedMps,
    required double? headingDeg,
    required DateTime now,
    required RerouteMode mode,
    double? alongNowM,
    double? distanceFromDetourM,
    double? accuracyM,
  }) {
    final left = _leftAt;
    if (left != null && _state != OffRouteState.onRoute) {
      _offTravelM = math.max(_offTravelM, haversineMeters(left, position));
    }

    if (_state == OffRouteState.onRoute) {
      if (distanceFromRouteM <= strayThresholdM(accuracyM)) {
        _strayCount = 0;
        _strayingSince = null;
        _lastOnRoute = position;
        return const OffRouteDecision(state: OffRouteState.onRoute);
      }
      _strayCount++;
      _strayingSince ??= now;
      final longEnough = now.difference(_strayingSince!) >= offRouteAfter;
      if (_strayCount < offRouteFixes && !longEnough) {
        return const OffRouteDecision(state: OffRouteState.onRoute);
      }
      _state = OffRouteState.guiding;
      _offSince = now;
      _leftAt = _lastOnRoute ?? position;
      _offTravelM = haversineMeters(_leftAt!, position);
      _spokenDistanceM = null;
      _detourAt = null;
    }

    // Back on the plan, from either off-route state: the rider found it
    // again, and whatever was worked out for them is not needed.
    if (distanceFromRouteM <= snapThresholdM(accuracyM)) return _restore();

    final routing = mode != RerouteMode.off;

    if (_state == OffRouteState.detour) {
      final drift = distanceFromDetourM;
      final planned = _detourAt;
      final stale =
          planned == null || now.difference(planned) >= detourRecomputeGap;
      final adrift =
          drift != null &&
          drift > strayThresholdM(accuracyM, baseM: detourDriftMeters);
      // Another way back only for a rider who has got a good way from where
      // the last was worked out, and then only if they are not on it, or
      // are past where it meets the plan: it would send them back.
      final from = _detourFrom;
      final movedOn =
          from == null ||
          haversineMeters(from, position) >= detourRecomputeMovedM;
      final target = _detourTargetAlongM;
      final passed =
          target != null &&
          alongNowM != null &&
          alongNowM >= target - _targetPassedSlackM;
      return OffRouteDecision(
        state: _state,
        planDetour:
            mode == RerouteMode.guideBack &&
            stale &&
            movedOn &&
            (adrift || passed),
      );
    }

    final guidance = _guidanceTo(position, headingDeg, alongM);
    final due =
        _spokenDistanceM == null ||
        (guidance != null &&
            guidance.distanceM >= _spokenDistanceM! + guidanceRepeatMeters);
    if (due && guidance != null) _spokenDistanceM = guidance.distanceM;
    return OffRouteDecision(
      state: _state,
      guidance: guidance,
      speakGuidance: due && guidance != null,
      planDetour: routing && _wantsDetour(now),
    );
  }

  /// Whether the rider has been guided long enough, or far enough, that a
  /// rejoin is worth computing.
  bool _wantsDetour(DateTime now) {
    final since = _offSince;
    if (since == null) return false;
    final off = now.difference(since);
    if (off < detourMinTime) return false;
    return off >= detourAfter || _offTravelM >= detourAfterMeters;
  }

  /// Notes that a rejoin is now being followed, so the drift clock starts:
  /// worked out for a rider at [from], meeting the plan [targetAlongM]
  /// metres along it.
  void detourStarted(DateTime now, {LatLng? from, double? targetAlongM}) {
    _state = OffRouteState.detour;
    _detourAt = now;
    _detourFrom = from;
    _detourTargetAlongM = targetAlongM;
  }

  /// Notes that the whole ride was re-planned: the machine's plan is gone, so
  /// the caller builds a new machine and this one only has to stop asking.
  void reset() {
    _state = OffRouteState.onRoute;
    _strayCount = 0;
    _strayingSince = null;
    _offSince = null;
    _leftAt = null;
    _offTravelM = 0;
    _spokenDistanceM = null;
    _detourAt = null;
    _detourFrom = null;
    _detourTargetAlongM = null;
  }

  OffRouteDecision _restore() {
    final was = _state;
    reset();
    return OffRouteDecision(
      state: OffRouteState.onRoute,
      restored: was != OffRouteState.onRoute,
    );
  }

  /// The nearest point of the plan that is still ahead of the rider.
  ///
  /// "Ahead" is along-track progress, not straight-line distance: sending a
  /// rider back to a corner they already rode is the one thing a guide back
  /// must never do. The search is of the line itself, not only of its
  /// vertices: on a long straight road the nearest point still ahead is
  /// usually between two of them.
  OffRouteGuidance? _guidanceTo(
    LatLng position,
    double? headingDeg,
    double alongM,
  ) {
    if (_line.isEmpty) return null;
    final floorM = alongM - _aheadSlackM;
    LatLng? bestTarget;
    var bestAlongM = 0.0;
    var bestDistance = double.infinity;
    for (var i = 0; i < _line.length - 1; i++) {
      final startM = _cumulative[i];
      final endM = _cumulative[i + 1];
      if (endM < floorM) continue;
      final a = _line[i];
      final b = _line[i + 1];
      // The same flat-earth segment maths as projectOnLine, with the part of
      // the segment already ridden cut off at the progress floor.
      final kx = math.cos(a.lat * math.pi / 180);
      final abx = (b.lon - a.lon) * kx;
      final aby = b.lat - a.lat;
      final apx = (position.lon - a.lon) * kx;
      final apy = position.lat - a.lat;
      final lengthSquared = abx * abx + aby * aby;
      final nearestT = lengthSquared == 0
          ? 0.0
          : ((apx * abx + apy * aby) / lengthSquared).clamp(0.0, 1.0);
      final spanM = endM - startM;
      final floorT = spanM == 0
          ? 0.0
          : ((floorM - startM) / spanM).clamp(0.0, 1.0);
      final t = math.max(nearestT, floorT);
      final target = LatLng(
        a.lat + (b.lat - a.lat) * t,
        a.lon + (b.lon - a.lon) * t,
      );
      final distance = haversineMeters(position, target);
      if (distance < bestDistance) {
        bestDistance = distance;
        bestTarget = target;
        bestAlongM = startM + spanM * t;
      }
    }
    // Past the end of the plan: the end itself is the only point left.
    final target = bestTarget ?? _line.last;
    if (bestTarget == null) {
      bestDistance = haversineMeters(position, target);
      bestAlongM = _cumulative.last;
    }
    return OffRouteGuidance(
      target: target,
      distanceM: bestDistance,
      alongM: bestAlongM,
      direction: relativeDirection(
        bearingDegrees(position, target),
        headingDeg,
      ),
    );
  }
}

/// Which way [bearingDeg] lies for a rider headed [headingDeg], or `null`
/// when the heading is unknown.
RelativeDirection? relativeDirection(double bearingDeg, double? headingDeg) {
  if (headingDeg == null) return null;
  var delta = (bearingDeg - headingDeg) % 360;
  if (delta >= 180) delta -= 360;
  if (delta < -180) delta += 360;
  final magnitude = delta.abs();
  if (magnitude <= _aheadDegrees) return RelativeDirection.ahead;
  if (magnitude >= _behindDegrees) return RelativeDirection.behind;
  return delta > 0 ? RelativeDirection.right : RelativeDirection.left;
}

/// The point [metres] ahead of [position] on bearing [headingDeg], for a
/// rejoin that has to respect which way the rider is going.
///
/// `null` when the rider is too slow for their heading to mean anything, in
/// which case the rejoin is asked for without a via point and BRouter is free
/// to send them back the way they came.
LatLng? headingViaPoint({
  required LatLng position,
  required double? headingDeg,
  required double speedMps,
}) {
  if (headingDeg == null || speedMps <= headingViaSpeedMps) return null;
  return destinationPoint(position, headingDeg, headingViaMeters);
}

/// How far along [line] a rejoin is aimed from, for a rider at [position]
/// who was last on it [lastOnM] metres along.
///
/// Where they left it, unless they have gone on since: a rider riding beside
/// the plan, on the next street over, has left the corner they strayed at
/// far behind, and a way back aimed from there would turn them round. So
/// their own place along the plan counts once it is ahead of where they
/// left, as long as it is within the reach of a rejoin
/// ([rejoinTargetsM]'s last) — a rider further on than that is not beside
/// the plan any more but somewhere else, and projecting them onto it says
/// nothing. Unless they are close to it there, within the nearest rejoin's
/// reach: that is a rider who skipped a stretch of the plan, a stop on a
/// spur say, and has come up beside it further on.
double rejoinFromM(
  List<LatLng> line,
  List<double> cumulative,
  LatLng position,
  double lastOnM,
) {
  final here = projectOnLine(line, position, cumulative: cumulative);
  if (here.alongM <= lastOnM) return lastOnM;
  final beside = here.distanceM <= rejoinTargetsM.first;
  if (here.alongM - lastOnM > rejoinTargetsM.last && !beside) return lastOnM;
  return here.alongM;
}

/// The points of [line] a rejoin should aim for: [rejoinTargetsM] metres
/// further along than [alongM], each clamped to the end of the line.
///
/// Duplicates are dropped, so a plan with less than 300 m left is asked for
/// once rather than three times.
List<RejoinTarget> rejoinTargets(
  List<LatLng> line,
  List<double> cumulative,
  double alongM,
) {
  if (line.isEmpty) return const <RejoinTarget>[];
  final total = cumulative.isEmpty ? 0.0 : cumulative.last;
  final out = <RejoinTarget>[];
  final seen = <int>{};
  for (final offset in rejoinTargetsM) {
    final wanted = math.min(alongM + offset, total);
    final index = _indexAt(cumulative, wanted);
    if (!seen.add(index)) continue;
    out.add(
      RejoinTarget(index: index, point: line[index], alongM: cumulative[index]),
    );
  }
  return out;
}

/// The first point of the line at or past [metres] along it.
int _indexAt(List<double> cumulative, double metres) {
  for (var i = 0; i < cumulative.length; i++) {
    if (cumulative[i] >= metres) return i;
  }
  return cumulative.length - 1;
}

/// One place a rejoin could put the rider back on the plan.
class RejoinTarget {
  /// Creates the target.
  const RejoinTarget({
    required this.index,
    required this.point,
    required this.alongM,
  });

  /// Which point of the plan it is.
  final int index;

  /// Where that point is.
  final LatLng point;

  /// How far along the plan it sits, in metres.
  final double alongM;

  @override
  String toString() =>
      'RejoinTarget(#$index at ${alongM.toStringAsFixed(0)} m)';
}
