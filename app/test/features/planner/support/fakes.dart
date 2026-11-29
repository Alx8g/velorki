import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show EdgeInsets, Offset;
import 'package:velorki/features/map/domain/cycle_map.dart';
import 'package:velorki/features/map/domain/map_controller.dart';
import 'package:velorki/features/map/domain/weather_map.dart';
import 'package:velorki/features/map/domain/wind_field.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

/// One call recorded by [TestMapController].
class MapCall {
  /// Records a call to [method] with [arguments].
  const MapCall(this.method, [this.arguments = const <Object?>[]]);

  /// The method name, e.g. `setRouteLine`.
  final String method;

  /// The positional arguments as they came in.
  final List<Object?> arguments;

  @override
  String toString() => '$method($arguments)';
}

/// A [MapController] that records instead of rendering.
///
/// Deliberately written here rather than reusing the map feature's own fake:
/// the planner tests must not depend on that feature's internals.
class TestMapController implements MapController {
  /// What [isReady] answers; a test flips it to play a map still loading.
  bool ready = true;

  @override
  bool get isReady => ready;

  /// Every call, in order.
  final List<MapCall> calls = <MapCall>[];

  /// The last waypoints pushed.
  List<MapWaypoint> waypoints = const <MapWaypoint>[];

  /// The last points of interest pushed.
  List<MapPoi> pois = const <MapPoi>[];

  /// The last turn markers pushed.
  List<MapTurnMarker> turnMarkers = const <MapTurnMarker>[];

  @override
  void Function(int index)? onPoiTapped;

  @override
  void Function(int index)? onTurnTapped;

  /// The route lines currently on the map, by id.
  final Map<String, List<LatLng>> lines = <String, List<LatLng>>{};

  /// The style each line was drawn with.
  final Map<String, RouteLineStyle> styles = <String, RouteLineStyle>{};

  /// The last bounds [fitBounds] was asked for.
  BoundingBox? fittedBounds;

  /// The segments of the last [setTrackSegments] call.
  List<TrackSegment> trackSegments = const <TrackSegment>[];

  /// The plain track as [setTrackLine] and [appendTrackLine] have built it.
  List<LatLng> trackLine = const <LatLng>[];

  /// The last camera target.
  LatLng? movedTo;

  /// How many fingers came down on the map view, all told.
  int touches = 0;

  /// The most fingers on the map view at once: two for a pinch.
  int mostFingers = 0;

  /// How far the fingers on the map view moved, all told: what the native
  /// map would have panned or zoomed by.
  Offset dragged = Offset.zero;

  /// Whether a finger let go where it came down is a tap on the map, as
  /// the native view reports one, at [positionAt].
  bool tapsAreTaps = false;

  /// Where on the earth a point of the map view lies, for a tap: a small
  /// patch of Bavaria, a hundred-thousandth of a degree a point.
  LatLng positionAt(Offset point) =>
      LatLng(48.05 - point.dy * 1e-5, 11 + point.dx * 1e-5);

  @override
  LatLng? center;

  @override
  double? zoom;

  @override
  double? bearing;

  @override
  BoundingBox? visibleBounds;

  @override
  ValueChanged<LatLng>? onTap;

  @override
  ValueChanged<LatLng>? onLongPress;

  @override
  void Function(int index, LatLng position)? onWaypointDragged;

  @override
  void Function(int index)? onWaypointTapped;

  @override
  VoidCallback? onCameraIdle;

  /// The stops last pushed. Kept out of [calls]: the planner tests count
  /// what the plan draws, and the stops are not the plan's.
  List<MapPoi> stops = const <MapPoi>[];

  @override
  void Function(int index)? onStopTapped;

  /// The listeners [addCameraIdleListener] added.
  final List<VoidCallback> cameraIdleListeners = <VoidCallback>[];

  @override
  void addCameraIdleListener(VoidCallback listener) =>
      cameraIdleListeners.add(listener);

  @override
  void removeCameraIdleListener(VoidCallback listener) =>
      cameraIdleListeners.remove(listener);

