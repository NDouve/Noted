// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:developer' show reachabilityBarrier;

// Rounds of three collections. Garbage has gone in the first, the rest are a reserve.
const int _rounds = 6;

/// Collects garbage until every one of [weaks] is gone, or gives up after a fixed
/// number of collections: a target still there then is held by something.
///
/// It never yields: no timer (real or fake), microtask, callback or frame runs until
/// it returns, so whatever holds a target when it starts, however briefly, still
/// holds it at the end.
void collectGarbage(List<WeakReference<Object>> weaks) {
  for (var i = 0; i < _rounds; i++) {
    _collect(3);
    if (weaks.every((w) => w.target == null)) return;
  }
}

// Allocates until the collector has run [times] times over the whole heap.
@pragma('vm:never-inline')
void _collect(int times) {
  final until = reachabilityBarrier + times;
  final watch = Stopwatch()..start();
  final kept = List<Object?>.filled(100, null);
  for (var i = 0; reachabilityBarrier < until; i++) {
    kept[i % kept.length] = List<int>.filled(30000, i);
    if (watch.elapsed > const Duration(seconds: 60)) throw TimeoutException('no garbage collection');
  }
}
