// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

/// Checks a recovered page [result] (read back from disk) against the three
/// pages it came from. Returns null if it is sound, else why not:
///
/// - every box of [theirs] is still there, unless [mine] deleted it and
///   [theirs] had not changed it since [base];
/// - every box of [mine] is still there, unless [theirs] removed it while
///   [mine] hadn't changed it since [base];
/// - a box that [mine] changed keeps [mine]'s content verbatim, or is
///   conflicted (the other version recorded), or was merged by its codec;
///   what must not happen is that [theirs]'s version silently replaces it. One
///   that differs only by its revision ([sameButRevision]) has no edit to lose.
String? verifyRecoveredPage({
  required NotedPage base,
  required NotedPage mine,
  required NotedPage? theirs,
  required NotedPage result,
}) {
  if (result.id != mine.id) return 'the page id changed';
  final out = {for (final n in result.nodes) n.id: n};
  final baseById = {for (final n in base.nodes) n.id: n};
  final theirsById = {for (final n in theirs?.nodes ?? const <CanvasNode>[]) n.id: n};
  final mineIds = {for (final n in mine.nodes) n.id};
  for (final id in theirsById.keys) {
    if (out.containsKey(id)) continue;
    // A box the edits deleted, which the saved file still had as it was in
    // the base, is meant to be gone.
    final b = baseById[id];
    final deletedHere = b != null && !mineIds.contains(id) && theirsById[id]!.toRaw() == b.toRaw();
    if (!deletedHere) return 'box $id of the saved file is missing';
  }
  for (final m in mine.nodes) {
    final b = baseById[m.id];
    final x = out[m.id];
    final changed = b == null || b.toRaw() != m.toRaw();
    if (x == null) {
      if (!changed && theirs != null && !theirsById.containsKey(m.id)) continue; // removed there
      return 'box ${m.id} is missing';
    }
    if (!changed || x.toRaw() == m.toRaw()) continue;
    // A label [mine] changed is kept (the label merge rule keeps a changed
    // mine, task 6), also in a conflicted result; a sealed result keeps its
    // own.
    if (m is BoxRecord && b is BoxRecord && x is BoxRecord && !x.isSealed && m.rawLabel?.text != b.rawLabel?.text) {
      if (x.rawLabel?.text != m.rawLabel?.text) return 'the label of box ${m.id} was lost';
    }
    if (x is BoxRecord && x.isConflicted) continue;
    final t = theirsById[m.id];
    if (t == null || x.toRaw() != t.toRaw()) continue;
    if (sameButRevision(m, x) || b != null && sameButRevision(m, b)) continue;
    // A box sealed there keeps its own label.
    if (x is BoxRecord && x.isSealed && m is BoxRecord && sameBoxContent(m, x)) continue;
    return 'the edit of box ${m.id} was lost';
  }
  return null;
}

/// Whether [a] and [b] are one box that differs at most in its revision and who
/// made it when: written twice with the same result, such as a file moved to
/// the page's folder and back, or moved there on two devices.
bool sameButRevision(CanvasNode a, CanvasNode b) {
  if (a is! BoxRecord || b is! BoxRecord) return a.toRaw() == b.toRaw();
  RawJson rest(BoxRecord x) {
    var noted = x.noted;
    for (final k in const ['rev', 'baseRev', 'at', 'device']) {
      noted = noted.remove(k);
    }
    return noted.toRaw();
  }

  return a.fields.remove('noted').toRaw() == b.fields.remove('noted').toRaw() && rest(a) == rest(b);
}
