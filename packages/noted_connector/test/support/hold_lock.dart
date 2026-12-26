// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

// Holds the lock of the file given until its standard input closes: a lock of
// macOS and Linux doesn't exclude its own process.
Future<void> main(List<String> arguments) async {
  final file = File(arguments.single).openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
  stdout.writeln('held');
  await stdin.drain<void>();
  file.closeSync();
}
