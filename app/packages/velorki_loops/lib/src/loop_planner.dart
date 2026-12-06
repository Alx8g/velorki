import 'dart:async';
import 'dart:math' as math;

import 'package:velorki_brouter/velorki_brouter.dart';

import 'loop_request.dart';
import 'quality.dart';
import 'scorer.dart';
import 'spurs.dart';
import 'strategies.dart';

/// One routed and scored loop: the query that produced it, the route itself
/// and its score.
class LoopCandidate {
  /// Creates a candidate.
  const LoopCandidate({
    required this.query,
    required this.result,
    required this.score,
    required this.strategy,
    required this.quality,
    this.farFromTarget = false,
  });

  /// The query that produced [result].
  final RouteQuery query;

  /// The routed geometry and its statistics.
  final RouteResult result;

  /// How good it is; lower [LoopScore.total] is better.
  final LoopScore score;

  /// Which [CandidateStrategy] proposed it.
  final String strategy;

  /// What the geometry is made of: beeline metres and repeated metres. The
  /// planner's [LoopFilter] has already accepted this one.
  final LoopQuality quality;

  /// Whether this one misses the requested distance by more than
  /// [LoopFilter.maxLengthError] and is only being shown because the search
  /// ended — retries spent or the deadline reached — without a materially
  /// clean loop at the right distance.
  ///
  /// The planner never emits one of these once a materially clean loop at
  /// the right distance has been shown, so a `true` here says "this is the
  /// best that was reachable", which is worth a line in the log.
  final bool farFromTarget;

  @override
  String toString() =>
      'LoopCandidate($strategy, '
      '${(result.lengthM / 1000).toStringAsFixed(1)} km, '
      'score ${score.total.toStringAsFixed(3)}'
      '${farFromTarget ? ', far from the target' : ''})';
}

/// Generates loop candidates, routes them and keeps the best few.
///
/// The planner is the whole "smart loops" feature: no model, just candidate
/// generation, real routing and a weighted score.
class LoopPlanner {
  /// Creates a planner.
  ///
  /// [strategies] defaults to all three built-in strategies. [scorer] is
  /// optional because the weights depend on the rider's [LoopPrefs], which
  /// arrive with the request; when it is `null` a `RouteScorer(request.prefs)`
  /// is built per call, which is what the app wants. Pass one explicitly only
  /// to pin the weights in a test.
  LoopPlanner({
    required this.backend,
    List<CandidateStrategy>? strategies,
    this.scorer,
    this.concurrency = 3,
    this.timeout = const Duration(seconds: 25),
    this.maxCandidates = 12,
    this.topN = 3,
    this.filter = const LoopFilter(),
    this.maxRetries = 3,
    this.enough,
  }) : strategies =
           strategies ??
           <CandidateStrategy>[
             const RoundtripStrategy(),
             const ViaOutAndBackStrategy(),
             PerimeterStrategy(),
           ];

  /// Where the routes come from.
  final RoutingBackend backend;

  /// The candidate generators, tried in order.
  final List<CandidateStrategy> strategies;

  /// Fixed scorer, or `null` to derive one from each request.
  final RouteScorer? scorer;

  /// How many routing requests may be in flight at once.
  final int concurrency;

  /// Deadline for the whole planning run; queries still running are cancelled
  /// with [timeoutReason].
  final Duration timeout;

  /// The [CancelToken.reason] the planner cancels its requests with when
  /// [timeout] runs out, so a caller can tell a search cut short by the
  /// deadline from one that simply found nothing.
  static const String timeoutReason = 'planning timed out';

  /// Upper bound on the number of queries taken from the strategies.
  final int maxCandidates;

  /// How many candidates [plan] returns.
  final int topN;

  /// What a routed candidate has to look like to count as a loop at all.
  final LoopFilter filter;

  /// How often a query that failed to route, came back as something the
  /// [filter] rejected, or answered too far from the requested distance
  /// ([LoopFilter.tooFarFromTarget]), is tried again with a rotated bearing
  /// and a corrected radius ([retryQuery]). Zero switches retrying off.
  ///
  /// The first rotation is always tried. Past that a strategy only keeps
  /// turning the wheel while it has produced **nothing** — a coastal start
  /// where every invented bearing runs into the sea needs three rotations to
  /// find land, and a strategy that already has a loop to show does not need
  /// to spend the deadline on more.
  final int maxRetries;

