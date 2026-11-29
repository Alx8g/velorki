import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:velorki_geo/velorki_geo.dart';

import '../domain/cycle_map.dart';
import '../domain/map_controller.dart';
import '../domain/weather_map.dart';
import '../domain/wind_field.dart';

/// One recorded [MapController.moveTo] call.
@immutable
class RecordedCameraMove {
  const RecordedCameraMove({
    required this.center,
    required this.zoom,
    required this.animate,
    this.bearing,
    this.duration,
    this.padding = EdgeInsets.zero,
  });

  final LatLng center;
  final double? zoom;

  /// The insets the move was asked to centre inside.
  final EdgeInsets padding;

  /// The bearing asked for, `null` when the move left the map turned as it
  /// was.
  final double? bearing;
  final bool animate;

  /// How long the move was asked to take, `null` for the platform default.
  final Duration? duration;

  @override
  bool operator ==(Object other) =>
      other is RecordedCameraMove &&
      other.center == center &&
      other.zoom == zoom &&
      other.bearing == bearing &&
      other.animate == animate &&
      other.duration == duration &&
      other.padding == padding;

  @override
  int get hashCode =>
      Object.hash(center, zoom, bearing, animate, duration, padding);

  @override
  String toString() =>
      'RecordedCameraMove($center, zoom: $zoom, bearing: $bearing, '
      'animate: $animate, duration: $duration)';
}

/// One recorded [MapController.fitBounds] call.
@immutable
class RecordedFitBounds {
  const RecordedFitBounds({required this.bounds, required this.padding});

  final BoundingBox bounds;
  final EdgeInsets padding;

  @override
  bool operator ==(Object other) =>
      other is RecordedFitBounds &&
      other.bounds == bounds &&
      other.padding == padding;

  @override
  int get hashCode => Object.hash(bounds, padding);

  @override
  String toString() => 'RecordedFitBounds($bounds, padding: $padding)';
}

/// A route line as the fake last saw it.
@immutable
class RecordedRouteLine {
  const RecordedRouteLine({
    required this.id,
    required this.points,
    required this.style,
  });

  final String id;
  final List<LatLng> points;
  final RouteLineStyle style;

  @override
  String toString() =>
      'RecordedRouteLine($id, ${points.length} points, ${style.name})';
}

/// The last position pushed into [MapController.setPosition].
@immutable
class RecordedPosition {
  const RecordedPosition({
    this.position,
    this.accuracyM,
    this.headingDeg,
    this.speedMps,
    this.headingFromCompass = false,
    this.minimal = false,
  });

  final LatLng? position;
  final double? accuracyM;
  final double? headingDeg;
  final double? speedMps;

  /// Whether the heading came from the phone's compass rather than the GPS.
  final bool headingFromCompass;

  /// Whether the bare dot was asked for, without ring or cone.
  final bool minimal;

  @override
  bool operator ==(Object other) =>
      other is RecordedPosition &&
      other.position == position &&
      other.accuracyM == accuracyM &&
      other.headingDeg == headingDeg &&
      other.speedMps == speedMps &&
      other.headingFromCompass == headingFromCompass &&
      other.minimal == minimal;

  @override
  int get hashCode => Object.hash(
    position,
    accuracyM,
    headingDeg,
    speedMps,
    headingFromCompass,
    minimal,
  );

  @override
  String toString() =>
      'RecordedPosition($position, accuracy: $accuracyM, '
      'heading: $headingDeg, speed: $speedMps, '
      'fromCompass: $headingFromCompass, minimal: $minimal)';
}

/// A [MapController] that records everything and renders nothing.
///
/// This is the seam that lets the planner, the recorder and the library be
/// widget tested: a real map is a platform view and cannot run in
/// `flutter test`. Handlers can be fired from a test with the `emit*` methods.
class FakeMapController implements MapController {
  @override
  bool get isReady => true;

  /// Every [moveTo] call, in order.
  final List<RecordedCameraMove> cameraMoves = <RecordedCameraMove>[];

