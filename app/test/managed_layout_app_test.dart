// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// The managed layout through the running app (run 2026-12-08-02, task 5): a
// steward's boxes on a managed page are placed in an area and reflowed, and a
// page that isn't open is only placed until it is opened.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_managed_app');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    );
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  Future<AiLinkResponse> tool(String code, String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  String? boxOf(String typeId) {
    for (final n in nb.current!.page.nodes) {
      if (n is BoxRecord && n.typeId == typeId) return n.id;
    }
    return null;
  }

  Future<String> connected() async {
    await nb.insertSteward();
    return nb.connectSteward(boxOf(stewardBoxTypeId)!, 'Mine');
  }

  BoxRecord box(NotedPage p, AiLinkResponse r) => p.node((r as AiLinkStewardDone).result['box']! as String)! as BoxRecord;

  bool near(Bounds a, Bounds b) => a.x < b.right + 24 && b.x < a.right + 24 && a.y < b.bottom + 24 && b.y < a.bottom + 24;

  test('link creates on an open managed page take an area and the reflow follows; nothing intersects', () async {
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await nb.setManagedLayout(page, true);
    final code = await connected();
    final a = await tool(code, 'create_box', {'page_id': page, 'content': 'one'});
    final b = await tool(code, 'create_box', {'page_id': page, 'content': 'two', 'area': 'main'});
    final s = await tool(code, 'create_box', {'page_id': page, 'content': 'side', 'area': 'side'});
    expect(a, isA<AiLinkStewardDone>(), reason: '$a');
    final p = nb.current!.page;
    final ba = box(p, a), bb = box(p, b), bs = box(p, s);
    expect(ba.layout!.area, LayoutArea.main);
    expect(ba.layout!.estimated, isFalse, reason: 'a note created on an open page is measured, so no marker');
    expect(bb.layout!.estimated, isFalse);
    expect(bb.layout!.area, LayoutArea.main);
    expect(bs.layout!.area, LayoutArea.side);
    expect(bs.bounds.x, 784);
    expect(near(ba.bounds, bb.bounds), isFalse);
    // A grows: B follows; the page stays reflowed.
    nb.current!.requestBounds(ba.id, Bounds(0, ba.bounds.y, 760, ba.bounds.height + 200));
    final grown = nb.current!.page;
    expect(box(grown, b).bounds.y, greaterThanOrEqualTo(box(grown, a).bounds.bottom + 24));
    expect(identical(reflowManaged(grown), grown), isTrue);
    // A bad area is refused.
    final bad = await tool(code, 'create_box', {'page_id': page, 'content': 'x', 'area': 'middle'});
    expect((bad as AiLinkError).code, AiLinkCode.badRequest);
  });

  test('move_box on a layout box sets area and order, keeps the layout and mints a rev; undo restores the layout', () async {
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await nb.setManagedLayout(page, true);
    final code = await connected();
    final ra = await tool(code, 'create_box', {'page_id': page, 'content': 'one'});
    final a = box(nb.current!.page, ra);
    final rb = await tool(code, 'create_box', {'page_id': page, 'content': 'two'});
    final b = box(nb.current!.page, rb);
    final r = await tool(code, 'move_box', {'page_id': page, 'box_id': b.id, 'area': 'side', 'y': 0});
    expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    final moved = nb.current!.page.node(b.id)! as BoxRecord;
    expect(moved.layout!.area, LayoutArea.side);
    expect(moved.rev, isNot(b.rev));
    expect(moved.baseRev, b.rev);
    expect(compareOrderKeys(moved.layout!.order, a.layout!.order), lessThan(0));
    expect(moved.bounds.x, 784);
    nb.current!.undo();
    final back = nb.current!.page.node(b.id)! as BoxRecord;
    expect(back.layout!.area, LayoutArea.main);
    expect(back.rev, isNot(b.rev), reason: 'undo mints a rev (4.2)');
    expect(back.baseRev, moved.rev);
  });

  test('the open canvas gets the file-disallowed set from the page, a parent and the binder', () async {
    final parent = await nb.createPage(binderPath: binderPath);
    final child = await nb.createPage(binderPath: binderPath, parentId: parent);
    await nb.setBoxType(parent, 'x.parent', false);
    await nb.open(child);
    expect(nb.current!.fileDisallowedTypes, contains('x.parent'));
    await nb.setBoxType(child, 'x.own', false);
    expect(nb.current!.fileDisallowedTypes, containsAll(['x.parent', 'x.own']));
    await nb.setBoxType(child, 'x.own', null);
    expect(nb.current!.fileDisallowedTypes, isNot(contains('x.own')));
  });

  // 0166 (review 2026-12-09-codex-run-diff-6 R-3): the restriction arrives only
  // through the binder file or a parent page; the open page is unchanged.
  Future<void> heldBoxStaysWhenAboveGrows(String page, Future<void> Function() restrict) async {
    final code = await connected();
    final ra = await tool(code, 'create_box', {'page_id': page, 'content': 'one'});
    final a = box(nb.current!.page, ra);
    final other = BoxRecord.create(
      id: 'other-box',
      typeId: 'x.other',
      dataVersion: 1,
      bounds: Bounds(0, a.bounds.bottom + 24, 760, 80),
      data: RawJson.encode('t'),
      snapshotText: 't',
      rev: 'r-other',
    ).withRawLayout(BoxLayout(area: LayoutArea.main, order: orderKeyBetween(a.layout!.order, null)).toRaw());
    nb.current!.applyExternal(nb.current!.page.insertNode(other));
    final metaBefore = nb.current!.page.meta;
    await restrict();
    expect(nb.current!.page.meta, same(metaBefore), reason: 'the page itself is unchanged');
    expect(nb.current!.fileDisallowedTypes, contains('x.other'));
    final before = nb.current!.page.node('other-box')!.toRaw();
    nb.current!.requestBounds(a.id, Bounds(0, a.bounds.y, 760, a.bounds.height + 300));
    expect(nb.current!.page.node('other-box')!.toRaw(), before, reason: 'held: bytes, position and size unchanged');
  }

  test('a binder that disallows a type holds its box when a box above grows', () async {
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await nb.setManagedLayout(page, true);
    await heldBoxStaysWhenAboveGrows(page, () => nb.setBinderBoxType(binderPath, 'x.other', false));
  });

  test('a parent page that disallows a type holds its box when a box above grows', () async {
    final parent = await nb.createPage(binderPath: binderPath);
    final child = await nb.createPage(binderPath: binderPath, parentId: parent);
    await nb.open(child);
    await nb.setManagedLayout(child, true);
    await heldBoxStaysWhenAboveGrows(child, () => nb.setBoxType(parent, 'x.other', false));
  });

  test('an area-only move_box on the open page keeps the order, and the same area succeeds too', () async {
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await nb.setManagedLayout(page, true);
    final code = await connected();
    final ra = await tool(code, 'create_box', {'page_id': page, 'content': 'one'});
    final a = box(nb.current!.page, ra);
    final r = await tool(code, 'move_box', {'page_id': page, 'box_id': a.id, 'area': 'side'});
    expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    final moved = nb.current!.page.node(a.id)! as BoxRecord;
    expect(moved.layout!.area, LayoutArea.side);
    expect(moved.layout!.order, a.layout!.order);
    final again = await tool(code, 'move_box', {'page_id': page, 'box_id': a.id, 'area': 'side'});
    expect(again, isA<AiLinkStewardDone>(), reason: '$again');
  });

  test('a link create on a page that is not open only places the box; the reflow runs at open', () async {
    final closed = await nb.createPage(binderPath: binderPath);
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(other);
    await nb.setManagedLayout(closed, true);
    final code = await connected();
    final a = await tool(code, 'create_box', {'page_id': closed, 'content': 'one\ntwo\nthree\nfour'});
    final b = await tool(code, 'create_box', {'page_id': closed, 'content': 'after'});
    expect(a, isA<AiLinkStewardDone>(), reason: '$a');
    expect(nb.currentId, other);
    await nb.open(closed);
    final p = nb.current!.page;
    final ba = box(p, a), bb = box(p, b);
    expect(ba.layout, isNotNull);
    expect(ba.layout!.estimated, isTrue, reason: 'the height is an estimate until the canvas measures it');
    expect(near(ba.bounds, bb.bounds), isFalse);
    expect(identical(reflowManaged(p), p), isTrue);
  });
}
