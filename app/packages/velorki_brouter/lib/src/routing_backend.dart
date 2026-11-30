import 'route_query.dart';
import 'route_result.dart';
import 'routing_exception.dart';

/// Anything that can turn a [RouteQuery] into a [RouteResult].
///
/// The app talks only to this interface, so the HTTP backend, the future
/// on-device `brouter_dart` engine and the fakes in the tests are
/// interchangeable.
abstract class RoutingBackend {
  /// Computes a route.
  ///
  /// Throws [RoutingException] on every failure, including cancellation
  /// through [cancel].
  Future<RouteResult> route(RouteQuery q, {CancelToken? cancel});
}

/// A [RoutingBackend] that computes several alternatives of a route at once.
///
/// BRouter computes alternatives 0 to n - 1 on the way to alternative n and
/// returns only that one; a backend that can keep them all serves the first
/// four alternatives for the cost of the fourth alone.
abstract interface class AlternativesRoutingBackend implements RoutingBackend {
  /// Alternatives 0 to [count] - 1 of [q] (whose own
  /// [RouteQuery.alternativeIdx] is ignored), each what [route] returns for
  /// it: fewer when the engine finds fewer.
  ///
  /// Throws [RoutingException] when even the first fails, and on
  /// cancellation through [cancel].
  Future<List<RouteResult>> routeAlternatives(
    RouteQuery q, {
    int count = 4,
    CancelToken? cancel,
  });
}

/// Alternatives 0 to [count] - 1 of [q] from [backend]: in one go where it
/// is an [AlternativesRoutingBackend], else one request each, up to the
/// first that fails.
///
/// Throws [RoutingException] when the first alternative fails, and on
/// cancellation.
Future<List<RouteResult>> routeAlternatives(
  RoutingBackend backend,
  RouteQuery q, {
  int count = 4,
  CancelToken? cancel,
}) async {
  if (backend is AlternativesRoutingBackend) {
    return backend.routeAlternatives(q, count: count, cancel: cancel);
  }
  final out = <RouteResult>[];
  for (var i = 0; i < count; i++) {
    try {
      out.add(
        await backend.route(q.copyWith(alternativeIdx: i), cancel: cancel),
      );
    } on RoutingException catch (e) {
      // A missing alternative is normal: BRouter serves fewer than four for
      // many routes.
      if (out.isEmpty || e.kind == RoutingErrorKind.cancelled) rethrow;
      break;
    }
  }
  return out;
}
