// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Design review 3 R-2 and 0137: a scan ranks `<id>.canvas` first among files
// with one page id, but only for a page with no registration. Within a session
// a page stays at the file it is registered at: P is open at `0notes.canvas`
// (its own `<id>.canvas` was not there at launch); `<id>.canvas` arrives later
// and is a listed duplicate, whatever rescan or folder comes back. After a
// restart `<id>.canvas` is the page.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/io_trace.dart' show TracingIoOverrides, listOrderForTest;
import 'support/notebook_folder.dart';
import 'support/user_move.dart';

void main() {
  late Directory root;
  late Directory dir;
  late Directory rec;
  late ModuleRegistry modules;
  final sep = Platform.pathSeparator;
  final made = <Notebook>[];
  const id = 'ppsession';
  const markX = 'MARK_X_registered';
  const markO = 'MARK_O_arrived_later';
  const markNew = 'MARK_NEW_after_scan';

  // [pages]: the folder to store in (default [dir]); a Directory made inside
  // the tracing override, so its listing follows `listOrderForTest`.
  Notebook launch({Directory? pages}) {
    final nb = Notebook(
      PageStore(pages ?? dir),
      modules,
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: rec,
      bindersFile: File('${root.path}${sep}binders.json'),
      backoffFirst: const Duration(hours: 1),
      folderCheckInterval: Duration.zero,
      copyRetireAfter: const Duration(hours: 1),
    );
    made.add(nb);
    return nb;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_same_id');
    dir = await Directory('${root.path}${sep}pages').create();
    rec = Directory('${root.path}${sep}rec');
    modules = buildModules();
  });

  tearDown(() async {
    for (final n in made) {
      n.dispose();
    }
    made.clear();
    await deleteTestFolder(root);
  });

  Map<String, Object?> doc(String text) => {
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': text},
            ],
          },
        },
      ],
    },
  };

  String textWith(String mark, {String title = 'T'}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    final b = commitBox(createBox(codec, const Bounds(10, 10, 200, 40)), codec, codec.decode(doc(mark), 1));
    return writePage(NotedPage.create(PageMeta.create(id: id, title: title, order: 0)).insertNode(b));
  }

  String norm(String p) {
    final s = File(p).absolute.path.replaceAll(r'\', '/');
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  bool same(String? a, String b) => a != null && norm(a) == norm(b);

  late String x;
  late String o;
  late String oText;
  late Notebook nb;

  bool oListedDuplicate(Notebook n) =>
      n.unreadable.any((u) => same(u.path, o) && u.reason.startsWith('duplicate page id'));

  // P open at X; then `<id>.canvas` arrives with other content.
  Future<void> begin() async {
    x = '${dir.path}${sep}0notes.canvas';
    o = '${dir.path}$sep$id.canvas';
    File(x).writeAsStringSync(textWith(markX));
    nb = launch();
    await nb.load();
    await nb.open(id);
    expect(same(nb.pageFileForTest(id), x), isTrue, reason: 'P is at X when only X is there');
    oText = textWith(markO, title: 'Other');
    File(o).writeAsStringSync(oText);
    await nb.checkFile(o);
    await nb.checkFolders();
    expect(oListedDuplicate(nb), isTrue, reason: '<id>.canvas is a listed duplicate');
  }

  Future<void> expectStays() async {
    expect(same(nb.pageFileForTest(id), x), isTrue, reason: 'P stays at X');
    expect(same(nb.registeredPathForTest(id), x), isTrue);
    expect(oListedDuplicate(nb), isTrue, reason: '<id>.canvas stays a listed duplicate');
    expect(File(o).readAsStringSync(), oText, reason: '<id>.canvas is byte-identical');
    final screen = writePage(nb.current!.page);
    expect(screen, contains(markX));
    expect(screen, isNot(contains(markO)), reason: 'the open page is not merged with <id>.canvas');
  }

  Future<void> saveLandsInX() async {
    final c = nb.current!;
    final codec = modules.codecs.codecFor('noted.note')!;
    final b = c.createBoxAt(const Bounds(10, 100, 0, 0));
    c.commit(b.id, codec.decode(doc(markNew), 1));
    await nb.flush();
    expect(File(x).readAsStringSync(), contains(markNew), reason: 'the save lands in X');
    expect(File(o).readAsStringSync(), oText, reason: '<id>.canvas is still byte-identical');
  }

  test('(a) a folder rescan and a check of another file keep P at X', () async {
    await begin();
    await nb.scanLocationForTest('');
    await expectStays();
    final other = File('${dir.path}${sep}other.canvas')
      ..writeAsStringSync(
        writePage(NotedPage.create(PageMeta.create(id: 'another-page', title: 'Z', order: 5))),
      );
    await nb.checkFile(other.path);
    await nb.checkFolders();
    await nb.checkFolders();
    await expectStays();
    await saveLandsInX();
    await nb.scanLocationForTest('');
    await expectStays();
  });

  test('(b) the folder going away and coming back keeps P at X', () async {
    await begin();
    final away = '${root.path}${sep}pages-away';
    await userMove(dir, away);
    await nb.checkFolders();
    await userMove(Directory(away), dir.path);
    await nb.checkFolders();
    await nb.checkFolders();
    await expectStays();
    await saveLandsInX();
  });

  test('(c) after a restart <id>.canvas is the page', () async {
    await begin();
    await nb.flush();
    nb.dispose();
    made.remove(nb);
    // Name order lists `0notes` first, so only the ranking puts <id>.canvas ahead.
    listOrderForTest = 'sort';
    addTearDown(() => listOrderForTest = null);
    late final Notebook fresh;
    await IOOverrides.runWithIOOverrides(() async {
      fresh = launch(pages: Directory(dir.path));
      await fresh.load();
      await fresh.open(id);
    }, TracingIoOverrides());
    expect(same(fresh.pageFileForTest(id), o), isTrue, reason: 'a fresh launch ranks <id>.canvas first');
    expect(fresh.unreadable.any((u) => same(u.path, x) && u.reason.startsWith('duplicate page id')), isTrue);
  });
}
