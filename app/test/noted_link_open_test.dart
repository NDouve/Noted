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
import 'package:noted/src/notebook_link_host.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';
import 'support/page_save.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';

// Page and box links open in Noted (the notebook host behind
// `notedLinkHost`): the page, or the box's page with the box selected.

const _codec = NoteCodec();
const _p1 = '1000000000000001';
const _p2 = '1000000000000002';
const _sub = '1000000000000003';
const _plan = '2000000000000001';
const _b1 = 'b100000000000001';
const _b2 = 'b100000000000002';
const _bSub = 'b100000000000003';
const _bPlan = 'b200000000000001';
const _gone = 'ffffffffffffffff';

BoxRecord noteBox(String id, List<String> lines, {double y = 40}) {
  final data = NoteData({
    'document': {
      'type': 'page',
      'children': [
        for (final l in lines)
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': l},
              ],
            },
          },
      ],
    },
  });
  return BoxRecord.create(
    id: id,
    typeId: NoteCodec.id,
    dataVersion: 1,
    bounds: Bounds(40, y, 360, 60),
    data: RawJson.encode(_codec.encode(data)),
    snapshotText: _codec.snapshotText(data),
    rev: 'r',
  );
}

NotedPage notePage(String id, String title, String boxId, List<String> lines, {String? parent, int order = 0}) =>
    NotedPage.create(
      PageMeta.create(id: id, parentId: parent, title: title, order: order),
    ).insertNode(noteBox(boxId, lines));

