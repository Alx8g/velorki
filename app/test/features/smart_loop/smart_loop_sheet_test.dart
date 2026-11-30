import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/core/permissions/location_permission.dart';
import 'package:velorki/core/units/units.dart' show UnitSystem;
import 'package:velorki/features/planner/presentation/route_format.dart';
import 'package:velorki/features/map/data/position_provider.dart';
import 'package:velorki/features/planner/application/planner_controller.dart';
import 'package:velorki/features/planner/domain/route_profile.dart';
import 'package:velorki/features/planner/presentation/planner_screen.dart';
import 'package:velorki/features/routing_tiles/presentation/missing_tiles_banner.dart';
import 'package:velorki/features/map/presentation/visible_map_padding.dart';
import 'package:velorki/features/shared/presentation/docking_sheet.dart';
import 'package:velorki/features/shared/presentation/stat_tile.dart';
import 'package:velorki/features/smart_loop/application/smart_loop_controller.dart';
import 'package:velorki/features/smart_loop/presentation/smart_loop_sheet.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../support/app.dart';
import '../assistant/support/fakes.dart';
import '../planner/support/fakes.dart';
import '../planner/support/pump.dart';

const LatLng _first = LatLng(48.0, 11.0);
const LatLng _second = LatLng(48.05, 11.05);

/// The provider container behind the screen under test.
ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(PlannerScreen)));

/// Scopes a finder to the sheet, so the planner underneath the modal barrier
/// does not match as well.
Finder _inSheet(Finder finder) =>
    find.descendant(of: find.byType(SmartLoopSheet), matching: finder);

/// A gateway that refuses for good, so no rationale dialog is shown.
class _NoLocation implements LocationPermissionGateway {
  const _NoLocation();

  @override
  Future<LocationPermissionStatus> check() async =>
      LocationPermissionStatus.deniedForever;

  @override
  Future<LocationPermissionStatus> request() async =>
      LocationPermissionStatus.deniedForever;

  @override
  Future<bool> openAppSettings() async => true;

  @override
  Future<bool> openLocationSettings() async => true;
}

/// Plots [points] on the map and opens the loop sheet from the bottom bar.
Future<PlannerHarness> _openSheet(
  WidgetTester tester, {
  List<LatLng> points = const <LatLng>[_first],
  PlannerHarness? harness,
  bool withPosition = true,
  List<Override> extraOverrides = const <Override>[],
}) async {
  final h = await pumpScreen(
    tester,
    const PlannerScreen(),
    harness: harness,
    extraOverrides: [
      locationPermissionGatewayProvider.overrideWithValue(
        withPosition ? const GrantedLocationPermission() : const _NoLocation(),
      ),
      positionSourceProvider.overrideWithValue(
        const FixedPositionSource(_first),
      ),
      ...extraOverrides,
    ],
  );
  for (final point in points) {
    h.map.onTap!(point);
    await tester.pump(const Duration(milliseconds: 400));
  }
  await tester.pumpAndSettle();

  await tester.tap(find.widgetWithText(LabeledIconButton, l10n.loopAction));
  await tester.pumpAndSettle();
  return h;
}

