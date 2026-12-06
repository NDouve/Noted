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

// The steward through the running app (0237; design 2026-12-06-lane-steward,
// revision 2, phase 1): Insert → Steward, connecting a steward, approval per
// machine, writes through the app's own path with the authority checked at
// publish, the delete hold and templates.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  final asked = <String>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_app');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    );
    asked.clear();
    nb.aiApprover = (r) async {
      asked.add(r.message);
      return true;
    };
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  String? boxOf(String typeId) {
    for (final n in nb.current!.page.nodes) {
      if (n is BoxRecord && n.typeId == typeId) return n.id;
    }
    return null;
  }

  Future<AiLinkResponse> tool(String code, String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  Future<String> connected() async {
    await nb.insertSteward();
    return nb.connectSteward(boxOf(stewardBoxTypeId)!, 'Mine');
  }

  test('Insert → Steward adds both boxes as one undo step, once per binder', () async {
    await nb.insertSteward();
    expect(boxOf(stewardBoxTypeId), isNotNull);
    expect(boxOf(stewardInboxTypeId), isNotNull);
    await expectLater(nb.insertSteward(), throwsA(isA<NotebookException>()));
    nb.current!.undo();
    expect(boxOf(stewardBoxTypeId), isNull);
    expect(boxOf(stewardInboxTypeId), isNull);
  });

  test('a connected steward is asked about once, then reads and writes through the app', () async {
    final code = await connected();
    final info = await tool(code, 'steward_info');
    expect(info, isA<AiLinkStewardDone>());
    expect((info as AiLinkStewardDone).result['granted'], isTrue);
    expect(asked.single, contains('wants to organize the binder'));
    final created = await tool(code, 'create_box', {'page_id': nb.currentId, 'content': '# Plan'});
    expect(created, isA<AiLinkStewardDone>(), reason: '$created');
    final boxId = (created as AiLinkStewardDone).result['box']! as String;
    final box = nb.current!.page.node(boxId)! as BoxRecord;
    final s = BoxSettings.read(settingsOfData((box.data!.decode()! as Map).cast<String, Object?>()))!;
    expect(s.ownerCode, parseAiToken(code)!.id);
    expect(asked, hasLength(1), reason: 'approved once per code on this machine');
  });

  test('a revoked code is refused and nothing changes', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    await nb.revokeSteward(boxOf(stewardBoxTypeId)!, parseAiToken(code)!.id);
    final before = nb.current!.page.nodes.length;
    final r = await tool(code, 'create_box', {'page_id': nb.currentId, 'content': 'x'});
    expect((r as AiLinkError).code, AiLinkCode.badCode);
    expect(nb.current!.page.nodes.length, before);
  });

  test('with the approval withdrawn and denied again, create_page, rename_page and move_page refuse', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    final other = await nb.createPage(binderPath: binderPath);
    File('${data.path}/$aiAccessFileName').writeAsStringSync('{"format":1,"codes":[]}');
    nb.aiApprover = (r) async => false;
    for (final (op, args) in [
      ('create_page', <String, Object?>{'title': 'New'}),
      ('rename_page', <String, Object?>{'page_id': page, 'title': 'Renamed'}),
      ('move_page', <String, Object?>{'page_id': other, 'parent_id': page}),
    ]) {
      expect((await tool(code, op, args)).ok, isFalse, reason: op);
    }
    expect(nb.pageTitleOf(page), isNot('Renamed'));
  });

  test('a move next to a Guarded sibling leaves the sibling\'s file byte for byte (B3)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final parent = nb.currentId!;
    final sibling = await nb.createPage(binderPath: binderPath, parentId: parent);
    await nb.setAiAccess(sibling, AiAccess.guarded);
    final moving = await nb.createPage(binderPath: binderPath);
    await nb.open(parent);
    await nb.flush();
    final siblingFile = File('$binderPath/$sibling.canvas');
    final before = siblingFile.readAsBytesSync();
    final r = await tool(code, 'move_page', {'page_id': moving, 'parent_id': parent});
    expect(r.ok, isTrue, reason: '$r');
    expect(siblingFile.readAsBytesSync(), before);
  });

  test('a page tightened to Guarded is not reachable', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final guarded = await nb.createPage(binderPath: binderPath);
    await nb.setAiAccess(guarded, AiAccess.guarded);
    final r = await tool(code, 'rename_page', {'page_id': guarded, 'title': 'x'});
    expect((r as AiLinkError).code, AiLinkCode.noBox);
  });

  test('templates are saved without the steward boxes', () async {
    await connected();
    final t = await nb.savePageAsTemplate(nb.currentId!, name: 'T');
    expect(t.page.nodes.whereType<BoxRecord>().where((b) => b.typeId == stewardBoxTypeId || b.typeId == stewardInboxTypeId), isEmpty);
  });

  test('auto-commit: on here confirms it here; the steward may then append to the box', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final c = nb.current!;
    final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
    c.insertBox(note);
    await nb.flush();
    final id = parseAiToken(code)!.id;
    expect((await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': note.id, 'content': 'x', 'mode': 'append'})).ok, isFalse);
    await nb.setStewardAutoCommit(note.id, id, true);
    final r = await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': note.id, 'content': 'added', 'mode': 'append'});
    expect(r.ok, isTrue, reason: '$r');
    expect((await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': note.id, 'content': 'x', 'mode': 'replace'})).ok, isFalse);
  });
}
