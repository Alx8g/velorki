import 'dart:async';

import 'dart:math' as math;

import 'package:flutter/material.dart'
    show Brightness, Color, IconData, Icons, ThemeData;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show EdgeInsets, Offset, Rect, Size;
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:maplibre_gl/maplibre_gl.dart' as ml;
import 'package:velorki_geo/velorki_geo.dart';

import '../application/map_drawn.dart';
import '../../../app/theme.dart';
import '../domain/cycle_map.dart';
import '../domain/map_controller.dart';
import '../domain/visible_map.dart';
import '../domain/weather_map.dart';
import '../domain/wind_field.dart';
import 'cycle_map_images.dart';
import 'cycle_map_layers.dart';
import 'cyclosm_tone.dart';
import 'marker_glyph.dart';
import 'marker_layers.dart';
import 'geojson.dart';
import 'live_track_geometry.dart';
import 'heading_cone.dart';
import 'local_file_url.dart';
import 'map_image_ratio.dart';
import 'heading_smoother.dart';
import 'tile_template.dart';
import 'weather_map_preferences.dart' show WeatherOpacity;
import 'weather_paint.dart';
import 'town_dot_image.dart';
import 'wind_arrow_image.dart';

/// Source and layer ids. Everything Velorki adds to the style is prefixed so
/// it can never collide with a layer of the base style.
abstract final class MapLayerIds {
  static const String cyclosmSource = 'velorki-cyclosm';
  static const String cyclosmLayer = 'velorki-cyclosm-raster';
  static const String trackSource = 'velorki-track';
  static const String trackLayer = 'velorki-track-line';

  /// Source and layer of the committed live-track part at [level]. The tail
  /// stays in [trackSource]; these exist only once a recording is long enough
  /// to commit a power-of-two part.
  static String trackPartSource(int level) => 'velorki-track-part-$level';
  static String trackPartLayer(int level) => 'velorki-track-part-$level-line';
  static const String searchPinSource = 'velorki-search-pin';
  static const String searchPinLayer = 'velorki-search-pin-dot';
  static const String searchPinLabelLayer = 'velorki-search-pin-label';
  static const String positionSource = 'velorki-position';
  static const String positionAccuracyLayer = 'velorki-position-accuracy';
  static const String positionHeadingLayer = 'velorki-position-heading';
  static const String positionHaloLayer = 'velorki-position-halo';
  static const String positionDotLayer = 'velorki-position-dot';
  static const String waypointsSource = 'velorki-waypoints';
  static const String waypointsHitLayer = 'velorki-waypoints-hit';
  static const String waypointsCircleLayer = 'velorki-waypoints-circle';
  static const String waypointsLabelLayer = 'velorki-waypoints-label';
  static const String waypointsNameLayer = 'velorki-waypoints-name';
  static const String poisSource = 'velorki-pois';
  static const String poisCircleLayer = 'velorki-pois-circle';
  static const String poisIconLayer = 'velorki-pois-icon';
  static const String poisLabelLayer = 'velorki-pois-label';
  static const String waypointsIconLayer = 'velorki-waypoints-icon';
  static const String stopsSource = 'velorki-stops';
  static const String stopsLayer = 'velorki-stops-marker';
  static const String stopsLabelLayer = 'velorki-stops-label';
  static const String stopsClusterLayer = 'velorki-stops-cluster';

  /// The source of the stops of [group] ([MapPoi.group]), clustered on its
  /// own, and its layers: the single stops, the chosen one's name and the
  /// group's bubbles.
  static String stopGroupSource(String group) => 'velorki-stops-g-$group';
  static String stopGroupLayer(String group) => 'velorki-stops-g-$group-marker';
  static String stopGroupLabelLayer(String group) =>
      'velorki-stops-g-$group-label';
  static String stopGroupClusterLayer(String group) =>
      'velorki-stops-g-$group-cluster';
  static const String turnsSource = 'velorki-turns';
  static const String turnsLayer = 'velorki-turns-dot';
  static const String routeWindSource = 'velorki-route-wind';
  static const String routeWindLayer = 'velorki-route-wind-line';
  static const String routeColourSource = 'velorki-route-colour';
  static const String routeColourLayer = 'velorki-route-colour-line';

  /// The rider badge a chart's cursor puts on the route, and its picture:
  /// the cursor's handle, a disc in the chart's colour with the rider on it
  /// and a dark rim.
  static const String routeCursorSource = 'velorki-route-cursor';
  static const String routeCursorLayer = 'velorki-route-cursor-badge';
  static const String routeCursorImage = 'velorki-route-cursor-badge';

  /// The wind arrows over the map, and the arrow they are drawn with.
  static const String windSource = 'velorki-weather-wind';
  static const String windLayer = 'velorki-weather-wind-arrows';
  static const String windArrowImage = 'velorki-wind-arrow';

  /// Generation [n] of the weather layer [id]: its source and its layer.
  static String weatherSource(String id, int n) =>
      'velorki-weather-${_slug(id)}-$n';
  static String weatherLayer(String id, int n) =>
      'velorki-weather-${_slug(id)}-$n-raster';

  static String routeSource(String id) => 'velorki-route-${_slug(id)}';
  static String routeLayer(String id) => 'velorki-route-${_slug(id)}-line';
  static String routeCasingLayer(String id) =>
      'velorki-route-${_slug(id)}-casing';

  static String _slug(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
}

/// Line, circle and text colours, kept in one place so the planner's legend
/// and the map agree.
/// The colours of the layers Velorki adds, as maplibre hex strings.
///
/// Built from the theme so the route follows the chosen accent and the
/// markers hold up on both map styles; [MapPalette.classic] is the fixed set
/// used where no theme is around.
@immutable
class MapPalette {
  /// Creates the palette.
  const MapPalette({
    required this.routeMain,
    required this.routeMainCasing,
    required this.routeAlternative,
    required this.routeAlternatives,
    required this.routePreview,
    required this.track,
    required this.trackSlow,
    required this.trackFast,
    required this.waypointStart,
    required this.waypointVia,
    required this.waypointEnd,
    required this.waypointStroke,
    required this.waypointLabel,
    required this.waypointLabelHalo,
    required this.mapLabel,
    required this.mapLabelHalo,
    required this.positionDot,
    required this.positionAccuracy,
    this.poiDanger = '#EF6C00',
    this.poiWater = '#1E88E5',
    this.poiFood = '#8E24AA',
    this.poiGeneric = '#78909C',
    this.routeOriginal = '#607D8B',
    this.stopCluster = '#1565C0',
    this.stopClusterLabel = '#FFFFFF',
    this.cycle = CycleMapColors.light,
    this.routeCursor = '#1565C0',
    this.routeCursorGlyph = '#FFFFFF',
    this.windHead = '#D62C45',
    this.windCross = '#C77800',
    this.windTail = '#1C9A57',
    this.windCalm = '#7D8792',
    this.windArrowCalm = windArrowCalmLight,
    this.windArrowLight = windArrowLightLight,
    this.windArrowModerate = windArrowModerateLight,
    this.windArrowFresh = windArrowFreshLight,
    this.windArrowStrong = windArrowStrongLight,
    this.windArrowHalo = windArrowHaloLight,
  });

  /// The wind arrows over the map by the wind's speed (see
  /// `windSpeedClasses`): calm, light, moderate, fresh and strong, a cool
  /// ramp from sky blue to magenta that no road arrow nor the rain uses;
  /// and the white outline that keeps them off the map and the rain under
  /// them.
  final String windArrowCalm;
  final String windArrowLight;
  final String windArrowModerate;
  final String windArrowFresh;
  final String windArrowStrong;
  final String windArrowHalo;

  /// The wind on the route: from ahead, from the side, from behind, calm.
  final String windHead;
  final String windCross;
  final String windTail;
  final String windCalm;

  /// The offline cycle map's colours.
  final CycleMapColors cycle;

  /// The rider badge a chart's cursor puts on the route: its disc in the
  /// colour the chart's line and cursor are drawn in, so the two read as
  /// one, and the rider on it. Its rim is [waypointStroke], as every
  /// marker's is.
  final String routeCursor;
  final String routeCursorGlyph;

  /// A bubble standing for several stops close together, in the accent,
  /// and the count written on it.
  final String stopCluster;
  final String stopClusterLabel;

  /// The line a route was imported with, drawn faint under an edited one.
  final String routeOriginal;

  /// The points of interest by kind: a hazard, water, food, anything else.
  final String poiDanger;
  final String poiWater;
  final String poiFood;
  final String poiGeneric;

  /// The fixed palette of the first release.
  const MapPalette.classic()
    : routeMain = '#1565C0',
      routeMainCasing = '#0D3C6E',
      routeAlternative = '#78909C',
      routeAlternatives = const <String>['#78909C', '#5C6BC0', '#26A69A'],
      routePreview = '#EF6C00',
      track = '#AD1457',
      trackSlow = '#1D6FD0',
      trackFast = '#AD1457',
      waypointStart = '#2E7D32',
      waypointVia = '#1565C0',
      waypointEnd = '#C62828',
      waypointStroke = '#FFFFFF',
      waypointLabel = '#FFFFFF',
      waypointLabelHalo = '#00000055',
      mapLabel = '#14171A',
      mapLabelHalo = '#FFFFFFCC',
      positionDot = '#1E88E5',
      positionAccuracy = '#1E88E5',
      poiDanger = '#EF6C00',
      poiWater = '#1E88E5',
      poiFood = '#8E24AA',
      poiGeneric = '#78909C',
      routeOriginal = '#607D8B',
      stopCluster = '#1565C0',
      stopClusterLabel = '#FFFFFF',
      cycle = CycleMapColors.light,
      routeCursor = '#1565C0',
      routeCursorGlyph = '#FFFFFF',
      windHead = '#D62C45',
      windCross = '#C77800',
      windTail = '#1C9A57',
      windCalm = '#7D8792',
      windArrowCalm = windArrowCalmLight,
      windArrowLight = windArrowLightLight,
      windArrowModerate = windArrowModerateLight,
      windArrowFresh = windArrowFreshLight,
      windArrowStrong = windArrowStrongLight,
      windArrowHalo = windArrowHaloLight;

  // The wind arrows' colours by strength: a cool ramp from sky blue through
  // blue and violet to magenta, which neither the roads' grey and white
  // one-way arrows nor the rain's greens, yellows and reds use; calm a
  // small neutral grey. Each outlined in white. On a dark map a little
  // lighter, so the ramp still reads against the dark ground.
  static const String windArrowCalmLight = '#8F98A3';
  static const String windArrowLightLight = '#4AAEEA';
  static const String windArrowModerateLight = '#1C64DB';
  static const String windArrowFreshLight = '#7438DB';
  static const String windArrowStrongLight = '#C2179A';
  static const String windArrowHaloLight = '#FFFFFF';
  static const String windArrowCalmDark = '#9AA3AD';
  static const String windArrowLightDark = '#6CC4F4';
  static const String windArrowModerateDark = '#3F82F2';
  static const String windArrowFreshDark = '#9A6CF2';
  static const String windArrowStrongDark = '#DD3FB8';
  static const String windArrowHaloDark = '#FFFFFFE6';

  /// The palette of [theme]'s [VelorkiColors].
  factory MapPalette.fromTheme(ThemeData theme) {
    final colors = theme.velorki;
    final dark = theme.brightness == Brightness.dark;
    final label = dark ? '#F2F5F7' : '#14171A';
    return MapPalette(
      routeMain: VelorkiColors.hex(colors.routeMain),
      routeMainCasing: VelorkiColors.hex(colors.routeMainCasing),
      routeAlternative: VelorkiColors.hex(colors.routeAlternative),
      routeAlternatives: <String>[
        for (final c in colors.routeAlternatives) VelorkiColors.hex(c),
      ],
      routePreview: VelorkiColors.hex(colors.routePreview),
      track: VelorkiColors.hex(colors.track),
      trackSlow: VelorkiColors.hex(colors.trackSlow),
      trackFast: VelorkiColors.hex(colors.trackFast),
      waypointStart: VelorkiColors.hex(colors.waypointStart),
      waypointVia: VelorkiColors.hex(colors.waypointVia),
      waypointEnd: VelorkiColors.hex(colors.waypointEnd),
      waypointStroke: VelorkiColors.hex(colors.waypointStroke),
      // Labels sit on the via markers, which are white in both modes.
      waypointLabel: dark ? '#0B0D10' : '#14171A',
      waypointLabelHalo: '#FFFFFF66',
      // A name beside a marker sits on the map, not on a disc, so it has
      // to turn over with the map: dark on a day style, light on a night
      // one, each outlined in the other.
      mapLabel: label,
      mapLabelHalo: dark ? '#000000A6' : '#FFFFFFCC',
      positionDot: VelorkiColors.hex(colors.position),
      positionAccuracy: VelorkiColors.hex(colors.position),
      poiDanger: VelorkiColors.hex(colors.warning),
      poiWater: VelorkiColors.hex(colors.position),
      poiFood: VelorkiColors.hex(theme.colorScheme.tertiary),
      poiGeneric: VelorkiColors.hex(colors.routeAlternative),
      routeOriginal: VelorkiColors.hex(theme.colorScheme.onSurfaceVariant),
      stopCluster: VelorkiColors.hex(colors.accent),
      stopClusterLabel: VelorkiColors.hex(theme.colorScheme.onPrimary),
      cycle: dark ? CycleMapColors.dark : CycleMapColors.light,
      routeCursor: VelorkiColors.hex(colors.accent),
      routeCursorGlyph: VelorkiColors.hex(theme.colorScheme.onPrimary),
      windHead: VelorkiColors.hex(colors.windHead),
      windCross: VelorkiColors.hex(colors.windCross),
      windTail: VelorkiColors.hex(colors.windTail),
      windCalm: VelorkiColors.hex(colors.windCalm),
      // The arrows' cool ramp, a little lighter on a dark map; outlined in
      // white on both.
      windArrowCalm: dark ? windArrowCalmDark : windArrowCalmLight,
      windArrowLight: dark ? windArrowLightDark : windArrowLightLight,
      windArrowModerate: dark ? windArrowModerateDark : windArrowModerateLight,
      windArrowFresh: dark ? windArrowFreshDark : windArrowFreshLight,
      windArrowStrong: dark ? windArrowStrongDark : windArrowStrongLight,
      windArrowHalo: dark ? windArrowHaloDark : windArrowHaloLight,
    );
  }

  final String routeMain;
  final String routeMainCasing;
  final String routeAlternative;

  /// One colour per alternative index; wraps around when there are more.
  final List<String> routeAlternatives;
  final String routePreview;
  final String track;

  /// The slow end of the ride page's speed ramp.
  final String trackSlow;

  /// The fast end of it.
  final String trackFast;
  final String waypointStart;
  final String waypointVia;
  final String waypointEnd;
  final String waypointStroke;
  final String waypointLabel;
  final String waypointLabelHalo;

  /// Text drawn on the map itself rather than inside a marker, and the
  /// outline that keeps it off whatever the style paints under it.
  final String mapLabel;
  final String mapLabelHalo;
  final String positionDot;
  final String positionAccuracy;

  @override
  bool operator ==(Object other) =>
      other is MapPalette &&
      other.routeMain == routeMain &&
      other.routeMainCasing == routeMainCasing &&
      other.routeAlternative == routeAlternative &&
      listEquals(other.routeAlternatives, routeAlternatives) &&
      other.routePreview == routePreview &&
      other.track == track &&
      other.trackSlow == trackSlow &&
      other.trackFast == trackFast &&
      other.waypointStart == waypointStart &&
      other.waypointVia == waypointVia &&
      other.waypointEnd == waypointEnd &&
      other.waypointStroke == waypointStroke &&
      other.waypointLabel == waypointLabel &&
      other.mapLabel == mapLabel &&
      other.mapLabelHalo == mapLabelHalo &&
      other.waypointLabelHalo == waypointLabelHalo &&
      other.positionDot == positionDot &&
      other.positionAccuracy == positionAccuracy &&
      other.routeOriginal == routeOriginal &&
      other.stopCluster == stopCluster &&
      other.stopClusterLabel == stopClusterLabel &&
      other.cycle == cycle &&
      other.routeCursor == routeCursor &&
      other.routeCursorGlyph == routeCursorGlyph &&
      other.windHead == windHead &&
      other.windCross == windCross &&
      other.windTail == windTail &&
      other.windCalm == windCalm &&
      other.windArrowCalm == windArrowCalm &&
      other.windArrowLight == windArrowLight &&
      other.windArrowModerate == windArrowModerate &&
      other.windArrowFresh == windArrowFresh &&
      other.windArrowStrong == windArrowStrong &&
      other.windArrowHalo == windArrowHalo;

