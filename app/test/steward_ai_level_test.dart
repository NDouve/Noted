// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/ai/approval_attention.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/steward_actions.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';

import 'support/gate_store.dart';
import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show until;

// Part C (run 2026-12-07-03): the box menu's steward levels on an AI box, and
// the one core helper (stewardLevelFor) that caps a level on it.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late GateStore binderStore;
  late String p1;
  var booted = false;
  final asked = <AiApprovalRequest>[];
  final flashes = <bool>[];
  Future<bool> Function(AiApprovalRequest r) decide = (_) async => true;

  Future<void> boot({AiLinkTimings timings = const AiLinkTimings()}) async {
    root = await Directory.systemTemp.createTemp('noted_steward_ai_level');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      storeFactory: (folder) => binderStore = GateStore(folder),
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      aiTimings: timings,
      recoveryDirectory: Directory('${root.path}/recovery'),
    );
    flashes.clear();
    nb.aiAttention = ApprovalAttention(flash: flashes.add);
    asked.clear();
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
    await nb.open(p1);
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

  Future<String> connected() async {
    await nb.insertSteward();
    final box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
    final code = await nb.connectSteward(box, 'Mine');
    expect((await tool(code, 'steward_info')).ok, isTrue);
    asked.clear();
    return code;
  }

  Future<String> makeAi(String code) async => ((await tool(code, 'create_ai_box', {'page_id': p1})) as AiLinkStewardDone).result['box']! as String;

  // An AI box on the open page with [settings] exactly as given.
  String insertAi(String id, Map<String, Object?>? settings) {
    final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
    final base = stewardNewAiData('00000000000000b2')..remove(boxSettingsKey);
    nb.current!.insertBox(
      BoxRecord.create(
        id: id,
        typeId: aiBoxTypeId,
        dataVersion: 1,
        bounds: const Bounds(40, 700, 300, 100),
        data: RawJson.encode(codec.encode(codec.decode({...base, 'settings': ?settings}, 1))),
        snapshotText: '',
        rev: 'r',
      ),
    );
    return id;
  }

  Map<String, Object?> settingsFor(String owner, {String? level, String? ownerCode}) => {
    'v': boxSettingsVersion,
    'owner': {'kind': 'steward', 'code': ownerCode ?? owner},
    if (level != null)
      'steward': {
        'access': {owner: level},
      },
  };

  // This machine's confirmed level of [box] for the steward [code] belongs to.
  Future<void> confirmHere(String code, String box, StewardLevel level) async {
    final hit = (await nb.aiFindStewardCode(code))!;
    service.store.confirmStewardLevelFor(binder: hit.binderId, steward: hit.boundId, page: p1, box: box, level: level);
  }

  BoxSettings settingsOf(String box) => BoxSettings.read(nb.current!.boxSettingsOf(box))!;

  Future<AiLinkResponse> move(String code, String box) => tool(code, 'move_box', {'page_id': p1, 'box_id': box, 'x': 5, 'y': 6});

  Future<AiLinkResponse> ask(String code, String box) => tool(code, 'request_writer_code', {
    'page_id': p1,
    'box_id': box,
    'label': 'W',
    'permission': 'append',
    'closed_writes': false,
    'alias': testAlias(),
  });

  void expectCode(AiLinkResponse r, AiLinkCode want) {
    expect(r, isA<AiLinkError>(), reason: '$r');
    expect((r as AiLinkError).code, want, reason: r.message);
  }

  group('the menu', () {
    // The steward level commands of the real module, for the open page.
    Map<StewardLevel, Command> menu() {
      final host = _Host(nb.current!);
      final commands = StewardBoxModule(actions: NotebookStewardActions(() => nb)).commands(host);
      return {for (final l in StewardLevel.values) l: commands.firstWhere((c) => c.id == StewardCommands.level(l))};
    }

    Map<StewardLevel, bool> enabledFor(String box) {
      nb.current!.select(box);
      return {for (final e in menu().entries) e.key: e.value.enabled};
    }

    test('an AI box the code made offers Read and Organize, not Write; Organize is checked', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      expect(enabledFor(box), {StewardLevel.read: true, StewardLevel.write: false, StewardLevel.organize: true});
      expect(menu()[StewardLevel.organize]!.checked, isTrue);
      expect(menu()[StewardLevel.read]!.checked, isFalse);
      await menu()[StewardLevel.read]!.run();
      expect(menu()[StewardLevel.read]!.checked, isTrue);
      await menu()[StewardLevel.write]!.run();
      expect(menu()[StewardLevel.read]!.checked, isTrue, reason: 'a disabled Write does nothing');
    });

    test('an AI box the user made, or another code made: no steward menu', () async {
      await boot();
      final code = await connected();
      final mine = insertAi('userAi', null);
      final theirs = insertAi('theirsAi', settingsFor('00000000000000b2'));
      expect(enabledFor(mine), {for (final l in StewardLevel.values) l: false});
      expect(enabledFor(theirs), {for (final l in StewardLevel.values) l: false});
      expect(code, isNotEmpty);
    });

    test('a note box still offers all three levels', () async {
      await boot();
      await connected();
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(note);
      expect(enabledFor(note.id), {for (final l in StewardLevel.values) l: true});
    });

    test('no level is checked on a box that offers none: an image-like box and a user\'s AI box', () async {
      await boot();
      await connected();
      final mine = insertAi('userAi', null);
      nb.current!.select(mine);
      for (final l in StewardLevel.values) {
        expect(menu()[l]!.checked, isFalse, reason: l.label);
      }
      final other = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(other);
      nb.current!.select(other.id);
      expect(menu()[StewardLevel.read]!.checked, isTrue, reason: 'a note box shows its level (read by default)');
    });
  });

  group('setStewardLevel on an AI box', () {
    test('Write is refused, and so is a code that does not own the box; nothing changes', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = await makeAi(code);
      final theirs = insertAi('theirsAi', settingsFor('00000000000000b2'));
      final mine = insertAi('userAi', null);
      await expectLater(nb.setStewardLevel(box, id, StewardLevel.write), throwsA(isA<NotebookException>()));
      await expectLater(nb.setStewardLevel(theirs, id, StewardLevel.read), throwsA(isA<NotebookException>()));
      await expectLater(nb.setStewardLevel(mine, id, StewardLevel.organize), throwsA(isA<NotebookException>()));
      expect(settingsOf(box).stewardAccess, isEmpty);
      expect(settingsOf(theirs).stewardAccess, isEmpty);
    });

    test('Read stores read and takes moving and code requests back; Organize stores organize, confirmed here, and gives them back', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = await makeAi(code);
      await nb.setStewardLevel(box, id, StewardLevel.read);
      expect(settingsOf(box).stewardAccess[id], StewardLevel.read);
      expect(settingsOf(box).stewardAccess.values.toSet(), {StewardLevel.read}, reason: 'one value under every key of the steward (task 4b)');
      expect(nb.stewardLevelOf(box, id), StewardLevel.read);
      expectCode(await move(code, box), AiLinkCode.notPermitted);
      expectCode(await ask(code, box), AiLinkCode.notPermitted);
      expect(asked, isEmpty);

      await nb.setStewardLevel(box, id, StewardLevel.organize);
      expect(settingsOf(box).stewardAccess[id], StewardLevel.organize, reason: 'a level the user sets is stored (0244)');
      expect(settingsOf(box).stewardAccess.values.toSet(), {StewardLevel.organize});
      expect(nb.stewardLevelOf(box, id), StewardLevel.organize);
      expect((await move(code, box)).ok, isTrue);
      final r = await ask(code, box);
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      expect(asked, hasLength(1), reason: 'only the Writer question: Organize was confirmed here when set');
      expect(asked.single.autoCommitName, isNull);
    });

    test('another machine that confirmed Read asks before move_box and request_writer_code; Deny refuses, Allow proceeds (B8)', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = await makeAi(code);
      await nb.setStewardLevel(box, id, StewardLevel.read);
      await nb.setStewardLevel(box, id, StewardLevel.organize);
      // This machine as machine B: it confirmed Read, and the merged file stores organize.
      await confirmHere(id, box, StewardLevel.read);
      asked.clear();

      decide = (_) async => false;
      expectCode(await move(code, box), AiLinkCode.notApproved);
      expect(asked.single.autoCommitName, isNotNull, reason: 'move_box asked to confirm the level');
      asked.clear();
      expectCode(await ask(code, box), AiLinkCode.notPermitted);
      expect(asked.single.autoCommitName, isNotNull, reason: 'request_writer_code asked to confirm the level, before any issue question');
      expect(asked.single.writerCodes, isNull);
      expect(settingsOf(box).access?.codes ?? const [], isEmpty, reason: 'nothing was issued');
      asked.clear();

      decide = (_) async => true;
      expect((await move(code, box)).ok, isTrue);
      expect(asked.single.autoCommitName, isNotNull);
      await confirmHere(id, box, StewardLevel.read);
      asked.clear();
      final r = await ask(code, box);
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      expect(asked, hasLength(2));
      expect(asked.first.autoCommitName, isNotNull);
      expect(asked.last.writerCodes, isNotNull, reason: 'then the issue question');
      asked.clear();
      expect((await move(code, box)).ok, isTrue);
      expect(asked, isEmpty, reason: 'confirmed now');
    });

    test('Read set while the question about Organize is open: Allow does not confirm Organize', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = await makeAi(code);
      final hit = (await nb.aiFindStewardCode(id))!;
      for (final use in [move, ask]) {
        await nb.setStewardLevel(box, id, StewardLevel.organize);
        await confirmHere(id, box, StewardLevel.read);
        // The first question only: an issue asks a second one.
        var questions = 0;
        decide = (_) async {
          if (questions++ == 0) await nb.setStewardLevel(box, id, StewardLevel.read);
          return true;
        };
        final r = await use(code, box);
        if (use == move) expect(r.ok, isFalse);
        expect(settingsOf(box).access?.codes ?? const [], isEmpty, reason: 'no code was issued');
        final ref = StewardRef(id: hit.boundId, held: {id}, live: {id});
        expect(service.store.confirmedStewardLevel(ref, binderId: hit.binderId, page: p1, box: box), StewardLevel.read);
      }
    });

    for (final offBefore in [false, true]) {
      test('closed writes turned ${offBefore ? 'off, on and off' : 'on and off'} again while saves wait: off from the last click on', () async {
        await boot();
        final id = parseAiToken(await connected())!.id;
        final binder = nb.binders.firstWhere((b) => b.path == binderPath).binder!.id;
        Future<bool> on() async => (await nb.aiFindStewardCode(id))!.data.closedWrites;
        await nb.setBinderStewardClosedWrites(binderPath, offBefore);
        final before = [for (final v in [if (offBefore) false, true]) nb.setBinderStewardClosedWrites(binderPath, v)];
        // A page save that hangs between the On and the last Off.
        final gate = Completer<void>();
        addTearDown(() => gate.isCompleted ? null : gate.complete());
        binderStore.beforeReplaceOnce = () => gate.future;
        insertAi('userAi', null);
        final saved = nb.flush();
        final off = nb.setBinderStewardClosedWrites(binderPath, false);
        await Future.wait(before);
        expect(nb.stewardClosingOff(binder), isTrue);
        expect(await on(), isFalse, reason: 'the On is saved and the Off is not');
        gate.complete();
        await Future.wait([saved, off]);
        expect(nb.stewardClosingOff(binder), isFalse);
        expect(await on(), isFalse);
        await nb.setBinderStewardClosedWrites(binderPath, true);
        expect(await on(), isTrue);
      });
    }

    for (final startup in [false, true]) {
      test('closed writes turned off while the question about a steward code is open${startup ? ' at startup' : ''}: Allow does not record them', () async {
        await boot();
        await nb.insertSteward();
        final box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
        final code = await nb.connectSteward(box, 'Mine');
        final id = parseAiToken(code)!.id;
        await nb.setBinderStewardClosedWrites(binderPath, true);
        decide = (_) async {
          await nb.setBinderStewardClosedWrites(binderPath, false);
          return true;
        };
        if (startup) {
          service.mcpLog.writeAsStringSync(
            '${AiMcpLogEntry(time: DateTime.now().toUtc().add(const Duration(seconds: 1)), code: id, app: 'Test', op: 'steward_edit_box', target: AiCodeTarget.box(box, page: p1), result: 'pending_approval').encode()}\n',
          );
          await nb.askPendingAiApprovals();
        } else {
          expect((await nb.handleAiLink(AiLinkAccess(code: code, session: 's', app: 'Test', action: AiLinkAction.readPage, target: p1))).ok, isTrue);
        }
        expect(asked, isNotEmpty);
        final approval = service.store.read().stewardApproval(id)!;
        expect(approval.isApproved, isTrue);
        expect(approval.grantedClosedWrites, isFalse);
      });
    }

    for (final saved in [true, false]) {
      test('a steward code revoked while the question about it is open at startup, ${saved ? 'saved' : 'not saved yet'}: Allow does not confirm it', () async {
        await boot();
        await nb.insertSteward();
        final box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
        final code = await nb.connectSteward(box, 'Mine');
        final id = parseAiToken(code)!.id;
        late Future<void> revoke;
        final approvals = <bool>[];
        void look() => approvals.add(service.store.read().stewardApproval(id)?.isApproved ?? false);
        decide = (_) async {
          service.addListener(look);
          revoke = nb.revokeBinderSteward(binderPath, id);
          if (saved) await revoke;
          return true;
        };
        service.mcpLog.writeAsStringSync(
          '${AiMcpLogEntry(time: DateTime.now().toUtc().add(const Duration(seconds: 1)), code: id, app: 'Test', op: 'steward_info', target: AiCodeTarget.box(box, page: p1), result: 'pending_approval').encode()}\n',
        );
        await nb.askPendingAiApprovals();
        expect(asked, hasLength(1));
        look();
        await revoke;
        look();
        service.removeListener(look);
        expect(approvals, everyElement(isFalse));
      });
    }

    test('Read set while the question about Organize is open at startup: Allow does not confirm Organize', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = await makeAi(code);
      final hit = (await nb.aiFindStewardCode(id))!;
      await nb.setStewardLevel(box, id, StewardLevel.organize);
      await confirmHere(id, box, StewardLevel.read);
      // The code itself is approved, so only the level is asked about.
      service.store.approveSteward(id, binder: hit.binderId, box: hit.boundId, closedWrites: false);
      decide = (_) async {
        await nb.setStewardLevel(box, id, StewardLevel.read);
        return true;
      };
      service.mcpLog.writeAsStringSync(
        '${AiMcpLogEntry(time: DateTime.now().toUtc().add(const Duration(seconds: 1)), code: id, app: 'Test', op: 'steward_edit_box', target: AiCodeTarget.box(box, page: p1), result: 'pending_approval').encode()}\n',
      );
      await nb.askPendingAiApprovals();
      expect(asked.single.autoCommitName, isNotNull);
      final ref = StewardRef(id: hit.boundId, held: {id}, live: {id});
      expect(service.store.confirmedStewardLevel(ref, binderId: hit.binderId, page: p1, box: box), StewardLevel.read);
    });

    test('an unanswered level confirm is timeout, changes no page file and leaves one missed record', () async {
      await boot(timings: const AiLinkTimings(approval: Duration(milliseconds: 300)));
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = await makeAi(code);
      await nb.setStewardLevel(box, id, StewardLevel.read);
      await nb.setStewardLevel(box, id, StewardLevel.organize);
      await confirmHere(id, box, StewardLevel.read);
      await nb.flush();
      Map<String, List<int>> files() => {
        for (final f in Directory(binderPath).listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync(),
      };
      final before = files();
      asked.clear();
      flashes.clear();
      decide = (_) => Completer<bool>().future;
      expectCode(await move(code, box), AiLinkCode.timeout);
      expect(asked.single.autoCommitName, isNotNull);
      expect(files(), before, reason: 'a missed question changes no page or binder file');
      final missed = service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
      expect(missed, hasLength(1));
      expect(missed.single.result, 'timeout');
      expect(missed.single.extra['asked'], 'confirm settings for box $box');
      expect(missed.single.extra['id'], matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(flashes.first, isTrue);
      expect(flashes.last, isTrue, reason: 'the flash is kept after a miss');
    });

    test('two parallel move_box calls on a box whose level needs confirming: one question, the second is busy, not a refusal', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = await makeAi(code);
      await nb.setStewardLevel(box, id, StewardLevel.read);
      await nb.setStewardLevel(box, id, StewardLevel.organize);
      await confirmHere(id, box, StewardLevel.read);
      asked.clear();
      final gate = Completer<bool>();
      decide = (_) => gate.future;
      final first = move(code, box);
      await until(() => asked.isNotEmpty);
      final second = await move(code, box);
      expectCode(second, AiLinkCode.busy);
      gate.complete(true);
      expect((await first).ok, isTrue);
      expect(asked, hasLength(1), reason: 'one question only');
    });
  });

  group('missed level confirms of boxes that read the same (0260)', () {
    // Two empty AI boxes, both loosened on "another machine".
    Future<({String code, String a, String b})> twoUnconfirmed() async {
      await boot(timings: const AiLinkTimings(approval: Duration(milliseconds: 100)));
      final code = await connected();
      final id = parseAiToken(code)!.id;
      Future<String> make() async {
        final box = await makeAi(code);
        await nb.setStewardLevel(box, id, StewardLevel.read);
        await nb.setStewardLevel(box, id, StewardLevel.organize);
        await confirmHere(id, box, StewardLevel.read);
        return box;
      }

      final a = await make();
      final b = await make();
      await nb.flush();
      asked.clear();
      decide = (_) => Completer<bool>().future;
      return (code: code, a: a, b: b);
    }

    List<AiActivityEntry> missed() => service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
    int total() => missed().fold(0, (n, e) => n + (e.extra['count'] as int? ?? 1));
    List<int> counts() => [for (final e in missed()) e.extra['count'] as int? ?? 1];

    // By its id, never its first line, which is the user's text (R-3).
    void namedById(({String code, String a, String b}) t) =>
        expect([for (final e in missed()) e.extra['asked']], unorderedEquals(['confirm settings for box ${t.a}', 'confirm settings for box ${t.b}']));

    test('on a write: one notice per box, and a repeat merges', () async {
      final t = await twoUnconfirmed();
      expectCode(await move(t.code, t.a), AiLinkCode.timeout);
      expectCode(await move(t.code, t.b), AiLinkCode.timeout);
      expect(counts(), [1, 1]);
      namedById(t);
      expectCode(await move(t.code, t.a), AiLinkCode.timeout);
      expect(counts(), [1, 2]);
    });

    // Codex 2026-12-29 R-5: a question for more rights is another question.
    test('one box, Write and then Organize: one notice per level, and each repeat merges with its own', () async {
      final t = await twoUnconfirmed();
      final id = parseAiToken(t.code)!.id;
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(note);
      // The level as another computer set it: here only Read is confirmed.
      Future<void> loosenedTo(StewardLevel level) async {
        await nb.setStewardLevel(note.id, id, StewardLevel.read);
        await nb.setStewardLevel(note.id, id, level);
        await confirmHere(id, note.id, StewardLevel.read);
        await nb.flush();
      }

      await loosenedTo(StewardLevel.write);
      expectCode(await move(t.code, note.id), AiLinkCode.timeout);
      expect(counts(), [1]);
      await loosenedTo(StewardLevel.organize);
      expectCode(await move(t.code, note.id), AiLinkCode.timeout);
      expect([for (final a in asked) a.autoCommitLevel], [StewardLevel.write, StewardLevel.organize]);
      expect(counts(), [1, 1]);
      expectCode(await move(t.code, note.id), AiLinkCode.timeout);
      expect(counts(), [1, 2]);
      await loosenedTo(StewardLevel.write);
      expectCode(await move(t.code, note.id), AiLinkCode.timeout);
      expect(counts()..sort(), [2, 2]);
    });

    test('on a request for a Writer code: one notice per box', () async {
      final t = await twoUnconfirmed();
      for (final box in [t.a, t.b]) {
        final before = total();
        expectCode(await ask(t.code, box), AiLinkCode.timeout);
        await until(() => total() > before, what: 'the missed approval record');
      }
      expect(counts(), [1, 1]);
      namedById(t);
    });

    test('at startup, after Noted was closed: one notice per box', () async {
      final t = await twoUnconfirmed();
      final entry = AiMcpLogEntry(
        time: DateTime.now().toUtc().add(const Duration(seconds: 1)),
        code: parseAiToken(t.code)!.id,
        target: AiCodeTarget.box(t.a),
        op: 'steward_move_box',
        app: 'Test',
        label: 'Mine',
        result: 'pending_approval',
      );
      service.mcpLog.writeAsStringSync('${entry.encode()}\n', mode: FileMode.append);
      await nb.askPendingAiApprovals();
      await until(() => total() == 2, what: 'both missed approval records');
      expect(asked.where((r) => r.closedApp), hasLength(2));
      expect(counts(), [1, 1]);
      namedById(t);
    });
  });

  group('caps from a file', () {
    test('a stored write on an owned AI box is Read: no B8 prompt, move_box not_permitted, edit_box not_writable', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = insertAi('mineAi', settingsFor(id, level: 'write'));
      await nb.flush();
      expect(nb.stewardLevelOf(box, id), StewardLevel.read);
      expect(nb.stewardLevelsOffered(box, id), {StewardLevel.read, StewardLevel.organize});
      expect(await nb.aiUnconfirmedAutoCommits((await nb.aiFindStewardCode(id))!), isEmpty, reason: 'nothing for B8 to confirm');
      expectCode(await move(code, box), AiLinkCode.notPermitted);
      expectCode(await ask(code, box), AiLinkCode.notPermitted);
      expectCode(
        await tool(code, 'edit_box', {'page_id': p1, 'box_id': box, 'content': 'x', 'mode': 'append'}),
        AiLinkCode.notWritable,
      );
      expect(asked, isEmpty);
    });

    test('a stored organize on an AI box the code does not own is Read: not eligible, no B8 prompt, even when confirmed here', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final box = insertAi('theirsAi', settingsFor(id, level: 'organize', ownerCode: '00000000000000b2'));
      await nb.flush();
      await confirmHere(id, box, StewardLevel.organize);
      expect(nb.stewardLevelOf(box, id), StewardLevel.read);
      expect(await nb.aiUnconfirmedAutoCommits((await nb.aiFindStewardCode(id))!), isEmpty);
      expectCode(await ask(code, box), AiLinkCode.notPermitted);
      expectCode(await move(code, box), AiLinkCode.notPermitted);
      expect(asked, isEmpty);
    });

    test('an unconfirmed stored organize on a note box still asks (B8 is unchanged for other types)', () async {
      await boot();
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(note);
      await nb.flush();
      await nb.setStewardLevel(note.id, id, StewardLevel.organize);
      await confirmHere(id, note.id, StewardLevel.read);
      expect(await nb.aiUnconfirmedAutoCommits((await nb.aiFindStewardCode(id))!), hasLength(1));
    });
  });
}

// The canvas of the open page, as a module's commands see it.
class _Host implements CommandHost {
  _Host(this.controller);

  @override
  final CanvasController controller;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
