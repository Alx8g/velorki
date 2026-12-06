import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';
import 'package:velorki_loops/velorki_loops.dart';

import 'fake_routing_backend.dart';

const start = LatLng(48.137213, 11.575612);
const lake = LatLng(48.0850, 11.2830);
const request = LoopRequest(start: start, targetM: 40000);

/// A rectangular loop of roughly four times [sideM].
List<LatLng> rectangularLoop(LatLng southWest, {double sideM = 2000}) {
  final north = destinationPoint(southWest, 0, sideM);
  final northEast = destinationPoint(north, 90, sideM);
  final east = destinationPoint(southWest, 90, sideM);
  return <LatLng>[southWest, north, northEast, east, southWest];
}

/// [rectangularLoop] with a dead-end stem ridden out and back first.
List<LatLng> loopWithSpur(LatLng southWest, double stemM) {
  final middle = destinationPoint(southWest, 90, stemM / 2);
  final end = destinationPoint(southWest, 90, stemM);
  return <LatLng>[
    southWest,
    middle,
    end,
    middle,
    ...rectangularLoop(southWest),
  ];
}

void main() {
  group('plan', () {
    test('returns at most three candidates, best first', () async {
      final backend = FakeRoutingBackend();
      final planner = LoopPlanner(backend: backend);
      final candidates = await planner.plan(request);
      expect(candidates, hasLength(3));
      for (var i = 1; i < candidates.length; i++) {
        expect(
          candidates[i - 1].score.total,
          lessThanOrEqualTo(candidates[i].score.total),
        );
      }
      expect(candidates.first.toString(), contains('LoopCandidate'));
    });

    test('a candidate carries its query, result, score and strategy', () async {
      final planner = LoopPlanner(backend: FakeRoutingBackend());
      final best = (await planner.plan(request)).first;
      expect(best.query.profile, 'trekking');
      expect(best.result.geometry, isNotEmpty);
      expect(best.score.features.targetM, 40000);
      expect(best.strategy, anyOf('roundtrip', 'viaOutAndBack', 'perimeter'));
    });

    test('candidates that do not route are skipped', () async {
      // Every round-trip query fails; only the perimeter ones survive.
      final backend = FakeRoutingBackend(failWhen: (q) => q.roundTrip);
      final planner = LoopPlanner(backend: backend);
      final candidates = await planner.plan(request);
      expect(candidates, isNotEmpty);
      expect(candidates.every((c) => c.strategy != 'roundtrip'), isTrue);
      // Eight directions, each rotated three times: "no track found" is worth
      // another try, and the round-trip strategy never produces anything here,
      // so it keeps turning the wheel to its limit.
      expect(backend.seen.where((q) => q.roundTrip), hasLength(32));
    });

    test('an entirely failing backend yields no candidates', () async {
      final planner = LoopPlanner(
        backend: FakeRoutingBackend(failWhen: (_) => true),
      );
      expect(await planner.plan(request), isEmpty);
    });

    test('a backend throwing something other than RoutingException is also '
        'survived', () async {
      final planner = LoopPlanner(backend: _ExplodingBackend());
      expect(await planner.plan(request), isEmpty);
    });

    test('no strategy proposing anything gives no candidates', () async {
      final backend = FakeRoutingBackend();
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [ViaOutAndBackStrategy()], // needs a via
      );
      expect(await planner.plan(request), isEmpty);
      expect(backend.seen, isEmpty);
    });

    test('topN is configurable', () async {
      final planner = LoopPlanner(backend: FakeRoutingBackend(), topN: 1);
      expect(await planner.plan(request), hasLength(1));
    });
  });

  group('the loop filter', () {
    test('a candidate with a beeline over water is thrown away', () async {
      // Every answer carries eight kilometres of ferry, which is what the
      // Funchal round trip really came back with.
      final backend = FakeRoutingBackend(
        offRoadM: 8400,
        lengthFor: (_) => 30000,
      );
      final planner = LoopPlanner(backend: backend, maxRetries: 0);
      expect(await planner.plan(request), isEmpty);
      expect(backend.seen, isNotEmpty);
    });

    test('a doubled out-and-back is not a loop', () async {
      final backend = FakeRoutingBackend(shape: FakeShape.outAndBack);
      final planner = LoopPlanner(backend: backend, maxRetries: 0);
      expect(await planner.plan(request), isEmpty);
    });

    test('a proper loop comes through, and carries its quality', () async {
      final planner = LoopPlanner(backend: FakeRoutingBackend());
      final best = (await planner.plan(request)).first;
      expect(best.quality.offRoadM, 0);
      expect(best.quality.repeatedShare, 0);
      expect(best.quality.lengthM, best.result.lengthM);
    });

    test('"different way back" off keeps the out-and-back', () async {
      final backend = FakeRoutingBackend(shape: FakeShape.outAndBack);
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy(allowSameWayBack: true)],
        maxRetries: 0,
      );
      final found = await planner.plan(request);
      expect(found, isNotEmpty);
      expect(found.first.quality.repeatedShare, closeTo(0.5, 1e-6));
    });

    test('LoopFilter.none keeps what the default throws away', () async {
      final planner = LoopPlanner(
        backend: FakeRoutingBackend(shape: FakeShape.outAndBack),
        filter: LoopFilter.none,
        maxRetries: 0,
      );
      final found = await planner.plan(request);
      expect(found, isNotEmpty);
      expect(found.first.quality.repeatedShare, closeTo(0.5, 1e-6));
    });

    test('a rejected candidate is retried with a rotated bearing', () async {
      // The ferry is only in the water to the south-east; rotating away from
      // it finds a real loop, which is exactly the Funchal fix.
      final backend = FakeRoutingBackend(
        lengthFor: (_) => 30000,
        offRoadMFor: (q) =>
            (q.roundTripDirectionDeg ?? 0) % 360 == 180 ? 8400 : 0,
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy()],
      );
      final found = await planner.plan(request);
      expect(found, hasLength(3));
      expect(
        backend.seen.map((q) => q.roundTripDirectionDeg),
        contains(180 + loopRetryRotationDeg),
      );
      expect(found.every((c) => c.quality.offRoadM == 0), isTrue);
    });

    test('a perimeter point that landed in the sea is thrown away', () async {
      // The fake draws a query through its waypoints, so a backend that
      // ignores one and rides somewhere else is what a snapped-far-away point
      // looks like from here.
      final backend = _DisplacingBackend(FakeRoutingBackend());
      final planner = LoopPlanner(
        backend: backend,
        strategies: [PerimeterStrategy(rotations: 1)],
        maxRetries: 0,
      );
      expect(await planner.plan(request), isEmpty);
    });

    test(
      'a strategy with nothing to show keeps rotating, three times',
      () async {
        // A coastal start where every invented bearing runs into the sea.
        final backend = FakeRoutingBackend(
          offRoadM: 8400,
          lengthFor: (_) => 30000,
        );
        final planner = LoopPlanner(
          backend: backend,
          strategies: const [RoundtripStrategy(directions: 2)],
        );
        expect(await planner.plan(request), isEmpty);
        expect(
          backend.seen,
          hasLength(8),
          reason: '2 queries, three rotations each',
        );
        expect(
          backend.seen.map((q) => q.roundTripDirectionDeg).toSet(),
          hasLength(8),
          reason: 'every attempt heads somewhere else',
        );
      },
    );

    test('a strategy that has a loop rotates once and stops', () async {
      // The whole southern quadrant is water, so the rotated retry is refused
      // as well; the other seven bearings are loops, so the wheel stops there
      // instead of eating the deadline.
      final backend = FakeRoutingBackend(
        lengthFor: (_) => 30000,
        offRoadMFor: (q) {
          final dir = (q.roundTripDirectionDeg ?? 0) % 360;
          return dir >= 135 && dir <= 225 ? 8400 : 0;
        },
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy()],
      );
      expect(await planner.plan(request), isNotEmpty);
      expect(
        backend.seen,
        hasLength(11),
        reason: '8 directions, one retry for each of the three over water',
      );
      // 153 and 198 are still water, but the strategy already has loops, so
      // neither is rotated a second time.
      expect(
        backend.seen.map((q) => q.roundTripDirectionDeg),
        containsAll(<double>[153, 198, 243]),
      );
    });
  });

  group('the target distance', () {
    const thirty = LoopRequest(start: start, targetM: 30000);

    test('a candidate far off the target is retried with a corrected '
        'radius', () async {
      // Whatever radius it is given, the engine answers 27 % long: the
      // Funchal 30 km request that keeps coming back as 38 km. Correcting the
      // radius by target / length is what lands on the right ring.
      final backend = FakeRoutingBackend(
        lengthFor: (q) => (q.roundTripDistanceM ?? 0) * (math.pi + 2) * 1.27,
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy(directions: 1)],
      );
      final found = await planner.plan(thirty);

      expect(found, hasLength(1), reason: 'the 38 km one is not shown');
      expect(found.first.result.lengthM, closeTo(30000, 1));
      expect(found.first.farFromTarget, isFalse);
      expect(backend.seen, hasLength(2));
      expect(
        backend.seen.last.roundTripDistanceM,
        lessThan(backend.seen.first.roundTripDistanceM!),
      );
      expect(backend.seen.last.roundTripDirectionDeg, loopRetryRotationDeg);
    });

    test(
      'an exhausted retry budget still shows the best far candidate',
      () async {
        // No radius and no bearing helps here: the north is 60 km long, the
        // south 42. Once the budget is spent the rider gets the 42 km one
        // rather than an empty sheet.
        final backend = FakeRoutingBackend(
          lengthFor: (q) =>
              ((q.roundTripDirectionDeg ?? 0) % 360) < 90 ? 60000 : 42000,
        );
        final planner = LoopPlanner(
          backend: backend,
          strategies: const [RoundtripStrategy(directions: 2)],
        );
        final found = await planner.plan(thirty);

        expect(found, isNotEmpty);
        expect(found.first.result.lengthM, 42000);
        expect(found.first.farFromTarget, isTrue);
        expect(found.first.toString(), contains('far from the target'));
        expect(
          backend.seen,
          hasLength(8),
          reason: '2 directions, three retries each',
        );
      },
    );

    test('a candidate within 25 % is shown straight away', () async {
      final backend = FakeRoutingBackend(
        lengthFor: (q) => (q.roundTripDistanceM ?? 0) * (math.pi + 2) * 1.2,
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy(directions: 1)],
      );
      final found = await planner.plan(thirty);

      expect(found, hasLength(1));
      expect(found.first.result.lengthM, closeTo(36000, 1));
      expect(found.first.farFromTarget, isFalse);
      expect(backend.seen, hasLength(1), reason: 'nothing to correct');
    });

    test('a far candidate is dropped once a nearer one is found', () async {
      // The first bearing is hopeless whatever radius it gets; the second is
      // exactly right. The hopeless one never reaches the rider.
      final backend = FakeRoutingBackend(
        lengthFor: (q) => ((q.roundTripDirectionDeg ?? 0) % 360) < 90
            ? 60000
            : (q.roundTripDistanceM ?? 0) * (math.pi + 2),
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy(directions: 2)],
      );
      final found = await planner.plan(thirty);

      expect(found.every((c) => !c.farFromTarget), isTrue);
      expect(found.single.result.lengthM, closeTo(30000, 1));
    });

    test(
      'a spurred at-target loop does not hide a clean held fallback',
      () async {
        final spurred = loopWithSpur(start, 800);
        final targetM = polylineLengthMeters(spurred);
        final backend = FakeRoutingBackend(
          geometryFor: (q) => (q.roundTripDirectionDeg ?? 0) == 0
              ? spurred
              : rectangularLoop(start, sideM: 1000),
        );
        final planner = LoopPlanner(
          backend: backend,
          strategies: const [RoundtripStrategy(directions: 2)],
          concurrency: 1,
          maxRetries: 0,
        );

        final found = await planner.plan(
          LoopRequest(start: start, targetM: targetM),
        );

        expect(found, hasLength(2));
        final fallback = found.singleWhere((c) => c.farFromTarget);
        final atTarget = found.singleWhere((c) => !c.farFromTarget);
        expect(isMaterialReversedStem(fallback.quality.reversedStems), isFalse);
        expect(isMaterialReversedStem(atTarget.quality.reversedStems), isTrue);
        expect(
          found.first,
          same(fallback),
          reason: 'the scorer arbitrates once both are visible',
        );
        expect(
          backend.seen,
          hasLength(2),
          reason: 'showing the fallback is cost-neutral',
        );
      },
    );
  });

  group('a strategy that throws', () {
    test('is skipped like a query that does not route, and the stream '
        'still closes', () async {
      final backend = FakeRoutingBackend();
      final planner = LoopPlanner(
        backend: backend,
        strategies: [
          const _ThrowingStrategy(proposeFirst: 2),
          const RoundtripStrategy(directions: 2),
        ],
      );

      final found = await planner
          .planStream(request)
          .toList()
          .timeout(const Duration(seconds: 5));

      // What it proposed before it failed is still tried, and so is the
      // strategy after it.
      expect(backend.seen, hasLength(4));
      expect(found.map((c) => c.strategy).toSet(), {'throwing', 'roundtrip'});
    });

    test('with nothing else to try ends the search empty', () async {
      final planner = LoopPlanner(
        backend: FakeRoutingBackend(),
        strategies: const [_ThrowingStrategy()],
      );
      expect(
        await planner.plan(request).timeout(const Duration(seconds: 5)),
        isEmpty,
      );
    });
  });

  group('candidate budget', () {
    test('maxCandidates caps the number of routing calls', () async {
      final backend = FakeRoutingBackend();
      final planner = LoopPlanner(backend: backend, maxCandidates: 5);
      await planner.plan(request);
      expect(backend.seen, hasLength(5));
    });

    test('the default budget covers all three strategies', () async {
      final backend = FakeRoutingBackend();
      final planner = LoopPlanner(backend: backend);
      await planner.plan(
        const LoopRequest(start: start, via: [lake], targetM: 120000),
      );
      // 8 roundtrip + 5 via variants would be 13; the budget is 12.
      expect(backend.seen, hasLength(12));
      expect(backend.seen.where((q) => q.roundTrip), hasLength(8));
    });
  });

  group('concurrency', () {
    test(
      'never more than the configured number of requests in flight',
      () async {
        final backend = FakeRoutingBackend(
          delay: const Duration(milliseconds: 5),
        );
        final planner = LoopPlanner(backend: backend, concurrency: 3);
        await planner.plan(request);
        expect(backend.maxInFlight, lessThanOrEqualTo(3));
        expect(backend.maxInFlight, greaterThan(1));
      },
    );

    test('concurrency 1 runs strictly sequentially, as on device', () async {
      final backend = FakeRoutingBackend(
        delay: const Duration(milliseconds: 2),
      );
      final planner = LoopPlanner(backend: backend, concurrency: 1);
      await planner.plan(request);
      expect(backend.maxInFlight, 1);
    });
  });

  group('enough', () {
    test('stops after that many loops and cancels what is running', () async {
      final backend = _TokenRecorder(
        FakeRoutingBackend(delay: const Duration(milliseconds: 5)),
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy()],
        concurrency: 2,
        maxCandidates: 8,
        topN: 8,
        enough: 3,
      );
      final found = await planner.planStream(request).toList();
      expect(found, hasLength(3));
      // the two in flight when the third arrived, at most
      expect(backend.tokens.length, inInclusiveRange(3, 4));
      expect(backend.tokens.last.reason, LoopPlanner.enoughReason);
    });

    test('without it every direction is routed', () async {
      final backend = FakeRoutingBackend();
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy()],
        concurrency: 2,
        maxCandidates: 8,
        topN: 8,
      );
      expect(await planner.planStream(request).toList(), hasLength(8));
      expect(backend.seen, hasLength(8));
    });

    test('a tiny reversal is scored but still counts towards enough', () async {
      final backend = FakeRoutingBackend(
        geometryFor: (_) => loopWithSpur(start, 100),
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy(directions: 4)],
        concurrency: 1,
        maxCandidates: 4,
        topN: 4,
        enough: 1,
      );

      final found = await planner
          .planStream(const LoopRequest(start: start, targetM: 9000))
          .toList();

      expect(found, hasLength(1));
      expect(found.single.quality.reversedStems.stemM, closeTo(100, 1));
      expect(
        isMaterialReversedStem(found.single.quality.reversedStems),
        isFalse,
      );
      expect(
        found.single.score.contributions['reversedStem'],
        greaterThan(0),
        reason: 'continuous scoring still penalises the small exact reversal',
      );
      expect(backend.seen, hasLength(1));
    });

    test('a material reversal does not count towards enough and earns no '
        'spur retry', () async {
      final backend = FakeRoutingBackend(
        geometryFor: (q) => (q.roundTripDirectionDeg ?? 0) == 0
            ? loopWithSpur(start, 500)
            : rectangularLoop(start),
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy(directions: 4)],
        concurrency: 1,
        maxCandidates: 4,
        topN: 4,
        enough: 1,
      );

      final found = await planner
          .planStream(const LoopRequest(start: start, targetM: 9000))
          .toList();

      expect(found, hasLength(2));
      expect(isMaterialReversedStem(found.first.quality.reversedStems), isTrue);
      expect(isMaterialReversedStem(found.last.quality.reversedStems), isFalse);
      expect(
        backend.seen.map((q) => q.roundTripDirectionDeg),
        containsAllInOrder(<double>[0, 90]),
      );
      expect(
        backend.seen,
        hasLength(2),
        reason: 'the material spur is visible but does not rotate the search',
      );
    });

    test(
      'a material reversal queues no retry even when everything runs',
      () async {
        final backend = FakeRoutingBackend(
          geometryFor: (q) => (q.roundTripDirectionDeg ?? 0) == 0
              ? loopWithSpur(start, 500)
              : rectangularLoop(start),
        );
        final planner = LoopPlanner(
          backend: backend,
          strategies: const [RoundtripStrategy(directions: 4)],
          concurrency: 1,
          maxCandidates: 4,
          topN: 4,
        );

        final found = await planner
            .planStream(const LoopRequest(start: start, targetM: 9000))
            .toList();

        expect(found, hasLength(4));
        expect(
          backend.seen.map((q) => q.roundTripDirectionDeg),
          containsAllInOrder(<double>[0, 90, 180, 270]),
        );
        expect(backend.seen, hasLength(4));
      },
    );

    test(
      'allowSameWayBack does not suppress enough because of a reversal',
      () async {
        final backend = FakeRoutingBackend(
          geometryFor: (_) => loopWithSpur(start, 500),
        );
        final planner = LoopPlanner(
          backend: backend,
          strategies: const [
            RoundtripStrategy(directions: 4, allowSameWayBack: true),
          ],
          concurrency: 1,
          maxCandidates: 4,
          topN: 4,
          enough: 1,
        );

        final found = await planner
            .planStream(const LoopRequest(start: start, targetM: 9000))
            .toList();

        expect(found, hasLength(1));
        expect(
          isMaterialReversedStem(found.single.quality.reversedStems),
          isTrue,
        );
        expect(backend.seen, hasLength(1));
      },
    );

    test('loops at the wrong distance do not count towards it', () async {
      // Every second direction comes back three times too long: held back
      // and retried, never one of the "enough".
      final backend = FakeRoutingBackend(
        lengthFor: (q) =>
            (q.roundTripDirectionDeg! ~/ 45).isOdd &&
                q.roundTripDirectionDeg! % 45 == 0
            ? request.targetM * 3
            : request.targetM,
      );
      final planner = LoopPlanner(
        backend: backend,
        strategies: const [RoundtripStrategy()],
        concurrency: 1,
        maxCandidates: 8,
        topN: 8,
        enough: 4,
      );
      final found = await planner.planStream(request).toList();
      expect(found, hasLength(4));
      expect(found.where((c) => c.farFromTarget), isEmpty);
      // directions 0, 45 (too long), 90, 135 (too long), 180, 225 (too
      // long), 270: the fourth good one ends it
      expect(backend.seen, hasLength(7));
    });
  });

  group('timeout', () {
    test('a slow backend is cancelled and the run still finishes', () async {
      final backend = FakeRoutingBackend(delay: const Duration(seconds: 5));
      final planner = LoopPlanner(
        backend: backend,
        timeout: const Duration(milliseconds: 30),
        concurrency: 2,
      );
      expect(await planner.plan(request), isEmpty);
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('cancels with timeoutReason, so a caller can tell why', () async {
      final backend = _TokenRecorder(
        FakeRoutingBackend(delay: const Duration(seconds: 5)),
      );
      final planner = LoopPlanner(
        backend: backend,
        timeout: const Duration(milliseconds: 30),
        concurrency: 1,
      );
      await planner.plan(request);
      expect(backend.tokens, isNotEmpty);
      expect(backend.tokens.first.reason, LoopPlanner.timeoutReason);
    }, timeout: const Timeout(Duration(seconds: 20)));
  });

  group('planStream', () {
    test('emits candidates progressively and then closes', () async {
      final backend = FakeRoutingBackend(
        delay: const Duration(milliseconds: 2),
      );
      final planner = LoopPlanner(backend: backend);
      final seen = <LoopCandidate>[];
      await for (final c in planner.planStream(request)) {
        seen.add(c);
      }
      expect(seen, hasLength(backend.seen.length));
      expect(
        seen.map((c) => c.strategy).toSet(),
        containsAll(<String>['roundtrip', 'perimeter']),
      );
    });

    test('nothing is routed until someone listens', () async {
      final backend = FakeRoutingBackend();
      final planner = LoopPlanner(backend: backend);
      final stream = planner.planStream(request);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(backend.seen, isEmpty);
      await stream.toList();
      expect(backend.seen, isNotEmpty);
    });
  });

  test('an explicit scorer overrides the request preferences', () async {
    final backend = FakeRoutingBackend(
      wayTagsFor: (_) => 'highway=track surface=gravel',
    );
    final planner = LoopPlanner(
      backend: backend,
      scorer: const RouteScorer(LoopPrefs(surface: Surface.gravel)),
    );
    final withGravelScorer = await planner.plan(
      const LoopRequest(
        start: start,
        targetM: 40000,
        prefs: LoopPrefs(surface: Surface.paved),
      ),
    );
    final fromRequest = await LoopPlanner(backend: backend).plan(
      const LoopRequest(
        start: start,
        targetM: 40000,
        prefs: LoopPrefs(surface: Surface.paved),
      ),
    );
    expect(
      withGravelScorer.first.score.contributions['surface'],
      lessThan(fromRequest.first.score.contributions['surface']!),
    );
  });
}

/// Answers every query with a route that ignores its waypoints — what a
/// perimeter point invented out at sea comes back as, once the engine has
/// snapped it to the nearest way kilometres away.
class _DisplacingBackend implements RoutingBackend {
  _DisplacingBackend(this.inner);

  final FakeRoutingBackend inner;

  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async => inner
      .route(q.copyWith(points: <LatLng>[q.start, q.start]), cancel: cancel);
}

class _ExplodingBackend implements RoutingBackend {
  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async =>
      throw StateError('boom');
}

/// Keeps the tokens the planner hands to [_inner].
class _TokenRecorder implements RoutingBackend {
  _TokenRecorder(this._inner);

  final RoutingBackend _inner;
  final List<CancelToken> tokens = <CancelToken>[];

  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) {
    if (cancel != null) tokens.add(cancel);
    return _inner.route(q, cancel: cancel);
  }
}

/// Proposes [proposeFirst] round trips and then fails.
class _ThrowingStrategy implements CandidateStrategy {
  const _ThrowingStrategy({this.proposeFirst = 0});

  final int proposeFirst;

  @override
  String get name => 'throwing';

  @override
  Stream<RouteQuery> queries(LoopRequest request) async* {
    yield* const RoundtripStrategy().queries(request).take(proposeFirst);
    throw StateError('this strategy cannot propose');
  }
}
