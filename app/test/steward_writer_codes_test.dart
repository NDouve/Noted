// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/ai/approval_attention.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/alias_helpers.dart';
import 'support/gate_store.dart';
import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';
import 'support/user_move.dart';

// The steward creates AI boxes and asks for their Writer codes (run
// 2026-12-07-02; amends 0108, 0110/0225 and 0115): create_box with type "ai",
// and request_writer_code, which the user allows in Noted and the app answers
// with the codes, once, in the answer to that request.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String p1; // the open page: the steward box and inbox, and AI boxes
  late String p2; // a closed page
  var booted = false;
  final gates = <GateStore>[];
  final asked = <AiApprovalRequest>[];
  Future<bool> Function(AiApprovalRequest r) decide = (_) async => true;

  Future<void> boot({AiLinkTimings timings = const AiLinkTimings(), ModuleRegistry Function()? modules}) async {
    root = await Directory.systemTemp.createTemp('noted_steward_codes');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    final store = PageStore(await Directory('${data.path}/pages').create());
    nb = Notebook(
      store,
      modules?.call() ?? buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      storeFactory: (d) {
        final g = GateStore(d);
        gates.add(g);
        return g;
      },
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      aiTimings: timings,
      recoveryDirectory: Directory('${root.path}/recovery'),
    );
    asked.clear();
    gates.clear();
    decide = (_) async => true;
    nb.aiApprover = (r) {
      asked.add(r);
      return decide(r);
    };
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    p1 = await nb.createPage(binderPath: binderPath);
    p2 = await nb.createPage(binderPath: binderPath);
    await nb.open(p1);
    // What the running app keeps while it runs; a closed write needs the file.
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    booted = true;
  }

  tearDown(() async {
    if (!booted) return;
    booted = false;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  Future<AiLinkResponse> tool(String code, String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  // A connected steward whose first question (organize the binder) is answered.
  Future<String> connected() async {
    await nb.insertSteward();
    final box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
    final code = await nb.connectSteward(box, 'Mine');
    expect((await tool(code, 'steward_info')).ok, isTrue);
    asked.clear();
    return code;
  }

  Future<String> makeAi(String code, {String? page}) async {
    final r = await tool(code, 'create_ai_box', {'page_id': page ?? p1});
    return (r as AiLinkStewardDone).result['box']! as String;
  }

  Map<String, Object?> one(String page, String box, {String label = 'Research', String permission = 'append', bool closed = false}) => {
    'page_id': page,
    'box_id': box,
    'label': label,
    'permission': permission,
    'closed_writes': closed,
    'alias': testAlias(),
  };

  Future<AiLinkResponse> ask(String code, Map<String, Object?> args) => tool(code, 'request_writer_code', args);

  List<Map<String, Object?>> codesOf(AiLinkResponse r) {
    expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    return withCodes(service, [for (final e in (r as AiLinkStewardDone).result['codes']! as List) (e as Map).cast<String, Object?>()]);
  }

  // The box as its page file holds it (everything saved first).
  Future<BoxRecord> saved(String page, String box) async {
    await nb.flush();
    return readPage(File('$binderPath/$page.canvas').readAsStringSync()).node(box)! as BoxRecord;
  }

  Future<BoxSettings> settingsOf(String page, String box) async {
    final b = await saved(page, box);
    return BoxSettings.read(settingsOfData((b.data!.decode()! as Map).cast<String, Object?>()))!;
  }

  Future<AiLinkResponse> write(String token, String box, AiLinkMode mode, [String content = 'hello']) =>
      nb.handleAiLink(AiLinkWriteBox(code: token, session: 's2', app: 'Chat', box: box, mode: mode, content: content));

  NotedToolbox closedToolbox() => NotedToolbox(
    data,
    session: 'c',
    app: 'Chat',
    greetingTimeout: const Duration(milliseconds: 300),
    responseTimeout: const Duration(seconds: 5),
  );

  group('create_box type ai', () {
    test('on the open page and on a closed page: an empty AI box the code owns', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final onOpen = await makeAi(code);
      final onClosed = await makeAi(code, page: p2);
      for (final (page, box) in [(p1, onOpen), (p2, onClosed)]) {
        final b = await saved(page, box);
        expect(b.typeId, aiBoxTypeId, reason: page);
        expect(b.dataVersion, 1);
        expect((b.bounds.width, b.bounds.height), (360, 160));
        expect((b.data!.decode()! as Map).cast<String, Object?>(), stewardNewAiData(id, stewardId: (await nb.stewardView(binderPath, settle: false))!.inBinder!.id), reason: 'one empty paragraph, the steward as owner with the creating code, no legacy owner');
        final s = await settingsOf(page, box);
        expect(s.ownerCode, id);
        expect(s.stewardLevel(id), StewardLevel.organize);
      }
    });

    test('x, y, width and height are taken; bad ones are a bad request', () async {
      await boot();
      final code = await connected();
      final r = await tool(code, 'create_ai_box', {'page_id': p1, 'x': 10, 'y': 20, 'width': 500, 'height': 200});
      final b = await saved(p1, (r as AiLinkStewardDone).result['box']! as String);
      expect((b.bounds.x, b.bounds.y, b.bounds.width, b.bounds.height), (10, 20, 500, 200));
      final bad = await tool(code, 'create_ai_box', {'page_id': p1, 'width': -5});
      expect((bad as AiLinkError).code, AiLinkCode.badRequest);
    });

    test('content, ops and view are refused: an AI box starts empty', () async {
      await boot();
      final code = await connected();
      final nodes = nb.current!.page.nodes.length;
      for (final extra in <Map<String, Object?>>[
        {'content': 'x'},
        {'ops': <Object?>[]},
        {'view': 'roadmap'},
      ]) {
        final r = await tool(code, 'create_ai_box', {'page_id': p1, ...extra});
        expect((r as AiLinkError).code, AiLinkCode.badRequest, reason: '$extra');
        expect(r.message, stewardAiStartsEmptyText);
      }
      expect(nb.current!.page.nodes.length, nodes);
    });

    test('a type the page disallows, and the AI module off, are not_writable', () async {
      await boot();
      final code = await connected();
      final file = File('$binderPath/$p2.canvas');
      final p = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
      final before = file.readAsBytesSync();
      final off = await tool(code, 'create_ai_box', {'page_id': p2});
      expect((off as AiLinkError).code, AiLinkCode.notWritable);
      expect(file.readAsBytesSync(), before);
      nb.modules.codecs.setEnabled(aiBoxTypeId, false);
      final modOff = await tool(code, 'create_ai_box', {'page_id': p1});
      expect((modOff as AiLinkError).code, AiLinkCode.notWritable);
    });

    test('a page of another binder is no_box', () async {
      await boot();
      final code = await connected();
      final other = await nb.addBinder((await Directory('${root.path}/Other').create()).path);
      await nb.setBinderAiAccess(other.path, AiAccess.open);
      final far = await nb.createPage(binderPath: other.path);
      final r = await tool(code, 'create_ai_box', {'page_id': far});
      expect((r as AiLinkError).code, AiLinkCode.noBox);
    });

    test('edit_box on it is not_writable, open or closed, and the file is untouched', () async {
      await boot();
      final code = await connected();
      final onOpen = await makeAi(code);
      final onClosed = await makeAi(code, page: p2);
      await nb.flush();
      for (final (page, box) in [(p1, onOpen), (p2, onClosed)]) {
        final before = File('$binderPath/$page.canvas').readAsBytesSync();
        for (final mode in ['append', 'replace']) {
          final r = await tool(code, 'edit_box', {'page_id': page, 'box_id': box, 'content': 'x', 'mode': mode});
          expect((r as AiLinkError).code, AiLinkCode.notWritable, reason: '$page $mode');
        }
        await nb.flush();
        expect(File('$binderPath/$page.canvas').readAsBytesSync(), before);
      }
    });

    test('the owner moves and resizes it (Organize), and nothing else', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final r = await tool(code, 'move_box', {'page_id': p2, 'box_id': box, 'x': 7, 'y': 9, 'width': 300});
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      final b = await saved(p2, box);
      expect((b.bounds.x, b.bounds.y, b.bounds.width), (7, 9, 300));
    });
  });

  group('request_writer_code: the refusals, before any question', () {
    Future<void> refused(String code, Map<String, Object?> args, AiLinkCode want, {String? text}) async {
      final r = await ask(code, args);
      expect(r, isA<AiLinkError>(), reason: '$r');
      expect((r as AiLinkError).code, want, reason: r.message);
      if (text != null) expect(r.message, contains(text));
      expect(asked, isEmpty, reason: 'no question was shown');
    }

    test('an AI box the user made: not_permitted', () async {
      await boot();
      final code = await connected();
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      nb.current!.insertBox(createBox(codec, const Bounds(40, 600, 300, 100)).withId('mine'));
      await nb.flush();
      await refused(code, one(p1, 'mine'), AiLinkCode.notPermitted, text: stewardCodesNotOrganizeText);
    });

    test('a box another code made, and a box with Organize it does not have confirmed: not_permitted', () async {
      await boot();
      final code = await connected();
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final theirs = codec.decode(stewardNewAiData('00000000000000b2'), 1);
      nb.current!.insertBox(
        BoxRecord.create(
          id: 'theirs',
          typeId: aiBoxTypeId,
          dataVersion: 1,
          bounds: const Bounds(40, 700, 300, 100),
          data: RawJson.encode(codec.encode(theirs)),
          snapshotText: '',
          rev: 'r',
        ),
      );
      await nb.flush();
      await refused(code, one(p1, 'theirs'), AiLinkCode.notPermitted);
    });

    test('a note box, a missing box and an unreachable page: no_box', () async {
      await boot();
      final code = await connected();
      final note = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardInboxTypeId).id;
      await refused(code, one(p1, note), AiLinkCode.noBox);
      await refused(code, one(p1, 'nope'), AiLinkCode.noBox);
      await refused(code, one('ffffffffffffffff', 'nope'), AiLinkCode.noBox);
      final guarded = await nb.createPage(binderPath: binderPath);
      await nb.setAiAccess(guarded, AiAccess.guarded);
      await refused(code, one(guarded, 'nope'), AiLinkCode.noBox);
      final other = await nb.addBinder((await Directory('${root.path}/Other').create()).path);
      await nb.setBinderAiAccess(other.path, AiAccess.open);
      await refused(code, one(await nb.createPage(binderPath: other.path), 'nope'), AiLinkCode.noBox);
    });

    test('a type the page disallows and the module off: not_writable', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final file = File('$binderPath/$p2.canvas');
      final p = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
      final before = file.readAsBytesSync();
      await refused(code, one(p2, box), AiLinkCode.notWritable);
      expect(file.readAsBytesSync(), before);
    });


    test('a page that disallows AI boxes refuses before the box is decoded', () async {
      final spy = _SpyCodec();
      await boot(
        modules: () => ModuleRegistry()
          ..register(const NoteModule(), alwaysOn: true, isDefault: true)
          ..register(_SpyAiModule(spy))
          ..register(StewardBoxModule(codec: const StewardBoxCodec(mergeRules: mergeNoteJson)))
          ..register(const StewardInboxModule()),
      );
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final file = File('$binderPath/$p2.canvas');
      final p = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
      spy.decodes = 0;
      await refused(code, one(p2, box), AiLinkCode.notWritable);
      expect(spy.decodes, 0, reason: 'a disallowed type is never decoded');
      // The same box on a page that allows it is decoded.
      final ok = await makeAi(code);
      await refused(code, {...one(p1, ok), 'closed_writes': 'maybe'}, AiLinkCode.badRequest);
      spy.decodes = 0;
      expect(codesOf(await ask(code, one(p1, ok))), hasLength(1));
      expect(spy.decodes, greaterThan(0));
    });

    for (final shut in [false, true]) {
      test('a box marked encrypted is refused without being decoded (${shut ? 'closed' : 'open'} page; R-2 of 2026-12-29)', () async {
        final spy = _SpyCodec();
        await boot(
          modules: () => ModuleRegistry()
            ..register(const NoteModule(), alwaysOn: true, isDefault: true)
            ..register(_SpyAiModule(spy))
            ..register(StewardBoxModule(codec: const StewardBoxCodec(mergeRules: mergeNoteJson)))
            ..register(const StewardInboxModule()),
        );
        final code = await connected();
        final page = shut ? p2 : p1;
        final box = await makeAi(code, page: page);
        await nb.flush();
        final file = File('$binderPath/$page.canvas');
        final p = readPage(file.readAsStringSync());
        final marked = readNode(
          RawJson.trusted((p.node(box)! as BoxRecord).toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,')),
          fallbackId: box,
        ) as BoxRecord;
        if (shut) {
          file.writeAsStringSync(writePage(p.replaceNode(marked)));
        } else {
          nb.current!.applyExternal(nb.current!.page.replaceNode(marked));
          await nb.flush();
        }
        expect(isEncryptedBox(await saved(page, box)), isTrue);
        final before = file.readAsBytesSync();
        spy.decodes = 0;
        await refused(code, one(page, box), AiLinkCode.notWritable);
        expect(spy.decodes, 0);
        expect(file.readAsBytesSync(), before);
      });
    }

    for (final unreadable in [false, true]) {
    test('a box with ${unreadable ? 'an unreadable recorded version (area 2 R-6)' : 'a conflict'}: conflict', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      await nb.flush();
      final file = File('$binderPath/$p1.canvas');
      await nb.open(p2);
      final page = readPage(file.readAsStringSync());
      final b = page.node(box)! as BoxRecord;
      file.writeAsStringSync(
        writePage(page.replaceNode(unreadable ? withRawRecords(b, '[$newerRecord]') : b.withConflict(BoxConflict.other(node: b.toRaw(), at: 2, device: 'PC-B')))),
      );
      await refused(code, one(p1, box), AiLinkCode.conflict);
    });
    }

    test('ask-before-write on with closed_writes asked: not_writable; without closed_writes it is fine', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      await service.setAskBeforeWrite(box, true);
      await refused(code, one(p1, box, closed: true), AiLinkCode.notWritable);
      final ok = await ask(code, one(p1, box));
      expect(codesOf(ok).single['code'], isA<String>());
    });

    test('a newer settings version: not_writable', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final c = nb.current!;
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = (c.page.node(box)! as BoxRecord).data!.decode()! as Map;
      c.replaceBoxData({box: codec.decode({...d.cast<String, Object?>(), 'settings': {'v': 9}}, 1)});
      await refused(code, one(p1, box), AiLinkCode.notWritable);
    });

    test('duplicates, a malformed batch, too many boxes, a bad permission or flag: bad_request, with the index', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      await refused(code, {'boxes': [one(p1, box), one(p1, box)]}, AiLinkCode.badRequest, text: 'boxes[1]');
      await refused(code, {'boxes': [one(p1, box), 'x']}, AiLinkCode.badRequest, text: 'boxes[1]');
      await refused(code, {'boxes': <Object?>[]}, AiLinkCode.badRequest);
      await refused(code, {'boxes': List.generate(13, (i) => one(p1, 'b$i'))}, AiLinkCode.badRequest);
      await refused(code, {'boxes': [one(p1, box, permission: 'root')]}, AiLinkCode.badRequest, text: 'boxes[0]');
      await refused(code, {...one(p1, box), 'closed_writes': 'yes'}, AiLinkCode.badRequest);
      await refused(code, {...one(p1, box), 'label': '  '}, AiLinkCode.badRequest);
      await refused(code, {...one(p1, box), 'boxes': [one(p1, box)]}, AiLinkCode.badRequest);
      await refused(code, {'page_id': p1}, AiLinkCode.badRequest);
    });

    test('an alias of the kind Noted makes for its own Readers: bad_request, and nothing is issued', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      await refused(code, {...one(p1, box), 'alias': localReaderAlias(newId())}, AiLinkCode.badRequest, text: aliasReservedText);
    });

    test('the first bad box refuses the whole batch, by its index, and issues nothing', () async {
      await boot();
      final code = await connected();
      final a = await makeAi(code);
      final r = await ask(code, {'boxes': [one(p1, a), one(p1, 'nope')]});
      expect((r as AiLinkError).code, AiLinkCode.noBox);
      expect(r.message, contains('boxes[1]'));
      expect(asked, isEmpty);
      expect((await settingsOf(p1, a)).access, isNull);
    });
  });

  group('request_writer_code: the question', () {
    test('names the binder and the app; one row per box with fixed fields; Deny is the default', () async {
      await boot();
      final code = await connected();
      final a = await makeAi(code);
      final b = await makeAi(code, page: p2);
      final old = await service.connect(a, role: AiCodeRole.writer, label: 'old chat');
      expect(old, isNotEmpty);
      final r = await ask(code, {
        'boxes': [
          one(p1, a, label: 'Eval\nbot\u202E', permission: 'full', closed: true),
          one(p2, b, label: 'x' * 200),
        ],
      });
      expect(codesOf(r), hasLength(2));
      final q = asked.single;
      expect(q.message, contains('The steward of ${nb.binders.single.title}'));
      expect(q.message, contains('app "Test", as it says'));
      expect(q.message, contains('asks for Writer codes'));
      expect(q.message, isNot(contains('Eval')), reason: 'the steward\'s text is never inside the sentence');
      final rows = q.writerCodes!;
      expect(rows, hasLength(2));
      expect(rows[0].label, 'Eval bot');
      expect(rows[0].permission, AiWriterPermission.full);
      expect(rows[0].permissionText, 'Full replace');
      expect(rows[0].closedWrites, isTrue);
      expect(rows[0].replacesWriter, isTrue, reason: 'it has a live Writer');
      expect(rows[0].box, 'empty');
      expect(rows[0].page, nb.pageTitleOf(p1) ?? '');
      expect(rows[1].label.length, 80);
      expect(rows[1].replacesWriter, isFalse);
      expect(rows[1].permissionText, 'Append only');
    });

    test('Deny: not_approved, nothing issued; the code\'s next request within 30 s is refused without a question', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      decide = (_) async => false;
      final r = await ask(code, one(p1, box));
      expect((r as AiLinkError).code, AiLinkCode.notApproved);
      expect(r.message, stewardCodesRefusedText);
      expect((await settingsOf(p1, box)).access, isNull);
      expect(asked, hasLength(1));
      decide = (_) async => true;
      final again = await ask(code, one(p1, box));
      expect((again as AiLinkError).code, AiLinkCode.notApproved);
      expect(asked, hasLength(1), reason: 'no second question');
    });

    test('no answer in time is a timeout, nothing is issued, and there is no cooldown', () async {
      await boot(timings: const AiLinkTimings(approval: Duration(milliseconds: 300)));
      final code = await connected();
      final box = await makeAi(code);
      decide = (r) => Completer<bool>().future;
      final r = await ask(code, one(p1, box));
      expect((r as AiLinkError).code, AiLinkCode.timeout);
      expect((await settingsOf(p1, box)).access, isNull);
      // A missed question is not a Deny: the next request is asked again.
      asked.clear();
      decide = (_) async => true;
      final again = await ask(code, one(p1, box));
      expect(again, isNot(isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.notApproved)));
      expect(asked, hasLength(1), reason: 'asked, not refused by a cooldown');
    });

    test('the cutoff passing while the question is on screen is a timeout with one record; passed before it was shown, busy and no record', () async {
      await boot(timings: const AiLinkTimings(approval: Duration(seconds: 30), deadline: Duration(seconds: 7)));
      final code = await connected();
      final box = await makeAi(code);
      decide = (r) => Completer<bool>().future;
      final r = await ask(code, one(p1, box));
      expect((r as AiLinkError).code, AiLinkCode.timeout);
      // The record is written when the question itself ends, just after the answer.
      await realIoUntil(
        () => service.log.entries().any((e) => e.op == AiActivityOp.approvalMissed),
        'the missed approval record',
      );
      final missed = service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
      expect(missed, hasLength(1));
      expect(missed.single.extra['asked'], 'Writer codes for one box: (Append only) an empty box');
      expect(missed.single.target.kind, AiCodeTargetKind.binder);
      expect((await settingsOf(p1, box)).access, isNull);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('missed requests stay apart unless they ask the same boxes for the same permissions (0260)', () async {
      await boot(timings: const AiLinkTimings(approval: Duration(milliseconds: 100)));
      final code = await connected();
      final a = await makeAi(code);
      final b = await makeAi(code);
      decide = (r) => Completer<bool>().future;
      List<AiActivityEntry> missed() => service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
      Future<void> miss(List<Map<String, Object?>> boxes) async {
        int total() => missed().fold(0, (n, e) => n + (e.extra['count'] as int? ?? 1));
        final before = total();
        final r = await ask(code, {'boxes': boxes});
        expect((r as AiLinkError).code, AiLinkCode.timeout);
        await realIoUntil(() => total() > before, 'the missed approval record');
      }

      List<int> counts() => [for (final e in missed()) e.extra['count'] as int? ?? 1];

      // Both boxes are empty, so they read the same.
      await miss([one(p1, a)]);
      await miss([one(p1, b)]);
      expect(counts(), [1, 1], reason: 'another box with the same name');
      await miss([one(p1, a, permission: 'full')]);
      await miss([one(p1, a, closed: true)]);
      expect(counts(), [1, 1, 1, 1], reason: 'the same box, other permissions');
      await miss([one(p1, a, label: 'again')]);
      expect(counts(), [1, 1, 1, 2], reason: 'the same question again, last in the log');
      await miss([one(p1, a), one(p1, b, permission: 'edit')]);
      await miss([one(p1, b, permission: 'edit'), one(p1, a)]);
      expect(counts(), [1, 1, 1, 2, 2], reason: 'the same boxes in another order');
      expect(
        [for (final e in missed()) e.extra['asked']],
        containsAll([
          'Writer codes for one box: (Append only) an empty box',
          'Writer codes for one box: (Full replace) an empty box',
          'Writer codes for one box: (Append only, also while Noted is closed) an empty box',
          'Writer codes for 2 boxes: (Append only) an empty box, (Edit) an empty box',
        ]),
      );
    });

    test('a missed request names its boxes, and one recorded before this start is not merged with', () async {
      await boot(timings: const AiLinkTimings(approval: Duration(milliseconds: 100)));
      final code = await connected();
      final box = await makeAi(code);
      decide = (r) => Completer<bool>().future;
      List<AiActivityEntry> missed() => service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
      await ask(code, one(p1, box));
      await realIoUntil(() => missed().isNotEmpty, 'the missed approval record');
      // As an earlier run of Noted left it: the line, but not which box it was.
      final first = missed().single;
      service.log.update(first.extra['id']! as String, (e) => AiActivityEntry(
        time: e.time,
        code: e.code,
        target: e.target,
        op: e.op,
        app: e.app,
        label: e.label,
        result: e.result,
        extra: {...e.extra, 'id': 'from-before'},
      ));
      await ask(code, one(p1, box));
      await realIoUntil(() => missed().length + (missed().first.extra['count'] as int? ?? 1) > 2, 'the second record');
      expect(missed(), hasLength(2));
    });
    // Codex 2026-12-29 R-5: which box a line was about isn't saved, so a restart
    // costs a second notice, and nothing else.
    test('the same question missed before and after a restart: two notices, each dismissed alone, nothing granted', () async {
      const timings = AiLinkTimings(approval: Duration(milliseconds: 100));
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code);
      final request = one(p1, box);
      await nb.flush();
      final before = File('$binderPath/$p1.canvas').readAsStringSync();
      final codes = [for (final c in service.store.codes()) c.id];
      Future<void> miss(int notices) async {
        decide = (_) => Completer<bool>().future;
        asked.clear();
        expect((await ask(code, request) as AiLinkError).code, AiLinkCode.timeout);
        expect(asked, hasLength(1), reason: 'the user is asked');
        await realIoUntil(() => service.missedApprovals.length == notices, 'the missed approval record');
      }

      Future<void> nothingGranted() async {
        await nb.flush();
        expect(File('$binderPath/$p1.canvas').readAsStringSync(), before);
        expect([for (final c in service.store.codes()) c.id], codes);
      }

      await miss(1);
      nb.dispose();
      service.dispose();
      service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
      nb = Notebook(
        PageStore(Directory('${data.path}/pages')),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/binders.json'),
        aiAccess: service,
        aiTimings: timings,
        recoveryDirectory: Directory('${root.path}/recovery'),
      );
      nb.aiApprover = (r) {
        asked.add(r);
        return decide(r);
      };
      await nb.load();
      await nb.open(p1);
      await miss(2);
      await nothingGranted();

      final [first, second] = [for (final e in service.missedApprovals) e.extra['id']! as String];
      expect(service.missedApprovals.map((e) => (e.extra['asked'], e.extra['count'])).toSet(), hasLength(1));
      expect(service.dismissMissed(first), isTrue);
      expect(service.missedApprovals.map((e) => e.extra['id']), [second]);
      expect(service.dismissMissed(second), isTrue);
      expect(service.missedApprovals, isEmpty);
      await nothingGranted();
      // A dismissed notice is no answer: the question is asked again.
      await miss(1);
      await nothingGranted();
    });

    test('a box\'s first line can\'t pass for a permission in a missed notice', () async {
      await boot(timings: const AiLinkTimings(approval: Duration(milliseconds: 100)));
      final code = await connected();
      final box = await makeAi(code);
      final c = nb.current!;
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = ((c.page.node(box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
      final doc = Map<String, Object?>.from(d['document']! as Map);
      doc['children'] = [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': 'x" (Full replace), "y'},
            ],
          },
        },
      ];
      expect(c.replaceBoxData({box: codec.decode({...d, 'document': doc}, 1)}), 1);
      await nb.flush();
      decide = (r) => Completer<bool>().future;
      await ask(code, one(p1, box));
      List<AiActivityEntry> missed() => service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
      await realIoUntil(() => missed().isNotEmpty, 'the missed approval record');
      expect(missed().single.extra['asked'], 'Writer codes for one box: (Append only) "x\' (Full replace), \'y"');
    });

    // Regression guard for the busy answer (it passes without the change); the
    // attention asserts are the new part (N12).
    test('a cutoff already passed is busy: no question, no record, no kept flash', () async {
      await boot(timings: const AiLinkTimings(approval: Duration(seconds: 30), deadline: Duration(seconds: 3)));
      final flashes = <bool>[];
      final attention = ApprovalAttention(flash: flashes.add);
      nb.aiAttention = attention;
      final code = await connected();
      final box = await makeAi(code);
      decide = (r) => Completer<bool>().future;
      final r = await ask(code, one(p1, box));
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(asked, isEmpty);
      expect(service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed), isEmpty);
      expect(attention.missed, isFalse);
      expect(flashes.isEmpty || flashes.last == false, isTrue, reason: 'no flash is kept: $flashes');
    });

    test('a second request from the same code while one waits is busy at once', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final gate = Completer<bool>();
      decide = (_) => gate.future;
      final first = ask(code, one(p1, box));
      await realIoUntil(() => asked.isNotEmpty, 'the first question');
      final second = await ask(code, one(p1, box));
      expect((second as AiLinkError).code, AiLinkCode.busy);
      expect(asked, hasLength(1));
      gate.complete(true);
      expect(codesOf(await first).single['code'], isA<String>());
    });
  });

  group('request_writer_code: Allow', () {
    test('on the open page: a code write_box accepts within its permission and refuses beyond it', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final r = await ask(code, one(p1, box, label: 'Chat A'));
      final entry = codesOf(r).single;
      expect(entry['page'], p1);
      expect(entry['box'], box);
      final token = entry['code']! as String;
      expect(parseAiToken(token), isNotNull);
      expect(await write(token, box, AiLinkMode.append), isA<AiLinkWritten>());
      final beyond = await write(token, box, AiLinkMode.replace);
      expect((beyond as AiLinkError).code, AiLinkCode.notPermitted);
      final edit = await write(token, box, AiLinkMode.replaceAi);
      expect((edit as AiLinkError).code, AiLinkCode.notPermitted);
      // The steward's own tools still can't write the box.
      final s = await settingsOf(p1, box);
      expect(s.ownerCode, parseAiToken(code)!.id);
      expect(s.access!.writerPermission, AiWriterPermission.append);
      // The code is approved on this machine, under the settings as saved.
      final id = parseAiToken(token)!.id;
      final row = service.store.read().localRow(id)!;
      expect(row.isApproved, isTrue);
      expect(row.grantedUnder!.writerPermission, AiWriterPermission.append);
    });

    test('a code last found on a page that can not be read now is busy, not a bad code; a page that is gone is not found', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      final token = codesOf(await ask(code, one(p2, box, permission: 'full'))).single['code']! as String;
      final id = parseAiToken(token)!.id;
      await nb.flush();
      expect(await nb.aiFindCode(id), isNotNull, reason: 'found on its page; the page is remembered');
      final file = File('$binderPath/$p2.canvas');
      final good = file.readAsStringSync();
      file.writeAsStringSync('not a page file');
      await expectLater(nb.aiFindCode(id), throwsA(isA<AiLookupBusy>()), reason: 'the page may hold it');
      expect(((await write(token, box, AiLinkMode.append)) as AiLinkError).code, AiLinkCode.busy);
      file.writeAsStringSync(good);
      expect(await nb.aiFindCode(id), isNotNull);
      await userDelete(file);
      expect(await nb.aiFindCode(id), isNull, reason: 'a file that is gone holds nothing');
    });

    test('a Full code replaces; an Edit code replaces only the AI text', () async {
      await boot();
      final code = await connected();
      final a = await makeAi(code);
      final b = await makeAi(code);
      final full = codesOf(await ask(code, one(p1, a, permission: 'full'))).single['code']! as String;
      final edit = codesOf(await ask(code, one(p1, b, permission: 'edit'))).single['code']! as String;
      expect(await write(full, a, AiLinkMode.replace, 'new'), isA<AiLinkWritten>());
      expect(await write(edit, b, AiLinkMode.replaceAi, 'new'), isA<AiLinkWritten>());
      expect(((await write(edit, b, AiLinkMode.replace)) as AiLinkError).code, AiLinkCode.notPermitted);
    });

    test('on a closed page, as a closed write: within its permission, and not beyond', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      final r = await ask(code, one(p2, box, permission: 'append', closed: true));
      final token = codesOf(r).single['code']! as String;
      expect((await settingsOf(p2, box)).access!.closedWritesSwitch, isTrue);
      final ok = await closedToolbox().writeBox(boxId: box, code: token, mode: 'append', content: 'from closed');
      expect(ok.isError, isFalse, reason: ok.text);
      expect(ok.text, contains('Written to box'));
      final beyond = await closedToolbox().writeBox(boxId: box, code: token, mode: 'replace', content: 'x');
      expect(beyond.isError, isTrue);
      expect((await saved(p2, box)).snapshotText, contains('from closed'));
      expect((await saved(p2, box)).snapshotText, isNot(contains('x\n')));
    });

    test('closed_writes false: the closed write is refused, the app write works', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final token = codesOf(await ask(code, one(p2, box))).single['code']! as String;
      final closed = await closedToolbox().writeBox(boxId: box, code: token, mode: 'append', content: 'x');
      expect(closed.isError, isTrue);
      expect(await write(token, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('a Writer issued earlier through service.connect is refused after the request', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'it works before');
      final token = codesOf(await ask(code, one(p1, box))).single['code']! as String;
      final r = await write(earlier, box, AiLinkMode.append);
      expect(r, isA<AiLinkError>(), reason: 'the earlier code is retired');
      expect(await write(token, box, AiLinkMode.append), isA<AiLinkWritten>());
      final s = (await settingsOf(p1, box)).access!;
      expect(s.revoked, hasLength(1));
      expect(s.codes, hasLength(2));
    });

    test('an older build\'s Writer in the store is retired too', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final legacy = await service.issue(AiCodeTarget.box(box, page: p1), role: AiCodeRole.writer, label: 'legacy');
      final token = codesOf(await ask(code, one(p1, box))).single['code']! as String;
      expect(service.store.read().code(parseAiToken(legacy)!.id)!.isRevoked, isTrue);
      expect(await write(token, box, AiLinkMode.append), isA<AiLinkWritten>());
    });


    test('an older build\'s Writer is tombstoned in the box too, as well as retired in the store', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final legacy = await service.issue(AiCodeTarget.box(box, page: p1), role: AiCodeRole.writer, label: 'legacy');
      final legacyId = parseAiToken(legacy)!.id;
      await ask(code, one(p1, box, closed: true));
      await nb.flush();
      expect((await settingsOf(p1, box)).access!.revoked, contains(legacyId), reason: 'tombstoned in the box');
      expect(service.store.read().code(legacyId)!.isRevoked, isTrue, reason: 'and retired in the store');
    });

    // The store's retirement of an older build's Writer did not happen (the
    // row stays live and approved): the box's tombstone alone refuses it.
    Future<void> legacyStaysRefused(String box, String legacy, String storeBefore) async {
      final accessFile = File('${data.path}/$aiAccessFileName');
      accessFile.writeAsStringSync(storeBefore);
      service.store.setClosedWrites(box, true); // the older build's own switch
      final legacyId = parseAiToken(legacy)!.id;
      service.store.approveLocal(
        legacyId,
        grantedUnder: AiGrantedUnder.of((await settingsOf(p1, box)).access),
        box: box,
        page: p1,
      );
      expect(service.store.read().code(legacyId)!.isRevoked, isFalse, reason: 'its row is live');
      expect((await settingsOf(p1, box)).access!.codes.where((c) => c.id == legacyId), isEmpty, reason: 'and not listed in the box');
      final app = await write(legacy, box, AiLinkMode.append);
      expect(app, isA<AiLinkError>(), reason: 'the app refuses it');
      final closed = await closedToolbox().writeBox(boxId: box, code: legacy, mode: 'append', content: 'x');
      expect(closed.isError, isTrue, reason: 'a closed write refuses it: ${closed.text}');
    }

    test('an older build\'s Writer the steward\'s request retired stays refused if its store row is not revoked', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final legacy = await service.issue(AiCodeTarget.box(box, page: p1), role: AiCodeRole.writer, label: 'legacy');
      service.store.approveLocal(parseAiToken(legacy)!.id, grantedUnder: AiGrantedUnder.narrowest, box: box, page: p1);
      expect(await write(legacy, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'it works before');
      final storeBefore = File('${data.path}/$aiAccessFileName').readAsStringSync();
      await ask(code, one(p1, box, closed: true));
      await nb.flush();
      await legacyStaysRefused(box, legacy, storeBefore);
    });

    test('the same for service.connect (the panel)', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final legacy = await service.issue(AiCodeTarget.box(box, page: p1), role: AiCodeRole.writer, label: 'legacy');
      final storeBefore = File('${data.path}/$aiAccessFileName').readAsStringSync();
      await service.connect(box, role: AiCodeRole.writer, label: 'new');
      await service.setClosedWrites(box, true);
      await nb.flush();
      await legacyStaysRefused(box, legacy, storeBefore);
    });

    test('a panel change after the issue narrows the app write and the closed write at once', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final token = codesOf(await ask(code, one(p1, box, permission: 'full', closed: true))).single['code']! as String;
      await nb.flush();
      expect(await write(token, box, AiLinkMode.replace, 'a'), isA<AiLinkWritten>());
      await service.setWriterPermission(box, AiWriterPermission.append);
      await service.setClosedWrites(box, false);
      await nb.flush();
      expect(((await write(token, box, AiLinkMode.replace, 'b')) as AiLinkError).code, AiLinkCode.notPermitted);
      final closed = await closedToolbox().writeBox(boxId: box, code: token, mode: 'append', content: 'c');
      expect(closed.isError, isTrue, reason: closed.text);
    });

    test('a batch: one question, one code per box, the previous Writer of each retired', () async {
      await boot();
      final code = await connected();
      final a = await makeAi(code);
      final b = await makeAi(code, page: p2);
      final r = await ask(code, {'boxes': [one(p1, a, permission: 'edit'), one(p2, b, closed: true)]});
      final entries = codesOf(r);
      expect(entries.map((e) => e['box']), [a, b]);
      expect(asked, hasLength(1));
      expect(entries.every((e) => parseAiToken(e['code']! as String) != null), isTrue);
      expect((await settingsOf(p1, a)).access!.writerPermission, AiWriterPermission.edit);
      expect((await settingsOf(p2, b)).access!.closedWritesSwitch, isTrue);
    });

    test('the key is in neither the page file, ai-access.json, nor the activity (only the alias store holds it); the activity names ids', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final token = codesOf(await ask(code, one(p1, box))).single['code']! as String;
      final parsed = parseAiToken(token)!;
      final key = parsed.key;
      await nb.flush();
      service.dispose();
      for (final f in root.listSync(recursive: true).whereType<File>()) {
        if (f.path.endsWith('.lock')) continue;
        // The alias store holds the code by design, in a file only this account reads.
        if (f.path.contains('${Platform.pathSeparator}aliases${Platform.pathSeparator}')) continue;
        final text = String.fromCharCodes(f.readAsBytesSync());
        expect(text, isNot(contains(token)), reason: f.path);
        expect(text, isNot(contains(key)), reason: '${f.path} holds the key');
      }
      final page = File('$binderPath/$p1.canvas').readAsStringSync();
      expect(page, contains(aiKeyHash(key)), reason: 'the hash is what is stored');
      final log = File('${data.path}/$aiActivityFileName').readAsStringSync();
      expect(log, contains(parsed.id));
      expect(log, contains('steward_code'));
      expect(log, contains('"approvedBy":"user"'));
      expect(log, contains('steward_request_writer_code'), reason: 'one line for the request, on the steward\'s activity');
      service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    });
  });

  group('request_writer_code: what changes while the user is asked', () {
    // [change] runs while the question is open: the box goes from one eligible
    // state to another.
    Future<void> changed(String why, Future<void> Function(String box, String earlier) change, {bool earlierLives = true, Future<void> Function(String box, Set<String> revoked)? after}) async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      final before = await settingsOf(p1, box);
      decide = (_) async {
        await change(box, earlier);
        return true;
      };
      final r = codesOf(await ask(code, one(p1, box, permission: 'full')));
      expect(r.single['refused'], 'conflict', reason: why);
      expect(r.single['message'], stewardCodesChangedText);
      expect(r.single.containsKey('code'), isFalse);
      final now = (await settingsOf(p1, box)).access!;
      expect(now.codes, hasLength(before.access!.codes.length + (why == 'a Writer issued' ? 1 : 0)), reason: why);
      // No Writer retired by the request: the earlier code (or the one just
      // issued) still writes.
      final live = why == 'a Writer issued' ? now.codes.last.id : parseAiToken(earlier)!.id;
      if (earlierLives) {
        expect(now.revoked, isNot(contains(parseAiToken(earlier)!.id)), reason: why);
        expect(live, isNotEmpty);
        expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>());
      }
      await after?.call(box, now.revoked);
    }

    test('text typed in the box', () async {
      await changed('text typed', (box, _) async {
        final c = nb.current!;
        final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
        final d = ((c.page.node(box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
        final doc = Map<String, Object?>.from(d['document']! as Map);
        doc['children'] = [
          ...(doc['children']! as List),
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': 'typed'},
              ],
            },
          },
        ];
        expect(c.replaceBoxData({box: codec.decode({...d, 'document': doc}, 1)}), 1);
      });
    });

    test('a Writer issued', () async {
      late String second;
      await changed('a Writer issued', (box, _) async {
        second = await service.connect(box, role: AiCodeRole.writer, label: 'second writer');
      }, earlierLives: false, after: (box, revoked) async {
        expect(revoked, isNot(contains(parseAiToken(second)!.id)), reason: 'the second Writer is not retired');
        decide = (_) async => true; // the write's own approval question
        final w = await write(second, box, AiLinkMode.append);
        expect(w, isA<AiLinkWritten>(), reason: 'and still writes: ${w is AiLinkError ? '${w.code} ${w.message}' : ''}');
      });
    });

    test('a Writer an older build issued (in the store)', () async {
      await changed('a legacy Writer issued', (box, _) async {
        await service.issue(AiCodeTarget.box(box, page: p1), role: AiCodeRole.writer, label: 'legacy');
      });
    });

    test('the Writer permission changed', () async {
      await changed('the permission', (box, _) async {
        await service.setWriterPermission(box, AiWriterPermission.edit);
      });
    });

    test('in a batch only the changed box is refused', () async {
      await boot();
      final code = await connected();
      final a = await makeAi(code);
      final b = await makeAi(code, page: p2);
      decide = (_) async {
        await service.setWriterPermission(a, AiWriterPermission.full);
        return true;
      };
      final r = codesOf(await ask(code, {'boxes': [one(p1, a), one(p2, b)]}));
      expect(r[0]['refused'], 'conflict');
      expect(r[1]['code'], isA<String>());
    });

    test('the box is deleted while the question is open: that box is refused', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      decide = (_) async {
        nb.current!.delete(box);
        return true;
      };
      final r = codesOf(await ask(code, one(p1, box)));
      expect(r.single['refused'], isNotNull);
      expect(r.single.containsKey('code'), isFalse);
    });

    test('a page write that fails: the first box\'s code is returned, the second box is refused with its old Writer still live', () async {
      await boot();
      final code = await connected();
      final p3 = await nb.createPage(binderPath: binderPath);
      await nb.open(p1);
      final a = await makeAi(code, page: p2);
      final b = await makeAi(code, page: p3);
      final old = await service.connect(a, role: AiCodeRole.writer, label: 'oldA');
      expect(old, isNotEmpty);
      await nb.flush();
      final oldB = await service.issue(AiCodeTarget.box(b, page: p3), role: AiCodeRole.writer, label: 'oldB');
      nb.syncHook = (point, path) async {
        if (point == 'closed-update-read' && path.contains(p3)) throw Exception('disk full');
      };
      decide = (_) async => true;
      final r = codesOf(await ask(code, {'boxes': [one(p2, a), one(p3, b)]}));
      expect(r[0]['code'], isA<String>());
      expect(r[1]['refused'], isNotNull, reason: '${r[1]}');
      expect(r[1].containsKey('code'), isFalse);
      expect((await settingsOf(p3, b)).access, isNull, reason: 'the box was not changed');
      expect(service.store.read().code(parseAiToken(old)!.id)!.isRevoked, isTrue, reason: 'the first box older Writer was retired');
      expect(service.store.read().code(parseAiToken(oldB)!.id)!.isRevoked, isFalse, reason: 'the older build\'s Writer is still live');
    });
  });
}


