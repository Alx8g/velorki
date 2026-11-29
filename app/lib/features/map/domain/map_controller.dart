import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter/widgets.dart' show IconData;
import 'package:velorki_geo/velorki_geo.dart';

import 'cycle_map.dart';
import 'weather_map.dart';
import 'wind_field.dart';

/// The planner, recorder and library talk to the map only through this
/// contract. The production implementation wraps maplibre_gl; tests use a
/// fake. Nothing outside `features/map` may import maplibre types.
abstract class MapController {
  /// Whether the map can draw right now: its style is loaded and attached.
  /// A layer set on a map that is not ready is remembered and drawn once it
  /// is; a page that wants to be sure draws again when this turns true.
  bool get isReady => true;

  /// Camera.
  ///
  /// A `null` [bearing] leaves the map turned the way it is; pass `0` to put
  /// north back at the top.
  ///
  /// [duration] is how long the animation takes; `null` leaves it to the
  /// platform. A follow move asks for roughly the gap between two fixes, so
  /// the camera glides along with the rider instead of jumping and waiting.
  ///
  /// [padding] is what covers the map's edges, in pixels per side: with it,
  /// [center] lands in the middle of the part left visible rather than in
  /// the middle of the whole map, so a located rider is not under the sheet.
  Future<void> moveTo(
    LatLng center, {
    double? zoom,
    double? bearing,
    bool animate = true,
    Duration? duration,
    EdgeInsets padding = EdgeInsets.zero,
  });

  /// Moves the camera so that [bounds] fills the view inside [padding], in
  /// pixels per side: a screen with a card over the lower half asks for a
  /// bottom inset the height of the card, so the route lands above it.
  Future<void> fitBounds(
    BoundingBox bounds, {
    EdgeInsets padding = const EdgeInsets.all(48),
  });
  LatLng? get center;
  double? get zoom;

  /// Where the top of the map points, in degrees clockwise from north.
  double? get bearing;

  /// Route lines. `id` lets callers keep the main route and alternatives
  /// apart; the same id replaces the previous line.
  Future<void> setRouteLine(
    String id,
    List<LatLng> points, {
    RouteLineStyle style = RouteLineStyle.main,
  });
  Future<void> removeRouteLine(String id);
  Future<void> clearRouteLines();

  /// Waypoint markers, in order. Dragging a marker reports the new position
  /// through [onWaypointDragged] with the marker's index.
  Future<void> setWaypoints(List<MapWaypoint> waypoints);

  /// Points of interest beside the route, each a small marker with its name;
  /// an empty list takes them away. A tap on one reports through
  /// [onPoiTapped] with its index.
  Future<void> setPois(List<MapPoi> pois);

  /// Places to stop at around the map or along the route ahead — taps,
  /// cafes, toilets — drawn smaller than [setPois]' markers and under them
  /// and the waypoints; an empty list takes them away. A tap on one reports
  /// through [onStopTapped] with its index.
  ///
  /// Zoomed out, the stops of each of [groups] are gathered into bubbles of
  /// their own ([MapPoi.group]), drawn in that order, the first lowest;
  /// a stop of a group not among them is gathered with the rest of its
  /// group after them.
  Future<void> setStops(
    List<MapPoi> stops, {
    List<String> groups = const <String>[],
  });

  /// Small markers on the turns of a route, for a screen that reads the
  /// route rather than rides it; an empty list takes them away. A tap on one
  /// reports through [onTurnTapped] with its index.
  Future<void> setTurnMarkers(List<MapTurnMarker> turns);

  /// A recorded or recording track, drawn distinct from planned routes.
  ///
  /// This replaces the plain track. A recording that is only extending it
  /// calls [appendTrackLine] instead, so the new fixes alone cross the
  /// interface; the whole line is still what is drawn and replayed.
  Future<void> setTrackLine(List<LatLng> points);

