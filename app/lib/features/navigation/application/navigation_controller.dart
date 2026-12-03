import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../../core/geo/track_surface.dart' show keepAllTags;
import '../../../l10n/generated/app_localizations.dart';
import '../../planner/application/planner_controller.dart';
import '../../planner/domain/route_poi.dart';
import '../../planner/domain/elevation_profile.dart';
import '../../planner/data/route_repository.dart';
import '../../planner/data/routing_backend_provider.dart';
import '../../planner/domain/routing_options.dart';
import '../../recording/application/recording_controller.dart';
import '../../recording/domain/follow_choice.dart';
import '../../recording/domain/recording_snapshot.dart';
import '../data/navigation_settings.dart';
import '../data/turn_speaker.dart';
import '../domain/navigation_progress.dart';
import '../domain/off_route_guidance.dart';
import '../presentation/turn_phrases.dart';
import '../../settings/data/language_controller.dart';
import '../../settings/data/units.dart';
import 'off_route_machine.dart';
import 'off_route_thresholds.dart';
import 'route_check.dart';
import 'route_geometry.dart';
import 'turn_announcer.dart';
import 'turn_navigator.dart';

part 'navigation_controller.g.dart';

/// How long after a routing attempt the next one may go out.
const Duration rerouteGap = Duration(seconds: 20);

/// The same after a failed attempt: longer, so a router that is down or out
/// of reach is asked again at a sensible pace.
const Duration rerouteRetryGap = Duration(seconds: 30);

/// How long a routing request is given before it is abandoned.
const Duration rerouteTimeout = Duration(seconds: 20);

/// With [RerouteMode.newRoute], how far a rider has to be from where the
/// ride was last re-planned before leaving the new route re-plans it again.
///
/// A new route starts where the rider stands, so a rider still turning
/// round, or a phone still settling, would leave it at once; re-planning
/// for that would only re-plan the same spot. Three hundred metres, the
/// same as a way back's, is past the corner and into the next choice.
const double replanMovedM = 300;

/// How much nearer the plan than when their way back was worked out a rider
/// has to be, off that way back, to count as finding their own way back to
/// it, which no new way back is worked out for.
const double convergingM = 20;

/// The route a ride is being guided along, plus a key that says when it is a
/// different route from the one before.
@immutable
class GuidedRoute {
  /// Creates the route.
  const GuidedRoute({
    required this.key,
    required this.line,
    required this.turns,
    this.waypoints = const <LatLng>[],
    this.options = const RoutingOptions(),
    this.branch = const <LatLng>[],
    this.rejoinAlongM = 0,
    this.replacesPlan = false,
    this.pois = const <RoutePoi>[],
  });

  /// Identity of the route: the saved route's id, or, for a plan that was
  /// never saved, the shape of its geometry.
  final String key;

  /// The geometry the rider is matched against.
  ///
  /// For a rejoin this is the whole way to the end of the ride: the way back
  /// onto the plan followed by the rest of the plan, so the navigator and the
  /// announcer see one continuous route rather than two.
  final List<LatLng> line;

  /// The turn instructions anchored to [line].
  final List<TurnHint> turns;

  /// The points the route was planned through, start first.
  ///
  /// Empty for a route that carries none — an imported GPX track, say — in
  /// which case a re-route heads straight for the end of [line].
  final List<LatLng> waypoints;

  /// The profile and alternative the route was computed with, so a re-route
  /// takes the same kind of roads.
  final RoutingOptions options;

  /// The part of [line] that is new, for a rejoin: the way from where the
  /// rider strayed to back onto the plan. Empty for a plain route.
  ///
  /// The map draws this on its own so the plan can stay where it is: a rider
  /// has to see the branch and the road it leaves to know what is being asked
  /// of them.
  final List<LatLng> branch;

  /// How far along the plan a rejoin meets it again, in metres.
  final double rejoinAlongM;

  /// Whether this route replaces the plan rather than rejoining it: the whole
  /// ride re-planned to its destination from where the rider stood.
  final bool replacesPlan;

  /// The points of interest the route came with; a plan has none.
  final List<RoutePoi> pois;
}

/// The route the record screen draws and the navigator follows: the saved
/// route the rider chose, or the plan on the Plan tab when they chose none.
///
/// A provider of its own because the saved route is a family whose argument
/// changes while the app runs; this one is allowed to rebuild, so the
/// navigation controller below never has to.
/// The followed route as height over distance, for the profile view of a
/// recording ride: the saved route's geometry, or the plan's, whichever
/// [guidedRoute] follows. Empty without a route or without elevations.
@Riverpod(keepAlive: true)
List<ElevationSample> guidedRouteProfile(Ref ref) {
  final follow = ref.watch(recordingControllerProvider.select((s) => s.follow));
  switch (follow) {
    case FollowNone():
      return const <ElevationSample>[];
    case FollowSaved(:final id):
      final route = ref.watch(savedRouteProvider(id)).value;
      return route == null
          ? const <ElevationSample>[]
          : elevationProfile(route.geometry);
    case FollowPlan():
      final result = ref.watch(
        plannerControllerProvider.select((s) => s.result),
      );
      return result == null
          ? const <ElevationSample>[]
          : elevationProfile(result.geometry);
  }
}

@Riverpod(keepAlive: true)
GuidedRoute? guidedRoute(Ref ref) {
  final follow = ref.watch(recordingControllerProvider.select((s) => s.follow));
  if (follow is FollowNone) return null;
  if (follow is FollowSaved) {
    final route = ref.watch(savedRouteProvider(follow.id)).value;
    if (route == null) return null;
    final line = route.geometry.map((p) => p.pos).toList(growable: false);
    return GuidedRoute(
      key: 'saved:${route.id}',
      line: line,
      turns: route.turns,
      waypoints: route.waypoints.map((w) => w.pos).toList(growable: false),
      options: route.options,
      pois: route.pois,
    );
  }
  // A stop being taken into the route mid-ride: the rider is guided along
  // the route as it was until the new one is there.
  final held = ref.watch(heldGuidedRouteProvider);
  if (held != null) return held;
  final result = ref.watch(plannerControllerProvider.select((s) => s.result));
  final planned = ref.watch(
    plannerControllerProvider.select((s) => s.waypoints),
  );
  final options = ref.watch(plannerControllerProvider.select((s) => s.options));
  final line = result?.positions ?? const <LatLng>[];
  if (result == null || line.isEmpty) return null;
  // A plan has no id, so its shape stands in for one: a recomputed plan
  // always changes the point count or one of the ends.
  return GuidedRoute(
    key: 'plan:${line.length}:${line.first}:${line.last}',
    line: line,
    turns: result.turns,
    waypoints: planned.map((w) => w.pos).toList(growable: false),
    options: options,
  );
}

