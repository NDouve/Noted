// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show readLog, token;
import 'fixture.dart';

// A steward's writes to flow boxes while Noted is closed (design
// 2026-12-07-flow-roadmap-and-steward-writes): create_box with type flow and
// edit_box with ops, under the same hold, checks and publish as note boxes.

const _id = '3300000000000001';

const List<Map<String, Object?>> _roadmap = [
  {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
  {'op': 'addItem', 'id': 's1', 'parent': 'p1', 'title': 'Ops'},
  {'op': 'addItem', 'id': 'p2', 'title': 'Steward'},
  {'op': 'addItem', 'id': 's2', 'parent': 'p2', 'title': 'Writes'},
];

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward_flow');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox({Future<void> Function(int attempt)? beforeRead, Future<void> Function(int attempt)? beforeReplace}) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedRead: beforeRead,
    beforeClosedReplace: beforeReplace,
  );

  String pagePath(String id) => '$trips/$id.canvas';
  String text(String id) => File(pagePath(id)).readAsStringSync();
  NotedPage pageOf(String id) => readPage(text(id));

  void install() {
    final code = StewardCode.entry(
      id: _id,
      label: 'Steward',
      hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
      created: DateTime.utc(2026, 1, 1),
      binder: binderId,
      box: 'stw',
    );
    final steward = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode(StewardBoxData.empty().withClosedWrites(true).withCode(code).json),
      snapshotText: '',
      rev: 'r-stw',
    );
    final inbox = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(320, 200, 300, 100),
      data: RawJson.encode(StewardInboxData.empty().json),
      snapshotText: '',
      rev: 'r-inb',
    );
    File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(pageOf(Ids.binderPage).insertNode(steward).insertNode(inbox)));
  }

  void approve({List<(String, String)> autoCommit = const []}) {
    File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': <Object?>[],
        'stewardApprovals': [
          {
            'code': _id,
            'binder': binderId,
            'box': 'stw',
            'approved': '2026-01-02T00:00:00.000Z',
            'grantedUnder': {'closedWrites': true},
            'autoCommitConfirmed': [
              for (final (p, b) in autoCommit) {'page': p, 'box': b},
            ],
          },
        ],
      }),
    );
  }

  Future<ToolOutput> call(String op, Map<String, Object?> args, {NotedToolbox? via}) =>
      (via ?? toolbox()).steward(op, code: token(_id), args: args);

  Map<String, Object?> json(ToolOutput o) => jsonDecode(o.text) as Map<String, Object?>;

  FlowData flowOf(String page, String box) =>
      FlowData.fromJson((pageOf(page).node(box)! as BoxRecord).data!.decode());

  // A flow box on the Privileged binder page, written directly.
  BoxRecord putFlow(String id, FlowData d, {int version = 1, String page = Ids.binderPriv}) {
    final box = BoxRecord.create(
      id: id,
      typeId: flowTypeId,
      dataVersion: version,
      bounds: const Bounds(0, 400, 700, 300),
      data: RawJson.encode(d.toJson()),
      snapshotText: flowSnapshot(d),
      rev: 'r-$id',
    );
    File(pagePath(page)).writeAsStringSync(writePage(pageOf(page).insertNode(box)));
    return box;
  }

  Future<String> created() async {
    final out = await call('create_box', {'page_id': Ids.binderPriv, 'type': 'flow', 'ops': _roadmap});
    expect(out.isError, isFalse, reason: out.text);
    return json(out)['box']! as String;
  }

  test('create_box with type flow makes an owned roadmap; edit_box with ops adds and ticks; the log names the ops', () async {
    install();
    approve();
    final before = text(Ids.binderPriv);
    final id = await created();
    final box = pageOf(Ids.binderPriv).node(id)! as BoxRecord;
    expect(box.typeId, flowTypeId);
    expect(box.bounds.width, 720);
    expect(box.bounds.height, 420);
    expect(text(Ids.binderPriv), contains((readPage(before).node('n11')! as BoxRecord).toRaw().text));
    final d = flowOf(Ids.binderPriv, id);
    expect(d.view, FlowView.roadmap);
    expect(BoxSettings.read(d.top['settings'])!.ownerCode, _id);
    expect(box.snapshotText, flowSnapshot(d));
    final edit = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': id,
      'ops': [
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
        },
      ],
    });
    expect(edit.isError, isFalse, reason: edit.text);
    final after = flowOf(Ids.binderPriv, id);
    expect(after.itemsById['s3']!.parent, 'p2');
    expect(after.itemsById['s1']!.status, 'done');
    expect(after.itemsById['s2']!.title, 'Flow writes');
    expect(BoxSettings.read(after.top['settings'])!.stewardText, stewardFlowHash(after));
    expect(readLog(data).map((e) => e.op), containsAll(['steward_create_flow_box', 'steward_edit_flow_box']));
    expect(File('${data.path}/$aiMcpLogFileName').readAsStringSync(), isNot(contains('Flow writes')), reason: 'never the content');
  });

  test('after a user edit the steward can only add and compare-and-set; the whole list is refused otherwise', () async {
    install();
    approve();
    final id = await created();
    // The user renames a step in Noted.
    final edited = (applyFlowOps(flowOf(Ids.binderPriv, id), [FlowWireOp.updateItem('s1', {'title': 'Mine'})]) as FlowOpsApplied).data;
    final page = pageOf(Ids.binderPriv);
    final box = page.node(id)! as BoxRecord;
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(page.replaceNode(box.withContent(data: RawJson.encode(edited.toJson()), dataVersion: 1, snapshotText: flowSnapshot(edited), newRev: 'ru'))),
    );
    final before = text(Ids.binderPriv);
    final out = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': id,
      'ops': [
        {'op': 'addItem', 'parent': 'p1', 'title': 'Fine'},
        {'op': 'removeItem', 'id': 's1'},
      ],
    });
    expect(out.isError, isTrue);
    expect(out.text, contains('`removeItem` (s1)'));
    expect(text(Ids.binderPriv), before, reason: 'nothing applied');
    final add = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': id,
      'ops': [
        {'op': 'addItem', 'parent': 'p1', 'title': 'Fine'},
      ],
    });
    expect(add.isError, isFalse, reason: add.text);
    expect(flowOf(Ids.binderPriv, id).itemsById['s1']!.title, 'Mine');
  });

  test('a stale expect is a bad request and changes nothing', () async {
    install();
    approve();
    final id = await created();
    final before = text(Ids.binderPriv);
    final out = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': id,
      'ops': [
        {
          'op': 'setStatus',
          'ids': ['s1'],
          'status': 'todo',
          'expect': 'done',
        },
      ],
    });
    expect(out.isError, isTrue);
    expect(out.text, contains('not the expected'));
    expect(text(Ids.binderPriv), before);
  });

  test('a v2, encrypted, disallowed or conflicted flow box is refused, the file byte for byte', () async {
    install();
    approve();
    final d = (stewardNewFlowData(_roadmap, code: _id) as FlowOpsApplied).data;
    putFlow('fv2', d, version: 2);
    final enc = putFlow('fenc', d);
    final page = pageOf(Ids.binderPriv);
    final raw = (enc.toRaw().decode()! as Map).cast<String, Object?>();
    raw['noted'] = {...(raw['noted']! as Map), 'encrypted': true};
    final encrypted = readNode(RawJson.encode(raw), fallbackId: 'fenc') as BoxRecord;
    expect(isEncryptedBox(encrypted), isTrue);
    File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(page.replaceNode(encrypted)));
    final conflicted = putFlow('fcon', d);
    final p2 = pageOf(Ids.binderPriv);
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(p2.replaceNode(conflicted.withConflicts([BoxConflict.other(node: conflicted.toRaw(), at: 1)]))),
    );
    const ops = [
      {'op': 'addItem', 'parent': 'p1', 'title': 'X'},
    ];
    for (final id in ['fv2', 'fenc', 'fcon']) {
      final before = text(Ids.binderPriv);
      final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'ops': ops});
      expect(out.isError, isTrue, reason: id);
      expect(text(Ids.binderPriv), before, reason: id);
    }
    // The page disallows flow boxes: no edit, no create.
    final off = pageOf(Ids.binderPriv);
    File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(off.withMeta(off.meta.withBoxType(flowTypeId, false))));
    putFlow('fok', d);
    final before = text(Ids.binderPriv);
    expect((await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'fok', 'ops': ops})).isError, isTrue);
    expect((await call('create_box', {'page_id': Ids.binderPriv, 'type': 'flow', 'ops': _roadmap})).isError, isTrue);
    expect(text(Ids.binderPriv), before);
  });

  test('ops on a note box, content on a flow box and markdown to a flow box are bad requests', () async {
    install();
    approve();
    final note = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'A note'});
    final noteId = json(note)['box']! as String;
    final flowId = await created();
    final before = text(Ids.binderPriv);
    final opsOnNote = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': noteId, 'ops': _roadmap});
    expect(opsOnNote.text, stewardOpsOnNoteText);
    final contentOnFlow = await call('create_box', {'page_id': Ids.binderPriv, 'type': 'flow', 'ops': _roadmap, 'content': 'x'});
    expect(contentOnFlow.isError, isTrue);
    final markdownToFlow = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': flowId, 'content': 'x', 'mode': 'append'});
    expect(markdownToFlow.text, stewardFlowNeedsOpsText);
    expect(text(Ids.binderPriv), before);
  });

  group('during the publish wait', () {
    Future<void> race(void Function() change) async {
      install();
      approve();
      final id = await created();
      final before = flowOf(Ids.binderPriv, id);
      var changed = false;
      final out = await call(
        'edit_box',
        {
          'page_id': Ids.binderPriv,
          'box_id': id,
          'ops': [
            {'op': 'removeItem', 'id': 's1'},
          ],
        },
        via: toolbox(
          beforeRead: (_) async {
            if (changed) return;
            changed = true;
            change();
          },
        ),
      );
      expect(out.isError, isTrue, reason: out.text);
      expect(flowOf(Ids.binderPriv, id).itemsById.containsKey('s1'), isTrue);
      expect(flowOf(Ids.binderPriv, id).items.length, before.items.length);
    }

    test('a revocation in the steward box is refused', () async {
      await race(() {
        final page = pageOf(Ids.binderPage);
        final b = page.node('stw')! as BoxRecord;
        final d = StewardBoxData.decode(b.data!.decode()).withRevoked([_id]);
        File(pagePath(Ids.binderPage)).writeAsStringSync(
          writePage(page.replaceNode(b.withContent(data: RawJson.encode(d.json), dataVersion: 1, snapshotText: '', newRev: 'rv'))),
        );
      });
    });

    test('the page turning Guarded is refused', () async {
      await race(() {
        final page = pageOf(Ids.binderPriv);
        File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(page.withMeta(page.meta.withAiAccess(AiAccess.guarded))));
      });
    });
  });

  test('a sync replace between the read and the publish is never overwritten: the ops apply to the new bytes', () async {
    install();
    approve();
    final id = await created();
    var replaced = false;
    final out = await call(
      'edit_box',
      {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'ops': [
          {'op': 'addItem', 'id': 's9', 'parent': 'p2', 'title': 'From the steward'},
        ],
      },
      via: toolbox(
        beforeReplace: (_) async {
          if (replaced) return;
          replaced = true;
          // Another device's sync replaces the page: its title changes.
          final page = pageOf(Ids.binderPriv);
          File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(page.withMeta(page.meta.withTitle('Synced'))));
        },
      ),
    );
    expect(out.isError, isFalse, reason: out.text);
    expect(pageOf(Ids.binderPriv).meta.title, 'Synced', reason: 'the other writer\'s change is kept');
    expect(flowOf(Ids.binderPriv, id).itemsById['s9']!.parent, 'p2');
  });

  test('steward_info lists owned and auto-commit flow boxes', () async {
    install();
    approve();
    final id = await created();
    final user = FlowData.empty().withTop({
      'settings': {
        'v': 1,
        'steward': {
          'autoCommit': [_id],
        },
      },
    });
    putFlow('mine', user);
    approve(autoCommit: [(Ids.binderPriv, 'mine')]);
    final boxes = json(await call('steward_info', {}))['boxes']! as List;
    expect(boxes, contains(equals({'page': Ids.binderPriv, 'box': id, 'type': 'flow', 'owned': true})));
    expect(boxes, contains(equals({'page': Ids.binderPriv, 'box': 'mine', 'type': 'flow', 'autoCommit': true, 'confirmed': true})));
  });

  test('an older app answers an unknown flow op with bad_request: the server says Noted is older; other bad requests show their message', () async {
    install();
    approve();
    final fake = await FakeNoted.start(data);
    addTearDown(fake.close);
    fake.answer = (_) => AiLinkResponse.error(AiLinkCode.badRequest, aiLinkStewardOpUnknownText).encode();
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'x', 'ops': _roadmap});
    expect(out.text, contains('older than its AI server'));
    expect((fake.requests.last as AiLinkSteward).stewardOp, 'edit_flow_box');
    fake.answer = (_) => AiLinkResponse.error(AiLinkCode.badRequest, stewardOpsOnNoteText).encode();
    final bad = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'x', 'ops': _roadmap});
    expect(bad.text, stewardOpsOnNoteText);
  });
}
