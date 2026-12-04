import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/shell_layout.dart';
import '../../map/domain/map_controller.dart';
import '../../map/presentation/map_chrome.dart';
import '../../shared/presentation/adaptive_docking_sheet.dart';
import '../../shared/presentation/tab_chrome_slide.dart';
import '../domain/intent_resolver.dart';
import 'assistant_sheet.dart';

/// Opens the AI's card in a layer over the whole app, the shell's floating
/// navigation bar included, and answers what it handed over when it has
/// gone: `null` when it was swiped away or closed with back, a
/// [LoopIntent] when a loop search is running for it, a [RouteIntent] when
/// the waypoints are on the map.
///
/// It is no modal: nothing dims the app and nothing under the layer is
/// barred. Outside the card every touch is the map's, or its controls', as
/// with the planner's card up; only the bar is out of reach, under the card.
/// It rests as high as the planner's card, which is lowered under it and
/// comes back when it has gone.
Future<ResolvedIntent?> showAssistantLayer(
  BuildContext context, {
  MapController? map,
  double chromeTop = defaultMapControlsTop,
  bool openFull = false,
  ValueChanged<double>? onExtent,
}) => Navigator.of(context, rootNavigator: true).push<ResolvedIntent?>(
  _AssistantLayerRoute(
    map: map,
    chromeTop: chromeTop,
    openFull: openFull,
    onExtent: onExtent,
  ),
);

/// A route with the card and nothing else: no barrier, no dimming, so the
/// routes under it keep every touch that misses the card. On the root
/// navigator, so that it is over the shell's bar, and under whatever is
/// pushed after it (the paywall from Subscribe).
class _AssistantLayerRoute extends TransitionRoute<ResolvedIntent?> {
  _AssistantLayerRoute({
    required this.map,
    required this.chromeTop,
    required this.openFull,
    required this.onExtent,
  });

  final MapController? map;
  final double chromeTop;
  final bool openFull;
  final ValueChanged<double>? onExtent;

  /// How much of the travel the card covers, as it reports; how far it
  /// slides out is measured from there.
  double _extent = 0.5;

  /// The length of the card's travel, at the last layout.
  double _length = 0;

  /// The card asked to go once; a second ask on the way out is not another.
  bool _closing = false;

  late final CurvedAnimation _in = CurvedAnimation(
    parent: animation!,
    curve: tabChromeSlideCurve,
    reverseCurve: tabChromeSlideCurve.flipped,
  );
  late final Animation<double> _out = ReverseAnimation(_in);

  @override
  bool get opaque => false;

  @override
  Duration get transitionDuration => tabSheetSettleDuration;

  /// Back closes the card at once; it has no gesture of its own to follow.
  @override
  bool get popGestureEnabled => false;

  void _close(ResolvedIntent? intent) {
    if (_closing || !isActive) return;
    _closing = true;
    if (isCurrent) {
      navigator!.pop(intent);
    } else {
      navigator!.removeRoute(this, intent);
    }
  }

  @override
  Iterable<OverlayEntry> createOverlayEntries() => [
    OverlayEntry(maintainState: true, builder: _build),
  ];

  Widget _build(BuildContext context) {
    final card = AssistantSheet(
      map: map,
      chromeTop: chromeTop,
      openFull: openFull,
      onClose: _close,
      onExtent: (extent) {
        _extent = extent;
        onExtent?.call(extent);
      },
    );
    // In a wide window the root navigator's display features leave the
    // phone column free: the card goes in it, as a modal sheet would.
    return DisplayFeatureSubScreen(
      child: _ShellLayoutHere(
        onLength: (length) => _length = length,
        child: SheetSlide(
          hidden: _out,
          distance: () => _extent * _length + 24,
          child: AnimatedBuilder(
            animation: animation!,
            // On its way out it takes no more touches.
            builder: (context, child) => IgnorePointer(
              ignoring:
                  animation!.status == AnimationStatus.reverse ||
                  animation!.status == AnimationStatus.dismissed,
              child: child,
            ),
            child: card,
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }
}

/// The shell's layout where the shell is not an ancestor: the window decides
/// it again, with the rail's remembered side, so the card turns with the
/// shell sideways as the tabs' sheets do. Its media is the space the layer
/// is given: the window, or the phone column of a wide one. Neither counts
/// the bar or the rail, which lie under the card.
///
/// After Alx8g's `_AssistantModalLayout` in orkitec/velorki#63.
class _ShellLayoutHere extends ConsumerWidget {
  const _ShellLayoutHere({required this.onLength, required this.child});

  final ValueChanged<double> onLength;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final view = View.of(context);
      final window = view.physicalSize / view.devicePixelRatio;
      final layout = ShellLayout.resolve(window, ref.watch(railSideProvider));
      onLength(layout.sideRail ? size.width : size.height);
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(size: size),
        child: ShellLayoutScope(layout: layout, child: child),
      );
    },
  );
}
