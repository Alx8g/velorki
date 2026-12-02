import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/navigation/application/route_geometry.dart';
import 'package:velorki_geo/velorki_geo.dart';

/// One degree of latitude, the same figure the recording fakes use.
const double _metresPerDegree = 111194.9266;

/// One degree of longitude at 48°.
final double _metresPerDegreeEast =
    _metresPerDegree * math.cos(48 * math.pi / 180);

/// A point [alongM] north of 48°/11° and [asideM] east of it.
LatLng _at(double alongM, {double asideM = 0}) =>
    LatLng(48 + alongM / _metresPerDegree, 11 + asideM / _metresPerDegreeEast);

/// A straight kilometre north, a point every 100 m.
List<LatLng> _line() => <LatLng>[for (var i = 0; i <= 10; i++) _at(i * 100.0)];

/// Two kilometres north, a point every 10 m: dense enough that the windowed
/// projection's sixty-segment reach does not cover the whole line.
List<LatLng> _denseLine() => <LatLng>[
  for (var i = 0; i <= 200; i++) _at(i * 10.0),
];

/// North for 500 m, east for 100 m, then south again: a rectangular U-turn.
List<LatLng> _uTurnLine() => <LatLng>[
  for (var i = 0; i <= 5; i++) _at(i * 100.0),
  _at(500, asideM: 50),
  _at(500, asideM: 100),
  for (var i = 4; i >= 0; i--) _at(i * 100.0, asideM: 100),
];

/// Exactly [legM] metres north and then south again over the same
/// coordinates, in fifty-metre segments.
List<LatLng> _outAndBackLine({double legM = 500}) {
  final steps = legM ~/ 50;
  return <LatLng>[
    for (var i = 0; i <= steps; i++) _at(i * 50.0),
    for (var i = steps - 1; i >= 0; i--) _at(i * 50.0),
  ];
}

/// [legM] metres north, across [apartM] metres, and the same way south
/// again, in fifty-metre segments on the long legs.
List<LatLng> _parallelReturnLine(double apartM, {double legM = 1000}) {
  final steps = legM ~/ 50;
  return <LatLng>[
    for (var i = 0; i <= steps; i++) _at(i * 50.0),
    _at(legM, asideM: apartM),
    for (var i = steps - 1; i >= 0; i--) _at(i * 50.0, asideM: apartM),
  ];
}

/// The point [east] metres east and [north] metres north of 48°/11°.
LatLng _xy(double east, double north) => _at(north, asideM: east);

/// Two diamond loops sharing their centre, every side cut into ten segments:
/// a figure of eight whose crossings are eighty segments apart.
List<LatLng> _figureEight() {
  const corners = <(double, double)>[
    (0, 0),
    (250, 250),
    (500, 0),
    (250, -250),
    (0, 0),
    (-250, 250),
    (-500, 0),
    (-250, -250),
    (0, 0),
  ];
  final line = <LatLng>[_xy(corners.first.$1, corners.first.$2)];
  for (var corner = 0; corner < corners.length - 1; corner++) {
    final from = corners[corner];
    final to = corners[corner + 1];
    for (var step = 1; step <= 10; step++) {
      final t = step / 10;
      line.add(
        _xy(from.$1 + (to.$1 - from.$1) * t, from.$2 + (to.$2 - from.$2) * t),
      );
    }
  }
  return line;
}

/// The points [alongs] metres along [line].
List<LatLng> _pointsAlong(List<LatLng> line, Iterable<double> alongs) {
  final cumulative = cumulativeDistances(line);
  return <LatLng>[
    for (final along in alongs) pointAlong(line, cumulative, along),
  ];
}

/// Projects [fixes] in order, carrying each result's segment into the next
/// window exactly as the navigation controller does.
List<LineProjection> _windowedSeries(List<LatLng> line, List<LatLng> fixes) {
  final cumulative = cumulativeDistances(line);
  final projections = <LineProjection>[];
  int? segment;
  double? alongM;
  for (final fix in fixes) {
    final projection = projectOnLineWindowed(
      line,
      fix,
      cumulative: cumulative,
      lastSegment: segment,
      lastAlongM: alongM,
    );
    segment = projection.segment;
    alongM = projection.alongM;
    projections.add(projection);
  }
  return projections;
}

