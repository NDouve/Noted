// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An AI or steward write through the running app keeps the stored bytes of
// what it isn't about (invariant 2): escapes, spacing, a number too large to
// decode exactly and keys this version doesn't know.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

void main() {
  // A block and a member as another tool may write them.
  const user =
      r'{ "type": "paragraph", "data": {"delta": [{"insert":"\u0041 my \u00e9 words"}], "n": 12345678901234567890, "f": 1E2}, "later": [ "\u0042" ] }';
  const member = r'"later" : [ "\u0041", 12345678901234567890 ]';

  late Directory root;
  late Directory data;
  late AiAccessService service;
  late Notebook nb;

  Future<void> start() async {
    service = AiAccessService(dataFolder: data);
    nb = Notebook(
      PageStore(Directory('${data.path}/pages')),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    )..aiApprover = (_) async => true;
    await nb.load();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_ai_bytes');
    data = await Directory('${root.path}/data').create();
    await Directory('${data.path}/pages').create();
    await start();
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  // Replaces the data of [box] in the page file [path] by [change], as another
  // tool would.
  Future<void> rewrite(String path, String box, RawJson Function(RawObject data) change) async {
    final p = readPage(File(path).readAsStringSync());
    final b = p.node(box)! as BoxRecord;
    final next = b.withContent(
      data: change(RawObject.parse(b.data!.text)),
      dataVersion: b.dataVersion,
      snapshotText: b.snapshotText,
      newRev: 'seeded',
    );
    File(path).writeAsStringSync(writePage(p.replaceNode(next)));
    await nb.checkFile(path);
  }

  group('AI box', () {
    for (final open in [true, false]) {
      for (final (mode, revision) in [
        (AiLinkMode.append, false),
        (AiLinkMode.replaceAi, false),
        if (open) (AiLinkMode.replaceAi, true),
      ]) {
        test('${mode.name}${revision ? ' with a revision' : ''}, the page ${open ? 'open' : 'closed'}', () async {
          final page = await nb.createPage();
          await nb.open(page);
          const codec = AiCodec();
          nb.current!.insertBox(
            BoxRecord.create(
              id: 'aibox',
              typeId: aiBoxTypeId,
              dataVersion: codec.dataVersion,
              bounds: const Bounds(40, 40, 400, 120),
              data: RawJson.encode(codec.encode(codec.create())),
              snapshotText: '',
              rev: 'r0',
            ),
          );
          await nb.flush();
          final code = await service.connect('aibox', role: AiCodeRole.writer, label: 'Chat');
          await service.setWriterPermission('aibox', AiWriterPermission.full);
          Future<void> write(AiLinkMode mode, String content, {String? revision}) async {
            final r = await nb.handleAiLink(
              AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: mode, content: content, expectRevision: revision),
            );
            expect(r.ok, isTrue, reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
          }

          await write(AiLinkMode.append, 'earlier text of the AI');
          await nb.flush();
          final path = '${data.path}/pages/$page.canvas';
          await rewrite(path, 'aibox', (d) {
            final document = RawObject.parse(d['document']!.text);
            final kids = [user, for (final k in JsonSpanReader.readArray(document['children']!.text)) k.text];
            return d.set('document', document.set('children', RawJson.trusted('[${kids.join(',')}]')).toRaw()).toRaw();
          });
          expect(File(path).readAsStringSync(), contains(user), reason: 'set-up');
          if (!open) await nb.open(await nb.createPage());
          final now = (readPage(File(path).readAsStringSync()).node('aibox')! as BoxRecord).data!.decode();
          await write(mode, 'fresh news', revision: revision ? boxContentRevision(now) : null);
          await nb.flush();
          final out = File(path).readAsStringSync();
          expect(out, contains('fresh news'));
          expect(out.contains('earlier text of the AI'), mode == AiLinkMode.append);
          expect(out, contains(user));
        });
      }
    }
  });

  for (final open in [true, false]) {
    test('a steward\'s change to a flow box, the page ${open ? 'open' : 'closed'}', () async {
      final folder = await Directory('${root.path}/Work').create();
      final binder = (await nb.addBinder(folder.path)).path;
      await nb.setBinderAiAccess(binder, AiAccess.open);
      final page = await nb.createPage(binderPath: binder);
      await nb.open(page);
      await nb.insertSteward();
      final steward = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
      final code = await nb.connectSteward(steward, 'Mine');
      Future<AiLinkResponse> tool(String op, Map<String, Object?> args) =>
          nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));
      final made = await tool('create_flow_box', {
        'page_id': page,
        'ops': [
          {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
          {'op': 'addItem', 'id': 'p2', 'title': 'Other'},
        ],
      });
      expect(made, isA<AiLinkStewardDone>(), reason: '$made');
      final box = (made as AiLinkStewardDone).result['box']! as String;
      await nb.flush();
      final path = '$binder/$page.canvas';
      await rewrite(path, box, (d) => RawJson.trusted('{$member,${d.toRaw().text.substring(1)}'));
      expect(File(path).readAsStringSync(), contains(member), reason: 'set-up');
      if (!open) await nb.open(await nb.createPage(binderPath: binder));
      final r = await tool('edit_flow_box', {
        'page_id': page,
        'box_id': box,
        'ops': [
          {
            'op': 'updateItem',
            'id': 'p2',
            'fields': {'title': 'Renamed'},
            'expect': {'title': 'Other'},
          },
        ],
      });
      expect(r.ok, isTrue, reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
      await nb.flush();
      final out = File(path).readAsStringSync();
      expect(out, contains('Renamed'));
      expect(out, contains(member));
    });
  }
}