  /// Every [fitBounds] call, in order.
  final List<RecordedFitBounds> boundsFits = <RecordedFitBounds>[];

  /// Live route lines by id, in insertion order.
  final Map<String, RecordedRouteLine> routeLines =
      <String, RecordedRouteLine>{};

  /// Every [setRouteLine] call, including replacements of the same id.
  final List<RecordedRouteLine> routeLineCalls = <RecordedRouteLine>[];

  /// Ids passed to [removeRouteLine].
  final List<String> removedRouteLines = <String>[];

  /// How often [clearRouteLines] was called.
  int clearRouteLinesCount = 0;

  /// The waypoints of the last [setWaypoints] call.
  List<MapWaypoint> waypoints = const <MapWaypoint>[];

  /// Every [setWaypoints] call, in order.
  final List<List<MapWaypoint>> waypointCalls = <List<MapWaypoint>>[];

  /// The points of interest of the last [setPois] call.
  List<MapPoi> pois = const <MapPoi>[];

  /// Every [setPois] call, in order.
  final List<List<MapPoi>> poiCalls = <List<MapPoi>>[];

  /// The stops of the last [setStops] call.
  List<MapPoi> stops = const <MapPoi>[];

  /// Every [setStops] call, in order.
  final List<List<MapPoi>> stopCalls = <List<MapPoi>>[];

  /// The groups of the last [setStops] call.
  List<String> stopGroups = const <String>[];

  /// The turn markers of the last [setTurnMarkers] call.
  List<MapTurnMarker> turnMarkers = const <MapTurnMarker>[];

  /// The points of the last [setTrackLine] call.
  List<LatLng> trackLine = const <LatLng>[];

  /// Every [setTrackLine] call, in order.
  final List<List<LatLng>> trackLineCalls = <List<LatLng>>[];

  /// Every [appendTrackLine] call, in order.
  final List<List<LatLng>> trackAppendCalls = <List<LatLng>>[];

  /// The segments of the last [setTrackSegments] call.
  List<TrackSegment> trackSegments = const <TrackSegment>[];

  /// Every [setTrackSegments] call, in order.
  final List<List<TrackSegment>> trackSegmentCalls = <List<TrackSegment>>[];

  /// The wind drawn on the route; empty when there is none.
  List<WindSegment> routeWind = const <WindSegment>[];

  /// Every [setRouteWind] call, in order; a [clearRouteWind] records an
  /// empty list.
  final List<List<WindSegment>> routeWindCalls = <List<WindSegment>>[];

  /// The coloured stretches (the rain, the gradient) drawn on the route;
  /// empty when there are none.
  List<ColouredSegment> routeColours = const <ColouredSegment>[];

  /// Every [setRouteColours] call, in order; a [clearRouteColours] records an
  /// empty list.
  final List<List<ColouredSegment>> routeColourCalls =
      <List<ColouredSegment>>[];

  /// The last [setPosition] call, `null` until one happens.
  RecordedPosition? position;

  /// Every [setPosition] call, in order.
  final List<RecordedPosition> positionCalls = <RecordedPosition>[];

  /// The last value passed to [setCyclosmOverlay].
  bool cyclosmOverlay = false;

  /// Every [setCyclosmOverlay] call, in order.
  final List<bool> cyclosmOverlayCalls = <bool>[];

  /// The cycle map file drawn, if any.
  String? cycleMap;

  /// Every [setCycleMap] call, in order.
  final List<String?> cycleMapCalls = <String?>[];

  /// The cycle map parts drawn.
  Set<CycleMapPart> cycleMapParts = const <CycleMapPart>{};

  /// The weather layers of the last [setWeatherLayers] call.
  List<WeatherLayer> weatherLayers = const <WeatherLayer>[];

  /// Every [setWeatherLayers] call, in order.
  final List<List<WeatherLayer>> weatherLayerCalls = <List<WeatherLayer>>[];

  /// The wind arrows of the last [setWindArrows] call.
  WindArrows? windArrows;

