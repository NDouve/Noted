// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_approval_dialog.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/previous_versions_dialog.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/replace_right.dart';
import 'package:noted/src/steward_actions.dart';
import 'package:noted/src/steward_history.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';
import 'support/gate_store.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// A correction (run 2026-12-27-03, task 3): a steward replaces text it didn't
// write in a note box where the user allowed it, and the user takes it back.

const String oldText = 'zinnia written by the user';
const String newText = 'quokka written by the steward';

void main() {
  late Directory root;
  late Directory data;
  late Directory kept;
  late Notebook nb;
  late AiAccessService service;
  late String p1;
  late String code;
  late String codeId;
  late DateTime now;
  Future<void> Function(String step, File file)? historyHook;
  var booted = false;
  final gates = <GateStore>[];
  final asked = <AiApprovalRequest>[];
  Future<bool> Function(AiApprovalRequest r) decide = (_) async => true;
  var saveDelay = Duration.zero;
  var timings = const AiLinkTimings();

  Notebook makeNotebook() => Notebook(
    GateStore(Directory('${data.path}/pages')..createSync()),
    buildModules(aiAccess: service, steward: NotebookStewardActions(() => nb)),
    saveDelay: saveDelay,
    aiTimings: timings,
    pickFolder: () async => '${root.path}/Elsewhere',
    storeFactory: (d) {
      final g = GateStore(d);
      gates.add(g);
      return g;
    },
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
    recoveryDirectory: Directory('${root.path}/recovery'),
    stewardHistory: StewardHistoryFiles(kept, clock: () => now, hook: (s, f) async => historyHook?.call(s, f)),
  );

  void wire() => nb.aiApprover = (r) {
    asked.add(r);
    return decide(r);
  };

  Future<void> boot() async {
    root = await Directory.systemTemp.createTemp('noted_correct');
    data = await Directory('${root.path}/data').create();
    kept = Directory('${root.path}/steward-history');
    now = DateTime.now();
    gates.clear();
    historyHook = null;
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    nb = makeNotebook();
    asked.clear();
    decide = (_) async => true;
    wire();
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    final binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    p1 = await nb.createPage(binderPath: binderPath);
    await nb.open(p1);
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    booted = true;
    await nb.insertSteward();
    final box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
    code = await nb.connectSteward(box, 'Mine');
    codeId = parseAiToken(code)!.id;
    expect((await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'steward_info', args: const {}))).ok, isTrue);
    asked.clear();
  }

  tearDown(() async {
    saveDelay = Duration.zero;
    timings = const AiLinkTimings();
    if (!booted) return;
    booted = false;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  BoxCodec<Object?> noteCodec() => nb.modules.codecs.codecFor('noted.note')!;

  Map<String, Object?> documentOf(String text) => {'type': 'page', 'children': markdownToNoteBlocks(text)};

  // A note the user wrote on the open page, where the steward has [level].
  Future<String> note({String text = oldText, StewardLevel? level = StewardLevel.write, bool on = true, double y = 600}) async {
    final codec = noteCodec();
    final blank = createBox(codec, Bounds(40, y, 300, 40));
    final box = commitBox(blank, codec, codec.decode({'document': documentOf(text)}, 1));
    nb.current!.insertBox(box);
    if (level != null) await nb.setStewardLevel(box.id, codeId, level);
    if (on) await nb.setStewardReplacesOthers(box.id, codeId, true);
    await nb.flush();
    return box.id;
  }

  BoxRecord inFile(String page, String box) => readPage(File(nb.pageFileForTest(page)!).readAsStringSync()).node(box)! as BoxRecord;

  Map<String, Object?> dataOf(BoxRecord b) => b.data!.decode()! as Map<String, Object?>;

  String textOf(BoxRecord b) => noteToMarkdown(dataOf(b)).trim();

  BoxRecord shown(String box) => nb.current!.page.node(box)! as BoxRecord;

  String revision(String page, String box) => boxContentRevision(dataOf(inFile(page, box)));

  Future<AiLinkResponse> replace(String page, String box, {String text = newText, Object? rev = _current}) => nb.handleAiLink(
    AiLinkSteward(
      code: code,
      session: 's',
      app: 'Test',
      stewardOp: 'edit_box',
      args: {
        'page_id': page,
        'box_id': box,
        'mode': 'replace',
        'content': text,
        if (rev != null) 'expect_revision': identical(rev, _current) ? revision(page, box) : rev,
      },
    ),
  );

  List<File> records() => kept.existsSync() ? kept.listSync().whereType<File>().toList() : const [];

  void refused(AiLinkResponse r, AiLinkCode want, String page, String box, {String text = oldText, int left = 0}) {
    expect(r, isA<AiLinkError>(), reason: r.encode());
    expect((r as AiLinkError).code, want, reason: r.message);
    expect(textOf(inFile(page, box)), text);
    expect(records(), hasLength(left));
  }

  void unconfirm(String page, String box) {
    final all = jsonDecode(service.store.file.readAsStringSync()) as Map<String, Object?>;
    expect(all.remove('stewardReplaceConfirmed'), isNotNull);
    service.store.file.writeAsStringSync(jsonEncode(all));
  }

  // The rights to replace text confirmed on this machine.
  List<Object?> confirmedReplaces() =>
      (jsonDecode(service.store.file.readAsStringSync()) as Map<String, Object?>)['stewardReplaceConfirmed'] as List<Object?>? ?? const [];

  group('the right', () {
    test('off: refused as today; on: replaced, kept first, and not marked as its own', () async {
      await boot();
      final box = await note(on: false);
      final off = await replace(p1, box);
      refused(off, AiLinkCode.notPermitted, p1, box);
      expect((off as AiLinkError).message, stewardReplaceChangedText);

      await nb.setStewardReplacesOthers(box, codeId, true);
      await nb.flush();
      final r = await replace(p1, box);
      expect(r, isA<AiLinkStewardDone>(), reason: r.encode());
      expect((r as AiLinkStewardDone).result['revision'], revision(p1, box));
      expect(textOf(inFile(p1, box)), newText);
      expect(textOf(shown(box)), newText);
      expect(asked, isEmpty, reason: 'switched on here is confirmed here');
      expect(BoxSettings.read(nb.current!.boxSettingsOf(box))!.stewardText, isNull);
      expect(records(), hasLength(1));
      final j = jsonDecode(records().single.readAsStringSync()) as Map<String, Object?>;
      expect(j.keys, containsAll(['format', 'binderId', 'pageId', 'boxId', 'at', 'beforeRevision', 'afterRevision', 'document']));
      expect(noteToMarkdown({'document': j['document']}).trim(), oldText);

      refused(await replace(p1, box, text: 'again', rev: null), AiLinkCode.badRequest, p1, box, text: newText, left: 1);
      expect((await replace(p1, box, text: 'again')).ok, isTrue);
      expect(records(), hasLength(2));
    });

    test('a correction leaves what is known of the kept edits of a removed binder with the same page as it is', () async {
      await boot();
      final box = await note();
      final file = File(nb.pageFileForTest(p1)!), text = file.readAsStringSync(), was = readPage(text);
      final store = nb.recoveryStoreForTest!;
      final e = await store.write(folder: '${root.path}/Removed', page: was.withMeta(was.meta.withTitle('Undone')), baseText: text, time: DateTime.utc(2026), landed: RecoveryLanded.settle(out: text, superseded: true));
      await nb.refreshRecoveryIndexForTest();
      expect(nb.supersededCountForTest, 1, reason: 'set-up');
      final left = e.file.readAsStringSync();
      expect((await replace(p1, box)).ok, isTrue);
      expect(file.readAsStringSync(), isNot(text), reason: 'set-up');
      expect(e.file.readAsStringSync(), left, reason: "the mark of the other folder's entry changed");
    });

    test('the steward\'s own old text put back over the user\'s is still not marked as its own', () async {
      await boot();
      final made = await nb.handleAiLink(
        AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'create_box', args: {'page_id': p1, 'type': 'note', 'content': newText}),
      );
      final box = (made as AiLinkStewardDone).result['box']! as String;
      expect(BoxSettings.read(nb.current!.boxSettingsOf(box))!.stewardText, isNotNull);
      nb.current!.replaceBoxData({
        box: noteCodec().decode({...dataOf(shown(box)), 'document': documentOf(oldText)}, 1),
      });
      await nb.setStewardReplacesOthers(box, codeId, true);
      await nb.flush();
      expect((await replace(p1, box)).ok, isTrue);
      expect(BoxSettings.read(nb.current!.boxSettingsOf(box))!.stewardText, isNull);
      refused(await replace(p1, box, text: 'again', rev: null), AiLinkCode.badRequest, p1, box, text: newText, left: 1);
    });

    test('a page that is not open', () async {
      await boot();
      final box = await note();
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p2);
      refused(await replace(p1, box, rev: '0' * 16), AiLinkCode.stale, p1, box);
      final r = await replace(p1, box);
      expect(r, isA<AiLinkStewardDone>(), reason: r.encode());
      expect(textOf(inFile(p1, box)), newText);
      expect(records(), hasLength(1));
      await nb.open(p1);
      expect(textOf(shown(box)), newText);
    });

    test('on a drive that falls silent before its page is read: busy, and nothing is replaced', () async {
      await boot();
      final box = await note();
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      final gate = nb.driveGateForTest..limit = const Duration(milliseconds: 60);
      final usual = gate.question;
      final hangs = Completer<Object?>();
      gate.question = (f) => '${StackTrace.current}'.contains('_stewardCorrect') ? hangs.future : usual(f);
      final open = await replace(p1, box);
      refused(open, AiLinkCode.busy, p1, box);
      hangs.complete();
      await realIoUntil(() => !gate.isSilent(nb.binderOfPage(p1)!), 'the answer');
      gate.question = usual;
      await nb.open(p2);
      final again = Completer<Object?>();
      gate.question = (f) => '${StackTrace.current}'.contains('_stewardCorrect') ? again.future : usual(f);
      refused(await replace(p1, box), AiLinkCode.busy, p1, box);
      again.complete();
      await realIoUntil(() => !gate.isSilent(nb.binderOfPage(p1)!), 'the answer');
      gate.question = usual;
      expect((await replace(p1, box)).ok, isTrue);
    });

    test('lowered to Read it counts for nothing, and is not offered', () async {
      await boot();
      final box = await note();
      await nb.setStewardLevel(box, codeId, StewardLevel.read);
      await nb.flush();
      expect(nb.stewardReplacesOthers(box, codeId), isNull);
      refused(await replace(p1, box), AiLinkCode.notPermitted, p1, box);
    });

    test('the menu: offered with Write on a note, toggles, and nowhere else', () async {
      await boot();
      final box = await note(level: null, on: false);
      final commands = StewardBoxModule(actions: NotebookStewardActions(() => nb)).commands(_Host(nb.current!));
      final right = commands.firstWhere((c) => c.id == StewardCommands.replaceOthers);
      nb.current!.select(box);
      expect(right.enabled, isFalse, reason: 'Read');
      await nb.setStewardLevel(box, codeId, StewardLevel.write);
      expect(right.enabled, isTrue);
      expect(right.checked, isFalse);
      await right.run();
      expect(right.checked, isTrue);
      await right.run();
      expect(right.checked, isFalse);
      final steward = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
      nb.current!.select(steward);
      expect(right.enabled, isFalse);
      await expectLater(nb.setStewardReplacesOthers(steward, codeId, true), throwsA(isA<NotebookException>()));
    });

    // What the box's own menu says, over the module the app builds.
    List<Command> menuOf(String box) => StewardBoxModule(actions: NotebookStewardActions(() => nb)).boxCommands(box);
    List<String> saysOf(String box) => [for (final c in menuOf(box)) c.label];
    Future<void> choose(String box, String label) => menuOf(box).firstWhere((c) => c.label == label).run();
    bool stored(String box) => jsonEncode(nb.current!.boxSettingsOf(box)).contains('replaceOthers');

    test("the box's menu: Let, Stop and Previous versions, for the box it was opened on", () async {
      await boot();
      final box = await note(on: false);
      final other = await note(on: false, y: 900);
      nb.current!.select(other);
      expect(saysOf(box), ['Let Mine replace text I wrote', 'Previous versions…']);
      await choose(box, 'Let Mine replace text I wrote');
      expect(saysOf(box), ['Stop Mine replacing text I wrote', 'Previous versions…']);
      expect(stored(other), isFalse);
      expect((await replace(p1, box)).ok, isTrue);
      await choose(box, 'Stop Mine replacing text I wrote');
      expect(stored(box), isFalse);
      expect((await replace(p1, box, text: 'again')).ok, isFalse);
      expect(textOf(inFile(p1, box)), newText);
    });

    test('a right not confirmed here is not shown as on, and can be allowed or stopped', () async {
      await boot();
      final box = await note();
      unconfirm(p1, box);
      final right = StewardBoxModule(actions: NotebookStewardActions(() => nb))
          .commands(_Host(nb.current!))
          .firstWhere((c) => c.id == StewardCommands.replaceOthers);
      nb.current!.select(box);
      expect(right.checked, isFalse);
      expect(right.enabled, isTrue);
      expect(saysOf(box).take(2), ['Let Mine replace text I wrote', 'Stop Mine replacing text I wrote']);
      await choose(box, 'Let Mine replace text I wrote');
      expect(right.checked, isTrue);
      unconfirm(p1, box);
      await choose(box, 'Stop Mine replacing text I wrote');
      expect(stored(box), isFalse);
      expect(saysOf(box).first, 'Let Mine replace text I wrote');
    });

    test('lowered to Read, the right can still be stopped', () async {
      await boot();
      final box = await note();
      await nb.setStewardLevel(box, codeId, StewardLevel.read);
      expect(saysOf(box).first, 'Stop Mine replacing text I wrote');
      await choose(box, 'Stop Mine replacing text I wrote');
      expect(stored(box), isFalse);
      expect(saysOf(box), ['Previous versions…']);
    });

    test('several stewards approved here: one named command each, and a right of one that is not', () async {
      await boot();
      final box = await note();
      final c = nb.current!;
      final binder = service.store.read().stewardApprovals.single.binder!;
      service.store.approveSteward('0123456789abcdef', binder: binder, box: 'former', closedWrites: false);
      final right = StewardBoxModule(actions: NotebookStewardActions(() => nb))
          .commands(_Host(c))
          .firstWhere((x) => x.id == StewardCommands.replaceOthers);
      c.select(box);
      expect(right.enabled, isTrue, reason: 'the right that is on can be switched off');
      expect(right.checked, isTrue);
      expect(saysOf(box).first, 'Stop Mine replacing text I wrote');
      await nb.setStewardLevel(box, '0123456789abcdef', StewardLevel.write);
      expect(saysOf(box).toSet(), {'Let an unnamed steward replace text I wrote', 'Stop Mine replacing text I wrote', 'Previous versions…'});

      c.commitBoxSettings(box, boxSettingsWithReplaceOthers(c.boxSettingsOf(box), const StewardRef(id: 'gone'), on: true));
      expect(saysOf(box), contains('Stop a steward not approved here replacing text I wrote'));
      await choose(box, 'Stop a steward not approved here replacing text I wrote');
      expect(saysOf(box).join(), isNot(contains('not approved here')));
      expect(nb.stewardReplacesOthers(box, codeId), isTrue, reason: "the other steward's right stays");
    });

    test('a choice made after another page opened changes nothing, also where that page has the box id', () async {
      await boot();
      final box = await note(on: false);
      final let = menuOf(box).first;
      final twin = nb.current!.page.node(box)! as BoxRecord;
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p2);
      nb.current!.insertBox(twin);
      await expectLater(let.run(), throwsA(isA<NotebookException>()));
      expect(stored(box), isFalse);
      expect(jsonEncode(dataOf(inFile(p1, box))), isNot(contains('replaceOthers')));
    });

    test('switched on elsewhere: asked by name once; Deny refuses, Allow replaces', () async {
      await boot();
      final box = await note();
      unconfirm(p1, box);
      // The revision is judged first: a denial is only what the user denied.
      final missing = await replace(p1, box, rev: null);
      refused(missing, AiLinkCode.badRequest, p1, box);
      expect((missing as AiLinkError).message, stewardCorrectionNeedsRevisionText);
      final stale = await replace(p1, box, rev: '0' * 16);
      refused(stale, AiLinkCode.stale, p1, box);
      expect((stale as AiLinkError).message, contains(revision(p1, box)));
      expect(asked, isEmpty, reason: 'no question for a call that has no current revision');

      decide = (_) async => false;
      refused(await replace(p1, box), AiLinkCode.notApproved, p1, box);
      expect(asked.single.replaceOthers, isTrue);
      expect(asked.single.message, contains('may replace text you wrote in "$oldText", set on another computer'));

      decide = (_) async => true;
      expect((await replace(p1, box)).ok, isTrue);
      expect(asked, hasLength(2));
      expect((await replace(p1, box, text: 'again')).ok, isTrue);
      expect(asked, hasLength(2));
    });

    test('not confirmed here, and no question could be asked: busy, not a denial (R-19)', () async {
      saveDelay = const Duration(minutes: 5);
      await boot();
      final box = await note();
      unconfirm(p1, box);
      // An unsaved move: the question waits until the file shows the same box.
      nb.current!.applyExternal(nb.current!.page.replaceNode(shown(box).withBounds(const Bounds(80, 640, 300, 40))));
      nb.stewardJobQueuedHook = (_) => nb.flush();
      refused(await replace(p1, box), AiLinkCode.busy, p1, box);
      expect(asked, isEmpty);
      nb.stewardJobQueuedHook = null;
      expect((await replace(p1, box)).ok, isTrue, reason: 'tried again, it asks');
      expect(asked, hasLength(1));
    });

    for (final (name, key) in [('the right', 'stewardReplaceConfirmed'), ('the level', 'stewardLevelsConfirmed')]) {
      test('$name is no longer confirmed when the text is replaced: busy, not a denial (R-19)', () async {
        await boot();
        final box = await note();
        historyHook = (step, _) async {
          if (step != 'published') return;
          final all = jsonDecode(service.store.file.readAsStringSync()) as Map<String, Object?>;
          expect(all.remove(key), isNotNull);
          service.store.file.writeAsStringSync(jsonEncode(all));
        };
        refused(await replace(p1, box), AiLinkCode.busy, p1, box);
        expect(asked, isEmpty);
      });
    }

    // As the box is when Write was given on another computer.
    void unconfirmLevel() {
      final all = jsonDecode(service.store.file.readAsStringSync()) as Map<String, Object?>;
      expect(all.remove('stewardLevelsConfirmed'), isNotNull);
      service.store.file.writeAsStringSync(jsonEncode(all));
    }

    Future<void> openAnother() async => nb.open(await nb.createPage(binderPath: nb.binderOfPage(p1)!));

    test('a closed page, Write and the right given elsewhere, and the level could not be read: busy, and the next try asks (R-23)', () async {
      await boot();
      final box = await note();
      await openAnother();
      unconfirm(p1, box);
      unconfirmLevel();
      final folder = File(nb.pageFileForTest(p1)!).absolute.parent.path;
      final store = gates.lastWhere((g) => g.directory.absolute.path == folder);
      var failed = 0;
      // Fails the level check's own read, once; the reads before it pass.
      Future<void> read() async {
        if (!'${StackTrace.current}'.contains('_unconfirmedLevel')) {
          store.beforeReadOnce = read;
          return;
        }
        failed++;
        throw const FileSystemException('held for a moment');
      }

      store.beforeReadOnce = read;
      refused(await replace(p1, box), AiLinkCode.busy, p1, box);
      expect(failed, 1);
      expect(asked, isEmpty);
      final r = await replace(p1, box);
      expect(r, isA<AiLinkStewardDone>(), reason: r.encode());
      expect(asked.map((a) => a.replaceOthers), [false, true], reason: 'the level, then the right');
      expect(textOf(inFile(p1, box)), newText);
      expect(records(), hasLength(1));
    });

    test("a closed page, and the correction's own read fails: busy, and the next try replaces (R-4)", () async {
      await boot();
      final box = await note();
      final rev = revision(p1, box);
      await openAnother();
      final folder = File(nb.pageFileForTest(p1)!).absolute.parent.path;
      final store = gates.lastWhere((g) => g.directory.absolute.path == folder);
      var failed = 0;
      Future<void> read() async {
        if (!'${StackTrace.current}'.contains('_stewardCorrect')) {
          store.beforeReadOnce = read;
          return;
        }
        failed++;
        throw const FileSystemException('held for a moment');
      }

      store.beforeReadOnce = read;
      refused(await replace(p1, box, rev: rev), AiLinkCode.busy, p1, box);
      expect(failed, 1);
      expect((await replace(p1, box, rev: rev)).ok, isTrue);
      expect(textOf(inFile(p1, box)), newText);
    });

    for (final open in [true, false]) {
      test('the level is no longer confirmed when the job starts, page ${open ? 'open' : 'closed'}: busy, and the next try asks (R-23)', () async {
        await boot();
        final box = await note();
        if (!open) await openAnother();
        nb.stewardJobQueuedHook = (_) async => unconfirmLevel();
        refused(await replace(p1, box), AiLinkCode.busy, p1, box);
        expect(asked, isEmpty);
        nb.stewardJobQueuedHook = null;
        expect((await replace(p1, box)).ok, isTrue);
        expect(asked, hasLength(1));
      });
    }

    test('the same for a replace without the right or a revision; an append answers as before (R-23)', () async {
      await boot();
      final box = await note(on: false);
      nb.stewardJobQueuedHook = (_) async => unconfirmLevel();
      refused(await replace(p1, box, rev: null), AiLinkCode.busy, p1, box);
      await nb.setStewardLevel(box, codeId, StewardLevel.write);
      await nb.flush();
      final r = await nb.handleAiLink(
        AiLinkSteward(
          code: code,
          session: 's',
          app: 'Test',
          stewardOp: 'edit_box',
          args: {'page_id': p1, 'box_id': box, 'mode': 'append', 'content': 'more'},
        ),
      );
      refused(r, AiLinkCode.notApproved, p1, box);
      expect(asked, isEmpty);
    });

    test('a No to the level is a denial, page open or closed (R-23)', () async {
      await boot();
      final box = await note();
      unconfirmLevel();
      decide = (_) async => false;
      refused(await replace(p1, box), AiLinkCode.notApproved, p1, box);
      await openAnother();
      refused(await replace(p1, box), AiLinkCode.notApproved, p1, box);
      expect(asked.map((a) => a.replaceOthers), [false, false]);
    });

    // The confirmation can't be removed while the file that holds it is damaged.
    for (final (name, until) in [('once', true), ('twice', false)]) {
      test('switched off, and the confirmation cannot be removed $name: the page is saved all the same (R-1)', () async {
        await boot();
        final box = await note();
        final file = service.store.file;
        final whole = file.readAsStringSync();
        final off = nb.stewardReplaceChoices(box).singleWhere((c) => !c.allow);
        final folder = File(nb.pageFileForTest(p1)!).absolute.parent.path;
        final store = gates.lastWhere((g) => g.directory.absolute.path == folder);
        store.beforeReplaceOnce = () async {
          if (until) file.writeAsStringSync(whole);
        };
        file.writeAsStringSync('damaged');
        if (until) {
          await off.run();
        } else {
          await expectLater(off.run(), throwsA(isA<NotebookException>().having((e) => e.message, 'message', replaceRightKeptText)));
          expect(file.readAsStringSync(), 'damaged');
          file.writeAsStringSync(whole);
        }
        expect(store.beforeReplaceOnce, isNull, reason: 'the page was saved');
        expect(jsonEncode(dataOf(inFile(p1, box))), isNot(contains('replaceOthers')));
        expect(confirmedReplaces(), hasLength(until ? 0 : 1));
      });
    }

    test('switched off, and neither the page nor the confirmation can be changed: the user is told of both (R-1)', () async {
      await boot();
      final box = await note();
      final file = service.store.file;
      final whole = file.readAsStringSync();
      final off = nb.stewardReplaceChoices(box).singleWhere((c) => !c.allow);
      for (final g in gates) {
        g.failReplace = const FileSystemException('disk full');
      }
      file.writeAsStringSync('damaged');
      await expectLater(off.run(), throwsA(isA<NotebookException>().having((e) => e.message, 'message', replaceRightNothingText)));
      for (final g in gates) {
        g.failReplace = null;
      }
      // As it says: on and off again clears it.
      file.writeAsStringSync(whole);
      expect(confirmedReplaces(), hasLength(1));
      await nb.setStewardReplacesOthers(box, codeId, true);
      await nb.setStewardReplacesOthers(box, codeId, false);
      expect(confirmedReplaces(), isEmpty);
    });

    for (final open in [true, false]) {
      test('switched off while the question is up, page ${open ? 'open' : 'closed'}: Allow confirms nothing (R-1)', () async {
        await boot();
        final box = await note();
        final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
        await nb.open(open ? p1 : p2);
        unconfirm(p1, box);
        final shownNow = Completer<void>();
        final answer = Completer<bool>();
        decide = (_) {
          shownNow.complete();
          return answer.future;
        };
        final r = replace(p1, box);
        await shownNow.future;
        if (!open) await nb.open(p1);
        await nb.setStewardReplacesOthers(box, codeId, false);
        if (!open) await nb.open(p2);
        answer.complete(true);
        refused(await r, AiLinkCode.notPermitted, p1, box);
        expect(confirmedReplaces(), isEmpty);
      });
    }
  });

  group('the revision and the box as it is', () {
    test('missing and stale', () async {
      await boot();
      final box = await note();
      final missing = await replace(p1, box, rev: null);
      refused(missing, AiLinkCode.badRequest, p1, box);
      expect((missing as AiLinkError).message, stewardCorrectionNeedsRevisionText);
      final stale = await replace(p1, box, rev: '0' * 16);
      refused(stale, AiLinkCode.stale, p1, box);
      expect((stale as AiLinkError).message, contains(revision(p1, box)));
    });

    test("the steward's own last text: as today without a revision, only over it with one", () async {
      await boot();
      final box = await note();
      expect(
        (await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'create_box', args: {'page_id': p1, 'content': 'mine'}))).ok,
        isTrue,
      );
      await nb.flush();
      final mine = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == 'noted.note' && b.id != box).id;
      refused(await replace(p1, mine, rev: '0' * 16), AiLinkCode.stale, p1, mine, text: 'mine');
      expect((await replace(p1, mine, text: 'mine two', rev: null)).ok, isTrue);
      expect(records(), isEmpty);
    });

    test('being edited', () async {
      await boot();
      final box = await note();
      nb.current!.setEditing(box, true);
      refused(await replace(p1, box), AiLinkCode.busy, p1, box);
      nb.current!.setEditing(box, false);
    });

    test('typing that starts while the old text is being kept', () async {
      await boot();
      final box = await note();
      historyHook = (step, _) async {
        if (step == 'published') nb.current!.setEditing(box, true);
      };
      refused(await replace(p1, box), AiLinkCode.busy, p1, box);
      nb.current!.setEditing(box, false);
    });

    test('an unsaved change of the box, made before the call', () async {
      await boot();
      final box = await note();
      final rev = revision(p1, box);
      nb.current!.replaceBoxData({
        box: noteCodec().decode({...dataOf(shown(box)), 'document': documentOf('typed before')}, 1),
      });
      final r = await replace(p1, box, rev: rev);
      expect((r as AiLinkError).code, AiLinkCode.stale);
      await nb.flush();
      expect(textOf(inFile(p1, box)), 'typed before');
      expect(records(), isEmpty);
    });

    test('an unsaved change of the box, made while the old text is being kept', () async {
      await boot();
      final box = await note();
      void type(String t) => nb.current!.replaceBoxData({
        box: noteCodec().decode({...dataOf(shown(box)), 'document': documentOf(t)}, 1),
      });
      historyHook = (step, _) async {
        if (step == 'published') type('typed meanwhile');
      };
      final r = await replace(p1, box);
      expect((r as AiLinkError).code, AiLinkCode.stale);
      expect(records(), isEmpty);
      expect(textOf(shown(box)), 'typed meanwhile');
      await nb.flush();
      expect(textOf(inFile(p1, box)), 'typed meanwhile');
    });

    test('a pending save of another box stays, beside the correction', () async {
      await boot();
      final box = await note();
      final other = await note(text: 'other', y: 900, on: false);
      historyHook = (step, _) async {
        if (step == 'published') {
          nb.current!.replaceBoxData({
            other: noteCodec().decode({...dataOf(shown(other)), 'document': documentOf('other typed')}, 1),
          });
        }
      };
      expect((await replace(p1, box)).ok, isTrue);
      await nb.flush();
      expect(textOf(inFile(p1, box)), newText);
      expect(textOf(inFile(p1, other)), 'other typed');
    });

    test('another version of the page arrives between keeping and replacing', () async {
      await boot();
      final box = await note();
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p2);
      final file = File(nb.pageFileForTest(p1)!);
      historyHook = (step, _) async {
        if (step != 'published') return;
        final p = readPage(file.readAsStringSync());
        final b = p.node(box)! as BoxRecord;
        file.writeAsStringSync(writePage(p.replaceNode(commitBox(b, noteCodec(), noteCodec().decode({...dataOf(b), 'document': documentOf('synced')}, 1)))));
      };
      final r = await replace(p1, box);
      refused(r, AiLinkCode.busy, p1, box, text: 'synced');
    });

    test('another version of the page arrives after the last check: it stays', () async {
      await boot();
      final box = await note();
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p2);
      final file = File(nb.pageFileForTest(p1)!);
      for (final store in gates) {
        store.beforeReplaceOnce = () async {
          final p = readPage(file.readAsStringSync());
          final b = p.node(box)! as BoxRecord;
          file.writeAsStringSync(writePage(p.replaceNode(commitBox(b, noteCodec(), noteCodec().decode({...dataOf(b), 'document': documentOf('synced')}, 1)))));
        };
      }
      final r = await replace(p1, box);
      refused(r, AiLinkCode.busy, p1, box, text: 'synced');
    });

    test('the right taken away, and the code revoked, between keeping and replacing', () async {
      await boot();
      final box = await note();
      historyHook = (step, _) async {
        if (step == 'published') unconfirm(p1, box);
      };
      refused(await replace(p1, box), AiLinkCode.busy, p1, box);

      await nb.setStewardReplacesOthers(box, codeId, true);
      await nb.flush();
      final steward = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
      Future<void>? revoked;
      // The user's click: from outside the job on the save chain.
      final clicks = Zone.current;
      historyHook = (step, _) async {
        if (step == 'published') revoked = clicks.run(() => nb.revokeSteward(steward, codeId));
      };
      final r = await replace(p1, box);
      await revoked;
      expect(r.ok, isFalse, reason: r.encode());
      expect(textOf(inFile(p1, box)), oldText);
      expect(records(), isEmpty);
    });

    // Each state of rule 5, on a closed page as another computer left it.
    for (final (name, make) in <(String, BoxRecord Function(BoxRecord b))>[
      ('sealed', (b) => b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward'))),
      ('conflicted', (b) => b.withConflicts([BoxConflict.other(node: b.toRaw(), at: 1)])),
      ('encrypted', (b) => _with(b, {'encrypted': true})),
      ('of a newer data version', (b) => _with(b, {'v': 99})),
      ('of another type', (b) => _with(b, {'type': 'noted.flow'})),
      ('malformed', (b) => _with(b, {}, data: {'document': 'x', 'settings': dataOf(b)['settings']})),
      (
        'with settings of a newer version',
        (b) => _with(
          b,
          {},
          data: {
            ...dataOf(b),
            'settings': {...dataOf(b)['settings']! as Map, 'v': 99},
          },
        ),
      ),
    ]) {
      test('a box $name is refused, and nothing is kept', () async {
        await boot();
        final box = await note();
        final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
        await nb.open(p2);
        final rev = revision(p1, box);
        final file = File(nb.pageFileForTest(p1)!);
        final p = readPage(file.readAsStringSync());
        final changed = make(p.node(box)! as BoxRecord);
        expect(changed.toRaw().text, isNot(p.node(box)!.toRaw().text));
        file.writeAsStringSync(writePage(p.replaceNode(changed)));
        final before = file.readAsBytesSync();
        final r = await replace(p1, box, rev: rev);
        expect(r.ok, isFalse, reason: r.encode());
        expect(file.readAsBytesSync(), before);
        expect(records(), isEmpty);
      });
    }
  });

  group('the history', () {
    for (final (name, step, break_) in <(String, String, Future<void> Function(File f))>[
      ('the write fails', 'written', (f) async => throw const FileSystemException('full')),
      ('it is cut short', 'written', (f) async => f.writeAsBytesSync(f.readAsBytesSync().sublist(0, 20))),
      ('it reads back different', 'published', (f) async => f.writeAsStringSync('{"format":1}')),
      ('it is gone', 'published', (f) async => f.deleteSync()),
    ]) {
      test('$name: nothing is replaced', () async {
        await boot();
        final box = await note();
        historyHook = (s, f) async {
          if (s == step) await break_(f);
        };
        final r = await replace(p1, box);
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, stewardCorrectionNotKeptText);
        expect(textOf(inFile(p1, box)), oldText);
        expect(await nb.previousVersions(box), isEmpty);
      });
    }

    test('a replace that may have landed keeps the record and says so', () async {
      await boot();
      final box = await note();
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p2);
      final file = File(nb.pageFileForTest(p1)!);
      for (final store in gates) {
        store.afterSaveOnce = () async {
          file.writeAsStringSync('someone else');
          throw const FileSystemException('lost');
        };
      }
      final r = await replace(p1, box);
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, anyOf(aiReplaceUnsureText, aiPublicationUnsureText));
      expect(records(), hasLength(1));
    });

    // The replace fails after its last check said yes: only the file says whether
    // it landed, whatever the error is.
    for (final (name, late_) in const <(String, Exception)>[
      ('the folder can not be reached', FolderUnavailableException()),
      ('the page is locked', NotebookException('late')),
      ('a system error', FileSystemException('late')),
    ]) {
      for (final open in [true, false]) {
        final where = open ? 'an open page' : 'a closed page';

        Future<(String, File)> ready() async {
          await boot();
          final box = await note();
          final file = File(nb.pageFileForTest(p1)!);
          if (!open) await nb.open(await nb.createPage(binderPath: nb.binderOfPage(p1)!));
          return (box, file);
        }

        test('$where, $name after the replace landed: it is answered as done, with the record kept', () async {
          final (box, _) = await ready();
          for (final store in gates) {
            store.afterSaveOnce = () async => throw late_;
          }
          final r = await replace(p1, box);
          expect(r, isA<AiLinkStewardDone>(), reason: r.encode());
          expect(textOf(inFile(p1, box)), newText);
          if (open) expect(textOf(shown(box)), newText);
          expect(records(), hasLength(1));
        });

        test('$where, $name, and the earlier file is back: it may have been saved, with the record kept', () async {
          final (box, file) = await ready();
          final before = file.readAsBytesSync();
          for (final store in gates) {
            store.afterSaveOnce = () async {
              file.writeAsBytesSync(before);
              throw late_;
            };
          }
          final r = await replace(p1, box);
          expect((r as AiLinkError).code, AiLinkCode.saveFailed);
          expect(r.message, aiReplaceUnsureText);
          expect(records(), hasLength(1));
        });
      }
    }

    test('a replace that fails before its last check replaced nothing: the record goes', () async {
      await boot();
      final box = await note();
      for (final store in gates) {
        store.failReplace = const FolderUnavailableException();
      }
      final r = await replace(p1, box);
      for (final store in gates) {
        store.failReplace = null;
      }
      refused(r, AiLinkCode.saveFailed, p1, box);
      expect((r as AiLinkError).message, contains('nothing was replaced'));
    });

    test('a replace the system refused for certain replaced nothing: the record goes', () async {
      await boot();
      final box = await note();
      final file = File(nb.pageFileForTest(p1)!), before = file.readAsBytesSync();
      for (final store in gates) {
        store.afterSaveOnce = () async {
          file.writeAsBytesSync(before); // as a refused publish leaves it
          throw const PublishNotInstalled('refused', '', null);
        };
      }
      final r = await replace(p1, box);
      refused(r, AiLinkCode.saveFailed, p1, box);
      expect((r as AiLinkError).message, contains('nothing was replaced'));
    });

    // The publication's final check fails once, as in steward_app_test's R-3.
    test('an unconfirmed publication keeps the record and says so', () async {
      await boot();
      final box = await note();
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p2);
      addTearDown(() {
        storedReadObserver = null;
        noFileStampsForTest = false;
      });
      final rev = revision(p1, box);
      nb.asideFinalReadHookForTest = (_) async {
        nb.asideFinalReadHookForTest = null;
        noFileStampsForTest = true;
        storedReadObserver = (_) {
          storedReadObserver = null;
          noFileStampsForTest = false;
        };
      };
      final r = await replace(p1, box, rev: rev);
      expect(nb.asideFinalReadHookForTest, isNull, reason: 'the final check was failed');
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, aiPublicationUnsureText);
      expect(records(), hasLength(1));
    });

    test('deleted at once when the box is encrypted or sealed, of that box alone', () async {
      await boot();
      for (final seal in [true, false]) {
        final box = await note(y: seal ? 600 : 800);
        final other = await note(y: seal ? 1000 : 1200);
        final had = records().length;
        expect((await replace(p1, box)).ok, isTrue);
        expect((await replace(p1, other)).ok, isTrue);
        expect(records(), hasLength(had + 2));
        final c = nb.current!;
        final b = shown(box);
        c.applyExternal(c.page.replaceNode(seal ? b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')) : _with(b, {'encrypted': true})));
        c.insertBox(createBox(noteCodec(), Bounds(400, seal ? 600 : 800, 300, 40)));
        await nb.flush();
        await realIoUntil(() => records().length <= had + 1, 'the kept text to be deleted');
        expect(records(), hasLength(had + 1));
        expect(await nb.previousVersions(box), isEmpty);
        expect(nb.restoreRefusal(box), isNotNull);
        expect(await nb.previousVersions(other), hasLength(1));
      }
    });

    test('the texts are in the history alone: no log, recovery, answer or other file', () async {
      await boot();
      final printed = <String>[];
      final print = debugPrint;
      debugPrint = (m, {wrapWidth}) => printed.add(m ?? '');
      addTearDown(() => debugPrint = print);
      final box = await note();
      final r = await replace(p1, box);
      expect(r.ok, isTrue);
      final failed = await replace(p1, box, rev: '0' * 16);
      historyHook = (_, _) async => throw const FileSystemException('full');
      await replace(p1, box, text: 'third $newText');
      expect('${printed.join()}${r.encode()}${failed.encode()}', isNot(anyOf(contains('zinnia'), contains('quokka'))));
      final binder = nb.binderOfPage(p1)!;
      expect(kept.path, isNot(startsWith(binder)));
      for (final f in root.listSync(recursive: true).whereType<File>()) {
        if (f.path.contains('steward-history')) continue;
        final text = latin1.decode(f.readAsBytesSync());
        expect(text, isNot(contains('zinnia')), reason: f.path);
        if (!f.path.endsWith('$p1.canvas') || !f.path.contains('Work')) expect(text, isNot(contains('quokka')), reason: f.path);
      }
    });
  });

  group('restore', () {
    test('puts the text back as one undo step, saves it, keeps the settings and what was there', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      final settings = jsonEncode(nb.current!.boxSettingsOf(box));
      final v = (await nb.previousVersions(box)).single;
      expect(v.by, 'Mine');
      await nb.restorePreviousVersion(box, v.id);
      expect(textOf(inFile(p1, box)), oldText);
      expect(jsonEncode(nb.current!.boxSettingsOf(box)), settings);
      final after = await nb.previousVersions(box);
      expect(after, hasLength(2), reason: "the steward's text was nowhere else");
      expect(noteToMarkdown({'document': await nb.previousVersion(box, after.firstWhere((e) => e.by.isEmpty).id)}).trim(), newText);
      nb.current!.undo();
      await nb.flush();
      expect(textOf(inFile(p1, box)), newText);
      await nb.restorePreviousVersion(box, v.id);
      expect(await nb.previousVersions(box), hasLength(3), reason: 'an older record of the same text may be gone tomorrow');
    });

    testWidgets('the dialog: list, text, Restore; and nothing once the box is encrypted', (tester) async {
      late String box;
      // File work and frames in turn until [done].
      Future<void> settle(bool Function() done) async {
        for (var i = 0; i < 1000 && !done(); i++) {
          await tester.runAsync(() => realIoPause(5));
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      Future<void> show() async {
        await tester.runAsync(() async => unawaited(showPreviousVersionsDialog(nb, box)));
        await settle(() => find.byKey(const ValueKey('version-text')).evaluate().isNotEmpty);
      }

      addTearDown(
        () => tester.runAsync(() async {
          if (!booted) return;
          booted = false;
          await nb.flush();
          nb.dispose();
          service.dispose();
          await deleteTestFolder(root);
        }),
      );
      await tester.runAsync(() async {
        await boot();
        box = await note();
        expect((await replace(p1, box)).ok, isTrue);
      });
      late BuildContext at;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) {
                at = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      previousVersionsContextOf = () => at;
      addTearDown(() => previousVersionsContextOf = null);

      await show();
      await settle(() => find.text(oldText).evaluate().isNotEmpty);
      expect(find.text('Replaced by Mine'), findsOneWidget);
      expect(find.text(oldText), findsOneWidget);
      // Outside the fake zone, where the save it starts can finish.
      final restore = tester.widget<FilledButton>(find.byKey(const ValueKey('versions-restore')));
      await tester.runAsync(() async {
        restore.onPressed!();
        await realIoUntil(() {
          try {
            return textOf(inFile(p1, box)) == oldText;
          } on FileSystemException {
            return false; // between the two steps of the replace
          }
        }, 'the restored text in the file');
      });
      await settle(() => find.byType(AlertDialog).evaluate().isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      expect(textOf(shown(box)), oldText);

      await show();
      expect(find.byType(ListTile), findsNWidgets(2));
      final c = nb.current!;
      await tester.runAsync(() async => c.applyExternal(c.page.replaceNode(_with(shown(box), {'encrypted': true})), save: false));
      await settle(() => find.byType(ListTile).evaluate().isEmpty);
      expect(find.byType(ListTile), findsNothing);
      expect(find.text(oldText), findsNothing);
      expect(find.byKey(const ValueKey('versions-restore')), findsNothing);
      expect(find.textContaining('This box is encrypted'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await settle(() => find.byType(AlertDialog).evaluate().isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
    });

    // Two corrections, then the dialog in a window of [size] with [textScale].
    Future<String> versions(WidgetTester tester, {Size size = const Size(800, 600), double textScale = 1, String first = oldText}) async {
      late String box;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(
        () => tester.runAsync(() async {
          if (!booted) return;
          booted = false;
          await nb.flush();
          nb.dispose();
          service.dispose();
          await deleteTestFolder(root);
        }),
      );
      await tester.runAsync(() async {
        await boot();
        box = await note(text: first);
        expect((await replace(p1, box, text: List.generate(60, (i) => 'line $i').join('\n\n'))).ok, isTrue);
        now = now.add(const Duration(minutes: 1));
        expect((await replace(p1, box, text: 'third')).ok, isTrue);
      });
      late BuildContext at;
      await tester.pumpWidget(
        MaterialApp(
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (c) {
                at = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      previousVersionsContextOf = () => at;
      addTearDown(() => previousVersionsContextOf = null);
      await tester.runAsync(() async => unawaited(showPreviousVersionsDialog(nb, box)));
      return box;
    }

    Future<void> until(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 400 && !done(); i++) {
        await tester.runAsync(() => realIoPause(5));
        await tester.pump(const Duration(milliseconds: 20));
      }
      if (!done()) fail('timed out waiting for the dialog');
    }

    bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

    for (final (name, size, scale) in [
      ('a short window', const Size(800, 300), 1.0),
      ('200% text', const Size(800, 600), 2.0),
      ('200% text in a short, narrow window', const Size(420, 420), 2.0),
    ]) {
      testWidgets('the dialog in $name: nothing overflows, and the whole text is reached', (tester) async {
        await versions(tester, size: size, textScale: scale);
        await until(tester, () => shows('line 59'));
        expect(tester.takeException(), isNull);
        final text = find.byKey(const ValueKey('version-text'));
        final scroll = tester.state<ScrollableState>(find.ancestor(of: text, matching: find.byType(Scrollable)).first);
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await tester.pump();
        final dialog = tester.getRect(find.byType(AlertDialog));
        expect(tester.getRect(text).bottom, lessThanOrEqualTo(dialog.bottom));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the dialog: heading, focus on the list, a mark on the chosen row, a place per version', (tester) async {
      await versions(tester, first: 'zinnia by the user, ' * 200);
      await until(tester, () => shows('line 59'));
      expect(find.text('Replaced text'), findsOneWidget);
      final rows = find.byType(ListTile);
      expect(rows, findsNWidgets(2));
      expect(Focus.of(tester.element(find.descendant(of: rows.first, matching: find.byType(Text)).first)).hasPrimaryFocus, isTrue);
      expect(find.descendant(of: rows.first, matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
      expect(find.descendant(of: rows.last, matching: find.byIcon(Icons.check_rounded)), findsNothing);
      ScrollPosition place() => tester
          .state<ScrollableState>(
            find.ancestor(of: find.byKey(const ValueKey('version-text')), matching: find.byType(Scrollable)).first,
          )
          .position;
      await tester.drag(find.ancestor(of: find.byKey(const ValueKey('version-text')), matching: find.byType(SingleChildScrollView)).first, const Offset(0, -120));
      await tester.pumpAndSettle();
      final was = place().pixels;
      expect(was, greaterThan(0));
      await tester.tap(rows.last);
      await until(tester, () => shows('zinnia by the user'));
      expect(place().maxScrollExtent, greaterThan(was));
      expect(place().pixels, 0);
      expect(find.descendant(of: rows.last, matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
      await tester.tap(rows.first);
      await until(tester, () => shows('line 59'));
      expect(place().pixels, was);
    });

    testWidgets('the dialog in a short window: a place per version, though the list scrolls with the text (R-22)', (tester) async {
      await versions(tester, size: const Size(800, 300), first: 'zinnia by the user, ' * 200);
      await until(tester, () => shows('line 59'));
      final rows = find.byType(ListTile);
      final text = find.byKey(const ValueKey('version-text'));
      ScrollPosition place() => tester.state<ScrollableState>(find.ancestor(of: text, matching: find.byType(Scrollable)).first).position;
      expect(find.ancestor(of: rows.first, matching: find.byType(Scrollable)).evaluate().single, find.ancestor(of: text, matching: find.byType(Scrollable)).evaluate().first, reason: 'one scroll view');
      // Reads on to [to], then goes back up to the list and chooses [row].
      Future<void> readThenChoose(double to, Finder row, String wait) async {
        place().jumpTo(to);
        await tester.pump();
        await tester.ensureVisible(row);
        await tester.pump();
        expect(place().pixels, lessThan(to));
        await tester.tap(row);
        await until(tester, () => shows(wait));
        await tester.pump();
      }

      await readThenChoose(700, rows.last, 'zinnia by the user');
      expect(tester.getRect(rows.last).overlaps(tester.getRect(find.byType(AlertDialog))), isTrue, reason: 'one not read yet begins at the list');
      expect(place().pixels, lessThan(300));
      await readThenChoose(400, rows.first, 'line 59');
      expect(place().pixels, 700);
      await readThenChoose(710, rows.last, 'zinnia by the user');
      expect(place().pixels, 400);
      expect(tester.takeException(), isNull);
    });

    for (final (name, size, scale) in [
      ('side by side', const Size(800, 600), 1.0),
      ('a low window', const Size(800, 300), 1.0),
      ('200% text', const Size(1000, 500), 2.0),
    ]) {
      testWidgets('the dialog by keyboard, $name: Tab reaches the replaced text, which the keys scroll', (tester) async {
        await versions(tester, size: size, textScale: scale);
        await until(tester, () => shows('line 59'));
        final text = find.byKey(const ValueKey('version-text'));
        bool onText() => Focus.maybeOf(tester.element(text))?.hasPrimaryFocus ?? false;
        ScrollableState view() => tester.state<ScrollableState>(find.ancestor(of: text, matching: find.byType(Scrollable)).first);
        double at() => view().position.pixels;
        Rect window() => tester.getRect(find.byWidget(view().widget));
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Border? mark() =>
            (tester.widget<DecoratedBox>(find.byKey(const ValueKey('version-text-mark'))).decoration as BoxDecoration).border as Border?;

        expect(Focus.of(tester.element(find.text('Replaced by Mine').first)).hasPrimaryFocus, isTrue, reason: 'starts on the list');
        for (var i = 0; i < 4 && !onText(); i++) {
          await press(LogicalKeyboardKey.tab);
        }
        expect(onText(), isTrue, reason: 'Tab reaches the replaced text');
        final primary = Theme.of(tester.element(text)).colorScheme.primary;
        expect(mark()!.top.color, primary);
        expect(mark()!.top.width, 2);
        // It begins at its start, not at its end.
        expect(tester.getRect(text).top, greaterThanOrEqualTo(window().top));
        expect(tester.getRect(text).top, lessThan(window().bottom));

        final start = at();
        await press(LogicalKeyboardKey.arrowDown);
        final line = at() - start;
        expect(line, greaterThan(0));
        await press(LogicalKeyboardKey.arrowUp);
        expect(at(), start);
        await press(LogicalKeyboardKey.pageDown);
        final page = at() - start;
        expect(page, greaterThan(line));
        await press(LogicalKeyboardKey.pageUp);
        expect(at(), start);
        await press(LogicalKeyboardKey.end);
        expect(at(), view().position.maxScrollExtent);
        await press(LogicalKeyboardKey.home);
        expect(tester.getRect(text).top, greaterThanOrEqualTo(window().top - 1));
        expect(tester.getRect(text).top, lessThan(window().bottom));
        expect(onText(), isTrue);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await press(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        expect(onText(), isFalse);
        expect(mark(), isNull);
        await press(LogicalKeyboardKey.tab);
        expect(onText(), isTrue);
        await press(LogicalKeyboardKey.escape);
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the dialog words its introduction for both kinds of row', (tester) async {
      await versions(tester);
      await until(tester, () => shows('line 59'));
      expect(find.text('Earlier text of this box, kept on this device for 30 days.'), findsOneWidget);
    });

    testWidgets('the dialog: "Replaced text" is a heading to a screen reader', (tester) async {
      await versions(tester);
      await until(tester, () => shows('line 59'));
      expect(tester.getSemantics(find.text('Replaced text')), isSemantics(isHeader: true));
    });

    testWidgets('the dialog: what went wrong is announced', (tester) async {
      await versions(tester);
      await until(tester, () => shows('line 59'));
      await tester.runAsync(() async => nb.open(await nb.createPage(binderPath: nb.binderOfPage(p1)!)));
      tester.widget<FilledButton>(find.byKey(const ValueKey('versions-restore'))).onPressed!();
      await until(tester, () => shows('The box is no longer on this page.'));
      expect(tester.getSemantics(find.byKey(const ValueKey('versions-note'))), isSemantics(isLiveRegion: true));
    });

    testWidgets('a question that opened above the dialog while it restores stays: the dialog removes itself alone (R-5)', (tester) async {
      final box = await versions(tester);
      await until(tester, () => shows('line 59'));
      // Made outside the fake zone, where the restore waits for it.
      final held = (await tester.runAsync(() async => Completer<void>()))!;
      var keeping = false;
      historyHook = (step, _) async {
        if (step != 'published') return;
        keeping = true;
        await held.future;
      };
      final restore = tester.widget<FilledButton>(find.byKey(const ValueKey('versions-restore')));
      await tester.runAsync(() async {
        restore.onPressed!();
      });
      await until(tester, () => keeping);
      bool? answer;
      final request = AiApprovalRequest(app: 'Test', write: true, label: 'Mine', perWrite: false, expired: Completer<void>().future);
      unawaited(showDialog<bool>(context: previousVersionsContextOf!()!, builder: (_) => AiApprovalDialog(request: request)).then((a) => answer = a));
      await tester.pumpAndSettle();
      expect(find.byType(AiApprovalDialog), findsOneWidget);
      await tester.runAsync(() async => held.complete());
      await until(tester, () => find.byType(PreviousVersionsDialog).evaluate().isEmpty);
      await tester.pumpAndSettle();
      expect(textOf(shown(box)), contains('line 59'));
      expect(find.byType(AiApprovalDialog), findsOneWidget);
      expect(answer, isNull, reason: 'only the user answers');
      await tester.tap(find.text('Allow'));
      await tester.pumpAndSettle();
      expect(answer, isTrue);
    });

    for (final (what, seal) in [('sealed', true), ('encrypted', false)]) {
      testWidgets('a box $what while a version is being restored: its text and the list go at once, and stay gone (R-6)', (tester) async {
        final box = await versions(tester);
        await until(tester, () => shows('line 59'));
        final held = (await tester.runAsync(() async => Completer<void>()))!;
        var keeping = false;
        historyHook = (step, _) async {
          if (step != 'published') return;
          keeping = true;
          await held.future;
        };
        final restore = tester.widget<FilledButton>(find.byKey(const ValueKey('versions-restore')));
        await tester.runAsync(() async {
          restore.onPressed!();
        });
        await until(tester, () => keeping);
        expect(shows('line 59'), isTrue);
        await tester.runAsync(() async {
          final c = nb.current!;
          final b = shown(box);
          c.applyExternal(c.page.replaceNode(seal ? b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')) : _with(b, {'encrypted': true})));
        });
        await until(tester, () => !shows('line 59'));
        expect(find.byType(ListTile), findsNothing);
        await tester.runAsync(() async => held.complete());
        await until(tester, () => shows('Nothing was restored.') || shows('This box'));
        expect(find.byKey(const ValueKey('version-text')), findsNothing);
        expect(find.byType(ListTile), findsNothing);
        expect(find.byKey(const ValueKey('versions-restore')), findsNothing);
      });
    }

    testWidgets('the toolbar button asks which, where there is more than one choice', (tester) async {
      final box = await versions(tester);
      await until(tester, () => shows('line 59'));
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      unconfirm(p1, box);
      nb.current!.select(box);
      final right = StewardBoxModule(actions: NotebookStewardActions(() => nb))
          .commands(_Host(nb.current!))
          .firstWhere((c) => c.id == StewardCommands.replaceOthers);
      await tester.runAsync(() async => unawaited(right.run()));
      await tester.pumpAndSettle();
      expect(find.text('Let Mine replace text I wrote'), findsOneWidget);
      await tester.tap(find.text('Stop Mine replacing text I wrote'));
      await until(tester, () => !jsonEncode(nb.current!.boxSettingsOf(box)).contains('replaceOthers'));
    });

    // Switching off while the confirmations can't be written: the user is told.
    for (final menu in [true, false]) {
      testWidgets('a refusal of the choice picked ${menu ? "in the box's menu" : 'in the dialog of choices'} is shown (U-1)', (tester) async {
        late String box;
        // Closed at the end of the body: what the app started under the test's
        // clock finishes only while frames are pumped, not in a tear-down.
        addTearDown(
          () => tester.runAsync(() async {
            if (!booted) return;
            booted = false;
            await nb.flush();
            nb.dispose();
            service.dispose();
            await deleteTestFolder(root);
          }),
        );
        await tester.runAsync(() async {
          await boot();
          box = await note();
          await nb.open(p1);
          await nb.flush();
        });
        tester.view.physicalSize = const Size(1600, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final BuildContext Function() at;
        if (menu) {
          await tester.pumpWidget(NotedApp(notebook: nb, settings: AppSettings(null)));
          at = () => tester.element(find.byType(Home));
        } else {
          await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
          at = () => tester.element(find.byType(Scaffold));
        }
        previousVersionsContextOf = at;
        addTearDown(() => previousVersionsContextOf = null);
        await tester.pump(const Duration(milliseconds: 300));
        if (menu) {
          await tester.runAsync(() => tester.tapAt(tester.getCenter(find.byKey(ValueKey('box-chrome-$box'))), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse));
        } else {
          await tester.runAsync(() async => unawaited(showReplaceChoicesDialog(NotebookStewardActions(() => nb).replaceChoices(box))));
        }
        final stop = find.text('Stop Mine replacing text I wrote');
        await until(tester, () => stop.evaluate().isNotEmpty);
        await tester.pump(const Duration(milliseconds: 300));
        // Only now: the choices' names are read from it.
        service.store.file.writeAsStringSync('damaged');
        await tester.runAsync(() => tester.tap(stop));
        await until(tester, () => shows(replaceRightKeptText));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.getSize(find.textContaining(replaceRightKeptText)).width, lessThanOrEqualTo(440));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter); // OK has the focus
        await tester.pumpAndSettle();
        expect(find.textContaining(replaceRightKeptText), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
        var flushed = false;
        await tester.runAsync(() async => unawaited(nb.flush().then((_) => flushed = true)));
        await until(tester, () => flushed);
        booted = false;
        nb.dispose();
        service.dispose();
        var deleted = false;
        await tester.runAsync(() async => unawaited(deleteTestFolder(root).then((_) => deleted = true)));
        await until(tester, () => deleted);
      });
    }

    testWidgets('the dialog refuses once another page is open, also one with the box id', (tester) async {
      final box = await versions(tester);
      await until(tester, () => shows('line 59'));
      final twin = nb.current!.page.node(box)! as BoxRecord;
      await tester.runAsync(() async {
        final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
        await nb.open(p2);
        nb.current!.insertBox(twin);
      });
      final restore = tester.widget<FilledButton>(find.byKey(const ValueKey('versions-restore')));
      restore.onPressed!();
      await until(tester, () => shows('The box is no longer on this page.'));
      expect(find.byKey(const ValueKey('versions-restore')), findsNothing);
    });

    test('a steward without a name is named so in the question and in the list', () async {
      await boot();
      final box = await note();
      unconfirm(p1, box);
      await nb.flush();
      nb.dispose();
      final named = Directory('${root.path}/Work')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => utf8.decode(f.readAsBytesSync(), allowMalformed: true).contains('"Mine"'))
          .toList();
      expect(named, isNotEmpty);
      for (final f in named) {
        f.writeAsStringSync(f.readAsStringSync().replaceAll('"Mine"', '""'));
      }
      nb = makeNotebook();
      wire();
      await nb.load();
      await nb.open(p1);
      expect((await replace(p1, box)).ok, isTrue);
      expect(asked.single.label, 'An unnamed steward');
      expect((await nb.previousVersions(box)).single.by, 'an unnamed steward');
    });

    test('the correction itself is one undo step', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      nb.current!.undo();
      await nb.flush();
      expect(textOf(inFile(p1, box)), oldText);
    });

    test('after a restart, over newer text', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      await nb.flush();
      nb.dispose();
      nb = makeNotebook();
      wire();
      await nb.load();
      await nb.open(p1);
      nb.current!.replaceBoxData({
        box: noteCodec().decode({...dataOf(shown(box)), 'document': documentOf('newer')}, 1),
      });
      final v = (await nb.previousVersions(box)).single;
      await nb.restorePreviousVersion(box, v.id);
      expect(textOf(inFile(p1, box)), oldText);
      final own = (await nb.previousVersions(box)).firstWhere((e) => e.by.isEmpty);
      expect(noteToMarkdown({'document': await nb.previousVersion(box, own.id)}).trim(), 'newer');
    });

    test('the box changes while its text is being kept: nothing is restored', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      final v = (await nb.previousVersions(box)).single;
      historyHook = (step, _) async {
        if (step != 'published') return;
        nb.current!.replaceBoxData({
          box: noteCodec().decode({...dataOf(shown(box)), 'document': documentOf('typed')}, 1),
        });
      };
      await expectLater(nb.restorePreviousVersion(box, v.id), throwsA(isA<NotebookException>()));
      expect(textOf(shown(box)), 'typed');
      expect(await nb.previousVersions(box), hasLength(1));
    });

    test('the text that is there cannot be kept: nothing is restored', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      final v = (await nb.previousVersions(box)).single;
      historyHook = (_, _) async => throw const FileSystemException('full');
      await expectLater(nb.restorePreviousVersion(box, v.id), throwsA(isA<NotebookException>()));
      expect(textOf(shown(box)), newText);
    });

    test('refused with why: conflicted, sealed, encrypted, being edited, a type switched off, read-only', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      expect(nb.restoreRefusal(box), isNull);
      final v = (await nb.previousVersions(box)).single;
      final c = nb.current!;
      final page = c.page, b = shown(box);
      final sealed = b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward'));
      for (final (changed, why) in [
        (b.withConflicts([BoxConflict.other(node: b.toRaw(), at: 1)]), 'sync conflict'),
        (sealed, sealRefusal(sealed)!),
        (_with(b, {'encrypted': true}), 'encrypted'),
      ]) {
        c.applyExternal(page.replaceNode(changed), save: false);
        expect(nb.restoreRefusal(box), contains(why));
        await expectLater(nb.restorePreviousVersion(box, v.id), throwsA(isA<NotebookException>()));
      }
      c.applyExternal(page, save: false);
      c.setEditing(box, true);
      expect(nb.restoreRefusal(box), contains('editing'));
      c.setEditing(box, false);
      expect(nb.restoreRefusal(box), isNull);
      c.readOnly = true;
      expect(nb.restoreRefusal(box), contains('read-only'));
      c.readOnly = false;
      expect(textOf(shown(box)), newText);
    });

    test("a record of another page's box with the same id is not restored", () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      final v = (await nb.previousVersions(box)).single;
      final twin = shown(box);
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p2);
      nb.current!.insertBox(twin);
      await nb.flush();
      expect(textOf(inFile(p2, box)), newText);
      await expectLater(nb.restorePreviousVersion(box, v.id), throwsA(isA<NotebookException>()));
      expect(textOf(shown(box)), newText);
    });

    test("a record whose file became another page's or box's is not restored (R-21)", () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      final v = (await nb.previousVersions(box)).single;
      final file = records().single;
      final j = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      for (final other in [
        {'pageId': 'another'},
        {'boxId': 'another'},
      ]) {
        file.writeAsStringSync(jsonEncode({...j, ...other}));
        await expectLater(nb.restorePreviousVersion(box, v.id), throwsA(isA<NotebookException>()), reason: '$other');
        expect(textOf(shown(box)), newText);
        expect(textOf(inFile(p1, box)), newText);
        expect(records(), hasLength(1));
      }
    });
  });

  // The review of 2026-12-28.
  group('a replace with a revision', () {
    // A note the steward wrote; the text is its own.
    Future<String> own(String text) async {
      final r = await nb.handleAiLink(
        AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'create_box', args: {'page_id': p1, 'type': 'note', 'content': text}),
      );
      expect(r, isA<AiLinkStewardDone>(), reason: r.encode());
      await nb.flush();
      return (r as AiLinkStewardDone).result['box']! as String;
    }

    void type(String box, String text) => nb.current!.replaceBoxData({
      box: noteCodec().decode({...dataOf(shown(box)), 'document': documentOf(text)}, 1),
    });

    // Another computer's version of [box] in the page file, by [write].
    void synced(String box, String text, {String? by}) {
      final file = File(nb.pageFileForTest(p1)!);
      final p = readPage(file.readAsStringSync());
      final b = p.node(box)! as BoxRecord;
      final codec = noteCodec();
      final data = by == null
          ? codec.decode({...dataOf(b), 'document': documentOf(text)}, 1)
          : codec.stewardWrite(codec.decode(dataOf(b), 1), StewardWrite(content: text, mode: StewardWriteMode.replace, code: by));
      file.writeAsStringSync(writePage(p.replaceNode(commitBox(b, codec, data))));
    }

    test('never answers with the revision of what is only on screen', () async {
      saveDelay = const Duration(minutes: 5);
      await boot();
      final box = await own('alpha');
      final alpha = revision(p1, box);
      type(box, 'beta');
      await nb.flush();
      expect(textOf(inFile(p1, box)), 'beta');
      nb.current!.undo();
      expect(textOf(shown(box)), 'alpha');
      for (final rev in [revision(p1, box), alpha, '0' * 16]) {
        final r = await replace(p1, box, rev: rev);
        expect((r as AiLinkError).code, AiLinkCode.stale, reason: r.message);
        expect(r.message, isNot(contains(alpha)));
        expect(textOf(shown(box)), 'alpha');
      }
      expect(textOf(inFile(p1, box)), 'beta');
    });

    for (final (name, by) in [('someone', false), ('the same steward elsewhere', true)]) {
      test("the steward's own text, over a version $name wrote and Noted has not read yet: refused", () async {
        await boot();
        final box = await own('alpha');
        final rev = revision(p1, box);
        synced(box, 'beta', by: by ? codeId : null);
        final r = await replace(p1, box, rev: rev);
        expect(r, isA<AiLinkError>(), reason: r.encode());
        if (by) expect((r as AiLinkError).code, AiLinkCode.stale);
        await nb.flush();
        expect(textOf(inFile(p1, box)), 'beta');
        expect(textOf(shown(box)), 'beta');
        expect(dataOf(inFile(p1, box)).toString(), isNot(contains('quokka')));
        expect(inFile(p1, box).conflicts, isEmpty);
      });
    }

    test("the steward's own text: replaced in the file at once, still its own, nothing kept", () async {
      await boot();
      final box = await own('alpha');
      for (final open in [true, false]) {
        if (!open) await nb.open(await nb.createPage(binderPath: nb.binderOfPage(p1)!));
        final text = open ? 'beta' : 'gamma';
        final r = await replace(p1, box, text: text);
        expect(r, isA<AiLinkStewardDone>(), reason: r.encode());
        expect((r as AiLinkStewardDone).result['revision'], revision(p1, box));
        expect(r.result.containsKey('replaced_others'), isFalse);
        expect(textOf(inFile(p1, box)), text);
      }
      expect(records(), isEmpty);
      expect((await replace(p1, box, text: 'delta', rev: null)).ok, isTrue, reason: 'it is still its own');
    });

    test('where the right is off, the old answers', () async {
      await boot();
      final box = await note(on: false);
      for (final rev in [null, '0' * 16, revision(p1, box)]) {
        final r = await replace(p1, box, rev: rev);
        refused(r, AiLinkCode.notPermitted, p1, box);
        expect((r as AiLinkError).message, stewardReplaceChangedText);
      }
    });
  });

  group('what the call must say', () {
    Future<AiLinkResponse> send(String box, Map<String, Object?> args) => nb.handleAiLink(
      AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'edit_box', args: {'page_id': p1, 'box_id': box, 'mode': 'replace', ...args}),
    );

    test('a label with a revision, and a replace without content, are refused before anything is asked or changed', () async {
      await boot();
      final box = await note();
      unconfirm(p1, box);
      final rev = revision(p1, box);
      final before = File(nb.pageFileForTest(p1)!).readAsBytesSync();
      for (final (args, why) in [
        ({'content': newText, 'expect_revision': rev, 'label': 'SOURCE'}, stewardLabelWithRevisionText),
        ({'expect_revision': rev}, stewardReplaceNeedsContentText),
        ({'content': 7, 'expect_revision': rev}, stewardReplaceNeedsContentText),
        (<String, Object?>{}, stewardReplaceNeedsContentText),
      ]) {
        final r = await send(box, args);
        refused(r, AiLinkCode.badRequest, p1, box);
        expect((r as AiLinkError).message, why);
      }
      expect(asked, isEmpty);
      expect(File(nb.pageFileForTest(p1)!).readAsBytesSync(), before);
    });

    test('an empty text empties the box', () async {
      await boot();
      final box = await note();
      expect((await send(box, {'content': '', 'expect_revision': revision(p1, box)})).ok, isTrue);
      expect(textOf(inFile(p1, box)), isEmpty);
      expect(records(), hasLength(1));
    });
  });

  group('a closed page with an edit waiting in recovery', () {
    // [change] is made while page p1 can't be saved, and p1 is left with it.
    Future<void> leaveUnsaved(Future<void> Function() change) async {
      final p2 = await nb.createPage(binderPath: nb.binderOfPage(p1)!);
      await nb.open(p1);
      for (final g in gates) {
        g.failReplace = const FileSystemException('disk full');
      }
      await change();
      try {
        await nb.flush();
      } on Object {
        // It stays in recovery.
      }
      await nb.open(p2);
      expect(nb.currentId, p2);
      for (final g in gates) {
        g.failReplace = null;
      }
    }

    test('a typed change: refused, and it lands', () async {
      await boot();
      final box = await note();
      final rev = revision(p1, box);
      await leaveUnsaved(() async {
        nb.current!.replaceBoxData({
          box: noteCodec().decode({...dataOf(shown(box)), 'document': documentOf('typed')}, 1),
        });
      });
      expect(textOf(inFile(p1, box)), oldText, reason: 'the edit is in recovery alone');
      refused(await replace(p1, box, rev: rev), AiLinkCode.busy, p1, box);
      await nb.recoverNowForTest();
      expect(textOf(inFile(p1, box)), 'typed');
    });

    test('a pending switch-off: refused, and it lands', () async {
      await boot();
      final box = await note();
      final rev = revision(p1, box);
      await leaveUnsaved(() async {
        try {
          await nb.setStewardReplacesOthers(box, codeId, false);
        } on Object {
          // Said to the user; it stays in recovery.
        }
      });
      refused(await replace(p1, box, rev: rev), AiLinkCode.busy, p1, box);
      await nb.recoverNowForTest();
      expect(BoxSettings.read(dataOf(inFile(p1, box))['settings'])!.replacesOthers(StewardRef.forCode(codeId)), isFalse);
    });

    for (final how in ['the setting', "the box's menu"]) {
      test('switched off by $how while the page cannot be saved: allowed again elsewhere, it is asked about (R-1)', () async {
        await boot();
        final box = await note();
        final file = File(nb.pageFileForTest(p1)!);
        final on = file.readAsStringSync();
        final rev = revision(p1, box);
        await leaveUnsaved(() async {
          final off = how == 'the setting'
              ? nb.setStewardReplacesOthers(box, codeId, false)
              : nb.stewardReplaceChoices(box).singleWhere((c) => !c.allow).run();
          await expectLater(off, throwsA(isA<NotebookException>()), reason: 'the save failed');
        });
        expect(confirmedReplaces(), isEmpty);
        refused(await replace(p1, box, rev: rev), AiLinkCode.busy, p1, box);
        expect(asked, isEmpty, reason: 'an Allow now would confirm what the user just took away');
        await nb.recoverNowForTest();
        expect(file.readAsStringSync(), isNot(contains('replaceOthers')));
        expect(confirmedReplaces(), isEmpty);
        // Another computer switches it on.
        file.writeAsStringSync(on);
        decide = (_) async => false;
        refused(await replace(p1, box), AiLinkCode.notApproved, p1, box);
        expect(asked.single.replaceOthers, isTrue);
      });
    }
  });

  group('what is kept goes when the box is sealed elsewhere', () {
    void sealInFile(String box) {
      final file = File(nb.pageFileForTest(p1)!);
      final p = readPage(file.readAsStringSync());
      final b = p.node(box)! as BoxRecord;
      file.writeAsStringSync(writePage(p.replaceNode(b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')))));
    }

    test('the open page takes the version, with nothing to save', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      await nb.flush();
      sealInFile(box);
      await nb.checkFile(nb.pageFileForTest(p1)!);
      expect(shown(box).isSealed, isTrue);
      await realIoUntil(() => records().isEmpty, 'the kept text to be deleted');
      expect(records(), isEmpty);
    });

    test('the page is opened', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      await nb.open(await nb.createPage(binderPath: nb.binderOfPage(p1)!));
      sealInFile(box);
      await nb.open(p1);
      expect(shown(box).isSealed, isTrue);
      await realIoUntil(() => records().isEmpty, 'the kept text to be deleted');
      expect(records(), isEmpty);
    });

    test('too old: deleted at the start and once a day, with no page read', () async {
      await boot();
      final box = await note();
      expect((await replace(p1, box)).ok, isTrue);
      await nb.flush();
      nb.dispose();
      final daily = <void Function()>[];
      final zone = Zone.current.fork(
        specification: ZoneSpecification(
          createPeriodicTimer: (self, parent, z, period, f) {
            if (period != const Duration(days: 1)) return parent.createPeriodicTimer(z, period, f);
            final t = parent.createPeriodicTimer(z, period, f);
            daily.add(() => f(t));
            return t;
          },
        ),
      );
      zone.run(() => nb = makeNotebook());
      wire();
      await zone.run(() => nb.load());
      expect(records(), hasLength(1));
      now = now.add(const Duration(days: 31));
      expect(daily, hasLength(1));
      daily.single();
      await realIoUntil(() => records().isEmpty, 'the old text to be deleted');
      expect(records(), isEmpty);

      final late = File('${kept.path}/00000000000000a1.json');
      late.writeAsStringSync(
        jsonEncode({
          'format': 1,
          'binderId': 'b',
          'pageId': 'p',
          'boxId': 'x',
          'at': DateTime.utc(2020).toIso8601String(),
          'beforeRevision': '0' * 16,
          'afterRevision': '1' * 16,
          'document': documentOf('old'),
        }),
      );
      nb.dispose();
      nb = makeNotebook();
      wire();
      await nb.load();
      await realIoUntil(() => !late.existsSync(), 'the old text to be deleted at the start');
      expect(late.existsSync(), isFalse);
    });
  });

  test('a question nobody answered is logged by its right and the box, never its text', () async {
    timings = const AiLinkTimings(approval: Duration(milliseconds: 200));
    await boot();
    final box = await note();
    unconfirm(p1, box);
    decide = (_) => Completer<bool>().future;
    refused(await replace(p1, box), AiLinkCode.timeout, p1, box);
    final missed = service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
    expect(missed, hasLength(1));
    expect(missed.single.extra['asked'], allOf(contains('replace text you wrote'), contains(box)));
    for (final f in data.listSync(recursive: true).whereType<File>()) {
      expect(latin1.decode(f.readAsBytesSync()), isNot(contains('zinnia')), reason: f.path);
    }
  });

  for (final open in [true, false]) {
    test('the level question nobody answered is logged by the box, never its text, page ${open ? 'open' : 'closed'} (R-3)', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 200));
      await boot();
      final box = await note();
      if (!open) await nb.open(await nb.createPage(binderPath: nb.binderOfPage(p1)!));
      unconfirm(p1, box);
      final all = jsonDecode(service.store.file.readAsStringSync()) as Map<String, Object?>;
      expect(all.remove('stewardLevelsConfirmed'), isNotNull);
      service.store.file.writeAsStringSync(jsonEncode(all));
      decide = (_) => Completer<bool>().future;
      refused(await replace(p1, box), AiLinkCode.timeout, p1, box);
      expect(asked.single.replaceOthers, isFalse);
      expect(asked.single.autoCommitName, oldText, reason: 'the question itself names the box by its first line');
      final missed = service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();
      expect(missed.single.extra['asked'], 'confirm settings for box $box');
      for (final f in data.listSync(recursive: true).whereType<File>()) {
        expect(latin1.decode(f.readAsBytesSync()), isNot(contains('zinnia')), reason: f.path);
      }
    });
  }

  test('Save a copy elsewhere: the copy has no right to replace, and the page keeps its own', () async {
    await boot();
    final box = await note();
    final before = File(nb.pageFileForTest(p1)!).readAsBytesSync();
    await nb.saveCopyElsewhere();
    final copy = Directory('${root.path}/Elsewhere').listSync().whereType<File>().firstWhere((f) => f.path.endsWith('.canvas'));
    final b = readPage(copy.readAsStringSync()).node(box)! as BoxRecord;
    expect(textOf(b), oldText);
    expect(copy.readAsStringSync(), isNot(contains('replaceOthers')));
    expect(File(nb.pageFileForTest(p1)!).readAsBytesSync(), before);
  });

  test('Save a copy elsewhere: nothing but the right goes: a tracker keeps its review and applied proposals, boxes their ids, levels and seals (R-18)', () async {
    await boot();
    final box = await note();
    final c = nb.current!;
    final flow = nb.modules.codecs.codecFor(flowTypeId)!;
    final tracker = commitBox(
      createBox(flow, const Bounds(400, 600, 400, 300)),
      flow,
      flow.decode({
        'view': 'roadmap',
        'tracker': {
          'v': 1,
          'applied': [
            {'id': 'appl0001', 'at': 5},
          ],
        },
        flowReviewKey: {'at': 9, 'by': 'steward', 'text': 'Last review'},
        'settings': {
          'v': 1,
          'steward': {
            'access': {codeId: 'organize'},
          },
        },
        'statuses': <Object?>[],
        'items': <Object?>[],
      }, 1),
    );
    c.insertBox(tracker);
    final plain = createBox(noteCodec(), const Bounds(40, 1000, 300, 40)).withLabel(BoxLabel.snapshot);
    c.insertBox(plain.withSeal(BoxSeal(rev: plain.rev, at: 1, by: 'steward')));
    await nb.flush();
    final page = readPage(File(nb.pageFileForTest(p1)!).readAsStringSync());
    expect(dataOf(inFile(p1, tracker.id)), allOf(contains(flowReviewKey), contains('settings')), reason: 'the control');

    await nb.saveCopyElsewhere();
    final file = Directory('${root.path}/Elsewhere').listSync().whereType<File>().firstWhere((f) => f.path.endsWith('.canvas'));
    final copy = readPage(file.readAsStringSync());
    expect(file.readAsStringSync(), isNot(contains('replaceOthers')));
    expect([for (final n in copy.nodes) n.id], [for (final n in page.nodes) n.id]);
    for (final n in page.nodes) {
      if (n.id != box) expect(copy.node(n.id)!.toRaw(), n.toRaw(), reason: n.id);
    }
    // The note: its settings without the right, and nothing else of its data.
    final was = dataOf(inFile(p1, box));
    ((was['settings']! as Map)['steward'] as Map).remove('replaceOthers');
    expect(dataOf(copy.node(box)! as BoxRecord), was);
    expect(BoxSettings.read(was['settings'])!.stewardAccess, isNotEmpty);
  });
}

const Object _current = Object();

// [b] with keys of its record changed, as another program's file would hold it.
BoxRecord _with(BoxRecord b, Map<String, Object?> noted, {Map<String, Object?>? data}) {
  final j = jsonDecode(b.toRaw().text) as Map<String, Object?>;
  final n = {...j['noted']! as Map<String, Object?>, ...noted};
  j['noted'] = n;
  if (data != null) {
    (j.containsKey('data') ? j : n)['data'] = data;
  }
  return readNode(RawJson.encode(j), fallbackId: b.id) as BoxRecord;
}

class _Host implements CommandHost {
  _Host(this.controller);

  @override
  final CanvasController controller;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
