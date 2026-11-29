import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/map/data/maplibre_map_controller.dart';

void main() {
  group('tolerateMapGone', () {
    test('a map whose activity was recreated is nothing to report', () async {
      await expectLater(
        tolerateMapGone(
          () async => throw PlatformException(
            code: 'MAP_NOT_READY',
            message: 'Map is not ready (activity may have been recreated)',
          ),
        ),
        completes,
      );
    });

    test(
      'a style still loading after a theme change is nothing to report',
      () async {
        await expectLater(
          tolerateMapGone(
            () async => throw PlatformException(
              code: 'STYLE_NOT_READY',
              message: 'Style is null or not fully loaded.',
            ),
          ),
          completes,
        );
      },
    );

    test('a layer the style already has is nothing to report', () async {
      await expectLater(
        tolerateMapGone(
          () async => throw PlatformException(
            code: 'LAYER_ALREADY_EXISTS',
            message: 'Layer already exists',
            details: 'Layer with id velorki-route-main-casing already exists.',
          ),
        ),
        completes,
      );
    });

    test('a source the style already has is nothing to report', () async {
      await expectLater(
        tolerateMapGone(
          () async => throw PlatformException(
            code: 'SOURCE_ALREADY_EXISTS',
            message: 'Source already exists',
            details: 'Source with id velorki-route already exists.',
          ),
        ),
        completes,
      );
    });

    test(
      'an "already exists" under another code is nothing to report',
      () async {
        await expectLater(
          tolerateMapGone(
            () async => throw PlatformException(
              code: 'error',
              message: 'Layer velorki-route-main-casing already exists',
            ),
          ),
          completes,
        );
      },
    );

    test('a map already disposed is nothing to report', () async {
      await expectLater(
        tolerateMapGone(
          () async => throw PlatformException(
            code: 'MAP_DISPOSED',
            message: 'The map was disposed before the call reached it.',
          ),
        ),
        completes,
      );
    });

    test('a source iOS dropped mid-attach is nothing to report', () async {
      await expectLater(
        tolerateMapGone(
          () async => throw PlatformException(
            code: 'SOURCE_NOT_FOUND',
            message:
                "Source 'velorki-position' does not exist in the current "
                'style.',
          ),
        ),
        completes,
      );
    });

    test('a torn-down method channel is nothing to report', () async {
      await expectLater(
        tolerateMapGone(
          () async => throw MissingPluginException(
            'No implementation found for method circleLayer#add',
          ),
        ),
        completes,
      );
    });

    test('any other platform error still surfaces', () async {
      await expectLater(
        tolerateMapGone(
          () async =>
              throw PlatformException(code: 'error', message: 'style broken'),
        ),
        throwsA(isA<PlatformException>()),
      );
    });

    test('a call that works is passed through', () async {
      var ran = false;
      await tolerateMapGone(() async => ran = true);
      expect(ran, isTrue);
    });

    test('says whether the write reached the map', () async {
      expect(await tolerateMapGone(() async {}), isTrue);
      expect(
        await tolerateMapGone(
          () async => throw PlatformException(code: 'MAP_DISPOSED'),
        ),
        isFalse,
      );
    });
  });

  group('styleRead', () {
    test('a read the plugin never answers fails as a style that is gone', () {
      fakeAsync((async) {
        Object? error;
        styleRead(Completer<List<String>>().future)
            .then<void>((_) {}, onError: (Object e) => error = e);
        async.elapse(styleReadTimeout - const Duration(milliseconds: 1));
        expect(error, isNull);
        async.elapse(const Duration(milliseconds: 1));
        expect(
          error,
          isA<PlatformException>().having(
            isStyleGoneError,
            'is a style gone',
            isTrue,
          ),
        );
      });
    });

    test('an answer comes through as it is', () async {
      expect(await styleRead(Future.value(<String>['velorki-stops'])), [
        'velorki-stops',
      ]);
    });
  });
}
