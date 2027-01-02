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
import 'package:noted/src/app_commands.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/steward_actions.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';

import 'support/gate_store.dart';
import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

// Replace, the end of a steward, and reassign (task 4b): what keeps and what
// recovers the boxes a steward made.

class _Host implements CommandHost {
  _Host(this.controller);

  @override
  final CanvasController controller;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

typedef Made = ({String ai1, String ai2, String flow, String note, String ai3});

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String p1; // the open page
  late String p2; // a closed page
  final gates = <GateStore>[];
  final asked = <AiApprovalRequest>[];

  Notebook build() => Notebook(
    PageStore(Directory('${data.path}/pages')..createSync(recursive: true)),
    buildModules(aiAccess: service),
    saveDelay: Duration.zero,
    storeFactory: (d) {
      final g = GateStore(d);
      gates.add(g);
      return g;
    },
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
  );

  void wire() {
    asked.clear();
    nb.aiApprover = (r) async {
      asked.add(r);
      return true;
    };
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_recover');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    gates.clear();
    nb = build();
    wire();
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    p1 = await nb.createPage(binderPath: binderPath);
    p2 = await nb.createPage(binderPath: binderPath);
    await nb.open(p1);
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  Future<void> reload() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    gates.clear();
    nb = build();
    wire();
    await nb.load();
    await nb.open(p1);
  }

  File binderFile() => File('$binderPath${Platform.pathSeparator}$binderFileName');
  Binder savedBinder() => Binder.parse(binderFile().readAsStringSync());
  File pageFile(String id) => File('$binderPath/$id.canvas');

  Future<AiLinkResponse> tool(String code, String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  Map<String, Object?> result(AiLinkResponse r) {
    expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? '${r.code}: ${r.message}' : '$r');
    return (r as AiLinkStewardDone).result;
  }

  Future<String> connect(String label) async {
    final token = await nb.connectBinderSteward(binderPath, label);
    result(await tool(token, 'steward_info'));
    await settleNotebooks(notebooks: [nb]);
    return token;
  }

  // Boxes code [code] made: AI boxes and a flow box on p1, a note and an AI box on p2.
  Future<Made> made(String code) async {
    // A busy answer (a save or a refresh of the steward under way, as on a
    // slow CI runner) is the link's "try again": retried a few times.
    Future<String> make(String op, Map<String, Object?> args) async {
      var r = await tool(code, op, args);
      var retries = 0;
      while (retries < 20 && r is AiLinkError && r.code == AiLinkCode.busy) {
        retries++;
        await realIoPause(50);
        r = await tool(code, op, args);
      }
      if (retries > 0) debugPrint('busy retries for $op: $retries');
      return result(r)['box']! as String;
    }

    return (
      ai1: await make('create_ai_box', {'page_id': p1}),
      ai2: await make('create_ai_box', {'page_id': p1}),
      flow: await make('create_flow_box', {
        'page_id': p1,
        'view': 'roadmap',
        'ops': [
          {'op': 'addItem', 'id': 'i1', 'title': 'One'},
        ],
      }),
      note: await make('create_box', {'page_id': p2, 'content': '# Plan'}),
      ai3: await make('create_ai_box', {'page_id': p2}),
    );
  }

  Map<String, Object?> one(String page, String box) => {'page_id': page, 'box_id': box, 'label': 'R', 'permission': 'append', 'closed_writes': false, 'alias': testAlias()};

  Map<String, Object?> settingsOnDisk(String page, String box) {
    final b = readPage(pageFile(page).readAsStringSync()).node(box)! as BoxRecord;
    return ((b.data!.decode()! as Map)['settings']! as Map).cast<String, Object?>();
  }

  // Edits the box's settings in its page file, outside the app.
  Future<void> rewriteSettings(String page, String box, Map<String, Object?> Function(Map<String, Object?> s) change) async {
    await nb.flush();
    final f = pageFile(page);
    final p = readPage(f.readAsStringSync());
    final b = p.node(box)! as BoxRecord;
    final d = (b.data!.decode()! as Map).cast<String, Object?>();
    final next = {...d, 'settings': change(settingsOnDisk(page, box))};
    f.writeAsStringSync(
      writePage(
        p.replaceNode(
          BoxRecord.create(
            id: b.id,
            typeId: b.typeId,
            dataVersion: b.dataVersion,
            bounds: b.bounds,
            data: RawJson.encode(next),
            snapshotText: b.snapshotText,
            rev: 'r-${b.rev}x',
          ),
        ),
      ),
    );
  }