// The AI codec with a count of its decodes.
class _SpyCodec extends BoxCodec<AiBoxData> {
  static const _real = AiCodec();
  var decodes = 0;

  @override
  String get typeId => _real.typeId;
  @override
  int get dataVersion => _real.dataVersion;
  @override
  BoxApiVersion get apiVersion => _real.apiVersion;
  @override
  BoxSizing get sizing => _real.sizing;
  @override
  AiBoxData create() => _real.create();
  @override
  AiBoxData decode(Object? json, int storedVersion) {
    decodes++;
    return _real.decode(json, storedVersion);
  }

  @override
  Object? encode(AiBoxData data) => _real.encode(data);
  @override
  String snapshotText(AiBoxData data) => _real.snapshotText(data);
  @override
  bool isEmpty(AiBoxData data) => _real.isEmpty(data);
  @override
  AiExposure aiExposure(AiBoxData data) => _real.aiExposure(data);
  @override
  String? aiOwner(AiBoxData data) => _real.aiOwner(data);
  @override
  AiBoxData? aiWrite(AiBoxData data, AiWrite write) => _real.aiWrite(data, write);
  @override
  Object? boxSettings(AiBoxData data) => _real.boxSettings(data);
  @override
  bool get hasBoxSettings => _real.hasBoxSettings;
  @override
  AiBoxData? withBoxSettings(AiBoxData data, Object? settings) => _real.withBoxSettings(data, settings);
  @override
  MergeResult<AiBoxData> merge(AiBoxData base, AiBoxData mine, AiBoxData theirs) => _real.merge(base, mine, theirs);
  @override
  Set<BoxPermission> get permissions => _real.permissions;
}

class _SpyAiModule extends BoxModule<AiBoxData> {
  const _SpyAiModule(this.spy);
  final _SpyCodec spy;

  @override
  BoxCodec<AiBoxData> get codec => spy;
  @override
  Widget buildEditor(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
}