  /// Adds [points], in ride order, to the plain track most recently set.
  ///
  /// With no plain track on the map — after [setTrackSegments], or before the
  /// first [setTrackLine] — they start one. An empty list changes nothing.
  Future<void> appendTrackLine(List<LatLng> points);

  /// The same track cut into pieces and coloured by how fast each was ridden,
  /// or each in a colour of its own ([TrackSegment.coloured]).
  ///
  /// Replaces whatever [setTrackLine] drew, and vice versa: there is one
  /// track on the map. A finished ride is drawn this way, a running recording
  /// through [setTrackLine], which has nothing to colour by yet.
  Future<void> setTrackSegments(List<TrackSegment> segments);

  /// The wind along the planned route, drawn over the route line in the
  /// colour of how it meets the rider; replaces what the last call drew.
  /// Remembered across a style reload like the route lines.
  Future<void> setRouteWind(List<WindSegment> segments);

  /// Takes the wind off the route.
  Future<void> clearRouteWind();

  /// Stretches of the planned route each in a colour of its own — the rain
  /// expected there, or how steep it is — drawn over the route line;
  /// replaces what the last call drew. Remembered across a style reload like
  /// the route lines.
  Future<void> setRouteColours(List<ColouredSegment> segments);

  /// Takes the coloured stretches off the route.
  Future<void> clearRouteColours();

  /// User position puck. `null` hides it.
  ///
  /// [headingDeg] is a course over ground, so [speedMps] comes with it: the
  /// direction cone is only drawn while the rider actually moves.
  ///
  /// [headingFromCompass] says the heading came from the phone's magnetometer
  /// instead, which is true standing still: the cone is then drawn whatever
  /// the speed.
  ///
  /// [minimal] draws the bare dot: no accuracy ring, no direction cone. That
  /// is what a battery-saver ride asks for — fewer pixels lit and less for the
  /// map to redraw on every fix.
  Future<void> setPosition(
    LatLng? position, {
    double? accuracyM,
    double? headingDeg,
    double? speedMps,
    bool headingFromCompass = false,
    bool minimal = false,
  });

  /// Toggle the CyclOSM raster overlay above the vector base map.
  Future<void> setCyclosmOverlay(bool visible);

  /// Draws the offline cycle map from the GeoJSON file at [path], which the
  /// cycle map worker wrote, or takes it away when [path] is null. The map
  /// loads the file itself; after a style reload it loads the last one
  /// again.
  Future<void> setCycleMap(String? path);

  /// Which parts of the cycle map are drawn: the rest of its layers are
  /// hidden.
  Future<void> setCycleMapParts(Set<CycleMapPart> parts);

  /// The weather layers drawn: rain radar tiles and cloud images, under the
  /// labels and everything Velorki draws; an empty list takes them away.
  /// A layer already drawn with the same frame stays as it is; a new frame
  /// is swapped in without the map going bare.
  Future<void> setWeatherLayers(List<WeatherLayer> layers);

  /// The wind arrows drawn, over the rain and the clouds and under the
  /// labels and everything Velorki draws, credited while drawn; `null`
  /// takes them away.
  Future<void> setWindArrows(WindArrows? arrows);

  /// A pin for a searched place the rider has not decided about yet, with
  /// its name; `null` removes it.
  Future<void> setSearchPin(LatLng? position, {String? label});

  /// The rider badge: the point of the route or track the cursor of a
  /// chart along it stands on, drawn over the route lines and the track and
  /// under the puck and the markers; `null` takes it away. Called on every
  /// move of a finger dragging the cursor, so a call while the last one is
  /// still being written is folded into the next write rather than queued.
  /// The camera stays where it is.
  Future<void> setRouteCursor(LatLng? position);

  /// Events from the map, set by the owning screen.
  set onTap(ValueChanged<LatLng>? handler);
  set onLongPress(ValueChanged<LatLng>? handler);
  set onWaypointDragged(void Function(int index, LatLng position)? handler);

  /// A tap on a waypoint marker, with the marker's index; the owning screen
  /// offers what can be done with the point (remove it, for one).
  set onWaypointTapped(void Function(int index)? handler);

