// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/user_move.dart';

// The turn check of a folder job: a job runs only while its folder is still
// the one it was queued for.
void main() {
  late Directory root;
  late Notebook nb;
  late String path;
  late String id;

  File binderFile() => File('$path${Platform.pathSeparator}$binderFileName');

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_folder_turn');
    Directory('${root.path}/Work').createSync();
    nb = Notebook(
      PageStore(Directory('${root.path}/pages')..createSync()),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/binders.json'),
      folderCheckInterval: Duration.zero,
    );
    await nb.load();
    final s = await nb.addBinder('${root.path}/Work');
    path = s.path;
    id = s.binder!.id;
  });

  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(root);
  });

  // Holds the folder's lock, queues a job behind it, runs [meanwhile], lets go.
  // Whether the job ran.
  Future<bool> queuedBehind(Future<void> Function() meanwhile, {bool gate = true}) async {
    final hold = Completer<void>();
    final held = nb.folderLocks.run(Directory(path), () => hold.future);
    var ran = false;
    final job = nb.lockRunForTest(path, () async {
      ran = true;
      Directory(path).createSync(recursive: true);
      File('$path/written').writeAsStringSync('x');
    }, gate: gate);
    final done = job.then<Object?>((_) => null, onError: (Object e) => e);
    await meanwhile();
    hold.complete();
    await held;
    final error = await done;
    expect(ran, error == null, reason: '$error');
    if (error != null) expect(error, isA<NotebookException>());
    return ran;
  }

  // Puts another binder's file at the folder.
  void otherBinder() {
    Directory(path).createSync();
    binderFile().writeAsStringSync(
      Binder.create(id: 'abcdefabcdefabcd', title: 'Other', color: binderPalette.first).write(),
    );
  }

  for (final gate in [true, false]) {
    final kind = gate ? 'a gated job' : 'an ungated job';

    test('$kind queued before the binder left its folder is refused at its turn, and makes no folder', () async {
      final ran = await queuedBehind(gate: gate, () async {
        await userMove(Directory(path), '${root.path}/Renamed');
        nb
          ..forgetBinderIdForTest(path) // as the listing moves on
          ..leaveFolderForTest(path, id);
      });
      expect(ran, isFalse);
      expect(Directory(path).existsSync(), isFalse, reason: 'the old folder is not made again');
    });

    test('$kind queued for a removed binder does not run once another binder is listed there', () async {
      final ran = await queuedBehind(gate: gate, () async {
        await nb.removeBinder(path);
        otherBinder();
        // Its add waits for the lock, so the id is recorded as the add will.
        nb.recordBinderIdForTest(path, 'abcdefabcdefabcd');
      });
      expect(ran, isFalse);
      expect(File('$path/written').existsSync(), isFalse);
    });

    test('$kind queued for a removed binder does not run in a folder that now holds another one', () async {
      final ran = await queuedBehind(gate: gate, () async {
        await nb.removeBinder(path);
        otherBinder();
      });
      expect(ran, isFalse);
      expect(File('$path/written').existsSync(), isFalse);
    });

    test('$kind queued for a removed binder still lands in its own folder', () async {
      expect(await queuedBehind(gate: gate, () => nb.removeBinder(path)), isTrue);
    });
  }

  test('the same binder back in a folder it left takes it again', () async {
    final to = '${root.path}/Renamed';
    await userMove(Directory(path), to);
    nb.leaveFolderForTest(path, id);
    var runs = 0;
    Future<void> job() => nb.lockRunForTest(path, () async => runs++, gate: false);
    await expectLater(job(), throwsA(isA<NotebookException>()));
    expect(runs, 0);
    await userMove(Directory(to), path);
    await job();
    expect(runs, 1);
    // The folder is this binder's again: nothing is refused after it either.
    binderFile().renameSync('$path/aside');
    await job();
    expect(runs, 2);
  });

  test('another binder in a folder one left does not let a job in', () async {
    await userMove(Directory(path), '${root.path}/Renamed');
    nb.leaveFolderForTest(path, id);
    otherBinder();
    var ran = false;
    await expectLater(nb.lockRunForTest(path, () async => ran = true, gate: false), throwsA(isA<NotebookException>()));
    expect(ran, isFalse);
  });
}
