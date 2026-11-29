import 'dart:math' as math;

import 'package:velorki_geo/velorki_geo.dart';

import '../domain/map_controller.dart';
import '../domain/wind_field.dart';
import 'marker_glyph.dart';

/// Pure builders for the GeoJSON the map layers are fed with.
///
/// Everything here is free of Flutter and of maplibre_gl, so the shapes the
/// adapter hands to the platform view can be unit tested on the desktop VM.

/// Feature id of the waypoint at [index]. Android and iOS only report a
/// feature's top level `id` back in a drag event, so the index has to travel
/// inside it.
String waypointFeatureId(int index) => 'velorki-wp-$index';

/// Inverse of [waypointFeatureId]; `null` for anything else.
int? waypointIndexFromFeatureId(String? featureId) {
  if (featureId == null) return null;
  const prefix = 'velorki-wp-';
  if (!featureId.startsWith(prefix)) return null;
  return int.tryParse(featureId.substring(prefix.length));
}

/// Feature id of the point of interest at [index], and its inverse.
String poiFeatureId(int index) => 'velorki-poi-$index';

/// Inverse of [poiFeatureId]; `null` for anything else.
int? poiIndexFromFeatureId(String? featureId) =>
    _indexAfter('velorki-poi-', featureId);

/// Feature id of the stop at [index], and its inverse.
String stopFeatureId(int index) => 'velorki-stop-$index';

/// Inverse of [stopFeatureId]; `null` for anything else.
int? stopIndexFromFeatureId(String? featureId) =>
    _indexAfter('velorki-stop-', featureId);

/// Feature id of the turn marker at [index], and its inverse.
String turnFeatureId(int index) => 'velorki-turn-$index';

/// Inverse of [turnFeatureId]; `null` for anything else.
int? turnIndexFromFeatureId(String? featureId) =>
    _indexAfter('velorki-turn-', featureId);

/// The property a feature's id travels in to maplibre-gl-js, whose GeoJSON
/// sources keep a top-level `id` only when it is a number: the ids above
/// are strings, so in a browser each source promotes this property to the
/// id instead (`promoteId`), and taps and drags report it as on the phone.
const String promotedIdProperty = 'velorki_id';

/// [geojson] with each feature's `id` also in its properties, as
/// [promotedIdProperty]; a feature without one is left as it is.
Map<String, dynamic> withPromotedIds(Map<String, dynamic> geojson) {
  Object? feature(Object? f) {
    if (f is! Map || f['id'] == null) return f;
    return <String, dynamic>{
      ...f.cast<String, dynamic>(),
      'properties': <String, dynamic>{
        ...?(f['properties'] as Map?)?.cast<String, dynamic>(),
        promotedIdProperty: f['id'],
      },
    };
  }

  return switch (geojson['type']) {
    'FeatureCollection' => <String, dynamic>{
      ...geojson,
      'features': <Object?>[
        for (final f in geojson['features'] as List<dynamic>) feature(f),
      ],
    },
    'Feature' => feature(geojson)! as Map<String, dynamic>,
    _ => geojson,
  };
}

int? _indexAfter(String prefix, String? featureId) {
  if (featureId == null || !featureId.startsWith(prefix)) return null;
  return int.tryParse(featureId.substring(prefix.length));
}

/// The turn markers as a FeatureCollection: one point each.
Map<String, dynamic> turnsFeatureCollection(List<MapTurnMarker> turns) =>
    <String, dynamic>{
      'type': 'FeatureCollection',
      'features': <Map<String, dynamic>>[
        for (var i = 0; i < turns.length; i++)
          <String, dynamic>{
            'type': 'Feature',
            'id': turnFeatureId(i),
            'properties': <String, dynamic>{'index': i},
            'geometry': <String, dynamic>{
              'type': 'Point',
              'coordinates': lngLat(turns[i].position),
            },
          },
      ],
    };

/// A GeoJSON `FeatureCollection` with no features, used to blank a source.
Map<String, dynamic> emptyFeatureCollection() => <String, dynamic>{
  'type': 'FeatureCollection',
  'features': <Map<String, dynamic>>[],
};

