// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, idWriter, token, writeStore;
import 'fixture.dart';

// Lane mcp-code-read: the server reads the code block (`noted.code`) and the
// text file box (`noted.textfile`) through a separate read table, and writes
// neither. The closed-write pins cover the Plan box (`noted.plan`), the
// Map box (`noted.map`) and the Sheet box (`noted.sheet`) too. Groups are named
// "new behaviour" (fails without the change) or "regression pin" (passes
// without it, by design).

const _open = 'f0000000000000c1';
const _priv = 'f0000000000000c2';
const _guarded = 'f0000000000000c3';
const _vault = 'f0000000000000c4';
const _stewardId = '3200000000000001';
const _codeMark = 'CODE-DATA-MARK';
const _tfMark = 'TF-DATA-MARK';
const _noteMark = 'NOTE-DATA-MARK';
const _draftMark = 'DRAFTWORD';
const _planMark = 'PLAN-DATA-MARK';
const _mapMark = 'MAP-DATA-MARK';
const _sheetMark = 'SHEET-DATA-MARK';

const _at = Bounds(0, 0, 100, 40);

Map<String, Object?> codeData([String text = 'print($_codeMark);']) => {'language': 'dart', 'text': text};

Map<String, Object?> tfData({String preview = _tfMark, String? draft, String? draftBy, int size = 12, String name = 'notes.txt'}) => {
  'file': {'name': name, 'size': size, 'hash': 'LEAK-HASH', 'file': 'LEAK-FILE.txt', 'data': 'TEVBSy1EQVRB'},
  'preview': preview,
  'draft': ?draft,
  'draftBy': ?draftBy,
};

BoxRecord boxV(String id, String type, Object? d, {int v = 1, Bounds at = _at}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: v,
  bounds: at,
  data: RawJson.encode(d),
  snapshotText: '',
  rev: 'r',
);