/// The route a ride following the plan keeps being guided along while the
/// plan is being changed under it, or `null` when [guidedRoute] follows the
/// plan as it stands.
///
/// Set by the mid-ride "add as a stop" for as long as the planner is
/// routing the new plan, so guidance, the voice and the line on the map carry
/// on along the route as it was rather than pausing for the recalculation;
/// the navigator starts over once, on the new route, when this is released.
@Riverpod(keepAlive: true)
class HeldGuidedRoute extends _$HeldGuidedRoute {
  @override
  GuidedRoute? build() => null;

  /// Keeps [route] in the navigator's hands until [release].
  void hold(GuidedRoute? route) => state = route;

  /// Hands guidance back to the plan as it stands.
  void release() => state = null;
}

/// The way back onto the route the controller worked out after the rider left
/// it, or `null` while the plan itself is being navigated.
///
/// Two different things live here. A rejoin carries a [GuidedRoute.branch] and
/// leaves the plan on the map beside it; a whole new route to the destination
/// carries none and takes the plan's place. Only [NavigationController] writes
/// this; everyone else reads it.
@Riverpod(keepAlive: true)
class DetourRoute extends _$DetourRoute {
  @override
  GuidedRoute? build() => null;

  /// Puts [route] in the navigator's hands, or takes the detour away again.
  void replace(GuidedRoute? route) => state = route;
}

/// Whether the spoken turns are silenced for the rest of this ride.
///
/// Not a setting: it is the button on the banner for a rider who wants quiet
/// right now, so it lasts as long as the ride does and no longer. The cues are
/// still worked out while it is on, so the banner keeps counting the turns
/// down and the voice picks up again where it left off.
@Riverpod(keepAlive: true)
class VoiceMutedForRide extends _$VoiceMutedForRide {
  @override
  bool build() => false;

  /// Silences the voice, or gives it back.
  void toggle() => state = !state;

  /// Gives the voice back, which is where every ride starts.
  void reset() => state = false;
}

/// When the rider was last told something they should also *feel*: the cue
/// for the corner they are at, or the news that they have left the route.
///
/// Only a device on the rider's body can act on it, which today means the
/// watch: it plays one haptic whenever this changes. Set whatever the voice
/// setting says, because a buzz on the wrist is not a voice in the ear, and
/// `null` until the first cue of the session.
@Riverpod(keepAlive: true)
class NavigationCue extends _$NavigationCue {
  @override
  DateTime? build() => null;

  /// A cue fired at [at].
  void fire(DateTime at) => state = at;
}

/// The route navigation is actually running on: the detour while one is up,
/// the plan the rider chose otherwise.
@Riverpod(keepAlive: true)
GuidedRoute? activeGuidedRoute(Ref ref) =>
    ref.watch(detourRouteProvider) ?? ref.watch(guidedRouteProvider);

/// The clock the re-route back-off is measured against.
///
/// A provider so tests can wind it forward without waiting; nothing else in
/// navigation cares what time it is.
@Riverpod(keepAlive: true)
DateTime Function() navigationClock(Ref ref) => DateTime.now;

/// The localisations the spoken cues are built from.
///
/// The controller has no [BuildContext], so it looks the strings up itself:
/// by the app's own language setting when the rider chose one, else by the
/// platform locale, the same rule the screens follow. The voice follows the
/// same choice (see `cueLocaleTag`), so text and voice never part ways. A
/// locale the app has no translation for falls back to English. Tests
/// override this provider to pin the language.
@Riverpod(keepAlive: true)
AppLocalizations navigationLocalizations(Ref ref) {
  final locale =
      ref.watch(appLocaleProvider) ??
      WidgetsBinding.instance.platformDispatcher.locale;
  try {
    return lookupAppLocalizations(locale);
  } catch (_) {
    return lookupAppLocalizations(const Locale('en'));
  }
}

/// Where the rider is on the guided route, or `null` when nothing is guided.
///
/// Everything here is driven by listeners rather than by `ref.watch`: the
/// controller writes its own state on every position fix, and watching the
/// recorder would rebuild it in a loop. It is kept alive for the whole session
/// so a ride keeps its navigator while the rider is on another tab; `HomeShell`
/// reads it once so that session actually starts.
///
/// It also repairs a ride that has gone astray, in the order a rider would
/// want it repaired: [OffRouteMachine] decides, and this acts. First the plan
/// itself points them back at the nearest bit of it still ahead of them, with
/// no routing at all; only if they are still off it half a minute later is a
/// way back computed and hung off the plan as a branch; and only a rider who
/// is kilometres away for minutes, or who asks for it, has the whole ride
/// re-planned to its destination.
@Riverpod(keepAlive: true)
class NavigationController extends _$NavigationController {
  TurnNavigator? _navigator;
  TurnAnnouncer? _announcer;
  OffRouteMachine? _machine;

  /// Whether the voice choice has reached the speaker, and which one.
  bool _voiceApplied = false;
  String? _appliedVoiceId;

  /// Identity of the route the navigator was built for: the rejoin while one
  /// is up, the plan otherwise.
  String? _routeKey;

  /// Identity of the plan itself, so a different route starts from scratch.
  String? _planKey;

  /// Identity of the plan the off-route machine was built for.
  String? _machineKey;

  /// Distance from the start of the plan to each of its points, kept because
  /// every fix is projected onto the plan.
  List<double> _planCumulative = const <double>[];

