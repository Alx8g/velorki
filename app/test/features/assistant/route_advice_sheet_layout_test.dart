// The assistant sheet in the app's shell: where it opens, upright and
// sideways, how it is pulled up and away, and what it keeps when it goes.
import 'package:flutter/gestures.dart' show HitTestTarget;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/app/router.dart';
import 'package:velorki/app/shell_layout.dart';
import 'package:velorki/app/theme.dart';
import 'package:velorki/core/db/tables/routes.dart' show RouteSource;
import 'package:velorki/core/plus/plus_gate.dart';
import 'package:velorki/features/assistant/application/route_digest_service.dart';
import 'package:velorki/features/assistant/data/ai_consent_controller.dart';
import 'package:velorki/features/assistant/domain/ai_consent.dart';
import 'package:velorki/features/assistant/presentation/assistant_sheet.dart';
import 'package:velorki/features/integrations/common/data/relay_client_provider.dart';
import 'package:velorki/features/planner/application/planner_controller.dart';
import 'package:velorki/features/planner/domain/route_profile.dart';
import 'package:velorki/features/planner/domain/routing_options.dart';
import 'package:velorki/features/planner/domain/saved_route.dart';
import 'package:velorki/features/planner/domain/waypoint.dart';
import 'package:velorki/features/planner/presentation/planner_screen.dart';
import 'package:velorki/features/shared/presentation/ai_mark.dart';
import 'package:velorki/features/shared/presentation/docking_sheet.dart';
import 'package:velorki/features/shared/presentation/floating_bar.dart';
import 'package:velorki/features/shared/presentation/stat_tile.dart';
import 'package:velorki/features/subscription/data/subscription_service.dart';
import 'package:velorki_api/velorki_api.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../support/app.dart';
import '../integrations/support/fakes.dart';
import '../planner/support/pump.dart' show TestMapView;
import '../recording/support/pump.dart';
import '../subscription/support/fake_subscription_service.dart';
import 'support/fakes.dart';

const LatLng _start = LatLng(48, 11);
const LatLng _end = LatLng(48.1, 11.1);

const Size _upright = Size(402, 874);
const Size _sideways = Size(874, 402);

SavedRoute _route() => SavedRoute(
  id: 'r1',
  name: 'Isar loop',
  source: RouteSource.planned,
  profile: RouteProfile.trekking,
  createdAt: DateTime(2026, 9, 1),
  updatedAt: DateTime(2026, 9, 1),
  distanceM: 13400,
  ascentM: 80,
  descentM: 80,
  bounds: const BoundingBox(south: 48, west: 11, north: 48.1, east: 11.1),
  geometryBlob: PackedTrack.encode(const [
    TrackPoint(_start),
    TrackPoint(LatLng(48.05, 11.05)),
    TrackPoint(_end),
  ]),
  waypoints: const [
    Waypoint(pos: _start, name: 'Munich'),
    Waypoint(pos: _end, name: 'Grünwald'),
  ],
  options: const RoutingOptions(),
);

const RouteDigest _digest = RouteDigest(
  loop: false,
  places: <DigestPlace>[
    DigestPlace(
      id: 'p1',
      kind: 'cafe',
      name: 'Kiosk',
      km: 6.7,
      offM: 20,
      at: DigestPoint(lat: 48.0502, lon: 11.0501),
    ),
  ],
);

/// A long answer, so there is something to pull the sheet up for.
const RouteAdvice _advice = RouteAdvice(
  answer:
      'The Kiosk at 6.7 km is about halfway. The first stretch runs along '
      'the river on a quiet path, the second climbs a little through the '
      'woods, and the last kilometres are on a calm road into Grünwald.',
  findings: <RouteFinding>[
    RouteFinding(
      kind: FindingKind.food,
      text: 'Kiosk, a café 20 m off the route.',
      placeId: 'p1',
      fix: AddStopFix('p1'),
    ),
    RouteFinding(
      kind: FindingKind.profile,
      text: 'Mostly gravel tracks.',
      fix: ProfileFix(ProfileHint.gravel),
    ),
  ],
);

Finder _inSheet(Finder finder) =>
    find.descendant(of: find.byType(AssistantSheet), matching: finder);

Finder get _surface => find.byKey(assistantSheetSurfaceKey);

/// What the floating bar covers at the screen's bottom upright.
const double _barInset = 21 + floatingBarBottomGap + floatingBarHeight;

/// Whether [target] is a render object under [ancestor].
bool _inside(HitTestTarget target, RenderObject ancestor) {
  if (target is! RenderObject) return false;
  for (RenderObject? node = target; node != null; node = node.parent) {
    if (node == ancestor) return true;
  }
  return false;
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(PlannerScreen)));

/// Puts the test view at [size] points, at three pixels a point, with the
/// safe areas an iPhone has that way up.
Future<void> _screen(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  tester.view.devicePixelRatio = 3;
  tester.view.physicalSize = size * 3;
  final sideways = size.width > size.height;
  tester.view.viewPadding = FakeViewPadding(
    left: sideways ? 62 * 3 : 0,
    right: sideways ? 62 * 3 : 0,
    top: sideways ? 0 : 62 * 3,
    bottom: 21 * 3,
  );
  tester.view.padding = tester.view.viewPadding;
  addTearDown(() {
    tester.view
      ..resetPhysicalSize()
      ..resetDevicePixelRatio()
      ..resetViewPadding()
      ..resetPadding();
  });
}

