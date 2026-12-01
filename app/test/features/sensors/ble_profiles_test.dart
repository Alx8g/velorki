import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/sensors/domain/ble_profiles.dart';
import 'package:velorki/features/sensors/domain/sensor_reading.dart';

/// A CSC packet with wheel data only.
List<int> _wheel(int revolutions, int eventTime) => <int>[
  0x01,
  ..._le32(revolutions),
  ..._le16(eventTime),
];

/// A CSC packet with crank data only.
List<int> _crank(int revolutions, int eventTime) => <int>[
  0x02,
  ..._le16(revolutions),
  ..._le16(eventTime),
];

/// A Cycling Power packet with crank data.
List<int> _powerCrank(int powerW, int revolutions, int eventTime) => <int>[
  ..._le16(0x20),
  ..._le16(powerW),
  ..._le16(revolutions),
  ..._le16(eventTime),
];

List<int> _le16(int value) => <int>[value & 0xFF, (value >> 8) & 0xFF];

List<int> _le32(int value) => <int>[
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
];

/// Ticks of the 1/1024 s clock in [seconds].
int _ticks(double seconds) => (seconds * 1024).round();

void main() {
  final at = DateTime.utc(2026, 9, 18, 9);

  group('heart rate measurement', () {
    test('reads an 8-bit rate', () {
      expect(parseHeartRateMeasurement(<int>[0x00, 62]), 62);
      expect(parseHeartRateMeasurement(<int>[0x00, 255]), 255);
    });

    test('reads a 16-bit rate when flags bit 0 is set', () {
      expect(parseHeartRateMeasurement(<int>[0x01, 0x2C, 0x01]), 300);
    });

    test('ignores the energy and RR fields that follow', () {
      // Flags: 16-bit rate, energy expended present, RR intervals present.
      expect(
        parseHeartRateMeasurement(<int>[
          0x19,
          0x96,
          0x00,
          0x40,
          0x06,
          0x01,
          0x02,
        ]),
        150,
      );
    });

    test('ignores the sensor contact bits', () {
      // Contact supported and not detected: still a heart rate.
      expect(parseHeartRateMeasurement(<int>[0x04, 88]), 88);
      expect(parseHeartRateMeasurement(<int>[0x06, 88]), 88);
    });

    test('refuses a packet shorter than its flags promise', () {
      expect(parseHeartRateMeasurement(const <int>[]), isNull);
      expect(parseHeartRateMeasurement(<int>[0x00]), isNull);
      expect(parseHeartRateMeasurement(<int>[0x01, 0x96]), isNull);
    });
  });

  group('csc measurement', () {
    test('reads wheel data', () {
      final measurement = parseCscMeasurement(_wheel(1000, 2048))!;
      expect(measurement.wheelRevolutions, 1000);
      expect(measurement.wheelEventTime, 2048);
      expect(measurement.hasCrank, isFalse);
    });

    test('reads crank data', () {
      final measurement = parseCscMeasurement(_crank(40, 512))!;
      expect(measurement.crankRevolutions, 40);
      expect(measurement.crankEventTime, 512);
      expect(measurement.hasWheel, isFalse);
    });

    test('reads both, crank after wheel', () {
      final measurement = parseCscMeasurement(<int>[
        0x03,
        ..._le32(7),
        ..._le16(1024),
        ..._le16(3),
        ..._le16(2048),
      ])!;
      expect(measurement.wheelRevolutions, 7);
      expect(measurement.wheelEventTime, 1024);
      expect(measurement.crankRevolutions, 3);
      expect(measurement.crankEventTime, 2048);
    });

    test('refuses an empty packet, one with no flags set, and a short one', () {
      expect(parseCscMeasurement(const <int>[]), isNull);
      expect(parseCscMeasurement(<int>[0x00]), isNull);
      expect(parseCscMeasurement(<int>[0x01, 1, 2, 3]), isNull);
      expect(
        parseCscMeasurement(<int>[0x03, ..._le32(7), ..._le16(1024), 1]),
        isNull,
      );
    });
  });

  group('csc tracker', () {
    test('has nothing to say about the first packet', () {
      expect(
        CscTracker().add(_wheel(10, 1024), at: at, wheelCircumferenceM: 2.105),
        isNull,
      );
    });

    test('derives a speed from one wheel turn a second', () {
      final tracker = CscTracker()
        ..add(_wheel(10, 1024), at: at, wheelCircumferenceM: 2.105);
      final update = tracker.add(
        _wheel(11, 2048),
        at: at.add(const Duration(seconds: 1)),
        wheelCircumferenceM: 2.105,
      )!;
      expect(update.speedMps, closeTo(2.105, 0.001));
      expect(update.cadenceRpm, isNull);
    });

    test('follows the wheel circumference it is given', () {
      final tracker = CscTracker()
        ..add(_wheel(10, 0), at: at, wheelCircumferenceM: 2.2);
      final update = tracker.add(
        _wheel(12, _ticks(1)),
        at: at.add(const Duration(seconds: 1)),
        wheelCircumferenceM: 2.2,
      )!;
      expect(update.speedMps, closeTo(4.4, 0.001));
    });

    test('takes the event time over the wrap at 64 s', () {
      final tracker = CscTracker()
        ..add(_wheel(10, 65024), at: at, wheelCircumferenceM: 2.0);
      // 65024 + 1024 ticks is one second later, and 512 past the wrap.
      final update = tracker.add(
        _wheel(11, 512),
        at: at.add(const Duration(seconds: 1)),
        wheelCircumferenceM: 2.0,
      )!;
      expect(update.speedMps, closeTo(2.0, 0.001));
    });

    test('takes the wheel revolutions over the 32-bit wrap', () {
      final tracker = CscTracker()
        ..add(_wheel(0xFFFFFFFE, 0), at: at, wheelCircumferenceM: 2.0);
      final update = tracker.add(
        _wheel(1, _ticks(1)),
        at: at.add(const Duration(seconds: 1)),
        wheelCircumferenceM: 2.0,
      )!;
      expect(update.speedMps, closeTo(6.0, 0.001), reason: 'three turns');
    });

    test('derives a cadence from the crank counters', () {
      final tracker = CscTracker()
        ..add(_crank(40, 0), at: at, wheelCircumferenceM: 2.105);
      final update = tracker.add(
        _crank(41, _ticks(60 / 85)),
        at: at.add(const Duration(seconds: 1)),
        wheelCircumferenceM: 2.105,
      )!;
      expect(update.cadenceRpm, closeTo(85, 0.1));
      expect(update.speedMps, isNull);
    });

    test('takes the crank revolutions over the 16-bit wrap', () {
      final tracker = CscTracker()
        ..add(_crank(0xFFFF, 0), at: at, wheelCircumferenceM: 2.105);
      final update = tracker.add(
        _crank(1, _ticks(1)),
        at: at.add(const Duration(seconds: 1)),
        wheelCircumferenceM: 2.105,
      )!;
      expect(update.cadenceRpm, closeTo(120, 0.1), reason: 'two turns');
    });

    test('keeps steady fifteen rpm pedalling above zero', () {
      final tracker = CscTracker();
      var eventTime = 0;

      double? cadenceAt(int seconds, int revolutions) => tracker
          .add(
            _crank(revolutions, eventTime),
            at: at.add(Duration(seconds: seconds)),
            wheelCircumferenceM: 2.105,
          )
          ?.cadenceRpm;

      tracker.add(_crank(40, eventTime), at: at, wheelCircumferenceM: 2.105);
      // One turn every four seconds is 15 rpm. The unchanged packets between
      // turns are slow pedalling, not a coast.
      for (final seconds in <int>[1, 2, 3]) {
        expect(cadenceAt(seconds, 40), isNull);
      }
      eventTime += _ticks(4);
      expect(cadenceAt(4, 41), closeTo(15, 0.1));

      for (final seconds in <int>[5, 6, 7]) {
        expect(cadenceAt(seconds, 41), isNull);
      }
      eventTime += _ticks(4);
      expect(cadenceAt(8, 42), closeTo(15, 0.1));
    });

    test('reports a coasting crank as zero, throttled, then re-baselines', () {
      final tracker = CscTracker();
      var eventTime = 0;

      double? cadenceAt(int seconds, int revolutions) => tracker
          .add(
            _crank(revolutions, eventTime),
            at: at.add(Duration(seconds: seconds)),
            wheelCircumferenceM: 2.105,
          )
          ?.cadenceRpm;

      tracker.add(_crank(40, eventTime), at: at, wheelCircumferenceM: 2.105);
      eventTime += _ticks(1);
      expect(cadenceAt(1, 41), closeTo(60, 0.1));

      // Four seconds with the same crank event time is a slow or paused
      // moment; five is a coast.
      for (final seconds in <int>[2, 3, 4, 5]) {
        expect(cadenceAt(seconds, 41), isNull);
      }
      expect(cadenceAt(6, 41), 0);
      // The zero is kept fresh rather than repeated at packet rate.
      for (final seconds in <int>[7, 8, 9]) {
        expect(cadenceAt(seconds, 41), isNull);
      }
      expect(cadenceAt(10, 41), 0);

      // No crank event stamped the ten seconds of coasting, but the sensor's
      // underlying clock went on running: the first new crank event is stamped
      // ten seconds after the last one. Carrying those ten seconds into the
      // difference would make a meaningless average, so that packet only
      // re-baselines the counters.
      eventTime = (eventTime + _ticks(10)) & 0xFFFF;
      expect(cadenceAt(11, 42), isNull);
      eventTime = (eventTime + _ticks(1)) & 0xFFFF;
      expect(cadenceAt(12, 43), closeTo(60, 0.1));
    });

    test(
      're-baselines a crank event after the event clock can have wrapped',
      () {
        final tracker = CscTracker();
        var eventTime = 0;

        double? cadenceAt(int seconds, int revolutions) => tracker
            .add(
              _crank(revolutions, eventTime),
              at: at.add(Duration(seconds: seconds)),
              wheelCircumferenceM: 2.105,
            )
            ?.cadenceRpm;

        tracker.add(_crank(40, eventTime), at: at, wheelCircumferenceM: 2.105);
        eventTime += _ticks(1);
        expect(cadenceAt(1, 41), closeTo(60, 0.1));

        // No packets arrive during a seventy second coast. The sensor clock
        // still advances seventy seconds to the first pedal stroke after it,
        // which the sixteen-bit counter remembers as only six. Differencing
        // those two event times would report a bogus 10 rpm.
        eventTime = (eventTime + _ticks(70)) & 0xFFFF;
        expect(cadenceAt(71, 42), isNull);
        eventTime = (eventTime + _ticks(1)) & 0xFFFF;
        expect(cadenceAt(72, 43), closeTo(60, 0.1));
      },
    );

    test('re-baselines a coast that lands exactly on the event clock wrap', () {
      final tracker = CscTracker();
      var eventTime = 0;

      double? cadenceAt(int seconds, int revolutions) => tracker
          .add(
            _crank(revolutions, eventTime),
            at: at.add(Duration(seconds: seconds)),
            wheelCircumferenceM: 2.105,
          )
          ?.cadenceRpm;

      tracker.add(_crank(40, eventTime), at: at, wheelCircumferenceM: 2.105);
      eventTime += _ticks(1);
      expect(cadenceAt(1, 41), closeTo(60, 0.1));

      // Sixty-four seconds is exactly once around the uint16 event clock:
      // the crank has turned, but its event time is the same one it had when
      // the coast began.
      eventTime = (eventTime + _ticks(64)) & 0xFFFF;
      expect(cadenceAt(65, 42), isNull);
      eventTime = (eventTime + _ticks(1)) & 0xFFFF;
      expect(cadenceAt(66, 43), closeTo(60, 0.1));
    });

    test('keeps the crank rollover arithmetic across a coast', () {
      final tracker = CscTracker();
      tracker.add(_crank(0xFFFF, 65024), at: at, wheelCircumferenceM: 2.105);
      // One second later is 512 past the event-time wrap; one step past the
      // revolution wrap is one turn.
      final over = tracker.add(
        _crank(0, 512),
        at: at.add(const Duration(seconds: 1)),
        wheelCircumferenceM: 2.105,
      )!;
      expect(over.cadenceRpm, closeTo(60, 0.1));

      final coasting = tracker.add(
        _crank(0, 512),
        at: at.add(const Duration(seconds: 6)),
        wheelCircumferenceM: 2.105,
      )!;
      expect(coasting.cadenceRpm, 0);

      // Six seconds after the last turn, the first moving packet is the new
      // baseline; the second is 60 rpm again.
      final baseline = tracker.add(
        _crank(1, (512 + _ticks(6)) & 0xFFFF),
        at: at.add(const Duration(seconds: 7)),
        wheelCircumferenceM: 2.105,
      );
      expect(baseline, isNull);
      final resumed = tracker.add(
        _crank(2, (512 + _ticks(7)) & 0xFFFF),
        at: at.add(const Duration(seconds: 8)),
        wheelCircumferenceM: 2.105,
      )!;
      expect(resumed.cadenceRpm, closeTo(60, 0.1));
    });

    test('reports a standing wheel as zero once, then falls silent', () {
      final tracker = CscTracker()
        ..add(_wheel(10, 1024), at: at, wheelCircumferenceM: 2.105);
      // Still turning.
      expect(
        tracker
            .add(
              _wheel(11, 2048),
              at: at.add(const Duration(seconds: 1)),
              wheelCircumferenceM: 2.105,
            )!
            .speedMps,
        closeTo(2.105, 0.001),
      );
      // Stopped, but not for long enough yet.
      expect(
        tracker.add(
          _wheel(11, 2048),
          at: at.add(const Duration(seconds: 3)),
          wheelCircumferenceM: 2.105,
        ),
        isNull,
      );
      expect(
        tracker
            .add(
              _wheel(11, 2048),
              at: at.add(const Duration(seconds: 5)),
              wheelCircumferenceM: 2.105,
            )!
            .speedMps,
        0,
      );
      // And then nothing more, however long it stands there.
      expect(
        tracker.add(
          _wheel(11, 2048),
          at: at.add(const Duration(seconds: 20)),
          wheelCircumferenceM: 2.105,
        ),
        isNull,
      );
    });

    test('a wheel that turns again is reported again', () {
      final tracker = CscTracker()
        ..add(_wheel(10, 1024), at: at, wheelCircumferenceM: 2.0)
        ..add(
          _wheel(10, 1024),
          at: at.add(const Duration(seconds: 5)),
          wheelCircumferenceM: 2.0,
        );
      final moving = tracker.add(
        _wheel(11, 1024 + _ticks(1)),
        at: at.add(const Duration(seconds: 6)),
        wheelCircumferenceM: 2.0,
      )!;
      expect(moving.speedMps, closeTo(2.0, 0.001));
    });

    test('refuses an unreadable packet', () {
      expect(
        CscTracker().add(<int>[0x01, 1], at: at, wheelCircumferenceM: 2.105),
        isNull,
      );
    });
  });

  group('cycling power measurement', () {
    test('reads the watts out of a bare packet', () {
      final measurement = parseCyclingPowerMeasurement(<int>[
        ..._le16(0),
        ..._le16(210),
      ])!;
      expect(measurement.powerW, 210);
      expect(measurement.crankRevolutions, isNull);
    });

    test('reads negative watts as the signed value they are', () {
      final measurement = parseCyclingPowerMeasurement(<int>[
        ..._le16(0),
        0xF6,
        0xFF,
      ])!;
      expect(measurement.powerW, -10);
    });

    test('reads the crank counters right after the watts', () {
      final measurement = parseCyclingPowerMeasurement(<int>[
        ..._le16(0x20),
        ..._le16(180),
        ..._le16(12),
        ..._le16(1024),
      ])!;
      expect(measurement.crankRevolutions, 12);
      expect(measurement.crankEventTime, 1024);
    });

    test('walks past the optional fields that precede the crank data', () {
      // Pedal power balance (bit 0, one byte), accumulated torque (bit 2, two
      // bytes), wheel revolution data (bit 4, six bytes), then the crank.
      final measurement = parseCyclingPowerMeasurement(<int>[
        ..._le16(0x01 | 0x04 | 0x10 | 0x20),
        ..._le16(240),
        50,
        ..._le16(900),
        ..._le32(4000),
        ..._le16(2048),
        ..._le16(77),
        ..._le16(1536),
      ])!;
      expect(measurement.powerW, 240);
      expect(measurement.crankRevolutions, 77);
      expect(measurement.crankEventTime, 1536);
    });

    test('refuses a packet too short for its flags', () {
      expect(parseCyclingPowerMeasurement(<int>[0x00, 0x00, 0x01]), isNull);
      expect(
        parseCyclingPowerMeasurement(<int>[..._le16(0x20), ..._le16(100), 1]),
        isNull,
      );
    });
  });

  group('cycling power tracker', () {
    test('reports the watts of the first packet and no cadence', () {
      final update = CyclingPowerTracker().add(
        _powerCrank(210, 12, 0),
        at: at,
      )!;
      expect(update.powerW, 210);
      expect(update.cadenceRpm, isNull);
    });

    test('derives a cadence from two crank counters', () {
      final tracker = CyclingPowerTracker()
        ..add(_powerCrank(210, 12, 0), at: at);
      final update = tracker.add(
        _powerCrank(215, 13, _ticks(60 / 90)),
        at: at.add(const Duration(seconds: 1)),
      )!;
      expect(update.powerW, 215);
      expect(update.cadenceRpm, closeTo(90, 0.1));
    });

    test('reports a coasting crank as zero, throttled, then re-baselines', () {
      final tracker = CyclingPowerTracker();
      var eventTime = 0;

      CyclingPowerUpdate updateAt(int seconds, int powerW, int revolutions) =>
          tracker.add(
            _powerCrank(powerW, revolutions, eventTime),
            at: at.add(Duration(seconds: seconds)),
          )!;

      tracker.add(_powerCrank(210, 12, eventTime), at: at);
      eventTime += _ticks(1);
      final pedalling = updateAt(1, 215, 13);
      expect(pedalling.powerW, 215);
      expect(pedalling.cadenceRpm, closeTo(60, 0.1));

      for (final seconds in <int>[2, 3, 4, 5]) {
        final update = updateAt(seconds, 0, 13);
        expect(update.powerW, 0);
        expect(update.cadenceRpm, isNull);
      }
      expect(updateAt(6, 0, 13).cadenceRpm, 0);
      // The zero is kept fresh rather than repeated at packet rate.
      for (final seconds in <int>[7, 8, 9]) {
        expect(updateAt(seconds, 0, 13).cadenceRpm, isNull);
      }
      expect(updateAt(10, 0, 13).cadenceRpm, 0);

      // No crank event stamped the ten seconds of coasting, but the sensor's
      // underlying clock went on running: the first new crank event is stamped
      // ten seconds after the last one, so it is only the new baseline. The
      // watts in it are still a reading.
      eventTime = (eventTime + _ticks(10)) & 0xFFFF;
      final baseline = updateAt(11, 180, 14);
      expect(baseline.powerW, 180);
      expect(baseline.cadenceRpm, isNull);
      eventTime = (eventTime + _ticks(1)) & 0xFFFF;
      final resumed = updateAt(12, 190, 15);
      expect(resumed.powerW, 190);
      expect(resumed.cadenceRpm, closeTo(60, 0.1));
    });

    test(
      're-baselines a crank event after the event clock can have wrapped',
      () {
        final tracker = CyclingPowerTracker();
        var eventTime = 0;

        CyclingPowerUpdate updateAt(int seconds, int powerW, int revolutions) =>
            tracker.add(
              _powerCrank(powerW, revolutions, eventTime),
              at: at.add(Duration(seconds: seconds)),
            )!;

        tracker.add(_powerCrank(200, 20, eventTime), at: at);
        eventTime += _ticks(1);
        expect(updateAt(1, 210, 21).cadenceRpm, closeTo(60, 0.1));

        // Seventy seconds later the sensor clock has gone all the way round and
        // six seconds further; the modular difference is no cadence.
        eventTime = (eventTime + _ticks(70)) & 0xFFFF;
        final baseline = updateAt(71, 220, 22);
        expect(baseline.powerW, 220);
        expect(baseline.cadenceRpm, isNull);
        eventTime = (eventTime + _ticks(1)) & 0xFFFF;
        expect(updateAt(72, 230, 23).cadenceRpm, closeTo(60, 0.1));
      },
    );

    test('keeps the crank rollover arithmetic across a coast', () {
      final tracker = CyclingPowerTracker();
      tracker.add(_powerCrank(200, 0xFFFF, 65024), at: at);
      final over = tracker.add(
        _powerCrank(210, 0, 512),
        at: at.add(const Duration(seconds: 1)),
      )!;
      expect(over.cadenceRpm, closeTo(60, 0.1));

      final coasting = tracker.add(
        _powerCrank(0, 0, 512),
        at: at.add(const Duration(seconds: 6)),
      )!;
      expect(coasting.cadenceRpm, 0);
      final baseline = tracker.add(
        _powerCrank(180, 1, (512 + _ticks(6)) & 0xFFFF),
        at: at.add(const Duration(seconds: 7)),
      )!;
      expect(baseline.cadenceRpm, isNull);
      final resumed = tracker.add(
        _powerCrank(190, 2, (512 + _ticks(7)) & 0xFFFF),
        at: at.add(const Duration(seconds: 8)),
      )!;
      expect(resumed.cadenceRpm, closeTo(60, 0.1));
    });
  });

  group('kinds for services', () {
    test('a strap measures a heart rate', () {
      expect(bleKindsForServices(<String>{heartRateServiceUuid}), <SensorKind>{
        SensorKind.heartRate,
      });
    });

    test('a speed and cadence sensor may be either half', () {
      expect(
        bleKindsForServices(<String>{cyclingSpeedCadenceServiceUuid}),
        <SensorKind>{SensorKind.speed, SensorKind.cadence},
      );
    });

    test('a power meter counts its crank too', () {
      expect(
        bleKindsForServices(<String>{cyclingPowerServiceUuid}),
        <SensorKind>{SensorKind.power, SensorKind.cadence},
      );
    });

    test('a service Velorki does not read measures nothing', () {
      expect(bleKindsForServices(<String>{'180f'}), isEmpty);
    });
  });
}
