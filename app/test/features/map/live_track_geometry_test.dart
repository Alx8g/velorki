import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/map/data/live_track_geometry.dart';

void main() {
  test('a short track stays wholly in the mutable tail', () {
    final layout = LiveTrackLayout.forPointCount(liveTrackChunkPoints - 1);

    expect(layout.parts, isEmpty);
    expect(layout.tailStart, 0);
  });

  test('seam boundaries pin the exact part and tail slices', () {
    for (final pointCount in <int>[0, 1]) {
      final layout = LiveTrackLayout.forPointCount(pointCount);
      expect(layout.parts, isEmpty, reason: '$pointCount points');
      expect(layout.tailStart, 0, reason: '$pointCount points');
      expect(pointCount - layout.tailStart, pointCount, reason: '$pointCount');
    }

    const tailLengths = <int, int>{32: 1, 33: 2, 34: 3};
    for (final pointCount in <int>[32, 33, 34]) {
      final layout = LiveTrackLayout.forPointCount(pointCount);
      final part = layout.parts[0]!;
      expect(layout.parts, hasLength(1), reason: '$pointCount points');
      expect(part.startUnit, 0, reason: '$pointCount points');
      expect(part.endUnit, 1, reason: '$pointCount points');
      expect(part.pointStart, 0, reason: '$pointCount points');
      expect(part.pointEnd, 32, reason: '$pointCount points');
      expect(layout.tailStart, 31, reason: '$pointCount points');
      expect(
        pointCount - layout.tailStart,
        tailLengths[pointCount],
        reason: '$pointCount points',
      );
    }
  });

  test('full units become power-of-two parts with one shared seam point', () {
    final layout = LiveTrackLayout.forPointCount(liveTrackChunkPoints * 3 + 5);

    expect(layout.parts.keys, containsAll(<int>[1, 0]));
    final large = layout.parts[1]!;
    final small = layout.parts[0]!;
    expect(large.pointStart, 0);
    expect(large.pointEnd, liveTrackChunkPoints * 2);
    expect(small.pointStart, liveTrackChunkPoints * 2 - 1);
    expect(small.pointEnd, liveTrackChunkPoints * 3);
    expect(layout.tailStart, liveTrackChunkPoints * 3 - 1);
  });

  test('parts cover every full unit exactly once', () {
    for (var points = 0; points < liveTrackChunkPoints * 10 + 3; points++) {
      final layout = LiveTrackLayout.forPointCount(points);
      final units = List<int>.filled(points ~/ liveTrackChunkPoints + 1, 0);
      for (final part in layout.parts.values) {
        expect(part.endUnit - part.startUnit, 1 << part.level);
        for (var unit = part.startUnit; unit < part.endUnit; unit++) {
          units[unit]++;
        }
      }
      for (var unit = 0; unit < points ~/ liveTrackChunkPoints; unit++) {
        expect(units[unit], 1, reason: '$points points, unit $unit');
      }
    }
  });
}
