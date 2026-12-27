// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'support/io_trace.dart';
import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

void main() {
  late Directory root;
  late Directory pages;
  late Directory folder;
  late Directory away;
  late List<Notebook> opened;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_binder_gone');
    pages = await Directory('${root.path}/pages').create();
    folder = await Directory('${root.path}/Work').create();
    away = Directory(awayFrom('${root.path}/Work'));
    opened = [];
  });

  Notebook make({bool watch = true}) {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders.json'),
      watchFiles: watch,
      watchDebounce: const Duration(milliseconds: 40),
      folderCheckInterval: watch ? const Duration(milliseconds: 100) : Duration.zero,
    );
    opened.add(nb);
    return nb;
  }

  tearDown(() async {
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    opened.clear();
    await deleteTestFolder(root);
  });

  File binderFile() => File('${folder.path}/$binderFileName');
  File pageFile(String id) => File('${folder.path}/$id.canvas');

  Future<void> until(
    bool Function() ok, {
    int ms = 5000,
    String what = 'condition',
    String Function()? state,
  }) async {
    final end = DateTime.now().add(Duration(milliseconds: ms));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('$what not reached in time${state == null ? '' : ' (${state()})'}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  // Windows refuses to rename a folder while a file in it is open, which
  // happens for a moment when the notebook reads it. Retry, as a sync client
  // moving the folder would.
  Future<void> rename(Directory from, String to) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (true) {
      try {
        await userMove(from, to);
        return;
      } on FileSystemException {
        if (DateTime.now().isAfter(end)) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  }

  Future<void> takeAway() => rename(folder, away.path);
  Future<void> bringBack() => rename(away, folder.path);

  // A binder with a page and a subpage; the page is open and has a box.
  Future<({Notebook nb, BinderSection s, String page, String sub})> setUpBinder() async {
    final nb = make();
    await nb.load();
    final s = await nb.addBinder(folder.path);
    final p = await nb.createPage(binderPath: s.path);
    final sub = await nb.createPage(parentId: p);
    await nb.open(p);
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await nb.flush();
    return (nb: nb, s: s, page: p, sub: sub);
  }

  test('removed while running: pages stay listed, read-only, nothing written', () async {
    final d = await setUpBinder();
    final nb = d.nb;
    final s = d.s;
    await takeAway();
    await until(() => s.missing);

    expect(s.status, BinderStatus.unavailable);
    expect(s.tree.descendantsOf(d.page), [d.sub]);
    expect(nb.isReadOnlyPage(d.page), isTrue);
    expect(nb.currentId, d.page);
    expect(nb.current!.readOnly, isTrue);
    expect(nb.readOnlyReason, isNotNull);
    expect(readPage(File('${away.path}/${d.page}.canvas').readAsStringSync()).nodes, hasLength(1));

    final before = away.listSync().map((e) => e.path).toList()..sort();
    await expectLater(nb.createPage(binderPath: s.path), throwsA(isA<NotebookException>()));
    await expectLater(nb.createPage(parentId: d.page), throwsA(isA<NotebookException>()));
    await expectLater(nb.rename(d.sub, 'x'), throwsA(isA<NotebookException>()));
    await expectLater(nb.delete(d.sub), throwsA(isA<NotebookException>()));
    await expectLater(nb.moveToLocation(d.sub), throwsA(isA<NotebookException>()));
    await nb.updateBinder(s.path, title: 'x');
    nb.showCover(s.path);
    expect(nb.coverPath, isNull);
    await nb.flush();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(folder.existsSync(), isFalse);
    expect(away.listSync().map((e) => e.path).toList()..sort(), before);
    // Another page of the binder can't be opened while it is away.
    await expectLater(nb.open(d.sub), throwsA(isA<NotebookException>()));
  });

  test('restored: editable again, watcher and cover work', () async {
    final d = await setUpBinder();
    final nb = d.nb;
    await takeAway();
    await until(() => d.s.missing);
    await bringBack();
    await until(() => nb.binders.single.available);
    final back = nb.binders.single;
    expect(back.missing, isFalse);
    expect(back.tree.descendantsOf(d.page), [d.sub]);
    expect(nb.isReadOnlyPage(d.page), isFalse);
    expect(nb.current!.readOnly, isFalse);
    expect(nb.readOnlyReason, isNull);
    nb.showCover(back.path);
    expect(nb.coverPath, back.path);
    await nb.updateBinder(back.path, title: 'Back');
    expect(binderFile().readAsStringSync(), contains('Back'));

    // Editing saves again.
    nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
    await nb.flush();
    expect(readPage(pageFile(d.page).readAsStringSync()).nodes, hasLength(2));

    // The watcher is running: another instance's change merges into the open page.
    final other = make(watch: false);
    await other.load();
    await other.open(d.page);
    other.current!.createBoxAt(const Bounds(300, 300, 0, 0));
    await other.flush();
    await until(() => nb.current!.page.nodes.length == 3);
  });

  test('a change made elsewhere while away is merged into the open page', () async {
    final d = await setUpBinder();
    final nb = d.nb;
    await takeAway();
    await until(() => d.s.missing, ms: 15000, what: 'the binder missing');
    await bringBack();
    final second = make(watch: false);
    await second.load();
    await second.open(d.page);
    second.current!.createBoxAt(const Bounds(300, 300, 0, 0));
    await second.flush();
    // Seen once on CI, not reproduced in 120 local runs. The folder timer
    // alone must bring the binder back (no extra checks here, so a binder
    // stuck neither missing nor available still fails); a failure says what
    // state the binder was in.
    await until(
      () => nb.binders.single.available,
      ms: 30000,
      what: 'the binder back',
      state: () {
        final b = nb.binders.single;
        return 'status ${b.status}, missing ${b.missing}, reason ${b.reason}';
      },
    );
    await until(() => nb.current!.page.nodes.length == 2, ms: 15000, what: 'the change merged');
    expect(nb.current!.readOnly, isFalse);
  });

  test('missing at startup, then appears', () async {
    final first = make(watch: false);
    await first.load();
    final s0 = await first.addBinder(folder.path);
    final p = await first.createPage(binderPath: s0.path);
    await first.flush();
    first.dispose();
    opened.clear();
    await takeAway();

    final nb = make();
    await nb.load();
    final s = nb.binders.single;
    expect(s.status, BinderStatus.unavailable);
    expect(s.missing, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(folder.existsSync(), isFalse);

    await bringBack();
    await until(() => nb.binders.single.available);
    expect(nb.binders.single.tree[p], isNotNull);
    await nb.open(p);
    expect(nb.current!.readOnly, isFalse);
    nb.showCover(folder.path);
    expect(nb.coverPath, isNotNull);
  });

  test('gone while the binder file was damaged, then back with a good file', () async {
    final d = await setUpBinder();
    final nb = d.nb;
    final good = binderFile().readAsStringSync();
    binderFile().writeAsStringSync('{ not json');
    await nb.checkBinderFile(binderFile().path);
    expect(nb.binders.single.status, BinderStatus.unreadable);
    await takeAway();
    await until(() => nb.binders.single.missing && nb.binders.single.status == BinderStatus.unavailable);
    expect(nb.binders.single.status, BinderStatus.unavailable);
    expect(nb.isReadOnlyPage(d.page), isTrue);

    // Back, still damaged: the damaged state.
    await bringBack();
    await until(() => !nb.binders.single.missing && nb.binders.single.status == BinderStatus.unreadable && nb.current!.readOnly);
    expect(nb.binders.single.status, BinderStatus.unreadable);
    expect(nb.current!.readOnly, isTrue);
    expect(binderFile().readAsStringSync(), '{ not json');

    await takeAway();
    await until(() => nb.binders.single.missing && nb.binders.single.status == BinderStatus.unavailable);
    // Back with a good file.
    File('${away.path}/$binderFileName').writeAsStringSync(good);
    await bringBack();
    await until(() => nb.binders.single.available && !nb.current!.readOnly && !nb.isReadOnlyPage(d.page));
    expect(nb.current!.readOnly, isFalse);
    expect(nb.isReadOnlyPage(d.page), isFalse);
  });

  test('moving a page into a binder that is away is refused', () async {
    final d = await setUpBinder();
    final nb = d.nb;
    final standalone = nb.tree.roots.first.id;
    await takeAway();
    await until(() => d.s.missing);
    await expectLater(
      nb.moveToLocation(standalone, binderPath: d.s.path),
      throwsA(isA<NotebookException>()),
    );
    await expectLater(nb.move(standalone, parentId: d.page), throwsA(isA<NotebookException>()));
    expect(nb.tree[standalone], isNotNull);
    expect(folder.existsSync(), isFalse);
  });

  // The reviewer's theory for the CI failure above: the check that finds the
  // folder back reads a binder file another instance is just replacing (the
  // file is absent for a moment), so the binder is disabled ("no binder file");
  // the other instance's publish lands before the binder's watcher is running,
  // and a disabled binder that isn't "missing" has no later trigger.
  //
  // The seam: the first watcher started on the binder's folder after the folder
  // is back first lets the other instance publish its file, so the watcher
  // never sees the event. The check read the file before, with it absent.
  test('a folder check that meets another instance replacing the binder file still brings the binder back', () async {
    final d = await setUpBinder();
    final nb = d.nb;
    final good = binderFile().readAsStringSync();
    await takeAway();
    await until(() => d.s.missing, what: 'the binder missing');
    // The other instance has set the binder file aside, not yet published.
    File('${away.path}/$binderFileName').deleteSync();

    final previous = IOOverrides.current;
    var published = false;
    IOOverrides.global = _PublishBeforeWatch(
      folder.path,
      () {
        if (published) return;
        published = true;
        binderFile().writeAsStringSync(good);
      },
    );
    addTearDown(() => IOOverrides.global = previous);

    await bringBack();
    await until(() => published, what: 'the folder check to start a watcher');
    IOOverrides.global = previous;
    // The file is on disk and the folder timer keeps running.
    expect(binderFile().existsSync(), isTrue);
    await until(
      () => nb.binders.single.available,
      ms: 5000,
      what: 'the binder back',
      state: () {
        final b = nb.binders.single;
        return 'status ${b.status}, missing ${b.missing}, fileMissing ${b.fileMissing}, reason ${b.reason}';
      },
    );
  });

  // The check that brings a disabled binder back awaits the binder read; a user
  // who removes the binder meanwhile must not see it come back (nor have it
  // saved into the list again).
  test('a binder removed while the folder check reopens it stays removed', () async {
    final d = await setUpBinder();
    final nb = d.nb;
    final good = binderFile().readAsStringSync();
    await takeAway();
    await until(() => d.s.missing, what: 'the binder missing');
    File('${away.path}/$binderFileName').deleteSync();

    final previous = IOOverrides.current;
    var published = false;
    IOOverrides.global = _PublishBeforeWatch(folder.path, () {
      if (published) return;
      published = true;
      binderFile().writeAsStringSync(good);
    });
    addTearDown(() => IOOverrides.global = previous);

    // The reopen is held once it has read the file.
    final reached = Completer<void>();
    final release = Completer<void>();
    nb.binderHook = (point, path) async {
      if (point == 'parsed' && !reached.isCompleted) {
        reached.complete();
        await release.future;
      }
    };
    await bringBack();
    await reached.future.timeout(const Duration(seconds: 10), onTimeout: () => fail('the check never reopened the binder'));
    IOOverrides.global = previous;

    await nb.removeBinder(d.s.path);
    release.complete();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await nb.flush();
    expect(nb.binders, isEmpty);
    expect(File('${root.path}/app/binders.json').readAsStringSync(), isNot(contains('Work')));
    expect(nb.pageTitleOf(d.sub), isNull);
    expect(nb.pageTitleOf(d.page), isNull);
  });

  // No watcher here, as on a phone: no later event brings the change.
  test('the open page absent as its time is read is merged when its folder is back', () async {
    final d = await setUpBinder();
    d.nb.dispose();
    opened.clear();
    final nb = make(watch: false);
    await nb.load();
    await nb.open(d.page);
    await takeAway();
    await nb.checkFolders();
    expect(nb.binders.single.missing, isTrue);
    await bringBack();
    final other = make(watch: false);
    await other.load();
    await other.open(d.page);
    other.current!.createBoxAt(const Bounds(300, 300, 0, 0));
    await other.flush();

    var failed = false;
    // The first read of the time is the binder's, the second the open page's.
    _hookModified(pageFile(d.page).path, (n, read) {
      if (n != 2) return read();
      failed = true;
      throw PathNotFoundException(pageFile(d.page).path, const OSError('', 2));
    });
    await nb.checkFolders();
    expect(failed, isTrue);
    expect(nb.binders.single.available, isTrue);
    expect(nb.current!.page.nodes, hasLength(2));
  });

  testWidgets('the sidebar says "On another device" and keeps the pages, greyed', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late ({Notebook nb, BinderSection s, String page, String sub}) d;
    await tester.runAsync(() async {
      d = await setUpBinder();
      await takeAway();
      await d.nb.checkFolders();
    });
    await tester.pumpWidget(MaterialApp(home: Home(notebook: d.nb)));
    await tester.pump();

    expect(find.text('On another device'), findsOneWidget);
    final row = find.byKey(ValueKey('page-row-${d.page}'));
    expect(row, findsOneWidget);
    expect(find.byKey(ValueKey('page-row-${d.sub}')), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.byType(PopupMenuButton<String>)),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('read-only-banner')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      for (final nb in opened) {
        nb.dispose();
      }
      opened.clear();
    });
  });

  // Another program's save moves a file aside between the listing of the folder
  // and what is read of each file after it.
  for (final binderFile in [false, true]) {
    test('a binder opened while ${binderFile ? 'its binder file' : 'a page file'} is set aside is available', () async {
      final made = make(watch: false);
      await made.load();
      await made.addBinder(folder.path);
      final id = await made.createPage(binderPath: made.binders.single.path);
      await made.flush();
      File? aside;
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        folderCheckInterval: Duration.zero,
        storeFactory: (d) => _AfterScan(d, () {
          final f = binderFile ? File('${d.path}/$binderFileName') : pageFile(id);
          if (d.path.endsWith('Work') && f.existsSync()) aside = f.renameSync('${f.path}.0123456789abcdef$asideSuffix');
        }),
      );
      opened.add(nb);
      await nb.load();
      expect(aside, isNotNull);
      final b = nb.binders.single;
      expect((b.status, b.reason), (BinderStatus.available, null));
      expect(b.tree[id], isNotNull);
      expect(b.lastEdited, isNotNull, reason: 'from the file that can be read');
    });
  }
}

