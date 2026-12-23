// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';

// Box codes and Writer settings in the AI box's own record (0239; design
// 2026-11-09-settings-in-document, revision 2): issuing, revoking and changing
// a setting commit to the box outside undo; approval stays per machine; codes
// an older build kept locally move into the box on open.

const _codec = AiCodec();

class _Machine {
  _Machine(this.data, this.pages);

  final Directory data;
  final Directory pages;
  late final AiAccessService service = AiAccessService(dataFolder: data);
  late final Notebook nb = Notebook(
    PageStore(pages),
    buildModules(aiAccess: service),
    saveDelay: Duration.zero,
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
  );
  final List<String> asked = [];

  Future<void> start({bool allow = true}) async {
    nb.aiApprover = (r) async {
      asked.add(r.message);
      return allow;
    };
    await nb.load();
  }

  Future<void> stop() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
  }

  Object? settings(String pageId) {
    final page = readPage(File('${pages.path}/$pageId.canvas').readAsStringSync());
    final box = page.node('aibox')! as BoxRecord;
    return _codec.boxSettings(_codec.decode(box.data!.decode(), 1));
  }

  Future<AiLinkResponse> write(String code, {AiLinkMode mode = AiLinkMode.append, String content = 'hello'}) =>
      nb.handleAiLink(AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: mode, content: content));
}

BoxRecord _aiBox({Object? settings, String id = 'aibox'}) {
  final data = _codec.create();
  final d = settings == null ? data : _codec.withBoxSettings(data, settings)!;
  return BoxRecord.create(
    id: id,
    typeId: aiBoxTypeId,
    dataVersion: _codec.dataVersion,
    bounds: const Bounds(40, 40, 400, 120),
    data: RawJson.encode(_codec.encode(d)),
    snapshotText: '',
    rev: 'r0',
  );
}