  @override
  int get hashCode => Object.hash(
    routeMain,
    routeMainCasing,
    routeAlternative,
    Object.hashAll(routeAlternatives),
    routePreview,
    track,
    trackSlow,
    trackFast,
    waypointStart,
    waypointVia,
    waypointEnd,
    waypointStroke,
    waypointLabel,
    waypointLabelHalo,
    mapLabel,
    mapLabelHalo,
    positionDot,
    positionAccuracy,
    routeOriginal,
    Object.hash(
      stopCluster,
      stopClusterLabel,
      cycle,
      routeCursor,
      routeCursorGlyph,
      windHead,
      windCross,
      windTail,
      windCalm,
      windArrowCalm,
      windArrowLight,
      windArrowModerate,
      windArrowFresh,
      windArrowStrong,
      windArrowHalo,
    ),
  );
}

/// Font stack for the waypoint number labels.
///
/// A symbol layer without an explicit `text-font` falls back to the style
/// spec's default, `Open Sans Regular, Arial Unicode MS Regular`, which the
/// OpenFreeMap glyph endpoint does not serve: the request 404s, the glyph
/// dependency of the waypoint source's tiles is never satisfied, and MapLibre
/// then withholds the *whole* layout result for that source — so the circle
/// layer sharing it stays invisible as well. Every OpenFreeMap style ships
/// `Noto Sans Regular`, so name it explicitly.
const List<String> waypointLabelFont = <String>['Noto Sans Regular'];

/// `#RRGGBB` or `#RRGGBBAA` as a [Color], the inverse of [VelorkiColors.hex].
///
/// The palette travels as maplibre style strings, but the heading cone is
/// painted by us and needs a real colour back.
Color colorFromMapHex(String hex) {
  final digits = hex.startsWith('#') ? hex.substring(1) : hex;
  final value = int.tryParse(digits, radix: 16);
  if (value == null) return const Color(0xFF000000);
  return switch (digits.length) {
    6 => Color(0xFF000000 | value),
    8 => Color((value >>> 8) | ((value & 0xFF) << 24)),
    _ => const Color(0xFF000000),
  };
}

/// Attribution string handed to the raster source, so the native SDK's own
/// attribution sheet lists CyclOSM even though our chip draws it separately.
const String _cyclosmAttribution =
    '© OpenStreetMap contributors, tiles by CyclOSM';

/// How long the puck takes to walk from one fix to the next.
///
/// A recording fix arrives about once a second; drawing the puck straight at
/// each one makes it hop. Walking it there over most of that second is what
/// makes the dot look like it is riding rather than teleporting.
const Duration puckInterpolationDuration = Duration(milliseconds: 800);

/// How many steps that walk is drawn in. Twelve is smooth enough to read as
/// motion and cheap enough to write twelve times a second.
const int puckInterpolationSteps = 12;

/// How wide the white outline around each wind arrow is, in pixels.
const double windArrowHaloWidth = 2;

/// How wide the dark rim round the rider badge of a chart's cursor is, in
/// logical pixels: as wide as the rim of the handle it stands for.
const double routeCursorRimPx = 2;

/// How far apart, in logical pixels, stops are drawn as one bubble.
const double stopsClusterRadiusPx = 50;

/// The last zoom at which stops are gathered into bubbles; from the next
/// zoom on every stop is its own pin. MapLibre gathers them in the source's
/// tiles of each whole zoom up to this one, so from 16.0 every stop is
/// drawn on its own: with every stop of the chosen kinds loaded, a town
/// centre at 14 or 15 was a heap of pins.
const double stopsClusterMaxZoom = 15;

/// How close to a tap, in logical pixels, the bubble tapped is looked for:
/// as wide as the widest bubble.
const double stopsClusterHitPx = 24;

/// A tap on a bubble of stops zooms in no further than this.
const double stopsClusterTapMaxZoom = 16;

/// The most groups of stops the map gathers each into bubbles of their own:
/// a source and three layers each. The groups past the first
/// [stopGroupsMax] - 1 share the last, [stopGroupMore].
const int stopGroupsMax = 13;

/// The group the stops of every group past the first [stopGroupsMax] - 1
/// are gathered in.
const String stopGroupMore = 'more';

/// The groups the stops are gathered in on the map, bottom to top: [wanted]
/// in its order, then any group of [stops] not among them by name, the
/// ones past [stopGroupsMax] - 1 together as [stopGroupMore].
@visibleForTesting
List<String> stopGroupLayout(List<String> wanted, Iterable<MapPoi> stops) {
  final order = <String>[];
  for (final group in wanted) {
    if (!order.contains(group)) order.add(group);
  }
  final extra = <String>{
    for (final stop in stops)
      if (stop.group case final group? when !order.contains(group)) group,
  }.toList()..sort();
  order.addAll(extra);
  if (order.length <= stopGroupsMax) return order;
  return <String>[...order.take(stopGroupsMax - 1), stopGroupMore];
}

/// The group of [layout] the stop of [group] is drawn in: its own, or
/// [stopGroupMore] when it has none there; `null` for a stop of no group.
String? _stopGroupIn(List<String> layout, String? group) {
  if (group == null) return null;
  return layout.contains(group) ? group : stopGroupMore;
}

/// A jump longer than this is not riding.
///
/// The first fix after a tunnel, a cold start or an OS cache comes from far
/// away; walking the puck across half a city would look like a bug, so it is
/// simply put where it belongs.
const double puckTeleportMeters = 100;

/// The slice of maplibre_gl's [ml.MapLibreMapController] the adapter drives.
///
/// The plugin controller only exists behind a platform view, so in
/// `flutter test` there is nothing to talk to and every member below is a
/// method channel call. Naming the handful the adapter actually uses lets the
/// layer choreography — the z-order, the caching, the self-healing after the
/// native side dropped a source — be driven by a recording fake instead.
abstract class MapLibreStyleOps {
  /// Creates a GeoJSON source called [sourceId] holding [geojson].
  Future<void> addGeoJsonSource(String sourceId, Map<String, dynamic> geojson);

  /// Replaces the data of an existing GeoJSON source. This is the cheap call
  /// routes and waypoints are built on: one message however long the line.
  ///
  /// `false` when the platform answered in a way [tolerateMapGone] had to
  /// swallow, so the data did not necessarily reach the style.
  Future<bool> setGeoJsonSource(String sourceId, Map<String, dynamic> geojson);

  /// Creates a non-GeoJSON source; for Velorki that is only the CyclOSM
  /// raster tiles.
  Future<void> addSource(String sourceId, ml.SourceProperties properties);

  /// Creates an image source called [sourceId]: one picture, [bytes],
  /// stretched over [corners]. The clouds are such pictures.
  Future<void> addImageSource(
    String sourceId,
    Uint8List bytes,
    ml.LatLngQuad corners,
  );

  /// Adds the style layer [layerId] drawing [sourceId].
  ///
  /// [belowLayerId] is what keeps the route lines under the puck, and
  /// [enableInteraction] decides whether a layer's features can be dragged —
  /// only the waypoint circles want that. [filter] limits the layer to the
  /// features it matches, [minzoom] to the zooms from it on.
  Future<void> addLayer(
    String sourceId,
    String layerId,
    ml.LayerProperties properties, {
    String? belowLayerId,
    bool enableInteraction = true,
    Object? filter,
    double? minzoom,
  });

  /// Every layer id of the style, bottom to top: the base map's and ours.
  Future<List<String>> getLayerIds();

  /// Removes the layer [layerId]; a source can only go once nothing draws it.
  Future<void> removeLayer(String layerId);

  /// Removes the source [sourceId].
  Future<void> removeSource(String sourceId);

  /// Rewrites the paint and layout properties of [layerId], which is how a
  /// palette change and a new accuracy ring reach the map without a reload.
  Future<void> setLayerProperties(
    String layerId,
    ml.LayerProperties properties,
  );

  /// Shows or hides [layerId] — cheaper than adding and removing the overlay.
  Future<void> setLayerVisibility(String layerId, bool visible);

  /// Every source id the native style currently holds. MapLibre drops a
  /// source silently, so asking is the only way to notice.
  Future<List<String>> getSourceIds();

  /// Registers [bytes] as the style image [name], replacing any image already
  /// under that name. The heading cone is a bitmap we paint ourselves.
  ///
  /// With [sdf] the image is a signed distance field the style colours
  /// itself (`icon-color`, `icon-halo-color`).
  Future<void> addImage(String name, Uint8List bytes, {bool sdf = false});

  /// Flies the camera to [update], over [duration] when one is given.
  Future<void> animateCamera(ml.CameraUpdate update, {Duration? duration});

  /// Jumps the camera to [update], for moves that should not be watched.
  Future<void> moveCamera(ml.CameraUpdate update);

  /// Where the camera last reported itself, `null` before the first frame.
  ml.CameraPosition? get cameraPosition;

  /// The area currently on screen. Throws once the platform view is gone.
  Future<ml.LatLngBounds> getVisibleRegion();

  /// The features of [layerIds] the renderer has actually drawn within
  /// [radiusPx] logical pixels of [at], as GeoJSON maps. A symbol whose image
  /// the style lacks is not drawn, so it is not among them.
  Future<List<Map<String, dynamic>>> renderedFeaturesNear(
    ml.LatLng at,
    double radiusPx,
    List<String> layerIds,
  );

  /// The zoom at which the cluster [clusterId] of the clustered GeoJSON
  /// source [sourceId] splits into its children; 0 when it is not one.
  Future<int> clusterExpansionZoom(String sourceId, int clusterId);

  /// The plugin's own list of feature drag listeners. It is a plain list, so
  /// the adapter registers and unregisters by adding to and removing from it
  /// rather than by holding a subscription.
  List<ml.OnFeatureDragCallback> get onFeatureDrag;

  /// The plugin's feature tap listeners, same shape as [onFeatureDrag].
  List<ml.OnFeatureInteractionCallback> get onFeatureTapped;
}

/// Completes [op] as if it had succeeded when the platform says there was
/// nothing to do: `true` when [op] completed, `false` when its answer was
/// tolerated.
///
/// These answers mean exactly that: `MAP_NOT_READY` and `STYLE_NOT_READY`,
/// when the view or its style is gone or not yet loaded under the map (a
/// recreated activity, a page popped mid-write, a theme change mid-write)
/// and a fresh style or map, whose style-loaded callback replays everything,
/// is on its way; `MAP_DISPOSED` (or a missing plugin implementation), when
/// the view has already been torn down; and `LAYER_ALREADY_EXISTS` and
/// `SOURCE_ALREADY_EXISTS` ("already exists"), when a style reload kept a
/// source or layer the adapter had written off.
/// All used to surface as unhandled exceptions from fire-and-forget calls
/// and take an integration test down; none is worth reporting.
Future<bool> tolerateMapGone(
  Future<void> Function() op, [
  String what = 'write',
]) async {
  // Every write to a map goes through here: the store pictures wait for no
  // write under way and the map gone idle after the last one (MapDrawn).
  final write = MapDrawn.writing(what);
  try {
    await op();
    return true;
  } on MissingPluginException {
    return false;
  } on PlatformException catch (e) {
    if (const <String>{
      'MAP_NOT_READY',
      'STYLE_NOT_READY',
      'MAP_DISPOSED',
      'LAYER_ALREADY_EXISTS',
      'SOURCE_ALREADY_EXISTS',
    }.contains(e.code)) {
      return false;
    }
    if ((e.message ?? '').contains('already exists')) return false;
    // A source or layer the style no longer has: the style is on its way
    // out under us, and the style-loaded callback that follows replays
    // everything onto the new one. (The adapter's own not-found handling
    // still matters for the fakes that stand in for the plugin.)
    if (isStyleGoneError(e)) return false;
    rethrow;
  } finally {
    MapDrawn.changed(write);
  }
}

/// Whether [e] says the style no longer has what the call addressed, or no
/// longer is: iOS answers with `SOURCE_NOT_FOUND`, `LAYER_NOT_FOUND_ERROR`
/// or `STYLE_NOT_READY` while a look change tears the old style down under
/// the adapter.
bool isStyleGoneError(PlatformException e) {
  final code = e.code.toLowerCase();
  return code.contains('not_found') || e.code == 'STYLE_NOT_READY';
}

/// How long a read of the style ([styleRead]) is given.
const Duration styleReadTimeout = Duration(seconds: 10);

/// [call], a read of the style's sources or layers, or the error a style
/// that is gone answers with if it has not answered in [styleReadTimeout].
///
/// The iOS plugin answers those two reads not at all while the map has no
/// style (a change of look, between the old style and the new), which left
/// a Dart future pending for good: the stops drawn then never were, and a
/// store picture waited out its limit on them.
Future<T> styleRead<T>(Future<T> call) => call.timeout(
  styleReadTimeout,
  onTimeout: () => throw PlatformException(code: 'STYLE_NOT_READY'),
);

/// [MapLibreStyleOps] forwarding one for one to a real plugin controller.
///
/// Nothing but the forwarding lives here: every decision the adapter makes
/// stays in the adapter, where a test can reach it. Two things are added,
/// both facts about the platform view rather than the adapter's state:
/// [tolerateMapGone] around every write, and in a browser what the web
/// plugin does not do as the phones do: the features' string ids carried
/// as a promoted property ([withPromotedIds]), which maplibre-gl-js would
/// otherwise drop, and image sources (which it does not implement) added as
/// an image source over a blob: URL of the picture.
class PluginMapLibreStyleOps implements MapLibreStyleOps {
  /// Wraps [map], the controller `MapLibreMap.onMapCreated` handed over.
  /// [imagePixelRatio] is the density the images it is given are painted at.
  PluginMapLibreStyleOps(this.map, {this.imagePixelRatio = 1.0});

  /// The wrapped plugin controller.
  final ml.MapLibreMapController map;

  /// Pixels per logical pixel of every image [addImage] is given.
  final double imagePixelRatio;

  /// In a browser, the URL each image source loads its picture from, let
  /// go when the source goes.
  final Map<String, String> _imageUrls = <String, String>{};

  @override
  Future<void> addGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojson,
  ) => tolerateMapGone(
    () => kIsWeb
        ? map.addGeoJsonSource(
            sourceId,
            withPromotedIds(geojson),
            promoteId: promotedIdProperty,
          )
        : map.addGeoJsonSource(sourceId, geojson),
    'addGeoJsonSource $sourceId',
  );

  @override
  Future<bool> setGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojson,
  ) => tolerateMapGone(
    () => map.setGeoJsonSource(
      sourceId,
      kIsWeb ? withPromotedIds(geojson) : geojson,
    ),
    'setGeoJsonSource $sourceId',
  );

  @override
  Future<void> addSource(String sourceId, ml.SourceProperties properties) =>
      tolerateMapGone(
        () => map.addSource(
          sourceId,
          kIsWeb && properties is ml.GeojsonSourceProperties
              ? properties.copyWith(
                  data: switch (properties.data) {
                    final Map<String, dynamic> geojson => withPromotedIds(
                      geojson,
                    ),
                    final other => other,
                  },
                  promoteId: properties.promoteId ?? promotedIdProperty,
                )
              : properties,
        ),
        'addSource $sourceId',
      );

  @override
  Future<void> addImageSource(
    String sourceId,
    Uint8List bytes,
    ml.LatLngQuad corners,
  ) => tolerateMapGone(() {
    if (!kIsWeb) return map.addImageSource(sourceId, bytes, corners);
    final url = _imageUrls[sourceId] = pngBytesUrl(bytes);
    List<double> corner(ml.LatLng at) => <double>[at.longitude, at.latitude];
    return map.addSource(
      sourceId,
      ml.ImageSourceProperties(
        url: url,
        coordinates: <List<double>>[
          corner(corners.topLeft),
          corner(corners.topRight),
          corner(corners.bottomRight),
          corner(corners.bottomLeft),
        ],
      ),
    );
  }, 'addImageSource $sourceId');

  @override
  Future<void> addLayer(
    String sourceId,
    String layerId,
    ml.LayerProperties properties, {
    String? belowLayerId,
    bool enableInteraction = true,
    Object? filter,
    double? minzoom,
  }) => tolerateMapGone(
    () => map.addLayer(
      sourceId,
      layerId,
      properties,
      belowLayerId: belowLayerId,
      enableInteraction: enableInteraction,
      filter: filter,
      minzoom: minzoom,
    ),
    'addLayer $layerId',
  );

  // The two reads the adapter makes on its way to a write count as one
  // under way too (MapDrawn): a route line asks for the sources first.
  @override
  Future<List<String>> getLayerIds() => MapDrawn.busy(
    'getLayerIds',
    () async => <String>[
      for (final id in await styleRead(map.getLayerIds())) id as String,
    ],
  );

  @override
  Future<void> removeLayer(String layerId) =>
      tolerateMapGone(() => map.removeLayer(layerId), 'removeLayer $layerId');

  @override
  Future<void> removeSource(String sourceId) => tolerateMapGone(() async {
    try {
      await map.removeSource(sourceId);
    } finally {
      final url = _imageUrls.remove(sourceId);
      if (url != null) releaseLocalFileUrl(url);
    }
  }, 'removeSource $sourceId');

  @override
  Future<void> setLayerProperties(
    String layerId,
    ml.LayerProperties properties,
  ) => tolerateMapGone(
    () => map.setLayerProperties(layerId, properties),
    'setLayerProperties $layerId',
  );

  @override
  Future<void> setLayerVisibility(String layerId, bool visible) =>
      tolerateMapGone(
        () => map.setLayerVisibility(layerId, visible),
        'setLayerVisibility $layerId',
      );

  @override
  Future<List<String>> getSourceIds() =>
      MapDrawn.busy('getSourceIds', () => styleRead(map.getSourceIds()));

  @override
  Future<void> addImage(String name, Uint8List bytes, {bool sdf = false}) =>
      tolerateMapGone(
        () => addImageAtRatio(
          name,
          imagePixelRatio,
          () => map.addImage(name, bytes, sdf),
        ),
        'addImage $name',
      );

  @override
  Future<void> animateCamera(ml.CameraUpdate update, {Duration? duration}) =>
      tolerateMapGone(
        () => map.animateCamera(update, duration: duration),
        'animateCamera',
      );

  @override
  Future<void> moveCamera(ml.CameraUpdate update) =>
      tolerateMapGone(() => map.moveCamera(update), 'moveCamera');

  @override
  ml.CameraPosition? get cameraPosition => map.cameraPosition;

  @override
  Future<ml.LatLngBounds> getVisibleRegion() => map.getVisibleRegion();

  @override
  Future<List<Map<String, dynamic>>> renderedFeaturesNear(
    ml.LatLng at,
    double radiusPx,
    List<String> layerIds,
  ) async {
    final point = await map.toScreenLocation(at);
    final features = await map.queryRenderedFeaturesInRect(
      Rect.fromCenter(
        center: Offset(point.x.toDouble(), point.y.toDouble()),
        width: radiusPx * 2,
        height: radiusPx * 2,
      ),
      layerIds,
      null,
    );
    return <Map<String, dynamic>>[
      for (final feature in features)
        if (feature is Map) Map<String, dynamic>.from(feature),
    ];
  }

  @override
  Future<int> clusterExpansionZoom(String sourceId, int clusterId) =>
      map.getClusterExpansionZoom(sourceId, clusterId);

  @override
  List<ml.OnFeatureDragCallback> get onFeatureDrag => map.onFeatureDrag;

  @override
  List<ml.OnFeatureInteractionCallback> get onFeatureTapped =>
      map.onFeatureTapped;
}

/// [MapController] over maplibre_gl's [ml.MapLibreMapController].
///
/// Routes, waypoints, the track and the puck are GeoJSON sources with style
/// layers rather than annotations: annotations go through a per-feature method
/// channel round trip, while a source swap is one call however long the line.
class MaplibreMapControllerAdapter implements MapController {
  /// Wraps the controller `MapLibreMap.onMapCreated` handed over.
  MaplibreMapControllerAdapter(
    ml.MapLibreMapController map, {
    String cyclosmTileUrl = '',
    double devicePixelRatio = 1.0,
    MapPalette palette = const MapPalette.classic(),
    RasterTone cyclosmTone = lightCyclosmTone,
    bool weatherDark = false,
    WeatherOpacity weatherOpacity = const WeatherOpacity(radar: 1, clouds: 1),
  }) : this.withOps(
         PluginMapLibreStyleOps(map, imagePixelRatio: devicePixelRatio),
         cyclosmTileUrl: cyclosmTileUrl,
         devicePixelRatio: devicePixelRatio,
         palette: palette,
         cyclosmTone: cyclosmTone,
         weatherDark: weatherDark,
         weatherOpacity: weatherOpacity,
       );