  /// The segment and exact along-route position of the plan the rider was
  /// last matched to, the middle of the next projection's window. Unlike
  /// [_planAlongM], this keeps moving with every projected fix, on or off the
  /// route, because it is the continuity reference for the geometric match
  /// rather than the rider's last genuinely on-route position.
  int? _planSegment;
  double? _planProjectionAlongM;

  /// Identity of the detour the projection cache belongs to, the distances
  /// from the start of its branch to each of the branch's points, and the
  /// segment and along-route position of it the rider was last matched to.
  String? _detourKey;
  List<double> _detourCumulative = const <double>[];
  int? _detourSegment;
  double? _detourProjectionAlongM;

  /// The plan's waypoints, how far along it each one is, and the ones the
  /// rider has not reached yet.
  List<LatLng> _machinePlanWaypoints = const <LatLng>[];
  List<double> _stopAlongs = const <double>[];
  List<LatLng> _stopsAhead = const <LatLng>[];

  /// The plan's points of interest, each with how far along the plan it
  /// sits, in order; and which of them have been announced this ride.
  List<_PoiAlong> _planPois = const <_PoiAlong>[];
  final Set<int> _poisAnnounced = <int>{};
  RoutePoi? _poi;
  double _poiDistanceM = 0;

  /// The ride the current guidance belongs to, for the same reason.
  String? _rideId;

  /// The snapshot already fed to the navigator, so a settings change does not
  /// run the same fix through the announcer twice.
  RecordingSnapshot? _fedSnapshot;

  /// The last progress, mirrored here because `state` cannot be read while
  /// the notifier is building.
  NavigationProgress? _progress;

  /// Whether guidance was running on the previous pass, so the speaker is
  /// silenced exactly once when it stops.
  bool _guiding = false;

  /// Whether the speaker is holding the phone's audio right now; see
  /// [_holdAudio].
  bool _audioHeld = false;

  /// Whether a ride was running on the previous pass, so the ride-only mute
  /// is lifted exactly once when one starts or ends.
  bool _recording = false;

  /// How far along the plan the rider was when last matched to it. A rejoin
  /// is aimed from here on, so the corners already ridden are left alone.
  double _planAlongM = 0;

  /// Where the ride stands in relation to the plan, and the way back.
  OffRouteState _offRouteState = OffRouteState.onRoute;
  OffRouteGuidance? _guidance;

  /// Whether a routing request is out right now.
  bool _rerouting = false;

  /// Whether finding the plan again makes the request in flight pointless.
  /// A way back, or a re-plan asked for as one, is obsolete once the rider
  /// is back on the plan; a whole new route they asked for outright is not.
  bool _cancelOnRestore = false;

  /// Cancels the request in flight.
  CancelToken? _cancel;

  /// Counts the requests, so an answer to one that was given up on is
  /// dropped rather than followed.
  int _generation = 0;

  /// When the last request went out, and how long the next one has to wait.
  DateTime? _lastAttemptAt;
  Duration _gap = rerouteGap;

  /// How many detours this ride has had, so two of the same shape are still
  /// two different routes as far as the navigator is concerned.
  int _detours = 0;

  /// Whether the notifier is being created right now.
  bool _building = false;

  /// Where the rider was, and how far off the plan, when the last way back
  /// was worked out, so a rider finding their own way back is not handed
  /// another and one going their own way is not handed one too often.
  LatLng? _rejoinFrom;
  double _rejoinAskedOffM = double.infinity;

  /// How far along the plan the last way back met it, while the rider is
  /// still off it: the next one is aimed further along, never short of it.
  double? _rejoinTargetM;

  /// Where the rider was when the ride was last re-planned for leaving the
  /// route, with [RerouteMode.newRoute]: the next one waits until they have
  /// got [replanMovedM] from there.
  LatLng? _replannedAt;

  @override
  NavigationProgress? build() {
    ref.listen(recordingControllerProvider, (previous, next) => _refresh());
    ref.listen(navigationSettingsProvider, (previous, next) => _refresh());
    ref.listen(guidedRouteProvider, (previous, next) => _refresh());
    // The mute is the one switch that is not read on every pass anyway, and
    // it has to reach the speaker the moment it is flipped: it is what gives
    // the phone's audio back mid-ride.
    ref.listen(voiceMutedForRideProvider, (previous, next) => _refresh());
    ref.onDispose(_forget);
    _building = true;
    final initial = _compute();
    _building = false;
    return initial;
  }

  void _refresh() => state = _compute();

  /// How far along the route the rider chose they have ridden, in metres:
  /// where they were last matched to it. `null` while nothing is being
  /// guided, or while the ride follows a route re-planned to its destination
  /// rather than the one chosen.
  double? get riddenAlongM {
    if (_planKey == null || _machineKey != _planKey) return null;
    return _planAlongM;
  }

  /// The projection caches as the tests need to see them: the detour's
  /// cumulative distances, and the segment each line was last matched to.
  @visibleForTesting
  ({List<double> detourCumulative, int? detourSegment, int? planSegment})
  debugProjectionState() => (
    detourCumulative: _detourCumulative,
    detourSegment: _detourSegment,
    planSegment: _planSegment,
  );