  group('the maintainer\'s: revoke the last code without replacing', () {
    test('the warning counts the boxes and shows only for the last live code; Connect makes a new steward; reassign restores the boxes; another machine asks first', () async {
      final a = await connect('A');
      final aId = parseAiToken(a)!.id;
      final boxes = await made(a);
      final oldId = savedBinder().steward!.id;
      // One of several: no warning.
      final b0 = await connect('B0');
      expect(await nb.stewardRevokeWarning(binderPath, aId), isNull);
      await nb.revokeBinderSteward(binderPath, parseAiToken(b0)!.id);
      // The last live code: the warning, with the count of boxes that resolve to the steward.
      final warn = await nb.stewardRevokeWarning(binderPath, aId);
      expect(warn, (count: 5, atLeast: false));
      await nb.revokeBinderSteward(binderPath, aId);
      expect(savedBinder().steward!.migratedFrom, isNull, reason: 'never migrated here');
      // The next Connect makes a new steward.
      final b = await connect('B');
      final st = savedBinder().steward!;
      expect(st.id, isNot(oldId), reason: 'a fresh steward.id');
      expect(st.migratedFrom, isNull);
      expect(st.heldCodes(savedBinder().id), {parseAiToken(b)!.id}, reason: 'the old codes do not carry over');
      // The boxes are orphans: B can use none of them.
      final orphans = await nb.stewardOrphans(binderPath);
      expect(orphans.refusal, isNull);
      expect({for (final o in orphans.orphans) o.box}, {boxes.ai1, boxes.ai2, boxes.flow, boxes.note, boxes.ai3});
      final denied = await tool(b, 'request_writer_code', one(p1, boxes.ai1));
      expect((denied as AiLinkError).code, AiLinkCode.notPermitted);
      final noMove = await tool(b, 'move_box', {'page_id': p1, 'box_id': boxes.flow, 'x': 1.0, 'y': 1.0});
      expect((noMove as AiLinkError).code, AiLinkCode.notPermitted);
      // Reassign restores them.
      final r = await nb.reassignStewardOrphans(binderPath);
      expect(r.assigned, 5);
      expect(r.skipped, isEmpty);
      expect((await nb.stewardOrphans(binderPath)).orphans, isEmpty);
      for (final (page, box) in [(p1, boxes.flow), (p2, boxes.note)]) {
        final o = settingsOnDisk(page, box)['owner']! as Map;
        expect(o['steward'], st.id);
        expect(o['code'], parseAiToken(b)!.id);
      }
      result(await tool(b, 'move_box', {'page_id': p1, 'box_id': boxes.flow, 'x': 7.0, 'y': 8.0}));
      result(await tool(b, 'request_writer_code', one(p1, boxes.ai1)));
      result(await tool(b, 'edit_box', {'page_id': p2, 'box_id': boxes.note, 'content': 'x', 'mode': 'append'}));
      // The explicit level makes another machine confirm it before using it:
      // here, with no confirmation, move_box asks.
      await userDelete(File('${data.path}/ai-access.json'));
      await reload();
      result(await tool(b, 'steward_info'));
      asked.clear();
      result(await tool(b, 'move_box', {'page_id': p1, 'box_id': boxes.flow, 'x': 9.0, 'y': 9.0}));
      expect(asked.where((r) => r.autoCommitName != null), hasLength(1), reason: 'another machine asks before using the level');
    });

    test('the warning is "at least N" while a page can not be read', () async {
      final a = await connect('A');
      await made(a);
      final f = pageFile(p2);
      final good = f.readAsStringSync();
      f.writeAsStringSync('not a page');
      await nb.flush();
      await reload();
      final warn = await nb.stewardRevokeWarning(binderPath, parseAiToken(a)!.id);
      expect(warn?.atLeast, isTrue);
      f.writeAsStringSync(good);
    });
  });

  // The review of 2026-12-28, R-2: whose last write the text is.
  for (final open in [true, false]) {
    test("another steward's text is not the new steward's own, given Write or reassigned (${open ? 'open' : 'closed'} page)", () async {
      final a = await connect('A');
      final boxes = await made(a);
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      final b = await connect('B');
      await nb.open(p2);
      await nb.setStewardLevel(boxes.note, parseAiToken(b)!.id, StewardLevel.write);
      await nb.flush();
      String saved() => ((readPage(pageFile(p2).readAsStringSync()).node(boxes.note)! as BoxRecord).data!.decode()! as Map)['document'].toString();
      Future<AiLinkResponse> replace(String text) => tool(b, 'edit_box', {'page_id': p2, 'box_id': boxes.note, 'content': text, 'mode': 'replace'});
      if (!open) await nb.open(p1);
      final before = saved();
      expect((await replace('taken') as AiLinkError).message, stewardReplaceChangedText);
      expect(saved(), before);

      expect((await nb.reassignStewardOrphans(binderPath)).assigned, 5);
      expect((await replace('taken') as AiLinkError).message, stewardReplaceChangedText);
      expect(saved(), before);
      result(await tool(b, 'edit_box', {'page_id': p2, 'box_id': boxes.note, 'content': 'more', 'mode': 'append'}));
    });
  }

