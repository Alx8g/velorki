import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/map/presentation/stops_download_chip.dart';

import '../../support/app.dart';
import '../../support/format.dart';

Future<void> _pumpChip(
  WidgetTester tester, {
  required bool downloading,
  double? progress,
}) async {
  await tester.pumpWidget(
    testApp(
      home: Scaffold(
        body: Center(
          child: StopsDownloadChip(
            onDownload: () {},
            downloading: downloading,
            progress: progress,
            onClose: () {},
            onCancel: () {},
          ),
        ),
      ),
    ),
  );
}

final Finder _percent = find.byKey(const ValueKey('download-percent'));

void main() {
  testWidgets('a running download shows how far it is as a number', (
    tester,
  ) async {
    await _pumpChip(tester, downloading: true, progress: 0.42);
    expect(find.text(l10n.mapOfflineDownloading), findsOneWidget);
    expect(find.text(testPercent(0.42)), findsOneWidget);
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      0.42,
    );
    expectNoClippedText(tester);

    // The number follows the download.
    await _pumpChip(tester, downloading: true, progress: 0.07);
    expect(find.text(testPercent(0.07)), findsOneWidget);
    expect(find.text(testPercent(0.42)), findsNothing);
  });

  testWidgets('the number is rounded down, never 100 % before the end', (
    tester,
  ) async {
    await _pumpChip(tester, downloading: true, progress: 0.999);
    expect(find.text(testPercent(0.99)), findsOneWidget);
    await _pumpChip(tester, downloading: true, progress: 0.426);
    expect(find.text(testPercent(0.42)), findsOneWidget);
    await _pumpChip(tester, downloading: true, progress: 0);
    expect(find.text(testPercent(0)), findsOneWidget);
    await _pumpChip(tester, downloading: true, progress: 1);
    expect(find.text(testPercent(1)), findsOneWidget);
  });

  testWidgets('no number while the size is unknown or nothing runs', (
    tester,
  ) async {
    await _pumpChip(tester, downloading: true);
    expect(find.text(l10n.mapOfflineDownloading), findsOneWidget);
    expect(_percent, findsNothing);

    await _pumpChip(tester, downloading: false, progress: 0.5);
    expect(find.text(l10n.mapStopsDownload), findsOneWidget);
    expect(_percent, findsNothing);
  });

  testWidgets('the number fits beside the message on a narrow phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pumpChip(tester, downloading: true, progress: 0.42);
    expect(_percent, findsOneWidget);
    expectNoClippedText(tester);
  });
}
