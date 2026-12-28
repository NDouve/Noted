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
import 'support/notebook_folder.dart';

// Regression pins (lane mcp-code-read, design rev. 3, section 4, the "running"
// rows): with Noted running, every steward and AI write op over the link
// refuses the code block (`noted.code`), the text file box
// (`noted.textfile`), the Plan box (`noted.plan`), the Map box (`noted.map`,
// whose module this app may not have) and the Sheet box (`noted.sheet`), on the open page and on a closed one, and leaves the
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

  // One box of each type, as the app's own codecs create them (for a type
  // without a module, as a page file may hold it), on [page] (the open page, or a closed one).
  const types = {'cb': 'noted.code', 'tf': 'noted.textfile', 'pl': 'noted.plan', 'mp': 'noted.map', 'sh': 'noted.sheet'};

  for (final placed in ['open', 'closed']) {
    group('the box on the $placed page', () {
      late String page; // the page the boxes sit on
      late String archive; // another reachable page

      setUp(() async {
        final other = await nb.createPage(binderPath: binderPath);
        final third = await nb.createPage(binderPath: binderPath);
        await nb.open(placed == 'open' ? home : other);
        for (final e in types.entries) {
          const at = Bounds(40, 700, 300, 80);
          final codec = nb.modules.codecs.codecFor(e.value);
          nb.current!.insertBox(
            codec == null
                ? BoxRecord.create(id: e.key, typeId: e.value, dataVersion: 1, bounds: at, data: RawJson.encode({}), snapshotText: 'Map', rev: 'r')
                : createBox(codec, at).withId(e.key),
          );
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

        // A box without a module here is refused before its level is asked for.
        bool hasModule() => nb.modules.codecs.codecFor(type) != null;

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

        test('$type: move_box is not_permitted; without a module not_writable', () async {
          await pinned(
            hasModule() ? AiLinkCode.notPermitted : AiLinkCode.notWritable,
            () => tool('move_box', {'page_id': page, 'box_id': id, 'x': 5.0, 'y': 5.0}),
            message: hasModule() ? contains('Moving this box') : null,
          );
        });

        test('$type: set_box_label is not_permitted; without a module not_writable', () async {
          await pinned(
            hasModule() ? AiLinkCode.notPermitted : AiLinkCode.notWritable,
            () => tool('set_box_label', {'page_id': page, 'box_id': id, 'label': 'snapshot'}),
            message: hasModule() ? contains('Labelling this box') : null,
          );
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
          for (final mode in [AiLinkMode.append, AiLinkMode.replace]) {
            await pinned(
              AiLinkCode.notWritable,
              () => nb.handleAiLink(AiLinkWriteBox(code: writer, session: 's1', app: 'Claude Code', box: id, mode: mode, content: 'hello')),
            );
          }
        });

        test('$type: request_writer_code is no_box, and the user is not asked', () async {
          var asked = 0;
          nb.aiApprover = (r) async {
            asked++;
            return true;
          };
          await pinned(
            AiLinkCode.noBox,
            () => tool('request_writer_code', {
              'page_id': page,
              'box_id': id,
              'label': 'Work chat',
              'permission': 'append',
              'closed_writes': false,
              'alias': testAlias(),
            }),
            message: 'No such box, or this steward does not reach it.',
          );
          expect(asked, 0);
        });

        test('$type: request_delete only files an entry', () async {
          await nb.flush();
          final record = recordOf(page, id);
          final r = await tool('request_delete', {'page_id': page, 'box_id': id, 'reason': 'tidy'});
          expect(r, isA<AiLinkStewardDone>(), reason: '$r');
          expect((r as AiLinkStewardDone).result.keys, ['entry']);
          await nb.flush();
          expect(recordOf(page, id), record);
          final saved = readPage(fileOf(home).readAsStringSync()).nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == stewardInboxTypeId);
          final entry = StewardInboxData.decode(saved.data!.decode()).entries.single;
          expect(
            (entry.id, entry.type, entry.json['source'], entry.json['reason'], entry.json['text']),
            (r.result['entry'], 'delete_request', 'page:$page box:$id', 'tidy', 'tidy'),
          );
        });
      }

      // Boxes the steward made, so it may move them, each then held by one thing.
      for (final why in ['no module', 'a newer version', 'a type not allowed', 'a conflict']) {
        test('move_box of a box with $why is not_writable, and the box stays as it was', () async {
          final made = await tool('create_box', {'page_id': page, 'content': 'one'});
          final id = (made as AiLinkStewardDone).result['box']! as String;
          Future<AiLinkResponse> move(double x) => tool('move_box', {'page_id': page, 'box_id': id, 'x': x, 'y': 900.0});
          expect(await move(5), isA<AiLinkStewardDone>(), reason: 'movable before');
          await nb.flush();

          await nb.open(page);
          final c = nb.current!;
          final box = c.page.node(id)! as BoxRecord;
          BoxRecord record2(String type, int version) => BoxRecord.create(
            id: id,
            typeId: type,
            dataVersion: version,
            bounds: box.bounds,
            data: box.data!,
            snapshotText: 'one',
            rev: 'r2',
          );
          final BoxRecord held;
          switch (why) {
            case 'no module':
              held = record2('future.kind', 1);
            case 'a newer version':
              held = record2(box.typeId, nb.modules.codecs.codecFor(box.typeId)!.dataVersion + 1);
            case 'a type not allowed':
              // A note can't be disallowed: a flow box.
              held = createBox(nb.modules.codecs.codecFor('noted.flow')!, box.bounds).withId(id);
            default: // a conflict
              held = box.withConflict(BoxConflict.other(node: box.withBounds(const Bounds(1, 1, 90, 40)).toRaw(), at: 5));
          }
          c.delete(id);
          c.insertBox(held);
          if (why == 'a type not allowed') await nb.setBoxType(page, held.typeId, false);
          await nb.flush();
          if (placed == 'closed') await nb.open(home);

          final record = recordOf(page, id);
          err(await move(77), AiLinkCode.notWritable);
          await nb.flush();
          expect(recordOf(page, id), record);
        });
      }

      test('move_box of a box that isn\'t there answers ${placed == 'open' ? 'busy' : 'not_writable'}', () async {
        err(
          await tool('move_box', {'page_id': page, 'box_id': 'nobox', 'x': 5.0, 'y': 5.0}),
          placed == 'open' ? AiLinkCode.busy : AiLinkCode.notWritable,
        );
      });

      if (placed == 'open') {
        test('move_box of a box being edited is busy, and moves it once the edit ends', () async {
          final made = await tool('create_box', {'page_id': page, 'content': 'one'});
          final id = (made as AiLinkStewardDone).result['box']! as String;
          Future<AiLinkResponse> move() => tool('move_box', {'page_id': page, 'box_id': id, 'x': 5.0, 'y': 900.0});
          nb.current!.setEditing(id, true);
          err(await move(), AiLinkCode.busy);
          nb.current!.setEditing(id, false);
          expect(await move(), isA<AiLinkStewardDone>());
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
