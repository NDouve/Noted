// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// The steward through the running app (0239; design 2026-12-06-lane-steward,
// revision 2, phase 1): Insert → Steward, connecting a steward, approval per
// machine, writes through the app's own path with the authority checked at
// publish, the delete hold and templates.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  final asked = <String>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_app');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    );
    asked.clear();
    nb.aiApprover = (r) async {
      asked.add(r.message);
      return true;
    };
    await nb.load();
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

  Future<String> connected() async {
    await nb.insertSteward();
    return nb.connectSteward(boxOf(stewardBoxTypeId)!, 'Mine');
  }

  test('Insert → Steward adds both boxes as one undo step, once per binder', () async {
    await nb.insertSteward();
    expect(boxOf(stewardBoxTypeId), isNotNull);
    expect(boxOf(stewardInboxTypeId), isNotNull);
    await expectLater(nb.insertSteward(), throwsA(isA<NotebookException>()));
    nb.current!.undo();
    expect(boxOf(stewardBoxTypeId), isNull);
    expect(boxOf(stewardInboxTypeId), isNull);
  });

  test('a connected steward is asked about once, then reads and writes through the app', () async {
    final code = await connected();
    final info = await tool(code, 'steward_info');
    expect(info, isA<AiLinkStewardDone>());
    expect((info as AiLinkStewardDone).result['granted'], isTrue);
    expect(asked.single, contains('wants to organize the binder'));
    final created = await tool(code, 'create_box', {'page_id': nb.currentId, 'content': '# Plan'});
    expect(created, isA<AiLinkStewardDone>(), reason: '$created');
    final boxId = (created as AiLinkStewardDone).result['box']! as String;
    final box = nb.current!.page.node(boxId)! as BoxRecord;
    final s = BoxSettings.read(settingsOfData((box.data!.decode()! as Map).cast<String, Object?>()))!;
    expect(s.ownerCode, parseAiToken(code)!.id);
    expect(asked, hasLength(1), reason: 'approved once per code on this machine');
  });

  test('a settlement that removed steward.text: an append adopts nothing, a later replace is refused, the user\'s text stays (R-1)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final created = await tool(code, 'create_box', {'page_id': nb.currentId, 'content': '# Plan'});
    final boxId = (created as AiLinkStewardDone).result['box']! as String;
    final codec = nb.modules.codecs.codecFor('noted.note')!;
    final c = nb.current!;
    Map<String, Object?> dataOf() => ((c.page.node(boxId)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
    final d = dataOf();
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
    final settings = boxSettingsWith(settingsOfData(d), (s) {
      s['steward'] = Map<String, Object?>.from(s['steward']! as Map)..remove('text');
    });
    expect(c.replaceBoxData({boxId: codec.decode(dataWithSettings({...d, 'document': doc}, settings), 1)}), 1);
    expect((await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': boxId, 'content': 'more', 'mode': 'append'})).ok, isTrue);
    expect(BoxSettings.read(settingsOfData(dataOf()))!.stewardText, isNull);
    final replaced = await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': boxId, 'content': 'New', 'mode': 'replace'});
    expect(replaced.ok, isFalse);
    expect('${dataOf()['document']}', contains('typed by the user'));
  });

  test('a revoked code is refused and nothing changes', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    await nb.revokeSteward(boxOf(stewardBoxTypeId)!, parseAiToken(code)!.id);
    final before = nb.current!.page.nodes.length;
    final r = await tool(code, 'create_box', {'page_id': nb.currentId, 'content': 'x'});
    expect((r as AiLinkError).code, AiLinkCode.badCode);
    expect(nb.current!.page.nodes.length, before);
  });

  test('with the approval withdrawn and denied again, create_page, rename_page and move_page refuse', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    final other = await nb.createPage(binderPath: binderPath);
    File('${data.path}/$aiAccessFileName').writeAsStringSync('{"format":1,"codes":[]}');
    nb.aiApprover = (r) async => false;
    for (final (op, args) in [
      ('create_page', <String, Object?>{'title': 'New'}),
      ('rename_page', <String, Object?>{'page_id': page, 'title': 'Renamed'}),
      ('move_page', <String, Object?>{'page_id': other, 'parent_id': page}),
    ]) {
      expect((await tool(code, op, args)).ok, isFalse, reason: op);
    }
    expect(nb.pageTitleOf(page), isNot('Renamed'));
  });

  test('a move next to a Guarded sibling leaves the sibling\'s file byte for byte (B3)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final parent = nb.currentId!;
    final sibling = await nb.createPage(binderPath: binderPath, parentId: parent);
    await nb.setAiAccess(sibling, AiAccess.guarded);
    final moving = await nb.createPage(binderPath: binderPath);
    await nb.open(parent);
    await nb.flush();
    final siblingFile = File('$binderPath/$sibling.canvas');
    final before = siblingFile.readAsBytesSync();
    final r = await tool(code, 'move_page', {'page_id': moving, 'parent_id': parent});
    expect(r.ok, isTrue, reason: '$r');
    expect(siblingFile.readAsBytesSync(), before);
  });

  test('move_box on a closed page honours a box-type restriction in the file just read (R-2)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final home = nb.currentId!;
    final target = await nb.createPage(binderPath: binderPath);
    await nb.open(target);
    // A note box giving the steward Organize (0244), so only the header can
    // refuse the move.
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(10, 10, 100, 40)).withId('note1'));
    await nb.setStewardLevel('note1', parseAiToken(code)!.id, StewardLevel.organize);
    await nb.flush();
    await nb.open(home);
    final file = File('$binderPath/$target.canvas');
    // A header disallowing note boxes synced in; the notebook's metadata has
    // not caught up.
    final onDisk = readPage(file.readAsStringSync());
    file.writeAsStringSync(writePage(onDisk.withMeta(onDisk.meta.withBoxType('noted.note', false))));
    final before = file.readAsBytesSync();
    final r = await tool(code, 'move_box', {'page_id': target, 'box_id': 'note1', 'x': 120.0, 'y': 80.0});
    expect(r.ok, isFalse, reason: '$r');
    expect(file.readAsBytesSync(), before);
  });

  for (final (op, args, type) in [
    ('create_flow_box', <String, Object?>{'ops': <Object?>[]}, flowTypeId),
    ('create_box', <String, Object?>{'content': 'x'}, 'noted.note'),
  ]) {
    test('$op on a closed page honours a box-type restriction in the file just read (R-6)', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final home = nb.currentId!;
      final target = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final file = File('$binderPath/$target.canvas');
      // A header disallowing the type synced in; the notebook's metadata has
      // not caught up.
      final onDisk = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(onDisk.withMeta(onDisk.meta.withBoxType(type, false))));
      final before = file.readAsBytesSync();
      final r = await tool(code, op, {'page_id': target, ...args});
      expect(r.ok, isFalse, reason: '$r');
      expect(file.readAsBytesSync(), before);
    });
  }

  test('a box with non-finite or non-positive bounds is refused as a bad request, nothing changes', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(10, 10, 100, 40)).withId('note1'));
    await nb.setStewardLevel('note1', parseAiToken(code)!.id, StewardLevel.organize);
    await nb.flush();
    final nodes = nb.current!.page.nodes.length;
    final file = File('$binderPath/$page.canvas');
    final before = file.readAsBytesSync();
    for (final extra in <Map<String, Object?>>[
      {'width': 'NaN'},
      {'height': double.infinity},
      {'width': -5},
      {'height': 0},
      {'x': 'NaN'},
      {'y': double.negativeInfinity},
    ]) {
      for (final (op, args) in [
        ('create_box', <String, Object?>{'content': 'x'}),
        ('create_flow_box', <String, Object?>{'ops': <Object?>[]}),
        ('move_box', <String, Object?>{'box_id': 'note1', 'x': 10, 'y': 10}),
      ]) {
        final r = await tool(code, op, {'page_id': page, ...args, ...extra});
        expect(r, isA<AiLinkError>(), reason: '$op $extra: $r');
        expect((r as AiLinkError).code, AiLinkCode.badRequest, reason: '$op $extra');
        expect(nb.current!.page.nodes.length, nodes, reason: '$op $extra');
      }
    }
    await nb.flush();
    expect(file.readAsBytesSync(), before);
  });

  test('inbox tools honour a restriction on the inbox\'s own page, read from the file (R-3)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final home = nb.currentId!;
    final away = await nb.createPage(binderPath: binderPath);
    await nb.open(await nb.createPage(binderPath: binderPath));
    await nb.flush();
    final homeFile = File('$binderPath/$home.canvas');
    final awayFile = File('$binderPath/$away.canvas');
    final homePage = readPage(homeFile.readAsStringSync());
    final inbox = homePage.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardInboxTypeId);
    // The inbox sits on another page, whose header (synced in; the notebook's
    // metadata has not caught up) disallows the inbox type. The steward's page
    // allows it.
    homeFile.writeAsStringSync(writePage(homePage.removeNode(inbox.id)));
    final awayPage = readPage(awayFile.readAsStringSync());
    awayFile.writeAsStringSync(writePage(awayPage.insertNode(inbox).withMeta(awayPage.meta.withBoxType(stewardInboxTypeId, false))));
    final homeBefore = homeFile.readAsBytesSync();
    final awayBefore = awayFile.readAsBytesSync();
    // A box entry id still takes the steward inbox box's path (an add runs on Inbox.md while Noted runs).
    final r = await tool(code, 'update_inbox_entry', {'entry_id': 'x', 'status': 'dismissed'});
    expect(r.ok, isFalse, reason: '$r');
    expect(homeFile.readAsBytesSync(), homeBefore);
    expect(awayFile.readAsBytesSync(), awayBefore);
  });

  test('a page tightened to Guarded is not reachable', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final guarded = await nb.createPage(binderPath: binderPath);
    await nb.setAiAccess(guarded, AiAccess.guarded);
    final r = await tool(code, 'rename_page', {'page_id': guarded, 'title': 'x'});
    expect((r as AiLinkError).code, AiLinkCode.noBox);
  });

  test('templates are saved without the steward boxes', () async {
    await connected();
    final t = await nb.savePageAsTemplate(nb.currentId!, name: 'T');
    expect(t.page.nodes.whereType<BoxRecord>().where((b) => b.typeId == stewardBoxTypeId || b.typeId == stewardInboxTypeId), isEmpty);
  });

  test('a sealed encrypted box is refused by edit_box and move_box, open or closed, its page file byte for byte (0240)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    // A note the steward owns, whose header says encrypted: the ownership
    // check passes (append to an own box is allowed), so only the encrypted
    // check refuses it; the encrypted-typed box is refused by the type too.
    final stewardId = parseAiToken(code)!.id;
    final plain = BoxRecord.create(
      id: 'headed1',
      typeId: 'noted.note',
      dataVersion: 1,
      bounds: const Bounds(40, 900, 300, 40),
      data: RawJson.encode(stewardNewNoteData('x', code: stewardId)),
      snapshotText: 'x',
      rev: 'r-headed',
    );
    final headed = readNode(
      RawJson.trusted(plain.toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,')),
      fallbackId: plain.id,
    ) as BoxRecord;
    expect(isEncryptedBox(headed), isTrue);
    final sealed = BoxRecord.create(
      id: 'sealed1',
      typeId: 'noted.encrypted',
      dataVersion: 1,
      bounds: const Bounds(40, 700, 360, 120),
      data: RawJson.encode({'scope': 'app', 'body': {'alg': 'xchacha20poly1305', 'n': 'AAAA', 'c': 'BBBB'}}),
      snapshotText: 'Encrypted box',
      rev: 'r-enc',
    );
    final page = nb.currentId!;
    final file = File('$binderPath/$page.canvas');
    final c = nb.current!;
    c.insertBox(sealed);
    c.insertBox(headed);
    await nb.flush();
    Future<void> refused(String label) async {
      final before = file.readAsBytesSync();
      for (final id in [sealed.id, headed.id]) {
        final e = await tool(code, 'edit_box', {'page_id': page, 'box_id': id, 'content': 'x', 'mode': 'append'});
        final m = await tool(code, 'move_box', {'page_id': page, 'box_id': id, 'x': 5.0, 'y': 5.0});
        expect(e.ok, isFalse, reason: '$label edit_box $id: $e');
        expect(m.ok, isFalse, reason: '$label move_box $id: $m');
      }
      await nb.flush();
      expect(file.readAsBytesSync(), before, reason: label);
    }

    await refused('open');
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(other);
    await nb.flush();
    await refused('closed');
  });

  test('steward level: Write set here confirms it here; the steward may then append, not replace or move', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final c = nb.current!;
    final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
    c.insertBox(note);
    await nb.flush();
    final id = parseAiToken(code)!.id;
    expect((await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': note.id, 'content': 'x', 'mode': 'append'})).ok, isFalse);
    await nb.setStewardLevel(note.id, id, StewardLevel.write);
    expect(nb.stewardLevelOf(note.id, id), StewardLevel.write);
    final r = await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': note.id, 'content': 'added', 'mode': 'append'});
    expect(r.ok, isTrue, reason: '$r');
    expect((await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': note.id, 'content': 'x', 'mode': 'replace'})).ok, isFalse);
    final move = await tool(code, 'move_box', {'page_id': nb.currentId, 'box_id': note.id, 'x': 5, 'y': 5});
    expect((move as AiLinkError).code, AiLinkCode.notPermitted);
    await nb.setStewardLevel(note.id, id, StewardLevel.organize);
    expect((await tool(code, 'move_box', {'page_id': nb.currentId, 'box_id': note.id, 'x': 5, 'y': 5})).ok, isTrue);
    await nb.setStewardLevel(note.id, id, StewardLevel.read);
    expect((await tool(code, 'edit_box', {'page_id': nb.currentId, 'box_id': note.id, 'content': 'x', 'mode': 'append'})).ok, isFalse);
  });

  group('serialization (B1)', () {
    test('a delete while a steward job on the page is queued refuses; the job then lands', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final page = nb.currentId!;
      final queued = Completer<void>();
      final go = Completer<void>();
      nb.stewardJobQueuedHook = (_) async {
        queued.complete();
        await go.future;
      };
      final job = tool(code, 'create_box', {'page_id': page, 'content': 'x'});
      await queued.future;
      await expectLater(nb.delete(page), throwsA(isA<NotebookException>()));
      go.complete();
      expect((await job).ok, isTrue);
    });

    test('the parent\'s delete while create_page is queued refuses; no orphan', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final parent = nb.currentId!;
      final queued = Completer<void>();
      final go = Completer<void>();
      nb.stewardJobQueuedHook = (_) async {
        queued.complete();
        await go.future;
      };
      final job = tool(code, 'create_page', {'parent_id': parent, 'title': 'Child'});
      await queued.future;
      await expectLater(nb.delete(parent), throwsA(isA<NotebookException>()));
      go.complete();
      final r = await job;
      expect(r.ok, isTrue, reason: '$r');
      final child = (r as AiLinkStewardDone).result['page']! as String;
      expect(nb.pageTitleOf(child), 'Child');
    });

    test('a steward job after a delete refuses and recreates nothing', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final other = await nb.createPage(binderPath: binderPath);
      await nb.open(other);
      final steward = nb.currentId;
      expect(steward, other);
      final victim = await nb.createPage(binderPath: binderPath);
      await nb.open(other);
      await nb.delete(victim);
      final r = await tool(code, 'rename_page', {'page_id': victim, 'title': 'Back'});
      expect(r.ok, isFalse);
      expect(File('$binderPath/$victim.canvas').existsSync(), isFalse);
    });
  });

  group('publish-time withdrawal (B2)', () {
    // The approval is withdrawn after the job read the page and before it
    // publishes: each tool must refuse and leave the file as it was.
    Future<void> withdrawAt(String point) async {
      nb.syncHook = (p, _) async {
        if (p == point) File('${data.path}/$aiAccessFileName').writeAsStringSync('{"format":1,"codes":[]}');
      };
    }

    late String code;
    late String stewardPage;
    late String target;
    setUp(() async {
      code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      stewardPage = nb.currentId!;
      target = await nb.createPage(binderPath: binderPath);
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 300, 40));
      nb.current!.insertBox(note);
      // Organize, so move_box is refused only by the withdrawal.
      await nb.setStewardLevel(note.id, parseAiToken(code)!.id, StewardLevel.organize);
      await nb.open(stewardPage); // the target is closed now
      await nb.flush();
    });

    for (final op in ['rename_page', 'move_page', 'create_box', 'move_box']) {
      test(op, () async {
        final file = File('$binderPath/$target.canvas');
        final before = file.readAsStringSync();
        final noteId = readPage(before).nodes.whereType<BoxRecord>().first.id;
        await withdrawAt('closed-update-read');
        final args = switch (op) {
          'rename_page' => {'page_id': target, 'title': 'X'},
          'move_page' => {'page_id': target, 'parent_id': stewardPage},
          'create_box' => {'page_id': target, 'content': 'x'},
          _ => {'page_id': target, 'box_id': noteId, 'x': '5', 'y': '5'},
        };
        final r = await tool(code, op, args);
        expect(r.ok, isFalse, reason: '$op published after its approval was withdrawn');
        expect(file.readAsStringSync(), before);
      });
    }

    test('create_page', () async {
      final before = Directory(binderPath).listSync().length;
      await withdrawAt('new-before-publish');
      final r = await tool(code, 'create_page', {'title': 'X'});
      expect(r.ok, isFalse);
      expect(Directory(binderPath).listSync().length, before);
    });
  });

  group('create_page whose approval lapses during a coordination wait (R-1, 0229, 0239)', () {
    late String code;
    late String realRoot;
    late _PausingCoordinator coordinator;

    void withdraw() => File('${data.path}/$aiAccessFileName').writeAsStringSync('{"format":1,"codes":[]}');

    setUp(() async {
      code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.flush();
      realRoot = root.resolveSymbolicLinksSync();
      coordinator = _PausingCoordinator();
      registerCoordinator(realRoot, coordinator);
    });
    tearDown(() => unregisterCoordinator(realRoot));

    Set<String> canvasFiles() => {
      for (final e in Directory(binderPath).listSync())
        if (e.path.endsWith('.canvas')) e.uri.pathSegments.last,
    };

    test('the approval withdrawn during the wait: refused with the code\'s reason, no page, none after a reload', () async {
      final before = canvasFiles();
      coordinator.duringWait = withdraw;
      final r = await tool(code, 'create_page', {'title': 'Raced'});
      expect(r, isA<AiLinkError>(), reason: '$r');
      expect(coordinator.waited, isTrue, reason: 'the publish went through the coordinator');
      expect(canvasFiles(), before);
      expect(Directory(binderPath).listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
      expect(nb.tree.roots.any((m) => m.title == 'Raced'), isFalse);
      // The reason is the withdrawn code's, the same a call made after the
      // withdrawal gets, and not "busy" (a page is there).
      coordinator.duringWait = null;
      nb.aiApprover = (r) async => false;
      final again = await tool(code, 'create_page', {'title': 'Raced'});
      expect((r as AiLinkError).code, AiLinkCode.notApproved);
      expect((again as AiLinkError).code, r.code);
      expect(canvasFiles(), before);
      // A reload shows the same notebook.
      await nb.flush();
      final nb2 = Notebook(
        PageStore(Directory('${data.path}/pages')),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/binders.json'),
        aiAccess: service,
      );
      try {
        await nb2.load();
        expect(canvasFiles(), before);
        for (final f in before) {
          expect(nb2.pageTitleOf(f.substring(0, f.length - '.canvas'.length)), isNotNull, reason: f);
        }
        expect(nb2.tree.roots.any((m) => m.title == 'Raced'), isFalse);
      } finally {
        nb2.dispose();
      }
    });

    test('a wait that leaves the approval in place creates the page', () async {
      final before = canvasFiles();
      coordinator.duringWait = () {};
      final r = await tool(code, 'create_page', {'title': 'Fine'});
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      expect(coordinator.waited, isTrue);
      expect(canvasFiles(), hasLength(before.length + 1));
      expect(nb.pageTitleOf((r as AiLinkStewardDone).result['page']! as String), 'Fine');
    });
  });

  test('reload equivalence: an edit through the open page and through the closed page give the same box', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    final made = await tool(code, 'create_box', {'page_id': page, 'content': 'one'});
    final boxId = (made as AiLinkStewardDone).result['box']! as String;
    // Open: the steward page itself.
    expect((await tool(code, 'edit_box', {'page_id': page, 'box_id': boxId, 'content': 'two', 'mode': 'append'})).ok, isTrue);
    await nb.flush();
    final open = readPage(File('$binderPath/$page.canvas').readAsStringSync()).node(boxId)! as BoxRecord;
    // Closed: the same edit again with the page closed, then compared as text.
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(other);
    expect((await tool(code, 'edit_box', {'page_id': page, 'box_id': boxId, 'content': 'three', 'mode': 'append'})).ok, isTrue);
    final closed = readPage(File('$binderPath/$page.canvas').readAsStringSync()).node(boxId)! as BoxRecord;
    expect(closed.snapshotText, '${open.snapshotText}\nthree');
    final s = BoxSettings.read(settingsOfData((closed.data!.decode()! as Map).cast<String, Object?>()))!;
    expect(s.stewardText, stewardDocumentHash((closed.data!.decode()! as Map)['document']));
    // A fresh notebook reads the same.
    await nb.flush();
    final fresh = Notebook(
      PageStore(Directory('${data.path}/pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
    );
    await fresh.load();
    await fresh.open(page);
    expect((fresh.current!.page.node(boxId)! as BoxRecord).snapshotText, closed.snapshotText);
    await fresh.flush();
    fresh.dispose();
  });

  group('races at publish (B2, B3)', () {
    late String code;
    late String stewardPage;
    setUp(() async {
      code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      stewardPage = nb.currentId!;
    });

    test('a revocation lands in the closed steward box mid-write: refused, the target unchanged', () async {
      final target = await nb.createPage(binderPath: binderPath);
      await nb.createPage(binderPath: binderPath); // the steward page and the target are closed
      await nb.flush();
      final file = File('$binderPath/$target.canvas');
      final before = file.readAsStringSync();
      final id = parseAiToken(code)!.id;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.endsWith('$target.canvas')) return;
        final f = File('$binderPath/$stewardPage.canvas');
        final page = readPage(f.readAsStringSync());
        final b = page.nodes.whereType<BoxRecord>().firstWhere((n) => n.typeId == stewardBoxTypeId);
        final d = StewardBoxData.decode(b.data!.decode()).withRevoked([id]);
        f.writeAsStringSync(writePage(page.replaceNode(b.withContent(data: RawJson.encode(d.json), dataVersion: 1, snapshotText: '', newRev: 'rv'))));
      };
      final r = await tool(code, 'rename_page', {'page_id': target, 'title': 'X'});
      expect(r.ok, isFalse);
      expect(file.readAsStringSync(), before);
    });

    test('the page turns Guarded mid-write: refused, the file is the one sync left', () async {
      final target = await nb.createPage(binderPath: binderPath);
      await nb.open(stewardPage);
      await nb.flush();
      final file = File('$binderPath/$target.canvas');
      var guarded = '';
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.endsWith('$target.canvas') || guarded.isNotEmpty) return;
        final page = readPage(file.readAsStringSync());
        guarded = writePage(page.withMeta(page.meta.withAiAccess(AiAccess.guarded)));
        file.writeAsStringSync(guarded);
      };
      final r = await tool(code, 'rename_page', {'page_id': target, 'title': 'X'});
      expect(r.ok, isFalse);
      expect(file.readAsStringSync(), guarded);
    });

    test('the destination\'s chain loosens mid-write: the move is refused', () async {
      final priv = await nb.createPage(binderPath: binderPath);
      await nb.setAiAccess(priv, AiAccess.privileged);
      final y = await nb.createPage(binderPath: binderPath, parentId: priv);
      final dest = await nb.createPage(binderPath: binderPath);
      await nb.setAiAccess(dest, AiAccess.privileged);
      await nb.open(dest); // the destination is the open page; y is closed
      await nb.flush();
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.endsWith('$y.canvas')) return;
        final c = nb.current!;
        c.updateMeta(c.page.meta.withAiAccess(AiAccess.open));
      };
      final r = await tool(code, 'move_page', {'page_id': y, 'parent_id': dest});
      expect(r.ok, isFalse, reason: '$r');
      expect(readPage(File('$binderPath/$y.canvas').readAsStringSync()).meta.parentId, priv);
    });
  });

  test('a top-level create_page in a Guarded binder is refused (B6)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    await nb.setBinderAiAccess(binderPath, AiAccess.guarded);
    final files = Directory(binderPath).listSync().length;
    final r = await tool(code, 'create_page', {'title': 'Top'});
    expect(r.ok, isFalse);
    expect(Directory(binderPath).listSync().length, files);
  });

  group('the inbox cap (R-3)', () {
    // Fills the open page's inbox with [status] entries of about [size] bytes.
    void fill(String code, Map<String, String> entries, int size) {
      final inbox = boxOf(stewardInboxTypeId)!;
      final c = nb.current!;
      final live = nb.modules.codecs.resolve(c.page.node(inbox)! as BoxRecord) as LiveBox;
      var d = live.data! as StewardInboxData;
      for (final e in entries.entries) {
        d = d.withEntry({
          'id': e.key,
          'text': 'x' * size,
          'type': 'finding',
          'by': {'kind': 'steward', 'code': parseAiToken(code)!.id},
          'status': e.value,
        });
      }
      c.replaceBoxData({inbox: d});
    }

    StewardInboxData inboxData() =>
        (nb.modules.codecs.resolve(nb.current!.page.node(boxOf(stewardInboxTypeId)!)! as BoxRecord) as LiveBox).data! as StewardInboxData;

    test('dismissed and filed entries do not count: a box entry update still works beside them; an add goes to Inbox.md', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      fill(code, {'a': 'dismissed', 'b': 'filed', 'c': 'dismissed'}, stewardInboxMaxBytes ~/ 2);
      final r = await tool(code, 'add_inbox_entry', {'text': 'one more', 'type': 'finding'});
      expect(r.ok, isTrue, reason: '$r');
      expect(inboxData().entries, hasLength(3), reason: 'the box is untouched');
      expect(File('$binderPath/Inbox.md').readAsStringSync(), contains('one more'));
    });

    test('a full steward inbox box takes status updates, and an add (on Inbox.md) is not held to its cap', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      fill(code, {'a': 'open', 'b': 'open'}, stewardInboxMaxBytes - 100);
      expect((await tool(code, 'add_inbox_entry', {'text': 'z', 'type': 'finding'})).ok, isTrue);
      final first = await tool(code, 'update_inbox_entry', {'entry_id': 'a', 'status': 'dismissed'});
      expect(first.ok, isTrue, reason: '$first');
      final second = await tool(code, 'update_inbox_entry', {'entry_id': 'b', 'status': 'dismissed'});
      expect(second.ok, isTrue, reason: '$second');
    });

    test('the user can add an entry beside a long filed history', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      fill(code, {'a': 'filed', 'b': 'dismissed', 'c': 'filed'}, stewardInboxMaxBytes ~/ 2);
      await nb.addInboxEntry(boxOf(stewardInboxTypeId)!, 'question', to: parseAiToken(code)!.id);
      expect(inboxData().entries, hasLength(4));
    });
  });


  group('Delete… on a delete request (B4)', () {
    test('add_inbox_entry can\'t make a delete request; only request_delete can', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final r = await tool(code, 'add_inbox_entry', {'text': 'remove it', 'type': 'delete_request', 'source': 'page:x'});
      expect((r as AiLinkError).code, AiLinkCode.badRequest);
    });

    test('a request naming a Guarded page deletes nothing; a reachable one goes through the page list\'s delete', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final stewardPage = nb.currentId!;
      final guarded = await nb.createPage(binderPath: binderPath);
      final open = await nb.createPage(binderPath: binderPath);
      await nb.setAiAccess(guarded, AiAccess.guarded);
      await nb.open(stewardPage);
      final inbox = boxOf(stewardInboxTypeId)!;
      final id = parseAiToken(code)!.id;
      // A forged entry naming the Guarded page, as add_inbox_entry used to allow.
      final c = nb.current!;
      final live = nb.modules.codecs.resolve(c.page.node(inbox)! as BoxRecord) as LiveBox;
      c.replaceBoxData({
        inbox: (live.data! as StewardInboxData).withEntry({
          'id': 'forged',
          'text': 'remove',
          'type': 'delete_request',
          'by': {'kind': 'steward', 'code': id},
          'source': 'page:$guarded',
          'status': 'open',
        }),
      });
      final asked = <String>[];
      nb.uiDeletePage = (p) async => asked.add(p);
      await expectLater(nb.deleteRequestedBySteward(inbox, 'forged', ''), throwsA(isA<NotebookException>()));
      expect(asked, isEmpty);
      expect(nb.pageTitleOf(guarded), isNotNull);
      // A real request for a reachable page, with the steward inbox box present: a
      // box entry with Delete… (revision 8), and the page list's flow is asked.
      final inboxMdBefore = File('$binderPath/Inbox.md').existsSync() ? File('$binderPath/Inbox.md').readAsBytesSync() : null;
      expect((await tool(code, 'request_delete', {'page_id': open, 'reason': 'empty'})).ok, isTrue);
      final entry = (nb.modules.codecs.resolve(nb.current!.page.node(inbox)! as BoxRecord) as LiveBox).data! as StewardInboxData;
      final request = entry.entries.firstWhere((e) => e.type == 'delete_request' && e.id != 'forged');
      expect(nb.stewardDeleteTarget(inbox, request.id).box, isNull);
      await nb.deleteRequestedBySteward(inbox, request.id, '');
      expect(asked, [open]);
      final after = File('$binderPath/Inbox.md').existsSync() ? File('$binderPath/Inbox.md').readAsBytesSync() : null;
      expect(after, inboxMdBefore, reason: 'with a steward inbox box, Inbox.md is not written');
    });
  });

  test('in the binder file: a second steward box is foreign and a conflicted migrated box only restricts (curator stage 1)', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    Future<AiLinkResponse> read() =>
        nb.handleAiLink(AiLinkAccess(code: code, session: 's', app: 'Test', action: AiLinkAction.readPage, target: page));
    expect((await read()).ok, isTrue);
    final c = nb.current!;
    // Rule 5: a box not bound to the settings' id grants and blocks nothing.
    final second = createBox(nb.modules.codecs.codecFor(stewardBoxTypeId)!, const Bounds(40, 900, 300, 100));
    c.insertBox(second);
    await nb.flush();
    expect((await read()).ok, isTrue);
    c.delete(second.id);
    await nb.flush();
    // Rule 3: a conflict on the migrated box doesn't refuse; a revocation in
    // its other version does.
    final stw = c.page.node(boxOf(stewardBoxTypeId)!)! as BoxRecord;
    c.applyExternal(c.page.replaceNode(stw.withConflicts([BoxConflict.other(node: stw.toRaw(), at: 1)])));
    await nb.flush();
    expect((await read()).ok, isTrue);
    final revoked = StewardBoxData.decode(stw.data!.decode()).withRevoked([parseAiToken(code)!.id]);
    final other = stw.withContent(data: RawJson.encode(revoked.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'rv');
    c.applyExternal(c.page.replaceNode(stw.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)])));
    await nb.flush();
    expect((await read()).ok, isFalse);
  });

  // The steward's ops on Inbox.md while Noted runs (binder inbox design, part 2,
  // R-4 and "Steward ops while running").
  group('Inbox.md ops while Noted runs', () {
    File inboxMd() => File('$binderPath/Inbox.md');
    File binderJson() => File('$binderPath/$binderFileName');
    InboxState inboxState() => Binder.parse(binderJson().readAsStringSync()).inboxState;
    String entryOf(String time, String body) => '## $time · Other\n\n$body\n';
    String idOf(String text) => inboxEntryId(parseInboxEntries(utf8.encode(text))!.single.hash);

    Future<(String, String)> withEntry(String body) async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      final text = entryOf('2026-12-15T09:00:00Z', body);
      final f = inboxMd();
      f.writeAsStringSync('${f.readAsStringSync()}\n$text');
      return (code, text);
    }

    test('R-4: a running add writes Inbox.md, the steward inbox box keeps its bytes, and no inbox box is needed', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.flush();
      final boxBefore = (nb.current!.page.node(boxOf(stewardInboxTypeId)!)! as BoxRecord).toRaw().text;
      final r = await tool(code, 'add_inbox_entry', {'text': 'Found a thing', 'type': 'finding'});
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      expect(inboxMd().readAsStringSync(), contains('Found a thing'));
      expect((nb.current!.page.node(boxOf(stewardInboxTypeId)!)! as BoxRecord).toRaw().text, boxBefore);
      // No inbox box: the add and a dismiss of an md entry still work.
      nb.current!.delete(boxOf(stewardInboxTypeId)!);
      await nb.flush();
      expect((await tool(code, 'add_inbox_entry', {'text': 'Second', 'type': 'finding'})).ok, isTrue);
    });

    test('a running add keeps the steward label and the tags line (type, commitment, reason, source) (0239)', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final r = await tool(code, 'add_inbox_entry', {
        'text': 'Found a thing',
        'type': 'decision',
        'commitment': 'decided',
        'reason': 'it matters',
        'source': 'page:p1',
      });
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      final text = inboxMd().readAsStringSync().replaceAll('\r\n', '\n');
      expect(text, contains(' · Mine (steward)\n'));
      expect(text, contains('\n*type: decision · commitment: decided · reason: it matters · source: page:p1*\n'));
    });

    // The steward with no steward inbox box on the binder (the box deleted).
    Future<String> connectedWithoutInboxBox() async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      nb.current!.delete(boxOf(stewardInboxTypeId)!);
      await nb.flush();
      return code;
    }

    test('with no steward inbox box a running request_delete is a plain Inbox.md entry naming the page by title and id, with the reason and source tags and the answer text (0239)', () async {
      final code = await connectedWithoutInboxBox();
      final r = await tool(code, 'request_delete', {'page_id': nb.currentId, 'reason': 'empty'});
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      expect((r as AiLinkStewardDone).result['message'], 'Written to Inbox.md; there is no steward inbox, so the user deletes by hand.');
      final text = inboxMd().readAsStringSync().replaceAll('\r\n', '\n');
      expect(text, contains(' · Mine (steward)\n'));
      expect(text, contains('Delete request: page '));
      expect(text, contains('(${nb.currentId})'));
      expect(text, contains('type: delete_request'));
      expect(text, contains('reason: empty'));
      expect(text, contains('source: page:${nb.currentId}'));
    });

    test('a steward inbox box that is conflicted or switched off gives today\'s error and never falls back to Inbox.md', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      await nb.flush();
      final before = inboxMd().readAsBytesSync();
      final inbox = nb.current!.page.node(boxOf(stewardInboxTypeId)!)! as BoxRecord;
      nb.current!.applyExternal(nb.current!.page.replaceNode(inbox.withConflicts([BoxConflict.other(node: inbox.toRaw(), at: 1)])));
      await nb.flush();
      var r = await tool(code, 'request_delete', {'page_id': nb.currentId, 'reason': 'empty'});
      expect(r.ok, isFalse, reason: '$r');
      expect(inboxMd().readAsBytesSync(), before);
      // Switched off on the page: the steward itself is refused.
      nb.current!.applyExternal(nb.current!.page.replaceNode(inbox));
      nb.current!.updateMeta(nb.current!.page.meta.withBoxType(stewardInboxTypeId, false));
      await nb.flush();
      r = await tool(code, 'request_delete', {'page_id': nb.currentId, 'reason': 'empty'});
      expect(r.ok, isFalse, reason: '$r');
      expect(inboxMd().readAsBytesSync(), before);
    });

    test('a steward inbox box removed between routing and the job answers noBox', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final id = boxOf(stewardInboxTypeId)!;
      // Routing found the box; it is gone by the time the job runs.
      nb.stewardJobQueuedHook = (_) async {
        nb.stewardJobQueuedHook = null;
        nb.current!.delete(id);
      };
      final r = await tool(code, 'request_delete', {'page_id': nb.currentId, 'reason': 'empty'});
      nb.stewardJobQueuedHook = null;
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.noBox);
    });

    test('a page that can\'t be read now might hold the steward inbox box: request_delete answers busy and never falls back to Inbox.md (R-6)', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      // Move the inbox box to a second page, close it, and damage its file.
      final inboxId = boxOf(stewardInboxTypeId)!;
      final inboxNode = nb.current!.page.node(inboxId)! as BoxRecord;
      final first = nb.currentId!;
      nb.current!.delete(inboxId);
      await nb.flush();
      final second = await nb.createPage(binderPath: binderPath);
      await nb.open(second);
      nb.current!.insertBox(inboxNode);
      await nb.flush();
      await nb.open(first);
      await nb.flush();
      final f = File('$binderPath/$second.canvas');
      final before = inboxMd().readAsBytesSync();
      f.writeAsStringSync('{ not a page');
      final r = await tool(code, 'request_delete', {'page_id': first, 'reason': 'empty'});
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(r.message, "The steward inbox can't be read now. Try again later.");
      expect(inboxMd().readAsBytesSync(), before);
    });

    test('R-4: a running dismiss and filing of md-<H> succeed, filing makes the marked box with the derived id', () async {
      final (code, text) = await withEntry('Sort me out');
      final id = idOf(text);
      final dismissed = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'dismissed'});
      expect(dismissed.ok, isTrue, reason: '$dismissed');
      expect(inboxState().record(id.substring(3))!.status, 'dismissed');
      final filed = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId});
      expect(filed.ok, isTrue, reason: '$filed');
      final rec = inboxState().record(id.substring(3))!;
      expect(rec.status, 'filed');
      expect(rec.filed.single.box, inboxFileBoxId(id.substring(3), nb.currentId!));
    });

    // Revokes [code] on the open page's steward box (a synced revocation).
    void revoke(String code) {
      final box = nb.current!.page.node(boxOf(stewardBoxTypeId)!)! as BoxRecord;
      final revoked = StewardBoxData.decode(box.data!.decode()).withRevoked([parseAiToken(code)!.id]);
      nb.current!.applyExternal(
        nb.current!.page.replaceNode(box.withContent(data: RawJson.encode(revoked.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'rv')),
      );
    }

    test('a steward filing writes no filing record: none at the page write, none after a busy publish, nothing owed, cleanup not blocked (E)', () async {
      final (code, text) = await withEntry('No record');
      final id = idOf(text);
      final h = id.substring(3);
      final during = <bool>[];
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') during.add(inboxState().record(h)?.filing == null);
      };
      // A page publish that fails (busy): nothing was written, so nothing is left.
      nb.syncHook = (p, _) async {
        if (p == 'closed-update-read') throw const NotebookException('busy');
      };
      final busy = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId});
      nb.syncHook = null;
      expect(busy.ok, isFalse);
      expect(inboxState().record(h)?.filing, isNull);
      expect(await nb.inboxWorkOwed(binderPath), isFalse);
      // The same entry can still be dismissed (nothing is left to block it).
      expect((await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'dismissed'})).ok, isTrue);
      // A filing that succeeds never has a record either.
      final text2 = entryOf('2026-12-15T10:00:00Z', 'Second');
      inboxMd().writeAsStringSync('${inboxMd().readAsStringSync()}\n$text2');
      final h2 = idOf(text2).substring(3);
      final ok = await tool(code, 'update_inbox_entry', {'entry_id': idOf(text2), 'status': 'filed', 'page_id': nb.currentId});
      nb.inboxSeamForTest = null;
      expect(ok.ok, isTrue, reason: '$ok');
      expect(during, [true]);
      expect(inboxState().record(h2)!.status, 'filed');
      expect(inboxState().record(h2)!.filing, isNull);
    });

    test('a code revoked between the page publish and the filed write: filed is not written (E, steward)', () async {
      final (code, text) = await withEntry('Revoke mid-way');
      final id = idOf(text);
      final h = id.substring(3);
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') revoke(code);
      };
      final r = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId});
      nb.inboxSeamForTest = null;
      expect(r.ok, isFalse);
      expect(inboxState().record(h)?.status, isNull, reason: 'no filed record after the revocation');
      expect(inboxState().record(h)?.filing, isNull);
    });

    test('a foreign box at the derived id answers notWritable with the text, not busy (E, steward)', () async {
      final (code, text) = await withEntry('Foreign box');
      final id = idOf(text);
      final h = id.substring(3);
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      final foreign = BoxRecord.create(
        id: inboxFileBoxId(h, nb.currentId!),
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 100),
        data: RawJson.encode(codec.encode(codec.create())),
        snapshotText: '',
        rev: 'r',
      );
      await nb.flush();
      final f = File('$binderPath/${nb.currentId}.canvas');
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).insertNode(foreign)));
      final r = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId});
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.notWritable);
      expect(r.message, contains('A box with this id already exists on this page'));
      expect(inboxState().record(h)?.status, isNull);
    });

    test('a steward filing onto the closed page that holds the steward box succeeds, and a revocation there still stops it (E)', () async {
      final (code, text) = await withEntry('Onto the steward page');
      final id = idOf(text);
      final stewardPage = nb.currentId!;
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      expect(nb.currentId, isNot(stewardPage));
      final r = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': stewardPage});
      expect(r.ok, isTrue, reason: '$r');
      expect(inboxState().record(id.substring(3))!.status, 'filed');
      // The revocation written to the saved page before the publish refuses it.
      final text2 = entryOf('2026-12-15T10:00:00Z', 'Second');
      inboxMd().writeAsStringSync('${inboxMd().readAsStringSync()}\n$text2');
      final f = File('$binderPath/$stewardPage.canvas');
      var page = readPage(f.readAsStringSync());
      final box = page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId);
      final revoked = StewardBoxData.decode(box.data!.decode()).withRevoked([parseAiToken(code)!.id]);
      page = page.replaceNode(box.withContent(data: RawJson.encode(revoked.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'rv'));
      f.writeAsStringSync(writePage(page));
      final denied = await tool(code, 'update_inbox_entry', {'entry_id': idOf(text2), 'status': 'filed', 'page_id': stewardPage});
      expect(denied.ok, isFalse);
      expect(inboxState().record(idOf(text2).substring(3))?.status, isNull);
    });

    test('codex R-4: a steward dismiss of a reopened entry (its filed box gone) takes effect', () async {
      final (code, text) = await withEntry('Filed, box deleted, dismissed');
      final id = idOf(text);
      final h = id.substring(3);
      expect((await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId})).ok, isTrue);
      await nb.flush();
      final f = File('$binderPath/${nb.currentId}.canvas');
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, nb.currentId!))));
      expect((await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'dismissed'})).ok, isTrue);
      expect(inboxState().record(h)!.status, 'dismissed');
      expect((await nb.refreshInbox(binderPath, pass: false)).items.firstWhere((i) => i.hash == h).unfiled, 0);
    });

    for (final (name, restrict) in [
      ('disallows note boxes', (NotedPage p) => p.withMeta(p.meta.withBoxType('noted.note', false))),
      ('is Guarded', (NotedPage p) => p.withMeta(p.meta.withAiAccess(AiAccess.guarded))),
    ]) {
      test('codex R-2: a steward filing onto a closed target whose file now $name writes nothing', () async {
        final (code, text) = await withEntry('Restricted target');
        final id = idOf(text);
        final target = await nb.createPage(binderPath: binderPath);
        await nb.open(nb.currentId!);
        await nb.flush();
        final file = File('$binderPath/$target.canvas');
        // The header changed on disk (a sync); the notebook's metadata has not caught up.
        file.writeAsStringSync(writePage(restrict(readPage(file.readAsStringSync()))));
        final before = file.readAsBytesSync();
        final r = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': target});
        expect(r.ok, isFalse, reason: '$r');
        expect(file.readAsBytesSync(), before);
        expect(inboxState().record(id.substring(3))?.status, isNull);
      });
    }

    test('codex R-1: an append lost after the publish, with no pending record, is answered busy, never done', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      nb.inboxSeamForTest = (s) {
        if (s == 'published') {
          // The code is withdrawn (so no pending is written) and a stale outside save puts the old file back.
          revoke(code);
          inboxMd().writeAsStringSync('$inboxHeaderLine\n');
        }
      };
      final r = await tool(code, 'add_inbox_entry', {'text': 'Lost for good', 'type': 'finding'});
      nb.inboxSeamForTest = null;
      expect(r, isA<AiLinkError>(), reason: 'neither the file nor a pending record holds it: $r');
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(inboxState().pending, isEmpty);
    });

    test('a code revoked between the append and its pending record: no pending is written (B, steward)', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      nb.inboxSeamForTest = (s) {
        if (s == 'published') revoke(code);
      };
      await tool(code, 'add_inbox_entry', {'text': 'Revoked after', 'type': 'finding'});
      nb.inboxSeamForTest = null;
      expect(inboxState().pending, isEmpty);
    });

    test('R-9: the box a steward files is the steward\'s (it can edit and replace it); a box the user filed at the same id is not (E)', () async {
      final (code, text) = await withEntry('Mine to edit');
      final id = idOf(text);
      final page = nb.currentId!;
      final made = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': page});
      final box = (made as AiLinkStewardDone).result['box']! as String;
      final edit = await tool(code, 'edit_box', {'page_id': page, 'box_id': box, 'content': 'second thoughts', 'mode': 'replace'});
      expect(edit.ok, isTrue, reason: 'the steward owns the box it filed: $edit');
      // The same entry filed by the user (a second one), on the same page.
      final text2 = entryOf('2026-12-15T10:00:00Z', 'User filed');
      inboxMd().writeAsStringSync('${inboxMd().readAsStringSync()}\n$text2');
      final h2 = idOf(text2).substring(3);
      await nb.inboxFileToPage(binderPath, h2, page);
      final userBox = inboxFileBoxId(h2, page);
      expect(nb.current!.page.node(userBox), isNotNull);
      final denied = await tool(code, 'edit_box', {'page_id': page, 'box_id': userBox, 'content': 'x', 'mode': 'append'});
      expect(denied.ok, isFalse, reason: 'a user-filed box is never the steward\'s: $denied');
    });

    test('R-9: a user filing accepts the box a steward filed and leaves its owner unchanged', () async {
      final (code, text) = await withEntry('Filed by both');
      final id = idOf(text);
      final h = id.substring(3);
      final page = nb.currentId!;
      final made = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': page});
      final box = (made as AiLinkStewardDone).result['box']! as String;
      String? ownerOf() => jsonEncode(((nb.current!.page.node(box)! as BoxRecord).data!.decode() as Map)[boxSettingsKey]);
      final before = ownerOf();
      expect(before, contains('owner'));
      // The record is dropped (a sync of an older binder file), then the user files it again.
      nb.inboxSeamForTest = null;
      await nb.inboxFileToPage(binderPath, h, page);
      expect(ownerOf(), before, reason: 'the owner never changes');
      expect(inboxState().record(h)!.status, 'filed');
      expect(nb.current!.page.nodes.whereType<BoxRecord>().where((b) => b.id == box), hasLength(1));
    });

    test('own publishes of one page are counted: one ending does not clear the marker of another still running', () {
      expect(nb.stewardIsPublishing('p'), isFalse);
      nb.stewardPublishBegin('p');
      nb.stewardPublishBegin('p');
      nb.stewardPublishEnd('p');
      expect(nb.stewardIsPublishing('p'), isTrue, reason: 'the second publish is still running');
      expect(nb.stewardIsPublishing('q'), isFalse);
      nb.stewardPublishEnd('p');
      expect(nb.stewardIsPublishing('p'), isFalse);
    });

    test('R-6: a pull-only binder is still walked: its steward inbox box is found and nothing is counted as unreadable', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.flush();
      final binderId = nb.binders.single.binder!.id;
      nb.dispose();
      nb = Notebook(
        PageStore(Directory('${data.path}/pages')),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/binders.json'),
        aiAccess: service,
        readOnlyRoots: [binderPath],
      );
      await nb.load();
      var unreadable = 0;
      final found = await nb.binderBoxesForTest(binderId, stewardInboxTypeId, onUnreadable: (_) => unreadable++);
      expect(found, hasLength(1), reason: 'reading a pull-only binder is allowed');
      expect(unreadable, 0);
    });

    test('R-7: a code revoked while the append waits for the folder lock: nothing lands in Inbox.md, and the denial is not retried', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      final before = inboxMd().readAsBytesSync();
      var locked = 0;
      nb.inboxSeamForTest = (s) {
        if (s == 'publish-locked') {
          locked++;
          revoke(code);
        }
      };
      final r = await tool(code, 'add_inbox_entry', {'text': 'Too late', 'type': 'finding'});
      nb.inboxSeamForTest = null;
      expect(r.ok, isFalse, reason: '$r');
      expect(locked, 1, reason: 'a denial is not retried as a content collision');
      expect(inboxMd().readAsBytesSync(), before);
      expect(inboxState().pending, isEmpty);
    });

    test('R-7: a code revoked while the dismiss waits for the folder lock: the binder file is not written', () async {
      final (code, text) = await withEntry('Dismiss too late');
      final id = idOf(text);
      final binderFile = File('$binderPath/$binderFileName');
      final before = binderFile.readAsBytesSync();
      var locked = 0;
      nb.inboxSeamForTest = (s) {
        if (s == 'state-locked') {
          locked++;
          revoke(code);
        }
      };
      final r = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'dismissed'});
      nb.inboxSeamForTest = null;
      expect(r.ok, isFalse, reason: '$r');
      expect(locked, 1);
      expect(binderFile.readAsBytesSync(), before);
      expect(inboxState().record(id.substring(3))?.status, isNull);
    });

    test('a box_id is recorded only once that box is found on that page with the marker', () async {
      final (code, text) = await withEntry('Needs a box');
      final id = idOf(text);
      final missing = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId, 'box_id': 'nope'});
      expect((missing as AiLinkError).code, AiLinkCode.noBox);
      expect(inboxState().record(id.substring(3))?.filed ?? const [], isEmpty);
      final made = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId});
      final box = (made as AiLinkStewardDone).result['box']! as String;
      final again = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'filed', 'page_id': nb.currentId, 'box_id': box});
      expect(again.ok, isTrue, reason: '$again');
    });

    test('a user filing in progress answers busy to a steward update', () async {
      final (code, text) = await withEntry('Mid-filing');
      final id = idOf(text);
      nb.inboxSeamForTest = (s) {
        if (s == 'filing-written') throw StateError('kill');
      };
      await expectLater(nb.inboxFileToPage(binderPath, id.substring(3), nb.currentId!), throwsStateError);
      nb.inboxSeamForTest = null;
      final r = await tool(code, 'update_inbox_entry', {'entry_id': id, 'status': 'dismissed'});
      expect((r as AiLinkError).code, AiLinkCode.busy);
    });

    test('the steward order: publish, read back, then pending last', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      final seen = <String>[];
      nb.inboxSeamForTest = (s) {
        seen.add(s);
        if (s == 'published') {
          expect(inboxMd().readAsStringSync(), contains('Ordered'));
          expect(inboxState().pending, isEmpty, reason: 'pending is written last');
        }
      };
      expect((await tool(code, 'add_inbox_entry', {'text': 'Ordered', 'type': 'finding'})).ok, isTrue);
      nb.inboxSeamForTest = null;
      expect(seen, ['publish-locked', 'published', 'read-back', 'state-locked']);
      expect(inboxState().pending, isNotEmpty);
    });

    test('no usable Inbox.md: each answer and its text (reviewer 8)', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      Future<AiLinkError> add() async => (await tool(code, 'add_inbox_entry', {'text': 'x', 'type': 'finding'})) as AiLinkError;
      final good = inboxMd().readAsBytesSync();
      // Headerless and not adopted.
      inboxMd().writeAsStringSync('plain text\n');
      var e = await add();
      expect(e.code, AiLinkCode.notWritable);
      expect(e.message, "This binder's Inbox.md isn't a Noted inbox. Choose 'Use Inbox.md as the inbox' in Noted.");
      // Newer format.
      inboxMd().writeAsStringSync('<!-- noted-inbox 99: x -->\n');
      e = await add();
      expect(e.code, AiLinkCode.notWritable);
      expect(e.message, 'Inbox.md is from a newer Noted. Update Noted.');
      // Not UTF-8.
      inboxMd().writeAsBytesSync([...good, 0xFF, 0xFE]);
      e = await add();
      expect(e.code, AiLinkCode.notWritable);
      // Over 1 MB unfiled.
      inboxMd().writeAsStringSync('${String.fromCharCodes(good)}\n## 2026-12-15T09:00:00Z · Big\n\n${'x' * 1100000}\n');
      e = await add();
      expect(e.code, AiLinkCode.notWritable);
      expect(e.message, inboxFullText);
      // Deleted after it was created: A does not recreate it, so busy.
      inboxMd().deleteSync();
      e = await add();
      expect(e.code, AiLinkCode.busy);
      expect(e.message, "The inbox can't be written now. Try again later.");
    });

    test('a revoked code is refused before any write (revocation seam)', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.inboxPass(binderPath);
      final box = nb.current!.page.node(boxOf(stewardBoxTypeId)!)! as BoxRecord;
      final revoked = StewardBoxData.decode(box.data!.decode()).withRevoked([parseAiToken(code)!.id]);
      nb.current!.applyExternal(
        nb.current!.page.replaceNode(box.withContent(data: RawJson.encode(revoked.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'rv')),
      );
      await nb.flush();
      final before = inboxMd().readAsBytesSync();
      final r = await tool(code, 'add_inbox_entry', {'text': 'late', 'type': 'finding'});
      expect(r.ok, isFalse);
      expect(inboxMd().readAsBytesSync(), before);
    });
  });
}

// A coordinator that pauses before the body of a publish of a temporary page
// file (a move intent on a `.tmp` file) and runs [duringWait] in the pause: the
// wait an iCloud coordination can take. Everything else passes straight through.
class _PausingCoordinator implements StorageCoordinator {
  void Function()? duringWait;
  bool waited = false;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    final publish = write.intents.any((i) => i.kind == CoordinationKind.move && i.path.endsWith('.tmp'));
    if (publish && duringWait != null) {
      waited = true;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      duringWait!();
    }
    return body();
  }
}
