import '../../../core/plus/plus_gate.dart';
import '../../subscription/application/offered_plus_features.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../../app/router.dart';
import '../../../app/theme.dart';
import '../../../core/db/tables/routes.dart' show RouteSource;
import '../../../l10n/generated/app_localizations.dart';
import '../../assistant/application/assistant_sheet_memory.dart';
import '../../assistant/application/route_advice_controller.dart';
import '../../assistant/domain/intent_resolver.dart';
import '../../assistant/presentation/assistant_layer.dart';
import '../../integrations/common/data/relay_client_provider.dart';
import '../../map/application/area_download_hint.dart';
import '../../map/application/cycle_map_binding.dart';
import '../../map/application/locate_on_open.dart';
import '../../map/application/map_stops_controller.dart';
import '../../map/application/route_cursor.dart';
import '../../map/domain/visible_map.dart';
import '../../map/presentation/stops_download_chip.dart';
import '../../map/presentation/weather_time_row.dart';
import '../../map/data/map_preferences.dart';
import '../../map/domain/map_controller.dart';
import '../../map/presentation/device_position_request.dart';
import '../../map/presentation/first_start_location.dart';
import '../../map/presentation/map_chrome.dart';
import '../../map/presentation/map_controls.dart'
    show mapControlButtonSize, mapControlsColumnHeight;
import '../../map/presentation/visible_map_padding.dart';
import '../../map/presentation/shared_map_host.dart';
import '../../offline/application/area_download_activity.dart';
import '../../offline/presentation/area_update_chip.dart';
import '../../offline/presentation/download_visible_area.dart';
import '../../routing_tiles/presentation/missing_tiles_banner.dart';
import '../../search/domain/search_result.dart';
import '../../search/presentation/place_card.dart';
import '../../search/presentation/search_field.dart';
import '../../settings/data/units.dart';
import '../../recording/application/recording_controller.dart';
import '../../recording/application/ride_start_request.dart';
import '../../recording/domain/follow_choice.dart';
import '../../shared/application/active_tab.dart';
import '../../shared/application/covering_sheets.dart';
import '../../shared/application/nav_bar_docking.dart';
import '../../../app/shell_layout.dart';
import '../../shared/presentation/adaptive_docking_sheet.dart';
import '../../shared/presentation/docking_sheet.dart';
import '../../shared/presentation/metric_chart.dart' show DistanceWindow;
import '../../shared/presentation/stat_tile.dart';
import '../../shared/presentation/tab_chrome_slide.dart';
import '../../smart_loop/application/smart_loop_controller.dart';
import '../../smart_loop/presentation/smart_loop_sheet.dart';
import '../application/incoming_place.dart';
import '../application/planner_controller.dart';
import '../application/planner_map_binding.dart';
import '../data/route_repository.dart';
import '../data/routing_backend_provider.dart';
import '../domain/elevation_profile.dart';
import '../domain/planner_state.dart';
import '../domain/route_waypoints.dart' show projectOnTrack;
import '../domain/routing_options.dart';
import 'avoided_stretches_chip.dart';
import 'first_action_cue.dart';
import 'original_route_chip.dart';
import 'profile_chip_row.dart';
import 'route_format.dart';
import 'save_route_dialog.dart';
import 'surface_section.dart';
import 'surface_stats_bar.dart';
import 'waypoint_edit_sheet.dart';
import '../../weather/application/route_weather_controller.dart';
import '../../weather/application/route_colouring.dart';
import '../../weather/application/free_route_weather.dart';
import '../../weather/application/route_overlay.dart';
import '../../weather/presentation/route_colour_choice.dart';
import '../../weather/presentation/route_weather_section.dart';
import '../../weather/presentation/weather_time_hint_dialog.dart';
import '../../shared/presentation/error_text.dart';
import '../../shared/presentation/wide_panel.dart';

/// The Plan tab: the search and profile controls at the top and the route
/// details in a draggable sheet at the bottom, over the map the shell
/// paints under the Plan and Record tabs.

class PlannerScreen extends ConsumerStatefulWidget {
  /// Creates the planner.
  const PlannerScreen({super.key});

  @override
  ConsumerState<PlannerScreen> createState() => _PlannerScreenState();
}

