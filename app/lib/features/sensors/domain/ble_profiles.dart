import 'package:cycling_sensors/cycling_sensors.dart';

import 'sensor_reading.dart';

export 'package:cycling_sensors/cycling_sensors.dart';

/// The three services Velorki scans for and connects to. Everything else a
/// rider owns — lights, radars, trainers — is none of its business.
const Set<String> bleSensorServiceUuids = <String>{
  heartRateServiceUuid,
  cyclingSpeedCadenceServiceUuid,
  cyclingPowerServiceUuid,
};

/// What a device with these services can measure.
///
/// A speed and cadence sensor is listed for both of its kinds even though most
/// are only one of the two: which half a sensor has is not in what it
/// advertises, and a magnet it does not have simply never reports. A power
/// meter counts its crank as well, which is why a rider who has one needs no
/// cadence sensor beside it.
Set<SensorKind> bleKindsForServices(Set<String> serviceUuids) => <SensorKind>{
  if (serviceUuids.contains(heartRateServiceUuid)) SensorKind.heartRate,
  if (serviceUuids.contains(cyclingSpeedCadenceServiceUuid)) ...<SensorKind>[
    SensorKind.speed,
    SensorKind.cadence,
  ],
  if (serviceUuids.contains(cyclingPowerServiceUuid)) ...<SensorKind>[
    SensorKind.power,
    SensorKind.cadence,
  ],
};

/// The smallest wheel the setting accepts — a 16" folder with a fat tyre.
const int minWheelCircumferenceMm = 900;

/// The largest — a 29" mountain bike wheel, with room to spare.
const int maxWheelCircumferenceMm = 2500;

/// The setting itself, in millimetres.
const String prefsWheelCircumferenceMm = 'sensors.ble.wheelMm';