/// The windowed series is the full projection's answer at every fix, segment
/// included, for a ride whose geometry leaves no genuine ambiguity.
void _expectWindowedMatchesFull(List<LatLng> line, List<LatLng> fixes) {
  final cumulative = cumulativeDistances(line);
  final windowed = _windowedSeries(line, fixes);
  for (var i = 0; i < fixes.length; i++) {
    final full = projectOnLine(line, fixes[i], cumulative: cumulative);
    expect(windowed[i].segment, full.segment, reason: 'segment at fix $i');
    expect(
      windowed[i].distanceM,
      closeTo(full.distanceM, 0.01),
      reason: 'distance at fix $i',
    );
    expect(
      windowed[i].alongM,
      closeTo(full.alongM, 0.01),
      reason: 'along at fix $i',
    );
  }
}

void main() {
  test('the cumulative distances follow the line', () {
    final cumulative = cumulativeDistances(_line());

    expect(cumulative.first, 0);
    expect(cumulative[5], closeTo(500, 2));
    expect(cumulative.last, closeTo(1000, 2));
  });

  test('a point beside the line projects onto it', () {
    final projection = projectOnLine(_line(), _at(450, asideM: 40));

    expect(projection.distanceM, closeTo(40, 2));
    expect(projection.alongM, closeTo(450, 2));
  });

  test('a point on the line is on the line', () {
    final projection = projectOnLine(_line(), _at(300));

    expect(projection.distanceM, lessThan(1));
    expect(projection.alongM, closeTo(300, 2));
  });

  test('an empty line is infinitely far away', () {
    final projection = projectOnLine(const <LatLng>[], _at(0));

    expect(projection.distanceM, double.infinity);
    expect(projection.alongM, 0);
  });

  group('projectOnLineWindowed', () {
    test('with no prior segment it is the full projection', () {
      final line = _denseLine();
      final cumulative = cumulativeDistances(line);
      final fix = _at(1370, asideM: 25);

      final full = projectOnLine(line, fix, cumulative: cumulative);
      final windowed = projectOnLineWindowed(line, fix, cumulative: cumulative);

      expect(windowed.segment, full.segment);
      expect(windowed.distanceM, closeTo(full.distanceM, 0.01));
      expect(windowed.alongM, closeTo(full.alongM, 0.01));
    });

    test('matches the full projection on ordinary forward riding', () {
      final line = _denseLine();
      final fixes = <LatLng>[
        _at(80),
        _at(145, asideM: 8),
        _at(230, asideM: -12),
        _at(410, asideM: 15),
        _at(700),
      ];

      _expectWindowedMatchesFull(line, fixes);
    });

    test('matches the full projection around a U-turn', () {
      final line = _uTurnLine();
      final fixes = _pointsAlong(line, const <double>[
        120,
        470,
        540,
        610,
        930,
        1300,
      ]);

      _expectWindowedMatchesFull(line, fixes);
    });

    test('matches the full projection on a figure of eight away from its '
        'crossing', () {
      final line = _figureEight();
      final fixes = _pointsAlong(line, const <double>[
        180,
        500,
        900,
        1200,
        1600,
        2000,
        2500,
      ]);

      _expectWindowedMatchesFull(line, fixes);
    });

    test(
      'at the figure-of-eight crossing it stays on the pass being ridden',
      () {
        final line = _figureEight();
        final cumulative = cumulativeDistances(line);
        // The centre is a point of the line at segments 0, 40 and 80. A full
        // scan ties and keeps the first pass; the rider is on the second.
        final centreAlong = cumulative[40];
        final fixes = _pointsAlong(line, <double>[
          centreAlong - 120,
          centreAlong - 30,
          centreAlong,
        ]);

        final windowed = _windowedSeries(line, fixes);
        final fullAtCentre = projectOnLine(
          line,
          fixes.last,
          cumulative: cumulative,
        );

        expect(fullAtCentre.segment, 0);
        expect(windowed.last.segment, isIn(<int>[39, 40]));
        expect(windowed.last.alongM, closeTo(centreAlong, 0.01));
        expect(windowed.last.distanceM, lessThan(0.01));
      },
    );

    test('follows an off-route excursion without jumping backwards', () {
      final line = _denseLine();
      final fixes = <LatLng>[
        _at(105),
        _at(205),
        _at(305, asideM: 150),
        _at(415, asideM: 150),
        _at(505, asideM: 80),
        _at(605, asideM: 20),
      ];

      final windowed = _windowedSeries(line, fixes);

      // Continuity is allowed to cost a few metres of along-route precision
      // while the fix is far off the line, but not to reverse the ride.
      for (var i = 1; i < windowed.length; i++) {
        expect(
          windowed[i].alongM,
          greaterThan(windowed[i - 1].alongM),
          reason: 'fix $i',
        );
      }
      expect(windowed[2].alongM, closeTo(300, 5.5));
      expect(windowed[3].alongM, closeTo(410, 5.5));
      expect(windowed.last.alongM, closeTo(605, 0.5));
      expect(windowed.last.distanceM, closeTo(20, 0.5));
    });

    test('finds the rider again after a jump ahead beyond the window', () {
      final line = _denseLine();
      // Nine hundred metres ahead: the metre-sized local window ends well
      // behind the second fix, so only the whole-line fallback can be right
      // here.
      final fixes = _pointsAlong(line, const <double>[100, 1000, 1060]);

      _expectWindowedMatchesFull(line, fixes);
      expect(_windowedSeries(line, fixes)[1].segment, greaterThan(90));
    });

    test('an exact reversed overlap advances onto the return leg', () {
      final line = _outAndBackLine();
      const alongs = <double>[350, 450, 500, 550, 600, 700, 900];

      final windowed = _windowedSeries(line, _pointsAlong(line, alongs));

      for (var i = 0; i < alongs.length; i++) {
        expect(
          windowed[i].alongM,
          closeTo(alongs[i], 0.1),
          reason: 'fix $i must not walk back down the outward leg',
        );
        expect(windowed[i].distanceM, lessThan(0.01));
      }
    });

    test('continuity decides a near tie against a slightly closer pass', () {
      // The return leg is five millimetres from the outward one. Noise has
      // put the fix four millimetres from the return leg and only one from
      // the outward one, but that is still the same place as far as the
      // projection is concerned; continuity, not the noise, decides it.
      final line = <LatLng>[
        for (var i = 0; i <= 10; i++) _xy(0.005, i * 50.0),
        _xy(0, 500),
        for (var i = 9; i >= 0; i--) _xy(0, i * 50.0),
      ];
      final cumulative = cumulativeDistances(line);
      final turnAlong = cumulative[11];

      final projection = projectOnLineWindowed(
        line,
        _xy(0.004, 450),
        cumulative: cumulative,
        lastSegment: 10,
        lastAlongM: turnAlong,
      );

      expect(projection.segment, greaterThanOrEqualTo(11));
      expect(projection.alongM, closeTo(turnAlong + 50, 0.1));
    });

    test('a real reversal on an overlap is not forced forward', () {
      final line = _outAndBackLine();
      // Still on the outward leg, the rider turns round early and comes back
      // fifty metres. The return leg is much further ahead along the route,
      // so the smaller backwards move is the honest continuity match.
      final fixes = _pointsAlong(line, const <double>[400, 350]);

      final windowed = _windowedSeries(line, fixes);

      expect(windowed.first.alongM, closeTo(400, 0.1));
      expect(windowed.last.alongM, closeTo(350, 0.1));
    });

    test('a sparse jump onto an exact out-and-back return leg is forward', () {
      final line = _outAndBackLine(legM: 1000);
      final cumulative = cumulativeDistances(line);
      // Seven hundred metres past the turnaround on the return leg is the
      // same physical place as three hundred metres out. Both continuity
      // penalties saturate at the cap there, but the uncapped backward jump
      // is still the heavier one.
      final fix = pointAlong(line, cumulative, 1700);

      final projection = projectOnLineWindowed(
        line,
        fix,
        cumulative: cumulative,
        lastSegment: 19,
        lastAlongM: 1000,
        headingDeg: null,
      );

      expect(projection.alongM, closeTo(1700, 0.5));
      expect(projection.distanceM, lessThan(0.01));
    });

    test('a course breaks an exact overlap tie before there is history', () {
      final line = _outAndBackLine();
      final cumulative = cumulativeDistances(line);
      final fix = _pointsAlong(line, const <double>[550]).single;

      final projection = projectOnLineWindowed(
        line,
        fix,
        cumulative: cumulative,
        headingDeg: 180,
      );

      expect(projection.alongM, closeTo(550, 0.1));

      final outward = projectOnLineWindowed(
        line,
        fix,
        cumulative: cumulative,
        headingDeg: 0,
      );
      expect(outward.alongM, closeTo(450, 0.1));
    });

    test(
      'noise nearer the opposite parallel pass stays on the current one',
      () {
        final line = _parallelReturnLine(30, legM: 500);
        final cumulative = cumulativeDistances(line);
        final first = pointAlong(line, cumulative, 250);
        // Twenty metres from the outward leg and ten from the return one, with
        // the two passes over five hundred metres apart along the route. The
        // local answer is outside the fifteen-metre fallback distance, so the
        // whole line is searched; the jump penalty is what keeps the noise
        // from becoming a thousand-metre leap through the ride.
        final noisy = _xy(20, 250);

        final windowed = _windowedSeries(line, <LatLng>[first, noisy]);

        expect(windowed.first.alongM, closeTo(250, 0.1));
        expect(windowed.last.distanceM, closeTo(20, 0.5));
        expect(windowed.last.alongM, closeTo(250, 0.5));
      },
    );

    test('a bogus opposite course does not jump noise to the other pass', () {
      final line = _parallelReturnLine(30, legM: 500);
      final cumulative = cumulativeDistances(line);
      final firstProjection = projectOnLineWindowed(
        line,
        pointAlong(line, cumulative, 250),
        cumulative: cumulative,
      );
      // The same twenty-versus-ten-metre noise as above, now with a course
      // exactly backwards on the outward leg. At this scale a standstill or
      // low-speed course is not evidence that can overcome ten metres of
      // lateral geometry.
      final noisy = projectOnLineWindowed(
        line,
        _xy(20, 250),
        cumulative: cumulative,
        lastSegment: firstProjection.segment,
        lastAlongM: firstProjection.alongM,
        headingDeg: 180,
      );

      expect(noisy.distanceM, closeTo(20, 0.5));
      expect(noisy.nearestDistanceM, closeTo(10, 0.5));
      expect(noisy.alongM, closeTo(250, 0.5));
      expect(noisy.segment, lessThan(10));
    });

    test('a jump onto a parallel return leg is found when the evidence is '
        'clear', () {
      final line = _parallelReturnLine(100);
      // From 300 m on the outward leg to the point opposite 500 m on the
      // return leg: 1520 m along the route, far outside the local window.
      // The legs are a hundred metres apart, so the exact match on the
      // return leg is strong enough evidence to outweigh the continuity
      // penalty; twenty metres away it would not be.
      final fixes = _pointsAlong(line, const <double>[300, 1520]);

      final windowed = _windowedSeries(line, fixes);

      expect(windowed.first.alongM, closeTo(300, 0.1));
      expect(windowed.last.alongM, closeTo(1520, 0.1));
      expect(windowed.last.distanceM, lessThan(0.01));
    });

    test('an exact match far ahead is found once the old pass is plainly '
        'wrong', () {
      final line = _parallelReturnLine(100, legM: 2000);
      final cumulative = cumulativeDistances(line);
      final rejoinAlong = cumulative.last - 250;
      // More than three and a half kilometres along the route from the
      // first fix, but exactly on the return leg. The old pass is a hundred
      // metres away, so only continuity is against the jump; an uncapped
      // penalty for that distance along the line would outweigh the exact
      // match and hold the rider to the old pass.
      final fixes = _pointsAlong(line, <double>[250, rejoinAlong]);

      final windowed = _windowedSeries(line, fixes);

      expect(windowed.first.alongM, closeTo(250, 0.1));
      expect(windowed.last.alongM, closeTo(rejoinAlong, 0.1));
      expect(windowed.last.distanceM, lessThan(0.01));
    });

    test('a tight switchback keeps moving onto its return leg', () {
      final line = _parallelReturnLine(15);
      const alongs = <double>[300, 950, 1005, 1030, 1200, 1500];

      final windowed = _windowedSeries(line, _pointsAlong(line, alongs));

      for (var i = 0; i < alongs.length; i++) {
        expect(windowed[i].alongM, closeTo(alongs[i], 0.1), reason: 'fix $i');
      }
    });

    test('the figure of eight continues past its crossing', () {
      final line = _figureEight();
      final cumulative = cumulativeDistances(line);
      final centreAlong = cumulative[40];
      final alongs = <double>[
        centreAlong - 300,
        centreAlong - 120,
        centreAlong - 30,
        centreAlong,
        centreAlong + 30,
        centreAlong + 120,
      ];

      final windowed = _windowedSeries(line, _pointsAlong(line, alongs));

      for (var i = 0; i < alongs.length; i++) {
        expect(windowed[i].alongM, closeTo(alongs[i], 0.1), reason: 'fix $i');
      }
    });

    test('empty, one-point and two-point lines project safely', () {
      final empty = projectOnLineWindowed(
        const <LatLng>[],
        _at(0),
        lastSegment: 0,
        lastAlongM: 0,
      );
      expect(empty.distanceM, double.infinity);
      expect(empty.segment, -1);
      expect(empty.snapped, isNull);

      final singlePoint = _at(0);
      final single = projectOnLineWindowed(
        <LatLng>[singlePoint],
        _at(0, asideM: 12),
        lastSegment: 0,
        lastAlongM: 0,
      );
      expect(single.distanceM, closeTo(12, 0.5));
      expect(single.alongM, 0);
      expect(single.segment, 0);
      expect(single.snapped, singlePoint);

      final twoPoints = <LatLng>[_at(0), _at(100)];
      final two = projectOnLineWindowed(
        twoPoints,
        _at(60, asideM: 4),
        lastSegment: 0,
        lastAlongM: 20,
      );
      expect(two.distanceM, closeTo(4, 0.5));
      expect(two.alongM, closeTo(60, 0.5));
      expect(two.segment, 0);
      expect(two.snapped, isNotNull);
    });
  });

  test('only the waypoints ahead of the rider are still to be visited', () {
    final waypoints = <LatLng>[_at(0), _at(300), _at(700), _at(1000)];

    final remaining = remainingWaypoints(_line(), waypoints, 400);

    expect(remaining, <LatLng>[_at(700), _at(1000)]);
  });

  test('a rider past every waypoint is still sent to the end', () {
    final waypoints = <LatLng>[_at(0), _at(300)];

    final remaining = remainingWaypoints(_line(), waypoints, 900);

    expect(remaining, <LatLng>[_at(1000)]);
  });

  test('a plan with no waypoints is guided to its end alone', () {
    final remaining = remainingWaypoints(_line(), const <LatLng>[], 0);

    expect(remaining, <LatLng>[_at(1000)]);
  });

  test('the last waypoint is not asked for twice', () {
    final waypoints = <LatLng>[_at(0), _at(600), _at(1000)];

    final remaining = remainingWaypoints(_line(), waypoints, 100);

    expect(remaining, <LatLng>[_at(600), _at(1000)]);
  });

  test('a waypoint beside the line counts by where it projects', () {
    final waypoints = <LatLng>[_at(200, asideM: 60), _at(1000)];

    expect(remainingWaypoints(_line(), waypoints, 100), <LatLng>[
      _at(200, asideM: 60),
      _at(1000),
    ]);
    expect(remainingWaypoints(_line(), waypoints, 300), <LatLng>[_at(1000)]);
  });

  group('stopAlongs', () {
    test('the ends are where the line starts and stops, the stops in '
        'between where they sit on it', () {
      final line = _line();
      final alongs = stopAlongs(line, cumulativeDistances(line), <LatLng>[
        _at(0),
        _at(300, asideM: 20),
        _at(700),
        _at(1000),
      ]);
      expect(alongs[0], 0);
      expect(alongs[1], closeTo(300, 1));
      expect(alongs[2], closeTo(700, 1));
      expect(alongs[3], closeTo(1000, 1));
    });

    test('on a loop the finish is at the end, not back at the start, and '
        'a stop passed twice is placed after the one before it', () {
      // Out 500 m north and back down the same street.
      final line = <LatLng>[
        for (var i = 0; i <= 5; i++) _at(i * 100.0),
        for (var i = 4; i >= 0; i--) _at(i * 100.0),
      ];
      final alongs = stopAlongs(line, cumulativeDistances(line), <LatLng>[
        _at(0),
        _at(500),
        _at(200),
        _at(0),
      ]);
      expect(alongs[1], closeTo(500, 1));
      expect(alongs[2], closeTo(800, 1), reason: 'on the way back');
      expect(alongs[3], closeTo(1000, 1));
    });
  });

  group('pointAlong', () {
    // Two kilometres north, then one east.
    final line = <LatLng>[
      const LatLng(48, 11),
      destinationPoint(const LatLng(48, 11), 0, 2000),
      destinationPoint(
        destinationPoint(const LatLng(48, 11), 0, 2000),
        90,
        1000,
      ),
    ];
    final cumulative = cumulativeDistances(line);

    test('lands between the two points around the distance', () {
      expect(
        haversineMeters(pointAlong(line, cumulative, 500), line[0]),
        closeTo(500, 1),
      );
      final onSecond = pointAlong(line, cumulative, 2400);
      expect(haversineMeters(onSecond, line[1]), closeTo(400, 1));
      expect(haversineMeters(onSecond, line[2]), closeTo(600, 1));
      expect(
        haversineMeters(pointAlong(line, cumulative, 2000), line[1]),
        lessThan(0.01),
      );
    });

    test('before the start is the start, past the end the end', () {
      expect(pointAlong(line, cumulative, -50), line.first);
      expect(pointAlong(line, cumulative, 99999), line.last);
      expect(
        pointAlong(<LatLng>[line.first], const <double>[0], 10),
        line.first,
      );
    });
  });
}
