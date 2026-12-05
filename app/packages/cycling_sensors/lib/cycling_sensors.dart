/// What a bike's Bluetooth sensors send, turned into the figures a ride
/// shows: heart rate, speed and cadence, power.
///
/// Nothing here talks to a radio. A caller hands in the bytes of a
/// notification, from whichever Bluetooth plugin it uses, and gets values
/// back.
library;

export 'src/cycling_profiles.dart';
