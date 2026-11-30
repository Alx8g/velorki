import 'dart:async';
import 'dart:math' as math;

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';
import 'package:velorki_loops/velorki_loops.dart';

import '../../../app/app_config.dart';
import '../../../core/db/tables/routes.dart' show RouteSource;
import '../../../core/geo/track_surface.dart';
import '../../routing_tiles/application/tile_update_check.dart';
import '../data/route_repository.dart';
import '../data/routing_backend_provider.dart';
import '../domain/avoid_area.dart';
import '../domain/planner_state.dart';
import '../domain/route_legs.dart';
import '../domain/route_poi.dart';
import '../domain/route_profile.dart';
import '../domain/routing_options.dart';
import '../domain/saved_route.dart';
import '../domain/route_waypoints.dart';
import '../domain/waypoint.dart';
import 'track_surface_service.dart';
import '../../../core/l10n/localized_text.dart';
import '../../../l10n/generated/app_localizations.dart';

part 'planner_controller.g.dart';

/// How long the planner waits after the last edit before it routes.
const Duration plannerDebounce = Duration(milliseconds: 300);

/// What [PlannerState.error] carries when there is no router at all.
const NoRoutingBackendError noRoutingBackendError = NoRoutingBackendError();

/// Nothing can route: on-device routing is still starting or could not
/// start, or the build has no map data and no server.
class NoRoutingBackendError implements LocalizedException {
  /// The one instance is [noRoutingBackendError].
  const NoRoutingBackendError();

  @override
  String describe(AppLocalizations l10n) => l10n.plannerRoutingUnavailable;

  @override
  String toString() => 'no routing backend';
}

/// Where the profile the rider picked last is kept, by [RouteProfile.name],
/// so it is the one on the chips at the next start. Absent for the default.
const String _prefsProfile = 'planner.profile';

/// How far before and after a change to a line the router did not draw the
/// line is routed again, in metres: enough to reach a road around a stop
/// or a stretch, little enough to keep the course.
const double keptWindowM = 1000;

/// The shortest piece of such a line left kept at either end of the
/// stretch routed again, in metres; a shorter one is routed with it.
const double keptWindowMinPieceM = 200;

/// How much further from a stop the route still ahead of a rider may pass it
/// than the part already ridden does, in metres, for the stop to go into
/// the part ahead where it passes; further than that, and the stop is the
/// next point ahead, ridden to from where the rider is.
const double stopAheadSlackM = 1000;

/// Whether a stop can be put on the route of [plan], or a stretch of it kept
/// off: there is a route on the map. One the plan cannot route leg by leg
/// (a round trip that came with its start alone) is anchored to its own
/// line first.
bool canChangeAlongRoute(PlannerState plan) =>
    (plan.result?.geometry.length ?? 0) >= 2;

/// The two ends a plan of fewer than two [waypoints] is anchored to, for
/// [route], its line: its start where the plan has one, else where the line
/// starts; its end where the line ends — or at the start, for a round trip
/// whose line comes back to it.
List<Waypoint> anchorWaypoints(List<Waypoint> waypoints, RouteResult route) {
  final first = route.geometry.first.pos;
  final last = route.geometry.last.pos;
  final start = waypoints.isNotEmpty ? waypoints.first : Waypoint(pos: first);
  final back = haversineMeters(start.pos, last) <= anchorRoundTripM;
  return [
    start,
    Waypoint(pos: back ? start.pos : last, name: back ? start.name : null),
  ];
}

/// How near its start a line must end to be taken for a round trip, in
/// metres.
const double anchorRoundTripM = 200;

/// How many legs are asked of the router at once.
const int _legsAtOnce = 4;

/// The Plan tab's state machine.
///
/// Every waypoint change pushes the previous list on the undo stack, sets the
/// legs it touches to be routed again, then schedules a routing request
/// [plannerDebounce] later, cancelling the request that is already in flight.
/// Only those legs are routed, one request per leg, and joined with the legs
/// that stayed. Cancellations are never reported as errors.
@Riverpod(keepAlive: true)
class PlannerController extends _$PlannerController {
  Timer? _debounce;
  CancelToken? _pending;
  bool _disposed = false;

  @override
  PlannerState build() {
    ref.onDispose(() {
      _disposed = true;
      _debounce?.cancel();
      _pending?.cancel('planner disposed');
    });
    // The backend is rebuilt when a routing tile arrives or a server URL
    // changes; a plan that failed for want of either is routed again, so
    // the download banner turns into the route by itself.
    ref.listen(routingBackendProvider, (previous, next) {
      if (previous == next || next == null || _disposed) return;
      if (state.missingTiles.isNotEmpty ||
          (state.isRoutable && state.result == null)) {
        _scheduleRoute();
      }
    });
    // The profile picked last time; a name no profile has any more is the
    // default.
    final stored = ref
        .watch(sharedPreferencesProvider)
        .getString(_prefsProfile);
    final profile =
        RouteProfile.values.asNameMap()[stored] ?? RouteProfile.trekking;
    return PlannerState(options: RoutingOptions(profile: profile));
  }

  /// Appends a waypoint at the end of the route (the map's tap gesture).
  void addWaypoint(LatLng pos, {String? name}) {
    _pushUndo();
    _setWaypoints(
      [...state.waypoints, Waypoint(pos: pos, name: name)],
      [...state.planLegs, if (state.waypoints.isNotEmpty) null],
    );
  }

  /// Puts a picked place into the plan where it fits along the route: into
  /// the leg the route passes it on, as [tapAt] does for a tap on the line
  /// but at [pos] itself rather than on the line. With no route to measure
  /// against yet (still being computed, or fewer than two waypoints) it is
  /// appended, as [addWaypoint] does.
  void addWaypointAlongRoute(LatLng pos, {String? name}) {
    final route = state.result;
    if (route != null &&
        state.isRoutable &&
        state.waypoints.length >= 2 &&
        route.geometry.length >= 2) {
      final track = route.positions;
      final cumulative = cumulativeDistancesMeters(track);
      final on = projectOnTrack(track, pos, cumulative: cumulative);
      insertWaypoint(_legAlong(route, track, cumulative, on), pos, name: name);
      return;
    }
    addWaypoint(pos, name: name);
  }

  /// The map tapped at [pos]: a tap on the route line, within
  /// [lineToleranceM] of it, puts a new point on the line there, between
  /// the two waypoints of the leg it falls on; anywhere else adds a point
  /// at the end.
  void tapAt(LatLng pos, {double lineToleranceM = 0}) {
    final route = state.result;
    if (route != null &&
        state.isRoutable &&
        lineToleranceM > 0 &&
        route.geometry.length >= 2) {
      final track = route.positions;
      final cumulative = cumulativeDistancesMeters(track);
      final on = projectOnTrack(track, pos, cumulative: cumulative);
      if (on.distanceM <= lineToleranceM) {
        insertWaypoint(_legAlong(route, track, cumulative, on), on.snapped);
        return;
      }
    }
    addWaypoint(pos);
  }

  /// The index a point at [on] along [route] goes in at: after the
  /// waypoint whose leg it falls on.
  int _legAlong(
    RouteResult route,
    List<LatLng> track,
    List<double> cumulative,
    TrackProjection on,
  ) {
    if (route is PlannedRoute &&
        route.legStarts.length == state.waypoints.length - 1) {
      var leg = 0;
      for (var i = 0; i < route.legStarts.length; i++) {
        if (cumulative[route.legStarts[i]] <= on.alongM) leg = i;
      }
      return leg + 1;
    }
    return viaIndexAlongTrack(
      track: track,
      waypoints: state.waypoints,
      pos: on.snapped,
    ).clamp(1, state.waypoints.length - 1);
  }