typedef _ReadModified = Future<DateTime> Function(int n, Future<DateTime> Function() read);

/// Until the test ends, reading the modified time of the file [path] goes
/// through [onRead], which gets the number of the read, from 1.
void _hookModified(String path, _ReadModified onRead) {
  final previous = IOOverrides.current;
  IOOverrides.global = _HookModified(path, onRead);
  addTearDown(() => IOOverrides.global = previous);
}

base class _HookModified extends IOOverrides {
  _HookModified(this.path, this.onRead);
  final String path;
  final _ReadModified onRead;
  int _reads = 0;

  @override
  File createFile(String p) {
    final real = IOOverrides.runWithIOOverrides(() => File(p), _PublishBeforeWatch._plain);
    if (!samePath(p, path)) return real;
    return _ModifiedHookFile(real, (read) => onRead(++_reads, read));
  }
}

class _ModifiedHookFile extends TracingFile {
  _ModifiedHookFile(File f, this.onRead) : super(f, IoTrace.instance);
  final Future<DateTime> Function(Future<DateTime> Function() read) onRead;

  @override
  Future<DateTime> lastModified() async => onRead(super.lastModified);
}

/// File system overrides under which the folder [path]'s first `watch` runs
/// [beforeWatch] first (another instance's write landing before the watcher is
/// live). Everything else is the real file system.
base class _PublishBeforeWatch extends IOOverrides {
  _PublishBeforeWatch(this.path, this.beforeWatch);
  final String path;
  final void Function() beforeWatch;

  static final IOOverrides _plain = _Plain();

  @override
  Directory createDirectory(String p) {
    final real = IOOverrides.runWithIOOverrides(() => Directory(p), _plain);
    return samePath(p, path) ? _WatchHook(real, beforeWatch) : real;
  }
}

base class _Plain extends IOOverrides {}

class _WatchHook extends TracingDirectory {
  _WatchHook(Directory d, this.beforeWatch) : super(d, IoTrace.instance);
  final void Function() beforeWatch;

  @override
  Stream<FileSystemEvent> watch({int events = FileSystemEvent.all, bool recursive = false}) {
    beforeWatch();
    return super.watch(events: events, recursive: recursive);
  }
}

/// A store that runs [after] once each listing is made.
class _AfterScan extends PageStore {
  _AfterScan(super.directory, this.after);

  final void Function() after;

  @override
  Future<List<PageEntry>> scan({
    bool createFolder = true,
    bool sweep = true,
    bool stamps = false,
    void Function(String path)? afterFileRead,
    Map<String, String> registered = const {},
    CoordinationCheck? expect,
    bool Function()? stillAllowed,
  }) async {
    final out = await super.scan(
      createFolder: createFolder,
      sweep: sweep,
      stamps: stamps,
      afterFileRead: afterFileRead,
      registered: registered,
      expect: expect,
      stillAllowed: stillAllowed,
    );
    after();
    return out;
  }
}
