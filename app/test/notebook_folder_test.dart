// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/onedrive_world.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/trouble_world.dart' show FailStore;

void main() {
  late Directory root;
  late Notebook nb;
  final gate = Completer<void>();

  // A notebook with the real autosave delay.
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_folder_rule');
    nb = Notebook(PageStore(await Directory('${root.path}/pages').create()), buildModules());
    await nb.load();
  });

  tearDown(() async {
    if (!nb.disposedForTest) nb.dispose();
    await deleteTestFolder(root);
  });

  test('a notebook with an unsaved change is not settled, and the check says why', () {
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));

    expect(
      () => expectSettled([nb], what: 'at teardown'),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', allOf(contains('at teardown'), contains('autosave')))),
    );
  });

  test('a job still running on the save chain is not settled; settling gives up and names it', () async {
    final hold = Completer<void>();
    unawaited(nb.runOnChainForTest(() => hold.future));

    await expectLater(
      settleNotebooks(notebooks: [nb], limit: const Duration(milliseconds: 300)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('save chain'))),
    );

    hold.complete();
    await settleNotebooks(notebooks: [nb]);
    expectSettled([nb]);
  });

  // A leave that times out detaches the chain, whose save still writes later,
  // after dispose too: the folder is not free until it has ended.
  test('a save left behind on a detached chain is not settled after dispose', () async {
    final store = PageStore(await Directory('${root.path}/left').create());
    final other = Notebook(
      store,
      buildModules(),
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: Directory('${root.path}/rec'),
      leaveSaveLimit: const Duration(milliseconds: 100),
    );
    await other.load();
    final id = other.currentId!;
    final next = await other.createPage();
    await other.open(id);
    other.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    final hold = Completer<void>();
    unawaited(other.runOnChainForTest(() => hold.future));
    await other.open(next);
    other.dispose();

    expect(other.inFlightForTest, contains('save of page $id'));

    hold.complete();
    await settleNotebooks(notebooks: [other]);
    expect((await store.load(id)).nodes.length, 1);
  });

  testWidgets('letWorkEnd does not wait for a change that only the test clock saves', (t) async {
    await settleSaves(t, nb); // its start
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    final before = t.binding.clock.now();

    await letWorkEnd(t, nb);

    expect(t.binding.clock.now(), before, reason: 'no round was made');
    expect(nb.inFlightForTest, contains('autosave timer'), reason: 'not saved: that is the test\'s to do');
    await settleSaves(t, nb);
  });

  testWidgets('letWorkEnd waits for a change whose autosave delay is short', (t) async {
    late final Notebook other;
    await t.runAsync(() async {
      final pages = await Directory('${root.path}/short').create();
      other = Notebook(PageStore(pages), buildModules(), saveDelay: const Duration(milliseconds: 20));
      await other.load();
    });
    await settleSaves(t, other);
    other.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    expect(other.inFlightForTest, contains('autosave timer'));

    await letWorkEnd(t, other);

    expect(other.inFlightForTest, isNull);
    other.dispose();
  });

  // As long as noted_core waits when a file is refused three times.
  testWidgets('settleSaves lets a pause before another try end, however short the autosave delay is', (t) async {
    late final Notebook other;
    await t.runAsync(() async {
      final pages = await Directory('${root.path}/paused').create();
      other = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero);
      await other.load();
    });
    await settleSaves(t, other);
    unawaited(other.runOnChainForTest(() => Future<void>.delayed(const Duration(milliseconds: 700))));

    await settleSaves(t, other);

    expect(other.inFlightForTest, isNull);
    other.dispose();
  });

  testWidgets('letWorkEnd waits for other work beside such a change, and names it when it does not end', (t) async {
    final hold = Completer<void>();
    unawaited(nb.runOnChainForTest(() => hold.future));
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));

    String? told;
    try {
      await letWorkEnd(t, nb, limit: const Duration(milliseconds: 300));
    } on TestFailure catch (e) {
      told = e.message;
    }
    expect(told, contains('save chain'));

    Timer(const Duration(milliseconds: 5), hold.complete); // a few rounds from now
    await letWorkEnd(t, nb);
    expect(hold.isCompleted, isTrue);
    expect(nb.inFlightForTest, isNot(contains('save chain')));
    await settleSaves(t, nb);
  });

  // Each kind of work the notebook reports, held open, makes settling give up
  // naming it; once it ends the notebook settles.
  Future<void> expectNamed(String name) => expectLater(
    settleNotebooks(notebooks: [nb], limit: const Duration(milliseconds: 300)),
    throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains(name))),
  );

  test('a settings file read in flight is not settled, and is named', () async {
    final hold = Completer<void>();
    final other = Notebook(
      PageStore(Directory('${root.path}/pages')),
      buildModules(),
      bindersFile: File('${root.path}/binders.json'),
    );
    addTearDown(() async {
      if (!hold.isCompleted) hold.complete();
      await settleNotebooks(notebooks: [other]);
      other.dispose();
    });
    other.binderHook = (point, path) => point == 'settings-read' ? hold.future : Future<void>.value();
    unawaited(other.load());
    await realIoUntil(() => other.inFlightForTest?.contains('readSettingsBytes') ?? false, 'the settings read');

    await expectLater(
      settleNotebooks(notebooks: [other], limit: const Duration(milliseconds: 300)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('readSettingsBytes'))),
    );

    hold.complete();
    await settleNotebooks(notebooks: [other]);
  });

  test('an attachment file check in flight is not settled, and is named', () async {
    final check = nb.attachments!.verify('0' * 64 + '.png', size: 0);

    expect(nb.inFlightForTest, contains('attachment file checks'));
    await check;
    await settleNotebooks(notebooks: [nb]);
  });

  test('a recovery replay or landing in flight is not settled, and is named', () async {
    final run = nb.recoverNowForTest();

    expect(nb.inFlightForTest, contains('recoverPending'));
    await run;
    await settleNotebooks(notebooks: [nb]);
  });

  test('a queued file check is not settled, and is named', () async {
    final hold = Completer<void>();
    unawaited(nb.runOnChainForTest(() => hold.future));
    final check = nb.checkFile('${root.path}/pages/none.canvas');

    expect(nb.inFlightForTest, contains('check queue'));
    await expectNamed('check queue');
    hold.complete();
    await check;
    await settleNotebooks(notebooks: [nb]);
  });

  test('a pending watcher debounce timer is not settled, and is named', () async {
    final other = Notebook(
      PageStore(Directory('${root.path}/watched')..createSync()),
      buildModules(),
      watchFiles: true,
      watchDebounce: const Duration(milliseconds: 1500),
    );
    addTearDown(() async {
      await settleNotebooks(notebooks: [other]);
      other.dispose();
    });
    await other.load();
    await settleNotebooks(notebooks: [other]);
    File('${root.path}/watched/stray.canvas').writeAsStringSync('{}');
    await realIoUntil(() => other.inFlightForTest?.contains('debounce') ?? false, 'the watcher event');

    await expectLater(
      settleNotebooks(notebooks: [other], limit: const Duration(milliseconds: 300)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('debounce'))),
    );
  });

  test('a save left behind by a leave is not settled once the notebook is disposed, and is named', () async {
    final hold = Completer<void>();
    final other = Notebook(
      PageStore(Directory('${root.path}/left')..createSync()),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      leaveSaveLimit: const Duration(milliseconds: 50),
      recoveryDirectory: Directory('${root.path}/left-rec'),
    );
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
    });
    await other.load();
    final id = other.currentId!;
    final next = await other.createPage();
    await other.open(id);
    await other.flush();
    other.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    other.syncHook = (point, _) => point == 'check-start' ? hold.future : Future<void>.value();
    await other.open(next); // gives up on the held save
    other.dispose();

    expect(notebooksIn(root), contains(other));
    expect('save of page $id'.allMatches(inFlightOf([other])!), hasLength(1), reason: 'named once');
    await expectLater(
      settleNotebooks(notebooks: [other], limit: const Duration(milliseconds: 300)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('save of page $id'))),
    );

    hold.complete();
    await settleNotebooks(notebooks: [other]);
  });

  test('a cloud sync round in flight is not settled, and is named', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final w = await OneDriveWorld.create(pageInFolder: true);
    addTearDown(() async {
      if (!gate.isCompleted) gate.complete();
      w.sync.dispose();
      await settleNotebooks(under: w.top);
      await w.close();
    });
    w.runner.hold = gate;
    await w.sync.start();
    unawaited(w.sync.checkNow());
    await realIoUntil(() => w.sync.inFlightForTest != null, 'the pull round');

    expect(syncsIn(w.top), contains(w.sync));
    expect(syncsIn(Directory('${w.top.path}-other')), isEmpty, reason: 'only a folder that contains it');
    await expectLater(
      settleNotebooks(under: w.top, limit: const Duration(milliseconds: 300)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('pull round'))),
    );

    gate.complete();
    await settleNotebooks(under: w.top);
  });

  // A save that hung while its page was left runs on a chain of its own. It
  // still writes after the notebook is disposed.
  test('a save left behind on its page is still reported after the dispose', () async {
    final pages = Directory('${root.path}/hung')..createSync();
    final store = FailStore(pages);
    final other = Notebook(
      store,
      buildModules(),
      saveDelay: const Duration(hours: 1),
      leaveSaveLimit: const Duration(milliseconds: 100),
      recoveryDirectory: Directory('${root.path}/rec'),
    );
    final hold = Completer<void>();
    final reached = Completer<void>();
    addTearDown(() async {
      if (!store.stall!.isCompleted) store.stall!.complete();
      if (!hold.isCompleted) hold.complete();
      if (!other.disposedForTest) other.dispose();
      await settleNotebooks(notebooks: [other]);
    });
    store.stall = Completer<void>();
    await other.load();
    final id = other.currentId!;
    store.stallId = id;
    final next = await other.createPage();
    await other.open(id);
    other.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await other.open(next); // gives up on the save, and keeps its edit
    // Once it goes on, the save has recovery delete what was kept for it: held there.
    other.recoveryStoreForTest!.hook = (point) {
      if (point != 'delete') return Future<void>.value();
      if (!reached.isCompleted) reached.complete();
      return hold.future;
    };
    other.dispose();

    expect(other.inFlightForTest, contains('save of page $id'));
    await expectLater(
      settleNotebooks(notebooks: [other], limit: const Duration(milliseconds: 300)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('save of page $id'))),
    );

    // The save waits only a moment for recovery, which goes on without it and is
    // reported as long as it does.
    store.stall!.complete();
    await reached.future.timeout(const Duration(seconds: 20));
    await realIoUntil(() => !(other.inFlightForTest?.contains('save of page') ?? false), 'the save to end');
    await expectLater(
      settleNotebooks(notebooks: [other], limit: const Duration(milliseconds: 300)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('retire'))),
    );
    hold.complete();
    await settleNotebooks(notebooks: [other]);
  });

  test('deleteTestFolder lands the pending save first, then deletes the folder', () async {
    final id = nb.currentId!;
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    final store = PageStore(Directory('${root.path}/pages'));

    // The notebook's own folder: found without being named.
    expect(notebooksIn(root), contains(nb));
    await settleNotebooks(under: root);
    expect((await store.load(id)).nodes.length, 1);
    nb.dispose();
    await deleteTestFolder(root);

    expect(root.existsSync(), isFalse);
    expect(notebooksIn(root), isEmpty, reason: 'a settled, disposed notebook is no longer watched');
  });

  test('a notebook in another folder is not waited for', () async {
    final other = await Directory.systemTemp.createTemp('noted_folder_rule_other');
    addTearDown(() async {
      if (other.existsSync()) await other.delete(recursive: true);
    });

    expect(notebooksIn(other), isEmpty);
    await deleteTestFolder(other);
    expect(other.existsSync(), isFalse);
  });
}