  group('resolution at read time', () {
    test('an old code-owned box whose code is revoked resolves to the steward on first open with no write', () async {
      final a = await connect('A');
      final boxes = await made(a);
      // As an older build left it: the owner names only the code.
      final aId = parseAiToken(a)!.id;
      await rewriteSettings(p2, boxes.note, (s) => {...s, 'owner': {'kind': 'steward', 'code': aId}});
      await rewriteSettings(p1, boxes.flow, (s) => {...s, 'owner': {'kind': 'steward', 'code': aId}});
      final b = await connect('B');
      await nb.revokeBinderSteward(binderPath, aId);
      await reload();
      final before = {for (final p in [p1, p2]) p: pageFile(p).readAsBytesSync()};
      expect((await nb.stewardOrphans(binderPath)).orphans, isEmpty, reason: 'a tombstoned code bound to the steward resolves');
      await nb.open(p2);
      expect(await nb.stewardRevokeWarning(binderPath, parseAiToken(b)!.id), (count: 5, atLeast: false));
      for (final p in [p1, p2]) {
        expect(pageFile(p).readAsBytesSync(), before[p], reason: 'nothing is written on open');
      }
      result(await tool(b, 'move_box', {'page_id': p1, 'box_id': boxes.flow, 'x': 2.0, 'y': 3.0}));
      result(await tool(b, 'edit_box', {'page_id': p2, 'box_id': boxes.note, 'content': 'Mine', 'mode': 'replace'}));
    });

    test('a code the steward never held and a bare revoked id leave a box an orphan', () async {
      final a = await connect('A');
      final boxes = await made(a);
      await rewriteSettings(p2, boxes.note, (s) => {...s, 'owner': {'kind': 'steward', 'code': '1111222233334444'}});
      final st = savedBinder().steward!;
      await nb.setStewardRules(binderPath, st.data.rules);
      await nb.revokeBinderSteward(binderPath, 'aaaabbbbccccdddd'); // a bare id: no code entry
      final orphans = await nb.stewardOrphans(binderPath);
      expect({for (final o in orphans.orphans) o.box}, {boxes.note});
    });
  });

  group('Replace', () {
    test('every box keeps the steward, levels and confirmations carry, the old code is refused, also after reload', () async {
      final a = await connect('A');
      final aId = parseAiToken(a)!.id;
      final boxes = await made(a);
      await nb.open(p2);
      await nb.setStewardLevel(boxes.note, aId, StewardLevel.write);
      await nb.open(p1);
      final stewardBefore = savedBinder().steward!.id;
      final b = await nb.replaceBinderSteward(binderPath, aId, 'B');
      final bId = parseAiToken(b)!.id;
      final st = savedBinder().steward!;
      expect(st.id, stewardBefore, reason: 'the steward is the same');
      expect(st.data.revoked, contains(aId));
      expect(st.heldCodes(savedBinder().id), {aId, bId});
      // This machine: B is approved, A's row is gone, the confirmed level carried.
      final approvals = service.store.read().stewardApprovals;
      expect(approvals.where((x) => x.code == aId), isEmpty);
      expect(approvals.singleWhere((x) => x.code == bId).isApproved, isTrue);
      asked.clear();
      result(await tool(b, 'steward_info'));
      for (final id in [boxes.ai1, boxes.ai2]) {
        result(await tool(b, 'request_writer_code', one(p1, id)));
      }
      result(await tool(b, 'request_writer_code', one(p2, boxes.ai3)));
      result(await tool(b, 'move_box', {'page_id': p1, 'box_id': boxes.flow, 'x': 3.0, 'y': 4.0}));
      result(await tool(b, 'edit_box', {'page_id': p2, 'box_id': boxes.note, 'content': 'More', 'mode': 'append'}));
      result(await tool(b, 'edit_box', {'page_id': p2, 'box_id': boxes.note, 'content': 'New', 'mode': 'replace'}));
      expect(asked.where((r) => r.autoCommitName != null), isEmpty, reason: 'a confirmed level survives Replace with no question');
      for (final r in [
        await tool(a, 'request_writer_code', one(p1, boxes.ai1)),
        await tool(a, 'move_box', {'page_id': p1, 'box_id': boxes.flow, 'x': 3.0, 'y': 4.0}),
        await tool(a, 'edit_box', {'page_id': p2, 'box_id': boxes.note, 'content': 'x', 'mode': 'replace'}),
        await tool(a, 'steward_info'),
      ]) {
        expect((r as AiLinkError).code, AiLinkCode.badCode, reason: 'the replaced code is refused');
      }
      expect((await nb.stewardOrphans(binderPath)).orphans, isEmpty);
    });

    test('Replace of a code that is not a live code of the steward is refused', () async {
      await connect('A');
      await expectLater(nb.replaceBinderSteward(binderPath, '0000111122223333', 'B'), throwsA(isA<NotebookException>()));
    });
  });