  /// Drives [ops] instead of a plugin controller, so the layer work can be
  /// exercised without a platform view.
  MaplibreMapControllerAdapter.withOps(
    this._ops, {
    this.cyclosmTileUrl = '',
    this.devicePixelRatio = 1.0,
    MapPalette palette = const MapPalette.classic(),
    RasterTone cyclosmTone = lightCyclosmTone,
    bool weatherDark = false,
    WeatherOpacity weatherOpacity = const WeatherOpacity(radar: 1, clouds: 1),
    this.cycleMapSwapDelay = const Duration(milliseconds: 400),
    this.weatherSwapDelay = const Duration(seconds: 2),
  }) : _palette = palette, // ignore: prefer_initializing_formals
       _cyclosmTone = cyclosmTone, // ignore: prefer_initializing_formals
       _weatherDark = weatherDark, // ignore: prefer_initializing_formals
       _weatherOpacity = weatherOpacity; // ignore: prefer_initializing_formals

  /// How long a weather layer's old frame stays under the new one: the new
  /// tiles come over the network, and taking the old away at once would
  /// leave the map bare until they arrive.
  final Duration weatherSwapDelay;

  /// How long an old cycle map stays under a new one: the map loads the new
  /// file on a thread of its own, and taking the old away at once would
  /// leave the ways bare for a frame or two.
  final Duration cycleMapSwapDelay;

  final MapLibreStyleOps _ops;
  MapPalette _palette;

  /// The map view's size in logical pixels, set by the view as it lays out;
  /// what a padded [moveTo] measures its offset against. `null` until the
  /// first layout, when a padding is simply ignored.
  Size? viewSize;
  RasterTone _cyclosmTone;

  /// Screen density the style images (markers, stops, cycle map signs, wind
  /// arrows, the heading cone) are rasterised at.
  final double devicePixelRatio;

  /// The colours the layers are drawn with.
  MapPalette get palette => _palette;

  /// The raster paint the CyclOSM overlay is drawn with: the tone of the map
  /// look on screen, chosen by the owner (see [cyclosmToneFor]).
  RasterTone get cyclosmTone => _cyclosmTone;

  /// CyclOSM XYZ template, `{s}` included; empty disables the overlay.
  final String cyclosmTileUrl;

  final Map<String, RouteLineStyle> _routeLines = <String, RouteLineStyle>{};
  // What the map should show, replayed after a style (re)load and used to
  // re-create a source the native side has dropped.
  final Map<String, List<LatLng>> _routePoints = <String, List<LatLng>>{};
  // The style of every remembered route, so a replay after a style reload
  // draws a preview as a preview; `_routeLines` only knows what exists.
  final Map<String, RouteLineStyle> _routeStyles = <String, RouteLineStyle>{};
  List<MapWaypoint> _waypoints = const <MapWaypoint>[];
  List<MapPoi> _pois = const <MapPoi>[];
  List<MapTurnMarker> _turns = const <MapTurnMarker>[];
  List<MapPoi> _stops = const <MapPoi>[];

  /// Counts the calls to [setWaypoints], [setPois] and [setTurnMarkers], so
  /// a call that finds a newer one made while it awaited the platform
  /// leaves the source to that one. The last call wins, however the calls
  /// finish: a tab clearing the map while the next tab draws on it must not
  /// wipe what the next one drew, nor an old draw come back over a clear.
  int _waypointsCall = 0;
  int _poisCall = 0;
  int _turnsCall = 0;
  int _stopsCall = 0;

  /// The groups of the last [setStops].
  List<String> _stopGroups = const <String>[];

  /// The groups of stops whose source and layers the style holds, bottom to
  /// top, each with the offset its bubbles stand off by.
  final List<String> _stopGroupsInStyle = <String>[];
  final Map<String, Offset> _stopGroupFans = <String, Offset>{};

  /// What each group's source, and the source of the stops of no group
  /// (under the key `''`), was last written with, so a write that leaves a
  /// group as it was writes nothing to it.
  final Map<String, List<MapPoi>> _stopsWritten = <String, List<MapPoi>>{};

  /// For each source (by group, `''` for no group), the index in [_stops]
  /// of the stop each of its features stands for, in feature order.
  Map<String, List<int>> _stopIndices = const <String, List<int>>{};

  /// The look of each group's bubbles, as registered with the style: the
  /// colour and glyph of its first stop.
  final Map<String, (MapPoiKind, IconData?)> _stopGroupLooks =
      <String, (MapPoiKind, IconData?)>{};

  /// Stop writes, one after another: a group's layers are added and
  /// removed in order, never by two writes at once.
  Future<void> _stopsQueue = Future<void>.value();

  @override
  void Function(int index)? onStopTapped;

  @override
  void Function(int index)? onPoiTapped;

  @override
  void Function(int index)? onTurnTapped;
  LatLng? _searchPin;
  String? _searchPinLabel;

  // The rider badge as last asked for, and whether a write of it is on its
  // way: a sweeping finger asks far faster than the platform draws, so the
  // asks that come during a write make one more write, of the last of them.
  LatLng? _routeCursor;
  bool _routeCursorWriting = false;
  bool _routeCursorAgain = false;
  // The plain track as asked for, append-only so one more fix does not copy
  // the ride behind it. The tail of it is written to `trackSource`; full
  // chunks move into immutable power-of-two parts in sources of their own.
  AppendOnlyList<LatLng> _track = AppendOnlyList<LatLng>();
  // The two ways of drawing the track share one source and one layer, so only
  // one of them is ever set; `_trackColoured` is what the layer currently
  // paints with, so a recording does not rewrite the paint on every fix.
  List<TrackSegment> _trackSegments = const <TrackSegment>[];
  bool _trackColoured = false;
  // Track writes are serialised and coalesced: snapshots arrive faster than
  // a platform write may answer, and only the newest state is worth drawing.
  bool _trackWriteRunning = false;
  bool _trackWriteDirty = false;
  int _trackWriteVersion = 0;
  final Map<int, Completer<void>> _trackWriteWaiters = <int, Completer<void>>{};
  Object? _renderedTrackSeries;
  int _renderedTrackLength = 0;
  final Map<int, LiveTrackPart> _renderedTrackParts = <int, LiveTrackPart>{};
  // Bottom to top in the style: each new part goes directly under the tail,
  // over the parts already there. The first is the anchor the routes that stay
  // under the recording are put under, so none can slip between the tail and
  // a committed part.
  final List<int> _trackPartLevelsInStyle = <int>[];
  int _styleEpoch = 0;
  // The wind on the planned route, replayed after a style reload.
  List<WindSegment> _routeWind = const <WindSegment>[];
  // The rain or the gradient on the planned route, the same.
  List<ColouredSegment> _routeColours = const <ColouredSegment>[];
  // Hysteresis and circular averaging for the heading cone, so it neither
  // blinks nor spins while the rider rolls along at walking pace.
  final HeadingSmoother _headingSmoother = HeadingSmoother();
  // Where the puck is drawn right now, and the ticker walking it towards the
  // newest fix; see [setPosition].
  LatLng? _puckPosition;
  Timer? _puckWalk;
  BoundingBox? _visibleBounds;
  bool _cyclosmVisible = false;
  // The cycle map: the file on the map, the parts shown, and the
  // generations of its source the style holds, newest last. A new file is
  // a new source under new layer ids, the old one going once the new one
  // has drawn; see [setCycleMap].
  String? _cycleMapPath;
  Set<CycleMapPart> _cycleMapParts = defaultCycleMapParts;
  final List<int> _cycleGenerations = <int>[];
  // The URL each generation's source loads its file from.
  final Map<int, String> _cycleUrls = <int, String>{};
  int _nextCycleGeneration = 0;
  Future<void> _cycleMapTurn = Future<void>.value();
  String? _cycleAnchor;
  bool _cycleAnchorKnown = false;
  bool _cycleImagesAdded = false;
  // The weather layers: the ones asked for, replayed after a style reload,
  // and the generations the style holds of each, oldest first: one a
  // frame, a source under a layer, shown or kept unseen. A new frame shown
  // is a new generation over the old one, which goes once the new one has
  // had time to load; a frame kept unseen is shown by its opacity alone;
  // see [setWeatherLayers].
  List<WeatherLayer> _weatherWanted = const <WeatherLayer>[];
  final Map<String, List<_WeatherGeneration>> _weatherDrawn =
      <String, List<_WeatherGeneration>>{};
  // The weather layers in the style, bottom to top: each style layer's id
  // and the weather layer it draws.
  final List<(String, String)> _weatherStack = <(String, String)>[];
  int _nextWeatherGeneration = 0;
  Future<void> _weatherTurn = Future<void>.value();
  bool _weatherDark;
  WeatherOpacity _weatherOpacity;
  bool _weatherOpacityBusy = false;
  bool _weatherOpacityAgain = false;
  final ValueNotifier<List<String>> _weatherAttributions =
      ValueNotifier<List<String>>(const <String>[]);
  // The wind arrows asked for, replayed after a style reload; whether this
  // style has their source and layer, and their image.
  WindArrows? _windWanted;
  bool _windAdded = false;
  bool _windImageAdded = false;
  Future<void> _windTurn = Future<void>.value();
  bool _attached = false;
  bool _disposed = false;

  @override
  ValueChanged<LatLng>? onTap;

  @override
  ValueChanged<LatLng>? onLongPress;

  @override
  void Function(int index, LatLng position)? onWaypointDragged;

  @override
  void Function(int index)? onWaypointTapped;

  // A drag ends with a release the platform also reports as a tap, and a
  // tap on a marker arrives as a map click too; both would add a waypoint.
  DateTime? _lastDragEnd;
  DateTime? _lastFeatureTap;
  bool _dragging = false;
  static const Duration _clickShadow = Duration(milliseconds: 600);

  @override
  VoidCallback? onCameraIdle;

  final List<VoidCallback> _cameraIdleListeners = <VoidCallback>[];

  @override
  void addCameraIdleListener(VoidCallback listener) =>
      _cameraIdleListeners.add(listener);

  @override
  void removeCameraIdleListener(VoidCallback listener) =>
      _cameraIdleListeners.remove(listener);

  /// Whether [attachToStyle] has run and the layers exist.
  bool get isAttached => _attached;

  @override
  bool get isReady => _attached;

  /// Creates the sources and layers. Call once per loaded style, from
  /// `onStyleLoadedCallback`: a style change drops every layer we added.
  ///
  /// A disposed adapter does nothing: its successor, built for the style that
  /// replaced its own, draws everything. A late write that finds its source
  /// gone must not rebuild the layers onto that successor's style in the
  /// middle of the successor's own attach.
  Future<void> attachToStyle() =>
      MapDrawn.busy('attachToStyle', () => _attachToStyleNow());

  Future<void> _attachToStyleNow() async {
    if (_disposed) return;
    final styleEpoch = ++_styleEpoch;
    _attached = false;
    _coneRegistered = false;
    _routeLines.clear();
    MapDrawn.routeLinesOn(this, const <int>[]);
    // A fresh style holds no cycle map; the replay adds the last one.
    _cycleGenerations.clear();
    _cycleUrls.values.forEach(releaseLocalFileUrl);
    _cycleUrls.clear();
    _cycleAnchorKnown = false;
    _cycleImagesAdded = false;
    // Nor any weather; the replay adds what is wanted.
    _weatherDrawn.clear();
    _weatherStack.clear();
    _windAdded = false;
    _windImageAdded = false;
    // A fresh style holds none of our bitmaps; the replay registers the
    // ones the markers still need.
    _glyphImages.clear();
    _stopImages.clear();
    _stopGroupLooks.clear();
    _stopGroupsInStyle.clear();
    _stopGroupFans.clear();
    _stopsWritten.clear();
    // A fresh style draws the track in the plain colour until something asks
    // for the speed ramp again, and holds none of the live track's committed
    // parts. The replay builds them from the remembered line.
    _trackColoured = false;
    _trackPartLevelsInStyle.clear();
    _renderedTrackSeries = null;
    _renderedTrackLength = 0;
    _renderedTrackParts.clear();
    // A fresh style has no puck, so the next fix is drawn where it is rather
    // than walked there from wherever the old one stood.
    _puckWalk?.cancel();
    _puckWalk = null;
    _puckPosition = null;
    _ops.onFeatureDrag.remove(_handleFeatureDrag);
    _ops.onFeatureDrag.add(_handleFeatureDrag);
    _ops.onFeatureTapped.remove(_handleFeatureTapped);
    _ops.onFeatureTapped.add(_handleFeatureTapped);

    await _addCyclosmLayer();
    // A fix for the base style, not ours: nothing else reads it, and a style
    // that has the image already only keeps its own.
    try {
      await _ops.addImage(
        townDotImage,
        buildTownDotImage(devicePixelRatio: devicePixelRatio),
      );
    } on Object {
      // Without it the base map only misses its town dots.
    }

    final layers = _baseLayerProperties();
    Future<void> add(
      String sourceId,
      String layerId, {
      bool enableInteraction = false,
      Object? filter,
    }) => _ops.addLayer(
      sourceId,
      layerId,
      layers[layerId]!,
      enableInteraction: enableInteraction,
      filter: filter,
    );

    await _ops.addGeoJsonSource(
      MapLayerIds.trackSource,
      emptyFeatureCollection(),
    );
    await add(MapLayerIds.trackSource, MapLayerIds.trackLayer);

    // Stops around the map or along the route: under the puck, the route's
    // own points and its places, which all matter more than a tap nearby.
    // Clustered: zoomed out over a town, stops close together are one
    // counted bubble; from [stopsClusterMaxZoom] + 1 every stop is its own.
    await _ops.addSource(
      MapLayerIds.stopsSource,
      ml.GeojsonSourceProperties(
        data: emptyFeatureCollection(),
        cluster: true,
        clusterRadius: stopsClusterRadiusPx,
        clusterMaxZoom: stopsClusterMaxZoom,
      ),
    );
    // Stops and bubbles are symbols, disc and all, so they fade in and out
    // with the map's placement instead of popping. Each stop's picture is
    // registered as the stops arrive; the bubble's, one for all, here.
    await add(
      MapLayerIds.stopsSource,
      MapLayerIds.stopsLayer,
      enableInteraction: true,
      filter: MarkerLayers.isNotCluster,
    );
    await add(
      MapLayerIds.stopsSource,
      MapLayerIds.stopsLabelLayer,
      filter: MarkerLayers.isNotCluster,
    );
    await _addStopClusterImage();
    await add(
      MapLayerIds.stopsSource,
      MapLayerIds.stopsClusterLayer,
      enableInteraction: true,
      filter: MarkerLayers.isCluster,
    );

    // The wind on the planned route: over every route line, which is
    // inserted under it, and under the puck and the markers.
    await _ops.addGeoJsonSource(
      MapLayerIds.routeWindSource,
      emptyFeatureCollection(),
    );
    await add(MapLayerIds.routeWindSource, MapLayerIds.routeWindLayer);
    // The rain or the gradient on it, each stretch in its own colour, in the
    // same place: only one of the wind and these is drawn.
    await _ops.addGeoJsonSource(
      MapLayerIds.routeColourSource,
      emptyFeatureCollection(),
    );
    await add(MapLayerIds.routeColourSource, MapLayerIds.routeColourLayer);

    // The rider badge of a chart's cursor: over the route lines, the wind
    // on them and the track, under the puck and the markers. A symbol, so
    // its picture comes first.
    await _ops.addGeoJsonSource(
      MapLayerIds.routeCursorSource,
      emptyFeatureCollection(),
    );
    await _addRouteCursorImage();
    await add(MapLayerIds.routeCursorSource, MapLayerIds.routeCursorLayer);

    await _ops.addGeoJsonSource(
      MapLayerIds.positionSource,
      emptyFeatureCollection(),
    );
    await add(MapLayerIds.positionSource, MapLayerIds.positionAccuracyLayer);
    // The cone is a symbol, so its bitmap has to exist before the layer that
    // names it; re-registering under the same name replaces it.
    await _addHeadingConeImage();
    await add(MapLayerIds.positionSource, MapLayerIds.positionHeadingLayer);
    await add(MapLayerIds.positionSource, MapLayerIds.positionHaloLayer);
    await add(MapLayerIds.positionSource, MapLayerIds.positionDotLayer);

    await _ops.addGeoJsonSource(
      MapLayerIds.waypointsSource,
      emptyFeatureCollection(),
    );
    // The touch target: an invisible disc twice the marker's size. It is the
    // only interactive waypoint layer, so a tap or a drag is reported once,
    // and a finger on a dense screen still hits it.
    await add(
      MapLayerIds.waypointsSource,
      MapLayerIds.waypointsHitLayer,
      enableInteraction: true,
    );
    await add(MapLayerIds.waypointsSource, MapLayerIds.waypointsCircleLayer);
    // What a point on the route stands for, on its disc. Nothing sits beside
    // a disc: a glyph next to the name ran into the text at small sizes.
    await add(MapLayerIds.waypointsSource, MapLayerIds.waypointsIconLayer);
    // The number, for a point whose disc carries no icon. A point that has
    // one carries its number in the label instead, so it is written once.
    await add(MapLayerIds.waypointsSource, MapLayerIds.waypointsLabelLayer);
    await add(MapLayerIds.waypointsSource, MapLayerIds.waypointsNameLayer);

    // The route's points of interest: small discs in the colour of their
    // kind, the name above each. Under the waypoints, so a start marker on a
    // water fountain still reads as the start.
    await _ops.addGeoJsonSource(
      MapLayerIds.poisSource,
      emptyFeatureCollection(),
    );
    // Turn markers, for a screen that reads the route: small dots in the
    // route's own colour, under the points of interest.
    await _ops.addGeoJsonSource(
      MapLayerIds.turnsSource,
      emptyFeatureCollection(),
    );
    await add(
      MapLayerIds.turnsSource,
      MapLayerIds.turnsLayer,
      enableInteraction: true,
    );
    await add(
      MapLayerIds.poisSource,
      MapLayerIds.poisCircleLayer,
      enableInteraction: true,
    );
    // What the place is, on its disc. A point whose feature carries no icon
    // simply keeps the plain disc.
    await add(MapLayerIds.poisSource, MapLayerIds.poisIconLayer);
    await add(MapLayerIds.poisSource, MapLayerIds.poisLabelLayer);

    // The searched place: a pin in the preview colour with the place name,
    // shown until the rider makes it a start, a destination, or drops it.
    await _ops.addGeoJsonSource(
      MapLayerIds.searchPinSource,
      emptyFeatureCollection(),
    );
    await add(MapLayerIds.searchPinSource, MapLayerIds.searchPinLayer);
    await add(MapLayerIds.searchPinSource, MapLayerIds.searchPinLabelLayer);

    _attached = true;
    await _refreshVisibleBounds();
    await _replay(styleEpoch);
  }

