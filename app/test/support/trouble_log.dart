// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';

/// What a run's notebooks said about their saves, for the text of a failure: a
/// keep that recovery refused gives its reason only here (run 2026-12-26-01,
/// seed 40: the edits were in no file, and nothing in the log said why).
class TroubleLog {
  /// The most lines kept; older ones go first.
  static const int _keep = 20;

  final List<String> _lines = [];
  final Stopwatch _clock = Stopwatch()..start();
  Notebook? _nb;

  /// Notes every change of [nb]'s save trouble, and every keep it announces.
  /// [nb] is from now on the notebook [describe] asks.
  void watch(Notebook nb) {
    _nb = nb;
    var last = nb.trouble;
    nb.addListener(() {
      final now = nb.trouble;
      if (now == last) return;
      last = now;
      _add(_say(now));
    });
    nb.keptNotices.listen((k) => _add('kept in recovery, page ${k.pageId}: ${k.reason}'));
  }

  void _add(String line) {
    _lines.add('${_clock.elapsedMilliseconds} ms: $line');
    if (_lines.length > _keep) _lines.removeAt(0);
  }

  static String _say(TroubleState t) => [
    t.kind.name,
    if (t.pageId != null) 'page ${t.pageId}',
    if (t.reason.isNotEmpty) t.reason,
  ].join(', ');

  /// The save trouble now, and the changes that led to it, oldest first.
  String describe() {
    final nb = _nb;
    return [
      '--- save trouble ---',
      'now: ${nb == null ? 'no notebook' : _say(nb.trouble)}',
      ..._lines,
    ].join('\n');
  }
}