void main() {
  late Directory root;
  late Directory work;
  late Notebook nb;

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(30));
    }
    await letWorkEnd(t, nb);
  }

  Future<void> start(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_link_open');
      final pages = await Directory('${root.path}/pages').create();
      work = await Directory('${root.path}/Work').create();
      final store = PageStore(pages);
      await store.save(notePage(_p1, 'First', _b1, ['Meeting notes', 'second line']));
      await store.save(notePage(_p2, 'Second', _b2, ['Budget']));
      await store.save(notePage(_sub, 'Sub', _bSub, ['A subpage box'], parent: _p2));
      nb = Notebook(
        store,
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/binders.json'),
      );
      await nb.load();
      await nb.addBinder(work.path);
      await PageStore(work).save(notePage(_plan, 'Plan', _bPlan, ['Binder plan']));
      await nb.removeBinder(work.path);
      await nb.addBinder(work.path);
      await nb.open(_p1);
    });
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Home(notebook: nb),
      ),
    );
    await settle(t);
    await settleSaves(t, nb);
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t);
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  }

  // Runs [job] while the app pumps: opening and deleting need frames.
  Future<void> drive(WidgetTester t, Future<Object?> Function() job) async {
    var done = false;
    unawaited(job().whenComplete(() => done = true));
    for (var i = 0; i < 100 && !done; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => realIoPause(30));
    }
    await settle(t);
  }

  Future<bool> open(WidgetTester t, String href) async {
    final messenger = ScaffoldMessenger.of(t.element(find.byType(Scaffold).first));
    bool? done;
    unawaited(openNotedLink(href, messenger: messenger).then((v) => done = v));
    for (var i = 0; i < 100 && done == null; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => realIoPause(30));
    }
    await settle(t);
    return done!;
  }

  testWidgets('a page link opens that page, in the tree or in a binder', (t) async {
    await start(t);
    expect(nb.currentId, _p1);
    expect(await open(t, 'noted:page/$_sub'), isTrue);
    expect(nb.currentId, _sub);
    expect(await open(t, 'noted:page/$_plan'), isTrue);
    expect(nb.currentId, _plan);
    expect(find.byType(SnackBar), findsNothing);
    await finish(t);
  });

  testWidgets('a box link opens its page and selects the box', (t) async {
    await start(t);
    expect(await open(t, 'noted:box/$_bPlan'), isTrue);
    expect(nb.currentId, _plan);
    expect(nb.current!.selectedId, _bPlan);
    // A box on the open page is selected without leaving it.
    expect(await open(t, 'noted:box/$_b2'), isTrue);
    expect(nb.currentId, _p2);
    expect(nb.current!.selectedId, _b2);
    expect(await open(t, 'noted:box/$_bSub'), isTrue);
    expect(nb.currentId, _sub);
    expect(nb.current!.selectedId, _bSub);
    expect(await open(t, 'noted:box/$_bSub'), isTrue);
    expect(nb.currentId, _sub);
    expect(nb.current!.selectedId, _bSub);
    await finish(t);
  });

  testWidgets('a page or box that is gone shows a short message and changes nothing', (t) async {
    await start(t);
    expect(await open(t, 'noted:page/$_gone'), isTrue);
    expect(nb.currentId, _p1);
    expect(find.text("That page isn't there."), findsOneWidget);
    expect(await open(t, 'noted:box/$_gone'), isTrue);
    expect(nb.currentId, _p1);
    expect(nb.current!.selectedId, isNull);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text("That box isn't there."), findsOneWidget);
    await finish(t);
  });

  testWidgets('a page deleted after the link was made is gone', (t) async {
    await start(t);
    await drive(t, () => nb.open(_p2));
    await settle(t);
    await drive(t, () => nb.delete(_sub));
    await settle(t);
    expect(await open(t, 'noted:page/$_sub'), isTrue);
    expect(nb.currentId, _p2);
    expect(find.text("That page isn't there."), findsOneWidget);
    await finish(t);
  });

  testWidgets('other noted: forms and malformed ids are not opened by the app', (t) async {
    await start(t);
    for (final href in ['noted:other/$_p2', 'noted:page/$_p2/..', 'noted:page/${_p2}0', 'noted:page/../$_p2']) {
      expect(await open(t, href), isFalse, reason: href);
    }
    expect(nb.currentId, _p1);
    await finish(t);
  });

  testWidgets('the pickers list pages with their path, and a page\'s boxes by their first line', (t) async {
    await start(t);
    final host = notedLinkHost!;
    final pages = (await t.runAsync(host.pages))!;
    expect([for (final p in pages) p.id], [_p1, _p2, _sub, _plan]);
    expect(pages[0].path, ['Pages', 'First']);
    expect(pages[2].path, ['Pages', 'Second', 'Sub']);
    expect(pages[3].path.first, isNot('Pages'));
    expect(pages[3].path.last, 'Plan');
    final boxes = (await t.runAsync(() => host.boxesOn(_p1)))!;
    expect([for (final b in boxes) (b.id, b.label)], [(_b1, 'Meeting notes')]);
    expect((await t.runAsync(() => host.boxesOn(_gone)))!, isEmpty);
    await finish(t);
  });

  test('a box label is its first non-empty line, cut, else its type; an encrypted box shows its type only', () {
    BoxRecord b(String type, String snapshot) => BoxRecord.create(
      id: 'x',
      typeId: type,
      dataVersion: 1,
      bounds: Bounds.zero,
      data: RawJson.encode('{}'),
      snapshotText: snapshot,
      rev: 'r',
    );
    expect(boxLinkLabel(b('noted.note', '\n  \nhello\nworld')), 'hello');
    expect(boxLinkLabel(b('noted.note', 'x' * 100)).length, 60);
    expect(boxLinkLabel(b('noted.image', '')), 'Image');
    expect(boxLinkLabel(b('noted.encrypted', 'secret text')), 'Encrypted box');
    expect(boxLinkLabel(b('some.unknown', '')), 'Box');
    expect(boxLinkLabel(b('noted.note', 'a\u0001b')), 'a b');
  });

  testWidgets('the link host is set while the home is shown and taken back with it', (t) async {
    await start(t);
    expect(notedLinkHost, isNotNull);
    await finish(t);
    expect(notedLinkHost, isNull);
  });
}