/// Tells the app the phone's bottom edge went to [side].
void _railOn(WidgetTester tester, RailSide side) {
  const channel = MethodChannel(ScreenSideChannel.channelName);
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    channel,
    (call) async => call.method == 'side' ? side.name : null,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

/// The app on the Plan tab with [_route] on the map; answers [_advice].
Future<FakeRelayClient> _app(WidgetTester tester, Size size) async {
  await _screen(tester, size);
  final relay = FakeRelayClient(
    planEvents: const <PlanEvent>[RouteAdviceEvent(_advice), DoneEvent()],
  );
  await pumpRecordingApp(
    tester,
    initialLocation: plannerRoute,
    surfaceSize: size,
    expectTextFits: false,
    extraOverrides: [
      relayClientProvider.overrideWithValue(relay),
      subscriptionServiceProvider.overrideWithValue(
        FakeSubscriptionService(offering: defaultOffering),
      ),
      routeDigestServiceProvider.overrideWithValue(
        FakeRouteDigestService(digest: _digest),
      ),
    ],
  );
  await tester.pumpAndSettle();
  final container = _container(tester);
  container.read(plusEntitledProvider.notifier).value = true;
  await container
      .read(aiConsentControllerProvider.notifier)
      .set(AiConsent.textOnly);
  container.read(plannerControllerProvider.notifier).loadSavedRoute(_route());
  await tester.pumpAndSettle();
  return relay;
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(
    find.widgetWithText(LabeledIconButton, l10n.assistantAction),
  );
  await tester.pumpAndSettle();
}

Future<void> _ask(WidgetTester tester, String question) async {
  await tester.enterText(_inSheet(find.byType(TextField)), question);
  await tester.tap(
    _inSheet(find.widgetWithText(FilledButton, l10n.assistantSend)),
  );
  await tester.pumpAndSettle();
}

/// Swipes the sheet away by its handle.
Future<void> _dismiss(
  WidgetTester tester, {
  Offset towards = const Offset(0, 1),
}) async {
  final handle = find.descendant(
    of: _surface,
    matching: find.byType(SheetHandle),
  );
  await tester.fling(handle, towards * 600, 2000);

  await tester.pumpAndSettle();
  expect(find.byType(AssistantSheet), findsNothing);
}

String _fieldText(WidgetTester tester) =>
    tester.widget<TextField>(_inSheet(find.byType(TextField))).controller!.text;

void main() {
  setUp(() => debugShellLayoutOverride = null);

  testWidgets('upright, the sheet opens as high as the planner\'s card '
      'rests, is pulled up to read and scrolls, and the button stays in '
      'reach', (tester) async {
    await _app(tester, _upright);
    final card = tester.getRect(find.byType(DockingSheetShell));

    await _open(tester);
    final sheet = tester.getRect(_surface);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(sheet.top, closeTo(card.top, 1));
    expect(sheet.bottom, closeTo(_upright.height, 1));
    // The planner's card is lowered out from behind the modal card: no
    // second sheet peeks out over its edge.
    expect(
      tester.getRect(find.byType(DockingSheetShell)).top,
      greaterThan(card.top + 200),
    );

    // At rest the field and Ask under it are in view, above the floating
    // bar, which lies over the card's end as over the planner's card.
    final button = tester.getRect(
      _inSheet(find.widgetWithText(FilledButton, l10n.assistantSend)),
    );
    expect(button.top, greaterThan(sheet.top));
    expect(button.bottom, lessThanOrEqualTo(_upright.height - _barInset));

    await _ask(tester, l10n.assistantRouteExampleCoffee);
    expect(tester.takeException(), isNull);
    // The answer does not grow the sheet over the route.
    expect(tester.getRect(_surface).top, closeTo(card.top, 1));

    // Pulled up by its handle, it opens as far as the planner's card does.
    await tester.drag(
      find.descendant(of: _surface, matching: find.byType(SheetHandle)),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(_surface).top,
      closeTo(_upright.height * (1 - sheetMaxExtent), 0.5),
    );
    await tester.scrollUntilVisible(
      _inSheet(find.text(l10n.assistantFixAddStop)),
      100,
      scrollable: _inSheet(find.byType(Scrollable)).first,
    );
    expect(tester.takeException(), isNull);

    await _dismiss(tester);
    expect(tester.getRect(find.byType(DockingSheetShell)), card);
  });

  testWidgets('without Plus the field, examples and Subscribe are visible '
      'above the floating navigation bar', (tester) async {
    await _app(tester, _upright);
    _container(tester).read(plusEntitledProvider.notifier).value = false;
    await tester.pumpAndSettle();

    await _open(tester);
    expect(find.byType(BottomSheet), findsOneWidget);
    final sheet = tester.getRect(_surface);
    final field = tester.getRect(_inSheet(find.byType(TextField)));
    final examples = tester.getRect(
      _inSheet(find.text(l10n.assistantExamples.toUpperCase())),
    );
    final subscribe = tester.getRect(
      _inSheet(find.widgetWithText(FilledButton, l10n.plusSubscribe)),
    );
    for (final rect in [field, examples, subscribe]) {
      expect(sheet.contains(rect.center), isTrue);
      expect(rect.bottom, lessThanOrEqualTo(_upright.height - _barInset));
    }
    expect(tester.takeException(), isNull);
  });

  /// The Plan tab on an iPhone SE, 375 by 667 points, its safe areas
  /// included, with no route yet.
  Future<void> seApp(WidgetTester tester) async {
    const size = Size(375, 667);
    await tester.binding.setSurfaceSize(size);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = size * 2;
    tester.view.viewPadding = const FakeViewPadding(top: 20 * 2);
    tester.view.padding = tester.view.viewPadding;
    addTearDown(() {
      tester.view
        ..resetPhysicalSize()
        ..resetDevicePixelRatio()
        ..resetViewPadding()
        ..resetPadding();
    });
    await pumpRecordingApp(
      tester,
      initialLocation: plannerRoute,
      surfaceSize: size,
      expectTextFits: false,
      extraOverrides: [
        relayClientProvider.overrideWithValue(
          FakeRelayClient(
            planEvents: const <PlanEvent>[
              RouteAdviceEvent(_advice),
              DoneEvent(),
            ],
          ),
        ),
        routeDigestServiceProvider.overrideWithValue(
          FakeRouteDigestService(digest: _digest),
        ),
      ],
    );
    await tester.pumpAndSettle();
    final container = _container(tester);
    container.read(plusEntitledProvider.notifier).value = true;
    await container
        .read(aiConsentControllerProvider.notifier)
        .set(AiConsent.textOnly);
    await tester.pumpAndSettle();
  }

  double restingSize(WidgetTester tester) => tester
      .widget<DraggableScrollableSheet>(
        find.byType(DraggableScrollableSheet).first,
      )
      .snapSizes!
      .single;

  Rect planCard(WidgetTester tester) =>
      tester.getRect(find.byType(DockingSheetShell).first);

  testWidgets('on a short screen a route takes the planner\'s card up to '
      'its grown resting height there and then, gliding, and the AI\'s card '
      'coming and going leaves it there', (tester) async {
    await seApp(tester);
    final before = restingSize(tester);
    final start = planCard(tester).top;
    expect(start, closeTo(667 * (1 - before), 0.5));

    _container(tester)
        .read(plannerControllerProvider.notifier)
        .loadSavedRoute(_route());
    // Frame by frame: the card glides up, it does not jump.
    final tops = <double>[];
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      tops.add(planCard(tester).top);
    }
    await tester.pumpAndSettle();
    final grown = restingSize(tester);
    // The SE's resting sheet grows for the time control under Save.
    expect(grown, greaterThan(before + 0.01));
    final atRest = planCard(tester);
    expect(atRest.top, closeTo(667 * (1 - grown), 0.5));
    // There within the route's own frames, not at some later event.
    expect(tops.last, closeTo(atRest.top, 0.5));
    expect(
      tops.where((top) => top < start - 1 && top > atRest.top + 1),
      isNotEmpty,
      reason: 'on its way between $start and ${atRest.top}: $tops',
    );

    await _open(tester);
    // The modal assistant lowers the planner's card behind it, and closing
    // brings the same resting card back.
    expect(planCard(tester).top, greaterThan(atRest.top + 100));
    await _dismiss(tester);
    expect(planCard(tester), atRest);
  });

  testWidgets('on a short screen a planner\'s card pulled open stays open '
      'when a route grows its resting height', (tester) async {
    await seApp(tester);
    await tester.drag(
      find.descendant(
        of: find.byType(DockingSheetShell).first,
        matching: find.byType(SheetHandle),
      ),
      const Offset(0, -600),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    final open = planCard(tester);
    expect(open.top, closeTo(667 * (1 - sheetMaxExtent), 0.5));
    final before = restingSize(tester);

    _container(tester)
        .read(plannerControllerProvider.notifier)
        .loadSavedRoute(_route());
    await tester.pumpAndSettle();
    expect(restingSize(tester), greaterThan(before + 0.01));
    expect(planCard(tester), open);
  });

  for (final side in RailSide.values) {
    testWidgets('sideways, rail on the ${side.name}: the sheet comes out from '
        'the rail\'s side as far as the planner\'s card rests, and its '
        'answer fits', (tester) async {
      _railOn(tester, side);
      await _app(tester, _sideways);
      final card = tester.getRect(find.byType(DockingSheetShell));

      await _open(tester);
      final sheet = tester.getRect(_surface);
      expect(sheet.height, closeTo(_sideways.height, 1));
      if (side == RailSide.left) {
        expect(sheet.left, closeTo(0, 1));
        expect(sheet.right, closeTo(card.right, 1));
      } else {
        expect(sheet.right, closeTo(_sideways.width, 1));
        expect(sheet.left, closeTo(card.left, 1));
      }
      // The content reads across, upright.
      final title = tester.getRect(
        _inSheet(find.text(l10n.assistantRouteTitle)),
      );
      expect(title.width, greaterThan(title.height));

      // The field and Ask under it are in view at rest.
      final button = tester.getRect(
        _inSheet(find.widgetWithText(FilledButton, l10n.assistantSend)),
      );
      expect(button.bottom, lessThanOrEqualTo(_sideways.height));
      expect(sheet.contains(button.center), isTrue);

      await _ask(tester, l10n.assistantRouteExampleCheck);
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(
        _inSheet(find.text(l10n.assistantFixAddStop)),
        100,
        scrollable: _inSheet(find.byType(Scrollable)).first,
      );
      await tester.tap(_inSheet(find.text(l10n.assistantFixAddStop)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_inSheet(find.text(l10n.assistantFixApplied)), findsOneWidget);

      await _dismiss(
        tester,
        towards: Offset(side == RailSide.left ? -1 : 1, 0),
      );
    });
  }

  /// The list the answer is in: the sheet's content.
  Finder content() => find
      .ancestor(
        of: _inSheet(find.text(_advice.answer)),
        matching: find.byType(Scrollable),
      )
      .first;

  double contentOffset(WidgetTester tester) =>
      tester.state<ScrollableState>(content()).position.pixels;

  testWidgets('upright, a drag on the content scrolls it at the height the '
      'sheet rests at, and only the handle moves the sheet', (tester) async {
    await _app(tester, _upright);
    await _open(tester);
    await _ask(tester, l10n.assistantRouteExampleCoffee);
    final rest = tester.getRect(_surface);
    final before = contentOffset(tester);

    await tester.drag(content(), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(tester.getRect(_surface), rest);
    expect(contentOffset(tester), greaterThan(before + 100));

    // Down again, past the top: the list stops, the sheet stays.
    await tester.drag(content(), const Offset(0, 800));
    await tester.pumpAndSettle();
    expect(tester.getRect(_surface), rest);
    expect(contentOffset(tester), 0);

    // Pulled past halfway to the top, it snaps all the way open.
    await tester.drag(
      find.descendant(of: _surface, matching: find.byType(SheetHandle)),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(_surface).top,
      closeTo(_upright.height * (1 - sheetMaxExtent), 0.5),
    );
    // The end of the content clears the floating bar.
    await tester.drag(content(), const Offset(0, -2000));
    await tester.pumpAndSettle();
    final last = tester.getRect(_inSheet(find.byType(ActionChip)).last);
    expect(last.bottom, lessThanOrEqualTo(_upright.height - _barInset));
  });

  testWidgets('sideways, a drag on the content scrolls it and leaves the '
      'sheet where it is; the handle moves it', (tester) async {
    _railOn(tester, RailSide.right);
    await _app(tester, _sideways);
    await _open(tester);
    await _ask(tester, l10n.assistantRouteExampleCoffee);
    final rest = tester.getRect(_surface);
    final before = contentOffset(tester);

    await tester.drag(content(), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(tester.getRect(_surface), rest);
    expect(contentOffset(tester), greaterThan(before + 100));

    await tester.drag(
      find.descendant(of: _surface, matching: find.byType(SheetHandle)),
      const Offset(-150, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(_surface).left, lessThan(rest.left - 50));
  });

  for (final sideways in [false, true]) {
    final size = sideways ? _sideways : _upright;
    testWidgets('${sideways ? 'sideways' : 'upright'}: the field and Ask '
        'right under it scroll with the content, the field the content\'s '
        'full width and two to four lines tall; a chip far down the list '
        'fills it and scrolls it and Ask back into view', (tester) async {
      if (sideways) _railOn(tester, RailSide.right);
      await _app(tester, size);
      await _open(tester);
      Rect field() => tester.getRect(_inSheet(find.byType(TextField)));
      double lines() =>
          tester.getSize(_inSheet(find.byType(EditableText))).height;
      Finder list() => find
          .ancestor(
            of: _inSheet(find.byType(TextField)),
            matching: find.byType(Scrollable),
          )
          .first;
      Rect ask() => tester.getRect(
        _inSheet(find.widgetWithText(FilledButton, l10n.assistantSend)),
      );
      // In the list, not pinned under it.
      final viewport = tester.getRect(list());
      expect(viewport.contains(field().center), isTrue);
      // Two lines of the reading size, across the content.
      const line = 16 * 1.4;
      expect(lines(), greaterThanOrEqualTo(2 * line - 1));
      expect(
        field().width,
        greaterThanOrEqualTo((sideways ? 360 : size.width) - 40 - 1),
      );
      // Ask is in the list too, right under the field, and in view at
      // rest: above the floating bar upright.
      expect(
        find.descendant(
          of: list(),
          matching: find.widgetWithText(FilledButton, l10n.assistantSend),
        ),
        findsOneWidget,
      );
      expect(ask().top - field().bottom, inInclusiveRange(0, 16));
      expect(ask().bottom, lessThanOrEqualTo(viewport.bottom));
      if (!sideways) {
        expect(ask().bottom, lessThanOrEqualTo(size.height - _barInset));
      }
      // Nothing is pinned under the list: it reaches the card's end.
      expect(viewport.bottom, closeTo(tester.getRect(_surface).bottom, 1));

      // Four lines, no more.
      await tester.enterText(
        _inSheet(find.byType(TextField)),
        List.filled(12, 'Is this ok for a road bike?').join(' '),
      );
      await tester.pumpAndSettle();
      expect(lines(), greaterThanOrEqualTo(4 * line - 1));
      expect(lines(), lessThan(5 * line));
      await tester.enterText(_inSheet(find.byType(TextField)), '');
      await tester.pumpAndSettle();

      await _ask(tester, l10n.assistantRouteExampleCoffee);
      final chip = _inSheet(
        find.widgetWithText(ActionChip, l10n.assistantRouteExampleRoadBike),
      );
      await tester.scrollUntilVisible(chip, 100, scrollable: content());
      await tester.pumpAndSettle();
      expect(
        field().bottom,
        lessThan(viewport.top),
        reason: 'the field is out of view above the chip',
      );
      expect(
        ask().bottom,
        lessThan(viewport.top),
        reason: 'Ask scrolled away with the field',
      );

      await tester.tap(chip);
      await tester.pump();
      // Scrolled, not jumped.
      await tester.pump(const Duration(milliseconds: 100));
      expect(field().bottom, lessThan(viewport.top + field().height));
      await tester.pumpAndSettle();
      expect(_fieldText(tester), l10n.assistantRouteExampleRoadBike);
      expect(field().top, greaterThanOrEqualTo(viewport.top - 0.5));
      expect(field().bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
      expect(ask().bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
      if (!sideways) {
        expect(ask().bottom, lessThanOrEqualTo(size.height - _barInset));
      }
      expect(lines(), greaterThanOrEqualTo(2 * line - 1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('swiped away and opened again, the sheet shows the same '
      'question, answer and applied fixes; Start over clears them and keeps '
      'the mode', (tester) async {
    final relay = await _app(tester, _upright);
    await _open(tester);
    await _ask(tester, l10n.assistantRouteExampleCoffee);
    await tester.ensureVisible(_inSheet(find.text(l10n.assistantFixAddStop)));
    await tester.tap(_inSheet(find.text(l10n.assistantFixAddStop)));
    await tester.pumpAndSettle();
    await _dismiss(tester);

    await _open(tester);
    expect(_fieldText(tester), l10n.assistantRouteExampleCoffee);
    expect(_inSheet(find.text(_advice.answer)), findsOneWidget);
    expect(_inSheet(find.text(l10n.assistantFixApplied)), findsOneWidget);
    expect(relay.planCalls, hasLength(1));

    await tester.tap(_inSheet(find.text(l10n.assistantStartOver)));
    await tester.pumpAndSettle();
    expect(_fieldText(tester), isEmpty);
    expect(_inSheet(find.text(_advice.answer)), findsNothing);
    expect(_inSheet(find.text(l10n.assistantRouteTitle)), findsOneWidget);
    expect(_inSheet(find.text(l10n.assistantStartOver)), findsNothing);
    // Nothing of it comes back with the next opening.
    await _dismiss(tester);
    await _open(tester);
    expect(_fieldText(tester), isEmpty);
    expect(_inSheet(find.text(_advice.answer)), findsNothing);
  });

  testWidgets('the new route\'s prompt and mode are kept too, and a cleared '
      'plan forgets the answer about it', (tester) async {
    await _app(tester, _upright);
    await _open(tester);
    await _ask(tester, l10n.assistantRouteExampleCoffee);
    // The field was scrolled into view in the card at rest; the modes are
    // above it.
    await tester.ensureVisible(find.text(l10n.assistantModeNew));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.assistantModeNew));
    await tester.pumpAndSettle();
    await tester.enterText(_inSheet(find.byType(TextField)), 'A flat loop');
    await tester.pump();
    await _dismiss(tester);

    await _open(tester);
    expect(_inSheet(find.text(l10n.assistantTitle)), findsOneWidget);
    expect(_fieldText(tester), 'A flat loop');
    // The field is in view at rest; the modes are above it.
    await tester.ensureVisible(find.text(l10n.assistantModeRoute));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.assistantModeRoute));
    await tester.pumpAndSettle();
    expect(_inSheet(find.text(_advice.answer)), findsOneWidget);
    await _dismiss(tester);

    // Another route: the answer about the old one goes, the mode with it
    // as soon as there is no route to ask about.
    _container(tester).read(plannerControllerProvider.notifier).clear();
    await tester.pumpAndSettle();
    _container(tester)
        .read(plannerControllerProvider.notifier)
        .loadSavedRoute(_route());
    await tester.pumpAndSettle();
    await _open(tester);
    await tester.ensureVisible(find.text(l10n.assistantModeRoute));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.assistantModeRoute));
    await tester.pumpAndSettle();
    expect(_inSheet(find.text(_advice.answer)), findsNothing);
    expect(_fieldText(tester), isEmpty);
  });

  testWidgets('over the keyboard the sheet keeps its height and the button '
      'stays in reach, and it rests where it was once the keyboard goes', (
    tester,
  ) async {
    await _app(tester, _upright);
    await _open(tester);
    final rest = tester.getRect(_surface);
    await tester.tap(_inSheet(find.byType(TextField)));
    await tester.pump();

    // The keyboard comes up over a few frames, and goes again.
    for (final inset in [100.0, 200.0, 300.0, 336.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset * 3);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    final up = tester.getRect(_surface);
    expect(up.height, closeTo(rest.height, 1));
    expect(up.bottom, closeTo(_upright.height - 336, 1));
    final button = tester.getRect(
      _inSheet(find.widgetWithText(FilledButton, l10n.assistantSend)),
    );
    expect(button.bottom, lessThanOrEqualTo(_upright.height - 336));

    for (final inset in [300.0, 200.0, 100.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset * 3);
      await tester.pump();
    }
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.getRect(_surface).top, closeTo(rest.top, 1));
  });

  testWidgets('a touch outside the card dismisses the modal, and the '
      'planner\'s card comes back where it was', (tester) async {
    await _app(tester, _upright);
    final card = tester.getRect(find.byType(DockingSheetShell));
    await _open(tester);
    final sheet = tester.getRect(_surface);
    expect(find.byType(BottomSheet), findsOneWidget);

    await tester.tapAt(Offset(_upright.width / 2, sheet.top - 100));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantSheet), findsNothing);
    expect(tester.getRect(find.byType(DockingSheetShell)), card);
    expect(tester.takeException(), isNull);
  });

  for (final side in <RailSide?>[null, RailSide.right]) {
    final size = side == null ? _upright : _sideways;
    final name = side == null ? 'upright' : 'sideways';
    testWidgets('$name: the assistant is a modal over the shell: nothing '
        'under it takes a touch, and back closes it onto the planner as it '
        'was', (tester) async {
      if (side != null) _railOn(tester, side);
      await _app(tester, size);
      final view = tester.renderObject(find.byType(TestMapView));
      final card = tester.getRect(find.byType(DockingSheetShell));

      await _open(tester);
      expect(find.byType(BottomSheet), findsOneWidget);
      final sheet = tester.getRect(_surface);
      if (side == null) {
        // Upright the planner's card is lowered out from behind the modal.
        expect(
          tester.getRect(find.byType(DockingSheetShell)).top,
          greaterThan(card.top + 200),
        );
      }

      // A point clear of the assistant card does not reach the map: the
      // modal's transparent outside surface is there, not the tab below.
      final at = side == null
          ? Offset(size.width / 3, sheet.top - 120)
          : Offset(sheet.left - 150, size.height / 2 + 40);
      expect(
        tester.hitTestOnBinding(at).path.any((e) => e.target == view),
        isFalse,
      );

      // Nor does a point over the planner's card reach that card through
      // the assistant's.
      final overPlanner = switch (side) {
        null => Offset(size.width / 2, card.center.dy),
        RailSide.right => Offset(card.left + 40, size.height / 2),
        RailSide.left => Offset(card.right - 40, size.height / 2),
      };
      final planBox = tester.renderObject(find.byType(DockingSheetShell));
      expect(
        tester
            .hitTestOnBinding(overPlanner)
            .path
            .any((e) => e.target == planBox || _inside(e.target, planBox)),
        isFalse,
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AssistantSheet), findsNothing);
      expect(tester.getRect(find.byType(DockingSheetShell)), card);
      expect(
        Navigator.of(tester.element(find.byType(PlannerScreen))).canPop(),
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });
  }

  /// How far the sheet reaches out from its end of the screen, along its
  /// travel: up from the bottom upright, out from the rail's side sideways.
  double travel(WidgetTester tester, Size size, RailSide? side) {
    final sheet = tester.getRect(_surface);
    return switch (side) {
      null => size.height - sheet.top,
      RailSide.right => size.width - sheet.left,
      RailSide.left => sheet.right,
    };
  }

  for (final side in <RailSide?>[null, RailSide.right, RailSide.left]) {
    final size = side == null ? _upright : _sideways;
    final name = side == null ? 'upright' : 'sideways, rail ${side.name}';
    testWidgets('$name: let go anywhere, the card settles exactly at the '
        'planner card\'s resting or full height, and only a swipe away '
        'closes it', (tester) async {
      if (side != null) _railOn(tester, side);
      await _app(tester, size);
      // The planner's own card, resting.
      final card = tester.getRect(find.byType(DockingSheetShell));
      final planRest = switch (side) {
        null => size.height - card.top,
        RailSide.right => size.width - card.left,
        RailSide.left => card.right,
      };
      await _open(tester);
      await _ask(tester, l10n.assistantRouteExampleCoffee);
      final length = side == null ? size.height : size.width;
      final full = length * sheetMaxExtent;
      final rest = travel(tester, size, side);
      expect(rest, closeTo(planRest, 0.5));
      // Out, along the sheet's travel.
      final out = switch (side) {
        null => const Offset(0, -1),
        RailSide.right => const Offset(-1, 0),
        RailSide.left => const Offset(1, 0),
      };
      final handle = find.descendant(
        of: _surface,
        matching: find.byType(SheetHandle),
      );

      Future<void> expectAtStop(String what, {double? at}) async {
        await tester.pumpAndSettle();
        expect(find.byType(AssistantSheet), findsOneWidget, reason: what);
        final now = travel(tester, size, side);
        if (at != null) {
          expect(now, closeTo(at, 0.5), reason: what);
        } else {
          expect(
            (now - rest).abs() < 0.5 || (now - full).abs() < 0.5,
            isTrue,
            reason: '$what: $now is neither rest $rest nor full $full',
          );
        }
      }

      // Slowly a little way out, a long way out, quickly some way, and
      // back in from wherever it settled.
      await tester.timedDrag(handle, out * 40, const Duration(seconds: 1));
      await expectAtStop('a little out', at: rest);
      await tester.timedDrag(handle, out * 37, const Duration(seconds: 2));
      await expectAtStop('a little out, slowly');
      await tester.drag(handle, out * 230);
      await expectAtStop('far out', at: full);
      await tester.timedDrag(handle, -out * 90, const Duration(seconds: 1));
      await expectAtStop('a little in from the top');
      await tester.drag(handle, out * 400);
      await expectAtStop('all the way out', at: full);
      // Flung in from the top, it stops at rest rather than going away.
      await tester.fling(handle, -out * 200, 1500);
      await expectAtStop('flung in from the top', at: rest);
      // A little in from rest, and let go: back to rest.
      await tester.timedDrag(handle, -out * 50, const Duration(seconds: 1));
      await expectAtStop('a little in from rest', at: rest);

      await _dismiss(tester, towards: -out);
    });
  }

  for (final side in <RailSide?>[null, RailSide.right]) {
    final size = side == null ? _upright : _sideways;
    final name = side == null ? 'upright' : 'sideways';
    testWidgets('$name: the answer arrives marked with the AI\'s sparkle, is '
        'scrolled to the top of what the card shows, and the scrollbar shows '
        'there is more', (tester) async {
      if (side != null) _railOn(tester, side);
      await _app(tester, size);
      await _open(tester);
      // Before the answer the scrollbar is there but not shown.
      final scrollbar = _inSheet(find.byType(Scrollbar));
      expect(scrollbar, findsOneWidget);

      await tester.enterText(
        _inSheet(find.byType(TextField)),
        l10n.assistantRouteExampleCoffee,
      );
      await tester.tap(
        _inSheet(find.widgetWithText(FilledButton, l10n.assistantSend)),
      );
      await tester.pump();
      await tester.pump();
      // Scrolled, not jumped.
      final first = contentOffset(tester);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(contentOffset(tester), greaterThan(first));
      await tester.pumpAndSettle();

      final answer = _inSheet(find.text(_advice.answer));
      final mark = find.ancestor(of: answer, matching: find.byType(AiAnswer));
      expect(mark, findsOneWidget);
      expect(
        find.descendant(of: mark, matching: find.byType(AiSparkle)),
        findsOneWidget,
      );
      final viewport = tester.getRect(content());
      expect(tester.getRect(mark).top, closeTo(viewport.top + 12, 1));
      // The sparkle sits beside the answer's first line, before it.
      final sparkle = tester.getRect(
        find.descendant(of: mark, matching: find.byType(AiSparkle)),
      );
      expect(sparkle.right, lessThan(tester.getRect(answer).left));

      // More below: the scrollbar shows for a moment, then fades.
      final position = tester.state<ScrollableState>(content()).position;
      expect(position.maxScrollExtent, greaterThan(position.pixels));
      expect(tester.widget<Scrollbar>(scrollbar).thumbVisibility, isTrue);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(tester.widget<Scrollbar>(scrollbar).thumbVisibility, isNot(true));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an error that arrives is scrolled into view too', (
    tester,
  ) async {
    final relay = await _app(tester, _upright);
    relay.planFailure = const RelayException(
      RelayError(
        code: RelayErrorCode.rateLimited,
        message: 'too many requests',
        retryAfterS: 90,
      ),
      statusCode: 429,
    );
    await _open(tester);
    await tester.enterText(
      _inSheet(find.byType(TextField)),
      l10n.assistantRouteExampleCoffee,
    );
    await tester.tap(
      _inSheet(find.widgetWithText(FilledButton, l10n.assistantSend)),
    );
    await tester.pumpAndSettle();
    final problem = _inSheet(
      find.textContaining(l10n.assistantRateLimited(90)),
    );
    expect(problem, findsOneWidget);
    final viewport = tester.getRect(
      find.ancestor(of: problem, matching: find.byType(Scrollable)).first,
    );
    final row = tester.getRect(problem);
    expect(row.top, greaterThanOrEqualTo(viewport.top));
    expect(row.bottom, lessThanOrEqualTo(viewport.bottom));
  });

  for (final dark in [false, true]) {
    testWidgets('${dark ? 'dark' : 'light'}: the card\'s top edge is drawn in '
        'the AI\'s colours, whatever the accent', (tester) async {
      await _screen(tester, _upright);
      await pumpRecordingApp(
        tester,
        initialLocation: plannerRoute,
        surfaceSize: _upright,
        expectTextFits: false,
        theme: dark
            ? buildDarkTheme(AccentPreset.berry)
            : buildLightTheme(AccentPreset.berry),
        extraOverrides: [
          relayClientProvider.overrideWithValue(FakeRelayClient()),
        ],
      );
      await tester.pumpAndSettle();
      // The planner's button that opens it has the AI's sparkle.
      expect(
        find.descendant(
          of: find.widgetWithText(LabeledIconButton, l10n.assistantAction),
          matching: find.byType(AiSparkle),
        ),
        findsOneWidget,
      );
      await _open(tester);
      final edge = tester.widget<CustomPaint>(
        find.byKey(assistantSheetEdgeKey),
      );
      final painter = edge.foregroundPainter! as AiEdgePainter;
      expect(painter.gradient.colors, [
        dark ? velorkiAiEndDark : velorkiAiEndLight,
        dark ? velorkiAiMidDark : velorkiAiMidLight,
        dark ? velorkiAiDark : velorkiAiLight,
      ]);
      final theme = Theme.of(tester.element(_surface));
      expect(theme.brightness, dark ? Brightness.dark : Brightness.light);
      expect(painter.gradient.colors, isNot(contains(theme.velorki.accent)));
      // The edge lies along the card's top, inside its rounded corners.
      expect(
        tester.getRect(find.byKey(assistantSheetEdgeKey)).top,
        closeTo(tester.getRect(_surface).top, 0.5),
      );
    });
  }

  for (final side in <RailSide?>[null, RailSide.right, RailSide.left]) {
    final size = side == null ? _upright : _sideways;
    final name = side == null ? 'upright' : 'sideways, rail ${side.name}';
    testWidgets('$name: the AI card slides in as a modal, takes the '
        'touches over the planner\'s card, slides back out, and a swipe '
        'away dismisses it', (tester) async {
      if (side != null) _railOn(tester, side);
      await _app(tester, size);
      final planRect = tester.getRect(find.byType(DockingSheetShell));
      // How far a box reaches out from the sheets' end of the screen.
      double reach(Rect r) => switch (side) {
        null => size.height - r.top,
        RailSide.right => size.width - r.left,
        RailSide.left => r.right,
      };
      final plan = reach(planRect);

      await tester.tap(
        find.widgetWithText(LabeledIconButton, l10n.assistantAction),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // On its way in it is already the modal sheet above the shell.
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(reach(tester.getRect(_surface)), lessThan(plan + 1));
      await tester.pumpAndSettle();
      expect(reach(tester.getRect(_surface)), closeTo(plan, 0.5));
      if (side == null) {
        expect(
          tester.getRect(find.byType(DockingSheetShell)).top,
          greaterThan(planRect.top + 200),
        );
      }

      // A point well inside the assistant card hits it, not the planner's
      // card under it.
      final r = tester.getRect(_surface);
      final point = switch (side) {
        null => Offset(r.center.dx, r.top + 40),
        RailSide.right => Offset(r.left + 40, r.center.dy),
        RailSide.left => Offset(r.right - 40, r.center.dy),
      };
      final surface = tester.renderObject(_surface);
      final planBox = tester.renderObject(find.byType(DockingSheetShell));
      final path = tester.hitTestOnBinding(point).path;
      expect(
        path.any((e) => e.target == surface || _inside(e.target, surface)),
        isTrue,
      );
      expect(
        path.any((e) => e.target == planBox || _inside(e.target, planBox)),
        isFalse,
      );

      // Back slides it away and hands the shell's sheet back its place.
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byType(AssistantSheet), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byType(AssistantSheet), findsNothing);
      expect(tester.getRect(find.byType(DockingSheetShell)), planRect);

      // A swipe away by the handle closes it too.
      await _open(tester);
      final inward = switch (side) {
        null => const Offset(0, 1),
        RailSide.right => const Offset(1, 0),
        RailSide.left => const Offset(-1, 0),
      };
      await _dismiss(tester, towards: inward);
      expect(tester.getRect(find.byType(DockingSheetShell)), planRect);
      expect(tester.takeException(), isNull);
    });
  }

  for (final side in <RailSide?>[null, RailSide.right]) {
    final size = side == null ? _upright : _sideways;
    final name = side == null ? 'upright' : 'sideways';
    for (final at in ['rest', 'between', 'full']) {
      testWidgets('$name, the planner\'s card at $at: the AI card opens over '
          'all of it, at one of its own stops, and closing brings the '
          'planner\'s card back where it was', (tester) async {
        if (side != null) _railOn(tester, side);
        await _app(tester, size);
        // How far a box reaches out from the sheets' end of the screen.
        double reach(Rect r) => switch (side) {
          null => size.height - r.top,
          RailSide.right => size.width - r.left,
          RailSide.left => r.right,
        };
        final planSheet = tester.widget<DraggableScrollableSheet>(
          find.descendant(
            of: find.byType(PlannerScreen),
            matching: find.byType(DraggableScrollableSheet),
          ),
        );
        final plan = planSheet.controller!;
        final rest = plan.size;
        final length = side == null ? size.height : size.width;
        if (at != 'rest') {
          plan.jumpTo(
            at == 'full' ? sheetMaxExtent : (rest + sheetMaxExtent) / 2,
          );
          await tester.pumpAndSettle();
        }
        final planRect = tester.getRect(find.byType(DockingSheetShell));

        await _open(tester);
        final ai = reach(tester.getRect(_surface));
        // Never a strip of the planner's card above the AI's.
        expect(ai, greaterThanOrEqualTo(reach(planRect) - 0.5));
        // At one of its stops: rest, as the planner's card rests, or full.
        expect(
          ai,
          closeTo(at == 'rest' ? rest * length : sheetMaxExtent * length, 0.5),
        );
        if (side == null) {
          // Upright the modal lowers the planner's card out from behind it.
          expect(
            tester.getRect(find.byType(DockingSheetShell)).top,
            greaterThan(planRect.top + 100),
          );
        } else {
          expect(tester.getRect(find.byType(DockingSheetShell)), planRect);
        }
        // Nothing beyond the AI card's leading edge reaches the shell: the
        // modal's outside surface takes the touch, whether the map or the
        // planner's card is there underneath.
        final beyond = switch (side) {
          null => Offset(size.width / 3, size.height - ai - 4),
          RailSide.right => Offset(size.width - ai - 4, size.height / 2 + 40),
          RailSide.left => Offset(ai + 4, size.height / 2 + 40),
        };
        final path = tester.hitTestOnBinding(beyond).path;
        final view = tester.renderObject(find.byType(TestMapView));
        final card = tester.renderObject(find.byType(DockingSheetShell));
        expect(
          path.any((e) => e.target == card || _inside(e.target, card)),
          isFalse,
        );
        expect(path.any((e) => e.target == view), isFalse);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AssistantSheet), findsNothing);
        expect(tester.getRect(find.byType(DockingSheetShell)), planRect);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