  /// Puts a new waypoint at [pos] between the waypoints at [index] - 1 and
  /// [index]: the leg between them is split in two, and only those two are
  /// routed (the map's gesture on the route line).
  void insertWaypoint(
    int index,
    LatLng pos, {
    String? name,
    PoiKind poiKind = PoiKind.generic,
  }) {
    if (index < 1 || index >= state.waypoints.length) return;
    _pushUndo();
    _setWaypoints(
      [...state.waypoints]
        ..insert(index, Waypoint(pos: pos, name: name, poiKind: poiKind)),
      [...state.planLegs]..replaceRange(index - 1, index, [null, null]),
    );
  }

  /// Puts a stop at [pos], beside the route, into the leg the route passes
  /// it on: [alongM] metres from the start of the route on the map, or, when
  /// that is not known, wherever the route comes closest to [pos]. The route
  /// then rides there; one undo step, like any inserted point.
  ///
  /// A route the plan cannot route leg by leg — a round trip that has only
  /// its start — is first anchored to its own line ([_anchorToLine]). In a
  /// line the router did not draw (a file's, or such a round trip) only the
  /// stretch around the stop is routed again ([_openWindow]): routing the
  /// whole leg anew would lose the course, and a round trip's one leg runs
  /// from its start back to it.
  ///
  /// With [aheadOfM], how far along the route a rider has ridden, the stop
  /// goes into the route still ahead of them: into the leg ahead it lies
  /// beside, after the rider when that is the leg they are on. A stop beside
  /// the part already ridden, and not near the part ahead (see
  /// [stopAheadSlackM]), is the next point ahead instead, ridden to from
  /// where the rider is: the leg they are on is cut there, the part ridden
  /// kept as it is.
  ///
  /// `false` when there is no route to put it on, and nothing changed.
  bool insertStop(
    LatLng pos, {
    double? alongM,
    double? aheadOfM,
    String? name,
    PoiKind poiKind = PoiKind.generic,
  }) {
    if (!canChangeAlongRoute(state)) return false;
    _pushUndo();
    _anchorToLine();
    final route = state.result!;
    final track = route.positions;
    final cumulative = cumulativeDistancesMeters(track);
    var on = projectOnTrack(track, pos, cumulative: cumulative);
    if (alongM != null) {
      final along = alongM.clamp(0, cumulative.last).toDouble();
      var i = 1;
      while (i < cumulative.length - 1 && cumulative[i] < along) {
        i++;
      }
      on = TrackProjection(on.distanceM, along, track[i]);
    }
    final rider = aheadOfM?.clamp(0, cumulative.last).toDouble();
    var behind = false;
    if (rider != null && on.alongM < rider) {
      final ahead = _projectFrom(track, cumulative, pos, rider);
      behind = ahead.distanceM > on.distanceM + stopAheadSlackM;
      on = behind
          ? TrackProjection(
              on.distanceM,
              rider,
              _pointAt(track, cumulative, rider),
            )
          : ahead;
    }
    final waypoints = [...state.waypoints];
    final legs = [...state.planLegs];
    var leg = _legAlong(route, track, cumulative, on) - 1;
    final line = legs[leg];
    if (line != null &&
        (line.kept || behind) &&
        route is PlannedRoute &&
        leg < route.legStarts.length) {
      final start = cumulative[route.legStarts[leg]];
      final inLeg = on.alongM - start;
      // Where the rider is on this leg, when it is the one they are on.
      final riderIn = rider != null && rider > start ? rider - start : null;
      if (line.kept) {
        leg = _openWindow(
          waypoints,
          legs,
          leg,
          inLeg,
          inLeg,
          notBeforeM: riderIn,
        );
      } else if (behind && riderIn != null) {
        leg = _openWindow(
          waypoints,
          legs,
          leg,
          riderIn,
          double.infinity,
          notBeforeM: riderIn,
        );
      }
    }
    waypoints.insert(leg + 1, Waypoint(pos: pos, name: name, poiKind: poiKind));
    legs.replaceRange(leg, leg + 1, [null, null]);
    _setWaypoints(waypoints, legs);
    return true;
  }

  /// Where [pos] is nearest to the part of [track] from [fromM] metres
  /// along it on, measured from the start of the whole track.
  static TrackProjection _projectFrom(
    List<LatLng> track,
    List<double> cumulative,
    LatLng pos,
    double fromM,
  ) {
    var k = 1;
    while (k < track.length - 1 && cumulative[k] <= fromM) {
      k++;
    }
    final rest = [_pointAt(track, cumulative, fromM), ...track.skip(k)];
    final on = projectOnTrack(rest, pos);
    return TrackProjection(on.distanceM, fromM + on.alongM, on.snapped);
  }

  /// The point [alongM] metres along [track].
  static LatLng _pointAt(
    List<LatLng> track,
    List<double> cumulative,
    double alongM,
  ) {
    var k = 1;
    while (k < track.length - 1 && cumulative[k] < alongM) {
      k++;
    }
    final a = track[k - 1];
    final b = track[k];
    final span = cumulative[k] - cumulative[k - 1];
    final t = span <= 0
        ? 0.0
        : ((alongM - cumulative[k - 1]) / span).clamp(0.0, 1.0);
    return LatLng(a.lat + t * (b.lat - a.lat), a.lon + t * (b.lon - a.lon));
  }

  /// Turns a route the plan cannot route leg by leg into one it can,
  /// without changing the line: a round trip that came with only its start
  /// gets an end there too, and its line as one kept leg between them.
  /// Not an undo step of its own: the change it is made for is.
  void _anchorToLine() {
    final route = state.result;
    if (state.isRoutable || route == null || route.geometry.length < 2) {
      return;
    }
    final waypoints = anchorWaypoints(state.waypoints, route);
    final legs = keptLegs(route.geometry, const [0], turns: route.turns);
    state = state.copyWith(
      waypoints: normalizeWaypointKinds(waypoints),
      legs: legs,
      route: AsyncData<RouteResult?>(
        PlannedRoute.join(
          legs,
          name: route.name,
          lengthM: route.lengthM,
          ascentM: route.ascentM,
          descentM: route.descentM,
          turns: route.turns,
        ),
      ),
    );
  }

