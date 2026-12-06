import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/recording/domain/recording_snapshot.dart';
import 'package:velorki/features/recording/domain/recording_state.dart';
import 'package:velorki/features/recording/domain/ride.dart';

final DateTime _start = DateTime.utc(2026, 9, 12, 10);

RecordingState _state({List<RidePause> pauses = const <RidePause>[]}) =>
    RecordingState(
      rideId: 'ride-1',
      startedAt: _start,
      status: pauses.isNotEmpty && pauses.last.endedAt == null
          ? RecordingStatus.paused
          : RecordingStatus.active,
      pauses: pauses,
    );

void main() {
  test('the service generation round-trips and copies with the state', () {
    final state = _state().copyWith(serviceGeneration: 'generation-1');

    expect(RecordingState.fromJson(state.toJson()), state);
    expect(
      state.copyWith(status: RecordingStatus.paused).serviceGeneration,
      'generation-1',
    );
    expect(
      state.copyWith(serviceGeneration: 'generation-2').serviceGeneration,
      'generation-2',
    );
  });

  group('withInterruptionSeam', () {
    test('bounds the dead time by the last evidence and the restart', () {
      final evidence = _start.add(const Duration(seconds: 4));
      final restarted = _start.add(const Duration(seconds: 9));

      final state = _state().withInterruptionSeam(
        lastEvidenceAt: evidence,
        restartedAt: restarted,
      );

      expect(state.pauses, hasLength(1));
      expect(state.pauses.single.seam, isTrue);
      expect(state.pauses.single.startedAt, evidence);
      expect(state.pauses.single.endedAt, restarted);
      expect(state.pauses.single.toJson().containsKey('automatic'), isFalse);
    });

    test('keeps an open automatic pause last beside the seam', () {
      final automatic = RidePause.automatic(
        startedAt: _start.add(const Duration(seconds: 3)),
      );

      final state = _state(pauses: [automatic]).withInterruptionSeam(
        lastEvidenceAt: _start.add(const Duration(seconds: 2)),
        restartedAt: _start.add(const Duration(seconds: 8)),
      );

      expect(state.pauses, hasLength(2));
      expect(state.pauses.first.seam, isTrue);
      expect(state.pauses.last, automatic);
      expect(state.pauses.last.endedAt, isNull);
    });

    test('marks dead time inside a manual pause explicitly too', () {
      final manual = RidePause.manual(
        startedAt: _start.add(const Duration(seconds: 3)),
      );

      final state = _state(pauses: [manual]).withInterruptionSeam(
        lastEvidenceAt: _start.add(const Duration(seconds: 2)),
        restartedAt: _start.add(const Duration(seconds: 8)),
      );

      expect(state.pauses, hasLength(2));
      expect(state.pauses.first.seam, isTrue);
      expect(state.pauses.last, manual);
    });

    test('does not duplicate a seam that already covers the boundary', () {
      final seam = RidePause.seam(
        startedAt: _start.add(const Duration(seconds: 2)),
        endedAt: _start.add(const Duration(seconds: 7)),
      );
      final before = _state(pauses: [seam]);

      final after = before.withInterruptionSeam(
        lastEvidenceAt: _start.add(const Duration(seconds: 2)),
        restartedAt: _start.add(const Duration(seconds: 8)),
      );

      expect(after.pauses, before.pauses);
    });

    test('an equal restart timestamp still cuts the boundary', () {
      final evidence = _start.add(const Duration(seconds: 4));

      final state = _state().withInterruptionSeam(
        lastEvidenceAt: evidence,
        restartedAt: evidence,
      );

      expect(state.pauses, hasLength(1));
      expect(state.pauses.single.startedAt, evidence);
      expect(
        state.pauses.single.endedAt,
        evidence.add(const Duration(microseconds: 1)),
      );
    });

    test('a backwards restart timestamp writes no impossible seam', () {
      final evidence = _start.add(const Duration(seconds: 4));

      final state = _state().withInterruptionSeam(
        lastEvidenceAt: evidence,
        restartedAt: evidence.subtract(const Duration(seconds: 1)),
      );

      expect(state.pauses, isEmpty);
    });

    test('without timestamped evidence there is no bound to write down', () {
      final state = _state().withInterruptionSeam(
        lastEvidenceAt: null,
        restartedAt: _start.add(const Duration(seconds: 8)),
      );

      expect(state.pauses, isEmpty);
    });
  });
}
