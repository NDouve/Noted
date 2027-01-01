// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart' show fail;
import 'package:noted/src/notebook.dart';

import 'io_trace.dart';

/// Moves the file or folder [from] to [to], as the user or a sync client does
/// beside a running Noted.
Future<void> userMove(FileSystemEntity from, String to, {bool? windows}) =>
    whenFree(() => from.renameSync(to), from: from.path, to: to, windows: windows);

/// Deletes [what], as the user or a sync client does beside a running Noted.
Future<void> userDelete(FileSystemEntity what, {bool recursive = false, bool? windows}) =>
    whenFree(() => what.deleteSync(recursive: recursive), from: what.path, to: what.path, what: 'the delete', windows: windows);

/// Runs [step], a rename of [from] to [to] (or [what], said in the failure) made by
/// someone else than Noted.
///
/// Windows refuses it (errno 5 or 32, or 145 for a folder that was only half
/// deleted) while anything has the file open, or a file in the folder: also Noted,
/// which reads these files for a moment in its background checks. The user then tries
/// again, and so does this, for 2 s and on Windows only (or in the probe of
/// io_probe.dart). A hold that lasts longer is a fault of the one that has it: this
/// fails, naming what this process has open there. [windows] stands in for the
/// platform, for a test.
///
/// Not from a widget test's own zone (use `runAsync`): real time has to pass.
Future<void> whenFree(
  void Function() step, {
  required String from,
  required String to,
  String what = 'the move',
  bool? windows,
}) async {
  const limit = Duration(seconds: 2);
  final trace = IoTrace.instance;
  final clock = Stopwatch()..start();
  while (true) {
    try {
      // The trace reports a refusal once, below, and not at each try.
      trace.muted = true;
      try {
        return step();
      } finally {
        trace.muted = false;
      }
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (!(windows ?? openFilesStay) || !const {5, 32, 145}.contains(code)) rethrow;
      if (clock.elapsed > limit) {
        final running = [for (final n in Notebook.liveForTest) ?n.inFlightForTest];
        fail(
          'Still refused after ${limit.inSeconds} s: $e\n'
          '${trace.describe(what, from, code!, to: to)}\n'
          '${trace.opened(from, to)}\n'
          'Notebooks: ${running.isEmpty ? 'nothing in flight' : running.join(' | ')}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }
}
