// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_connector/src/command_line.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await runConnector(arguments, out: stdout, err: stderr, isLockHeld: isLockHeldByProgram);
}