  /// Re-applies the cached waypoints, track and route lines after a style
  /// load dropped every source.
  Future<void> _replay(int styleEpoch) async {
    // Not waited for: an old frame's swap may still hold the weather's turn.
    if (_weatherWanted.isNotEmpty) {
      unawaited(setWeatherLayers(_weatherWanted));
    }
    if (_windWanted != null) unawaited(setWindArrows(_windWanted));
    if (_cycleMapPath != null) await setCycleMap(_cycleMapPath);
    if (_waypoints.isNotEmpty) await setWaypoints(_waypoints);
    if (_pois.isNotEmpty) await setPois(_pois);
    if (_turns.isNotEmpty) await setTurnMarkers(_turns);
    if (_stops.isNotEmpty) await setStops(_stops, groups: _stopGroups);
    if (_searchPin != null) {
      await setSearchPin(_searchPin, label: _searchPinLabel);
    }
    if (_routeCursor != null) await setRouteCursor(_routeCursor);
    if (_track.isNotEmpty || _trackSegments.isNotEmpty) {
      if (_reattaching) {
        await _writeDesiredTrack(styleEpoch: styleEpoch);
      } else {
        await _queuedTrackWrite();
      }
    }
    if (_routeWind.isNotEmpty) await setRouteWind(_routeWind);
    if (_routeColours.isNotEmpty) await setRouteColours(_routeColours);
    final lines = Map<String, List<LatLng>>.of(_routePoints);
    for (final entry in lines.entries) {
      await setRouteLine(
        entry.key,
        entry.value,
        style: _routeStyles[entry.key] ?? RouteLineStyle.main,
      );
    }
  }

  /// Whether the native style still has [sourceId]. MapLibre only logs when
  /// a source vanished, so the adapter asks before updating.
  /// Whether the style has [sourceId]; `null` when the platform would not
  /// say (a style mid-swap, a view already gone).
  Future<bool?> _hasSource(String sourceId) async {
    try {
      final ids = await _ops.getSourceIds();
      return ids.contains(sourceId);
    } catch (_) {
      return null;
    }
  }

  /// Names of the marker glyphs registered with the style so far.
  final Set<String> _glyphImages = <String>{};

  /// Registers the glyph of every icon of [icons] the style has not got
  /// yet, so the symbol layers have a picture to draw by the time the
  /// features naming it arrive: two pictures, one at the chosen point's
  /// size and one at an ordinary point's, as [MarkerLayers.glyphImage]
  /// names them.
  ///
  /// A glyph that cannot be drawn is skipped: the marker then wears its
  /// plain disc, which is what it wore before there were icons at all.
  Future<void> _addMarkerGlyphs(Iterable<IconData?> icons) async {
    for (final icon in icons) {
      if (icon == null) continue;
      final name = markerGlyphName(icon);
      if (!_glyphImages.add(name)) continue;
      try {
        // Light on the disc's colour, with a faint dark outline so it still
        // reads on a pale one. Each size drawn as it is shown, never scaled.
        for (final (imageName, sizePx, haloPx) in <(String, double, double)>[
          (name, markerGlyphOnDiscSizePx, markerGlyphHaloPx),
          (
            markerGlyphUnselectedName(icon),
            markerGlyphUnselectedSizePx,
            markerGlyphUnselectedHaloPx,
          ),
        ]) {
          final bytes = await buildMarkerGlyphImage(
            icon: icon,
            color: colorFromMapHex(palette.waypointStroke),
            haloColor: const Color(0x59000000),
            devicePixelRatio: devicePixelRatio,
            sizePx: sizePx,
            haloPx: haloPx,
          );
          if (_disposed) return;
          await _ops.addImage(imageName, bytes);
        }
      } on Object catch (error) {
        _glyphImages.remove(name);
        debugPrint('velorki: marker glyph failed: $error');
      }
    }
  }

  /// Draws every registered glyph again in the new palette's colours.
  Future<void> _redrawMarkerGlyphs() async {
    final icons = <IconData>{
      for (final w in _waypoints) ?w.icon,
      for (final poi in _pois) ?poi.icon,
    };
    _glyphImages.clear();
    await _addMarkerGlyphs(icons);
  }

  /// Names of the stop pictures registered with the style so far.
  final Set<String> _stopImages = <String>{};

  /// The colour of a stop of [kind], as the points of interest wear it.
  String _poiColor(MapPoiKind kind) => switch (kind) {
    MapPoiKind.danger => palette.poiDanger,
    MapPoiKind.water => palette.poiWater,
    MapPoiKind.food => palette.poiFood,
    MapPoiKind.generic => palette.poiGeneric,
  };

  /// Registers the picture of every stop of [stops] the style has not got
  /// yet: its disc in its kind's colour, or the chosen colour and size for
  /// the chosen stop, with its glyph on it, named as
  /// [MarkerLayers.stopImageName] names it.
  ///
  /// A picture that cannot be drawn is skipped and tried again with the
  /// next write of the stops.
  Future<void> _addStopImages(Iterable<MapPoi> stops) async {
    for (final stop in stops) {
      final icon = stop.icon;
      final name = MarkerLayers.stopImageName(
        stop.selected ? 'selected' : stop.kind.name,
        icon == null ? null : markerGlyphName(icon),
      );
      if (!_stopImages.add(name)) continue;
      try {
        final bytes = await buildDiscMarkerImage(
          icon: icon,
          fill: colorFromMapHex(
            stop.selected ? palette.routePreview : _poiColor(stop.kind),
          ),
          stroke: colorFromMapHex(palette.waypointStroke),
          radiusPx: stop.selected
              ? MarkerLayers.stopDiscSelectedRadiusPx
              : MarkerLayers.stopDiscRadiusPx,
          strokePx: MarkerLayers.stopStrokePx,
          // The chosen point's glyph, or a smaller one with its thickening
          // shrunk alike, drawn at the size it is shown at.
          glyphPx: stop.selected
              ? markerGlyphOnDiscSizePx
              : markerGlyphOnDiscSizePx * MarkerLayers.stopGlyphScale,
          glyphBoldPx: stop.selected
              ? markerDiscGlyphBoldPx
              : markerDiscGlyphBoldPx * MarkerLayers.stopGlyphScale,
          glyphColor: colorFromMapHex(palette.waypointStroke),
          devicePixelRatio: devicePixelRatio,
        );
        if (_disposed) return;
        await _ops.addImage(name, bytes);
      } on Object catch (error) {
        _stopImages.remove(name);
        debugPrint('velorki: stop marker failed: $error');
      }
    }
  }

  /// Draws every registered stop picture again in the new palette's
  /// colours.
  Future<void> _redrawStopImages() async {
    _stopImages.clear();
    await _addStopImages(_stops);
  }

  /// Registers the bubbles of a cluster of stops: the accent with the stop
  /// discs' rim, one picture per radius, each drawn at its own size. Again
  /// on every palette change; `addImage` under the same name replaces the
  /// bitmap.
  Future<void> _addStopClusterImage() async {
    try {
      for (final radiusPx in MarkerLayers.clusterRadiiPx) {
        final bytes = await buildDiscMarkerImage(
          fill: colorFromMapHex(palette.stopCluster),
          stroke: colorFromMapHex(palette.waypointStroke),
          radiusPx: radiusPx,
          strokePx: MarkerLayers.stopStrokePx,
          devicePixelRatio: devicePixelRatio,
        );
        if (_disposed) return;
        await _ops.addImage(MarkerLayers.clusterImageName(radiusPx), bytes);
      }
    } on Object catch (error) {
      // Bubbles go missing until the next attach or palette change; the
      // single stops still draw.
      debugPrint('velorki: stop cluster bubble failed: $error');
    }
  }

  /// Registers the rider badge of a chart's cursor: the handle's disc in the
  /// palette's colours with the rider on it, the size of a chosen marker
  /// and drawn as the stop discs are. Again on every palette change;
  /// `addImage` under the same name replaces the bitmap.
  Future<void> _addRouteCursorImage() async {
    try {
      final bytes = await buildDiscMarkerImage(
        icon: riderCursorIcon,
        fill: colorFromMapHex(palette.routeCursor),
        stroke: colorFromMapHex(palette.waypointStroke),
        radiusPx: markerDiscSelectedRadiusPx,
        strokePx: routeCursorRimPx,
        glyphColor: colorFromMapHex(palette.routeCursorGlyph),
        devicePixelRatio: devicePixelRatio,
      );
      if (_disposed) return;
      await _ops.addImage(MapLayerIds.routeCursorImage, bytes);
    } on Object catch (error) {
      // The badge goes missing until the next attach or palette change.
      debugPrint('velorki: route cursor badge failed: $error');
    }
  }

  /// Rasterises the heading cone in the palette's position colour and hands
  /// it to the style. Called on attach and again whenever the palette
  /// changes: `addImage` under an existing name replaces the bitmap.
  ///
  /// The bitmap is worked out on the CPU, never on the GPU, so this completes
  /// the same in the background as in the foreground; see
  /// [buildHeadingConeImage].
  Future<void> _addHeadingConeImage() async {
    final Uint8List bytes;
    try {
      bytes = buildHeadingConeImage(
        color: colorFromMapHex(palette.positionDot),
        devicePixelRatio: devicePixelRatio,
      );
    } on Object catch (error) {
      // A missing cone is a cosmetic loss; the dot and ring still draw.
      debugPrint('velorki: heading cone image failed: $error');
      _coneRegistered = false;
      return;
    }
    try {
      await _ops.addImage(headingConeImageName, bytes);
      _coneRegistered = true;
    } on Object catch (error) {
      // Tried again with the next fix that has a cone to draw.
      _coneRegistered = false;
      debugPrint('velorki: heading cone image not registered: $error');
    }
  }

  /// Whether the style has the cone bitmap, as far as the adapter knows.
  bool _coneRegistered = false;

  Future<void> _addCyclosmLayer() async {
    final tiles = expandTileTemplate(cyclosmTileUrl);
    if (tiles.isEmpty) return;
    await _ops.addSource(
      MapLayerIds.cyclosmSource,
      ml.RasterSourceProperties(
        tiles: tiles,
        tileSize: 256,
        minzoom: 0,
        maxzoom: 20,
        attribution: _cyclosmAttribution,
      ),
    );
    await _ops.addLayer(
      MapLayerIds.cyclosmSource,
      MapLayerIds.cyclosmLayer,
      _cyclosmTone.layerProperties(
        visibility: _cyclosmVisible ? 'visible' : 'none',
      ),
      enableInteraction: false,
    );
  }

  /// Re-paints the CyclOSM overlay in [tone], e.g. after the rider switched
  /// to the night map or changed how the overlay is treated there.
  ///
  /// A look change normally swaps the base style, and the style-loaded
  /// callback builds a fresh adapter that adds the overlay in the new tone.
  /// This is the other path — the overlay setting changing on its own, and
  /// the moment before a style reload lands — where the layer is still there
  /// and only its paint has to change.
  Future<void> setCyclosmTone(RasterTone tone) async {
    if (tone == _cyclosmTone) return;
    _cyclosmTone = tone;
    if (!_attached || expandTileTemplate(cyclosmTileUrl).isEmpty) return;
    try {
      await _ops.setLayerProperties(
        MapLayerIds.cyclosmLayer,
        tone.layerProperties(),
      );
    } on PlatformException {
      // The old style is on its way out; the next `attachToStyle` adds the
      // overlay in the tone set above.
    }
  }

  // ---------------------------------------------------------------- camera

  @override
  Future<void> moveTo(
    LatLng center, {
    double? zoom,
    double? bearing,
    bool animate = true,
    Duration? duration,
    EdgeInsets padding = EdgeInsets.zero,
  }) async {
    // The padding becomes an offset of the target: MapLibre's camera has
    // no padding of its own for a plain move, but the world is a known
    // number of pixels wide at the zoom the move ends at.
    final size = viewSize;
    final endZoom = zoom ?? _ops.cameraPosition?.zoom;
    if (padding != EdgeInsets.zero && size != null && endZoom != null) {
      center = offsetCenter(
        center,
        size: size,
        padding: padding,
        zoom: endZoom,
        bearing: bearing ?? _ops.cameraPosition?.bearing ?? 0,
      );
    }
    // Only a full camera position carries a bearing, and it carries the zoom
    // and the tilt with it, so those have to be filled in from the live
    // camera or the move would flatten them to the defaults.
    final update = bearing != null
        ? ml.CameraUpdate.newCameraPosition(
            ml.CameraPosition(
              target: _toMl(center),
              zoom: zoom ?? _ops.cameraPosition?.zoom ?? 0,
              bearing: bearing,
              tilt: _ops.cameraPosition?.tilt ?? 0,
            ),
          )
        : zoom == null
        ? ml.CameraUpdate.newLatLng(_toMl(center))
        : ml.CameraUpdate.newLatLngZoom(_toMl(center), zoom);
    if (animate) {
      await _ops.animateCamera(update, duration: duration);
    } else {
      await _ops.moveCamera(update);
    }
  }

  @override
  Future<void> fitBounds(
    BoundingBox bounds, {
    EdgeInsets padding = const EdgeInsets.all(48),
  }) async {
    // Worked out here once the view's size is known: MapLibre's own bounds
    // camera on iOS spreads per-side padding evenly, so a route fitted
    // above a card landed under it. Before the first layout the map's own
    // fit is the only one possible.
    final size = viewSize;
    if (size != null) {
      final camera = fitCamera(bounds, size: size, padding: padding);
      await _ops.animateCamera(
        ml.CameraUpdate.newCameraPosition(
          ml.CameraPosition(
            target: _toMl(camera.center),
            zoom: camera.zoom,
            // A fit is north-up, as the map's own would be.
            bearing: 0,
            tilt: 0,
          ),
        ),
      );
      return;
    }
    await _ops.animateCamera(
      ml.CameraUpdate.newLatLngBounds(
        _toMlBounds(bounds),
        left: padding.left,
        top: padding.top,
        right: padding.right,
        bottom: padding.bottom,
      ),
    );
  }

  @override
  LatLng? get center {
    final target = _ops.cameraPosition?.target;
    return target == null ? null : LatLng(target.latitude, target.longitude);
  }

  @override
  double? get zoom => _ops.cameraPosition?.zoom;

  @override
  double? get bearing => _ops.cameraPosition?.bearing;

  @override
  BoundingBox? get visibleBounds => _visibleBounds;

  // ------------------------------------------------------------ route lines

  /// One route line's writes and removals, in the order they were asked
  /// for. A removal still taking its source down while the next write for
  /// the same id looked for that source found it, refreshed it, and lost
  /// it a moment later to the removal: the line was gone and its owner
  /// none the wiser. Every id has its own queue; different lines do not
  /// wait for each other.
  final Map<String, Future<void>> _routeLineQueue = <String, Future<void>>{};