  /// Cuts the kept leg [leg] of [waypoints] and [legs] so that only the
  /// stretch from [fromM] to [toM] metres along it, [keptWindowM] wider on
  /// either side, is routed again: a point goes on the line where that
  /// stretch starts and one where it ends, unless it reaches the leg's end
  /// anyway, and the rest of the line stays as it is. Answers the index of
  /// the leg left to route, which the caller marks so.
  ///
  /// The stretch starts no earlier than [notBeforeM] along the leg, where a
  /// rider is: the part they have ridden is not routed again. Starting
  /// there, it starts exactly there, not at the next point of the line.
  int _openWindow(
    List<Waypoint> waypoints,
    List<RouteLeg?> legs,
    int leg,
    double fromM,
    double toM, {
    double? notBeforeM,
  }) {
    final line = legs[leg]!;
    var geometry = line.geometry;
    var turns = line.result.turns;
    var along = cumulativeDistancesMeters([for (final p in geometry) p.pos]);
    final from = notBeforeM == null
        ? fromM - keptWindowM
        : math.max(fromM - keptWindowM, notBeforeM);
    int? cut;
    if (from == notBeforeM && from > keptWindowMinPieceM && from < along.last) {
      var k = 1;
      while (k < geometry.length - 1 && along[k] < from) {
        k++;
      }
      if (along[k] > from) {
        final a = geometry[k - 1];
        final b = geometry[k];
        final t = (from - along[k - 1]) / (along[k] - along[k - 1]);
        final ele = a.ele == null || b.ele == null
            ? null
            : a.ele! + t * (b.ele! - a.ele!);
        geometry = [...geometry]
          ..insert(
            k,
            TrackPoint(
              LatLng(
                a.pos.lat + t * (b.pos.lat - a.pos.lat),
                a.pos.lon + t * (b.pos.lon - a.pos.lon),
              ),
              ele: ele,
            ),
          );
        turns = [for (final h in turns) h.pointIndex >= k ? h.shifted(1) : h];
        along = cumulativeDistancesMeters([for (final p in geometry) p.pos]);
      }
      cut = k;
    }
    final last = geometry.length - 1;
    var a = cut ?? 0;
    if (cut == null && from > keptWindowMinPieceM) {
      while (a < last && along[a] < from) {
        a++;
      }
    }
    var b = last;
    if (along.last - (toM + keptWindowM) > keptWindowMinPieceM) {
      while (b > 0 && along[b] > toM + keptWindowM) {
        b--;
      }
    }
    if (b <= a) return leg;
    final starts = <int>[0, if (a > 0) a, if (b < last) b];
    final pieces = keptLegs(geometry, starts, turns: turns);
    final window = a > 0 ? 1 : 0;
    legs.replaceRange(leg, leg + 1, [
      for (var i = 0; i < pieces.length; i++) i == window ? null : pieces[i],
    ]);
    waypoints.insertAll(leg + 1, [
      if (a > 0) Waypoint(pos: geometry[a].pos),
      if (b < last) Waypoint(pos: geometry[b].pos),
    ]);
    return leg + window;
  }

  /// Keeps the router off the stretch of the route on the map from [fromM]
  /// to [toM] metres along it: the stretch becomes an [AvoidArea], every
  /// leg that runs over it is routed again around it, and every leg routed
  /// from now on keeps off it too. One undo step.
  ///
  /// `false` when there is no such stretch to keep off, and nothing changed.
  bool avoidStretch(double fromM, double toM) {
    final route = state.result;
    if (route == null || !state.isRoutable) return false;
    final line = AvoidArea.cut(route.positions, fromM, toM);
    if (line.length < 2) return false;
    _pushUndo();
    final area = AvoidArea(line: line, fromKm: fromM / 1000, toKm: toM / 1000);
    state = state.copyWith(
      avoid: [...state.avoid, area],
      alternatives: const <RouteResult>[],
      legs: _legsOver(route, fromM, toM),
    );
    _scheduleRoute();
    return true;
  }

  /// Keeps the router off [area], a stretch cut from a route that may no
  /// longer be the one on the map (a stop added since, another bike): the
  /// area stays as it was cut, every leg of the route on the map that comes
  /// near it is routed again around it, and every leg routed from now on
  /// keeps off it too. One undo step.
  ///
  /// In a line the router did not draw only the stretch around the area is
  /// routed again ([_openWindow]); a round trip with only its start is
  /// anchored to its line first ([_anchorToLine]).
  ///
  /// `false` when there is no route on the map, and nothing changed.
  bool avoidArea(AvoidArea area) {
    if (!canChangeAlongRoute(state)) return false;
    _pushUndo();
    _anchorToLine();
    final route = state.result!;
    final waypoints = [...state.waypoints];
    final legs = [...state.planLegs];
    final near = _nearArea(route, legs.length, area);
    // From the last leg back, so a leg cut in pieces moves none still to do.
    for (var i = legs.length - 1; i >= 0; i--) {
      final reach = near[i];
      if (reach == null) continue;
      final leg = legs[i];
      if (leg != null && leg.kept) {
        final open = _openWindow(waypoints, legs, i, reach.$1, reach.$2);
        legs[open] = null;
      } else {
        legs[i] = null;
      }
    }
    state = state.copyWith(
      avoid: [...state.avoid, area],
      alternatives: const <RouteResult>[],
      waypoints: normalizeWaypointKinds(waypoints),
      legs: legs,
    );
    _scheduleRoute();
    return true;
  }

  /// Lets the router back onto every avoided stretch, routing each leg
  /// again. One undo step.
  void clearAvoided() {
    if (state.avoid.isEmpty) return;
    _pushUndo();
    state = state.copyWith(
      avoid: const <AvoidArea>[],
      alternatives: const <RouteResult>[],
      legs: List<RouteLeg?>.filled(state.planLegs.length, null),
    );
    _scheduleRoute();
  }

  /// For each of the [count] legs of [route], where along it (from, to, in
  /// metres) it comes within reach of one of [area]'s circles, or `null`
  /// where it does not; every leg whole when the route's legs are not known.
  List<(double, double)?> _nearArea(
    RouteResult route,
    int count,
    AvoidArea area,
  ) {
    if (route is! PlannedRoute || route.legStarts.length != count) {
      return List<(double, double)?>.filled(count, (0, double.infinity));
    }
    final track = route.positions;
    return [
      for (var i = 0; i < count; i++)
        () {
          final end = i + 1 < count ? route.legStarts[i + 1] : track.length - 1;
          final leg = track.sublist(route.legStarts[i], end + 1);
          if (leg.length < 2) return null;
          final cumulative = cumulativeDistancesMeters(leg);
          (double, double)? reach;
          for (final nogo in area.nogos) {
            final on = projectOnTrack(leg, nogo.center, cumulative: cumulative);
            if (on.distanceM > nogo.radiusM + avoidRadiusM) continue;
            reach = reach == null
                ? (on.alongM, on.alongM)
                : (
                    math.min(reach.$1, on.alongM),
                    math.max(reach.$2, on.alongM),
                  );
          }
          return reach;
        }(),
    ];
  }

  /// [PlannerState.planLegs] with every leg of [route] that runs between
  /// [fromM] and [toM] marked to be routed again; all of them when the
  /// route's legs are not known.
  List<RouteLeg?> _legsOver(RouteResult route, double fromM, double toM) {
    final legs = [...state.planLegs];
    if (route is! PlannedRoute || route.legStarts.length != legs.length) {
      return List<RouteLeg?>.filled(legs.length, null);
    }
    final cumulative = cumulativeDistancesMeters(route.positions);
    for (var i = 0; i < legs.length; i++) {
      final start = cumulative[route.legStarts[i]];
      final end = i + 1 < legs.length
          ? cumulative[route.legStarts[i + 1]]
          : cumulative.last;
      if (end >= fromM && start <= toM) legs[i] = null;
    }
    return legs;
  }

  /// Moves the waypoint at [index] (the map's drag gesture).
  void moveWaypoint(int index, LatLng pos) {
    if (index < 0 || index >= state.waypoints.length) return;
    _pushUndo();
    final closed = state.isClosedLoop;
    final next = [...state.waypoints];
    final legs = [...state.planLegs];
    // The label belonged to the place that was dropped, so it goes with it.
    next[index] = next[index].copyWith(pos: pos, name: null);
    _touch(legs, index);
    // A closed loop starts and ends at one place: moving that place moves
    // both ends, so the loop stays closed.
    if (closed && (index == 0 || index == next.length - 1)) {
      final other = index == 0 ? next.length - 1 : 0;
      next[other] = next[other].copyWith(pos: pos, name: null);
      _touch(legs, other);
    }
    _setWaypoints(next, legs);
  }

