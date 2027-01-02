// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show askLater, blockLog, readLog, token;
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

  void approve({List<(String, String)> autoCommit = const [], List<(String, String, String)> levels = const []}) {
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
            'levelsConfirmed': [
              for (final (p, b, l) in levels) {'page': p, 'box': b, 'level': l},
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

  test('steward_info never decodes a note or flow box of a type the page disallows, and does not list it', () async {
    install();
    approve();
    final flow = await created();
    final note = json(await call('create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'}))['box']! as String;
    final raws = [for (final id in [flow, note]) (pageOf(Ids.binderPriv).node(id)! as BoxRecord).data!.text];
    final decoded = <String>[];
    Object? counting(RawJson r) {
      decoded.add(r.text);
      return r.decode();
    }

    Future<List<Object?>> listed() async {
      final r = await ClosedAccess(data, decode: counting).stewardReadGranted(token(_id), 'steward_info', const {});
      return [for (final b in (r as AiLinkStewardDone).result['boxes']! as List) (b as Map)['box']];
    }

    expect(await listed(), containsAll([flow, note]));
    expect(decoded, containsAll(raws), reason: 'allowed here: read');
    final page = pageOf(Ids.binderPriv);
    File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(page.withMeta(page.meta.withBoxType(flowTypeId, false).withBoxType('noted.note', false))));
    decoded.clear();
    expect(await listed(), isNot(anyOf(contains(flow), contains(note))), reason: 'the page disallows both types');
    expect(decoded.where(raws.contains), isEmpty, reason: 'their data is never decoded');
  });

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
          'expect': {'title': 'Writes'},
        },
      ],
    });
    expect(edit.isError, isFalse, reason: edit.text);
    final after = flowOf(Ids.binderPriv, id);
    expect(after.itemsById['s3']!.parent, 'p2');
    expect(after.itemsById['s1']!.status, 'done');
    expect(after.itemsById['s2']!.title, 'Flow writes');
    expect(jsonEncode(after.top['settings']), jsonEncode(d.top['settings']), reason: 'settings untouched');
    expect(readLog(data).map((e) => e.op), containsAll(['steward_create_flow_box', 'steward_edit_flow_box']));
    expect(File('${data.path}/$aiMcpLogFileName').readAsStringSync(), isNot(contains('Flow writes')), reason: 'never the content');
  });

  // A user's box giving the steward [level], confirmed on this machine.
  String usersBox(String level) {
    final d = FlowData(
      top: {
        'view': 'roadmap',
        'settings': {
          'v': 1,
          'steward': {
            'access': {_id: level},
          },
        },
      },
      statuses: FlowData.defaultStatuses(),
      items: [
        FlowItem(const {'id': 'p1', 'title': 'Core', 'status': 'todo', 'order': 'a'}),
        FlowItem(const {'id': 's1', 'title': 'Ops', 'status': 'todo', 'parent': 'p1', 'order': 'a'}),
        FlowItem(const {'id': 'p2', 'title': 'Steward', 'status': 'todo', 'order': 'b'}),
      ],
    );
    putFlow('u-$level', d);
    return 'u-$level';
  }

  const add = {'op': 'addItem', 'parent': 'p1', 'title': 'From the steward'};
  const tick = {
    'op': 'setStatus',
    'ids': ['s1'],
    'status': 'done',
    'expect': 'todo',
  };
  const reparent = {
    'op': 'move',
    'id': 's1',
    'parent': 'p2',
    'expect': {'parent': 'p1'},
  };

  test('the level matrix on the closed path; nothing is removed at any level; a refusal changes no byte', () async {
    install();
    final boxes = {for (final l in ['read', 'write', 'organize']) l: usersBox(l)};
    approve(levels: [for (final e in boxes.entries) (Ids.binderPriv, e.value, e.key)]);
    Future<ToolOutput> edit(String level, List<Map<String, Object?>> ops) =>
        call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxes[level], 'ops': ops});
    Future<void> refused(String level, List<Map<String, Object?>> ops, String why) async {
      final before = text(Ids.binderPriv);
      final out = await edit(level, ops);
      expect(out.isError, isTrue, reason: '$level $ops');
      expect(out.text, contains(why), reason: '$level $ops');
      expect(text(Ids.binderPriv), before, reason: '$level $ops');
    }

    await refused('read', [add], 'needs Write');
    await refused('write', [add, reparent], 'needs Organize');
    expect((await edit('write', [add, tick])).isError, isFalse);
    expect((await edit('organize', [reparent])).isError, isFalse);
    expect(flowOf(Ids.binderPriv, boxes['organize']!).itemsById['s1']!.parent, 'p2');
    for (final l in boxes.keys) {
      await refused(l, [
        {'op': 'removeItem', 'id': 'p1'},
      ], 'never deletes');
    }
    // Moving a box on its page needs Organize too.
    final move = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': boxes['write'], 'x': 5, 'y': 5});
    expect(move.text, contains('needs Organize'));
    expect((await call('move_box', {'page_id': Ids.binderPriv, 'box_id': boxes['organize'], 'x': 5, 'y': 5})).isError, isFalse);
  });

  // Class of area-data-integrity-3 2026-12-21, R-5.
  test('a closed flow edit keeps the stored bytes of what it does not change', () async {
    install();
    final id = usersBox('write');
    approve(levels: [(Ids.binderPriv, id, 'write')]);
    final file = File(pagePath(Ids.binderPriv));
    final page = pageOf(Ids.binderPriv);
    final box = page.node(id)! as BoxRecord;
    final obj = RawObject.parse(box.data!.text);
    final items = JsonSpanReader.readArray(obj['items']!.text);
    // As another tool may write them: a member of the changed item, and another item.
    const member = r'"later" : [ "\u0041", 12345678901234567890 ]';
    final at = items.indexWhere((r) => RawObject.parse(r.text).string('id') == 's1');
    final texts = [for (final r in items) r.text];
    texts[at] = '${texts[at].substring(0, texts[at].length - 1)},$member}';
    final other = at == 0 ? 1 : 0;
    texts[other] = '${texts[other].substring(0, texts[other].length - 1)}, $member }';
    final data1 = obj.set('items', RawJson.trusted('[${texts.join(',')}]')).set('future', const RawJson.trusted('{ "x" : 1E2 }')).toRaw();
    file.writeAsStringSync(writePage(page.replaceNode(box.withContent(data: data1, dataVersion: flowDataVersion, snapshotText: box.snapshotText, newRev: 'r-user'))));
    final out = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': id,
      'ops': [tick],
    });
    expect(out.isError, isFalse, reason: out.text);
    expect(flowOf(Ids.binderPriv, id).itemsById['s1']!.status, 'done');
    final after = file.readAsStringSync();
    expect(after, contains(texts[other]));
    expect(after, contains('{ "x" : 1E2 }'));
    expect(member.allMatches(after), hasLength(2));
  });

  test('a level loosened on another computer and not confirmed here is pending_approval', () async {
    install();
    final id = usersBox('organize');
    approve(levels: [(Ids.binderPriv, id, 'write')]);
    final before = text(Ids.binderPriv);
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'ops': [reparent]});
    expect(out.isError, isTrue);
    expect(out.text, isNot(contains('needs Organize')), reason: 'allowed by the box, not yet confirmed here');
    expect(text(Ids.binderPriv), before);
    expect(readLog(data).last.result, aiMcpResultPendingApproval, reason: 'the row is what makes Noted ask');
    expect((await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'ops': [tick]})).isError, isFalse, reason: 'write was confirmed');
  });

  test('a level not confirmed here, with the request for it not recorded, is busy', () async {
    install();
    final id = usersBox('organize');
    approve(levels: [(Ids.binderPriv, id, 'write')]);
    blockLog(data);
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'ops': [reparent]});
    expect(out.text, startsWith(askLater));
  });

  test('an owned box lowered to Read here and raised on another computer is pending_approval, not implied by ownership (R-3)', () async {
    install();
    approve();
    final id = await created();
    final page = pageOf(Ids.binderPriv);
    final box = page.node(id)! as BoxRecord;
    final d = FlowData.fromJson(box.data!.decode());
    // Lowered here (confirmed Read), then raised elsewhere: the box now stores Organize.
    final lowered = boxSettingsWithStewardLevel(d.top['settings'], _id, StewardLevel.read);
    final raised = d.withTop({'settings': boxSettingsWithStewardLevel(lowered, _id, StewardLevel.organize)});
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(page.replaceNode(box.withContent(data: RawJson.encode(raised.toJson()), dataVersion: 1, snapshotText: flowSnapshot(raised), newRev: 'rr'))),
    );
    approve(levels: [(Ids.binderPriv, id, 'read')]);
    final before = text(Ids.binderPriv);
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'ops': [reparent]});
    expect(out.isError, isTrue);
    expect(out.text, isNot(contains('needs Organize')), reason: 'the box allows it; it is not confirmed here');
    expect(text(Ids.binderPriv), before, reason: 'a refusal changes no byte');
    final info = json(await call('steward_info', {}))['boxes']! as List;
    expect(info, contains(equals({'page': Ids.binderPriv, 'box': id, 'type': 'flow', 'level': 'organize', 'owned': true, 'confirmed': false, 'revision': matches(RegExp(r'^[0-9a-f]{16}$'))})));
    approve(levels: [(Ids.binderPriv, id, 'organize')]);
    expect((await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'ops': [reparent]})).isError, isFalse, reason: 'confirmed here');
  });

  test('a level lowered while the write waits to publish is refused', () async {
    install();
    final id = usersBox('write');
    approve(levels: [(Ids.binderPriv, id, 'write')]);
    var lowered = false;
    final out = await call(
      'edit_box',
      {'page_id': Ids.binderPriv, 'box_id': id, 'ops': [tick]},
      via: toolbox(
        beforeRead: (_) async {
          if (lowered) return;
          lowered = true;
          final page = pageOf(Ids.binderPriv);
          final box = page.node(id)! as BoxRecord;
          final d = FlowData.fromJson(box.data!.decode());
          final read = d.withTop({
            'settings': boxSettingsWithStewardLevel(d.top['settings'], _id, StewardLevel.read),
          });
          File(pagePath(Ids.binderPriv)).writeAsStringSync(
            writePage(page.replaceNode(box.withContent(data: RawJson.encode(read.toJson()), dataVersion: 1, snapshotText: flowSnapshot(read), newRev: 'rl'))),
          );
        },
      ),
    );
    expect(out.isError, isTrue);
    expect(out.text, contains('needs Write'));
    expect(flowOf(Ids.binderPriv, id).itemsById['s1']!.status, 'todo');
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
    expect(out.text, contains('Status expectation failed.'));
    expect(text(Ids.binderPriv), before);
  });

  // Review 2026-12-25, steward R-1.
  test('a stale expect says nothing of what the box holds now', () async {
    install();
    approve();
    final id = await created();
    Future<ToolOutput> edit(Map<String, Object?> op) => call('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'ops': [op]});
    Map<String, Object?> rename(String to, String from) => {'op': 'updateItem', 'id': 's1', 'fields': {'title': to}, 'expect': {'title': from}};
    final now = flowOf(Ids.binderPriv, id).itemsById['s1']!.title;
    expect((await edit(rename('Sentinel title', now))).isError, isFalse);
    final out = await edit(rename('Other', now));
    expect(out.isError, isTrue);
    expect(out.text, 'Item expectation failed.');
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
    putFlow('fnew', d);
    recordNewerVersion(pagePath(Ids.binderPriv), 'fnew');
    const ops = [
      {'op': 'addItem', 'parent': 'p1', 'title': 'X'},
    ];
    for (final id in ['fv2', 'fenc', 'fcon', 'fnew']) {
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
            {
              'op': 'setStatus',
              'ids': ['s1'],
              'status': 'done',
              'expect': 'todo',
            },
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
      expect(flowOf(Ids.binderPriv, id).itemsById['s1']!.status, before.itemsById['s1']!.status);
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
    // A legacy auto-commit entry reads as write (migration).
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
    expect(boxes, contains(equals({'page': Ids.binderPriv, 'box': id, 'type': 'flow', 'level': 'organize', 'owned': true, 'revision': matches(RegExp(r'^[0-9a-f]{16}$'))})));
    expect(boxes, contains(equals({'page': Ids.binderPriv, 'box': 'mine', 'type': 'flow', 'level': 'write', 'revision': matches(RegExp(r'^[0-9a-f]{16}$'))})));
    approve();
    final pending = json(await call('steward_info', {}))['boxes']! as List;
    expect(pending, contains(equals({'page': Ids.binderPriv, 'box': 'mine', 'type': 'flow', 'level': 'write', 'confirmed': false, 'revision': matches(RegExp(r'^[0-9a-f]{16}$'))})));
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

  // A flow box of the user's with [layout] and the steward at [level].
  String layoutBox(String id, String layout, String level) {
    putFlow(
      id,
      FlowData(
        top: {
          'view': 'flow',
          'layout': layout,
          'settings': {
            'v': 1,
            'steward': {
              'access': {_id: level},
            },
          },
        },
        statuses: FlowData.defaultStatuses(),
        items: [
          FlowItem(const {'id': 'a', 'title': 'A', 'status': 'todo', 'order': 'a'}),
          FlowItem(const {'id': 'b', 'title': 'B', 'status': 'todo', 'order': 'b', 'pos': [10, 20]}),
        ],
      ),
    );
    return id;
  }

  group('layout (task 9)', () {
    test('a steward-made box is Auto, and create_box with pos or pin is refused with the layout text', () async {
      install();
      approve();
      final id = await created();
      expect(flowOf(Ids.binderPriv, id).layoutMode, FlowLayoutMode.auto);
      for (final extra in [
        {'pos': [1, 2]},
        {'pin': true},
      ]) {
        final before = text(Ids.binderPriv);
        final out = await call('create_box', {
          'page_id': Ids.binderPriv,
          'type': 'flow',
          'ops': [
            {'op': 'addItem', 'id': 'q', 'title': 'Q', ...extra},
          ],
        });
        expect(out.isError, isTrue, reason: '$extra');
        expect(text(Ids.binderPriv), before, reason: 'no box was made');
        if (extra.containsKey('pos')) expect(out.text, contains('This flow box lays itself out'));
      }
    });

    test('in an Auto box addItem and updateItem with pos are refused at any level, and nothing is written', () async {
      install();
      final auto = layoutBox('auto-org', 'auto', 'organize');
      approve(levels: [(Ids.binderPriv, auto, 'organize')]);
      for (final ops in [
        [
          {'op': 'addItem', 'title': 'X', 'pos': [1, 2]},
        ],
        [
          {'op': 'updateItem', 'id': 'a', 'fields': {'pos': [5, 5]}, 'expect': {'pos': null}},
        ],
      ]) {
        final before = text(Ids.binderPriv);
        final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': auto, 'ops': ops});
        expect(out.isError, isTrue, reason: '$ops');
        expect(out.text, contains('Leave positioning to Noted'));
        expect(text(Ids.binderPriv), before);
      }
      // Items, links, groups and a direction are welcome.
      final fine = await call('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': auto,
        'ops': [
          {'op': 'addItem', 'title': 'X'},
          {'op': 'setDirection', 'direction': 'tb', 'expect': 'auto'},
        ],
      });
      expect(fine.isError, isFalse, reason: fine.text);
      expect(flowOf(Ids.binderPriv, auto).direction, FlowDirection.tb);
    });

    test('in a Manual box pos stays Organize (addItem with pos too); setLayout auto needs Write and never goes back', () async {
      install();
      final manual = layoutBox('man-write', 'manual', 'write');
      final org = layoutBox('man-org', 'manual', 'organize');
      approve(levels: [(Ids.binderPriv, manual, 'write'), (Ids.binderPriv, org, 'organize')]);
      final withPos = {'op': 'addItem', 'title': 'X', 'pos': [1, 2]};
      final low = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': manual, 'ops': [withPos]});
      expect(low.isError, isTrue);
      expect(low.text, contains('needs Organize'));
      expect((await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': org, 'ops': [withPos]})).isError, isFalse);
      final pin = await call('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': org,
        'ops': [
          {'op': 'updateItem', 'id': 'a', 'fields': {'pin': true}, 'expect': {'pin': null}},
        ],
      });
      expect(pin.isError, isTrue);
      expect(pin.text, contains('user\'s'));
      final on = await call('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': manual,
        'ops': [
          {'op': 'setLayout', 'layout': 'auto'},
        ],
      });
      expect(on.isError, isFalse, reason: on.text);
      expect(flowOf(Ids.binderPriv, manual).layoutMode, FlowLayoutMode.auto);
      final off = await call('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': manual,
        'ops': [
          {'op': 'setLayout', 'layout': 'manual'},
        ],
      });
      expect(off.isError, isTrue);
      expect(off.text, contains('never off'));
    });
  });
}
