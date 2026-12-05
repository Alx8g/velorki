import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/sensors/domain/ble_profiles.dart';
import 'package:velorki/features/sensors/domain/sensor_reading.dart';

void main() {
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
