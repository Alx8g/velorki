import 'dart:async';

import 'package:flutter/material.dart';
import 'package:velorki/features/navigation/application/route_geometry.dart';
import 'package:fl_chart/fl_chart.dart' show LineChart;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:go_router/go_router.dart';
import 'package:velorki/app/router.dart';
import 'package:velorki/core/permissions/location_permission.dart';
import 'package:velorki/features/planner/application/planner_controller.dart';
import 'package:velorki/features/recording/application/ride_finish_request.dart';
import 'package:velorki/features/recording/data/recording_journal.dart';
import 'package:velorki/features/recording/data/recording_recovery.dart';
import 'package:velorki/features/recording/data/recording_service.dart';
import 'package:velorki/features/recording/domain/recording_snapshot.dart';
import 'package:velorki/features/recording/domain/recording_state.dart';
import 'package:velorki/features/recording/domain/ride.dart';
import 'package:velorki/features/recording/domain/ride_naming.dart';
import 'package:velorki/core/geo/ride_stats.dart';
import 'package:velorki/features/recording/data/ride_repository.dart';
import 'package:velorki/features/map/domain/map_controller.dart';
import 'package:velorki/features/map/domain/visible_map.dart';
import 'package:velorki/features/map/presentation/map_chrome.dart';
import 'package:velorki/features/map/presentation/puck_ownership.dart';
import 'package:velorki/features/shared/application/active_tab.dart';
import 'package:velorki/features/navigation/application/navigation_controller.dart';
import 'package:velorki/features/navigation/domain/navigation_progress.dart';
import 'package:velorki/features/navigation/data/navigation_settings.dart';
import 'package:velorki/features/navigation/presentation/navigation_toggles.dart';
import 'package:velorki/features/navigation/presentation/turn_banner.dart';
import 'package:velorki/features/recording/data/recording_settings.dart';
import 'package:velorki/features/recording/domain/gps_precision.dart';
import 'package:velorki/features/recording/presentation/recording_screen.dart';
import 'package:velorki/features/recording/presentation/ride_cue_sheet.dart';
import 'package:velorki/features/recording/presentation/ride_profile_view.dart';
import 'package:velorki/features/library/presentation/library_screen.dart';
import 'package:velorki/features/planner/data/route_repository.dart';
import 'package:velorki/features/recording/application/recording_controller.dart';
import 'package:velorki/features/recording/domain/follow_choice.dart';
import 'package:velorki/features/navigation/presentation/turn_phrases.dart';
import 'package:velorki/features/planner/domain/route_poi.dart';
import 'package:velorki/features/planner/domain/routing_options.dart';
import 'package:velorki/features/planner/presentation/poi_markers.dart';
import 'package:velorki/features/planner/domain/waypoint.dart';
import 'package:velorki/features/recording/presentation/follow_route_picker.dart';
import 'package:velorki/features/recording/presentation/ride_detail_screen.dart';
import 'package:velorki/features/recording/presentation/rides_list.dart';
import 'package:velorki/features/recording/presentation/save_ride_sheet.dart';
import 'package:velorki/features/recording/domain/live_figures.dart';
import 'package:velorki/features/recording/presentation/live_figures_view.dart';
import 'package:velorki/features/recording/presentation/live_figures_settings_screen.dart';
import 'package:velorki/features/shared/application/nav_bar_docking.dart';
import 'package:velorki/features/shared/presentation/docking_sheet.dart';
import 'package:velorki/features/shared/presentation/stat_tile.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import 'package:velorki/features/settings/presentation/settings_screen.dart';

import '../../support/app.dart';
import '../../support/chart_cursor.dart';
import '../../support/format.dart';
import '../../support/settings.dart';
import '../search/support/gazetteer_fixture.dart';
import '../planner/support/fakes.dart' show MapCall, syntheticRoute;
import 'support/pump.dart';

RecordingSnapshot _snapshot({
  RecordingStatus status = RecordingStatus.active,
  bool autoPaused = false,
  double distanceM = 12345,
  List<LatLng> newPoints = const <LatLng>[],
  LatLng lastPosition = const LatLng(48.1, 11.2),
  double? headingDeg,
  double speedMps = 6,
  int? heartRateBpm,
  int? cadenceRpm,
  int? powerW,
  int? avgHeartRateBpm,
}) => RecordingSnapshot(
  rideId: 'ride-1',
  status: status,
  startedAt: DateTime.utc(2026, 9, 12, 10),
  autoPaused: autoPaused,
  distanceM: distanceM,
  elapsed: const Duration(minutes: 42, seconds: 7),
  moving: const Duration(minutes: 40),
  speedMps: speedMps,
  headingDeg: headingDeg,
  avgSpeedMps: 5,
  ascentM: 210,
  descentM: 190,
  lastPosition: lastPosition,
  accuracyM: 4,
  pointCount: 120,
  newPoints: newPoints,
  heartRateBpm: heartRateBpm,
  cadenceRpm: cadenceRpm,
  powerW: powerW,
  avgHeartRateBpm: avgHeartRateBpm,
);

Ride _ride() => Ride(
  id: 'ride-1',
  name: 'Ride 12 Sept 2026',
  startedAt: DateTime.utc(2026, 9, 12, 10),
  endedAt: DateTime.utc(2026, 9, 12, 11),
  stats: const RideStats(distanceM: 12345, movingTime: Duration(minutes: 40)),
  geometry: PackedTrack.encode(<TrackPoint>[
    TrackPoint(const LatLng(48, 11), time: DateTime.utc(2026, 9, 12, 10)),
    TrackPoint(
      const LatLng(48.001, 11),
      time: DateTime.utc(2026, 9, 12, 10, 0, 30),
    ),
  ]),
);

/// The recording a stopped ride leaves behind for the save sheet.
RecordingState _recording() => RecordingState(
  rideId: 'ride-1',
  startedAt: DateTime.utc(2026, 9, 12, 10),
  status: RecordingStatus.active,
);

/// A journal that starts and ends in the same spot: a loop, with no gazetteer
/// to name the ground it ran over.
List<TrackPoint> _journalPoints() => <TrackPoint>[
  TrackPoint(
    const LatLng(32.6669, -16.9241),
    time: DateTime.utc(2026, 9, 12, 10),
  ),
  TrackPoint(
    const LatLng(32.6687, -16.9241),
    time: DateTime.utc(2026, 9, 12, 10, 30),
  ),
  TrackPoint(
    const LatLng(32.6669, -16.9241),
    time: DateTime.utc(2026, 9, 12, 11),
  ),
];

/// The name the sheet offers for [_recording] over [_journalPoints]: a loop,
/// named after the part of the day the ride started in locally.
String get _defaultName => defaultRideName(
  l10n,
  startedAt: DateTime.utc(2026, 9, 12, 10).toLocal(),
  isLoop: true,
);

/// Lets the journal read and the place lookup behind the sheet finish, then
/// settles the sheet's animation.
///
/// Naming a ride is a chain of real file system work — the journal, then the
/// gazetteer — and [WidgetTester.pumpAndSettle] drives only the frame
/// scheduler, so each link needs its own turn of the real event loop.
Future<void> settleSheet(WidgetTester tester) async {
  // The sheet opens after real work — pausing the recorder, reading the
  // journal — that takes longer on a loaded CI runner than on a laptop, so
  // the wait is for the sheet itself rather than a fixed number of rounds,
  // and a sheet that is not coming (a test about staying put) costs a second.
  for (var i = 0; i < 50; i++) {
    await settleAsync(tester);
    if (i >= 5 && find.byType(SaveRideSheet).evaluate().isNotEmpty) break;
  }
  await tester.pumpAndSettle();
}

/// Writes [_journalPoints] as the journal of `ride-1` in [harness].
///
/// Through [WidgetTester.runAsync]: a test body runs in fake time, where a
/// real file write never completes.
Future<void> writeJournal(
  WidgetTester tester,
  RecordingHarness harness, [
  List<TrackPoint>? points,
]) => tester.runAsync(
  () =>
      RecordingStore(harness.directory)
          .writeJournal('ride-1', points ?? _journalPoints()),
);

/// What the screen last told the shell's control column, which is what the
/// column's buttons call and show.
MapChromeData chromeOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(RecordingScreen)))
        .read(activeMapChromeProvider)!;

/// Where the shell's control column is on its glide right now.
double controlsTopOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(RecordingScreen)))
        .read(mapControlsTopProvider)
        .animation
        .value;

