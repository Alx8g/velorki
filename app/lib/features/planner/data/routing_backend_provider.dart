import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:velorki_brouter/velorki_brouter.dart';

import '../../../app/app_config.dart';
import '../../../app/platform_features.dart';
import '../../routing_tiles/data/on_device_routing.dart';
import '../../routing_tiles/data/routing_preference_controller.dart';
import '../../routing_tiles/domain/routing_preference.dart';

part 'routing_backend_provider.g.dart';

/// The routing backend the planner, the loop planner and the assistant talk
/// to, or `null` when nothing can route.
///
/// It is a [CompositeRoutingBackend] over up to two backends:
///
/// * [LocalRoutingBackend] over the downloaded rd5 tiles, as soon as the
///   bundled profiles are copied and either a tile is ready, a tile mirror
///   (`VELORKI_SEGMENTS_URL`) is configured, or the rider chose
///   [RoutingPreference.onDeviceOnly] — in the latter two cases even with no
///   tile at all, so a route fails with `missingTiles` and the planner can
///   offer the download instead of claiming there is no routing server;
/// * [BRouterHttpBackend] against `VELORKI_BROUTER_URL`, unless the rider
///   chose [RoutingPreference.onDeviceOnly] or the platform asks no routing
///   server ([PlatformFeatures.routingServer]: the browser).
///
/// Which of the two answers a given query is the plan's rule, and lives in
/// `velorki_brouter`: on-device when every tile the route's expanded bounding
/// box touches is downloaded, the server otherwise, never a partial local
/// coverage.
///
/// `null` is a normal state, not an error: a fork can ship without a routing
/// server and without tiles, and the planner then says so. Override this
/// provider in tests with a fake backend.
@Riverpod(keepAlive: true)
RoutingBackend? routingBackend(Ref ref) {
  final config = ref.watch(effectiveConfigProvider);
  final preference = _preference(ref, config);

  final onDevice = preference.allowsLocal
      ? ref.watch(onDeviceRoutingProvider).value
      : null;
  // A tile mirror makes the local path worth offering even before the first
  // download: the composite then reports the missing tiles and the planner
  // offers to fetch them, instead of claiming there is no routing server.
  final canDownload = config.segmentsUrl.isNotEmpty;
  LocalRoutingBackend? local;
  if (onDevice != null &&
      (onDevice.hasTiles ||
          canDownload ||
          preference == RoutingPreference.onDeviceOnly)) {
    final backend = LocalRoutingBackend(
      segmentsDir: onDevice.segmentsDir,
      profilesDir: onDevice.profilesDir,
      workers: onDeviceRoutingWorkers(),
    );
    ref.onDispose(() => unawaited(backend.dispose()));
    local = backend;
  }

  RoutingBackend? remote;
  if (preference.allowsRemote && config.brouterUrl.isNotEmpty) {
    final backend = BRouterHttpBackend(config.brouterUrl);
    ref.onDispose(backend.close);
    // A server gets Velorki's profile variants only once it says it has
    // them; until it is redeployed with them it answers with the upstream
    // profiles it has always had, rather than failing on a name it has
    // never heard of.
    remote = config.brouterVariants ? backend : UpstreamProfiles(backend);
  }

  if (local == null && remote == null) return null;
  return CompositeRoutingBackend(
    local: local,
    remote: remote,
    localTiles: () => onDevice?.readyTiles ?? const <TileName>{},
    localFormatVersions: onDevice?.formatVersions,
    // No format check yet: nothing in the app knows which rd5 version this
    // build of brouter_dart can read, so refusing a tile on a version string
    // would only ever refuse a good one. The version is recorded per tile so
    // the check can be switched on in R5.
  );
}

/// The rider's routing preference as far as this build can follow it: on
/// the device only where the platform asks no server (the browser), and
/// never "server only" without a server to ask.
RoutingPreference _preference(Ref ref, AppConfig config) {
  if (!ref.watch(platformFeaturesProvider).routingServer) {
    return RoutingPreference.onDeviceOnly;
  }
  final chosen = ref.watch(routingPreferenceSettingProvider);
  return chosen == RoutingPreference.serverOnly && config.brouterUrl.isEmpty
      ? RoutingPreference.auto
      : chosen;
}

/// Where routing stands, for the planner to say why it cannot route.
enum RoutingAvailability {
  /// Something can route ([routingBackend] is there).
  ready,

  /// On-device routing is still starting (the profiles are copied, the
  /// tile table read): nothing to say yet.
  loading,

  /// On-device routing could not start; the reason is in the log.
  failed,

  /// Nothing to route on: no routing server, no tile mirror to download
  /// map data from, and none downloaded (a fork or CI build).
  noData,
}

/// How many routes the on-device router runs at the same time.
///
/// Two where the phone has four cores or more: the loop search's candidates
/// and the legs of a plan then route side by side, each in an isolate with
/// its own node graph (up to the 64 MB memory class each, spawned only when
/// two requests overlap). One in the browser, where the router runs on the
/// page's own thread, and on a phone with fewer cores.
int onDeviceRoutingWorkers({bool web = kIsWeb, int? processors}) {
  if (web) return 1;
  return (processors ?? Platform.numberOfProcessors) >= 4 ? 2 : 1;
}

/// [RoutingAvailability] now.
@Riverpod(keepAlive: true)
RoutingAvailability routingAvailability(Ref ref) {
  if (ref.watch(routingBackendProvider) != null) {
    return RoutingAvailability.ready;
  }
  final onDevice = ref.watch(onDeviceRoutingProvider);
  if (onDevice.hasValue) return RoutingAvailability.noData;
  return onDevice.hasError
      ? RoutingAvailability.failed
      : RoutingAvailability.loading;
}

/// Whether routes may be computed on the device right now.
///
/// On the device the loop search's candidates run as many at a time as the
/// router has isolates ([onDeviceRoutingWorkers]), not three.
@Riverpod(keepAlive: true)
bool onDeviceRoutingActive(Ref ref) {
  final backend = ref.watch(routingBackendProvider);
  return backend is CompositeRoutingBackend && backend.local != null;
}

/// A routing backend asked for the upstream profile wherever the app asks
/// for Velorki's own variant of it: `velorki-trekking` goes out as
/// `trekking`. For a routing server that has not been redeployed with
/// `brouter/profiles`, which knows the upstream names only.
class UpstreamProfiles implements RoutingBackend {
  /// Wraps [inner].
  const UpstreamProfiles(this.inner);

  /// The backend the queries go to.
  final RoutingBackend inner;

  /// The prefix of Velorki's own profile names.
  static const String variantPrefix = 'velorki-';

  @override
  Future<RouteResult> route(RouteQuery query, {CancelToken? cancel}) =>
      inner.route(
        query.profile.startsWith(variantPrefix)
            ? query.copyWith(
                profile: query.profile.substring(variantPrefix.length),
              )
            : query,
        cancel: cancel,
      );
}