  /// How many materially clean loops at the distance asked for end the
  /// search: the requests still running are cancelled with [enoughReason] and
  /// nothing more is tried. `null` tries everything. A direction that is going
  /// to come back as no loop is often the slowest to route (a circle point in
  /// water that snaps to the far shore sends the route round by a bridge), so
  /// the last routings of a search are usually the costly, useless ones.
  ///
  /// A material reversed stem does not count here. It is still emitted and
  /// ranked — it may be the only loop the network offers — but it does not end
  /// the search before directions without one have been tried. It does not
  /// trigger an extra retry either. That is deliberately quality over search
  /// speed: no spur-specific request is added, but in a spur-prone network
  /// early cancellation engages less often. When the rider explicitly allows
  /// the same way back, geometry cannot tell an intentional out-and-back from
  /// a spur, so every candidate counts as before.
  final int? enough;

  /// The [CancelToken.reason] the planner cancels its requests with once
  /// [enough] loops are found.
  static const String enoughReason = 'enough loops found';

  /// Routes and scores candidates and returns the best [topN], best first.
  ///
  /// Queries that fail to route are skipped, so a partial network or an
  /// unroutable direction degrades the result instead of breaking it, and so
  /// are results the [filter] does not consider loops. Either is retried with
  /// a rotated bearing, and a strategy that has produced nothing at all keeps
  /// rotating up to [maxRetries] times. Returns an empty list when nothing
  /// routed.
  ///
  /// A loop that routed fine but missed the requested distance by more than
  /// [LoopFilter.maxLengthError] is held back rather than skipped: the same
  /// query is asked again with the radius corrected towards the target, and
  /// the held candidate is only shown once the retries are spent if no
  /// materially clean loop at the target distance came back. The scorer then
  /// arbitrates between it and any spurred at-target loop, so the answer is
  /// never empty when something routed and passed the [filter].
  Future<List<LoopCandidate>> plan(LoopRequest request) async {
    final found = await planStream(request).toList();
    found.sort((a, b) => a.score.total.compareTo(b.score.total));
    return found.length <= topN ? found : found.sublist(0, topN);
  }

  /// The same work as [plan], but each candidate is emitted as soon as it is
  /// routed and scored, so the UI can draw them while the rest are still
  /// running.
  ///
  /// The order is completion order, **not** score order; the caller sorts.
  Stream<LoopCandidate> planStream(LoopRequest request) {
    final out = StreamController<LoopCandidate>();
    out.onListen = () {
      unawaited(_run(request, out));
    };
    return out.stream;
  }

  Future<void> _run(
    LoopRequest request,
    StreamController<LoopCandidate> out,
  ) async {
    try {
      await _search(request, out);
    } catch (_) {
      // Whatever went wrong, the caller is waiting for the stream to end:
      // it gets what was found so far rather than a search that never ends.
    } finally {
      if (!out.isClosed) await out.close();
    }
  }

