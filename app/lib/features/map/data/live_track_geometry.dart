/// How many points of a live track one committed unit holds.
///
/// The mutable tail is rewritten while it fills one unit; a full unit moves
/// into the power-of-two parts below. Thirty-two keeps the tail rewrite small
/// without making the promotion cascade chatty.
const int liveTrackChunkPoints = 32;

/// One immutable, contiguous part of a live track.
///
/// Parts are sized as powers of two in units. Their levels are the set bits
/// of the committed unit count, so a track never has more parts than that
/// count has bits; when two parts would meet at the same level they are
/// rewritten once as the next level instead of the whole track being sent
/// again. A point can take part in that rewrite only once per level, which
/// is what keeps a long recording away from quadratic GeoJSON work.
final class LiveTrackPart {
  /// Creates a part covering the units `[startUnit, endUnit)`.
  const LiveTrackPart({
    required this.level,
    required this.startUnit,
    required this.endUnit,
  });

  /// The power-of-two level: the part holds `1 << level` units.
  final int level;

  /// First committed unit in the part.
  final int startUnit;

  /// First committed unit after the part.
  final int endUnit;

  /// First point index to draw. Every part after the first includes the last
  /// point of the part before it, so two separately sourced lines still meet.
  int get pointStart =>
      startUnit == 0 ? 0 : startUnit * liveTrackChunkPoints - 1;

  /// First point index after the part.
  int get pointEnd => endUnit * liveTrackChunkPoints;

  @override
  bool operator ==(Object other) =>
      other is LiveTrackPart &&
      other.level == level &&
      other.startUnit == startUnit &&
      other.endUnit == endUnit;

  @override
  int get hashCode => Object.hash(level, startUnit, endUnit);

  @override
  String toString() =>
      'LiveTrackPart(level: $level, units: $startUnit..$endUnit)';
}

/// Where a live track of [pointCount] points is committed and where its
/// mutable tail starts.
final class LiveTrackLayout {
  LiveTrackLayout._(this.pointCount, this.parts, this.tailStart);

  /// Lays out [pointCount] points: every full unit in a committed part, the
  /// seam and the remaining points in the tail.
  factory LiveTrackLayout.forPointCount(int pointCount) {
    final units = pointCount ~/ liveTrackChunkPoints;
    final parts = <int, LiveTrackPart>{};
    var startUnit = 0;
    for (var level = units.bitLength - 1; level >= 0; level--) {
      final width = 1 << level;
      if ((units & width) == 0) continue;
      parts[level] = LiveTrackPart(
        level: level,
        startUnit: startUnit,
        endUnit: startUnit + width,
      );
      startUnit += width;
    }
    // The tail starts on the last committed point, not after it: a line in
    // the tail source meets the last committed part instead of leaving a gap.
    // With no committed unit there is no seam, so it starts at the first fix.
    final tailStart = units == 0 ? 0 : units * liveTrackChunkPoints - 1;
    return LiveTrackLayout._(pointCount, parts, tailStart);
  }

  /// How many points the whole live track has.
  final int pointCount;

  /// The committed parts by level, highest first in insertion order.
  final Map<int, LiveTrackPart> parts;

  /// First point index of the mutable tail.
  final int tailStart;
}
