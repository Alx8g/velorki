import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';
import 'package:velorki_loops/velorki_loops.dart';

const start = LatLng(48.0, 11.0);

/// A rectangular loop clockwise from its south-west corner.
List<LatLng> rectangle(LatLng southWest, {double sideM = 2000}) {
  final north = destinationPoint(southWest, 0, sideM);
  final northEast = destinationPoint(north, 90, sideM);
  final east = destinationPoint(southWest, 90, sideM);
  return <LatLng>[southWest, north, northEast, east, southWest];
}

/// [rectangle] with a [stemM] dead end hanging off its first corner.
List<LatLng> rectangleWithSpur(LatLng southWest, double stemM) {
  final middle = destinationPoint(southWest, 90, stemM / 2);
  final end = destinationPoint(southWest, 90, stemM);
  return <LatLng>[southWest, middle, end, middle, ...rectangle(southWest)];
}

/// A loop reached by a [stemM] access stem that is ridden back to the start.
List<LatLng> lollipop(LatLng start, double stemM) {
  final middle = destinationPoint(start, 90, stemM / 2);
  final junction = destinationPoint(start, 90, stemM);
  return <LatLng>[start, middle, ...rectangle(junction), middle, start];
}

void main() {
  group('ReversedStems', () {
    test('measures a reversed stem inside an otherwise clean loop', () {
      final measured = ReversedStems.of(rectangleWithSpur(start, 500));

      expect(measured.count, 1);
      expect(measured.stemM, closeTo(500, 1));
      expect(measured.share, closeTo(500 / measured.routeM, 1e-9));
    });

    test('a clean continuous loop has none', () {
      final measured = ReversedStems.of(rectangle(start));
      expect(measured.count, 0);
      expect(measured.stemM, 0);
      expect(measured.share, 0);
    });

    test('narrow parallel roads do not collapse into a false stem', () {
      // The review counterexample: the long sides are about 1.5 m apart. At
      // four decimals both longitudes rounded to the same key; exact keys do
      // not merge them, and this narrow rectangular loop has no reversal.
      const a = LatLng(48.00001, 11.00001);
      const b = LatLng(48.00271, 11.00001);
      const c = LatLng(48.00271, 11.00003);
      const d = LatLng(48.00001, 11.00003);
      final points = <LatLng>[a, b, c, d, a];

      final measured = ReversedStems.of(points);
      expect(measured.count, 0);
      expect(measured.stemM, 0);
      expect(measured.routeM, closeTo(polylineLengthMeters(points), 1e-9));
    });

    test('dense short edges are measured without quantisation collapse', () {
      final leg = <LatLng>[
        for (var i = 0; i <= 10; i++) LatLng(48.0 + i * 0.000001, 11.0),
      ];
      final points = <LatLng>[...leg, ...leg.reversed.skip(1)];

      final measured = ReversedStems.of(points);
      expect(measured.count, 1);
      expect(measured.routeM, closeTo(polylineLengthMeters(points), 1e-9));
      expect(measured.stemM, closeTo(measured.routeM / 2, 1e-9));
      expect(measured.share, closeTo(0.5, 1e-9));
    });

    test('a partial stem retrace measures only the retraced part', () {
      final n1 = destinationPoint(start, 90, 100);
      final n2 = destinationPoint(start, 90, 200);
      final n3 = destinationPoint(start, 90, 300);
      final side = destinationPoint(n1, 0, 500);
      final points = <LatLng>[
        start,
        n1,
        n2,
        n3,
        n2,
        n1,
        side,
        start,
        ...rectangle(start).skip(1),
      ];

      final measured = ReversedStems.of(points);
      expect(measured.count, 1);
      expect(measured.stemM, closeTo(200, 1));
    });

    test('a substantial lollipop access stem is measured, not exempted', () {
      final measured = ReversedStems.of(lollipop(start, 600));

      expect(measured.count, 1);
      expect(measured.stemM, closeTo(600, 1));
      expect(isMaterialReversedStem(measured), isTrue);
    });

    test('a substantial stem at the route end is measured too', () {
      final middle = destinationPoint(start, 90, 300);
      final end = destinationPoint(start, 90, 600);
      final measured = ReversedStems.of(<LatLng>[
        ...rectangle(start),
        middle,
        end,
        middle,
        start,
      ]);

      expect(measured.count, 1);
      expect(measured.stemM, closeTo(600, 1));
      expect(isMaterialReversedStem(measured), isTrue);
    });

    test('a whole-route out-and-back is measured too', () {
      final middle = destinationPoint(start, 90, 1000);
      final end = destinationPoint(start, 90, 2000);
      final measured = ReversedStems.of(<LatLng>[
        start,
        middle,
        end,
        middle,
        start,
      ]);

      expect(measured.count, 1);
      expect(measured.stemM, closeTo(2000, 1));
      expect(measured.share, closeTo(0.5, 1e-3));
    });

    test('three traversals measure the road once, not once per reversal', () {
      final end = destinationPoint(start, 90, 100);
      final measured = ReversedStems.of(<LatLng>[start, end, start, end]);

      expect(measured.count, 2);
      expect(measured.stemM, closeTo(100, 0.5));
      expect(measured.routeM, closeTo(300, 1));
      expect(measured.share, closeTo(1 / 3, 1e-3));
    });

    test('overlapping matches in one repeated run union their edges', () {
      // Out three edges, back one, out the same one again, then all the way
      // home. The first one-edge match overlaps the longer match starting at
      // the next repeated edge; the shared edge must still be counted once.
      final n1 = destinationPoint(start, 90, 100);
      final n2 = destinationPoint(start, 90, 200);
      final n3 = destinationPoint(start, 90, 300);
      final measured = ReversedStems.of(<LatLng>[
        start,
        n1,
        n2,
        n3,
        n2,
        n3,
        n2,
        n1,
        start,
      ]);

      expect(measured.count, 2);
      expect(measured.stemM, closeTo(300, 1));
      expect(measured.routeM, closeTo(800, 2));
      expect(measured.share, closeTo(0.375, 1e-3));
    });

    test('there is no two-kilometre stem-length cliff', () {
      final under = ReversedStems.of(rectangleWithSpur(start, 1990));
      final over = ReversedStems.of(rectangleWithSpur(start, 2010));

      expect(under.count, 1);
      expect(over.count, 1);
      expect(over.stemM, greaterThan(under.stemM));
      expect(over.stemM - under.stemM, closeTo(20, 1));
    });

    test('turning loops either side of 200 m measure the same stem', () {
      List<LatLng> withBulb(double sideM) {
        final stemMiddle = destinationPoint(start, 90, 250);
        final end = destinationPoint(start, 90, 500);
        final north = destinationPoint(end, 0, sideM);
        final east = destinationPoint(north, 90, sideM);
        final south = destinationPoint(east, 180, sideM);
        return <LatLng>[
          start,
          stemMiddle,
          end,
          north,
          east,
          south,
          end,
          stemMiddle,
          start,
          ...rectangle(start).skip(1),
        ];
      }

      final under = ReversedStems.of(withBulb(49.75)); // about 199 m
      final over = ReversedStems.of(withBulb(50.25)); // about 201 m
      expect(under.count, 1);
      expect(over.count, 1);
      expect(under.stemM, closeTo(500, 1));
      expect(over.stemM, closeTo(under.stemM, 0.5));
    });

    test('nested branches measure their own runs without double-counting', () {
      final sharedMiddle = destinationPoint(start, 90, 250);
      final fork = destinationPoint(start, 90, 500);
      final aMiddle = destinationPoint(fork, 0, 150);
      final aEnd = destinationPoint(fork, 0, 300);
      final bMiddle = destinationPoint(fork, 180, 150);
      final bEnd = destinationPoint(fork, 180, 300);
      final points = <LatLng>[
        start,
        sharedMiddle,
        fork,
        aMiddle,
        aEnd,
        aMiddle,
        fork,
        bMiddle,
        bEnd,
        bMiddle,
        fork,
        sharedMiddle,
        start,
        ...rectangle(start).skip(1),
      ];

      final measured = ReversedStems.of(points);
      expect(measured.count, 3);
      expect(measured.stemM, closeTo(1100, 3));
    });

    test('centre-colliding shells still measure the inner stem', () {
      // Edge sequence A X1 X2 B B^-1 Y1 Y2 A^-1: A is the access edge and
      // B a dead-end branch inside the loop. Old centre-grouped shells could
      // collapse the two centres and lose B; repeated runs cannot.
      final n0 = start;
      final n1 = destinationPoint(n0, 90, 500); // end of A
      final n2 = destinationPoint(n1, 0, 1000);
      final n3 = destinationPoint(n2, 90, 1000);
      final bMiddle = destinationPoint(n3, 90, 150);
      final bEnd = destinationPoint(n3, 90, 300);
      final y1End = destinationPoint(n3, 180, 1000);
      final points = <LatLng>[
        n0,
        n1,
        n2,
        n3,
        bMiddle,
        bEnd,
        bMiddle,
        n3,
        y1End,
        n1,
        n0,
      ];

      final measured = ReversedStems.of(points);
      expect(measured.count, 2);
      expect(measured.stemM, closeTo(800, 2));
    });

    test('materiality needs both an absolute and a route-share boundary', () {
      const material = ReversedStems(routeM: 25000, stemM: 250, count: 1);
      expect(isMaterialReversedStem(material), isTrue);
      expect(
        isMaterialReversedStem(
          const ReversedStems(routeM: 25000, stemM: 249, count: 1),
        ),
        isFalse,
      );
      expect(
        isMaterialReversedStem(
          const ReversedStems(routeM: 30000, stemM: 250, count: 1),
        ),
        isFalse,
        reason: '250 m is under one percent of a 30 km route',
      );
    });

    test('degenerate input measures nothing but says so cleanly', () {
      expect(ReversedStems.of(const <LatLng>[]).count, 0);
      expect(ReversedStems.of(const <LatLng>[start]).routeM, 0);
      expect(ReversedStems.none.toString(), contains('ReversedStems'));
    });
  });

  group('BRouter oracle round trips', () {
    // Goldens measured with the exact-coordinate matcher over the recorded
    // GeoJSON polylines: 005 has one 42.5967 m junction reversal in a
    // 9454.6413 m travelled polyline, under both materiality boundaries;
    // 011 has three mirrored matches totalling 976.4157 m of unique stem in
    // 16810.3078 m travelled (5.81 %), material. The full polyline lengths
    // include short geometry that the 4-decimal repeated-segment measurement
    // collapses, so they intentionally differ from RepeatedGeometry.totalM.
    ReversedStems measure(String name) {
      final file = File(
        '../../../tools/brouter-oracle/corpus/responses/$name.geojson',
      );
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      return ReversedStems.of(RouteResult.fromGeoJson(json).positions);
    }

    test(
      'roundtrip-005 keeps its small junction reversal below materiality',
      () {
        final measured = measure('roundtrip-005');
        expect(measured.routeM, closeTo(9454.6413, 0.0001));
        expect(measured.stemM, closeTo(42.5967, 0.0001));
        expect(measured.count, 1);
        expect(isMaterialReversedStem(measured), isFalse);
      },
    );

    test('roundtrip-011 measures the material stems BRouter produced', () {
      final measured = measure('roundtrip-011');
      expect(measured.routeM, closeTo(16810.3078, 0.0001));
      expect(measured.stemM, closeTo(976.4157, 0.0001));
      expect(measured.count, 3);
      expect(measured.share, greaterThan(materialReversedStemMinShare));
      expect(isMaterialReversedStem(measured), isTrue);
    });
  });
}
