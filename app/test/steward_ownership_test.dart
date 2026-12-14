// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/notebook_folder.dart';

// Boxes belong to the steward, not to a code (task 4b), through the running
// app and the closed MCP server: a rotation from code A to code B keeps every
// right over every box A made.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String page;

  Notebook build() => Notebook(
    PageStore(Directory('${data.path}/pages')..createSync(recursive: true)),
    buildModules(aiAccess: service),
    saveDelay: Duration.zero,
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_owner');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    nb = build();
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  // A new notebook on the same data: everything is read from the files.
  Future<void> reload() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    nb = build();
    nb.aiApprover = (r) async => true;
    await nb.load();
    await nb.open(page);
  }

  Future<AiLinkResponse> tool(String code, String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  Map<String, Object?> result(AiLinkResponse r) {
    expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    return (r as AiLinkStewardDone).result;
  }

  Future<String> connect(String label) async {
    final token = await nb.connectBinderSteward(binderPath, label);
    expect(result(await tool(token, 'steward_info')), isNotNull);
    return token;
  }

  Map<String, Object?> one(String box) => {'page_id': page, 'box_id': box, 'label': 'Research', 'permission': 'append', 'closed_writes': false, 'alias': testAlias()};

  // Every kind of box code A made: three AI boxes, a flow box and a note.
  Future<({List<String> ai, String flow, String note})> made(String code) async {
    final ai = [
      for (var i = 0; i < 3; i++) result(await tool(code, 'create_ai_box', {'page_id': page}))['box']! as String,
    ];
    final flow = result(
      await tool(code, 'create_flow_box', {
        'page_id': page,
        'view': 'roadmap',
        'ops': [
          {'op': 'addItem', 'id': 'i1', 'title': 'One'},
        ],
      }),
    )['box']! as String;
    final note = result(await tool(code, 'create_box', {'page_id': page, 'content': '# Plan'}))['box']! as String;
    return (ai: ai, flow: flow, note: note);
  }

  // Connect B and revoke A: the maintainer's rotation.
  Future<String> rotate(String a) async {
    final b = await connect('B');
    await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
    return b;
  }

  Future<void> expectB(String b, ({List<String> ai, String flow, String note}) boxes, {required int aiFrom}) async {
    for (final id in boxes.ai.skip(aiFrom)) {
      final r = await tool(b, 'request_writer_code', one(id));
      expect(r, isA<AiLinkStewardDone>(), reason: 'B asks for a Writer code of $id: $r');
    }
    final moved = await tool(b, 'move_box', {'page_id': page, 'box_id': boxes.flow, 'x': 33.0, 'y': 44.0});
    expect(moved, isA<AiLinkStewardDone>(), reason: 'Organize on the flow box: $moved');
    final replaced = await tool(b, 'edit_box', {'page_id': page, 'box_id': boxes.note, 'content': 'New', 'mode': 'replace'});
    expect(replaced, isA<AiLinkStewardDone>(), reason: 'replace while the steward\'s own text matches: $replaced');
  }

  Future<void> expectARefused(String a, ({List<String> ai, String flow, String note}) boxes) async {
    for (final r in [
      await tool(a, 'request_writer_code', one(boxes.ai.last)),
      await tool(a, 'move_box', {'page_id': page, 'box_id': boxes.flow, 'x': 1.0, 'y': 2.0}),
      await tool(a, 'edit_box', {'page_id': page, 'box_id': boxes.note, 'content': 'x', 'mode': 'replace'}),
    ]) {
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.badCode, reason: 'a replaced code is refused');
    }
  }

  test('create boxes with code A, rotate to B: B asks for Writer codes of every AI box, has Organize on the flow box and replaces the note; A is refused; after reload too', () async {
    final a = await connect('A');
    final boxes = await made(a);
    final b = await rotate(a);
    await expectB(b, boxes, aiFrom: 0);
    await expectARefused(a, boxes);
    await reload();
    // After reload the same resolutions hold.
    final again = await tool(b, 'move_box', {'page_id': page, 'box_id': boxes.flow, 'x': 5.0, 'y': 6.0});
    expect(again, isA<AiLinkStewardDone>(), reason: '$again');
    expect((await tool(b, 'request_writer_code', one(boxes.ai.first))), isA<AiLinkStewardDone>());
    await expectARefused(a, boxes);
  });

  test('the same through the closed MCP server, after the app exits', () async {
    final a = await connect('A');
    await nb.setBinderStewardClosedWrites(binderPath, true);
    final boxes = await made(a);
    final b = await rotate(a);
    await nb.flush();
    nb.dispose();
    service.dispose();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    nb = build();
    await nb.load();
    // What the running app keeps while it runs; the closed writer needs the file.
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    NotedToolbox toolbox() => NotedToolbox(
      data,
      session: 'c',
      app: 'Chat',
      greetingTimeout: const Duration(milliseconds: 300),
      responseTimeout: const Duration(seconds: 5),
    );
    final moved = await toolbox().steward('move_box', code: b, args: {'page_id': page, 'box_id': boxes.flow, 'x': 9.0, 'y': 8.0});
    expect(moved.isError, isFalse, reason: moved.text);
    final replaced = await toolbox().steward('edit_box', code: b, args: {'page_id': page, 'box_id': boxes.note, 'content': 'Closed', 'mode': 'replace'});
    expect(replaced.isError, isFalse, reason: replaced.text);
    final old = await toolbox().steward('move_box', code: a, args: {'page_id': page, 'box_id': boxes.flow, 'x': 1.0, 'y': 1.0});
    expect(old.isError, isTrue);
  });

  test('a level the steward was given carries over a rotation without a question, and the level menu reaches every key (A to B, lower, B to C, raise: Organize)', () async {
    final a = await connect('A');
    final boxes = await made(a);
    final aId = parseAiToken(a)!.id;
    nb.current!;
    await nb.setStewardLevel(boxes.note, aId, StewardLevel.write);
    final b = await rotate(a);
    final bId = parseAiToken(b)!.id;
    var s = BoxSettings.read(nb.current!.boxSettingsOf(boxes.note))!;
    expect(s.stewardAccess[aId], StewardLevel.write);
    expect(nb.stewardLevelOf(boxes.note, bId), StewardLevel.write, reason: 'the steward\'s level, not the code\'s');
    var asked = 0;
    nb.aiApprover = (r) async {
      asked++;
      return true;
    };
    final ok = await tool(b, 'edit_box', {'page_id': page, 'box_id': boxes.note, 'content': 'More', 'mode': 'append'});
    expect(ok, isA<AiLinkStewardDone>(), reason: 'no re-confirmation after a rotation: $ok');
    expect(asked, 0);
    await nb.setStewardLevel(boxes.note, bId, StewardLevel.read);
    expect(nb.stewardLevelOf(boxes.note, bId), StewardLevel.read);
    final c = await rotate(b);
    final cId = parseAiToken(c)!.id;
    await nb.setStewardLevel(boxes.note, cId, StewardLevel.organize);
    expect(nb.stewardLevelOf(boxes.note, cId), StewardLevel.organize, reason: 'B\'s lowering must not win by lowest after the raise');
    s = BoxSettings.read(nb.current!.boxSettingsOf(boxes.note))!;
    expect({for (final k in [aId, bId, cId]) s.stewardAccess[k]}, {StewardLevel.organize});
  });
}
