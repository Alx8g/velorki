import 'dart:math' as math;

import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../domain/navigation_progress.dart';
import 'off_route_thresholds.dart';
import 'route_geometry.dart';

/// How far past a turn the rider has to be before it counts as taken.
const double _passedMarginM = 15;

/// How many stray fixes in a row it takes to call the rider off route. GPS in
/// a city throws the odd fix a long way out; two in a row is a real detour.
const int _strayFixes = 2;

/// ...or, for a receiver that reports rarely, how long straying it takes.
const Duration _strayFor = Duration(seconds: 8);

/// Within this distance of the last point the route is done.
const double _arrivalM = 30;

/// Turn kinds that are never announced: they tell the rider to do nothing.
bool _announced(TurnHint hint) =>
    hint.kind != TurnKind.straight &&
    hint.kind != TurnKind.beeline &&
    hint.kind != TurnKind.offRoad;

/// Follows a rider along a planned route and says which turn comes next.
///
/// Pure logic: feed it position fixes with [update] and it returns a
/// [NavigationProgress] for each one. It keeps a little state between calls —
/// where the rider was last matched, and how many fixes in a row have been far
/// from the line — so a fix is matched near the last one rather than to some
/// other place where the route happens to come back on itself.
class TurnNavigator {
  /// Creates a navigator for [line] with [turns] on it.
  ///
  /// [turns] is expected sorted by `pointIndex`; hints pointing outside the
  /// line are dropped, because a route that was cut or stitched can carry
  /// them.
  TurnNavigator({
    required List<LatLng> line,
    required List<TurnHint> turns,
    double resumeAlongM = 0,
  }) : _line = List<LatLng>.unmodifiable(line),
       _turns = List<TurnHint>.unmodifiable(
         turns.where((h) => h.pointIndex >= 0 && h.pointIndex < line.length),
       ) {
    _cumulative = List<double>.filled(_line.length, 0);
    for (var i = 1; i < _line.length; i++) {
      _cumulative[i] =
          _cumulative[i - 1] + haversineMeters(_line[i - 1], _line[i]);
    }
    _announcedTurns = _turns.where(_announced).toList(growable: false);
    // A rider handed back to the plan after a detour is already well along
    // it; without this the first fix would be matched against the start.
    if (resumeAlongM > 0 && _line.length > 1) {
      final resume = math.min(resumeAlongM, _cumulative.last);
      for (var i = 0; i < _cumulative.length - 1; i++) {
        if (_cumulative[i + 1] >= resume) {
          _lastSegment = i;
          break;
        }
      }
      _lastSegment ??= _line.length - 2;
      _lastAlongM = resume;
    }
  }

  final List<LatLng> _line;
  final List<TurnHint> _turns;

  /// Distance from the start of the route to each of its points.
  late final List<double> _cumulative;

  /// The subset of [_turns] the rider is told about.
  late final List<TurnHint> _announcedTurns;

  /// The segment and exact along-route position the last fix was matched to,
  /// the middle of the next search. The exact position matters where the
  /// route overlaps itself: segment starts are too coarse to tell a small
  /// move forward on the return leg from a small move backwards on the
  /// outward one.
  int? _lastSegment;
  double? _lastAlongM;

  /// Stray fixes in a row so far, and when the run of them started.
  int _strayCount = 0;
  DateTime? _strayingSince;

  bool _offRoute = false;

  /// The length of the whole route in metres.
  double get totalM => _cumulative.isEmpty ? 0 : _cumulative.last;

  /// The turns the rider is told about, in order.
  List<TurnHint> get announcedTurns => _announcedTurns;

