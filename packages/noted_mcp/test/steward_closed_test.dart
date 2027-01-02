// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show askLater, blockLog, readLog, token;
import 'fixture.dart';

// The steward's tools while Noted is closed (0239, 0241): the server checks an
// Organize code against the binder's steward box and the local approval, reads
// only what the code reaches, and writes under its hold of the running lock
// only when the steward box allows closed writes.

const _id = '3200000000000001';
const _other = '3200000000000002';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox({Future<void> Function(int attempt)? beforeRead}) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedRead: beforeRead,
  );

  String pagePath(String id) => '$trips/$id.canvas';

  Map<String, Object?> code(String id, {String? binder, String box = 'stw'}) => StewardCode.entry(
    id: id,
    label: 'Steward $id',
    hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
    created: DateTime.utc(2026, 1, 1),
    binder: binder ?? binderId,
    box: box,
  );

  // The steward box and the inbox on the binder's Open page.
  void install({bool closedWrites = true, List<String> revoked = const [], List<Map<String, Object?>>? codes, int version = 1, List<Map<String, Object?>> entries = const []}) {
    var data0 = StewardBoxData.empty().withClosedWrites(closedWrites).withRevoked(revoked);
    for (final c in codes ?? [code(_id)]) {
      data0 = data0.withCode(c);
    }
    final steward = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: version,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode(data0.json),
      snapshotText: '',
      rev: 'r-stw',
    );
    var inbox = StewardInboxData.empty();
    for (final e in entries) {
      inbox = inbox.withEntry(e);
    }
    final inboxBox = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(320, 200, 300, 100),
      data: RawJson.encode(inbox.json),
      snapshotText: '',
      rev: 'r-inb',
    );
    final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
    File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(page.insertNode(steward).insertNode(inboxBox)));
  }

  void approve({
    bool grantedClosedWrites = true,
    List<(String, String)> autoCommit = const [],
    List<(String, String, String)> levels = const [],
  }) {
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
            'grantedUnder': {'closedWrites': grantedClosedWrites},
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

  Future<ToolOutput> call(String op, [Map<String, Object?> args = const {}, String id = _id]) =>
      toolbox().steward(op, code: token(id), args: args);

  Map<String, Object?> json(ToolOutput o) => jsonDecode(o.text) as Map<String, Object?>;

  test('steward_info and list_binder show only what the code reaches, never a hash', () async {
    install();
    approve();
    final info = await call('steward_info');
    expect(info.isError, isFalse, reason: info.text);
    expect(info.text, isNot(contains(aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'))));
    expect(json(info)['stewardBox'], 'stw');
    final list = await call('list_binder');
    final ids = {for (final p in json(list)['pages']! as List) (p as Map)['id']};
    expect(ids, containsAll([Ids.binderPage, Ids.binderPriv]));
    expect(ids, isNot(contains(Ids.binderGuarded)));
    expect(ids, isNot(contains(Ids.public)), reason: 'only this binder');
  });

  test('an unapproved code is pending_approval and nothing is shown', () async {
    install();
    File('${data.path}/ai-access.json').writeAsStringSync(jsonEncode({'format': 1, 'codes': <Object?>[]}));
    final out = await call('list_binder');
    expect(out.isError, isTrue);
    expect(readLog(data).single.result, aiMcpResultPendingApproval);
  });

  test('a revoked code, a code bound to another binder or box, and a v2 steward box grant nothing', () async {
    install(revoked: [_id]);
    approve();
    expect((await call('list_binder')).text, startsWith('The code or alias is not valid'));
    install(codes: [code(_id, binder: 'other0000000000')]);
    expect((await call('list_binder')).text, startsWith('The code or alias is not valid'));
  });

  // Area-2 2026-12-21, R-4.
  test('a page file with a field twice is not renamed, edited or added to', () async {
    install();
    approve();
    final file = File(pagePath(Ids.binderPriv));
    final text = file.readAsStringSync().trimRight();
    final twice = '${text.substring(0, text.length - 1)},"nodes":[]}';
    file.writeAsStringSync(twice);
    for (final op in ['rename_page', 'create_box', 'edit_box']) {
      final out = await call(op, {'page_id': Ids.binderPriv, 'title': 'X', 'box_id': 'n11', 'content': 'x', 'mode': 'append'});
      expect(out.isError, isTrue, reason: op);
      expect(file.readAsStringSync(), twice, reason: op);
    }
  });

  test('a code in a v2 steward box gets the bad-code answer, and the file is unchanged', () async {
    install(version: 2);
    approve();
    final before = File(pagePath(Ids.binderPage)).readAsStringSync();
    final out = await call('create_box', {'page_id': Ids.binderPage, 'content': 'x'});
    expect(out.text, badCodeText);
    expect(File(pagePath(Ids.binderPage)).readAsStringSync(), before);
  });

  test('create_box writes an owned note box, keeping every other byte; edit_box replaces it while it is the steward\'s own', () async {
    install();
    approve();
    final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
    final out = await call('create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'});
    expect(out.isError, isFalse, reason: out.text);
    final boxId = json(out)['box']! as String;
    final after = File(pagePath(Ids.binderPriv)).readAsStringSync();
    expect(after, contains((readPage(before).node('n11')! as BoxRecord).toRaw().text), reason: 'the other box is byte for byte as it was');
    final box = readPage(after).node(boxId)! as BoxRecord;
    final s = BoxSettings.read(settingsOfData((box.data!.decode()! as Map).cast<String, Object?>()))!;
    expect(s.ownerCode, _id);
    final replaced = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'New', 'mode': 'replace'});
    expect(replaced.isError, isFalse, reason: replaced.text);
    expect(readLog(data).map((e) => e.op), containsAll(['steward_create_box', 'steward_edit_box']));
  });

  test('create_box and edit_box keep page and box links, and drop other noted: forms', () async {
    install();
    approve();
    String hrefs(String boxId) {
      final box = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(boxId)! as BoxRecord;
      final found = <String>[];
      void walk(Object? n) {
        if (n is Map) {
          for (final v in n.values) {
            walk(v);
          }
        } else if (n is List) {
          n.forEach(walk);
        } else if (n is String && n.startsWith('noted:')) {
          found.add(n);
        }
      }

      walk(box.data!.decode());
      return found.join(' ');
    }

    final created = await call('create_box', {
      'page_id': Ids.binderPriv,
      'content': 'See [p](noted:page/a000000000000001), [b](noted:box/b000000000000001) and [x](noted:other/a000000000000001)',
    });
    expect(created.isError, isFalse, reason: created.text);
    final boxId = json(created)['box']! as String;
    expect(hrefs(boxId), 'noted:page/a000000000000001 noted:box/b000000000000001');
    final appended = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': boxId,
      'content': '[more](noted:box/b000000000000002)',
      'mode': 'append',
    });
    expect(appended.isError, isFalse, reason: appended.text);
    expect(hrefs(boxId), 'noted:page/a000000000000001 noted:box/b000000000000001 noted:box/b000000000000002');
    final replaced = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': boxId,
      'content': '[only](noted:page/a000000000000002)',
      'mode': 'replace',
    });
    expect(replaced.isError, isFalse, reason: replaced.text);
    expect(hrefs(boxId), 'noted:page/a000000000000002');
  });

  // Class of area-data-integrity-3 2026-12-21, R-5: the user's block in a box
  // the steward may append to, as another tool may write it.
  test('a closed steward append keeps a user block\'s stored bytes', () async {
    const user = r'{ "type": "paragraph", "data": {"delta": [{"insert":"\u0041 my words"}], "n": 12345678901234567890} }';
    install();
    approve();
    final boxId = json(await call('create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'}))['box']! as String;
    final file = File(pagePath(Ids.binderPriv));
    final page = readPage(file.readAsStringSync());
    final box = page.node(boxId)! as BoxRecord;
    final obj = RawObject.parse(box.data!.text);
    final document = RawObject.parse(obj['document']!.text);
    final kids = [for (final k in JsonSpanReader.readArray(document['children']!.text)) k.text, user];
    final data1 = obj.set('document', document.set('children', RawJson.trusted('[${kids.join(',')}]')).toRaw()).toRaw();
    file.writeAsStringSync(writePage(page.replaceNode(box.withContent(data: data1, dataVersion: 1, snapshotText: box.snapshotText, newRev: 'r-user'))));
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'more', 'mode': 'append'});
    expect(out.isError, isFalse, reason: out.text);
    expect(file.readAsStringSync(), contains(user));
  });

  test('a closed inbox entry keeps another entry\'s stored bytes', () async {
    const theirs = r'{ "id": "theirs", "text": "\u0041 note", "type": "finding", "status": "open", "n": 12345678901234567890, "by": {"kind": "user"} }';
    install();
    approve();
    final file = File(pagePath(Ids.binderPage));
    final page = readPage(file.readAsStringSync());
    final box = page.node('inb')! as BoxRecord;
    final data1 = RawObject.parse(box.data!.text).set('entries', const RawJson.trusted('[$theirs]')).toRaw();
    file.writeAsStringSync(writePage(page.replaceNode(box.withContent(data: data1, dataVersion: 1, snapshotText: '', newRev: 'r-user'))));
    final out = await call('add_inbox_entry', {'text': 'Found it', 'type': 'finding'});
    expect(out.isError, isFalse, reason: out.text);
    expect(file.readAsStringSync(), contains(theirs));
  });

  test('a settlement that removed steward.text: a closed append adopts nothing and a later replace is refused, the user\'s text kept (R-1)', () async {
    install();
    approve();
    final boxId = json(await call('create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'}))['box']! as String;
    // Conflict settlement removed the hash; the user typed in the kept note.
    final page = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
    final box = page.node(boxId)! as BoxRecord;
    final d = (box.data!.decode()! as Map).cast<String, Object?>();
    final settings = boxSettingsWith(settingsOfData(d), (s) {
      final st = Map<String, Object?>.from(s['steward']! as Map)..remove('text');
      s['steward'] = st;
    });
    final doc = Map<String, Object?>.from(d['document']! as Map);
    doc['children'] = [
      ...(doc['children']! as List),
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': 'typed by the user'},
          ],
        },
      },
    ];
    final edited = dataWithSettings({...d, 'document': doc}, settings);
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(page.replaceNode(box.withContent(data: RawJson.encode(edited), dataVersion: 1, snapshotText: box.snapshotText, newRev: 'r-settled'))),
    );
    expect((await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'more', 'mode': 'append'})).isError, isFalse);
    final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
    final replaced = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'New', 'mode': 'replace'});
    expect(replaced.isError, isTrue);
    expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before);
    expect(before, contains('typed by the user'));
  });

  test('a closed append after an empty paragraph with indented text keeps the text (storage R-1)', () async {
    install();
    approve();
    final boxId = json(await call('create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'}))['box']! as String;
    // The user adds an empty paragraph and indents a line under it.
    final page = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
    final box = page.node(boxId)! as BoxRecord;
    final d = (box.data!.decode()! as Map).cast<String, Object?>();
    final doc = Map<String, Object?>.from(d['document']! as Map);
    final parent = {
      'type': 'paragraph',
      'data': {'delta': <Object?>[]},
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': 'indented by the user'},
            ],
          },
        },
      ],
    };
    final before = [...(doc['children']! as List), parent];
    doc['children'] = before;
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(page.replaceNode(box.withContent(data: RawJson.encode({...d, 'document': doc}), dataVersion: 1, snapshotText: box.snapshotText, newRev: 'r-indented'))),
    );
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'more', 'mode': 'append'});
    expect(out.isError, isFalse, reason: out.text);
    final after = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(boxId)! as BoxRecord;
    final children = ((after.data!.decode()! as Map)['document']! as Map)['children']! as List;
    expect(jsonEncode(children), jsonEncode([...before, ...markdownToNoteBlocks('more')]));
  });

  test('a closed append after a paragraph that holds only a formula keeps the formula (steward R-9)', () async {
    install();
    approve();
    final boxId = json(await call('create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'}))['box']! as String;
    final page = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
    final box = page.node(boxId)! as BoxRecord;
    final d = (box.data!.decode()! as Map).cast<String, Object?>();
    final doc = Map<String, Object?>.from(d['document']! as Map);
    final formula = {
      'type': 'paragraph',
      'data': {
        'delta': [
          {
            'insert': '',
            'attributes': {'formula': 'x+1'},
          },
        ],
      },
    };
    final before = [...(doc['children']! as List), formula];
    doc['children'] = before;
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(page.replaceNode(box.withContent(data: RawJson.encode({...d, 'document': doc}), dataVersion: 1, snapshotText: box.snapshotText, newRev: 'r-formula'))),
    );
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'more', 'mode': 'append'});
    expect(out.isError, isFalse, reason: out.text);
    final after = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(boxId)! as BoxRecord;
    final children = ((after.data!.decode()! as Map)['document']! as Map)['children']! as List;
    expect(jsonEncode(children), jsonEncode([...before, ...markdownToNoteBlocks('more')]));
  });

  for (final shape in ['children is not a list', 'document is not an object']) {
  test('a closed append to a note whose $shape is refused and the file is unchanged (R-3)', () async {
    install();
    approve();
    final boxId = json(await call('create_box', {'page_id': Ids.binderPriv, 'content': '# Plan'}))['box']! as String;
    final page = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
    final box = page.node(boxId)! as BoxRecord;
    final d = (box.data!.decode()! as Map).cast<String, Object?>();
    final para = {
      'type': 'paragraph',
      'data': {
        'delta': [
          {'insert': 'recover me'},
        ],
      },
    };
    final Object doc = shape.startsWith('children') ? {...(d['document']! as Map), 'children': para} : [para];
    File(pagePath(Ids.binderPriv)).writeAsStringSync(
      writePage(page.replaceNode(box.withContent(data: RawJson.encode({...d, 'document': doc}), dataVersion: 1, snapshotText: 'recover me', newRev: 'r-damaged'))),
    );
    final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
    final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'more', 'mode': 'append'});
    expect(out.isError, isTrue);
    expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before);
    expect(before, contains('recover me'));
  });
  }

  test('edit_box can\'t replace or append to a box it doesn\'t own (B9), nor reach a Guarded page', () async {
    install();
    approve();
    expect((await call('edit_box', {'page_id': Ids.binderPage, 'box_id': 'n10', 'content': 'x', 'mode': 'replace'})).isError, isTrue);
    expect((await call('edit_box', {'page_id': Ids.binderPage, 'box_id': 'n10', 'content': 'x', 'mode': 'append'})).isError, isTrue);
    final before = File(pagePath(Ids.binderGuarded)).readAsStringSync();
    final g = await call('create_box', {'page_id': Ids.binderGuarded, 'content': 'x'});
    expect(g.text, stewardNotReachableText);
    expect(File(pagePath(Ids.binderGuarded)).readAsStringSync(), before);
  });

  test('a sealed encrypted box is refused by edit_box and move_box, the page file byte for byte (0240)', () async {
    install();
    approve();
    final fixture = (jsonDecode(File('test/fixtures/encrypted_box.json').readAsStringSync()) as Map).cast<String, Object?>();
    final sealed = box('sealed', 'noted.encrypted', fixture['data'], const Bounds(40, 700, 360, 120), snapshot: 'Encrypted box');
    // A note-typed box the steward owns whose header says it is encrypted:
    // the ownership check passes (append to an own box is allowed), so only
    // the encrypted check refuses it.
    final plain = box('headed', 'noted.note', stewardNewNoteData('x', code: _id), const Bounds(40, 900, 200, 40));
    final headed = readNode(RawJson.trusted(plain.toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,')), fallbackId: 'headed');
    expect((headed as BoxRecord).noted.containsKey('encrypted'), isTrue);
    final file = File(pagePath(Ids.binderPage));
    file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).insertNode(sealed).insertNode(headed)));
    final before = file.readAsBytesSync();
    for (final id in ['sealed', 'headed']) {
      final edit = await call('edit_box', {'page_id': Ids.binderPage, 'box_id': id, 'content': 'x', 'mode': 'append'});
      final move = await call('move_box', {'page_id': Ids.binderPage, 'box_id': id, 'x': 5, 'y': 5});
      expect(edit.isError, isTrue, reason: '$id: ${edit.text}');
      expect(move.isError, isTrue, reason: '$id: ${move.text}');
    }
    expect(file.readAsBytesSync(), before);
  });

  test('closed writes off in the steward box refuse every write; reads still work', () async {
    install(closedWrites: false);
    approve();
    expect((await call('create_box', {'page_id': Ids.binderPage, 'content': 'x'})).text, stewardClosedOffText);
    expect((await call('list_binder')).isError, isFalse);
  });

  test('closed writes turned on by sync after the approval are pending_approval (B8)', () async {
    install();
    approve(grantedClosedWrites: false);
    final out = await call('create_box', {'page_id': Ids.binderPage, 'content': 'x'});
    expect(out.isError, isTrue);
    expect(readLog(data).last.result, aiMcpResultPendingApproval);
  });

  group('a request for approval that cannot be recorded is busy:', () {
    test('never approved here', () async {
      install();
      File('${data.path}/ai-access.json').writeAsStringSync(jsonEncode({'format': 1, 'codes': <Object?>[]}));
      blockLog(data);
      expect((await call('list_binder')).text, startsWith(askLater));
    });

    test('closed writes turned on since the approval', () async {
      install();
      approve(grantedClosedWrites: false);
      blockLog(data);
      expect((await call('create_box', {'page_id': Ids.binderPage, 'content': 'x'})).text, startsWith(askLater));
    });

    test('closed writes turned on while the write waited for its hold', () async {
      install();
      for (final blocked in [false, true]) {
        approve();
        if (blocked) blockLog(data);
        final t = NotedToolbox(
          data,
          session: 's',
          app: 'Test App',
          greetingTimeout: const Duration(milliseconds: 500),
          responseTimeout: const Duration(seconds: 5),
          beforeClosedHold: (_) async => approve(grantedClosedWrites: false),
        );
        final out = await t.steward('create_box', code: token(_id), args: {'page_id': Ids.binderPage, 'content': 'x'});
        expect(out.isError, isTrue);
        if (blocked) {
          expect(out.text, startsWith(askLater));
        } else {
          // The row is what makes Noted ask, so "it will ask you" is true.
          expect(out.text, approveInNotedFirst);
          expect(readLog(data).last.result, aiMcpResultPendingApproval);
        }
      }
    });
  });

  test('inbox: add, read only its own, file; another code sees none of it', () async {
    install(codes: [code(_id), code(_other)], entries: [
      {'id': 'theirs', 'text': 'B only', 'type': 'finding', 'status': 'open', 'by': {'kind': 'steward', 'code': _other}},
    ]);
    approve();
    final added = await call('add_inbox_entry', {'text': 'Found it', 'type': 'finding'});
    expect(added.isError, isFalse, reason: added.text);
    final entries = json(await call('read_inbox'))['entries']! as List;
    expect(entries.map((e) => (e as Map)['text']), ['Found it']);
    final id = json(added)['entry']! as String;
    final filed = await call('update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': Ids.binderPage});
    expect(filed.isError, isFalse, reason: filed.text);
    expect((await call('update_inbox_entry', {'entry_id': 'theirs', 'status': 'dismissed'})).isError, isTrue);
  });

  test('create_page, rename_page and move_page touch only the page they name; a loosening move is refused', () async {
    install();
    approve();
    final siblings = {for (final id in [Ids.binderPage, Ids.binderGuarded]) id: File(pagePath(id)).readAsStringSync()};
    final created = await call('create_page', {'title': 'Fresh'});
    expect(created.isError, isFalse, reason: created.text);
    final id = json(created)['page']! as String;
    expect(readPage(File(pagePath(id)).readAsStringSync()).meta.title, 'Fresh');
    expect((await call('rename_page', {'page_id': id, 'title': 'Renamed'})).isError, isFalse);
    expect((await call('move_page', {'page_id': id, 'parent_id': Ids.binderPriv})).isError, isFalse);
    final moved = readPage(File(pagePath(id)).readAsStringSync()).meta;
    expect(moved.parentId, Ids.binderPriv);
    expect(moved.title, 'Renamed');
    for (final e in siblings.entries) {
      expect(File(pagePath(e.key)).readAsStringSync(), e.value, reason: 'a sibling is never written (B3)');
    }
    // Back to the top would loosen it (Privileged parent → the Open binder).
    final loosen = await call('move_page', {'page_id': id});
    expect(loosen.isError, isTrue);
    expect(readPage(File(pagePath(id)).readAsStringSync()).meta.parentId, Ids.binderPriv);
  });

  test('two steward boxes in one binder refuse every tool but steward_info', () async {
    install();
    approve();
    final page = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
    final copy = BoxRecord.create(
      id: 'stw2',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 400, 10, 10),
      data: RawJson.encode(StewardBoxData.empty().json),
      snapshotText: '',
      rev: 'r',
    );
    File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(page.insertNode(copy)));
    expect((await call('list_binder')).text, stewardTwoBoxesText);
    expect((await call('steward_info')).isError, isFalse);
  });

  test('an Organize code reads as a binder Reader: reachable pages only', () async {
    install();
    approve();
    final t = toolbox();
    expect((await t.readPage(Ids.binderPriv, code: token(_id))).text, contains('zebra binder privileged'));
    expect((await t.readPage(Ids.binderGuarded, code: token(_id))).text, noSuchPage(Ids.binderGuarded));
    expect((await t.readPage(Ids.privBinderPage, code: token(_id))).text, noSuchPage(Ids.privBinderPage), reason: 'another binder');
  });

  test('a v2 inbox refuses every inbox tool and stays byte for byte', () async {
    install();
    approve();
    final text = File(pagePath(Ids.binderPage)).readAsStringSync();
    final page = readPage(text);
    final inbox = page.node('inb')! as BoxRecord;
    final v2 = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 2,
      bounds: inbox.bounds,
      data: RawJson.encode({'entries': <Object?>[], 'future': true}),
      snapshotText: '',
      rev: 'r2',
    );
    File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(page.replaceNode(v2)));
    final before = File(pagePath(Ids.binderPage)).readAsStringSync();
    for (final op in ['read_inbox', 'add_inbox_entry']) {
      final out = await call(op, {'text': 'x', 'type': 'finding'});
      expect(out.isError, isTrue, reason: op);
    }
    expect(File(pagePath(Ids.binderPage)).readAsStringSync(), before);
  });

  test('two inboxes in one binder: steward_info answers without picking one, the other tools refuse', () async {
    install();
    approve();
    final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
    final copy = BoxRecord.create(
      id: 'inb2',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(640, 200, 300, 100),
      data: RawJson.encode(StewardInboxData.empty().json),
      snapshotText: '',
      rev: 'r-inb2',
    );
    File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(page.insertNode(copy)));
    final info = await call('steward_info');
    expect(info.isError, isFalse, reason: info.text);
    final j = json(info);
    expect(j['inbox'], isNull, reason: 'no arbitrary pick');
    expect(j['problem'], stewardTwoBoxesText);
    // The read the running app grants goes through the same check.
    final granted = await ClosedAccess(data).stewardReadGranted(token(_id), 'steward_info', const {});
    expect(granted, isA<AiLinkStewardDone>(), reason: '$granted');
    expect((granted as AiLinkStewardDone).result['inbox'], isNull);
    expect((await call('read_inbox')).text, stewardTwoBoxesText);
    expect((await call('add_inbox_entry', {'text': 'x', 'type': 'finding'})).text, stewardTwoBoxesText);
  });

  Map<String, Object?> entry(String id, String status, {int size = 0, String text = 'x'}) => {
    'id': id,
    'text': size > 0 ? 'x' * size : text,
    'type': 'finding',
    'status': status,
    'by': {'kind': 'steward', 'code': _id},
  };

  StewardInboxData inboxNow() {
    final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
    return StewardInboxData.decode((page.node('inb')! as BoxRecord).data!.decode());
  }

  test('a steward box of a type its page disallows is never decoded, so its code is not found (bad_code)', () async {
    install();
    approve();
    final decoded = <String>[];
    Object? counting(RawJson r) {
      decoded.add(r.text);
      return r.decode();
    }

    final file = File(pagePath(Ids.binderPage));
    final raw = (readPage(file.readAsStringSync()).node('stw')! as BoxRecord).data!.text;
    Future<AiLinkResponse> info() => ClosedAccess(data, decode: counting).stewardReadGranted(token(_id), 'steward_info', const {});
    expect(await info(), isA<AiLinkStewardDone>());
    expect(decoded, contains(raw), reason: 'allowed here: read');
    decoded.clear();
    final home = readPage(file.readAsStringSync());
    file.writeAsStringSync(writePage(home.withMeta(home.meta.withBoxType(stewardBoxTypeId, false))));
    final r = await info();
    expect((r as AiLinkError).code, AiLinkCode.badCode, reason: 'the code is in a box that is not read, so it is not found');
    expect(decoded, isNot(contains(raw)), reason: 'its data is never decoded');
  });

  test('an inbox on another page honours that page\'s box-type restriction, not the steward page\'s (R-3)', () async {
    install(entries: [entry('e1', 'open')]);
    approve();
    final stewardFile = File(pagePath(Ids.binderPage));
    final home = readPage(stewardFile.readAsStringSync());
    final inbox = home.node('inb')! as BoxRecord;
    stewardFile.writeAsStringSync(writePage(home.removeNode('inb')));
    // The inbox lives on another page, which disallows the inbox type; the
    // steward's page still allows it.
    final away = File(pagePath(Ids.binderPriv));
    final other = readPage(away.readAsStringSync());
    away.writeAsStringSync(writePage(other.insertNode(inbox).withMeta(other.meta.withBoxType(stewardInboxTypeId, false))));
    final stewardBefore = stewardFile.readAsBytesSync();
    final awayBefore = away.readAsBytesSync();
    for (final (op, args) in [
      ('add_inbox_entry', {'text': 'x', 'type': 'finding'}),
      ('update_inbox_entry', {'entry_id': 'e1', 'status': 'dismissed'}),
      ('read_inbox', <String, Object?>{}),
    ]) {
      final out = await call(op, args);
      expect(out.isError, isTrue, reason: '$op: ${out.text}');
    }
    expect(stewardFile.readAsBytesSync(), stewardBefore);
    expect(away.readAsBytesSync(), awayBefore);
  });

  // Discovery 2026-12-22, R-3: the restrictions of a parent refused for a field
  // that is there twice still reach the pages under it.
  group('under a page with a field twice', () {
    const parent = 'a300000000000001';

    // Puts [id] under the refused page, which turns [off] off.
    void under(String id, String off) {
      final p = page(parent, 'Parent', ai: 'open');
      final text = writePage(p.withMeta(p.meta.withBoxType(off, false))).trimRight();
      File(pagePath(parent)).writeAsStringSync('${text.substring(0, text.length - 1)},"nodes":[]}');
      final f = File(pagePath(id));
      final under = readPage(f.readAsStringSync());
      f.writeAsStringSync(writePage(under.withMeta(under.meta.withPlacement(parentId: parent, order: 1))));
    }

    test('that turns steward boxes off: the code is not found', () async {
      install();
      approve();
      under(Ids.binderPage, stewardBoxTypeId);
      expect((await call('steward_info')).text, startsWith('The code or alias is not valid'));
    });

    test('that turns inboxes off: the steward under it is off', () async {
      install();
      approve();
      under(Ids.binderPage, stewardInboxTypeId);
      expect((await call('steward_info')).text, stewardTypeOffText);
    });

    test('that turns inboxes off: an inbox on a page of its own is neither read nor added to', () async {
      install(entries: [entry('e1', 'open')]);
      approve();
      final home = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
      final away = File(pagePath(Ids.binderPriv));
      away.writeAsStringSync(writePage(readPage(away.readAsStringSync()).insertNode(home.node('inb')!)));
      File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(home.removeNode('inb')));
      under(Ids.binderPriv, stewardInboxTypeId);
      final before = away.readAsStringSync();
      for (final (op, args) in [
        ('add_inbox_entry', {'text': 'x', 'type': 'finding'}),
        ('update_inbox_entry', {'entry_id': 'e1', 'status': 'dismissed'}),
        ('read_inbox', <String, Object?>{}),
      ]) {
        expect((await call(op, args)).text, stewardTypeOffText, reason: op);
      }
      expect(away.readAsStringSync(), before);
    });

    test('no page tool reaches a page under it, whatever types it turns off', () async {
      install();
      approve();
      under(Ids.binderPriv, 'noted.note');
      final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
      for (final (op, args) in [
        ('create_box', {'content': 'x'}),
        ('create_ai_box', <String, Object?>{}),
        ('create_flow_box', {'ops': <Object?>[]}),
        ('edit_box', {'box_id': 'n11', 'content': 'x', 'mode': 'append'}),
        ('move_box', {'box_id': 'n11', 'x': 1, 'y': 1}),
        ('set_page_layout', {'layout': 'managed'}),
        ('rollover_box', {'box_id': 'n11', 'archive_page': Ids.binderPage, 'reason': 'x'}),
      ]) {
        final out = await call(op, {'page_id': Ids.binderPriv, ...args});
        expect(out.text, stewardNotReachableText, reason: op);
      }
      expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before);
    });
  });

  test('a page that gets a second byte order mark under the hold is not written (discovery R-9)', () async {
    install();
    approve();
    final file = File(pagePath(Ids.binderPriv));
    const mark = [0xEF, 0xBB, 0xBF];
    final two = [...mark, ...mark, ...file.readAsBytesSync()];
    final out = await toolbox(beforeRead: (_) async => file.writeAsBytesSync(two))
        .steward('create_box', code: token(_id), args: {'page_id': Ids.binderPriv, 'content': 'x'});
    expect(out.isError, isTrue);
    expect(file.readAsBytesSync(), two);
  });

  test('the cap counts open entries only: filed and dismissed entries keep their history and free no space', () async {
    install(entries: [
      entry('done1', 'dismissed', size: stewardInboxMaxBytes ~/ 2),
      entry('done2', 'filed', size: stewardInboxMaxBytes ~/ 2),
      entry('done3', 'dismissed', size: stewardInboxMaxBytes ~/ 2),
    ]);
    approve();
    final out = await call('add_inbox_entry', {'text': 'one more', 'type': 'finding'});
    expect(out.isError, isFalse, reason: out.text);
    expect(inboxNow().entries, hasLength(4), reason: 'the history is kept');
  });

  test('dismissing the open entries frees the inbox for a new one', () async {
    install(entries: [entry('big', 'open', size: stewardInboxMaxBytes - 1000)]);
    approve();
    final refused = await call('add_inbox_entry', {'text': 'y' * 2000, 'type': 'finding'});
    expect(refused.text, stewardInboxFullText);
    final dismissed = await call('update_inbox_entry', {'entry_id': 'big', 'status': 'dismissed'});
    expect(dismissed.isError, isFalse, reason: dismissed.text);
    final added = await call('add_inbox_entry', {'text': 'y' * 2000, 'type': 'finding'});
    expect(added.isError, isFalse, reason: added.text);
    expect(inboxNow().entries.map((e) => e.status), ['dismissed', 'open']);
  });

  test('a merged inbox over the cap still takes status updates', () async {
    install(entries: [
      entry('a', 'open', size: stewardInboxMaxBytes - 100),
      entry('b', 'open', size: stewardInboxMaxBytes - 100),
    ]);
    approve();
    expect((await call('add_inbox_entry', {'text': 'z', 'type': 'finding'})).text, stewardInboxFullText);
    final first = await call('update_inbox_entry', {'entry_id': 'a', 'status': 'dismissed'});
    expect(first.isError, isFalse, reason: first.text);
    final second = await call('update_inbox_entry', {'entry_id': 'b', 'status': 'dismissed'});
    expect(second.isError, isFalse, reason: second.text);
    expect((await call('add_inbox_entry', {'text': 'z', 'type': 'finding'})).isError, isFalse);
  });

  test('a full inbox refuses a new entry', () async {
    install(entries: [
      {'id': 'big', 'text': 'x' * (stewardInboxMaxBytes + 10), 'type': 'finding', 'status': 'open', 'by': {'kind': 'steward', 'code': _id}},
    ]);
    approve();
    final out = await call('add_inbox_entry', {'text': 'one more', 'type': 'finding'});
    expect(out.text, stewardInboxFullText);
  });

  group('races under the hold (B2, B3)', () {
    // A change lands after the re-check and the read of the target, before the
    // publish: the last check must refuse and leave the target as it was.
    String? before0;
    Future<void> raceWrite(
      String op,
      Map<String, Object?> args,
      String target,
      void Function() change, {
      List<(String, String, String)> levels = const [],
    }) async {
      install();
      approve(levels: levels);
      final before = File(pagePath(target)).readAsStringSync();
      var changed = false;
      final out = await toolbox(beforeRead: (_) async {
        if (changed) return;
        changed = true;
        change();
      }).steward(op, code: token(_id), args: args);
      expect(out.isError, isTrue, reason: '$op: ${out.text}');
      final after = File(pagePath(target)).readAsStringSync();
      if (target != Ids.binderPage) expect(readPage(after).meta.title, readPage(before).meta.title);
    }

    void revokeInBox() {
      final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
      final b = page.node('stw')! as BoxRecord;
      final d = StewardBoxData.decode(b.data!.decode()).withRevoked([_id]);
      File(pagePath(Ids.binderPage)).writeAsStringSync(
        writePage(page.replaceNode(b.withContent(data: RawJson.encode(d.json), dataVersion: 1, snapshotText: '', newRev: 'rv'))),
      );
    }

    void guard(String id) {
      final page = readPage(File(pagePath(id)).readAsStringSync());
      File(pagePath(id)).writeAsStringSync(writePage(page.withMeta(page.meta.withAiAccess(AiAccess.guarded))));
    }

    for (final op in ['rename_page', 'create_box']) {
      test('$op: a revocation in the steward box lands mid-write', () async {
        await raceWrite(op, {'page_id': Ids.binderPriv, 'title': 'X', 'content': 'x'}, Ids.binderPriv, revokeInBox);
      });

      test('$op: the page turns Guarded mid-write', () async {
        await raceWrite(op, {'page_id': Ids.binderPriv, 'title': 'X', 'content': 'x'}, Ids.binderPriv, () => guard(Ids.binderPriv));
      });
    }

    test('add_inbox_entry: the inbox gets an unreadable recorded version mid-write (area 2 R-6)', () async {
      final path = pagePath(Ids.binderPage);
      await raceWrite('add_inbox_entry', {'text': 'must not land', 'type': 'finding'}, Ids.binderPage, () => recordNewerVersion(path, 'inb'));
      expect(File(path).readAsStringSync(), allOf(isNot(contains('must not land')), contains(newerRecord)));
    });

    // Note box n11 gives this steward Organize (0244), confirmed here, so only
    // the header can refuse the box tools below.
    void organizeN11() {
      final p = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
      final b = p.node('n11')! as BoxRecord;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final next = dataWithSettings(d, boxSettingsWithStewardLevel(settingsOfData(d), _id, StewardLevel.organize));
      File(pagePath(Ids.binderPriv)).writeAsStringSync(
        writePage(p.replaceNode(b.withContent(data: RawJson.encode(next), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'r-org'))),
      );
    }

    const organized = [(Ids.binderPriv, 'n11', 'organize')];

    test('control: with Organize in n11 and no header change, edit_box and move_box land', () async {
      install();
      organizeN11();
      approve(levels: organized);
      expect((await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'n11', 'content': 'x', 'mode': 'append'})).isError, isFalse);
      expect((await call('move_box', {'page_id': Ids.binderPriv, 'box_id': 'n11', 'x': 10, 'y': 10})).isError, isFalse);
    });

    for (final op in ['edit_box', 'move_box']) {
      for (final late in [false, true]) {
        test('$op: a box with an unreadable recorded version${late ? ', there mid-write' : ''} is refused (area 2 R-6)', () async {
          install();
          organizeN11();
          approve(levels: organized);
          final path = pagePath(Ids.binderPriv);
          if (!late) recordNewerVersion(path, 'n11');
          var recorded = !late;
          final out = await toolbox(beforeRead: (_) async {
            if (recorded) return;
            recorded = true;
            recordNewerVersion(path, 'n11');
          }).steward(op, code: token(_id), args: {'page_id': Ids.binderPriv, 'box_id': 'n11', 'content': 'must not land', 'mode': 'append', 'x': 10, 'y': 10});
          expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.conflict, unreadableVersionText)).text);
          final page = readPage(File(path).readAsStringSync());
          expect(File(path).readAsStringSync(), allOf(isNot(contains('must not land')), contains(newerRecord)));
          expect(page.node('n11')!.bounds!.x, isNot(10));
        });
      }
    }

    // The page's header restricts the note type between the library load and
    // the read: the box tools check the header just read (3j).
    for (final op in ['create_box', 'edit_box', 'move_box']) {
      test('$op: the page header disallows note boxes mid-write', () async {
        organizeN11();
        final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
        await raceWrite(
          op,
          {'page_id': Ids.binderPriv, 'box_id': 'n11', 'content': 'x', 'mode': 'append', 'x': 10, 'y': 10},
          Ids.binderPriv,
          () {
            final p = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
            File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType('noted.note', false))));
            before0 = File(pagePath(Ids.binderPriv)).readAsStringSync();
          },
          levels: organized,
        );
        expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before0, reason: 'the file is as the change left it');
        expect(before0, isNot(before));
      });
    }

  test('a box with non-finite or non-positive bounds is refused as a bad request, the file untouched', () async {
    install();
    organizeN11();
    approve(levels: organized);
    final file = File(pagePath(Ids.binderPriv));
    final before = file.readAsStringSync();
    final bad = <Map<String, Object?>>[
      {'width': 'NaN'},
      {'width': 'Infinity'},
      {'height': double.infinity},
      {'width': -5},
      {'height': 0},
      {'x': 'NaN'},
      {'y': double.negativeInfinity},
    ];
    for (final extra in bad) {
      for (final (op, args) in [
        ('create_box', <String, Object?>{'content': 'x'}),
        ('create_flow_box', <String, Object?>{'ops': <Object?>[]}),
        ('move_box', <String, Object?>{'box_id': 'n11', 'x': 10, 'y': 10}),
      ]) {
        final out = await call(op, {'page_id': Ids.binderPriv, ...args, ...extra});
        expect(out.isError, isTrue, reason: '$op $extra: ${out.text}');
        expect(out.text, contains('finite'), reason: '$op $extra');
        expect(file.readAsStringSync(), before, reason: '$op $extra');
      }
    }
    });

    // The header just read names another parent than the library's: what is
    // above the page now isn't known, so nothing of its boxes is read (0111).
    test('edit_box: the page moved under a page that disallows note boxes mid-write: the box is not decoded', () async {
      const above = 'd000000000000021';
      final off = PageMeta.create(id: above, title: 'Off', order: 9).withAiAccess(AiAccess.open).withBoxType('noted.note', false);
      File(pagePath(above)).writeAsStringSync(writePage(NotedPage.create(off)));
      organizeN11();
      install();
      approve(levels: organized);
      final file = File(pagePath(Ids.binderPriv));
      final raw = (readPage(file.readAsStringSync()).node('n11')! as BoxRecord).data!.text;
      var moved = '';
      final decoded = <String>[];
      final result = await ClosedAccess(
        data,
        decode: (r) {
          if (moved.isNotEmpty) decoded.add(r.text);
          return r.decode();
        },
        beforeRead: (_) async {
          final p = readPage(file.readAsStringSync());
          file.writeAsStringSync(moved = writePage(p.withMeta(p.meta.withPlacement(parentId: above, order: 1))));
        },
      ).steward(token(_id), 'edit_box', {'page_id': Ids.binderPriv, 'box_id': 'n11', 'content': 'x', 'mode': 'append'});
      expect(result.response, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.notWritable));
      expect(decoded, isNot(contains(raw)));
      expect(file.readAsStringSync(), moved);
    });

    // The other way round: moved after its bytes were read, so the last check's
    // library is the newer one. The bytes were judged by the chain they name.
    test('edit_box: the page moved after its bytes were read: not reached by the chain of its new place', () async {
      const above = 'd000000000000022';
      File(pagePath(above)).writeAsStringSync(
        writePage(NotedPage.create(PageMeta.create(id: above, title: 'Open', order: 9).withAiAccess(AiAccess.open))),
      );
      organizeN11();
      install();
      approve(levels: organized);
      final file = File(pagePath(Ids.binderPriv));
      var read = false;
      var moved = '';
      final result = await ClosedAccess(
        data,
        decode: (r) {
          if (read && moved.isEmpty) {
            final p = readPage(file.readAsStringSync());
            file.writeAsStringSync(moved = writePage(p.withMeta(p.meta.withPlacement(parentId: above, order: 1))));
          }
          return r.decode();
        },
        beforeRead: (_) async => read = true,
      ).steward(token(_id), 'edit_box', {'page_id': Ids.binderPriv, 'box_id': 'n11', 'content': 'must not land', 'mode': 'append'});
      expect(moved, isNotEmpty);
      expect(
        result.response,
        isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.noBox).having((e) => e.message, 'message', stewardNotReachableText),
      );
      expect(file.readAsStringSync(), moved);
    });

    test('create_flow_box: the page header disallows flow boxes mid-write (R-6)', () async {
      await raceWrite(
        'create_flow_box',
        {'page_id': Ids.binderPriv, 'ops': <Object?>[]},
        Ids.binderPriv,
        () {
          final p = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
          File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType('noted.flow', false))));
          before0 = File(pagePath(Ids.binderPriv)).readAsStringSync();
        },
        levels: organized,
      );
      expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before0, reason: 'the file is as the change left it');
    });

    test('move_page: the destination\'s chain changes mid-write so the move would loosen', () async {
      // Y (no access of its own) sits under the Privileged page; Z is another
      // Privileged page. Mid-write Z becomes Open, so Y under Z would loosen.
      final y = PageMeta.create(id: 'd000000000000011', parentId: Ids.binderPriv, title: 'Y', order: 9);
      final z = NotedPage.create(PageMeta.create(id: 'd000000000000012', title: 'Z', order: 9)).withMeta(
        PageMeta.create(id: 'd000000000000012', title: 'Z', order: 9).withAiAccess(AiAccess.privileged),
      );
      File(pagePath(y.id)).writeAsStringSync(writePage(NotedPage.create(y)));
      File(pagePath(z.id)).writeAsStringSync(writePage(z));
      await raceWrite('move_page', {'page_id': y.id, 'parent_id': z.id}, y.id, () {
        final p = readPage(File(pagePath(z.id)).readAsStringSync());
        File(pagePath(z.id)).writeAsStringSync(writePage(p.withMeta(p.meta.withAiAccess(AiAccess.open))));
      });
      expect(readPage(File(pagePath(y.id)).readAsStringSync()).meta.parentId, Ids.binderPriv);
    });
  });

  test('a top-level create_page in a Guarded binder is refused (B6)', () async {
    install();
    approve();
    final b = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).withAiAccess(AiAccess.guarded);
    File('$trips/$binderFileName').writeAsStringSync(b.write());
    final pages = Directory(trips).listSync().length;
    final out = await call('create_page', {'title': 'Top'});
    expect(out.isError, isTrue);
    expect(Directory(trips).listSync().length, pages);
  });

  test('add_inbox_entry can\'t make a delete request (B4)', () async {
    install();
    approve();
    final out = await call('add_inbox_entry', {'text': 'remove', 'type': 'delete_request'});
    expect(out.isError, isTrue);
  });

  group('AI boxes (run 2026-12-07-02)', () {
    const aiArgs = {'page_id': Ids.binderPriv, 'type': 'ai'};

    // Every file under [dir] with its bytes.
    Map<String, List<int>> snapshot(Directory dir) => {
      for (final e in dir.listSync(recursive: true).whereType<File>()) e.path: e.readAsBytesSync(),
    };

    BoxRecord aiBoxOf(String page, String id) => readPage(File(pagePath(page)).readAsStringSync()).node(id)! as BoxRecord;

    test('create_box type ai writes an empty AI box the code owns, other bytes as they were', () async {
      install();
      approve();
      final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
      final out = await call('create_box', aiArgs);
      expect(out.isError, isFalse, reason: out.text);
      final boxId = json(out)['box']! as String;
      final after = File(pagePath(Ids.binderPriv)).readAsStringSync();
      expect(after, contains((readPage(before).node('n11')! as BoxRecord).toRaw().text), reason: 'the other box is byte for byte as it was');
      final box = aiBoxOf(Ids.binderPriv, boxId);
      expect(box.typeId, aiBoxTypeId);
      expect(box.dataVersion, 1);
      expect(box.snapshotText, '');
      expect(box.bounds.width, 360);
      expect(box.bounds.height, 160);
      final stored = (box.data!.decode()! as Map).cast<String, Object?>();
      expect(stored, stewardNewAiData(_id, stewardId: 'stw'), reason: 'one empty paragraph, the steward as owner with the creating code, no legacy owner, no steward.text');
      expect(readLog(data).map((e) => e.op), contains('steward_create_ai_box'));
    });

    test('it takes x, y, width and height', () async {
      install();
      approve();
      final out = await call('create_box', {...aiArgs, 'x': 10, 'y': 20, 'width': 500, 'height': 200});
      final box = aiBoxOf(Ids.binderPriv, json(out)['box']! as String);
      expect((box.bounds.x, box.bounds.y, box.bounds.width, box.bounds.height), (10, 20, 500, 200));
    });

    test('content, ops and view are refused: an AI box starts empty', () async {
      install();
      approve();
      final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
      for (final extra in <Map<String, Object?>>[
        {'content': 'x'},
        {'ops': <Object?>[]},
        {'view': 'roadmap'},
      ]) {
        final out = await call('create_box', {...aiArgs, ...extra});
        expect(out.isError, isTrue);
        expect(out.text, stewardAiStartsEmptyText, reason: '$extra');
      }
      expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before);
    });

    test('a type the page disallows is not_writable, the file untouched', () async {
      install();
      approve();
      final p = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
      File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
      final before = File(pagePath(Ids.binderPriv)).readAsBytesSync();
      final out = await call('create_box', aiArgs);
      expect(out.isError, isTrue);
      expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.notWritable)).text);
      expect(File(pagePath(Ids.binderPriv)).readAsBytesSync(), before);
    });

    test('a page of a locked binder is no_box, and it stays as it was', () async {
      install();
      approve();
      final locked = File('${root.path}/Vault/${Ids.locked}.canvas');
      final before = locked.readAsBytesSync();
      final out = await call('create_box', {...aiArgs, 'page_id': Ids.locked});
      expect(out.isError, isTrue);
      expect(out.text, stewardNotReachableText);
      expect(locked.readAsBytesSync(), before);
    });

    test('a conflicted steward box is refused', () async {
      install();
      approve();
      final steward = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
      final b = steward.node('stw')! as BoxRecord;
      File(pagePath(Ids.binderPage)).writeAsStringSync(
        writePage(steward.replaceNode(b.withConflict(BoxConflict.other(node: b.toRaw(), at: 2, device: 'PC-B')))),
      );
      final before = File(pagePath(Ids.binderPriv)).readAsBytesSync();
      final out = await call('create_box', aiArgs);
      expect(out.isError, isTrue, reason: out.text);
      expect(File(pagePath(Ids.binderPriv)).readAsBytesSync(), before);
    });

    for (final id in ['stw', 'inb']) {
      test('an unreadable recorded version on box $id refuses the steward\'s writes (area 2 R-6)', () async {
        install();
        approve();
        recordNewerVersion(pagePath(Ids.binderPage), id);
        final before = File(pagePath(Ids.binderPage)).readAsBytesSync();
        final out = await call('add_inbox_entry', {'text': 'x', 'type': 'finding'});
        expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.conflict, unreadableVersionText)).text);
        expect(File(pagePath(Ids.binderPage)).readAsBytesSync(), before);
      });
    }

    test('edit_box on a steward-made AI box is not_writable on the wire, the file untouched', () async {
      install();
      approve();
      final boxId = json(await call('create_box', aiArgs))['box']! as String;
      final before = File(pagePath(Ids.binderPriv)).readAsBytesSync();
      for (final mode in ['append', 'replace']) {
        final out = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'content': 'x', 'mode': mode});
        expect(out.isError, isTrue);
        expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.notWritable)).text, reason: mode);
      }
      expect(File(pagePath(Ids.binderPriv)).readAsBytesSync(), before);
    });

    test('the owner may move and resize its AI box (Organize), and steward_info lists it with type "ai"', () async {
      install();
      approve();
      final boxId = json(await call('create_box', aiArgs))['box']! as String;
      final moved = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': boxId, 'x': 5, 'y': 6, 'width': 300});
      expect(moved.isError, isFalse, reason: moved.text);
      expect(aiBoxOf(Ids.binderPriv, boxId).bounds.x, 5);
      final info = json(await call('steward_info'));
      final listed = [
        for (final b in info['boxes']! as List)
          if ((b as Map)['box'] == boxId) b,
      ];
      expect(listed, [
        {'page': Ids.binderPriv, 'box': boxId, 'type': 'ai', 'level': 'organize', 'owned': true, 'revision': matches(RegExp(r'^[0-9a-f]{16}$'))},
      ]);
    });

    test('steward_info does not list an AI box on a page that disallows the type', () async {
      install();
      approve();
      final boxId = json(await call('create_box', aiArgs))['box']! as String;
      Future<List<Object?>> ids() async => [for (final b in json(await call('steward_info'))['boxes']! as List) (b as Map)['box']];
      expect(await ids(), contains(boxId));
      final file = File(pagePath(Ids.binderPriv));
      final p = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
      expect(await ids(), isNot(contains(boxId)), reason: 'the page header disallows it');
    });

    test('steward_info does not list an AI box another code owns', () async {
      install();
      approve();
      final other = aiBoxData('theirs');
      final stored = {...other, 'settings': stewardNewAiData(_other)['settings']};
      final file = File(pagePath(Ids.binderPriv));
      file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).insertNode(box('theirs', aiBoxTypeId, stored, const Bounds(40, 800, 300, 100)))));
      final info = json(await call('steward_info'));
      expect([for (final b in info['boxes']! as List) (b as Map)['box']], isNot(contains('theirs')));
    });

    // Part C (run 2026-12-07-03): Read, a stored write and a box another code
    // owns, on the closed path.
    group('steward level on an AI box (part C)', () {
      // An AI box on the binder's Open page with [settings] as stored.
      void put(String id, Map<String, Object?> settings) {
        final file = File(pagePath(Ids.binderPriv));
        final data = {...stewardNewAiData(_id), boxSettingsKey: settings};
        file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).insertNode(box(id, aiBoxTypeId, data, const Bounds(40, 800, 300, 100)))));
      }

      Map<String, Object?> owned(Map<String, Object?> access) => {
        'v': boxSettingsVersion,
        'owner': {'kind': 'steward', 'code': _id},
        'steward': {'access': access},
      };

      Future<List<Object?>> listed() async => [for (final b in json(await call('steward_info'))['boxes']! as List) (b as Map)['box']];

      test('a stored read on an owned box: move_box is not_permitted and it is not listed', () async {
        install();
        approve();
        put('mineAi', owned({_id: 'read'}));
        final out = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': 'mineAi', 'x': 5, 'y': 6});
        expect(out.isError, isTrue);
        expect(out.text, contains('needs Organize'));
        expect(await listed(), isNot(contains('mineAi')));
      });

      test('a stored write on an owned box reads as Read: not listed, move_box not_permitted, edit_box not_writable', () async {
        install();
        approve(levels: [(Ids.binderPriv, 'mineAi', 'write')]);
        put('mineAi', owned({_id: 'write'}));
        expect(await listed(), isNot(contains('mineAi')));
        final move = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': 'mineAi', 'x': 5, 'y': 6});
        expect(move.text, allOf(contains('needs Organize'), isNot(contains('Read'))));
        final edit = await call('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'mineAi', 'content': 'x', 'mode': 'append'});
        expect(edit.text, linkErrorOutput(AiLinkError(AiLinkCode.notWritable)).text);
      });

      test('a stored organize on an AI box another code owns reads as Read, even when confirmed here', () async {
        install();
        approve(levels: [(Ids.binderPriv, 'theirs', 'organize')]);
        put('theirs', {
          'v': boxSettingsVersion,
          'owner': {'kind': 'steward', 'code': _other},
          'steward': {
            'access': {_id: 'organize'},
          },
        });
        final out = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': 'theirs', 'x': 5, 'y': 6});
        expect(out.isError, isTrue);
        expect(out.text, allOf(contains('needs Organize'), isNot(contains('Read'))));
        expect(await listed(), isNot(contains('theirs')));
      });

      test('an owned box with the access entry gone is Organize again and moves', () async {
        install();
        approve();
        put('mineAi', owned({}));
        final out = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': 'mineAi', 'x': 5, 'y': 6});
        expect(out.isError, isFalse, reason: out.text);
        expect(await listed(), contains('mineAi'));
      });
    });

    test('request_writer_code with Noted closed: "needs Noted running", nothing read, logged or written', () async {
      install();
      approve();
      final boxId = json(await call('create_box', aiArgs))['box']! as String;
      final logBefore = readLog(data).length;
      final before = snapshot(root);
      final out = await call('request_writer_code', {
        'page_id': Ids.binderPriv,
        'box_id': boxId,
        'label': 'Writer',
        'permission': 'append',
        'closed_writes': false,
      });
      expect(out.isError, isTrue);
      expect(out.text, stewardCodesNeedRunningText);
      expect(readLog(data).length, logBefore, reason: 'no log line');
      final after = snapshot(root);
      expect(after.keys.toSet(), before.keys.toSet());
      for (final k in before.keys) {
        expect(after[k], before[k], reason: k);
      }
    });
  });
  group('managed layout', () {
    // Makes the binder's Open page managed, with a pinned box beside the others.
    void manage() {
      final p = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
      File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(p.withMeta(p.meta.withManaged(true))));
    }

    test('two closed creates: A then B below it, every other node byte for byte, no reflow needed', () async {
      install();
      approve();
      manage();
      final before = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
      final a = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'one\ntwo\nthree'});
      expect(a.isError, isFalse, reason: a.text);
      final b = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'second', 'area': 'main'});
      expect(b.isError, isFalse, reason: b.text);
      final after = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
      for (final n in before.nodes) {
        expect(after.node(n.id)!.toRaw(), n.toRaw(), reason: 'node ${n.id} is as it was');
      }
      final ba = after.node(json(a)['box']! as String)! as BoxRecord;
      final bb = after.node(json(b)['box']! as String)! as BoxRecord;
      expect(ba.layout!.area, LayoutArea.main);
      expect(ba.layout!.estimated, isTrue, reason: 'a closed write cannot measure the note');
      expect(bb.layout!.estimated, isTrue);
      expect(ba.bounds.x, 0);
      expect(ba.bounds.width, 760);
      expect(ba.bounds.y % 8, 0);
      expect(bb.bounds.y, greaterThanOrEqualTo(ba.bounds.bottom + 24), reason: 'B sits below A');
      expect(compareOrderKeys(ba.layout!.order, bb.layout!.order), lessThan(0));
      final side = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'side', 'area': 'side'});
      final bs = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(json(side)['box']! as String)! as BoxRecord;
      expect(bs.bounds.x, 784);
      expect(bs.bounds.width, 368);
    });

    test('a freeform page keeps today\'s placement and no layout', () async {
      install();
      approve();
      final a = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'x'});
      final box = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(json(a)['box']! as String)! as BoxRecord;
      expect(box.rawLayout, isNull);
    });

    test('a bad area is a bad request and writes nothing', () async {
      install();
      approve();
      manage();
      final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
      final out = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'x', 'area': 'middle'});
      expect(out.isError, isTrue);
      expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before);
    });

    test('an area-only move_box (no x, y) keeps the order and changes the area', () async {
      install();
      approve();
      manage();
      final a = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'one'});
      final id = json(a)['box']! as String;
      final before = (readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(id)! as BoxRecord);
      final out = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': id, 'area': 'side'});
      expect(out.isError, isFalse, reason: out.text);
      final after = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync()).node(id)! as BoxRecord;
      expect(after.layout!.area, LayoutArea.side);
      expect(after.layout!.order, before.layout!.order);
      expect(after.bounds.x, 784);
    });

    test('move_box on a layout box sets area and order, keeps the layout, mints a rev and moves nothing else', () async {
      install();
      approve();
      manage();
      final a = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'one'});
      final b = await call('create_box', {'page_id': Ids.binderPriv, 'content': 'two'});
      final idA = json(a)['box']! as String, idB = json(b)['box']! as String;
      final before = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
      final oldB = before.node(idB)! as BoxRecord;
      final out = await call('move_box', {'page_id': Ids.binderPriv, 'box_id': idB, 'area': 'side', 'y': 0});
      expect(out.isError, isFalse, reason: out.text);
      final after = readPage(File(pagePath(Ids.binderPriv)).readAsStringSync());
      final moved = after.node(idB)! as BoxRecord;
      expect(moved.layout!.area, LayoutArea.side);
      expect(compareOrderKeys(moved.layout!.order, (before.node(idA)! as BoxRecord).layout!.order), lessThan(0),
          reason: 'the y hint puts it first in the flow');
      expect(moved.rev, isNot(oldB.rev));
      expect(moved.baseRev, oldB.rev);
      expect(moved.bounds.x, 784);
      for (final n in before.nodes) {
        if (n.id == idB) continue;
        expect(after.node(n.id)!.toRaw(), n.toRaw(), reason: 'node ${n.id} is as it was');
      }
    });
  });
}