  /// A tap on a point of interest, with its index in the last [setPois].
  set onPoiTapped(void Function(int index)? handler);

  /// A tap on a turn marker, with its index in the last [setTurnMarkers].
  set onTurnTapped(void Function(int index)? handler);

  /// A tap on a stop, with its index in the last [setStops].
  set onStopTapped(void Function(int index)? handler);

  /// The owning screen's own camera idle handler: one slot, which the
  /// screen sets and clears.
  set onCameraIdle(VoidCallback? handler);

  /// Further camera idle listeners beside [onCameraIdle], for what draws on
  /// a map without owning it (the stops). Called after [visibleBounds] has
  /// caught up with the camera that came to rest.
  void addCameraIdleListener(VoidCallback listener);

  /// Removes a listener [addCameraIdleListener] added.
  void removeCameraIdleListener(VoidCallback listener);

  /// Visible area, for offline downloads and search bias.
  BoundingBox? get visibleBounds;
}

/// One piece of a coloured track: a polyline and where it sits between the
/// ride's slowest and its fastest stretch, or a colour of its own.
@immutable
class TrackSegment {
  /// Creates a segment coloured by speed; [t] is clamped to 0..1.
  TrackSegment({required this.points, required double t})
    : t = t.clamp(0.0, 1.0),
      colour = null;

  /// Creates a segment drawn in [colour] (0xRRGGBB): how steep the ride was
  /// there.
  const TrackSegment.coloured({required this.points, required int this.colour})
    : t = 0;

  /// The polyline, in riding order.
  final List<LatLng> points;

  /// 0 is the slow end of the colour ramp, 1 the fast end. Not read while
  /// [colour] is set.
  final double t;

  /// The colour the segment is drawn in instead of the speed ramp's, or
  /// `null` for the ramp's.
  final int? colour;

  @override
  bool operator ==(Object other) =>
      other is TrackSegment &&
      other.t == t &&
      other.colour == colour &&
      listEquals(other.points, points);

  @override
  int get hashCode => Object.hash(t, colour, Object.hashAll(points));

  @override
  String toString() => colour == null
      ? 'TrackSegment(${points.length} points, t: $t)'
      : 'TrackSegment(${points.length} points, '
            '#${colour!.toRadixString(16).padLeft(6, '0')})';
}

/// How the wind meets the rider on a stretch of the route, as the map
/// colours it.
enum WindClassOnMap { head, cross, tail, calm }

/// One stretch of the route with the same wind.
@immutable
class WindSegment {
  /// Creates a segment.
  const WindSegment({required this.points, required this.windClass});

  /// The polyline, in riding order.
  final List<LatLng> points;

  /// How the wind meets the rider along it.
  final WindClassOnMap windClass;

  @override
  bool operator ==(Object other) =>
      other is WindSegment &&
      other.windClass == windClass &&
      listEquals(other.points, points);

  @override
  int get hashCode => Object.hash(windClass, Object.hashAll(points));

  @override
  String toString() =>
      'WindSegment(${points.length} points, ${windClass.name})';
}

/// One stretch of the route in a colour of its own: the rain expected
/// there, or how steep it is.
@immutable
class ColouredSegment {
  /// Creates a segment.
  const ColouredSegment({required this.points, required this.colour});

  /// The polyline, in riding order.
  final List<LatLng> points;

  /// The colour it is drawn in, 0xRRGGBB.
  final int colour;

  @override
  bool operator ==(Object other) =>
      other is ColouredSegment &&
      other.colour == colour &&
      listEquals(other.points, points);

  @override
  int get hashCode => Object.hash(colour, Object.hashAll(points));

  @override
  String toString() =>
      'ColouredSegment(${points.length} points, '
      '#${colour.toRadixString(16).padLeft(6, '0')})';
}

