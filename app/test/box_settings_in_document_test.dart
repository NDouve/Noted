// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show BuildContext, SizedBox, Widget;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart' show AiLinkTimings;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_note/noted_box_note.dart' show NoteModule;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;

import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';

// Box codes and Writer settings in the AI box's own record (0239; design
// 2026-11-09-settings-in-document, revision 2): issuing, revoking and changing
// a setting commit to the box outside undo; approval stays per machine; codes
// an older build kept locally move into the box on open.

const _codec = AiCodec();

// The AI box's codec, counting its decodes (AiCodec is final).
class _CountingAiCodec extends BoxCodec<AiBoxData> {
  _CountingAiCodec(this.onDecode);

  static const AiCodec _inner = AiCodec();
  final void Function() onDecode;

  @override
  String get typeId => _inner.typeId;
  @override
  int get dataVersion => _inner.dataVersion;
  @override
  BoxApiVersion get apiVersion => _inner.apiVersion;
  @override
  BoxSizing get sizing => _inner.sizing;
  @override
  AiBoxData create() => _inner.create();
  @override
  AiBoxData decode(Object? json, int storedVersion) {
    onDecode();
    return _inner.decode(json, storedVersion);
  }

  @override
  Object? encode(AiBoxData data) => _inner.encode(data);
  @override
  String snapshotText(AiBoxData data) => _inner.snapshotText(data);
  @override
  AiExposure aiExposure(AiBoxData data) => _inner.aiExposure(data);
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(AiBoxData data) => _inner.boxSettings(data);
  @override
  AiBoxData? withBoxSettings(AiBoxData data, Object? settings) => _inner.withBoxSettings(data, settings);
  @override
  AiBoxData? aiWrite(AiBoxData data, AiWrite write) => _inner.aiWrite(data, write);
  @override
  MergeResult<AiBoxData> merge(AiBoxData base, AiBoxData mine, AiBoxData theirs) => _inner.merge(base, mine, theirs);
}

class _CountingAiModule extends BoxModule<AiBoxData> {
  _CountingAiModule(this.codec);

  @override
  final BoxCodec<AiBoxData> codec;
  @override
  Widget buildEditor(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
}

// A page store whose next read (a load or a text read) waits for [hold].
class _HoldStore extends PageStore {
  _HoldStore(super.directory);

  Completer<void>? hold;

  Future<void> _gate() async {
    final h = hold;
    if (h == null) return;
    hold = null;
    await h.future;
  }

  @override
  Future<NotedPage> load(String pageId) async {
    await _gate();
    return super.load(pageId);
  }

  @override
  Future<String> readText(String pageId) async {
    await _gate();
    return super.readText(pageId);
  }
}

class _Machine {
  _Machine(this.data, this.pages, {this.countDecodes = false, this.store, this.timings = const AiLinkTimings()});

  final Directory data;
  final Directory pages;
  final PageStore? store;
  final AiLinkTimings timings;

