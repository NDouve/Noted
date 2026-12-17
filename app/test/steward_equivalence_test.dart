// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/notebook_folder.dart';

// Reload equivalence of the steward's write tools (design 2026-12-06-lane-
// steward, "Tests"; 0239, 0241): one fixture, one sequence of every write
// tool, run through the app with a page it touches open, through the app with
// the steward page open, through the app with an unrelated page open (every
// target closed) and through the closed writer (Noted not running). Each
// folder is then loaded by a fresh `Notebook`: the tree and every page must be
// equal, with revs, times, devices and the ids the tools generated masked.
// After the closed writer's run, the app is started on the folder as well.

void main() {
  late Directory root;
  late Directory data;
  late String binderPath;
  late String code;
  late String pageS; // the steward page: steward box and inbox
  late String pageA;
  late String pageB;
  late String pageZ;
  late Map<String, List<int>> pristine;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_equiv');
    data = await Directory('${root.path}/data').create();
    final service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    final nb = _notebook(data, service);
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    pageS = await nb.createPage(binderPath: binderPath);
    pageA = await nb.createPage(binderPath: binderPath);
    pageB = await nb.createPage(binderPath: binderPath);
    pageZ = await nb.createPage(binderPath: binderPath);
    await nb.open(pageS);
    await nb.insertSteward();
    final box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((n) => n.typeId == stewardBoxTypeId).id;
    code = await nb.connectSteward(box, 'Mine');
    final info = await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'steward_info', args: const {}));
    expect(info.ok, isTrue, reason: '$info');
    await nb.setStewardClosedWrites(box, true);
    await nb.flush();
    nb.dispose();
    service.dispose();
    // What the running app keeps while it runs; the closed writer needs the file.
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    pristine = _snapshot(root);
  });
  tearDown(() async {
    await deleteTestFolder(root);
  });

  // The ops, in one order, with the ids of what earlier ops made.
  // [inbox]: the steward inbox box ops. While Noted runs they write Inbox.md (binder
  // inbox design), so only the closed writer still gives the box bytes.
  Future<Map<String, Object?>> sequence(Future<Map<String, Object?>> Function(String op, Map<String, Object?> args) call, {bool inbox = false}) async {
    final made = <String, Object?>{};
    final page = (await call('create_page', {'title': 'Fresh'}))['page']! as String;
    made['page'] = page;
    await call('rename_page', {'page_id': pageB, 'title': 'B renamed'});
    await call('move_page', {'page_id': pageB, 'parent_id': pageA});
    final box = (await call('create_box', {'page_id': pageA, 'content': 'one'}))['box']! as String;
    made['box'] = box;
    await call('edit_box', {'page_id': pageA, 'box_id': box, 'content': 'two', 'mode': 'append'});
    await call('edit_box', {'page_id': pageA, 'box_id': box, 'content': 'three', 'mode': 'replace'});
    await call('move_box', {'page_id': pageA, 'box_id': box, 'x': 120.0, 'y': 80.0});
    final ai = (await call('create_ai_box', {'page_id': pageA, 'width': 400}))['box']! as String;
    made['ai'] = ai;
    await call('move_box', {'page_id': pageA, 'box_id': ai, 'x': 60.0, 'y': 400.0, 'width': 380.0});
    if (inbox) {
      final entry = (await call('add_inbox_entry', {'text': 'Found it', 'type': 'finding'}))['entry']! as String;
      made['entry'] = entry;
      await call('update_inbox_entry', {'entry_id': entry, 'status': 'filed', 'page_id': pageA});
    }
    // Managed layout (run 2026-12-14-02): two boxes on a free page, the switch,
    // and one box placed again by its area.
    final b1 = (await call('create_box', {'page_id': pageB, 'content': 'b one', 'x': 10.0, 'y': 10.0, 'width': 300.0}))['box']! as String;
    final b2 = (await call('create_box', {'page_id': pageB, 'content': 'b two', 'x': 20.0, 'y': 20.0, 'width': 300.0}))['box']! as String;
    made['b1'] = b1;
    made['b2'] = b2;
    await call('set_page_layout', {'page_id': pageB, 'layout': 'managed'});
    await call('move_box', {'page_id': pageB, 'box_id': b2, 'area': 'side', 'y': 0.0});
    // With the steward inbox box present, a delete request is a box entry (revision 8), running and closed alike.
    made['delete'] = (await call('request_delete', {'page_id': pageB, 'reason': 'obsolete'}))['entry']! as String;
    return made;
  }

  // The folder as it was after the fixture was built.
  void restore() {
    for (final e in root.listSync(recursive: false)) {
      e.deleteSync(recursive: true);
    }
    _write(root, pristine);
  }

  // The sequence through the app, with [open] the page that is open.
  Future<Map<String, Object?>> viaApp(String open) async {
    restore();
    final service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    final nb = _notebook(data, service);
    nb.aiApprover = (r) async => false;
    await nb.load();
    await nb.open(open);
    try {
      return await sequence((op, args) async {
        final r = await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));
        expect(r, isA<AiLinkStewardDone>(), reason: '$op: $r');
        return (r as AiLinkStewardDone).result;
      });
    } finally {
      await nb.flush();
      nb.dispose();
      service.dispose();
    }
  }

  Future<Map<String, Object?>> viaClosedWriter({bool inbox = false}) async {
    restore();
    final toolbox = NotedToolbox(
      data,
      session: 's',
      app: 'Test App',
      greetingTimeout: const Duration(milliseconds: 500),
      responseTimeout: const Duration(seconds: 5),
    );
    return sequence((op, args) async {
      final out = await toolbox.steward(op, code: code, args: args);
      expect(out.isError, isFalse, reason: '$op: ${out.text}');
      return jsonDecode(out.text) as Map<String, Object?>;
    }, inbox: inbox);
  }

  test('every write tool: the app with a touched page open, the steward page open, an unrelated page open and the closed writer give the same notebook', () async {
    final worlds = <String, Map<String, Object?>>{};
    for (final (name, run) in <(String, Future<Map<String, Object?>> Function())>[
      ('app, the target page open', () => viaApp(pageA)),
      ('app, the steward page open', () => viaApp(pageS)),
      ('app, every target closed', () => viaApp(pageZ)),
      ('app, the switched page open', () => viaApp(pageB)),
      ('closed writer', viaClosedWriter),
    ]) {
      final made = await run();
      worlds[name] = await _world(data, made);
    }
    final first = worlds.entries.first;
    expect(first.value['pages'], isNotEmpty);
    for (final w in worlds.entries.skip(1)) {
      expect(w.value['tree'], first.value['tree'], reason: '${w.key}: the tree differs from ${first.key}');
      final pages = (w.value['pages']! as Map).cast<String, Object?>();
      final want = (first.value['pages']! as Map).cast<String, Object?>();
      expect(pages.keys.toList(), want.keys.toList(), reason: '${w.key}: the pages');
      for (final id in want.keys) {
        expect(jsonEncode(pages[id]), jsonEncode(want[id]), reason: '${w.key}: page $id differs from ${first.key}');
      }
    }
    // The sequence did something: the page, the box, the move and the entry are there.
    final text = jsonEncode(first.value);
    expect(text, contains('Fresh'));
    expect(text, contains('B renamed'));
    expect(text, contains('three'));
    expect(text, contains('noted.ai'), reason: 'the steward-made AI box is in every world');
    expect(text, contains('delete_request'), reason: 'the delete request is a box entry in every world');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // The closed writer is unchanged (binder inbox design, "Kept"): an add, a
  // filing and a delete request still write the steward inbox box.
  test('the closed writer still answers the inbox ops and writes the steward inbox box', () async {
    final made = await viaClosedWriter(inbox: true);
    expect(made['entry'], isNotNull);
    final world = jsonEncode(await _world(data, made));
    expect(world, contains('Found it'));
    expect(world, contains('delete_request'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('the app started after a closed write shows it, and the code still works', () async {
    final made = await viaClosedWriter();
    final service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    final nb = _notebook(data, service);
    nb.aiApprover = (r) async => false;
    await nb.load();
    try {
      await nb.open(pageA);
      final box = nb.current!.page.node(made['box']! as String)! as BoxRecord;
      expect(box.snapshotText, 'three');
      expect(box.bounds.x, 120.0);
      expect(nb.pageTitleOf(pageB), 'B renamed');
      expect(nb.pageTitleOf(made['page']! as String), 'Fresh');
      expect(nb.treeOfPage(pageB).parentIdOf(pageB), pageA);
      final list = await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'list_binder', args: const {}));
      expect(list, isA<AiLinkStewardDone>(), reason: '$list');
      expect((list as AiLinkStewardDone).result['granted'], isTrue);
    } finally {
      await nb.flush();
      nb.dispose();
      service.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  // A steward-made AI box (run 2026-12-07-02), made by the app or the closed
  // writer, is the same record once the app has opened and saved the page: the
  // editor's normalisation changes nothing, so no new rev.
  for (final closed in [false, true]) {
    test('a steward-made AI box (${closed ? 'closed writer' : 'app'}), opened in the editor, saved and reloaded, is unchanged', () async {
      restore();
      late String box;
      if (closed) {
        final out = await NotedToolbox(data, session: 's', app: 'Test App', greetingTimeout: const Duration(milliseconds: 500))
            .steward('create_ai_box', code: code, args: {'page_id': pageA});
        expect(out.isError, isFalse, reason: out.text);
        box = (jsonDecode(out.text) as Map)['box']! as String;
      } else {
        final service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
        final nb = _notebook(data, service);
        nb.aiApprover = (r) async => true;
        await nb.load();
        await nb.open(pageS);
        final r = await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'create_ai_box', args: {'page_id': pageA}));
        expect(r, isA<AiLinkStewardDone>(), reason: '$r');
        box = (r as AiLinkStewardDone).result['box']! as String;
        await nb.flush();
        nb.dispose();
        service.dispose();
      }
      final file = File('$binderPath/$pageA.canvas');
      final before = file.readAsBytesSync();
      final rev = (readPage(file.readAsStringSync()).node(box)! as BoxRecord).rev;
      final service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
      final nb = _notebook(data, service);
      await nb.load();
      try {
        await nb.open(pageA);
        // A change elsewhere on the page makes the app save the whole page.
        nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(10, 700, 100, 40)).withId('probe'));
        await nb.flush();
        final after = readPage(file.readAsStringSync());
        expect((after.node(box)! as BoxRecord).rev, rev, reason: 'saving the page did not rev the AI box');
        expect((after.node(box)! as BoxRecord).toRaw().text, (readPage(String.fromCharCodes(before)).node(box)! as BoxRecord).toRaw().text);
        await nb.open(pageB);
        await nb.open(pageA);
        expect((nb.current!.page.node(box)! as BoxRecord).rev, rev);
      } finally {
        await nb.flush();
        nb.dispose();
        service.dispose();
      }
    });
  }

  // Part B's settings commit survives a save and a reload, and merges with
  // another machine's concurrent change to the same box's access: the more
  // restrictive Writer permission wins, and the retirements are kept.
  test('a steward-issued Writer code: saved, reloaded, and merged with another machine\'s change to access', () async {
    restore();
    final service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    final nb = _notebook(data, service);
    nb.aiApprover = (r) async => true;
    await nb.load();
    try {
      await nb.open(pageS);
      Future<AiLinkResponse> tool(String op, Map<String, Object?> args) =>
          nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));
      final created = await tool('create_ai_box', {'page_id': pageS});
      final box = (created as AiLinkStewardDone).result['box']! as String;
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await service.setWriterPermission(box, AiWriterPermission.full);
      await nb.flush();
      Object? settingsOnDisk() {
        final b = readPage(File('$binderPath/$pageS.canvas').readAsStringSync()).node(box)! as BoxRecord;
        return settingsOfData((b.data!.decode()! as Map).cast<String, Object?>());
      }

      final base = settingsOnDisk();
      final r = await tool('request_writer_code', {
        'page_id': pageS,
        'box_id': box,
        'label': 'Chat',
        'permission': 'edit',
        'closed_writes': true,
        'alias': testAlias(),
      });
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      await nb.flush();
      final mine = settingsOnDisk();
      final theirs = boxSettingsSetAccess(base, 'writerPermission', 'append');
      final merged = mergeBoxSettings(base, mine, theirs);
      expect(merged.ok, isTrue);
      final access = BoxSettings.read(merged.value)!.access!;
      expect(access.writerPermission, AiWriterPermission.append, reason: 'the more restrictive value wins');
      expect(access.revoked, contains(parseAiToken(earlier)!.id), reason: 'the retirement is kept');
      expect(access.codes, hasLength(2), reason: 'the new code is kept');
      expect(BoxSettings.read(merged.value)!.ownerCode, parseAiToken(code)!.id);
      // The other way round, the same.
      final other = mergeBoxSettings(base, theirs, mine);
      expect(BoxSettings.read(other.value)!.access!.writerPermission, AiWriterPermission.append);
      expect(BoxSettings.read(other.value)!.access!.revoked, contains(parseAiToken(earlier)!.id));
      // A fresh notebook reads the committed settings as the app wrote them.
      final service2 = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
      final fresh = _notebook(data, service2);
      await fresh.load();
      try {
        await fresh.open(pageS);
        final live = fresh.current!.page.node(box)! as BoxRecord;
        expect(settingsOfData((live.data!.decode()! as Map).cast<String, Object?>()), mine);
      } finally {
        await fresh.flush();
        fresh.dispose();
        service2.dispose();
      }
    } finally {
      await nb.flush();
      nb.dispose();
      service.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

Notebook _notebook(Directory data, AiAccessService service) => Notebook(
  PageStore(Directory('${data.path}/pages')..createSync(recursive: true)),
  buildModules(aiAccess: service),
  saveDelay: Duration.zero,
  bindersFile: File('${data.path}/binders.json'),
  aiAccess: service,
);

Map<String, List<int>> _snapshot(Directory root) => {
  for (final f in root.listSync(recursive: true))
    if (f is File) f.path.substring(root.path.length): f.readAsBytesSync(),
};

void _write(Directory root, Map<String, List<int>> files) {
  for (final e in files.entries) {
    final f = File('${root.path}${e.key}')..parent.createSync(recursive: true);
    f.writeAsBytesSync(e.value);
  }
}

// Keys that differ by when, where and by which write a record was made.
const _masked = {'rev', 'baseRev', 'at', 'device', 'created', 'updated', 'landed', 'answered', 'approved', 'time'};

Object? _strip(Object? v, Map<String, String> ids) {
  if (v is Map) {
    return {
      for (final e in v.entries)
        // A layout's order key ends in a random suffix: only its core is compared.
        if (!_masked.contains(e.key)) e.key: e.key == 'order' && e.value is String && (e.value as String).length > 4 ? (e.value as String).substring(0, (e.value as String).length - 4) : _strip(e.value, ids),
    };
  }
  if (v is List) return [for (final e in v) _strip(e, ids)];
  if (v is String) {
    var s = v;
    for (final e in ids.entries) {
      s = s.replaceAll(e.key, e.value);
    }
    return s;
  }
  return v;
}

// The tree and every page of the binder as a fresh notebook loads them, with
// the ids the tools made replaced by names.
Future<Map<String, Object?>> _world(Directory data, Map<String, Object?> made) async {
  final fresh = Notebook(
    PageStore(Directory('${data.path}/pages')),
    buildModules(),
    saveDelay: Duration.zero,
    bindersFile: File('${data.path}/binders.json'),
  );
  await fresh.load();
  try {
    final section = fresh.binders.single;
    final ids = {
      made['page']! as String: 'NEWPAGE',
      made['box']! as String: 'NEWBOX',
      made['ai']! as String: 'NEWAI',
      made['b1']! as String: 'NEWB1',
      made['b2']! as String: 'NEWB2',
      if (made['entry'] != null) made['entry']! as String: 'NEWENTRY',
      if (made['delete'] != null) made['delete']! as String: 'NEWDELETE',
    };
    Map<String, Object?> node(PageMeta m) => {
      'id': ids[m.id] ?? m.id,
      'children': [for (final c in section.tree.childrenOf(m.id)) node(c)],
    };
    final all = <String>[
      for (final r in section.tree.roots) ...[r.id, ...section.tree.descendantsOf(r.id)],
    ];
    final pages = <String, Object?>{};
    for (final id in all) {
      await fresh.open(id);
      pages[ids[id] ?? id] = _strip(jsonDecode(writePage(fresh.current!.page)), ids);
    }
    return {
      'tree': [for (final r in section.tree.roots) node(r)],
      'pages': Map.fromEntries(pages.entries.toList()..sort((a, b) => a.key.compareTo(b.key))),
    };
  } finally {
    await fresh.flush();
    fresh.dispose();
  }
}
