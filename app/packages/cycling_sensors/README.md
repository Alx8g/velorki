# cycling_sensors

What a bike's Bluetooth sensors send, turned into the figures a ride shows:
heart rate, speed and cadence, power.

Pure Dart, no Flutter dependency, and no radio: a caller hands in the bytes of
a notification, from whichever Bluetooth plugin it uses, and gets values back.

## Public API

```dart
// Service and characteristic UUIDs, in their 16-bit form.
const heartRateServiceUuid, heartRateMeasurementUuid;
const cyclingSpeedCadenceServiceUuid, cscMeasurementUuid;
const cyclingPowerServiceUuid, cyclingPowerMeasurementUuid;

// One packet, as the sensor sent it.
int? parseHeartRateMeasurement(List<int> data);
CscMeasurement? parseCscMeasurement(List<int> data);
CyclingPowerMeasurement? parseCyclingPowerMeasurement(List<int> data);

// One per connected sensor: packets in, figures out.
class CscTracker {
  CscUpdate? add(List<int> data,
      {required DateTime at, required double wheelCircumferenceM});
}
class CyclingPowerTracker {
  CyclingPowerUpdate? add(List<int> data, {required DateTime at});
}
```

## What the trackers take care of

A speed or cadence sensor counts revolutions; the figure is the difference
between two packets.

- The counters and the sensor's 1/1024 s event clock wrap, and are differenced
  in their own width.
- A wheel that stands still is reported as zero once.
- A crank that is not turning is reported as zero after five seconds and the
  zero is repeated every four, so that coasting counts in an average.
- The first turn after a coast is only a new baseline: its event time carries
  the whole coast, and after 60 s the event clock may have wrapped.
- A power meter that sends crank counters gives a cadence too.

Not read: the energy and RR intervals of a heart rate packet, and a power
meter's pedal balance, torque and wheel data.
