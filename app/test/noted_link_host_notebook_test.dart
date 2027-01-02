// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/notebook_link_host.dart';
import 'package:noted_box_plan/noted_box_plan.dart' show PlanCodec;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';
import 'support/page_save.dart';
import 'support/user_move.dart';

// The notebook's link host without the screen: what a link to a page that is
// away, a page that won't open, or a box id on two pages does.

const _a = '1000000000000001';
const _b = '1000000000000002';
const _dup = 'b100000000000001';
const _only = 'b100000000000002';
const _away = '3000000000000001';
const _awayBox = 'b300000000000001';

BoxRecord _box(String id) => BoxRecord.create(
  id: id,
  typeId: 'noted.note',
  dataVersion: 1,
  bounds: const Bounds(40, 40, 300, 100),
  data: RawJson.encode({
    'document': {'type': 'page', 'children': <Object?>[]},
  }),
  snapshotText: 'Box $id',
  rev: 'r',
);

NotedPage _page(String id, String title, List<String> boxes) {
  var p = NotedPage.create(PageMeta.create(id: id, title: title, order: 0));
  for (final b in boxes) {
    p = p.insertNode(_box(b));
  }
  return p;
}

class _Notebook extends Notebook {
  _Notebook(super.store, super.modules, {super.bindersFile, super.watchFiles, super.watchDebounce, super.folderCheckInterval})
    : super(saveDelay: Duration.zero);

  bool failOpen = false;

  @override
  Future<void> open(String id) {
    if (failOpen) throw const NotebookException('That binder is not available.');
    return super.open(id);
  }
}

void main() {
  late Directory root;
  late Directory binder;
  late _Notebook nb;
  late ValueNotifier<BoxRevealRequest?> reveals;
  late List<String> problems;
  late NotebookLinkHost host;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_link_host');
    final pages = await Directory('${root.path}/pages').create();
    binder = await Directory('${root.path}/Work').create();
    final store = PageStore(pages);
    await store.save(_page(_a, 'A', [_dup]));
    await store.save(_page(_b, 'B', [_dup, _only]));
    nb = _Notebook(
      store,
      buildModules(),
      bindersFile: File('${root.path}/binders.json'),
      watchFiles: true,
      watchDebounce: const Duration(milliseconds: 40),
      folderCheckInterval: const Duration(milliseconds: 100),
    );
    await nb.load();
    await nb.addBinder(binder.path);
    await PageStore(binder).save(_page(_away, 'Away', [_awayBox]));
    await nb.removeBinder(binder.path);
    await nb.addBinder(binder.path);
    await nb.open(_a);
    reveals = ValueNotifier(null);
    problems = [];
    host = NotebookLinkHost(nb, reveals: reveals, onProblem: problems.add);
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  });

  test('a box id on the open page and another page opens the open one', () async {
    final r = await host.open(const NotedLink(NotedLinkKind.box, _dup));
    expect(r, NotedLinkResult.opened);
    expect(nb.currentId, _a);
    expect(reveals.value?.pageId, _a);
    expect(reveals.value?.boxId, _dup);
    await nb.open(_b);
    reveals.value = null;
    await host.open(const NotedLink(NotedLinkKind.box, _dup));
    expect(nb.currentId, _b);
  });

  test('a page that is known but out of reach is not available, not gone', () async {
    expect(await host.open(const NotedLink(NotedLinkKind.page, _away)), NotedLinkResult.opened);
    expect(nb.currentId, _away);
    await nb.open(_a);
    final dir = Directory(binder.path);
    // Not beside its old place: there it would be found again by its id (0280).
    final moved = awayFrom(binder.path);
    for (var i = 0; i < 200; i++) {
      try {
        await userMove(dir, moved);
        break;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    for (var i = 0; i < 250 && nb.binders.single.available; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(nb.binders.single.available, isFalse);
    expect(await host.open(const NotedLink(NotedLinkKind.page, _away)), NotedLinkResult.pageUnavailable);
    expect(nb.currentId, _a);
    expect(await host.open(const NotedLink(NotedLinkKind.page, 'ffffffffffffffff')), NotedLinkResult.pageGone);
    await userMove(Directory(moved), binder.path);
  });

  test('a page that fails to open shows the notebook\'s message and reveals nothing', () async {
    nb.failOpen = true;
    final r = await host.open(const NotedLink(NotedLinkKind.box, _only));
    expect(r, NotedLinkResult.opened);
    expect(problems, ['That binder is not available.']);
    expect(reveals.value, isNull);
    expect(nb.currentId, _a);
    await host.open(const NotedLink(NotedLinkKind.page, _b));
    expect(problems, hasLength(2));
  });

  test('a page that fails to open with the page left still there: the plan tells it, a note says why', () async {
    nb.failOpen = true;
    const plan = PlanCodec();
    nb.current!.insertBox(
      BoxRecord.create(
        id: 'b100000000000009',
        typeId: PlanCodec.id,
        dataVersion: 1,
        bounds: const Bounds(40, 400, 300, 200),
        data: RawJson.encode(plan.encode(plan.create())),
        snapshotText: '',
        rev: 'r',
      ),
    );
    expect(nb.current!.enterFocusView('b100000000000009'), isTrue);
    expect(await host.open(const NotedLink(NotedLinkKind.page, _b)), NotedLinkResult.pageUnavailable);
    expect(problems, isEmpty);
    nb.current!.leaveFocusView();
    expect(nb.current!.enterFocusView(_dup), isTrue);
    expect(await host.open(const NotedLink(NotedLinkKind.page, _b)), NotedLinkResult.opened);
    expect(problems, ['That binder is not available.']);
  });

  test('a click is dropped when another page opened while the other pages were read', () async {
    final pending = host.open(const NotedLink(NotedLinkKind.box, _only));
    await nb.open(_b);
    expect(await pending, NotedLinkResult.opened);
    expect(nb.currentId, _b);
    expect(reveals.value, isNull);
  });
}
