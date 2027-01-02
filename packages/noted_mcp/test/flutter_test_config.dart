// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'support/test_trail.dart';

/// Leaves a trail of each test process in `NOTED_TEST_TRAIL`, or on GitHub in
/// the runner's temp folder, whose `test-*.log` files a failed job keeps.
/// Without either, nothing is written.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final folder = Platform.environment['NOTED_TEST_TRAIL'] ?? Platform.environment['RUNNER_TEMP'];
  if (folder != null && folder.isNotEmpty) {
    final trail = TestTrail(Directory(folder))..follow();
    IOOverrides.global = ExitTrail(trail);
  }
  await testMain();
}