class _PlannerScreenState extends ConsumerState<PlannerScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  /// The shared map, while it can be driven.
  MapController? _map;

  /// The cursor the profile and the weather strip share, and the rider
  /// badge it puts on the route.
  final RouteCursor _cursor = RouteCursor();

  /// The stretch of the route the profile and the weather strip are zoomed
  /// to, kept here beside the cursor: the sheet's body is built afresh when
  /// the sheet changes height, and the zoom must outlive that.
  final ValueNotifier<(RouteResult?, DistanceWindow?)> _chartWindow =
      ValueNotifier<(RouteResult?, DistanceWindow?)>((null, null));

  /// The binding of the plan to [_map]; kept while the tab is away, so the
  /// plan's history is not lost between a leave and a return.
  PlannerMapBinding? _binding;

  /// Whether this tab's layers and handlers are on the shared map right now.
  bool _drawing = false;

  /// Whether a draw is on its way, from the microtask it waits for.
  bool _drawPending = false;

  /// The theme's colours the route's colouring was last drawn with
  /// ([routeColourThemeKey]).
  Object? _colourTheme;

  /// The place whose card is open: pinned on the map until the card closes.
  SearchResult? _shownPlace;

  /// The chrome over the map (search field, chips),
  /// measured after each layout so the map's control column starts below
  /// it whatever the rows above happen to need.
  final GlobalKey _chromeKey = GlobalKey();
  double _chromeHeight = 8 + 56 + 10 + 44;

  /// Upright, the rows of the chrome that run the full width, over the
  /// column's side: the search field and the profile chips. The chips and
  /// hints under them keep clear of the column, so it stands beside them
  /// rather than below, and does not move as they come and go.
  final GlobalKey _acrossKey = GlobalKey();
  double _acrossHeight = 8 + 56 + 10 + 44;

  void _measureChrome() {
    final height = _chromeKey.currentContext?.size?.height;
    final across = _acrossKey.currentContext?.size?.height;
    if ((height == null || (height - _chromeHeight).abs() < 0.5) &&
        (across == null || (across - _acrossHeight).abs() < 0.5)) {
      return;
    }
    setState(() {
      if (height != null) _chromeHeight = height;
      if (across != null) _acrossHeight = across;
    });
  }

  /// The air between the things in the row at the top sideways.
  static const double _rowGap = 8;

  /// The chrome on a phone turned sideways: one row at the top of the map,
  /// the shell's controls beside the docked sheet, then [search], with the
  /// profile menu at its end, running on to the far edge; under the row,
  /// beside the resting sheet, the rows [below] that come and go.
  ///
  /// At rest the sheet lies over the controls, which the rider reaches by
  /// docking it. The search is what stays in reach: as wide as the strip
  /// the resting sheet leaves, menu and all, and narrower only where the
  /// docked row would not have room for the controls beside it.
  Widget _sidewaysChrome(
    BuildContext context, {
    required Widget search,
    required List<Widget> below,
  }) {
    final layout = ShellLayout.of(context);
    final media = MediaQuery.of(context);
    final left = layout.side == RailSide.left;
    final width = media.size.width;
    // The row reaches past the far edge's safe area, which the rows under
    // it keep to.
    const far = sidewaysTopRowFarEdge;
    final farSafe =
        (left ? media.viewPadding.right : media.viewPadding.left) +
        sidewaysTopRowGap;
    final controls = ref.watch(mapControlsRowWidthProvider);
    // From the rail's edge: the docked sheet, the shell's controls, air.
    final near =
        sidewaysTopRowStart(media, layout) +
        (controls > 0 ? controls + _rowGap : 0);
    final besideRest =
        sidewaysSheetCover(media, layout, docked: false) + sidewaysTopRowGap;
    final searchWidth = math.min(width - besideRest, width - near) - far;
    return Padding(
      padding: EdgeInsets.only(
        top: media.padding.top + sidewaysTopRowTop,
        left: left ? near : far,
        right: left ? far : near,
      ),
      child: Column(
        key: _chromeKey,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Held at the far edge.
          Align(
            alignment: left ? Alignment.centerRight : Alignment.centerLeft,
            child: SizedBox(width: math.max(0, searchWidth), child: search),
          ),
          Padding(
            padding: EdgeInsets.only(
              left: math.max(0, left ? besideRest - near : farSafe - far),
              right: math.max(0, left ? farSafe - far : besideRest - near),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: below,
            ),
          ),
        ],
      ),
    );
  }

  final DraggableScrollableController _sheet = DraggableScrollableController();

  /// The search field's key: it keeps its text and focus across a turn of
  /// the phone, which moves it to another row.
  final GlobalKey _searchKey = GlobalKey();
  // Where the sheet was before the search field took it out of the way, or
  // null while the search has not: its size among the stops it had then. A
  // size is a share of the screen's length, which a turn of the phone
  // changes: a sheet that was at rest comes back to rest, one that was
  // docked comes back docked, wherever that is now.
  //
  // Kept for as long as the field has focus, not only while the keyboard
  // is up: the keyboard can go and come back without the field letting go
  // (iOS puts it away for a turn of the phone and brings it back after),
  // and the sheet then comes back, in the end, to where the rider left it,
  // not to wherever it was when the keyboard came back.
  (double, SheetStops)? _sheetBeforeSearch;
  // Whether the sheet is parked under the keyboard now.
  bool _sheetParked = false;
  // The sheet's collapsed and resting sizes, as computed by the last build.
  double _collapsedSheetSize = 0.1;
  double _restingSheetSize = 0.48;

  /// How much of the sheet, in dp from its top edge, the resting sheet
  /// keeps in view upright: down to the time control under Save, measured
  /// once a route has shown it ([_measureRestingContent]); 0 before. It
  /// only grows, so the sheet does not move up and down with the variants
  /// or the route coming and going.
  double _restingContentDp = 0;

  /// Where the time control under Save is built, measured for
  /// [_restingContentDp]. (Not a global key: one here tripped the
  /// semantics' geometry while the AI's card was over the sheet.)
  BuildContext? _restingEnd;

  /// The air left between the time control and the bar at rest.
  static const double _restingAirDp = 8;

  /// The air a wide window's card at rest leaves under the map's controls.
  static const double _controlsAirDp = 12;

  /// The most of the screen the resting sheet grows to for the time
  /// control, so the map keeps some room on a short screen.
  static const double _maxRestingSheetSize = 0.7;

  /// Measures where the time control under Save ends in the sheet, and
  /// grows the resting sheet to show it where it does not: a sheet at rest
  /// rises to the new resting size there and then, once, so nothing later
  /// (the AI's card, a tab change) moves it there by the way. A sheet the
  /// rider has left elsewhere stays.
  void _measureRestingContent() {
    final end = _restingEnd;
    if (end == null || !end.mounted) return;
    final box = end.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    // No control (no route's weather): nothing more to show.
    if (box.size.height <= 0) return;
    final scrollable = Scrollable.maybeOf(end);
    final viewport = scrollable?.context.findRenderObject();
    if (scrollable == null || viewport is! RenderBox) return;
    // Its bottom in the list's content, wherever the list is scrolled.
    final bottom =
        box.localToGlobal(Offset(0, box.size.height), ancestor: viewport).dy +
        scrollable.position.pixels;
    final dp = sheetHandleDp + bottom + _restingAirDp;
    if (dp <= _restingContentDp + 0.5) return;
    final before = _restingSheetSize;
    setState(() => _restingContentDp = dp);
    // After the build that gives the sheet its new resting size.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_sheet.isAttached) return;
      final target = _restingSheetSize;
      if ((target - before).abs() < 0.001) return;
      if ((_sheet.size - before).abs() >= 0.005) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _sheet.jumpTo(target);
        return;
      }
      unawaited(
        _sheet.animateTo(
          target,
          duration: tabSheetSettleDuration,
          curve: tabChromeSlideCurve,
        ),
      );
    });
  }

  /// How far the sheet opens.
  static const double _maxSheetSize = sheetMaxExtent;

  SheetStops get _sheetStops => SheetStops(
    collapsed: _collapsedSheetSize,
    resting: _restingSheetSize,
    max: _maxSheetSize,
  );

  /// The sheet's snap points, kept as one instance for as long as the
  /// resting size holds. DraggableScrollableSheet compares the list by
  /// identity and snaps to the nearest point after every rebuild it sees a
  /// new one, which cancels a drag or a rise in flight; this screen rebuilds
  /// on every tab change and chrome measurement.
  List<double> _snapSizes = const [];

  List<double> _snapSizesFor(double resting) {
    if (_snapSizes.length != 1 || _snapSizes.first != resting) {
      _snapSizes = <double>[resting];
    }
    return _snapSizes;
  }

  /// Whether this is the tab on screen.
  bool _active = true;

  /// What the shell's control column was last told about this tab.
  MapChromeData? _chromeData;

  /// Tells the shell's column what this tab wants of it, after the frame.
  void _shareChrome(MapChromeData data) {
    if (data == _chromeData) return;
    _chromeData = data;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _active && _chromeData == data) {
        ref.read(activeMapChromeProvider.notifier).set(data);
      }
    });
  }

  /// The sheet's extent, while this is the tab on screen, for the tab that
  /// comes next.
  void _onSheetExtent(double extent) {
    if (_active) ref.read(tabHandoverProvider.notifier).setSheetExtent(extent);
    // The stops follow what the sheet leaves of the map.
    _stops.visibleAreaChanged();
  }

  /// What covers this tab's map: its chrome, the column, and the sheet at
  /// its resting height. A searched place and a route that arrives whole
  /// both bring the sheet to rest, so they aim for the map above that
  /// rather than above wherever the sheet was a moment before.
  ///
  /// Asked for by work that finishes after an await; a screen that has gone
  /// in the meantime has no context to measure, and nothing left to fit.
  EdgeInsets _visiblePadding() => mounted
      ? visibleMapPadding(
          context,
          chromeTop: _ownControlsTop,
          // Upright, this tab's own resting height, which may be more than
          // the shared one; sideways the sheet's cover as the layout says.
          sheetExtent: ShellLayout.of(context).sideRail
              ? null
              : _restingSheetSize,
        )
      : EdgeInsets.zero;

  /// Where the map's control column rests under this tab's chrome. The
  /// column itself is one shared, animated value ([mapControlsTopProvider]):
  /// this tab sends it there when it comes on screen and when its chrome
  /// changes while it is.
  double _ownControlsTop = defaultMapControlsTop;

  /// This tab is coming on screen: the column glides from wherever it is
  /// to its place under this tab's chrome.
  void _takeOverControls() =>
      ref.read(mapControlsTopProvider).glide(to: _ownControlsTop);

  /// This tab has just come on screen: the sheet starts where the last
  /// tab's was and settles where this one's is, so the two tabs read as
  /// one screen re-arranging; and a sheet below its resting height (docked
  /// in the bar, say) rises to it, undocking the bar as it goes. A sheet
  /// already at rest, or pulled higher by the rider, stays.
  void _takeOverSheet() {
    if (!_sheet.isAttached) return;
    final current = _sheet.size;
    final from = ref.read(tabHandoverProvider).sheetExtent ?? current;
    if ((from - current).abs() >= 0.005) _sheet.jumpTo(from);
    final target = math.max(current, _restingSheetSize);
    if ((target - from).abs() < 0.005) return;
    unawaited(
      _sheet.animateTo(
        target,
        duration: tabSheetSettleDuration,
        curve: tabChromeSlideCurve,
      ),
    );
  }

  /// Whether the sheet was last reported to the bar as docked in it.
  bool _docked = false;
  late final NavBarDocking _docking = ref.read(navBarDockingProvider.notifier);

  void _reportDocked(bool docked) {
    if (docked == _docked) return;
    _docked = docked;
    _docking.setDocked(plannerRoute, docked);
  }

  @override
  void initState() {
    super.initState();
    // The keyboard's going is what brings the sheet back; the window does
    // not rebuild this screen by itself, so metrics changes are listened for.
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    _active = ref.read(activeTabProvider) == plannerRoute;
    _map = ref.read(sharedMapControllerProvider);
    _stops = MapStopsController(
      find: ref.read(mapStopsFinderProvider),
      coverage: ref.read(mapStopsCoverageProvider),
      // What the sheet leaves of the map now, pulled up or down, not at
      // its resting height.
      visibleShare: () => mounted
          ? visibleShareOf(
              visibleMapPadding(
                context,
                chromeTop: _ownControlsTop,
                sheetExtent: _sheet.isAttached ? _sheet.size : null,
              ),
              MediaQuery.sizeOf(context),
            )
          : null,
    )..onStopTapped = _onStopTapped;
    _areaHint = AreaDownloadHint(ref.read(mapStopsCoverageProvider));
    _updateMapUse();
    _cuePending = ref.read(plannerControllerProvider).isEmpty;
    _tryCue();
  }

  /// The empty sheet's hint at how to start ([FirstActionCue]).
  late final FirstActionCue _cue = FirstActionCue(vsync: this);

  /// Whether the empty state has appeared and its cue has neither run nor
  /// been given up for this appearance.
  bool _cuePending = false;

  /// Runs the cue for the empty state now, if it is waiting and nothing is
  /// in its way. It waits while the tab is away and while the first
  /// start's question for the location is still to come, and runs when
  /// they are done; anything else over the tab (a page, a dialog, a sheet)
  /// gives it up for this appearance.
  /// How long the first start's location dialog takes to leave.
  static const Duration _cueAfterDialog = Duration(milliseconds: 400);

  void _tryCue() {
    if (!_cuePending || !mounted) return;
    if (!ref.read(firstActionCueEnabledProvider)) {
      _cuePending = false;
      return;
    }
    if (!_active || ref.read(firstStartLocationAskProvider)) return;
    _cuePending = false;
    if (_covered()) return;
    _cue.play(withChip: _chipShown, again: _cueAgain);
    _chipCued = _chipShown;
  }

  /// Whether the not-downloaded chip is over the map, as last built: the
  /// cue pulses it too.
  bool _chipShown = false;

  /// Whether the chip has had its pulse in this appearance of the empty
  /// state, in a run or alone.
  bool _chipCued = false;

  /// The chip has just come over the map, after the frame that shows it:
  /// the cue under way, or waiting to play again, takes it in once per
  /// appearance of the empty state ([FirstActionCue.chipAppeared]). A cue
  /// stopped by a touch or never started does not.
  void _onChipShown() {
    if (!mounted ||
        !_chipShown ||
        _chipCued ||
        !_active ||
        !ref.read(firstActionCueEnabledProvider) ||
        !ref.read(plannerControllerProvider).isEmpty ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    if (_cue.chipAppeared()) _chipCued = true;
  }

  /// Plays the cue once more after the rider has left the screen alone
  /// since it ended, if the empty state is still there and nothing is in
  /// its way; this run asks for no other after it.
  void _cueAgain() {
    if (!mounted ||
        !ref.read(firstActionCueEnabledProvider) ||
        !ref.read(plannerControllerProvider).isEmpty ||
        !_active ||
        ref.read(firstStartLocationAskProvider) ||
        MediaQuery.disableAnimationsOf(context) ||
        _covered()) {
      return;
    }
    _cue.play(withChip: _chipShown);
  }

  /// Whether a navigator around this tab has anything over it.
  bool _covered() {
    var navigator = context.findAncestorStateOfType<NavigatorState>();
    while (navigator != null) {
      if (navigator.canPop()) return true;
      navigator = navigator.context.findAncestorStateOfType<NavigatorState>();
    }
    return false;
  }

  /// Where the cue's ring spreads from: the middle of the map this tab
  /// leaves visible, in the window, the point a camera move aims for.
  Offset _cueRingCentre() {
    // The map's size, as [visibleMapPadding] measures it: upright this
    // screen's, which is the window's; sideways and in a wide window the
    // window's, beside the rail or the column.
    final layout = ShellLayout.of(context);
    final window = layout.sideRail || layout.widePanel
        ? MediaQueryData.fromView(View.of(context)).size
        : MediaQuery.sizeOf(context);
    final padding = _visiblePadding();
    final visible = padding.deflateSize(window);
    return Offset(
      padding.left + visible.width / 2,
      padding.top + visible.height / 2,
    );
  }

  /// Whether the map is over an area that is not downloaded, whatever
  /// layers are on.
  late final AreaDownloadHint _areaHint;

  /// The stops in the area on screen or along the plan, from the Layers
  /// sheet.
  late final MapStopsController _stops;

  /// The plan's line the stops along it were last asked about, and the
  /// route it is the line of: one list per route, so the stops are not
  /// asked for again on every build.
  RouteResult? _stopsRoute;
  List<LatLng> _stopsLine = const <LatLng>[];

  /// A stop tapped on the map: its card, the map kept at its zoom, since
  /// the rider is looking at the stop already.
  void _onStopTapped(SearchResult stop) {
    if (_endSearchForMapTap()) return;
    unawaited(_openPlace(stop));
  }

  /// Whether the search was under way when the last finger went down,
  /// anywhere on the screen.
  bool _searchActiveAtDown = false;

  /// Every pointer that goes down, before anything acts on it: the field
  /// may let go of the focus for that very touch, and the map's tap comes
  /// later, once the map knows it was a tap.
  void _onPointer(PointerEvent event) {
    if (event is! PointerDownEvent) return;
    _searchActiveAtDown = _searchActive;
  }

  /// Whether the search field has the focus or its results are open.
  bool get _searchActive {
    final search = _searchKey.currentState;
    return search is SearchFieldState && search.active;
  }

  /// A tap or a press on the map while the search is under way only ends
  /// the search: the field lets go, the keyboard and the results go, and
  /// the sheet comes back. The next one sets a point as always. Answers
  /// whether the tap was taken for that.
  bool _endSearchForMapTap() {
    final wasActive = _searchActiveAtDown;
    _searchActiveAtDown = false;
    if (!wasActive && !_searchActive) return false;
    final search = _searchKey.currentState;
    if (search is SearchFieldState) search.dismiss();
    return true;
  }

  bool _searchFocused = false;
  bool _keyboardUp = false;

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    // Only the keyboard's coming and going matter, not every metrics change:
    // the first one arrives before the keyboard has any height, and would
    // otherwise undo the parking straight away.
    final up = View.of(context).viewInsets.bottom > 0;
    if (up == _keyboardUp) return;
    _keyboardUp = up;
    if (!up) {
      _restoreSheet();
    } else if (_searchFocused) {
      // The keyboard came back to a field that never lost focus (dismissed
      // with the back gesture, tapped again).
      _parkSheet();
    }
  }

  /// The search field is about to open the keyboard: the sheet drops to its
  /// handle first, so it sits under the keyboard instead of peeking over it.
  /// When the field gives focus up with no keyboard in the way, it comes
  /// back at once; otherwise the keyboard's going brings it back.
  void _onSearchFocus(bool focused) {
    _searchFocused = focused;
    if (focused) {
      _parkSheet();
    } else if (!_keyboardUp) {
      _restoreSheet();
    }
  }

  void _parkSheet() {
    if (!_sheet.isAttached) return;
    _sheetBeforeSearch ??= (_sheet.size, _sheetStops);
    _sheetParked = true;
    unawaited(
      _sheet.animateTo(
        _collapsedSheetSize,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      ),
    );
  }

  /// Brings the sheet back to where it was before the search, and forgets
  /// that place once the field has let go.
  void _restoreSheet() {
    final before = _sheetBeforeSearch;
    if (before == null) return;
    if (!_searchFocused) _sheetBeforeSearch = null;
    // Back already, the keyboard gone before the field let go: the rider
    // may have moved it since.
    if (!_sheetParked) return;
    _sheetParked = false;
    // After the frame: the keyboard may go with a turn of the phone, and
    // the stops are the new ones only once this screen has been built for
    // it.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || !_sheet.isAttached) return;
        // The keyboard came back in the meantime.
        if (_keyboardUp && _searchFocused) return;
        // A sheet opened over the tab meanwhile (the card of the place
        // picked) holds the sheet down, and brings it back here itself.
        if (ref.read(coveringSheetsProvider) > 0) return;
        final (extent, stops) = before;
        unawaited(
          _sheet.animateTo(
            mapSheetExtent(extent, from: stops, to: _sheetStops),
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          ),
        );
      })
      ..ensureVisualUpdate();
  }

  /// Where the sheet comes back to after a sheet opened over the tab: where
  /// it is, or where the search took it from while it is parked for one.
  double _sheetReturnExtent() {
    final before = _sheetBeforeSearch;
    if (_sheetParked && before != null) {
      final (extent, stops) = before;
      return mapSheetExtent(extent, from: stops, to: _sheetStops);
    }
    return _sheet.size;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _binding?.detach();
    _cursor.dispose();
    _chartWindow.dispose();
    _stops.dispose();
    _areaHint.dispose();
    _sheet.dispose();
    _cue.dispose();
    if (_docked) {
      // Deferred: the tree is locked while a widget goes, and the shell
      // would rebuild for this.
      final docking = _docking;
      scheduleMicrotask(() => docking.setDocked(plannerRoute, false));
    }
    super.dispose();
  }

  /// A tapped marker on the route: one sheet for the point's name, kind and
  /// note, its place in the order, the switch to the side of the route, and
  /// Remove. Swaps are applied while the sheet is open; the rest when it
  /// closes with Done, and only what changed.
  Future<void> _editWaypoint(int index) async {
    final state = ref.read(plannerControllerProvider);
    if (index < 0 || index >= state.waypoints.length) return;
    final point = state.waypoints[index];
    final planner = ref.read(plannerControllerProvider.notifier);
    final initial = WaypointDetails(
      name: point.name,
      poiKind: point.poiKind,
      note: point.note,
      turn: point.turn,
    );
    final result = await _showPointSheet(
      index: index,
      count: state.waypoints.length,
      initial: initial,
      onSwap: planner.swapWaypoint,
    );
    if (!mounted || result == null) return;
    switch (result) {
      case WaypointEditRemove(:final index):
        planner.removeWaypoint(index);
      case WaypointEditDone(:final index, :final details):
        if (details == initial) return;
        if (!details.sameDetailsAs(initial)) {
          planner.setWaypointDetails(
            index,
            name: details.name,
            poiKind: details.poiKind,
            note: details.note,
            turn: details.turn,
          );
        }
        // The details are on the point before it moves, so the place that
        // stays beside the route carries what the rider just typed.
        if (details.beside) planner.movePointBeside(index);
    }
  }

  /// A tapped place beside the route: the same sheet, opened on its side of
  /// the switch. Flipping it back routes the ride through the place.
  Future<void> _editPoi(int index) async {
    final state = ref.read(plannerControllerProvider);
    if (index < 0 || index >= state.pois.length) return;
    final poi = state.pois[index];
    final planner = ref.read(plannerControllerProvider.notifier);
    final initial = WaypointDetails(
      name: poi.name.isEmpty ? null : poi.name,
      poiKind: poi.kind,
      note: poi.description,
      beside: true,
    );
    final result = await _showPointSheet(
      index: index,
      count: state.pois.length,
      initial: initial,
      onSwap: (_, _) {},
    );
    if (!mounted || result == null) return;
    switch (result) {
      case WaypointEditRemove(:final index):
        planner.removePoi(index);
      case WaypointEditDone(:final index, :final details):
        if (details == initial) return;
        if (!details.sameDetailsAs(initial)) {
          planner.setPoiDetails(
            index,
            name: details.name,
            poiKind: details.poiKind,
            note: details.note,
          );
        }
        if (!details.beside) planner.movePointOnRoute(index);
    }
  }

  /// The map held down: the sheet for a new place there, on the beside
  /// side of the switch. Flipped to the route before Done, the point is
  /// routed through instead.
  Future<void> _addPoiAt(LatLng pos) async {
    final planner = ref.read(plannerControllerProvider.notifier);
    final result = await _showPointSheet(
      index: 0,
      count: 0,
      initial: const WaypointDetails(beside: true),
      onSwap: (_, _) {},
    );
    if (!mounted || result is! WaypointEditDone) return;
    final details = result.details;
    planner.addPoi(
      pos,
      name: details.name,
      kind: details.poiKind,
      note: details.note,
    );
    if (details.beside) return;
    planner.movePointOnRoute(
      ref.read(plannerControllerProvider).pois.length - 1,
    );
  }

  Future<WaypointEditResult?> _showPointSheet({
    required int index,
    required int count,
    required WaypointDetails initial,
    required void Function(int index, int offset) onSwap,
  }) => coverTabSheet(
    context,
    () => showModalBottomSheet<WaypointEditResult>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => ScrolledUnderLine(
        child: WaypointEditSheet(
          index: index,
          count: count,
          initial: initial,
          onSwap: onSwap,
        ),
      ),
    ),
  );

  /// The shared map came, went, or was replaced after a style reload: the
  /// binding to the old one is worthless, and a new map is bare.
  void _onMapChanged(MapController? map) {
    if (identical(map, _map)) return;
    _binding?.detach();
    _binding = null;
    _stops.detach(clear: false);
    _areaHint.detach();
    _drawing = false;
    _cursor.map = null;
    _map = map;
    _updateMapUse();
  }

  /// Puts this tab's layers and handlers on the shared map while it is the
  /// tab on screen, and takes them off when it is not: the other tabs draw
  /// their own on the same map, and only one tab's belong there at a time.
  ///
  /// The clear is immediate and the draw waits a microtask, so the tab that
  /// leaves has cleared before the tab that arrives draws, whichever of the
  /// two hears of the change first.
  void _updateMapUse() {
    final map = _map;
    final wanted = _active && map != null;
    if (!wanted) {
      if (!_drawing) return;
      _drawing = false;
      _cursor.map = null;
      _stops.detach();
      _areaHint.detach();
      final binding = _binding;
      if (binding == null) return;
      binding.detach();
      unawaited(binding.clear());
      unawaited(binding.map.setSearchPin(null));
      return;
    }
    if (_drawing || _drawPending) return;
    _drawPending = true;
    scheduleMicrotask(_drawOnMap);
  }

  void _drawOnMap() {
    _drawPending = false;
    final map = _map;
    if (!mounted || !_active || map == null || _drawing) return;
    _drawing = true;
    var binding = _binding;
    if (binding == null || !identical(binding.map, map)) {
      binding = PlannerMapBinding(
        map: map,
        planner: ref.read(plannerControllerProvider.notifier),
        // A route that arrives whole (Open in planner) is fitted into the
        // map between this tab's chrome and its sheet.
        fitPadding: _visiblePadding,
      );
      binding.takesTap = _endSearchForMapTap;
      binding.onWaypointTap = (index) {
        unawaited(_editWaypoint(index));
      };
      binding.onPoiTap = (index) {
        unawaited(_editPoi(index));
      };
      binding.onLongPress = (pos) {
        unawaited(_addPoiAt(pos));
      };
      // What the assistant was asked to show about the route.
      binding.shownPlace = () =>
          switch (ref.read(routeAdviceControllerProvider).shown) {
            null => null,
            final place => shownPoi(place),
          };
      // What the route is coloured by: its gradient, its surface, or the
      // wind or the rain on it, as the rider chose.
      binding.routeColours = () => mounted
          ? routeColourLinesOf(
              ref.read(routeColouringProvider(plannerWeatherRoute)),
              Theme.of(context),
            )
          : RouteColourLines.none;
      _binding = binding;
    }
    binding.attach();
    unawaited(binding.sync(ref.read(plannerControllerProvider)));
    _cursor.map = map;
    _stops.attach(map);
    _areaHint.attach(map);
    // A place whose card is open is still pinned.
    final place = _shownPlace;
    if (place != null) {
      unawaited(map.setSearchPin(place.position, label: _placeLabel(place)));
    }
    // A place another app sent while the map was not up yet.
    _takeIncomingPlace();
  }

  /// Shows a place another app sent ([incomingPlaceProvider]) once this tab
  /// is on screen and can: one with coordinates goes the way a tapped
  /// search result goes, an address or a name into the search field as
  /// typed, and a link only a browser can open gets a short message.
  void _takeIncomingPlace() {
    final place = ref.read(incomingPlaceProvider);
    // One card at a time: the next place waits for this one to close.
    if (place == null || !mounted || !_active || _shownPlace != null) return;
    final search = _searchKey.currentState;
    if (search is! SearchFieldState) return;
    final link = place.link;
    final position = link.position;
    final query = link.query;
    if (position != null) {
      // The pin and the camera need the map; on a cold start it comes later,
      // and the draw that follows it brings the place back here.
      if (_map == null || !_drawing) return;
      ref.read(incomingPlaceProvider.notifier).taken(place);
      // The place is where the rider asked the map to go, as surely as a
      // hand on it: the move to the rider's position that an opening of the
      // app starts (a cold start through this very link) must not take the
      // map back once its fix comes in.
      ref.read(locateOnOpenProvider).touched();
      search.select(
        SearchResult(
          name:
              link.name ??
              '${position.lat.toStringAsFixed(5)}, '
                  '${position.lon.toStringAsFixed(5)}',
          position: position,
        ),
      );
    } else if (query != null) {
      ref.read(incomingPlaceProvider.notifier).taken(place);
      search.searchFor(query);
    } else {
      ref.read(incomingPlaceProvider.notifier).taken(place);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).placeLinkNeedsBrowser),
        ),
      );
    }
  }

  /// A place picked in the search (or sent by another app, which goes the
  /// same way): its card, the map zoomed in on it.
  void _onPlaceSelected(SearchResult result) {
    // The search ended with the pick, not for a tap on the map.
    _searchActiveAtDown = false;
    unawaited(_openPlace(result, fromSearch: true, zoom: 13));
  }

  /// What the pin on the map says: the place's name, or what it is.
  String _placeLabel(SearchResult place) => place.name.isNotEmpty
      ? place.name
      : searchResultTitle(AppLocalizations.of(context), place);

  /// What the plan can do with a picked place: start from it or ride to it
  /// while it is empty, end at it once it has a start, and with a route
  /// also take it in on the way.
  List<PlaceAction> _placeActions(PlannerState state) =>
      switch (state.waypoints.length) {
        0 => const [PlaceAction.routeHere, PlaceAction.startHere],
        1 => const [PlaceAction.destination],
        _ => const [PlaceAction.addStop, PlaceAction.destination],
      };

  /// The card of a picked [place]: pinned on the map and brought into view
  /// above the card (at [zoom], or the map's own) while it is open, and
  /// what the rider chose done once it closes. Closed without a choice, it
  /// leaves the plan as it was; one picked in the search also empties the
  /// field.
  Future<void> _openPlace(
    SearchResult place, {
    bool fromSearch = false,
    double? zoom,
  }) async {
    if (!mounted || _shownPlace != null) return;
    final state = ref.read(plannerControllerProvider);
    final route = state.result;
    final offRouteM = route != null && route.geometry.length >= 2
        ? projectOnTrack(route.positions, place.position).distanceM
        : null;
    _shownPlace = place;
    unawaited(_map?.setSearchPin(place.position, label: _placeLabel(place)));
    var moved = false;
    final action = await showPlaceCard(
      context,
      place: place,
      actions: _placeActions(state),
      offRouteM: offRouteM,
      onCover: (cover) {
        if (moved || !mounted) return;
        moved = true;
        unawaited(
          _map?.moveTo(
            place.position,
            zoom: zoom,
            padding: _paddingAbove(cover),
          ),
        );
      },
    );
    _shownPlace = null;
    if (!mounted) return;
    unawaited(_map?.setSearchPin(null));
    final planner = ref.read(plannerControllerProvider.notifier);
    switch (action) {
      case null:
        final search = _searchKey.currentState;
        if (fromSearch && search is SearchFieldState) search.clear();
      case PlaceAction.routeHere:
        await _rideFromPosition(place);
      case PlaceAction.startHere || PlaceAction.destination:
        planner.addWaypoint(place.position, name: place.name);
      case PlaceAction.addStop:
        planner.addWaypointAlongRoute(place.position, name: place.name);
    }
    // A place another app sent meanwhile is taken now.
    if (mounted) setState(() {});
  }

  /// The padding that keeps a place in the map between this tab's chrome
  /// and a card covering [cover] of the screen's bottom.
  EdgeInsets _paddingAbove(double cover) {
    final base = _visiblePadding();
    // In a wide window the card is in the column beside the map.
    if (ShellLayout.of(context).widePanel) return base;
    final height = MediaQuery.sizeOf(context).height;
    // Some map is left between the two, however tall the card.
    final bottom = math.max(0.0, math.min(cover + 24, height - base.top - 48));
    return base.copyWith(bottom: bottom);
  }

  /// Closes the not-downloaded chip for [area], the one it speaks of, with
  /// every other not-downloaded chip over it; they come back over another
  /// area that is not downloaded.
  void _closeAreaHint(TileName? area) {
    if (area == null) return;
    ref.read(areaHintDismissalsProvider.notifier).dismiss(area);
  }

  /// Downloads the area on screen where it is, on the map: what the
  /// not-downloaded chips ask for.
  void _downloadArea() {
    _searchActiveAtDown = false;
    unawaited(downloadVisibleArea(context, ref, _map));
  }

  void _cancelAreaDownload() {
    unawaited(cancelVisibleAreaDownload(context, ref));
  }

  /// [place] is the destination; the ride starts where the rider is right
  /// now.
  Future<void> _rideFromPosition(SearchResult place) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    // Asks for the permission if it has never been asked, like the locate
    // button does. Not read from the auto-dispose position stream: a single
    // read would spin it up and tear it down before the first fix.
    final start = await requestDevicePosition(context, ref);
    if (!mounted) return;
    if (start == null) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.plannerPositionUnavailable)),
      );
      return;
    }
    final planner = ref.read(plannerControllerProvider.notifier);
    planner.addWaypoint(start);
    planner.addWaypoint(place.position, name: place.name);
  }

  Future<void> _loadAlternatives() async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = AppLocalizations.of(context);
    final ok = await ref
        .read(plannerControllerProvider.notifier)
        .loadAlternatives();
    if (!mounted || ok) return;
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.plannerAlternativesFailed)),
    );
  }

  /// Opens the loop sheet, handing it the planner's map for the map-centre
  /// fallback start. A loop the sheet made, closed or re-routed is fitted
  /// into the visible map once the sheet is gone: the start may have been
  /// off screen, and the sheet itself covered most of the map until now.
  ///
  /// With [returnWhenDone], for a search the assistant started, the sheet
  /// closes by itself once that search is done; answers whether it did.
  Future<bool> _smartLoop({bool returnWhenDone = false}) async {
    final before = ref.read(plannerControllerProvider).result;
    final done = await showSmartLoopSheet(
      context,
      map: _map,
      chromeTop: _ownControlsTop,
      returnWhenDone: returnWhenDone,
    );
    if (!mounted) return false;
    final result = ref.read(plannerControllerProvider).result;
    if (result != null && !identical(result, before)) _fitRoute(result);
    return done;
  }

  /// Fits [result] into the map between this tab's chrome and its sheet.
  void _fitRoute(RouteResult result) {
    final positions = result.positions;
    if (positions.isEmpty) return;
    unawaited(
      _map?.fitBounds(
        BoundingBox.fromPoints(positions),
        padding: _visiblePadding(),
      ),
    );
  }

  /// Whether the AI's card is up, in its layer over the app: the plan's
  /// card is lowered under it, and is back where it was when the AI's card
  /// goes.
  bool _assistantOpen = false;

  /// Opens the assistant over the app, the bar included.
  ///
  /// A rider known to be without Plus gets the card all the same, to look
  /// around in, with Subscribe where Ask would be.
  Future<void> _ask() => _openAssistant();

  Future<void> _openAssistant() async {
    if (_assistantOpen || !mounted) return;
    // Over a plan's card pulled up past its rest the AI's card opens all
    // the way, its next stop, so that none of the plan's card shows above
    // it; otherwise at the plan's card's resting height.
    final full = _sheet.isAttached && _sheet.size > _restingSheetSize + 0.005;
    setState(() => _assistantOpen = true);
    // Not docked: the AI's card is up.
    _reportDocked(false);
    _onSheetExtent(full ? _maxSheetSize : _restingSheetSize);
    // The plan's card goes down out from behind the AI's card, as behind
    // any sheet over the tab: pulled up, it would show above the AI's card
    // once that one is let down to rest. It comes back where it was.
    final intent = await coverTabSheet(
      context,
      () => showAssistantLayer(
        context,
        map: _map,
        chromeTop: _ownControlsTop,
        openFull: full,
        onExtent: (extent) {
          if (mounted) _onSheetExtent(extent);
        },
      ),
      // Sideways it comes out over the plan's card too, from the rail.
      sideways: true,
    );
    _assistantClosed(intent);
  }

  /// The assistant's card has gone: the plan's card is back as it was, and
  /// whatever the assistant produced is shown.
  ///
  /// A loop with no place to ride past is running as a loop search, so the
  /// loop sheet opens on it and the card comes back once it is done. Anything
  /// else — a loop through places, a point-to-point route — is on the map.
  void _assistantClosed(ResolvedIntent? intent) {
    if (!_assistantOpen || !mounted) return;
    setState(() => _assistantOpen = false);
    if (_sheet.isAttached) _onSheetExtent(_sheet.size);
    if (intent == null) return;
    if (intent is LoopIntent && intent.via.isEmpty) {
      unawaited(_loopForAssistant(intent));
      return;
    }
    if (intent is LoopIntent || intent is RouteIntent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).assistantRouteHandedOver),
        ),
      );
    }
  }

  /// Shows the loop search the assistant started for [intent] and, once it
  /// is done, brings the assistant back: asking about the loop when one is
  /// on the map, saying so when none was found. A rider who closed the loop
  /// sheet or took the search over meanwhile is left where they are.
  Future<void> _loopForAssistant(LoopIntent intent) async {
    // The card goes as the intent is ready, a moment before the search it
    // starts is under way.
    await Future<void>.value();
    if (!mounted) return;
    final running = ref.read(smartLoopControllerProvider).running;
    // Done before the sheet could open: nothing to watch.
    final done = running ? await _smartLoop(returnWhenDone: true) : true;
    if (!mounted || !done || _assistantOpen) return;
    final planner = ref.read(plannerControllerProvider);
    final loop = ref.read(smartLoopControllerProvider);
    final found = loop.current != null && canAskAboutRoute(planner);
    if (!running && planner.result != null) _fitRoute(planner.result!);
    ref.read(assistantSheetMemoryProvider)
      ..loop = LoopHandover(
        intent: intent,
        found: found,
        ends: found ? planEnds(planner) : null,
      )
      ..mode = found ? AssistantMode.thisRoute : AssistantMode.newRoute;
    unawaited(_openAssistant());
  }

  /// Goes to the Record tab to ride the plan: the ride follows it and the
  /// Record tab's own Start ride flow runs. The plan is left as it is. A ride
  /// already under way is not started again, and its route is not changed:
  /// the Record tab offers no such choice mid-ride either.
  void _ride() {
    if (!ref.read(recordingControllerProvider).isRecording) {
      ref.read(recordingControllerProvider.notifier).choose(FollowChoice.plan);
      ref.read(rideStartRequestProvider.notifier).raise();
    }
    ref.read(activeTabProvider.notifier).show(recordingRoute);
    GoRouter.of(context).go(recordingRoute);
  }

  Future<void> _save() async {
    final state = ref.read(plannerControllerProvider);
    final route = state.result;
    if (route == null) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final name = await showSaveRouteDialog(
      context,
      initialName:
          state.savedRouteName ??
          l10n.plannerDefaultRouteName(formatDate(l10n, DateTime.now())),
    );
    if (name == null || !mounted) return;
    final saved = await ref
        .read(routeRepositoryProvider)
        .savePlannedRoute(
          name: name,
          route: route,
          waypoints: state.waypoints,
          pois: state.pois,
          options: state.options,
          id: state.savedRouteId,
          // A route edited from a Strava route stays Strava's, even when
          // the row it came from is gone by now.
          source: state.savedRouteSource == RouteSource.strava
              ? RouteSource.strava
              : RouteSource.planned,
          surfaceStats: state.surfaceStats,
          original: state.original,
        );
    ref
        .read(plannerControllerProvider.notifier)
        .markSaved(saved.id, saved.name);
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(content: Text(l10n.plannerRouteSaved)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(plannerControllerProvider);
    // Only a real reason not to route is shown: nothing while on-device
    // routing starts.
    final routing = ref.watch(routingAvailabilityProvider);
    final routingNotice =
        routing == RoutingAvailability.failed ||
        routing == RoutingAvailability.noData;

    ref.listen(sharedMapControllerProvider, (_, next) => _onMapChanged(next));
    // A place another app sent: taken after this frame, when the search
    // field and the tab's state are settled.
    if (ref.watch(incomingPlaceProvider) != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeIncomingPlace());
    }
    ref.listen(routeAdviceControllerProvider.select((s) => s.shown), (_, _) {
      if (_drawing) {
        unawaited(_binding?.sync(ref.read(plannerControllerProvider)));
      }
    });
    // What the route on the map is coloured by changed: the choice, the
    // route or its weather.
    ref.listen(routeColouringProvider(plannerWeatherRoute), (_, _) {
      if (_drawing) unawaited(_binding?.syncColours());
    });
    // Or the theme's colours it is drawn in: the accent, light or dark.
    final colourTheme = routeColourThemeKey(Theme.of(context));
    if (colourTheme != _colourTheme) {
      final redraw = _colourTheme != null;
      _colourTheme = colourTheme;
      if (redraw) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _drawing) unawaited(_binding?.syncColours());
        });
      }
    }
    ref.listen(plannerControllerProvider, (previous, next) {
      // The cue goes with the first point. It does not come back when the
      // plan is empty again (Clear, Undo to the start): a rider who has
      // planned knows how; it plays once per app start.
      if (!next.isEmpty) {
        _cuePending = false;
        _cue.stop();
      }
      // Only while this tab's layers are on the map; a plan that changes
      // while the tab is away is drawn whole when it comes back.
      if (_drawing) unawaited(_binding?.sync(next));
      final error = next.error;
      if (error == null || error == previous?.error || !mounted) return;
      if (error == noRoutingBackendError) return;
      // Missing tiles are shown as a banner with a download action in the
      // sheet; a snack bar the rider cannot act on would only be in the way.
      if (next.missingTiles.isNotEmpty) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.plannerRoutingFailed(errorText(l10n, error))),
        ),
      );
      ref.read(plannerControllerProvider.notifier).clearError();
    });

    // Upright the sheet rises over the screen's height and the bar covers
    // its end; sideways it is the same sheet turned, coming out from the
    // rail's side over the screen's width.
    final geometry = SheetGeometry.of(context);
    final bottomInset = geometry.endInset;
    // Collapsed, only the handle strip is left beside the floating
    // navigation bar, which the padding already covers under `extendBody`:
    // the sheet is docked in the bar, the map is free, and one pull brings
    // the plan back.
    final collapsedSheetSize = geometry.collapsed;
    _collapsedSheetSize = collapsedSheetSize;
    final dockedRange = geometry.dockedRange;
    // One resting height whatever the sheet holds, shared with the Record
    // tab: room for the variant chips is always there. Upright, where that
    // leaves the time control under Save out of view, as on a short
    // screen, as much more as it takes to show it.
    final grownSheetSize = geometry.sideways || _restingContentDp <= 0
        ? geometry.resting
        : math.max(
            geometry.resting,
            math.min(
              geometry.fraction(_restingContentDp),
              _maxRestingSheetSize,
            ),
          );
    // Upright, the column stands under the rows that run over its side,
    // beside the chips under them; the banner saying routing cannot work
    // runs the full width too, and the column goes under it. Sideways the
    // controls are a row of their own at the top.
    _ownControlsTop =
        (geometry.sideways || routingNotice ? _chromeHeight : _acrossHeight) +
        12;
    // In a wide window the card at rest stays clear of the whole control
    // column under the chrome: in a short one (a foldable's inner screen
    // on its side) the card grown for the time control reached over it.
    // A phone keeps its sheet over the column's end, as it always had.
    final restingSheetSize = geometry.layout.widePanel
        ? math.min(
            grownSheetSize,
            geometry.restingBelow(
              MediaQuery.viewPaddingOf(context).top +
                  _ownControlsTop +
                  mapControlsColumnHeight(context) +
                  _controlsAirDp,
            ),
          )
        : grownSheetSize;
    _restingSheetSize = restingSheetSize;
    final hasVariants = state.alternatives.length > 1;
    final hasRoute = state.result != null;
    if (hasRoute && !geometry.sideways) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _measureRestingContent();
      });
    }

    // The tab on screen: the chrome over the map slides in when it is this
    // one, the plan goes on the map, and the map's control column and the
    // sheet pick up where the last tab left them.
    final active = ref.watch(activeTabProvider) == plannerRoute;
    _active = active;
    ref.listen(activeTabProvider, (previous, next) {
      if (next == plannerRoute && previous != plannerRoute) {
        _active = true;
        _updateMapUse();
        _takeOverControls();
        _takeOverSheet();
        _tryCue();
      } else if (previous == plannerRoute && next != plannerRoute) {
        _active = false;
        _cue.stop();
        _updateMapUse();
        // The next tab tells the column its own wants; this one tells it
        // again, from scratch, when it comes back.
        _chromeData = null;
        // The bar is square only while a docked strip is on top: the next
        // tab's sheet says so for itself from here on.
        _reportDocked(false);
      }
    });
    if (active) {
      _shareChrome(const MapChromeData(stopsOffer: MapStopsOffer.plan));
    }
    final stopsWanted = ref.watch(mapStopsPreferencesProvider);
    // Along the whole plan, from its start, when there is one and the rider
    // wants them so; else in the area on screen.
    final planned = state.result;
    if (!identical(planned, _stopsRoute)) {
      _stopsRoute = planned;
      _stopsLine = planned?.positions ?? const <LatLng>[];
    }
    final stopsAlong = stopsWanted.alongRoute && _stopsLine.length >= 2;
    _stops.update(
      shown: stopsWanted.shown,
      kinds: stopsWanted.kinds,
      // A plan has no id: each route worked out is a new one.
      routeKey: stopsAlong ? 'plan:${identityHashCode(planned)}' : null,
      routeLine: stopsAlong ? _stopsLine : const <LatLng>[],
      reachM: double.infinity,
    );
    final sideways = ShellLayout.of(context).sideRail;
    // A wide window's narrow column, and a short wide window, take the
    // compact top a phone turned sideways has: the profiles as a menu at
    // the search's end.
    final compactColumn = wideCompactTopOf(context);
    // Whether the chips below the search run beside the map's control
    // column: upright, on a phone and in a wide window's column; sideways
    // the controls are in the row at the top.
    final underColumn = !sideways;
    // In a wide window whose column stands on the left the controls stand
    // at the left edge, and the chips keep clear of them there.
    final controlsAtLeft = wideMapControlsAtLeft(
      context,
      ShellLayout.of(context),
    );
    final besideControls = underColumn ? mapControlButtonSize + 14 : 0.0;
    final controlsTop = ref.read(mapControlsTopProvider);
    if (active && (controlsTop.target - _ownControlsTop).abs() >= 0.5) {
      // A change of this tab's own chrome, on screen: the column glides,
      // after the frame, since the shell listens to it and may not be told
      // during a build. The first tab of the launch takes its place without
      // a glide.
      final own = _ownControlsTop;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_active) return;
        if (controlsTop.everMoved) {
          controlsTop.glide(to: own);
        } else {
          controlsTop.jump(own);
        }
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _measureChrome();
    });

    final setProfile = ref.read(plannerControllerProvider.notifier).setProfile;
    // Keyed, so a search under way survives the phone turning, which moves
    // the field from its own row into the row with the controls. Sideways
    // the profile menu is at its end, where upright the chips are a row.
    ref.listen(firstStartLocationAskProvider, (_, asking) {
      // The question is answered as its dialog starts to close, and a
      // dialog on its way out still counts as covering the tab: after it
      // has gone.
      if (!asking) {
        unawaited(Future<void>.delayed(_cueAfterDialog, _tryCue));
      }
    });
    final search = FirstActionCuePulse(
      child: SearchField(
        key: _searchKey,
        onSelected: _onPlaceSelected,
        onFocusChanged: _onSearchFocus,
        bias: () => _map?.center,
        onDownloadArea: _downloadArea,
        trailing: sideways || compactColumn
            ? ({required compact}) => ProfileDropdown(
                selected: state.options.profile,
                onSelected: setProfile,
                compact: compact,
              )
            : null,
      ),
    );

    final cycleMapMissing = ref.watch(sharedCycleMapMissingAreaProvider);
    final areaDownload = ref.watch(areaDownloadActivityProvider);
    // The areas whose not-downloaded chips the rider closed this session.
    final dismissedAreas = ref.watch(areaHintDismissalsProvider);
    // What the chrome shows under its first rows, now and then.
    final below = <Widget>[
      // The area is not downloaded: said for the stops or the cycle map
      // where those are on, for the area where neither is. Closed over an area, none of
      // them shows there again this session.
      ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[_stops, _areaHint]),
        builder: (context, _) {
          final l10n = AppLocalizations.of(context);
          final stopsMissing = _stops.missingArea;
          final Widget? chip =
              stopsMissing != null && !dismissedAreas.contains(stopsMissing)
              ? StopsDownloadChip(
                  onDownload: _downloadArea,
                  downloading: areaDownload != null,
                  progress: areaDownload?.fraction,
                  onCancel: _cancelAreaDownload,
                  onClose: () => _closeAreaHint(stopsMissing),
                )
              : cycleMapMissing != null &&
                    !dismissedAreas.contains(cycleMapMissing)
              ? StopsDownloadChip(
                  onDownload: _downloadArea,
                  downloading: areaDownload != null,
                  progress: areaDownload?.fraction,
                  onCancel: _cancelAreaDownload,
                  message: l10n.mapCycleMapNotDownloaded,
                  onClose: () => _closeAreaHint(cycleMapMissing),
                )
              : _areaHint.shownDespite(dismissedAreas)
              ? StopsDownloadChip(
                  onDownload: _downloadArea,
                  downloading: areaDownload != null,
                  progress: areaDownload?.fraction,
                  onCancel: _cancelAreaDownload,
                  message: l10n.searchAreaNotDownloaded,
                  onClose: () => _closeAreaHint(_areaHint.missingArea),
                )
              : null;
          final shown = chip != null;
          if (shown && !_chipShown) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _onChipShown());
          }
          _chipShown = shown;
          return chip == null
              // Nothing missing here: the area may still have changed data.
              ? AreaUpdateChip(
                  controller: _map,
                  padding: EdgeInsetsDirectional.only(
                    top: 10,
                    start: controlsAtLeft ? besideControls : 0,
                    end: controlsAtLeft ? 0 : besideControls,
                  ),
                )
              : Padding(
                  // Clear of the map's control column at the side: a long
                  // message wraps rather than run over its top button.
                  // Sideways the controls are in the row at the top, so the
                  // chip has the width beside the sheet; kept clear of a
                  // column that is not there it was a column of words.
                  padding: EdgeInsetsDirectional.only(
                    top: 10,
                    start: controlsAtLeft ? besideControls : 0,
                    end: controlsAtLeft ? 0 : besideControls,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FirstActionCueChipPulse(child: chip),
                  ),
                );
        },
      ),
      // Shown with the faint line of the file's route,
      // and gone with it.
      if (state.differsFromOriginal)
        Padding(
          // Clear of the control column, as the chip above.
          padding: EdgeInsetsDirectional.only(
            top: 10,
            start: controlsAtLeft ? besideControls : 0,
            end: controlsAtLeft ? 0 : besideControls,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: OriginalRouteChip(
              onRestore: ref
                  .read(plannerControllerProvider.notifier)
                  .restoreOriginal,
            ),
          ),
        ),
      // Shown with the dashed lines of the stretches the router keeps off.
      if (state.avoid.isNotEmpty)
        Padding(
          // Clear of the control column, as the chip above.
          padding: EdgeInsetsDirectional.only(
            top: 10,
            start: controlsAtLeft ? besideControls : 0,
            end: controlsAtLeft ? 0 : besideControls,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: AvoidedStretchesChip(
              count: state.avoid.length,
              onClear: ref
                  .read(plannerControllerProvider.notifier)
                  .clearAvoided,
            ),
          ),
        ),
      // The clouds' time, and a weather layer that did not answer: clear
      // of the control column, as the chips above.
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: WeatherMapHints(
          padding: EdgeInsetsDirectional.only(
            top: 10,
            start: controlsAtLeft ? besideControls : 0,
            end: controlsAtLeft ? 0 : besideControls,
          ),
        ),
      ),
      if (routingNotice)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _RoutingUnavailableBanner(
            failed: routing == RoutingAvailability.failed,
          ),
        ),
    ];

    // Not a Scaffold: a Scaffold's material absorbs every touch, and a tap
    // that lands on nothing of this screen has to fall through to the
    // shell's map. A transparent material is what the buttons need and
    // lets the touch pass; the shell's scaffold shows the snack bars and
    // keeps the screen its full height under the keyboard.
    return FirstActionCueScope(
      cue: _cue,
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox.expand(
          child: Stack(
            children: [
              // Lays out as nothing: the ring is drawn over the whole window.
              FirstActionCueRing(centre: _cueRingCentre),
              TabChromeSlide(
                active: active,
                child: sideways
                    ? _sidewaysChrome(context, search: search, below: below)
                    : SafeArea(
                        bottom: false,
                        child: Padding(
                          // In a wide window flush with the column's edge,
                          // as the controls and the card are.
                          padding: wideChromeMargin(
                            context,
                            const EdgeInsets.fromLTRB(12, 8, 12, 0),
                          ),
                          child: Column(
                            key: _chromeKey,
                            // Only as tall as its rows, so its height is the
                            // chrome's.
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Column(
                                key: _acrossKey,
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  search,
                                  // In a compact column the profiles are the
                                  // menu at the search's end, as sideways.
                                  if (!compactColumn) ...[
                                    const SizedBox(height: 10),
                                    ProfileChipRow(
                                      glass: true,
                                      selected: state.options.profile,
                                      onSelected: setProfile,
                                    ),
                                  ],
                                ],
                              ),
                              ...below,
                            ],
                          ),
                        ),
                      ),
              ),
              // Where it is, as it is, while the AI's card is over it, but
              // neither touched nor read out meanwhile: nothing of it is moved
              // or pressed from under that card, and the map around them stays
              // the map.
              IgnorePointer(
                ignoring: _assistantOpen,
                child: ExcludeSemantics(
                  excluding: _assistantOpen,
                  child: AdaptiveDockingSheet(
                    controller: _sheet,
                    // Enough for the headline, the toolbar and Save above the
                    // floating navigation bar on a 20:9 phone. The shared
                    // resting size, not the one grown for the time control:
                    // an untouched sheet given a new initial size jumps to it
                    // at its next build, whatever that build is for. The
                    // growth moves the sheet itself ([_measureRestingContent]).
                    initialExtent: geometry.resting,
                    collapsedExtent: collapsedSheetSize,
                    maxExtent: _maxSheetSize,
                    // One resting height, not one per state: with two in the list
                    // a pull down from the top settled on the higher one and a pull
                    // up from the handle on the lower one, a chip row apart.
                    snapSizes: _snapSizesFor(restingSheetSize),
                    gripDp: sheetGripWithTitleDp,
                    dockedRange: dockedRange,
                    docks: true,
                    dockedBottomInset: bottomInset,
                    onDocked: _reportDocked,
                    // Down out from behind a sheet opened over the tab, and
                    // back where it was, or, parked under the keyboard for a
                    // search, where the search took it from.
                    collapseWhenCovered: active,
                    coveredReturnExtent: _sheetReturnExtent,
                    // Under the AI's card, the map is fitted to that card.
                    onExtent: (extent) {
                      if (!_assistantOpen) _onSheetExtent(extent);
                    },
                    // Its own scrolling, at any height of the sheet; the
                    // sheet moves by its handle.
                    child: Builder(
                      // Looked up from inside the shell, which hands the controller down.
                      builder: (context) => ListView(
                        controller: SheetContentScroll.maybeOf(context),
                        padding: EdgeInsets.fromLTRB(
                          20,
                          0,
                          20,
                          MediaQuery.paddingOf(context).bottom + 24,
                        ),
                        children: [
                          _SheetHeader(state: state),
                          // The time control, while the rain or the wind is
                          // on, right under the hint without a route; with one
                          // under Save, where it is the route's departure,
                          // always shown, and the colours and the weather the
                          // sheet shows follow it. In view at the resting
                          // height either way.
                          if (!hasRoute) const _PlannerTimeRow(),
                          const SizedBox(height: 14),
                          // The variants right under the figures, where the sheet
                          // grows to show them; then the actions, so Loop and Save
                          // are visible at the sheet's resting height.
                          if (hasVariants) ...[
                            _AlternativeChips(state: state),
                            const SizedBox(height: 12),
                          ],
                          _PlannerActions(
                            state: state,
                            onAlternatives: _loadAlternatives,
                            onSmartLoop: _smartLoop,
                            onAsk: _ask,
                            onSave: _save,
                            onRide: _ride,
                          ),
                          if (hasRoute)
                            Builder(
                              builder: (context) {
                                _restingEnd = context;
                                return const _PlannerTimeRow();
                              },
                            ),
                          const SizedBox(height: 16),
                          _SheetBody(
                            state: state,
                            cursor: _cursor,
                            window: _chartWindow,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Routing cannot work here: on-device routing could not start ([failed]),
/// or the build has no map data to route on and no server.
class _RoutingUnavailableBanner extends StatelessWidget {
  const _RoutingUnavailableBanner({required this.failed});

  final bool failed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(
              failed ? Icons.error_outline : Icons.map_outlined,
              color: theme.colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                failed
                    ? l10n.plannerRoutingCouldNotStart
                    : l10n.plannerNoRoutingData,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The first row of the sheet: the headline figures when there is a route,
/// the hint or the progress when there is not.
class _SheetHeader extends ConsumerWidget {
  const _SheetHeader({required this.state});

  final PlannerState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final units = ref.watch(unitSystemProvider);

    if (state.isEmpty) {
      return FirstActionCueHeadline(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.plannerEmptyState, style: theme.textTheme.headlineSmall),
            const SizedBox(height: 6),
            Text(
              l10n.plannerEmptyStateDetail,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      );
    }
    if (!state.isRoutable) {
      return Text(l10n.plannerOnePointHint, style: theme.textTheme.titleMedium);
    }
    final route = state.result;
    if (route == null) {
      final missing = state.missingTiles;
      if (missing.isNotEmpty) return MissingTilesBanner(tiles: missing);
      final failure = state.route.error;
      if (failure != null) {
        return Row(
          children: [
            Icon(Icons.error_outline, color: theme.colorScheme.error),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                l10n.plannerRoutingFailed(errorText(l10n, failure)),
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        );
      }
      return Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          // The sheet's content is as narrow as 320 sideways.
          Flexible(
            child: Text(
              l10n.plannerRouting,
              style: theme.textTheme.titleMedium,
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StatRow(
          children: [
            StatTile(
              label: l10n.statDistance,
              value: formatDistance(l10n, units, route.lengthM),
              emphasize: true,
            ),
            StatTile(
              label: l10n.statAscent,
              value: formatHeight(l10n, units, route.ascentM),
            ),
            StatTile(
              label: l10n.statDescent,
              value: formatHeight(l10n, units, route.descentM),
            ),
            StatTile(
              label: l10n.statDuration,
              value: formatDuration(l10n, state.estimatedTime ?? Duration.zero),
            ),
          ],
        ),
        if (state.isRouting)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: LinearProgressIndicator(minHeight: 3),
          ),
      ],
    );
  }
}

/// Everything under the actions and the time control: the route's colours,
/// the profile, the surfaces and the weather.
///
/// The profile and the weather strip run along the same distance and share
/// one zoom window and one cursor, which puts the rider badge on the route.
class _SheetBody extends StatefulWidget {
  const _SheetBody({
    required this.state,
    required this.cursor,
    required this.window,
  });

  final PlannerState state;

  /// The charts' cursor and the rider badge on the map.
  final RouteCursor cursor;

  /// The zoom of the profile and the strip, and the route it is of.
  final ValueNotifier<(RouteResult?, DistanceWindow?)> window;

  @override
  State<_SheetBody> createState() => _SheetBodyState();
}

class _SheetBodyState extends State<_SheetBody> {
  @override
  void initState() {
    super.initState();
    widget.window.addListener(_rebuild);
  }

  @override
  void didUpdateWidget(_SheetBody old) {
    super.didUpdateWidget(old);
    if (old.window == widget.window) return;
    old.window.removeListener(_rebuild);
    widget.window.addListener(_rebuild);
  }

  @override
  void dispose() {
    widget.window.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() => setState(() {});

  /// The stretch of the route the profile and the strip are zoomed to, in
  /// metres; `null` for all of it. Another route starts from the whole.
  DistanceWindow? get _window {
    final (route, window) = widget.window.value;
    return identical(route, widget.state.result) ? window : null;
  }

  void _setWindow(DistanceWindow? window) {
    if (window == _window) return;
    widget.window.value = (widget.state.result, window);
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final route = state.result;
    widget.cursor.setLine(route, () => route!.positions);
    // A round trip comes with its start alone and is still a route: the
    // plan drops its route when the waypoints go under two by hand.
    if (route == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // What the route on the map is coloured by, and the profile under
        // it coloured alike.
        const RouteColourControls(route: plannerWeatherRoute),
        const SizedBox(height: 12),
        RouteElevationProfile(
          route: plannerWeatherRoute,
          samples: elevationProfile(route.geometry),
          window: _window,
          onWindow: _setWindow,
          cursor: widget.cursor,
        ),
        const SizedBox(height: 20),
        // A route the router did not draw all of has its line matched
        // against the routing tiles; until that is done, the section says
        // what is in the way rather than showing part of the route.
        if (state.surfaceStats == null && state.matchedSurface != null)
          SurfaceSection(
            surface: state.matchedSurface!,
            hideWithoutRouting: false,
          )
        else
          SurfaceStatsBar(stats: state.surfaceStats),
        // The weather on the way; it brings its own space above it, and
        // takes none when there is nothing to show.
        RouteWeatherSection(
          window: _window,
          onWindow: _setWindow,
          cursor: widget.cursor,
        ),
      ],
    );
  }
}

class _AlternativeChips extends ConsumerWidget {
  const _AlternativeChips({required this.state});

  final PlannerState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).velorki;
    // One row, whatever the language: the chips share the width, and a label
    // that does not fit is set a little smaller rather than pushing a chip onto
    // a second row under the others.
    final count = state.alternatives.length;
    return Row(
      children: [
        for (var i = 0; i < count; i++)
          Expanded(
            child: Padding(
              padding: EdgeInsetsDirectional.only(end: i == count - 1 ? 0 : 8),
              child: ChoiceChip(
                // The dot is the colour the line has on the map.
                avatar: CircleAvatar(
                  radius: 6,
                  // Same formula as the map: alternative i wears colour i.
                  backgroundColor: i == 0
                      ? colors.routeMain
                      : colors.routeAlternatives[i %
                            colors.routeAlternatives.length],
                ),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    i == 0
                        ? l10n.plannerMainRoute
                        : l10n.plannerAlternativeIndex(i),
                    maxLines: 1,
                    softWrap: false,
                  ),
                ),
                selected: i == state.options.alternativeIdx,
                onSelected: (_) => ref
                    .read(plannerControllerProvider.notifier)
                    .setAlternative(i),
              ),
            ),
          ),
      ],
    );
  }
}

class _PlannerActions extends ConsumerWidget {
  const _PlannerActions({
    required this.state,
    required this.onAlternatives,
    required this.onSmartLoop,
    required this.onAsk,
    required this.onSave,
    required this.onRide,
  });

  final PlannerState state;
  final Future<void> Function() onAlternatives;
  final Future<void> Function() onSmartLoop;
  final Future<void> Function() onAsk;
  final Future<void> Function() onSave;
  final VoidCallback onRide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final planner = ref.read(plannerControllerProvider.notifier);
    final canAlternatives =
        state.isRoutable &&
        !state.loadingAlternatives &&
        state.alternatives.length <= RoutingOptions.maxAlternativeIdx;
    // One row of round buttons sharing the width, so every action stays
    // visible whatever the screen width; Save gets the full-width pill.
    final actions = <Widget>[
      LabeledIconButton(
        icon: Icons.undo_rounded,
        label: l10n.plannerUndo,
        onPressed: state.canUndo ? planner.undo : null,
      ),
      LabeledIconButton(
        icon: Icons.swap_vert_rounded,
        label: l10n.plannerReverse,
        onPressed: state.canReverse ? planner.reverse : null,
      ),
      LabeledIconButton(
        icon: Icons.delete_outline_rounded,
        label: l10n.plannerClear,
        onPressed: state.hasPoints ? planner.clear : null,
      ),
      LabeledIconButton(
        icon: Icons.alt_route_rounded,
        label: l10n.plannerVariants,
        busy: state.loadingAlternatives,
        onPressed: canAlternatives ? () => unawaited(onAlternatives()) : null,
      ),
      LabeledIconButton(
        icon: Icons.loop_rounded,
        label: l10n.loopAction,
        onPressed: () => unawaited(onSmartLoop()),
      ),
      // The assistant needs the relay, and a build that offers no Plus has no
      // assistant to ask: neither has an Ask.
      if (ref.watch(relayClientProvider) != null &&
          ref.watch(plusFeatureOfferedProvider(PlusFeature.aiAssistant)))
        LabeledIconButton(
          icon: Icons.auto_awesome_rounded,
          label: l10n.assistantAction,
          ai: true,
          onPressed: () => unawaited(onAsk()),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [for (final action in actions) Expanded(child: action)]),
        const SizedBox(height: 14),
        // Save beside Ride, the pair the loop sheet makes of Another and
        // Done: the secondary one outlined, the primary one filled.
        SizedBox(
          height: primaryButtonHeight,
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: state.canSave ? () => unawaited(onSave()) : null,
                  icon: const Icon(Icons.bookmark_add_outlined),
                  label: Text(l10n.plannerSave),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: state.canSave ? onRide : null,
                  icon: const Icon(Icons.fiber_manual_record_rounded),
                  label: Text(l10n.plannerRide),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The map's time control on the Plan tab: with a route, also the route's
/// departure, and then always shown ([plannerTimeControlProvider]). Its
/// spinner also turns while the forecast the route is coloured by loads.
class _PlannerTimeRow extends ConsumerWidget {
  const _PlannerTimeRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final control = ref.watch(plannerTimeControlProvider);
    return WeatherTimeRow(
      padding: const EdgeInsets.only(top: 10),
      leave: control != PlannerTimeControl.map,
      shown: control == PlannerTimeControl.departureShown,
      forecastLoading: _forecastLoading(ref),
      // With a route, moved where nothing in view follows it: what it
      // moves, once.
      onMoved: control == PlannerTimeControl.departureShown
          ? () => unawaited(showWeatherTimeHint(context, ref))
          : null,
    );
  }

  /// Whether the route is coloured by the wind or the rain and the
  /// forecast of the step set is being fetched: the relay's with Velorki
  /// Plus, the free one otherwise, as [RouteColourWeather] picks. The free
  /// grids of the other steps, fetched ahead, do not count.
  static bool _forecastLoading(WidgetRef ref) {
    if (!ref.watch(routeColouringOnProvider) ||
        !isWeatherOverlay(ref.watch(routeOverlayShownProvider))) {
      return false;
    }
    return ref.watch(routeWeatherFromRelayProvider)
        ? ref
              .watch(routeWeatherControllerProvider(plannerWeatherRoute))
              .isLoading
        : ref.watch(freeRouteWeatherProvider(plannerWeatherRoute)).isLoading;
  }
}