  /// Works out the progress for whatever the recorder, the settings and the
  /// route say right now.
  NavigationProgress? _compute() {
    final recording = ref.read(recordingControllerProvider);
    // The mute belongs to one ride: starting or ending a ride gives the
    // voice back, whether or not that ride was being guided.
    if (recording.isRecording != _recording) {
      _recording = recording.isRecording;
      _unmute();
    }
    final settings = ref.read(navigationSettingsProvider);
    final chosen = ref.read(guidedRouteProvider);
    final guided =
        recording.isRecording &&
        settings.turns &&
        (chosen?.line.length ?? 0) >= 2;
    if (!guided || chosen == null) {
      _stop();
      return null;
    }

    final snapshot = recording.snapshot;
    final position = snapshot?.lastPosition;

    // Another route, or another ride: anything worked out for the old one
    // belongs to neither.
    final rideId = snapshot?.rideId;
    if (chosen.key != _planKey || (rideId != null && rideId != _rideId)) {
      _planKey = chosen.key;
      if (rideId != null) _rideId = rideId;
      _planAlongM = 0;
      _planSegment = null;
      _planProjectionAlongM = null;
      _detours = 0;
      _offRouteState = OffRouteState.onRoute;
      _guidance = null;
      _rejoinAskedOffM = double.infinity;
      _rejoinTargetM = null;
      _replannedAt = null;
      _resetRouting();
      _setDetour(null);
      _resetDetourProjection();
    }

    // The plan is the route the rider chose, unless the ride was re-planned
    // to its destination, in which case that new route is the plan.
    final held = ref.read(detourRouteProvider);
    final plan = held != null && held.replacesPlan ? held : chosen;
    final detour = held != null && !held.replacesPlan ? held : null;
    if (plan.key != _machineKey) {
      _machineKey = plan.key;
      _machine = OffRouteMachine(line: plan.line);
      _planCumulative = cumulativeDistances(plan.line);
      _planSegment = null;
      _planProjectionAlongM = null;
      _machinePlanWaypoints = plan.waypoints;
      _stopAlongs = stopAlongs(plan.line, _planCumulative, plan.waypoints);
      _stopsAhead = const <LatLng>[];
      _planPois = _placePois(plan);
      _poisAnnounced.clear();
      _poi = null;
      _poiDistanceM = 0;
    }

    _ensureNavigator(detour ?? plan, plan);
    _guiding = true;
    _holdAudio(settings.voice && !ref.read(voiceMutedForRideProvider));

    // Nothing new to match: keep showing what the last fix said.
    if (snapshot == null ||
        position == null ||
        identical(snapshot, _fedSnapshot)) {
      return _decorate(_progress);
    }

    final now = ref.read(navigationClockProvider)();
    // Where the ride stands is worked out before the fix is matched, because
    // the answer decides what it is matched against: a rider who has just
    // found the plan again belongs on the plan from this fix, not the next.
    _decide(plan, detour, snapshot, position, now, settings.rerouteMode);
    final stored = ref.read(detourRouteProvider);
    _ensureNavigator(
      stored != null && !stored.replacesPlan ? stored : plan,
      plan,
    );
    _fedSnapshot = snapshot;

    final progress = _navigator!.update(
      position,
      now: now,
      accuracyM: snapshot.accuracyM,
      headingDeg: snapshot.headingDeg,
    );
    _progress = progress;
    final cues = _announcer!.update(
      progress,
      speedMps: snapshot.speedMps,
      leadSeconds: settings.leadSeconds,
    );
    cues.addAll(_poiCues(progress, snapshot.speedMps, settings.leadSeconds));
    if (cues.isNotEmpty && settings.voice) _speak(cues);
    // The corner itself is the one cue worth a buzz; the ones announced
    // hundreds of metres out are not.
    if (cues.any((cue) => cue.kind == CueKind.now)) _pulse(now);

    return _decorate(progress);
  }

  /// Builds the navigator and the announcer for [route], if they are not the
  /// ones already running.
  void _ensureNavigator(GuidedRoute route, GuidedRoute plan) {
    if (route.key == _routeKey) return;
    _routeKey = route.key;
    _navigator = TurnNavigator(
      line: route.line,
      turns: route.turns,
      // Handed back to the plan after a rejoin, the rider is already well
      // along it; without this the first fix would be matched near its start.
      resumeAlongM: identical(route, plan) ? _planAlongM : 0,
    );
    _announcer = TurnAnnouncer();
    _fedSnapshot = null;
    _progress = null;
  }

  /// Runs one fix through the off-route machine and does what it asks for.
  void _decide(
    GuidedRoute plan,
    GuidedRoute? detour,
    RecordingSnapshot snapshot,
    LatLng position,
    DateTime now,
    RerouteMode mode,
  ) {
    final machine = _machine;
    if (machine == null) return;
    final onPlan = projectOnLineWindowed(
      plan.line,
      position,
      cumulative: _planCumulative,
      lastSegment: _planSegment,
      lastAlongM: _planProjectionAlongM,
      headingDeg: snapshot.headingDeg,
    );
    _planSegment = onPlan.segment;
    _planProjectionAlongM = onPlan.alongM;
    // Only a fix that is really on the plan moves the rider along it: a
    // rejoin is aimed from the last corner they actually rode. The same gate
    // the machine restores on, so the two never disagree about where the
    // rider stands.
    if (onPlan.nearestDistanceM <= snapThresholdM(snapshot.accuracyM)) {
      _planAlongM = onPlan.alongM;
    }

    final decision = machine.update(
      position: position,
      distanceFromRouteM: onPlan.nearestDistanceM,
      alongM: _planAlongM,
      speedMps: snapshot.speedMps,
      headingDeg: snapshot.headingDeg,
      now: now,
      mode: mode,
      alongNowM: onPlan.alongM,
      distanceFromDetourM: _detourDistanceM(
        detour,
        position,
        snapshot.headingDeg,
      ),
      accuracyM: snapshot.accuracyM,
    );
    _offRouteState = decision.state;
    _guidance = decision.guidance;

    // Back on the plan: the branch has done its job, whether or not it ever
    // reached its own rejoin point. So has any automatic routing back to it.
    if (decision.restored) {
      if (_rerouting && _cancelOnRestore) _cancelRouting();
      if (detour != null) {
        _setDetour(null);
        _resetDetourProjection();
      }
    }
    if (decision.speakGuidance && decision.guidance != null) _pulse(now);
    if (decision.speakGuidance &&
        ref.read(navigationSettingsProvider).voice &&
        decision.guidance != null) {
      _speak(<TurnCue>[
        TurnCue(
          kind: CueKind.backToRoute,
          distanceM: roundedAheadMeters(decision.guidance!.distanceM),
          direction: decision.guidance!.direction,
        ),
      ]);
    }
    if (decision.restored) {
      _rejoinAskedOffM = double.infinity;
      _rejoinTargetM = null;
    }
    if (!decision.planDetour) return;
    switch (mode) {
      case RerouteMode.off:
        return;
      case RerouteMode.guideBack:
        // Off the way back, but nearer the plan than when it was put up: the
        // rider is finding their own way back, and another way back would
        // only be in the way of it.
        if (detour != null &&
            onPlan.distanceM < _rejoinAskedOffM - convergingM) {
          return;
        }
        _startRejoin(plan, position, snapshot, now);
      case RerouteMode.newRoute:
        // Once per real departure: not again until the rider has got away
        // from where the last new route started.
        final last = _replannedAt;
        if (last != null && haversineMeters(last, position) < replanMovedM) {
          return;
        }
        _startFullReroute(plan, position, now, fromDeparture: true);
    }
  }

