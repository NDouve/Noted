// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import '../../../noted_canvas/test/support/goldens.dart';

// Goldens here are made on Linux. At most 0.5 % of the pixels may differ at all (0282).
Future<void> testExecutable(FutureOr<void> Function() testMain) => runWithTolerantGoldens(testMain, maxShare: 0.005);
