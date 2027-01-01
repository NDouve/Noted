// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/inbox_view.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_core/noted_core.dart';

import 'support/marked_file.dart';
import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';
import 'support/user_move.dart';

// The steward in Binder settings, review round of run 2026-12-08-02 task 4:
// Keep this one against a source that changes (Codex R-1), the controls after
// a saved change (R-2), disallowed types never decoded (R-3), a binder file
// replaced during a write (R-4), the Delete… confirmation, the retire after
// Undo, a stale binder in memory, the bounded settle, and the missing cases.

// Maps [folder] to a free drive letter, as `subst` does, without starting a
// program. Gives the drive's root and what takes the mapping away again.
(String, void Function()) _substDrive(String folder) {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final drives = k32.lookupFunction<Uint32 Function(), int Function()>('GetLogicalDrives');
  final define = k32.lookupFunction<
    Int32 Function(Uint32, Pointer<Uint16>, Pointer<Uint16>),
    int Function(int, Pointer<Uint16>, Pointer<Uint16>)
  >('DefineDosDeviceW');
  final alloc = k32.lookupFunction<Pointer<Uint16> Function(Uint32, IntPtr), Pointer<Uint16> Function(int, int)>('LocalAlloc');
  final free = k32.lookupFunction<IntPtr Function(Pointer<Uint16>), int Function(Pointer<Uint16>)>('LocalFree');
  bool call(int flags, String name, String target) {
    final a = alloc(0x40, (name.length + 1) * 2);
    final b = alloc(0x40, (target.length + 1) * 2);
    a.asTypedList(name.length).setAll(0, name.codeUnits);
    b.asTypedList(target.length).setAll(0, target.codeUnits);
    try {
      return define(flags, a, b) != 0;
    } finally {
      free(a);
      free(b);
    }
  }

  final used = drives();
  var i = 25;
  while (i > 2 && used & (1 << i) != 0) {
    i--;
  }
  final name = '${String.fromCharCode(65 + i)}:';
  final target = folder.replaceAll('/', r'\');
  expect(used & (1 << i), 0, reason: 'a free drive letter');
  expect(call(0, name, target), isTrue, reason: 'mapped');
  // Remove exactly this definition.
  return ('$name\\', () => expect(call(2 | 4, name, target), isTrue, reason: 'unmapped'));
}

/// A store that tells [onRead] of each page text about to be read for a write to
/// a closed page.
class _ReadStore extends PageStore {
  _ReadStore(super.directory, this.onRead);

  final void Function(String pageId) onRead;

  @override
  Future<String> readText(String pageId) {
    if ('${StackTrace.current}'.contains('_updateClosedPageNow')) onRead(pageId);
    return super.readText(pageId);
  }
}

void main() {
  void Function(String pageId)? onRead;
  late Directory root;
  void Function()? unmap;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String home;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_review');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      storeFactory: (d) => _ReadStore(d, (id) => onRead?.call(id)),
    );
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    home = await nb.createPage(binderPath: binderPath);
    await nb.open(home);
  });
  tearDown(() async {
    onRead = null;
    NotebookSteward.fileStepHookForTest = null;
    NotebookSteward.mirrorRefusedForTest = null;
    NotebookSteward.filesListedHookForTest = null;
    nb.syncHook = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    unmap?.call();
    unmap = null;
    await deleteTestFolder(root);
  });

  File binderFile() => File('$binderPath${Platform.pathSeparator}$binderFileName');
  Binder savedBinder() => Binder.parse(binderFile().readAsStringSync());
  File pageFile(String id) => File('$binderPath/$id.canvas');
  NotedPage disk(String id) => readPage(pageFile(id).readAsStringSync());

  String? boxOf(String typeId) {
    for (final n in nb.current!.page.nodes) {
      if (n is BoxRecord && n.typeId == typeId) return n.id;
    }
    return null;
  }

  Future<AiLinkResponse> tool(String code, String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  // A steward box as an older build left it, with one live code; its token.
  Future<(String box, String token)> olderBox() async {
    await nb.insertSteward();
    final box = boxOf(stewardBoxTypeId)!;
    final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
    final t = newAiToken();
    final d = StewardBoxData.empty()
        .withCode(
          StewardCode.entry(
            id: t.id,
            label: 'Old',
            hash: t.hash,
            created: DateTime.utc(2026, 12, 8),
            binder: savedBinder().id,
            box: box,
          ),
        )
        .withClosedWrites(true);
    nb.current!.replaceBoxData({box: codec.decode(d.json, stewardBoxVersion)});
    await nb.flush();
    return (box, t.token);
  }

  StewardBoxData boxData(String pageId, String boxId) =>
      StewardBoxData.decode((disk(pageId).node(boxId)! as BoxRecord).data!.decode());

  BoxRecord rawBox(String typeId, int version, Map<String, Object?> data, {String? id}) => BoxRecord.create(
    id: id ?? newId(),
    typeId: typeId,
    dataVersion: version,
    bounds: const Bounds(0, 400, 200, 80),
    data: RawJson.encode(data),
    snapshotText: '',
    rev: 'r',
  );

  StewardInboxData oneEntry(String text) => StewardInboxData.empty().withEntry(
    StewardEntry.bySteward(
      id: newId(),
      code: 'c',
      label: 'L',
      text: text,
      type: 'finding',
      commitment: 'note',
      reason: '',
      source: '',
      created: DateTime.utc(2026, 12, 8),
    ),
  );

  Map<String, Object?> entryJson(String text) => oneEntry(text).entries.single.json;

  void writeInto(String pageId, List<BoxRecord> boxes, {PageMeta Function(PageMeta m)? meta}) {
    var p = disk(pageId);
    for (final b in boxes) {
      p = p.insertNode(b);
    }
    if (meta != null) p = p.withMeta(meta(p.meta));
    pageFile(pageId).writeAsStringSync(writePage(p));
  }

  group('Codex R-1: Keep this one', () {
    test('the other inbox changing during the kept box\'s write keeps both, and the new entry', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'First', 'type': 'finding'})).ok, isTrue);
      final kept = boxOf(stewardInboxTypeId)!;
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final other = rawBox(stewardInboxTypeId, stewardInboxVersion, oneEntry('Other').json);
      writeInto(away, [other]);
      // While the kept box's page is written, sync adds an entry to the other.
      final late = oneEntry('Synced meanwhile').entries.single.json;
      var once = false;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.endsWith('$home.canvas') || once) return;
        once = true;
        final p = disk(away);
        final b = p.node(other.id)! as BoxRecord;
        final d = StewardInboxData.decode(b.data!.decode()).withEntry(late);
        pageFile(away).writeAsStringSync(
          writePage(p.replaceNode(b.withContent(data: RawJson.encode(d.json), dataVersion: stewardInboxVersion, snapshotText: '', newRev: 'r2'))),
        );
      };
      await expectLater(nb.keepStewardInbox(binderPath, home, kept), throwsA(isA<NotebookException>()));
      final left = disk(away).node(other.id);
      expect(left, isA<BoxRecord>(), reason: 'the changed inbox is never deleted');
      expect(StewardInboxData.decode((left! as BoxRecord).data!.decode()).findEntry('${late['id']}'), isNotNull);
    });
  });

  group('Codex R-3: disallowed types are never decoded', () {
    test('an inbox whose type is off on its page shows no entries; Keep this one won\'t read it', () async {
      await nb.connectBinderSteward(binderPath, 'Mine');
      final kept = boxOf(stewardInboxTypeId)!;
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final other = rawBox(stewardInboxTypeId, stewardInboxVersion, oneEntry('Hidden').json);
      writeInto(away, [other], meta: (m) => m.withBoxType(stewardInboxTypeId, false));
      await nb.reopenForTest(binderPath);
      await expectLater(nb.keepStewardInbox(binderPath, home, kept), throwsA(isA<NotebookException>()));
      expect(disk(away).node(other.id), isA<BoxRecord>());
      // The kept one switched off too: Binder settings shows no entries.
      await nb.setBoxType(home, stewardInboxTypeId, false);
      await nb.flush();
      final view = (await nb.stewardView(binderPath, settle: false))!;
      expect(view.inbox, isNull);
    });

    test('File\'s marker search skips note boxes where notes are off', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
      final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single;
      final target = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(target);
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      // A marked block in a note box on a page where notes are off: not read.
      final marked = rawBox('noted.note', 1, {
        'document': {'type': 'page', 'children': stewardEntryBlocks(entry)},
      });
      writeInto(away, [marked], meta: (m) => m.withBoxType('noted.note', false));
      await nb.reopenForTest(binderPath);
      await nb.fileStewardEntry(binderPath, entry.id, page: home, box: target.id);
      final doc = ((nb.current!.page.node(target.id)! as BoxRecord).data!.decode()! as Map)['document']! as Map;
      expect('$doc', contains(entry.id), reason: 'appended: the disallowed box was never decoded');
    });
  });

  group('R-3: File never replaces content of a shape it does not recognize', () {
    final damages = <String, Map<String, Object?>>{
      'children is not a list': {
        'document': {
          'type': 'page',
          'children': {'type': 'paragraph', 'data': {'delta': [{'insert': 'recover me'}]}},
        },
      },
      'document is not an object': {
        'document': [{'type': 'paragraph', 'data': {'delta': [{'insert': 'recover me'}]}}],
      },
    };
    for (final e in damages.entries) {
      test('a note box whose ${e.key}: refused, the page file unchanged, the entry still in the inbox', () async {
        final code = await nb.connectBinderSteward(binderPath, 'Mine');
        expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
        final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single;
        final healthy = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
        nb.current!.insertBox(healthy);
        final away = await nb.createPage(binderPath: binderPath);
        await nb.open(home);
        await nb.flush();
        final damaged = rawBox('noted.note', 1, e.value);
        writeInto(away, [damaged]);
        await nb.reopenForTest(binderPath);
        final before = pageFile(away).readAsStringSync();
        final steps = <String>[];
        NotebookSteward.fileStepHookForTest = (step) async => steps.add(step);
        addTearDown(() => NotebookSteward.fileStepHookForTest = null);
        await expectLater(
          nb.fileStewardEntry(binderPath, entry.id, page: away, box: damaged.id),
          throwsA(isA<NotebookException>()),
        );
        NotebookSteward.fileStepHookForTest = null;
        // File doesn't offer it; Route, which writes nothing there, does.
        expect([for (final x in await nb.stewardFileTargets(binderPath)) x.box], isNot(contains(damaged.id)));
        expect([for (final x in await nb.stewardFileTargets(binderPath, route: true)) x.box], contains(damaged.id));
        expect(pageFile(away).readAsStringSync(), before);
        expect(before, contains('recover me'));
        final left = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry.id)!;
        expect(left.status, isNot('filed'));
        // Not stuck on the damaged box: the user picks another, and it files once.
        expect(left.filing, isNull);
        expect(steps, isEmpty, reason: 'refused before the marker is recorded');
        await nb.fileStewardEntry(binderPath, entry.id, page: home, box: healthy.id);
        final done = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry.id)!;
        expect(done.status, 'filed');
        expect(pageFile(away).readAsStringSync(), before);
      });

      // 2026-12-21 run-diff-2 R-5: the target is damaged after the marker was recorded.
      for (final holds in [false, true]) {
        test('a target whose ${e.key} once it was chosen${holds ? ', holding the entry already: it stays chosen, and is never filed twice' : ': another can be chosen, and the entry is filed once'}', () async {
          final code = await nb.connectBinderSteward(binderPath, 'Mine');
          expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
          final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single;
          final healthy = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
          nb.current!.insertBox(healthy);
          final away = await nb.createPage(binderPath: binderPath);
          await nb.open(home);
          await nb.flush();
          final target = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 300, 40));
          writeInto(away, [target]);
          await nb.reopenForTest(binderPath);
          // The marker is recorded, and Noted stops there.
          NotebookSteward.fileStepHookForTest = (step) async => throw StateError(step);
          addTearDown(() => NotebookSteward.fileStepHookForTest = null);
          await expectLater(nb.fileStewardEntry(binderPath, entry.id, page: away, box: target.id), throwsStateError);
          NotebookSteward.fileStepHookForTest = null;
          final blocks = stewardEntryBlocks(entry);
          final data = !holds
              ? e.value
              : e.key.startsWith('children')
              ? {
                  'document': {'type': 'page', 'children': {'0': blocks.first}},
                }
              : {'document': blocks};
          final p = disk(away);
          pageFile(away).writeAsStringSync(
            writePage(p.replaceNode((p.node(target.id)! as BoxRecord).withContent(data: RawJson.encode(data), dataVersion: 1, snapshotText: '', newRev: 'r-damaged'))),
          );
          await nb.reopenForTest(binderPath);
          final before = pageFile(away).readAsStringSync();

          await expectLater(
            nb.fileStewardEntry(binderPath, entry.id),
            throwsA(isA<NotebookException>().having((x) => x.message, 'message', contains("couldn't be changed"))),
          );

          expect(pageFile(away).readAsStringSync(), before);
          final left = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry.id)!;
          expect(left.status, isNot('filed'));
          if (holds) {
            expect(left.filing, (page: away, box: target.id));
            return;
          }
          expect(left.filing, isNull);
          await nb.fileStewardEntry(binderPath, entry.id, page: home, box: healthy.id);
          expect((await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry.id)!.status, 'filed');
          expect(stewardEntryAttribute.allMatches(disk(home).node(healthy.id)!.toRaw().toString()), hasLength(1));
          expect(pageFile(away).readAsStringSync(), before);
        });
      }
    }
  });

  // The entry is in the target, and Noted stopped before it was marked filed.
  group('File finishes into a target this build may not decode', () {
    Map<String, dynamic> nodeOf(Map<String, dynamic> top, String box) =>
        (top['nodes'] as List).cast<Map<String, dynamic>>().firstWhere((n) => n['id'] == box);

    const held = "The note box it was being filed into can't be read now. Try again later.";
    const encrypted = 'The note box it was being filed into is encrypted. Pick another.';
    const gone = 'The box it was being filed into is gone. Pick another.';
    for (final (what, message, change) in <(String, String, void Function(Map<String, dynamic> top, String box))>[
      ('is of a newer data version', held, (top, box) => (nodeOf(top, box)['noted'] as Map)['v'] = 99),
      ('is on a page that disallows notes', held, (top, box) => (top['noted'] as Map)['boxTypes'] = {'noted.note': false}),
      ('is encrypted', encrypted, (top, box) => (nodeOf(top, box)['noted'] as Map)['encrypted'] = true),
      ('is encrypted, on a page that disallows notes', encrypted, (top, box) {
        (nodeOf(top, box)['noted'] as Map)['encrypted'] = true;
        (top['noted'] as Map)['boxTypes'] = {'noted.note': false};
      }),
      ('is gone', gone, (top, box) => (top['nodes'] as List).removeWhere((n) => (n as Map)['id'] == box)),
      ('is no longer a note box', gone, (top, box) => (nodeOf(top, box)['noted'] as Map)['type'] = 'x.unknown'),
    ]) {
      test('a target that $what: ${message == held ? 'it stays chosen, and is filed once when it reads again' : 'the user is told, and another can be chosen'}; it is never decoded', () async {
        final code = await nb.connectBinderSteward(binderPath, 'Mine');
        expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
        final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single;
        final healthy = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
        nb.current!.insertBox(healthy);
        final away = await nb.createPage(binderPath: binderPath);
        await nb.open(home);
        await nb.flush();
        final target = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 300, 40));
        writeInto(away, [target]);
        await nb.reopenForTest(binderPath);
        NotebookSteward.fileStepHookForTest = (step) async {
          if (step == 'ii') throw StateError(step);
        };
        addTearDown(() => NotebookSteward.fileStepHookForTest = null);
        await expectLater(nb.fileStewardEntry(binderPath, entry.id, page: away, box: target.id), throwsStateError);
        NotebookSteward.fileStepHookForTest = null;
        final readable = pageFile(away).readAsStringSync();
        expect(stewardEntryAttribute.allMatches(readable), hasLength(1), reason: 'the entry is in the target');
        final top = jsonDecode(readable) as Map<String, dynamic>;
        change(top, target.id);
        pageFile(away).writeAsStringSync(jsonEncode(top));
        await nb.reopenForTest(binderPath);
        final before = pageFile(away).readAsStringSync();
        final read = <String>[];
        NotebookSteward.fileReadsNoteForTest = (b) => read.add(b.id);
        addTearDown(() => NotebookSteward.fileReadsNoteForTest = null);

        await expectLater(
          nb.fileStewardEntry(binderPath, entry.id),
          throwsA(isA<NotebookException>().having((x) => x.message, 'message', message)),
        );

        expect(read, contains(healthy.id));
        expect(read, isNot(contains(target.id)));
        expect(pageFile(away).readAsStringSync(), before);
        Future<StewardEntry> now() async => (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry.id)!;
        expect((await now()).status, isNot('filed'));
        expect((await now()).filing, message == held ? (page: away, box: target.id) : null);
        if (message == held) {
          pageFile(away).writeAsStringSync(readable);
          await nb.reopenForTest(binderPath);
          await nb.fileStewardEntry(binderPath, entry.id);
          expect((await now()).filed, (page: away, box: target.id));
          expect(pageFile(away).readAsStringSync(), readable, reason: 'not appended again');
        } else {
          await nb.fileStewardEntry(binderPath, entry.id, page: home, box: healthy.id);
          expect((await now()).status, 'filed');
        }
      });
    }

    test('a note on a closed page that disallows notes is no target, for File or Route: nothing is recorded or written', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
      final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single;
      final healthy = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(healthy);
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final target = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 300, 40));
      writeInto(away, [target]);
      final top = jsonDecode(pageFile(away).readAsStringSync()) as Map<String, dynamic>;
      (top['noted'] as Map)['boxTypes'] = {'noted.note': false};
      pageFile(away).writeAsStringSync(jsonEncode(top));
      await nb.reopenForTest(binderPath);
      final before = pageFile(away).readAsStringSync();

      for (final route in [false, true]) {
        final boxes = [for (final t in await nb.stewardFileTargets(binderPath, route: route)) t.box];
        expect(boxes, contains(healthy.id));
        expect(boxes, isNot(contains(target.id)), reason: 'route: $route');
      }
      await expectLater(
        nb.fileStewardEntry(binderPath, entry.id, page: away, box: target.id),
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', "That box can't take the entry.")),
      );
      Future<StewardEntry> now() async => (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry.id)!;
      expect((await now()).filing, isNull, reason: 'the entry waits for no box');
      expect(pageFile(away).readAsStringSync(), before);
      await nb.fileStewardEntry(binderPath, entry.id, page: home, box: healthy.id);
      expect((await now()).filed, (page: home, box: healthy.id));
    });

    // The target page's file is one, copies of it with the same page id others:
    // only the one File writes to says whether the target reads.
    Future<({StewardEntry entry, BoxRecord healthy, BoxRecord target, String away, File copy})> withTarget() async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
      final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single;
      final healthy = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(healthy);
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final target = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 300, 40));
      writeInto(away, [target]);
      await nb.reopenForTest(binderPath);
      return (entry: entry, healthy: healthy, target: target, away: away, copy: File('$binderPath/Copy of a page.canvas'));
    }

    String changed(String text, void Function(Map<String, dynamic> top) change) {
      final top = jsonDecode(text) as Map<String, dynamic>;
      change(top);
      return jsonEncode(top);
    }

    Future<StewardEntry> entryNow(String id) async => (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(id)!;

    // Records the marker and stops.
    Future<void> choose(String entry, String page, String box) async {
      NotebookSteward.fileStepHookForTest = (step) async => throw StateError(step);
      addTearDown(() => NotebookSteward.fileStepHookForTest = null);
      await expectLater(nb.fileStewardEntry(binderPath, entry, page: page, box: box), throwsStateError);
      NotebookSteward.fileStepHookForTest = null;
    }

    for (final (what, change) in <(String, void Function(Map<String, dynamic> top, String box))>[
      ('holds the box at a newer version', (top, box) => (nodeOf(top, box)['noted'] as Map)['v'] = 99),
      ('disallows notes', (top, box) => (top['noted'] as Map)['boxTypes'] = {'noted.note': false}),
      ('holds the box encrypted', (top, box) => (nodeOf(top, box)['noted'] as Map)['encrypted'] = true),
      ('holds the box damaged', (top, box) => (nodeOf(top, box)['noted'] as Map)['data'] = {'document': <Object?>[]}),
    ]) {
      test('a copy of the target\'s page that $what: the entry is filed once, in the target', () async {
        final t = await withTarget();
        final copied = changed(pageFile(t.away).readAsStringSync(), (top) => change(top, t.target.id));
        t.copy.writeAsStringSync(copied);

        await nb.fileStewardEntry(binderPath, t.entry.id, page: t.away, box: t.target.id);

        expect((await entryNow(t.entry.id)).filed, (page: t.away, box: t.target.id));
        expect(stewardEntryAttribute.allMatches(pageFile(t.away).readAsStringSync()), hasLength(1));
        expect(t.copy.readAsStringSync(), copied);
      });
    }

    test('a readable copy of the page of a target that can\'t be read now: the target stays chosen, nothing is written', () async {
      final t = await withTarget();
      await choose(t.entry.id, t.away, t.target.id);
      final readable = pageFile(t.away).readAsStringSync();
      final held99 = changed(readable, (top) => (nodeOf(top, t.target.id)['noted'] as Map)['v'] = 99);
      pageFile(t.away).writeAsStringSync(held99);
      t.copy.writeAsStringSync(readable);

      await expectLater(
        nb.fileStewardEntry(binderPath, t.entry.id),
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', held)),
      );

      expect((await entryNow(t.entry.id)).filing, (page: t.away, box: t.target.id));
      expect(pageFile(t.away).readAsStringSync(), held99);
      expect(t.copy.readAsStringSync(), readable);
    });

    test('only a copy of the target\'s page is left: the user picks again, and the entry is filed there', () async {
      final t = await withTarget();
      await choose(t.entry.id, t.away, t.target.id);
      final text = pageFile(t.away).readAsStringSync();
      t.copy.writeAsStringSync(text);
      await userDelete(pageFile(t.away));

      await expectLater(
        nb.fileStewardEntry(binderPath, t.entry.id),
        throwsA(isA<NotebookException>().having((x) => x.message, 'message', gone)),
      );

      expect((await entryNow(t.entry.id)).filing, isNull);
      await nb.fileStewardEntry(binderPath, t.entry.id, page: home, box: t.healthy.id);
      expect((await entryNow(t.entry.id)).filed, (page: home, box: t.healthy.id));
      expect(t.copy.readAsStringSync(), text);
    });

    test('the entry is in another note while the target can\'t be read now: it is finished as filed, and nothing is appended', () async {
      final t = await withTarget();
      await choose(t.entry.id, t.away, t.target.id);
      pageFile(t.away).writeAsStringSync(
        changed(pageFile(t.away).readAsStringSync(), (top) => (nodeOf(top, t.target.id)['noted'] as Map)['v'] = 99),
      );
      final other = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      writeInto(other, [
        rawBox('noted.note', 1, {
          'document': {'type': 'page', 'children': stewardEntryBlocks(t.entry)},
        }),
      ]);
      await nb.reopenForTest(binderPath);
      final before = [for (final p in [t.away, other]) pageFile(p).readAsStringSync()];

      await nb.fileStewardEntry(binderPath, t.entry.id);

      expect((await entryNow(t.entry.id)).status, 'filed');
      expect([for (final p in [t.away, other]) pageFile(p).readAsStringSync()], before);
      expect(disk(home).node(t.healthy.id)!.toRaw().toString(), isNot(contains(stewardEntryAttribute)));
    });
  });

  // Area 2, R-6: a recorded version this build can't read holds what a conflict
  // holds, at each place a steward box, an inbox or a note is read to be written.
  group('an unreadable recorded version (area 2 R-6)', () {
    void record(String page, String box) {
      final p = disk(page);
      pageFile(page).writeAsStringSync(writePage(p.replaceNode(withRawRecords(p.node(box)! as BoxRecord, '[$newerRecord]'))));
    }

    Future<void> leave() async {
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
    }

    test('on the steward box: not migrated, and its code is refused as in a conflict', () async {
      final (box, token) = await olderBox();
      final before = binderFile().readAsStringSync();
      await leave();
      binderFile().writeAsStringSync(before); // whatever migrated on its own is undone
      record(home, box);
      await nb.reopenForTest(binderPath);
      expect(
        await nb.migrateSteward(binderPath),
        "The steward box has another version that can't be read here, so its settings can't be moved yet.",
      );
      expect(savedBinder().hasStewardMember, isFalse);
      final page = pageFile(home).readAsStringSync();
      for (final op in ['steward_info', 'add_inbox_entry']) {
        final r = await tool(token, op, {'text': 'x', 'type': 'finding'});
        expect(r, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.conflict), reason: op);
      }
      expect(pageFile(home).readAsStringSync(), page);
    });

    test('on the steward box while a write of its code waits for its turn: refused, nothing written', () async {
      final (box, token) = await olderBox();
      final before = binderFile().readAsStringSync();
      await leave();
      binderFile().writeAsStringSync(before);
      await nb.reopenForTest(binderPath);
      expect((await tool(token, 'steward_info')).ok, isTrue);
      final other = nb.currentId!;
      final otherBefore = pageFile(other).readAsStringSync();
      nb.stewardJobQueuedHook = (_) async => record(home, box);
      final r = await tool(token, 'create_box', {'page_id': other, 'content': 'x'});
      expect(r, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.badCode));
      await nb.flush();
      expect(pageFile(other).readAsStringSync(), otherBefore);
    });

    test('on the migrated steward box: the mirror waits', () async {
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await leave();
      record(home, box);
      final before = (disk(home).node(box)! as BoxRecord).toRaw().text;
      final b = savedBinder();
      binderFile().writeAsStringSync(b.withSteward(b.steward!.withRevoked([newAiToken().id]).json).write());
      await nb.reopenForTest(binderPath);
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect((disk(home).node(box)! as BoxRecord).toRaw().text, before);
    });

    test('on the inbox: no entry is added, open page and closed', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'First', 'type': 'finding'})).ok, isTrue);
      final inbox = boxOf(stewardInboxTypeId)!;
      await leave();
      record(home, inbox);
      await nb.reopenForTest(binderPath);
      final before = pageFile(home).readAsStringSync();
      for (final open in [false, true]) {
        if (open) await nb.open(home);
        expect((await tool(code, 'add_inbox_entry', {'text': 'Second', 'type': 'finding'})).ok, isFalse, reason: 'open: $open');
      }
      await nb.flush();
      expect(pageFile(home).readAsStringSync(), before);
    });

    test('on a note: not offered to File, and Apply default level leaves it alone', () async {
      await nb.connectBinderSteward(binderPath, 'Mine');
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final doc = {
        'document': {'type': 'page', 'children': <Object?>[]},
      };
      final plain = rawBox('noted.note', 1, doc);
      final held = withRawRecords(rawBox('noted.note', 1, doc), '[$newerRecord]');
      writeInto(away, [plain, held]);
      await nb.reopenForTest(binderPath);
      final targets = (await nb.stewardFileTargets(binderPath)).map((t) => t.box).toSet();
      expect(targets, contains(plain.id));
      expect(targets, isNot(contains(held.id)));
      final before = disk(away).node(held.id)!.toRaw().text;
      await nb.setStewardDefaultLevel(binderPath, StewardLevel.write);
      expect(await nb.applyStewardDefaultLevel(binderPath), 1, reason: 'the plain note');
      expect(disk(away).node(held.id)!.toRaw().text, before);
    });
  });

  for (final unreadable in [false, true]) {
  test('R-3: an ordinary failed publish (a box ${unreadable ? 'with an unreadable recorded version' : 'in conflict'}) keeps the filing marker', () async {
    final code = await nb.connectBinderSteward(binderPath, 'Mine');
    expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
    final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single;
    final away = await nb.createPage(binderPath: binderPath);
    await nb.open(home);
    await nb.flush();
    final target = rawBox('noted.note', 1, {'document': {'type': 'page', 'children': <Object?>[]}});
    writeInto(away, [target]);
    await nb.reopenForTest(binderPath);

    addTearDown(() => NotebookSteward.fileStepHookForTest = null);
    NotebookSteward.fileStepHookForTest = (step) async {
      if (step != 'i') return;
      final p = disk(away);
      final b = p.node(target.id)! as BoxRecord;
      pageFile(away).writeAsStringSync(
        writePage(p.replaceNode(unreadable ? withRawRecords(b, '[$newerRecord]') : b.withConflicts([BoxConflict.other(node: b.toRaw(), at: 1)]))),
      );
    };
    await expectLater(
      nb.fileStewardEntry(binderPath, entry.id, page: away, box: target.id),
      throwsA(isA<NotebookException>().having((x) => x.message, 'message', isNot(contains('Pick another')))),
    );
    final left = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry.id)!;
    expect(left.filing, isNotNull);
  });
  }

  group('Codex R-4: the binder file during a write', () {
    for (final migrated in [false, true]) {
      test('a revocation synced into the binder file during a write refuses it (${migrated ? 'migrated box' : 'new steward'})', () async {
        final String code;
        if (migrated) {
          final (box, _) = await olderBox();
          code = await nb.connectSteward(box, 'New');
        } else {
          code = await nb.connectBinderSteward(binderPath, 'Mine');
        }
        expect((await tool(code, 'steward_info')).ok, isTrue);
        final target = await nb.createPage(binderPath: binderPath);
        await nb.createPage(binderPath: binderPath); // the target is closed
        await nb.flush();
        final before = pageFile(target).readAsStringSync();
        final id = parseAiToken(code)!.id;
        nb.syncHook = (point, path) async {
          if (point != 'closed-update-read' || !path.endsWith('$target.canvas')) return;
          final b = savedBinder();
          binderFile().writeAsStringSync(b.withSteward(b.steward!.withRevoked([id]).json).write());
        };
        final r = await tool(code, 'rename_page', {'page_id': target, 'title': 'X'});
        expect(r.ok, isFalse);
        expect(pageFile(target).readAsStringSync(), before);
      });
    }
  });

  group('reviewer', () {
    test('1: Delete… on a box request asks first, naming the box; No keeps the box and the entry', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(note);
      await nb.flush();
      final r = await tool(code, 'request_delete', {'page_id': home, 'box_id': note.id, 'reason': 'old'});
      expect(r.ok, isTrue, reason: '$r');
      final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single.id;
      final asked = <String>[];
      await nb.deleteRequestedFromSettings(binderPath, entry, confirmBox: (what) async {
        asked.add(what);
        return false;
      });
      expect(asked.single, startsWith('a box on'));
      expect(nb.current!.page.node(note.id), isNotNull);
      expect((await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry)!.status, 'open');
      await nb.deleteRequestedFromSettings(binderPath, entry, confirmBox: (_) async => true);
      expect(nb.current!.page.node(note.id), isNull);
    });

    test('1b: Delete… on a box that sync replaced by a newer version, also while it asks, keeps it and says why', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      final c = nb.current!..insertBox(note);
      await nb.flush();
      expect((await tool(code, 'request_delete', {'page_id': home, 'box_id': note.id, 'reason': 'old'})).ok, isTrue);
      final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single.id;
      final newer = note.withContent(data: const RawJson.trusted('{"later":[1, 2]}'), dataVersion: 99, snapshotText: 'newer', newRev: newId());
      final says = throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'This box was set up by a newer version of Noted.'));
      await expectLater(
        nb.deleteRequestedFromSettings(binderPath, entry, confirmBox: (_) async {
          c.applyExternal(c.page.replaceNode(newer));
          return true;
        }),
        says,
      );
      await expectLater(nb.deleteRequestedFromSettings(binderPath, entry, confirmBox: (_) async => true), says);
      expect(c.page.node(note.id)!.toRaw(), newer.toRaw());
      expect((await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry)!.status, 'open');
      // Its page as a whole can be deleted.
      final page = await nb.createPage(binderPath: binderPath);
      nb.current!.applyExternal(nb.current!.page.insertNode(newer));
      await nb.flush();
      await nb.delete(page);
      expect(nb.pageTitleOf(page), isNull);
    });

    test('2: delete, Undo, delete again still merges what only the box holds', () async {
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      final c = nb.current!;
      c.delete(box);
      await nb.flush();
      expect(savedBinder().steward!.migratedFrom!.retired, isTrue);
      c.undo();
      await nb.flush();
      // An older build revokes a code in the box meanwhile.
      final k = newAiToken().id;
      final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
      final d = boxData(home, box).withRevoked([k]);
      c.replaceBoxData({box: codec.decode(d.json, stewardBoxVersion)});
      await nb.flush();
      c.delete(box);
      await nb.flush();
      expect(savedBinder().steward!.data.revoked, contains(k));
    });

    test('3: a binder file migrated on disk while memory has no settings: the box\'s old code grants nothing', () async {
      final (box, token) = await olderBox();
      // Another device migrated it; this app hasn't read the binder file yet.
      final versions = stewardBoxVersionsOf(nb.current!.page.node(box)! as BoxRecord).versions;
      final b = savedBinder();
      binderFile().writeAsStringSync(b.withSteward(stewardMigration(existing: null, boxId: box, versions: versions)!).write());
      final r = await tool(token, 'steward_info');
      expect(r.ok, isFalse, reason: 'codes in a migrated box are not used (rule 3)');
    });

    test('the consent to closed writes goes at once when they are turned off, and stays so over an On that is being saved', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'steward_info')).ok, isTrue);
      bool allowed() => service.store.read().stewardApproval(parseAiToken(code)!.id)!.grantedClosedWrites;
      await nb.setBinderStewardClosedWrites(binderPath, true);
      expect(allowed(), isTrue);
      final off = nb.setBinderStewardClosedWrites(binderPath, false);
      expect(allowed(), isFalse, reason: 'before it is saved');
      await off;
      final on = nb.setBinderStewardClosedWrites(binderPath, true);
      final offAgain = nb.setBinderStewardClosedWrites(binderPath, false);
      await on;
      expect(allowed(), isFalse);
      await offAgain;
      expect(allowed(), isFalse);
    });

    test('4: a mirror that can\'t land runs a bounded number of times, and step (c) waits for (b)', () async {
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await nb.setBinderStewardClosedWrites(binderPath, true);
      // A counting copy is listed, and a revocation waits to be mirrored.
      final b = savedBinder();
      final k = newAiToken().id;
      File('$binderPath${Platform.pathSeparator}noted-binder (conflict).json').writeAsStringSync(b.write());
      binderFile().writeAsStringSync(b.withSteward(b.steward!.withRevoked([k]).withClosedWrites(false).json).write());
      NotebookSteward.mirrorRefusedForTest = () => true;
      NotebookSteward.settleRunsForTest = 0;
      await nb.reopenForTest(binderPath);
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(NotebookSteward.settleRunsForTest, lessThanOrEqualTo(3));
      expect(savedBinder().steward!.migratedFrom!.closedWrites, isTrue, reason: '(c) waits for (b)');
      expect(boxData(home, box).revoked, isNot(contains(k)));
      // The steward's own changes re-list the same copies: no settle again.
      NotebookSteward.settleRunsForTest = 0;
      for (final on in [true, false, true]) {
        await nb.setBinderStewardClosedWrites(binderPath, on);
      }
      await settleNotebooks(notebooks: [nb]);
      expect(NotebookSteward.settleRunsForTest, 0);
    });
  });

  group('the rest', () {
    test('a page mid-replace is not a page that lost the migrated box (rule 4)', () async {
      final (box, _) = await olderBox();
      final code = await nb.connectSteward(box, 'New');
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.flush();
      // As a publish leaves it for a moment: the page set aside, its new bytes
      // still a temporary file; the publish finishes 30 ms later.
      final f = pageFile(home);
      final aside = File('${f.path}.1-00000000-00000000.cas-verified');
      final tmp = File('${f.path}.1-0.tmp');
      await userMove(f, aside.path);
      aside.copySync(tmp.path);
      final done = Future<void>.delayed(const Duration(milliseconds: 30), () {
        tmp.renameSync(f.path);
        aside.deleteSync();
      });
      final r = await tool(code, 'steward_info');
      await done;
      expect(r.ok, isTrue, reason: '$r');
      expect((await tool(code, 'steward_info')).ok, isTrue);
    });

    test('10: a crash after (b) leaves (c) owed: it lands at the next reading', () async {
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      // (a) and (b) landed: closed writes off in the file and in the box.
      final b = savedBinder();
      binderFile().writeAsStringSync(b.withSteward(b.steward!.withClosedWrites(false).json).write());
      final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
      nb.current!.replaceBoxData({box: codec.decode(boxData(home, box).withClosedWrites(false).json, stewardBoxVersion)});
      await nb.flush();
      await nb.reopenForTest(binderPath);
      expect(savedBinder().steward!.migratedFrom!.closedWrites, isTrue);
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(savedBinder().steward!.migratedFrom!.closedWrites, isFalse);
    });

    test('14: a subtree delete retires the box on a child page', () async {
      final parent = await nb.createPage(binderPath: binderPath);
      final child = await nb.createPage(binderPath: binderPath, parentId: parent);
      await nb.open(child);
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      expect(box, isNotEmpty);
      await nb.open(home);
      await nb.delete(parent);
      expect(savedBinder().steward!.migratedFrom!.retired, isTrue);
    });

    test('14: a move into another binder retires the box first', () async {
      await olderBox();
      await nb.prepareStewardSettings(binderPath);
      final page = nb.currentId!;
      final other = await Directory('${root.path}/Other').create();
      final to = (await nb.addBinder(other.path)).path;
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.moveToLocation(page, binderPath: to);
      expect(savedBinder().steward!.migratedFrom!.retired, isTrue);
    });

    test('14: the File picker leaves out encrypted and conflicted note boxes', () async {
      await nb.connectBinderSteward(binderPath, 'Mine');
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final doc = {
        'document': {'type': 'page', 'children': <Object?>[]},
      };
      final plain = rawBox('noted.note', 1, doc);
      final conflicted = rawBox('noted.note', 1, doc);
      final enc = rawBox('noted.note', 1, doc, id: newId());
      writeInto(away, [plain, conflicted.withConflicts([BoxConflict.other(node: conflicted.toRaw(), at: 1)]), enc]);
      // Marked encrypted in its record.
      final text = pageFile(away).readAsStringSync();
      final at = text.indexOf('"id":"${enc.id}"');
      final rev = text.indexOf('"rev":"r"', at);
      pageFile(away).writeAsStringSync('${text.substring(0, rev)}"encrypted":true,${text.substring(rev)}');
      await nb.reopenForTest(binderPath);
      final targets = (await nb.stewardFileTargets(binderPath)).map((t) => t.box).toSet();
      expect(targets, contains(plain.id));
      expect(targets, isNot(contains(conflicted.id)));
      expect(targets, isNot(contains(enc.id)));
    });

    test('14: the mirror never writes a steward box whose type is off', () async {
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await nb.setBoxType(home, stewardBoxTypeId, false);
      await nb.flush();
      final before = (disk(home).node(box)! as BoxRecord).toRaw().text;
      final b = savedBinder();
      binderFile().writeAsStringSync(b.withSteward(b.steward!.withRevoked([newAiToken().id]).json).write());
      await nb.reopenForTest(binderPath);
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect((disk(home).node(box)! as BoxRecord).toRaw().text, before);
    });
  });

  group('a recorded version of the steward box with a field twice', () {
    // [box] of [page] with a version recorded that revokes [code]; the entry
    // has a field twice, so it is refused.
    NotedPage refusedVersion(NotedPage page, String box, String code) {
      final b = page.node(box)! as BoxRecord;
      final d = StewardBoxData.decode(b.data!.decode()).withRevoked([code]);
      final other = b.withContent(data: RawJson.encode(d.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'r2');
      return page.replaceNode(withRawRecords(b, '[{"node":${other.toRaw().text},"at":1,"at":1}]'));
    }

    // Closed, then written, as sync would leave it.
    Future<void> leave() async {
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
    }

    test('a code of the box, and one in the binder file, are refused', () async {
      final (box, token) = await olderBox();
      final id = parseAiToken(token)!.id;
      await leave();
      final plain = disk(home);
      expect((await tool(token, 'steward_info')).ok, isTrue, reason: 'the control');
      pageFile(home).writeAsStringSync(writePage(refusedVersion(plain, box, id)));
      expect((await tool(token, 'list_binder')).ok, isFalse, reason: 'in the box');
      pageFile(home).writeAsStringSync(writePage(plain));
      await nb.reopenForTest(binderPath);
      expect(await nb.migrateSteward(binderPath), isNull);
      expect(savedBinder().hasStewardMember, isTrue);
      expect((await tool(token, 'steward_info')).ok, isTrue, reason: 'the control');
      pageFile(home).writeAsStringSync(writePage(refusedVersion(plain, box, id)));
      expect((await tool(token, 'list_binder')).ok, isFalse, reason: 'in the binder file');
    });

    // Verification 2026-12-23, R-1.
    test('one that a three-way merge put inside another version: refused', () async {
      final (box, token) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await leave();
      expect((await tool(token, 'list_binder')).ok, isTrue, reason: 'the control');
      final plain = disk(home);
      final field = (refusedVersion(plain, box, parseAiToken(token)!.id).node(box)! as BoxRecord).noted['conflicts']!.text;
      pageFile(home).writeAsStringSync(writePage(mergedOverRecord(plain, box, field)));
      expect((await tool(token, 'list_binder')).ok, isFalse);
    });

    test('the box is not migrated: its member would lack the tombstone', () async {
      final (box, token) = await olderBox();
      final before = binderFile().readAsStringSync();
      expect(savedBinder().hasStewardMember, isFalse);
      await leave();
      // Whatever migrated on its own is undone.
      binderFile().writeAsStringSync(before);
      pageFile(home).writeAsStringSync(writePage(refusedVersion(disk(home), box, parseAiToken(token)!.id)));
      await nb.reopenForTest(binderPath);
      expect(await nb.migrateSteward(binderPath), stewardVersionRefusedText);
      expect(savedBinder().hasStewardMember, isFalse);
    });

    test('the box is not retired by a page delete, and the code stays refused', () async {
      final (box, token) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await leave();
      pageFile(home).writeAsStringSync(writePage(refusedVersion(disk(home), box, parseAiToken(token)!.id)));
      await expectLater(
        nb.delete(home),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', stewardRemoveRefusedText)),
      );
      expect(savedBinder().steward!.migratedFrom!.retired, isFalse);
      expect(pageFile(home).existsSync(), isTrue);
      expect((await tool(token, 'list_binder')).ok, isFalse);
    });

    for (final migrated in [true, false]) {
      test('one that reaches the open page while a write waits refuses it (settings in the ${migrated ? 'binder file' : 'box'})', () async {
        final (box, token) = await olderBox();
        if (migrated) await nb.prepareStewardSettings(binderPath);
        expect((await tool(token, 'steward_info')).ok, isTrue, reason: 'the control');
        final files = Directory(binderPath).listSync().length;
        var ran = false;
        nb.syncHook = (point, path) async {
          if (point != 'new-before-publish' || ran) return;
          ran = true;
          nb.current!.applyExternal(refusedVersion(nb.current!.page, box, parseAiToken(token)!.id), save: false);
        };
        final r = await tool(token, 'create_page', {'title': 'Fresh'});
        nb.syncHook = null;
        expect(ran, isTrue);
        expect(r.ok, isFalse, reason: '$r');
        expect(Directory(binderPath).listSync().length, files);
      });
    }
  });

  // The migrated box as [change] leaves it on the open page while a write of
  // its code waits: the write is refused, nothing written.
  Future<void> refusedInWait(NotedPage Function(NotedPage page, String box, String code) change) async {
    final (box, token) = await olderBox();
    await nb.prepareStewardSettings(binderPath);
    expect((await tool(token, 'steward_info')).ok, isTrue, reason: 'the control');
    final files = Directory(binderPath).listSync().length;
    var ran = false;
    nb.syncHook = (point, path) async {
      if (point != 'new-before-publish' || ran) return;
      ran = true;
      nb.current!.applyExternal(change(nb.current!.page, box, parseAiToken(token)!.id), save: false);
    };
    final r = await tool(token, 'create_page', {'title': 'Fresh'});
    nb.syncHook = null;
    expect(ran, isTrue);
    expect(r, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.badCode));
    expect(Directory(binderPath).listSync().length, files);
  }

  // Invariants 2026-12-23, R-2.
  for (final recorded in [false, true]) {
    group('${recorded ? 'a recorded version of the steward box' : 'the steward box'} marked encrypted, its data readable-looking', () {
      NotedPage marked(NotedPage page, String box, String code) {
        final b = page.node(box)! as BoxRecord;
        BoxRecord mark(BoxRecord r) {
          final fields = r.fields.set('noted', r.noted.set('encrypted', const RawJson.trusted('true')).toRaw());
          return BoxRecord.tryRead(fields, fields.toRaw())!;
        }

        if (!recorded) return page.replaceNode(mark(b));
        final d = StewardBoxData.decode(b.data!.decode()).withRevoked([code]);
        final other = b.withContent(data: RawJson.encode(d.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'r2');
        return page.replaceNode(withRawRecords(b, '[{"node":${mark(other).toRaw().text},"at":1}]'));
      }

      // Closed, then written, as sync would leave it.
      Future<void> leave() async {
        await nb.open(await nb.createPage(binderPath: binderPath));
        await nb.flush();
      }

      test('a code of the box, and one in the binder file, are refused', () async {
        final (box, token) = await olderBox();
        final id = parseAiToken(token)!.id;
        await leave();
        final plain = disk(home);
        expect((await tool(token, 'steward_info')).ok, isTrue, reason: 'the control');
        pageFile(home).writeAsStringSync(writePage(marked(plain, box, id)));
        expect((await tool(token, 'list_binder')).ok, isFalse, reason: 'in the box');
        pageFile(home).writeAsStringSync(writePage(plain));
        await nb.reopenForTest(binderPath);
        expect(await nb.migrateSteward(binderPath), isNull);
        expect((await tool(token, 'steward_info')).ok, isTrue, reason: 'the control');
        pageFile(home).writeAsStringSync(writePage(marked(plain, box, id)));
        final r = await tool(token, 'list_binder');
        expect((r as AiLinkError).code, AiLinkCode.busy, reason: 'in the binder file');
      });

      test('the box is not migrated: its data isn\'t read', () async {
        final (box, token) = await olderBox();
        final before = binderFile().readAsStringSync();
        await leave();
        // Whatever migrated on its own is undone.
        binderFile().writeAsStringSync(before);
        pageFile(home).writeAsStringSync(writePage(marked(disk(home), box, parseAiToken(token)!.id)));
        await nb.reopenForTest(binderPath);
        expect(await nb.migrateSteward(binderPath), isNotNull);
        expect(savedBinder().hasStewardMember, isFalse);
      });

      test('the box is neither mirrored to nor retired by a page delete', () async {
        final (box, token) = await olderBox();
        await nb.prepareStewardSettings(binderPath);
        await leave();
        final id = parseAiToken(token)!.id;
        pageFile(home).writeAsStringSync(writePage(marked(disk(home), box, id)));
        final before = (disk(home).node(box)! as BoxRecord).toRaw().text;
        // The settings refuse the code; the box, not read, isn't told.
        final b = savedBinder();
        binderFile().writeAsStringSync(b.withSteward(b.steward!.withRevoked([id]).json).write());
        await nb.reopenForTest(binderPath);
        await settleNotebooks(notebooks: [nb]);
        expect((disk(home).node(box)! as BoxRecord).toRaw().text, before);
        await expectLater(
          nb.delete(home),
          throwsA(isA<NotebookException>().having((e) => e.message, 'message', stewardRemoveRefusedText)),
        );
        expect(savedBinder().steward!.migratedFrom!.retired, isFalse);
        expect(pageFile(home).existsSync(), isTrue);
      });

      test('one that reaches the open page while a write waits refuses it (settings in the binder file)', () => refusedInWait(marked));
    });
  }

  // A migrated box no code may write still tells which codes it revokes.
  group('a revocation that reaches the open page while a write waits refuses it, in a migrated box that is', () {
    BoxRecord revoking(BoxRecord b, String code) => b.withContent(
      data: RawJson.encode(StewardBoxData.decode(b.data!.decode()).withRevoked([code]).json),
      dataVersion: stewardBoxVersion,
      snapshotText: '',
      newRev: 'r2',
    );

    test('conflicted, the other version revoking', () => refusedInWait((page, box, code) {
      final b = page.node(box)! as BoxRecord;
      return page.replaceNode(b.withConflicts([BoxConflict.other(node: revoking(b, code).toRaw(), at: 1)]));
    }));

    // Review 2026-12-26, run-diff R-1.
    test('conflicted, a version inside the other one revoking', () => refusedInWait((page, box, code) {
      final b = page.node(box)! as BoxRecord;
      final other = b.withContent(data: b.data!, dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'r3');
      return page.replaceNode(b.withConflicts([
        BoxConflict.other(node: other.withConflicts([BoxConflict.other(node: revoking(b, code).toRaw(), at: 1)]).toRaw(), at: 1),
      ]));
    }));

    test('sealed', () => refusedInWait((page, box, code) {
      final b = revoking(page.node(box)! as BoxRecord, code);
      final fields = b.fields.set('noted', b.noted.set('seal', const RawJson.trusted('{}')).toRaw());
      return page.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!);
    }));
  });

  group('two byte order marks: not a page to any reader', () {
    test('on the steward\'s page: blocked; one mark reads', () async {
      final (_, token) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      addByteOrderMark(pageFile(home));
      expect((await tool(token, 'steward_info')).ok, isTrue, reason: 'one mark');
      addByteOrderMark(pageFile(home));
      expect((await tool(token, 'list_binder')).ok, isFalse);
    });

    test('on the kept inbox\'s page: the other inbox is not deleted', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'First', 'type': 'finding'})).ok, isTrue);
      final kept = boxOf(stewardInboxTypeId)!;
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      final other = rawBox(stewardInboxTypeId, stewardInboxVersion, oneEntry('Other').json);
      writeInto(away, [other]);
      await nb.reopenForTest(binderPath);
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.endsWith('$away.canvas')) return;
        addByteOrderMark(pageFile(home));
        addByteOrderMark(pageFile(home));
      };
      await expectLater(nb.keepStewardInbox(binderPath, home, kept), throwsA(isA<NotebookException>()));
      expect(disk(away).node(other.id), isA<BoxRecord>());
    });
  });

  group('round 2', () {
    // Task 4b: the level is the steward's. A box where any of the steward's
    // keys stores a level keeps it (lowest wins), so Apply leaves it alone and
    // confirms nothing for it; a box with no entry gets the default, confirmed.
    test('Codex R-1: Apply default level confirms only the levels it wrote', () async {
      final a = parseAiToken(await nb.connectBinderSteward(binderPath, 'A'))!.id;
      final b = parseAiToken(await nb.connectBinderSteward(binderPath, 'B'))!.id;
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(note);
      await nb.flush();
      // A: an explicit Read in the box.
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      final live = nb.modules.codecs.resolve(nb.current!.page.node(note.id)! as BoxRecord) as LiveBox;
      final set = boxSettingsWith(codec.boxSettings(live.data), (m) => m['steward'] = {
        'access': {a: 'read'},
      });
      nb.current!.replaceBoxData({note.id: codec.withBoxSettings(live.data, set)});
      await nb.flush();
      await nb.setStewardDefaultLevel(binderPath, StewardLevel.write);
      final plain = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 700, 300, 40));
      nb.current!.insertBox(plain);
      await nb.flush();
      expect(await nb.applyStewardDefaultLevel(binderPath), 1, reason: 'only the box with no stored level');
      final hit = (await nb.aiFindStewardCode(a))!;
      final ref = StewardRef(id: hit.boundId, held: {a, b}, live: {a, b});
      StewardLevel confirmed(String box) => service.store.confirmedStewardLevel(ref, binderId: hit.binderId, page: home, box: box);
      expect(confirmed(note.id), isNot(StewardLevel.write), reason: 'the stored Read stays, so a later raise is asked');
      expect(confirmed(plain.id), StewardLevel.write);
    });

    test('Codex R-2: Keep this one with both inboxes on the same page', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'First', 'type': 'finding'})).ok, isTrue);
      final kept = boxOf(stewardInboxTypeId)!;
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      final other = rawBox(stewardInboxTypeId, stewardInboxVersion, oneEntry('Other').json);
      writeInto(home, [other]);
      await nb.reopenForTest(binderPath);
      await nb.keepStewardInbox(binderPath, home, kept);
      expect(disk(home).node(other.id), isNull);
      final d = StewardInboxData.decode((disk(home).node(kept)! as BoxRecord).data!.decode());
      expect(d.entries.map((e) => e.text), containsAll(['First', 'Other']));
    });

    test('re-reported: an entry kept with older text doesn\'t let the only newer text be deleted', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'First', 'type': 'finding'})).ok, isTrue);
      final kept = boxOf(stewardInboxTypeId)!;
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      final entry = entryJson('Newer text');
      final other = rawBox(stewardInboxTypeId, stewardInboxVersion, StewardInboxData.empty().withEntry(entry).json);
      writeInto(away, [other]);
      await nb.reopenForTest(binderPath);
      // Right before the other inbox is deleted, the kept one has the entry's
      // id only, with older text.
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.endsWith('$away.canvas')) return;
        final p = disk(home);
        final b = p.node(kept)! as BoxRecord;
        final d = StewardInboxData.decode(b.data!.decode());
        final back = StewardInboxData({
          ...d.json,
          'entries': [
            for (final e in d.entries)
              if (!e.id.startsWith('${entry['id']}')) e.json,
            {...entry, 'text': 'Older text'},
          ],
        });
        pageFile(home).writeAsStringSync(
          writePage(p.replaceNode(b.withContent(data: RawJson.encode(back.json), dataVersion: stewardInboxVersion, snapshotText: '', newRev: 'r3'))),
        );
      };
      await expectLater(nb.keepStewardInbox(binderPath, home, kept), throwsA(isA<NotebookException>()));
      expect(disk(away).node(other.id), isA<BoxRecord>(), reason: 'the only newer text is kept');
    });

    test('A: a listed page that vanishes before its read is not a page that lost the box', () async {
      final (box, _) = await olderBox();
      final code = await nb.connectSteward(box, 'New');
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.flush();
      final f = pageFile(home);
      final away = '${root.path}/away.bin';
      NotebookSteward.filesListedHookForTest = (folder) async {
        if (f.existsSync()) await userMove(f, away);
      };
      final r = await tool(code, 'steward_info');
      NotebookSteward.filesListedHookForTest = null;
      await userMove(File(away), f.path);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, isNot(AiLinkCode.badCode), reason: 'blocked while unreadable, never every code refused');
      expect((await tool(code, 'steward_info')).ok, isTrue);
    });

    // Codex R-1: what a listing showed of a page's file is never dropped by a
    // later one. Each refusal is busy, never a binder without the page.
    Future<String> olderCode() async {
      final (box, _) = await olderBox();
      final code = await nb.connectSteward(box, 'New');
      expect((await tool(code, 'steward_info')).ok, isTrue);
      await nb.flush();
      return code;
    }

    Future<void> expectBusy(String code) async {
      final r = await tool(code, 'steward_info');
      NotebookSteward.filesListedHookForTest = null;
      NotebookSteward.stewardPageReadHookForTest = null;
      expect(r, isA<AiLinkError>(), reason: 'never answered without the page');
      expect((r as AiLinkError).code, AiLinkCode.busy);
    }

    test('R-1: a page registered at a conflict-copy name, gone between listing and read: busy', () async {
      final code = await olderCode();
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      final copy = pageFile(home).renameSync('$binderPath/$home-conflict-0123abcd.canvas');
      await nb.reopenForTest(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(nb.registeredPathForTest(home), endsWith('$home-conflict-0123abcd.canvas'));
      final away = '${root.path}/away.bin';
      NotebookSteward.filesListedHookForTest = (folder) async {
        if (copy.existsSync()) copy.renameSync(away);
      };
      await expectBusy(code);
      File(away).renameSync(copy.path);
      expect((await tool(code, 'steward_info')).ok, isTrue);
    });

    // '-' lists before '.canvas' and '.s' after it (NTFS order).
    for (final (order, suffix) in [('before', '-conflict-0123abcd'), ('after', '.sync-conflict-20261225-000000-ABCDEFG')]) {
      test('R-1: the own file and a copy listed $order it both gone in one pass: busy', () async {
        final code = await olderCode();
        final f = pageFile(home);
        final copy = f.copySync('$binderPath/$home$suffix.canvas');
        final away = '${root.path}/away.bin';
        NotebookSteward.filesListedHookForTest = (folder) async {
          if (copy.existsSync()) copy.deleteSync();
          if (f.existsSync()) f.renameSync(away);
        };
        await expectBusy(code);
        File(away).renameSync(f.path);
        expect((await tool(code, 'steward_info')).ok, isTrue);
      });
    }

    test('R-1: a copy gone at the first listing, the own file gone before the second: busy', () async {
      final code = await olderCode();
      final f = pageFile(home);
      final copy = f.copySync('$binderPath/$home-conflict-0123abcd.canvas');
      final away = '${root.path}/away.bin';
      var listings = 0;
      NotebookSteward.filesListedHookForTest = (folder) async {
        if (++listings != 1) return;
        copy.deleteSync();
        NotebookSteward.stewardPageReadHookForTest = (phase) async {
          if (phase == 'reading' && f.existsSync()) f.renameSync(away);
        };
      };
      await expectBusy(code);
      expect(listings, greaterThan(1));
      File(away).renameSync(f.path);
      expect((await tool(code, 'steward_info')).ok, isTrue);
    });

    // Codex R-8: the path of a binder at a drive root ends in a separator.
    Future<String> onDriveRoot() async {
      final folder = await Directory('${root.path}/Drive').create();
      final (drive, remove) = _substDrive(folder.path);
      unmap = remove;
      binderPath = (await nb.addBinder(drive)).path;
      expect(binderPath, drive);
      await nb.setBinderAiAccess(binderPath, AiAccess.open);
      home = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      return olderCode();
    }

    test('R-8: a binder at a drive root: a readable steward page is read, not unreadable', () async {
      final code = await onDriveRoot();
      await nb.reopenForTest(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect((await tool(code, 'steward_info')).ok, isTrue);
    }, skip: !Platform.isWindows);

    test('R-8: a binder at a drive root: a registered conflict-copy page that disappears: busy', () async {
      final code = await onDriveRoot();
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      final copy = pageFile(home).renameSync('$binderPath$home-conflict-0123abcd.canvas');
      await nb.reopenForTest(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(nb.registeredPathForTest(home), endsWith('$home-conflict-0123abcd.canvas'));
      expect((await tool(code, 'steward_info')).ok, isTrue);
      final away = '${root.path}/away.bin';
      NotebookSteward.filesListedHookForTest = (folder) async {
        if (copy.existsSync()) copy.renameSync(away);
      };
      await expectBusy(code);
      File(away).renameSync(copy.path);
      expect((await tool(code, 'steward_info')).ok, isTrue);
    }, skip: !Platform.isWindows);

    test('D: a page being removed that can\'t be read refuses, even after the box was retired', () async {
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      nb.current!.delete(box);
      await nb.flush();
      expect(savedBinder().steward!.migratedFrom!.retired, isTrue);
      final f = pageFile(away);
      final bytes = f.readAsBytesSync();
      NotebookSteward.filesListedHookForTest = (folder) async {
        f.writeAsStringSync('{ not a page');
      };
      await expectLater(nb.delete(away), throwsA(isA<NotebookException>()));
      NotebookSteward.filesListedHookForTest = null;
      f.writeAsBytesSync(bytes);
    });

    test('the switch owed is never read from a box whose type is off', () async {
      final (box, _) = await olderBox();
      await nb.prepareStewardSettings(binderPath);
      final b = savedBinder();
      binderFile().writeAsStringSync(b.withSteward(b.steward!.withClosedWrites(false).json).write());
      final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
      nb.current!.replaceBoxData({box: codec.decode(boxData(home, box).withClosedWrites(false).json, stewardBoxVersion)});
      await nb.flush();
      await nb.setBoxType(home, stewardBoxTypeId, false);
      await nb.flush();
      await nb.reopenForTest(binderPath);
      await settleNotebooks(notebooks: [nb]);
      NotebookSteward.settleRunsForTest = 0;
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(NotebookSteward.settleRunsForTest, 0, reason: 'no switch is owed from a box that is not decoded');
      expect(savedBinder().steward!.migratedFrom!.closedWrites, isTrue, reason: 'nothing read from the switched-off box');
    });

    group('Codex R-3: the badge follows the saved inbox', () {
      Future<String> withInbox() async {
        final code = await nb.connectBinderSteward(binderPath, 'Mine');
        await nb.stewardView(binderPath);
        await settleNotebooks(notebooks: [nb]);
        expect(nb.stewardBadgeOf(binderPath).count, 0);
        return code;
      }

      Future<void> until(bool Function() ok) async {
        for (var i = 0; i < 100 && !ok(); i++) {
          await realIoPause(20);
          await settleNotebooks(notebooks: [nb]);
        }
      }

      test('an entry added over the link', () async {
        final code = await withInbox();
        expect((await tool(code, 'add_inbox_entry', {'text': 'Linked', 'type': 'finding'})).ok, isTrue);
        await until(() => nb.stewardBadgeOf(binderPath).count == 1);
        expect(nb.stewardBadgeOf(binderPath).count, 1);
      });

      test('an entry that arrives by sync', () async {
        await withInbox();
        final kept = boxOf(stewardInboxTypeId)!;
        await nb.open(await nb.createPage(binderPath: binderPath));
        await nb.flush();
        final p = disk(home);
        final b = p.node(kept)! as BoxRecord;
        final d = StewardInboxData.decode(b.data!.decode()).withEntry(entryJson('Synced'));
        pageFile(home).writeAsStringSync(
          writePage(p.replaceNode(b.withContent(data: RawJson.encode(d.json), dataVersion: stewardInboxVersion, snapshotText: '', newRev: 'r9'))),
        );
        await nb.checkFile(pageFile(home).path);
        await until(() => nb.stewardBadgeOf(binderPath).count == 1);
        expect(nb.stewardBadgeOf(binderPath).count, 1);
        expect(nb.stewardViewOf(binderPath)!.inbox!.data.entries.map((e) => e.text), contains('Synced'));
      });

      test('a deferral that runs out', () async {
        final code = await withInbox();
        expect((await tool(code, 'add_inbox_entry', {'text': 'Later', 'type': 'finding'})).ok, isTrue);
        await nb.stewardView(binderPath);
        final id = nb.stewardViewOf(binderPath)!.inbox!.data.entries.single.id;
        // Far ahead first: a slow machine mustn't be past it when the count is read.
        await nb.deferStewardEntry(binderPath, id, DateTime.now().add(const Duration(days: 1)));
        await nb.stewardView(binderPath);
        expect(nb.stewardBadgeOf(binderPath).count, 0);
        await nb.deferStewardEntry(binderPath, id, DateTime.now().add(const Duration(milliseconds: 600)));
        await until(() => nb.stewardBadgeOf(binderPath).count == 1);
        expect(nb.stewardBadgeOf(binderPath).count, 1);
      });
    });
  });

  group('round 3', () {
    test('E: a stray page temporary beside a deleted page blocks nothing', () async {
      final (box, _) = await olderBox();
      await nb.connectSteward(box, 'New');
      final gone = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      // A save that crashed left its temporary; the page was deleted later.
      File('${pageFile(gone).path}.1796798159844180-7.tmp').writeAsStringSync('{"partial');
      await userDelete(pageFile(gone));
      // An older build deleted the migrated box: rule 4's state, not blocked.
      final p = disk(home).removeNode(box);
      pageFile(home).writeAsStringSync(writePage(p));
      await nb.reopenForTest(binderPath);
      final e = (await nb.stewardView(binderPath, settle: false))!.effective;
      expect(e, isA<StewardInBinder>());
      expect((e as StewardInBinder).deletedByOlder, isTrue);
    });

    test('F: deleting a page that can\'t be read succeeds while the box is found elsewhere', () async {
      await olderBox();
      await nb.prepareStewardSettings(binderPath);
      final away = await nb.createPage(binderPath: binderPath);
      await nb.open(home);
      await nb.flush();
      final f = pageFile(away);
      // The steward lists a stub of its name, a file it can't read; the stub
      // is gone again before the delete itself.
      final stub = File('$binderPath/.$away.canvas.icloud')..writeAsStringSync('stub');
      NotebookSteward.filesListedHookForTest = (folder) async {
        if (stub.existsSync()) stub.deleteSync();
      };
      await nb.delete(away);
      NotebookSteward.filesListedHookForTest = null;
      expect(f.existsSync(), isFalse, reason: 'deleted');
    });

    test('H: a change in a sibling folder whose name starts the same reads nothing again', () async {
      await nb.connectBinderSteward(binderPath, 'Mine');
      await nb.stewardView(binderPath);
      final sibling = (await nb.addBinder((await Directory('${binderPath}2').create()).path)).path;
      await nb.open(await nb.createPage(binderPath: sibling));
      await settleNotebooks(notebooks: [nb]);
      NotebookSteward.refreshedForTest = [];
      addTearDown(() => NotebookSteward.refreshedForTest = null);
      nb.current!.insertBox(createBox(nb.modules.codecs.codecFor(stewardInboxTypeId)!, const Bounds(0, 0, 200, 80)));
      await nb.flush();
      await realIoPause(200);
      await settleNotebooks(notebooks: [nb]);
      expect(NotebookSteward.refreshedForTest, isNot(contains(binderPath)));
    });
  });

  group('Codex R-2: Binder settings after a saved change', () {
    Future<T> io<T>(WidgetTester t, Future<T> Function() f) async => (await t.runAsync(f)) as T;

    Future<void> tap(WidgetTester t, Key key) async {
      await t.runAsync(() async {
        await t.tap(find.byKey(key));
        await realIoPause(80);
        await settleNotebooks(notebooks: [nb]);
      });
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
    }

    testWidgets('default level, curation, rules and closed writes show what was saved', (t) async {
      t.view.physicalSize = const Size(1000, 4000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await io(t, () => nb.connectBinderSteward(binderPath, 'Mine'));
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SettingsPanel.binder(notebook: nb, binderPath: binderPath))));
      await t.pump();
      bool chip(String k) => t.widget<ChoiceChip>(find.byKey(ValueKey(k))).selected;
      expect(t.widget<TextButton>(find.byKey(const ValueKey('steward-apply-level'))).onPressed, isNull);
      await tap(t, const ValueKey('steward-level-write'));
      await pumpRealUntil(t, () => chip('steward-level-write'), 'the level to be saved');
      expect(chip('steward-level-write'), isTrue);
      expect(t.widget<TextButton>(find.byKey(const ValueKey('steward-apply-level'))).onPressed, isNotNull);
      expect(find.byKey(const ValueKey('steward-layout-managed')), findsNothing);
      final closed = t.widget<SwitchListTile>(find.byKey(const ValueKey('steward-closed-writes'))).value;
      await tap(t, const ValueKey('steward-closed-writes'));
      await pumpRealUntil(t, () => t.widget<SwitchListTile>(find.byKey(const ValueKey('steward-closed-writes'))).value != closed, 'the switch to be saved');
      expect(t.widget<SwitchListTile>(find.byKey(const ValueKey('steward-closed-writes'))).value, !closed);
      await t.enterText(find.byKey(const ValueKey('steward-rules')), 'File decisions under Plans.');
      await t.pump();
      await tap(t, const ValueKey('steward-rules-save'));
      await pumpRealUntil(t, () => t.widget<TextButton>(find.byKey(const ValueKey('steward-rules-save'))).onPressed == null, 'the rules to be saved');
      expect(t.widget<TextButton>(find.byKey(const ValueKey('steward-rules-save'))).onPressed, isNull, reason: 'saved: nothing to save');
      expect(savedBinder().steward!.defaultLevel, StewardLevel.write);
    });

    testWidgets('round 2, Codex R-3: an entry that arrives shows in the open panel', (t) async {
      t.view.physicalSize = const Size(1000, 4000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final code = await io(t, () => nb.connectBinderSteward(binderPath, 'Mine'));
      await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
      await t.pump();
      await io(t, () => nb.stewardView(binderPath));
      await t.pump();
      expect(find.text('Arrived over the link'), findsNothing);
      await io(t, () => tool(code, 'add_inbox_entry', {'text': 'Arrived over the link', 'type': 'finding'}));
      for (var i = 0; i < 50 && find.text('Arrived over the link').evaluate().isEmpty; i++) {
        await t.runAsync(() async {
          await realIoPause(20);
          await settleNotebooks(notebooks: [nb]);
        });
        await t.pump();
      }
      expect(find.text('Arrived over the link'), findsOneWidget);
    });

    testWidgets('Delete… shows the box it names; Cancel keeps it', (t) async {
      t.view.physicalSize = const Size(1000, 4000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final code = await io(t, () => nb.connectBinderSteward(binderPath, 'Mine'));
      final note = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(note);
      await io(t, () => nb.flush());
      await io(t, () => tool(code, 'request_delete', {'page_id': home, 'box_id': note.id, 'reason': 'old'}));
      final view = (await io(t, () => nb.stewardView(binderPath, settle: false)))!;
      final entry = view.inbox!.data.entries.single.id;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
      await t.pump();
      await t.runAsync(() => t.tap(find.byKey(ValueKey('steward-entry-$entry-delete'))));
      await pumpRealUntil(t, () => find.textContaining('The steward asks to delete').evaluate().isNotEmpty, 'the question');
      await t.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('The steward asks to delete'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('steward-delete-cancel')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.runAsync(() => realIoPause(50));
      expect(nb.current!.page.node(note.id), isNotNull);
      await io(t, () => settleNotebooks(notebooks: [nb]));
    });
  });

  group('a box marked encrypted is not read or written for the steward (R-2 of 2026-12-29)', () {
    // The inbox box on [home] (or its box of type [typeId]), marked encrypted as
    // another build writes it.
    void markInbox([String typeId = stewardInboxTypeId]) {
      final p = disk(home);
      final b = p.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == typeId);
      final marked = readNode(RawJson.trusted(b.toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,')), fallbackId: b.id);
      expect(isEncryptedBox(marked as BoxRecord), isTrue);
      pageFile(home).writeAsStringSync(writePage(p.replaceNode(marked)));
    }

    // An entry in the inbox on [home], with another page open: its id.
    Future<String> entryOnClosedPage() async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(code, 'add_inbox_entry', {'text': 'Entry', 'type': 'finding'})).ok, isTrue);
      final entry = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.entries.single.id;
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      return entry;
    }

    test('a marked inbox box is not decoded', () async {
      await entryOnClosedPage();
      markInbox();
      await nb.reopenForTest(binderPath);
      final view = (await nb.stewardView(binderPath, settle: false))!;
      expect(view.inboxes, hasLength(1));
      expect(view.inbox, isNull);
    });

    test('a mark landing while the inbox is being written stops the write', () async {
      final entry = await entryOnClosedPage();
      var landed = false;
      String? after;
      nb.syncHook = (point, path) async {
        if (landed || point != 'closed-update-read' || !path.endsWith('$home.canvas')) return;
        landed = true;
        markInbox();
        after = pageFile(home).readAsStringSync();
      };
      await expectLater(nb.markStewardEntryHandled(binderPath, entry), throwsA(isA<NotebookException>()));
      expect(landed, isTrue);
      expect(pageFile(home).readAsStringSync(), after);
    });

    // Sync marks [home]'s inbox (or its box of type [typeId]) right before its text
    // is read for the write: the page's text as sync left it.
    String? Function() markBeforeRead([String typeId = stewardInboxTypeId]) {
      String? after;
      onRead = (id) {
        if (id != home || after != null) return;
        markInbox(typeId);
        after = pageFile(home).readAsStringSync();
      };
      return () => after;
    }

    final refused = throwsA(isA<NotebookException>().having((e) => e.message, 'message', "The inbox couldn't be changed."));

    final actions = <String, Future<void> Function(String entry)>{
      'Route': (e) => nb.routeStewardEntry(binderPath, e, nb.currentId!),
      'Defer': (e) => nb.deferStewardEntry(binderPath, e, DateTime.utc(2027)),
      'Mark handled': (e) => nb.markStewardEntryHandled(binderPath, e),
    };
    actions.forEach((name, act) {
      test('a mark landing before the inbox is read for $name: the action fails, nothing is written', () async {
        final entry = await entryOnClosedPage();
        final after = markBeforeRead();
        await expectLater(act(entry), refused);
        expect(after(), isNotNull, reason: 'the mark landed');
        expect(pageFile(home).readAsStringSync(), after());
      });
    });

    // A note box on the open page, to file into.
    Future<String> note() async {
      final b = createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 600, 300, 40));
      nb.current!.insertBox(b);
      await nb.flush();
      return b.id;
    }

    test('a mark landing before File records its target: it fails, and nothing is appended', () async {
      final entry = await entryOnClosedPage();
      final page = nb.currentId!;
      final box = await note();
      final before = pageFile(page).readAsStringSync();
      final after = markBeforeRead();
      await expectLater(nb.fileStewardEntry(binderPath, entry, page: page, box: box), refused);
      await nb.flush();
      expect(after(), isNotNull, reason: 'the mark landed');
      expect(pageFile(home).readAsStringSync(), after());
      expect(pageFile(page).readAsStringSync(), before);
    });

    test('a mark landing before File finishes: it fails, and the entry isn\'t said to be filed', () async {
      final entry = await entryOnClosedPage();
      final page = nb.currentId!;
      final box = await note();
      late String? Function() after;
      NotebookSteward.fileStepHookForTest = (step) async {
        if (step == 'ii') after = markBeforeRead();
      };
      await expectLater(nb.fileStewardEntry(binderPath, entry, page: page, box: box), refused);
      expect(after(), isNotNull, reason: 'the mark landed');
      expect(pageFile(home).readAsStringSync(), after());
    });

    // What File meets after its target is recorded, each of which clears it.
    final lost = <String, NotedPage Function(NotedPage p, BoxRecord b)>{
      'is gone': (p, b) => p.removeNode(b.id),
      'holds a note of an unknown shape': (p, b) => p.replaceNode(
        b.withContent(data: RawJson.encode({'document': {'type': 'page', 'children': 'other'}}), dataVersion: 1, snapshotText: '', newRev: 'r9'),
      ),
    };
    lost.forEach((name, change) {
      test('a mark landing before File clears a target that $name: it fails, nothing is written', () async {
        final entry = await entryOnClosedPage();
        final page = nb.currentId!;
        final box = await note();
        late String? Function() after;
        NotebookSteward.fileStepHookForTest = (step) async {
          final c = nb.current!;
          c.applyExternal(change(c.page, c.page.node(box)! as BoxRecord));
          await nb.flush();
          after = markBeforeRead();
        };
        await expectLater(nb.fileStewardEntry(binderPath, entry, page: page, box: box), refused);
        expect(after(), isNotNull, reason: 'the mark landed');
        expect(pageFile(home).readAsStringSync(), after());
      });
    });

    test('File finishes into the target another device recorded meanwhile, not a second one', () async {
      final entry = await entryOnClosedPage();
      final page = nb.currentId!;
      final mine = await note(), theirs = await note();
      var landed = false;
      onRead = (id) {
        if (id != home || landed) return;
        landed = true;
        final p = disk(home);
        final b = p.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == stewardInboxTypeId);
        final codec = nb.modules.codecs.codecFor(stewardInboxTypeId)!;
        final d = (codec.decode(b.data!.decode(), b.dataVersion)! as StewardInboxData).withFiling(entry, page, theirs);
        pageFile(home).writeAsStringSync(writePage(p.replaceNode(commitBox(b, codec, d, device: 'other', at: 5))));
      };
      await nb.fileStewardEntry(binderPath, entry, page: page, box: mine);
      expect(landed, isTrue);
      await nb.flush();
      String text(String id) => (disk(page).node(id)! as BoxRecord).data!.text;
      expect((text(mine).contains(entry), text(theirs).contains(entry)), (false, true));
      final done = (await nb.stewardView(binderPath, settle: false))!.inbox!.data.findEntry(entry)!;
      expect(done.filed, (page: page, box: theirs));
    });

    test('an entry another device filed meanwhile is not filed again', () async {
      final entry = await entryOnClosedPage();
      final page = nb.currentId!;
      final box = await note();
      final before = pageFile(page).readAsStringSync();
      var landed = false;
      onRead = (id) {
        if (id != home || landed) return;
        landed = true;
        final p = disk(home);
        final b = p.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == stewardInboxTypeId);
        final codec = nb.modules.codecs.codecFor(stewardInboxTypeId)!;
        final d = (codec.decode(b.data!.decode(), b.dataVersion)! as StewardInboxData).finishFiled(entry, page, null);
        pageFile(home).writeAsStringSync(writePage(p.replaceNode(commitBox(b, codec, d, device: 'other', at: 5))));
      };
      await expectLater(nb.fileStewardEntry(binderPath, entry, page: page, box: box), throwsA(isA<NotebookException>()));
      expect(landed, isTrue);
      await nb.flush();
      expect(pageFile(page).readAsStringSync(), before);
    });

    test('a mark landing before the older box is mirrored: its switch is not recorded as written', () async {
      await olderBox();
      await nb.prepareStewardSettings(binderPath);
      await nb.setBinderStewardClosedWrites(binderPath, true);
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      final b = savedBinder();
      binderFile().writeAsStringSync(
        b.withSteward(b.steward!.withRevoked([newAiToken().id]).withClosedWrites(false).json).write(),
      );
      await nb.reopenForTest(binderPath);
      final after = markBeforeRead(stewardBoxTypeId);
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      expect(after(), isNotNull, reason: 'the mark landed');
      expect(pageFile(home).readAsStringSync(), after());
      expect(savedBinder().steward!.migratedFrom!.closedWrites, isTrue, reason: '(c) waits for (b)');
    });
  });
}
