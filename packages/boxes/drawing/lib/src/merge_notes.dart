// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart, as the codec that uses it.

import 'drawing_codec.dart';

/// What went into one merge of a drawing and what came out. The merged drawing
/// doesn't tell which side erased a stroke; [base] and [theirs] do.
typedef MergeNote = ({DrawingData base, DrawingData mine, DrawingData theirs, DrawingData merged});

/// The merges of drawings made while this is open, for an eraser drag. In memory
/// only, and nothing is noted while none is open. A merge noted here need not
/// have been applied: [between] finds those that led to a drawing.
final class MergeNotes {
  MergeNotes() {
    _open.add(this);
  }

  static final Set<MergeNotes> _open = {};

  /// How many are open, for the tests.
  static int get openCount => _open.length;

  static void add(MergeNote note) {
    for (final n in _open) {
      n._notes.add(note);
    }
  }

  final List<MergeNote> _notes = [];

  /// The merges that led from [from] to [to], the oldest first, and whether they
  /// reach back to [from]: when not, something else came in between.
  ({List<MergeNote> notes, bool whole}) between(DrawingData from, DrawingData to) {
    final notes = <MergeNote>[];
    var at = to;
    var before = _notes.length;
    while (notes.isEmpty || !_same(at, from)) {
      final i = before == 0 ? -1 : _notes.lastIndexWhere((n) => _same(n.merged, at), before - 1);
      if (i < 0) break;
      notes.insert(0, _notes[i]);
      at = _notes[i].mine;
      before = i;
    }
    return (notes: notes, whole: _same(at, from));
  }

  // By ids: a merge can still move the drawing's origin after the codec's part.
  static bool _same(DrawingData a, DrawingData b) {
    final ids = {for (final s in a.strokes) s.id};
    return b.strokes.length == ids.length &&
        b.strokes.every((s) => ids.contains(s.id)) &&
        b.erased.length == a.erased.length &&
        b.erased.containsAll(a.erased);
  }

  void close() {
    _open.remove(this);
    _notes.clear();
  }
}
