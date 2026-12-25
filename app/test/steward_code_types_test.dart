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

// Regression pins (lane mcp-code-read, design rev. 3, section 4, the "running"
// rows): with Noted running, every steward and AI write op over the link
// refuses the code block (`noted.code`), the text file box
// (`noted.textfile`), the Plan box (`noted.plan`) and the Sheet box
// (`noted.sheet`), on the open page and on a closed one, and leaves the
// box's record as it was. They pass on unchanged code by design: reading over
// MCP is a table of its own and must not make a type writable.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String home; // the steward's page, open at the start
  late String code;

  Future<AiLinkResponse> tool(String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_code_types');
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
    home = await nb.createPage(binderPath: binderPath);
    await nb.open(home);
    await nb.insertSteward();
    final steward = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
    code = await nb.connectSteward(steward, 'Mine');
    expect((await tool('steward_info')).ok, isTrue);
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  File fileOf(String page) => File('$binderPath/$page.canvas');

  // The record of box [id] as its page's file holds it.
  String recordOf(String page, String id) => (readPage(fileOf(page).readAsStringSync()).node(id)! as BoxRecord).toRaw().text;

  File binderFile() => File('$binderPath/$binderFileName');
  String? binderBytes() => binderFile().existsSync() ? binderFile().readAsStringSync() : null;

  String err(AiLinkResponse r, AiLinkCode expected) {
    expect(r, isA<AiLinkError>(), reason: '$r');
    final e = r as AiLinkError;
    expect(e.code, expected, reason: e.message);
    return e.message;
  }

  // One box of each type, as the app's own codecs create them,
  // on [page] (the open page, or a closed one).
  const types = {'cb': 'noted.code', 'tf': 'noted.textfile', 'pl': 'noted.plan', 'sh': 'noted.sheet'};

  for (final placed in ['open', 'closed']) {
    group('the box on the $placed page', () {
      late String page; // the page the boxes sit on
      late String archive; // another reachable page

      setUp(() async {
        final other = await nb.createPage(binderPath: binderPath);
        final third = await nb.createPage(binderPath: binderPath);
        await nb.open(placed == 'open' ? home : other);
        for (final e in types.entries) {
          nb.current!.insertBox(createBox(nb.modules.codecs.codecFor(e.value)!, const Bounds(40, 700, 300, 80)).withId(e.key));
        }
        await nb.flush();
        page = nb.currentId!;
        archive = placed == 'open' ? other : third;
        if (placed == 'closed') await nb.open(home);
        expect(nb.currentId == page, placed == 'open');
        for (final id in types.keys) {
          expect((readPage(fileOf(page).readAsStringSync()).node(id)! as BoxRecord).typeId, types[id]);
        }
      });

      for (final e in types.entries) {
        final id = e.key;
        final type = e.value;

        // Runs [call], then checks the answer and that the box's record, its
        // page's file and the archive page's file are as they were.
        Future<void> pinned(AiLinkCode expected, Future<AiLinkResponse> Function() call, {Object? message}) async {
          await nb.flush();
          final record = recordOf(page, id);
          final pageBytes = fileOf(page).readAsBytesSync();
          final archiveBytes = fileOf(archive).readAsBytesSync();
          final r = await call();
          final text = err(r, expected);
          if (message != null) expect(text, message);
          await nb.flush();
          expect(recordOf(page, id), record, reason: '$type record');
          expect(fileOf(page).readAsBytesSync(), pageBytes, reason: 'page file');
          expect(fileOf(archive).readAsBytesSync(), archiveBytes, reason: 'archive file');
        }

        test('$type: edit_box is not_writable', () async {
          await pinned(AiLinkCode.notWritable, () => tool('edit_box', {'page_id': page, 'box_id': id, 'content': 'x', 'mode': 'append'}));
          await pinned(AiLinkCode.notWritable, () => tool('edit_box', {'page_id': page, 'box_id': id, 'content': 'x', 'mode': 'replace'}));
        });

        test('$type: edit_flow_box with ops is not_writable', () async {
          await pinned(
            AiLinkCode.notWritable,
            () => tool('edit_flow_box', {
              'page_id': page,
              'box_id': id,
              'ops': [
                {'op': 'add_idea', 'title': 'x'},
              ],
            }),
          );
        });

        test('$type: edit_flow_box with a propose op is no_box and files nothing in the binder file', () async {
          final binderBefore = binderBytes();
          await pinned(
            AiLinkCode.noBox,
            () => tool('edit_flow_box', {
              'page_id': page,
              'box_id': id,
              'ops': [
                {
                  'op': 'propose',
                  'reason': 'r',
                  'ops': [
                    {'op': 'add_idea', 'title': 'x'},
                  ],
                },
              ],
            }),
          );
          expect(binderBytes(), binderBefore);
        });

        test('$type: move_box is not_permitted', () async {
          await pinned(AiLinkCode.notPermitted, () => tool('move_box', {'page_id': page, 'box_id': id, 'x': 5.0, 'y': 5.0}), message: contains('Moving this box'));
        });

        test('$type: set_box_label is not_permitted', () async {
          await pinned(AiLinkCode.notPermitted, () => tool('set_box_label', {'page_id': page, 'box_id': id, 'label': 'snapshot'}), message: contains('Labelling this box'));
        });

        test('$type: rollover_box is not_writable, only note and AI boxes', () async {
          await pinned(
            AiLinkCode.notWritable,
            () => tool('rollover_box', {'page_id': page, 'box_id': id, 'reason': 'r', 'archive_page': archive}),
            message: 'Only note and AI boxes can be rolled over.',
          );
        });

        test('$type: an AI write_box with a store-row Writer code is not_writable', () async {
          final writer = await service.issue(AiCodeTarget.box(id), role: AiCodeRole.writer, label: 'Work chat');
          await service.setWriterPermission(id, AiWriterPermission.full);
          await pinned(
            AiLinkCode.notWritable,
            () => nb.handleAiLink(AiLinkWriteBox(code: writer, session: 's1', app: 'Claude Code', box: id, mode: AiLinkMode.replace, content: 'hello')),
          );
        });
      }

      test('set_page_layout holds the boxes and leaves their records as they were', () async {
        await nb.flush();
        final records = {for (final id in types.keys) id: recordOf(page, id)};
        final r = await tool('set_page_layout', {'page_id': page, 'layout': 'managed'});
        expect(r, isA<AiLinkStewardDone>(), reason: '$r');
        final result = (r as AiLinkStewardDone).result;
        // `held` counts the Noted boxes left without a layout (at least these;
        // the open home page also holds the steward box and its inbox);
        // `held_boxes` lists only those move_box could bring in, so none of
        // these is there. Their records below are unchanged, so no layout.
        expect(result['adopted'], 0, reason: '$result');
        expect(result['held'], greaterThanOrEqualTo(types.length), reason: '$result');
        expect(result['held_boxes'], isEmpty, reason: '$result');
        await nb.flush();
        for (final id in types.keys) {
          expect(recordOf(page, id), records[id], reason: types[id]);
        }
      });
    });
  }
}
