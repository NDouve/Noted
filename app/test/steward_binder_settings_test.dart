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
import 'package:noted/src/inbox_view.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted/src/sidebar_palette.dart';
import 'package:noted/src/sidebar_tree_rows.dart';
import 'package:noted/src/steward_badge.dart';
import 'package:noted/src/steward_settings_section.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/settle_saves.dart';

// The steward in Binder settings through the running app (curator stage 1;
// design 2026-12-08-02 task 4, revision 3): migration, Connect and Revoke in
// the binder file, the mirror, the retire before a delete, Reconnect, the
// copies, the default level and the inbox actions.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_binder');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    );
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
  });
  tearDown(() async {
    NotebookSteward.fileStepHookForTest = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  File binderFile() =>
      File('$binderPath${Platform.pathSeparator}$binderFileName');
  Binder savedBinder() => Binder.parse(binderFile().readAsStringSync());
  String binderId() => savedBinder().id;

  String? boxOf(String typeId) {
    for (final n in nb.current!.page.nodes) {
      if (n is BoxRecord && n.typeId == typeId) return n.id;
    }
    return null;
  }

  File pageFile(String id) => File('$binderPath/$id.canvas');

  Future<AiLinkResponse> tool(
    String code,
    String op, [
    Map<String, Object?> args = const {},
  ]) => nb.handleAiLink(
    AiLinkSteward(
      code: code,
      session: 's',
      app: 'Test',
      stewardOp: op,
      args: args,
    ),
  );

  // A steward box, as an older build left it: two codes (one revoked), closed
  // writes on and rules.
  Future<(String box, String k1, String k2)> olderBox() async {
    await nb.insertSteward();
    final box = boxOf(stewardBoxTypeId)!;
    final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
    final t1 = newAiToken(), t2 = newAiToken();
    Map<String, Object?> code(({String token, String id, String hash}) t) =>
        StewardCode.entry(
          id: t.id,
          label: 'L${t.id}',
          hash: t.hash,
          created: DateTime.utc(2026, 12, 8),
          binder: binderId(),
          box: box,
        );
    final d = StewardBoxData.empty()
        .withRules({
          'document': {
            'type': 'page',
            'children': [
              {
                'type': 'paragraph',
                'data': {
                  'delta': [
                    {'insert': 'File decisions under Plans.'},
                  ],
                },
              },
            ],
          },
        })
        .withCode(code(t1))
        .withCode(code(t2))
        .withRevoked([t2.id])
        .withClosedWrites(true);
    nb.current!.replaceBoxData({box: codec.decode(d.json, stewardBoxVersion)});
    await nb.flush();
    return (box, t1.id, t2.id);
  }

  String boxText(String pageId, String boxId) {
    final p = readPage(pageFile(pageId).readAsStringSync());
    return (p.node(boxId)! as BoxRecord).toRaw().text;
  }

  StewardBoxData boxData(String pageId, String boxId) {
    final p = readPage(pageFile(pageId).readAsStringSync());
    return StewardBoxData.decode((p.node(boxId)! as BoxRecord).data!.decode());
  }

  Future<String> connected() async {
    await nb.insertSteward();
    return nb.connectBinderSteward(binderPath, 'Mine');
  }

  // The binder's drive answers after the limit (0316): one question is refused, the
  // next is answered.
  Future<void> answersLate() async {
    await settleNotebooks(notebooks: [nb]);
    var waits = true;
    nb.driveGateForTest
      ..limit = const Duration(milliseconds: 60)
      ..question = (f) => waits && samePath(f, binderPath)
          ? Future<void>.delayed(const Duration(milliseconds: 100), () => waits = false)
          : Future.value();
  }

  Future<void> answered() async {
    await realIoUntil(() => !nb.driveGateForTest.isSilent(binderPath), 'the answer');
    await settleNotebooks(notebooks: [nb]);
  }

  final cantRead = throwsA(isA<NotebookException>().having((e) => e.message, 'message', binderUnreadableNowMessage));

  group('Connect on a drive that answers late is refused and writes nothing (0316)', () {
    test('an older steward box: Connect later migrates it, with its codes, revocations, closed writes and rules', () async {
      final (box, k1, k2) = await olderBox();
      await answersLate();
      final before = binderFile().readAsBytesSync();
      await expectLater(nb.connectSteward(box, 'Mine'), cantRead);
      expect(binderFile().readAsBytesSync(), before);
      await answered();
      await nb.connectSteward(box, 'Mine');
      final st = savedBinder().steward!;
      expect(st.id, box);
      expect(st.migratedFrom!.box, box);
      expect(st.data.code(k1), isNotNull);
      expect(st.data.revoked, contains(k2));
      expect(st.data.closedWrites, isTrue);
      expect(st.data.codes, hasLength(3));
      expect('${st.json}', contains('File decisions under Plans.'));
    });

    test('two steward boxes: Connect later says to delete one', () async {
      await olderBox();
      final page = nb.currentId!;
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(page);
      await nb.flush();
      final f = pageFile(away);
      final second = BoxRecord.create(
        id: newId(),
        typeId: stewardBoxTypeId,
        dataVersion: stewardBoxVersion,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode(StewardBoxData.empty().json),
        snapshotText: '',
        rev: 'r',
      );
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).insertNode(second)));
      await answersLate();
      await expectLater(nb.connectBinderSteward(binderPath, 'Mine'), cantRead);
      expect(savedBinder().hasStewardMember, isFalse);
      await answered();
      await expectLater(
        nb.connectBinderSteward(binderPath, 'Mine'),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('Delete one first'))),
      );
      expect(savedBinder().hasStewardMember, isFalse);
    });

    test('steward boxes switched off: Connect later says so', () async {
      await nb.setBinderBoxType(binderPath, stewardBoxTypeId, false);
      await answersLate();
      await expectLater(nb.connectBinderSteward(binderPath, 'Mine'), cantRead);
      expect(savedBinder().hasStewardMember, isFalse);
      await answered();
      await expectLater(
        nb.connectBinderSteward(binderPath, 'Mine'),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('not allowed'))),
      );
      expect(savedBinder().hasStewardMember, isFalse);
    });

    test('a binder with no steward: Connect works once it answers', () async {
      await answersLate();
      await expectLater(nb.connectBinderSteward(binderPath, 'Mine'), cantRead);
      expect(savedBinder().hasStewardMember, isFalse);
      await answered();
      await nb.connectBinderSteward(binderPath, 'Mine');
      expect(savedBinder().steward!.data.codes, hasLength(1));
    });
  });

  // R-2: a late reading uses the answers that were collected for it.
  group('a drive whose every answer comes after the limit (0316)', () {
    late List<String> asked;

    // From now on every answer about a folder in [slow] takes longer than the limit.
    Future<void> alwaysLate(List<String> slow) async {
      await settleNotebooks(notebooks: [nb]);
      asked = [];
      nb.driveGateForTest
        ..limit = const Duration(milliseconds: 60)
        ..question = (f) {
          asked.add(f);
          return slow.contains(f) ? Future<void>.delayed(const Duration(milliseconds: 110)) : Future.value();
        };
    }

    // What another device saved: code [id] revoked.
    void revokedElsewhere(String id) {
      final b = savedBinder();
      binderFile().writeAsStringSync(b.withSteward(b.steward!.withRevoked([id]).json).write());
    }

    bool shows(String id) => nb.stewardViewOf(binderPath)?.inBinder?.data.revoked.contains(id) ?? false;

    Future<void> quiet({required int most}) async {
      await settleNotebooks(notebooks: [nb]);
      await realIoUntil(() => asked.toSet().every((f) => !nb.driveGateForTest.isSilent(f)), 'the last answer');
      await settleNotebooks(notebooks: [nb]);
      expect(asked.length, lessThanOrEqualTo(most), reason: '$asked');
      final n = asked.length;
      // no-fixed-wait: longer than several answers take; nothing is asked in it
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(asked, hasLength(n), reason: 'the questions stop');
    }

    test('the view arrives after one round, and the questions stop', () async {
      final id = parseAiToken(await nb.connectBinderSteward(binderPath, 'Mine'))!.id;
      await alwaysLate([binderPath]);
      revokedElsewhere(id);
      expect(await nb.stewardView(binderPath), isNull);
      await realIoUntil(() => shows(id), 'the view');
      await quiet(most: 3);
    });

    test('with another slow folder that may hold a copy of the binder: one look over both', () async {
      await nb.connectBinderSteward(binderPath, 'Mine');
      await nb.flush();
      // Listed with no id recorded and a binder file that can't be read: it may be one.
      final other = (await Directory('${root.path}/Copy').create()).path;
      File('$other/$binderFileName').writeAsStringSync('not a binder');
      nb.dispose();
      final list = File('${data.path}/binders.json');
      final settings = jsonDecode(list.readAsStringSync()) as Map<String, Object?>;
      settings['binders'] = [...settings['binders']! as List, other];
      list.writeAsStringSync(jsonEncode(settings));
      nb = Notebook(
        PageStore(Directory('${data.path}/pages')),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: list,
        aiAccess: service,
      );
      await nb.load();
      await alwaysLate([binderPath, other]);
      final before = nb.stewardViewOf(binderPath);
      expect(await nb.stewardView(binderPath), isNull);
      await realIoUntil(() => !identical(nb.stewardViewOf(binderPath), before), 'the view');
      expect(asked, contains(isPath(other)));
      await quiet(most: 6);
    });

    test('a steward box that waits to be migrated is migrated once', () async {
      final (box, k1, k2) = await olderBox();
      await alwaysLate([binderPath]);
      expect(await nb.prepareStewardSettings(binderPath), isNull);
      expect(savedBinder().hasStewardMember, isFalse);
      await realIoUntil(() => shows(k2), 'the view of the migrated steward');
      await quiet(most: 6);
      final st = savedBinder().steward!;
      expect([st.id, st.migratedFrom!.box], [box, box]);
      expect(st.data.code(k1), isNotNull);
    });

    test('a migration that fails does not keep the view away, and the answers still end with the round', () async {
      await olderBox();
      await alwaysLate([binderPath]);
      var failed = 0;
      NotebookSteward.filesListedHookForTest = (_) async {
        if (failed++ == 0) throw const FileSystemException('the migration fails');
      };
      addTearDown(() => NotebookSteward.filesListedHookForTest = null);
      final before = nb.stewardViewOf(binderPath);
      expect(await nb.prepareStewardSettings(binderPath), isNull);
      expect(failed, 0);
      await realIoUntil(() => failed > 0, 'the migration');
      await settleNotebooks(notebooks: [nb]);
      expect(savedBinder().hasStewardMember, isFalse);
      expect(nb.stewardViewOf(binderPath), allOf(isNotNull, isNot(same(before))));
      await quiet(most: 6);
      final n = asked.length;
      expect(await nb.stewardView(binderPath), isNull, reason: 'asked again');
      expect(asked.length, greaterThan(n));
    });

    test('what settle finds owed is landed in the same round', () async {
      await olderBox();
      await nb.prepareStewardSettings(binderPath);
      bool retired() => savedBinder().steward!.migratedFrom!.retired;
      final b = savedBinder(), st = b.steward!;
      await alwaysLate([binderPath]);
      // Retired elsewhere, and the box is there again.
      binderFile().writeAsStringSync(b.withSteward(st.withMigratedFrom(st.migratedFrom!.withRetired(true)).json).write());
      expect(await nb.stewardView(binderPath), isNull);
      await realIoUntil(() => !retired(), 'what was owed');
      await quiet(most: 6);
    });

    test('a page write that settle owes is still refused; it is not tried without end, and a later reading lands it', () async {
      final (box, k1, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      revokedElsewhere(k1);
      await nb.reopenForTest(binderPath);
      await alwaysLate([binderPath]);
      expect(await nb.stewardView(binderPath), isNull);
      await realIoUntil(() => shows(k1), 'the view');
      await quiet(most: 6);
      expect(boxData(nb.currentId!, box).revoked, isNot(contains(k1)));
      nb.driveGateForTest.question = (_) => Future.value();
      await nb.stewardView(binderPath);
      await realIoUntil(() => boxData(nb.currentId!, box).revoked.contains(k1), 'the mirror');
    });

    for (final removed in [false, true]) {
      test('a folder that never answers is asked once and shows no view${removed ? '; removed meanwhile, it shows none later' : ''}', () async {
        final id = parseAiToken(await nb.connectBinderSteward(binderPath, 'Mine'))!.id;
        await alwaysLate([]);
        final answer = Completer<Object?>();
        nb.driveGateForTest.question = (f) {
          asked.add(f);
          return samePath(f, binderPath) ? answer.future : Future.value();
        };
        revokedElsewhere(id);
        for (var i = 0; i < 3; i++) {
          expect(await nb.stewardView(binderPath), isNull);
        }
        expect(asked.where((f) => samePath(f, binderPath)), hasLength(1));
        expect(shows(id), isFalse);
        if (removed) await nb.removeBinder(binderPath);
        answer.complete(null);
        if (removed) {
          await quiet(most: 1000);
          expect(nb.stewardViewOf(binderPath), isNull);
        } else {
          await realIoUntil(() => shows(id), 'the view');
        }
      });
    }

    test('the answers stand for that one reading only, also when it reads nothing', () async {
      final id = parseAiToken(await nb.connectBinderSteward(binderPath, 'Mine'))!.id;
      await alwaysLate([binderPath]);
      final good = binderFile().readAsStringSync();
      binderFile().writeAsStringSync('not a binder');
      expect(await nb.stewardView(binderPath), isNull);
      await quiet(most: 3);
      binderFile().writeAsStringSync(good);
      final n = asked.length;
      revokedElsewhere(id);
      expect(await nb.stewardView(binderPath), isNull, reason: 'asked again');
      expect(asked.length, greaterThan(n));
      await realIoUntil(() => shows(id), 'the view');
      await quiet(most: n + 3);
    });
  });

  group('migration', () {
    test('a steward box migrates into the binder file; a second run writes nothing; the box never changes', () async {
      final (box, k1, k2) = await olderBox();
      final page = nb.currentId!;
      final boxBefore = boxText(page, box);
      expect(savedBinder().hasStewardMember, isFalse);
      await nb.prepareStewardSettings(binderPath);
      final st = savedBinder().steward!;
      expect(st.id, box);
      expect(st.data.code(k1), isNotNull);
      expect(st.data.revoked, contains(k2));
      expect(st.data.closedWrites, isTrue);
      expect(st.migratedFrom!.box, box);
      expect(st.migratedFrom!.retired, isFalse);
      expect(
        boxText(page, box),
        boxBefore,
        reason: 'migration never writes the box',
      );
      final binderBytes = binderFile().readAsBytesSync();
      final pageBytes = pageFile(page).readAsBytesSync();
      await nb.prepareStewardSettings(binderPath);
      expect(binderFile().readAsBytesSync(), binderBytes);
      expect(pageFile(page).readAsBytesSync(), pageBytes);
      expect(nb.stewardBoxMovedText(box), stewardMovedBoxText);
    });

    test(
      'opening a page that holds a steward box migrates its binder',
      () async {
        final (box, _, _) = await olderBox();
        final page = nb.currentId!;
        final other = await nb.createPage(binderPath: binderPath);
        await nb.open(other);
        await nb.open(page);
        await settleNotebooks(notebooks: [nb]);
        expect(savedBinder().steward?.id, box);
      },
    );

    test(
      'two steward boxes: skipped with the reason, and Connect is refused',
      () async {
        await olderBox();
        final page = nb.currentId!;
        final away = await nb.createPage(binderPath: binderPath);
        await nb.open(page);
        final second = BoxRecord.create(
          id: newId(),
          typeId: stewardBoxTypeId,
          dataVersion: stewardBoxVersion,
          bounds: const Bounds(0, 0, 100, 50),
          data: RawJson.encode(StewardBoxData.empty().json),
          snapshotText: '',
          rev: 'r',
        );
        await nb.flush();
        final f = pageFile(away);
        f.writeAsStringSync(
          writePage(readPage(f.readAsStringSync()).insertNode(second)),
        );
        expect(
          await nb.migrateSteward(binderPath),
          contains('two steward boxes'),
        );
        await expectLater(
          nb.connectBinderSteward(binderPath, 'Mine'),
          throwsA(isA<NotebookException>()),
        );
        expect(savedBinder().hasStewardMember, isFalse);
      },
    );
  });

  group('Connect and Revoke', () {
    test('Connect without a steward box writes fresh settings and the inbox; the code works over the link', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      final st = savedBinder().steward!;
      expect(st.migratedFrom, isNull);
      expect(st.data.code(parseAiToken(code)!.id), isNotNull);
      expect(st.inbox, isNotNull);
      expect(boxOf(stewardInboxTypeId), isNotNull);
      final info = await tool(code, 'steward_info');
      expect(info, isA<AiLinkStewardDone>(), reason: '$info');
      final created = await tool(code, 'create_box', {
        'page_id': nb.currentId,
        'content': '# Plan',
      });
      expect(created, isA<AiLinkStewardDone>(), reason: '$created');
    });

    test('Connect through the old box path migrates first; the code is bound to the box id', () async {
      final (box, _, _) = await olderBox();
      final code = await nb.connectSteward(box, 'New');
      final c = savedBinder().steward!.data.code(parseAiToken(code)!.id)!;
      expect(c.box, box);
      expect(
        boxData(nb.currentId!, box).code(c.id),
        isNull,
        reason: 'the box gets no new code',
      );
      expect((await tool(code, 'steward_info')).ok, isTrue);
    });

    test('Revoke: refused over the link from the click, then saved, then mirrored into the box (B6)', () async {
      final (box, k1, _) = await olderBox();
      final code = await nb.connectSteward(box, 'New');
      final id = parseAiToken(code)!.id;
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final revoking = nb.revokeBinderSteward(binderPath, id);
      expect(
        nb.stewardRevoking(binderId()),
        contains(id),
        reason: 'pending from the click',
      );
      expect((await tool(code, 'steward_info')).ok, isFalse);
      await revoking;
      expect(nb.stewardRevoking(binderId()), isNot(contains(id)));
      expect(savedBinder().steward!.data.revoked, contains(id));
      expect(
        boxData(nb.currentId!, box).revoked,
        contains(id),
        reason: 'mirrored for older builds',
      );
      expect(boxData(nb.currentId!, box).revoked, isNot(contains(k1)));
      expect((await tool(code, 'steward_info')).ok, isFalse);
    });

    test('Revoke refused: "Not revoked" with the reason, the pending entry dropped', () async {
      final code = await connected();
      final id = parseAiToken(code)!.id;
      // Another binder's file in the folder holds it: no change can be written.
      final other = Binder.create(
        id: newId(),
        title: 'Other',
        color: binderPalette.first,
      );
      binderFile().writeAsStringSync(other.write());
      await expectLater(
        nb.revokeBinderSteward(binderPath, id),
        throwsA(isA<NotebookException>()),
      );
      expect(nb.stewardNotRevoked(id), isNotNull);
      expect(nb.stewardRevoking(binderId()), isEmpty);
    });

    test('closed writes off: saved in the file and mirrored into the box; on is not mirrored', () async {
      final (box, _, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await nb.setBinderStewardClosedWrites(binderPath, false);
      expect(savedBinder().steward!.data.closedWrites, isFalse);
      expect(boxData(nb.currentId!, box).closedWrites, isFalse);
      expect(savedBinder().steward!.migratedFrom!.closedWrites, isFalse);
      await nb.setBinderStewardClosedWrites(binderPath, true);
      expect(savedBinder().steward!.data.closedWrites, isTrue);
      expect(boxData(nb.currentId!, box).closedWrites, isFalse);
    });
  });

  group('rule 3 and rule 4', () {
    // A file the notebook lists nowhere is judged in the folder it was read from.
    for (final off in [false, true]) {
      test('a page file not listed yet, with a copy of the box, ${off ? 'under a page not listed either: the type is off, the box says nothing' : 'whose parent is in no folder: its revocation counts'}', () async {
        await nb.insertSteward();
        final box = boxOf(stewardBoxTypeId)!, page = nb.currentId!;
        final code = await nb.connectSteward(box, 'Mine');
        expect((await tool(code, 'steward_info')).ok, isTrue);
        await nb.flush();
        final b = readPage(pageFile(page).readAsStringSync()).node(box)! as BoxRecord;
        final d = StewardBoxData.decode(b.data!.decode()).withRevoked([parseAiToken(code)!.id]);
        final copy = newId(), above = newId();
        if (off) pageFile(above).writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: above, title: '', order: 9).withBoxType(stewardBoxTypeId, false))));
        pageFile(copy).writeAsStringSync(
          writePage(
            NotedPage.create(PageMeta.create(id: copy, title: '', order: 8, parentId: above)).insertNode(b.withContent(data: RawJson.encode(d.json), dataVersion: 1, snapshotText: '', newRev: 'rv')),
          ),
        );
        expect((await tool(code, 'steward_info')).ok, off);
      });
    }

    test('a revocation an older build wrote in the box is honoured without being copied', () async {
      final (box, k1, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      // An older build revokes k1 in the box.
      final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
      final d = boxData(nb.currentId!, box).withRevoked([k1]);
      nb.current!.replaceBoxData({
        box: codec.decode(d.json, stewardBoxVersion),
      });
      await nb.flush();
      final view = (await nb.stewardView(binderPath, settle: false))!;
      expect(view.inBinder!.data.revoked, contains(k1));
      expect(savedBinder().steward!.data.revoked, isNot(contains(k1)));
    });

    test('an older build deleted the box: every code refused; Reconnect revokes them; a new code works (B3)', () async {
      final (box, _, _) = await olderBox();
      final code = await nb.connectSteward(box, 'New');
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final page = nb.currentId!;
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(away);
      await nb.flush();
      // An older build removes the box from the closed page's file.
      final f = pageFile(page);
      f.writeAsStringSync(
        writePage(readPage(f.readAsStringSync()).removeNode(box)),
      );
      final view = (await nb.stewardView(binderPath, settle: false))!;
      expect(view.inBinder!.deletedByOlder, isTrue);
      expect((await tool(code, 'steward_info')).ok, isFalse);
      await nb.reconnectSteward(binderPath);
      final st = savedBinder().steward!;
      expect(st.data.revoked, contains(parseAiToken(code)!.id));
      expect(st.data.closedWrites, isFalse);
      expect(st.migratedFrom!.retired, isTrue);
      expect((await tool(code, 'steward_info')).ok, isFalse);
      final fresh = await nb.connectBinderSteward(binderPath, 'Again');
      expect((await tool(fresh, 'steward_info')).ok, isTrue);
    });

    test('deleting the page that holds the box retires it first, with the box\'s revocations merged (B4)', () async {
      final (box, k1, _) = await olderBox();
      final code = await nb.connectSteward(box, 'New');
      final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
      final d = boxData(nb.currentId!, box).withRevoked([k1]);
      nb.current!.replaceBoxData({
        box: codec.decode(d.json, stewardBoxVersion),
      });
      await nb.flush();
      final page = nb.currentId!;
      await nb.createPage(binderPath: binderPath);
      await nb.delete(page);
      final st = savedBinder().steward!;
      expect(st.migratedFrom!.retired, isTrue);
      expect(st.data.revoked, contains(k1));
      expect(
        (await tool(code, 'steward_info')).ok,
        isTrue,
        reason: 'a retired box refuses nothing',
      );
    });

    test(
      'a page that may hold the box and can\'t be read refuses the delete',
      () async {
        final (box, _, _) = await olderBox();
        await nb.prepareStewardSettings(binderPath);
        final page = nb.currentId!;
        final away = await nb.createPage(binderPath: binderPath);
        await nb.open(away);
        await nb.flush();
        pageFile(page).writeAsStringSync('not a page');
        await expectLater(
          nb.delete(page),
          throwsA(
            isA<NotebookException>().having(
              (e) => e.message,
              'message',
              stewardRetireRefusedText,
            ),
          ),
        );
        expect(savedBinder().steward!.migratedFrom!.retired, isFalse);
        expect(box, isNotEmpty);
      },
    );

    test('a box delete on the canvas retires at the save; Undo, then a load clears retired (B5)', () async {
      final (box, _, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      final c = nb.current!;
      c.delete(box);
      await nb.flush();
      expect(savedBinder().steward!.migratedFrom!.retired, isTrue);
      c.undo();
      await nb.flush();
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(savedBinder().steward!.migratedFrom!.retired, isFalse);
    });
  });

  group('copies (rule 2)', () {
    test('a copy beside the binder file revoking a code: refused before any merge; deleting the copy merges it first (B7)', () async {
      final code = await connected();
      final id = parseAiToken(code)!.id;
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final b = savedBinder();
      final copy = b.withSteward(b.steward!.withRevoked([id]).json);
      final copyPath =
          '$binderPath${Platform.pathSeparator}noted-binder (conflict).json';
      File(copyPath).writeAsStringSync(copy.write());
      expect((await tool(code, 'steward_info')).ok, isFalse);
      await nb.reopenForTest(binderPath);
      // Listing the copies names what it holds and merges it into the file.
      final row = nb
          .binderCopyRows(nb.binders.firstWhere((s) => s.path == binderPath))
          .firstWhere((r) => r.path == copyPath);
      expect(
        nb.stewardCopyNoteOf(
          nb.binders.firstWhere((s) => s.path == binderPath),
          row,
        ),
        contains('revokes a code'),
      );
      await settleNotebooks(notebooks: [nb]);
      expect(savedBinder().steward!.data.revoked, contains(id));
      nb.questioner = (_, _) async => true;
      expect(await nb.deleteBinderCopy(binderPath, copyPath), isTrue);
      expect(savedBinder().steward!.data.revoked, contains(id));
      expect(File(copyPath).existsSync(), isFalse);
      expect((await tool(code, 'steward_info')).ok, isFalse);
    });

    test('deleting a copy waits for a reading of the steward that is under way (it would hold the copy\'s aside open)', () async {
      await connected();
      final copyPath = '$binderPath${Platform.pathSeparator}noted-binder (conflict).json';
      File(copyPath).writeAsStringSync(savedBinder().write());
      await nb.reopenForTest(binderPath);
      await settleNotebooks(notebooks: [nb]);
      final inRead = Completer<void>();
      final release = Completer<void>();
      NotebookSteward.filesListedHookForTest = (_) async {
        NotebookSteward.filesListedHookForTest = null;
        inRead.complete();
        await release.future;
      };
      addTearDown(() => NotebookSteward.filesListedHookForTest = null);
      final reading = nb.stewardView(binderPath, settle: false);
      await inRead.future;
      nb.questioner = (_, _) async => true;
      final deleting = nb.deleteBinderCopy(binderPath, copyPath);
      // no-fixed-wait: a negative check, the delete has not happened while the reading is held.
      await realIoPause(300);
      expect(File(copyPath).existsSync(), isTrue, reason: 'the delete waits for the reading');
      release.complete();
      await reading;
      expect(await deleting, isTrue);
      expect(File(copyPath).existsSync(), isFalse);
    });

    test('a reading that starts while a copy is being deleted waits for the delete (the gate is two-way)', () async {
      await connected();
      final copyPath = '$binderPath${Platform.pathSeparator}noted-binder (conflict).json';
      File(copyPath).writeAsStringSync(savedBinder().write());
      await nb.reopenForTest(binderPath);
      await settleNotebooks(notebooks: [nb]);
      bool? copyThereAtListing;
      Future<StewardView?>? late;
      final arrived = Completer<void>();
      // After the delete has waited for the readings under way, before it unlinks.
      NotebookSteward.copyDeleteStartedHookForTest = () async {
        NotebookSteward.copyDeleteStartedHookForTest = null;
        NotebookSteward.filesListedHookForTest = (_) async {
          NotebookSteward.filesListedHookForTest = null;
          copyThereAtListing = File(copyPath).existsSync();
          if (!arrived.isCompleted) arrived.complete();
        };
        NotebookSteward.copyDeleteGateWaitedHookForTest = () {
          if (!arrived.isCompleted) arrived.complete();
        };
        late = nb.stewardView(binderPath, settle: false);
        // Until the reading is held back (waits) or, if it is not, lists the folder.
        await arrived.future;
      };
      addTearDown(() {
        NotebookSteward.copyDeleteStartedHookForTest = null;
        NotebookSteward.copyDeleteGateWaitedHookForTest = null;
        NotebookSteward.filesListedHookForTest = null;
      });
      nb.questioner = (_, _) async => true;
      expect(await nb.deleteBinderCopy(binderPath, copyPath), isTrue);
      expect(late, isNotNull);
      await late;
      expect(copyThereAtListing, isFalse, reason: 'the reading began after the copy was gone');
    });

    test('a copy that can\'t be read blocks every code; one of another binder doesn\'t count', () async {
      final code = await connected();
      final copyPath =
          '$binderPath${Platform.pathSeparator}noted-binder (conflict).json';
      File(
        copyPath,
      ).writeAsStringSync('{"format":1,"binderId":"${binderId()}","steward":');
      final r = await tool(code, 'steward_info');
      expect(r.ok, isFalse);
      expect((r as AiLinkError).code, AiLinkCode.busy);
      final other = Binder.create(
        id: newId(),
        title: 'Other',
        color: binderPalette.first,
      );
      File(copyPath).writeAsStringSync(
        other.withSteward(StewardSettings.fresh(newId()).json).write(),
      );
      expect((await tool(code, 'steward_info')).ok, isTrue);
    });
  });

  group('default level (B2)', () {
    test('Apply skips a sealed note box and leaves its bytes untouched', () async {
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      final note = createBox(codec, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(note);
      final plain = createBox(codec, const Bounds(40, 700, 300, 40));
      nb.current!.insertBox(plain.withSeal(BoxSeal(rev: plain.rev, at: 1, by: 'steward')));
      await nb.flush();
      final pageId = nb.current!.page.id;
      String sealedBytes() => (readPage(pageFile(pageId).readAsStringSync()).node(plain.id)! as BoxRecord).toRaw().text;
      final before = sealedBytes();
      expect(before, contains('"seal"'));
      await nb.setStewardDefaultLevel(binderPath, StewardLevel.write);
      final n = await nb.applyStewardDefaultLevel(binderPath);
      expect(n, 1, reason: 'only the unsealed note box changed');
      expect(sealedBytes(), before);
      final live = nb.current!.page.node(plain.id)! as BoxRecord;
      expect(live.toRaw().text, before);
      expect(
        BoxSettings.read(settingsOfData((readPage(pageFile(pageId).readAsStringSync()).node(note.id)! as BoxRecord).data!.decode()! as Map<String, Object?>))?.stewardLevel(id),
        StewardLevel.write,
      );
    });

    test('Apply writes Write into the user\'s note boxes with no level; an AI box and an explicit Read stay', () async {
      final code = await connected();
      final id = parseAiToken(code)!.id;
      final note = createBox(
        nb.modules.codecs.codecFor('noted.note')!,
        const Bounds(40, 600, 300, 40),
      );
      nb.current!.insertBox(note);
      final readOne = createBox(
        nb.modules.codecs.codecFor('noted.note')!,
        const Bounds(40, 700, 300, 40),
      );
      nb.current!.insertBox(readOne);
      final ai = createBox(
        nb.modules.codecs.codecFor(aiBoxTypeId)!,
        const Bounds(400, 600, 300, 40),
      );
      nb.current!.insertBox(ai);
      await nb.flush();
      // An explicit Read for the code on one box.
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      final r = nb.modules.codecs.resolve(
        nb.current!.page.node(readOne.id)! as BoxRecord,
      ) as LiveBox;
      final s = boxSettingsWith(
        codec.boxSettings(r.data),
        (m) => m['steward'] = {
          'access': {id: 'read'},
        },
      );
      nb.current!.replaceBoxData({
        readOne.id: codec.withBoxSettings(r.data, s),
      });
      await nb.flush();
      final aiBefore = (nb.current!.page.node(ai.id)! as BoxRecord)
          .toRaw()
          .text;
      await nb.setStewardDefaultLevel(binderPath, StewardLevel.write);
      final n = await nb.applyStewardDefaultLevel(binderPath);
      expect(n, 1);
      StewardLevel levelOf(String box) {
        final b = nb.current!.page.node(box)! as BoxRecord;
        return BoxSettings.read(
          settingsOfData((b.data!.decode()! as Map).cast<String, Object?>()),
        )!.stewardLevel(id);
      }

      expect(levelOf(note.id), StewardLevel.write);
      expect(levelOf(readOne.id), StewardLevel.read);
      expect(
        (nb.current!.page.node(ai.id)! as BoxRecord).toRaw().text,
        aiBefore,
      );
    });
  });

  group('Guarded', () {
    test('a Guarded binder: Connect is allowed and the badge warns; Switch to Privileged clears it', () async {
      await nb.setBinderAiAccess(binderPath, null);
      final code = await connected();
      expect(code, startsWith('noted_'));
      await nb.stewardView(binderPath, settle: false);
      expect(nb.stewardBadgeOf(binderPath).warn, isTrue);
      await nb.setBinderAiAccess(binderPath, AiAccess.privileged);
      await nb.stewardView(binderPath, settle: false);
      expect(nb.stewardBadgeOf(binderPath).warn, isFalse);
    });
  });

  group('the inbox', () {
    Future<(String code, String entry, String note)> withEntry() async {
      final code = await connected();
      final r = await tool(code, 'add_inbox_entry', {
        'text': '# Decision\nShip on Friday.',
        'type': 'decision',
      });
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      final note = createBox(
        nb.modules.codecs.codecFor('noted.note')!,
        const Bounds(40, 600, 300, 40),
      );
      nb.current!.insertBox(note);
      await nb.flush();
      final view = (await nb.stewardView(binderPath, settle: false))!;
      return (code, view.inbox!.data.entries.single.id, note.id);
    }

    for (final (what, act) in <(String, Future<void> Function(String entry, String note))>[
      ('File', (entry, note) => nb.fileStewardEntry(binderPath, entry, page: nb.currentId, box: note)),
      ('Route', (entry, note) => nb.routeStewardEntry(binderPath, entry, nb.currentId!)),
      ('Create the inbox', (entry, note) => nb.createStewardInbox(binderPath)),
      ('Delete on a request', (entry, note) => nb.deleteRequestedFromSettings(binderPath, entry, confirmBox: (_) async => true)),
      ('Keep this one', (entry, note) => nb.keepStewardInbox(binderPath, nb.currentId!, boxOf(stewardInboxTypeId)!)),
      ('Use its rules', (entry, note) => nb.useOlderStewardRules(binderPath)),
    ]) {
      test('$what on a drive that answers late: the binder can not be read now, and nothing changes (0316)', () async {
        final (_, entry, note) = await withEntry();
        await answersLate();
        final page = nb.currentId!;
        final before = [binderFile().readAsStringSync(), pageFile(page).readAsStringSync()];
        await expectLater(act(entry, note), cantRead);
        await answered();
        await nb.flush();
        expect([binderFile().readAsStringSync(), pageFile(page).readAsStringSync()], before);
      });
    }

    int marked(String entry) {
      var n = 0;
      for (final b in nb.current!.page.nodes.whereType<BoxRecord>()) {
        if (b.typeId != 'noted.note') continue;
        final doc = (b.data!.decode()! as Map)['document'];
        for (final c in ((doc as Map)['children'] as List? ?? const [])) {
          if (c is Map &&
              c['data'] is Map &&
              (c['data'] as Map)[stewardEntryAttribute] == entry) {
            n++;
          }
        }
      }
      return n;
    }

    test(
      'File twice: one copy and one filed; the badge counts open entries only',
      () async {
        final (_, entry, note) = await withEntry();
        expect(nb.stewardBadgeOf(binderPath).count, 1);
        final targets = await nb.stewardFileTargets(binderPath);
        expect(targets.map((t) => t.box), contains(note));
        expect(
          targets.map((t) => t.box),
          isNot(contains(boxOf(stewardInboxTypeId))),
        );
        await nb.fileStewardEntry(
          binderPath,
          entry,
          page: nb.currentId,
          box: note,
        );
        await expectLater(
          nb.fileStewardEntry(binderPath, entry, page: nb.currentId, box: note),
          throwsA(isA<NotebookException>()),
        );
        expect(marked(entry), 1);
        final view = (await nb.stewardView(binderPath, settle: false))!;
        expect(view.inbox!.data.findEntry(entry)!.status, 'filed');
        expect(nb.stewardBadgeOf(binderPath).count, 0);
        final text = (nb.current!.page.node(note)! as BoxRecord).snapshotText;
        expect(
          text,
          isNot(contains('# Decision')),
          reason: 'never raw markdown',
        );
      },
    );

    test('a marker already in another box skips the append', () async {
      final (_, entry, note) = await withEntry();
      final other = createBox(
        nb.modules.codecs.codecFor('noted.note')!,
        const Bounds(40, 800, 300, 40),
      );
      nb.current!.insertBox(other);
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      final e = (await nb.stewardView(
        binderPath,
        settle: false,
      ))!.inbox!.data.findEntry(entry)!;
      nb.current!.replaceBoxData({
        other.id: codec.decode({
          'document': {'type': 'page', 'children': stewardEntryBlocks(e)},
        }, 1),
      });
      await nb.flush();
      final before = (nb.current!.page.node(note)! as BoxRecord).toRaw().text;
      await nb.fileStewardEntry(
        binderPath,
        entry,
        page: nb.currentId,
        box: note,
      );
      expect((nb.current!.page.node(note)! as BoxRecord).toRaw().text, before);
      expect(marked(entry), 1);
    });

    test('a crash after step (i) or (ii) resumes into one copy', () async {
      final (_, entry, note) = await withEntry();
      NotebookSteward.fileStepHookForTest = (s) async {
        if (s == 'i') throw StateError('crash');
      };
      await expectLater(
        nb.fileStewardEntry(binderPath, entry, page: nb.currentId, box: note),
        throwsStateError,
      );
      expect(marked(entry), 0);
      NotebookSteward.fileStepHookForTest = (s) async {
        if (s == 'ii') throw StateError('crash');
      };
      await expectLater(
        nb.fileStewardEntry(binderPath, entry),
        throwsStateError,
      );
      expect(marked(entry), 1);
      NotebookSteward.fileStepHookForTest = null;
      await nb.fileStewardEntry(binderPath, entry);
      expect(marked(entry), 1);
      expect(
        (await nb.stewardView(
          binderPath,
          settle: false,
        ))!.inbox!.data.findEntry(entry)!.status,
        'filed',
      );
    });

    test('Route, Defer and Mark handled are saved in the inbox box', () async {
      final (_, entry, note) = await withEntry();
      await nb.routeStewardEntry(binderPath, entry, nb.currentId!, box: note);
      var e = (await nb.stewardView(
        binderPath,
        settle: false,
      ))!.inbox!.data.findEntry(entry)!;
      expect(e.route?.box, note);
      expect(e.status, 'open');
      await nb.deferStewardEntry(
        binderPath,
        entry,
        DateTime.now().add(const Duration(days: 1)),
      );
      await nb.stewardView(binderPath, settle: false);
      expect(nb.stewardBadgeOf(binderPath).count, 0, reason: 'deferred');
      await nb.markStewardEntryHandled(binderPath, entry);
      e = (await nb.stewardView(
        binderPath,
        settle: false,
      ))!.inbox!.data.findEntry(entry)!;
      expect(e.status, 'dismissed');
      expect(e.outcome, 'handled');
      final saved = readPage(pageFile(nb.currentId!).readAsStringSync());
      final inbox = StewardInboxData.decode(
        (saved.node(boxOf(stewardInboxTypeId)!)! as BoxRecord).data!.decode(),
      );
      expect(inbox.findEntry(entry)!.outcome, 'handled');
    });

    test(
      'Keep this one carries the other inbox\'s entries, then removes it',
      () async {
        final (_, entry, _) = await withEntry();
        final home = nb.currentId!;
        final away = await nb.createPage(binderPath: binderPath);
        await nb.open(home);
        final other = StewardInboxData.empty().withEntry(
          StewardEntry.bySteward(
            id: newId(),
            code: 'c',
            label: 'L',
            text: 'Other entry',
            type: 'finding',
            commitment: 'note',
            reason: '',
            source: '',
            created: DateTime.utc(2026, 12, 8),
          ),
        );
        final otherBox = BoxRecord.create(
          id: newId(),
          typeId: stewardInboxTypeId,
          dataVersion: stewardInboxVersion,
          bounds: const Bounds(0, 0, 100, 50),
          data: RawJson.encode(other.json),
          snapshotText: '',
          rev: 'r',
        );
        await nb.flush();
        final f = pageFile(away);
        f.writeAsStringSync(
          writePage(readPage(f.readAsStringSync()).insertNode(otherBox)),
        );
        final view = (await nb.stewardView(binderPath, settle: false))!;
        expect(view.inboxes, hasLength(2));
        final kept = boxOf(stewardInboxTypeId)!;
        await nb.keepStewardInbox(binderPath, nb.currentId!, kept);
        final after = (await nb.stewardView(binderPath, settle: false))!;
        expect(after.inboxes, hasLength(1));
        expect(after.inbox!.data.findEntry(entry), isNotNull);
        expect(
          after.inbox!.data.entries.map((e) => e.text),
          contains('Other entry'),
        );
        expect(savedBinder().steward!.inbox?.box, kept);
      },
    );
  });

  group('the mirror', () {
    test('a revocation saved but not mirrored (a crash between the steps) heals at the next reading', () async {
      final (box, k1, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      // Step (a) landed, then the app stopped: only the binder file has it.
      final b = savedBinder();
      binderFile().writeAsStringSync(
        b.withSteward(b.steward!.withRevoked([k1]).json).write(),
      );
      await nb.reopenForTest(binderPath);
      expect(boxData(nb.currentId!, box).revoked, isNot(contains(k1)));
      expect(
        (await nb.stewardView(
          binderPath,
          settle: false,
        ))!.inBinder!.mirrorPending,
        isTrue,
      );
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(boxData(nb.currentId!, box).revoked, contains(k1));
      expect(
        (await nb.stewardView(
          binderPath,
          settle: false,
        ))!.inBinder!.mirrorPending,
        isFalse,
      );
    });
  });

  group('missed approvals and the badges', () {
    test('a notice replaced at the cap refreshes the badges though the count is the same (R-3)', () async {
      var notified = 0;
      nb.addListener(() => notified++);
      AiActivityEntry missed(int i) => AiActivityEntry(
        time: DateTime.now().toUtc().add(Duration(seconds: i)),
        code: 'c1',
        target: AiCodeTarget.binder(binderId()),
        op: AiActivityOp.approvalMissed,
        app: 'A',
        label: 'L',
        result: 'timeout',
        extra: {'id': i.toRadixString(16).padLeft(16, '0'), 'asked': 'connect'},
      );
      for (var i = 0; i < aiActivityMaxMissed; i++) {
        service.log.append(missed(i));
      }
      service.changed();
      expect(nb.missedApprovalsOf(binderPath), hasLength(aiActivityMaxMissed));
      final before = notified;
      service.log.append(missed(1000));
      service.changed();
      expect(nb.missedApprovalsOf(binderPath), hasLength(aiActivityMaxMissed), reason: 'the oldest was dropped');
      expect(notified, greaterThan(before), reason: 'the badges must read the new set');
    });
  });

  group('Binder settings', () {
    Future<T> io<T>(WidgetTester t, Future<T> Function() f) async =>
        (await t.runAsync(f)) as T;

    Future<void> pump(WidgetTester t, Widget w) async {
      t.view.physicalSize = const Size(1000, 4000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: w)));
      await t.pump();
    }

    testWidgets(
      'Guarded: the warning and Switch to Privileged, which sets the binder\'s AI access',
      (t) async {
        await io(t, () => nb.setBinderAiAccess(binderPath, null));
        await io(t, () => nb.prepareStewardSettings(binderPath));
        await pump(
          t,
          SettingsPanel.binder(notebook: nb, binderPath: binderPath),
        );
        expect(find.text(stewardGuardedText), findsOneWidget);
        expect(find.text(stewardPrivilegedText), findsOneWidget);
        await t.runAsync(() => t.tap(find.byKey(const ValueKey('steward-switch-privileged'))));
        await pumpUntil(t, () => nb.binderAiAccess(binderPath) == AiAccess.privileged && find.text(stewardGuardedText).evaluate().isEmpty, 'the switch to Privileged');
        expect(nb.binderAiAccess(binderPath), AiAccess.privileged);
        expect(find.text(stewardGuardedText), findsNothing);
      },
    );

    // U-2 of 2026-12-23: such a box says nothing about what it still accepts.
    for (final pending in [false, true]) {
      testWidgets('a steward box holding a version that can not be read here${pending ? ', with a revocation it lacks' : ''}', (t) async {
        await io(t, () async {
          final (box, k1, _) = await olderBox();
          await nb.prepareStewardSettings(binderPath);
          await nb.flush();
          final id = nb.currentId!;
          if (pending) {
            final b = savedBinder();
            binderFile().writeAsStringSync(b.withSteward(b.steward!.withRevoked([k1]).json).write());
          }
          final f = pageFile(id);
          final p = readPage(f.readAsStringSync());
          f.writeAsStringSync(writePage(p.replaceNode(withRawRecords(p.node(box)! as BoxRecord, '[$newerRecord]'))));
          await nb.reopenForTest(binderPath);
          await nb.prepareStewardSettings(binderPath);
        });
        await pump(t, SettingsPanel.binder(notebook: nb, binderPath: binderPath));
        expect(find.text("The steward box holds another version that can't be read here."), findsOneWidget);
        expect(find.text('Older versions of Noted still accept this code.'), pending ? findsOneWidget : findsNothing);
      });
    }

    testWidgets(
      'Binder settings has no entry list: it links to the Inbox page with the count (inbox part 1)',
      (t) async {
        final code = await io(
          t,
          () => nb.connectBinderSteward(binderPath, 'Mine'),
        );
        final r = await io(
          t,
          () => tool(code, 'add_inbox_entry', {
            'text': '# Decision\nShip on **Friday**.',
            'type': 'decision',
          }),
        );
        expect(r.ok, isTrue);
        final view = (await io(
          t,
          () => nb.stewardView(binderPath, settle: false),
        ))!;
        final entry = view.inbox!.data.entries.single.id;
        await pump(
          t,
          SettingsPanel.binder(notebook: nb, binderPath: binderPath),
        );
        await t.pump(const Duration(milliseconds: 100));
        expect(find.byKey(ValueKey('steward-entry-$entry')), findsNothing);
        expect(find.text('Open the Inbox (1)'), findsOneWidget);
        expect(find.byKey(const ValueKey('open-inbox')), findsOneWidget);
        expect(
          find.byKey(ValueKey('steward-code-${parseAiToken(code)!.id}')),
          findsOneWidget,
        );
        await t.pumpWidget(const SizedBox());
        await settleIdle(t, [nb], turns: 8, step: const Duration(milliseconds: 50));
      },
    );

    testWidgets(
      'an inbox entry shows its title and body as a note, never raw markdown, with its actions (on the Inbox page)',
      (t) async {
        final code = await io(
          t,
          () => nb.connectBinderSteward(binderPath, 'Mine'),
        );
        final r = await io(
          t,
          () => tool(code, 'add_inbox_entry', {
            'text': '# Decision\nShip on **Friday**.',
            'type': 'decision',
          }),
        );
        expect(r.ok, isTrue);
        final view = (await io(
          t,
          () => nb.stewardView(binderPath, settle: false),
        ))!;
        final entry = view.inbox!.data.entries.single.id;
        await pump(t, InboxPage(notebook: nb, binderPath: binderPath));
        await t.pump(const Duration(milliseconds: 100));
        expect(find.byKey(ValueKey('steward-entry-$entry')), findsOneWidget);
        expect(
          find.byKey(ValueKey('steward-entry-$entry-title')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('steward-entry-$entry-body')),
          findsOneWidget,
        );
        expect(find.textContaining('**Friday**'), findsNothing);
        expect(find.textContaining('# Decision'), findsNothing);
        for (final a in ['file', 'route', 'defer', 'handled']) {
          expect(
            find.byKey(ValueKey('steward-entry-$entry-$a')),
            findsOneWidget,
          );
        }
        expect(code, isNotEmpty);
        // The page's reads run on real IO between frames.
        await t.pumpWidget(const SizedBox());
        await settleIdle(t, [nb], turns: 8, step: const Duration(milliseconds: 50));
      },
    );

    testWidgets(
      'the curation settings have no Layout choice: steward pages are always managed (run 2026-12-14-02)',
      (t) async {
        await io(t, () => nb.connectBinderSteward(binderPath, 'Mine'));
        await pump(
          t,
          SettingsPanel.binder(notebook: nb, binderPath: binderPath),
        );
        await t.pump(const Duration(milliseconds: 100));
        expect(find.text('Who closes a stage'), findsOneWidget);
        expect(find.text('Rollover'), findsOneWidget);
        expect(find.text('Layout'), findsNothing);
        expect(find.text('Managed'), findsNothing);
        await t.pumpWidget(const SizedBox());
        await settleIdle(t, [nb], turns: 8, step: const Duration(milliseconds: 50));
      },
    );

    testWidgets('the badge shows the open entries and the warning dot', (
      t,
    ) async {
      await pump(t, const StewardInboxBadge(count: 3, warn: true));
      expect(find.text('3'), findsOneWidget);
      expect(find.byKey(const ValueKey('steward-badge-warn')), findsOneWidget);
      await pump(t, const StewardInboxBadge(count: 0, warn: false));
      expect(find.byKey(const ValueKey('steward-badge')), findsNothing);
    });

    testWidgets('Missed approvals: the binder, a box inside it and not another binder\'s box; Dismiss removes only that row; the badge counts them', (t) async {
      final code = await io(t, () => nb.connectBinderSteward(binderPath, 'Mine'));
      final codeId = parseAiToken(code)!.id;
      final inside = nb.currentId!;
      final other = await io(t, () async {
        final folder = await Directory('${root.path}/Other').create();
        final b = await nb.addBinder(folder.path);
        return (path: b.path, page: await nb.createPage(binderPath: b.path));
      });
      AiActivityEntry missed(String id, AiCodeTarget target, String asked, {int minutes = 0}) => AiActivityEntry(
        time: DateTime.now().toUtc().subtract(Duration(minutes: minutes)),
        code: codeId,
        target: target,
        op: AiActivityOp.approvalMissed,
        app: 'Claude Code',
        label: 'Mine',
        result: 'timeout',
        extra: {'id': id, 'asked': asked},
      );
      service.log.append(missed('aaaaaaaaaaaaaaaa', AiCodeTarget.binder(binderId()), 'Organize in Work', minutes: 3));
      service.log.append(missed('bbbbbbbbbbbbbbbb', AiCodeTarget.box('bx', page: inside), 'write, 12 characters, to Notes', minutes: 2));
      service.log.append(missed('cccccccccccccccc', AiCodeTarget.box('by', page: other.page), 'connect', minutes: 1));
      service.changed();
      expect(nb.missedApprovalsOf(binderPath).map((e) => e.extra['id']), ['aaaaaaaaaaaaaaaa', 'bbbbbbbbbbbbbbbb']);
      expect(nb.missedApprovalsOf(other.path).map((e) => e.extra['id']), ['cccccccccccccccc']);

      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t, SettingsPanel.binder(notebook: nb, binderPath: binderPath));
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('steward-missed')), findsOneWidget);
      expect(find.byKey(const ValueKey('steward-missed-aaaaaaaaaaaaaaaa')), findsOneWidget);
      expect(find.byKey(const ValueKey('steward-missed-bbbbbbbbbbbbbbbb')), findsOneWidget);
      expect(find.byKey(const ValueKey('steward-missed-cccccccccccccccc')), findsNothing);
      expect(find.textContaining('write, 12 characters, to Notes'), findsOneWidget);
      expect(find.textContaining('Claude Code'), findsWidgets);
      // Above the inbox.
      expect(
        t.getTopLeft(find.byKey(const ValueKey('steward-missed'))).dy,
        lessThan(t.getTopLeft(find.byKey(const ValueKey('steward-inbox'))).dy),
      );

      await t.runAsync(() async {
        await t.tap(find.byKey(const ValueKey('steward-missed-dismiss-aaaaaaaaaaaaaaaa')));
        await realIoUntil(
          () => nb.missedApprovalsOf(binderPath).every((e) => e.extra['id'] != 'aaaaaaaaaaaaaaaa'),
          'the dismissed notice to leave the log',
        );
      });
      await t.pump();
      expect(find.byKey(const ValueKey('steward-missed-aaaaaaaaaaaaaaaa')), findsNothing);
      expect(find.byKey(const ValueKey('steward-missed-bbbbbbbbbbbbbbbb')), findsOneWidget);
      final e = service.log.entries().where((x) => x.extra['id'] == 'aaaaaaaaaaaaaaaa').single;
      expect(e.extra['dismissed'], isTrue);
      expect(e.extra['asked'], 'Organize in Work');
      expect(service.log.entries(), hasLength(3), reason: 'nothing else changed');
      await t.pumpWidget(const SizedBox());
      await settleIdle(t, [nb], turns: 8, step: const Duration(milliseconds: 50));
    });

    testWidgets('the badge counts missed approvals with the entries, and its tooltip says so', (t) async {
      String tip() => t.widget<Tooltip>(find.byType(Tooltip)).message!;
      await pump(t, const StewardInboxBadge(count: 0, warn: false, missed: 2));
      expect(find.text('2'), findsOneWidget);
      expect(tip(), '2 missed approvals');
      await pump(t, const StewardInboxBadge(count: 3, warn: false, missed: 1));
      expect(find.text('4'), findsOneWidget);
      expect(tip(), '3 inbox entries and 1 missed approval');
      await pump(t, const StewardInboxBadge(count: 3, warn: false));
      expect(tip(), '3 inbox entries');
    });

    testWidgets('a tap on the badge in the binder header opens Binder settings, not the cover', (t) async {
      var badgeTaps = 0;
      var headerTaps = 0;
      final palette = SidebarPalette.light;
      await pump(
        t,
        SidebarBinderHeader(
          title: 'Work',
          palette: palette,
          roles: SidebarRoles.compute(palette, const Color(0xFF3B6FD4)),
          badge: StewardInboxBadge(key: const ValueKey('steward-badge-w'), count: 2, warn: false, onTap: () => badgeTaps++),
          onTap: () => headerTaps++,
        ),
      );
      await t.tap(find.byKey(const ValueKey('steward-badge-w')));
      await t.pump();
      expect(badgeTaps, 1);
      expect(headerTaps, 0);
      await t.tap(find.text('Work'));
      await t.pump();
      expect(headerTaps, 1);
    });
  });
}