  /// How far [position] is from the nearest point of the branch of [detour],
  /// or `null` when there is no detour.
  ///
  /// The branch is a route being followed fix by fix exactly as the plan is,
  /// so it gets the same treatment: its cumulative distances are computed once
  /// for the detour and the search starts in a window around the last match.
  /// Another detour, or none, starts that cache over.
  double? _detourDistanceM(
    GuidedRoute? detour,
    LatLng position,
    double? headingDeg,
  ) {
    if (detour == null) {
      _resetDetourProjection();
      return null;
    }
    if (detour.key != _detourKey) {
      _detourKey = detour.key;
      _detourCumulative = cumulativeDistances(detour.branch);
      _detourSegment = null;
      _detourProjectionAlongM = null;
    }
    final projection = projectOnLineWindowed(
      detour.branch,
      position,
      cumulative: _detourCumulative,
      lastSegment: _detourSegment,
      lastAlongM: _detourProjectionAlongM,
      headingDeg: headingDeg,
    );
    _detourSegment = projection.segment;
    _detourProjectionAlongM = projection.alongM;
    return projection.nearestDistanceM;
  }

  /// Drops the detour projection cache.
  void _resetDetourProjection() {
    _detourKey = null;
    _detourCumulative = const <double>[];
    _detourSegment = null;
    _detourProjectionAlongM = null;
  }

  /// Adds the controller's own fields to [progress], which the navigator
  /// knows nothing about.
  NavigationProgress? _decorate(NavigationProgress? progress) =>
      progress?.decorated(
        rerouting: _rerouting,
        offRouteState: _offRouteState,
        guidance: _guidance,
        poi: _poi,
        distanceToPoiM: _poiDistanceM,
        stopsAhead: _currentStopsAhead(),
      );

  /// The plan's points still ahead of where the rider last was on it; the
  /// same list as long as nothing was passed, so progress compares equal.
  List<LatLng> _currentStopsAhead() {
    final plan = _machinePlanWaypoints;
    final ahead = <LatLng>[
      for (var i = 0; i < _stopAlongs.length && i < plan.length; i++)
        if (_stopAlongs[i] > _planAlongM) plan[i],
    ];
    if (!listEquals(ahead, _stopsAhead)) _stopsAhead = ahead;
    return _stopsAhead;
  }

  /// The plan's points of interest that sit on or beside it, with how far
  /// along the plan each one is. One too far off the line is not on this
  /// ride, whatever the file said.
  List<_PoiAlong> _placePois(GuidedRoute plan) {
    if (plan.pois.isEmpty || plan.line.length < 2) return const <_PoiAlong>[];
    final placed = <_PoiAlong>[];
    for (final poi in plan.pois) {
      final on = projectOnLine(plan.line, poi.pos, cumulative: _planCumulative);
      if (on.distanceM > poiBesideRouteM) continue;
      placed.add(_PoiAlong(poi, on.alongM));
    }
    placed.sort((a, b) => a.alongM.compareTo(b.alongM));
    return placed;
  }

  /// Keeps the next point of interest ahead of the rider in view, and says
  /// it once when it comes within the same lead a turn gets. Only while the
  /// rider is on the plan: off it, the way back is what matters.
  List<TurnCue> _poiCues(
    NavigationProgress progress,
    double speedMps,
    int leadSeconds,
  ) {
    _poi = null;
    _poiDistanceM = 0;
    if (_planPois.isEmpty || progress.offRoute || progress.arrived) {
      return const <TurnCue>[];
    }
    // The first point still ahead: a rider level with one has passed it.
    final along = _planAlongM;
    _PoiAlong? next;
    for (final candidate in _planPois) {
      if (candidate.alongM - along >= -poiPassedM) {
        next = candidate;
        break;
      }
    }
    if (next == null) return const <TurnCue>[];
    final distance = math.max(0.0, next.alongM - along);
    _poi = next.poi;
    _poiDistanceM = distance;
    final leadM = math.max(
      poiLeadFloorM,
      math.max(2.8, speedMps) * leadSeconds,
    );
    final index = _planPois.indexOf(next);
    if (distance <= leadM && _poisAnnounced.add(index)) {
      return <TurnCue>[
        TurnCue(
          kind: CueKind.poi,
          poi: next.poi,
          distanceM: roundedAheadMeters(distance),
        ),
      ];
    }
    return const <TurnCue>[];
  }

  /// Does now what leaving the route does, because the rider asked for it
  /// by tapping the banner: a way back onto the plan, or with
  /// [RerouteMode.newRoute] a new route from here.
  ///
  /// Does nothing with [RerouteMode.off]: then the plan itself is the only
  /// guidance they asked for.
  void requestRejoin() {
    final mode = ref.read(navigationSettingsProvider).rerouteMode;
    if (mode == RerouteMode.off) return;
    final plan = _currentPlan();
    final snapshot = ref.read(recordingControllerProvider).snapshot;
    final position = snapshot?.lastPosition;
    if (plan == null || snapshot == null || position == null) return;
    if (_offRouteState == OffRouteState.onRoute) return;
    _lastAttemptAt = null;
    final now = ref.read(navigationClockProvider)();
    if (mode == RerouteMode.newRoute) {
      _startFullReroute(plan, position, now, fromDeparture: true);
    } else {
      _startRejoin(plan, position, snapshot, now);
    }
    _refresh();
  }