  /// Every [setWindArrows] call, in order.
  final List<WindArrows?> windArrowCalls = <WindArrows?>[];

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
  void Function(int index)? onPoiTapped;

  @override
  void Function(int index)? onTurnTapped;

  @override
  void Function(int index)? onStopTapped;

  @override
  VoidCallback? onCameraIdle;

  /// The listeners [addCameraIdleListener] added and nothing removed since.
  final List<VoidCallback> cameraIdleListeners = <VoidCallback>[];

  @override
  void addCameraIdleListener(VoidCallback listener) =>
      cameraIdleListeners.add(listener);

  @override
  void removeCameraIdleListener(VoidCallback listener) =>
      cameraIdleListeners.remove(listener);

  /// Forgets every recorded call; the handlers and the camera stay.
  void reset() {
    cameraMoves.clear();
    boundsFits.clear();
    routeLines.clear();
    routeLineCalls.clear();
    removedRouteLines.clear();
    clearRouteLinesCount = 0;
    waypoints = const <MapWaypoint>[];
    waypointCalls.clear();
    pois = const <MapPoi>[];
    poiCalls.clear();
    stops = const <MapPoi>[];
    stopCalls.clear();
    turnMarkers = const <MapTurnMarker>[];
    trackLine = const <LatLng>[];
    trackLineCalls.clear();
    trackAppendCalls.clear();
    position = null;
    positionCalls.clear();
    cyclosmOverlay = false;
    cyclosmOverlayCalls.clear();
  }

  // ------------------------------------------------------- event injection

  /// Pretends the user tapped the map at [position].
  void emitTap(LatLng position) => onTap?.call(position);

  /// Pretends the user long pressed the map at [position].
  void emitLongPress(LatLng position) => onLongPress?.call(position);

  /// Pretends the user dragged waypoint [index] to [position].
  void emitWaypointDragged(int index, LatLng position) =>
      onWaypointDragged?.call(index, position);

  /// Pretends the user tapped waypoint [index].
  void emitWaypointTapped(int index) => onWaypointTapped?.call(index);

  /// Simulates a tap on the point of interest at [index].
  void emitPoiTapped(int index) => onPoiTapped?.call(index);

  /// Simulates a tap on the turn marker at [index].
  void emitTurnTapped(int index) => onTurnTapped?.call(index);

  /// Simulates a tap on the stop at [index].
  void emitStopTapped(int index) => onStopTapped?.call(index);

  /// Pretends the camera came to rest: the screen's handler and every
  /// listener.
  void emitCameraIdle() {
    onCameraIdle?.call();
    for (final listener in List<VoidCallback>.of(cameraIdleListeners)) {
      listener();
    }
  }

  // ------------------------------------------------------------- recording

  @override
  Future<void> moveTo(
    LatLng center, {
    double? zoom,
    double? bearing,
    bool animate = true,
    Duration? duration,
    EdgeInsets padding = EdgeInsets.zero,
  }) async {
    cameraMoves.add(
      RecordedCameraMove(
        center: center,
        zoom: zoom,
        bearing: bearing,
        animate: animate,
        duration: duration,
        padding: padding,
      ),
    );
    this.center = center;
    if (zoom != null) this.zoom = zoom;
    if (bearing != null) this.bearing = bearing;
  }

  @override
  Future<void> fitBounds(
    BoundingBox bounds, {
    EdgeInsets padding = const EdgeInsets.all(48),
  }) async {
    boundsFits.add(RecordedFitBounds(bounds: bounds, padding: padding));
    center = bounds.center;
    visibleBounds = bounds;
  }

  @override
  Future<void> setRouteLine(
    String id,
    List<LatLng> points, {
    RouteLineStyle style = RouteLineStyle.main,
  }) async {
    final line = RecordedRouteLine(
      id: id,
      points: List<LatLng>.unmodifiable(points),
      style: style,
    );
    routeLines[id] = line;
    routeLineCalls.add(line);
  }

  @override
  Future<void> removeRouteLine(String id) async {
    removedRouteLines.add(id);
    routeLines.remove(id);
  }

