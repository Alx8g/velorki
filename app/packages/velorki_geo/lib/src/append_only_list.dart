import 'dart:collection';

/// A fixed-length, read-only view of a list that only ever grows.
///
/// Appending to the newest view costs the additions alone: the backing list
/// is shared with every earlier view, whose fixed length keeps it unchanged.
/// Appending to an older view — a branch — copies that view's prefix first,
/// so even that misuse cannot rewrite history. This is the shape a live
/// recording needs: one object identity per state update, no copy of the
/// whole track every second.
final class AppendOnlyList<E> extends ListBase<E> {
  /// Creates an empty list with a series of its own.
  AppendOnlyList() : this._(<E>[], 0, Object(), 0);

  /// Creates a list of [values], copying them once.
  factory AppendOnlyList.of(Iterable<E> values) {
    final backing = values.toList(growable: true);
    return AppendOnlyList._(backing, backing.length, Object(), 0);
  }

  AppendOnlyList._(this._backing, this._length, this.series, this.revision);

  final List<E> _backing;
  final int _length;

  /// Which sequence of appends this view belongs to.
  ///
  /// Kept by every append that really continues this view; a fresh list,
  /// including the one a new recording starts with, has a fresh one, and so
  /// does a branch taken from an older view. Comparing it is how a
  /// consumer can tell "the same track grew" from "another track replaced
  /// it" without comparing every point.
  final Object series;

  /// How many appends produced this view; unchanged for an empty append.
  final int revision;

  @override
  int get length => _length;

  @override
  set length(int newLength) =>
      throw UnsupportedError('an AppendOnlyList cannot be resized');

  @override
  E operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _backing[index];
  }

  @override
  void operator []=(int index, E value) =>
      throw UnsupportedError('an AppendOnlyList cannot be written');

  /// This view with [value] added at its end.
  AppendOnlyList<E> append(E value) {
    final backing = _appendableBacking();
    backing.add(value);
    return AppendOnlyList._(
      backing,
      _length + 1,
      identical(backing, _backing) ? series : Object(),
      revision + 1,
    );
  }

  /// This view with [values] added at its end, or this very object when
  /// there is nothing to add.
  AppendOnlyList<E> appendAll(Iterable<E> values) {
    // The copy is the size of the addition, never of the list so far, and it
    // makes adding a view of the same backing list safe as well.
    final additions = values.toList(growable: false);
    if (additions.isEmpty) return this;
    final backing = _appendableBacking();
    backing.addAll(additions);
    return AppendOnlyList._(
      backing,
      _length + additions.length,
      identical(backing, _backing) ? series : Object(),
      revision + 1,
    );
  }

  /// The points from [start] to the end, lazily, so reading one incoming
  /// batch does not copy the track behind it.
  Iterable<E> suffix(int start) {
    RangeError.checkValidRange(start, null, _length);
    return _suffix(start);
  }

  Iterable<E> _suffix(int start) sync* {
    for (var i = start; i < _length; i++) {
      yield _backing[i];
    }
  }

  List<E> _appendableBacking() {
    if (_length == _backing.length) return _backing;
    return List<E>.of(_backing.take(_length), growable: true);
  }
}
