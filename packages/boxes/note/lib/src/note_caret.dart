// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart';

import 'note_codec.dart' show NoteFormat;

/// A selection taken out of one version of a note, to be put in another one:
/// it stays with the text around it, or as near as it can when that text went.
///
/// Holds the note's text (decrypted text in an encrypted box): use it in the
/// frame it was made in and keep only the [Selection] it gives (invariant 3).
final class CarriedSelection {
  CarriedSelection(Node root, this.selection) : _before = _blocksOf(root);

  final Selection selection;
  final List<_Block> _before;

  /// The selection in the note whose page node is [root]. When something new
  /// arrived inside it, only the caret: the next key would delete what the user
  /// never saw. The caret is at the end they were moving ([Selection.end]).
  Selection into(Node root) {
    final after = _blocksOf(root);
    if (after.isEmpty) return Selection.collapsed(Position(path: [0]));
    final same = _sameBlocks(_before, after);
    final end = _carry(selection.end, after, same);
    if (selection.isCollapsed) return Selection.collapsed(end);
    final now = Selection(
      start: _carry(selection.start, after, same),
      end: end,
    );
    return _nothingNew(_parts(_before, selection), _parts(after, now))
        ? now
        : Selection.collapsed(end);
  }

  // The index in [b] of each block of [a] that is still there unchanged.
  static Map<int, int> _sameBlocks(List<_Block> a, List<_Block> b) {
    final out = <int, int>{};
    var from = 0;
    while (from < a.length && from < b.length && a[from].like(b[from])) {
      out[from] = from;
      from++;
    }
    var toA = a.length;
    var toB = b.length;
    while (toA > from && toB > from && a[toA - 1].like(b[toB - 1])) {
      out[--toA] = --toB;
    }
    // Between the two: the most blocks that are in both in the same order.
    final rows = toA - from;
    final columns = toB - from;
    if (rows * columns <= _budget) {
      final most = [
        for (var i = 0; i <= rows; i++) List.filled(columns + 1, 0),
      ];
      for (var i = rows - 1; i >= 0; i--) {
        for (var j = columns - 1; j >= 0; j--) {
          most[i][j] = a[from + i].like(b[from + j])
              ? most[i + 1][j + 1] + 1
              : math.max(most[i + 1][j], most[i][j + 1]);
        }
      }
      var i = 0;
      var j = 0;
      while (i < rows && j < columns) {
        if (a[from + i].like(b[from + j])) {
          out[from + i++] = from + j++;
        } else if (most[i + 1][j] >= most[i][j + 1]) {
          i++;
        } else {
          j++;
        }
      }
    }
    // One that moved: the only one with its text.
    final taken = out.values.toSet();
    for (var i = from; i < toA; i++) {
      if (out.containsKey(i) || a[i].text.isEmpty) continue;
      final to = [
        for (var j = from; j < toB; j++)
          if (!taken.contains(j) && a[i].like(b[j])) j,
      ];
      if (to.length == 1 && taken.add(to.single)) out[i] = to.single;
    }
    return out;
  }

  Position _carry(Position p, List<_Block> after, Map<int, int> same) {
    final at = _before.indexWhere((b) => b.path.equals(p.path));
    // Not a place in the old note: held to what the new one has.
    if (at < 0) return _end(after.last);
    final old = _before[at];
    if (old.isBlank) {
      final to = _blank(at, after, same[at]);
      if (to != null) return _in(after[to], 0);
    } else if (same[at] case final to?) {
      return _in(after[to], p.offset);
    }

    // Its block changed: the one that shares the most with it.
    final taken = same.values.toSet();
    final others = [
      for (var i = 0; i < after.length; i++)
        if (!taken.contains(i)) after[i],
    ];
    _Block? best;
    var most = 0.0;
    var budget = _budget;
    for (final b in others) {
      budget -= old.text.length * b.text.length;
      final share = _share(old.text, b.text, deep: budget >= 0);
      if (share > most) {
        best = b;
        most = share;
      }
    }
    if (best == null) {
      // None is surely it, so it went: beside it, in a block that was there
      // before, never in one that arrived.
      for (var i = at - 1; i >= 0; i--) {
        if (same[i] case final to?) return _end(after[to]);
      }
      for (var i = at + 1; i < _before.length; i++) {
        if (same[i] case final to?) return _in(after[to], 0);
      }
      // Nothing of the old note is left.
      best =
          after.where((b) => b.isBlank).firstOrNull ??
          after[math.min(at, after.length - 1)];
    }
    final offset = p.offset.clamp(0, old.text.length);
    final near = _moved(old.text, best.text, offset);
    return _in(best, _between(old.text, best.text, offset, near) ?? near);
  }