  /// Plans a whole new route from where the rider stands to the end of the
  /// ride, because they asked for one. Always allowed: it is the rider's own
  /// decision, not something the app worked out for them.
  void requestFullReroute() {
    final plan = _currentPlan();
    final position = ref
        .read(recordingControllerProvider)
        .snapshot
        ?.lastPosition;
    if (plan == null || position == null) return;
    _lastAttemptAt = null;
    _startFullReroute(
      plan,
      position,
      ref.read(navigationClockProvider)(),
      cancelOnRestore: false,
    );
    _refresh();
  }

  /// The route the ride is being held to: the re-planned one when there is
  /// one, the chosen one otherwise.
  GuidedRoute? _currentPlan() {
    final stored = ref.read(detourRouteProvider);
    if (stored != null && stored.replacesPlan) return stored;
    return ref.read(guidedRouteProvider);
  }

  /// Whether a routing request may go out now: none in flight, a backend to
  /// ask, and the last attempt long enough ago that the next one is not
  /// simply the same question again.
  RoutingBackend? _backendFor(DateTime now) {
    if (_rerouting) return null;
    final last = _lastAttemptAt;
    if (last != null && now.difference(last) < _gap) return null;
    return ref.read(routingBackendProvider);
  }

  /// Asks the router for a way from where the rider stands back onto the
  /// plan, trying [rejoinTargetsM] metres further along it.
  ///
  /// The candidates are routed one after another rather than three at a time,
  /// because on the device they share one engine — and because the first one
  /// that works is the answer, so the later ones are usually never asked.
  void _startRejoin(
    GuidedRoute plan,
    LatLng position,
    RecordingSnapshot snapshot,
    DateTime now,
  ) {
    final backend = _backendFor(now);
    if (backend == null) return;
    // A rider who rode away from the last way back is never aimed short of
    // where it met the plan: going their own way, they are no further back
    // by now, and a point short of it would lead them back. Its target is
    // the nearest candidate again, from somewhere else, until the rider is
    // past it along the plan; then they are aimed from where they are.
    final here = projectOnLine(
      plan.line,
      position,
      cumulative: _planCumulative,
    );
    var from = rejoinFromM(plan.line, _planCumulative, position, _planAlongM);
    final previous = _rejoinTargetM;
    if (previous != null) {
      from = math.max(
        from,
        here.alongM > previous ? here.alongM : previous - rejoinTargetsM.first,
      );
    }
    final targets = rejoinTargets(plan.line, _planCumulative, from);
    if (targets.isEmpty) return;
    _rejoinFrom = position;
    _rejoinAskedOffM = here.distanceM;

    _lastAttemptAt = now;
    _gap = rerouteGap;
    _rerouting = true;
    _cancelOnRestore = true;
    final generation = ++_generation;
    final token = CancelToken();
    _cancel = token;
    // BRouter takes no heading, so the only way to say "I am going this way"
    // is to ask for a route through a point that way.
    final via = headingViaPoint(
      position: position,
      headingDeg: snapshot.headingDeg,
      speedMps: snapshot.speedMps,
    );
    final heading = snapshot.speedMps > headingViaSpeedMps
        ? snapshot.headingDeg
        : null;
    unawaited(
      _routeRejoin(backend, plan, position, via, heading, targets, token).then(
        (best) => _rejoined(generation, plan, best),
        onError: (Object error) => _routingFailed(generation, error),
      ),
    );
  }

  /// Routes the candidates in turn and takes the first that is a way back
  /// a rider can ride as it is drawn, rather than a loop.
  ///
  /// A candidate is clean when it rides no one-way the wrong way, keeps off
  /// the pavement between its two ends, and does not start by turning the
  /// rider round ([headingDeg], when there is one). The first clean one no
  /// longer than [rejoinDetourFactor] times its beeline is the answer;
  /// failing that, the shortest clean one. When none is clean, a way back is
  /// still better than none: the one with the fewest metres against a
  /// one-way, then of pavement, then one that does not turn back, then the
  /// shortest.
  ///
  /// `null` when nothing could be routed at all.
  Future<_Rejoin?> _routeRejoin(
    RoutingBackend backend,
    GuidedRoute plan,
    LatLng position,
    LatLng? via,
    double? headingDeg,
    List<RejoinTarget> targets,
    CancelToken token,
  ) async {
    _Rejoin? shortestClean;
    _Rejoin? leastBad;
    RoutingException? failure;
    for (final target in targets) {
      if (token.isCancelled) break;
      final query = RouteQuery(
        points: <LatLng>[position, ?via, target.point],
        profile: plan.options.profile.engineName,
        alternativeIdx: 0,
        timeout: rerouteTimeout,
        // Every tag in the messages, so the way back can be checked for
        // one-ways and pavements before the rider is sent down it.
        profileParams: keepAllTags,
      );
      try {
        var rejoin = await _candidate(
          backend,
          query,
          target,
          headingDeg,
          token,
        );
        // The point ahead that stands in for a heading is matched to the
        // nearest way, which in a city that draws its pavements is often a
        // pavement: asked again without it, the way back may be clean.
        if (rejoin != null && !rejoin.clean && via != null) {
          final plain = await _candidate(
            backend,
            query.copyWith(points: <LatLng>[position, target.point]),
            target,
            headingDeg,
            token,
          );
          if (plain != null && !plain.worseThan(rejoin)) rejoin = plain;
        }
        if (rejoin == null) continue;
        final result = rejoin.result;
        if (rejoin.clean) {
          // Near enough its own beeline to be a road rather than a way round
          // something: the nearest of those is the way back, and the
          // candidates further on need not be asked for at all.
          final beeline = haversineMeters(position, target.point);
          if (result.lengthM <= beeline * rejoinDetourFactor) return rejoin;
          if (shortestClean == null ||
              result.lengthM < shortestClean.result.lengthM) {
            shortestClean = rejoin;
          }
        } else if (leastBad == null || !rejoin.worseThan(leastBad)) {
          leastBad = rejoin;
        }
      } on RoutingException catch (error) {
        // One target out of reach is normal — a one-way street, a river —
        // and only matters when every one of them is.
        failure = error;
      }
    }
    final best = shortestClean ?? leastBad;
    if (best == null && failure != null) throw failure;
    return best;
  }

