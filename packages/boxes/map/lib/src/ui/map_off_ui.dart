// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

/// Runs [job] off the UI thread. On the web there are no isolates, and it runs
/// on the UI thread after the next frame, so that what is being waited for
/// shows.
Future<R> runOffUi<R>(R Function() job) async {
  if (kIsWeb) await Future<void>.delayed(const Duration(milliseconds: 50));
  return compute(_call<R>, job);
}

R _call<R>(R Function() job) => job();
