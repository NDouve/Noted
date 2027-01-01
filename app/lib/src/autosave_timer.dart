// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

/// When the autosave of the open page is due: [pause] after its latest change,
/// and at the latest [longest] after its first one, so typing that never
/// pauses is saved too. Made at the first unsaved change; it is due once.
class AutosaveTimer implements Timer {
  AutosaveTimer({required this.pause, required Duration longest, required this.onDue}) {
    // No change comes sooner than a pause of zero, and a pause set longer than
    // the longest wait is the wait.
    if (pause > Duration.zero) _latest = Timer(longest < pause ? pause : longest, _due);
    _pause = Timer(pause, _due);
  }

  final Duration pause;
  final void Function() onDue;

  Timer? _latest;
  late Timer _pause;

  /// The page changed again: the pause starts over, the longest wait doesn't.
  /// Nothing once it is due: that save takes the change.
  void changed() {
    if (!isActive) return;
    _pause.cancel();
    _pause = Timer(pause, _due);
  }

  void _due() {
    cancel();
    onDue();
  }

  @override
  bool get isActive => _pause.isActive;

  @override
  int get tick => _pause.tick;

  @override
  void cancel() {
    _latest?.cancel();
    _pause.cancel();
  }
}