  @override
  Future<void> setStops(
    List<MapPoi> stops, {
    List<String> groups = const <String>[],
  }) async {
    this.stops = stops;
  }

  @override
  Future<void> moveTo(
    LatLng center, {
    double? zoom,
    double? bearing,
    bool animate = true,
    Duration? duration,
    EdgeInsets padding = EdgeInsets.zero,
  }) async {
    movedTo = center;
    movedPadding = padding;
    this.center = center;
    if (zoom != null) this.zoom = zoom;
    if (bearing != null) this.bearing = bearing;
    calls.add(
      MapCall('moveTo', [center, zoom, bearing, duration, animate, padding]),
    );
  }

  /// The padding the last [moveTo] was asked to centre inside.
  EdgeInsets? movedPadding;

  /// The padding the last [fitBounds] was asked for.
  EdgeInsets? fittedPadding;

  @override
  Future<void> fitBounds(
    BoundingBox bounds, {
    EdgeInsets padding = const EdgeInsets.all(48),
  }) async {
    fittedBounds = bounds;
    fittedPadding = padding;
    calls.add(MapCall('fitBounds', [bounds, padding]));
  }

  @override
  Future<void> setRouteLine(
    String id,
    List<LatLng> points, {
    RouteLineStyle style = RouteLineStyle.main,
  }) async {
    lines[id] = points;
    styles[id] = style;
    calls.add(MapCall('setRouteLine', [id, points, style]));
  }

  @override
  Future<void> removeRouteLine(String id) async {
    lines.remove(id);
    styles.remove(id);
    calls.add(MapCall('removeRouteLine', [id]));
  }

  @override
  Future<void> clearRouteLines() async {
    lines.clear();
    styles.clear();
    calls.add(const MapCall('clearRouteLines'));
  }

  @override
  Future<void> setPois(List<MapPoi> pois) async {
    this.pois = pois;
    calls.add(MapCall('setPois', [pois]));
  }

  @override
  Future<void> setTurnMarkers(List<MapTurnMarker> turns) async {
    turnMarkers = turns;
    calls.add(MapCall('setTurnMarkers', [turns]));
  }

  @override
  Future<void> setWaypoints(List<MapWaypoint> waypoints) async {
    this.waypoints = waypoints;
    calls.add(MapCall('setWaypoints', [waypoints]));
  }

  @override
  Future<void> setTrackLine(List<LatLng> points) async {
    trackSegments = const <TrackSegment>[];
    trackLine = List<LatLng>.of(points);
    calls.add(MapCall('setTrackLine', [points]));
  }

  @override
  Future<void> appendTrackLine(List<LatLng> points) async {
    if (points.isEmpty) return;
    trackSegments = const <TrackSegment>[];
    trackLine = <LatLng>[...trackLine, ...points];
    calls.add(MapCall('appendTrackLine', [points]));
  }

  @override
  Future<void> setTrackSegments(List<TrackSegment> segments) async {
    trackSegments = segments;
    trackLine = const <LatLng>[];
    calls.add(MapCall('setTrackSegments', [segments]));
  }

  @override
  Future<void> setRouteWind(List<WindSegment> segments) async {
    calls.add(MapCall('setRouteWind', [segments]));
  }

  @override
  Future<void> clearRouteWind() async {
    calls.add(const MapCall('clearRouteWind', []));
  }

  @override
  Future<void> setRouteColours(List<ColouredSegment> segments) async {
    calls.add(MapCall('setRouteColours', [segments]));
  }

  @override
  Future<void> clearRouteColours() async {
    calls.add(const MapCall('clearRouteColours', []));
  }

  @override
  Future<void> setPosition(
    LatLng? position, {
    double? accuracyM,
    double? headingDeg,
    double? speedMps,
    bool headingFromCompass = false,
    bool minimal = false,
  }) async {
    calls.add(
      MapCall('setPosition', [
        position,
        headingDeg,
        speedMps,
        headingFromCompass,
        minimal,
      ]),
    );
  }