  // Which blank block of [after] is the one that was at [at]: the one between the
  // same neighbours, [mapped] when others are as good; null when there is none.
  int? _blank(int at, List<_Block> after, int? mapped) {
    bool alike(_Block? a, _Block? b) =>
        a == null || b == null ? a == b : a.like(b);
    int score(int i) =>
        (alike(_before.elementAtOrNull(at + 1), after.elementAtOrNull(i + 1))
            ? 1
            : 0) +
        (alike(at == 0 ? null : _before[at - 1], i == 0 ? null : after[i - 1])
            ? 1
            : 0);
    var best = mapped;
    var most = mapped == null ? -1 : score(mapped);
    for (var i = 0; i < after.length; i++) {
      if (!after[i].isBlank || score(i) <= most) continue;
      best = i;
      most = score(i);
    }
    return best;
  }

  // How much of [a] and [b] is the same, up to 1; 0 when they may well be two
  // different lines. [deep] also looks for a part of [a] in the middle of [b].
  static double _share(String a, String b, {required bool deep}) {
    if (a.isEmpty || b.isEmpty) return 0;
    final shorter = math.min(a.length, b.length);
    final edges = _shared(a, b);
    final most = deep ? math.max(edges, _run(a, b)) : edges;
    final enough = edges == shorter || (most >= 3 && most * 2 >= shorter);
    return enough ? 2 * most / (a.length + b.length) : 0;
  }

  // The length of the longest part [a] and [b] have in common.
  static int _run(String a, String b) {
    var most = 0;
    var row = List.filled(b.length + 1, 0);
    for (var i = 0; i < a.length; i++) {
      final next = List.filled(b.length + 1, 0);
      for (var j = 0; j < b.length; j++) {
        if (a.codeUnitAt(i) != b.codeUnitAt(j)) continue;
        next[j + 1] = row[j] + 1;
        most = math.max(most, next[j + 1]);
      }
      row = next;
    }
    return most;
  }

  // What of each block [s] covers, in document order.
  static List<List<String>> _parts(List<_Block> blocks, Selection s) {
    var from = s.start;
    var to = s.end;
    var i = blocks.indexWhere((b) => b.path.equals(from.path));
    var j = blocks.indexWhere((b) => b.path.equals(to.path));
    if (i < 0 || j < 0) return const [];
    if (i > j || (i == j && from.offset > to.offset)) {
      (from, to) = (to, from);
      (i, j) = (j, i);
    }
    return [
      for (var k = i; k <= j; k++)
        () {
          final units = blocks[k].units;
          final end = k == j ? to.offset.clamp(0, units.length) : units.length;
          return units.sublist(k == i ? from.offset.clamp(0, end) : 0, end);
        }(),
    ];
  }

  // Whether every part of [now] is one of [old], in order, whole or with a piece
  // of it gone.
  static bool _nothingNew(List<List<String>> old, List<List<String>> now) {
    var i = 0;
    for (final part in now) {
      while (i < old.length && !_isLeftOf(part, old[i])) {
        i++;
      }
      if (i++ >= old.length) return false;
    }
    return true;
  }

  static bool _isLeftOf(List<String> part, List<String> old) {
    if (part.length > old.length) return false;
    var start = 0;
    while (start < part.length && part[start] == old[start]) {
      start++;
    }
    for (var k = start; k < part.length; k++) {
      if (part[k] != old[old.length - part.length + k]) return false;
    }
    return true;
  }

  // The most cells a comparison may take, so a huge change is quick too.
  static const int _budget = 4000000;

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
        out.add(_Block(path, n));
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
  // Read now: the old note's nodes are emptied before the two are compared.
  _Block(this.path, Node node)
    : _type = node.type,
      _delta = node.delta,
      _whole = node.delta == null
          ? '${node.type}${jsonEncode(node.attributes)}'
          : '',
      text = node.delta?.toPlainText() ?? '';

  final Path path;
  final String text;
  final String _type;
  final Delta? _delta;
  // All that a block without text holds.
  final String _whole;

  /// What a selection covers of it, by offset: its characters, a formula with
  /// its source; for an image or another block without text, all it holds.
  late final List<String> units = switch (_delta) {
    null => [_whole],
    final delta => [
      for (final op in delta.whereType<TextInsert>())
        for (final unit in op.text.codeUnits)
          '$unit${op.attributes?[NoteFormat.formulaKey] ?? ''}',
    ],
  };

  /// A line of text with nothing in it.
  bool get isBlank => _delta != null && text.isEmpty;

  bool like(_Block other) =>
      _type == other._type && text == other.text && _whole == other._whole;
}
