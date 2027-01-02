// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/settle_saves.dart';
import 'support/notebook_folder.dart';
import 'support/trouble_world.dart';

void main() {
  late Directory root;
  late PageStore store;
  late Notebook nb;
  late String id;

  // A notebook with the real autosave delay, with one edit made inside the
  // test's fake-time zone so its autosave timer lives there.
  Future<void> startAndEdit(WidgetTester t) async {
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_settle_saves');
      store = PageStore(await Directory('${root.path}/pages').create());
      nb = Notebook(store, buildModules(), bindersFile: File('${root.path}/binders.json'));
      await nb.load();
      id = nb.currentId!;
    });
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    expect(nb.unsavedDescription, isNotNull);
  }

  Future<void> cleanUp(WidgetTester t) => t.runAsync(() async {
    nb.dispose();
    await deleteTestFolder(root);
  });

  Future<int> boxesOnDisk(WidgetTester t) async =>
      (await t.runAsync(() async => (await store.load(id)).nodes.length))!;

  testWidgets('settleSaves lands an autosave scheduled in the fake zone', (t) async {
    await startAndEdit(t);
    expect(await boxesOnDisk(t), 0);

    await settleSaves(t, nb);

    expect(nb.unsavedDescription, isNull);
    expect(await boxesOnDisk(t), 1);
    await cleanUp(t);
  });

  testWidgets('the old teardown, flush() from runAsync, waits forever on such a save', (t) async {
    await startAndEdit(t);
    // The autosave timer fires in the fake zone, so the save starts there.
    await t.pump(nb.saveDelay + const Duration(milliseconds: 1));

    final timedOut = await t.runAsync(
      () => nb.flush().then((_) => false).timeout(const Duration(seconds: 2), onTimeout: () => true),
    );
    expect(timedOut, isTrue);

    // The helper finishes the same save.
    await settleSaves(t, nb);
    expect(await boxesOnDisk(t), 1);
    await cleanUp(t);
  });

  testWidgets('settleSaves lands a binder cover edit started in the fake zone', (t) async {
    late String path;
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_settle_saves');
      store = PageStore(await Directory('${root.path}/pages').create());
      nb = Notebook(store, buildModules(), bindersFile: File('${root.path}/binders.json'));
      await nb.load();
      final folder = await Directory('${root.path}/Work').create();
      // Not the folder's name, which would follow the new title.
      await BinderStore(folder).create(Binder.create(title: 'Team', color: binderPalette.first));
      path =(await nb.addBinder(folder.path)).path;
    });
    unawaited(nb.updateBinder(path, title: 'Renamed'));
    expect(nb.unsavedDescription, contains('binder cover edit'));

    await settleSaves(t, nb);

    expect(nb.unsavedDescription, isNull);
    final found = await t.runAsync(() => BinderStore(Directory(path)).read());
    expect((found as BinderFound).binder.title, 'Renamed');
    await cleanUp(t);
  });

  testWidgets('settleSaves fails and names the page of a save that never finishes', (t) async {
    final stuck = Completer<void>();
    late FailStore stuckStore;
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_settle_saves');
      stuckStore = FailStore(await Directory('${root.path}/pages').create());
      store = stuckStore;
      nb = Notebook(store, buildModules(), bindersFile: File('${root.path}/binders.json'));
      await nb.load();
      id = nb.currentId!;
    });
    stuckStore.stall = stuck;
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));

    String? message;
    try {
      await settleSaves(t, nb, limit: const Duration(milliseconds: 300));
    } on TestFailure catch (e) {
      message = e.message;
    }
    expect(message, contains('save of page $id'));
    expect(message, contains('started and not finished'));

    stuck.complete();
    stuckStore.stall = null;
    await settleSaves(t, nb);
    await cleanUp(t);
  });

  testWidgets('settleIdle outlasts a slow save, and fails naming one that never finishes', (t) async {
    late FailStore slow;
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_settle_saves');
      store = slow = FailStore(await Directory('${root.path}/pages').create());
      nb = Notebook(store, buildModules(), saveDelay: Duration.zero, bindersFile: File('${root.path}/binders.json'));
      await nb.load();
      id = nb.currentId!;
    });
    // Longer than the turns the helper always makes.
    final landed = slow.stall = Completer<void>();
    await t.runAsync(() async => Timer(const Duration(milliseconds: 400), landed.complete));
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await settleIdle(t, [nb]);
    expect(nb.inFlightForTest, isNull);
    expect(await boxesOnDisk(t), 1);

    final stuck = slow.stall = Completer<void>();
    nb.current!.createBoxAt(const Bounds(40, 400, 0, 0));
    String? message;
    try {
      await settleIdle(t, [nb], limit: const Duration(milliseconds: 200));
    } on TestFailure catch (e) {
      message = e.message;
    }
    expect(message, contains('save of page $id'));
    stuck.complete();
    slow.stall = null;
    await settleSaves(t, nb);
    await cleanUp(t);
  });

  // The third idle turn ends it: nothing is pumped after what was looked at.
  testWidgets('settleIdle does not return on work that its own last pump started', (t) async {
    late FailStore slow;
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_settle_saves');
      store = slow = FailStore(await Directory('${root.path}/pages').create());
      nb = Notebook(store, buildModules(), saveDelay: Duration.zero, bindersFile: File('${root.path}/binders.json'));
      await nb.load();
    });
    // Whatever the load left running is over before the count starts.
    await settleSaves(t, nb);
    final held = slow.stall = Completer<void>();
    // Idle at 0, 10 and 20 ms of test time; the edit comes at 25.
    Timer(const Duration(milliseconds: 25), () => nb.current!.createBoxAt(const Bounds(40, 40, 0, 0)));

    await settleIdle(t, [nb], turns: 0);
    expect(nb.inFlightForTest, isNull);

    await t.pump(const Duration(milliseconds: 10));
    expect(nb.inFlightForTest, isNotNull, reason: 'the edit and its held save');
    held.complete();
    slow.stall = null;
    await settleSaves(t, nb);
    await cleanUp(t);
  });

  testWidgets('pumpUntil ends as soon as the condition holds, and fails naming one that never does', (t) async {
    var turns = 0;
    await pumpUntil(t, () => ++turns > 3, 'the turns');
    expect(turns, 4);
    String? message;
    try {
      await pumpUntil(t, () => false, 'the impossible', limit: const Duration(milliseconds: 50));
    } on TestFailure catch (e) {
      message = e.message;
    }
    expect(message, contains('the impossible'));
  });

  testWidgets('settleLong shows a job nobody reports that ends a second later', (t) async {
    var done = false;
    final job = Completer<void>();
    unawaited(job.future.then((_) => done = true));
    await settleIdle(t, const []);
    expect(done, isFalse, reason: 'settleIdle cannot see it');
    Zone.root.run(() => Timer(const Duration(seconds: 1), job.complete));
    await settleLong(t, const []);
    expect(done, isTrue);
  });
}
