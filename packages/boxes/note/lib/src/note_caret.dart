// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart';

/// A selection taken out of one version of a note, to be put in another one:
/// it stays with the text around it, or as near as it can when that text went.
///
/// Holds the note's text (decrypted text in an encrypted box): use it in the
/// frame it was made in and keep only the [Selection] it gives (invariant 3).
final class CarriedSelection {
  CarriedSelection(Node root, this.selection) : _before = _blocksOf(root);

  final Selection selection;
  final List<_Block> _before;

  /// The selection in the note whose page node is [root].
  Selection into(Node root) {
    final after = _blocksOf(root);
    if (after.isEmpty) return Selection.collapsed(Position(path: [0]));
    return Selection(
      start: _carry(selection.start, after),
      end: _carry(selection.end, after),
    );
  }

  Position _carry(Position p, List<_Block> after) {
    final at = _before.indexWhere((b) => b.path.equals(p.path));
    // Not a place in the old note: held to what the new one has.
    if (at < 0) return _end(after.last);
    var same = 0;
    final shorter = math.min(_before.length, after.length);
    while (same < shorter && _before[same].like(after[same])) {
      same++;
    }
    if (at < same) return _in(after[at], p.offset);
    var tail = 0;
    while (tail < shorter - same &&
        _before[_before.length - 1 - tail].like(
          after[after.length - 1 - tail],
        )) {
      tail++;
    }
    final fromEnd = _before.length - at;
    if (fromEnd <= tail) return _in(after[after.length - fromEnd], p.offset);

    // Between the two: a block of the same text that is the only one, else the
    // one that shares the most with it.
    final old = _before[at];
    final changed = after.sublist(same, after.length - tail);
    if (changed.isEmpty) {
      return same > 0 ? _end(after[same - 1]) : _in(after.first, 0);
    }
    final equal = [
      for (final b in changed)
        if (old.text.isNotEmpty && b.like(old)) b,
    ];
    if (equal.length == 1) return _in(equal.single, p.offset);
    var best = changed[math.min(at - same, changed.length - 1)];
    var most = _shared(old.text, best.text);
    for (final b in changed) {
      if (b.type != old.type) continue;
      final s = _shared(old.text, b.text);
      if (s <= most) continue;
      best = b;
      most = s;
    }
    final offset = p.offset.clamp(0, old.text.length);
    final near = _moved(old.text, best.text, offset);
    return _in(best, _between(old.text, best.text, offset, near) ?? near);
  }

  // The place in [b] with the most of the characters around [offset] in [a], the
  // one closest to [near] of equals; null when too few are there. ([_moved] gives
  // up a short text that much was added to.)
  static int? _between(String a, String b, int offset, int near) {
    int? at;
    var most = 0;
    for (var j = 0; j <= b.length; j++) {
      var left = 0;
      while (left < _context &&
          left < offset &&
          left < j &&
          a.codeUnitAt(offset - 1 - left) == b.codeUnitAt(j - 1 - left)) {
        left++;
      }
      var right = 0;
      while (right < _context &&
          offset + right < a.length &&
          j + right < b.length &&
          a.codeUnitAt(offset + right) == b.codeUnitAt(j + right)) {
        right++;
      }
      final n = left + right;
      if (n > most ||
          (n == most && at != null && (j - near).abs() < (at - near).abs())) {
        most = n;
        at = j;
      }
    }
    return most >= math.min(_enough, a.length) ? at : null;
  }

  static const int _context = 32;
  static const int _enough = 8;

  // Where [offset] in [a] is in [b]: between the same characters, or after what
  // replaced them.
  static int _moved(String a, String b, int offset) {
    var before = 0;
    var after = 0;
    var gone = false;
    for (final op in (Delta()..insert(a)).diff(Delta()..insert(b))) {
      if (op is TextInsert) {
        after += op.length;
      } else if (op is TextDelete) {
        gone = gone || offset <= before + op.length;
        before += op.length;
      } else {
        if (gone) return after;
        if (offset <= before + op.length) return after + offset - before;
        before += op.length;
        after += op.length;
      }
    }
    // The end that both have is not in the difference.
    return gone ? after : after + offset - before;
  }

  static Position _in(_Block b, int offset) {
    var at = offset.clamp(0, b.text.length);
    // Never between the two halves of a character.
    if (at > 0 &&
        at < b.text.length &&
        _low(b.text.codeUnitAt(at)) &&
        !_low(b.text.codeUnitAt(at - 1))) {
      at++;
    }
    return Position(path: b.path, offset: at);
  }

  static bool _low(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

  static Position _end(_Block b) =>
      Position(path: b.path, offset: b.text.length);

  // How many characters [a] and [b] have in common at the start and the end.
  static int _shared(String a, String b) {
    final shorter = math.min(a.length, b.length);
    var start = 0;
    while (start < shorter && a.codeUnitAt(start) == b.codeUnitAt(start)) {
      start++;
    }
    var end = 0;
    while (end < shorter - start &&
        a.codeUnitAt(a.length - 1 - end) == b.codeUnitAt(b.length - 1 - end)) {
      end++;
    }
    return start + end;
  }

  // Every block that can hold the caret, in document order.
  static List<_Block> _blocksOf(Node root) {
    final out = <_Block>[];
    void walk(Node n, Path path) {
      final delta = n.delta;
      // A table or a column holds the caret in the blocks inside it.
      if (delta != null || n.children.isEmpty) {
        out.add(_Block(path, n.type, delta?.toPlainText() ?? ''));
      }
      for (var i = 0; i < n.children.length; i++) {
        walk(n.children[i], [...path, i]);
      }
    }

    for (var i = 0; i < root.children.length; i++) {
      walk(root.children[i], [i]);
    }
    return out;
  }
}

final class _Block {
  const _Block(this.path, this.type, this.text);

  final Path path;
  final String type;
  final String text;

  bool like(_Block other) => type == other.type && text == other.text;
}
