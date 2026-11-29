import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/features/recording/application/recording_controller.dart';
import 'package:velorki/features/recording/data/recording_journal.dart';
import 'package:velorki/features/recording/data/recording_service.dart';
import 'package:velorki/features/recording/domain/recording_snapshot.dart';
import 'package:velorki/features/recording/domain/recording_state.dart';
import 'package:velorki_geo/velorki_geo.dart';

import 'support/fakes.dart';

RecordingSnapshot _snapshot({
  RecordingStatus status = RecordingStatus.active,
  List<LatLng> newPoints = const <LatLng>[],
}) => RecordingSnapshot(
  rideId: 'ride-1',
  status: status,
  startedAt: DateTime.utc(2026, 9, 12, 10),
  lastPosition: newPoints.isEmpty ? null : newPoints.last,
  pointCount: 0,
  newPoints: newPoints,
);

void main() {
  late FakeRecordingService service;
  late Directory directory;
  late RecordingStore store;
  late ProviderContainer container;

  Future<void> harness() async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    service = FakeRecordingService();
    directory = Directory.systemTemp.createTempSync('velorki_controller_test');
    store = RecordingStore(directory);
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        recordingServiceProvider.overrideWithValue(service),
        recordingStoreProvider.overrideWithValue(Future.value(store)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(service.dispose);
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    // The shell keeps the controller alive in the app; the test does the same.
    container.listen(recordingControllerProvider, (_, _) {});
  }

  test('appends exact points in order across pause and resume, then clears '
      'on finish', () async {
    await harness();
    final controller = container.read(recordingControllerProvider.notifier);
    RecordingUiState state() => container.read(recordingControllerProvider);
    const p1 = LatLng(47.0, 8.0);
    const p2 = LatLng(47.1, 8.1);
    const p3 = LatLng(47.2, 8.2);
    const p4 = LatLng(47.3, 8.3);

    await controller.start(notificationTitle: 'Recording');
    service.emit(_snapshot(newPoints: const <LatLng>[p1, p2]));
    await pumpEventQueue();
    expect(state().track, <LatLng>[p1, p2]);

    await controller.pause();
    service.emit(
      _snapshot(status: RecordingStatus.paused, newPoints: const <LatLng>[]),
    );
    await pumpEventQueue();
    expect(state().track, <LatLng>[p1, p2]);

    await controller.resume();
    service.emit(_snapshot(newPoints: const <LatLng>[p3]));
    await pumpEventQueue();
    expect(state().track, <LatLng>[p1, p2, p3]);
    final before = state().track;

    service.emit(_snapshot(newPoints: const <LatLng>[p4]));
    await pumpEventQueue();
    expect(state().track, <LatLng>[p1, p2, p3, p4]);
    // The earlier Riverpod state still means exactly what it meant when it
    // was published: appending did not mutate its view.
    expect(before, <LatLng>[p1, p2, p3]);
    expect(state().track.series, same(before.series));

    await controller.stop(rideName: 'Ride');
    expect(state().track, isEmpty);
    expect(state().snapshot, isNull);
    expect(service.calls, containsAllInOrder(<String>['pause', 'resume']));
  });

  test('resuming an interrupted recording restores the journal before new '
      'points, and discarding clears it', () async {
    await harness();
    final controller = container.read(recordingControllerProvider.notifier);
    RecordingUiState state() => container.read(recordingControllerProvider);
    const j1 = LatLng(48.0, 11.0);
    const j2 = LatLng(48.1, 11.1);
    const p3 = LatLng(48.2, 11.2);
    final recording = RecordingState(
      rideId: 'ride-1',
      startedAt: DateTime.utc(2026, 9, 12, 10),
      status: RecordingStatus.active,
    );
    await store.writeJournal('ride-1', <TrackPoint>[
      TrackPoint(j1, time: DateTime.utc(2026, 9, 12, 10)),
      TrackPoint(j2, time: DateTime.utc(2026, 9, 12, 10, 1)),
    ]);

    await controller.resumeInterrupted(
      recording,
      notificationTitle: 'Recording',
    );
    expect(state().track, <LatLng>[j1, j2]);

    service.emit(_snapshot(newPoints: const <LatLng>[p3]));
    await pumpEventQueue();
    expect(state().track, <LatLng>[j1, j2, p3]);

    service.haltedRecording = recording;
    final halted = await controller.halt();
    expect(halted, same(recording));
    await controller.discardInterrupted(recording);
    expect(state().track, isEmpty);
    expect(state().busy, isFalse);
  });
}
