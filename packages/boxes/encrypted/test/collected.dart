// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC;

// Collections after the first three. Garbage has needed at most one of them.
const int _more = 10;

/// Collects garbage until every one of [weaks] is gone, or gives up after a fixed
/// number of collections: a target still there then is held by something.
///
/// Three collections aren't always enough for an object that nothing holds, on a
/// busy machine mostly. No frame is drawn and the test's clock stands still
/// meanwhile, so what a frame or a timer would let go is still found.
Future<void> collectGarbage(WidgetTester t, List<WeakReference<Object>> weaks) async {
  Future<void> collections(int n) =>
      t.runAsync(() => forceGC(fullGcCycles: n).timeout(const Duration(seconds: 60)));
  await collections(3);
  for (var i = 0; i < _more && weaks.any((w) => w.target != null); i++) {
    await collections(1);
  }
}