/// What the route is coloured by on the map: the wind, stretches in colours
/// of their own (the rain, the gradient), or nothing.
@immutable
class RouteColourLines {
  /// Creates the lines.
  const RouteColourLines({
    this.wind = const <WindSegment>[],
    this.colours = const <ColouredSegment>[],
  });

  /// Nothing on the route.
  static const RouteColourLines none = RouteColourLines();

  /// The wind's stretches.
  final List<WindSegment> wind;

  /// The stretches each in its own colour.
  final List<ColouredSegment> colours;

  @override
  bool operator ==(Object other) =>
      other is RouteColourLines &&
      listEquals(other.wind, wind) &&
      listEquals(other.colours, colours);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(wind), Object.hashAll(colours));
}

/// How a route line is drawn: the route, a variant beside it, a preview
/// of a route to follow, the faint original a route read from a file had
/// before it was edited, the route as it was before an edit, dimmed
/// while the new one is being routed, or a stretch the router is told to
/// keep off.
enum RouteLineStyle { main, alternative, preview, original, stale, avoided }

enum MapWaypointKind { start, via, end }

/// What a point of interest is about, which picks its colour.
enum MapPoiKind { danger, water, food, generic }

/// A turn marker: where a route turns, for reading the route on a map.
class MapTurnMarker {
  const MapTurnMarker({required this.position});

  final LatLng position;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MapTurnMarker && other.position == position;

  @override
  int get hashCode => position.hashCode;
}

/// A point of interest marker: a named place beside the route.
class MapPoi {
  const MapPoi({
    required this.position,
    required this.name,
    required this.kind,
    this.icon,
    this.selected = false,
    this.group,
  });

  final LatLng position;
  final String name;
  final MapPoiKind kind;

  /// What a stop is, as the gazetteer names it (`cafe`): the map gathers
  /// the stops of each group into bubbles of their own. `null` for a point
  /// that is not one of a group, which is gathered with the other such.
  final String? group;

  /// The icon drawn on the marker, from the app's own icon table; `null`
  /// leaves the plain disc. [kind] still picks the colour.
  final IconData? icon;

  /// Whether this is the point the rider has chosen, from the map or from a
  /// list beside it. A chosen point wears a wider disc in the chosen colour
  /// and a larger name; it keeps its icon, like every other state.
  final bool selected;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MapPoi &&
          other.position == position &&
          other.name == name &&
          other.kind == kind &&
          other.icon == icon &&
          other.selected == selected &&
          other.group == group;

  @override
  int get hashCode => Object.hash(position, name, kind, icon, selected, group);
}

@immutable
class MapWaypoint {
  const MapWaypoint({
    required this.position,
    required this.kind,
    this.label,
    this.icon,
    this.selected = false,
    this.passed = false,
    this.number,
  });

  final LatLng position;
  final MapWaypointKind kind;
  final String? label;

  /// What the point stands for: a fountain, a hazard, a summit. The disc
  /// carries this instead of the point's number, and the number moves into
  /// the label. `null` for a plain point, whose disc carries the number.
  final IconData? icon;

  /// Whether this is the point the rider has chosen. See [MapPoi.selected].
  final bool selected;

  /// Whether the rider has already ridden past this point, which the map
  /// draws faded.
  final bool passed;

  /// The number the point is known by, when it is not its place in the list
  /// drawn: a screen that leaves points out still numbers the rest as the
  /// route does.
  final int? number;

  /// This point at [to], everything else as it is: a marker being dragged.
  MapWaypoint movedTo(LatLng to) => MapWaypoint(
    position: to,
    kind: kind,
    label: label,
    icon: icon,
    selected: selected,
    passed: passed,
    number: number,
  );

  @override
  bool operator ==(Object other) =>
      other is MapWaypoint &&
      other.position == position &&
      other.kind == kind &&
      other.label == label &&
      other.icon == icon &&
      other.selected == selected &&
      other.passed == passed &&
      other.number == number;

  @override
  int get hashCode =>
      Object.hash(position, kind, label, icon, selected, passed, number);
}