  /// Removes the waypoint at [index].
  void removeWaypoint(int index) {
    if (index < 0 || index >= state.waypoints.length) return;
    _pushUndo();
    _setWaypoints(
      [...state.waypoints]..removeAt(index),
      _legsWithout(state.planLegs, index),
    );
  }

  /// Adds a point beside the route: a place the route is not routed
  /// through, drawn with its kind's icon. The map's long press puts one
  /// here.
  void addPoi(
    LatLng pos, {
    String? name,
    PoiKind kind = PoiKind.generic,
    String? note,
  }) {
    _pushUndo();
    _setPois([
      ...state.pois,
      RoutePoi(
        pos: pos,
        name: name?.trim() ?? '',
        description: _orNull(note),
        kind: kind,
      ),
    ]);
  }

  /// Gives the point beside the route at [index] a name, a kind and a note,
  /// undoably. Nothing is routed again: a point the route does not pass
  /// through cannot change it.
  void setPoiDetails(
    int index, {
    String? name,
    PoiKind poiKind = PoiKind.generic,
    String? note,
  }) {
    if (index < 0 || index >= state.pois.length) return;
    _pushUndo();
    final next = [...state.pois];
    final poi = next[index];
    next[index] = RoutePoi(
      pos: poi.pos,
      name: name?.trim() ?? '',
      description: _orNull(note),
      kind: poiKind,
      sourceType: poi.sourceType,
    );
    _setPois(next);
  }

  /// Removes the point beside the route at [index].
  void removePoi(int index) {
    if (index < 0 || index >= state.pois.length) return;
    _pushUndo();
    _setPois([...state.pois]..removeAt(index));
  }

  /// Takes the waypoint at [index] off the route and leaves it beside it:
  /// the marker stays where it is as a place, and the route is drawn again
  /// without it.
  void movePointBeside(int index) {
    if (index < 0 || index >= state.waypoints.length) return;
    _pushUndo();
    final point = state.waypoints[index];
    final waypoints = [...state.waypoints]..removeAt(index);
    _setWaypoints(
      waypoints,
      _legsWithout(state.planLegs, index),
      pois: [
        ...state.pois,
        RoutePoi(
          pos: point.pos,
          name: point.name ?? '',
          description: point.note,
          // A turn is a cue of the route, so a point taken off it is just a
          // place.
          kind: point.poiKind == PoiKind.turn ? PoiKind.generic : point.poiKind,
          sourceType: point.sourceType,
        ),
      ],
    );
  }

  /// Puts the point beside the route at [index] on it: a via where the
  /// route comes past it, so the ride now goes through the place.
  void movePointOnRoute(int index) {
    if (index < 0 || index >= state.pois.length) return;
    _pushUndo();
    final poi = state.pois[index];
    final pois = [...state.pois]..removeAt(index);
    final at = viaIndexAlongTrack(
      track: state.result?.positions ?? const <LatLng>[],
      waypoints: state.waypoints,
      pos: poi.pos,
    );
    final to = at.clamp(0, state.waypoints.length);
    final legs = [...state.planLegs];
    if (state.waypoints.isEmpty) {
      // The first point: no leg yet.
    } else if (to == 0) {
      legs.insert(0, null);
    } else if (to == state.waypoints.length) {
      legs.add(null);
    } else {
      legs.replaceRange(to - 1, to, [null, null]);
    }
    final waypoints = [...state.waypoints]
      ..insert(
        to,
        Waypoint(
          pos: poi.pos,
          name: poi.name.isEmpty ? null : poi.name,
          poiKind: poi.kind,
          note: poi.description,
          sourceType: poi.sourceType,
        ),
      );
    _setWaypoints(waypoints, legs, pois: pois);
  }

  /// Gives the waypoint at [index] a name, a kind and a note, undoably.
  /// Details change nothing about the road, so nothing is routed again.
  ///
  /// A plan that is a saved route as stored gets the change written to the
  /// library at once: there is no Save to press for a route that has not
  /// changed shape, and details a rider typed and then lost were the
  /// complaint. Once the plan has been routed again the details wait for the
  /// next Save, with the new geometry.
  void setWaypointDetails(
    int index, {
    String? name,
    PoiKind poiKind = PoiKind.generic,
    String? note,
    TurnKind? turn,
  }) {
    if (index < 0 || index >= state.waypoints.length) return;
    _pushUndo();
    final next = [...state.waypoints];
    next[index] = next[index].copyWith(
      name: _orNull(name),
      poiKind: poiKind,
      note: _orNull(note),
      turn: poiKind == PoiKind.turn ? (turn ?? TurnKind.straight) : null,
    );
    state = state.copyWith(waypoints: next);
    final id = state.savedRouteId;
    if (id != null && state.routeIsSaved) {
      unawaited(ref.read(routeRepositoryProvider).setWaypoints(id, next));
    }
  }

  /// Swaps the waypoint at [index] with the one [offset] places away
  /// (-1: visit it earlier, +1: later), undoably.
  void swapWaypoint(int index, int offset) {
    final other = index + offset;
    final n = state.waypoints.length;
    if (index < 0 || index >= n || other < 0 || other >= n || offset == 0) {
      return;
    }
    _pushUndo();
    final next = [...state.waypoints];
    final tmp = next[index];
    next[index] = next[other];
    next[other] = tmp;
    final legs = [...state.planLegs];
    _touch(legs, index);
    _touch(legs, other);
    _setWaypoints(next, legs);
  }

  /// Replaces the whole plan with [waypoints], undoably.
  ///
  /// The assistant hands its resolved start, vias and destination over this
  /// way: one undo entry for the whole change rather than one per point, and
  /// a single routing request after the usual debounce.
  void setWaypoints(List<Waypoint> waypoints) {
    if (waypoints.isEmpty) {
      clear();
      return;
    }
    _pushUndo();
    // A new plan: the file the old one came from is no concern of it.
    state = state.copyWith(original: null);
    _setWaypoints(
      waypoints,
      List<RouteLeg?>.filled(
        waypoints.length < 2 ? 0 : waypoints.length - 1,
        null,
      ),
    );
  }

  /// Turns the plan into a loop by riding back to where it started.
  ///
  /// A copy of the first waypoint is appended, so the plan now ends where it
  /// began, and [differentWayBack] is remembered in the options: with it set,
  /// [_route] asks for the way out and the way home separately and keeps the
  /// second off the first one's roads.
  ///
  /// One undo entry, like every other edit: taking it back drops the closing
  /// waypoint, and the plan is an ordinary A to B again — which is why the
  /// stale option left behind does nothing.
  void closeLoop({required bool differentWayBack}) {
    if (state.waypoints.length < 2) return;
    if (state.isClosedLoop) {
      // Already a loop: only the way home is up for debate, and changing that
      // is not a change to the plan, so it gets no undo entry.
      if (state.options.differentWayBack == differentWayBack) return;
      state = state.copyWith(
        options: state.options.copyWith(differentWayBack: differentWayBack),
        alternatives: const <RouteResult>[],
        // The way home is the one leg that depends on it.
        legs: [...state.planLegs]..last = null,
      );
      _scheduleRoute();
      return;
    }
    _pushUndo();
    state = state.copyWith(
      options: state.options.copyWith(
        differentWayBack: differentWayBack,
        returnVariant: 0,
      ),
    );
    final first = state.waypoints.first;
    _setWaypoints(
      [
        ...state.waypoints,
        Waypoint(
          pos: first.pos,
          name: first.name,
          poiKind: first.poiKind,
          note: first.note,
        ),
      ],
      [...state.planLegs, null],
    );
  }

