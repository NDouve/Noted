// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/lost_publish.dart';
import 'support/notebook_folder.dart';
import 'support/spy_modules.dart';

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

  test('describe_code tells an approved Organize code as what it is, and any other as no code', () async {
    final code = await connected();
    final id = parseAiToken(code)!.id;
    Future<AiLinkResponse> describe(String code) => nb.handleAiLink(AiLinkDescribeCode(code: code, session: 's', app: 'Test'));
    List<String> logged() => [
      for (final e in service.log.entries())
        if (e.op == 'describe_code') '${e.code} ${e.result}',
    ];

    final none = (await describe(newAiToken().token)).encode();
    expect(none, AiLinkResponse.error(AiLinkCode.badCode).encode());
    // Not approved yet: it can't be told from none, and no one is asked.
    expect((await describe(code)).encode(), none);
    expect([...asked, ...logged()], isEmpty);

    expect((await tool(code, 'steward_info')).ok, isTrue);
    expect(asked, hasLength(1));
    final binder = nb.binders.single.binder!.id;
    expect((await describe(code)).encode(), AiLinkResponse.described(kind: 'binder', id: binder, role: 'organize').encode());
    expect(logged(), ['$id ok']);
    // With another secret, and once it is revoked.
    expect((await describe('${code.substring(0, code.length - 4)}AAAA')).encode(), none);
    await nb.revokeSteward(boxOf(stewardBoxTypeId)!, id);
    expect((await describe(code)).encode(), none);
    expect(logged(), ['$id ok']);
    expect(asked, hasLength(1));
  });

  test('an expired Organize code given directly is told it expired, approved or not; any other stays no code', () async {
    await nb.insertSteward();
    final box = boxOf(stewardBoxTypeId)!;
    final past = DateTime.now().subtract(const Duration(minutes: 1));
    final code = await nb.connectSteward(box, 'Mine', expires: past);
    final id = parseAiToken(code)!.id;
    Future<AiLinkResponse> describe(String code) => nb.handleAiLink(AiLinkDescribeCode(code: code, session: 's', app: 'Test'));
    Future<AiLinkResponse> read(String code) => nb.handleAiLink(AiLinkAccess(code: code, session: 's', app: 'Test', action: AiLinkAction.readPage, target: nb.currentId));
    List<String> logged() => [for (final e in service.log.entries()) '${e.op} ${e.code} ${e.result}'];
    final expired = AiLinkResponse.error(AiLinkCode.expired).encode();
    final none = AiLinkResponse.error(AiLinkCode.badCode).encode();

    // Never approved here: as a steward tool answers it, and no one is asked.
    expect((await tool(code, 'steward_info') as AiLinkError).code, AiLinkCode.expired);
    expect((await describe(code)).encode(), expired);
    expect((await read(code)).encode(), expired);
    expect(logged(), ['steward_steward_info $id expired', 'describe_code $id expired', 'read_page $id expired']);
    // Approved here before it expired.
    service.store.approveSteward(id, binder: nb.binders.single.binder!.id, box: box, closedWrites: false);
    expect((await describe(code)).encode(), expired);
    expect((await read(code)).encode(), expired);
    expect(logged(), hasLength(5));
    // With another secret, an unknown code, and once it is revoked.
    final wrong = '${code.substring(0, code.length - 4)}AAAA';
    final unknown = newAiToken().token;
    for (final other in [wrong, unknown]) {
      expect((await describe(other)).encode(), none);
      expect((await read(other)).encode(), none);
    }
    await nb.revokeSteward(box, id);
    expect((await describe(code)).encode(), none);
    expect((await read(code)).encode(), none);
    expect(logged(), hasLength(5));
    expect(asked, isEmpty);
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

  // Area invariants R-5: the steward box's page is closed and its file changed.
  for (final way in [
    'its own header, as just read',
    'a page above',
    'the binder',
    // R-1: a sync moved the page, and the list hasn't got it there yet.
    'the page it was moved under on disk',
    'its move on disk under a page not listed yet',
  ]) {
    test('a steward box whose type is off by $way: its code is not found and it is not decoded', () async {
      final folder = await Directory('${root.path}/Legacy').create();
      final counted = Notebook(
        PageStore(await Directory('${data.path}/counted').create()),
        ModuleRegistry()
          ..register(const NoteModule(), alwaysOn: true, isDefault: true)
          ..register(const StewardBoxModule(codec: SpyCodec<StewardBoxData>(stewardBoxTypeId, StewardBoxCodec())))
          ..register(StewardInboxModule()),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/counted.json'),
        aiAccess: service,
      );
      addTearDown(() async {
        await counted.flush();
        counted.dispose();
      });
      await counted.load();
      final path = (await counted.addBinder(folder.path)).path;
      await counted.setBinderAiAccess(path, AiAccess.open);
      final parent = await counted.createPage(binderPath: path);
      final page = await counted.createPage(binderPath: path, parentId: parent);
      final strict = await counted.createPage(binderPath: path);
      await counted.setBoxType(strict, stewardBoxTypeId, false);
      await counted.open(page);
      // As an earlier Noted left it: the code is in the box, not in the binder file.
      const box = 'stw', id = '3200000000000001';
      final code = StewardCode.entry(
        id: id,
        label: 'Mine',
        hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
        created: DateTime.utc(2026),
        binder: counted.binders.firstWhere((s) => s.path == path).binder!.id,
        box: box,
      );
      counted.current!.insertBox(
        BoxRecord.create(
          id: box,
          typeId: stewardBoxTypeId,
          dataVersion: 1,
          bounds: const Bounds(0, 0, 300, 100),
          data: RawJson.encode(StewardBoxData.empty().withCode(code).json),
          snapshotText: '',
          rev: 'r-stw',
        ),
      );
      await counted.flush();
      await counted.open(parent);
      final found = await counted.aiFindStewardCode(id);
      expect((found?.stewardId, found?.inFile), (box, false), reason: 'the code is in the box');
      expect(SpyCalls.of(stewardBoxTypeId, 'decode'), isPositive);
      final file = File('$path/$page.canvas');
      switch (way) {
        case 'a page above':
          await counted.setBoxType(parent, stewardBoxTypeId, false);
        case 'the binder':
          await counted.setBinderBoxType(path, stewardBoxTypeId, false);
        case 'the page it was moved under on disk' || 'its move on disk under a page not listed yet':
          final p = readPage(file.readAsStringSync());
          final to = way.startsWith('its move') ? newId() : strict;
          if (to != strict) File('$path/$to.canvas').writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: to, title: '', order: 9).withBoxType(stewardBoxTypeId, false))));
          file.writeAsStringSync(writePage(p.withMeta(p.meta.withParent(to))));
        default:
          final p = readPage(file.readAsStringSync());
          file.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(stewardBoxTypeId, false))));
      }
      final before = file.readAsBytesSync();
      SpyCalls.reset();
      expect(await counted.aiFindStewardCode(id), isNull);
      expect(SpyCalls.total(stewardBoxTypeId), 0);
      expect(file.readAsBytesSync(), before);
    });
  }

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

  // R-1: a sync moved the page, and the notebook hasn't listed it there yet.
  group('a page moved on disk, the watcher not run yet', () {
    File fileOf(String id) => File('$binderPath/$id.canvas');
    void moveOnDisk(String id, String parent) {
      final p = readPage(fileOf(id).readAsStringSync());
      fileOf(id).writeAsStringSync(writePage(p.withMeta(p.meta.withParent(parent))));
    }

    for (final listed in [true, false]) {
      final where = listed ? 'under a page that turns the type off' : 'under a page not listed yet';
      for (final (op, args, type) in [
        ('create_flow_box', <String, Object?>{'ops': <Object?>[]}, flowTypeId),
        ('create_ai_box', <String, Object?>{}, aiBoxTypeId),
      ]) {
        test('$where: $op is refused, the file unchanged', () async {
          final code = await connected();
          expect((await tool(code, 'steward_info')).ok, isTrue);
          // From under another page: the old chain is whole without the new parent.
          final was = await nb.createPage(binderPath: binderPath);
          final target = await nb.createPage(binderPath: binderPath, parentId: was);
          final strict = await nb.createPage(binderPath: binderPath);
          await nb.setBoxType(strict, type, false);
          await nb.flush();
          final arriving = newId();
          if (!listed) {
            final m = PageMeta.create(id: arriving, title: '', order: 9).withAiAccess(AiAccess.guarded).withBoxType(type, false);
            fileOf(arriving).writeAsStringSync(writePage(NotedPage.create(m)));
          }
          moveOnDisk(target, listed ? strict : arriving);
          final before = fileOf(target).readAsBytesSync();
          final r = await tool(code, op, {'page_id': target, ...args});
          expect(r, isA<AiLinkError>(), reason: '$r');
          expect((r as AiLinkError).code, listed ? AiLinkCode.notWritable : AiLinkCode.noBox);
          expect(fileOf(target).readAsBytesSync(), before);
        });
      }
    }

    test('under a Guarded page: the steward does not reach it', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      // From under another page: the old chain is whole without the new parent.
      final was = await nb.createPage(binderPath: binderPath);
      final target = await nb.createPage(binderPath: binderPath, parentId: was);
      final guarded = await nb.createPage(binderPath: binderPath);
      await nb.setAiAccess(guarded, AiAccess.guarded);
      await nb.flush();
      moveOnDisk(target, guarded);
      final before = fileOf(target).readAsBytesSync();
      final r = await tool(code, 'create_box', {'page_id': target, 'content': 'x'});
      expect(r, isA<AiLinkError>(), reason: '$r');
      expect((r as AiLinkError).code, AiLinkCode.noBox);
      expect(fileOf(target).readAsBytesSync(), before);
    });

    // What the notebook can't rule out counts as a page that allows nothing; only
    // a page that is surely in no folder ends the chain (0027).
    group('under a page not listed yet: a tracker is off', () {
      late String target, to;
      setUp(() => to = newId());

      // What the notebook says of a tracker on [target], moved under [to] on disk.
      bool trackers() => nb.aiMergeTypeAllowed(
        target,
        flowTypeId,
        page: NotedPage.create(readPage(File(nb.pageFileForTest(target)!).readAsStringSync()).meta.withParent(to)),
      );

      final ways = <String, void Function(String path)>{
        'its file is there': (path) => File(path).writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: to, title: '', order: 9)))),
        'only its stub is there, not downloaded': (path) => File('${File(path).parent.path}/${stubNameOf('$to.canvas')}').writeAsStringSync(''),
        'something that is no file is there': (path) => Directory(path).createSync(),
        // A look at it fails (too many links), which says nothing of the page.
        if (!Platform.isWindows) 'its file can\'t be looked at': (path) => Link(path).createSync(path),
      };
      for (final MapEntry(key: way, value: put) in ways.entries) {
        test('$way, in the binder', () async {
          target = await nb.createPage(binderPath: binderPath, parentId: await nb.createPage(binderPath: binderPath));
          await nb.flush();
          expect(trackers(), isTrue, reason: 'in no folder yet: the chain ends');
          put('$binderPath/$to.canvas');
          expect(trackers(), isFalse);
        });

        test('$way, in another folder of pages in no binder', () async {
          final other = await Directory('${root.path}/Other').create();
          await nb.addStandaloneFolder(other.path);
          target = await nb.createPage(parentId: await nb.createPage());
          await nb.flush();
          expect(trackers(), isTrue, reason: 'in no folder yet: the chain ends');
          put('${other.path}/$to.canvas');
          expect(trackers(), isFalse);
        });
      }

      for (final inBinder in [true, false]) {
        test('its file is surely in no folder, ${inBinder ? 'in the binder' : 'in no binder'}: the chain ends there, and AI access stays Guarded', () async {
          final at = inBinder ? binderPath : null;
          final open = await nb.createPage(binderPath: at);
          await nb.setAiAccess(open, AiAccess.open);
          target = await nb.createPage(binderPath: at, parentId: open);
          await nb.flush();
          final m = readPage(File(nb.pageFileForTest(target)!).readAsStringSync()).meta;
          expect(nb.accessAsReadForTest(m), AiAccess.open);
          expect(trackers(), isTrue);
          expect(nb.accessAsReadForTest(m.withParent(to)), AiAccess.guarded);
          expect(nb.accessAsReadForTest(m.withParent(to).withAiAccess(AiAccess.open)), AiAccess.guarded);
        });
      }

      test('another folder of pages in no binder can\'t be looked in', () async {
        final other = await Directory('${root.path}/Other').create();
        await nb.addStandaloneFolder(other.path);
        target = await nb.createPage(parentId: await nb.createPage());
        final inBinder = await nb.createPage(binderPath: binderPath, parentId: await nb.createPage(binderPath: binderPath));
        await nb.flush();
        expect(trackers(), isTrue);
        other.renameSync('${root.path}/Away');
        expect(trackers(), isFalse);
        // A binder's pages are in its own folder only.
        target = inBinder;
        expect(trackers(), isTrue);
      });
    });
  });

  // Each chain is judged by itself: joined, one's Open top would stand for the other.
  test('a page in no binder, moved on disk: the strictest of where it was and where it is', () async {
    final plain = await nb.createPage();
    final open = await nb.createPage();
    await nb.setAiAccess(open, AiAccess.open);
    final guarded = await nb.createPage();
    await nb.setAiAccess(guarded, AiAccess.guarded);
    final page = await nb.createPage(parentId: plain);
    final underOpen = await nb.createPage(parentId: open);
    final top = await nb.createPage();
    await nb.setAiAccess(top, AiAccess.open);
    await nb.flush();
    AiAccess asRead(String id, String? parent, [AiAccess? own]) {
      final m = readPage(File(nb.pageFileForTest(id)!).readAsStringSync()).meta.withParent(parent);
      return nb.accessAsReadForTest(own == null ? m : m.withAiAccess(own));
    }

    // From under a page without a choice (Guarded) to under an Open one, and back.
    expect(asRead(page, open), AiAccess.guarded);
    expect(asRead(underOpen, open), AiAccess.open);
    expect(asRead(underOpen, plain), AiAccess.guarded);
    // To the top level, with an Open choice of its own.
    expect(asRead(underOpen, null, AiAccess.open), AiAccess.open);
    expect(asRead(page, null, AiAccess.open), AiAccess.guarded);
    expect(asRead(underOpen, null, AiAccess.privileged), AiAccess.privileged);
    // From the top level.
    expect(asRead(top, null), AiAccess.open);
    expect(asRead(top, guarded), AiAccess.guarded);
    // Under a page that isn't there.
    expect(asRead(underOpen, newId()), AiAccess.guarded);
    // Once the list knows it, the new place alone counts.
    await nb.move(page, parentId: open);
    expect(asRead(page, open), AiAccess.open);
  });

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
    final r = await tool(code, 'add_inbox_entry', {'text': 'x', 'type': 'finding'});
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

  group('a publish that landed, was replaced and lost its answer', () {
    String theirs(String mine) {
      final p = readPage(mine);
      return writePage(p.withMeta(p.meta.withTitle('${p.meta.title} theirs')));
    }

    for (final saysTaken in [false, true]) {
      final how = saysTaken ? 'says taken' : 'throws';
      test('create_page ($how): unsure, never "busy", which would make a second page', () async {
        final code = await connected();
        expect((await tool(code, 'steward_info')).ok, isTrue);
        await nb.flush();
        final sent = loseNextPublish((to) => to.endsWith('.canvas'), Lost.replaced, saysTaken: saysTaken, newer: theirs);
        final r = await tool(code, 'create_page', {'title': 'New'});
        expect((r as AiLinkError).message, 'The page may have been created. List the binder before trying again.');
        expect(sent, hasLength(1));
        expect(readPage(File(sent.single).readAsStringSync()).meta.title, 'New theirs');
      });

      test('rename_page of a closed page ($how): unsure, and applied once', () async {
        final code = await connected();
        expect((await tool(code, 'steward_info')).ok, isTrue);
        final stewardPage = nb.currentId!;
        final target = await nb.createPage(binderPath: binderPath);
        await nb.open(stewardPage);
        await nb.flush();
        final sent = loseNextPublish((to) => to.endsWith('$target.canvas'), Lost.replaced, saysTaken: saysTaken, newer: theirs);
        final r = await tool(code, 'rename_page', {'page_id': target, 'title': 'X'});
        expect((r as AiLinkError).message, aiPublicationUnsureText);
        expect(sent, hasLength(1));
        expect(readPage(File(sent.single).readAsStringSync()).meta.title, 'X theirs');
      });
    }
  });

  group('a publish without an answer', () {
    for (final (lost, saysTaken) in [(Lost.landed, false), (Lost.landed, true), (Lost.notLanded, false)]) {
      final how = '${lost.name}, ${saysTaken ? 'says taken' : 'throws'}';
      List<String> files() => [for (final e in Directory(binderPath).listSync()) if (e.path.endsWith('.canvas')) e.path];

      test('create_page ($how): one page, or a failure and none', () async {
        final code = await connected();
        expect((await tool(code, 'steward_info')).ok, isTrue);
        await nb.flush();
        final before = files().length;
        final sent = loseNextPublish((to) => to.endsWith('.canvas'), lost, saysTaken: saysTaken);
        final made = tool(code, 'create_page', {'title': 'New'});
        if (lost == Lost.landed) {
          expect((await made).ok, isTrue);
        } else {
          // Nothing says that it didn't land, whatever the folder shows now.
          final r = await made;
          expect((r as AiLinkError).message, 'The page may have been created. List the binder before trying again.');
        }
        expect(sent, hasLength(1));
        expect(files(), hasLength(before + (lost == Lost.landed ? 1 : 0)));
      });

      test('rename_page of a closed page ($how): applied once', () async {
        final code = await connected();
        expect((await tool(code, 'steward_info')).ok, isTrue);
        final stewardPage = nb.currentId!;
        final target = await nb.createPage(binderPath: binderPath);
        await nb.open(stewardPage);
        await nb.flush();
        final sent = loseNextPublish((to) => to.endsWith('$target.canvas'), lost, saysTaken: saysTaken);
        expect((await tool(code, 'rename_page', {'page_id': target, 'title': 'X'})).ok, isTrue);
        expect(sent, hasLength(lost == Lost.landed ? 1 : 2));
        expect(readPage(File(sent.last).readAsStringSync()).meta.title, 'X');
      });
    }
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

  // Discovery R-3: the publication's final check fails once (no file
  // identity) while the file holds the published page; the next read of any
  // stored file puts identity back. Verification R-3: nothing read later
  // confirms it, so each answer is the unsure one, and the file holds the
  // change once.
  test('R-3: an unconfirmed publication of a steward create and append on a closed page: unsure each time, one ID, one append', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(other);
    final file = File('$binderPath/$page.canvas');
    void failFinalCheckOnce() {
      nb.asideFinalReadHookForTest = (_) async {
        nb.asideFinalReadHookForTest = null;
        noFileStampsForTest = true;
        storedReadObserver = (_) {
          storedReadObserver = null;
          noFileStampsForTest = false;
        };
      };
    }

    addTearDown(() {
      nb.asideFinalReadHookForTest = null;
      storedReadObserver = null;
      noFileStampsForTest = false;
    });
    final beforeIds = {for (final n in readPage(file.readAsStringSync()).nodes) n.id};
    final before = beforeIds.length;
    failFinalCheckOnce();
    final made = await tool(code, 'create_box', {'page_id': page, 'content': 'one'});
    expect(made, isA<AiLinkError>(), reason: '$made');
    expect((made as AiLinkError).message, aiPublicationUnsureText);
    expect(nb.asideFinalReadHookForTest, isNull, reason: 'the final check was failed');
    final created = readPage(file.readAsStringSync());
    expect(created.nodes, hasLength(before + 1), reason: 'one box created');
    final boxId = created.nodes.map((n) => n.id).singleWhere((id) => !beforeIds.contains(id));
    failFinalCheckOnce();
    final appended = await tool(code, 'edit_box', {'page_id': page, 'box_id': boxId, 'content': 'two', 'mode': 'append'});
    expect(appended, isA<AiLinkError>(), reason: '$appended');
    expect((appended as AiLinkError).message, aiPublicationUnsureText);
    expect(nb.asideFinalReadHookForTest, isNull, reason: 'the final check was failed');
    final after = readPage(file.readAsStringSync());
    expect(after.nodes, hasLength(before + 1));
    expect((after.node(boxId)! as BoxRecord).snapshotText, 'one\ntwo', reason: 'appended once');
  });

  // The merge of a conflict copy removes it on its own time: a steward's
  // reading that listed it finds nothing there.
  test('a steward write lands when a copy is removed between the listing of the pages and its read', () async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    final copy = File('$binderPath/$page-conflict-0123abcd.canvas');
    var removed = false;
    nb.stewardJobQueuedHook = (_) async {
      File('$binderPath/$page.canvas').copySync(copy.path);
      NotebookSteward.filesListedHookForTest = (_) async {
        if (removed) return;
        removed = true;
        copy.deleteSync();
      };
    };
    addTearDown(() => NotebookSteward.filesListedHookForTest = null);
    final made = await tool(code, 'create_box', {'page_id': page, 'content': 'one'});
    expect(removed, isTrue, reason: 'the copy was listed, then gone');
    expect(made.ok, isTrue, reason: made is AiLinkError ? made.message : '$made');
  });

  // Asks for a box while [nameOf] names the file each listing finds and the
  // read after it misses: a new one for each listing, null for none.
  Future<(AiLinkResponse, int)> createWhileGone(String? Function(String page, int listing) nameOf) async {
    final code = await connected();
    expect((await tool(code, 'steward_info')).ok, isTrue);
    final page = nb.currentId!;
    final bytes = File('$binderPath/$page.canvas').readAsBytesSync();
    var listings = 0;
    void put() {
      final name = nameOf(page, listings + 1);
      if (name != null) File('$binderPath/$name').writeAsBytesSync(bytes);
    }

    nb.stewardJobQueuedHook = (_) async {
      put();
      NotebookSteward.filesListedHookForTest = (_) async {
        listings++;
        final name = nameOf(page, listings);
        if (name != null) File('$binderPath/$name').deleteSync();
        put();
      };
    };
    addTearDown(() => NotebookSteward.filesListedHookForTest = null);
    return (await tool(code, 'create_box', {'page_id': page, 'content': 'one'}), listings);
  }

  test('a copy gone at every listing: refused after the fourth', () async {
    final (made, listings) = await createWhileGone((page, n) => '$page-conflict-0000000$n.canvas');
    expect(made.ok, isFalse);
    expect(listings, 4);
  });

  // It may be absent only for a moment, and hold the steward's box.
  test("a page's own file gone between the listing and its read: refused, never listed without it", () async {
    final (made, listings) = await createWhileGone((page, n) => n == 1 ? '$page.canvas' : null);
    expect(made.ok, isFalse);
    expect(listings, 1);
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

    // Discovery 2026-12-22, R-11: the chain after a move holds the header as moved.
    test('a move to the top of the binder that would loosen is refused; one that would not goes in', () async {
      final priv = await nb.createPage(binderPath: binderPath);
      await nb.setAiAccess(priv, AiAccess.privileged);
      final y = await nb.createPage(binderPath: binderPath, parentId: priv);
      final z = await nb.createPage(binderPath: binderPath, parentId: stewardPage);
      await nb.flush();
      String? parentOf(String id) => readPage(File('$binderPath/$id.canvas').readAsStringSync()).meta.parentId;
      expect((await tool(code, 'move_page', {'page_id': y})).ok, isFalse);
      expect(parentOf(y), priv);
      final r = await tool(code, 'move_page', {'page_id': z});
      expect(r.ok, isTrue, reason: '$r');
      expect(parentOf(z), isNull);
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

    test('dismissed and filed entries do not count; an add succeeds beside them', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      fill(code, {'a': 'dismissed', 'b': 'filed', 'c': 'dismissed'}, stewardInboxMaxBytes ~/ 2);
      final r = await tool(code, 'add_inbox_entry', {'text': 'one more', 'type': 'finding'});
      expect(r.ok, isTrue, reason: '$r');
      expect(inboxData().entries, hasLength(4));
    });

    test('a full inbox refuses an add; dismissing frees it; an oversized inbox takes status updates', () async {
      final code = await connected();
      expect((await tool(code, 'steward_info')).ok, isTrue);
      fill(code, {'a': 'open', 'b': 'open'}, stewardInboxMaxBytes - 100);
      expect((await tool(code, 'add_inbox_entry', {'text': 'z', 'type': 'finding'})).ok, isFalse);
      final first = await tool(code, 'update_inbox_entry', {'entry_id': 'a', 'status': 'dismissed'});
      expect(first.ok, isTrue, reason: '$first');
      final second = await tool(code, 'update_inbox_entry', {'entry_id': 'b', 'status': 'dismissed'});
      expect(second.ok, isTrue, reason: '$second');
      expect((await tool(code, 'add_inbox_entry', {'text': 'z', 'type': 'finding'})).ok, isTrue);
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
      // A real request for a reachable page: the page list's flow is asked.
      expect((await tool(code, 'request_delete', {'page_id': open, 'reason': 'empty'})).ok, isTrue);
      final entry = (nb.modules.codecs.resolve(nb.current!.page.node(inbox)! as BoxRecord) as LiveBox).data! as StewardInboxData;
      final request = entry.entries.firstWhere((e) => e.type == 'delete_request' && e.id != 'forged');
      expect(nb.stewardDeleteTarget(inbox, request.id).box, isNull);
      await nb.deleteRequestedBySteward(inbox, request.id, '');
      expect(asked, [open]);
    });

    test('a request naming a box this device can not run says why, and keeps it', () async {
      final code = await connected();
      final c = nb.current!;
      final page = nb.currentId!;
      final inbox = boxOf(stewardInboxTypeId)!;
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 900, 300, 40));
      c.insertBox(note);
      await nb.flush();
      expect((await tool(code, 'request_delete', {'page_id': page, 'box_id': note.id, 'reason': 'old'})).ok, isTrue);
      final data = (nb.modules.codecs.resolve(c.page.node(inbox)! as BoxRecord) as LiveBox).data! as StewardInboxData;
      final request = data.entries.firstWhere((e) => e.type == 'delete_request').id;
      expect(nb.stewardDeleteTarget(inbox, request).box, note.id);
      final newer = note.withContent(data: const RawJson.trusted('{"later":[1, 2]}'), dataVersion: 99, snapshotText: '', newRev: newId());
      c.applyExternal(c.page.replaceNode(newer));
      Matcher says(String text) => throwsA(isA<NotebookException>().having((e) => e.message, 'message', text));
      await expectLater(nb.deleteRequestedBySteward(inbox, request, ''), says('This box was set up by a newer version of Noted.'));
      c.applyExternal(c.page.replaceNode(note));
      nb.modules.codecs.setEnabled('noted.note', false);
      await expectLater(nb.deleteRequestedBySteward(inbox, request, ''), says("This box can't be changed."));
      expect(c.page.node(note.id)!.toRaw(), note.toRaw());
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