/// `[lon, lat]`, the order GeoJSON mandates (RFC 7946 §3.1.1).
List<double> lngLat(LatLng p) => <double>[p.lon, p.lat];

/// One `LineString` feature, or an empty collection for fewer than two points
/// — a one point line is invalid GeoJSON and MapLibre drops the whole source.
Map<String, dynamic> lineFeatureCollection(
  Iterable<LatLng> points, {
  Map<String, dynamic> properties = const <String, dynamic>{},
}) {
  final coordinates = <List<double>>[for (final point in points) lngLat(point)];
  if (coordinates.length < 2) return emptyFeatureCollection();
  return <String, dynamic>{
    'type': 'FeatureCollection',
    'features': <Map<String, dynamic>>[
      <String, dynamic>{
        'type': 'Feature',
        'properties': Map<String, dynamic>.from(properties),
        'geometry': <String, dynamic>{
          'type': 'LineString',
          'coordinates': coordinates,
        },
      },
    ],
  };
}

/// One `LineString` feature per segment, each carrying its `t` in the feature
/// properties so one line layer can colour the whole track by speed, or its
/// own colour in `c` (`#rrggbb`) for a segment that has one.
///
/// Segments of fewer than two points are dropped, as a one point line is
/// invalid GeoJSON and MapLibre would throw the whole source away with it.
Map<String, dynamic> trackSegmentsFeatureCollection(
  List<TrackSegment> segments,
) {
  final features = <Map<String, dynamic>>[
    for (final segment in segments)
      if (segment.points.length >= 2)
        <String, dynamic>{
          'type': 'Feature',
          'properties': <String, dynamic>{
            't': segment.t,
            if (segment.colour case final colour?) 'c': _hexColour(colour),
          },
          'geometry': <String, dynamic>{
            'type': 'LineString',
            'coordinates': segment.points.map(lngLat).toList(),
          },
        },
  ];
  if (features.isEmpty) return emptyFeatureCollection();
  return <String, dynamic>{'type': 'FeatureCollection', 'features': features};
}

/// The wind on the route, one line feature per segment, its class in `w`
/// (`head`, `cross`, `tail`, `calm`).
Map<String, dynamic> windSegmentsFeatureCollection(List<WindSegment> segments) {
  final features = <Map<String, dynamic>>[
    for (final segment in segments)
      if (segment.points.length >= 2)
        <String, dynamic>{
          'type': 'Feature',
          'properties': <String, dynamic>{'w': segment.windClass.name},
          'geometry': <String, dynamic>{
            'type': 'LineString',
            'coordinates': segment.points.map(lngLat).toList(),
          },
        },
  ];
  if (features.isEmpty) return emptyFeatureCollection();
  return <String, dynamic>{'type': 'FeatureCollection', 'features': features};
}

/// Stretches of the route each in its own colour (the rain, the gradient),
/// one line feature per segment, its colour in `c` (`#rrggbb`).
Map<String, dynamic> colouredSegmentsFeatureCollection(
  List<ColouredSegment> segments,
) {
  final features = <Map<String, dynamic>>[
    for (final segment in segments)
      if (segment.points.length >= 2)
        <String, dynamic>{
          'type': 'Feature',
          'properties': <String, dynamic>{'c': _hexColour(segment.colour)},
          'geometry': <String, dynamic>{
            'type': 'LineString',
            'coordinates': segment.points.map(lngLat).toList(),
          },
        },
  ];
  if (features.isEmpty) return emptyFeatureCollection();
  return <String, dynamic>{'type': 'FeatureCollection', 'features': features};
}

/// The wind arrows, one point feature each: where the wind blows to in
/// `dir` (degrees clockwise from north) and its speed in `ms` (m/s).
Map<String, dynamic> windArrowsFeatureCollection(List<WindArrow> arrows) {
  if (arrows.isEmpty) return emptyFeatureCollection();
  return <String, dynamic>{
    'type': 'FeatureCollection',
    'features': <Map<String, dynamic>>[
      for (final arrow in arrows)
        <String, dynamic>{
          'type': 'Feature',
          'properties': <String, dynamic>{'dir': arrow.dir, 'ms': arrow.ms},
          'geometry': <String, dynamic>{
            'type': 'Point',
            'coordinates': lngLat(arrow.at),
          },
        },
    ],
  };
}

