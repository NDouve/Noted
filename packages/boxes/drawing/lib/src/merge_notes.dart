// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart, as the codec that uses it.

import 'drawing_codec.dart';

/// What went into one merge of a drawing and what came out. The merged drawing
/// doesn't tell which side erased a stroke; [base] and [theirs] do.
typedef MergeNote = ({DrawingData base, DrawingData mine, DrawingData theirs, DrawingData merged});

/// Tells an eraser drag of each merge of a drawing, of any page, as it is made
/// and before it can be applied, which it need not be. In memory only.
final class MergeNotes {
  MergeNotes(this._onMerge) {
    _open.add(this);
  }

  final void Function(MergeNote note) _onMerge;

  static final Set<MergeNotes> _open = {};

  /// How many are open, for the tests.
  static int get openCount => _open.length;

  static void add(MergeNote note) {
    for (final n in _open) {
      n._onMerge(note);
    }
  }

  void close() => _open.remove(this);
}

/// Whether [a] and [b] have the same strokes and erased ones, by id: a merge can
/// still move the drawing's origin after the codec's part.
bool sameStrokeIds(DrawingData a, DrawingData b) {
  final ids = {for (final s in a.strokes) s.id};
  return b.strokes.length == ids.length &&
      b.strokes.every((s) => ids.contains(s.id)) &&
      b.erased.length == a.erased.length &&
      b.erased.containsAll(a.erased);
}
