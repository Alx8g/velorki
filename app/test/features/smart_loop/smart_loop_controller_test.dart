import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/features/planner/application/planner_controller.dart';
import 'package:velorki/features/planner/data/routing_backend_provider.dart';
import 'package:velorki/features/planner/domain/route_profile.dart';
import 'package:velorki/features/planner/domain/waypoint.dart';
import 'package:velorki/features/smart_loop/application/smart_loop_controller.dart';
import 'package:velorki/features/smart_loop/domain/loops.dart';
import 'package:velorki/features/smart_loop/domain/smart_loop_state.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import 'support/fake_loop_backend.dart';

const LatLng _start = LatLng(48.137213, 11.575612);
const LoopRequest _request = LoopRequest(start: _start, targetM: 40000);

/// The preferences the planner reads its profile from, empty.
late SharedPreferences _prefs;

ProviderContainer _container(RoutingBackend? backend) {
  final container = ProviderContainer(
    overrides: [
      routingBackendProvider.overrideWithValue(backend),
      sharedPreferencesProvider.overrideWithValue(_prefs),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _prefs = await SharedPreferences.getInstance();
  });

  group('search', () {
    test('fires the round trip engine off in every direction', () async {
      // Every loop three times too long: none of them ends the search early.
      final backend = FakeLoopBackend(lengthFor: (_) => 120000);
      final container = _container(backend);

      await container
          .read(smartLoopControllerProvider.notifier)
          .search(_request);

      final firstRound = backend.queries.take(smartLoopDirections).toList();
      expect(firstRound, hasLength(smartLoopDirections));
      expect(backend.queries.every((q) => q.roundTrip), isTrue);
      expect(backend.queries.every((q) => !q.allowSameWayBack), isTrue);
      expect(
        firstRound.map((q) => q.roundTripDirectionDeg).toSet(),
        hasLength(smartLoopDirections),
      );
      expect(backend.maxInFlight, lessThanOrEqualTo(smartLoopConcurrency));
    });

    test('no loop query may ride a ferry', () async {
      // The nearest way to a round-trip point invented out at sea is the
      // ferry line, which BRouter rides out and back as a straight segment
      // over open water. The sheet must never ask for one.
      final backend = FakeLoopBackend();
      await _container(backend)
          .read(smartLoopControllerProvider.notifier)
          .search(_request);

      expect(backend.queries, isNotEmpty);
      expect(
        backend.queries.every((q) => q.profileParams['allow_ferries'] == '0'),
        isTrue,
      );
    });

    test('the switch becomes BRouter\'s allowSamewayback', () async {
      final backend = FakeLoopBackend();
      await _container(backend)
          .read(smartLoopControllerProvider.notifier)
          .search(_request, allowSameWayBack: true);

      expect(backend.queries.every((q) => q.allowSameWayBack), isTrue);
    });

    test('keeps what routed, best first, and stops at enough', () async {
      final backend = FakeLoopBackend(
        // Each direction gets its own length, so the scorer has an opinion.
        lengthFor: (q) => 40000 + (q.roundTripDirectionDeg ?? 0) * 10,
      );
      final container = _container(backend);

      await container
          .read(smartLoopControllerProvider.notifier)
          .search(_request);

      final state = container.read(smartLoopControllerProvider);
      expect(state.running, isFalse);
      expect(state.progress, 1);
      // Three end the search; the ones already routed by then are kept.
      expect(state.candidates.length, greaterThanOrEqualTo(smartLoopEnough));
      expect(backend.queries.length, lessThan(smartLoopDirections));
      expect(state.candidates, hasLength(backend.queries.length));
      expect(state.index, 0);
      for (var i = 1; i < state.candidates.length; i++) {
        expect(
          state.candidates[i - 1].score.total,
          lessThanOrEqualTo(state.candidates[i].score.total),
        );
      }
    });

    test(
      'material spurs stay visible but do not end the search or rotate it',
      () async {
        final spurred = _loopWithSpur(_start, 500);
        final clean = _rectangularLoop(_start);
        final backend = FakeLoopBackend(
          geometryFor: (q) =>
              (q.roundTripDirectionDeg ?? 0) <= 90 ? spurred : clean,
        );
        final container = _container(backend);

        await container
            .read(smartLoopControllerProvider.notifier)
            .search(const LoopRequest(start: _start, targetM: 9000));

        final state = container.read(smartLoopControllerProvider);
        expect(state.running, isFalse);
        expect(
          state.candidates.where(
            (c) => isMaterialReversedStem(c.quality.reversedStems),
          ),
          hasLength(3),
          reason: 'the first three arrivals remain visible and ranked',
        );
        expect(
          state.candidates.where(
            (c) => !isMaterialReversedStem(c.quality.reversedStems),
          ),
          hasLength(greaterThanOrEqualTo(smartLoopEnough)),
        );
        expect(
          isMaterialReversedStem(state.current!.quality.reversedStems),
          isFalse,
          reason: 'the clean loops outrank the spurred ones',
        );
        expect(
          backend.queries.map((q) => q.roundTripDirectionDeg),
          containsAll(<double>[135, 180, 225]),
          reason: 'material spurs must not count towards smartLoopEnough',
        );
        expect(
          backend.queries,
          hasLength(lessThanOrEqualTo(smartLoopDirections)),
        );
        expect(
          backend.queries.every(
            (q) => (q.roundTripDirectionDeg ?? 0) % 45 == 0,
          ),
          isTrue,
          reason: 'a spur alone never buys a rotated retry',
        );
      },
    );

    test(
      'a spurred at-target loop does not hide a clean wrong-length one',
      () async {
        final spurred = _loopWithSpur(_start, 800);
        final targetM = polylineLengthMeters(spurred);
        final backend = FakeLoopBackend(
          geometryFor: (q) => (q.roundTripDirectionDeg ?? 0) == 0
              ? spurred
              : _rectangularLoop(_start, sideM: 1000),
        );
        final container = _container(backend);

        await container
            .read(smartLoopControllerProvider.notifier)
            .search(LoopRequest(start: _start, targetM: targetM));

        final state = container.read(smartLoopControllerProvider);
        expect(
          state.candidates.where((c) => c.farFromTarget),
          isNotEmpty,
          reason:
              'held fallbacks are emitted once no clean at-target loop exists',
        );
        expect(
          state.candidates.any(
            (c) => isMaterialReversedStem(c.quality.reversedStems),
          ),
          isTrue,
        );
        expect(state.current!.farFromTarget, isTrue);
        expect(
          isMaterialReversedStem(state.current!.quality.reversedStems),
          isFalse,
          reason: 'the clean wrong-length loop outranks the spurred one here',
        );
        expect(
          backend.queries,
          hasLength(15),
          reason:
              '8 directions plus one retry for each of the seven wrong-length '
              'directions; the spur itself buys no request',
        );
      },
    );

    test('allowSameWayBack counts reversed loops towards enough', () async {
      final backend = FakeLoopBackend(
        geometryFor: (_) => _loopWithSpur(_start, 500),
      );
      final container = _container(backend);

      await container
          .read(smartLoopControllerProvider.notifier)
          .search(
            const LoopRequest(start: _start, targetM: 9000),
            allowSameWayBack: true,
          );

      final state = container.read(smartLoopControllerProvider);
      expect(
        state.candidates.where(
          (c) => isMaterialReversedStem(c.quality.reversedStems),
        ),
        isNotEmpty,
      );
      expect(
        backend.queries.length,
        lessThan(smartLoopDirections),
        reason: 'the requested out-and-back shape still ends at enough',
      );
    });

    test('puts the best loop straight into the planner', () async {
      final container = _container(FakeLoopBackend());

      await container
          .read(smartLoopControllerProvider.notifier)
          .search(
            LoopRequest(
              start: _start,
              targetM: 40000,
              profile: RouteProfile.mtb.engineName,
            ),
          );

      final best = container.read(smartLoopControllerProvider).current!;
      final planner = container.read(plannerControllerProvider);
      expect(planner.result, same(best.result));
      expect(planner.options.profile, RouteProfile.mtb);
      expect(planner.isRouting, isFalse);
      // A round trip is one point; BRouter invented the rest.
      expect(planner.waypoints, hasLength(1));
      expect(planner.waypoints.single.kind, WaypointKind.start);
      expect(planner.canSave, isTrue);
    });

    test('every bike engine profile survives into the planner', () async {
      for (final profile in RouteProfile.values) {
        final container = _container(FakeLoopBackend());

        await container
            .read(smartLoopControllerProvider.notifier)
            .search(
              LoopRequest(
                start: _start,
                targetM: 40000,
                profile: profile.engineName,
              ),
            );

        expect(
          container.read(plannerControllerProvider).options.profile,
          profile,
          reason: '${profile.engineName} must not fall back to the default',
        );
      }
    });

    test('progress counts queries that failed as well', () async {
      final seen = <double>[];
      final container = _container(
        FakeLoopBackend(failWhen: (q) => (q.roundTripDirectionDeg ?? 0) < 180),
      );
      container.listen(
        smartLoopControllerProvider,
        (_, next) => seen.add(next.progress),
      );

      await container
          .read(smartLoopControllerProvider.notifier)
          .search(_request);

      expect(seen.where((p) => p > 0 && p < 1), isNotEmpty);
      expect(container.read(smartLoopControllerProvider).progress, 1);
      expect(
        container.read(smartLoopControllerProvider).candidates,
        hasLength(4),
      );
    });

    test('searching again replaces the previous search', () async {
      final backend = FakeLoopBackend(delay: const Duration(milliseconds: 20));
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);

      final first = controller.search(_request);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await controller.search(const LoopRequest(start: _start, targetM: 20000));
      await first;

      final state = container.read(smartLoopControllerProvider);
      expect(state.running, isFalse);
      expect(state.request?.targetM, 20000);
      expect(state.candidates, isNotEmpty);
    });
  });

  group('another', () {
    test('walks down the ranking without routing again', () async {
      final backend = FakeLoopBackend(
        lengthFor: (q) => 40000 + (q.roundTripDirectionDeg ?? 0) * 10,
      );
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);
      await controller.search(_request);
      final routed = backend.queries.length;
      final second = container.read(smartLoopControllerProvider).candidates[1];

      await controller.another();

      expect(backend.queries, hasLength(routed));
      expect(container.read(smartLoopControllerProvider).index, 1);
      expect(container.read(smartLoopControllerProvider).current, same(second));
      // The planner follows along.
      expect(container.read(plannerControllerProvider).result, second.result);
    });

    test('searches again, rotated, once the ranking is used up', () async {
      final backend = FakeLoopBackend();
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);
      await controller.search(_request);
      final firstRound = backend.queries
          .map((q) => q.roundTripDirectionDeg)
          .toSet();

      final asked = backend.queries.length;
      final shown = container.read(smartLoopControllerProvider).candidates;
      for (var i = 0; i < shown.length; i++) {
        await controller.another();
      }

      expect(backend.queries.length, greaterThan(asked));
      final secondRound = backend.queries
          .skip(asked)
          .map((q) => q.roundTripDirectionDeg)
          .toSet();
      expect(secondRound.intersection(firstRound), isEmpty);
      expect(
        container.read(smartLoopControllerProvider).candidates,
        isNotEmpty,
      );
    });

    test('does nothing before a search', () async {
      final backend = FakeLoopBackend();
      final container = _container(backend);

      await container.read(smartLoopControllerProvider.notifier).another();

      expect(backend.queries, isEmpty);
    });
  });

  group('while the search runs', () {
    /// Lets each direction's answer through when the test says so; later
    /// directions come back nearer the target, so each one outranks the
    /// last.
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('the first arriving loop keeps the bike it was routed for', () async {
      final backend = _GatedBackend();
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);
      final run = controller.search(
        LoopRequest(
          start: _start,
          targetM: 40000,
          profile: RouteProfile.fastbike.engineName,
        ),
      );
      await settle();

      await backend.releaseNext();

      expect(container.read(smartLoopControllerProvider).running, isTrue);
      expect(
        container.read(smartLoopControllerProvider).candidates,
        hasLength(1),
      );
      expect(
        container.read(plannerControllerProvider).options.profile,
        RouteProfile.fastbike,
      );

      await backend.releaseAll();
      await run;
      expect(
        container.read(plannerControllerProvider).options.profile,
        RouteProfile.fastbike,
      );
    });

    test('arriving loops do not move a loop the rider chose', () async {
      final backend = _GatedBackend();
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);
      final run = controller.search(_request);
      await settle();

      await backend.releaseNext();
      await backend.releaseNext();
      var state = container.read(smartLoopControllerProvider);
      expect(state.running, isTrue);
      expect(state.candidates, hasLength(2));
      // Nothing chosen: the best so far is on show, and on the map.
      expect(state.index, 0);
      expect(state.current!.query.roundTripDirectionDeg, 45);
      expect(
        container.read(plannerControllerProvider).result,
        same(state.current!.result),
      );

      await controller.another();
      state = container.read(smartLoopControllerProvider);
      final chosen = state.current!;
      expect(chosen.query.roundTripDirectionDeg, 0);
      expect(state.pinned, isTrue);

      // A better one arrives: it goes to the top, the choice stays.
      await backend.releaseNext();
      state = container.read(smartLoopControllerProvider);
      expect(state.candidates.first.query.roundTripDirectionDeg, 90);
      expect(state.current, same(chosen));
      expect(state.index, 2);
      expect(
        container.read(plannerControllerProvider).result,
        same(chosen.result),
      );

      await backend.releaseAll();
      await run;
      expect(container.read(smartLoopControllerProvider).current, same(chosen));
      expect(
        container.read(plannerControllerProvider).result,
        same(chosen.result),
      );
    });

    test('until something is chosen the best so far is shown', () async {
      final backend = _GatedBackend();
      final container = _container(backend);
      final run = container
          .read(smartLoopControllerProvider.notifier)
          .search(_request);
      await settle();

      await backend.releaseNext();
      await backend.releaseNext();
      await backend.releaseNext();
      final state = container.read(smartLoopControllerProvider);
      expect(state.index, 0);
      expect(state.current!.query.roundTripDirectionDeg, 90);

      await backend.releaseAll();
      await run;
    });

    test('another() moves on only when there is a next one', () async {
      final backend = _GatedBackend();
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);
      final run = controller.search(_request);
      await settle();

      await backend.releaseNext();
      final routed = backend.queries.length;
      await controller.another();
      var state = container.read(smartLoopControllerProvider);
      expect(state.index, 0, reason: 'one loop so far, nothing next');
      expect(state.running, isTrue);
      expect(backend.queries, hasLength(routed), reason: 'no new search');

      await backend.releaseNext();
      await controller.another();
      state = container.read(smartLoopControllerProvider);
      expect(state.index, 1);

      await backend.releaseAll();
      await run;
    });

    test('adopt hands the loop over and leaves the search running', () async {
      final backend = _GatedBackend();
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);
      final run = controller.search(_request);
      await settle();

      await backend.releaseNext();
      expect(controller.adopt(), isTrue);
      var state = container.read(smartLoopControllerProvider);
      final adopted = state.current!;
      expect(state.running, isTrue);
      expect(state.handedOver, isTrue);
      expect(
        container.read(plannerControllerProvider).result,
        same(adopted.result),
      );

      await backend.releaseAll();
      await run;
      state = container.read(smartLoopControllerProvider);
      expect(state.running, isFalse);
      expect(state.candidates.length, greaterThan(1));
      expect(state.candidates.first, isNot(same(adopted)));
      expect(state.current, same(adopted));
      expect(
        container.read(plannerControllerProvider).result,
        same(adopted.result),
      );
    });

    test('stopping keeps what was found', () async {
      final backend = _GatedBackend();
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);
      final run = controller.search(_request);
      await settle();

      await backend.releaseNext();
      await backend.releaseNext();
      controller.cancel();
      await run;

      final state = container.read(smartLoopControllerProvider);
      expect(state.running, isFalse);
      expect(state.stopped, isTrue);
      expect(state.candidates, hasLength(2));
      expect(
        container.read(plannerControllerProvider).result,
        same(state.current!.result),
      );
    });
  });

  group('cancel', () {
    test('stops the search and every request in flight', () async {
      final backend = FakeLoopBackend(delay: const Duration(seconds: 5));
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);

      final run = controller.search(_request);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(container.read(smartLoopControllerProvider).running, isTrue);

      controller.cancel();
      expect(container.read(smartLoopControllerProvider).running, isFalse);
      await run;

      expect(backend.tokens, isNotEmpty);
      expect(backend.tokens.every((t) => t.isCancelled), isTrue);
      expect(container.read(smartLoopControllerProvider).candidates, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('a search the rider stopped is not "no loop here"', () async {
      final backend = FakeLoopBackend(delay: const Duration(seconds: 5));
      final container = _container(backend);
      final controller = container.read(smartLoopControllerProvider.notifier);

      final run = controller.search(_request);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      controller.cancel();
      await run;

      final state = container.read(smartLoopControllerProvider);
      expect(state.stopped, isTrue);
      expect(state.foundNothing, isFalse);
      expect(state.tookTooLong, isFalse);
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('cancelling when nothing runs is a no-op', () {
      final container = _container(FakeLoopBackend());
      container.read(smartLoopControllerProvider.notifier).cancel();
      expect(
        container.read(smartLoopControllerProvider),
        const SmartLoopState(),
      );
    });

    test('reset forgets the last search', () async {
      final container = _container(FakeLoopBackend());
      final controller = container.read(smartLoopControllerProvider.notifier);
      await controller.search(_request);

      controller.reset();

      expect(
        container.read(smartLoopControllerProvider),
        const SmartLoopState(),
      );
    });
  });

  group('time budget', () {
    test('running out of time with nothing found says so, and is not "no '
        'loop here"', () {
      fakeAsync((async) {
        final backend = FakeLoopBackend(delay: smartLoopTimeout * 2);
        final container = _container(backend);
        var done = false;
        unawaited(
          container
              .read(smartLoopControllerProvider.notifier)
              .search(_request)
              .then((_) => done = true),
        );

        async.elapse(smartLoopTimeout - const Duration(seconds: 1));
        expect(container.read(smartLoopControllerProvider).running, isTrue);

        async.elapse(const Duration(seconds: 2));
        expect(done, isTrue);
        final state = container.read(smartLoopControllerProvider);
        expect(state.running, isFalse);
        expect(state.candidates, isEmpty);
        expect(state.timedOut, isTrue);
        expect(state.tookTooLong, isTrue);
        expect(state.foundNothing, isFalse);
        expect(state.error, isNull);
      });
    });

    test('loops found before the time ran out are offered', () {
      fakeAsync((async) {
        // Only the first direction answers; the rest are still routing when
        // the deadline hits.
        final backend = _OnlyFirstDirection();
        final container = _container(backend);
        unawaited(
          container.read(smartLoopControllerProvider.notifier).search(_request),
        );

        async.elapse(smartLoopTimeout + const Duration(seconds: 1));
        final state = container.read(smartLoopControllerProvider);
        expect(state.running, isFalse);
        expect(state.timedOut, isTrue);
        expect(state.candidates, hasLength(1));
        expect(state.tookTooLong, isFalse);
        expect(state.foundNothing, isFalse);
        expect(container.read(plannerControllerProvider).result, isNotNull);
      });
    });
  });

  group('failure', () {
    test('nothing routable is an empty result, not an error', () async {
      final container = _container(FakeLoopBackend(failWhen: (_) => true));
      await container
          .read(smartLoopControllerProvider.notifier)
          .search(_request);

      final state = container.read(smartLoopControllerProvider);
      expect(state.running, isFalse);
      expect(state.candidates, isEmpty);
      expect(state.error, isNull);
      expect(state.foundNothing, isTrue);
    });

    test('an unreachable routing server is reported as an error', () async {
      final container = _container(
        FakeLoopBackend(
          failWhen: (_) => true,
          failureKind: RoutingErrorKind.network,
        ),
      );
      await container
          .read(smartLoopControllerProvider.notifier)
          .search(_request);

      final state = container.read(smartLoopControllerProvider);
      expect(
        state.error,
        isA<RoutingException>().having(
          (e) => e.message,
          'message',
          'fake: no track found',
        ),
      );
      expect(state.foundNothing, isFalse);
      expect(state.candidates, isEmpty);
    });

    test(
      'no routing server configured is reported before anything runs',
      () async {
        final container = _container(null);
        await container
            .read(smartLoopControllerProvider.notifier)
            .search(_request);

        final state = container.read(smartLoopControllerProvider);
        expect(state.error, noRoutingBackendError);
        expect(state.running, isFalse);
        expect(state.candidates, isEmpty);
      },
    );

    test('adopt does nothing without a candidate', () {
      final container = _container(FakeLoopBackend());
      expect(
        container.read(smartLoopControllerProvider.notifier).adopt(),
        isFalse,
      );
      expect(container.read(plannerControllerProvider).waypoints, isEmpty);
    });
  });
}

/// A rectangular loop of roughly four times [sideM].
List<LatLng> _rectangularLoop(LatLng southWest, {double sideM = 2000}) {
  final north = destinationPoint(southWest, 0, sideM);
  final northEast = destinationPoint(north, 90, sideM);
  final east = destinationPoint(southWest, 90, sideM);
  return <LatLng>[southWest, north, northEast, east, southWest];
}

/// [_rectangularLoop] with a dead-end stem ridden out and back first.
List<LatLng> _loopWithSpur(LatLng southWest, double stemM) {
  final middle = destinationPoint(southWest, 90, stemM / 2);
  final end = destinationPoint(southWest, 90, stemM);
  return <LatLng>[
    southWest,
    middle,
    end,
    middle,
    ..._rectangularLoop(southWest),
  ];
}

/// Answers the query heading north at once and keeps every other one routing
/// until it is cancelled.
class _OnlyFirstDirection extends FakeLoopBackend {
  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async {
    if (q.roundTripDirectionDeg == 0) return super.route(q, cancel: cancel);
    await cancel?.whenCancelled;
    throw cancel!.toException();
  }
}

/// Holds every answer until the test lets it through, oldest first. Each
/// direction comes back nearer the 40 km asked for than the one before, so
/// every arrival outranks what is already there.
class _GatedBackend extends FakeLoopBackend {
  _GatedBackend()
    : super(lengthFor: (q) => 44000 - (q.roundTripDirectionDeg ?? 0) * 10);

  final List<Completer<void>> _gates = <Completer<void>>[];

  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async {
    final gate = Completer<void>();
    _gates.add(gate);
    await Future.any<void>([gate.future, ?cancel?.whenCancelled]);
    return super.route(q, cancel: cancel);
  }

  /// Lets the oldest held answer through and waits for it to land.
  Future<void> releaseNext() async {
    for (final gate in _gates) {
      if (!gate.isCompleted) {
        gate.complete();
        break;
      }
    }
    await Future<void>.delayed(Duration.zero);
  }

  /// Lets everything through, including what is asked from now on.
  Future<void> releaseAll() async {
    for (var i = 0; i < 64; i++) {
      await releaseNext();
    }
  }
}