  @override
  Future<void> clearRouteLines() async {
    clearRouteLinesCount++;
    routeLines.clear();
  }

  @override
  Future<void> setWaypoints(List<MapWaypoint> waypoints) async {
    final copy = List<MapWaypoint>.unmodifiable(waypoints);
    this.waypoints = copy;
    waypointCalls.add(copy);
  }

  @override
  Future<void> setPois(List<MapPoi> pois) async {
    final copy = List<MapPoi>.unmodifiable(pois);
    this.pois = copy;
    poiCalls.add(copy);
  }

  @override
  Future<void> setStops(
    List<MapPoi> stops, {
    List<String> groups = const <String>[],
  }) async {
    final copy = List<MapPoi>.unmodifiable(stops);
    this.stops = copy;
    stopGroups = List<String>.unmodifiable(groups);
    stopCalls.add(copy);
  }

  @override
  Future<void> setTurnMarkers(List<MapTurnMarker> turns) async {
    turnMarkers = List<MapTurnMarker>.unmodifiable(turns);
  }

  @override
  Future<void> setTrackLine(List<LatLng> points) async {
    final copy = List<LatLng>.unmodifiable(points);
    trackLine = copy;
    trackLineCalls.add(copy);
    trackSegments = const <TrackSegment>[];
  }

  @override
  Future<void> appendTrackLine(List<LatLng> points) async {
    if (points.isEmpty) return;
    final copy = List<LatLng>.unmodifiable(points);
    trackLine = List<LatLng>.unmodifiable(<LatLng>[...trackLine, ...copy]);
    trackAppendCalls.add(copy);
    trackSegments = const <TrackSegment>[];
  }

  @override
  Future<void> setTrackSegments(List<TrackSegment> segments) async {
    final copy = List<TrackSegment>.unmodifiable(segments);
    trackSegments = copy;
    trackSegmentCalls.add(copy);
    trackLine = const <LatLng>[];
  }

  @override
  Future<void> setRouteWind(List<WindSegment> segments) async {
    final copy = List<WindSegment>.unmodifiable(segments);
    routeWind = copy;
    routeWindCalls.add(copy);
  }

  @override
  Future<void> clearRouteWind() async {
    routeWind = const <WindSegment>[];
    routeWindCalls.add(const <WindSegment>[]);
  }

  @override
  Future<void> setRouteColours(List<ColouredSegment> segments) async {
    final copy = List<ColouredSegment>.unmodifiable(segments);
    routeColours = copy;
    routeColourCalls.add(copy);
  }

  @override
  Future<void> clearRouteColours() async {
    routeColours = const <ColouredSegment>[];
    routeColourCalls.add(const <ColouredSegment>[]);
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
    final recorded = RecordedPosition(
      position: position,
      accuracyM: accuracyM,
      headingDeg: headingDeg,
      speedMps: speedMps,
      headingFromCompass: headingFromCompass,
      minimal: minimal,
    );
    this.position = recorded;
    positionCalls.add(recorded);
  }

  /// The searched place shown, if any.
  LatLng? searchPin;

  /// Its label.
  String? searchPinLabel;

  @override
  Future<void> setSearchPin(LatLng? position, {String? label}) async {
    searchPin = position;
    searchPinLabel = position == null ? null : label;
  }

  /// The rider badge shown, if any.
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
    cyclosmOverlay = visible;
    cyclosmOverlayCalls.add(visible);
  }

  @override
  Future<void> setCycleMap(String? path) async {
    cycleMap = path;
    cycleMapCalls.add(path);
  }

  @override
  Future<void> setCycleMapParts(Set<CycleMapPart> parts) async {
    cycleMapParts = parts;
  }

  @override
  Future<void> setWeatherLayers(List<WeatherLayer> layers) async {
    weatherLayers = layers;
    weatherLayerCalls.add(layers);
  }

  @override
  Future<void> setWindArrows(WindArrows? arrows) async {
    windArrows = arrows;
    windArrowCalls.add(arrows);
  }
}