  /// Matches [position] to the route and reports what comes next.
  ///
  /// [now] is only used for the off-route hysteresis: straying for
  /// [_strayFor] counts as off route even when the fixes are too far apart to
  /// have made [_strayFixes] of them.
  ///
  /// [accuracyM] is the horizontal accuracy the fix came with, in metres, and
  /// widens both thresholds with it — see [strayThresholdM] and
  /// [snapThresholdM]. Unknown accuracy leaves the base distances standing.
  /// [headingDeg] is the fix's course over ground, used only to break ties
  /// between overlapping legs.
  NavigationProgress update(
    LatLng position, {
    DateTime? now,
    double? accuracyM,
    double? headingDeg,
  }) {
    if (_line.isEmpty) return const NavigationProgress();

    final strayM = strayThresholdM(accuracyM);
    final snapM = snapThresholdM(accuracyM);
    final match = _snap(position, headingDeg);
    final alongM = match.alongM;

    if (match.distanceM > strayM) {
      _strayCount++;
      final since = _strayingSince ??= now;
      final longEnough =
          now != null && since != null && now.difference(since) >= _strayFor;
      if (_strayCount >= _strayFixes || longEnough) _offRoute = true;
    } else {
      _strayCount = 0;
      _strayingSince = null;
      if (_offRoute && match.distanceM <= snapM) _offRoute = false;
    }

    TurnHint? next;
    TurnHint? after;
    for (final hint in _announcedTurns) {
      if (alongM > _cumulative[hint.pointIndex] + _passedMarginM) continue;
      if (next == null) {
        next = hint;
      } else {
        after = hint;
        break;
      }
    }

    final distanceToNextM = next == null
        ? 0.0
        : math.max(0.0, _cumulative[next.pointIndex] - alongM);
    final remainingM = math.max(0.0, totalM - alongM);
    final toEndM = haversineMeters(position, _line.last);
    // Arrival is progress along the route, not nearness to its last point:
    // a loop starts where it ends, and the first fix of a ride would
    // otherwise be an arrival.
    final arrived = toEndM <= _arrivalM && remainingM <= _arrivalM;

    return NavigationProgress(
      next: next,
      distanceToNextM: distanceToNextM,
      after: after,
      offRoute: _offRoute,
      remainingM: remainingM,
      alongM: alongM,
      arrived: arrived,
      snapped: match.snapped,
      routeBearingDeg: _segmentBearing(match.segment),
      distanceFromRouteM: match.distanceM,
    );
  }

  /// Which way the route runs on segment [index], or `null` for a route of a
  /// single point.
  ///
  /// The direction of the road the rider is on beats a GNSS course by a wide
  /// margin, so this is what turns the map and points the cone while they are
  /// on the route. A segment of zero length carries no direction; the search
  /// walks back to the last one that does.
  double? _segmentBearing(int index) {
    if (_line.length < 2) return null;
    for (var i = math.min(index, _line.length - 2); i >= 0; i--) {
      final a = _line[i];
      final b = _line[i + 1];
      if (a != b) return bearingDegrees(a, b);
    }
    return null;
  }

  /// Finds the point of the route nearest to [position].
  ///
  /// The shared windowed projection carries the continuity state that keeps
  /// crossings and overlapping passes stable, and falls back to the whole
  /// route itself when the local answer cannot be trusted.
  _Match _snap(LatLng position, double? headingDeg) {
    if (_line.length == 1) {
      return _Match(0, haversineMeters(position, _line.first), 0, _line.first);
    }
    final projection = projectOnLineWindowed(
      _line,
      position,
      cumulative: _cumulative,
      lastSegment: _lastSegment,
      lastAlongM: _lastAlongM,
      headingDeg: headingDeg,
    );
    _lastSegment = projection.segment;
    _lastAlongM = projection.alongM;
    return _Match(
      projection.segment,
      projection.distanceM,
      projection.alongM,
      projection.snapped ?? pointAlong(_line, _cumulative, projection.alongM),
    );
  }
}

/// One position matched to the route.
class _Match {
  const _Match(this.segment, this.distanceM, this.alongM, this.snapped);

  /// Index of the segment the position sits on.
  final int segment;

  /// How far the position is from the route, in metres.
  final double distanceM;

  /// How far along the route the matched point is, in metres.
  final double alongM;

  /// The point on the route itself.
  final LatLng snapped;
}