  group('reassign', () {
    // Revokes A and connects B: every box A made is an orphan.
    Future<(String, Made)> orphaned() async {
      final a = await connect('A');
      final boxes = await made(a);
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      final b = await connect('B');
      return (b, boxes);
    }

    // The user sets Read while the page is being published.
    for (final apply in [false, true]) {
      for (final lowered in [true, false]) {
        test('${apply ? 'Apply to existing boxes' : 'reassign'}: ${lowered ? 'Read set while it is published stays the level confirmed here' : 'the level is confirmed here'}', () async {
          final String box, code;
          if (apply) {
            code = await connect('A');
            final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
            nb.current!.insertBox(note);
            box = note.id;
            await nb.setStewardDefaultLevel(binderPath, StewardLevel.write);
          } else {
            final (b, boxes) = await orphaned();
            (code, box) = (b, boxes.flow);
          }
          await nb.flush();
          final id = parseAiToken(code)!.id;
          final hit = (await nb.aiFindStewardCode(id))!;
          final ref = StewardRef(id: hit.boundId, held: {id}, live: {id});
          StewardLevel confirmed() => service.store.confirmedStewardLevel(ref, binderId: hit.binderId, page: p1, box: box);

          final publishing = Completer<void>(), go = Completer<void>();
          gates.singleWhere((g) => g.pathFor(p1).startsWith(binderPath)).beforeReplaceOnce = () {
            publishing.complete();
            return go.future;
          };
          final Future<int> done = apply
              ? nb.applyStewardDefaultLevel(binderPath)
              : nb.reassignStewardOrphans(binderPath, page: p1, box: box).then((r) => r.assigned);
          await Future.any([publishing.future, done.then((n) => fail('nothing was published ($n)'))]);
          final set = lowered ? nb.setStewardLevel(box, id, StewardLevel.read) : Future<void>.value();
          expect(confirmed(), StewardLevel.read, reason: 'not published yet');
          go.complete();
          expect(await done, 1);
          await set;
          expect(confirmed(), lowered ? StewardLevel.read : apply ? StewardLevel.write : StewardLevel.organize);
        });
      }
    }

    test('it skips conflicted, unknown-version and busy boxes with their reasons and a rerun picks them up', () async {
      final (b, boxes) = await orphaned();
      await nb.open(p1);
      final aiOwner = settingsOnDisk(p1, boxes.ai1)['owner'];
      // A conflicted note, and an AI box with settings of a version this build doesn't read.
      await nb.flush();
      final f = pageFile(p2);
      final p = readPage(f.readAsStringSync());
      final note = p.node(boxes.note)! as BoxRecord;
      f.writeAsStringSync(
        writePage(p.replaceNode(note.withConflicts([BoxConflict.other(node: note.toRaw(), at: 1)]))),
      );
      await rewriteSettings(p2, boxes.ai3, (s) => {...s, 'v': 2});
      await reload();
      final hold2 = nb.holdIssuingForTest(p1, boxes.ai1);
      expect(hold2, isNotNull);
      final r = await nb.reassignStewardOrphans(binderPath);
      expect(r.assigned, 2, reason: 'ai2 and the flow box');
      final why = {for (final s in r.skipped) s.box: s.reason};
      expect(why[boxes.note], 'settle the conflict first');
      expect(why[boxes.ai3], 'set up by a newer version of Noted');
      expect(why[boxes.ai1], stewardReassignBusyText);
      expect(settingsOnDisk(p1, boxes.ai1)['owner'], aiOwner, reason: 'a skipped box is untouched');
      // The busy one is let go and the conflict settled: a rerun assigns it.
      nb.releaseIssuingForTest(hold2);
      final again = await nb.reassignStewardOrphans(binderPath, page: p1);
      expect(again.assigned, 1);
      expect(again.skipped, isEmpty);
      expect(b, isNotEmpty);
    });

    test('a sealed orphan is skipped as sealed and its bytes are untouched (task 6)', () async {
      await orphaned();
      await nb.flush();
      final boxes0 = readPage(pageFile(p2).readAsStringSync());
      final target = boxes0.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == 'noted.note' && !b.isConflicted);
      final f = pageFile(p2);
      f.writeAsStringSync(writePage(boxes0.replaceNode(target.withSeal(BoxSeal(rev: target.rev, at: 1, by: 'steward')))));
      final before = readPage(f.readAsStringSync()).node(target.id)!.toRaw().text;
      await reload();
      final r = await nb.reassignStewardOrphans(binderPath, page: p2);
      expect({for (final s in r.skipped) s.box: s.reason}[target.id], sealedBoxText);
      expect(readPage(f.readAsStringSync()).node(target.id)!.toRaw().text, before, reason: 'a sealed box is never rewritten');
    });

    test('a failed write is skipped with the OS reason, nothing else is touched, and a rerun assigns it', () async {
      await orphaned();
      for (final g in gates) {
        g.failReplace = const FileSystemException('disk full');
      }
      final before = pageFile(p2).readAsBytesSync();
      final r = await nb.reassignStewardOrphans(binderPath, page: p2);
      expect(r.assigned, 0);
      expect(r.skipped, isNotEmpty);
      expect(r.skipped.every((s) => s.reason.startsWith("couldn't be written")), isTrue, reason: '${r.skipped.map((s) => s.reason)}');
      expect(pageFile(p2).readAsBytesSync(), before);
      for (final g in gates) {
        g.failReplace = null;
      }
      final again = await nb.reassignStewardOrphans(binderPath, page: p2);
      expect(again.assigned, 2);
    });

    test('a page that can not be read is skipped as not checked', () async {
      await orphaned();
      await nb.open(p1);
      await nb.flush();
      pageFile(p2).writeAsStringSync('not a page');
      final r = await nb.reassignStewardOrphans(binderPath, page: p2);
      expect(r.assigned, 0);
      expect(r.skipped.single.reason, "couldn't be checked");
    });

    test('it is refused while the effective steward is blocked, with its reason', () async {
      await orphaned();
      File('$binderPath/noted-binder (copy).json').writeAsStringSync('{ not json');
      final o = await nb.stewardOrphans(binderPath);
      expect(o.refusal, isNotNull);
      await expectLater(nb.reassignStewardOrphans(binderPath), throwsA(isA<NotebookException>()));
    });

    test('it is refused while the steward has no live code', () async {
      final a = await connect('A');
      await made(a);
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      await expectLater(nb.reassignStewardOrphans(binderPath), throwsA(isA<NotebookException>().having((e) => e.message, 'message', stewardReassignNeedsCodeText)));
    });
  });

  group('reload equivalence', () {
    test('rotation: Replace, reload: the same resolutions, levels and confirmations', () async {
      final a = await connect('A');
      final aId = parseAiToken(a)!.id;
      final boxes = await made(a);
      await nb.open(p2);
      await nb.setStewardLevel(boxes.note, aId, StewardLevel.write);
      final b = await nb.replaceBinderSteward(binderPath, aId, 'B');
      final bId = parseAiToken(b)!.id;
      Future<Map<String, Object?>> snapshot() async {
        final st = savedBinder().steward!;
        final ref = st.ref(savedBinder().id);
        return {
          'orphans': (await nb.stewardOrphans(binderPath)).orphans.length,
          'warn': await nb.stewardRevokeWarning(binderPath, bId),
          'level': nb.stewardLevelOf(boxes.note, bId).wire,
          'confirmed': service.store.confirmedStewardLevel(ref, binderId: savedBinder().id, page: p2, box: boxes.note).wire,
          'access': jsonEncode(settingsOnDisk(p2, boxes.note)['steward']),
          'approved': service.store.read().stewardApprovals.map((x) => '${x.code}:${x.isApproved}').toList()..sort(),
        };
      }

      final before = await snapshot();
      await reload();
      await nb.open(p2);
      expect(await snapshot(), before);
    });

    test('reassign crash: after the first page, reload, rerun: both pages are assigned, each once', () async {
      final a = await connect('A');
      final boxes = await made(a);
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      await connect('B');
      final first = await nb.reassignStewardOrphans(binderPath, page: p1);
      expect(first.assigned, 3);
      final revs = {
        for (final id in [boxes.ai1, boxes.ai2, boxes.flow]) id: (readPage(pageFile(p1).readAsStringSync()).node(id)! as BoxRecord).rev,
      };
      await reload(); // the crash
      final rerun = await nb.reassignStewardOrphans(binderPath);
      expect(rerun.assigned, 2, reason: 'only the second page is left');
      for (final id in revs.keys) {
        expect((readPage(pageFile(p1).readAsStringSync()).node(id)! as BoxRecord).rev, revs[id], reason: 'the first page is not written again');
      }
      expect((await nb.stewardOrphans(binderPath)).orphans, isEmpty);
    });
  });
  group('Binder settings', () {
    // What the panel started asks the drive in the test's zone, and [f] would wait for the
    // same answer (0316), which comes only when that zone is pumped: it ends first.
    Future<T> io<T>(WidgetTester t, Future<T> Function() f) async {
      await settleNotebooks(tester: t, notebooks: [nb]);
      return (await t.runAsync(f)) as T;
    }

    Future<void> pump(WidgetTester t) async {
      t.view.physicalSize = const Size(1000, 4000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SettingsPanel.binder(notebook: nb, binderPath: binderPath))));
      // The panel's scan of the binder's boxes runs on real IO between frames.
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => realIoPause(50));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpUntil(WidgetTester t, bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await t.runAsync(() => realIoPause(50));
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(done(), isTrue);
    }

    Future<void> waitFor(WidgetTester t, Finder f) async {
      await pumpUntil(t, () => f.evaluate().isNotEmpty);
      expect(f, findsOneWidget);
    }

    // Closes the panel and lets its scans end (they hold files on real IO).
    // [each] runs after every round.
    Future<void> drain(WidgetTester t, {void Function(int round)? each}) async {
      await t.pumpWidget(const SizedBox());
      for (var i = 0; i < 8 || (i < 400 && nb.inFlightForTest != null); i++) {
        await t.runAsync(() => realIoPause(50));
        await t.pump(const Duration(milliseconds: 50));
        each?.call(i);
      }
      await settleNotebooks(tester: t, notebooks: [nb]);
      expect(nb.inFlightForTest, isNull, reason: 'still running after the panel closed');
    }

    testWidgets('closing the panel waits for a scan that is still listing', (t) async {
      final a = await io(t, () => connect('A'));
      await io(t, () => made(a));
      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t);
      await pumpUntil(t, () => nb.inFlightForTest == null);
      final gate = Completer<void>();
      var listed = false;
      NotebookSteward.filesListedHookForTest = (_) {
        listed = true;
        return gate.future;
      };
      addTearDown(() => NotebookSteward.filesListedHookForTest = null);
      await t.tap(find.byKey(const ValueKey('steward-orphans-check')));
      await pumpUntil(t, () => listed);
      await drain(t, each: (round) {
        if (round == 20) gate.complete();
      });
      expect(gate.isCompleted, isTrue, reason: 'settling went on while the scan was listing');
    });

    testWidgets('revoking the last live code warns with the count and defaults to Replace instead; Revoke still revokes; orphans are assigned from the list', (t) async {
      final a = await io(t, () => connect('A'));
      final aId = parseAiToken(a)!.id;
      await io(t, () => made(a));
      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t);
      await t.runAsync(() async {
        await t.tap(find.byKey(ValueKey('steward-revoke-$aId')));
      });
      await waitFor(t, find.text('This code owns 5 boxes. Revoking leaves them with no steward.'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('steward-revoke-replace')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('steward-revoke-confirm')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 100 && find.text('Revoked').evaluate().isEmpty; i++) {
        await t.runAsync(() => realIoPause(50));
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pump(const Duration(milliseconds: 100));
      expect(savedBinder().steward!.data.revoked, contains(aId));
      await drain(t);
      await io(t, () => connect('B'));
      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t);
      await t.tap(find.byKey(const ValueKey('steward-orphans-check')));
      await t.pump();
      for (var i = 0; i < 200 && find.byKey(const ValueKey('steward-assign-all')).evaluate().isEmpty; i++) {
        await t.runAsync(() => realIoPause(50));
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const ValueKey('steward-orphans')), findsOneWidget);
      await t.runAsync(() async {
        await t.tap(find.byKey(const ValueKey('steward-assign-all')));
        await realIoPause(300);
      });
      await t.pump(const Duration(milliseconds: 100));
      await waitFor(t, find.byKey(const ValueKey('steward-assign-result')));
      expect((await io(t, () => nb.stewardOrphans(binderPath))).orphans, isEmpty);
      await drain(t);
    });

    testWidgets('revoking the last live code while the binder can not be read: the question says so and offers Replace (0316)', (t) async {
      final a = await io(t, () => connect('A'));
      await io(t, () => made(a));
      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t);
      await settleNotebooks(tester: t, notebooks: [nb]);
      final answer = Completer<void>();
      nb.driveGateForTest
        ..limit = const Duration(milliseconds: 60)
        ..question = (f) => samePath(f, binderPath) ? answer.future : Future.value();
      await t.tap(find.byKey(ValueKey('steward-revoke-${parseAiToken(a)!.id}')));
      await waitFor(t, find.byKey(const ValueKey('steward-revoke-confirm')));
      expect(find.textContaining(binderUnreadableNowMessage), findsOneWidget);
      expect(find.byKey(const ValueKey('steward-revoke-replace')), findsOneWidget);
      await t.tap(find.text('Cancel'));
      answer.complete();
      await t.pumpAndSettle();
      expect(savedBinder().steward!.data.revoked, isEmpty);
      await drain(t);
    });

    testWidgets('the panel scans only after Check; it then says what it found, offers Check again, and rescans when a page file changes', (t) async {
      final a = await io(t, () => connect('A'));
      final boxes = await io(t, () => made(a));
      await io(t, () => nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id));
      final b = await io(t, () => connect('B'));
      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t);
      // Before Check: only the button, and a page changing from outside scans nothing.
      expect(find.byKey(const ValueKey('steward-orphans-check')), findsOneWidget);
      await io(t, () => rewriteSettings(p2, boxes.note, (s) => {...s, 'owner': {'kind': 'steward', 'code': 'ffffffffffffffff'}}));
      await io(t, () => nb.watcherLookForTest(pageFile(p2).path));
      await pump(t);
      expect(find.byKey(const ValueKey('steward-orphans')), findsNothing, reason: 'no scan before Check');
      await t.tap(find.byKey(const ValueKey('steward-orphans-check')));
      await t.pump();
      expect(find.byKey(const ValueKey('steward-orphans-state')), findsOneWidget, reason: 'a progress line while scanning');
      await waitFor(t, find.byKey(const ValueKey('steward-assign-all')));
      expect(find.byKey(ValueKey('steward-assign-box-${boxes.note}')), findsOneWidget);
      // A page file changed from outside: the panel rescans and the box is gone from the list.
      final steward = savedBinder().steward!;
      await io(t, () => rewriteSettings(p2, boxes.note, (s) => {...s, 'owner': {'kind': 'steward', 'steward': steward.id, 'code': parseAiToken(b)!.id}}));
      await io(t, () => nb.watcherLookForTest(pageFile(p2).path));
      await pump(t);
      for (var i = 0; i < 200 && find.byKey(ValueKey('steward-assign-box-${boxes.note}')).evaluate().isNotEmpty; i++) {
        await t.runAsync(() => realIoPause(50));
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(ValueKey('steward-assign-box-${boxes.note}')), findsNothing, reason: 'rescanned after the file changed');
      expect(find.byKey(ValueKey('steward-assign-box-${boxes.ai3}')), findsOneWidget);
      // Assign everything: the result stays, the panel says nothing is left, and Check again is on offer.
      await t.runAsync(() async {
        await t.tap(find.byKey(const ValueKey('steward-assign-all')));
        await realIoPause(300);
      });
      await t.pump(const Duration(milliseconds: 100));
      await waitFor(t, find.byKey(const ValueKey('steward-assign-result')));
      await waitFor(t, find.text('No boxes without a steward'));
      expect(find.byKey(const ValueKey('steward-orphans-again')), findsOneWidget);
      await drain(t);
    });

    testWidgets('a steward that cannot take boxes says why after Check', (t) async {
      final a = await io(t, () => connect('A'));
      await io(t, () => made(a));
      await io(t, () => nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id));
      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t);
      await t.tap(find.byKey(const ValueKey('steward-orphans-check')));
      await t.pump();
      await waitFor(t, find.byKey(const ValueKey('steward-orphans-again')));
      expect(find.textContaining('Connect the steward first'), findsOneWidget);
      await drain(t);
    });

    testWidgets('one of several codes: no warning', (t) async {
      final a = await io(t, () => connect('A'));
      await io(t, () => connect('B'));
      await io(t, () => made(a));
      await io(t, () => nb.prepareStewardSettings(binderPath));
      await pump(t);
      await t.runAsync(() async {
        await t.tap(find.byKey(ValueKey('steward-revoke-${parseAiToken(a)!.id}')));
      });
      await waitFor(t, find.byKey(const ValueKey('steward-revoke-confirm')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('steward-revoke-warning')), findsNothing);
      expect(find.byKey(const ValueKey('steward-revoke-replace')), findsNothing);
    });
  });
  group('the menu entries', () {
    Future<(String, Made)> orphaned() async {
      final a = await connect('A');
      final boxes = await made(a);
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      await connect('B');
      return (binderPath, boxes);
    }

    Command boxEntry() => StewardBoxModule(actions: NotebookStewardActions(() => nb)).commands(_Host(nb.current!)).firstWhere((c) => c.id == StewardCommands.assign);

    test('Assign to the steward is on only for an orphaned box, assigns it, and a second use finds nothing to do', () async {
      final (_, boxes) = await orphaned();
      await nb.open(p1);
      nb.current!.select(boxes.flow);
      expect(boxEntry().enabled, isTrue);
      nb.current!.select(boxes.ai1);
      expect(boxEntry().enabled, isTrue);
      await boxEntry().run();
      await nb.flush();
      expect((settingsOnDisk(p1, boxes.ai1)['owner']! as Map)['steward'], savedBinder().steward!.id);
      expect(boxEntry().enabled, isFalse, reason: 'the steward owns it now');
      nb.current!.select(boxes.flow);
      expect(boxEntry().enabled, isTrue, reason: 'only the one box was assigned');
      expect((settingsOnDisk(p1, boxes.flow)['owner']! as Map)['steward'], isNot(savedBinder().steward!.id));
    });

    // The box entry is off for a box reassign would skip, and for a type that
    // is switched off here; the control box on the same page stays on.
    Future<void> expectOffButControlOn(String off, String control) async {
      await nb.open(p1);
      nb.current!.select(control);
      expect(boxEntry().enabled, isTrue, reason: 'the control box');
      nb.current!.select(off);
      expect(boxEntry().enabled, isFalse);
    }

    for (final unreadable in [false, true]) {
      test('the box entry is off for a box with ${unreadable ? 'an unreadable recorded version (area 2 R-6)' : 'a conflict'}, and reassign skips it', () async {
        final (_, boxes) = await orphaned();
        await nb.flush();
        final f = pageFile(p1);
        final page = readPage(f.readAsStringSync());
        final n = page.node(boxes.flow)! as BoxRecord;
        f.writeAsStringSync(
          writePage(page.replaceNode(unreadable ? withRawRecords(n, '[$newerRecord]') : n.withConflicts([BoxConflict.other(node: n.toRaw(), at: 1)]))),
        );
        await reload();
        await expectOffButControlOn(boxes.flow, boxes.ai1);
        final r = await nb.reassignStewardOrphans(binderPath);
        expect(
          {for (final s in r.skipped) s.box: s.reason}[boxes.flow],
          unreadable ? "it has another version that can't be read here" : 'settle the conflict first',
        );
      });
    }

    test('the box entry is off for a box a Writer code is being issued for', () async {
      final (_, boxes) = await orphaned();
      await nb.open(p1);
      final hold = nb.holdIssuingForTest(p1, boxes.ai2);
      addTearDown(() => nb.releaseIssuingForTest(hold));
      await expectOffButControlOn(boxes.ai2, boxes.ai1);
    });

    test('the box entry is off for settings of a newer version', () async {
      final (_, boxes) = await orphaned();
      await rewriteSettings(p1, boxes.ai2, (s) => {...s, 'v': 2});
      await reload();
      await expectOffButControlOn(boxes.ai2, boxes.ai1);
    });

    test('the box entry is off for a box type switched off on the page', () async {
      final (_, boxes) = await orphaned();
      await nb.open(p1);
      await nb.setBoxType(p1, aiBoxTypeId, false);
      await nb.flush();
      nb.current!.select(boxes.ai1);
      expect(boxEntry().enabled, isFalse, reason: 'reassign would skip it too');
      nb.current!.select(boxes.flow);
      expect(boxEntry().enabled, isTrue, reason: 'another type is allowed');
    });

    test('a box type switched off on the page is left undecoded: unchecked, not an orphan, not reassigned', () async {
      final (_, boxes) = await orphaned();
      await nb.open(p1);
      await nb.setBoxType(p1, aiBoxTypeId, false);
      await nb.flush();
      final o = await nb.stewardOrphans(binderPath);
      expect({for (final x in o.orphans) x.box}, isNot(contains(boxes.ai1)), reason: 'its owner was never read');
      expect({for (final x in o.orphans) x.box}, contains(boxes.flow), reason: 'another type is scanned');
      expect(o.unchecked, 1, reason: 'the page holding the unavailable boxes counts once');
      expect(nb.stewardBoxIsOrphan(boxes.ai1), isFalse);
      final r = await nb.reassignStewardOrphans(binderPath);
      expect(r.skipped, isEmpty, reason: 'unavailable boxes are passed over silently in a wide reassign');
      final one = await nb.reassignStewardOrphans(binderPath, page: p1, box: boxes.ai1);
      expect(one.assigned, 0);
      expect(one.skipped.single.reason, contains('switched off'));
    });

    test('a box of a newer data version is left undecoded and skipped with that reason', () async {
      final (_, boxes) = await orphaned();
      await nb.flush();
      final f = pageFile(p2);
      final page = readPage(f.readAsStringSync());
      final b = page.node(boxes.note)! as BoxRecord;
      f.writeAsStringSync(
        writePage(
          page.replaceNode(
            BoxRecord.create(
              id: b.id,
              typeId: b.typeId,
              dataVersion: b.dataVersion + 1,
              bounds: b.bounds,
              data: b.data!,
              snapshotText: b.snapshotText,
              rev: 'r-${b.rev}v',
            ),
          ),
        ),
      );
      await reload();
      final o = await nb.stewardOrphans(binderPath);
      expect({for (final x in o.orphans) x.box}, isNot(contains(boxes.note)), reason: 'its owner was never read');
      expect(o.unchecked, 1);
      final one = await nb.reassignStewardOrphans(binderPath, page: p2, box: boxes.note);
      expect(one.assigned, 0);
      expect(one.skipped.single.reason, contains('newer version'));
    });

    test('the box entry is off in a binder with no steward code and for a box the steward already owns', () async {
      final a = await connect('A');
      final boxes = await made(a);
      await nb.open(p1);
      nb.current!.select(boxes.ai1);
      expect(boxEntry().enabled, isFalse, reason: 'its owner resolves');
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      nb.current!.select(boxes.ai1);
      expect(boxEntry().enabled, isFalse, reason: 'the steward has no live code to assign to');
    });

    test('the page and binder entries exist only with a live steward; they assign the page, then the rest of the binder, and delete nothing', () async {
      PageMeta meta(String id) => nb.treeOfPage(id)[id]!;
      final fake = _Calls();
      expect(pageCommands(nb, meta(p1), fake)[AppCommands.pageAssignToSteward], isNull, reason: 'no steward');
      final a = await connect('A');
      final boxes = await made(a);
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      expect(pageCommands(nb, meta(p1), fake)[AppCommands.pageAssignToSteward], isNull, reason: 'no live code');
      await connect('B');
      final section = nb.binders.single;
      expect(pageCommands(nb, meta(p1), fake)[AppCommands.pageAssignToSteward], isNotNull);
      expect(binderCommands(nb, section, fake)[AppCommands.binderAssignToSteward], isNotNull);
      await pageCommands(nb, meta(p1), fake)[AppCommands.pageAssignToSteward]!.run();
      expect(fake.calls, ['page $p1']);
      final page = await nb.assignStewardOrphansIn(binderPath, pageId: p1);
      expect(page, 'Assigned 3 to the steward.');
      expect((await nb.stewardOrphans(binderPath)).orphans.map((o) => o.page).toSet(), {p2});
      final all = await nb.assignStewardOrphansIn(binderPath);
      expect(all, 'Assigned 2 to the steward.');
      expect(await nb.assignStewardOrphansIn(binderPath), 'No box was waiting for the steward.');
      for (final id in [boxes.ai1, boxes.ai2, boxes.flow]) {
        expect((readPage(pageFile(p1).readAsStringSync()).node(id)), isNotNull, reason: 'nothing is deleted');
      }
      for (final id in [boxes.note, boxes.ai3]) {
        expect((readPage(pageFile(p2).readAsStringSync()).node(id)), isNotNull, reason: 'the second page keeps its boxes');
      }
    });

    test('the pages stamp of the panel changes when a page file changes', () async {
      final a = await connect('A');
      await made(a);
      await nb.revokeBinderSteward(binderPath, parseAiToken(a)!.id);
      await connect('B');
      await nb.flush();
      final before = nb.stewardPagesStamp(binderPath);
      await nb.assignStewardOrphansIn(binderPath, pageId: p2);
      expect(nb.stewardPagesStamp(binderPath), isNot(before));
    });
  });
}

class _Calls extends _NoActions {
  final List<String> calls = [];
  @override
  Future<void> assignOrphansOnPage(PageMeta page) async => calls.add('page ${page.id}');
  @override
  Future<void> assignOrphansInBinder(BinderSection binder) async => calls.add('binder ${binder.path}');
}

class _NoActions implements PageTreeActions {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