Future<void> _make(WidgetTester tester) async {
  await tester.tap(
    _inSheet(find.widgetWithText(FilledButton, l10n.loopMakeTitle)),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('a route on the map', () {
    testWidgets('offers to close it, a different way back', (tester) async {
      await _openSheet(tester, points: const [_first, _second]);

      expect(find.text(l10n.loopMakeTitle), findsOneWidget);
      expect(find.text(l10n.loopBackToStart), findsOneWidget);
      expect(find.text(l10n.loopDifferentWayBack), findsOneWidget);
      expect(find.text(l10n.loopDifferentWayBackHint), findsOneWidget);
      expect(
        tester.widget<Switch>(_inSheet(find.byType(Switch))).value,
        isTrue,
      );
      expect(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopClose)),
        findsOneWidget,
      );
      // None of the from-scratch controls are in the way.
      expect(_inSheet(find.byType(Slider)), findsNothing);
    });

    testWidgets('closing it rides home around the way out', (tester) async {
      final h = await _openSheet(tester, points: const [_first, _second]);
      h.backend.queries.clear();

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopClose)),
      );
      await tester.pumpAndSettle();

      // The sheet stays open on what it made.
      expect(find.byType(SmartLoopSheet), findsOneWidget);
      expect(
        _inSheet(
          find.textContaining(l10n.loopResult('', '').split('·').last.trim()),
        ),
        findsOneWidget,
      );
      expect(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnotherWayBack)),
        findsOneWidget,
      );
      expect(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
        findsOneWidget,
      );
      final planner = _container(tester).read(plannerControllerProvider);
      expect(planner.waypoints, hasLength(3));
      expect(planner.waypoints.last.pos, _first);
      expect(planner.isClosedLoop, isTrue);
      expect(planner.options.differentWayBack, isTrue);

      // The way out is on the map already; only the way home is asked
      // for, past the way out.
      expect(h.backend.queries, hasLength(1));
      expect(h.backend.queries[0].points, <LatLng>[_second, _first]);
      expect(h.backend.queries[0].nogos, isNotEmpty);
      expect(h.backend.queries[0].nogos.every((n) => n.weight != null), isTrue);
      // The two legs arrive as one route.
      expect(planner.result!.lengthM, 20000);
    });

    testWidgets('with the switch off the way home is one plain request', (
      tester,
    ) async {
      final h = await _openSheet(tester, points: const [_first, _second]);
      h.backend.queries.clear();

      await tester.tap(_inSheet(find.byType(Switch)));
      await tester.pumpAndSettle();
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopClose)),
      );
      await tester.pumpAndSettle();

      final planner = _container(tester).read(plannerControllerProvider);
      expect(planner.options.differentWayBack, isFalse);
      // Only the new leg home, and no way out to keep off.
      expect(h.backend.queries, hasLength(1));
      expect(h.backend.queries.single.points, <LatLng>[_second, _first]);
      expect(h.backend.queries.single.nogos, isEmpty);
    });

    testWidgets('"Another way back" redraws only the way home', (tester) async {
      final h = await _openSheet(
        tester,
        points: const [_first, _second],
        harness: PlannerHarness(backend: VariedRoutingBackend()),
      );
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopClose)),
      );
      await tester.pumpAndSettle();
      h.backend.queries.clear();

      await tester.tap(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnotherWayBack)),
      );
      await tester.pumpAndSettle();

      final planner = _container(tester).read(plannerControllerProvider);
      expect(planner.options.returnVariant, 1);
      expect(h.backend.queries, hasLength(1));
      expect(h.backend.queries.single.points, <LatLng>[_second, _first]);
      expect(h.backend.queries.single.alternativeIdx, 1);
      // Still a loop, still on the map, sheet still open.
      expect(planner.isClosedLoop, isTrue);
      expect(find.byType(SmartLoopSheet), findsOneWidget);

      // And again, one variant further.
      await tester.tap(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnotherWayBack)),
      );
      await tester.pumpAndSettle();
      expect(
        _container(tester)
            .read(plannerControllerProvider)
            .options
            .returnVariant,
        2,
      );
    });

    testWidgets('turning the switch off in the result re-routes at once', (
      tester,
    ) async {
      final h = await _openSheet(tester, points: const [_first, _second]);
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopClose)),
      );
      await tester.pumpAndSettle();
      h.backend.queries.clear();

      await tester.tap(_inSheet(find.byType(Switch)));
      await tester.pumpAndSettle();

      expect(
        _container(tester)
            .read(plannerControllerProvider)
            .options
            .differentWayBack,
        isFalse,
      );
      expect(h.backend.queries, hasLength(1));
      expect(h.backend.queries.single.points, <LatLng>[_second, _first]);
      expect(h.backend.queries.single.nogos, isEmpty);
      // "Another way back" has nothing to redraw any more.
      expect(
        tester
            .widget<OutlinedButton>(
              _inSheet(
                find.widgetWithText(OutlinedButton, l10n.loopAnotherWayBack),
              ),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets('reopening a closed loop lands on the result', (tester) async {
      await _openSheet(tester, points: const [_first, _second]);
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopClose)),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(LabeledIconButton, l10n.loopAction));
      await tester.pumpAndSettle();

      expect(_inSheet(find.text(l10n.loopClose)), findsNothing);
      expect(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnotherWayBack)),
        findsOneWidget,
      );
    });
  });

  group('the bike', () {
    testWidgets('is chosen in the sheet and shared with the planner', (
      tester,
    ) async {
      final h = await _openSheet(tester, points: const [_first, _second]);

      expect(
        _inSheet(find.text(l10n.loopProfile.toUpperCase())),
        findsOneWidget,
      );
      expect(
        _inSheet(find.widgetWithText(ChoiceChip, l10n.profileTrekking)),
        findsOneWidget,
      );

      await tester.tap(
        _inSheet(find.widgetWithText(ChoiceChip, l10n.profileGravel)),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(
        _container(tester).read(plannerControllerProvider).options.profile,
        RouteProfile.gravel,
      );
      expect(h.backend.queries.last.profile, 'velorki-gravel');
    });

    testWidgets('a bare start makes the loop with the chosen bike', (
      tester,
    ) async {
      await _openSheet(tester);

      await tester.tap(
        _inSheet(find.widgetWithText(ChoiceChip, l10n.profileMtb)),
      );
      await tester.pumpAndSettle();
      await _make(tester);

      expect(
        _container(tester).read(smartLoopControllerProvider).request!.profile,
        'velorki-mtb',
      );
    });

    testWidgets('the chosen bike survives the loop, "Another" and "Done"', (
      tester,
    ) async {
      await _openSheet(tester);

      await tester.tap(
        _inSheet(find.widgetWithText(ChoiceChip, l10n.profileFastbike)),
      );
      await tester.pumpAndSettle();
      await _make(tester);

      RouteProfile plannerProfile() =>
          _container(tester).read(plannerControllerProvider).options.profile;
      expect(
        _container(tester).read(smartLoopControllerProvider).request!.profile,
        RouteProfile.fastbike.engineName,
      );
      expect(plannerProfile(), RouteProfile.fastbike);
      expect(
        tester
            .widget<ChoiceChip>(
              _inSheet(find.widgetWithText(ChoiceChip, l10n.profileFastbike)),
            )
            .selected,
        isTrue,
      );

      await tester.tap(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnother)),
      );
      await tester.pumpAndSettle();
      expect(plannerProfile(), RouteProfile.fastbike);

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SmartLoopSheet), findsNothing);
      expect(plannerProfile(), RouteProfile.fastbike);
      expect(
        tester
            .widget<ChoiceChip>(
              find.widgetWithText(ChoiceChip, l10n.profileFastbike),
            )
            .selected,
        isTrue,
      );
    });

    testWidgets('changing the bike after a loop offers a fresh one', (
      tester,
    ) async {
      await _openSheet(tester);
      await _make(tester);
      expect(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
        findsOneWidget,
      );

      await tester.tap(
        _inSheet(find.widgetWithText(ChoiceChip, l10n.profileFastbike)),
      );
      await tester.pumpAndSettle();

      expect(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
        findsNothing,
      );
      expect(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopMakeTitle)),
        findsOneWidget,
      );
    });
  });

  group('the map after a loop', () {
    testWidgets('a loop made from a far-away start is fitted into the '
        'visible map, above the sheet and then above the resting sheet', (
      tester,
    ) async {
      // The start is far from where the fake backend's loop lies, so the
      // loop would be off screen unless the camera went to it.
      final h = await _openSheet(tester, points: const [LatLng(52.5, 13.4)]);
      expect(h.map.fittedBounds, isNull);

      await _make(tester);

      final result = _container(tester).read(plannerControllerProvider).result!;
      final bounds = BoundingBox.fromPoints(result.positions);
      // While the sheet is up: the loop is fitted above the sheet itself.
      expect(h.map.fittedBounds, bounds);
      final sheetHeight = tester.getSize(find.byType(SmartLoopSheet)).height;
      expect(h.map.fittedPadding!.bottom, greaterThanOrEqualTo(sheetHeight));

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
      );
      await tester.pumpAndSettle();

      // Once it is gone: the whole loop between the chrome and the resting
      // Plan sheet, clear of the column.
      final element = tester.element(find.byType(PlannerScreen));
      final height = MediaQuery.sizeOf(element).height;
      expect(h.map.fittedBounds, bounds);
      expect(
        h.map.fittedPadding!.bottom,
        closeTo(sheetRestingExtent(height) * height + 24, 1e-6),
      );
      expect(h.map.fittedPadding!.right, mapControlsWidth(element) + 24);
      expect(h.map.fittedPadding!.top, greaterThan(100));
    });

    testWidgets('closing a route into a loop fits it too, and "Another way '
        'back" again', (tester) async {
      final h = await _openSheet(
        tester,
        points: const [_first, _second],
        harness: PlannerHarness(backend: VariedRoutingBackend()),
      );
      h.map.fittedBounds = null;

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopClose)),
      );
      await tester.pumpAndSettle();
      expect(h.map.fittedBounds, isNotNull);

      h.map.fittedBounds = null;
      await tester.tap(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnotherWayBack)),
      );
      await tester.pumpAndSettle();
      expect(h.map.fittedBounds, isNotNull);

      h.map.fittedBounds = null;
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
      );
      await tester.pumpAndSettle();
      final element = tester.element(find.byType(PlannerScreen));
      final height = MediaQuery.sizeOf(element).height;
      expect(h.map.fittedBounds, isNotNull);
      expect(
        h.map.fittedPadding!.bottom,
        closeTo(sheetRestingExtent(height) * height + 24, 1e-6),
      );
    });
  });

  group('a bare start', () {
    testWidgets('the progress bar moves on its own until the first request '
        'is back, then fills', (tester) async {
      await _openSheet(
        tester,
        harness: PlannerHarness(
          backend: FakeRoutingBackend(delay: const Duration(milliseconds: 200)),
        ),
      );
      LinearProgressIndicator bar() => tester.widget<LinearProgressIndicator>(
        _inSheet(find.byType(LinearProgressIndicator)),
      );

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopMakeTitle)),
      );
      await tester.pump();
      await tester.pump();
      // Nothing back yet: an animated bar rather than an empty one.
      expect(
        _container(tester).read(smartLoopControllerProvider).running,
        isTrue,
      );
      expect(_container(tester).read(smartLoopControllerProvider).progress, 0);
      expect(bar().value, isNull);
      expect(bar().backgroundColor, isNotNull);
      final track = tester.getRect(
        _inSheet(find.byType(LinearProgressIndicator)),
      );

      await tester.pump(const Duration(milliseconds: 250));
      final progress = _container(tester)
          .read(smartLoopControllerProvider)
          .progress;
      expect(progress, greaterThan(0));
      expect(bar().value, progress);
      // Same place, same height: the switch moved nothing.
      expect(
        tester.getRect(_inSheet(find.byType(LinearProgressIndicator))),
        track,
      );

      // The remaining batches, a quarter second apart; nothing schedules a
      // frame between them, so pumpAndSettle alone would return early.
      for (var i = 0; i < 40; i++) {
        if (!_container(tester).read(smartLoopControllerProvider).running) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 250));
      }
      await tester.pumpAndSettle();
      expect(
        _container(tester).read(smartLoopControllerProvider).running,
        isFalse,
      );
    });

    testWidgets('offers a distance and makes a loop', (tester) async {
      await _openSheet(tester);

      expect(find.text(l10n.loopMakeTitle), findsNWidgets(2));
      expect(find.text(l10n.loopBackToStart), findsNothing);
      expect(_inSheet(find.text('30 km')), findsOneWidget);
      expect(_inSheet(find.byType(Slider)), findsOneWidget);
      expect(find.text(l10n.loopDifferentWayBack), findsOneWidget);

      await tester.drag(_inSheet(find.byType(Slider)), const Offset(-2000, 0));
      await tester.pumpAndSettle();
      expect(_inSheet(find.text('5 km')), findsOneWidget);

      await _make(tester);

      final state = _container(tester).read(smartLoopControllerProvider);
      expect(state.request!.targetM, 5000);
      expect(state.request!.start, _first);
      expect(state.candidates, isNotEmpty);
      // The loop is on the map before the rider has done anything else.
      expect(
        _container(tester).read(plannerControllerProvider).result,
        state.current!.result,
      );
      expect(
        _inSheet(
          find.textContaining(l10n.loopResult('', '').split('·').last.trim()),
        ),
        findsOneWidget,
      );
      expect(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
        findsOne,
      );
      expect(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnother)),
        findsOne,
      );
    });

    testWidgets('the switch is BRouter\'s way round', (tester) async {
      final h = await _openSheet(tester);

      await tester.tap(_inSheet(find.byType(Switch)));
      await tester.pumpAndSettle();
      await _make(tester);

      expect(h.backend.queries.every((q) => q.roundTrip), isTrue);
      expect(h.backend.queries.every((q) => q.allowSameWayBack), isTrue);
    });

    testWidgets('"Another" shows the next loop without routing', (
      tester,
    ) async {
      final h = await _openSheet(tester);
      await _make(tester);
      final routed = h.backend.queries.length;

      await tester.tap(
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnother)),
      );
      await tester.pumpAndSettle();

      expect(h.backend.queries, hasLength(routed));
      expect(_container(tester).read(smartLoopControllerProvider).index, 1);
    });

    testWidgets('"Done" closes the sheet and keeps the loop', (tester) async {
      await _openSheet(tester);
      await _make(tester);

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopDone)),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SmartLoopSheet), findsNothing);
      expect(
        _container(tester).read(plannerControllerProvider).result,
        isNotNull,
      );
    });

    testWidgets('nothing routable says so', (tester) async {
      final backend = FakeRoutingBackend()
        ..error = const RoutingException(
          kind: RoutingErrorKind.noRoute,
          message: 'position not mapped',
        );
      await _openSheet(tester, harness: PlannerHarness(backend: backend));

      await _make(tester);

      expect(find.text(l10n.loopNoneFound), findsOneWidget);
    });

    testWidgets('a search that ran out of time says so, not "try another '
        'distance"', (tester) async {
      await _openSheet(
        tester,
        harness: PlannerHarness(
          backend: FakeRoutingBackend(delay: smartLoopTimeout * 2),
        ),
      );

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopMakeTitle)),
      );
      await tester.pump();
      await tester.pump(smartLoopTimeout * 2);
      await tester.pumpAndSettle();

      expect(find.text(l10n.loopTookTooLong), findsOneWidget);
      expect(find.text(l10n.loopNoneFound), findsNothing);
    });

    testWidgets('stopping a search says nothing about the distance', (
      tester,
    ) async {
      await _openSheet(
        tester,
        harness: PlannerHarness(
          backend: FakeRoutingBackend(delay: const Duration(seconds: 5)),
        ),
      );

      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopMakeTitle)),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(_inSheet(find.text(l10n.loopStop)));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(find.text(l10n.loopNoneFound), findsNothing);
      expect(find.text(l10n.loopTookTooLong), findsNothing);
    });

    testWidgets('a region not downloaded yet offers the download, not '
        '"try another distance"', (tester) async {
      final backend = FakeRoutingBackend()
        ..error = const RoutingException(
          kind: RoutingErrorKind.missingTiles,
          message: 'no tiles for this loop',
          missingTiles: <TileName>[TileName(-125, 35)],
        );
      await _openSheet(tester, harness: PlannerHarness(backend: backend));

      await _make(tester);

      expect(find.text(l10n.loopNoneFound), findsNothing);
      expect(find.byType(MissingTilesBanner), findsOneWidget);
      expect(find.text(l10n.plannerMissingTiles), findsOneWidget);
      expect(
        _container(tester).read(smartLoopControllerProvider).missingTiles,
        const <TileName>[TileName(-125, 35)],
      );
    });

    testWidgets('a broken routing server is reported', (tester) async {
      final backend = FakeRoutingBackend()
        ..error = const RoutingException(
          kind: RoutingErrorKind.network,
          message: 'connection refused',
        );
      await _openSheet(tester, harness: PlannerHarness(backend: backend));

      await _make(tester);

      expect(
        find.text(l10n.loopFailed(l10n.routingErrorNetwork)),
        findsOneWidget,
      );
    });

    testWidgets('without a position it asks for one', (tester) async {
      await _openSheet(tester, points: const <LatLng>[], withPosition: false);

      expect(_inSheet(find.text(l10n.loopFromPosition)), findsOneWidget);
      await _make(tester);

      expect(find.text(l10n.loopNoPosition), findsOneWidget);
    });

    testWidgets('falls back to the map centre and says so', (tester) async {
      final h = PlannerHarness();
      h.map.center = _second;
      await _openSheet(
        tester,
        points: const <LatLng>[],
        harness: h,
        withPosition: false,
      );

      await _make(tester);

      expect(_inSheet(find.text(l10n.loopFromMapCentre)), findsOneWidget);
      expect(
        _container(tester).read(smartLoopControllerProvider).request!.start,
        _second,
      );
    });
  });

  group('while the search runs', () {
    /// Taps "Make a loop" and lets the search start, every answer held.
    Future<_GatedBackend> start(WidgetTester tester) async {
      final backend = _GatedBackend();
      await _openSheet(tester, harness: PlannerHarness(backend: backend));
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.loopMakeTitle)),
      );
      await tester.pump();
      await tester.pump();
      return backend;
    }

    Finder another() =>
        _inSheet(find.widgetWithText(OutlinedButton, l10n.loopAnother));
    Finder done() => _inSheet(find.widgetWithText(FilledButton, l10n.loopDone));
    bool enabled(WidgetTester tester, Finder button) =>
        tester.widget<ButtonStyleButton>(button).onPressed != null;

    testWidgets('the best so far shows once there is one, with "Another" '
        'only when there is a next one', (tester) async {
      final backend = await start(tester);

      expect(_inSheet(find.text(l10n.loopStop)), findsOneWidget);
      expect(another(), findsNothing);
      expect(done(), findsNothing);

      backend.releaseNext();
      await tester.pump();
      await tester.pump();
      final state = _container(tester).read(smartLoopControllerProvider);
      expect(state.running, isTrue);
      expect(state.candidates, hasLength(1));
      expect(
        _inSheet(
          find.text(
            l10n.loopResult(
              formatDistance(l10n, UnitSystem.metric, 33000),
              formatHeight(l10n, UnitSystem.metric, 120),
            ),
          ),
        ),
        findsOneWidget,
      );
      expect(_inSheet(find.text(l10n.loopStop)), findsOneWidget);
      expect(_inSheet(find.byType(LinearProgressIndicator)), findsOneWidget);
      expect(enabled(tester, another()), isFalse);
      expect(enabled(tester, done()), isTrue);

      backend.releaseNext();
      await tester.pump();
      await tester.pump();
      expect(enabled(tester, another()), isTrue);

      await tester.tap(another());
      await tester.pump();
      final after = _container(tester).read(smartLoopControllerProvider);
      expect(after.index, 1);
      expect(after.running, isTrue);
      expect(enabled(tester, another()), isFalse);

      backend.open = true;
      backend.releaseAll();
      await tester.pumpAndSettle();
    });

    testWidgets('a line under the bar says what is checked, and why the '
        'search goes on once a loop is shown', (tester) async {
      final backend = await start(tester);
      final planned = _container(tester)
          .read(smartLoopControllerProvider)
          .planned;
      expect(planned, greaterThan(1));
      expect(
        _inSheet(find.text(l10n.loopChecking(0, planned))),
        findsOneWidget,
      );

      backend.releaseNext();
      await tester.pump();
      await tester.pump();
      expect(_inSheet(find.text(l10n.loopCheckingBetter(1))), findsOneWidget);
      // The light keeps sweeping the part still to fill.
      expect(tester.binding.hasScheduledFrame, isTrue);

      backend.releaseNext();
      await tester.pump();
      await tester.pump();
      expect(_inSheet(find.text(l10n.loopCheckingBetter(2))), findsOneWidget);

      backend.open = true;
      backend.releaseAll();
      await tester.pumpAndSettle();
      final count = _container(tester)
          .read(smartLoopControllerProvider)
          .candidates
          .length;
      expect(_inSheet(find.text(l10n.loopBestOf(count))), findsOneWidget);
      expect(_inSheet(find.text(l10n.loopCheckingBetter(count))), findsNothing);
      expect(_inSheet(find.byType(LinearProgressIndicator)), findsNothing);
    });

    testWidgets('with less motion asked for, the bar only fills', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final backend = await start(tester);
      backend.releaseNext();
      await tester.pump();
      await tester.pump();
      expect(
        _container(tester).read(smartLoopControllerProvider).running,
        isTrue,
      );
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isFalse);

      backend.open = true;
      backend.releaseAll();
      await tester.pumpAndSettle();
    });

    testWidgets('"Done" hands the loop over and leaves the search running', (
      tester,
    ) async {
      final backend = await start(tester);
      backend.releaseNext();
      await tester.pump();
      await tester.pump();
      final shown = _container(tester)
          .read(smartLoopControllerProvider)
          .current!;

      await tester.tap(done());
      await tester.pumpAndSettle();

      expect(find.byType(SmartLoopSheet), findsNothing);
      final container = _container(tester);
      expect(container.read(smartLoopControllerProvider).running, isTrue);
      expect(
        container.read(plannerControllerProvider).result,
        same(shown.result),
      );

      backend.open = true;
      backend.releaseAll();
      await tester.pumpAndSettle();
      final state = container.read(smartLoopControllerProvider);
      expect(state.running, isFalse);
      expect(state.candidates.length, greaterThan(1));
      expect(
        container.read(plannerControllerProvider).result,
        same(shown.result),
      );
    });
  });

  group('imperial', () {
    testWidgets('the distance slider runs in whole miles', (tester) async {
      await _openSheet(tester, extraOverrides: [imperialUnits]);

      // 30 km is the default; the nearest stop on the mile slider is 19.
      expect(_inSheet(find.text('19 mi')), findsOneWidget);

      await tester.drag(_inSheet(find.byType(Slider)), const Offset(-2000, 0));
      await tester.pumpAndSettle();
      expect(_inSheet(find.text('3 mi')), findsOneWidget);

      await _make(tester);

      final state = _container(tester).read(smartLoopControllerProvider);
      expect(state.request!.targetM, closeTo(3 * 1609.344, 0.5));
    });
  });
}

/// Holds every loop answer until the test lets it through, oldest first.
/// Each direction comes back nearer the 30 km asked for than the one before.
class _GatedBackend extends FakeRoutingBackend {
  final List<Completer<void>> _gates = <Completer<void>>[];

  /// Whether answers go through without waiting.
  bool open = false;

  @override
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel}) async {
    queries.add(q);
    if (!open) {
      final gate = Completer<void>();
      _gates.add(gate);
      await Future.any<void>([gate.future, ?cancel?.whenCancelled]);
    }
    if (cancel != null && cancel.isCancelled) throw cancel.toException();
    return syntheticRoute(
      lengthM: 33000 - (q.roundTripDirectionDeg ?? 0) * 10,
      ascentM: 120,
    );
  }

  /// Lets the oldest held answer through.
  void releaseNext() {
    for (final gate in _gates) {
      if (!gate.isCompleted) {
        gate.complete();
        return;
      }
    }
  }

  /// Lets every held answer through.
  void releaseAll() {
    for (final gate in _gates) {
      if (!gate.isCompleted) gate.complete();
    }
  }
}