  /// With [countDecodes], the AI box's codec counts its decodes in [decodes].
  final bool countDecodes;
  int decodes = 0;
  late final AiAccessService service = AiAccessService(dataFolder: data);
  late final Notebook nb = Notebook(
    store ?? PageStore(pages),
    countDecodes
        ? (ModuleRegistry()
            ..register(const NoteModule(), alwaysOn: true, isDefault: true)
            ..register(_CountingAiModule(_CountingAiCodec(() => decodes++))))
        : buildModules(aiAccess: service),
    saveDelay: Duration.zero,
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
    aiTimings: timings,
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

  Future<_Machine> machine(String name, {bool allow = true, bool count = false}) async {
    final m = _Machine(await Directory('${root.path}/$name').create(), pages, countDecodes: count);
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
    // no-fixed-wait: a negative check, the code still has not moved.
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
  Future<(_Machine, String, String, String)> crashedAt(String step, {AiCodeRole role = AiCodeRole.writer, bool count = false}) async {
    final a = await machine('crash_$step', count: count);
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

  // 0264, rule 4: Ask is read on the record being judged. A document code's
  // box turns Ask on after the authority decided: busy, no row, nothing written;
  // the retry is asked.
  for (final conditional in [true, false]) {
    test('a document code: Ask turned on in the box after the authority decided (${conditional ? 'with' : 'without'} expect_revision): busy, nothing written, the retry is asked', () async {
      final a = await machine('a');
      final id = await withBox(a);
      final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
      expect((await a.write(code, content: 'warm up')).ok, isTrue, reason: 'the connection is approved once');
      a.asked.clear();
      await a.nb.flush();
      final file = File('${pages.path}/$id.canvas');
      final box = readPage(file.readAsStringSync()).node('aibox')! as BoxRecord;
      final read = boxContentRevision(box.data!.decode());
      a.nb.aiLookupHook = (_) async {
        a.nb.aiLookupHook = null;
        await syncedIn(a, (access) => access['askBeforeWrite'] = true);
      };
      Future<AiLinkResponse> send() => a.nb.handleAiLink(
        AiLinkWriteBox(
          code: code,
          session: 's',
          app: 'Test',
          box: 'aibox',
          mode: AiLinkMode.append,
          content: 'hello',
          expectRevision: conditional ? read : null,
        ),
      );
      final r = await send();
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(r.message, aiAskChangedText);
      expect(a.asked, isEmpty);
      final r2 = await send();
      expect(a.asked, hasLength(1), reason: 'the retry is asked: $r2');
    });
  }

  // Test 1d: the same with an older build's code, listed in the box's settings
  // and not yet marked moved: the box's Ask is read on the judged record.
  test('an older build\'s code: Ask turned on in the box after the authority decided: busy, nothing written, the retry is asked', () async {
    final (a, id, code, _) = await crashedAt('afterCommit');
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    final file = File('${pages.path}/$id.canvas');
    final read = boxContentRevision((readPage(file.readAsStringSync()).node('aibox')! as BoxRecord).data!.decode());
    a.asked.clear();
    a.nb.aiLookupHook = (_) async {
      a.nb.aiLookupHook = null;
      await syncedIn(a, (access) => access['askBeforeWrite'] = true);
    };
    Future<AiLinkResponse> send() => a.nb.handleAiLink(
      AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: 'hello', expectRevision: read),
    );
    final r = await send();
    expect(r, isA<AiLinkError>());
    expect((r as AiLinkError).code, AiLinkCode.busy);
    expect(r.message, aiAskChangedText);
    expect(a.asked.where((m) => !m.contains('Allow?') || m.contains('before')), isEmpty);
    expect(file.readAsStringSync(), isNot(contains('hello')));
  });

  // Codex 2026-12-17 R-3: the page's saved parentId puts it under a parent that
  // disallows AI boxes, the page tree has not heard of it: the persisted Ask
  // lookup applies the saved ancestry before it decodes the box's settings, so a
  // disallowed AI box is never decoded.
  test('a document code on a page the saved parent disallows AI boxes under: refused as a code that is not valid, and the box is never decoded', () async {
    final a = await machine('a', count: true);
    final id = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code, content: 'warm up')).ok, isTrue);
    await a.nb.flush();
    final parent = await a.nb.createPage(); // the page `id` is closed now
    await a.nb.setBoxType(parent, aiBoxTypeId, false);
    await a.nb.flush();
    final file = File('${pages.path}/$id.canvas');
    final disk = readPage(file.readAsStringSync());
    final read = boxContentRevision((disk.node('aibox')! as BoxRecord).data!.decode());
    file.writeAsStringSync(writePage(disk.withMeta(disk.meta.withParent(parent))));
    final bytes = file.readAsBytesSync();
    a.decodes = 0;
    final r = await a.nb.handleAiLink(
      AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: ' more', expectRevision: read),
    );
    expect(r, isA<AiLinkError>());
    expect((r as AiLinkError).code, AiLinkCode.badCode, reason: r.message);
    expect(a.decodes, 0, reason: 'the disallowed AI box was decoded');
    expect(file.readAsBytesSync(), bytes);
  });

  // The same for an older build's code listed in the box's settings and not yet
  // marked moved: the persisted older-build Ask lookup applies the saved ancestry
  // before it decodes the box's settings.
  test('an older build\'s code on a page the saved parent disallows AI boxes under: refused, and the box is never decoded', () async {
    final (a, id, code, _) = await crashedAt('afterCommit', count: true);
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    final parent = await a.nb.createPage(); // the page `id` is closed now
    await a.nb.setBoxType(parent, aiBoxTypeId, false);
    await a.nb.flush();
    final file = File('${pages.path}/$id.canvas');
    final disk = readPage(file.readAsStringSync());
    final read = boxContentRevision((disk.node('aibox')! as BoxRecord).data!.decode());
    file.writeAsStringSync(writePage(disk.withMeta(disk.meta.withParent(parent))));
    final bytes = file.readAsBytesSync();
    a.decodes = 0;
    final r = await a.nb.handleAiLink(
      AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: ' more', expectRevision: read),
    );
    expect(r, isA<AiLinkError>());
    expect((r as AiLinkError).code, AiLinkCode.notWritable, reason: r.message);
    expect(a.decodes, 0, reason: 'the disallowed AI box was decoded');
    expect(file.readAsBytesSync(), bytes);
  });

  // Codex 2026-12-17 R-4: the search for a code (no page hint on this machine)
  // meets another page's AI box first, whose saved parent can't be read now. That
  // page's box is never decoded, and the search goes on to the page that holds
  // the code.
  test('a code is found past an unrelated page whose saved parent can not be read: the conditional write lands', () async {
    final a = await machine('a');
    final unrelated = a.nb.currentId!;
    a.nb.current!.insertBox(_aiBox(id: 'other'));
    await a.nb.flush();
    final parent = await a.nb.createPage();
    await a.nb.flush();
    final u = File('${pages.path}/$unrelated.canvas');
    final disk = readPage(u.readAsStringSync());
    u.writeAsStringSync(writePage(disk.withMeta(disk.meta.withParent(parent))));
    // A second computer: no local row, so no hint where the code is. The page
    // that holds it arrives last, so the search meets the unrelated one first.
    final b = await machine('b');
    final target = await a.nb.createPage();
    a.nb.current!.insertBox(_aiBox());
    await a.nb.flush();
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    await a.nb.flush();
    await b.nb.checkFile('${pages.path}${Platform.pathSeparator}$target.canvas');
    final read = boxContentRevision((readPage(File('${pages.path}/$target.canvas').readAsStringSync()).node('aibox')! as BoxRecord).data!.decode());
    final path = '${pages.path}${Platform.pathSeparator}$parent.canvas';
    debugMarkDataless(path);
    addTearDown(() => debugUnmarkDataless(path));
    final r = await b.nb.handleAiLink(
      AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: ' found', expectRevision: read),
    );
    expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
    expect(' found'.allMatches((readPage(File('${pages.path}/$target.canvas').readAsStringSync()).node('aibox')! as BoxRecord).snapshotText), hasLength(1));
  });

  // A page above a page with AI boxes is damaged for good. A code whose id those
  // boxes don't have in their text is known not to be there; one they have may
  // be there, and the refusal says that trying again doesn't help.
  for (final named in [false, true]) {
    test('a conditional write with a code no readable page grants, under a damaged page above: ${named ? 'its id is in the box\'s text: refused, and told that trying again does not help' : 'bad_code'}', () async {
      final a = await machine('a', count: true);
      final id = await withBox(a);
      final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
      await a.nb.flush();
      final parent = await a.nb.createPage();
      await a.nb.createPage();
      final file = File('${pages.path}/$id.canvas');
      final disk = readPage(file.readAsStringSync());
      final read = boxContentRevision((disk.node('aibox')! as BoxRecord).data!.decode());
      file.writeAsStringSync(writePage(disk.withMeta(disk.meta.withParent(parent))));
      File('${pages.path}/$parent.canvas').writeAsStringSync('{"nodes": [');
      // A second computer has no local row, so no hint where the code is.
      final b = await machine('b', count: true);
      final sent = named ? code : code.replaceFirst(parseAiToken(code)!.id, '0123456789abcdef');
      expect(parseAiToken(sent), isNotNull);
      b.decodes = 0;
      final r = await b.nb.handleAiLink(
        AiLinkWriteBox(code: sent, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: ' x', expectRevision: read),
      );
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, named ? AiLinkCode.busy : AiLinkCode.badCode, reason: r.message);
      if (named) expect(r.message, aiPageAboveUnreadableText);
      expect(r.message, isNot(contains(parent)));
      expect(b.decodes, 0, reason: 'a box under an unreadable page is not decoded');
    });
  }

  // An older build's code its box's settings list, not yet marked moved, and Ask
  // on in the box: whether to ask is read on the page that holds the box now,
  // whatever page the machine's row names.
  for (final conditional in [true, false]) {
    for (final kind in ['the box moved to another page', 'the row names no page']) {
      test('an older build\'s code, Ask on in the box, $kind (${conditional ? 'with' : 'without'} expect_revision): asked once, then written', () async {
        final (a, id, code, _) = await crashedAt('afterCommit');
        await syncedIn(a, (access) => access['askBeforeWrite'] = true);
        var at = id;
        if (kind.startsWith('the box')) {
          final settings = a.settings(id);
          at = await a.nb.createPage();
          a.nb.current!.insertBox(_aiBox(settings: jsonDecode(jsonEncode(settings).replaceAll(id, at))));
          await a.nb.flush();
          final old = File('${pages.path}/$id.canvas');
          old.writeAsStringSync(writePage(readPage(old.readAsStringSync()).removeNode('aibox')));
          await a.nb.checkFile(old.path);
        } else {
          final store = File('${a.data.path}/$aiAccessFileName');
          final doc = jsonDecode(store.readAsStringSync()) as Map;
          ((doc['codes'] as List).single as Map)['target'].remove('page');
          store.writeAsStringSync(jsonEncode(doc));
          expect(a.service.store.codes().single.target.page, isNull);
        }
        expect(isMovedToDocument(a.service.store.codes().single), isFalse);
        BoxRecord saved() => readPage(File('${pages.path}/$at.canvas').readAsStringSync()).node('aibox')! as BoxRecord;
        a.asked.clear();
        final r = await a.nb.handleAiLink(
          AiLinkWriteBox(
            code: code,
            session: 's',
            app: 'Test',
            box: 'aibox',
            mode: AiLinkMode.append,
            content: 'hello',
            expectRevision: conditional ? boxContentRevision(saved().data!.decode()) : null,
          ),
        );
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        expect(a.asked, hasLength(1));
        expect('hello'.allMatches(saved().snapshotText), hasLength(1));
      });
    }
  }

  // Codex 2026-12-17 R-3: a conditional write's saved-page verification of its
  // code is slow; an unconditional write with the same code arrives meanwhile.
  // The earlier write takes its place in line first, so it is not stale.
  test('a conditional write whose saved-page verification is slow is applied before the later write with the same code', () async {
    final store = _HoldStore(pages);
    final a = _Machine(await Directory('${root.path}/a').create(), pages, store: store);
    machines.add(a);
    await a.start();
    final id = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code, content: 'warm up')).ok, isTrue, reason: 'the connection is approved once');
    await a.nb.flush();
    final file = File('${pages.path}/$id.canvas');
    final read = boxContentRevision((readPage(file.readAsStringSync()).node('aibox')! as BoxRecord).data!.decode());
    final hold = Completer<void>();
    store.hold = hold;
    final first = a.nb.handleAiLink(
      AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: ' first', expectRevision: read),
    );
    await realIoUntil(() => store.hold == null, 'the verification to read the saved page');
    expect(store.hold, isNull, reason: 'the verification is reading the saved page');
    final second = a.write(code, content: ' second');
    // no-fixed-wait: the second write takes its place in line unseen; the test fails if it were first
    await Future<void>.delayed(const Duration(milliseconds: 50));
    hold.complete();
    final r1 = await first;
    final r2 = await second;
    expect(r1.ok, isTrue, reason: r1 is AiLinkError ? r1.message : '');
    expect(r2.ok, isTrue, reason: r2 is AiLinkError ? r2.message : '');
    final text = (readPage(file.readAsStringSync()).node('aibox')! as BoxRecord).snapshotText;
    expect(text.indexOf(' first'), greaterThanOrEqualTo(0), reason: text);
    expect(text.indexOf(' first'), lessThan(text.indexOf(' second')), reason: text);
  });

  // Codex 2026-12-29 R-2: every write has its place from its arrival on, before
  // its code is looked up, whether it names a revision or not.
  group('a write takes its place in line on arrival:', () {
    late _HoldStore store;
    late _Machine a;
    late String id;
    late String code;

    AiLinkWriteBox append(String code, String content, {String? on}) =>
        AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: content, expectRevision: on);
    BoxRecord saved() => readPage(File('${pages.path}/$id.canvas').readAsStringSync()).node('aibox')! as BoxRecord;
    String revision() => boxContentRevision(saved().data!.decode());
    AiLinkCode? codeOf(AiLinkResponse r) => r is AiLinkError ? r.code : null;
    List<String?> written() => [for (final m in RegExp(' (first|second)').allMatches(saved().snapshotText)) m[1]];

    // A box whose Writer code [code] was allowed once, its page open or closed.
    Future<void> ready({bool open = false, AiLinkTimings timings = const AiLinkTimings()}) async {
      store = _HoldStore(pages);
      a = _Machine(await Directory('${root.path}/a').create(), pages, store: store, timings: timings);
      machines.add(a);
      await a.start();
      id = await withBox(a);
      code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
      expect((await a.write(code, content: 'warm up')).ok, isTrue, reason: 'allowed once');
      if (!open) await a.nb.createPage();
      await a.nb.flush();
    }

    // A second live Writer code of the box, as a merge of two computers leaves.
    Future<String> secondCode() async {
      final t = newAiToken();
      await syncedIn(a, (access) {
        final codes = (access['codes']! as List).cast<Map<Object?, Object?>>();
        access['codes'] = [...codes, {...codes.first, 'id': t.id, 'hash': t.hash, 'label': 'Second'}];
      });
      return t.token;
    }

    // The next lookup that reads a saved page waits for the result.
    Future<Completer<void>> held(void Function() send) async {
      final hold = Completer<void>();
      store.hold = hold;
      send();
      await realIoUntil(() => store.hold == null, 'the lookup to read the saved page');
      return hold;
    }

    // no-fixed-wait: what a write that may not go ahead does is not seen; the test fails if it did
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

    for (final open in [true, false]) {
      for (final conditional in [true, false]) {
        test('${open ? 'open' : 'closed'} page, ${conditional ? 'a conditional write, then one without a revision' : 'a write without a revision, then a conditional one'}', () async {
          await ready(open: open);
          final on = revision();
          late Future<AiLinkResponse> first;
          void send() => first = a.nb.handleAiLink(append(code, ' first', on: conditional ? on : null));
          // On the open page a write without a revision reads no saved page.
          Completer<void>? hold;
          if (open && !conditional) {
            send();
          } else {
            hold = await held(send);
          }
          final second = a.nb.handleAiLink(append(code, ' second', on: conditional ? null : on));
          await settle();
          hold?.complete();
          expect(codeOf(await first), isNull);
          expect(codeOf(await second), conditional ? isNull : AiLinkCode.stale, reason: 'judged after the first');
          await a.nb.flush();
          expect(written(), ['first', if (conditional) 'second']);
        });
      }
    }

    test('one whose code is refused gives it back', () async {
      await ready();
      late Future<AiLinkResponse> first;
      final hold = await held(() => first = a.nb.handleAiLink(append(newAiToken().token, ' first')));
      final second = a.nb.handleAiLink(append(code, ' second'));
      await settle();
      hold.complete();
      expect(codeOf(await first), AiLinkCode.badCode);
      expect(codeOf(await second.timeout(const Duration(seconds: 20))), isNull);
    });

    test('one whose client has gone gives it back', () async {
      await ready();
      var connected = true;
      late Future<AiLinkResponse> first;
      final hold = await held(() => first = a.nb.handleAiLink(append(code, ' first'), () => connected));
      final second = a.nb.handleAiLink(append(code, ' second'));
      connected = false;
      hold.complete();
      expect(codeOf(await first), AiLinkCode.busy);
      expect(codeOf(await second.timeout(const Duration(seconds: 20))), isNull);
      expect(written(), ['second']);
    });

    test('one whose lookup never ends answers busy at its deadline and gives it back', () async {
      await ready(timings: const AiLinkTimings(deadline: Duration(seconds: 3)));
      late Future<AiLinkResponse> first;
      final hold = await held(() => first = a.nb.handleAiLink(append(code, ' first')));
      expect(codeOf(await first.timeout(const Duration(seconds: 20))), AiLinkCode.busy);
      expect(codeOf(await a.nb.handleAiLink(append(code, ' second'))), isNull);
      hold.complete();
      await settle();
      await a.nb.flush();
      expect(written(), ['second']);
    });

    for (final conditional in [true, false]) {
      for (final what in ['a code not allowed yet', 'settings loosened on another computer']) {
        test('a question about $what holds no other write (${conditional ? 'with' : 'without'} a revision)', () async {
          await ready(open: true);
          final other = await secondCode();
          final String asking;
          if (what.startsWith('settings')) {
            // [other] is allowed under the settings as they are after.
            await syncedIn(a, (access) => access['writerPermission'] = AiWriterPermission.full.wire);
            expect((await a.write(other, content: ' other')).ok, isTrue);
            asking = code;
          } else {
            asking = other;
          }
          await a.nb.flush();
          final behind = asking == code ? other : code;
          final gate = Completer<bool>();
          a.asked.clear();
          a.nb.aiApprover = (r) {
            a.asked.add(r.message);
            return gate.future;
          };
          final first = a.nb.handleAiLink(append(asking, ' first', on: conditional ? revision() : null));
          await realIoUntil(() => a.asked.isNotEmpty, 'the question');
          expect(codeOf(await a.nb.handleAiLink(append(behind, ' second')).timeout(const Duration(seconds: 20))), isNull);
          expect(gate.isCompleted, isFalse);
          gate.complete(true);
          expect(codeOf(await first), conditional ? AiLinkCode.stale : isNull);
          expect(a.asked, hasLength(1));
          await a.nb.flush();
          expect(written(), ['second', if (!conditional) 'first']);
        });
      }
    }

    // Codex 2026-12-29 R-10: the places given on Allow follow the arrival, not
    // the order the lookups ended in.
    group('on Allow the order is the arrival,', () {
      late Completer<bool> gate;
      late String asking;

      // The page open, a code the user is asked about, and a question that waits.
      Future<void> questioned(String what, {AiLinkTimings timings = const AiLinkTimings()}) async {
        await ready(open: true, timings: timings);
        if (what.startsWith('settings')) {
          await syncedIn(a, (access) => access['writerPermission'] = AiWriterPermission.full.wire);
          asking = code;
        } else {
          asking = await secondCode();
        }
        await a.nb.flush();
        a.asked.clear();
        gate = Completer<bool>();
        a.nb.aiApprover = (r) {
          a.asked.add(r.preview ?? r.message);
          return gate.future;
        };
      }

      Future<void> untilAsked() => realIoUntil(() => a.asked.isNotEmpty, 'the question');

      for (final what in ['a code not allowed yet', 'settings loosened on another computer']) {
        test('$what: the first write is still looked up when the second opens the question', () async {
          await questioned(what);
          late Future<AiLinkResponse> first;
          final on = revision();
          final hold = await held(() => first = a.nb.handleAiLink(append(asking, ' first', on: on)));
          final second = a.nb.handleAiLink(append(asking, ' second'));
          await untilAsked();
          hold.complete();
          await settle();
          gate.complete(true);
          expect(codeOf(await first), isNull);
          expect(codeOf(await second), isNull);
          expect(a.asked, hasLength(1));
          await a.nb.flush();
          expect(written(), ['first', 'second']);
        });

        test('$what: the second write is still looked up on Allow', () async {
          await questioned(what);
          final first = a.nb.handleAiLink(append(asking, ' first'));
          await untilAsked();
          late Future<AiLinkResponse> second;
          final on = revision();
          final hold = await held(() => second = a.nb.handleAiLink(append(asking, ' second', on: on)));
          gate.complete(true);
          await settle();
          hold.complete();
          expect(codeOf(await first), isNull);
          expect(codeOf(await second), AiLinkCode.stale, reason: 'judged after the first');
          expect(a.asked, hasLength(1));
          await a.nb.flush();
          expect(written(), ['first']);
        });

        test('$what: the first write is looked up before the Allow is recorded', () async {
          await questioned(what);
          late Future<AiLinkResponse> first;
          final on = revision();
          final hold = await held(() => first = a.nb.handleAiLink(append(asking, ' first', on: on)));
          final second = a.nb.handleAiLink(append(asking, ' second', on: on));
          await untilAsked();
          final recording = await held(() => gate.complete(true));
          hold.complete();
          await settle();
          expect(a.asked, hasLength(1), reason: 'no second question');
          recording.complete();
          expect(codeOf(await first), isNull);
          expect(codeOf(await second), AiLinkCode.stale, reason: 'judged after the first');
          expect(a.asked, hasLength(1));
          await a.nb.flush();
          expect(written(), ['first']);
        });

        test('$what: a second question, after one nobody answered', () async {
          await questioned(what, timings: const AiLinkTimings(approval: Duration(seconds: 1)));
          expect(codeOf(await a.nb.handleAiLink(append(asking, ' none'))), AiLinkCode.timeout);
          a.asked.clear();
          late Future<AiLinkResponse> first;
          final on = revision();
          final hold = await held(() => first = a.nb.handleAiLink(append(asking, ' first', on: on)));
          final second = a.nb.handleAiLink(append(asking, ' second'));
          await untilAsked();
          hold.complete();
          await settle();
          gate.complete(true);
          expect(codeOf(await first), isNull);
          expect(codeOf(await second), isNull);
          expect(a.asked, hasLength(1));
          await a.nb.flush();
          expect(written(), ['first', 'second']);
        });
      }

      // Codex 2026-12-29 R-13: the asked code's first write was still looked up on Allow and
      // keeps its place, so the allowed code's write, put in its place before the Allow, is
      // judged after it. Under 0195 it would go first. Nothing is lost: it answers stale.
      test('known limit (R-13): an allowed code\'s write is overtaken, answers stale, and lands once when sent again', () async {
        await questioned('a code not allowed yet');
        final on = revision();
        late Future<AiLinkResponse> first;
        final hold = await held(() => first = a.nb.handleAiLink(append(asking, ' first', on: on)));
        final second = a.nb.handleAiLink(append(asking, ' second'));
        await untilAsked();
        final other = a.nb.handleAiLink(append(code, ' other', on: on));
        gate.complete(true);
        await settle();
        hold.complete();
        expect(codeOf(await first), isNull);
        expect(codeOf(await second), isNull);
        expect(codeOf(await other), AiLinkCode.stale);
        expect(a.asked, hasLength(1));
        await a.nb.flush();
        expect(written(), ['first', 'second']);
        expect(saved().snapshotText, isNot(contains('other')));
        final again = revision();
        expect(again, isNot(on));
        expect(codeOf(await a.nb.handleAiLink(append(code, ' other', on: again))), isNull);
        await a.nb.flush();
        expect(written(), ['first', 'second']);
        expect(' other'.allMatches(saved().snapshotText), hasLength(1));
      });

      test('a write that arrives as the question is answered is asked no second time', () async {
        await questioned('a code not allowed yet');
        for (var hops = 0; hops < 60; hops++) {
          asking = await secondCode();
          await a.nb.flush();
          gate = Completer<bool>();
          a.asked.clear();
          final first = a.nb.handleAiLink(append(asking, ' first'));
          await untilAsked();
          gate.complete(true);
          for (var i = 0; i < hops; i++) {
            await Future<void>.value();
          }
          final second = a.nb.handleAiLink(append(asking, ' second'));
          expect(codeOf(await first), isNull, reason: '$hops hops');
          expect(codeOf(await second), isNull, reason: '$hops hops');
          expect(a.asked, hasLength(1), reason: '$hops hops');
        }
        await a.nb.flush();
        expect(written(), [for (var i = 0; i < 60; i++) ...['first', 'second']]);
      });

      test('Ask before each write: the questions come in the order of arrival', () async {
        await ready(open: true);
        await syncedIn(a, (access) => access['askBeforeWrite'] = true);
        await a.nb.flush();
        a.asked.clear();
        a.nb.aiApprover = (r) async {
          a.asked.add(r.preview ?? r.message);
          return true;
        };
        late Future<AiLinkResponse> first;
        final on = revision();
        final hold = await held(() => first = a.nb.handleAiLink(append(code, ' first', on: on)));
        final second = a.nb.handleAiLink(append(code, ' second'));
        await settle();
        expect(a.asked, isEmpty, reason: 'the second waits for the first');
        hold.complete();
        expect(codeOf(await first), isNull);
        expect(codeOf(await second), isNull);
        expect(a.asked, ['Add: first', 'Add: second']);
        await a.nb.flush();
        expect(written(), ['first', 'second']);
      });
    });
  });

  // Test 1a: the saved file says Ask and the screen does not (another computer
  // set it; the app has not taken it in): the first conditional request is asked.
  for (final allow in [true, false]) {
    test('Ask in the saved file, not on the screen: the conditional write is asked first (${allow ? 'yes: lands once' : 'no: refused, nothing written'})', () async {
      final a = await machine('a');
      final id = await withBox(a);
      final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
      expect((await a.write(code, content: 'warm up')).ok, isTrue, reason: 'the connection is approved once');
      await a.nb.flush();
      final file = File('${pages.path}/$id.canvas');
      // The file as another computer saved it: Ask on in the box's settings.
      final disk = readPage(file.readAsStringSync());
      final box = disk.node('aibox')! as BoxRecord;
      final data = _codec.decode(box.data!.decode(), 1);
      final next = _codec.withBoxSettings(
        data,
        boxSettingsWith(_codec.boxSettings(data), (s) => (s['access']! as Map)['askBeforeWrite'] = true),
      )!;
      file.writeAsStringSync(
        writePage(disk.replaceNode(box.withContent(data: RawJson.encode(_codec.encode(next)), dataVersion: _codec.dataVersion, snapshotText: box.snapshotText, newRev: 'sync-ask'))),
      );
      final read = boxContentRevision((readPage(file.readAsStringSync()).node('aibox')! as BoxRecord).data!.decode());
      a.asked.clear();
      a.nb.aiApprover = (r) async {
        a.asked.add(r.message);
        return allow;
      };
      final r = await a.nb.handleAiLink(
        AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: AiLinkMode.append, content: ' once', expectRevision: read),
      );
      expect(a.asked, hasLength(1), reason: 'the saved record asks, so the write was put to the user: $r');
      await a.nb.flush();
      final text = file.readAsStringSync();
      if (allow) {
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        expect(' once'.allMatches((readPage(text).node('aibox')! as BoxRecord).snapshotText), hasLength(1));
      } else {
        expect(r.ok, isFalse);
        expect(text, isNot(contains(' once')));
      }
    });
  }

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
