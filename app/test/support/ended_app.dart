// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' show fail;
import 'package:noted/src/notebook.dart';

import 'real_io.dart';
import 'same_path.dart';
import 'user_move.dart';

// A test that ends Noted only disposes the notebook: no process is killed, so what
// it had begun runs on. It can still write, delete or put a file in place, also after
// the test has put the disk back as it was when Noted ended, and the next start then
// finds another disk. On Windows a file it has open can't be deleted either.

/// Waits until [nb], which is disposed, has no work left on the disk: nothing in flight,
/// and no job on its recovery folder. The first alone is not enough, as a mark in
/// recovery is written after the notebook has let go of it.
///
/// Fails after [limit] (scaled by [realIoScale]), saying what still runs.
Future<void> endedWork(
  Notebook nb, {
  Duration limit = const Duration(seconds: 10),
}) async {
  final rec = nb.recoveryStoreForTest;
  final end = limit * realIoScale;
  final clock = Stopwatch()..start();
  // Three times in a row, a moment apart, with no change of the recovery folder in
  // between: what ends can start something else.
  for (var quiet = 0; quiet < 3;) {
    final before = rec?.revision ?? 0;
    if (quiet > 0) await Future<void>.delayed(const Duration(milliseconds: 10));
    // A job of its own on the folder runs once those before it are over.
    var free = rec == null;
    if (rec != null) {
      unawaited(
        rec
            .transaction((_) async {})
            .then<void>((_) => free = true, onError: (Object _) => free = true),
      );
    }
    do {
      if (clock.elapsed > end) {
        fail(
          'The ended Noted still works after $end: '
          '${[?nb.inFlightForTest, if (!free || (rec?.hasAbandonedJob ?? false)) 'a job on the recovery folder'].join('; ')}.',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    } while (!free);
    final still =
        rec == null || rec.revision == before + 1; // this look's own job alone
    quiet =
        nb.inFlightForTest == null &&
            !(rec?.hasAbandonedJob ?? false) &&
            still
        ? quiet + 1
        : 0;
  }
}

/// Puts [folders] back as they were when [nb], now disposed, ended: [files] by path, and
/// no other file (a lock file stays). Waits for the work of [nb] first ([endedWork]).
Future<void> putDiskBack(
  Map<String, List<int>> files,
  List<Directory> folders, {
  required Notebook nb,
}) async {
  await endedWork(nb);
  for (final folder in folders) {
    for (final f in folder.listSync(recursive: true).whereType<File>()) {
      final path = f.path;
      if (files.keys.any((p) => samePath(p, path)) || path.endsWith('.lock')) {
        continue;
      }
      await whenFree(
        () => File(path).deleteSync(),
        from: path,
        to: path,
        what: 'the delete',
      );
    }
  }
  for (final MapEntry(key: path, value: bytes) in files.entries) {
    final f = File(path)..parent.createSync(recursive: true);
    await whenFree(
      () => f.writeAsBytesSync(bytes),
      from: path,
      to: path,
      what: 'the write',
    );
  }
}