  /// One candidate way back, with what it asks of the rider; `null` for an
  /// answer that is no route.
  Future<_Rejoin?> _candidate(
    RoutingBackend backend,
    RouteQuery query,
    RejoinTarget target,
    double? headingDeg,
    CancelToken token,
  ) async {
    final result = await backend.route(query, cancel: token);
    if (result.positions.length < 2) return null;
    return _Rejoin(
      result: result,
      target: target,
      againstM: againstOnewayM(result),
      sidewalkM: sidewalkM(result),
      turnsBack: headingDeg != null && turnsBack(result, headingDeg),
    );
  }

  /// Hangs a rejoin off the plan: from here the rider is guided along the way
  /// back and straight on into the rest of the plan.
  void _rejoined(int generation, GuidedRoute plan, _Rejoin? best) {
    if (generation != _generation) return;
    _rerouting = false;
    _cancelOnRestore = false;
    _cancel = null;
    if (best == null) {
      _refresh();
      return;
    }
    _detours++;
    _setDetour(_stitch(plan, best));
    _rejoinTargetM = best.target.alongM;
    _machine?.detourStarted(
      ref.read(navigationClockProvider)(),
      from: _rejoinFrom,
      targetAlongM: best.target.alongM,
    );
    _offRouteState = OffRouteState.detour;
    _guidance = null;
    _refresh();
  }

  /// The way back followed by the rest of the plan, as one route.
  ///
  /// The navigator and the announcer see a single line with a single run of
  /// turns, so the rider is counted down to the corner after the rejoin
  /// exactly as they would have been had they never left.
  GuidedRoute _stitch(GuidedRoute plan, _Rejoin best) {
    final branch = best.result.positions;
    final index = math.min(best.target.index, plan.line.length - 1);
    final tail = plan.line.sublist(math.min(index + 1, plan.line.length));
    final shift = branch.length - index - 1;
    final turns = <TurnHint>[
      // The way back ends where the plan picks up again, so its own "arrive"
      // is not an arrival at all.
      for (final hint in best.result.turns)
        if (hint.kind != TurnKind.end) hint,
      for (final hint in plan.turns)
        if (hint.pointIndex > index)
          TurnHint(
            pointIndex: hint.pointIndex + shift,
            kind: hint.kind,
            exitNumber: hint.exitNumber,
            distanceToNextM: hint.distanceToNextM,
            angleDeg: hint.angleDeg,
          ),
    ];
    return GuidedRoute(
      key: 'detour:$_detours:${branch.length}',
      line: <LatLng>[...branch, ...tail],
      turns: turns,
      options: plan.options,
      branch: branch,
      rejoinAlongM: best.target.alongM,
    );
  }

  /// Asks the router for a whole new route from where the rider stands to the
  /// end of the ride. The answer takes the plan's place.
  ///
  /// [fromDeparture] marks the re-plan leaving the route asked for, with
  /// [RerouteMode.newRoute], so once it is adopted the next one waits for
  /// [replanMovedM].
  void _startFullReroute(
    GuidedRoute plan,
    LatLng position,
    DateTime now, {
    bool fromDeparture = false,
    bool cancelOnRestore = true,
  }) {
    final backend = _backendFor(now);
    if (backend == null) return;
    _lastAttemptAt = now;
    _gap = rerouteGap;
    _rerouting = true;
    _cancelOnRestore = cancelOnRestore;
    final generation = ++_generation;
    final token = CancelToken();
    _cancel = token;
    // The stops already passed are left behind with the old line; the new
    // route's own waypoints are only the ones it was asked through, so the
    // next re-plan cannot send the rider back to one.
    final points = <LatLng>[
      position,
      ...remainingWaypoints(plan.line, plan.waypoints, _planAlongM),
    ];
    final query = RouteQuery(
      points: points,
      profile: plan.options.profile.engineName,
      alternativeIdx: 0,
      timeout: rerouteTimeout,
    );
    unawaited(
      backend
          .route(query, cancel: token)
          .then(
            (result) => _replanned(
              generation,
              plan,
              points,
              result,
              fromDeparture: fromDeparture,
              departure: position,
            ),
            onError: (Object error) => _routingFailed(generation, error),
          ),
    );
  }

  /// Takes a fresh route on as the plan itself.
  void _replanned(
    int generation,
    GuidedRoute plan,
    List<LatLng> waypoints,
    RouteResult result, {
    required bool fromDeparture,
    required LatLng departure,
  }) {
    if (generation != _generation) return;
    _rerouting = false;
    _cancelOnRestore = false;
    _cancel = null;
    final line = result.positions;
    // A one-point answer is no route; the next fix asks again.
    if (line.length < 2) {
      _refresh();
      return;
    }
    _detours++;
    if (fromDeparture) _replannedAt = departure;
    _planAlongM = 0;
    _planSegment = null;
    _planProjectionAlongM = null;
    _offRouteState = OffRouteState.onRoute;
    _guidance = null;
    _rejoinAskedOffM = double.infinity;
    _rejoinTargetM = null;
    _setDetour(
      GuidedRoute(
        key: 'reroute:$_detours:${line.length}',
        line: line,
        turns: result.turns,
        waypoints: waypoints,
        options: plan.options,
        replacesPlan: true,
      ),
    );
    if (ref.read(navigationSettingsProvider).voice) {
      _speak(const <TurnCue>[TurnCue(kind: CueKind.rerouted)]);
    }
    _refresh();
  }

  /// A failed attempt changes nothing the rider can see: they are still off
  /// route, and the next attempt waits a little longer.
  void _routingFailed(int generation, Object error) {
    if (generation != _generation) return;
    _rerouting = false;
    _cancelOnRestore = false;
    _cancel = null;
    debugPrint('Navigation: re-route failed: $error');
    _lastAttemptAt = ref.read(navigationClockProvider)();
    _gap = rerouteRetryGap;
    _refresh();
  }

