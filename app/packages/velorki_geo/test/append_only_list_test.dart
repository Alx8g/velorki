import 'package:test/test.dart';
import 'package:velorki_geo/velorki_geo.dart';

void main() {
  test('appends preserve every earlier view exactly', () {
    final empty = AppendOnlyList<int>();
    final one = empty.append(1);
    final three = one.appendAll(const <int>[2, 3]);

    expect(empty, isEmpty);
    expect(one, <int>[1]);
    expect(three, <int>[1, 2, 3]);
    expect(three.series, same(one.series));
    expect(three.revision, one.revision + 1);
  });

  test('an empty append keeps the same object', () {
    final track = AppendOnlyList<int>.of(const <int>[1]);

    expect(track.appendAll(const <int>[]), same(track));
  });

  test('appending an older view branches instead of rewriting it', () {
    final one = AppendOnlyList<int>().append(1);
    final two = one.append(2);
    final branch = one.append(9);

    expect(one, <int>[1]);
    expect(two, <int>[1, 2]);
    expect(branch, <int>[1, 9]);
    expect(branch.series, isNot(same(one.series)));
  });

  test('suffix reads only the addition, in order', () {
    final track = AppendOnlyList<int>.of(const <int>[1, 2, 3]);

    expect(track.suffix(1), <int>[2, 3]);
    expect(track.suffix(3), isEmpty);
    expect(() => track.suffix(4), throwsRangeError);
  });

  test('the list cannot be written through the view', () {
    final track = AppendOnlyList<int>.of(const <int>[1, 2]);

    expect(() => track[0] = 9, throwsUnsupportedError);
    expect(() => track.length = 1, throwsUnsupportedError);
    expect(track, <int>[1, 2]);
  });
}
