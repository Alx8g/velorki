import 'dart:math' as math;

import 'package:velorki_geo/velorki_geo.dart';

/// The smallest total one-way reversed stem that is material to loop ranking,
/// in metres.
const double materialReversedStemMinM = 250;

/// The smallest share of a route that reversed stems must be before they are
/// material to loop ranking.
const double materialReversedStemMinShare = 0.01;

/// Whether [stems] are large enough in absolute and relative terms to affect
/// planner early termination. This is policy over the measurement, not part of
/// measuring the geometry.
bool isMaterialReversedStem(ReversedStems stems) =>
    stems.stemM >= materialReversedStemMinM &&
    stems.share >= materialReversedStemMinShare;

/// Reversed road measured from a route's repeated exact-coordinate edges.
///
/// The measurement is deliberately geometric. Consecutive positions become
/// directed edge occurrences keyed by exact double equality — no decimal-grid
/// rounding — because BRouter emits the same OSM node coordinates when a way
/// is ridden back the other way. Parallel carriageways even a metre apart do
/// not merge; parallel ways that share exact end nodes cannot be told apart
/// from one way by geometry alone and remain an inherent limitation.
///
/// An occurrence is repeated when its undirected key has been seen before.
/// Maximal contiguous runs of repeated edges are then matched backwards
/// against earlier opposite occurrences: in a stem return, the first repeated
/// edge is the reverse of the last outbound stem edge, the next repeated edge
/// is the reverse of the outbound edge before it, and so on. At an unmatched
/// position in a run the longest contiguous mirrored match is measured and
/// then skipped; intervening turnaround geometry is simply not part of the
/// match, so there is no turnaround-length cutoff.
///
/// There is no stem-length cutoff and no exemption for a stem at the start or
/// end of the route. A lollipop access stem is measured like any other
/// reversed stem; policy decides whether that matters. Overlapping matches are
/// deduplicated by undirected edge, so [stemM] is unique one-way road length,
/// not travelled out-and-back distance.
///
/// Building the edge and occurrence indexes is linear in the number of edges.
/// Matching only compares occurrences of opposite directed edges. If at most
/// `k` earlier opposite occurrences exist for an edge, the scan is `O(nk)`;
/// routed roads normally keep `k` small, while a pathological route alternating
/// over the same edge can make it quadratic. Matched parts of a
/// repeated run are skipped, so an ordinary out-and-back is measured in one
/// pass.
class ReversedStems {
  /// Creates a measurement.
  const ReversedStems({
    required this.routeM,
    required this.stemM,
    required this.count,
  });

  /// Nothing measured.
  static const ReversedStems none = ReversedStems(
    routeM: 0,
    stemM: 0,
    count: 0,
  );

  /// Measures [points]. [routeM] is the full travelled polyline length.
  factory ReversedStems.of(List<LatLng> points) {
    final edges = <_Edge>[];
    var routeM = 0.0;
    for (var i = 1; i < points.length; i++) {
      final lengthM = haversineMeters(points[i - 1], points[i]);
      routeM += lengthM;
      final a = points[i - 1];
      final b = points[i];
      if (a == b) continue;
      edges.add(_Edge(a, b, lengthM));
    }
    if (edges.isEmpty) {
      return ReversedStems(routeM: routeM, stemM: 0, count: 0);
    }

    final occurrences = <_EdgeKey, List<int>>{};
    final repeated = List<bool>.filled(edges.length, false);
    final seen = <_EdgeKey>{};
    for (var i = 0; i < edges.length; i++) {
      final edge = edges[i];
      repeated[i] = seen.contains(edge.undirectedKey);
      seen.add(edge.undirectedKey);
      occurrences.putIfAbsent(edge.key, () => <int>[]).add(i);
    }

    final measured = <_EdgeKey, double>{};
    var count = 0;
    var i = 0;
    while (i < edges.length) {
      if (!repeated[i]) {
        i++;
        continue;
      }
      final runStart = i;
      while (i < edges.length && repeated[i]) {
        i++;
      }
      final runEnd = i;

      var pos = runStart;
      while (pos < runEnd) {
        final edgeCount = _longestMirroredMatch(
          edges,
          occurrences,
          pos,
          runEnd,
        );
        if (edgeCount == 0) {
          pos++;
          continue;
        }
        count++;
        for (var k = 0; k < edgeCount; k++) {
          final edge = edges[pos + k];
          measured[edge.undirectedKey] = math.max(
            measured[edge.undirectedKey] ?? 0,
            edge.lengthM,
          );
        }
        pos += edgeCount;
      }
    }

    var stemM = 0.0;
    for (final lengthM in measured.values) {
      stemM += lengthM;
    }
    return ReversedStems(routeM: routeM, stemM: stemM, count: count);
  }

  /// The measured route length in metres.
  final double routeM;

  /// Unique one-way road length in contiguous mirrored reversals.
  final double stemM;

  /// How many contiguous mirrored matches contributed to [stemM]. Overlaps
  /// are deduplicated in [stemM], not in this diagnostic count.
  final int count;

  /// [stemM] as a share of [routeM], 0..1.
  double get share => routeM > 0 ? stemM / routeM : 0;

  static int _longestMirroredMatch(
    List<_Edge> edges,
    Map<_EdgeKey, List<int>> occurrences,
    int start,
    int runEnd,
  ) {
    var bestEdgeCount = 0;
    final outbound = occurrences[edges[start].reverseKey];
    if (outbound == null) return 0;

    for (final j in outbound) {
      if (j >= start) break;
      var edgeCount = 0;
      while (start + edgeCount < runEnd &&
          j - edgeCount >= 0 &&
          edges[start + edgeCount].key == edges[j - edgeCount].reverseKey) {
        edgeCount++;
      }
      if (edgeCount > bestEdgeCount) bestEdgeCount = edgeCount;
    }
    return bestEdgeCount;
  }

  @override
  String toString() =>
      'ReversedStems($count, ${stemM.round()} m of ${routeM.round()} m)';
}

class _Edge {
  _Edge(this.a, this.b, this.lengthM)
    : key = _EdgeKey(a, b),
      reverseKey = _EdgeKey(b, a),
      undirectedKey = _undirectedKey(a, b);

  final LatLng a;
  final LatLng b;
  final double lengthM;
  final _EdgeKey key;
  final _EdgeKey reverseKey;
  final _EdgeKey undirectedKey;

  static _EdgeKey _undirectedKey(LatLng a, LatLng b) {
    final forward = a.lat < b.lat || (a.lat == b.lat && a.lon <= b.lon);
    return forward ? _EdgeKey(a, b) : _EdgeKey(b, a);
  }
}

class _EdgeKey {
  const _EdgeKey(this.a, this.b);

  final LatLng a;
  final LatLng b;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _EdgeKey && other.a == a && other.b == b;

  @override
  int get hashCode => Object.hash(a, b);
}