  Future<void> _queuedRouteLine(String id, Future<void> Function() op) {
    final next = (_routeLineQueue[id] ?? Future<void>.value()).then(
      (_) => op(),
    );
    _routeLineQueue[id] = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<void> setRouteLine(
    String id,
    List<LatLng> points, {
    RouteLineStyle style = RouteLineStyle.main,
  }) {
    // Remembered even before the style is ready: the replay after
    // `attachToStyle` draws it, so owners need not push it twice.
    _routePoints[id] = List<LatLng>.unmodifiable(points);
    _routeStyles[id] = style;
    return _queuedRouteLine(id, () => _setRouteLineNow(id, points, style));
  }

  Future<void> _setRouteLineNow(
    String id,
    List<LatLng> points,
    RouteLineStyle style,
  ) async {
    // Taken away again while this waited its turn, or no style to draw on:
    // nothing to do now; the replay after the next attach draws what is
    // remembered.
    if (!_attached || !_routePoints.containsKey(id)) return;
    final sourceId = MapLayerIds.routeSource(id);
    final layerId = MapLayerIds.routeLayer(id);
    final data = lineFeatureCollection(
      points,
      properties: <String, dynamic>{'id': id, 'style': style.name},
    );
    var previous = _routeLines[id];
    final present = await _hasSource(sourceId);
    if (previous != null && present == false) {
      _routeLines.remove(id);
      previous = null;
    }
    try {
      if (previous == null && present == true) {
        // The style kept the line through a reload the adapter treated as
        // a fresh start (`attachToStyle` forgets every line). Adding it
        // again would clash with what is there; refreshing it is what was
        // meant.
        await _ops.setGeoJsonSource(sourceId, data);
        await _ops.setLayerProperties(
          MapLayerIds.routeCasingLayer(id),
          _casingProperties(style),
        );
        await _ops.setLayerProperties(layerId, _lineProperties(style, id));
      } else if (previous == null) {
        await _addRouteLine(id, sourceId, layerId, data, style);
      } else {
        await _ops.setGeoJsonSource(sourceId, data);
        if (previous != style) {
          await _ops.setLayerProperties(
            MapLayerIds.routeCasingLayer(id),
            _casingProperties(style),
          );
          await _ops.setLayerProperties(layerId, _lineProperties(style, id));
        }
      }
      _routeLines[id] = style;
    } on PlatformException catch (e) {
      // iOS refuses a write to a source or layer the style has dropped
      // (Android keeps quiet), and a look change tears the old style down
      // piece by piece while the adapter is still writing. The line is
      // drawn afresh once; if the style is really going, the replay after
      // the next style load draws it anyway.
      if (!isStyleGoneError(e)) rethrow;
      _routeLines.remove(id);
      try {
        await _addRouteLine(id, sourceId, layerId, data, style);
        _routeLines[id] = style;
      } on PlatformException catch (e) {
        if (!isStyleGoneError(e)) rethrow;
      }
    } finally {
      _publishRouteLines();
    }
  }

  /// Adds the source and the two layers of a route line.
  Future<void> _addRouteLine(
    String id,
    String sourceId,
    String layerId,
    Map<String, dynamic> data,
    RouteLineStyle style,
  ) async {
    await _ops.addGeoJsonSource(sourceId, data);
    // Under the wind on the route, the puck and the markers; an alternative
    // also under the whole track and, since every chosen route sits above the
    // track, under the chosen route, whatever order they arrive in. A ride
    // page draws the route it followed that way, so the ridden track stays
    // the subject. With committed parts present the bottom one is the anchor:
    // inserting under the tail alone would put a later route over those parts.
    final below =
        style == RouteLineStyle.alternative || style == RouteLineStyle.original
        ? (_trackPartLevelsInStyle.isEmpty
              ? MapLayerIds.trackLayer
              : MapLayerIds.trackPartLayer(_trackPartLevelsInStyle.first))
        : MapLayerIds.routeWindLayer;
    // A dark casing under the line keeps any accent readable on any map
    // style: lime on a green park, orange on a yellow road.
    await _ops.addLayer(
      sourceId,
      MapLayerIds.routeCasingLayer(id),
      _casingProperties(style),
      belowLayerId: below,
      enableInteraction: false,
    );
    await _ops.addLayer(
      sourceId,
      layerId,
      _lineProperties(style, id),
      belowLayerId: below,
      enableInteraction: false,
    );
  }

  @override
  Future<void> removeRouteLine(String id) {
    _routePoints.remove(id);
    _routeStyles.remove(id);
    return _queuedRouteLine(id, () => _removeRouteLineNow(id));
  }

  /// The point count of each route line written to the map.
  /// Tells [MapDrawn] which route lines this map has. A write that ends
  /// after [dispose] (a theme change swaps the style, and with it the
  /// adapter) says nothing: its line is on a style that is gone, and a stale
  /// entry would count as the new style's line.
  void _publishRouteLines() {
    if (_disposed) return;
    MapDrawn.routeLinesOn(this, _drawnRouteLengths());
  }

  List<int> _drawnRouteLengths() => <int>[
    for (final id in _routeLines.keys) _routePoints[id]?.length ?? 0,
  ];

  Future<void> _removeRouteLineNow(String id) async {
    // Set again while this waited its turn: the write after it draws.
    if (_routePoints.containsKey(id)) return;
    if (!_attached || _routeLines.remove(id) == null) return;
    _publishRouteLines();
    await _ops.removeLayer(MapLayerIds.routeLayer(id));
    await _ops.removeLayer(MapLayerIds.routeCasingLayer(id));
    await _ops.removeSource(MapLayerIds.routeSource(id));
  }

  @override
  Future<void> clearRouteLines() async {
    for (final id in _routeLines.keys.toList()) {
      await removeRouteLine(id);
    }
  }

  ml.LineLayerProperties _lineProperties(RouteLineStyle style, [String? id]) =>
      switch (style) {
        RouteLineStyle.main => ml.LineLayerProperties(
          // A chosen alternative (`main-2`) keeps its own colour on top.
          lineColor: id == null || !_isVariantId(id)
              ? palette.routeMain
              : _alternativeColour(id),
          lineWidth: 5.0,
          lineOpacity: 1.0,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        RouteLineStyle.alternative => ml.LineLayerProperties(
          lineColor: id == null
              ? palette.routeAlternative
              : _alternativeColour(id),
          lineWidth: 4.0,
          lineOpacity: 0.85,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        RouteLineStyle.preview => ml.LineLayerProperties(
          lineColor: palette.routePreview,
          lineWidth: 4.0,
          lineOpacity: 0.9,
          lineCap: 'round',
          lineJoin: 'round',
          lineDasharray: <double>[2, 1.5],
        ),
        RouteLineStyle.original => ml.LineLayerProperties(
          lineColor: palette.routeOriginal,
          lineWidth: 4.0,
          lineOpacity: 0.5,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        // A hazard's colour, dashed: a road the route keeps off.
        RouteLineStyle.avoided => ml.LineLayerProperties(
          lineColor: palette.poiDanger,
          lineWidth: 4.0,
          lineOpacity: 0.9,
          lineCap: 'butt',
          lineJoin: 'round',
          lineDasharray: <double>[1.5, 1.5],
        ),
        // The route's own colour, dimmed: still the route, just not current.
        RouteLineStyle.stale => ml.LineLayerProperties(
          lineColor: id == null || !_isVariantId(id)
              ? palette.routeMain
              : _alternativeColour(id),
          lineWidth: 5.0,
          lineOpacity: 0.4,
          lineCap: 'round',
          lineJoin: 'round',
        ),
      };

  /// Whether [id] names a numbered variant (`alt-2`, `main-2`).
  static bool _isVariantId(String id) => RegExp(r'-\d+$').hasMatch(id);

  /// `alt-2` → the third alternative colour; anything else → the fallback.
  String _alternativeColour(String id) {
    final match = RegExp(r'(\d+)$').firstMatch(id);
    final colours = palette.routeAlternatives;
    if (match == null || colours.isEmpty) return palette.routeAlternative;
    return colours[int.parse(match.group(1)!) % colours.length];
  }

  /// The casing drawn under a route line: wider, dark, translucent.
  ml.LineLayerProperties _casingProperties(RouteLineStyle style) =>
      switch (style) {
        RouteLineStyle.main => ml.LineLayerProperties(
          lineColor: palette.routeMainCasing,
          lineWidth: 9.0,
          lineOpacity: 0.55,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        RouteLineStyle.alternative => ml.LineLayerProperties(
          lineColor: palette.routeMainCasing,
          lineWidth: 7.0,
          lineOpacity: 0.3,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        RouteLineStyle.preview => ml.LineLayerProperties(
          lineColor: palette.routeMainCasing,
          lineWidth: 7.0,
          lineOpacity: 0.45,
          lineCap: 'round',
          lineJoin: 'round',
          lineDasharray: <double>[2, 1.5],
        ),
        // Faint enough to read as a trace: no casing.
        RouteLineStyle.original => ml.LineLayerProperties(
          lineColor: palette.routeMainCasing,
          lineWidth: 6.0,
          lineOpacity: 0.0,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        // Dashes of another width would not line up: no casing.
        RouteLineStyle.avoided => ml.LineLayerProperties(
          lineColor: palette.routeMainCasing,
          lineWidth: 4.0,
          lineOpacity: 0.0,
          lineCap: 'butt',
          lineJoin: 'round',
        ),
        RouteLineStyle.stale => ml.LineLayerProperties(
          lineColor: palette.routeMainCasing,
          lineWidth: 9.0,
          lineOpacity: 0.2,
          lineCap: 'round',
          lineJoin: 'round',
        ),
      };

  /// Recolours every layer for [palette], e.g. after the accent changed
  /// without a style reload.
  Future<void> setPalette(MapPalette palette) =>
      MapDrawn.busy('setPalette', () => _setPaletteNow(palette));

  Future<void> _setPaletteNow(MapPalette palette) async {
    if (palette == _palette) return;
    _palette = palette;
    // A disposed adapter's layers belong to the adapter that replaced it.
    if (!_attached || _disposed) return;
    try {
      await _recolour(palette);
    } on PlatformException {
      // The style is on its way out (a theme switch swaps the map style in
      // the same frame it changes the palette): the next `attachToStyle`
      // draws every layer with the palette set above.
    }
  }

  Future<void> _recolour(MapPalette palette) async {
    // Every base layer is written whole; see [_baseLayerProperties].
    for (final entry in _baseLayerProperties().entries) {
      await _ops.setLayerProperties(entry.key, entry.value);
    }
    for (final level in List<int>.of(_trackPartLevelsInStyle)) {
      await _ops.setLayerProperties(
        MapLayerIds.trackPartLayer(level),
        _trackPartProperties(),
      );
    }
    // The cone, the marker glyphs and the stops are bitmaps, not style
    // colours, so they have to be drawn again.
    await _addStopClusterImage();
    await _addRouteCursorImage();
    await _addHeadingConeImage();
    await _redrawMarkerGlyphs();
    await _redrawStopImages();
    await _recolourStopGroups();
    await _recolourCycleMap();
    if (_windAdded) {
      await _ops.setLayerProperties(MapLayerIds.windLayer, _windProperties());
    }
    // A copy: the variants can come or go during the awaits below. A line
    // gone meanwhile is skipped, one still there drawn as it is now.
    for (final key in List<String>.of(_routeLines.keys)) {
      final line = _routeLines[key];
      if (line == null) continue;
      await _ops.setLayerProperties(
        MapLayerIds.routeCasingLayer(key),
        _casingProperties(line),
      );
      await _ops.setLayerProperties(
        MapLayerIds.routeLayer(key),
        _lineProperties(line, key),
      );
    }
  }

  /// Every layer [attachToStyle] adds, with everything it is drawn with in
  /// the current palette.
  ///
  /// The one table both the attach and a recolour read, and complete on
  /// purpose: on iOS `setLayerProperties` resets every property it is not
  /// given to the style default, so a recolour that sent only the colours
  /// shrank the puck's dot, took its white ring, thinned the track to a
  /// hairline and emptied the markers' labels.
  Map<String, ml.LayerProperties> _baseLayerProperties() {
    final markers = _markers;
    return <String, ml.LayerProperties>{
      MapLayerIds.trackLayer: _trackProperties(),
      // As wide as the main route, which it lies on.
      MapLayerIds.routeWindLayer: ml.LineLayerProperties(
        lineColor: <Object>[
          'match',
          <Object>['get', 'w'],
          'head',
          palette.windHead,
          'cross',
          palette.windCross,
          'tail',
          palette.windTail,
          palette.windCalm,
        ],
        lineWidth: 5.0,
        lineOpacity: 1.0,
        lineCap: 'round',
        lineJoin: 'round',
      ),
      // The colours each stretch carries: the rain map's, the gradient's.
      MapLayerIds.routeColourLayer: ml.LineLayerProperties(
        lineColor: <Object>[
          'to-color',
          <Object>['get', 'c'],
        ],
        lineWidth: 5.0,
        lineOpacity: 1.0,
        lineCap: 'round',
        lineJoin: 'round',
      ),
      // The badge as drawn, never scaled, and always shown: it is where
      // the rider's finger is, whatever it covers.
      MapLayerIds.routeCursorLayer: ml.SymbolLayerProperties(
        iconImage: MapLayerIds.routeCursorImage,
        iconAllowOverlap: true,
        iconIgnorePlacement: true,
      ),
      MapLayerIds.positionAccuracyLayer: _accuracyProperties(),
      MapLayerIds.positionHeadingLayer: ml.SymbolLayerProperties(
        iconImage: headingConeImageName,
        iconAnchor: 'bottom',
        iconRotate: <Object>['get', 'heading'],
        // The cone points along a compass course, so it turns with the map
        // rather than staying upright on the screen.
        iconRotationAlignment: 'map',
        iconAllowOverlap: true,
        iconIgnorePlacement: true,
        // No course worth drawing means no cone; the property is simply
        // absent from the feature then.
        iconOpacity: <Object>[
          'case',
          <Object>['has', 'heading'],
          1,
          0,
        ],
      ),
      MapLayerIds.positionHaloLayer: ml.CircleLayerProperties(
        circleRadius: 14.0,
        circleColor: palette.positionDot,
        circleOpacity: 0.18,
      ),
      MapLayerIds.positionDotLayer: ml.CircleLayerProperties(
        circleRadius: 8.0,
        circleColor: palette.positionDot,
        circleStrokeWidth: 3.0,
        circleStrokeColor: '#FFFFFF',
      ),
      MapLayerIds.waypointsHitLayer: const ml.CircleLayerProperties(
        circleRadius: 22.0,
        circleOpacity: 0.0,
      ),
      MapLayerIds.waypointsCircleLayer: markers.disc(
        color: _waypointColorExpression(),
        strokeWidth: 2.5,
      ),
      MapLayerIds.waypointsIconLayer: markers.glyph(),
      MapLayerIds.waypointsLabelLayer: markers.number(),
      MapLayerIds.waypointsNameLayer: markers.name(field: 'label'),
      MapLayerIds.turnsLayer: ml.CircleLayerProperties(
        circleRadius: 5.0,
        circleColor: palette.routeMain,
        circleStrokeWidth: 2.0,
        circleStrokeColor: palette.waypointStroke,
      ),
      MapLayerIds.poisCircleLayer: markers.disc(
        color: _poiColorExpression(),
        strokeWidth: 2,
      ),
      MapLayerIds.poisIconLayer: markers.glyph(),
      MapLayerIds.stopsLayer: markers.stop(),
      MapLayerIds.stopsLabelLayer: markers.name(
        field: 'name',
        chosenOnly: true,
      ),
      MapLayerIds.stopsClusterLayer: markers.clusterBubble(),
      MapLayerIds.poisLabelLayer: markers.name(field: 'name'),
      MapLayerIds.searchPinLayer: ml.CircleLayerProperties(
        circleRadius: 9.0,
        circleColor: palette.routePreview,
        circleStrokeWidth: 2.5,
        circleStrokeColor: palette.waypointStroke,
      ),
      MapLayerIds.searchPinLabelLayer: ml.SymbolLayerProperties(
        textField: <Object>['get', 'label'],
        textFont: waypointLabelFont,
        textSize: 13.0,
        textOffset: <Object>[0, -1.6],
        textAnchor: 'bottom',
        textColor: palette.waypointLabel,
        textHaloColor: palette.waypointLabelHalo,
        textHaloWidth: 1.2,
        textAllowOverlap: true,
        textIgnorePlacement: true,
      ),
    };
  }

  /// Everything the track line is drawn with, in the flat colour of a
  /// recording or the speed ramp of a finished ride.
  ml.LineLayerProperties _trackProperties() =>
      _trackLineProperties(_trackLineColor());

  /// The committed parts of a live line are always in the flat recording
  /// colour, even while the tail source is re-used for a finished ride's
  /// speed ramp (by then every part is gone).
  ml.LineLayerProperties _trackPartProperties() =>
      _trackLineProperties(palette.track);

  ml.LineLayerProperties _trackLineProperties(Object lineColor) =>
      ml.LineLayerProperties(
        lineColor: lineColor,
        lineWidth: 4.0,
        lineOpacity: 0.9,
        lineCap: 'round',
        lineJoin: 'round',
      );

  /// How every point on the map is drawn, in this palette's colours.
  MarkerLayers get _markers => MarkerLayers(palette);

  List<Object> _poiColorExpression() => <Object>[
    'match',
    <Object>['get', 'kind'],
    'danger',
    palette.poiDanger,
    'water',
    palette.poiWater,
    'food',
    palette.poiFood,
    palette.poiGeneric,
  ];

  List<Object> _waypointColorExpression() => <Object>[
    'match',
    <Object>['get', 'kind'],
    'start',
    palette.waypointStart,
    'end',
    palette.waypointEnd,
    palette.waypointVia,
  ];

  // -------------------------------------------------------------- features

  @override
  Future<void> setWaypoints(List<MapWaypoint> waypoints) =>
      MapDrawn.busy('setWaypoints', () => _setWaypointsNow(waypoints));

  Future<void> _setWaypointsNow(List<MapWaypoint> waypoints) async {
    _waypoints = List<MapWaypoint>.unmodifiable(waypoints);
    final call = ++_waypointsCall;
    if (!_attached) return;
    if (await _hasSource(MapLayerIds.waypointsSource) == false) {
      // The style dropped our sources without a style-loaded callback;
      // rebuild everything and let the replay draw the waypoints.
      await attachToStyle();
      return;
    }
    if (call != _waypointsCall) return;
    await _addMarkerGlyphs(waypoints.map((w) => w.icon));
    if (call != _waypointsCall) return;
    await _writeBaseSource(
      MapLayerIds.waypointsSource,
      waypointsFeatureCollection(
        waypoints,
        draggable: onWaypointDragged != null,
      ),
    );
  }

  @override
  Future<void> setTurnMarkers(List<MapTurnMarker> turns) async {
    _turns = List<MapTurnMarker>.unmodifiable(turns);
    final call = ++_turnsCall;
    if (!_attached) return;
    if (await _hasSource(MapLayerIds.turnsSource) == false) {
      await attachToStyle();
      return;
    }
    if (call != _turnsCall) return;
    await _writeBaseSource(
      MapLayerIds.turnsSource,
      turnsFeatureCollection(turns),
    );
  }

  @override
  Future<void> setPois(List<MapPoi> pois) =>
      MapDrawn.busy('setPois', () => _setPoisNow(pois));

  Future<void> _setPoisNow(List<MapPoi> pois) async {
    _pois = List<MapPoi>.unmodifiable(pois);
    final call = ++_poisCall;
    if (!_attached) return;
    if (await _hasSource(MapLayerIds.poisSource) == false) {
      await attachToStyle();
      return;
    }
    if (call != _poisCall) return;
    await _addMarkerGlyphs(pois.map((poi) => poi.icon));
    if (call != _poisCall) return;
    await _writeBaseSource(MapLayerIds.poisSource, poisFeatureCollection(pois));
  }

  @override
  Future<void> setStops(
    List<MapPoi> stops, {
    List<String> groups = const <String>[],
  }) => MapDrawn.busy('setStops', () => _setStopsNow(stops, groups: groups));

  Future<void> _setStopsNow(
    List<MapPoi> stops, {
    List<String> groups = const <String>[],
  }) async {
    _stops = List<MapPoi>.unmodifiable(stops);
    _stopGroups = List<String>.unmodifiable(groups);
    final call = ++_stopsCall;
    if (!_attached) return;
    if (await _hasSource(MapLayerIds.stopsSource) == false) {
      await attachToStyle();
      return;
    }
    if (call != _stopsCall) return;
    final write = _stopsQueue.then((_) => _writeStops(call));
    _stopsQueue = write.catchError((Object _) {});
    await write;
  }

  /// Draws the stops of the last [setStops], unless a newer call is queued
  /// behind this one ([call]): each group into a clustered source of its
  /// own, the stops of no group into the base stops source. Only a source
  /// whose stops changed is written; a group no longer wanted loses its
  /// source and layers, a new one gets them in its place in the order.
  Future<void> _writeStops(int call) async {
    if (call != _stopsCall || !_attached || _disposed) return;
    final stops = _stops;
    final layout = stopGroupLayout(_stopGroups, stops);
    final byGroup = <String, List<MapPoi>>{
      '': <MapPoi>[],
      for (final group in layout) group: <MapPoi>[],
    };
    final indices = <String, List<int>>{
      for (final group in byGroup.keys) group: <int>[],
    };
    for (var i = 0; i < stops.length; i++) {
      final group = _stopGroupIn(layout, stops[i].group) ?? '';
      byGroup[group]!.add(stops[i]);
      indices[group]!.add(i);
    }
    try {
      await _addStopImages(stops);
      await _addStopGroupImages(byGroup);
      if (call != _stopsCall) return;
      await _layOutStopGroups(layout);
      if (call != _stopsCall) return;
      // From here the features and the taps on them agree.
      _stopIndices = indices;
      for (final entry in byGroup.entries) {
        final written = _stopsWritten[entry.key];
        if (written != null && listEquals(written, entry.value)) continue;
        // An empty group that never had a write has nothing to clear.
        if (written == null && entry.value.isEmpty && entry.key.isNotEmpty) {
          _stopsWritten[entry.key] = entry.value;
          continue;
        }
        await _writeBaseSource(
          entry.key.isEmpty
              ? MapLayerIds.stopsSource
              : MapLayerIds.stopGroupSource(entry.key),
          poisFeatureCollection(entry.value, featureId: stopFeatureId),
        );
        _stopsWritten[entry.key] = entry.value;
      }
    } on PlatformException catch (e) {
      // The style went under the write; its successor's replay draws them.
      if (!isStyleGoneError(e)) rethrow;
    }
  }

  /// Gives the style a source and layers for each group of [layout], in
  /// its order, under the stops of no group, and takes them away from a
  /// group no longer in it. Each group's bubbles stand off in its own
  /// direction ([MarkerLayers.groupFanOffset]), which moves when the number
  /// of groups changes.
  Future<void> _layOutStopGroups(List<String> layout) async {
    for (final group in List<String>.of(_stopGroupsInStyle)) {
      if (layout.contains(group)) continue;
      _stopGroupsInStyle.remove(group);
      _stopGroupFans.remove(group);
      _stopsWritten.remove(group);
      for (final layer in <String>[
        MapLayerIds.stopGroupClusterLayer(group),
        MapLayerIds.stopGroupLabelLayer(group),
        MapLayerIds.stopGroupLayer(group),
      ]) {
        await tolerateMapGone(() => _ops.removeLayer(layer));
      }
      await tolerateMapGone(
        () => _ops.removeSource(MapLayerIds.stopGroupSource(group)),
      );
    }
    final markers = MarkerLayers(palette);
    for (var i = 0; i < layout.length; i++) {
      final group = layout[i];
      final fan = MarkerLayers.groupFanOffset(i, layout.length);
      if (_stopGroupsInStyle.contains(group)) {
        if (_stopGroupFans[group] != fan) {
          _stopGroupFans[group] = fan;
          await _ops.setLayerProperties(
            MapLayerIds.stopGroupClusterLayer(group),
            markers.groupBubble(group, fan),
          );
        }
        continue;
      }
      // Under the next group already drawn, or under the stops of no
      // group: the order of [layout], the first lowest.
      final next = layout
          .skip(i + 1)
          .where(_stopGroupsInStyle.contains)
          .firstOrNull;
      final below = next == null
          ? MapLayerIds.stopsLayer
          : MapLayerIds.stopGroupLayer(next);
      final source = MapLayerIds.stopGroupSource(group);
      await _ops.addSource(
        source,
        ml.GeojsonSourceProperties(
          data: emptyFeatureCollection(),
          cluster: true,
          clusterRadius: stopsClusterRadiusPx,
          clusterMaxZoom: stopsClusterMaxZoom,
        ),
      );
      await _ops.addLayer(
        source,
        MapLayerIds.stopGroupLayer(group),
        markers.stop(),
        belowLayerId: below,
        filter: MarkerLayers.isNotCluster,
      );
      await _ops.addLayer(
        source,
        MapLayerIds.stopGroupLabelLayer(group),
        markers.name(field: 'name', chosenOnly: true),
        belowLayerId: below,
        enableInteraction: false,
        filter: MarkerLayers.isNotCluster,
      );
      await _ops.addLayer(
        source,
        MapLayerIds.stopGroupClusterLayer(group),
        markers.groupBubble(group, fan),
        belowLayerId: below,
        filter: MarkerLayers.isCluster,
      );
      _stopGroupFans[group] = fan;
      final at = next == null
          ? _stopGroupsInStyle.length
          : _stopGroupsInStyle.indexOf(next);
      _stopGroupsInStyle.insert(at, group);
    }
  }

  /// Registers the bubbles of every group of [byGroup] with stops that the
  /// style has not got yet: the disc and glyph of its first stop (a plain
  /// "more" for [stopGroupMore]) with a pill for the count, one picture
  /// per width of pill.
  Future<void> _addStopGroupImages(Map<String, List<MapPoi>> byGroup) async {
    for (final entry in byGroup.entries) {
      if (entry.key.isEmpty || entry.value.isEmpty) continue;
      if (_stopGroupLooks.containsKey(entry.key)) continue;
      final first = entry.value.first;
      final look = entry.key == stopGroupMore
          ? (MapPoiKind.generic, Icons.more_horiz)
          : (first.kind, first.icon);
      _stopGroupLooks[entry.key] = look;
      if (!await _drawStopGroupImages(entry.key, look)) {
        _stopGroupLooks.remove(entry.key);
      }
    }
  }

  /// Draws the bubbles of [group] in [look] and the palette's colours;
  /// `false` when they could not be drawn, to be tried again with the next
  /// write.
  Future<bool> _drawStopGroupImages(
    String group,
    (MapPoiKind, IconData?) look,
  ) async {
    try {
      for (var characters = 1; characters <= 3; characters++) {
        final bytes = await buildDiscMarkerImage(
          icon: look.$2,
          fill: colorFromMapHex(_poiColor(look.$1)),
          stroke: colorFromMapHex(palette.waypointStroke),
          radiusPx: MarkerLayers.groupDiscRadiusPx,
          strokePx: MarkerLayers.stopStrokePx,
          glyphPx: markerGlyphOnDiscSizePx * MarkerLayers.groupGlyphScale,
          glyphBoldPx: markerDiscGlyphBoldPx * MarkerLayers.groupGlyphScale,
          glyphColor: colorFromMapHex(palette.waypointStroke),
          badge: MarkerLayers.groupBadge(characters),
          badgeFill: colorFromMapHex(palette.stopCluster),
          devicePixelRatio: devicePixelRatio,
        );
        if (_disposed) return true;
        await _ops.addImage(
          MarkerLayers.groupImageName(group, characters),
          bytes,
        );
      }
      return true;
    } on Object catch (error) {
      debugPrint('velorki: stop group bubble failed: $error');
      return false;
    }
  }

  /// Draws the groups' bubbles and layers again in the new palette.
  Future<void> _recolourStopGroups() async {
    final markers = MarkerLayers(palette);
    // A copy: a style change during the awaits below changes the groups.
    for (final group in List<String>.of(_stopGroupsInStyle)) {
      await _ops.setLayerProperties(
        MapLayerIds.stopGroupLabelLayer(group),
        markers.name(field: 'name', chosenOnly: true),
      );
      await _ops.setLayerProperties(
        MapLayerIds.stopGroupClusterLayer(group),
        markers.groupBubble(group, _stopGroupFans[group] ?? Offset.zero),
      );
    }
    for (final entry in Map<String, (MapPoiKind, IconData?)>.of(
      _stopGroupLooks,
    ).entries) {
      await _drawStopGroupImages(entry.key, entry.value);
    }
  }

  /// Whether [attachToStyle] is running because a write found the style
  /// gone; stops a write during that rebuild from asking for another.
  bool _reattaching = false;

  /// Writes [data] into one of the sources [attachToStyle] creates.
  ///
  /// iOS refuses a write to a source the style has dropped with
  /// `sourceNotFound` (a look change tears the old style down before the
  /// style-loaded callback arrives). That is the same situation as the
  /// missing-source check above, so it is answered the same way: rebuild
  /// and let the replay draw everything. A write the plugin wrapper swallowed
  /// only answers `false`: the style-loaded callback owns that rebuild.
  Future<bool> _writeBaseSource(
    String sourceId,
    Map<String, dynamic> data, {
    int? styleEpoch,
  }) async {
    bool current() => styleEpoch == null || _styleWriteCurrent(styleEpoch);
    if (!current()) return false;
    var applied = false;
    var styleGone = false;
    try {
      applied = await _ops.setGeoJsonSource(sourceId, data);
    } on PlatformException catch (e) {
      if (!isStyleGoneError(e)) rethrow;
      styleGone = true;
    }
    if (!current()) return false;
    if (applied) return true;
    if (!styleGone || _reattaching || _disposed) return false;
    _reattaching = true;
    try {
      await attachToStyle();
    } finally {
      _reattaching = false;
    }
    return false;
  }

  bool _styleWriteCurrent(int epoch) => !_disposed && epoch == _styleEpoch;

  @override
  Future<void> setTrackLine(List<LatLng> points) {
    _track = points is AppendOnlyList<LatLng>
        ? points
        : AppendOnlyList<LatLng>.of(points);
    _trackSegments = const <TrackSegment>[];
    return _queuedTrackWrite();
  }

  @override
  Future<void> appendTrackLine(List<LatLng> points) {
    if (points.isEmpty) return Future<void>.value();
    _track = _trackSegments.isEmpty
        ? _track.appendAll(points)
        : AppendOnlyList<LatLng>.of(points);
    _trackSegments = const <TrackSegment>[];
    return _queuedTrackWrite();
  }

  @override
  Future<void> setTrackSegments(List<TrackSegment> segments) {
    _trackSegments = List<TrackSegment>.unmodifiable(segments);
    _track = AppendOnlyList<LatLng>();
    return _queuedTrackWrite();
  }

  /// Serialises track writes single-flight. Updates that arrive while one
  /// pass is on the platform channel set [_trackWriteDirty]; the pass then
  /// runs once more for all of them, reading the newest state rather than
  /// the list any one call arrived with.
  Future<void> _queuedTrackWrite() {
    final version = ++_trackWriteVersion;
    final completer = Completer<void>();
    _trackWriteWaiters[version] = completer;
    _trackWriteDirty = true;
    if (!_trackWriteRunning) {
      _trackWriteRunning = true;
      unawaited(_writeTrackQueue());
    }
    return completer.future;
  }

  Future<void> _writeTrackQueue() async {
    try {
      while (_trackWriteDirty) {
        _trackWriteDirty = false;
        final version = _trackWriteVersion;
        try {
          await _writeDesiredTrack();
          _completeTrackWrites(version);
        } on Object catch (error, stackTrace) {
          _completeTrackWrites(version, error: error, stackTrace: stackTrace);
        }
      }
    } finally {
      _trackWriteRunning = false;
    }
  }

  /// Completes every queued write up to [throughVersion]: later ones are
  /// states a pass already under way did not draw, so they wait for the
  /// follow-up their dirty flag caused.
  void _completeTrackWrites(
    int throughVersion, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    final completed = _trackWriteWaiters.keys
        .where((version) => version <= throughVersion)
        .toList();
    for (final version in completed) {
      final completer = _trackWriteWaiters.remove(version)!;
      if (error == null) {
        completer.complete();
      } else {
        completer.completeError(error, stackTrace);
      }
    }
  }

  Future<void> _writeDesiredTrack({int? styleEpoch}) async {
    if (!_attached || _disposed) return;
    final epoch = styleEpoch ?? _styleEpoch;
    final track = _track;
    final segments = _trackSegments;
    final hasTrackSource = await _hasSource(MapLayerIds.trackSource);
    if (!_styleWriteCurrent(epoch)) return;
    if (hasTrackSource == false) {
      // The style dropped our sources without a style-loaded callback. The
      // replay inside the rebuild writes the track directly rather than
      // queueing behind this very write, which would never finish.
      if (_reattaching) return;
      _reattaching = true;
      try {
        await attachToStyle();
      } finally {
        _reattaching = false;
      }
      return;
    }
    if (segments.isNotEmpty) {
      if (!await _removeTrackPartLevels(epoch)) return;
      if (!_styleWriteCurrent(epoch)) return;
      _renderedTrackSeries = null;
      _renderedTrackLength = 0;
      _renderedTrackParts.clear();
      await _setTrackColoured(true);
      if (!_styleWriteCurrent(epoch)) return;
      await _writeBaseSource(
        MapLayerIds.trackSource,
        trackSegmentsFeatureCollection(segments),
        styleEpoch: epoch,
      );
      return;
    }
    await _writeTrackLine(track, epoch);
  }

  /// Writes the plain live line: immutable power-of-two parts for what is
  /// committed, only the short tail again for an ordinary fix.
  Future<void> _writeTrackLine(AppendOnlyList<LatLng> track, int epoch) async {
    if (!_styleWriteCurrent(epoch)) return;
    var replaced = false;
    if (_renderedTrackSeries != track.series) {
      if (!await _removeTrackPartLevels(epoch)) return;
      if (!_styleWriteCurrent(epoch)) return;
      _renderedTrackParts.clear();
      _renderedTrackSeries = track.series;
      _renderedTrackLength = 0;
      replaced = true;
    }
    if (!replaced && _renderedTrackLength == track.length) return;
    await _setTrackColoured(false);
    if (!_styleWriteCurrent(epoch)) return;
    final layout = LiveTrackLayout.forPointCount(track.length);
    final levels = <int>{
      ..._renderedTrackParts.keys,
      ...layout.parts.keys,
    }.toList()..sort();

    // New and grown parts first. Until the tail is rewritten below it still
    // covers these points, so the line never opens a gap while the promotion
    // is under way.
    for (final level in levels) {
      final part = layout.parts[level];
      if (part == null || part == _renderedTrackParts[level]) continue;
      if (!await _ensureTrackPartLevel(level, epoch)) return;
      if (!_styleWriteCurrent(epoch)) return;
      final applied = await _writeBaseSource(
        MapLayerIds.trackPartSource(level),
        lineFeatureCollection(
          _trackRange(track, part.pointStart, part.pointEnd),
        ),
        styleEpoch: epoch,
      );
      if (!_styleWriteCurrent(epoch)) return;
      if (!applied) return;
      _renderedTrackParts[level] = part;
    }
    // A bit that disappeared in the promotion is only cleared once its
    // replacement exists. The empty layer itself stays: it may be needed again
    // a few seconds later, and an empty feature collection costs nothing to
    // paint.
    for (final level in levels) {
      if (layout.parts[level] != null ||
          !_renderedTrackParts.containsKey(level)) {
        continue;
      }
      final applied = await _writeBaseSource(
        MapLayerIds.trackPartSource(level),
        emptyFeatureCollection(),
        styleEpoch: epoch,
      );
      if (!_styleWriteCurrent(epoch)) return;
      if (!applied) return;
      _renderedTrackParts.remove(level);
    }

    final applied = await _writeBaseSource(
      MapLayerIds.trackSource,
      lineFeatureCollection(_trackRange(track, layout.tailStart, track.length)),
      styleEpoch: epoch,
    );
    if (!_styleWriteCurrent(epoch)) return;
    if (!applied) return;
    _renderedTrackLength = track.length;
  }

  Iterable<LatLng> _trackRange(List<LatLng> track, int start, int end) sync* {
    for (var i = start; i < end; i++) {
      yield track[i];
    }
  }

  Future<bool> _ensureTrackPartLevel(int level, int epoch) async {
    if (!_styleWriteCurrent(epoch)) return false;
    if (_trackPartLevelsInStyle.contains(level)) return true;
    final source = MapLayerIds.trackPartSource(level);
    await _ops.addGeoJsonSource(source, emptyFeatureCollection());
    if (!_styleWriteCurrent(epoch)) return false;
    // With the track itself: under its tail, so a followed route keeps the
    // order it has against the rest of the recording. Inserting here also
    // keeps every part above an alternative route, as the plain track is.
    // The parts draw the same contiguous line, so their order among
    // themselves does not matter.
    await _ops.addLayer(
      source,
      MapLayerIds.trackPartLayer(level),
      _trackPartProperties(),
      belowLayerId: MapLayerIds.trackLayer,
      enableInteraction: false,
    );
    if (!_styleWriteCurrent(epoch)) return false;
    _trackPartLevelsInStyle.add(level);
    return true;
  }

  /// Takes every committed live-line part off the map, for a replacement, a
  /// finished ride drawn as speed segments, or a clear.
  Future<bool> _removeTrackPartLevels(int epoch) async {
    for (final level in List<int>.of(_trackPartLevelsInStyle)) {
      if (!_styleWriteCurrent(epoch)) return false;
      try {
        await _ops.removeLayer(MapLayerIds.trackPartLayer(level));
      } on PlatformException catch (e) {
        if (!isStyleGoneError(e)) rethrow;
      }
      if (!_styleWriteCurrent(epoch)) return false;
      try {
        await _ops.removeSource(MapLayerIds.trackPartSource(level));
      } on PlatformException catch (e) {
        if (!isStyleGoneError(e)) rethrow;
      }
      if (!_styleWriteCurrent(epoch)) return false;
      _trackPartLevelsInStyle.remove(level);
    }
    return _styleWriteCurrent(epoch);
  }

  @override
  Future<void> setRouteWind(List<WindSegment> segments) async {
    _routeWind = List<WindSegment>.unmodifiable(segments);
    if (!_attached) return;
    if (await _hasSource(MapLayerIds.routeWindSource) == false) {
      await attachToStyle();
      return;
    }
    await _writeBaseSource(
      MapLayerIds.routeWindSource,
      windSegmentsFeatureCollection(segments),
    );
  }

  @override
  Future<void> clearRouteWind() => setRouteWind(const <WindSegment>[]);

  @override
  Future<void> setRouteColours(List<ColouredSegment> segments) async {
    _routeColours = List<ColouredSegment>.unmodifiable(segments);
    if (!_attached) return;
    if (await _hasSource(MapLayerIds.routeColourSource) == false) {
      await attachToStyle();
      return;
    }
    await _writeBaseSource(
      MapLayerIds.routeColourSource,
      colouredSegmentsFeatureCollection(segments),
    );
  }

  @override
  Future<void> clearRouteColours() =>
      setRouteColours(const <ColouredSegment>[]);

  /// Switches the track layer between the flat colour and the speed ramp,
  /// writing the paint only when it actually changes.
  Future<void> _setTrackColoured(bool coloured) async {
    if (_trackColoured == coloured) return;
    _trackColoured = coloured;
    await _ops.setLayerProperties(MapLayerIds.trackLayer, _trackProperties());
  }

  /// What the track layer paints with: one colour for a recording, the
  /// slow-to-fast ramp for a finished ride.
  Object _trackLineColor() => _trackColoured
      ? trackSpeedColorExpression(palette.trackSlow, palette.trackFast)
      : palette.track;

  @override
  Future<void> setPosition(
    LatLng? position, {
    double? accuracyM,
    double? headingDeg,
    double? speedMps,
    bool headingFromCompass = false,
    bool minimal = false,
  }) async {
    // Whatever the last fix started is over; this one decides where the puck
    // goes now.
    _puckWalk?.cancel();
    _puckWalk = null;
    if (!_attached) return;
    // The cone is driven by the smoother, not by this one fix: it appears
    // only once the rider is clearly moving, keeps the last heading through a
    // fix without a course, and turns the long way around 0° like a compass.
    if (position == null) {
      _headingSmoother.reset();
    }
    final smoothed = position == null
        ? null
        : _headingSmoother.update(
            headingDeg: headingDeg,
            speedMps: speedMps,
            fromCompass: headingFromCompass,
          );
    // The smoother is kept fed either way, so switching the saver off
    // mid-ride does not start the cone from nothing.
    final heading = minimal ? null : smoothed;
    final from = _puckPosition;
    _puckPosition = position;
    // A fix per second drawn as a fix per second is a hopping dot. Walk the
    // puck from where it stands to where the rider now is, and only the last
    // step of that walk is the fix itself. A first fix and a jump that is no
    // ride at all go straight there.
    if (position != null &&
        from != null &&
        from != position &&
        haversineMeters(from, position) <= puckTeleportMeters) {
      _walkPuck(from, position, accuracyM: accuracyM, headingDeg: heading);
    } else {
      await _writeBaseSource(
        MapLayerIds.positionSource,
        positionFeatureCollection(
          position,
          accuracyM: accuracyM,
          resolvedHeadingDeg: heading,
        ),
      );
    }
    if (!_attached) return;
    // A cone whose bitmap did not make it into the style is registered again
    // before it is needed, rather than left missing for the rest of the ride.
    if (heading != null && !_coneRegistered) await _addHeadingConeImage();
    // circle-radius is in pixels, so a metre-accurate ring needs a fresh
    // zoom expression whenever the accuracy or the latitude changes.
    _accuracyRadius = position == null || accuracyM == null || accuracyM <= 0
        ? 0.0
        : accuracyRingRadiusExpression(accuracyM, position.lat);
    _puckMinimal = minimal;
    await _ops.setLayerProperties(
      MapLayerIds.positionAccuracyLayer,
      _accuracyProperties(),
    );
  }

  /// The heading of the cone the renderer has actually drawn at the puck, or
  /// `null` when it drew none.
  ///
  /// Read back from the native map rather than from what the adapter wrote:
  /// a cone layer whose bitmap the style lacks draws nothing while every
  /// write to it looks right, which is how a ride went without a cone.
  /// For tests on a device.
  Future<double?> renderedConeHeading() async {
    final at = _puckPosition;
    if (!_attached || at == null) return null;
    final features = await _ops.renderedFeaturesNear(
      _toMl(at),
      headingConeRadiusPx,
      const <String>[MapLayerIds.positionHeadingLayer],
    );
    for (final feature in features) {
      final properties = feature['properties'];
      final heading = properties is Map ? properties['heading'] : null;
      if (heading is num) return heading.toDouble();
    }
    return null;
  }

  /// The accuracy ring's radius as last drawn: a zoom expression, or 0.
  Object _accuracyRadius = 0.0;

  /// Whether the puck was last drawn bare, without ring or cone.
  bool _puckMinimal = false;

  /// Everything the accuracy ring is drawn with. Complete, because a property
  /// left out of `setLayerProperties` is reset to the style default on iOS.
  ml.CircleLayerProperties _accuracyProperties() => ml.CircleLayerProperties(
    circleRadius: _accuracyRadius,
    circleColor: palette.positionAccuracy,
    circleOpacity: _puckMinimal ? 0.0 : 0.15,
    circleStrokeWidth: 1.0,
    circleStrokeColor: palette.positionAccuracy,
    circleStrokeOpacity: _puckMinimal ? 0.0 : 0.4,
  );

  /// Draws the puck on its way from [from] to [to] over
  /// [puckInterpolationDuration], ending exactly on [to].
  ///
  /// Every step carries the same heading and accuracy the fix came with, so
  /// only the dot moves; nothing blinks while it walks.
  void _walkPuck(
    LatLng from,
    LatLng to, {
    double? accuracyM,
    double? headingDeg,
  }) {
    final period = puckInterpolationDuration ~/ puckInterpolationSteps;
    var step = 0;
    _puckWalk = Timer.periodic(period, (timer) {
      step++;
      final done = step >= puckInterpolationSteps;
      if (done) {
        timer.cancel();
        if (identical(_puckWalk, timer)) _puckWalk = null;
      }
      if (!_attached) return;
      final t = step / puckInterpolationSteps;
      final at = done
          ? to
          : LatLng(
              from.lat + (to.lat - from.lat) * t,
              from.lon + (to.lon - from.lon) * t,
            );
      unawaited(
        _writeBaseSource(
          MapLayerIds.positionSource,
          positionFeatureCollection(
            at,
            accuracyM: accuracyM,
            resolvedHeadingDeg: headingDeg,
          ),
        ),
      );
    });
  }

  @override
  Future<void> setCyclosmOverlay(bool visible) async {
    _cyclosmVisible = visible;
    if (expandTileTemplate(cyclosmTileUrl).isEmpty || !_attached) return;
    await _ops.setLayerVisibility(MapLayerIds.cyclosmLayer, visible);
  }

  /// Puts a new cycle map on the map: a new source loading [path] under
  /// layers of its own, added under the base map's labels; the ones before
  /// go [cycleMapSwapDelay] later. One change at a time, the newest file
  /// winning: a call that finds a newer one waiting does nothing.
  @override
  Future<void> setCycleMap(String? path) {
    _cycleMapPath = path;
    if (!_attached || _disposed) return Future<void>.value();
    return _cycleMapTurn = _cycleMapTurn.then((_) async {
      if (!_attached || _disposed || path != _cycleMapPath) return;
      try {
        await _drawCycleMap(path);
      } on PlatformException catch (error) {
        // The style is going; the next attach puts the map back.
        debugPrint('velorki: cycle map not drawn: $error');
      }
    });
  }

  Future<void> _drawCycleMap(String? path) async {
    if (path == null) {
      await _removeCycleGenerations(List<int>.of(_cycleGenerations));
      return;
    }
    await _findLabelAnchor();
    if (!_cycleImagesAdded) await _addCycleMapImages();
    final generation = _nextCycleGeneration++;
    final source = CycleMapLayers.sourceId(generation);
    final url = _cycleUrls[generation] = localFileUrl(path);
    await _ops.addSource(source, ml.GeojsonSourceProperties(data: url));
    for (final layer in CycleMapLayers(palette.cycle).layers) {
      final id = CycleMapLayers.layerId(generation, layer);
      await _ops.addLayer(
        source,
        id,
        layer.properties,
        // Under the wind's arrows where they are drawn, else under the
        // labels.
        belowLayerId: _windAdded ? MapLayerIds.windLayer : _cycleAnchor,
        enableInteraction: false,
        filter: layer.filter,
        minzoom: layer.minZoom,
      );
      if (!_cycleMapParts.contains(layer.part)) {
        await _ops.setLayerVisibility(id, false);
      }
    }
    final old = List<int>.of(_cycleGenerations);
    _cycleGenerations.add(generation);
    MapDrawn.cycleMaps.value++;
    if (old.isEmpty) return;
    await Future<void>.delayed(cycleMapSwapDelay);
    if (!_attached || _disposed) return;
    await _removeCycleGenerations(old);
  }

  /// Finds the base map's first label layer, under which the cycle map and
  /// the weather go, once per style.
  Future<void> _findLabelAnchor() async {
    if (_cycleAnchorKnown) return;
    final ids = await _ops.getLayerIds();
    _cycleAnchor = CycleMapLayers.anchors.firstWhere(
      ids.contains,
      // A style of unknown layers: under everything Velorki draws.
      orElse: () => MapLayerIds.trackLayer,
    );
    _cycleAnchorKnown = true;
  }

  Future<void> _removeCycleGenerations(List<int> generations) async {
    final layers = CycleMapLayers(palette.cycle).layers;
    for (final generation in generations) {
      if (!_cycleGenerations.remove(generation)) continue;
      for (final layer in layers.reversed) {
        await _ops.removeLayer(CycleMapLayers.layerId(generation, layer));
      }
      await _ops.removeSource(CycleMapLayers.sourceId(generation));
      final url = _cycleUrls.remove(generation);
      if (url != null) releaseLocalFileUrl(url);
    }
  }

  /// The credits of the weather layers on this map, for its attribution
  /// line: each one for as long as its layer is drawn.
  ValueListenable<List<String>> get weatherAttributions => _weatherAttributions;

  /// Puts the weather layers [layers] on the map and takes the others
  /// away. A layer whose frame changed gets a new source over the old one,
  /// which goes [weatherSwapDelay] later, so the map never flashes bare;
  /// a frame the map already holds unseen ([WeatherLayer.preloaded]) is
  /// shown by its opacity alone, the one shown before then kept unseen or
  /// taken away, so the time control can step through frames without a
  /// source added. One change at a time, the newest list winning. An image
  /// over a box MapLibre cannot draw ([safeImageBox]) is left out, as if
  /// not asked for: such a box crashes its renderer.
  @override
  Future<void> setWeatherLayers(List<WeatherLayer> layers) {
    final wanted = List<WeatherLayer>.unmodifiable(<WeatherLayer>[
      for (final layer in layers) ?_drawable(layer),
    ]);
    _weatherWanted = wanted;
    _publishWeatherAttributions();
    if (!_attached || _disposed) return Future<void>.value();
    return _weatherTurn = _weatherTurn.then((_) async {
      if (!_attached || _disposed || !identical(wanted, _weatherWanted)) {
        return;
      }
      try {
        await _drawWeather(wanted);
      } on PlatformException catch (error) {
        // The style is going; the next attach puts the layers back.
        debugPrint('velorki: weather not drawn: $error');
      }
    });
  }

  /// [layer] with only the frames MapLibre can draw; `null` where the one
  /// it names is not one of them.
  static WeatherLayer? _drawable(WeatherLayer layer) {
    bool safe(BoundingBox box, String what) {
      if (safeImageBox(box)) return true;
      debugPrint('velorki: weather image $what not drawn, box $box');
      return false;
    }

    final box = layer.imageBox;
    if (layer.image == null || box == null) return layer;
    if (!safe(box, layer.id)) return null;
    if (layer.preloaded.every((f) => safeImageBox(f.box))) return layer;
    return WeatherLayer.image(
      id: layer.id,
      kind: layer.kind,
      image: layer.image!,
      imageBox: box,
      frameKey: layer.frameKey,
      attribution: layer.attribution,
      opacity: layer.opacity,
      visible: layer.visible,
      preloaded: <WeatherImageFrame>[
        for (final frame in layer.preloaded)
          if (safe(frame.box, '${layer.id} ${frame.frameKey}')) frame,
      ],
    );
  }

  Future<void> _drawWeather(List<WeatherLayer> wanted) async {
    final ids = <String>{for (final layer in wanted) layer.id};
    // Gone from the list: away at once.
    for (final id in List<String>.of(_weatherDrawn.keys)) {
      if (!ids.contains(id)) {
        await _removeWeatherGenerations(id, _weatherDrawn[id]!);
      }
    }
    final order = <String, int>{
      for (final (i, layer) in wanted.indexed) layer.id: i,
    };
    final stale = <String, List<_WeatherGeneration>>{};
    for (final layer in wanted) {
      // The frames asked for: the one named, shown or not, and those kept
      // unseen.
      final frames = <String, (WeatherLayer, bool)>{
        layer.frameKey: (layer, layer.visible),
        for (final frame in layer.preloaded)
          if (frame.frameKey != layer.frameKey)
            frame.frameKey: (layer.showing(frame), false),
      };
      final drawn = _weatherDrawn[layer.id] ?? <_WeatherGeneration>[];
      final have = <String, _WeatherGeneration>{
        for (final generation in drawn) generation.layer.frameKey: generation,
      };
      // New frames first: a new one shown goes over the old ones.
      var addedShown = false;
      for (final MapEntry(key: key, value: (frame, shown)) in frames.entries) {
        if (have.containsKey(key)) continue;
        await _addWeatherGeneration(frame, order, shown: shown);
        if (shown) addedShown = true;
      }
      // Then the frames held: the one now shown up before the others go
      // down, so no moment shows none.
      final changed = <(_WeatherGeneration, WeatherLayer, bool)>[
        for (final MapEntry(key: key, value: (frame, shown)) in frames.entries)
          if (have[key] case final generation?)
            if (generation.shown != shown ||
                (shown && generation.layer.opacity != frame.opacity))
              (generation, frame, shown),
      ]..sort((a, b) => (b.$3 ? 1 : 0) - (a.$3 ? 1 : 0));
      for (final (generation, frame, shown) in changed) {
        generation
          ..layer = frame
          ..shown = shown;
        await _ops.setLayerProperties(
          MapLayerIds.weatherLayer(layer.id, generation.n),
          _weatherProperties(frame, shown: shown),
        );
        if (shown) MapDrawn.weatherFrames.value++;
      }
      // Frames no longer asked for: a shown one under a new frame stays
      // until that has loaded; the rest go now.
      final gone = <_WeatherGeneration>[
        for (final generation in drawn)
          if (!frames.containsKey(generation.layer.frameKey)) generation,
      ];
      final later = <_WeatherGeneration>[
        for (final generation in gone)
          if (generation.shown && addedShown) generation,
      ];
      await _removeWeatherGenerations(
        layer.id,
        gone.where((g) => !later.contains(g)),
      );
      if (later.isNotEmpty) stale[layer.id] = later;
    }
    if (stale.isEmpty) return;
    await Future<void>.delayed(weatherSwapDelay);
    if (!_attached || _disposed) return;
    for (final entry in stale.entries) {
      await _removeWeatherGenerations(entry.key, entry.value);
    }
  }

  /// Adds [layer]'s frame as the newest generation of its id, unseen
  /// unless [shown], in the style where [order] (each layer's place in the
  /// list asked for, bottom to top) puts it: over its own older generations
  /// and what comes before it (a cloud's detail over its region, clouds
  /// under the rain), all under the cycle map and the base map's labels.
  Future<void> _addWeatherGeneration(
    WeatherLayer layer,
    Map<String, int> order, {
    bool shown = true,
  }) async {
    await _findLabelAnchor();
    final n = _nextWeatherGeneration++;
    final source = MapLayerIds.weatherSource(layer.id, n);
    final id = MapLayerIds.weatherLayer(layer.id, n);
    final image = layer.image;
    final box = layer.imageBox;
    if (image != null && box != null) {
      // Never an image MapLibre cannot draw; setWeatherLayers left those
      // out already.
      assert(safeImageBox(box), 'unsafe weather image box $box');
      // Kept off the antimeridian, where MapLibre smears it ([drawnImageBox]).
      final at = drawnImageBox(box);
      await _ops.addImageSource(
        source,
        image,
        ml.LatLngQuad(
          topLeft: ml.LatLng(at.north, at.west),
          topRight: ml.LatLng(at.north, at.east),
          bottomRight: ml.LatLng(at.south, at.east),
          bottomLeft: ml.LatLng(at.south, at.west),
        ),
      );
    } else {
      await _ops.addSource(
        source,
        ml.RasterSourceProperties(
          tiles: <String>[layer.tiles ?? ''],
          tileSize: layer.tileSize.toDouble(),
          minzoom: layer.minZoom.toDouble(),
          maxzoom: layer.maxZoom.toDouble(),
          bounds: layer.bounds,
          attribution: layer.attribution,
        ),
      );
    }
    // Under the lowest layer that comes after it in the list, else under
    // the cycle map's lowest layer, else under the labels.
    final mine = order[layer.id] ?? order.length;
    var at = _weatherStack.indexWhere(
      (e) => (order[e.$2] ?? order.length) > mine,
    );
    String? below;
    if (at >= 0) {
      below = _weatherStack[at].$1;
    } else {
      at = _weatherStack.length;
    }
    // Under the cycle map, and so under the wind's arrows over it; with no
    // cycle map, under the arrows where they are drawn.
    below ??= _cycleGenerations.isEmpty && _windAdded
        ? MapLayerIds.windLayer
        : _underCycleMap();
    await _ops.addLayer(
      source,
      id,
      _weatherProperties(layer, shown: shown),
      belowLayerId: below,
      enableInteraction: false,
    );
    _weatherStack.insert(at, (id, layer.id));
    (_weatherDrawn[layer.id] ??= <_WeatherGeneration>[]).add(
      _WeatherGeneration(n, layer, shown: shown),
    );
    if (shown) MapDrawn.weatherFrames.value++;
  }

  /// The layer the weather goes under: the cycle map's lowest, else the
  /// base map's first label.
  String? _underCycleMap() => _cycleGenerations.isEmpty
      ? _cycleAnchor
      : CycleMapLayers.layerId(
          _cycleGenerations.first,
          CycleMapLayers(palette.cycle).layers.first,
        );

  void _publishWeatherAttributions() {
    _weatherAttributions.value = List<String>.unmodifiable(<String>{
      for (final layer in _weatherWanted)
        if (layer.visible) layer.attribution,
      ?_windWanted?.attribution,
    });
  }

  /// Draws the wind's arrows, or with `null` takes them away: one GeoJSON
  /// source of points under a symbol layer of one arrow image, turned and
  /// coloured by the style. Over the rain and the clouds, which go under
  /// it, and under the cycle map and the labels. One change at a time, the
  /// newest winning.
  @override
  Future<void> setWindArrows(WindArrows? arrows) {
    _windWanted = arrows;
    _publishWeatherAttributions();
    if (!_attached || _disposed) return Future<void>.value();
    return _windTurn = _windTurn.then((_) async {
      if (!_attached || _disposed || !identical(arrows, _windWanted)) return;
      try {
        await _drawWind(arrows);
      } on PlatformException catch (error) {
        // The style is going; the next attach puts the arrows back.
        debugPrint('velorki: wind not drawn: $error');
      }
    });
  }

  Future<void> _drawWind(WindArrows? arrows) async {
    final data = windArrowsFeatureCollection(
      arrows?.arrows ?? const <WindArrow>[],
    );
    if (_windAdded) {
      await _ops.setGeoJsonSource(MapLayerIds.windSource, data);
      return;
    }
    if (arrows == null) return;
    await _findLabelAnchor();
    if (!_windImageAdded) {
      await _ops.addImage(
        MapLayerIds.windArrowImage,
        buildWindArrowImage(devicePixelRatio: devicePixelRatio),
        sdf: true,
      );
      _windImageAdded = true;
    }
    await _ops.addGeoJsonSource(MapLayerIds.windSource, data);
    await _ops.addLayer(
      MapLayerIds.windSource,
      MapLayerIds.windLayer,
      _windProperties(),
      // Over the cycle map's lines, which would hide them, under the labels.
      belowLayerId: _cycleAnchor,
      enableInteraction: false,
    );
    _windAdded = true;
  }

  /// The arrows' paint: turned to where the wind blows, flat on the map,
  /// coloured by the speed's class and a little larger the stronger it is;
  /// never hiding a label or each other.
  ml.SymbolLayerProperties _windProperties() {
    final p = palette;
    final colours = <String>[
      p.windArrowCalm,
      p.windArrowLight,
      p.windArrowModerate,
      p.windArrowFresh,
      p.windArrowStrong,
    ];
    return ml.SymbolLayerProperties(
      iconImage: MapLayerIds.windArrowImage,
      iconRotate: const <Object>['get', 'dir'],
      iconRotationAlignment: 'map',
      iconAllowOverlap: true,
      iconIgnorePlacement: true,
      iconSize: const <Object>[
        'interpolate',
        <Object>['linear'],
        <Object>['get', 'ms'],
        0,
        0.6,
        2,
        0.8,
        11,
        1.15,
        20,
        1.35,
      ],
      iconColor: <Object>[
        'step',
        const <Object>['get', 'ms'],
        colours.first,
        for (final (i, speed) in windSpeedClasses.indexed) ...<Object>[
          speed,
          colours[i + 1],
        ],
      ],
      iconHaloColor: p.windArrowHalo,
      iconHaloWidth: windArrowHaloWidth,
      iconOpacity: <Object>[
        'step',
        const <Object>['get', 'ms'],
        0.75,
        windSpeedClasses.first,
        0.95,
      ],
    );
  }

  /// Removes the generations [gone] of the weather layer [id], those it
  /// still has.
  Future<void> _removeWeatherGenerations(
    String id,
    Iterable<_WeatherGeneration> gone,
  ) async {
    final drawn = _weatherDrawn[id];
    if (drawn == null) return;
    for (final generation in gone.toList()) {
      if (!drawn.remove(generation)) continue;
      final layerId = MapLayerIds.weatherLayer(id, generation.n);
      _weatherStack.removeWhere((e) => e.$1 == layerId);
      await _ops.removeLayer(layerId);
      await _ops.removeSource(MapLayerIds.weatherSource(id, generation.n));
    }
    if (drawn.isEmpty) _weatherDrawn.remove(id);
  }

  /// The paint of [layer]'s frame, unseen (no opacity) unless [shown];
  /// shown, its opacity scaled by the rider's share ([setWeatherOpacity]).
  ml.LayerProperties _weatherProperties(
    WeatherLayer layer, {
    bool shown = true,
  }) {
    final image = layer.image != null;
    final own = weatherTone(
      layer.kind,
      dark: _weatherDark,
      opacity: layer.opacity,
      image: image,
    ).opacity;
    final paint = weatherTone(
      layer.kind,
      dark: _weatherDark,
      opacity: shown ? own * _weatherOpacity.of(layer.kind) : 0,
      image: image,
    ).layerProperties();
    // An image (the clouds, the soft radar) is blown up well past its
    // pixels: smoothed between them, it reads as soft cloud and rain rather
    // than squares. Linear is the default, said here so a style or platform
    // default cannot change it. Radar tiles stay as the service draws them.
    if (layer.image == null) return paint;
    return paint.copyWith(
      const ml.RasterLayerProperties(rasterResampling: 'linear'),
    );
  }

  /// Paints the weather for a dark map look or a light one.
  Future<void> setWeatherDark(bool dark) =>
      MapDrawn.busy('setWeatherDark', () => _setWeatherDarkNow(dark));

  Future<void> _setWeatherDarkNow(bool dark) async {
    if (dark == _weatherDark) return;
    _weatherDark = dark;
    if (!_attached || _disposed) return;
    try {
      // Copies: frames come and go during the awaits below (the radar
      // loads its frames while the theme changes). A frame gone meanwhile
      // is skipped.
      for (final id in List<String>.of(_weatherDrawn.keys)) {
        final drawn = _weatherDrawn[id];
        if (drawn == null) continue;
        for (final generation in List<_WeatherGeneration>.of(drawn)) {
          if (!(_weatherDrawn[id]?.contains(generation) ?? false)) continue;
          await _ops.setLayerProperties(
            MapLayerIds.weatherLayer(id, generation.n),
            _weatherProperties(generation.layer, shown: generation.shown),
          );
        }
      }
    } on PlatformException {
      // The old style is on its way out; the next attach paints anew.
    }
  }

  /// Draws the rain and the clouds at the rider's share of their opacity:
  /// the frames shown are re-painted, the ones kept unseen stay at none.
  /// Called for every step of a slider's drag, it re-paints once more
  /// after a re-paint under way rather than queueing each step.
  Future<void> setWeatherOpacity(WeatherOpacity opacity) async {
    if (opacity == _weatherOpacity) return;
    _weatherOpacity = opacity;
    if (!_attached || _disposed) return;
    if (_weatherOpacityBusy) {
      _weatherOpacityAgain = true;
      return;
    }
    _weatherOpacityBusy = true;
    do {
      _weatherOpacityAgain = false;
      for (final entry in _weatherDrawn.entries.toList()) {
        for (final generation in entry.value.toList()) {
          if (!generation.shown) continue;
          try {
            await _ops.setLayerProperties(
              MapLayerIds.weatherLayer(entry.key, generation.n),
              _weatherProperties(generation.layer),
            );
          } on PlatformException {
            // Gone meanwhile, or the style is on its way out; the next
            // attach paints anew.
          }
        }
      }
    } while (_weatherOpacityAgain && _attached && !_disposed);
    _weatherOpacityBusy = false;
  }

  @override
  Future<void> setCycleMapParts(Set<CycleMapPart> parts) async {
    _cycleMapParts = Set<CycleMapPart>.unmodifiable(parts);
    if (!_attached || _disposed) return;
    for (final generation in List<int>.of(_cycleGenerations)) {
      for (final layer in CycleMapLayers(palette.cycle).layers) {
        await _ops.setLayerVisibility(
          CycleMapLayers.layerId(generation, layer),
          parts.contains(layer.part),
        );
      }
    }
  }

  /// The cycle map's arrows, in its colours.
  Future<void> _addCycleMapImages() async {
    final colors = palette.cycle;
    try {
      final images = <String, Uint8List>{
        CycleMapLayers.arrowImage: await buildChevronImage(
          color: colorFromMapHex(colors.infrastructure),
          devicePixelRatio: devicePixelRatio,
        ),
        CycleMapLayers.climbImage: await buildChevronImage(
          color: colorFromMapHex(colors.outline),
          devicePixelRatio: devicePixelRatio,
        ),
        CycleMapLayers.onewayStreetImage: await buildChevronImage(
          color: colorFromMapHex(colors.trafficArrow),
          devicePixelRatio: devicePixelRatio,
        ),
        CycleMapLayers.contraflowImage: await buildContraflowImage(
          traffic: colorFromMapHex(colors.trafficArrow),
          bikes: colorFromMapHex(colors.infrastructure),
          devicePixelRatio: devicePixelRatio,
        ),
      };
      for (final entry in images.entries) {
        await _ops.addImage(entry.key, entry.value);
      }
      _cycleImagesAdded = true;
    } on Object catch (error) {
      // The arrows are missing until the next cycle map tries again.
      debugPrint('velorki: cycle map arrows not registered: $error');
    }
  }

  Future<void> _recolourCycleMap() async {
    if (_cycleGenerations.isEmpty) return;
    await _addCycleMapImages();
    for (final generation in List<int>.of(_cycleGenerations)) {
      for (final layer in CycleMapLayers(palette.cycle).layers) {
        final id = CycleMapLayers.layerId(generation, layer);
        await _ops.setLayerProperties(id, layer.properties);
        // iOS sets what a call leaves out back to the default, the
        // visibility among it.
        await _ops.setLayerVisibility(id, _cycleMapParts.contains(layer.part));
      }
    }
  }

  @override
  Future<void> setSearchPin(LatLng? position, {String? label}) async {
    _searchPin = position;
    _searchPinLabel = position == null ? null : label;
    if (!_attached) return;
    await _writeBaseSource(
      MapLayerIds.searchPinSource,
      position == null
          ? emptyFeatureCollection()
          : <String, dynamic>{
              'type': 'FeatureCollection',
              'features': <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'Feature',
                  'properties': <String, dynamic>{'label': label ?? ''},
                  'geometry': <String, dynamic>{
                    'type': 'Point',
                    'coordinates': lngLat(position),
                  },
                },
              ],
            },
    );
  }

  @override
  Future<void> setRouteCursor(LatLng? position) async {
    _routeCursor = position;
    if (!_attached) return;
    if (_routeCursorWriting) {
      _routeCursorAgain = true;
      return;
    }
    _routeCursorWriting = true;
    try {
      do {
        _routeCursorAgain = false;
        final at = _routeCursor;
        await _writeBaseSource(
          MapLayerIds.routeCursorSource,
          at == null
              ? emptyFeatureCollection()
              : <String, dynamic>{
                  'type': 'FeatureCollection',
                  'features': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'type': 'Feature',
                      'properties': const <String, dynamic>{},
                      'geometry': <String, dynamic>{
                        'type': 'Point',
                        'coordinates': lngLat(at),
                      },
                    },
                  ],
                },
        );
      } while (_routeCursorAgain && _attached && !_disposed);
    } finally {
      _routeCursorWriting = false;
    }
  }

  /// Whether the CyclOSM overlay is currently switched on.
  bool get isCyclosmVisible => _cyclosmVisible;

  // ---------------------------------------------------------------- events

  /// Forwarded from `MapLibreMap.onMapClick`.
  void handleMapClick(ml.LatLng coordinates) {
    if (_inClickShadow()) return;
    onTap?.call(_fromMl(coordinates));
  }

  bool _inClickShadow() {
    final now = DateTime.now();
    for (final stamp in <DateTime?>[_lastDragEnd, _lastFeatureTap]) {
      if (stamp != null && now.difference(stamp) < _clickShadow) return true;
    }
    return false;
  }

  /// Forwarded from `MapLibreMap.onMapLongClick`.
  void handleMapLongClick(ml.LatLng coordinates) {
    // Holding a marker to drag it is not a long press on the map: that would
    // insert a point under the finger while the marker is being moved.
    if (_dragging || _inClickShadow()) return;
    onLongPress?.call(_fromMl(coordinates));
  }

  /// Forwarded from `MapLibreMap.onCameraIdle`.
  ///
  /// The screen's own handler hears at once, as it always has: it only
  /// reads the camera. The listeners hear once [visibleBounds] has been
  /// asked of the platform, so a listener that reads the bounds reads the
  /// ones of the camera that just came to rest, not of the one before.
  void handleCameraIdle() {
    final bounds = _refreshVisibleBounds();
    onCameraIdle?.call();
    if (_cameraIdleListeners.isEmpty) {
      unawaited(bounds);
      return;
    }
    unawaited(
      bounds.then((_) {
        if (_disposed) return;
        for (final listener in List<VoidCallback>.of(_cameraIdleListeners)) {
          listener();
        }
      }),
    );
  }

  void _handleFeatureDrag(
    Object? point,
    ml.LatLng origin,
    ml.LatLng current,
    ml.LatLng delta,
    String id,
    ml.Annotation? annotation,
    ml.DragEventType eventType,
  ) {
    // The platform moves the marker under the finger by itself. Only the
    // release is reported: committing every intermediate position rewrote
    // the marker source under the native drag, flooded the undo stack and
    // re-routed on the way, which made the drag shaky.
    final index = waypointIndexFromFeatureId(id);
    if (index == null) return;
    // Nobody to tell where it went: the markers are a route being read, not
    // edited, and stay where they are.
    if (onWaypointDragged == null) return;
    if (eventType == ml.DragEventType.start) {
      _dragging = true;
      return;
    }
    // The platform does not move the feature itself: the marker follows
    // the finger through the source, and the planner hears about it once,
    // on release.
    if (index < _waypoints.length) {
      final moved = List<MapWaypoint>.of(_waypoints);
      moved[index] = moved[index].movedTo(_fromMl(current));
      _waypoints = List<MapWaypoint>.unmodifiable(moved);
      if (_attached) {
        unawaited(
          _ops.setGeoJsonSource(
            MapLayerIds.waypointsSource,
            waypointsFeatureCollection(_waypoints),
          ),
        );
      }
    }
    if (eventType != ml.DragEventType.end) return;
    _dragging = false;
    _lastDragEnd = DateTime.now();
    if (_isTapSizedDrag(origin, current)) {
      // A finger that wobbled a few pixels meant to tap: the marker goes
      // back where it was and the tap is reported instead of a move.
      if (index < _waypoints.length) {
        final restored = List<MapWaypoint>.of(_waypoints);
        restored[index] = restored[index].movedTo(_fromMl(origin));
        _waypoints = List<MapWaypoint>.unmodifiable(restored);
        if (_attached) {
          unawaited(
            _ops.setGeoJsonSource(
              MapLayerIds.waypointsSource,
              waypointsFeatureCollection(_waypoints),
            ),
          );
        }
      }
      _reportWaypointTap(index);
      return;
    }
    onWaypointDragged?.call(index, _fromMl(current));
  }

  /// Reports a marker tap once: the platform delivers a wobbly tap both as
  /// a drag (start/end) and as a feature tap, so the second one within the
  /// click shadow is dropped.
  void _reportWaypointTap(int index) {
    final now = DateTime.now();
    final last = _lastFeatureTap;
    if (last != null && now.difference(last) < _clickShadow) return;
    _lastFeatureTap = now;
    onWaypointTapped?.call(index);
  }

  /// Whether a drag from [origin] to [current] stayed within a tap's worth
  /// of screen pixels at the current zoom.
  bool _isTapSizedDrag(ml.LatLng origin, ml.LatLng current) {
    const tapPixels = 14.0;
    final zoom = _ops.cameraPosition?.zoom ?? 14.0;
    final metresPerPixel =
        156543.03 *
        math.cos(origin.latitude * math.pi / 180) /
        math.pow(2, zoom);
    return haversineMeters(_fromMl(origin), _fromMl(current)) <
        tapPixels * metresPerPixel;
  }

  void _handleFeatureTapped(
    Object? point,
    ml.LatLng coordinates,
    String id,
    String layerId,
    ml.Annotation? annotation,
  ) {
    final waypoint = waypointIndexFromFeatureId(id);
    if (waypoint != null) {
      _reportWaypointTap(waypoint);
      return;
    }
    final poi = poiIndexFromFeatureId(id);
    if (poi != null) {
      onPoiTapped?.call(poi);
      return;
    }
    // A bubble of stops has no id of ours: it is known by its layer.
    if (layerId == MapLayerIds.stopsClusterLayer) {
      unawaited(
        _zoomIntoStopCluster(
          _fromMl(coordinates),
          layerId: layerId,
          sourceId: MapLayerIds.stopsSource,
        ),
      );
      return;
    }
    for (final group in _stopGroupsInStyle) {
      if (layerId == MapLayerIds.stopGroupClusterLayer(group)) {
        unawaited(
          _zoomIntoStopCluster(
            _fromMl(coordinates),
            layerId: layerId,
            sourceId: MapLayerIds.stopGroupSource(group),
          ),
        );
        return;
      }
    }
    final stop = stopIndexFromFeatureId(id);
    if (stop != null) {
      // A stop's feature is counted within its own source.
      final group = _stopGroupsInStyle
          .where((g) => layerId == MapLayerIds.stopGroupLayer(g))
          .firstOrNull;
      final indices = _stopIndices[group ?? ''];
      if (indices != null && stop < indices.length) {
        onStopTapped?.call(indices[stop]);
      } else if (indices == null) {
        onStopTapped?.call(stop);
      }
      return;
    }
    final turn = turnIndexFromFeatureId(id);
    if (turn != null) onTurnTapped?.call(turn);
  }

  /// Zooms in on the bubble of stops tapped at [tapped]: centred on the
  /// bubble, to the zoom where it splits, or two steps in when the map
  /// will not say, never past [stopsClusterTapMaxZoom].
  Future<void> _zoomIntoStopCluster(
    LatLng tapped, {
    required String layerId,
    required String sourceId,
  }) async {
    final zoom = _ops.cameraPosition?.zoom;
    if (zoom == null || _disposed) return;
    var center = tapped;
    var target = zoom + 2;
    try {
      final features = await _ops.renderedFeaturesNear(
        _toMl(tapped),
        stopsClusterHitPx,
        <String>[layerId],
      );
      double? nearestM;
      int? clusterId;
      for (final feature in features) {
        final at = _pointOf(feature);
        if (at == null) continue;
        final d = haversineMeters(at, tapped);
        if (nearestM != null && d >= nearestM) continue;
        nearestM = d;
        center = at;
        final properties = feature['properties'];
        final id = properties is Map ? properties['cluster_id'] : null;
        clusterId = id is num ? id.toInt() : null;
      }
      if (clusterId != null) {
        final split = await _ops.clusterExpansionZoom(sourceId, clusterId);
        if (split > zoom) target = split.toDouble();
      }
    } on Object catch (e) {
      // The bubble is zoomed in on where it was tapped all the same.
      debugPrint('velorki: stop cluster lookup failed: $e');
    }
    if (_disposed) return;
    await moveTo(center, zoom: math.min(target, stopsClusterTapMaxZoom));
  }

  /// The position of a GeoJSON point feature, `null` for anything else.
  static LatLng? _pointOf(Map<String, dynamic> feature) {
    final geometry = feature['geometry'];
    if (geometry is! Map) return null;
    final coordinates = geometry['coordinates'];
    if (coordinates is! List || coordinates.length < 2) return null;
    final lng = coordinates[0];
    final lat = coordinates[1];
    if (lng is! num || lat is! num) return null;
    return LatLng(lat.toDouble(), lng.toDouble());
  }

  Future<void> _refreshVisibleBounds() async {
    try {
      final region = await _ops.getVisibleRegion();
      if (_disposed) return;
      _visibleBounds = BoundingBox(
        south: region.southwest.latitude,
        west: region.southwest.longitude,
        north: region.northeast.latitude,
        east: region.northeast.longitude,
      );
    } on Object {
      // The platform view can be gone between an idle event and this call.
    }
  }

  /// Stops listening to the underlying controller. The map itself is disposed
  /// by the widget that owns it.
  void dispose() {
    _disposed = true;
    _styleEpoch++;
    MapDrawn.routeLinesOn(this, const <int>[]);
    _puckWalk?.cancel();
    _puckWalk = null;
    _ops.onFeatureDrag.remove(_handleFeatureDrag);
    _ops.onFeatureTapped.remove(_handleFeatureTapped);
    onTap = null;
    onLongPress = null;
    onWaypointDragged = null;
    onWaypointTapped = null;
    onStopTapped = null;
    onCameraIdle = null;
    _cameraIdleListeners.clear();
    // The weather credits stay readable: the map view's line may still be
    // listening until it is rebuilt with the next adapter.
  }

  static ml.LatLng _toMl(LatLng p) => ml.LatLng(p.lat, p.lon);

  static LatLng _fromMl(ml.LatLng p) => LatLng(p.latitude, p.longitude);

  static ml.LatLngBounds _toMlBounds(BoundingBox b) => ml.LatLngBounds(
    southwest: ml.LatLng(b.south, b.west),
    northeast: ml.LatLng(b.north, b.east),
  );
}

/// One generation of a weather layer in the style: its number, the layer
/// it draws (one frame) and whether that frame is shown.
class _WeatherGeneration {
  _WeatherGeneration(this.n, this.layer, {required this.shown});

  final int n;
  WeatherLayer layer;
  bool shown;
}
