// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/previous_versions_dialog.dart';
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

  Notebook makeNotebook() => Notebook(
    GateStore(Directory('${data.path}/pages')..createSync()),
    buildModules(aiAccess: service),
    saveDelay: Duration.zero,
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

    test('switched on elsewhere: asked by name once; Deny refuses, Allow replaces', () async {
      await boot();
      final box = await note();
      unconfirm(p1, box);
      refused(await replace(p1, box, rev: null), AiLinkCode.notApproved, p1, box);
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
      refused(await replace(p1, box), AiLinkCode.notApproved, p1, box);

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
      expect(noteToMarkdown({'document': await nb.previousVersion(after.firstWhere((e) => e.by.isEmpty).id)}).trim(), newText);
      nb.current!.undo();
      await nb.flush();
      expect(textOf(inFile(p1, box)), newText);
      await nb.restorePreviousVersion(box, v.id);
      expect(await nb.previousVersions(box), hasLength(2), reason: 'the text that was there is kept already');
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
      expect(noteToMarkdown({'document': await nb.previousVersion(own.id)}).trim(), 'newer');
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