/// [colour] (0xRRGGBB) as `#rrggbb`.
String _hexColour(int colour) => '#${colour.toRadixString(16).padLeft(6, '0')}';

/// A `line-color` expression ramping from [slow] to [fast] over the `t` of
/// [trackSegmentsFeatureCollection], or a segment's own colour where it
/// carries one in `c`.
///
/// One layer and one interpolation rather than five layers: the ramp is
/// continuous, so a finer classification later needs no style change.
List<Object> trackSpeedColorExpression(String slow, String fast) => <Object>[
  'case',
  <Object>['has', 'c'],
  <Object>[
    'to-color',
    <Object>['get', 'c'],
  ],
  <Object>[
    'interpolate',
    <Object>['linear'],
    <Object>['get', 't'],
    0,
    slow,
    1,
    fast,
  ],
];

/// What is drawn inside a waypoint's disc: its 1-based number, or nothing
/// for a point whose disc carries an icon instead.
///
/// A disc holds one thing. A point that stands for something shows what it
/// is; a plain one shows where it comes in the ride.
String waypointDiscText(MapWaypoint waypoint, int index) =>
    waypoint.icon == null ? '${waypoint.number ?? index + 1}' : '';

/// The label drawn beside a waypoint's disc, so the number appears exactly
/// once however the point is drawn.
///
/// A point whose disc carries an icon puts its number in the label, in
/// brackets before the name: `(4) Brooklyn Bridge`, or `(4)` with no name —
/// the brackets read as a position rather than a count. A point whose disc
/// carries the number needs only its name, and an unnamed one needs no label
/// at all.
String waypointLabelText(MapWaypoint waypoint, int index) {
  final name = waypoint.label ?? '';
  if (waypoint.icon == null) return name;
  final number = '${waypoint.number ?? index + 1}';
  return name.isEmpty ? number : '($number) $name';
}

/// One `Point` feature per waypoint, carrying its index.
///
/// `draggable: true` in the properties is what the Android and iOS sides look
/// for before they start a drag gesture on a raw style layer feature, so it
/// is written only when [draggable]: on a screen that reads a route rather
/// than edits it, a marker must not come off its place under a finger.
Map<String, dynamic> waypointsFeatureCollection(
  List<MapWaypoint> waypoints, {
  bool draggable = true,
}) {
  final features = <Map<String, dynamic>>[];
  for (var i = 0; i < waypoints.length; i++) {
    final w = waypoints[i];
    features.add(<String, dynamic>{
      'type': 'Feature',
      'id': waypointFeatureId(i),
      'properties': <String, dynamic>{
        'index': i,
        'kind': w.kind.name,
        'disc': waypointDiscText(w, i),
        'label': waypointLabelText(w, i),
        if (w.icon != null) 'icon': markerGlyphName(w.icon!),
        // Always written, never absent: the style asks every feature whether
        // it is the chosen one, and a missing property is not an answer.
        'selected': w.selected,
        // Written always, for the same reason: the style fades what it says.
        'passed': w.passed,
        'draggable': draggable,
      },
      'geometry': <String, dynamic>{
        'type': 'Point',
        'coordinates': lngLat(w.position),
      },
    });
  }
  return <String, dynamic>{'type': 'FeatureCollection', 'features': features};
}

