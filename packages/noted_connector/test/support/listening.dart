// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

/// Waits until the server [running], which reports to [err], listens. One that ended
/// before has the test fail with its exit code and what it said.
Future<void> untilListening(Future<int> running, StringBuffer err) async {
  int? ended;
  unawaited(running.then((code) => ended = code, onError: (Object _) => ended = -1));
  while (!'$err'.contains('Listening')) {
    if (ended != null) throw StateError('It ended with $ended before it listened: $err');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