  Future<void> _search(
    LoopRequest request,
    StreamController<LoopCandidate> out,
  ) async {
    final scorer = this.scorer ?? RouteScorer(request.prefs);
    final pending = await _collectQueries(request);
    if (pending.isEmpty) {
      await out.close();
      return;
    }

    final cancel = CancelToken();
    final deadline = Timer(timeout, () => cancel.cancel(timeoutReason));
    var next = 0;

    final accepted = <String, int>{};
    // Loops that are real loops but the wrong length: kept aside in case the
    // retries find nothing materially clean at the requested distance.
    final held = <LoopCandidate>[];
    var materiallyCleanShown = false;
    var cleanEnough = 0;

    // Queues another attempt at an entry, with the bearing rotated and the
    // radius corrected by what the result (when there is one) came back as.
    void retry(_PendingQuery entry, RouteResult? result) {
      if (entry.attempt >= maxRetries || cancel.isCancelled) return;
      // Everything gets one rotation; only a strategy with nothing to show
      // keeps going, since by then its own queries have all been answered.
      if (entry.attempt >= 1 && (accepted[entry.strategy] ?? 0) > 0) return;
      final RouteQuery? again;
      try {
        again = retryQuery(request, entry.query, result: result);
      } catch (_) {
        return;
      }
      if (again == null) return;
      pending.add(
        _PendingQuery(again, entry.strategy, attempt: entry.attempt + 1),
      );
    }

    Future<void> worker() async {
      while (!cancel.isCancelled) {
        final i = next++;
        if (i >= pending.length) return;
        late final _PendingQuery entry;
        try {
          entry = pending[i];
          final result = await backend.route(entry.query, cancel: cancel);
          if (out.isClosed) return;
          final quality = LoopQuality.of(
            result,
            waypoints: syntheticPoints(request, entry.query),
          );
          final rejected = filter.reject(
            quality,
            ridesBackTheSameWay: entry.query.allowSameWayBack,
          );
          if (rejected != null) {
            // Not a loop: a beeline over water, the same road twice, or a
            // waypoint the engine had to snap somewhere else entirely. Ask
            // again in another direction rather than offering the rider this.
            retry(entry, result);
            continue;
          }
          final tooFar = filter.tooFarFromTarget(
            quality,
            targetM: request.targetM,
          );
          final candidate = LoopCandidate(
            query: entry.query,
            result: result,
            score: scorer.score(
              result,
              targetM: request.targetM,
              reversedStems: quality.reversedStems,
            ),
            strategy: entry.strategy,
            quality: quality,
            farFromTarget: tooFar != null,
          );
          if (tooFar != null) {
            // A loop, but not the distance that was asked for: a 30 km
            // request answered with 38 km. Hold it as a fallback and spend
            // the retry on the same query with the radius scaled by
            // target / length, which is what lands on the right ring.
            held.add(candidate);
            retry(entry, result);
            continue;
          }
          // A material spur still counts as accepted. This is a deliberate
          // cost/quality decision: once a strategy has anything showable it
          // does not keep rotating past its first retry, even when that loop
          // is spurred. Together with the absence of spur-triggered retries
          // it bounds the search cost; only early termination treats the spur
          // as not materially clean.
          accepted[entry.strategy] = (accepted[entry.strategy] ?? 0) + 1;
          // RouteQuery's library-level default is allowSameWayBack=true for
          // BRouter compatibility; the loop strategies built here explicitly
          // pass false. A custom strategy that leaves the default is treated
          // as having asked for the out-and-back shape.
          final materiallyClean =
              entry.query.allowSameWayBack ||
              !isMaterialReversedStem(quality.reversedStems);
          if (materiallyClean) {
            materiallyCleanShown = true;
            cleanEnough++;
          }
          out.add(candidate);
          final enough = this.enough;
          if (enough != null && cleanEnough >= enough && !cancel.isCancelled) {
            cancel.cancel(enoughReason);
          }
        } on RoutingException catch (e) {
          // A candidate that does not route is simply not a candidate — but a
          // direction with no road in it is worth one more try, rotated.
          if (e.kind == RoutingErrorKind.noRoute) retry(entry, null);
        } catch (_) {
          // Neither is one whose answer we cannot make sense of.
        }
      }
    }

    final workers = math.max(1, math.min(concurrency, pending.length));
    try {
      await Future.wait(List.generate(workers, (_) => worker()));
    } finally {
      deadline.cancel();
    }

    // Every retry is spent and nothing materially clean came back at the
    // distance that was asked for. Show the held loops as well, best first:
    // a clean 38 km answer to a 30 km request can outrank a spurred 30 km
    // one, and either beats an empty sheet.
    if (!materiallyCleanShown && held.isNotEmpty && !out.isClosed) {
      held.sort((a, b) => a.score.total.compareTo(b.score.total));
      for (final candidate in held) {
        out.add(candidate);
      }
    }

    deadline.cancel();
    if (!cancel.isCancelled) cancel.cancel('planning finished');
    await out.close();
  }

  Future<List<_PendingQuery>> _collectQueries(LoopRequest request) async {
    final out = <_PendingQuery>[];
    for (final strategy in strategies) {
      if (out.length >= maxCandidates) break;
      try {
        await for (final query in strategy.queries(request)) {
          out.add(_PendingQuery(query, strategy.name));
          if (out.length >= maxCandidates) break;
        }
      } catch (_) {
        // A strategy that cannot propose is a strategy with no candidates,
        // like a query that does not route; what it proposed before it
        // failed is still tried, and so are the other strategies.
      }
    }
    return out;
  }
}

class _PendingQuery {
  const _PendingQuery(this.query, this.strategy, {this.attempt = 0});
  final RouteQuery query;
  final String strategy;

  /// 0 for a query a strategy proposed, 1 for its first retry.
  final int attempt;
}
