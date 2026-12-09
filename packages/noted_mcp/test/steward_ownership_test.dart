// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show token;
import 'fixture.dart';

// Boxes belong to the steward, not to a code (task 4b), with Noted closed: the
// server resolves ownership and levels for the steward a code belongs to, from
// the binder file's steward settings and this machine's approvals alone.

const _a = '3400000000000001';
const _b = '3400000000000002';
const _c = '3400000000000003';
const _sid = 'stw';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward_owner');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox() => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
  );

  File binderFile() => File('$trips/$binderFileName');
  String pagePath(String id) => '$trips/$id.canvas';

  Map<String, Object?> code(String id) => StewardCode.entry(
    id: id,
    label: 'Steward $id',
    hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
    created: DateTime.utc(2026, 1, 1),
    binder: binderId,
    box: _sid,
  );

  // The steward in the binder file with the codes [ids]; [revoked] tombstoned.
  void install(List<String> ids, {List<String> revoked = const [], bool closedWrites = true}) {
    var s = StewardSettings.fresh(_sid).withClosedWrites(closedWrites);
    for (final id in ids) {
      s = s.withCode(code(id));
    }
    if (revoked.isNotEmpty) s = s.withRevoked(revoked);
    final b = Binder.parse(binderFile().readAsStringSync());
    binderFile().writeAsStringSync(b.withSteward(s.json).write());
    final inbox = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(320, 200, 300, 100),
      data: RawJson.encode(StewardInboxData.empty().json),
      snapshotText: '',
      rev: 'r-inb',
    );
    final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
    if (page.node('inb') == null) File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(page.insertNode(inbox)));
  }

  void rotate({List<String> ids = const [_a, _b], List<String> revoked = const [_a]}) => install(ids, revoked: revoked);

  // This machine's approvals of [ids] and the confirmed levels in [aLevels]
  // (rows of code A: page, box, level) and [entries] (the steward's own).
  void approve(List<String> ids, {List<(String, String, String)> aLevels = const [], List<(String, String, String)> entries = const []}) {
    File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': <Object?>[],
        'stewardApprovals': [
          for (final id in ids)
            {
              'code': id,
              'binder': binderId,
              'box': _sid,
              'approved': '2026-01-02T00:00:00.000Z',
              'grantedUnder': {'closedWrites': true},
              if (id == _a)
                'levelsConfirmed': [
                  for (final (p, b, l) in aLevels) {'page': p, 'box': b, 'level': l},
                ],
            },
        ],
        'stewardLevelsConfirmed': [
          for (final (p, b, l) in entries) {'binder': binderId, 'steward': _sid, 'page': p, 'box': b, 'level': l},
        ],
      }),
    );
  }

  Future<ToolOutput> call(String id, String op, [Map<String, Object?> args = const {}]) =>
      toolbox().steward(op, code: token(id), args: args);

  Map<String, Object?> json(ToolOutput o) => jsonDecode(o.text) as Map<String, Object?>;

  Map<String, Object?> settingsOf(String boxId) {
    final box = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(boxId)! as BoxRecord;
    return ((box.data!.decode()! as Map)['settings']! as Map).cast<String, Object?>();
  }

  Future<String> makeNote(String id) async {
    final out = await call(id, 'create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'});
    expect(out.isError, isFalse, reason: out.text);
    return json(out)['box']! as String;
  }

  test('a box made with code A is owned by the steward: A\'s replacement B edits, replaces and moves it; the old A is refused', () async {
    install([_a]);
    approve([_a, _b]);
    final boxId = await makeNote(_a);
    expect(settingsOf(boxId)['owner'], {'kind': 'steward', 'steward': _sid, 'code': _a}, reason: 'the new form: the steward, and the creating code');
    final text = File(pagePath(Ids.binderPriv)).readAsStringSync();
    rotate();
    final edit = await call(_b, 'edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'More', 'mode': 'append'});
    expect(edit.isError, isFalse, reason: edit.text);
    final replaced = await call(_b, 'edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'New', 'mode': 'replace'});
    expect(replaced.isError, isFalse, reason: 'the last write was the steward\'s own: ${replaced.text}');
    final moved = await call(_b, 'move_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'x': 11, 'y': 12});
    expect(moved.isError, isFalse, reason: moved.text);
    expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), isNot(text));
    final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
    for (final op in ['edit_box', 'move_box']) {
      final out = await call(_a, op, {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'x', 'mode': 'append', 'x': 1, 'y': 1});
      expect(out.isError, isTrue, reason: '$op by the replaced code');
    }
    expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before);
  });

  test('a flow box A made: B has Organize on it after the rotation', () async {
    install([_a]);
    approve([_a, _b]);
    final made = await call(_a, 'create_flow_box', {
      'page_id': Ids.binderPriv,
      'view': 'roadmap',
      'ops': [
        {'op': 'addItem', 'id': 'i1', 'title': 'One'},
      ],
    });
    expect(made.isError, isFalse, reason: made.text);
    final boxId = json(made)['box']! as String;
    rotate();
    final moved = await call(_b, 'move_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'x': 5, 'y': 6});
    expect(moved.isError, isFalse, reason: moved.text);
    final list = json(await call(_b, 'steward_info'));
    final mine = [
      for (final e in list['boxes']! as List)
        if ((e as Map)['box'] == boxId) e,
    ].single;
    expect(mine['level'], 'organize');
    expect(mine['owned'], isTrue);
  });

  test('an AI box A made is listed as owned for B (its id is what request_writer_code needs), and not for a stranger', () async {
    install([_a]);
    approve([_a, _b]);
    // The AI box is made through the app; plant one in each owner form.
    final page = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
    BoxRecord ai(String id, Map<String, Object?> owner) => BoxRecord.create(
      id: id,
      typeId: aiBoxTypeId,
      dataVersion: stewardNewAiDataVersion,
      bounds: const Bounds(0, 300, 300, 100),
      data: RawJson.encode({
        ...stewardNewAiData(_a),
        'settings': {'v': 1, 'owner': owner},
      }),
      snapshotText: '',
      rev: 'r-$id',
    );
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(
        page
            .insertNode(ai('ai1', {'kind': 'steward', 'steward': _sid, 'code': _a}))
            .insertNode(ai('ai2', {'kind': 'steward', 'code': _a}))
            .insertNode(ai('ai3', {'kind': 'steward', 'code': _c})),
      ),
    );
    rotate();
    final boxes = [for (final e in json(await call(_b, 'steward_info'))['boxes']! as List) (e as Map)['box']];
    expect(boxes, containsAll(['ai1', 'ai2']), reason: 'the new form and the old form both resolve to the steward');
    expect(boxes, isNot(contains('ai3')), reason: 'a code the steward never held is an orphan');
  });

  test('a level A\'s machine confirmed carries to B without a question; a remote raise above a local lowering is pending', () async {
    install([_a]);
    approve([_a, _b], aLevels: [(Ids.binderPriv, 'n11', 'write')]);
    // The user set Write under A (the old form) in the user's own box n11.
    final page = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
    final n11 = page.node('n11')! as BoxRecord;
    final d = (n11.data!.decode()! as Map).cast<String, Object?>();
    final next = {
      ...d,
      'settings': {
        'v': 1,
        'steward': {'access': {_a: 'write'}},
      },
    };
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(page.replaceNode(BoxRecord.create(
        id: 'n11',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: n11.bounds,
        data: RawJson.encode(next),
        snapshotText: n11.snapshotText,
        rev: 'r-n11b',
      ))),
    );
    rotate();
    final ok = await call(_b, 'edit_box', {'page_id': Ids.binderPriv, 'box_id': 'n11', 'content': 'Added', 'mode': 'append'});
    expect(ok.isError, isFalse, reason: 'a rotated code needs no re-confirmation: ${ok.text}');
    // A local lowering: the steward's entry says Read; a remote raise to Write is pending.
    approve([_a, _b], aLevels: [(Ids.binderPriv, 'n11', 'write')], entries: [(Ids.binderPriv, 'n11', 'read')]);
    final pending = await call(_b, 'edit_box', {'page_id': Ids.binderPriv, 'box_id': 'n11', 'content': 'More', 'mode': 'append'});
    expect(pending.isError, isTrue);
    expect(pending.text, approveInNotedFirst);
  });
}