  /// The searched place shown, if any.
  LatLng? searchPin;

  /// The label of [searchPin], if any.
  String? searchPinLabel;

  @override
  Future<void> setSearchPin(LatLng? position, {String? label}) async {
    searchPin = position;
    searchPinLabel = position == null ? null : label;
  }

  /// The rider dot shown, if any.
  LatLng? routeCursor;

  /// Every [setRouteCursor] call, in order.
  final List<LatLng?> routeCursorCalls = <LatLng?>[];

  @override
  Future<void> setRouteCursor(LatLng? position) async {
    routeCursor = position;
    routeCursorCalls.add(position);
  }

  @override
  Future<void> setCyclosmOverlay(bool visible) async {
    calls.add(MapCall('setCyclosmOverlay', [visible]));
  }

  @override
  Future<void> setCycleMap(String? path) async {
    calls.add(MapCall('setCycleMap', [path]));
  }

  @override
  Future<void> setCycleMapParts(Set<CycleMapPart> parts) async {
    calls.add(MapCall('setCycleMapParts', [parts]));
  }

  @override
  Future<void> setWeatherLayers(List<WeatherLayer> layers) async {
    calls.add(MapCall('setWeatherLayers', [layers]));
  }

  @override
  Future<void> setWindArrows(WindArrows? arrows) async {
    calls.add(MapCall('setWindArrows', [arrows]));
  }
}

/// A [RoutingBackend] that answers from a script instead of the network.
class FakeRoutingBackend implements RoutingBackend {
  /// Creates a backend that answers every query with [result].
  FakeRoutingBackend({
    RouteResult? result,
    this.error,
    this.delay = Duration.zero,
  }) : result = result ?? syntheticRoute();

  /// The answer for queries without a per-alternative override.
  RouteResult result;

  /// Answers per `alternativeIdx`, for the alternatives tests.
  final Map<int, RouteResult?> byAlternative = <int, RouteResult?>{};

  /// When set, every query throws this instead of answering.
  RoutingException? error;

  /// How long an answer takes.
  Duration delay;

  /// Every query that arrived, in order.
  final List<RouteQuery> queries = <RouteQuery>[];

  /// The tokens handed in, so a test can assert a request was cancelled.
  final List<CancelToken> tokens = <CancelToken>[];

  /// How often [route] was called.
  int get callCount => queries.length;

  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async {
    queries.add(q);
    if (cancel != null) tokens.add(cancel);
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (cancel != null && cancel.isCancelled) throw cancel.toException();
    final failure = error;
    if (failure != null) throw failure;
    if (byAlternative.containsKey(q.alternativeIdx)) {
      final alternative = byAlternative[q.alternativeIdx];
      if (alternative == null) {
        throw const RoutingException(
          kind: RoutingErrorKind.noRoute,
          message: 'no such alternative',
        );
      }
      return alternative;
    }
    return result;
  }
}

/// A [FakeRoutingBackend] that also serves all alternatives of a leg in one
/// request, as the on-device router does.
class FakeAlternativesBackend extends FakeRoutingBackend
    implements AlternativesRoutingBackend {
  /// How many alternatives a leg starting at a position has; four where not
  /// set.
  final Map<LatLng, int> found = <LatLng, int>{};

  /// Every alternatives request that arrived, in order.
  final List<RouteQuery> alternativeQueries = <RouteQuery>[];

  /// The route the fake gives alternative [index] of the leg [from] -> [to]:
  /// its own length, so a test can tell which leg and alternative it is.
  static RouteResult routeFor(LatLng from, LatLng to, int index) =>
      syntheticRoute(
        lengthM: 1000.0 * (index + 1) + from.lat,
        startLat: from.lat,
        startLon: from.lon,
      );

  @override
  Future<List<RouteResult>> routeAlternatives(
    RouteQuery q, {
    int count = 4,
    CancelToken? cancel,
  }) async {
    alternativeQueries.add(q);
    if (cancel != null && cancel.isCancelled) throw cancel.toException();
    final failure = error;
    if (failure != null) throw failure;
    final n = math.min(count, found[q.points.first] ?? 4);
    return [
      for (var i = 0; i < n; i++) routeFor(q.points.first, q.points.last, i),
    ];
  }
}