  /// Draws another way home for a closed loop.
  ///
  /// The ride out stays exactly as it is; only the return leg is asked for
  /// again, with the next of BRouter's alternatives. A variant that comes back
  /// as the same road is skipped, so every press really does change something
  /// — or, when the network offers nothing else, leaves the loop alone.
  ///
  /// Each press is one undo step.
  Future<void> anotherWayBack() async {
    if (!state.ridesBackAnotherWay) return;
    _pushUndo();
    final before = state.result;
    for (var tried = 0; tried <= RoutingOptions.maxAlternativeIdx; tried++) {
      final next =
          (state.options.returnVariant + 1) %
          (RoutingOptions.maxAlternativeIdx + 1);
      state = state.copyWith(
        options: state.options.copyWith(returnVariant: next),
        alternatives: const <RouteResult>[],
        legs: [...state.planLegs]..last = null,
      );
      await _routeNow();
      if (_disposed) return;
      final now = state.result;
      if (now == null || before == null || !_sameRoute(before, now)) return;
    }
  }

  /// Rides the route the other way round.
  ///
  /// A file's own line is ridden back to front as it is; a routed leg is
  /// routed again, since the way back is not always the way there.
  void reverse() {
    if (state.waypoints.length < 2) return;
    _pushUndo();
    _setWaypoints(state.waypoints.reversed.toList(), [
      for (final leg in state.planLegs.reversed)
        leg != null && leg.kept ? leg.reversedKept() : null,
    ]);
  }

  /// Throws the whole plan away, undoably: the waypoints and the points
  /// beside the route alike.
  void clear() {
    if (!state.hasPoints) return;
    _pushUndo();
    state = state.copyWith(original: null);
    _setWaypoints(
      const <Waypoint>[],
      const <RouteLeg?>[],
      pois: const <RoutePoi>[],
    );
  }

  /// Drops a route from Strava off the plan, with nothing to undo it by:
  /// what disconnecting Strava asks of every copy on the phone. A plan that
  /// is not Strava's stays as it is.
  void forgetStravaRoute() {
    if (state.savedRouteSource != RouteSource.strava) return;
    _debounce?.cancel();
    _pending?.cancel('Strava route forgotten');
    _pending = null;
    state = PlannerState(options: state.options);
  }

  /// Puts back the route as its file drew it: the file's line and markers,
  /// every leg kept, in one undoable step. The points beside the route stay
  /// as they are.
  void restoreOriginal() {
    final original = state.original;
    if (original == null) return;
    final legs = legsFromSaved(
      original.geometry,
      original.legs,
      turns: original.turns,
    );
    if (legs == null) return;
    _pushUndo();
    _debounce?.cancel();
    _pending?.cancel('original restored');
    _pending = null;
    state = state.copyWith(
      waypoints: normalizeWaypointKinds(original.waypoints),
      legs: legs,
      route: AsyncData<RouteResult?>(PlannedRoute.join(legs)),
      alternatives: const <RouteResult>[],
      loadedSurfaceStats: null,
      matchedSurface: null,
      error: null,
      routeIsSaved: false,
    );
    _matchSurface();
  }

  /// Takes back the last change, one step at a time.
  ///
  /// A step is put back as it was recorded, the route on the map included,
  /// rather than routed again between the restored points. The two are not
  /// the same thing: a route that came out of a file is the course its
  /// author drew, and asking the router for a line through the same points
  /// gives a slightly different one — which is what the rider saw when an
  /// undo quietly changed their imported ride. For a plan of our own the
  /// recorded route already answers the recorded points, so routing again
  /// would only be a wait for the same line.
  ///
  /// Anything in flight is dropped first, so a late answer to the edit
  /// being taken back cannot land on top of what was restored.
  void undo() {
    if (state.undoStack.isEmpty) return;
    final stack = [...state.undoStack];
    final previous = stack.removeLast();
    _debounce?.cancel();
    _pending?.cancel('undone');
    _pending = null;
    final profile = previous.profile;
    if (profile != null) unawaited(_rememberProfile(profile));
    state = state.copyWith(
      undoStack: stack,
      waypoints: normalizeWaypointKinds(previous.waypoints),
      pois: previous.pois,
      legs: previous.legs,
      original: previous.original,
      options: state.options.copyWith(
        differentWayBack: previous.differentWayBack,
        returnVariant: previous.returnVariant,
        profile: profile ?? state.options.profile,
      ),
      route: AsyncData<RouteResult?>(previous.result),
      loadedSurfaceStats: previous.loadedSurfaceStats,
      matchedSurface: null,
      // The variants belonged to the edit being taken back; the rider can
      // ask for them again against the plan that is back on screen.
      alternatives: const <RouteResult>[],
      error: null,
      routeIsSaved: previous.routeIsSaved,
      savedRouteId: previous.savedRouteId,
      savedRouteName: previous.savedRouteName,
      savedRouteSource: previous.savedRouteSource,
      avoid: previous.avoid,
    );
    // The one case with something left to do: a step recorded while its own
    // route was still on its way, so there is a plan but nothing to show
    // for it. An empty plan is not that case and stays empty.
    if (previous.result == null && state.isRoutable) {
      _scheduleRoute();
    } else {
      _matchSurface();
    }
  }

  /// Switches the routing profile, re-routes every leg with it and keeps
  /// the pick for the next start.
  ///
  /// Every leg, a file's own line included: the bike is what the choice
  /// means. With a route on the map the switch is a step of its own, so
  /// Undo puts the route back as it was, profile and all.
  void setProfile(RouteProfile profile) {
    if (state.options.profile == profile) return;
    if (state.isRoutable) {
      state = state.copyWith(
        undoStack: [
          ...state.undoStack,
          PlannerEdit.of(state, profile: state.options.profile),
        ],
      );
    }
    state = state.copyWith(
      options: state.options.copyWith(profile: profile, alternativeIdx: 0),
      alternatives: const <RouteResult>[],
      legs: List<RouteLeg?>.filled(state.planLegs.length, null),
    );
    unawaited(_rememberProfile(profile));
    _scheduleRoute();
  }