void main() {
  late Directory root;
  late Directory data;
  late List<String> decoded;

  Object? counting(RawJson r) {
    decoded.add(r.text);
    return r.decode();
  }

  bool decodedAny(String s) => decoded.any((t) => t.contains(s));

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_code_read');
    data = writeFixture(root);
    decoded = [];
  });
  tearDown(() => root.deleteSync(recursive: true));

  String pagesPath(String id) => '${data.path}/pages/$id.canvas';

  void put(String id, List<CanvasNode> nodes, {String ai = 'open', Iterable<String> off = const [], String? dir}) {
    var p = page(id, 'Code page', ai: ai, nodes: nodes);
    var meta = p.meta;
    for (final t in off) {
      meta = meta.withBoxType(t, false);
    }
    p = p.withMeta(meta);
    File(dir == null ? pagesPath(id) : '$dir/$id.canvas').writeAsStringSync(writePage(p));
  }

  List<CanvasNode> standard() => [
    boxV('code1', 'noted.code', codeData()),
    boxV('tf1', 'noted.textfile', tfData(draft: 'edited $_draftMark', draftBy: 'LEAK-DEVICE')),
    boxV('tf2', 'noted.textfile', tfData(preview: 'plain preview')),
  ];

  Future<NotedTools> tools({Set<String> granted = const {}, bool openPages = true}) async =>
      NotedTools(await NotedLibrary.load(data), granted: granted, openPages: openPages, decode: counting);

  group('new behaviour: rendering', () {
    test('read_page, read_box and search show both types, with no revision', () async {
      put(_open, standard());
      final t = await tools();
      final out = t.readPage(_open).text;
      expect(out, contains('**code** · box `code1`'));
      expect(out, contains('```dart\nprint($_codeMark);\n```'));
      expect(out, contains('**text file** · box `tf1`'));
      expect(out, contains('[text file: notes.txt]\nUnsaved changes, not yet saved to the file:\n```\nedited $_draftMark\n```'));
      expect(out, contains('[text file: notes.txt]\n```\nplain preview\n```'));
      expect(out, isNot(contains('revision:')));
      for (final id in ['code1', 'tf1', 'tf2']) {
        final b = t.readBox(id, pageId: _open);
        expect(b.isError, isFalse);
        expect(b.text, isNot(contains('revision:')), reason: id);
      }
      expect(t.readBox('code1').text, contains(_codeMark));
      expect(t.search(_codeMark).text, contains('box code1'));
      expect(t.search(_draftMark).text, contains('box tf1'));
      expect(t.search('plain preview').text, contains('box tf2'));
    });

    test('search finds a text file by its name with Markdown punctuation; reads keep the escaping', () async {
      put(_open, [boxV('tfn', 'noted.textfile', tfData(name: 'R&D (1).txt', preview: 'zzz'))]);
      final t = await tools();
      expect(t.search('R&D').text, contains('box tfn'));
      expect(t.search('"(1).txt"').text, contains('box tfn'));
      expect(t.readBox('tfn').text, contains(r'[text file: R\&D \(1\).txt]'));
    });

    test('a curator seal reads as sealed: true, text shown', () async {
      final sealed = boxV('code1', 'noted.code', codeData()).withSeal(BoxSeal(rev: 'r', at: 1, by: 'steward', from: 0, to: 86400000));
      put(_open, [sealed]);
      final out = (await tools()).readBox('code1').text;
      expect(out, contains('sealed: true'));
      expect(out, contains(_codeMark));
    });
  });

  group('new behaviour: placeholders', () {
    test('regression pin: version 2 is unsupported and never decoded', () async {
      put(_open, [
        boxV('c2', 'noted.code', codeData(), v: 2),
        boxV('t2', 'noted.textfile', tfData(), v: 2),
      ]);
      final t = await tools();
      for (final id in ['c2', 't2']) {
        final out = t.readBox(id).text;
        expect(out, contains('**unsupported** · box `$id`'));
        expect(out, contains('[unsupported box]'));
      }
      expect(t.readPage(_open).text, isNot(contains(_codeMark)));
      expect(t.search(_codeMark).text, isNot(contains(_open)));
      expect(decoded.where((d) => d.contains(_codeMark) || d.contains(_tfMark)), isEmpty);
    });

    test('an unknown key reads as [unsupported box] under the type line', () async {
      put(_open, [
        boxV('c1', 'noted.code', {...codeData(), 'extra': 1}),
        boxV('t1', 'noted.textfile', {...tfData(), 'extra': 1}),
      ]);
      final t = await tools();
      expect(t.readBox('c1').text, contains('**code** · box `c1`'));
      expect(t.readBox('c1').text, contains('[unsupported box]'));
      expect(t.readBox('t1').text, contains('**text file** · box `t1`'));
      expect(t.readBox('t1').text, contains('[unsupported box]'));
      expect(t.readPage(_open).text, isNot(contains(_codeMark)));
    });

    test('regression pin: an encrypted header is [encrypted box] and never decoded', () async {
      CanvasNode enc(String id, String type, Object? d) {
        final raw = boxV(id, type, d).toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,');
        return readNode(RawJson.trusted(raw), fallbackId: id);
      }

      put(_open, [enc('ec', 'noted.code', codeData()), enc('et', 'noted.textfile', tfData())]);
      final t = await tools();
      for (final id in ['ec', 'et']) {
        final out = t.readBox(id).text;
        expect(out, contains('**encrypted** · box `$id`'));
        expect(out, contains('[encrypted box]'));
      }
      expect(t.search(_codeMark).text, isNot(contains(_open)));
      expect(decoded.where((d) => d.contains(_codeMark) || d.contains(_tfMark)), isEmpty);
    });
  });

  group('new behaviour: leaks', () {
    test('base64, hash, assets file name and draftBy never leave, the text does', () async {
      put(_open, standard());
      final t = await tools();
      final outs = [
        t.listPages().text,
        t.readPage(_open).text,
        t.readBox('tf1').text,
        t.readBox('tf2').text,
        t.search('notes').text,
        t.search(_draftMark).text,
        t.search('preview').text,
      ];
      final tb = NotedToolbox(
        data,
        session: 's',
        app: 'Test App',
        greetingTimeout: const Duration(milliseconds: 500),
        responseTimeout: const Duration(seconds: 5),
        boxDecode: counting,
      );
      outs
        ..add((await tb.readPage(_open)).text)
        ..add((await tb.readBox('tf1', pageId: _open)).text)
        ..add((await tb.search(_draftMark)).text);
      final all = outs.join('\n');
      for (final s in ['TEVBSy1EQVRB', 'LEAK-HASH', 'LEAK-FILE', 'LEAK-DEVICE', 'draftBy']) {
        expect(all, isNot(contains(s)), reason: s);
      }
      expect(outs[1], contains(_draftMark));
      expect(outs[1], contains('plain preview'));
      expect(outs[outs.length - 1], contains(_open));
    });
  });

  group('new behaviour: access', () {
    String text(NotedTools t, String page) => t.readPage(page).text;

    test('Privileged: invisible without a grant, shown with one', () async {
      put(_open, standard());
      put(_priv, standard(), ai: 'privileged');
      expect(text(await tools(), _open), contains(_codeMark), reason: 'Open control');
      expect(text(await tools(), _priv), noSuchPage(_priv));
      expect(text(await tools(granted: {_priv}), _priv), contains(_codeMark));
    });

    test('Guarded is never read, even granted', () async {
      put(_open, standard());
      put(_guarded, standard(), ai: 'guarded');
      expect(text(await tools(), _open), contains(_codeMark), reason: 'Open control');
      expect(text(await tools(granted: {_guarded}), _guarded), noSuchPage(_guarded));
    });

    test('a locked binder is never read', () async {
      put(_open, standard());
      put(_vault, standard(), dir: '${root.path}/Vault');
      final t = await tools(granted: {_vault});
      expect(text(t, _open), contains(_codeMark), reason: 'Open control');
      expect(text(t, _vault), noSuchPage(_vault));
      expect(t.search(_codeMark).text, isNot(contains(_vault)));
    });

    test('a box code sees only its AI box', () async {
      put(_open, [...standard(), boxV('ai1', aiBoxTypeId, aiBoxData('okapi ai'))]);
      expect((await tools()).readBox('code1').text, contains(_codeMark), reason: 'Open control');
      final t = await tools(openPages: false);
      expect(t.readBox('code1').text, noSuchBox('code1'));
      for (final id in ['code1', 'tf1']) {
        expect(t.readGrantedBox(AiLinkBoxGrant(page: _open, box: id)).text, noSuchBox(id));
      }
      expect(t.readGrantedBox(const AiLinkBoxGrant(page: _open, box: 'ai1')).text, contains('okapi ai'));
    });

    test('a type the page disallows is still read (0111)', () async {
      put(_open, standard(), off: ['noted.code', 'noted.textfile']);
      final t = await tools();
      expect(t.library.page(_open)!.disallowed, containsAll(['noted.code', 'noted.textfile']));
      final out = text(t, _open);
      expect(out, contains(_codeMark));
      expect(out, contains('plain preview'));
    });
  });

  group('regression pin: conflictVersions', () {
    test('a code box with a conflict gives null and is not decoded; a note control does decode', () async {
      final other = boxV('cc', 'noted.code', codeData('theirs $_codeMark'));
      final mine = boxV('cc', 'noted.code', codeData('mine $_codeMark')).withConflict(BoxConflict.other(node: other.toRaw(), at: 5, device: 'PC-B'));
      final noteOther = boxV('nn', 'noted.note', simpleNote('theirs $_noteMark'));
      final note = boxV('nn', 'noted.note', simpleNote('mine $_noteMark')).withConflict(BoxConflict.other(node: noteOther.toRaw(), at: 5, device: 'PC-B'));
      put(_open, [mine, note]);
      final t = await tools();
      expect(t.conflictVersions(_open, 'cc'), isNull);
      expect(decodedAny(_codeMark), isFalse);
      expect(t.conflictVersions(_open, 'nn'), isNotNull, reason: 'control');
      expect(decodedAny(_noteMark), isTrue);
    });
  });

  group('regression pin: closed writes refuse every read-only type and the sheet', () {
    late String trips;
    late String binderId;
    const live = Ids.binderPage;
    const archive = Ids.binderPriv;

    String tripsPath(String id) => '$trips/$id.canvas';
    NotedPage load(String id) => readPage(File(tripsPath(id)).readAsStringSync());
    void save(String id, NotedPage p) => File(tripsPath(id)).writeAsStringSync(writePage(p));

    NotedToolbox toolbox() => NotedToolbox(
      data,
      session: 's',
      app: 'Test App',
      greetingTimeout: const Duration(milliseconds: 500),
      responseTimeout: const Duration(seconds: 5),
      boxDecode: counting,
    );

    Future<ToolOutput> call(String op, [Map<String, Object?> args = const {}]) => toolbox().steward(op, code: token(_stewardId), args: args);

    const ids = ['code1', 'tf1', 'plan1', 'map1', 'sheet1'];
    void noneDecoded(String why) {
      for (final mark in [_codeMark, _tfMark, 'LEAK-HASH', _planMark, _mapMark, _sheetMark]) {
        expect(decodedAny(mark), isFalse, reason: '$why $mark');
      }
    }

    List<CanvasNode> held() => [
      boxV('code1', 'noted.code', codeData(), at: const Bounds(0, 300, 200, 100)),
      boxV('tf1', 'noted.textfile', tfData(draft: 'd', draftBy: 'DEV'), at: const Bounds(0, 420, 200, 100)),
      boxV('plan1', 'noted.plan', {'v': 1, 'x': _planMark}, at: const Bounds(0, 720, 200, 100)),
      boxV('map1', 'noted.map', {'units': 'metric', 'x': _mapMark}, at: const Bounds(0, 960, 200, 100)),
      boxV('sheet1', 'noted.sheet', {'sheets': <Object?>[], 'x': _sheetMark}, at: const Bounds(0, 840, 200, 100)),
    ];

    setUp(() {
      trips = '${root.path}/Trips';
      binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
      final steward = BoxRecord.create(
        id: 'stw',
        typeId: stewardBoxTypeId,
        dataVersion: 1,
        bounds: const Bounds(0, 200, 300, 100),
        data: RawJson.encode(
          StewardBoxData.empty()
              .withClosedWrites(true)
              .withCode(
                StewardCode.entry(
                  id: _stewardId,
                  label: 'Steward',
                  hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
                  created: DateTime.utc(2026, 1, 1),
                  binder: binderId,
                  box: 'stw',
                ),
              )
              .json,
        ),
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
      var p = load(live).insertNode(steward).insertNode(inbox);
      for (final n in [...held(), boxV('ctl', 'noted.note', simpleNote('control $_noteMark'), at: const Bounds(0, 600, 200, 100))]) {
        p = p.insertNode(n);
      }
      save(live, p);
      File('${data.path}/ai-access.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'codes': <Object?>[],
          'stewardApprovals': [
            {
              'code': _stewardId,
              'binder': binderId,
              'box': 'stw',
              'approved': '2026-01-02T00:00:00.000Z',
              'grantedUnder': {'closedWrites': true},
              'autoCommitConfirmed': <Object?>[],
              'levelsConfirmed': <Object?>[],
            },
          ],
        }),
      );
    });

    // Runs [op] against each of the boxes: refused, page bytes unchanged, no
    // data decoded.
    Future<void> refused(String op, Map<String, Object?> Function(String id) args, {String? text}) async {
      for (final id in ids) {
        final before = File(tripsPath(live)).readAsBytesSync();
        final out = await call(op, args(id));
        expect(out.isError, isTrue, reason: '$op $id: ${out.text}');
        if (text != null) expect(out.text, contains(text), reason: '$op $id');
        expect(File(tripsPath(live)).readAsBytesSync(), before, reason: '$op $id');
      }
      noneDecoded(op);
    }

    const notWritable = 'This box does not take writes from an AI right now';

    test('edit_box', () async {
      await refused('edit_box', (id) => {'page_id': live, 'box_id': id, 'content': 'x', 'mode': 'append'}, text: notWritable);
      await refused('edit_box', (id) => {'page_id': live, 'box_id': id, 'content': 'x', 'mode': 'replace'}, text: notWritable);
    });

    test('edit_flow_box, with and without a propose op', () async {
      await refused('edit_flow_box', (id) => {'page_id': live, 'box_id': id, 'ops': <Object?>[]}, text: notWritable);
      await refused(
        'edit_flow_box',
        (id) => {
          'page_id': live,
          'box_id': id,
          'ops': [
            {'op': 'propose'},
          ],
        },
        text: stewardProposeClosedText,
      );
    });

    test('move_box: refused, and a note control is decoded (the counter works)', () async {
      await refused('move_box', (id) => {'page_id': live, 'box_id': id, 'x': 5, 'y': 5}, text: notWritable);
      await call('move_box', {'page_id': live, 'box_id': 'ctl', 'x': 5, 'y': 5});
      expect(decodedAny(_noteMark), isTrue, reason: 'control');
    });

    test('set_box_label: refused, and a note control is decoded', () async {
      await refused('set_box_label', (id) => {'page_id': live, 'box_id': id, 'label': 'digest'}, text: notWritable);
      await call('set_box_label', {'page_id': live, 'box_id': 'ctl', 'label': 'digest'});
      expect(decodedAny(_noteMark), isTrue, reason: 'control');
    });

    test('rollover_box', () async {
      await refused(
        'rollover_box',
        (id) => {'page_id': live, 'box_id': id, 'reason': 'r', 'archive_page': archive},
        text: 'Only note and AI boxes can be rolled over.',
      );
      final types = {for (final h in held()) (h as BoxRecord).typeId};
      expect(load(archive).nodes.whereType<BoxRecord>().where((b) => types.contains(b.typeId)), isEmpty);
    });

    test('create_box with a read-only type writes nothing', () async {
      final before = File(tripsPath(live)).readAsBytesSync();
      for (final type in ['code', 'textfile', 'plan', 'map', 'sheet']) {
        final out = await call('create_box', {'page_id': live, 'type': type, 'content': 'x'});
        expect(out.isError, isTrue, reason: type);
        expect(out.text, contains('type must be'));
      }
      expect(File(tripsPath(live)).readAsBytesSync(), before);
    });

    test('request_delete files an inbox entry; the boxes are unchanged', () async {
      for (final id in ids) {
        final before = load(live);
        final out = await call('request_delete', {'page_id': live, 'box_id': id, 'reason': 'tidy'});
        expect(out.isError, isFalse, reason: out.text);
        final after = load(live);
        expect(after.node(id)!.toRaw().text, before.node(id)!.toRaw().text);
      }
      // The filed entries: one per box, each a delete request naming its own box.
      final inbox = StewardInboxData.decode((load(live).node('inb')! as BoxRecord).data!.decode());
      expect(inbox.entries.map((e) => (e.type, e.json['source'], e.json['reason'])).toList(), [
        for (final id in ids) ('delete_request', 'page:$live box:$id', 'tidy'),
      ]);
      noneDecoded('request_delete');
    });

    test('rename_page and move_page succeed; the boxes keep their bytes', () async {
      final raw = {for (final id in ids) id: load(live).node(id)!.toRaw().text};
      expect((await call('rename_page', {'page_id': live, 'title': 'Renamed'})).isError, isFalse);
      expect((await call('move_page', {'page_id': live, 'parent_id': archive})).isError, isFalse);
      for (final id in raw.keys) {
        expect(load(live).node(id)!.toRaw().text, raw[id], reason: id);
      }
      noneDecoded('rename_page, move_page');
    });

    test('set_page_layout holds the boxes, their records unchanged, no decode', () async {
      final created = await call('create_page', {'title': 'Fresh'});
      expect(created.isError, isFalse, reason: created.text);
      final id = (jsonDecode(created.text) as Map)['page']! as String;
      var p = load(id);
      p = p.withMeta(p.meta.withManaged(false));
      for (final n in held()) {
        p = p.insertNode(n);
      }
      p = p.insertNode(boxV('ctl', 'noted.note', simpleNote('control $_noteMark'), at: const Bounds(0, 600, 200, 100)));
      save(id, p);
      final raw = {for (final b in ids) b: load(id).node(b)!.toRaw().text};
      final out = await call('set_page_layout', {'page_id': id, 'layout': 'managed'});
      expect(out.isError, isFalse, reason: out.text);
      final answer = jsonDecode(out.text) as Map;
      expect(answer['held'], greaterThanOrEqualTo(ids.length));
      for (final b in raw.keys) {
        expect(load(id).node(b)!.toRaw().text, raw[b], reason: b);
        expect((load(id).node(b)! as BoxRecord).layout, isNull, reason: b);
      }
      noneDecoded('set_page_layout');
      expect(decodedAny(_noteMark), isTrue, reason: 'control: a note box is decoded');
    });

    test('an AI write_box whose Writer code names one of them is not_writable, no decode', () async {
      for (final (id, mode, permission) in [
        for (final id in ids) ...[(id, 'append', 'append'), (id, 'replace', 'full')],
      ]) {
        writeStore(
          data,
          [codeOf(idWriter, AiCodeTarget.box(id, page: live), role: 'writer')],
          {
            id: {'closedWrites': true, 'writerPermission': permission},
          },
        );
        final before = File(tripsPath(live)).readAsBytesSync();
        final out = await toolbox().writeBox(boxId: id, code: token(idWriter), mode: mode, content: 'more');
        expect(out.isError, isTrue, reason: '$id $mode');
        expect(out.text, 'This box does not take writes from an AI right now. Nothing was changed.', reason: '$id $mode');
        expect(File(tripsPath(live)).readAsBytesSync(), before, reason: '$id $mode');
      }
      noneDecoded('write_box');
    });
  });
}