/// The points of interest as a FeatureCollection: one point each, with the
/// name for the label, the kind for the colour and whether it is chosen.
/// The stops are written the same way, under their own [featureId]s.
Map<String, dynamic> poisFeatureCollection(
  List<MapPoi> pois, {
  String Function(int index) featureId = poiFeatureId,
}) => <String, dynamic>{
  'type': 'FeatureCollection',
  'features': <Map<String, dynamic>>[
    for (var i = 0; i < pois.length; i++)
      <String, dynamic>{
        'type': 'Feature',
        'id': featureId(i),
        'properties': <String, dynamic>{
          'name': pois[i].name,
          'kind': pois[i].kind.name,
          if (pois[i].icon != null) 'icon': markerGlyphName(pois[i].icon!),
          'selected': pois[i].selected,
        },
        'geometry': <String, dynamic>{
          'type': 'Point',
          'coordinates': lngLat(pois[i].position),
        },
      },
  ],
};

/// Below this ground speed a GNSS course is noise, not a direction.
///
/// Geolocator reports course over ground, not where the phone is pointing:
/// standing still it jitters through the full circle. Half a walking pace is
/// where it settles into something worth drawing a cone for.
const double minHeadingSpeedMps = 0.8;

/// [headingDeg] folded into [0, 360), or `null` when it is no angle at all.
double? normalizedHeading(double? headingDeg) {
  if (headingDeg == null || !headingDeg.isFinite) return null;
  final normalized = headingDeg % 360;
  return normalized < 0 ? normalized + 360 : normalized;
}

/// The course to draw the heading cone at, or `null` when there is none worth
/// drawing — no course, a broken one, or the rider is not moving.
///
/// Only for a course over ground; a compass heading means something standing
/// still and goes through [normalizedHeading] instead.
double? puckHeading(double? headingDeg, double? speedMps) {
  if (speedMps == null || !speedMps.isFinite) return null;
  if (speedMps < minHeadingSpeedMps) return null;
  return normalizedHeading(headingDeg);
}

/// A single `Point` feature for the position puck, or an empty collection when
/// there is no fix.
///
/// `heading` is only written when [puckHeading] accepts the course, so the
/// cone layer can hide itself with `['has', 'heading']`. A caller that has
/// already decided on a course — the adapter, which smooths it over several
/// fixes — passes it as [resolvedHeadingDeg] and leaves [headingDeg] and
/// [speedMps] out.
Map<String, dynamic> positionFeatureCollection(
  LatLng? position, {
  double? accuracyM,
  double? headingDeg,
  double? speedMps,
  double? resolvedHeadingDeg,
}) {
  if (position == null) return emptyFeatureCollection();
  final heading = resolvedHeadingDeg ?? puckHeading(headingDeg, speedMps);
  return <String, dynamic>{
    'type': 'FeatureCollection',
    'features': <Map<String, dynamic>>[
      <String, dynamic>{
        'type': 'Feature',
        'id': 'velorki-position',
        'properties': <String, dynamic>{
          'accuracy': ?accuracyM,
          'heading': ?heading,
        },
        'geometry': <String, dynamic>{
          'type': 'Point',
          'coordinates': lngLat(position),
        },
      },
    ],
  };
}

/// Web Mercator ground resolution at zoom 0 in metres per pixel for a 256 px
/// tile, at the equator.
const double metersPerPixelAtZoom0 = 156543.03392804097;

/// Metres one screen pixel covers at [zoom] and [latitude].
double metersPerPixel(double zoom, double latitude) {
  final cos = math.max(math.cos(latitude * math.pi / 180.0), 1e-6);
  return metersPerPixelAtZoom0 * cos / math.pow(2, zoom);
}

/// A `circle-radius` style expression that keeps the accuracy ring at
/// [accuracyM] metres on the ground whatever the zoom.
///
/// Circle radii are in screen pixels, so the only way to express a real world
/// radius is to interpolate exponentially with base 2 between two zoom stops —
/// which is exactly how the pixels-per-metre ratio behaves.
List<Object> accuracyRingRadiusExpression(
  double accuracyM,
  double latitude, {
  double maxZoom = 22,
}) {
  final radiusAtZoom0 = accuracyM / metersPerPixel(0, latitude);
  return <Object>[
    'interpolate',
    <Object>['exponential', 2],
    <Object>['zoom'],
    0,
    radiusAtZoom0,
    maxZoom,
    radiusAtZoom0 * math.pow(2, maxZoom).toDouble(),
  ];
}