/// A [RoutingBackend] whose answer depends on the alternative asked for.
///
/// The plain fake answers every query with the same route, which is exactly
/// what "another way back" must treat as "nothing changed"; this one gives
/// each alternative its own road so a test can tell the variants apart.
///
/// [sameAs] maps an alternative index onto the one it is identical to.
class VariedRoutingBackend extends FakeRoutingBackend {
  /// Creates the backend.
  VariedRoutingBackend({this.sameAs = const <int, int>{}});

  /// Which alternatives draw the same road as which other.
  final Map<int, int> sameAs;

  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async {
    await super.route(q, cancel: cancel);
    final idx = sameAs[q.alternativeIdx] ?? q.alternativeIdx;
    return syntheticRoute(lengthM: 10000 + idx * 1000, startLat: 48.0 + idx);
  }
}

/// A small route with elevations and two tagged segments.
RouteResult syntheticRoute({
  double lengthM = 10000,
  double ascentM = 120,
  double descentM = 80,
  int points = 5,
  double startLat = 48.0,
  double startLon = 11.0,
  bool withMessages = true,
  List<TurnHint> turns = const <TurnHint>[],
}) {
  final geometry = List<TrackPoint>.generate(
    points,
    (i) => TrackPoint(
      LatLng(startLat + i * 0.01, startLon + i * 0.01),
      ele: 500 + i * 10.0,
    ),
    growable: false,
  );
  return RouteResult(
    geometry: geometry,
    lengthM: lengthM,
    ascentM: ascentM,
    descentM: descentM,
    messages: withMessages
        ? <SegmentMessage>[
            syntheticMessage(LatLng(startLat, startLon), lengthM * 0.6, const {
              'highway': 'residential',
              'surface': 'asphalt',
            }),
            syntheticMessage(
              LatLng(startLat + 0.02, startLon + 0.02),
              lengthM * 0.4,
              const {'highway': 'track', 'surface': 'gravel'},
            ),
          ]
        : const <SegmentMessage>[],
    raw: const <String, dynamic>{},
    turns: turns,
  );
}

/// One row of a synthetic `messages` table.
SegmentMessage syntheticMessage(
  LatLng position,
  double distanceM,
  Map<String, String> wayTags,
) => SegmentMessage(
  position: position,
  elevationM: 500,
  distanceM: distanceM,
  costPerKm: 1000,
  elevCost: 0,
  turnCost: 0,
  nodeCost: 0,
  initialCost: 0,
  wayTags: wayTags,
  nodeTags: const <String, String>{},
  timeS: 600,
  energyJ: 0,
);

/// A [RoutingBackend] that draws each query as a line through its points,
/// with a point halfway along every stretch, so a test can tell the legs of
/// a plan apart and join them up.
///
/// Every answer carries a `messages` table, like the router's.
class LineRoutingBackend extends FakeRoutingBackend {
  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async {
    await super.route(q, cancel: cancel);
    final geometry = <TrackPoint>[];
    for (var i = 0; i < q.points.length; i++) {
      final p = q.points[i];
      if (i > 0) {
        final a = q.points[i - 1];
        geometry.add(
          TrackPoint(LatLng((a.lat + p.lat) / 2, (a.lon + p.lon) / 2)),
        );
      }
      geometry.add(TrackPoint(p));
    }
    final lengthM = polylineLengthMeters(q.points);
    return RouteResult(
      geometry: geometry,
      lengthM: lengthM,
      ascentM: 10,
      descentM: 5,
      messages: <SegmentMessage>[
        syntheticMessage(q.points.last, lengthM, const {
          'highway': 'residential',
          'surface': 'asphalt',
        }),
      ],
      raw: const <String, dynamic>{},
    );
  }
}
