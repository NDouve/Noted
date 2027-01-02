// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A steward's writes to flow boxes through the running app and the closed
// writer (design 2026-12-07-flow-roadmap-and-steward-writes, with the
// review's rulings and the steward levels of 2026-12-07): the same roadmap
// made and edited three ways reloads equal; a user edit or a lowered level
// that lands between the request and the publish refuses the write; an open
// editor refuses it; a level loosened on another computer is asked about.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/notebook_folder.dart';

const List<Map<String, Object?>> _roadmap = [
  {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
  {'op': 'addItem', 'id': 's1', 'parent': 'p1', 'title': 'Ops'},
  {'op': 'addItem', 'id': 'p2', 'title': 'Steward'},
  {'op': 'addItem', 'id': 's2', 'parent': 'p2', 'title': 'Writes'},
];

const List<Map<String, Object?>> _edit = [
  {'op': 'addItem', 'id': 's3', 'parent': 'p2', 'title': 'Tests'},
  {
    'op': 'setStatus',
    'ids': ['s1'],
    'status': 'done',
    'expect': 'todo',
  },
  {
    'op': 'updateItem',
    'id': 's2',
    'fields': {'title': 'Flow writes'},
    'expect': {'title': 'Writes'},
  },
];

void main() {
  const codec = FlowCodec();
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  final asked = <String>[];

  Future<Notebook> openNotebook({AiAccessService? access}) async {
    final n = Notebook(
      PageStore(Directory('${data.path}/pages')),
      buildModules(aiAccess: access),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: access,
    );
    // Every question is answered yes and recorded (set before load, as the
    // app does).
    n.aiApprover = (r) async {
      asked.add(r.message);
      return true;
    };
    await n.load();
    return n;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_flow');
    data = await Directory('${root.path}/data').create();
    await Directory('${data.path}/pages').create();
    service = AiAccessService(dataFolder: data);
    nb = await openNotebook(access: service);
    asked.clear();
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

  // The steward on the first page, with closed writes on, approved here.
  Future<String> connected() async {
    await nb.insertSteward();
    await nb.setStewardClosedWrites(boxOf(stewardBoxTypeId)!, true);
    final code = await nb.connectSteward(boxOf(stewardBoxTypeId)!, 'Mine');
    expect((await tool(code, 'steward_info')).ok, isTrue);
    return code;
  }

  FlowData flowIn(Notebook n, String page, String box) {
    final record = n.current!.page.node(box)! as BoxRecord;
    expect(n.currentId, page);
    return codec.decode(record.data!.decode(), 1);
  }

  FlowData savedFlow(String page, String box) {
    final record = readPage(File('$binderPath/$page.canvas').readAsStringSync()).node(box)! as BoxRecord;
    return codec.decode(record.data!.decode(), 1);
  }

  Future<String> createdOn(String code, String page) async {
    final r = await tool(code, 'create_flow_box', {'page_id': page, 'ops': _roadmap});
    expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    return (r as AiLinkStewardDone).result['box']! as String;
  }

  test("a steward's write under way: the binder's folder keeps its name until it ends (0280)", () async {
    final code = await connected();
    expect(await nb.updateBinder(binderPath, title: 'Plans'), isTrue);
    await nb.flush();
    expect(nb.binderFolderRenameReason(binderPath), isNull);
    String? during;
    nb.stewardJobQueuedHook = (_) async => during = nb.binderFolderRenameReason(binderPath)?.text;
    addTearDown(() => nb.stewardJobQueuedHook = null);
    expect((await tool(code, 'create_page', {'title': 'New'})).ok, isTrue);
    expect(during, 'The folder is in use. Try again.');
    await nb.flush();
    expect(nb.binderFolderRenameReason(binderPath), isNull);
  });

  test('reload equivalence: a roadmap made and edited with the page open, closed, and by the closed writer', () async {
    final code = await connected();
    final pageOpen = nb.currentId!;
    // 1. Through the app, the page open.
    final boxOpen = await createdOn(code, pageOpen);
    expect((await tool(code, 'edit_flow_box', {'page_id': pageOpen, 'box_id': boxOpen, 'ops': _edit})).ok, isTrue);
    // 2. Through the app, the page closed.
    final pageClosed = await nb.createPage(binderPath: binderPath);
    await nb.open(pageOpen);
    final boxClosed = await createdOn(code, pageClosed);
    final edited = await tool(code, 'edit_flow_box', {'page_id': pageClosed, 'box_id': boxClosed, 'ops': _edit});
    expect(edited.ok, isTrue, reason: '$edited');
    // 3. Through the closed writer, Noted not running.
    final pageWriter = await nb.createPage(binderPath: binderPath);
    await nb.open(pageOpen);
    await nb.flush();
    nb.dispose();
    service.dispose();
    // The running-lock file the app makes at its first start; Noted isn't
    // running now (nothing holds it), so the closed writer writes.
    final lock = File('${data.path}/$aiRunningLockFileName');
    if (!lock.existsSync()) lock.writeAsStringSync('');
    final toolbox = NotedToolbox(data, session: 's', app: 'Test', greetingTimeout: const Duration(milliseconds: 300));
    final made = await toolbox.steward('create_box', code: code, args: {'page_id': pageWriter, 'type': 'flow', 'ops': _roadmap});
    expect(made.isError, isFalse, reason: made.text);
    final boxWriter = (jsonDecode(made.text) as Map)['box']! as String;
    final w = await toolbox.steward('edit_box', code: code, args: {'page_id': pageWriter, 'box_id': boxWriter, 'ops': _edit});
    expect(w.isError, isFalse, reason: w.text);

    // A fresh notebook (the app started after the closed write) reads all three.
    service = AiAccessService(dataFolder: data);
    nb = await openNotebook(access: service);
    final loaded = <FlowData>[];
    final records = <BoxRecord>[];
    for (final (page, box) in [(pageOpen, boxOpen), (pageClosed, boxClosed), (pageWriter, boxWriter)]) {
      await nb.open(page);
      loaded.add(flowIn(nb, page, box));
      records.add(nb.current!.page.node(box)! as BoxRecord);
    }
    for (var i = 1; i < 3; i++) {
      expect(jsonEncode(codec.encode(loaded[i])), jsonEncode(codec.encode(loaded[0])), reason: 'path $i');
      expect(records[i].snapshotText, records[0].snapshotText, reason: 'path $i');
      expect(records[i].data!.text, records[0].data!.text, reason: 'path $i');
      expect([for (final p in flowRollup(loaded[i])) (p.item.id, p.doneText, p.state, p.current)],
          [for (final p in flowRollup(loaded[0])) (p.item.id, p.doneText, p.state, p.current)]);
      final a = layoutRoadmap(loaded[0]), b = layoutRoadmap(loaded[i]);
      expect([for (final c in b.columns) c.rect], [for (final c in a.columns) c.rect]);
      expect([for (final c in b.columns) for (final r in c.rows) r.rect], [for (final c in a.columns) for (final r in c.rows) r.rect]);
    }
    expect(loaded[0].itemsById['s1']!.status, 'done');
    expect(loaded[0].itemsById['s2']!.title, 'Flow writes');
    expect(loaded[0].view, FlowView.roadmap);
    // The MCP server's read_box text is the app's AI text.
    final tools = NotedTools(await NotedLibrary.load(data));
    for (final (i, (page, box)) in [(pageOpen, boxOpen), (pageClosed, boxClosed), (pageWriter, boxWriter)].indexed) {
      final read = tools.readBox(box, pageId: page);
      expect(read.isError, isFalse, reason: read.text);
      expect(read.text, '**flow** · box `$box` · revision: ${boxContentRevision(records[i].data!.decode())}\n\n${(codec.aiExposure(loaded[i]) as AiText).text}');
    }
  });

  group('between the request and the publish (B3)', () {
    late String code;
    late String page;
    late String box;
    const rename = [
      {
        'op': 'updateItem',
        'id': 's1',
        'fields': {'title': 'Steward title'},
        'expect': {'title': 'Ops'},
      },
    ];

    setUp(() async {
      code = await connected();
      page = nb.currentId!;
      box = await createdOn(code, page);
    });

    // Holds the job on the queue while [during] runs, then lets it go.
    Future<AiLinkResponse> queued(Map<String, Object?> args, FutureOr<void> Function() during) async {
      final waiting = Completer<void>();
      final go = Completer<void>();
      nb.stewardJobQueuedHook = (_) async {
        waiting.complete();
        await go.future;
      };
      final job = tool(code, 'edit_flow_box', args);
      await waiting.future;
      await during();
      go.complete();
      final r = await job;
      nb.stewardJobQueuedHook = null;
      return r;
    }

    void userRenames(String title) {
      final c = nb.current!;
      final r = applyFlowOps(flowIn(nb, page, box), [FlowWireOp.updateItem('s1', {'title': title})]) as FlowOpsApplied;
      expect(c.editBox(box, r.data, undo: FlowEdit(r.inverse)), isNotNull);
    }

    test('open page: a user title edit lands first, the write is refused and the user\'s title stays', () async {
      final r = await queued({'page_id': page, 'box_id': box, 'ops': rename}, () => userRenames('User title'));
      expect(r.ok, isFalse, reason: '$r');
      // The title isn't saved yet: the answer doesn't tell it (review 2026-12-25, steward R-1).
      expect((r as AiLinkError).message, 'Item expectation failed.');
      expect(flowIn(nb, page, box).itemsById['s1']!.title, 'User title');
    });

    test('open page: the level lowered to Read lands first, the write is refused', () async {
      final id = parseAiToken(code)!.id;
      final r = await queued({'page_id': page, 'box_id': box, 'ops': rename}, () => nb.setStewardLevel(box, id, StewardLevel.read));
      expect((r as AiLinkError).code, AiLinkCode.notPermitted);
      expect(r.message, contains('needs Write'));
      expect(flowIn(nb, page, box).itemsById['s1']!.title, 'Ops');
    });

    test('closed page: a synced title edit or a lowered level in the file refuses the write', () async {
      // A roadmap on a page other than the steward's, closed (createPage opens
      // the new page, so the steward's page is opened again after it).
      final stewardPage = nb.currentId!;
      page = await nb.createPage(binderPath: binderPath);
      await nb.open(stewardPage);
      box = await createdOn(code, page);
      expect(nb.currentId, stewardPage, reason: 'the roadmap\'s page is closed');
      await nb.flush();
      final file = File('$binderPath/$page.canvas');
      void rewrite(FlowData Function(FlowData d) change) {
        final p = readPage(file.readAsStringSync());
        final b = p.node(box)! as BoxRecord;
        final next = change(codec.decode(b.data!.decode(), 1));
        file.writeAsStringSync(writePage(p.replaceNode(commitBox(b, codec, next))));
      }

      var done = false;
      nb.syncHook = (point, path) async {
        if (done || point != 'closed-update-read' || !path.endsWith('$page.canvas')) return;
        done = true;
        rewrite((d) => (applyFlowOps(d, [FlowWireOp.updateItem('s1', {'title': 'Synced title'})]) as FlowOpsApplied).data);
      };
      final r = await tool(code, 'edit_flow_box', {'page_id': page, 'box_id': box, 'ops': rename});
      expect(r.ok, isFalse, reason: '$r');
      expect(savedFlow(page, box).itemsById['s1']!.title, 'Synced title');

      done = false;
      final id = parseAiToken(code)!.id;
      nb.syncHook = (point, path) async {
        if (done || point != 'closed-update-read' || !path.endsWith('$page.canvas')) return;
        done = true;
        rewrite((d) => d.withTop({'settings': boxSettingsWithStewardLevel(d.top['settings'], id, StewardLevel.read)}));
      };
      final tick = await tool(code, 'edit_flow_box', {
        'page_id': page,
        'box_id': box,
        'ops': [
          {
            'op': 'setStatus',
            'ids': ['s1'],
            'status': 'done',
            'expect': 'todo',
          },
        ],
      });
      expect((tick as AiLinkError).code, AiLinkCode.notPermitted);
      expect(savedFlow(page, box).itemsById['s1']!.status, 'todo');
    });

    test('open page: a drive that falls silent after the steward was read refuses the write (busy) before any stamp of its files (0316)', () async {
      final before = nb.current!.page.node(box)!.toRaw().text;
      final answer = Completer<void>();
      final stamps = <String>[];
      var silent = false;
      final asksItself = RegExp(r'_folderAnswers[^\n]*\n[^\n]*\._aiStewardWrite ');
      nb.driveGateForTest
        ..limit = const Duration(milliseconds: 60)
        ..question = (_) {
          // From the write's own question on; the readings before it are answered.
          if (!silent && asksItself.hasMatch('${StackTrace.current}')) {
            silent = true;
            stamps.clear();
          }
          return silent ? answer.future : Future.value();
        };
      fileStampSeenForTest = stamps.add;
      addTearDown(() => fileStampSeenForTest = null);
      final r = await tool(code, 'edit_flow_box', {'page_id': page, 'box_id': box, 'ops': rename}).timeout(const Duration(seconds: 20));
      expect(silent, isTrue, reason: 'the write asked');
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(stamps, isEmpty);
      expect(nb.current!.page.node(box)!.toRaw().text, before);
      answer.complete();
    });

    test('closed page: a drive that falls silent refuses the write (busy), and nothing is written later (0316)', () async {
      final stewardPage = nb.currentId!;
      page = await nb.createPage(binderPath: binderPath);
      await nb.open(stewardPage);
      box = await createdOn(code, page);
      await nb.flush();
      final answer = Completer<void>();
      final r = await queued({'page_id': page, 'box_id': box, 'ops': rename}, () {
        nb.driveGateForTest
          ..limit = const Duration(milliseconds: 60)
          ..question = (_) => answer.future;
      }).timeout(const Duration(seconds: 20));
      expect((r as AiLinkError).code, AiLinkCode.busy);
      answer.complete();
      await nb.flush();
      expect(savedFlow(page, box).itemsById['s1']!.title, 'Ops');
    });

    test('an editor open in the box refuses the write (busy) and changes nothing', () async {
      nb.current!.setEditing(box, true);
      final r = await tool(code, 'edit_flow_box', {'page_id': page, 'box_id': box, 'ops': rename});
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(flowIn(nb, page, box).itemsById['s1']!.title, 'Ops');
      nb.current!.setEditing(box, false);
    });
  });

  test('an owned box lowered to Read here and raised on another computer is asked about before it is used (R-3)', () async {
    final code = await connected();
    final id = parseAiToken(code)!.id;
    final page = nb.currentId!;
    final box = await createdOn(code, page);
    final c = nb.current!;
    final move = [
      {
        'op': 'move',
        'id': 's1',
        'parent': 'p2',
        'expect': {'parent': 'p1'},
      },
    ];
    asked.clear();
    await nb.setStewardLevel(box, id, StewardLevel.read);
    // Raised on another computer (stored, not confirmed here).
    final hit = (await nb.aiFindStewardCode(id))!;
    final ref = StewardRef(id: hit.boundId, held: {id}, live: {id});
    expect(c.commitBoxSettings(box, boxSettingsWithStewardLevelFor(c.boxSettingsOf(box), ref, StewardLevel.organize)), isNotNull);
    await nb.flush();
    final r = await tool(code, 'edit_flow_box', {'page_id': page, 'box_id': box, 'ops': move});
    expect(r.ok, isTrue, reason: '$r');
    expect(asked, hasLength(1), reason: 'ownership does not stand for the confirmation once a level was set');
    expect(asked.single, contains('restructure, move and resize'));
  });

  test('a level loosened on another computer is asked about once before it is used; nothing is removed at any level', () async {
    final code = await connected();
    final id = parseAiToken(code)!.id;
    final page = nb.currentId!;
    // The user's own roadmap, its steward level raised to Organize by sync
    // (not through this machine's menu, so not confirmed here).
    final c = nb.current!;
    final record = createBox(codec, const Bounds(40, 600, 700, 300));
    c.insertBox(record);
    final d = (applyFlowOps(codec.decode(record.data!.decode(), 1), [
      FlowWireOp.addItem({'id': 'p1', 'title': 'Core'}),
      FlowWireOp.addItem({'id': 's1', 'title': 'Ops', 'parent': 'p1'}),
      FlowWireOp.addItem({'id': 'p2', 'title': 'Next'}),
    ]) as FlowOpsApplied).data;
    expect(c.editBox(record.id, d), isNotNull);
    expect(c.commitBoxSettings(record.id, boxSettingsWithStewardLevel(c.boxSettingsOf(record.id), id, StewardLevel.organize)), isNotNull);
    await nb.flush();
    asked.clear();
    final move = [
      {
        'op': 'move',
        'id': 's1',
        'parent': 'p2',
        'expect': {'parent': 'p1'},
      },
    ];
    final r = await tool(code, 'edit_flow_box', {'page_id': page, 'box_id': record.id, 'ops': move});
    expect(r.ok, isTrue, reason: '$r');
    expect(asked, hasLength(1), reason: 'the loosened level is asked about');
    expect(asked.single, contains('restructure, move and resize'), reason: 'the question names the Organize scope (R-4)');
    expect(asked.single, isNot(contains('may add to "')), reason: 'not the Write wording');
    expect(flowIn(nb, page, record.id).itemsById['s1']!.parent, 'p2');
    final back = [
      {
        'op': 'move',
        'id': 's1',
        'parent': 'p1',
        'expect': {'parent': 'p2'},
      },
    ];
    expect((await tool(code, 'edit_flow_box', {'page_id': page, 'box_id': record.id, 'ops': back})).ok, isTrue);
    expect(asked, hasLength(1), reason: 'confirmed once');
    for (final level in StewardLevel.values) {
      await nb.setStewardLevel(record.id, id, level);
      final del = await tool(code, 'edit_flow_box', {
        'page_id': page,
        'box_id': record.id,
        'ops': [
          {'op': 'removeItem', 'id': 's1'},
        ],
      });
      expect(del.ok, isFalse, reason: level.wire);
      expect(flowIn(nb, page, record.id).itemsById.containsKey('s1'), isTrue);
    }
  });

  group('layout (task 9)', () {
    test('a steward-made box is Auto; create_flow_box with pos or pin is refused through the app link, and makes no box', () async {
      final code = await connected();
      final page = nb.currentId!;
      final box = await createdOn(code, page);
      expect(flowIn(nb, page, box).layoutMode, FlowLayoutMode.auto);
      final before = nb.current!.page.nodes.length;
      for (final extra in [
        {'pos': [1, 2]},
        {'pin': true},
      ]) {
        final r = await tool(code, 'create_flow_box', {
          'page_id': page,
          'ops': [
            {'op': 'addItem', 'id': 'q', 'title': 'Q', ...extra},
          ],
        });
        expect(r, isA<AiLinkError>(), reason: '$extra');
        expect(nb.current!.page.nodes.length, before, reason: 'no box was made');
        if (extra.containsKey('pos')) expect((r as AiLinkError).message, contains('This flow box lays itself out'));
      }
    });

    test('in an Auto box, addItem and updateItem with pos are refused through the app link, and nothing changes', () async {
      final code = await connected();
      final page = nb.currentId!;
      final box = await createdOn(code, page);
      final before = jsonEncode(codec.encode(flowIn(nb, page, box)));
      for (final ops in [
        [
          {'op': 'addItem', 'title': 'X', 'pos': [1, 2]},
        ],
        [
          {'op': 'updateItem', 'id': 's1', 'fields': {'pos': [3, 4]}, 'expect': {'pos': null}},
        ],
      ]) {
        final r = await tool(code, 'edit_flow_box', {'page_id': page, 'box_id': box, 'ops': ops});
        expect(r, isA<AiLinkError>(), reason: '$ops');
        expect((r as AiLinkError).message, contains('Leave positioning to Noted'));
        expect(jsonEncode(codec.encode(flowIn(nb, page, box))), before);
      }
      final ok = await tool(code, 'edit_flow_box', {
        'page_id': page,
        'box_id': box,
        'ops': [
          {'op': 'setDirection', 'direction': 'lr'},
        ],
      });
      expect(ok.ok, isTrue, reason: '$ok');
      expect(flowIn(nb, page, box).direction, FlowDirection.lr);
    });
  });
}
