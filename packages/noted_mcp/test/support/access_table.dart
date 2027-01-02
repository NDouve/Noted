// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

/// What one cell of an access table says. A table is a map from a state to a map
/// from each action to its cell.
sealed class Cell {
  const Cell({this.finding});

  /// Why the cell is skipped: what the code does instead of what the cell says,
  /// which is what the decisions say. Null: it is checked.
  final String? finding;
}

/// The action is done, and its effect is what the test checks for it.
final class Allowed extends Cell {
  const Allowed({super.finding}) : placeholder = false;

  /// The box is answered as a placeholder that holds nothing of it.
  const Allowed.placeholder({super.finding}) : placeholder = true;

  final bool placeholder;
}

/// The action answers exactly [text], and changes nothing.
final class Refused extends Cell {
  const Refused(this.text, {super.finding});

  final String text;
}

/// A list or a search answers as if the page or the box weren't there.
final class Unseen extends Cell {
  const Unseen({super.finding});
}

/// The state can't meet the action, and why.
final class NotOffered extends Cell {
  const NotOffered(this.why);

  final String why;
}

/// What [table] lacks or has too much of, against every one of [states] with every
/// one of [actions].
List<String> tableGaps<S extends Enum, A extends Enum>(Map<S, Map<A, Cell>> table, List<S> states, List<A> actions) => [
  for (final s in states)
    for (final a in actions)
      if (table[s]?[a] == null) '${s.name} x ${a.name} is missing',
  for (final MapEntry(key: s, value: row) in table.entries)
    for (final MapEntry(key: a, value: cell) in row.entries)
      if (cell is NotOffered && cell.why.isEmpty) '${s.name} x ${a.name} is not offered without a reason',
];

/// Every file under [root] with its bytes, but those whose name is in [but].
///
/// [held] is the path of the running-lock file while the test holds it: Windows
/// lets no other process read it then, so only its size counts, and that it is
/// there. Any other file that can't be read fails the test.
Map<String, List<int>> filesUnder(Directory root, {Set<String> but = const {}, String? held}) {
  String named(String path) => path.replaceAll(r'\', '/');
  final lock = held == null ? null : named(held);
  final files = <String, List<int>>{};
  var locked = false;
  for (final f in root.listSync(recursive: true, followLinks: false).whereType<File>()) {
    if (but.contains(f.uri.pathSegments.last)) continue;
    final isLock = named(f.path) == lock;
    if (isLock) locked = true;
    files[named(f.path.substring(root.path.length + 1))] = isLock ? utf8.encode('held, ${f.lengthSync()} bytes') : f.readAsBytesSync();
  }
  if (lock != null && !locked) throw StateError('The held lock file is not there: $lock');
  return files;
}

/// The paths that aren't the same in [a] and [b].
Set<String> changedBetween(Map<String, List<int>> a, Map<String, List<int>> b) => {
  for (final p in {...a.keys, ...b.keys})
    if (!_same(a[p], b[p])) p,
};

bool _same(List<int>? a, List<int>? b) {
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