  /// The default is remembered by remembering nothing.
  Future<void> _rememberProfile(RouteProfile profile) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (profile == RouteProfile.trekking) {
      await prefs.remove(_prefsProfile);
    } else {
      await prefs.setString(_prefsProfile, profile.name);
    }
  }

  /// Shows alternative [idx] (`0`..`3`), using an already fetched one when
  /// [loadAlternatives] has run.
  void setAlternative(int idx) {
    final wanted = idx.clamp(0, RoutingOptions.maxAlternativeIdx);
    state = state.copyWith(
      options: state.options.copyWith(alternativeIdx: wanted),
    );
    if (wanted < state.alternatives.length) {
      _debounce?.cancel();
      _pending?.cancel('alternative switched');
      final chosen = state.alternatives[wanted];
      state = state.copyWith(
        route: AsyncData<RouteResult?>(chosen),
        legs: chosen is PlannedRoute
            ? chosen.legs
            : List<RouteLeg?>.filled(state.planLegs.length, null),
        loadedSurfaceStats: null,
        matchedSurface: null,
        error: null,
        routeIsSaved: false,
      );
      _matchSurface();
      return;
    }
    state = state.copyWith(
      legs: List<RouteLeg?>.filled(state.planLegs.length, null),
    );
    _scheduleRoute();
  }

  /// Fetches alternatives 0..3 from the router.
  ///
  /// They are never fetched by default. On the device all four come from one
  /// run of the engine per leg, for the time the fourth alone takes; from a
  /// server they are four requests per leg. Each is a whole route the router drew, so a plan with a file's own
  /// line in it loses that line to them; that is one undo step, and Undo
  /// brings the line back. Returns `false` when the server produced none.
  Future<bool> loadAlternatives() async {
    if (!state.isRoutable) return false;
    final backend = ref.read(routingBackendProvider);
    if (backend == null) {
      state = state.copyWith(error: noRoutingBackendError);
      return false;
    }
    _debounce?.cancel();
    _pending?.cancel('alternatives requested');
    final token = CancelToken();
    _pending = token;
    state = state.copyWith(loadingAlternatives: true, error: null);

    final results = <RouteResult>[];
    RoutingException? failure;
    try {
      for (final legs in await _routeAlternativeLegs(
        backend,
        waypoints: state.waypoints,
        legCount: state.planLegs.length,
        token: token,
      )) {
        results.add(PlannedRoute.join(legs));
      }
    } on RoutingException catch (e) {
      if (e.kind == RoutingErrorKind.cancelled) return false;
      failure = e;
    }
    if (_disposed || token.isCancelled) return false;
    _pending = null;

    if (results.isEmpty) {
      state = state.copyWith(loadingAlternatives: false, error: failure);
      return false;
    }
    final selected = state.options.alternativeIdx < results.length
        ? state.options.alternativeIdx
        : 0;
    if (state.hasKeptLegs) _pushUndo();
    final chosen = results[selected] as PlannedRoute;
    state = state.copyWith(
      alternatives: results,
      loadingAlternatives: false,
      options: state.options.copyWith(alternativeIdx: selected),
      route: AsyncData<RouteResult?>(chosen),
      legs: chosen.legs,
      loadedSurfaceStats: null,
      matchedSurface: null,
      error: null,
      routingSource: _sourceOf(backend),
      routeIsSaved: false,
    );
    _matchSurface();
    return true;
  }

  /// Puts a route from the library back on the map.
  ///
  /// Nothing is routed: the stored geometry is shown as it was saved, with
  /// the legs it was saved with, and only the user's next edit asks the
  /// router again, for the legs it touches.
  ///
  /// A route that was imported rather than planned, and never saved from
  /// the planner, opens with its ends and the named points on its track as
  /// waypoints (see [trackMarkers]), and the file's line between them as
  /// kept legs. A route of unknown legs — planned before legs were stored —
  /// has its next edit route the whole of it.
  void loadSavedRoute(SavedRoute saved) {
    _debounce?.cancel();
    _pending?.cancel('saved route loaded');
    final geometry = saved.geometry;
    final (waypoints, pois, legs) = _planOf(saved, geometry);
    final known = legs.isNotEmpty && legs.every((l) => l != null);
    final imported =
        saved.source != RouteSource.planned && saved.source != RouteSource.loop;
    state = PlannerState(
      waypoints: normalizeWaypointKinds(waypoints),
      pois: pois,
      legs: legs,
      // A file that names no bike rides with the one the rider rode last.
      options: saved.profileKnown
          ? saved.options
          : saved.options.copyWith(profile: state.options.profile),
      // A route imported before its original was kept takes the line it
      // has as that, which it is unless it was edited.
      original:
          saved.original ??
          (imported && known && legs.every((l) => l!.kept)
              ? RouteOriginal(
                  geometryBlob: saved.geometryBlob,
                  waypoints: normalizeWaypointKinds(waypoints),
                  legs: PlannedRoute.join(legs.cast<RouteLeg>()).savedLegs,
                  turns: saved.turns,
                )
              : null),
      route: AsyncData<RouteResult?>(
        known
            ? PlannedRoute.join(
                legs.cast<RouteLeg>(),
                name: saved.name,
                lengthM: saved.distanceM,
                ascentM: saved.ascentM,
                descentM: saved.descentM,
                turns: saved.turns,
              )
            : RouteResult(
                geometry: geometry,
                lengthM: saved.distanceM,
                ascentM: saved.ascentM,
                descentM: saved.descentM,
                messages: const [],
                raw: const <String, dynamic>{},
                turns: saved.turns,
                name: saved.name,
              ),
      ),
      loadedSurfaceStats: saved.surfaceStats,
      // A track the map could not follow before will not be followed now.
      matchedSurface: saved.surfaceUnavailable
          ? const AsyncData<TrackSurface>(TrackSurface.unmatched)
          : null,
      savedRouteId: saved.id,
      savedRouteName: saved.name,
      // A route edited from a Strava route before the source was kept
      // through edits still carries Strava's id: it is Strava's all the same.
      savedRouteSource: saved.fromStrava ? RouteSource.strava : saved.source,
      routeIsSaved: true,
    );
    if (!saved.surfaceUnavailable) _matchSurface();
  }

  /// The plan a saved route opens as: the points the route is routed
  /// through, the points beside it, and the legs between the former.
  ///
  /// Every point of interest the route carries becomes one or the other.
  /// A route that was planned here keeps its waypoints as they are and all
  /// its points stay beside the route; an imported one has the points on
  /// its track turned into waypoints by [trackMarkers], and only the rest
  /// stay beside it.
  static (List<Waypoint>, List<RoutePoi>, List<RouteLeg?>) _planOf(
    SavedRoute saved,
    List<TrackPoint> geometry,
  ) {
    final waypoints = saved.waypoints;
    final count = waypoints.length < 2 ? 0 : waypoints.length - 1;
    final stored = saved.legs;
    if (stored != null && stored.length == count) {
      final legs = legsFromSaved(geometry, stored, turns: saved.turns);
      if (legs != null) return (waypoints, saved.pois, legs);
    }
    final unknown = List<RouteLeg?>.filled(count, null);
    if (saved.source == RouteSource.planned ||
        saved.source == RouteSource.loop ||
        waypoints.length > 2 ||
        geometry.length < 2) {
      return (waypoints, saved.pois, unknown);
    }
    final track = geometry.map((p) => p.pos).toList(growable: false);
    final markers = trackMarkers(
      track: track,
      saved: waypoints,
      pois: saved.pois,
      turns: saved.turns,
    );
    return (
      [for (final m in markers) m.$2],
      besideTrackPois(track: track, pois: saved.pois),
      keptLegs(geometry, [
        for (final m in markers.take(markers.length - 1)) m.$1,
      ], turns: saved.turns),
    );
  }

  /// Puts an already computed route on the map.
  ///
  /// Nothing is routed: [result] is shown as it came back, with [waypoints] as
  /// the points it was computed from, so the user can look at it, save it to
  /// the library or edit it — the first edit re-routes as usual. The smart
  /// loop sheet hands its chosen candidate over this way.
  void loadComputedRoute({
    required RouteResult result,
    required List<Waypoint> waypoints,
    required RoutingOptions options,
  }) {
    _debounce?.cancel();
    _pending?.cancel('computed route loaded');
    _pending = null;
    state = PlannerState(
      waypoints: normalizeWaypointKinds(waypoints),
      options: options,
      // Drawn as one route, so not known leg by leg: the first edit routes
      // the whole of it, as it always did.
      legs: List<RouteLeg?>.filled(
        waypoints.length < 2 ? 0 : waypoints.length - 1,
        null,
      ),
      route: AsyncData<RouteResult?>(result),
    );
    _matchSurface();
  }

  /// Remembers which library row the plan belongs to after a save.
  void markSaved(String id, String name) {
    state = state.copyWith(
      savedRouteId: id,
      savedRouteName: name,
      routeIsSaved: true,
    );
  }

  /// Clears [PlannerState.error] once the screen has shown it.
  void clearError() {
    if (state.error == null) return;
    state = state.copyWith(error: null);
  }

  void _pushUndo() {
    state = state.copyWith(
      undoStack: [...state.undoStack, PlannerEdit.of(state)],
    );
  }

  void _setWaypoints(
    List<Waypoint> waypoints,
    List<RouteLeg?> legs, {
    List<RoutePoi>? pois,
  }) {
    final empty = waypoints.isEmpty && (pois ?? state.pois).isEmpty;
    state = state.copyWith(
      waypoints: normalizeWaypointKinds(waypoints),
      legs: legs,
      pois: pois ?? state.pois,
      alternatives: const <RouteResult>[],
      savedRouteId: empty ? null : state.savedRouteId,
      savedRouteName: empty ? null : state.savedRouteName,
      savedRouteSource: empty ? null : state.savedRouteSource,
      // Nothing left to keep off.
      avoid: empty ? const <AvoidArea>[] : state.avoid,
    );
    _scheduleRoute();
  }

  /// The points beside the route, changed without routing again: the road
  /// does not depend on them.
  ///
  /// As with a waypoint's details, a plan that is a saved route as stored
  /// gets the change written to the library at once, so a place the rider
  /// marked is not lost for want of a Save.
  void _setPois(List<RoutePoi> pois) {
    state = state.copyWith(pois: pois);
    final id = state.savedRouteId;
    if (id != null && state.routeIsSaved) {
      unawaited(ref.read(routeRepositoryProvider).setPois(id, pois));
    }
  }

  /// Marks the legs on either side of the waypoint at [index] in [legs] to
  /// be routed again.
  static void _touch(List<RouteLeg?> legs, int index) {
    if (index > 0 && index - 1 < legs.length) legs[index - 1] = null;
    if (index >= 0 && index < legs.length) legs[index] = null;
  }

  /// [legs] once the waypoint at [index] is gone: an end takes its leg
  /// with it, and a point between two legs leaves one leg in their place.
  /// Two of a file's own lines that met there stay the file's line; any
  /// other pair is routed again as one.
  static List<RouteLeg?> _legsWithout(List<RouteLeg?> legs, int index) {
    if (legs.length <= 1) return const <RouteLeg?>[];
    final next = [...legs];
    if (index == 0) return next..removeAt(0);
    if (index >= legs.length) return next..removeLast();
    final a = legs[index - 1];
    final b = legs[index];
    final merged = a != null && b != null && a.kept && b.kept
        ? RouteLeg.joinKept(a, b)
        : null;
    return next..replaceRange(index - 1, index + 1, [merged]);
  }

  /// A field the rider left blank, or filled only with spaces, is none.
  static String? _orNull(String? text) {
    final trimmed = text?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  void _scheduleRoute() {
    _debounce?.cancel();
    _pending?.cancel('superseded');
    _pending = null;
    if (!state.isRoutable) {
      state = state.copyWith(
        route: const AsyncData<RouteResult?>(null),
        loadedSurfaceStats: null,
        matchedSurface: null,
        error: null,
        routeIsSaved: false,
      );
      return;
    }
    if (_joinIfDrawn()) return;
    state = state.copyWith(
      route: const AsyncLoading<RouteResult?>(),
      matchedSurface: null,
      error: null,
      routeIsSaved: false,
    );
    _debounce = Timer(plannerDebounce, () => unawaited(_route()));
  }

  /// Routes straight away instead of after the debounce, and waits for it.
  Future<void> _routeNow() async {
    _debounce?.cancel();
    _pending?.cancel('superseded');
    _pending = null;
    if (!state.isRoutable) return;
    if (_joinIfDrawn()) return;
    state = state.copyWith(
      route: const AsyncLoading<RouteResult?>(),
      matchedSurface: null,
      error: null,
      routeIsSaved: false,
    );
    await _route();
  }

  /// Settles the legs before a route: a loop that rides home another way
  /// routes its way home again whenever the way out changed, since that is
  /// what the way home keeps off. When no leg is left to route — an edit
  /// that only took a leg away, or joined two of a file's lines — the route
  /// is put together at once and `true` returned.
  bool _joinIfDrawn() {
    final legs = [...state.planLegs];
    if (state.ridesBackAnotherWay &&
        legs.take(legs.length - 1).any((l) => l == null)) {
      legs.last = null;
    }
    if (legs.any((l) => l == null)) {
      state = state.copyWith(legs: legs);
      return false;
    }
    state = state.copyWith(
      legs: legs,
      route: AsyncData<RouteResult?>(PlannedRoute.join(legs.cast<RouteLeg>())),
      loadedSurfaceStats: null,
      matchedSurface: null,
      error: null,
      routeIsSaved: false,
    );
    _matchSurface();
    return true;
  }

  /// Starts matching the shown route against the routing tiles when the
  /// router's own figures do not cover all of it, so the Surface section
  /// never shows figures for part of a route as if they were the whole.
  void _matchSurface() {
    final result = state.result;
    if (result == null || state.surfaceStats != null) return;
    if (state.matchedSurface != null) return;
    state = state.copyWith(matchedSurface: const AsyncLoading<TrackSurface>());
    unawaited(_runMatch(result));
  }

  Future<void> _runMatch(RouteResult result) async {
    AsyncValue<TrackSurface> outcome;
    try {
      outcome = AsyncData<TrackSurface>(
        await ref
            .read(trackSurfaceServiceProvider)
            .match(points: result.geometry, distanceM: result.lengthM),
      );
    } catch (e, st) {
      outcome = AsyncError<TrackSurface>(e, st);
    }
    // A route that changed meanwhile has its own matching, or none.
    if (_disposed || !identical(state.result, result)) return;
    state = state.copyWith(
      matchedSurface: outcome,
      loadedSurfaceStats: outcome.value?.stats,
    );
  }

  /// The weekly look at the mirror for rebuilt tiles, hung on the start of
  /// a route so a phone that never restarts still gets it. Nothing about
  /// routing may depend on it, so it can neither fail nor delay the route.
  Future<void> _checkTileUpdates() async {
    try {
      await ref.read(tileUpdateCheckerProvider).checkIfDue();
    } on Object {
      // The checker logs its own failures; a missing collaborator (as in a
      // test container) is simply no check.
    }
  }

  /// Whether two results are the same ride, near enough.
  ///
  /// Length plus the first and last few points: a different alternative that
  /// happens to follow the same roads matches on all of them, and comparing
  /// whole geometries to find that out would be wasteful.
  static bool _sameRoute(RouteResult a, RouteResult b) {
    if ((a.lengthM - b.lengthM).abs() > 1) return false;
    final x = a.geometry;
    final y = b.geometry;
    if (x.length != y.length) return false;
    for (var i = 0; i < 3; i++) {
      if (i >= x.length) break;
      if (x[i].pos != y[i].pos) return false;
      if (x[x.length - 1 - i].pos != y[y.length - 1 - i].pos) return false;
    }
    return true;
  }

  Future<void> _route() async {
    unawaited(_checkTileUpdates());
    final backend = ref.read(routingBackendProvider);
    if (backend == null) {
      state = state.copyWith(
        route: const AsyncData<RouteResult?>(null),
        error: noRoutingBackendError,
      );
      return;
    }
    final token = CancelToken();
    _pending = token;
    try {
      final legs = await _routeLegs(
        backend,
        waypoints: state.waypoints,
        legs: state.planLegs,
        token: token,
        alternativeIdx: state.options.alternativeIdx,
      );
      if (_disposed || token.isCancelled) return;
      state = state.copyWith(
        route: AsyncData<RouteResult?>(PlannedRoute.join(legs)),
        legs: legs,
        loadedSurfaceStats: null,
        matchedSurface: null,
        error: null,
        routingSource: _sourceOf(backend),
      );
      _matchSurface();
    } on RoutingException catch (e, st) {
      if (_disposed ||
          token.isCancelled ||
          e.kind == RoutingErrorKind.cancelled) {
        return;
      }
      state = state.copyWith(
        route: AsyncError<RouteResult?>(e, st),
        error: e,
        routingSource: null,
      );
    } catch (e, st) {
      if (_disposed || token.isCancelled) return;
      state = state.copyWith(route: AsyncError<RouteResult?>(e, st), error: e);
    } finally {
      if (identical(_pending, token)) _pending = null;
    }
  }

  /// Routes every leg of [legs] that is `null`, from waypoint i to i + 1 of
  /// [waypoints], and returns the legs with them filled in.
  ///
  /// One request per leg, a few at a time, all on [token]. A failing leg
  /// fails the lot; when several lack routing tiles, the error names every
  /// tile any of them lacks, so one download banner covers the route.
  ///
  /// The way home of a loop that rides back another way is routed last,
  /// through [routeWayBack], off the roads of the way out.
  Future<List<RouteLeg>> _routeLegs(
    RoutingBackend backend, {
    required List<Waypoint> waypoints,
    required List<RouteLeg?> legs,
    required CancelToken token,
    required int alternativeIdx,
  }) async {
    final out = [...legs];
    final wayBack = state.ridesBackAnotherWay;
    final returnVariant = state.options.returnVariant;
    final profile = state.options.profile.engineName;
    final nogos = state.nogos;
    final last = legs.length - 1;
    RouteQuery query(int i, int alternative) => RouteQuery(
      points: [waypoints[i].pos, waypoints[i + 1].pos],
      profile: profile,
      alternativeIdx: alternative,
      nogos: nogos,
    );

    final todo = <int>[
      for (var i = 0; i < out.length; i++)
        if (out[i] == null && !(wayBack && i == last)) i,
    ];
    final failures = <RoutingException>[];
    for (var from = 0; from < todo.length; from += _legsAtOnce) {
      final batch = todo.sublist(
        from,
        from + _legsAtOnce < todo.length ? from + _legsAtOnce : todo.length,
      );
      await Future.wait([
        for (final i in batch)
          backend
              .route(query(i, alternativeIdx), cancel: token)
              .then<void>(
                (result) => out[i] = RouteLeg.routed(result),
                onError: (Object e, StackTrace st) {
                  if (e is! RoutingException) Error.throwWithStackTrace(e, st);
                  failures.add(e);
                },
              ),
      ]);
      if (token.isCancelled) throw token.toException();
      if (failures.isNotEmpty) throw _oneFailure(failures);
    }
    if (wayBack && out[last] == null) {
      final outbound = PlannedRoute.join(
        out.take(last).cast<RouteLeg>().toList(),
      );
      out[last] = RouteLeg.routed(
        await routeWayBack(
          backend,
          outbound: outbound.positions,
          back: query(last, returnVariant),
          cancel: token,
        ),
      );
    }
    return out.cast<RouteLeg>();
  }

  /// The legs of alternatives 0..[RoutingOptions.maxAlternativeIdx]: every
  /// leg's alternatives in one go ([routeAlternatives]), alternative `a`
  /// made of each leg's `a`, as many as every leg has. The way home of a
  /// loop that rides back another way is routed per alternative, off the
  /// roads of that alternative's way out, as [_routeLegs] does.
  ///
  /// Throws when a leg has no route at all, as [_routeLegs] does.
  Future<List<List<RouteLeg>>> _routeAlternativeLegs(
    RoutingBackend backend, {
    required List<Waypoint> waypoints,
    required int legCount,
    required CancelToken token,
  }) async {
    final wayBack = state.ridesBackAnotherWay;
    final returnVariant = state.options.returnVariant;
    final profile = state.options.profile.engineName;
    final nogos = state.nogos;
    final last = legCount - 1;
    RouteQuery query(int i, int alternative) => RouteQuery(
      points: [waypoints[i].pos, waypoints[i + 1].pos],
      profile: profile,
      alternativeIdx: alternative,
      nogos: nogos,
    );

    final routed = wayBack ? last : legCount;
    final perLeg = List<List<RouteResult>>.filled(routed, const []);
    final failures = <RoutingException>[];
    for (var from = 0; from < routed; from += _legsAtOnce) {
      await Future.wait([
        for (var i = from; i < math.min(from + _legsAtOnce, routed); i++)
          routeAlternatives(
            backend,
            query(i, 0),
            count: RoutingOptions.maxAlternativeIdx + 1,
            cancel: token,
          ).then<void>(
            (results) => perLeg[i] = results,
            onError: (Object e, StackTrace st) {
              if (e is! RoutingException) Error.throwWithStackTrace(e, st);
              failures.add(e);
            },
          ),
      ]);
      if (token.isCancelled) throw token.toException();
      if (failures.isNotEmpty) throw _oneFailure(failures);
    }

    final count = perLeg.isEmpty
        ? RoutingOptions.maxAlternativeIdx + 1
        : perLeg.map((r) => r.length).reduce(math.min);
    final out = <List<RouteLeg>>[];
    for (var a = 0; a < count; a++) {
      final legs = [for (final r in perLeg) RouteLeg.routed(r[a])];
      if (wayBack) {
        final outbound = PlannedRoute.join(legs);
        try {
          legs.add(
            RouteLeg.routed(
              await routeWayBack(
                backend,
                outbound: outbound.positions,
                back: query(last, returnVariant),
                cancel: token,
              ),
            ),
          );
        } on RoutingException catch (e) {
          // As one request per alternative did: the first alternative's
          // failure is the plan's, a later one's ends the list.
          if (a == 0 || e.kind == RoutingErrorKind.cancelled) rethrow;
          break;
        }
      }
      out.add(legs);
    }
    return out;
  }

  /// The failure a route of several legs reports: a cancellation as that,
  /// missing tiles as one list of every tile missing, anything else as the
  /// first failure.
  static RoutingException _oneFailure(List<RoutingException> failures) {
    for (final f in failures) {
      if (f.kind == RoutingErrorKind.cancelled) return f;
    }
    final missing = failures
        .where((f) => f.kind == RoutingErrorKind.missingTiles)
        .toList();
    if (missing.isEmpty) return failures.first;
    if (missing.length == 1) return missing.single;
    return RoutingException(
      kind: RoutingErrorKind.missingTiles,
      message: missing.first.message,
      missingTiles: <TileName>{for (final f in missing) ...f.missingTiles}
          .toList(),
    );
  }

  /// Where a route came from, for the planner's "on device"/"server" chip.
  /// Only the composite backend knows; anything else stays silent.
  static RoutingSource? _sourceOf(RoutingBackend backend) =>
      backend is CompositeRoutingBackend ? backend.lastSource : null;
}
