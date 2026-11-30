// BRouter.routeAlternatives: every alternative from one run of the engine,
// each the same bytes as routeQuery with that alternativeidx. The last one
// asked for is held to the oracle's recording of the real 1.7.10 server, the
// earlier ones to routeQuery (itself held to the oracle by the corpus).

import 'dart:convert';

import 'package:brouter_dart/brouter_dart.dart';
import 'package:test/test.dart';

import 'corpus_support.dart';
import 'mapaccess_support.dart';

int _alternativeIdx(String query) {
  final m = RegExp(r'alternativeidx=(\d)').firstMatch(query);
  return m == null ? 0 : int.parse(m.group(1)!);
}

String _withAlternative(String query, int idx) =>
    query.contains('alternativeidx=')
    ? query.replaceFirst(RegExp(r'alternativeidx=\d'), 'alternativeidx=$idx')
    : '$query&alternativeidx=$idx';

void main() {
  final skip = tilesMissing;
  final corpus = skip == null ? loadCorpus() : <CorpusCase>[];

  test('the corpus has cases for every alternative', () {
    final idx = {for (final c in corpus) _alternativeIdx(c.query)};
    expect(idx, containsAll(<int>[0, 1, 2, 3]));
  }, skip: skip);

  group('the alternative asked for last is the oracle\'s bytes', () {
    for (final c in corpus) {
      final k = _alternativeIdx(c.query);
      test('${c.id} (alternative $k)', () async {
        final bodies = await oracleRouter().routeAlternatives(
          c.query,
          count: k + 1,
        );
        expect(bodies, hasLength(k + 1));
        final diff = firstDifference(
          utf8.encode(bodies[k]),
          c.responseFile.readAsBytesSync(),
        );
        expect(diff, isNull, reason: diff);
      });
    }
  }, skip: skip);

  group('the earlier ones are what routeQuery returns for them', () {
    // Every fourth case, in GeoJSON and in GPX: GPX writes the messages of
    // every alternative found up to that one.
    for (final c in [for (var i = 0; i < corpus.length; i += 4) corpus[i]]) {
      for (final format in ['geojson', 'gpx']) {
        test('${c.id} as $format', () async {
          final query = c.query.replaceFirst(
            RegExp(r'format=\w+'),
            'format=$format',
          );
          final router = oracleRouter();
          final bodies = await router.routeAlternatives(query);
          expect(bodies, isNotEmpty);
          for (var i = 0; i < bodies.length; i++) {
            expect(
              bodies[i],
              await router.routeQuery(_withAlternative(query, i)),
              reason: 'alternative $i',
            );
          }
          if (bodies.length < 4) {
            // fewer found: the next one fails on its own too
            await expectLater(
              router.routeQuery(_withAlternative(query, bodies.length)),
              throwsA(isA<RoutingException>()),
            );
          }
        });
      }
    }
  }, skip: skip);

  test('count is 1 to 4', () {
    final router = BRouter(segmentsDir: segmentsDir, profilesDir: profilesDir);
    expect(() => router.routeAlternatives('x', count: 0), throwsArgumentError);
    expect(() => router.routeAlternatives('x', count: 5), throwsArgumentError);
  });

  test('a route that cannot be found fails as routeQuery fails', () async {
    final router = oracleRouter();
    // Atlantic, far off both tiles
    const query =
        'lonlats=-30.0,40.0|-30.1,40.1&profile=trekking&format=geojson';
    Object? single;
    try {
      await router.routeQuery(query);
    } on RoutingException catch (e) {
      single = e.message;
    }
    expect(single, isNotNull);
    await expectLater(
      router.routeAlternatives(query),
      throwsA(
        isA<RoutingException>().having((e) => e.message, 'message', single),
      ),
    );
  }, skip: skip);
}
