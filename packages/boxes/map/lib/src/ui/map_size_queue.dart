// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

import 'import/map_import_flow.dart' show MapImportRunner;

/// Measures large features off the UI thread, one at a time. Of those asked for
/// while one runs, only the last is measured next: a key held down over them
/// doesn't start a thread and copy the vertices for each.
final class MapSizeQueue {
  MapSizeQueue(this._run);

  final MapImportRunner _run;
  (List<String> Function() Function(), void Function(List<String>))? _next;
  bool _isBusy = false;

  /// [job] makes the work when its turn comes; [done] gets the words.
  void ask(List<String> Function() Function() job, void Function(List<String> lines) done) {
    _next = (job, done);
    if (!_isBusy) _work();
  }

  /// What waits isn't wanted any more.
  void drop() => _next = null;

  Future<void> _work() async {
    _isBusy = true;
    while (_next != null) {
      final (job, done) = _next!;
      _next = null;
      List<String> lines;
      try {
        lines = await _run(job());
      } on Object catch (e) {
        debugPrint('Noted: measuring a map feature failed: ${e.runtimeType}');
        lines = const ['The size isn\'t available.'];
      }
      done(lines);
    }
    _isBusy = false;
  }
}