void main() {
  late Directory root;
  late Directory pages;
  final machines = <_Machine>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_settings_doc');
    pages = await Directory('${root.path}/pages').create();
  });
  tearDown(() async {
    for (final m in machines) {
      await m.stop();
    }
    machines.clear();
    await deleteTestFolder(root);
  });

  Future<_Machine> machine(String name, {bool allow = true}) async {
    final m = _Machine(await Directory('${root.path}/$name').create(), pages);
    machines.add(m);
    await m.start(allow: allow);
    return m;
  }

  // Opens page [id] afresh on [m]: another page first, then [id] read from its
  // file.
  Future<void> reopen(_Machine m, String id) async {
    await m.nb.createPage();
    await m.nb.flush();
    await m.nb.open(id);
  }

  // Machine A with an AI box on its open page. Returns the page id.
  Future<String> withBox(_Machine a) async {
    a.nb.current!.insertBox(_aiBox());
    await a.nb.flush();
    return a.nb.currentId!;
  }

  test('a code is issued into the box record, shown once saved, and survives a reload', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    final s = BoxSettings.read(a.settings(pageId))!;
    final entry = s.access!.code(parseAiToken(code)!.id)!;
    expect(entry.box, 'aibox');
    expect(entry.page, pageId);
    expect(entry.hash, isNot(contains(code)), reason: 'only the hash travels');
    // Nothing in the local store but rows (no hash, no code an older build
    // could use).
    expect(a.service.store.codes(), isEmpty);
    // Undo history holds no settings step.
    expect(a.nb.current!.canUndo, isTrue, reason: 'the insert is undoable');
    a.nb.current!.undo(); // undoes the insert, not the issue
    expect(a.nb.current!.page.node('aibox'), isNull);
    a.nb.current!.redo();
    final back = a.nb.current!.page.node('aibox')! as BoxRecord;
    expect(BoxSettings.read(_codec.boxSettings(_codec.decode(back.data!.decode(), 1)))!.access!.codes, hasLength(1));
  });

  test('reload equivalence: issue, revoke and a settings change read back the same in a fresh notebook', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'W');
    await a.service.setWriterPermission('aibox', AiWriterPermission.edit);
    await a.service.revoke(parseAiToken(code)!.id);
    final live = BoxSettings.read(a.nb.aiOpenBoxSettings('aibox')!.settings)!;
    await a.nb.flush();
    final b = await machine('b');
    await b.nb.open(pageId);
    final fresh = BoxSettings.read(b.nb.aiOpenBoxSettings('aibox')!.settings)!;
    expect(fresh.json, live.json);
    expect(fresh.access!.revoked, {parseAiToken(code)!.id});
    expect(fresh.access!.writerPermission, AiWriterPermission.edit);
  });

  test('undo after a revoke keeps the revocation', () async {
    final a = await machine('a');
    await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'W');
    final id = parseAiToken(code)!.id;
    // An edit of the box, then the revoke, then undo of the edit.
    final c = a.nb.current!;
    final box = c.page.node('aibox')! as BoxRecord;
    final edited = _codec.aiWrite(
      _codec.decode(box.data!.decode(), 1),
      const AiWrite(connectionId: 'x', content: 'typed', mode: AiWriteMode.append),
    )!;
    c.replaceBoxData({'aibox': edited});
    await a.service.revoke(id);
    c.undo();
    final after = c.page.node('aibox')! as BoxRecord;
    final s = BoxSettings.read(_codec.boxSettings(_codec.decode(after.data!.decode(), 1)))!;
    expect(s.access!.revoked, contains(id));
    expect(after.snapshotText, isNot(contains('typed')));
  });

  test('an approval on machine A does not approve the code on machine B', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code)).ok, isTrue);
    expect(a.asked, hasLength(1));
    await a.nb.flush();
    final b = await machine('b', allow: false);
    await b.nb.open(pageId);
    final r = await b.write(code);
    expect(r.ok, isFalse);
    expect(b.asked, hasLength(1), reason: 'asked again on this machine');
    expect((r as AiLinkError).code, AiLinkCode.notApproved);
  });

  test('a loosened setting arriving by sync asks again before the next write', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code)).ok, isTrue);
    expect(a.asked, hasLength(1));
    // Another computer turns on the Full permission: the page file changes.
    await a.nb.flush();
    final b = await machine('b');
    await b.nb.open(pageId);
    await b.service.setWriterPermission('aibox', AiWriterPermission.full);
    await b.nb.flush();
    // A reads the changed file and asks again.
    await reopen(a, pageId);
    expect(BoxSettings.read(a.nb.aiOpenBoxSettings('aibox')?.settings)?.access?.writerPermission, AiWriterPermission.full);
    expect((await a.write(code, mode: AiLinkMode.replace, content: 'x')).ok, isTrue);
    expect(a.asked.last, contains('settings were changed on another computer'));
  });

  test('migration: an older build\'s codes move into the box on open; an approved code needs no new question', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final id = pageId;
    // The page is closed while the older entry is written.
    await a.nb.flush();
    final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: id), role: AiCodeRole.writer, label: 'Old');
    a.service.store.approveCode(issued.record.id);
    a.service.store.setWriterPermission('aibox', AiWriterPermission.full);
    await reopen(a, id);
    await until(() => isMovedToDocument(a.service.store.codes().single));
    final s = BoxSettings.read(a.settings(id))!;
    expect(s.access!.code(issued.record.id), isNotNull);
    expect(s.access!.writerPermission, AiWriterPermission.full);
    expect(a.service.store.codes().single.isApproved, isTrue);
    expect((await a.write(issued.code, mode: AiLinkMode.replace, content: 'x')).ok, isTrue);
    expect(a.asked, isEmpty, reason: 'approved before migration: no new question');
  });

  test('migration honours the legacy page hint: a code issued for a box of the same id on another page stays local (N11)', () async {
    final a = await machine('a');
    final idA = await withBox(a);
    await a.nb.createPage();
    final idB = a.nb.currentId!;
    a.nb.current!.insertBox(_aiBox()); // a box of the same id, 'aibox', on another page
    await a.nb.flush();
    final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: idA), role: AiCodeRole.writer, label: 'Old');
    // Page B has a box of that id, but the code was issued for page A's.
    await reopen(a, idB);
    await a.nb.flush();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(BoxSettings.read(a.settings(idB))?.access?.code(issued.record.id), isNull, reason: 'not copied into the other page\'s box');
    expect(isMovedToDocument(a.service.store.codes().single), isFalse, reason: 'still the local entry');
    // Page A's own box takes it.
    await reopen(a, idA);
    await until(() => isMovedToDocument(a.service.store.codes().single));
    expect(BoxSettings.read(a.settings(idA))!.access!.code(issued.record.id), isNotNull);
    expect(BoxSettings.read(a.settings(idB))?.access?.code(issued.record.id), isNull);
  });

  for (final unreadable in [false, true]) {
    test('migration skips a box with ${unreadable ? 'an unreadable recorded version (area 2 R-6)' : 'a conflict'}, which keeps working from its local entries', () async {
      final a = await machine('a');
      final id = await withBox(a);
      final c = a.nb.current!;
      final box = c.page.node('aibox')! as BoxRecord;
      c.applyExternal(
        c.page.replaceNode(unreadable ? withRawRecords(box, '[$newerRecord]') : box.withConflicts([BoxConflict.other(node: box.toRaw(), at: 1)])),
      );
      c.insertBox(_aiBox(id: 'after'));
      await a.nb.flush();
      final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: id), role: AiCodeRole.reader, label: 'Old');
      final after = a.service.store.issue(target: AiCodeTarget.box('after', page: id), role: AiCodeRole.reader, label: 'Later');
      await reopen(a, id);
      await a.nb.flush();
      // The other box comes after it, so once that has moved this was passed over.
      AiCode code(String id) => a.service.store.codes().singleWhere((c) => c.id == id);
      await until(() => isMovedToDocument(code(after.record.id)));
      expect(isMovedToDocument(code(issued.record.id)), isFalse);
      expect(a.service.connections('aibox').map((c) => c.id), contains(issued.record.id));
    });
  }

  test('an unreadable ai-access.json moves nothing and leaves the page as it was', () async {
    final a = await machine('a');
    final id = await withBox(a);
    await a.nb.flush();
    File('${a.data.path}/$aiAccessFileName').writeAsStringSync('{"format": 99}');
    final before = File('${pages.path}/$id.canvas').readAsStringSync();
    await reopen(a, id);
    await a.nb.flush();
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), before);
  });

  test('a settings object of version 2 grants nothing and is kept as it is', () async {
    final a = await machine('a');
    final code = newAiToken();
    a.nb.current!.insertBox(
      _aiBox(
        settings: {
          'v': 2,
          'access': {
            'codes': [
              BoxSettingsCode.entry(
                id: code.id,
                role: AiCodeRole.writer,
                label: 'x',
                hash: code.hash,
                created: DateTime.now(),
                box: 'aibox',
                page: a.nb.currentId!,
              ),
            ],
          },
        },
      ),
    );
    await a.nb.flush();
    final id = a.nb.currentId!;
    final before = a.settings(id);
    final r = await a.write(code.token);
    expect((r as AiLinkError).code, AiLinkCode.badCode);
    expect(a.settings(id), before);
    expect(a.service.connections('aibox'), isEmpty);
  });

  // Two computers (own data folders, one synced pages folder in [sub]) each
  // hold older-build entries for the same box: a shared code the first revoked,
  // a code of its own each, and a different Writer permission. Returns the
  // machines, the page id and the shared code's id.
  Future<(_Machine, _Machine, String, String)> twoWithLocalEntries(String sub) async {
    final pg = await Directory('${root.path}/$sub').create();
    final a = _Machine(await Directory('${root.path}/${sub}_a').create(), pg);
    final b = _Machine(await Directory('${root.path}/${sub}_b').create(), pg);
    machines.addAll([a, b]);
    await a.start();
    final id = await withBox(a);
    await b.start(); // opens the page before any older entry exists, so it migrates nothing yet
    await b.nb.flush();
    final target = AiCodeTarget.box('aibox', page: id);
    final shared = a.service.store.issue(target: target, role: AiCodeRole.writer, label: 'Shared');
    // The second computer holds the same entry (the data folders sync too).
    File('${a.data.path}/$aiAccessFileName').copySync('${b.data.path}/$aiAccessFileName');
    a.service.store.revoke(shared.record.id);
    a.service.store.issue(target: target, role: AiCodeRole.reader, label: 'A only');
    a.service.store.update((d) => d.setWriterPermission('aibox', AiWriterPermission.full));
    b.service.store.issue(target: target, role: AiCodeRole.writer, label: 'B only');
    b.service.store.update((d) => d.setClosedWrites('aibox', true));
    return (a, b, id, shared.record.id);
  }

  // [reopen] again when the page file is read in the instant the other computer's save replaces it.
  Future<void> reopenSettled(_Machine m, String id) async {
    for (var i = 0;; i++) {
      try {
        return await reopen(m, id);
      } on PathNotFoundException {
        if (i == 5) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  Future<void> migrated(_Machine m) => until(() => m.service.store.codes().every(isMovedToDocument));

  void expectUnion(Object? settings, String sharedId) {
    final s = BoxSettings.read(settings)!;
    expect(s.access!.codes.map((c) => c.label).toSet(), {'A only', 'B only'}, reason: 'no code lost, and the revoked one is gone');
    expect(s.access!.revoked, contains(sharedId), reason: 'the tombstone wins');
    expect(s.access!.code(sharedId), isNull);
    expect(s.access!.writerPermission, AiWriterPermission.append, reason: 'the restrictive value where they differ');
    expect(s.access!.closedWritesSwitch, isFalse);
  }

  for (final order in ['concurrent', 'a then b', 'b then a']) {
    test('migration: two computers migrating ($order) end with the same union', () async {
      final (a, b, id, sharedId) = await twoWithLocalEntries(order.replaceAll(' ', '_'));
      Future<void> mig(_Machine m) async {
        await reopenSettled(m, id);
        await migrated(m);
        await m.nb.flush();
      }

      switch (order) {
        case 'concurrent':
          // Both have read the box without settings and merged their entries
          // before either commits; then A commits and saves, then B does.
          final atA = Completer<void>(), atB = Completer<void>(), releaseB = Completer<void>();
          a.nb.migrationStepForTest = (s) async {
            if (s != 'beforeCommit') return;
            if (!atA.isCompleted) atA.complete();
            await atB.future;
          };
          b.nb.migrationStepForTest = (s) async {
            if (s != 'beforeCommit') return;
            if (!atB.isCompleted) atB.complete();
            await releaseB.future;
          };
          await reopenSettled(a, id);
          await reopenSettled(b, id);
          // A computer whose page was replaced under it skips (later opens migrate): open again.
          for (final (m, at) in [(a, atA), (b, atB)]) {
            for (var i = 0; !at.isCompleted; i++) {
              if (i == 5) fail('a migration never reached its commit');
              await Future.any([at.future, Future<void>.delayed(const Duration(seconds: 2))]);
              if (!at.isCompleted) await reopenSettled(m, id);
            }
          }
          await migrated(a);
          await a.nb.flush();
          releaseB.complete();
          await migrated(b);
          await b.nb.flush();
        case 'a then b':
          await mig(a);
          await mig(b);
        default:
          await mig(b);
          await mig(a);
      }
      // Another round: each reads what the other saved and merges nothing new.
      await reopenSettled(a, id);
      await a.nb.flush();
      await reopenSettled(b, id);
      await b.nb.flush();
      final onA = a.nb.aiOpenBoxSettings('aibox')!.settings;
      final onB = b.nb.aiOpenBoxSettings('aibox')!.settings;
      expect(BoxSettings.read(onA)!.json, BoxSettings.read(onB)!.json);
      expectUnion(onA, sharedId);
      expectUnion(a.settings(id), sharedId);
      // A fresh notebook with no local entries reads the same.
      final c = _Machine(await Directory('${root.path}/${order.replaceAll(' ', '_')}_c').create(), a.pages);
      machines.add(c);
      await c.start();
      await c.nb.open(id);
      expect(BoxSettings.read(c.nb.aiOpenBoxSettings('aibox')!.settings)!.json, BoxSettings.read(onA)!.json);
    });
  }

  test('migration: one computer with default scalars decodes the same as before', () async {
    final a = await machine('defaults');
    final id = await withBox(a);
    await a.nb.flush();
    final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: id), role: AiCodeRole.writer, label: 'Old');
    a.service.store.approveCode(issued.record.id);
    await reopen(a, id);
    await migrated(a);
    await a.nb.flush();
    final access = BoxSettings.read(a.settings(id))!.access!;
    expect(access.writerPermission, AiWriterPermission.append);
    expect(access.askBeforeWrite, isFalse);
    expect(access.closedWritesSwitch, isFalse);
    expect(access.closedWrites, isFalse);
    expect(access.code(issued.record.id), isNotNull);
    expect((await a.write(issued.code)).ok, isTrue);
    expect((await a.write(issued.code, mode: AiLinkMode.replace, content: 'x')).ok, isFalse, reason: 'append permission, as before');
  });

  // One machine with an approved older entry, the Full permission, and a
  // migration cut at [step] by a thrown error.
  late String lastPageBefore;
  Future<(_Machine, String, String, String)> crashedAt(String step, {AiCodeRole role = AiCodeRole.writer}) async {
    final a = await machine('crash_$step');
    final id = await withBox(a);
    await a.nb.flush();
    final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: id), role: role, label: 'Old');
    a.service.store.approveCode(issued.record.id);
    a.service.store.update((d) => d.setWriterPermission('aibox', AiWriterPermission.full));
    lastPageBefore = File('${pages.path}/$id.canvas').readAsStringSync();
    var hit = false;
    a.nb.migrationStepForTest = (s) async {
      if (s != step) return;
      hit = true;
      throw StateError('crash at $s');
    };
    await reopenSettled(a, id);
    await until(() => hit);
    await a.nb.flush();
    a.nb.migrationStepForTest = null;
    return (a, id, issued.code, issued.record.id);
  }

  test('migration: a crash before the commit leaves the local entries in use and the page untouched', () async {
    final (b, bid, code, codeId) = await crashedAt('beforeCommit');
    expect(File('${pages.path}/$bid.canvas').readAsStringSync(), lastPageBefore);
    // Nothing half-written: no settings in the box, the entry not marked.
    expect(BoxSettings.read(b.settings(bid))?.access, isNull);
    expect(isMovedToDocument(b.service.store.codes().single), isFalse);
    expect(b.service.store.codes().single.id, codeId);
    // The old entry still grants, from the local store, with its approval.
    expect((await b.write(code, mode: AiLinkMode.replace, content: 'x')).ok, isTrue);
    expect(b.asked, isEmpty);
  });

  test('migration: a crash after the commit re-runs to the state an uninterrupted migration reaches', () async {
    // The reference: no crash.
    final ref = await machine('ref');
    final refId = await withBox(ref);
    await ref.nb.flush();
    final refIssued = ref.service.store.issue(
      target: AiCodeTarget.box('aibox', page: refId),
      role: AiCodeRole.writer,
      label: 'Old',
    );
    ref.service.store.approveCode(refIssued.record.id);
    ref.service.store.update((d) => d.setWriterPermission('aibox', AiWriterPermission.full));
    await reopen(ref, refId);
    await migrated(ref);
    await ref.nb.flush();

    final (crashed, id, code, codeId) = await crashedAt('afterCommit');
    // The commit is saved, the local entry is not marked yet.
    final committed = BoxSettings.read(crashed.settings(id))!;
    expect(committed.access!.code(codeId), isNotNull);
    expect(committed.access!.writerPermission, AiWriterPermission.full);
    expect(isMovedToDocument(crashed.service.store.codes().single), isFalse);
    final pageAfterCrash = File('${pages.path}/$id.canvas').readAsStringSync();
    // The code works from either copy meanwhile.
    expect((await crashed.write(code, mode: AiLinkMode.replace, content: 'x')).ok, isTrue);
    await crashed.nb.flush();
    final written = File('${pages.path}/$id.canvas').readAsStringSync();
    // A restart: a fresh notebook and service on the same data and pages
    // folders. The next open finds nothing new to merge, marks the entry, and
    // writes nothing else.
    await crashed.stop();
    machines.remove(crashed);
    final a = _Machine(crashed.data, pages);
    machines.add(a);
    await a.start();
    await reopenSettled(a, id);
    await migrated(a);
    await a.nb.flush();
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), written);
    expect(pageAfterCrash, isNot(isEmpty));
    final row = a.service.store.codes().single;
    final refRow = ref.service.store.codes().single;
    expect(isMovedToDocument(row), isTrue);
    expect(row.isApproved, refRow.isApproved);
    expect(AiGrantedUnder.of(BoxSettings.read(a.settings(id))?.access).toJson(), AiGrantedUnder.of(BoxSettings.read(ref.settings(refId))?.access).toJson());
    // Reload equivalence: both folders read back the same settings.
    final fresh = _Machine(await Directory('${root.path}/fresh').create(), pages);
    machines.add(fresh);
    await fresh.start();
    await fresh.nb.open(id);
    final freshS = BoxSettings.read(fresh.nb.aiOpenBoxSettings('aibox')!.settings)!;
    final refS = BoxSettings.read(ref.settings(refId))!;
    expect(freshS.access!.codes.map((c) => (c.label, c.role)), refS.access!.codes.map((c) => (c.label, c.role)));
    expect(freshS.access!.writerPermission, refS.access!.writerPermission);
    expect(freshS.access!.revoked, refS.access!.revoked);
  });

  // A restriction another computer made reaches the page after the crash
  // (applied here as the merged page would carry it), before this one marked
  // the entry: the box's settings govern the code, the entry can only restrict
  // (R-1).
  Future<void> syncedIn(_Machine a, void Function(Map<String, Object?> access) change) async {
    final ok = await a.nb.aiCommitBoxSettings(
      'aibox',
      (cur) => boxSettingsWith(cur, (s) => change((s['access']! as Map).cast<String, Object?>())),
    );
    expect(ok, isTrue);
  }

  test('after a crash past the commit, a revoke synced in refuses the unmarked entry', () async {
    final (a, id, code, codeId) = await crashedAt('afterCommit');
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    await syncedIn(a, (access) => access['revoked'] = [codeId]);
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    final before = File('${pages.path}/$id.canvas').readAsStringSync();
    final r = await a.write(code, mode: AiLinkMode.replace, content: 'x');
    expect(r.ok, isFalse);
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), before);
  });

  test('after a crash past the commit, a revoke synced in refuses a Reader read through the link (R-1)', () async {
    final (a, _, code, codeId) = await crashedAt('afterCommit', role: AiCodeRole.reader);
    Future<AiLinkResponse> read() =>
        a.nb.handleAiLink(AiLinkAccess(code: code, session: 's', app: 'Test', action: AiLinkAction.readBox, target: 'aibox'));
    expect((await read()).ok, isTrue, reason: 'granted before the revoke');
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    await syncedIn(a, (access) => access['revoked'] = [codeId]);
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    final r = await read();
    expect(r.ok, isFalse, reason: '$r');
  });

  test('after a crash past the commit, a revoke synced in holds a kept write of the unmarked entry at replay (R-1)', () async {
    final (a, id, _, codeId) = await crashedAt('afterCommit');
    final file = File('${pages.path}/$id.canvas');
    final committed = file.readAsStringSync();
    final base = readPage(committed);
    // A write kept in recovery (the page as it would have been written).
    final box = base.node('aibox')! as BoxRecord;
    final kept = base.replaceNode(box.withBounds(const Bounds(60, 60, 400, 120)));
    final hash = a.service.store.codes().single.hash;
    await RecoveryStore(defaultRecoveryDirectory(File('${a.data.path}/binders.json'))).write(
      folder: pages.path,
      page: kept,
      baseText: committed,
      time: DateTime.now(),
      ai: RecoveryAiOrigin(code: codeId, hash: hash, box: 'aibox', mode: 'append'),
    );
    // The revoke synced in meanwhile.
    await syncedIn(a, (access) => access['revoked'] = [codeId]);
    await a.nb.flush();
    final revoked = file.readAsBytesSync();
    await a.nb.createPage(); // the page is closed when the replay runs
    await a.nb.flush();
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    await a.nb.recoverNowForTest();
    await a.nb.flush();
    expect(a.nb.heldAiWrites, hasLength(1), reason: 'the entry is held, not replayed');
    expect(file.readAsBytesSync(), revoked, reason: 'the withdrawn write is not published');
  });

  // Discovery 2026-12-22, R-4. Page [id] is closed and its file gets a recorded
  // version of the box; [entry] writes the version.
  Future<File> recordedOutside(_Machine a, String id, String Function(String node) entry) async {
    await a.nb.createPage();
    await a.nb.flush();
    final file = File('${pages.path}/$id.canvas');
    final page = readPage(file.readAsStringSync());
    final box = page.node('aibox')! as BoxRecord;
    file.writeAsStringSync(writePage(page.replaceNode(withRawRecords(box, '[${entry(box.toRaw().text)}]'))));
    await a.nb.checkFile(file.path);
    return file;
  }

  String twice(String node) => '{"node":$node,"at":1,"at":1}';

  test('a recorded version with a field twice: a code of the box neither reads nor writes, closed page and open; the alias state stays live', () async {
    final a = await machine('a');
    final id = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    Future<AiLinkResponse> read() =>
        a.nb.handleAiLink(AiLinkAccess(code: code, session: 's', app: 'Test', action: AiLinkAction.readBox, target: 'aibox'));
    expect((await a.write(code)).ok, isTrue);
    expect((await read()).ok, isTrue);
    final file = await recordedOutside(a, id, twice);
    final before = file.readAsStringSync();
    for (final open in [false, true]) {
      if (open) await a.nb.open(id);
      expect((await read() as AiLinkError).code, AiLinkCode.badCode, reason: 'read, open: $open');
      expect((await a.write(code) as AiLinkError).code, AiLinkCode.badCode, reason: 'write, open: $open');
    }
    await a.nb.flush();
    expect(file.readAsStringSync(), before);
    expect(await a.nb.aiCodeState(parseAiToken(code)!.id), AiAliasCodeState.live);
  });

  // Verification 2026-12-23, R-1.
  test('a three-way merge that records a version with a field twice in its own record: the code neither reads nor writes, closed page and open', () async {
    final a = await machine('a');
    final id = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code)).ok, isTrue);
    await a.nb.createPage();
    await a.nb.flush();
    final file = File('${pages.path}/$id.canvas');
    final base = readPage(file.readAsStringSync());
    final entry = twice(base.node('aibox')!.toRaw().text);
    file.writeAsStringSync(writePage(mergedOverRecord(base, 'aibox', '[$entry]')));
    await a.nb.checkFile(file.path);
    final before = file.readAsStringSync();
    for (final open in [false, true]) {
      if (open) await a.nb.open(id);
      final read = await a.nb.handleAiLink(AiLinkAccess(code: code, session: 's', app: 'Test', action: AiLinkAction.readBox, target: 'aibox'));
      expect(read, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.badCode), reason: 'read, open: $open');
      expect(await a.write(code), isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.badCode), reason: 'write, open: $open');
    }
    await a.nb.flush();
    expect(file.readAsStringSync(), before);
  });

  test('a recorded version of a newer format: a code of the box reads as before, and its write is refused, closed page and open (area 2 R-6)', () async {
    final a = await machine('a');
    final id = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code)).ok, isTrue);
    final file = await recordedOutside(a, id, (_) => newerRecord);
    final before = file.readAsStringSync();
    for (final open in [false, true]) {
      if (open) await a.nb.open(id);
      final read = await a.nb.handleAiLink(AiLinkAccess(code: code, session: 's', app: 'Test', action: AiLinkAction.readBox, target: 'aibox'));
      expect(read.ok, isTrue, reason: 'read, open: $open');
      expect((await a.write(code, content: 'again') as AiLinkError).code, AiLinkCode.conflict, reason: 'write, open: $open');
    }
    await a.nb.flush();
    expect(file.readAsStringSync(), before);
  });

  test('a recorded version with a field twice refuses an older build\'s unmarked entry: read, write, and a kept write at replay', () async {
    final (a, id, code, codeId) = await crashedAt('afterCommit');
    final file = await recordedOutside(a, id, twice);
    final before = file.readAsStringSync();
    expect((await a.write(code, content: 'x') as AiLinkError).code, AiLinkCode.badCode);
    expect(await a.nb.aiLegacyCodeRefusal(a.service.store.codes().single), AiLinkCode.badCode);
    final base = readPage(before);
    final box = base.node('aibox')! as BoxRecord;
    await RecoveryStore(defaultRecoveryDirectory(File('${a.data.path}/binders.json'))).write(
      folder: pages.path,
      page: base.replaceNode(box.withBounds(const Bounds(60, 60, 400, 120))),
      baseText: before,
      time: DateTime.now(),
      ai: RecoveryAiOrigin(code: codeId, hash: a.service.store.codes().single.hash, box: 'aibox', mode: 'append'),
    );
    await a.nb.recoverNowForTest();
    await a.nb.flush();
    expect(a.nb.heldAiWrites, hasLength(1));
    expect(file.readAsStringSync(), before);
  });

  test('after a crash past the commit, a lower Writer permission synced in refuses the unmarked entry', () async {
    final (a, id, code, _) = await crashedAt('afterCommit');
    await syncedIn(a, (access) => access['writerPermission'] = AiWriterPermission.append.wire);
    final before = File('${pages.path}/$id.canvas').readAsStringSync();
    final r = await a.write(code, mode: AiLinkMode.replace, content: 'x');
    expect(r.ok, isFalse);
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), before);
    expect((await a.write(code, mode: AiLinkMode.append, content: 'y')).ok, isTrue);
  });

  test('after a crash past the commit, ask-before synced in asks before a write of the unmarked entry (3j)', () async {
    final (a, _, code, _) = await crashedAt('afterCommit');
    expect(a.service.store.askBeforeWrite('aibox'), isFalse, reason: 'the local entry does not ask');
    await syncedIn(a, (access) => access['askBeforeWrite'] = true);
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    final r = await a.write(code, mode: AiLinkMode.replace, content: 'x');
    expect(a.asked, hasLength(1), reason: 'the record asks, so the write was put to the user: $r');
  });

  test('a page that fails to load is not a "no objection" for an unmarked entry (3j)', () async {
    final (a, id, _, _) = await crashedAt('afterCommit', role: AiCodeRole.reader);
    final entry = a.service.store.codes().single;
    expect(await a.nb.aiLegacyCodeRefusal(entry), isNull, reason: 'listed and holding');
    await a.nb.createPage(); // [id] is no longer the open page
    await a.nb.flush();
    File('${pages.path}/$id.canvas').writeAsStringSync('not a page');
    expect(await a.nb.aiLegacyCodeRefusal(entry), AiLinkCode.busy);
  });

  test('a template saved from the page carries no codes', () async {
    final a = await machine('a');
    final id = await withBox(a);
    await a.service.connect('aibox', role: AiCodeRole.writer, label: 'W');
    final t = await a.nb.savePageAsTemplate(id, name: 'T');
    final page = t.page;
    final box = page.node('aibox')! as BoxRecord;
    final s = BoxSettings.read(_codec.boxSettings(_codec.decode(box.data!.decode(), 1)));
    expect(s?.access?.codes ?? const [], isEmpty);
  });
}

Future<void> until(bool Function() done, {Duration timeout = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
