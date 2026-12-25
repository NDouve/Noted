// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'icloud_world.dart';

/// Ends the notebooks and folder accesses of [w] and waits for the landing
/// under way, for a teardown right before [IcloudWorld.dispose].
///
/// A refused save, move or delete starts a landing nothing waits for, and a
/// disposed folder access lets the one it is in the middle of finish: that one
/// still writes its temp while the test's folder is deleted.
Future<void> endLandings(IcloudWorld w) async {
  // The notebooks first, while the folder accesses still answer them.
  for (final n in w.notebooks) {
    try {
      await n.discoveryIdle;
      await n.cloudAccessIdle;
      await n.pendingRecovery();
      await n.flush();
    } on Object {
      // A test that broke the folder.
    }
  }
  for (final n in w.notebooks) {
    n.dispose();
  }
  for (final f in w.folders) {
    f.dispose();
  }
  w.notebooks.clear();
  w.folders.clear();
  // No landing starts any more. One under way holds the lock of its folder.
  if (!w.drive.existsSync()) return;
  final folders = [w.drive, ...w.drive.listSync(recursive: true, followLinks: false).whereType<Directory>()];
  for (final d in folders) {
    await w.locks.run(d, () async {});
  }
}