void main() {
  testWidgets('the idle tab offers a start button and the route chooser', (
    tester,
  ) async {
    await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    expect(find.text(l10n.recordingIdleTitle), findsOneWidget);
    expect(find.text(l10n.recordingStart), findsOneWidget);
    expect(find.text(l10n.recordingFollowRoute), findsOneWidget);
    expect(find.text(l10n.recordingFollowNone), findsOneWidget);
    expect(find.byType(FollowRouteField), findsOneWidget);

    await unmountApp(tester);
  });

  testWidgets('the route chooser opens a picker over the bar, on the root '
      'navigator, and a tap there sets the route', (tester) async {
    final h = RecordingHarness();
    final saved =
        await RouteRepository(
          h.planner.db.routesDao,
          clock: () => DateTime.utc(2026, 9, 12, 10),
        ).savePlannedRoute(
          name: 'Isar loop',
          route: syntheticRoute(),
          waypoints: const [
            Waypoint(pos: LatLng(48.0, 11.0), kind: WaypointKind.start),
            Waypoint(pos: LatLng(48.04, 11.04), kind: WaypointKind.end),
          ],
          options: const RoutingOptions(),
        );
    await pumpRecordingApp(tester, harness: h);
    await tester.pumpAndSettle();
    expect(find.byType(FollowRoutePicker), findsNothing);

    await tester.tap(find.byType(FollowRouteField));
    await tester.pumpAndSettle();

    // On the root navigator, so it paints over the floating bar.
    final picker = find.byType(FollowRoutePicker);
    expect(picker, findsOneWidget);
    final pickerContext = tester.element(picker);
    expect(
      Navigator.of(pickerContext),
      same(Navigator.of(pickerContext, rootNavigator: true)),
    );
    expect(
      tester.getRect(picker).bottom,
      greaterThan(tester.getRect(find.byType(FloatingNavigationBar)).top),
    );
    // Titled, "No route" first and ticked, the library's rows after it.
    expect(
      find.descendant(
        of: picker,
        matching: find.text(l10n.recordingFollowRoute),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: picker,
        matching: find.text(l10n.recordingFollowNone),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: picker, matching: find.byType(RouteRow)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: picker, matching: find.byIcon(Icons.check_rounded)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: picker,
        matching: find.text(
          l10n.libraryRouteSubtitle(
            testDate(DateTime.utc(2026, 9, 12, 10).toLocal()),
            testDistance(10000),
            testHeight(120),
          ),
        ),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(of: picker, matching: find.text('Isar loop')),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );
    expect(
      container.read(recordingControllerProvider).followedRouteId,
      saved.id,
    );
    expect(find.byType(FollowRoutePicker), findsNothing);
    // The row names the choice, with its distance.
    expect(find.textContaining('Isar loop'), findsOneWidget);
    expect(find.textContaining(testDistance(10000)), findsOneWidget);

    // Opened again, the route is the one ticked; "No route" clears it.
    await tester.tap(find.byType(FollowRouteField));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<RouteRow>(
            find.descendant(of: picker, matching: find.byType(RouteRow)),
          )
          .selected,
      isTrue,
    );
    await tester.tap(
      find.descendant(
        of: picker,
        matching: find.text(l10n.recordingFollowNone),
      ),
    );
    await tester.pumpAndSettle();
    expect(container.read(recordingControllerProvider).followedRouteId, isNull);
    expect(
      container.read(recordingControllerProvider).follow,
      FollowChoice.none,
    );
    expect(find.text(l10n.recordingFollowNone), findsOneWidget);

    await unmountApp(tester);
  });

  group('the followed route\'s points', () {
    /// A saved route with a start, a point that only shapes the line, a
    /// named stop, a stop that is a kind, the destination, and a place
    /// beside it; followed.
    Future<RecordingHarness> following(
      WidgetTester tester, {
      String initialLocation = recordingRoute,
    }) async {
      final h = RecordingHarness();
      final saved =
          await RouteRepository(
            h.planner.db.routesDao,
            clock: () => DateTime.utc(2026, 9, 12, 10),
          ).savePlannedRoute(
            name: 'Isar loop',
            route: syntheticRoute(),
            waypoints: _stops,
            options: const RoutingOptions(),
            pois: const [
              RoutePoi(
                pos: LatLng(48.025, 11.03),
                name: 'Tap',
                kind: PoiKind.water,
              ),
            ],
          );
      await pumpRecordingApp(
        tester,
        harness: h,
        initialLocation: initialLocation,
      );
      await tester.pumpAndSettle();
      ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first))
          .read(recordingControllerProvider.notifier)
          .choose(FollowSaved(saved.id));
      await tester.pumpAndSettle();
      return h;
    }

    testWidgets('the start, the named stops and the flagged destination are '
        'drawn with the places beside the route; a point that only shapes '
        'the line is not', (tester) async {
      final h = await following(tester);

      expect(h.map.waypoints.map((w) => w.number), [1, 3, 4, 5]);
      expect(h.map.waypoints.map((w) => w.kind), [
        MapWaypointKind.start,
        MapWaypointKind.via,
        MapWaypointKind.via,
        MapWaypointKind.end,
      ]);
      expect(h.map.waypoints[1].label, 'Café');
      expect(h.map.waypoints[2].icon, poiIcon(PoiKind.water));
      expect(h.map.waypoints.last.icon, destinationIcon);
      expect(h.map.waypoints.where((w) => w.passed), isEmpty);
      expect(h.map.pois.single.name, 'Tap');

      await unmountApp(tester);
    });

    testWidgets('a tap on the profile page puts the cursor and the rider '
        'badge on the route being followed; they stay, and go with the '
        'page', (tester) async {
      final h = await following(tester);
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.005, 11.005)),
      );
      await tester.fling(
        find.text(l10n.statDistance.toUpperCase()),
        const Offset(-300, 0),
        1200,
      );
      await tester.pumpAndSettle();
      final plot = find.descendant(
        of: find.byType(RideProfileView),
        matching: find.byType(LineChart),
      );
      expect(plot, findsOneWidget);

      // Halfway along the plot is halfway along the route.
      final rect = tester.getRect(plot);
      await tester.tapAt(
        Offset(rect.left + 40 + (rect.width - 40) / 2, rect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 400));
      final line = syntheticRoute().positions;
      final cumulative = cumulativeDistances(line);
      final half = pointAlong(line, cumulative, cumulative.last / 2);
      expect(haversineMeters(h.map.routeCursor!, half), lessThan(30));
      await tester.pump(const Duration(seconds: 3));
      expect(haversineMeters(h.map.routeCursor!, half), lessThan(30));
      expect(chartCursorHandles, findsOneWidget);

      // The figures back: the profile's cursor goes with it.
      await tester.fling(plot.first, const Offset(300, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(RideProfileView), findsNothing);
      expect(h.map.routeCursor, isNull);
      await unmountApp(tester);
    });

    testWidgets('stops fade as the ride goes past them, and stay faded', (
      tester,
    ) async {
      final h = await following(tester);
      List<bool> passed() => h.map.waypoints.map((w) => w.passed).toList();

      // Under way, just past the start.
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.005, 11.005)),
      );
      expect(passed(), [true, false, false, false]);

      // Past the café.
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.025, 11.025)),
      );
      expect(passed(), [true, true, false, false]);

      // Back before it: what was passed stays passed.
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.015, 11.015)),
      );
      expect(passed(), [true, true, false, false]);

      // Past the fountain.
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.035, 11.035)),
      );
      expect(passed(), [true, true, true, false]);

      await unmountApp(tester);
    });

    for (final from in [plannerRoute, libraryRoute]) {
      testWidgets('coming from $from leaves them on the map, and leaving '
          'Record takes them off', (tester) async {
        final h = await following(tester, initialLocation: from);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(MaterialApp).first),
        );

        GoRouter.of(tester.element(find.byType(Scaffold).first))
            .go(recordingRoute);
        await tester.pumpAndSettle();
        expect(h.map.waypoints, hasLength(4));
        expect(h.map.pois, hasLength(1));

        GoRouter.of(tester.element(find.byType(Scaffold).first)).go(from);
        await tester.pumpAndSettle();
        expect(h.map.waypoints.map((w) => w.number), isNot(contains(4)));
        expect(h.map.pois.where((p) => p.name == 'Tap'), isEmpty);
        expect(container.read(recordingControllerProvider), isNotNull);

        await unmountApp(tester);
      });
    }
  });

  testWidgets('the planned route is drawn while no saved route is followed', (
    tester,
  ) async {
    final h = RecordingHarness();
    await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
    await tester.pump();
    expect(find.text(l10n.recordingFollowNone), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );
    final planner = container.read(plannerControllerProvider.notifier);
    planner.addWaypoint(const LatLng(48.0, 11.0));
    planner.addWaypoint(const LatLng(48.1, 11.1));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    final drawn = h.map.calls.where((c) => c.method == 'setRouteLine');
    expect(drawn, isNotEmpty, reason: 'the plan is the route to ride');
    expect(find.text(l10n.recordingFollowPlan), findsOneWidget);

    await unmountApp(tester);
  });

  testWidgets('a whole new route to the destination takes the plan\'s place', (
    tester,
  ) async {
    final h = RecordingHarness();
    await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );
    final planner = container.read(plannerControllerProvider.notifier);
    planner.addWaypoint(const LatLng(48.0, 11.0));
    planner.addWaypoint(const LatLng(48.1, 11.1));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    const detour = <LatLng>[LatLng(48.05, 11.2), LatLng(48.08, 11.25)];
    container
        .read(detourRouteProvider.notifier)
        .replace(
          const GuidedRoute(
            key: 'reroute:1:2',
            line: detour,
            turns: <TurnHint>[],
            replacesPlan: true,
          ),
        );
    await tester.pumpAndSettle();

    expect(h.map.lines[followedRouteLineId], detour);
    expect(h.map.lines[detourRouteLineId], isNull);
    // The plan it replaced stays, faint, under it.
    expect(h.map.styles[replacedRouteLineId], RouteLineStyle.original);
    expect(h.map.lines[replacedRouteLineId], isNotEmpty);

    container.read(detourRouteProvider.notifier).replace(null);
    await tester.pumpAndSettle();
    expect(h.map.lines[replacedRouteLineId], isNull);

    await unmountApp(tester);
  });

  testWidgets('a way back onto the route is a branch beside the plan', (
    tester,
  ) async {
    final h = RecordingHarness();
    await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );
    final planner = container.read(plannerControllerProvider.notifier);
    planner.addWaypoint(const LatLng(48.0, 11.0));
    planner.addWaypoint(const LatLng(48.1, 11.1));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    final plan = h.map.lines[followedRouteLineId];
    expect(plan, isNotNull);

    const branch = <LatLng>[LatLng(48.05, 11.2), LatLng(48.08, 11.25)];
    container
        .read(detourRouteProvider.notifier)
        .replace(
          const GuidedRoute(
            key: 'detour:1:2',
            line: <LatLng>[...branch, LatLng(48.1, 11.1)],
            turns: <TurnHint>[],
            branch: branch,
            rejoinAlongM: 900,
          ),
        );
    await tester.pumpAndSettle();

    // The plan stays where it was, muted, and the way back is drawn on its
    // own beside it: a rider has to see both to know what is being asked.
    expect(h.map.lines[followedRouteLineId], plan);
    expect(h.map.styles[followedRouteLineId], RouteLineStyle.alternative);
    expect(h.map.lines[detourRouteLineId], branch);
    expect(h.map.styles[detourRouteLineId], RouteLineStyle.preview);

    // Back on the plan, the branch goes and the plan reads as it did.
    container.read(detourRouteProvider.notifier).replace(null);
    await tester.pumpAndSettle();

    expect(h.map.lines[detourRouteLineId], isNull);
    expect(h.map.styles[followedRouteLineId], RouteLineStyle.preview);

    await unmountApp(tester);
  });

  testWidgets('the idle tab lists no rides, on a small screen either', (
    tester,
  ) async {
    final harness = RecordingHarness();
    await RideRepository(harness.planner.db.ridesDao).save(_ride());
    await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      harness: harness,
      // The smallest phone the app is drawn for: the sheet still holds the
      // start button and the options, and scrolls for the rest.
      surfaceSize: const Size(360, 640),
    );
    await tester.pumpAndSettle();

    // The rides belong to the Library tab; the record tab is the map, the
    // start button and the options.
    expect(find.byType(RidesList), findsNothing);
    expect(find.text('Ride 12 Sept 2026'), findsNothing);
    expect(find.text(l10n.recordingNoRides), findsNothing);
    expect(find.text(l10n.recordingStart), findsOneWidget);

    await unmountApp(tester);
  });

  testWidgets('starting asks for the location and then starts the recorder', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await tester.tap(find.text(l10n.recordingStart));
    await tester.pumpAndSettle();

    expect(h.service.calls, <String>['start(null)']);
    await unmountApp(tester);
  });

  testWidgets('a refused location permission stops the start', (tester) async {
    final h = await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      harness: RecordingHarness(
        location: LocationPermissionStatus.deniedForever,
      ),
    );
    await tester.pump();

    await tester.tap(find.text(l10n.recordingStart));
    await tester.pumpAndSettle();

    expect(h.service.calls, isEmpty);
    expect(find.text(l10n.recordingLocationDenied), findsOneWidget);
    await unmountApp(tester);
  });

  testWidgets('the battery explanation is shown once before the prompt', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      harness: RecordingHarness(batteryIgnored: false),
    );
    await tester.pump();

    await tester.tap(find.text(l10n.recordingStart));
    await tester.pumpAndSettle();

    expect(find.text(l10n.recordingBatteryTitle), findsOneWidget);
    await tester.tap(find.text(l10n.recordingBatteryAllow));
    await tester.pumpAndSettle();

    expect(h.battery.requests, 1);
    expect(h.service.calls, <String>['start(null)']);
    await unmountApp(tester);
  });

  testWidgets('the navigation bar hides while a ride runs on this tab', (
    tester,
  ) async {
    final h = await pumpRecordingApp(tester);
    await tester.pump();
    expect(find.byType(NavigationBar), findsOneWidget);

    await emitSnapshot(
      tester,
      h,
      _snapshot(newPoints: const [LatLng(48.0, 11.0), LatLng(48.1, 11.2)]),
    );

    expect(
      find.text(l10n.recordingStatusRecording.toUpperCase()),
      findsOneWidget,
    );
    expect(find.byType(NavigationBar), findsNothing);

    await unmountApp(tester);
  });

  testWidgets('before a ride the sheet docks in the navigation bar; during '
      'one it docks in a bar of its own figures', (tester) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();
    DockingSheetShell shell() =>
        tester.widget<DockingSheetShell>(find.byType(DockingSheetShell));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );
    expect(shell().docks, isTrue);
    expect(shell().docked, 0);

    await tester.dragFrom(
      tester.getCenter(find.byType(SheetHandle)),
      const Offset(0, 1500),
    );
    await tester.pumpAndSettle();
    expect(shell().docked, 1);
    expect(container.read(navBarDockingProvider), {recordingRoute});
    expect(find.byType(FiguresBar), findsNothing);
    expectNoClippedText(tester);

    // A ride starting under the docked sheet (from the watch, say): the
    // navigation bar goes and is told so, so it comes back round; the live
    // sheet opens as a sheet, the figures bar not yet showing.
    await emitSnapshot(
      tester,
      h,
      _snapshot(newPoints: const [LatLng(48.0, 11.0), LatLng(48.1, 11.2)]),
    );
    await tester.pumpAndSettle();
    expect(shell().docked, 0);
    expect(container.read(navBarDockingProvider), isEmpty);
    expect(find.byType(FiguresBar), findsNothing);

    // Pulled down, it docks into its figures bar; the navigation bar is
    // not told, it is away.
    await tester.dragFrom(
      tester.getCenter(find.byType(SheetHandle)),
      const Offset(0, 1500),
    );
    await tester.pumpAndSettle();
    expect(shell().docked, 1);
    expect(container.read(navBarDockingProvider), isEmpty);
    expect(find.byType(FiguresBar), findsOneWidget);

    await unmountApp(tester);
  });

  group('the rider\'s own figures', () {
    /// Moving time first, speed switched off.
    const reordered = <String, Object>{
      'recording.figureOrder': [
        'movingTime',
        'distance',
        'speed',
        'avgSpeed',
        'ascent',
        'descent',
        'heartRate',
        'cadence',
        'power',
        'remaining',
        'arrival',
        'elapsed',
      ],
      'recording.figuresDisabled': ['speed', 'elapsed'],
    };

    testWidgets('the grid takes them in the rider\'s order, the first '
        'emphasised, and the bar its first four', (tester) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: reordered,
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await tester.pumpAndSettle();

      final tiles = tester.widgetList<StatTile>(find.byType(StatTile)).toList();
      expect(tiles.map((t) => t.label).take(5), [
        l10n.statMovingTime,
        l10n.statDistance,
        l10n.statAvgSpeed,
        l10n.statAscent,
        l10n.statDescent,
      ]);
      expect(tiles.first.emphasize, isTrue);
      expect(tiles.map((t) => t.label), isNot(contains(l10n.statSpeed)));

      await tester.dragFrom(
        tester.getCenter(find.byType(SheetHandle)),
        const Offset(0, 1500),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FiguresBar>(find.byType(FiguresBar))
            .figures
            .take(4)
            .map((f) => f.figure),
        [
          LiveFigure.movingTime,
          LiveFigure.distance,
          LiveFigure.avgSpeed,
          LiveFigure.ascent,
        ],
      );
      await unmountApp(tester);
    });

    testWidgets('the glance view takes the first two, beside the ride\'s '
        'clock', (tester) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: <String, Object>{...reordered, 'recording.saver': true},
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await tester.pump(glanceAfter + const Duration(seconds: 1));

      final tiles = tester.widgetList<StatTile>(find.byType(StatTile)).toList();
      expect(tiles.map((t) => t.label), [
        l10n.statMovingTime,
        l10n.statDistance,
        l10n.statElapsed,
      ]);
      expect(tiles.first.size, StatSize.hero);
      await unmountApp(tester);
    });

    testWidgets('Edit figures opens the list over everything', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text(l10n.liveFiguresEdit),
        200,
        scrollable: find
            .descendant(
              of: find.byType(DockingSheet),
              matching: find.byType(Scrollable),
            )
            .last,
      );
      await tester.tap(find.text(l10n.liveFiguresEdit));
      await tester.pumpAndSettle();

      final screen = find.byType(LiveFiguresSettingsScreen);
      expect(screen, findsOneWidget);
      final context = tester.element(screen);
      expect(
        Navigator.of(context),
        same(Navigator.of(context, rootNavigator: true)),
      );
      await unmountApp(tester);
    });
  });

  group('the figures bar', () {
    /// A ride with a snapshot, its sheet pulled down into the bar.
    Future<RecordingHarness> docked(
      WidgetTester tester, {
      RecordingSnapshot? snapshot,
    }) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, snapshot ?? _snapshot());
      await tester.pumpAndSettle();
      await tester.dragFrom(
        tester.getCenter(find.byType(SheetHandle)),
        const Offset(0, 1500),
      );
      await tester.pumpAndSettle();
      return h;
    }

    testWidgets('shows the first four of the grid\'s figures, in its order, '
        'and nothing to pause or stop the ride with', (tester) async {
      await docked(tester);
      final bar = find.byType(FiguresBar);
      expect(bar, findsOneWidget);

      final figures = tester.widget<FiguresBar>(bar).figures;
      expect(figures.map((f) => f.figure).take(4), [
        LiveFigure.distance,
        LiveFigure.speed,
        LiveFigure.avgSpeed,
        LiveFigure.ascent,
      ]);
      for (final label in [
        l10n.statDistance,
        l10n.statSpeed,
        l10n.statAvgSpeed,
        l10n.statAscent,
      ]) {
        expect(
          find.descendant(of: bar, matching: find.text(label.toUpperCase())),
          findsOneWidget,
        );
      }
      expect(
        find.descendant(
          of: bar,
          matching: find.text(l10n.statDescent.toUpperCase()),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: bar, matching: find.text(testDistance(12345))),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.byIcon(Icons.pause_rounded)),
        findsNothing,
      );
      expect(
        find.descendant(of: bar, matching: find.byIcon(Icons.stop_rounded)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: bar,
          matching: find.byKey(const ValueKey('figures-bar-paused')),
        ),
        findsNothing,
      );
      await unmountApp(tester);
    });

    testWidgets('a sheet at rest is a sheet, whatever rows its figures '
        'take, on an SE', (tester) async {
      const size = Size(375, 667);
      _phone(tester, size, statusBar: 20);
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        surfaceSize: size,
        extraOverrides: [
          navigationControllerProvider.overrideWithValue(
            const NavigationProgress(alongM: 0, remainingM: 2500),
          ),
        ],
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot(heartRateBpm: 140));
      await tester.pumpAndSettle();

      expect(
        tester.widget<DockingSheetShell>(find.byType(DockingSheetShell)).docked,
        0,
      );
      expect(find.byType(FiguresBar), findsNothing);
      await unmountApp(tester);
    });

    testWidgets('paused, a dot says so', (tester) async {
      await docked(tester, snapshot: _snapshot(status: RecordingStatus.paused));
      expect(find.byKey(const ValueKey('figures-bar-paused')), findsOneWidget);
      await unmountApp(tester);
    });

    testWidgets('a tap opens the sheet again, at rest', (tester) async {
      await docked(tester);
      DockingSheetShell shell() =>
          tester.widget<DockingSheetShell>(find.byType(DockingSheetShell));
      expect(shell().docked, 1);

      await tester.tap(find.byType(FiguresBar));
      await tester.pumpAndSettle();

      expect(shell().docked, 0);
      expect(find.byType(FiguresBar), findsNothing);
      final sheet = tester.widget<DraggableScrollableSheet>(
        find.byType(DraggableScrollableSheet),
      );
      expect(shell().extent, closeTo(sheet.initialChildSize, 0.01));
      await unmountApp(tester);
    });

    testWidgets('a drag up opens it too', (tester) async {
      await docked(tester);
      await tester.fling(find.byType(FiguresBar), const Offset(0, -200), 800);
      await tester.pumpAndSettle();
      expect(find.byType(FiguresBar), findsNothing);
      await unmountApp(tester);
    });

    testWidgets('docked, the follow camera places the rider above the bar', (
      tester,
    ) async {
      const size = Size(375, 667);
      _phone(tester, size, statusBar: 20);
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        surfaceSize: size,
        preferences: const {'recording.follow': 'headingUp'},
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot(headingDeg: 90));
      await tester.pumpAndSettle();
      await tester.dragFrom(
        tester.getCenter(find.byType(SheetHandle)),
        const Offset(0, 1500),
      );
      await tester.pumpAndSettle();
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3), headingDeg: 90),
      );

      final moves = h.map.calls.where((c) => c.method == 'moveTo').toList();
      final padding = moves.last.arguments[5] as EdgeInsets;
      final riderY = (padding.top + size.height - padding.bottom) / 2;
      // The sheet's handle strip, resting on the bar, is the edge.
      final edge = tester.getTopLeft(find.byType(DockingSheet)).dy;
      expect(edge, greaterThan(size.height - 160));
      expect(riderY, closeTo(20 + followAheadShare * (edge - 20), 1));
      await unmountApp(tester);
    });
  });

  testWidgets('the idle sheet rests where the Plan sheet rests', (
    tester,
  ) async {
    await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();
    final screenHeight = MediaQuery.sizeOf(
      tester.element(find.byType(RecordingScreen)),
    ).height;
    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    expect(sheet.initialChildSize, sheetRestingExtent(screenHeight));
    expect(sheet.snapSizes, [sheetRestingExtent(screenHeight)]);
    // The start button is still in view at that height.
    expect(find.text(l10n.recordingStart), findsOneWidget);
    await unmountApp(tester);
  });

  testWidgets('a ride recording while Plan is up keeps the puck on the shared '
      'map but leaves the camera alone, then re-centres once on return', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );
    List<MapCall> calls(String method) =>
        h.map.calls.where((c) => c.method == method).toList();

    await emitSnapshot(
      tester,
      h,
      _snapshot(newPoints: const [LatLng(48.0, 11.0), LatLng(48.1, 11.2)]),
    );
    expect(calls('moveTo'), hasLength(1));
    expect(calls('setTrackLine'), isNotEmpty);
    expect(container.read(recorderOwnsPuckProvider), isTrue);

    // The next fix hands the current append-only object over again. Nothing
    // is copied for the interface, and the shared series tells the map this
    // is growth rather than a replacement.
    final beforeTrack = container.read(recordingControllerProvider).track;
    final trackCallsBefore = calls('setTrackLine').length;
    await emitSnapshot(
      tester,
      h,
      _snapshot(
        newPoints: const [LatLng(48.15, 11.25)],
        lastPosition: const LatLng(48.15, 11.25),
      ),
    );
    final stateTrack = container.read(recordingControllerProvider).track;
    expect(calls('setTrackLine'), hasLength(trackCallsBefore + 1));
    expect(calls('setTrackLine').last.arguments.single, same(stateTrack));
    expect(stateTrack.series, same(beforeTrack.series));
    expect(stateTrack, hasLength(3));
    expect(h.map.trackLine, hasLength(3));
    h.map.onCameraIdle?.call();
    await tester.pump();

    // Plan comes up: the track goes, the camera idle handler with it.
    container.read(activeTabProvider.notifier).show(plannerRoute);
    await tester.pump();
    expect(calls('setTrackLine').last.arguments.single, isEmpty);
    expect(h.map.onCameraIdle, isNull);
    final movesBefore = calls('moveTo').length;
    final tracksBefore = calls('setTrackLine').length;
    final pucksBefore = calls('setPosition').length;

    // A fix while the rider looks at the plan moves the puck, and nothing
    // else: the map's own fix is muted while the recorder owns the puck,
    // and a puck that froze would be a lie.
    await emitSnapshot(
      tester,
      h,
      _snapshot(
        newPoints: const [LatLng(48.2, 11.3)],
        lastPosition: const LatLng(48.2, 11.3),
      ),
    );
    expect(calls('setPosition'), hasLength(pucksBefore + 1));
    expect(calls('setPosition').last.arguments.first, const LatLng(48.2, 11.3));
    expect(calls('moveTo'), hasLength(movesBefore));
    expect(calls('setTrackLine'), hasLength(tracksBefore));

    // Back on Record: the track is drawn whole and the camera comes back
    // to the rider once, without waiting for the next fix.
    container.read(activeTabProvider.notifier).show(recordingRoute);
    await tester.pump();
    expect(calls('setTrackLine').last.arguments.single, hasLength(4));
    expect(calls('moveTo'), hasLength(movesBefore + 1));
    expect(calls('moveTo').last.arguments.first, const LatLng(48.2, 11.3));
    expect(h.map.onCameraIdle, isNotNull);
    await tester.pump();
    expect(calls('moveTo'), hasLength(movesBefore + 1));

    // Growth after the handoff is still the same series, passed as the
    // current object rather than started over or reduced to a delta.
    final returnedTrack = container.read(recordingControllerProvider).track;
    final returnedCalls = calls('setTrackLine').length;
    await emitSnapshot(
      tester,
      h,
      _snapshot(
        newPoints: const [LatLng(48.25, 11.35)],
        lastPosition: const LatLng(48.25, 11.35),
      ),
    );
    final grownTrack = container.read(recordingControllerProvider).track;
    expect(calls('setTrackLine'), hasLength(returnedCalls + 1));
    expect(calls('setTrackLine').last.arguments.single, same(grownTrack));
    expect(grownTrack.series, same(returnedTrack.series));
    expect(grownTrack, hasLength(5));

    await unmountApp(tester);
  });

  testWidgets('a snapshot switches to the live panel and drives the map', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await emitSnapshot(
      tester,
      h,
      _snapshot(newPoints: const [LatLng(48.0, 11.0), LatLng(48.1, 11.2)]),
    );

    expect(
      find.text(l10n.recordingStatusRecording.toUpperCase()),
      findsOneWidget,
    );
    expect(find.text(testDistance(12345)), findsOneWidget);
    expect(find.text('42:07'), findsOneWidget);
    expect(find.text('40:00'), findsOneWidget);
    expect(find.text(testHeight(210)), findsOneWidget);
    expect(find.byTooltip(l10n.recordingPause), findsOneWidget);
    expect(find.byTooltip(l10n.recordingFinish), findsOneWidget);
    // No sensor is paired, so the third row is not there at all.
    expect(find.text(l10n.statHeartRate.toUpperCase()), findsNothing);

    final stateTrack = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    ).read(recordingControllerProvider).track;
    final tracks = h.map.calls.where((c) => c.method == 'setTrackLine');
    expect(tracks.last.arguments.single, same(stateTrack));
    expect(stateTrack, hasLength(2));
    expect(h.map.trackLine, hasLength(2));
    expect(h.map.calls.where((c) => c.method == 'setPosition'), isNotEmpty);

    await unmountApp(tester);
  });

  testWidgets('the sensor row appears once something reports', (tester) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await emitSnapshot(
      tester,
      h,
      _snapshot(heartRateBpm: 142, cadenceRpm: 0, powerW: 210),
    );

    expect(find.text(l10n.statHeartRate.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.statCadence.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.statPower.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.unitBpm('142')), findsOneWidget);
    expect(find.text(l10n.unitRpm('0')), findsOneWidget);
    expect(find.text(l10n.unitWatts('210')), findsOneWidget);

    await unmountApp(tester);
  });

  testWidgets('a sensor that falls silent keeps its tile, dimmed and marked, '
      'with the last value', (tester) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await emitSnapshot(tester, h, _snapshot(heartRateBpm: 142));
    expect(find.byIcon(Icons.link_off), findsNothing);

    // The watch went out of range: the reading is gone from the snapshot.
    await emitSnapshot(tester, h, _snapshot());
    expect(find.text(l10n.statHeartRate.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.unitBpm('142')), findsOneWidget);
    expect(find.byIcon(Icons.link_off), findsOneWidget);

    // Paused, the sensor rests on purpose: nothing to mark.
    await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.paused));
    expect(find.text(l10n.unitBpm('142')), findsOneWidget);
    expect(find.byIcon(Icons.link_off), findsNothing);

    await unmountApp(tester);
  });

  testWidgets('the average heart rate rides along under the tile', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await emitSnapshot(
      tester,
      h,
      _snapshot(heartRateBpm: 142, avgHeartRateBpm: 138),
    );

    expect(
      find.text('${l10n.statAvgHeartRate} ${l10n.unitBpm('138')}'),
      findsOneWidget,
    );
    await unmountApp(tester);
  });

  testWidgets('a swipe on the figures brings the elevation page, and back', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();
    await emitSnapshot(tester, h, _snapshot());
    expect(find.byType(RideProfileView), findsNothing);

    await tester.fling(
      find.text(l10n.statDistance.toUpperCase()),
      const Offset(-300, 0),
      1200,
    );
    await tester.pumpAndSettle();

    // No route is followed, so the page says what it would show; the
    // figures are gone, and a fresh snapshot keeps the page.
    expect(find.byType(RideProfileView), findsOneWidget);
    expect(find.text(l10n.recordingProfileNoRoute), findsOneWidget);
    expect(find.text(l10n.statDistance.toUpperCase()), findsNothing);
    await emitSnapshot(tester, h, _snapshot(distanceM: 13000));
    expect(find.byType(RideProfileView), findsOneWidget);

    await tester.fling(
      find.text(l10n.recordingProfileNoRoute),
      const Offset(300, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(find.byType(RideProfileView), findsNothing);
    expect(find.text(l10n.statDistance.toUpperCase()), findsOneWidget);
    await unmountApp(tester);
  });

  testWidgets('a second swipe brings the cue sheet: the turns ahead with '
      'their distance', (tester) async {
    final route = GuidedRoute(
      key: 'saved:r',
      line: const <LatLng>[
        LatLng(48.1, 11.2),
        LatLng(48.101, 11.2),
        LatLng(48.102, 11.2),
      ],
      turns: const <TurnHint>[
        TurnHint(pointIndex: 1, kind: TurnKind.left, note: 'Left at the mill'),
      ],
    );
    final h = await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      extraOverrides: [
        activeGuidedRouteProvider.overrideWithValue(route),
        navigationControllerProvider.overrideWithValue(
          const NavigationProgress(alongM: 0, remainingM: 222),
        ),
      ],
    );
    await tester.pump();
    await emitSnapshot(tester, h, _snapshot());

    // On a route, the figures page also says what is left and when it ends.
    expect(find.text(l10n.statRemaining.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.statArrival.toUpperCase()), findsOneWidget);
    expect(find.text(testDistance(222)), findsOneWidget);

    await tester.fling(
      find.text(l10n.statDistance.toUpperCase()),
      const Offset(-300, 0),
      1200,
    );
    await tester.pumpAndSettle();
    // The profile page has no elevations to draw for this route; its text
    // is what there is to swipe on.
    await tester.fling(
      find.text(l10n.recordingProfileNoRoute),
      const Offset(-300, 0),
      1200,
    );
    await tester.pumpAndSettle();

    expect(find.text(l10n.recordingCuesTitle.toUpperCase()), findsOneWidget);
    expect(find.text('Left at the mill'), findsOneWidget);
    expect(find.text(l10n.navArrive), findsOneWidget);
    // 111 m to the mill; the end shows the same 220 m the ascent tile
    // happens to read, so the cue sheet's own rows are what is counted.
    expect(find.text('110 m'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(RideCueSheet),
        matching: find.text('220 m'),
      ),
      findsOneWidget,
    );
    await unmountApp(tester);
  });

  testWidgets('with a heart rate and a route, the heart rate keeps its tile '
      'and Left and Arrival fill the row beside it', (tester) async {
    final h = await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      extraOverrides: [
        navigationControllerProvider.overrideWithValue(
          const NavigationProgress(alongM: 0, remainingM: 2222),
        ),
      ],
    );
    await tester.pump();
    await emitSnapshot(tester, h, _snapshot(heartRateBpm: 142));

    final heart = find.text(l10n.statHeartRate.toUpperCase());
    final left = find.text(l10n.statRemaining.toUpperCase());
    final arrival = find.text(l10n.statArrival.toUpperCase());
    expect(heart, findsOneWidget);
    expect(left, findsOneWidget);
    expect(arrival, findsOneWidget);
    // One row of three, left to right, no empty slot between them.
    final y = tester.getTopLeft(heart).dy;
    expect(tester.getTopLeft(left).dy, y);
    expect(tester.getTopLeft(arrival).dy, y);
    expect(tester.getTopLeft(heart).dx, lessThan(tester.getTopLeft(left).dx));
    expect(tester.getTopLeft(left).dx, lessThan(tester.getTopLeft(arrival).dx));
    // And the row is inside the sheet at rest, not below its fold.
    final sheet = tester.getRect(find.byType(DockingSheetShell));
    expect(tester.getRect(arrival).bottom, lessThan(sheet.bottom));
    expect(tester.getRect(arrival).top, greaterThan(sheet.top));

    await unmountApp(tester);
  });

  testWidgets('the sensor row shows only the figures that are reported', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    // A watch and nothing else: one tile, no dashes for the rest.
    await emitSnapshot(tester, h, _snapshot(heartRateBpm: 142));

    expect(find.text(l10n.statHeartRate.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.statCadence.toUpperCase()), findsNothing);
    expect(find.text(l10n.statPower.toUpperCase()), findsNothing);

    await unmountApp(tester);
  });

  testWidgets('pause and resume reach the recorder', (tester) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await emitSnapshot(tester, h, _snapshot());
    await tester.tap(find.byTooltip(l10n.recordingPause));
    await tester.pump();
    expect(h.service.calls, contains('pause'));

    await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.paused));
    expect(find.text(l10n.recordingStatusPaused.toUpperCase()), findsOneWidget);

    await tester.tap(find.byTooltip(l10n.recordingResume));
    await tester.pump();
    expect(h.service.calls, contains('resume'));

    await unmountApp(tester);
  });

  testWidgets('an auto-paused recording says so', (tester) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await emitSnapshot(
      tester,
      h,
      _snapshot(status: RecordingStatus.paused, autoPaused: true),
    );

    expect(
      find.text(l10n.recordingStatusAutoPaused.toUpperCase()),
      findsOneWidget,
    );
    await unmountApp(tester);
  });

  testWidgets(
    'on a narrow phone auto-paused says paused, beside a whole clock',
    (tester) async {
      const size = Size(360, 800);
      _phone(tester, size, statusBar: 24);
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        surfaceSize: size,
      );
      await tester.pump();

      await emitSnapshot(
        tester,
        h,
        _snapshot(status: RecordingStatus.paused, autoPaused: true),
      );

      expect(
        find.text(l10n.recordingStatusPaused.toUpperCase()),
        findsOneWidget,
      );
      expect(find.text('42:07'), findsOneWidget);
      // The clock keeps clear of the play button.
      final clock = tester.getRect(find.text('42:07'));
      final play = tester.getRect(find.byTooltip(l10n.recordingResume));
      expect(play.left - clock.right, greaterThanOrEqualTo(4));
      expect(tester.takeException(), isNull);
      await unmountApp(tester);
    },
  );

  testWidgets('finishing an empty ride says nothing was recorded', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    await emitSnapshot(tester, h, _snapshot());
    await tester.tap(find.byTooltip(l10n.recordingFinish));
    await settleSheet(tester);

    expect(h.service.calls, <String>['pause', 'halt']);
    expect(find.byType(SaveRideSheet), findsNothing);
    expect(find.text(l10n.recordingNothingRecorded), findsOneWidget);
    await unmountApp(tester);
  });

  testWidgets('a ride with nothing in its journal is not worth naming', (
    tester,
  ) async {
    final h = RecordingHarness()..service.haltedRecording = _recording();
    await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
    await tester.pump();

    await emitSnapshot(tester, h, _snapshot());
    await tester.tap(find.byTooltip(l10n.recordingFinish));
    await settleSheet(tester);

    expect(find.byType(SaveRideSheet), findsNothing);
    expect(h.service.calls, <String>[
      'pause',
      'halt',
      'finishInterrupted(ride-1)',
    ]);
    expect(find.text(l10n.recordingNothingRecorded), findsOneWidget);
    await unmountApp(tester);
  });

  testWidgets('saving a ride opens its card on the Library tab', (
    tester,
  ) async {
    final harness = RecordingHarness()
      ..service.finishedRide = _ride()
      ..service.haltedRecording = _recording();
    await writeJournal(tester, harness);
    await RideRepository(harness.planner.db.ridesDao).save(_ride());
    await pumpRecordingApp(tester, harness: harness);
    await tester.pump();

    await emitSnapshot(tester, harness, _snapshot());
    await tester.tap(find.byTooltip(l10n.recordingFinish));
    await settleSheet(tester);
    await tester.tap(find.widgetWithText(FilledButton, l10n.commonSave));
    await settleSheet(tester);

    expect(find.byType(RideDetailScreen), findsOneWidget);
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(find.text('Ride 12 Sept 2026'), findsWidgets);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LibraryScreen)),
    );
    expect(container.read(activeTabProvider), libraryRoute);
    // The ride went on the shared map, above the card.
    expect(harness.map.trackSegments, isNotEmpty);
    await unmountApp(tester);
  });

  testWidgets('a finish asked for from the watch opens the save sheet', (
    tester,
  ) async {
    final harness = RecordingHarness()
      ..service.finishedRide = _ride()
      ..service.haltedRecording = _recording();
    await writeJournal(tester, harness);
    await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      harness: harness,
    );
    await tester.pump();
    await emitSnapshot(tester, harness, _snapshot());
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );

    // What the watch's Finish leaves behind: the recorder already put down,
    // and the ride waiting to be named the next time the phone is looked at.
    container.read(rideFinishRequestProvider.notifier).raise();
    await settleSheet(tester);

    expect(find.byType(SaveRideSheet), findsOneWidget);
    expect(container.read(rideFinishRequestProvider), isFalse);

    // Finish tapped again on the watch while the sheet is up: still one.
    container.read(rideFinishRequestProvider.notifier).raise();
    await settleSheet(tester);
    expect(find.byType(SaveRideSheet), findsOneWidget);
    expect(container.read(rideFinishRequestProvider), isFalse);
    await unmountApp(tester);
  });

  testWidgets('a late snapshot after finishing does not revive the ride', (
    tester,
  ) async {
    final harness = RecordingHarness()
      ..service.finishedRide = _ride()
      ..service.haltedRecording = _recording();
    await writeJournal(tester, harness);
    await RideRepository(harness.planner.db.ridesDao).save(_ride());
    await pumpRecordingApp(tester, harness: harness);
    await tester.pump();

    await emitSnapshot(tester, harness, _snapshot());
    await tester.tap(find.byTooltip(l10n.recordingFinish));
    await settleSheet(tester);
    await tester.tap(find.widgetWithText(FilledButton, l10n.commonSave));
    await settleSheet(tester);
    expect(find.byType(RideDetailScreen), findsOneWidget);

    // The foreground isolate flushes one last time after the stop; the
    // Record tab must stay ready for the next ride, not go live again.
    await emitSnapshot(tester, harness, _snapshot());
    await tester.tap(find.text(l10n.tabRecord));
    await tester.pumpAndSettle();

    expect(find.text(l10n.recordingIdleTitle), findsOneWidget);
    expect(
      find.text(l10n.recordingStatusRecording.toUpperCase()),
      findsNothing,
    );
    await unmountApp(tester);
  });

  group('keep screen on', () {
    final keepOn = find.widgetWithText(
      SwitchListTile,
      l10n.recordingKeepScreenOn,
    );
    bool shown(WidgetTester tester) =>
        tester.widget<SwitchListTile>(keepOn).value;
    void go(WidgetTester tester, String location) =>
        GoRouter.of(tester.element(find.byType(Scaffold).first)).go(location);

    testWidgets('is on from the start, holds the screen through a ride, and '
        'lets it sleep on a pause and at the end', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      expect(shown(tester), isTrue);
      expect(h.screenWake.enabled, isFalse, reason: 'no ride yet');

      await emitSnapshot(tester, h, _snapshot());
      expect(h.screenWake.enabled, isTrue);

      await emitSnapshot(
        tester,
        h,
        _snapshot(status: RecordingStatus.paused, autoPaused: true),
      );
      expect(h.screenWake.enabled, isTrue, reason: 'waiting at the lights');

      await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.paused));
      expect(h.screenWake.enabled, isFalse, reason: "the rider's pause");

      await emitSnapshot(tester, h, _snapshot());
      expect(h.screenWake.enabled, isTrue);

      await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.idle));
      expect(h.screenWake.enabled, isFalse);

      await unmountApp(tester);
    });

    testWidgets('the switch on the card is the stored preference', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      expect(h.screenWake.enabled, isTrue);

      await tester.tap(keepOn);
      await tester.pumpAndSettle();

      expect(h.screenWake.enabled, isFalse);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(RecordingScreen)),
      );
      expect(container.read(recordingSettingsProvider).keepScreenOn, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('recording.keepScreenOn'), isFalse);
      await unmountApp(tester);
    });

    testWidgets('a stored "off" carries to the next ride', (tester) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const <String, Object>{'recording.keepScreenOn': false},
      );
      await tester.pump();
      expect(shown(tester), isFalse);

      await emitSnapshot(tester, h, _snapshot());

      expect(shown(tester), isFalse);
      expect(h.screenWake.enabled, isFalse);
      await unmountApp(tester);
    });

    testWidgets('the card and Settings are one switch, and another tab lets '
        'the screen sleep', (tester) async {
      final h = await pumpRecordingApp(tester);
      await tester.pumpAndSettle();
      await emitSnapshot(tester, h, _snapshot());
      expect(h.screenWake.enabled, isTrue);

      go(tester, settingsRoute);
      await tester.pumpAndSettle();
      expect(h.screenWake.enabled, isFalse, reason: 'Record is away');
      await openSettingsTopic(tester, SettingsTopic.recording);
      // To the middle: at the bottom edge the floating bar would take the tap.
      unawaited(
        Scrollable.ensureVisible(tester.element(keepOn), alignment: 0.5),
      );
      await tester.pumpAndSettle();
      expect(shown(tester), isTrue);
      await tester.tap(keepOn);
      await tester.pumpAndSettle();

      go(tester, recordingRoute);
      await tester.pumpAndSettle();
      expect(shown(tester), isFalse);
      expect(h.screenWake.enabled, isFalse);

      await tester.tap(keepOn);
      await tester.pumpAndSettle();
      expect(h.screenWake.enabled, isTrue);

      go(tester, settingsRoute);
      await tester.pumpAndSettle();
      await tester.ensureVisible(keepOn);
      expect(shown(tester), isTrue);
      await unmountApp(tester);
    });
  });

  testWidgets('the navigation switches sit below the fold on both sheets', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    await tester.pump();

    expect(find.byType(NavigationToggles), findsOneWidget);
    // The same rows as Settings > Navigation, after "Keep screen on".
    final keep = tester.getTopLeft(find.text(l10n.recordingKeepScreenOn));
    final voice = tester.getTopLeft(find.text(l10n.settingsVoiceDirections));
    expect(voice.dy, greaterThan(keep.dy));

    await tester.tap(
      find.text(l10n.settingsVoiceDirections),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecordingScreen)),
    );
    expect(container.read(navigationSettingsProvider).voice, isFalse);

    // The live sheet carries the same rows, below the figures.
    await emitSnapshot(tester, h, _snapshot());
    await tester.pumpAndSettle();
    expect(find.byType(NavigationToggles), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.ancestor(
              of: find.text(l10n.settingsVoiceDirections),
              matching: find.byType(SwitchListTile),
            ),
          )
          .value,
      isFalse,
    );

    await unmountApp(tester);
  });

  testWidgets('the idle sheet scrolls its content at its resting height, and '
      'moves only by its handle', (tester) async {
    // A phone: on the tall test surface the idle list would fit its sheet
    // whole, with nothing to scroll.
    tester.view.physicalSize = const Size(1125, 2001);
    addTearDown(tester.view.resetPhysicalSize);
    await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      surfaceSize: const Size(375, 667),
    );
    await tester.pumpAndSettle();
    DockingSheetShell shell() =>
        tester.widget<DockingSheetShell>(find.byType(DockingSheetShell));
    final resting = shell().extent;
    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );

    // The switches sit below the fold, not even built yet; a drag on the
    // list scrolls the list up to them while the sheet stays at rest.
    final toggles = find.byType(NavigationToggles);
    final list = tester.state<ScrollableState>(
      find
          .ancestor(
            of: find.text(l10n.recordingStart),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(list.position.pixels, 0);
    expect(toggles, findsNothing);
    await tester.drag(find.text(l10n.recordingStart), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(list.position.pixels, greaterThan(100));
    expect(toggles, findsOneWidget);
    expect(shell().extent, closeTo(resting, 0.001));

    // The handle takes the sheet to its top, and from there down again,
    // all the way into the bar.
    await tester.dragFrom(
      tester.getCenter(find.byType(SheetHandle)),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    expect(shell().extent, closeTo(sheet.maxChildSize, 0.001));
    // At the top the list still scrolls on its own.
    await tester.drag(find.byType(NavigationToggles), const Offset(0, 150));
    await tester.pumpAndSettle();
    expect(shell().extent, closeTo(sheet.maxChildSize, 0.001));
    await tester.dragFrom(
      tester.getCenter(find.byType(SheetHandle)),
      const Offset(0, 650),
    );
    await tester.pumpAndSettle();
    expect(shell().extent, closeTo(sheet.minChildSize, 0.001));
    expect(shell().docked, 1);

    await unmountApp(tester);
  });

  testWidgets('a running recorder is reattached without asking', (
    tester,
  ) async {
    final state = RecordingState(
      rideId: 'ride-1',
      startedAt: DateTime.utc(2026, 9, 12, 10),
      status: RecordingStatus.active,
    );
    final harness = RecordingHarness(recovery: ReattachRecording(state))
      ..service.reattaches = true;
    await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      harness: harness,
    );
    await tester.pumpAndSettle();

    expect(harness.service.calls, <String>['reattach']);
    expect(find.text(l10n.recordingRecoveryTitle), findsNothing);
    await unmountApp(tester);
  });

  group('the resume-or-finish dialog', () {
    RecordingHarness harnessWith({Ride? ride}) {
      final harness = RecordingHarness(
        recovery: InterruptedRecording(
          state: RecordingState(
            rideId: 'ride-1',
            startedAt: DateTime.utc(2026, 9, 12, 10),
            status: RecordingStatus.active,
          ),
          stats: const RideStats(
            distanceM: 12345,
            movingTime: Duration(minutes: 42),
          ),
        ),
      );
      harness.service.finishedRide = ride;
      return harness;
    }

    testWidgets('appears with what the journal holds', (tester) async {
      await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        harness: harnessWith(),
      );
      await tester.pumpAndSettle();

      expect(find.text(l10n.recordingRecoveryTitle), findsOneWidget);
      expect(find.textContaining(testDistance(12345)), findsOneWidget);
      expect(
        find.textContaining(testDuration(const Duration(minutes: 42))),
        findsOneWidget,
      );
      await unmountApp(tester);
    });

    testWidgets('Resume continues the recording', (tester) async {
      final h = harnessWith();
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, l10n.recordingResume));
      await tester.pumpAndSettle();
      await settleAsync(tester);

      expect(h.service.calls, <String>['resumeInterrupted(ride-1)']);
      await unmountApp(tester);
    });

    testWidgets('Finish goes through the save sheet', (tester) async {
      final h = harnessWith();
      await writeJournal(tester, h);
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.recordingFinish));
      await settleSheet(tester);
      expect(find.byType(SaveRideSheet), findsOneWidget);
      expect(find.text(l10n.rideSaveTitle), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, l10n.commonSave));
      await settleSheet(tester);

      expect(h.service.calls, <String>['finishInterrupted(ride-1)']);
      expect(h.service.savedNames, <String>[_defaultName]);
      await unmountApp(tester);
    });

    testWidgets('Discard throws it away', (tester) async {
      final h = harnessWith();
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.recordingRecoveryDiscard));
      await tester.pumpAndSettle();

      expect(h.service.calls, <String>['discardInterrupted(ride-1)']);
      await unmountApp(tester);
    });
  });

  group('the save sheet', () {
    /// A stopped ride waiting to be named, with a loop in its journal.
    ///
    /// The whole shell, not the bare screen: saving goes on to the ride's
    /// detail page, which needs the router.
    Future<RecordingHarness> pumpStopped(
      WidgetTester tester, {
      List<GazPlace> places = const <GazPlace>[],
    }) async {
      final h = RecordingHarness()
        ..service.haltedRecording = _recording()
        ..service.finishedRide = _ride();
      await writeJournal(tester, h);
      if (places.isNotEmpty) {
        buildGazetteer(h.gazetteerDirectory, 'W20_N30', places: places);
      }
      await RideRepository(h.planner.db.ridesDao).save(_ride());
      await pumpRecordingApp(tester, harness: h);
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await tester.tap(find.byTooltip(l10n.recordingFinish));
      await settleSheet(tester);
      return h;
    }

    /// A finder inside the sheet, so the live panel behind it is not matched.
    Finder inSheet(Finder finder) =>
        find.descendant(of: find.byType(SaveRideSheet), matching: finder);

    Finder saveButton() => find.widgetWithText(FilledButton, l10n.commonSave);

    testWidgets('opens on stop with the default name selected', (tester) async {
      final h = await pumpStopped(tester);

      expect(find.byType(SaveRideSheet), findsOneWidget);
      expect(find.text(l10n.rideSaveTitle), findsOneWidget);
      expect(h.service.calls, <String>['pause']);

      final field = tester.widget<TextField>(inSheet(find.byType(TextField)));
      expect(field.controller?.text, _defaultName);
      expect(
        field.controller?.selection,
        TextSelection(baseOffset: 0, extentOffset: _defaultName.length),
        reason: 'typing replaces the suggestion',
      );
      expectNoClippedText(tester);
      await unmountApp(tester);
    });

    testWidgets('the keyboard stays down when the sheet opens', (tester) async {
      await pumpStopped(tester);

      final field = tester.widget<TextField>(inSheet(find.byType(TextField)));
      expect(
        field.focusNode?.hasFocus,
        isFalse,
        reason: 'a keyboard on open would cover the sheet and its buttons',
      );
      expect(FocusManager.instance.primaryFocus, isNot(field.focusNode));
      await unmountApp(tester);
    });

    testWidgets('a tap into the name selects all of it', (tester) async {
      await pumpStopped(tester);

      await tester.tap(inSheet(find.byType(TextField)));
      await tester.pump();

      final field = tester.widget<TextField>(inSheet(find.byType(TextField)));
      expect(field.focusNode?.hasFocus, isTrue);
      expect(
        field.controller?.selection,
        TextSelection(baseOffset: 0, extentOffset: _defaultName.length),
        reason: 'the whole proposed name is selected, so typing replaces it',
      );

      await tester.enterText(
        inSheet(find.byType(TextField)),
        'Levada do Norte',
      );
      expect(field.controller?.text, 'Levada do Norte');
      await unmountApp(tester);
    });

    testWidgets('shows what was ridden', (tester) async {
      await pumpStopped(tester);

      expect(
        inSheet(find.text(l10n.statDistance.toUpperCase())),
        findsOneWidget,
      );
      expect(inSheet(find.text(testDistance(12345))), findsOneWidget);
      expect(
        inSheet(find.text(l10n.statMovingTime.toUpperCase())),
        findsOneWidget,
      );
      expect(inSheet(find.text(l10n.statAscent.toUpperCase())), findsOneWidget);
      expect(inSheet(find.text(testHeight(210))), findsOneWidget);
      await unmountApp(tester);
    });

    testWidgets('the name carries the place the gazetteer knows', (
      tester,
    ) async {
      await pumpStopped(
        tester,
        places: const <GazPlace>[
          GazPlace(1, 'Funchal', 'city', 32.6669, -16.9241, population: 105000),
        ],
      );

      final field = tester.widget<TextField>(inSheet(find.byType(TextField)));
      expect(
        field.controller?.text,
        defaultRideName(
          l10n,
          startedAt: DateTime.utc(2026, 9, 12, 10).toLocal(),
          startPlace: 'Funchal',
          endPlace: 'Funchal',
          isLoop: true,
        ),
      );
      expectNoClippedText(tester);
      await unmountApp(tester);
    });

    testWidgets('Save keeps the name the rider typed', (tester) async {
      final h = await pumpStopped(tester);

      await tester.enterText(
        inSheet(find.byType(TextField)),
        'Levada do Norte',
      );
      await tester.tap(saveButton());
      await settleSheet(tester);

      expect(find.byType(SaveRideSheet), findsNothing);
      expect(h.service.calls, <String>[
        'pause',
        'halt',
        'finishInterrupted(ride-1)',
      ]);
      expect(h.service.savedNames, <String>['Levada do Norte']);
      await unmountApp(tester);
    });

    testWidgets('a name of nothing but spaces falls back to the default', (
      tester,
    ) async {
      final h = await pumpStopped(tester);

      await tester.enterText(inSheet(find.byType(TextField)), '   ');
      await tester.tap(saveButton());
      await settleSheet(tester);

      expect(h.service.savedNames, <String>[_defaultName]);
      await unmountApp(tester);
    });

    testWidgets('Discard asks once and then throws the ride away', (
      tester,
    ) async {
      final h = await pumpStopped(tester);

      await tester.tap(find.widgetWithText(TextButton, l10n.rideSaveDiscard));
      await tester.pumpAndSettle();
      expect(find.text(l10n.rideSaveDiscardTitle), findsOneWidget);
      expect(find.text(l10n.rideSaveDiscardBody), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, l10n.rideSaveDiscard));
      await settleSheet(tester);

      expect(find.byType(SaveRideSheet), findsNothing);
      expect(h.service.calls, <String>[
        'pause',
        'halt',
        'discardInterrupted(ride-1)',
      ]);
      expect(h.service.savedNames, isEmpty);
      await unmountApp(tester);
    });

    testWidgets('cancelling the question leaves the sheet standing', (
      tester,
    ) async {
      final h = await pumpStopped(tester);

      await tester.tap(find.widgetWithText(TextButton, l10n.rideSaveDiscard));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, l10n.commonCancel));
      await tester.pumpAndSettle();

      expect(find.text(l10n.rideSaveDiscardTitle), findsNothing);
      expect(find.byType(SaveRideSheet), findsOneWidget);
      expect(h.service.calls, <String>['pause']);
      await unmountApp(tester);
    });

    testWidgets('a tap outside does not leave the ride half-finished', (
      tester,
    ) async {
      final h = await pumpStopped(tester);

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(find.byType(SaveRideSheet), findsOneWidget);
      expect(h.service.calls, <String>['pause']);
      await unmountApp(tester);
    });

    testWidgets('Continue resumes the recording with the same ride', (
      tester,
    ) async {
      final h = await pumpStopped(tester);

      await tester.tap(
        find.widgetWithText(OutlinedButton, l10n.rideSaveContinue),
      );
      await settleSheet(tester);

      expect(find.byType(SaveRideSheet), findsNothing);
      expect(h.service.calls, <String>[
        'pause',
        'resume',
      ], reason: 'nothing is written and nothing is thrown away');
      expect(h.service.savedNames, isEmpty);
      // The live panel is still there, on the ride that was never finished.
      expect(
        find.text(l10n.recordingStatusRecording.toUpperCase()),
        findsOneWidget,
      );
      await unmountApp(tester);
    });

    testWidgets('back acts like Continue', (tester) async {
      final h = await pumpStopped(tester);

      await tester.binding.handlePopRoute();
      await settleSheet(tester);

      expect(find.byType(SaveRideSheet), findsNothing);
      expect(h.service.calls, <String>['pause', 'resume']);
      expect(h.service.savedNames, isEmpty);
      await unmountApp(tester);
    });

    testWidgets('a ride the rider paused first is not resumed by Continue', (
      tester,
    ) async {
      final h = RecordingHarness()
        ..service.haltedRecording = _recording()
        ..service.finishedRide = _ride();
      await writeJournal(tester, h);
      await RideRepository(h.planner.db.ridesDao).save(_ride());
      await pumpRecordingApp(tester, harness: h);
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.paused));
      await tester.tap(find.byTooltip(l10n.recordingFinish));
      await settleSheet(tester);

      await tester.tap(
        find.widgetWithText(OutlinedButton, l10n.rideSaveContinue),
      );
      await settleSheet(tester);

      expect(
        h.service.calls,
        isEmpty,
        reason: 'it was already paused, so there is nothing to undo',
      );
      await unmountApp(tester);
    });
  });

  group('the map follows the rider', () {
    /// Every camera move the screen asked for, in order.
    List<MapCall> moves(RecordingHarness h) =>
        h.map.calls.where((c) => c.method == 'moveTo').toList();

    /// The idle the screen's own follow move ends in.
    Future<void> settleCamera(WidgetTester tester, RecordingHarness h) async {
      h.map.onCameraIdle?.call();
      await tester.pump();
    }

    /// Where on the screen the last follow move puts the rider: the middle
    /// of what its padding leaves of a [height] map.
    double riderY(RecordingHarness h, double height) {
      final padding = moves(h).last.arguments[5] as EdgeInsets;
      return (padding.top + height - padding.bottom) / 2;
    }

    /// Where the sheet's top is on screen.
    double sheetTop(WidgetTester tester) =>
        tester.getTopLeft(find.byType(DockingSheet)).dy;

    for (final (phone, size, statusBar) in const [
      ('an SE', Size(375, 667), 20.0),
      ('a 13 Pro', Size(390, 844), 47.0),
    ]) {
      for (final headingUp in [true, false]) {
        testWidgets('on $phone, ${headingUp ? 'heading-up' : 'north-up'}: '
            'the rider is above the sheet, '
            '${headingUp ? 'low, with the road ahead' : 'in the middle'}', (
          tester,
        ) async {
          _phone(tester, size, statusBar: statusBar);
          final h = await pumpRecordingScreen(
            tester,
            const RecordingScreen(),
            surfaceSize: size,
            preferences: {if (headingUp) 'recording.follow': 'headingUp'},
          );
          await tester.pump();

          await emitSnapshot(tester, h, _snapshot(headingDeg: 90));
          await tester.pumpAndSettle();
          await emitSnapshot(
            tester,
            h,
            _snapshot(lastPosition: const LatLng(48.2, 11.3), headingDeg: 90),
          );

          final bottom = sheetTop(tester);
          final share = headingUp ? followAheadShare : 0.5;
          expect(bottom - statusBar, greaterThan(followMinVisiblePx));
          expect(
            riderY(h, size.height),
            closeTo(statusBar + share * (bottom - statusBar), 1),
          );
          await unmountApp(tester);
        });
      }
    }

    for (final (phone, size, statusBar) in const [
      ('an SE', Size(375, 667), 20.0),
      ('a 13 Pro', Size(390, 844), 47.0),
    ]) {
      testWidgets('on $phone, a sheet dragged all the way up takes the rider '
          'up with it, centred once too little is left', (tester) async {
        _phone(tester, size, statusBar: statusBar);
        final h = await pumpRecordingScreen(
          tester,
          const RecordingScreen(),
          surfaceSize: size,
          preferences: const {'recording.follow': 'headingUp'},
        );
        await tester.pump();
        await emitSnapshot(tester, h, _snapshot(headingDeg: 90));
        await tester.pumpAndSettle();
        await emitSnapshot(
          tester,
          h,
          _snapshot(lastPosition: const LatLng(48.2, 11.3), headingDeg: 90),
        );
        final restingY = riderY(h, size.height);

        await tester.drag(find.byType(SheetHandle), const Offset(0, -600));
        await tester.pumpAndSettle();
        await emitSnapshot(
          tester,
          h,
          _snapshot(lastPosition: const LatLng(48.3, 11.3), headingDeg: 90),
        );

        final top = sheetTop(tester);
        final visible = top - statusBar;
        final y = riderY(h, size.height);
        expect(y, lessThan(restingY));
        expect(y, greaterThanOrEqualTo(statusBar), reason: 'never under it');
        expect(
          y,
          closeTo(
            statusBar +
                visible *
                    (visible < followMinVisiblePx ? 0.5 : followAheadShare),
            1,
          ),
        );
        await unmountApp(tester);
      });
    }

    testWidgets('a fix moves the camera once a ride runs', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      expect(moves(h), isEmpty, reason: 'an idle map stays where it is');

      await emitSnapshot(tester, h, _snapshot());

      expect(moves(h), hasLength(1));
      expect(moves(h).single.arguments.first, const LatLng(48.1, 11.2));
      expect(moves(h).single.arguments[1], followZoom);

      await settleCamera(tester, h);
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h), hasLength(2));
      expect(moves(h).last.arguments.first, const LatLng(48.2, 11.3));

      await unmountApp(tester);
    });

    testWidgets('starting a ride goes to the follow zoom, from any zoom', (
      tester,
    ) async {
      final h = RecordingHarness()..map.zoom = 18;
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot());

      expect(moves(h).single.arguments[1], followZoom);
      await unmountApp(tester);
    });

    testWidgets('a pinch keeps the following, and the zoom it chose', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await settleCamera(tester, h);

      // The rider pinches out to 13; a pinch moves the centre towards the
      // fingers, here a good 400 m, which would be a pan at the same zoom.
      h.map
        ..zoom = 13
        ..center = const LatLng(48.104, 11.2);
      await settleCamera(tester, h);
      expect(chromeOf(tester).following, isTrue);

      for (var i = 1; i <= 4; i++) {
        await emitSnapshot(
          tester,
          h,
          _snapshot(lastPosition: LatLng(48.1 + i * 0.001, 11.2)),
        );
        await settleCamera(tester, h);
        expect(moves(h).last.arguments.first, LatLng(48.1 + i * 0.001, 11.2));
        expect(moves(h).last.arguments[1], 13, reason: 'fix $i');
      }
      await unmountApp(tester);
    });

    testWidgets('a zoom the rider takes too far is held to the range', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await settleCamera(tester, h);

      h.map.zoom = 8;
      await settleCamera(tester, h);
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3)),
      );
      expect(moves(h).last.arguments[1], followZoomMin);

      await settleCamera(tester, h);
      h.map.zoom = 21;
      await settleCamera(tester, h);
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.3, 11.3)),
      );
      expect(moves(h).last.arguments[1], followZoomMax);
      await unmountApp(tester);
    });

    testWidgets('a fix during our own glide keeps the zoom it glides to', (
      tester,
    ) async {
      final h = RecordingHarness()..map.zoom = 12;
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      // Half way there when the next fix comes: no idle yet.
      h.map.zoom = 14;

      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h).last.arguments[1], followZoom);
      await unmountApp(tester);
    });

    testWidgets('the locate button goes back to the follow zoom', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await settleCamera(tester, h);
      h.map.zoom = 13;
      await settleCamera(tester, h);
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3)),
      );
      await settleCamera(tester, h);
      expect(moves(h).last.arguments[1], 13);

      chromeOf(tester).onLocate!();
      await tester.pump();
      await settleCamera(tester, h);
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.3, 11.3)),
      );

      expect(moves(h).last.arguments[1], followZoom);
      expect(chromeOf(tester).following, isTrue);
      await unmountApp(tester);
    });

    testWidgets('panning the map by hand stops the following', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      // The idle our own move ends in is not the rider's doing.
      await settleCamera(tester, h);
      expect(moves(h), hasLength(1));

      // Now the rider drags the map somewhere else and lets go.
      h.map.center = const LatLng(48.6, 11.9);
      await settleCamera(tester, h);

      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h), hasLength(1), reason: 'the map is the rider\'s now');
      await unmountApp(tester);
    });

    testWidgets('a nudge inside the threshold keeps the following', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await settleCamera(tester, h);

      // Twenty metres north of the fix: an animated move rarely lands on the
      // exact centre, and that must not read as a pan.
      h.map.center = const LatLng(48.10018, 11.2);
      await settleCamera(tester, h);

      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h), hasLength(2));
      await unmountApp(tester);
    });

    testWidgets('the locate button picks the following up again', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await settleCamera(tester, h);
      h.map.center = const LatLng(48.6, 11.9);
      await settleCamera(tester, h);

      // What MapControls calls after it moved the camera to the fix.
      final chrome = chromeOf(tester);
      expect(chrome.following, isFalse);
      chrome.onLocate!();
      await tester.pump();

      expect(chromeOf(tester).following, isTrue);
      // Back on the rider right away, without waiting for the next fix.
      expect(moves(h), hasLength(2));
      expect(moves(h).last.arguments.first, const LatLng(48.1, 11.2));

      await settleCamera(tester, h);
      await emitSnapshot(
        tester,
        h,
        _snapshot(lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h), hasLength(3));
      expect(moves(h).last.arguments.first, const LatLng(48.2, 11.3));
      await unmountApp(tester);
    });

    testWidgets('heading up turns the map with the rider', (tester) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
      );
      await tester.pump();

      // Walking pace: no course worth turning the map by, so the move leaves
      // the map pointing where it already pointed.
      await emitSnapshot(tester, h, _snapshot(headingDeg: 90, speedMps: 0.4));
      expect(moves(h).single.arguments[2], isNull);
      await settleCamera(tester, h);

      await emitSnapshot(
        tester,
        h,
        _snapshot(headingDeg: 90, lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h).last.arguments[2], 90);
      expect(chromeOf(tester).headingUp, isTrue);
      await unmountApp(tester);
    });

    testWidgets('a follow move is given a fix interval to glide over', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot());

      expect(moves(h).single.arguments[3], followCameraDuration);
      expect(followCameraDuration, const Duration(milliseconds: 1000));
      await unmountApp(tester);
    });

    testWidgets('a heading that only jitters leaves the map where it is', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
      );
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 40));
      expect(moves(h).last.arguments[2], 40);
      await settleCamera(tester, h);

      // Four degrees of GPS breathing: the smoothed heading moves by two,
      // and the camera is asked for the bearing it already has.
      await emitSnapshot(
        tester,
        h,
        _snapshot(headingDeg: 44, lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h).last.arguments[2], 40);
      await unmountApp(tester);
    });

    testWidgets('a real turn does move the map', (tester) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
      );
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 40));
      expect(moves(h).last.arguments[2], 40);
      await settleCamera(tester, h);

      // Forty degrees of course, half of it smoothed away, still well past
      // the deadband.
      await emitSnapshot(
        tester,
        h,
        _snapshot(headingDeg: 80, lastPosition: const LatLng(48.2, 11.3)),
      );

      expect(moves(h).last.arguments[2], 60);
      await unmountApp(tester);
    });

    testWidgets('a rider at a standstill keeps the bearing they had', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
      );
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 40));
      expect(moves(h).last.arguments[2], 40);
      await settleCamera(tester, h);

      // Rolling to a stop: the course is noise now, so the map holds still.
      await emitSnapshot(
        tester,
        h,
        _snapshot(
          headingDeg: 200,
          speedMps: 1.0,
          lastPosition: const LatLng(48.2, 11.3),
        ),
      );

      expect(moves(h).last.arguments[2], 40);
      await unmountApp(tester);
    });

    testWidgets('north up asks for north on every move', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 90));

      expect(moves(h).single.arguments[2], 0);
      expect(chromeOf(tester).headingUp, isFalse);
      await unmountApp(tester);
    });

    testWidgets('the compass swaps the follow style and keeps it', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot(headingDeg: 90));
      await settleCamera(tester, h);

      Future<void> tapCompass() async {
        chromeOf(tester).onCompass!();
        await tester.pump();
        await settleAsync(tester);
      }

      await tapCompass();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('recording.follow'), 'headingUp');
      expect(chromeOf(tester).headingUp, isTrue);

      // And back again, which straightens the map and forgets the choice
      // rather than storing the default.
      await tapCompass();

      expect(prefs.getString('recording.follow'), isNull);
      expect(moves(h).last.arguments[2], 0);
      expect(chromeOf(tester).headingUp, isFalse);
      await unmountApp(tester);
    });

    testWidgets('the locate button only re-arms following', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot(headingDeg: 90));
      await settleCamera(tester, h);

      chromeOf(tester).onLocate!();
      await tester.pump();
      await settleAsync(tester);

      // The follow style is the compass button's business, not this one's.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('recording.follow'), isNull);
      final chrome = chromeOf(tester);
      expect(chrome.headingUp, isFalse);
      expect(chrome.following, isTrue);
      await unmountApp(tester);
    });

    testWidgets('the needle follows the camera', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      expect(chromeOf(tester).bearingDeg, 0);

      h.map.bearing = 40;
      await settleCamera(tester, h);

      expect(chromeOf(tester).bearingDeg, 40);
      await unmountApp(tester);
    });

    testWidgets('turning the map by hand stops the following', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await settleCamera(tester, h);

      // Two fingers on the map, let go forty degrees off north.
      h.map.bearing = 40;
      await settleCamera(tester, h);

      expect(chromeOf(tester).following, isFalse);
      await unmountApp(tester);
    });

    testWidgets('a ride that ends leaves the map pointing north', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot(headingDeg: 90));
      await settleCamera(tester, h);
      expect(moves(h).last.arguments[2], 90);

      await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.idle));

      expect(moves(h).last.arguments[2], 0);
      expect(chromeOf(tester).following, isFalse);
      await unmountApp(tester);
    });

    testWidgets('an idle map never follows, and says so', (tester) async {
      await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();

      expect(chromeOf(tester).following, isFalse);
      await unmountApp(tester);
    });
  });

  group('the puck on the guided route', () {
    /// A match on the route 5 m from the fix, heading due east.
    const onRoute = NavigationProgress(
      snapped: LatLng(48.1001, 11.2001),
      routeBearingDeg: 90,
      distanceFromRouteM: 5,
    );

    /// Every camera move the screen asked for, in order.
    List<MapCall> moves(RecordingHarness h) =>
        h.map.calls.where((c) => c.method == 'moveTo').toList();

    /// Every puck the screen drew, in order.
    List<MapCall> pucks(RecordingHarness h) =>
        h.map.calls.where((c) => c.method == 'setPosition').toList();

    testWidgets('a rider on the route is drawn on it, facing along it', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
        extraOverrides: [
          navigationControllerProvider.overrideWithValue(onRoute),
        ],
      );
      await tester.pump();

      // A course forty degrees off the road, which is what a GNSS course does
      // between two buildings; the road wins.
      await emitSnapshot(tester, h, _snapshot(headingDeg: 50));

      expect(pucks(h).last.arguments[0], onRoute.snapped);
      expect(pucks(h).last.arguments[1], 90);
      expect(pucks(h).last.arguments[2], 6, reason: 'the real ground speed');
      expect(moves(h).last.arguments[0], onRoute.snapped);
      expect(moves(h).last.arguments[2], 90);

      await unmountApp(tester);
    });

    testWidgets('a rider going against the route keeps their own course', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
        extraOverrides: [
          navigationControllerProvider.overrideWithValue(onRoute),
        ],
      );
      await tester.pump();

      // Riding the route backwards: the road runs east, the rider goes west.
      // The cone must say west and the puck must be the fix, not the road.
      final snapshot = _snapshot(headingDeg: 260);
      await emitSnapshot(tester, h, snapshot);

      expect(pucks(h).last.arguments[0], snapshot.lastPosition);
      expect(pucks(h).last.arguments[1], 260);
      expect(moves(h).last.arguments[2], isNot(90));

      await unmountApp(tester);
    });

    testWidgets('a rider too far from the route keeps the raw fix', (
      tester,
    ) async {
      const wideOfIt = NavigationProgress(
        snapped: LatLng(48.1001, 11.2001),
        routeBearingDeg: 90,
        distanceFromRouteM: 40,
      );
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
        extraOverrides: [
          navigationControllerProvider.overrideWithValue(wideOfIt),
        ],
      );
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 50));

      expect(pucks(h).last.arguments[0], const LatLng(48.1, 11.2));
      expect(pucks(h).last.arguments[1], 50);
      expect(moves(h).last.arguments[2], 50);

      await unmountApp(tester);
    });

    testWidgets('a rider called off route keeps the raw fix too', (
      tester,
    ) async {
      const strayed = NavigationProgress(
        snapped: LatLng(48.1001, 11.2001),
        routeBearingDeg: 90,
        distanceFromRouteM: 5,
        offRoute: true,
      );
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const {'recording.follow': 'headingUp'},
        extraOverrides: [
          navigationControllerProvider.overrideWithValue(strayed),
        ],
      );
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 50));

      expect(pucks(h).last.arguments[0], const LatLng(48.1, 11.2));
      expect(pucks(h).last.arguments[1], 50);

      await unmountApp(tester);
    });
  });

  group('the compass at a standstill', () {
    /// Every camera move the screen asked for, in order.
    List<MapCall> moves(RecordingHarness h) =>
        h.map.calls.where((c) => c.method == 'moveTo').toList();

    /// Every puck the screen drew, in order.
    List<MapCall> pucks(RecordingHarness h) =>
        h.map.calls.where((c) => c.method == 'setPosition').toList();

    testWidgets('a rider who has stopped faces where the phone points', (
      tester,
    ) async {
      final h = RecordingHarness();
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      h.compass.point(90);
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(speedMps: 0));

      expect(pucks(h).last.arguments[1], 90);
      expect(
        pucks(h).last.arguments[3],
        isTrue,
        reason: 'the map may draw the cone however slow the rider is',
      );

      await unmountApp(tester);
    });

    testWidgets('heading-up turns the map to the phone at a standstill', (
      tester,
    ) async {
      final h = RecordingHarness();
      await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        harness: h,
        preferences: const {'recording.follow': 'headingUp'},
      );
      h.compass.point(90);
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(speedMps: 0));

      expect(moves(h).last.arguments[2], 90);

      await unmountApp(tester);
    });

    testWidgets('once the ride is moving the GPS course wins', (tester) async {
      final h = RecordingHarness();
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      h.compass.point(90);
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(speedMps: 0));
      await emitSnapshot(
        tester,
        h,
        _snapshot(
          speedMps: 5,
          headingDeg: 30,
          lastPosition: const LatLng(48.11, 11.21),
        ),
      );

      expect(pucks(h).last.arguments[1], 30);
      expect(pucks(h).last.arguments[3], isFalse);

      await unmountApp(tester);
    });

    testWidgets('turning the phone redraws the puck without a new fix', (
      tester,
    ) async {
      final h = RecordingHarness();
      await pumpRecordingScreen(tester, const RecordingScreen(), harness: h);
      h.compass.point(90);
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot(speedMps: 0));
      final drawn = pucks(h).length;

      h.compass.point(120);
      await tester.pump();
      await tester.pump();

      expect(pucks(h).length, greaterThan(drawn));
      expect(pucks(h).last.arguments[1], 120);
      expect(pucks(h).last.arguments[3], isTrue);

      await unmountApp(tester);
    });
  });

  group('the turn banner', () {
    const progress = NavigationProgress(
      next: TurnHint(pointIndex: 10, kind: TurnKind.left),
      distanceToNextM: 200,
    );

    testWidgets('rides with a guided route and pushes the controls down', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        extraOverrides: [
          navigationControllerProvider.overrideWithValue(progress),
        ],
      );
      await tester.pump();
      expect(find.byType(TurnBanner), findsNothing);

      await emitSnapshot(tester, h, _snapshot());

      expect(find.byType(TurnBanner), findsOneWidget);
      expect(find.text(testHeight(200)), findsOneWidget);
      expect(find.text(l10n.navTurnLeft), findsOneWidget);
      // The column glides down under the banner.
      await tester.pump(const Duration(milliseconds: 300));
      expect(controlsTopOf(tester), turnBannerHeight + 24);

      await unmountApp(tester);
    });

    testWidgets('stays away when nothing is being guided', (tester) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot());

      expect(find.byType(TurnBanner), findsNothing);
      expect(controlsTopOf(tester), defaultMapControlsTop);

      await unmountApp(tester);
    });
  });

  group('the battery saver', () {
    /// Every puck push the screen made, in order.
    List<MapCall> pucks(RecordingHarness h) =>
        h.map.calls.where((c) => c.method == 'setPosition').toList();

    /// Every camera move, in order.
    List<MapCall> moves(RecordingHarness h) =>
        h.map.calls.where((c) => c.method == 'moveTo').toList();

    testWidgets('the idle sheet offers the switch and remembers it', (
      tester,
    ) async {
      await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();

      final tile = find.widgetWithText(
        SwitchListTile,
        l10n.settingsBatterySaver,
      );
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);

      await tester.tap(tile);
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(RecordingScreen)),
      );
      expect(container.read(recordingSettingsProvider).saver, isTrue);
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);

      await unmountApp(tester);
    });

    testWidgets('a ride started with it on records at the saver profile', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const <String, Object>{
          'recording.saver': true,
          'recording.precision': 'precise',
        },
      );
      await tester.pump();

      await tester.tap(find.text(l10n.recordingStart));
      await tester.pumpAndSettle();

      // The saver overrules the precision the rider picked.
      expect(h.service.precisions, [GpsPrecision.saver]);

      await unmountApp(tester);
    });

    testWidgets('the puck loses its ring and its cone, the camera its glide', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const <String, Object>{'recording.saver': true},
      );
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 90));

      expect(pucks(h).last.arguments[4], isTrue, reason: 'the bare dot');
      expect(moves(h).last.arguments[4], isFalse, reason: 'no animation');
      expect(moves(h).last.arguments[3], isNull, reason: 'nothing to glide');

      await unmountApp(tester);
    });

    testWidgets('an ordinary ride keeps the ring and the glide', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();

      await emitSnapshot(tester, h, _snapshot(headingDeg: 90));

      expect(pucks(h).last.arguments[4], isFalse);
      expect(moves(h).last.arguments[4], isTrue);

      await unmountApp(tester);
    });

    testWidgets('the screen is dimmed while it is also held awake', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const <String, Object>{'recording.saver': true},
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      expect(h.dimmer.brightness, saverBrightness);

      final keepOn = find.widgetWithText(
        SwitchListTile,
        l10n.recordingKeepScreenOn,
      );
      await tester.tap(keepOn);
      await tester.pumpAndSettle();
      expect(h.dimmer.brightness, isNull, reason: 'the screen may sleep');

      await tester.tap(keepOn);
      await tester.pumpAndSettle();
      expect(h.dimmer.brightness, saverBrightness);

      // The ride ends: the rider's own brightness comes back.
      await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.idle));

      expect(h.dimmer.brightness, isNull);
      expect(h.dimmer.calls, ['dim(0.4)', 'reset', 'dim(0.4)', 'reset']);

      await unmountApp(tester);
    });

    testWidgets('after thirty seconds the figures are all that is left', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const <String, Object>{'recording.saver': true},
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      expect(find.byType(DraggableScrollableSheet), findsOneWidget);

      await tester.pump(glanceAfter + const Duration(seconds: 1));

      expect(find.byType(DraggableScrollableSheet), findsNothing);
      expect(find.text(l10n.statDistance.toUpperCase()), findsOneWidget);
      expect(find.text(testDistance(12345)), findsOneWidget);
      expect(find.text(l10n.statSpeed.toUpperCase()), findsOneWidget);
      // Nothing that could stop the ride by accident.
      expect(find.byTooltip(l10n.recordingFinish), findsNothing);
      // The shell's column is told to stay away; the map is the shell's and
      // stays under the black.
      expect(chromeOf(tester).visible, isFalse);

      await unmountApp(tester);
    });

    testWidgets('a tap brings the map back for another thirty seconds', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const <String, Object>{'recording.saver': true},
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await tester.pump(glanceAfter + const Duration(seconds: 1));
      expect(find.byType(DraggableScrollableSheet), findsNothing);

      await tester.tapAt(const Offset(500, 300));
      await tester.pump();

      expect(find.byType(DraggableScrollableSheet), findsOneWidget);

      // And it goes again once the rider leaves it alone.
      await tester.pump(glanceAfter + const Duration(seconds: 1));
      expect(find.byType(DraggableScrollableSheet), findsNothing);

      await unmountApp(tester);
    });

    testWidgets('a ride without the saver keeps the map whatever happens', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(tester, const RecordingScreen());
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());

      await tester.pump(glanceAfter + const Duration(seconds: 1));

      expect(find.byType(DraggableScrollableSheet), findsOneWidget);
      expect(
        find.text(l10n.recordingStatusRecording.toUpperCase()),
        findsOneWidget,
      );

      await unmountApp(tester);
    });

    testWidgets('the ride ending puts the map and the sheet back', (
      tester,
    ) async {
      final h = await pumpRecordingScreen(
        tester,
        const RecordingScreen(),
        preferences: const <String, Object>{'recording.saver': true},
      );
      await tester.pump();
      await emitSnapshot(tester, h, _snapshot());
      await tester.pump(glanceAfter + const Duration(seconds: 1));
      expect(find.byType(DraggableScrollableSheet), findsNothing);

      await emitSnapshot(tester, h, _snapshot(status: RecordingStatus.idle));

      expect(find.byType(DraggableScrollableSheet), findsOneWidget);
      expect(find.text(l10n.recordingIdleTitle), findsOneWidget);

      await unmountApp(tester);
    });
  });

  testWidgets('a recorder that refuses to start shows why', (tester) async {
    final h = await pumpRecordingScreen(tester, const RecordingScreen());
    h.service.startError = const RecordingException('service timeout');
    await tester.pump();

    await tester.tap(find.text(l10n.recordingStart));
    await tester.pumpAndSettle();

    expect(
      find.text(l10n.recordingFailed(l10n.recordingServiceFailed)),
      findsOneWidget,
    );
    await unmountApp(tester);
  });

  testWidgets('the record sheet reads in miles, mph and feet under imperial', (
    tester,
  ) async {
    final h = await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      extraOverrides: [imperialUnits],
    );
    await tester.pump();

    await emitSnapshot(tester, h, _snapshot());

    // 12 345 m, 6 m/s, 5 m/s average, 210 m up and 190 m down.
    expect(
      find.text(testDistance(12345, system: UnitSystem.imperial)),
      findsOneWidget,
    );
    expect(
      find.text(testSpeed(6, system: UnitSystem.imperial)),
      findsOneWidget,
    );
    expect(
      find.text(testSpeed(5, system: UnitSystem.imperial)),
      findsOneWidget,
    );
    expect(
      find.text(testHeight(210, system: UnitSystem.imperial)),
      findsOneWidget,
    );
    expect(
      find.text(testHeight(190, system: UnitSystem.imperial)),
      findsOneWidget,
    );
    expect(find.textContaining('km'), findsNothing);

    await unmountApp(tester);
  });

  // Last on purpose: it swaps the test font for the real one, which every
  // test after it in this file would then lay out with.
  testWidgets('at rest on a 390 dp phone the idle sheet shows the chooser, '
      'the button and the switch without a scroll', (tester) async {
    // The stand-in font of a widget test gives every glyph a full em, so no
    // sentence would fit one line at 390 dp. Measure with the font the app
    // ships, at the weight of the small body text.
    final manrope = FontLoader('Manrope')
      ..addFont(rootBundle.load('assets/fonts/Manrope-Medium.ttf'));
    await manrope.load();
    // The view agrees with the surface, so the sheet's fractions are real.
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await pumpRecordingScreen(
      tester,
      const RecordingScreen(),
      surfaceSize: const Size(390, 844),
    );
    await tester.pumpAndSettle();
    expectNoClippedText(tester);

    // The line under the headline is one line, whichever hint is up.
    final shown = tester.widget<Text>(find.byKey(recordingIdleHintKey)).data;
    expect(idleHints(l10n), contains(shown));
    expect(idleHints(l10n), hasLength(idleHintCount));
    expect(
      tester.getSize(find.byKey(recordingIdleHintKey)).height,
      lessThan(20),
    );

    // And every hint in the rotation fits that line at this width.
    final style = tester.widget<Text>(find.byKey(recordingIdleHintKey)).style;
    for (final hint in idleHints(l10n)) {
      final painter = TextPainter(
        text: TextSpan(text: hint, style: style),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 390 - 40);
      expect(painter.computeLineMetrics(), hasLength(1), reason: hint);
    }

    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    final sheetTop = 844 * (1 - sheet.initialChildSize);
    final chooser = tester.getRect(find.byType(FollowRouteField));
    final start = tester.getRect(
      find.widgetWithText(FilledButton, l10n.recordingStart),
    );
    final keep = tester.getRect(
      find.widgetWithText(SwitchListTile, l10n.recordingKeepScreenOn),
    );
    // The chooser first, the button under it, the switch under that, all
    // inside the sheet at its resting height.
    expect(chooser.top, greaterThanOrEqualTo(sheetTop));
    expect(start.top, greaterThanOrEqualTo(chooser.bottom));
    expect(keep.top, greaterThanOrEqualTo(start.bottom));
    expect(keep.bottom, lessThanOrEqualTo(844));
    await unmountApp(tester);
  });
}

/// The points of the followed route in the marker tests: along the
/// synthetic route's diagonal, one a hundredth of a degree apart.
const List<Waypoint> _stops = <Waypoint>[
  Waypoint(pos: LatLng(48.0, 11.0), kind: WaypointKind.start),
  Waypoint(pos: LatLng(48.01, 11.01)),
  Waypoint(pos: LatLng(48.02, 11.02), name: 'Café'),
  Waypoint(pos: LatLng(48.03, 11.03), poiKind: PoiKind.water),
  Waypoint(pos: LatLng(48.04, 11.04), kind: WaypointKind.end),
];

/// Makes the test view [size] logical pixels with a status bar of
/// [statusBar], as a phone is: what the screen reads from its
/// `MediaQuery`, not only the surface it is laid out on.
void _phone(WidgetTester tester, Size size, {required double statusBar}) {
  final ratio = tester.view.devicePixelRatio;
  tester.view.physicalSize = size * ratio;
  tester.view.viewPadding = FakeViewPadding(top: statusBar * ratio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetViewPadding);
}