  /// Writes the detour through its own provider, so the record screen can
  /// draw it. Silent when nothing changed, which is the usual case.
  void _setDetour(GuidedRoute? route) {
    // A provider may not change another one while it is being created, and
    // there is nothing to change anyway: a controller that has just been
    // built has no detour behind it.
    if (_building) return;
    if (ref.read(detourRouteProvider) == route) return;
    ref.read(detourRouteProvider.notifier).replace(route);
  }

  /// Marks a cue the rider should feel, for whatever is on their wrist.
  void _pulse(DateTime at) {
    // A provider may not change another one while it is being created, and a
    // controller that has just been built has cued nothing yet.
    if (_building) return;
    ref.read(navigationCueProvider.notifier).fire(at);
  }

  /// Lifts the ride-only mute. Silent when nothing is muted, which is the
  /// usual case.
  void _unmute() {
    // A provider may not change another one while it is being created, and a
    // controller that has just been built has no muted ride behind it.
    if (_building) return;
    if (!ref.read(voiceMutedForRideProvider)) return;
    ref.read(voiceMutedForRideProvider.notifier).reset();
  }

  /// Gives up on the request in flight. The retry pacing stays where it is:
  /// finding the plan again does not make the router answer any faster.
  void _cancelRouting() {
    _cancel?.cancel('the route changed');
    _cancel = null;
    _generation++;
    _rerouting = false;
    _cancelOnRestore = false;
  }

  /// Gives up on the request in flight and forgets the back-off, as a new
  /// route or ride does.
  void _resetRouting() {
    _cancelRouting();
    _lastAttemptAt = null;
    _gap = rerouteGap;
  }

  void _speak(List<TurnCue> cues) {
    // Muted for this ride: the cues were still worked out, they simply are
    // not said.
    if (ref.read(voiceMutedForRideProvider)) return;
    final l10n = ref.read(navigationLocalizationsProvider);
    final speaker = ref.read(turnSpeakerProvider);
    // The chosen voice is handed to the speaker before the first cue of a
    // session and again whenever the choice changes; the speaker queues it
    // ahead of the cues that follow.
    final voiceId = ref.read(navigationSettingsProvider).voiceId;
    if (!_voiceApplied || voiceId != _appliedVoiceId) {
      _voiceApplied = true;
      _appliedVoiceId = voiceId;
      unawaited(speaker.selectVoice(voiceId));
    }
    for (final cue in cues) {
      final phrase = cuePhrase(cue, l10n, units: ref.read(unitSystemProvider));
      // Only the cue for the corner the rider is at may cut another one off.
      if (phrase.isNotEmpty) {
        unawaited(speaker.speak(phrase, urgent: cue.kind == CueKind.now));
      }
    }
  }

  /// Ends a guided ride: the detour, the navigator and the announcer go, and
  /// anything still queued in the speaker is dropped.
  void _stop() {
    _setDetour(null);
    _forget();
    _holdAudio(false);
    if (!_guiding) return;
    _guiding = false;
    unawaited(ref.read(turnSpeakerProvider).stop());
  }

  /// Tells the speaker when the turns start being spoken and when they stop:
  /// the voice switched off, the ride muted from the banner, or the guidance
  /// over, which stops whatever is being said.
  ///
  /// The phone's audio is not held in between; the speaker claims it for
  /// each cue only. See [TurnSpeaker.beginGuidance].
  void _holdAudio(bool wanted) {
    if (wanted == _audioHeld) return;
    _audioHeld = wanted;
    final speaker = ref.read(turnSpeakerProvider);
    unawaited(wanted ? speaker.beginGuidance() : speaker.endGuidance());
  }

  void _forget() {
    _resetRouting();
    _rejoinFrom = null;
    _rejoinAskedOffM = double.infinity;
    _rejoinTargetM = null;
    _replannedAt = null;
    _navigator = null;
    _announcer = null;
    _machine = null;
    _routeKey = null;
    _planKey = null;
    _machineKey = null;
    _planCumulative = const <double>[];
    _planSegment = null;
    _planProjectionAlongM = null;
    _resetDetourProjection();
    _machinePlanWaypoints = const <LatLng>[];
    _stopAlongs = const <double>[];
    _stopsAhead = const <LatLng>[];
    _rideId = null;
    _fedSnapshot = null;
    _progress = null;
    _planAlongM = 0;
    _detours = 0;
    _offRouteState = OffRouteState.onRoute;
    _guidance = null;
  }
}

/// One routed way back onto the plan, with what it asks of the rider.
class _Rejoin {
  const _Rejoin({
    required this.result,
    required this.target,
    this.againstM = 0,
    this.sidewalkM = 0,
    this.turnsBack = false,
  });

  /// The way back itself.
  final RouteResult result;

  /// Where it meets the plan again.
  final RejoinTarget target;

  /// Metres of it against a one-way bicycles have to keep to.
  final double againstM;

  /// Metres of pavement between its two ends.
  final double sidewalkM;

  /// Whether it starts by turning the rider round.
  final bool turnsBack;

  /// Whether it asks nothing of the rider it should not.
  bool get clean => againstM < 1 && sidewalkM < 1 && !turnsBack;

  /// Whether this one is worse than [other], for a fallback when none is
  /// clean: more against a one-way, then more pavement, then turning back,
  /// then longer.
  bool worseThan(_Rejoin other) {
    if ((againstM - other.againstM).abs() >= 1) {
      return againstM > other.againstM;
    }
    if ((sidewalkM - other.sidewalkM).abs() >= 1) {
      return sidewalkM > other.sidewalkM;
    }
    if (turnsBack != other.turnsBack) return turnsBack;
    return result.lengthM > other.result.lengthM;
  }
}

/// How far off the plan a point of interest may sit and still be announced.
const double poiBesideRouteM = 60;

/// How far past a point of interest the rider may be before it counts as
/// passed: a fix or two of GPS wander.
const double poiPassedM = 25;

/// The least warning a point of interest gets, however slow the rider.
const double poiLeadFloorM = 100;

class _PoiAlong {
  const _PoiAlong(this.poi, this.alongM);

  final RoutePoi poi;
  final double alongM;
}
