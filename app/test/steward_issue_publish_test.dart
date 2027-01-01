// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'package:noted_mcp/noted_mcp.dart';

import 'support/alias_helpers.dart';
import 'support/gate_store.dart';
import 'support/held_reads.dart';
import 'support/io_trace.dart' show openFilesStay;
import 'support/real_io.dart';
import 'support/notebook_folder.dart';
import 'support/spy_ai_module.dart';
import 'support/user_move.dart';

// A steward's Writer code is issued by publishing the page file first, and
// nothing is committed in memory before that (run 2026-12-07-03, task 1;
// design note revision 3.3, part B "On Allow", "Removals", "Test seams" and
// "Reads honor the tombstones"). The request is answered by its cutoff
// (`timings.deadline` minus 5 s) with every code recorded by then.

// A short deadline makes the cutoff 2 s after the request began; an answer that
// is not late arrives well inside [bound].
const Duration kDeadline = Duration(seconds: 7);
const Duration bound = Duration(seconds: 5);

/// Fails its next [failures] saves, as a store that is busy for a moment.
class FlakyAliasStore extends InProcessAliasStore {
  FlakyAliasStore(super.dir);

  int failures = 0;
  String? refused; // the code of the last failed save

  @override
  AiAliasSave save(String name, String code, {String? replacesCodeId}) {
    if (failures > 0) {
      failures--;
      refused = code;
      return AiAliasSave.busy;
    }
    return super.save(name, code, replacesCodeId: replacesCodeId);
  }
}

/// Link timings whose deadline a test changes between requests.
class SwitchableTimings extends AiLinkTimings {
  @override
  Duration get deadline => current;

  Duration current = const AiLinkTimings().deadline;
}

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

  Future<void> boot({AiLinkTimings timings = const AiLinkTimings(), ModuleRegistry Function()? modules, AiAliasStore Function(Directory dir)? aliasStore, Duration backoffFirst = const Duration(seconds: 2), Duration busyReadWindow = const Duration(seconds: 10)}) async {
    root = await Directory.systemTemp.createTemp('noted_steward_issue');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data, aliasStore: aliasStore?.call(aliasFolderOf(data)) ?? InProcessAliasStore(aliasFolderOf(data)));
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
      backoffFirst: backoffFirst,
      busyReadWindow: busyReadWindow,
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
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    booted = true;
  }

  tearDown(() async {
    debugPublishAsAndroid = null;
    nonLinkPublisher = null;
    if (!booted) return;
    booted = false;
    nb.syncHook = null;
    nb.asideDeleteHookForTest = null;
    nb.mergeOpenFailsForTest = null;
    for (final g in gates) {
      g.afterSaveOnce = null;
      g.afterNewOnce = null;
      g.failReplace = null;
    }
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

  Future<String> makeAi(String code, {String? page}) async {
    final r = await tool(code, 'create_ai_box', {'page_id': page ?? p1});
    expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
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

  // Whether an answer after [elapsed] can be the cutoff's work: a question with
  // less than `minShown` left to the cutoff is already not shown.
  bool ranIntoCutoff(Duration elapsed, Duration deadline) => elapsed >= deadline - AiLinkAuthority.cutoffMargin - AiLinkAuthority.minShown;

  // `busy` for the whole request, or for every box of it.
  bool allBusy(AiLinkResponse r) => switch (r) {
    AiLinkError(:final code) => code == AiLinkCode.busy,
    AiLinkStewardDone(:final result) => (result['codes']! as List).every((e) => (e as Map)['refused'] == 'busy'),
    _ => false,
  };

  // Sends a request that is to be cut on the short [deadline]; the normal one is
  // back once it got as far as the test needs ([reached], else any answer but
  // `busy` for the whole request). A request that ran into its cutoff before
  // that, on a loaded machine, is sent again; any other answer before it fails.
  // [sw] times the one that got there.
  Future<({Future<AiLinkResponse> answer, Stopwatch sw})> startCut(SwitchableTimings timings, String code, Map<String, Object?> args, {bool Function()? reached, Duration deadline = kDeadline}) async {
    final giveUp = DateTime.now().add(const Duration(seconds: 30));
    while (true) {
      timings.current = deadline;
      final sw = Stopwatch()..start();
      AiLinkResponse? got;
      final answer = ask(code, args).then((r) {
        sw.stop();
        return got = r;
      });
      while (got == null && !(reached?.call() ?? false)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final r = got;
      final early = reached != null ? !reached() : r is AiLinkError && r.code == AiLinkCode.busy;
      if (!early) {
        timings.current = const AiLinkTimings().deadline;
        return (answer: answer, sw: sw);
      }
      if (!allBusy(r!) || !ranIntoCutoff(sw.elapsed, deadline) || DateTime.now().isAfter(giveUp)) {
        fail('answered after ${sw.elapsed} without getting as far as the test needs: ${r is AiLinkError ? '${r.code} ${r.message}' : (r as AiLinkStewardDone).result}');
      }
    }
  }

  List<Map<String, Object?>> codesOf(AiLinkResponse r) {
    expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    return withCodes(service, [for (final e in (r as AiLinkStewardDone).result['codes']! as List) (e as Map).cast<String, Object?>()]);
  }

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

  Future<AiLinkResponse> read(String token, String box) =>
      nb.handleAiLink(AiLinkAccess(code: token, session: 's3', app: 'Chat', action: AiLinkAction.readBox, target: box));

  NotedToolbox closedToolbox() => NotedToolbox(
    data,
    session: 'c',
    app: 'Chat',
    greetingTimeout: const Duration(milliseconds: 300),
    responseTimeout: const Duration(seconds: 5),
  );

  String canon(Object? v) => jsonEncode(v);

  // What a held step waits for. A test that fails before it lets go must not leave
  // the notebook waiting: the tear-down would then fail as well, after its whole limit.
  Completer<void> heldAtMostToTheEnd() {
    final c = Completer<void>();
    addTearDown(() {
      if (!c.isCompleted) c.complete();
    });
    return c;
  }

  // Holds the issuing job when it has read the page file (before its last
  // check), or at the end of the publish.
  ({Completer<void> reached, Completer<void> release}) holdRead(String page, {Object? thenThrow}) {
    final reached = Completer<void>();
    final release = heldAtMostToTheEnd();
    nb.syncHook = (point, path) async {
      if (point != 'closed-update-read' || !path.contains(page) || reached.isCompleted) return;
      reached.complete();
      await release.future;
      if (thenThrow != null) throw thenThrow;
    };
    return (reached: reached, release: release);
  }

  // Holds the tail of the publish: after the new file landed, before the old
  // one is dropped.
  ({Completer<void> reached, Completer<void> release}) holdTail(String page) {
    final reached = Completer<void>();
    final release = heldAtMostToTheEnd();
    nb.syncHook = (point, path) async {
      if (point != 'closed-update-read' || !path.contains(page) || reached.isCompleted) return;
      nb.asideDeleteHookForTest = (_) async {
        nb.asideDeleteHookForTest = null;
        reached.complete();
        await release.future;
      };
    };
    return (reached: reached, release: release);
  }

  Future<void> until(Completer<void> c) => c.future.timeout(const Duration(seconds: 20));

  bool refused(AiLinkResponse r) => r is AiLinkError;

  AiLinkCode codeOf(AiLinkResponse r) => (r as AiLinkError).code;

  // The page text as the file holds it, the way a sync client's replacement
  // would: the box with a paragraph typed into it, its rev unchanged.
  String typedInto(String text, String box, {bool sameRev = true}) {
    final page = readPage(text);
    final b = page.node(box)! as BoxRecord;
    final d = (b.data!.decode()! as Map).cast<String, Object?>();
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
    final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
    final data = codec.decode({...d, 'document': doc}, 1);
    final record = sameRev
        ? b.withContent(
            data: RawJson.encode(codec.encode(data)),
            dataVersion: codec.dataVersion,
            snapshotText: codec.snapshotText(data),
            newRev: b.rev ?? 'r',
            device: 'PC-B',
            at: 99,
          )
        : commitBox(b, codec, data, device: 'PC-B', at: 99);
    return writePage(page.replaceNode(record));
  }

  // 2026-12-23 area-invariants R-5.
  group('the box on screen replaced by one this build may not read, while its code is issued', () {
    for (final last in [false, true]) {
      for (final (what, version, allowed) in [('of a newer data version', 99, true), if (last) ('on a page that disallows AI boxes', 1, false)]) {
        test('$what, ${last ? 'before the last check' : 'before the file is judged'}: busy, nothing is published, and its data is never parsed', () async {
          await boot();
          final code = await connected();
          final box = await makeAi(code);
          await nb.flush();
          final file = File('$binderPath/$p1.canvas');
          final before = file.readAsBytesSync();
          final parsed = <BoxRecord>[];
          Notebook.boxParsedForTest = parsed.add;
          addTearDown(() => Notebook.boxParsedForTest = null);
          var swapped = false;
          void swap() {
            if (swapped) return;
            swapped = true;
            final c = nb.current!;
            final b = c.page.node(box)! as BoxRecord;
            final other = b.withContent(data: RawJson.parse('{"opaque":1e999}'), dataVersion: version, snapshotText: '', newRev: 'r-opaque', device: 'PC-B', at: 99);
            final page = c.page.replaceNode(other);
            c.applyExternal(allowed ? page : page.withMeta(page.meta.withBoxType(aiBoxTypeId, false)), save: false);
          }

          if (last) {
            gates.singleWhere((g) => g.directory.path == binderPath).beforeReplaceOnce = () async => swap();
          } else {
            nb.syncHook = (point, path) async {
              if (point == 'closed-update-read' && path.contains(p1)) swap();
            };
          }

          final entry = codesOf(await ask(code, one(p1, box))).single;

          expect(swapped, isTrue);
          expect(entry['refused'], 'busy', reason: '$entry');
          expect(file.readAsBytesSync(), before, reason: 'nothing was published');
          expect(parsed, isNotEmpty, reason: 'the box of the file is read');
          expect([for (final b in parsed) if (b.data!.text.contains('opaque')) b.id], isEmpty);
        });
      }
    }
  });
  group('round-3 R-1: the answer is bounded by the cutoff and carries what was recorded', () {
    test('a publish stalled before its last check, on an open page: busy within the bound; the old Writer, the file and the screen are unchanged afterwards', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await nb.flush();
      final fileBefore = File('$binderPath/$p1.canvas').readAsBytesSync();
      final screenBefore = canon(nb.current!.boxSettingsOf(box));
      final h = holdRead(p1);
      final (:answer, :sw) = await startCut(timings, code, one(p1, box), reached: () => h.reached.isCompleted);
      final entry = codesOf(await answer).single;
      expect(entry['refused'], 'busy', reason: '$entry');
      expect(sw.elapsed, lessThan(bound));
      h.release.complete();
      await nb.flush(); // the job ends
      expect(File('$binderPath/$p1.canvas').readAsBytesSync(), fileBefore, reason: 'nothing was published');
      expect(canon(nb.current!.boxSettingsOf(box)), screenBefore, reason: 'the screen is unchanged');
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the old Writer is still accepted');
    });

    test('the same on a closed page', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await nb.flush();
      final fileBefore = File('$binderPath/$p2.canvas').readAsBytesSync();
      final h = holdRead(p2);
      final (:answer, :sw) = await startCut(timings, code, one(p2, box), reached: () => h.reached.isCompleted);
      final entry = codesOf(await answer).single;
      expect(entry['refused'], 'busy');
      expect(sw.elapsed, lessThan(bound));
      h.release.complete();
      await nb.flush();
      expect(File('$binderPath/$p2.canvas').readAsBytesSync(), fileBefore);
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('a batch whose second box stalls in its read: the answer comes within the bound with the first box\'s code', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final p3 = await nb.createPage(binderPath: binderPath);
      await nb.open(p1);
      final a = await makeAi(code, page: p2);
      final b = await makeAi(code, page: p3);
      await nb.flush();
      final h = holdRead(p3);
      final (:answer, :sw) = await startCut(timings, code, {'boxes': [one(p2, a), one(p3, b)]}, reached: () => h.reached.isCompleted);
      final r = codesOf(await answer);
      expect(sw.elapsed, lessThan(bound));
      expect(r[0]['code'], isA<String>());
      expect(r[1]['refused'], 'busy');
      h.release.complete();
      await nb.flush();
      expect(await write(r[0]['code']! as String, a, AiLinkMode.append), isA<AiLinkWritten>());
      expect((await settingsOf(p3, b)).access, isNull, reason: 'the stalled box was not changed');
    });

    test('a slow aside cleanup held past the cutoff: the answer is bounded, and the alias is saved once the cleanup ends', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      final h = holdTail(p2);
      final args = one(p2, box);
      final (:answer, :sw) = await startCut(timings, code, args, reached: () => h.reached.isCompleted);
      final entry = codesOf(await answer).single;
      expect(sw.elapsed, lessThan(bound));
      expect(entry['refused'], 'busy', reason: '$entry');
      expect(entry['message'], contains('Not confirmed'));
      h.release.complete();
      await realIoUntil(() => service.aliases!.read().named(args['alias']! as String) != null, 'the alias to be saved once the cleanup ended');
      final held = service.aliases!.read().named(args['alias']! as String);
      expect(held, isNotNull, reason: 'saved when the cleanup let the issue end');
      await nb.flush();
      expect(await write(held!.code, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('an alias that cannot be saved after the cutoff: the answer was Not confirmed, and the code is revoked once the cleanup ends', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings, aliasStore: FailingSaveAliasStore.new);
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      final h = holdTail(p2);
      final cut = await startCut(timings, code, one(p2, box), reached: () => h.reached.isCompleted);
      final entry = codesOf(await cut.answer).single;
      expect(entry['message'], contains('Not confirmed'), reason: '$entry');
      h.release.complete();
      Set<String> revokedOnDisk() {
        try {
          final b = readPage(File('$binderPath/$p2.canvas').readAsStringSync()).node(box)! as BoxRecord;
          return BoxSettings.read(settingsOfData((b.data!.decode()! as Map).cast<String, Object?>()))!.access?.revoked ?? <String>{};
        } on FileSystemException {
          return <String>{}; // the page is being replaced right now
        }
      }

      await realIoUntil(() => revokedOnDisk().isNotEmpty, 'the code nobody holds to be revoked once the cleanup ended');
      final revoked = revokedOnDisk();
      expect(revoked, hasLength(1), reason: 'the code nobody holds was revoked, though the request had ended');
      expect(service.aliases!.read().aliases, isEmpty);
    });

    test('a throw after the publish: the code is still returned', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        for (final g in gates) {
          g.afterSaveOnce = () async => throw const FileSystemException('lock release failed');
        }
      };
      final entry = codesOf(await ask(code, one(p2, box))).single;
      expect(entry['code'], isA<String>(), reason: '$entry');
      await nb.flush();
      expect(await write(entry['code']! as String, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('a throw in the aside cleanup: the code is still returned', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      nb.syncHook = (point, path) async {
        if (point == 'closed-update-read' && path.contains(p2)) {
          nb.asideDeleteHookForTest = (_) async => throw StateError('aside');
        }
      };
      final entry = codesOf(await ask(code, one(p2, box))).single;
      expect(entry['code'], isA<String>(), reason: '$entry');
    });
  });

  group('round-3 R-2: nothing is ever taken back', () {
    test('a Writer issued in the panel while the publish is held: busy; the steward\'s code lands, A is refused; then C is issued and only C is live', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final a = await service.connect(box, role: AiCodeRole.writer, label: 'A');
      expect(await write(a, box, AiLinkMode.append), isA<AiLinkWritten>());
      await nb.flush();
      final h = holdRead(p1);
      final args = one(p1, box);
      final request = ask(code, args);
      await until(h.reached);
      await expectLater(
        service.connect(box, role: AiCodeRole.writer, label: 'C'),
        throwsA(isA<AiAccessException>().having((e) => e.message, 'message', aiBoxIssuingText)),
      );
      h.release.complete();
      final b = codesOf(await request).single['code']! as String;
      await nb.flush();
      expect(refused(await write(a, box, AiLinkMode.append)), isTrue, reason: 'A is retired');
      expect(await write(b, box, AiLinkMode.append), isA<AiLinkWritten>());
      final c = await service.connect(box, role: AiCodeRole.writer, label: 'C');
      expect(refused(await write(b, box, AiLinkMode.append)), isTrue, reason: 'the steward\'s code is retired by C');
      expect(refused(await write(a, box, AiLinkMode.append)), isTrue);
      expect(await write(c, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('the same with the held publish failing: A is still live and no settings changed at any point', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final a = await service.connect(box, role: AiCodeRole.writer, label: 'A');
      await nb.flush();
      final before = canon(nb.current!.boxSettingsOf(box));
      final h = holdRead(p1, thenThrow: Exception('the disk went away'));
      final args = one(p1, box);
      final request = ask(code, args);
      await until(h.reached);
      expect(canon(nb.current!.boxSettingsOf(box)), before, reason: 'nothing committed in memory while the publish is held');
      await expectLater(service.connect(box, role: AiCodeRole.writer, label: 'C'), throwsA(isA<AiAccessException>()));
      h.release.complete();
      final entry = codesOf(await request).single;
      expect(entry['refused'], 'busy', reason: '$entry');
      await nb.flush();
      expect(canon(nb.current!.boxSettingsOf(box)), before);
      expect(await write(a, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'A is still live');
      expect((await settingsOf(p1, box)).access!.revoked, isEmpty);
    });
  });

  group('published first, and the screen takes it in only by absorbing', () {
    test('a rename of the open page while the publish is held: the title survives the publish, the autosave and a reload, and is the tree\'s title', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      await nb.flush();
      final h = holdRead(p1);
      final args = one(p1, box);
      final request = ask(code, args);
      await until(h.reached);
      await nb.rename(p1, 'Renamed during the issue');
      h.release.complete();
      expect(codesOf(await request).single['code'], isA<String>());
      await nb.flush();
      expect(nb.pageTitleOf(p1), 'Renamed during the issue', reason: 'the tree');
      expect(readPage(File('$binderPath/$p1.canvas').readAsStringSync()).meta.title, 'Renamed during the issue', reason: 'the file');
      await nb.open(p2);
      await nb.open(p1);
      expect(nb.current!.page.meta.title, 'Renamed during the issue', reason: 'after a reload');
      expect(BoxSettings.read(nb.current!.boxSettingsOf(box))!.access!.codes, hasLength(1));
    });

    test('a contended publish (the file changes outside the box on every try): busy, not save_failed; nothing retired; the screen unchanged', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await nb.flush();
      final before = canon(nb.current == null ? null : 0);
      var n = 0;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        // Outside the box: the page's title changes, as a sync client would.
        final f = File('$binderPath/$p2.canvas');
        final page = readPage(f.readAsStringSync());
        f.writeAsStringSync(writePage(page.withMeta(page.meta.withTitle('t${n++}'))));
      };
      final entry = codesOf(await ask(code, one(p2, box))).single;
      expect(entry['refused'], 'busy', reason: '$entry');
      expect(before, isNotNull);
      nb.syncHook = null;
      expect((await settingsOf(p2, box)).access?.revoked ?? const <String>[], isEmpty);
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('an open page with unsaved edits in another box: the issue lands, the screen keeps the edits and shows the new settings, the next autosave keeps both', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final other = await makeAi(code);
      await nb.flush();
      final h = holdRead(p1);
      final args = one(p1, box);
      final request = ask(code, args);
      await until(h.reached);
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = ((nb.current!.page.node(other)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
      final doc = Map<String, Object?>.from(d['document']! as Map);
      doc['children'] = [
        ...(doc['children']! as List),
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': 'typed meanwhile'},
            ],
          },
        },
      ];
      expect(nb.current!.replaceBoxData({other: codec.decode({...d, 'document': doc}, 1)}), 1);
      h.release.complete();
      final entry = codesOf(await request).single;
      expect(entry['code'], isA<String>(), reason: '$entry');
      await nb.flush();
      expect(BoxSettings.read(nb.current!.boxSettingsOf(box))!.access!.codes, hasLength(1), reason: 'the screen shows the new settings');
      expect((nb.current!.page.node(other)! as BoxRecord).snapshotText, contains('typed meanwhile'), reason: 'and keeps the edit');
      final onDisk = readPage(File('$binderPath/$p1.canvas').readAsStringSync());
      expect((onDisk.node(other)! as BoxRecord).snapshotText, contains('typed meanwhile'));
      expect(BoxSettings.read(settingsOfData(((onDisk.node(box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>()))!.access!.codes, hasLength(1));
    });

    test('an unsaved edit in the box itself, made during the held publish: busy', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await nb.flush();
      final h = holdRead(p1);
      final args = one(p1, box);
      final request = ask(code, args);
      await until(h.reached);
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = ((nb.current!.page.node(box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
      final doc = Map<String, Object?>.from(d['document']! as Map);
      doc['children'] = [
        ...(doc['children']! as List),
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': 'typed in the box'},
            ],
          },
        },
      ];
      expect(nb.current!.replaceBoxData({box: codec.decode({...d, 'document': doc}, 1)}), 1);
      h.release.complete();
      final entry = codesOf(await request).single;
      expect(entry['refused'], 'busy', reason: '$entry');
      await nb.flush();
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('an editor open in the box: busy before the job', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      await nb.flush();
      nb.current!.setEditing(box, true);
      final entry = codesOf(await ask(code, one(p1, box))).single;
      expect(entry['refused'], 'busy', reason: '$entry');
      expect((await settingsOf(p1, box)).access, isNull);
    });

    test('a pending user save that fails during the request: the code is still returned, with no saved field, the page file holds the entry, the box is not rolled back', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final other = await makeAi(code);
      await nb.flush();
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p1)) return;
        final d = ((nb.current!.page.node(other)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
        nb.current!.replaceBoxData({other: codec.decode(d, 1)});
        nb.asideDeleteHookForTest = (_) async {
          nb.asideDeleteHookForTest = null;
          for (final g in gates) {
            g.failReplace = const FileSystemException('disk full'); // the saves queued behind fail
          }
        };
      };
      final entry = codesOf(await ask(code, one(p1, box))).single;
      expect(entry['code'], isA<String>(), reason: '$entry');
      expect(entry.containsKey('saved'), isFalse);
      for (final g in gates) {
        g.failReplace = null;
      }
      final onDisk = readPage(File('$binderPath/$p1.canvas').readAsStringSync());
      expect(BoxSettings.read(settingsOfData(((onDisk.node(box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>()))!.access!.codes, hasLength(1));
      expect(BoxSettings.read(nb.current!.boxSettingsOf(box))!.access!.codes, hasLength(1), reason: 'not rolled back');
    });

    test('a change to the box content with an equal rev during the prompt: conflict (0199)', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      decide = (_) async {
        file.writeAsStringSync(typedInto(file.readAsStringSync(), box));
        return true;
      };
      final entry = codesOf(await ask(code, one(p2, box))).single;
      expect(entry['refused'], 'conflict', reason: '$entry');
      expect(entry['message'], stewardCodesChangedText);
      expect((await settingsOf(p2, box)).access, isNull);
    });
  });

  group('the issuing mark', () {
    // The job is stalled in its tail (after the new file landed), or throws
    // after the publish.
    Future<({String code, String box, String a, String b, String alias, Completer<void> release, Future<AiLinkResponse> request})> stalledTail() async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code);
      final a = await service.connect(box, role: AiCodeRole.writer, label: 'A');
      expect(await write(a, box, AiLinkMode.append), isA<AiLinkWritten>());
      await nb.flush();
      final h = holdTail(p1);
      final args = one(p1, box);
      final cut = await startCut(timings, code, args, reached: () => h.reached.isCompleted);
      await until(h.reached);
      return (code: code, box: box, a: a, b: '', alias: args['alias']! as String, release: h.release, request: cut.answer);
    }

    test('the tail held past the cutoff: the panel\'s connect is busy, A is refused on read_box and write_box, and afterwards only the steward\'s code is live', () async {
      final s = await stalledTail();
      final entry = codesOf(await s.request).single; // answered at the cutoff
      expect(entry['message'], contains('Not confirmed'), reason: 'the alias is saved once the tail ends');
      await expectLater(
        service.connect(s.box, role: AiCodeRole.writer, label: 'C'),
        throwsA(isA<AiAccessException>().having((e) => e.message, 'message', aiBoxIssuingText)),
        reason: 'the mark outlives the request',
      );
      expect(refused(await write(s.a, s.box, AiLinkMode.append)), isTrue, reason: 'A on write_box during the tail');
      expect(refused(await read(s.a, s.box)), isTrue, reason: 'A on read_box during the tail');
      s.release.complete();
      await nb.flush();
      expect(refused(await write(s.a, s.box, AiLinkMode.append)), isTrue);
      await realIoUntil(() => service.aliases!.read().named(s.alias) != null, 'the alias to be saved once the tail ended');
      final token = service.aliases!.read().named(s.alias)!.code;
      expect(await write(token, s.box, AiLinkMode.append), isA<AiLinkWritten>());
      final live = (await settingsOf(p1, s.box)).access!;
      expect(live.codes.where((c) => !live.revoked.contains(c.id)).map((c) => c.id), [parseAiToken(token)!.id]);
      await service.connect(s.box, role: AiCodeRole.writer, label: 'C'); // the mark is gone
    });

    test('a second request overlapping the stalled job: busy before the prompt; the panel stays busy and A refused until the job\'s reconciliation', () async {
      final s = await stalledTail();
      codesOf(await s.request);
      asked.clear();
      final again = await ask(s.code, one(p1, s.box));
      expect(codeOf(again), AiLinkCode.busy, reason: 'the box is marked: refused before the question');
      expect(asked, isEmpty);
      await expectLater(service.connect(s.box, role: AiCodeRole.writer, label: 'C'), throwsA(isA<AiAccessException>()));
      expect(refused(await write(s.a, s.box, AiLinkMode.append)), isTrue);
      s.release.complete();
      await nb.flush();
      await service.connect(s.box, role: AiCodeRole.writer, label: 'C');
    });

    test('a marked box refuses busy at each place that asks for its mark: a new question, a write, a read, an older build\'s code, rollover, connect, revoke, expiry and the steward\'s level', () async {
      await boot();
      final code = await connected();
      for (final page in [p1, p2]) {
        final box = await makeAi(code, page: page);
        await nb.open(page); // the code goes into the box's settings
        final a = await service.connect(box, role: AiCodeRole.writer, label: 'A');
        await nb.flush();
        await nb.open(p1);
        final legacy = await service.issue(AiCodeTarget.box(box, page: page), role: AiCodeRole.writer, label: 'legacy');
        final row = service.store.read().code(parseAiToken(legacy)!.id)!;
        await nb.flush();
        final id = parseAiToken(a)!.id;
        final before = File('$binderPath/$page.canvas').readAsStringSync();
        asked.clear();
        final mark = nb.holdIssuingForTest(page, box);
        expect(mark != null, isTrue);
        final where = page == p1 ? 'open page' : 'closed page';
        expect(codeOf(await ask(code, one(page, box))), AiLinkCode.busy, reason: 'request_writer_code, $where');
        expect(asked, isEmpty);
        for (final mode in [AiLinkMode.append, AiLinkMode.replace]) {
          expect(codeOf(await write(a, box, mode)), AiLinkCode.busy, reason: 'write_box ${mode.name}, $where');
        }
        expect(codeOf(await read(a, box)), AiLinkCode.busy, reason: 'read_box, $where');
        await expectLater(nb.aiFindCode(id), throwsA(isA<AiLookupBusy>()), reason: 'aiFindCode, $where');
        expect(await nb.aiLegacyCodeRefusal(row) == AiLinkCode.busy, isTrue, reason: 'aiLegacyCodeRefusal, $where');
        final busy = throwsA(isA<AiAccessException>().having((e) => e.message, 'message', aiBoxIssuingText));
        await expectLater(service.connect(box, role: AiCodeRole.writer, label: 'B').then((_) => null), busy, reason: 'connect, $where');
        await expectLater(nb.aiCommitBoxSettings(box, (c) => c), busy, reason: 'aiCommitBoxSettings, $where');
        await expectLater(service.revoke(parseAiToken(legacy)!.id), busy, reason: 'revoke, $where');
        await expectLater(service.setExpires(parseAiToken(legacy)!.id, null), busy, reason: 'setExpires, $where');
        await expectLater(service.setAskBeforeWrite(box, true), busy, reason: 'setAskBeforeWrite, $where');
        await expectLater(service.setWriterPermission(box, AiWriterPermission.append), busy, reason: 'setWriterPermission, $where');
        await expectLater(service.setClosedWrites(box, true), busy, reason: 'setClosedWrites, $where');
        final busyNb = throwsA(isA<NotebookException>().having((e) => e.message, 'message', aiBoxIssuingText));
        await expectLater(nb.setStewardLevel(box, parseAiToken(code)!.id, StewardLevel.read), busyNb, reason: 'setStewardLevel, $where');
        if (page == p1) await expectLater(nb.setBoxRollover(box, 'off'), busyNb, reason: 'setBoxRollover');
        await nb.flush();
        expect(File('$binderPath/$page.canvas').readAsStringSync() == before, isTrue, reason: 'nothing is written, $where');
        nb.releaseIssuingForTest(mark);
        expect(await write(a, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'and is accepted again, $where');
      }
    });

    test('a page opened while its box is marked: an older build\'s codes stay local, and move into the box at the next open', () async {
      await boot();
      final box = await makeAi(await connected(), page: p2);
      final legacy = parseAiToken(await service.issue(AiCodeTarget.box(box, page: p2), role: AiCodeRole.writer, label: 'legacy'))!.id;
      final steps = <String>[];
      nb.migrationStepForTest = (s) async => steps.add(s);
      final mark = nb.holdIssuingForTest(p2, box);
      expect(mark != null, isTrue);
      await nb.open(p2);
      await nb.flush();
      expect(steps, isEmpty, reason: 'the migration skips the box');
      expect(isMovedToDocument(service.store.read().code(legacy)!), isFalse);
      nb.releaseIssuingForTest(mark);
      await nb.open(p1);
      await nb.open(p2);
      await realIoUntil(() => isMovedToDocument(service.store.read().code(legacy)!), 'the migration');
      await nb.flush();
    });

    test('setStewardLevel, aiCommitBoxSettings (the migration\'s commit) and the panel\'s store fallback are refused busy while the box is marked', () async {
      final s = await stalledTail();
      codesOf(await s.request);
      await expectLater(
        nb.setStewardLevel(s.box, parseAiToken(s.code)!.id, StewardLevel.read),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', aiBoxIssuingText)),
      );
      await expectLater(nb.aiCommitBoxSettings(s.box, (c) => c), throwsA(isA<AiAccessException>()));
      // The store fallback: the box is not on the open page.
      await nb.open(p2);
      await expectLater(
        service.connect(s.box, role: AiCodeRole.writer, label: 'C'),
        throwsA(isA<AiAccessException>().having((e) => e.message, 'message', aiBoxIssuingText)),
      );
      s.release.complete();
      await nb.flush();
    });

    test('a closed-page issue with the page opened during the job, then a panel connect: busy; afterwards only the steward\'s code is live, and the screen shows it', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final a = await service.connect(box, role: AiCodeRole.writer, label: 'A');
      await nb.flush();
      final h = holdRead(p2);
      final request = ask(code, one(p2, box));
      await until(h.reached);
      final opening = nb.open(p2);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await expectLater(service.connect(box, role: AiCodeRole.writer, label: 'C'), throwsA(isA<AiAccessException>()));
      h.release.complete();
      final token = codesOf(await request).single['code']! as String;
      await opening;
      await nb.flush();
      expect(nb.currentId, p2);
      final shown = BoxSettings.read(nb.current!.boxSettingsOf(box))!.access!;
      expect(shown.codes.map((c) => c.id), contains(parseAiToken(token)!.id), reason: 'the screen shows it');
      expect(shown.revoked, contains(parseAiToken(a)!.id));
      expect(refused(await write(a, box, AiLinkMode.append)), isTrue);
      expect(await write(token, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    group('a throw after the publish on an open page, the watcher off', () {
      Future<(String, String, String, String)> throwing() async {
        await boot();
        final code = await connected();
        final box = await makeAi(code);
        final a = await service.connect(box, role: AiCodeRole.writer, label: 'A');
        expect(await write(a, box, AiLinkMode.append), isA<AiLinkWritten>());
        await nb.flush();
        return (code, box, a, '');
      }

      test('the code is returned; A is refused on the screen path before any save, and after a reload', () async {
        final (code, box, a, _) = await throwing();
        nb.syncHook = (point, path) async {
          if (point != 'closed-update-read' || !path.contains(p1)) return;
          for (final g in gates) {
            g.afterSaveOnce = () async => throw const FileSystemException('lock release failed');
          }
        };
        final entry = codesOf(await ask(code, one(p1, box))).single;
        final token = entry['code']! as String;
        expect(refused(await write(a, box, AiLinkMode.append)), isTrue, reason: 'on the screen path, before any save');
        expect(refused(await read(a, box)), isTrue);
        await nb.flush();
        await nb.open(p2);
        await nb.open(p1);
        expect(refused(await write(a, box, AiLinkMode.append)), isTrue, reason: 'after a reload');
        expect(await write(token, box, AiLinkMode.append), isA<AiLinkWritten>());
      });

      test('with the merge failing: A\'s read_box is refused, the page is in save trouble, the mark is kept; closing and reopening the page releases it', () async {
        final (code, box, a, _) = await throwing();
        nb.syncHook = (point, path) async {
          if (point != 'closed-update-read' || !path.contains(p1)) return;
          nb.mergeOpenFailsForTest = () => true;
          for (final g in gates) {
            g.afterSaveOnce = () async => throw const FileSystemException('lock release failed');
          }
        };
        final entry = codesOf(await ask(code, one(p1, box))).single;
        expect(entry['code'], isA<String>());
        await nb.flush();
        expect(refused(await read(a, box)), isTrue, reason: 'A refused on read_box');
        expect(nb.trouble.isTrouble && nb.trouble.pageId == p1, isTrue, reason: 'the page is in save trouble');
        await expectLater(service.connect(box, role: AiCodeRole.writer, label: 'C'), throwsA(isA<AiAccessException>()), reason: 'the mark is kept');
        nb.mergeOpenFailsForTest = null;
        await nb.open(p2);
        await nb.open(p1);
        final c = await service.connect(box, role: AiCodeRole.writer, label: 'C'); // N1: connect works
        await service.revoke(parseAiToken(c)!.id); // and revoke
      });

      test('with the reconciliation read failing: the mark is kept', () async {
        final (code, box, a, _) = await throwing();
        nb.syncHook = (point, path) async {
          if (point != 'closed-update-read' || !path.contains(p1)) return;
          for (final g in gates) {
            g.afterSaveOnce = () async {
              File('$binderPath/$p1.canvas').deleteSync(); // missing: the read fails
              throw const FileSystemException('lock release failed');
            };
          }
        };
        final entry = codesOf(await ask(code, one(p1, box))).single;
        expect(entry['message'], contains('Not confirmed'), reason: 'the file was not read back, so no alias was saved: $entry');
        expect(service.aliases!.read().aliases, isEmpty);
        await expectLater(service.connect(box, role: AiCodeRole.writer, label: 'C'), throwsA(isA<AiAccessException>()));
        expect(refused(await read(a, box)), isTrue);
      });
    });

    test('a failing _absorbKnown after the publish: the page is in save trouble and an AI write with the retired Writer is refused', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code);
      final a = await service.connect(box, role: AiCodeRole.writer, label: 'A');
      await nb.flush();
      nb.syncHook = (point, path) async {
        if (point == 'closed-update-read' && path.contains(p1)) nb.mergeOpenFailsForTest = () => true;
      };
      final entry = codesOf(await ask(code, one(p1, box))).single;
      expect(entry['code'], isA<String>());
      expect(nb.trouble.isTrouble && nb.trouble.pageId == p1, isTrue);
      expect(refused(await write(a, box, AiLinkMode.append)), isTrue);
    });
  });

  group('landed or not: the housekeeping follows the file', () {
    test('a dud from an OS publish that throws after the yes, with an older build\'s Writer: the code is returned, the store row is not revoked, the old Writer is accepted before and after a reload, no ok activity line', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final legacy = await service.issue(AiCodeTarget.box(box, page: p2), role: AiCodeRole.writer, label: 'legacy');
      service.store.approveLocal(parseAiToken(legacy)!.id, grantedUnder: AiGrantedUnder.narrowest, box: box, page: p2);
      expect(await write(legacy, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'before');
      await nb.flush();
      final original = File('$binderPath/$p2.canvas').readAsStringSync();
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        // The next read of the page is the revocation's, which the OS lets land.
        if (debugPublishAsAndroid != null) {
          debugPublishAsAndroid = null;
          nonLinkPublisher = null;
          return;
        }
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) {
          hook?.call(); // the last check said yes
          File(to).writeAsStringSync(original); // the file as it was: the OS publish lost
          throw const FileSystemException('the OS refused the publish');
        };
      };
      final entry = codesOf(await ask(code, one(p2, box))).single;
      expect(entry.containsKey('code'), isFalse, reason: 'no code is handed over');
      expect(service.aliases!.read().aliases, isEmpty, reason: 'a dud: no alias saved');
      await nb.flush();
      expect(nb.aiBoxIssuing(box), isFalse, reason: 'the plan ended');
      // A file was at the page's place, so the code may have been in it: revoked.
      expect((await settingsOf(p2, box)).access!.revoked, hasLength(1), reason: 'one tombstone, for the dud');
      expect(service.store.read().code(parseAiToken(legacy)!.id)!.isRevoked, isFalse, reason: 'store.revoke never ran');
      { final w = await write(legacy, box, AiLinkMode.append); expect(w, isA<AiLinkWritten>(), reason: 'the old Writer is accepted: ${w is AiLinkError ? '${w.code} ${w.message}' : w}'); }
      await nb.open(p2);
      await nb.open(p1);
      expect(await write(legacy, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'and after a reload');
      final log = File('${data.path}/$aiActivityFileName').readAsStringSync();
      expect(log, isNot(contains('steward_code')), reason: 'no ok line for a dud');
    });

    test('R-5: a replacement Writer whose publication cannot be confirmed at the final check, the file intact: the new alias is saved and usable', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final first = codesOf(await ask(code, one(p2, box))).single;
      expect(first['code'], isA<String>(), reason: '$first');
      // The publication's final check fails once (no file identity); the next
      // read of a stored file puts identity back.
      addTearDown(() {
        nb.asideFinalReadHookForTest = null;
        storedReadObserver = null;
        noFileStampsForTest = false;
      });
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        nb.asideFinalReadHookForTest = (_) async {
          nb.asideFinalReadHookForTest = null;
          noFileStampsForTest = true;
          storedReadObserver = (_) {
            storedReadObserver = null;
            noFileStampsForTest = false;
          };
        };
      };
      final args = one(p2, box);
      final second = codesOf(await ask(code, args)).single;
      expect(nb.asideFinalReadHookForTest, isNull, reason: 'the final check was failed');
      expect(second['code'], isA<String>(), reason: 'the replacement alias is saved: $second');
      await nb.flush();
      final token = service.aliases!.read().named(args['alias']! as String)!.code;
      expect(await write(token, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the new Writer works');
      expect(refused(await write(first['code']! as String, box, AiLinkMode.append)), isTrue, reason: 'the old one is retired');
    });

    // Verification R-5 (V-5): the page is unreadable from the publication's
    // final check through the app's reread and the reconciliation read, so the
    // answer is Not confirmed; the pending plan keeps the mark until the page
    // can be read, then the file decides.
    for (final holds in [true, false]) {
      final what = holds
          ? 'the page holds the replacement: its alias is saved, the old Writer retired'
          : 'the page lacks the replacement: it is tombstoned, the old Writer stays';
      test('V-5: a replacement Writer unconfirmed and its page unreadable through the reconciliation; once readable, $what', () async {
        await boot();
        final code = await connected();
        final box = await makeAi(code, page: p2);
        final first = codesOf(await ask(code, one(p2, box))).single;
        expect(first['code'], isA<String>(), reason: '$first');
        await nb.flush();
        final original = File('$binderPath/$p2.canvas').readAsStringSync();
        String? marked;
        addTearDown(() {
          nb.asideFinalReadHookForTest = null;
          if (marked != null) debugUnmarkDataless(marked!);
        });
        nb.syncHook = (point, path) async {
          if (point != 'closed-update-read' || !path.contains(p2)) return;
          nb.syncHook = null;
          nb.asideFinalReadHookForTest = (_) async {
            nb.asideFinalReadHookForTest = null;
            if (!holds) File(path).writeAsStringSync(original); // sync put the older page back
            debugMarkDataless(marked = path);
          };
        };
        final args = one(p2, box);
        final alias = args['alias']! as String;
        final second = codesOf(await ask(code, args)).single;
        expect(marked, isNotNull, reason: 'the page went unreadable after the publication');
        expect(second['message'], contains('Not confirmed'), reason: '$second');
        expect(service.aliases!.read().named(alias), isNull, reason: 'nothing settled yet');
        expect(nb.aiBoxIssuing(box), isTrue, reason: 'the pending plan keeps the mark while the page is unreadable');
        debugUnmarkDataless(marked!);
        await realIoUntil(() => !nb.aiBoxIssuing(box), 'the pending plan to be settled once the page is readable');
        final saved = service.aliases!.read().named(alias)?.code;
        if (holds) {
          expect(saved, allOf(isNotNull, isNot(first['code'])), reason: 'the replacement alias is saved');
          expect(await write(saved!, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the new Writer works');
          expect(refused(await write(first['code']! as String, box, AiLinkMode.append)), isTrue, reason: 'the old one is retired');
        } else {
          expect(saved, isNull, reason: 'no alias for a code the page lacks');
          final revoked = (await settingsOf(p2, box)).access?.revoked ?? const <String>{};
          expect(revoked, hasLength(1), reason: 'the undelivered replacement is tombstoned');
          expect(revoked, isNot(contains(parseAiToken(first['code']! as String)!.id)));
          expect(await write(first['code']! as String, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the old Writer stays live');
        }
      });
    }

    // The settlement under way is over, and so is what follows its job (all
    // microtasks, so one turn of the event loop runs them).
    Future<void> ended() async {
      await nb.flush();
      await Future<void>.delayed(Duration.zero);
    }

    // The conflict copies of the closed page.
    List<File> keptCopies() => Directory(binderPath).listSync().whereType<File>().where((f) => f.path.contains('$p2-conflict-')).toList();

    // Verification R-3 (VR-3): reading the page for the replacement code has
    // three answers: held, verified absent, or can't tell. Only a verified
    // absence starts a revocation; the plan outlives everything else.
    //
    // A replacement Writer left unconfirmed, its page unreadable through the
    // reconciliation, so the plan is pending. [published] holds the replacement,
    // [original] only the first Writer. The page stays unreadable until [show].
    //
    // The unconfirmed publication keeps the version it replaced as a conflict
    // copy, which waits for the page and is merged into it at its next event: a
    // write of the page that is not the settlement's. The copy is removed here,
    // and the checks the publication queued have ended, unless [keepCopy].
    Future<({String box, String first, String alias, String original, String published, void Function(String) show})> pendingReplacement({bool keepCopy = false, void Function(String box, String code)? another}) async {
      final code = await connected();
      final box = await makeAi(code, page: p2);
      if (another != null) {
        final second = await makeAi(code, page: p2);
        another(second, codesOf(await ask(code, one(p2, second))).single['code']! as String);
      }
      final first = codesOf(await ask(code, one(p2, box))).single;
      expect(first['code'], isA<String>(), reason: '${first['refused']} ${first['message']}');
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      final original = file.readAsStringSync();
      String? marked;
      addTearDown(() {
        nb.asideFinalReadHookForTest = null;
        if (marked != null) debugUnmarkDataless(marked!);
      });
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        nb.asideFinalReadHookForTest = (_) async {
          nb.asideFinalReadHookForTest = null;
          debugMarkDataless(marked = path);
        };
      };
      final args = one(p2, box);
      codesOf(await ask(code, args));
      expect(marked, isNotNull, reason: 'the page went unreadable after the publication');
      expect(nb.aiBoxIssuing(box), isTrue, reason: 'the plan is pending');
      final copy = keptCopies().single;
      expect(copy.readAsStringSync() == original, isTrue, reason: 'the replaced version is kept');
      if (!keepCopy) copy.deleteSync();
      await nb.filesChanged([copy.path]);
      await ended();
      return (
        box: box,
        first: first['code']! as String,
        alias: args['alias']! as String,
        original: original,
        published: file.readAsStringSync(),
        show: (String text) {
          file.writeAsStringSync(text);
          debugUnmarkDataless(marked!);
        },
      );
    }

    // One settlement of a kept plan, run to its end: with the page shown by no
    // session a lookup is a release point, and the read of the page shows that a
    // settlement ran.
    Future<void> settle(String box) async {
      var read = false;
      addTearDown(() => storedReadObserver = null);
      storedReadObserver = (path) => read = read || path.contains(p2);
      await realIoUntil(() {
        if (!read) nb.aiBoxIssuing(box);
        return read;
      }, 'a settlement to read the page');
      storedReadObserver = null;
      await ended();
    }

    Set<String> revokedIn(String text, String box) {
      final b = readPage(text).node(box)! as BoxRecord;
      return BoxSettings.read(settingsOfData((b.data!.decode()! as Map).cast<String, Object?>()))?.access?.revoked ?? const <String>{};
    }

    String editedJson(String text, void Function(Map<String, dynamic> top) edit) {
      final top = jsonDecode(text) as Map<String, dynamic>;
      edit(top);
      return jsonEncode(top);
    }

    // [text] with box [box]'s data map replaced.
    String editedData(String text, String box, void Function(Map<String, Object?> data) edit, {int? version}) {
      final page = readPage(text);
      final b = page.node(box)! as BoxRecord;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      edit(d);
      final record = b.withContent(data: RawJson.encode(d), dataVersion: version ?? b.dataVersion, snapshotText: '', newRev: b.rev ?? 'r', device: 'PC-B', at: 99);
      return writePage(page.replaceNode(record));
    }

    Future<void> savedAndWorking(String box, String alias, String first) async {
      final token = service.aliases!.read().named(alias)?.code;
      expect(token != null, isTrue, reason: 'the replacement alias is saved');
      expect(token != first, isTrue, reason: 'it is the replacement');
      expect(await write(token!, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the new Writer works');
      expect(refused(await write(first, box, AiLinkMode.append)), isTrue, reason: 'the old one is retired');
    }

    // [text] with box [box]'s `settings.access` changed; the replacement's entry
    // is the last of its `codes`.
    String editedAccess(String text, String box, void Function(Map<String, dynamic> access) edit) =>
        editedData(text, box, (d) => edit((d['settings']! as Map)['access'] as Map<String, dynamic>));

    Map<String, dynamic> lastEntry(Map<String, dynamic> access) => (access['codes'] as List).last as Map<String, dynamic>;

    final cantTell = <String, String Function(String text, String box)>{
      'holds codes that are not a list': (text, box) => editedAccess(text, box, (a) => a['codes'] = 'x'),
      'holds a null codes member': (text, box) => editedAccess(text, box, (a) => a['codes'] = null),
      'holds this code in an entry without its hash': (text, box) => editedAccess(text, box, (a) => lastEntry(a).remove('hash')),
      'holds this code in an entry without its box': (text, box) => editedAccess(text, box, (a) => lastEntry(a)['box'] = 1),
      'holds this code in an entry without its page': (text, box) => editedAccess(text, box, (a) => lastEntry(a).remove('page')),
      'holds an entry without an id': (text, box) => editedAccess(text, box, (a) => lastEntry(a).remove('id')),
      'holds an entry whose id is not a code id': (text, box) => editedAccess(text, box, (a) => lastEntry(a)['id'] = 'x'),
      'holds an entry that is not an object': (text, box) => editedAccess(text, box, (a) => (a['codes'] as List).last = 'x'),
      'holds a revoked member that is not a list': (text, box) => editedAccess(text, box, (a) => a['revoked'] = 'x'),
      'holds a revoked entry that is not text': (text, box) => editedAccess(text, box, (a) => a['revoked'] = [1]),
      'holds a null access member': (text, box) => editedData(text, box, (d) => (d['settings']! as Map)['access'] = null),
      'is truncated': (text, box) => '{',
      'no longer has the box': (text, box) => editedJson(text, (top) => (top['nodes'] as List).removeWhere((n) => (n as Map)['id'] == box)),
      'holds the box in a version this build cannot decode': (text, box) => editedData(text, box, (d) {}, version: 99),
      'holds settings this build does not know': (text, box) => editedData(text, box, (d) => (d['settings']! as Map)['v'] = 99),
      'holds an access member that is not an object': (text, box) => editedData(text, box, (d) => (d['settings']! as Map)['access'] = 'x'),
      'disallows AI boxes': (text, box) => editedJson(text, (top) => (top['noted'] as Map)['boxTypes'] = {aiBoxTypeId: false}),
      'is another page\'s': (text, box) => editedJson(text, (top) => (top['noted'] as Map)['pageId'] = 'another-page'),
    };
    for (final MapEntry(key: what, value: damage) in cantTell.entries) {
      test('VR-3: a pending plan settled while the file $what: nothing is revoked, and the valid page back saves the alias', () async {
        await boot();
        final s = await pendingReplacement();
        final bad = damage(s.published, s.box);
        s.show(bad);
        await settle(s.box);
        expect(File('$binderPath/$p2.canvas').readAsStringSync() == bad, isTrue, reason: 'no write over a page that cannot tell');
        expect(service.aliases!.read().named(s.alias) == null, isTrue, reason: 'nothing is decided on a page that cannot tell');
        File('$binderPath/$p2.canvas').writeAsStringSync(s.published);
        await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be settled');
        await nb.flush();
        await savedAndWorking(s.box, s.alias, s.first);
        expect(revokedIn(File('$binderPath/$p2.canvas').readAsStringSync(), s.box).contains(parseAiToken(service.aliases!.read().named(s.alias)!.code)!.id), isFalse);
      });
    }

    test('VR-3: the settlement\'s read of the page is slow: the folder is free meanwhile, and a page that changed by then decides', () async {
      await boot();
      final s = await pendingReplacement();
      final file = File('$binderPath/$p2.canvas');
      final read = HeldReads.install().hold(file.path);
      s.show(s.original); // lacks the code, so it would be revoked
      await realIoUntil(() {
        if (!read.asked) nb.aiBoxIssuing(s.box);
        return read.asked;
      }, 'a settlement to read the page');
      await nb.folderLocks.run(Directory(binderPath), () async => file.writeAsStringSync(s.published)).timeout(const Duration(seconds: 5));
      read.end();
      await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be settled');
      await nb.flush();
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('VR-3: the settlement\'s read of the page never returns: what is typed on another page is saved, and the plan is settled by a read of its own once it does', () async {
      await boot();
      final s = await pendingReplacement();
      final file = File('$binderPath/$p2.canvas');
      final read = HeldReads.install().hold(file.path);
      s.show(s.original); // lacks the code, so it would be revoked
      await realIoUntil(() {
        if (!read.asked) nb.aiBoxIssuing(s.box);
        return read.asked;
      }, 'a settlement to read the page');
      final open = File('$binderPath/$p1.canvas');
      nb.current!.updateMeta(nb.current!.page.meta.withTitle('Typed meanwhile'));
      await realIoUntil(() => textNow(open).contains('Typed meanwhile'), 'the save');
      await nb.createPage(binderPath: binderPath).timeout(const Duration(seconds: 10));
      // The tries go on without another read of that file.
      final passes = nb.issuePassesForTest;
      await realIoUntil(() => nb.issuePassesForTest > passes + 1, 'two more tries');
      expect(nb.issuePendingForTest(s.box), isTrue);
      expect(file.readAsStringSync() == s.original, isTrue, reason: 'nothing is decided');
      file.writeAsStringSync(s.published);
      read.end();
      await realIoUntil(() => !nb.issuePendingForTest(s.box), 'the plan to be settled', limit: const Duration(seconds: 40));
      await nb.flush();
      await savedAndWorking(s.box, s.alias, s.first);
    });

    for (final (what, after) in <(String, String Function(String original, String box))>[
      ('lacks the code', (original, box) => original),
      ('has the box without any settings', (original, box) => editedData(original, box, (d) => d.remove('settings'))),
    ]) {
      test('VR-3: a truncated page, then a valid page that $what: the code is revoked once and the mark goes', () async {
        await boot();
        final s = await pendingReplacement();
        s.show('{');
        await settle(s.box);
        File('$binderPath/$p2.canvas').writeAsStringSync(after(s.original, s.box));
        await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be settled');
        await nb.flush();
        final revoked = revokedIn(File('$binderPath/$p2.canvas').readAsStringSync(), s.box);
        expect(revoked, hasLength(1), reason: 'the undelivered replacement is tombstoned');
        expect(revoked.contains(parseAiToken(s.first)!.id), isFalse);
        expect(service.aliases!.read().named(s.alias) == null, isTrue);
      });
    }

    test('RV-1: readable entries of other codes do not stop the revocation', () async {
      await boot();
      final s = await pendingReplacement();
      final other = newAiToken();
      final gone = newAiToken();
      final valid = editedAccess(s.original, s.box, (a) {
        (a['codes'] as List).add({...lastEntry(a), 'id': other.id});
        a['revoked'] = [gone.id];
      });
      s.show(valid);
      await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be settled');
      await ended();
      final revoked = revokedIn(File('$binderPath/$p2.canvas').readAsStringSync(), s.box);
      expect(revoked.difference({gone.id}), hasLength(1), reason: 'the undelivered replacement is tombstoned');
      expect(revoked.contains(other.id), isFalse);
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
    });

    // Puts [text] in place of the page while the revocation that follows a
    // verified absence holds its read, so it writes over other bytes.
    void replaceAtRevocationRead(String text) {
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        File(path).writeAsStringSync(text);
      };
    }

    for (final (what, at) in <(String, String Function(String published, String box))>[
      ('the page holding the replacement is restored', (published, box) => published),
      ('a page that cannot tell appears', (published, box) => editedAccess(published, box, (a) => a['codes'] = 'x')),
    ]) {
      test('R-1: $what during the revocation: nothing is revoked, and the valid page saves the alias', () async {
        await boot();
        final s = await pendingReplacement();
        final other = at(s.published, s.box);
        replaceAtRevocationRead(other);
        s.show(s.original);
        await settle(s.box);
        expect(nb.syncHook == null, isTrue, reason: 'a revocation was tried');
        expect(File('$binderPath/$p2.canvas').readAsStringSync() == other, isTrue, reason: 'nothing is written over it');
        File('$binderPath/$p2.canvas').writeAsStringSync(s.published);
        await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be settled');
        await ended();
        await savedAndWorking(s.box, s.alias, s.first);
      });
    }

    test('R-1: the page changes during the revocation and still lacks the code: it is revoked once and the mark goes', () async {
      await boot();
      final s = await pendingReplacement();
      replaceAtRevocationRead(typedInto(s.original, s.box));
      s.show(s.original);
      await settle(s.box);
      await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be settled');
      await ended();
      final text = File('$binderPath/$p2.canvas').readAsStringSync();
      expect(revokedIn(text, s.box), hasLength(1));
      expect(text.contains('typed'), isTrue, reason: 'over the newer page');
    });

    test('R-1: with the page open, the page holding the replacement is restored during the revocation: nothing is revoked, and the alias is saved', () async {
      await boot();
      final s = await pendingReplacement();
      final h = holdRead(p2);
      s.show(s.original);
      await nb.open(p2);
      // With the page open, a save is its release point.
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = ((nb.current!.page.node(s.box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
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
      expect(nb.current!.replaceBoxData({s.box: codec.decode({...d, 'document': doc}, 1)}), 1);
      await until(h.reached); // a revocation is under way
      File('$binderPath/$p2.canvas').writeAsStringSync(s.published);
      // A job queued behind the revocation: it is over, and the run that follows
      // it waits.
      final over = Completer<void>();
      final turn = Completer<void>();
      final behind = nb.runOnChainForTest(() {
        over.complete();
        return turn.future;
      });
      h.release.complete();
      await until(over);
      expect(nb.current!.page.id, p2);
      expect(revokedIn(File('$binderPath/$p2.canvas').readAsStringSync(), s.box).length, revokedIn(s.published, s.box).length, reason: 'the replacement is not tombstoned');
      expect(nb.aiBoxIssuing(s.box), isTrue, reason: 'the plan is kept');
      turn.complete();
      await behind;
      await nb.open(p1); // leaving the page settles it again
      await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be settled');
      await ended();
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('VR-3: a revocation whose publication fails keeps the plan; the next settlement revokes the code', () async {
      await boot();
      final s = await pendingReplacement();
      var reads = 0;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        reads++;
        throw const FileSystemException('the page cannot be written');
      };
      s.show(s.original);
      await settle(s.box);
      expect(reads, greaterThan(0), reason: 'a revocation was tried');
      expect(nb.aiBoxIssuing(s.box), isTrue, reason: 'the plan is still there');
      await ended();
      nb.syncHook = null;
      await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the revocation to be run again');
      await nb.flush();
      expect(revokedIn(File('$binderPath/$p2.canvas').readAsStringSync(), s.box), hasLength(1));
    });

    test('VR-3: a revocation that landed but cannot be read back: the next settlement finds the tombstone and writes nothing', () async {
      await boot();
      final s = await pendingReplacement();
      String? marked;
      addTearDown(() {
        if (marked != null) debugUnmarkDataless(marked!);
      });
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        nb.asideFinalReadHookForTest = (_) async {
          nb.asideFinalReadHookForTest = null;
          debugMarkDataless(marked = path);
        };
      };
      s.show(s.original);
      await settle(s.box);
      expect(marked, isNotNull, reason: 'the revocation was published and then unreadable');
      expect(nb.aiBoxIssuing(s.box), isTrue, reason: 'not confirmed: the plan is kept');
      await nb.flush();
      debugUnmarkDataless(marked!);
      final landed = File('$binderPath/$p2.canvas').readAsStringSync();
      expect(revokedIn(landed, s.box), hasLength(1));
      await realIoUntil(() => !nb.aiBoxIssuing(s.box), 'the plan to be dropped');
      await nb.flush();
      expect(File('$binderPath/$p2.canvas').readAsStringSync() == landed, isTrue, reason: 'no second revocation');
    });

    test('VR-3: the first reconciliation reads a truncated page: the plan is kept, and the valid page back saves the alias', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final first = codesOf(await ask(code, one(p2, box))).single;
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      String? published;
      addTearDown(() => nb.asideFinalReadHookForTest = null);
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        nb.asideFinalReadHookForTest = (_) async {
          nb.asideFinalReadHookForTest = null;
          published = File(path).readAsStringSync();
          File(path).writeAsStringSync('{');
        };
      };
      final args = one(p2, box);
      final second = codesOf(await ask(code, args)).single;
      expect(published != null, isTrue);
      expect(file.readAsStringSync() == '{', isTrue, reason: 'the reconciliation read a truncated page');
      expect(second['message'], contains('Not confirmed'));
      expect(nb.aiBoxIssuing(box), isTrue, reason: 'the plan is kept');
      await nb.flush();
      file.writeAsStringSync(published!);
      await realIoUntil(() => !nb.aiBoxIssuing(box), 'the plan to be settled');
      await nb.flush();
      await savedAndWorking(box, args['alias']! as String, first['code']! as String);
    });

    // The revocation started because the alias could not be saved.
    test('VR-3: an alias that cannot be saved and a revocation that fails to publish: the plan is kept, and the next settlement saves the alias', () async {
      late FlakyAliasStore aliases;
      await boot(aliasStore: (dir) => aliases = FlakyAliasStore(dir));
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      var reads = 0;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        // The first read is the issue's, the second the revocation's.
        if (++reads == 2) throw const FileSystemException('the page cannot be written');
      };
      aliases.failures = 1;
      final args = one(p2, box);
      codesOf(await ask(code, args));
      expect(reads, 2, reason: 'a revocation was tried');
      nb.syncHook = null;
      expect(nb.aiBoxIssuing(box), isTrue, reason: 'the plan is kept');
      await realIoUntil(() => !nb.aiBoxIssuing(box), 'the plan to be settled');
      await nb.flush();
      final token = service.aliases!.read().named(args['alias']! as String)?.code;
      expect(token != null, isTrue, reason: 'the alias is saved at the next settlement');
      expect((await settingsOf(p2, box)).access?.revoked ?? const <String>{}, isEmpty);
      asked.clear();
      expect(await write(token!, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the code works, though the local approval was dropped');
      expect(asked, isEmpty, reason: 'it was approved again');
    });

    test('VR-3: a mark released while its revocation fails is listed again with the plan', () async {
      late FlakyAliasStore aliases;
      await boot(aliasStore: (dir) => aliases = FlakyAliasStore(dir));
      final code = await connected();
      final box = await makeAi(code);
      await nb.flush();
      var reads = 0;
      final reached = Completer<void>();
      final release = heldAtMostToTheEnd();
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p1)) return;
        if (++reads == 1) {
          nb.mergeOpenFailsForTest = () => true; // the page does not take the publish in
          return;
        }
        nb.syncHook = null;
        reached.complete();
        await release.future;
        throw const FileSystemException('the page cannot be written');
      };
      aliases.failures = 1;
      final args = one(p1, box);
      final answer = ask(code, args);
      await until(reached);
      nb.mergeOpenFailsForTest = null;
      await nb.open(p2); // leaving the page releases the stale mark
      expect(nb.current!.page.id, p2);
      release.complete();
      codesOf(await answer);
      expect(nb.aiBoxIssuing(box), isTrue, reason: 'the plan is on a listed mark');
      await realIoUntil(() => !nb.aiBoxIssuing(box), 'the plan to be settled');
      await nb.flush();
      expect(service.aliases!.read().named(args['alias']! as String) != null, isTrue);
    });

    test('a recorded yes followed by a superseded publish: no retry, no code for the box; the older build\'s Writer still accepted after the housekeeping and after a reload', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final legacy = await service.issue(AiCodeTarget.box(box, page: p2), role: AiCodeRole.writer, label: 'legacy');
      service.store.approveLocal(parseAiToken(legacy)!.id, grantedUnder: AiGrantedUnder.narrowest, box: box, page: p2);
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      final original = file.readAsStringSync();
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) {
          hook?.call(); // yes
          File(to).writeAsStringSync(typedInto(original, box)); // a newer file is there: superseded
          return false;
        };
      };
      final entry = codesOf(await ask(code, one(p2, box))).single;
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
      expect(entry.containsKey('code'), isFalse, reason: '$entry');
      expect(entry['refused'], 'busy');
      nb.syncHook = null;
      await realIoUntil(() => !nb.aiBoxIssuing(box), 'the new code to be revoked');
      await nb.flush();
      expect(revokedIn(file.readAsStringSync(), box).length, 1);
      expect(service.store.read().code(parseAiToken(legacy)!.id)!.isRevoked, isFalse);
      expect(await write(legacy, box, AiLinkMode.append), isA<AiLinkWritten>());
      await nb.open(p2);
      await nb.open(p1);
      expect(await write(legacy, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    test('a later no in the retry: one definite refusal by the OS after the yes and the cutoff passing during the retry wait: the answer is built at the cutoff, the retry is refused, nothing is published or retired', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await nb.flush();
      var calls = 0;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) {
          hook?.call(); // yes (every call asks again)
          if (calls++ == 0) {
            sleep(const Duration(milliseconds: 2400)); // past the cutoff (2 s), without yielding
            throw FileSystemException('refused', to, OSError('', openFilesStay ? 5 : 13));
          }
          return false;
        };
      };
      final cut = await startCut(timings, code, one(p2, box), reached: () => calls > 0);
      final entry = codesOf(await cut.answer).single;
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
      nb.syncHook = null;
      // The answer was built at the cutoff, with the yes still recorded (the retry had not run); the job ends on its own.
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(entry['message'], contains('Not confirmed'), reason: 'a dud, its entry never landed: $entry');
      expect(service.aliases!.read().aliases, isEmpty, reason: 'no alias for a dud');
      await nb.flush();
      expect((await settingsOf(p2, box)).access?.codes ?? const [], isEmpty, reason: 'the publish never happened: no entry in the file');
      expect((await settingsOf(p2, box)).access?.revoked ?? const <String>[], isEmpty, reason: 'nothing retired');
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    // R-1 (0305): what the first reconciliation does when the page stays
    // readable, and no later reading is needed.
    test('R-1: the page without the code is readable at the first reconciliation: the code is revoked once, and the publication coming back later does not revive it', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final first = codesOf(await ask(code, one(p2, box))).single;
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      final original = file.readAsStringSync();
      String? published;
      addTearDown(() => nb.asideFinalReadHookForTest = null);
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        nb.asideFinalReadHookForTest = (_) async {
          nb.asideFinalReadHookForTest = null;
          published = File(path).readAsStringSync();
          File(path).writeAsStringSync(original); // sync put the older page back
        };
      };
      final args = one(p2, box);
      final second = codesOf(await ask(code, args)).single;
      expect(published != null, isTrue);
      expect((second['message']! as String).contains('Not confirmed'), isTrue);
      await ended();
      final revoked = revokedIn(file.readAsStringSync(), box);
      expect(revoked.length, 1, reason: 'one tombstone, for the replacement');
      expect(revoked.contains(parseAiToken(first['code']! as String)!.id), isFalse);
      expect(service.aliases!.read().named(args['alias']! as String) == null, isTrue);
      expect(await write(first['code']! as String, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the earlier Writer stays');
      expect(nb.aiBoxIssuing(box), isFalse, reason: 'the plan ended');
      file.writeAsStringSync(published!);
      await nb.filesChanged([file.path]);
      expect(await nb.aiFindCode(revoked.single) == null, isTrue, reason: 'the undelivered code stays refused');
      expect(await nb.aiCodeState(revoked.single) == AiAliasCodeState.live, isFalse);
    });

    // R-2: the events that end a wait, with nobody asking for the box.
    for (final event in ['the watcher', 'a pull']) {
      test('R-2: the page is readable again and $event says so: the alias is saved without a lookup', () async {
        await boot();
        final s = await pendingReplacement();
        s.show(s.published);
        final path = '$binderPath/$p2.canvas';
        event == 'a pull' ? await nb.filesChanged([path]) : await nb.watcherLookForTest(path);
        await ended();
        expect(service.aliases!.read().named(s.alias) != null, isTrue, reason: 'the event settled the plan');
        await savedAndWorking(s.box, s.alias, s.first);
      });
    }

    // A write to another box of the page that lands and then fails is taken in as
    // any landing is, which settles the plan: nothing else says so here.
    test('an AI write to another box of the page that lands and then fails, with a plan pending: the plan is settled', () async {
      await boot();
      late final String otherBox, otherCode;
      final s = await pendingReplacement(another: (box, code) => (otherBox, otherCode) = (box, code));
      s.show(s.published);
      expect(nb.issuePendingForTest(s.box), isTrue);
      final store = gates.singleWhere((g) => g.directory.path == binderPath);
      store.afterSaveOnce = () async => throw const FileSystemException('late error');
      expect(await write(otherCode, otherBox, AiLinkMode.append, 'wombat'), isA<AiLinkWritten>());
      expect(store.afterSaveOnce == null, isTrue, reason: 'the write failed after it landed');
      await ended();
      expect(nb.issuePendingForTest(s.box), isFalse, reason: 'the landing settled the plan');
      expect('wombat'.allMatches((await saved(p2, otherBox)).snapshotText), hasLength(1));
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('R-3: the page moves to another binder while the plan is pending: the alias is saved from the new place', () async {
      await boot();
      final s = await pendingReplacement();
      final other = (await nb.addBinder((await Directory('${root.path}/Other').create()).path)).path;
      await nb.setBinderAiAccess(other, AiAccess.open);
      s.show(s.published);
      await nb.moveToLocation(p2, binderPath: other);
      expect(File('$binderPath/$p2.canvas').existsSync(), isFalse);
      expect(File('$other/$p2.canvas').existsSync(), isTrue);
      await ended();
      expect(nb.aiBoxIssuing(s.box), isFalse, reason: 'the plan ended');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    for (final MapEntry(key: what, value: damage) in <String, void Function(Map<String, dynamic> entry)>{
      'another box': (e) => e['box'] = 'other-box',
      'another page': (e) => e['page'] = 'other-page',
      'the Reader role': (e) => e['role'] = 'reader',
      'the hash of another code': (e) => e['hash'] = newAiToken().hash,
    }.entries) {
      test('R-4: the entry with the recorded id names $what: the plan stays and the earlier aliases are kept', () async {
        await boot();
        final s = await pendingReplacement();
        final earlier = service.aliases!.read().aliases.length;
        final bad = editedAccess(s.published, s.box, (a) => damage(lastEntry(a)));
        s.show(bad);
        await settle(s.box);
        await service.sweepAliases();
        expect(File('$binderPath/$p2.canvas').readAsStringSync() == bad, isTrue, reason: 'nothing is written');
        expect(service.aliases!.read().named(s.alias) == null, isTrue, reason: 'not the recorded code: no alias');
        expect(service.aliases!.read().aliases.length, earlier, reason: 'the earlier Writer keeps its alias');
        expect(nb.aiBoxIssuing(s.box), isTrue, reason: 'the plan stays');
        await ended();
        File('$binderPath/$p2.canvas').writeAsStringSync(s.published);
        await nb.filesChanged(['$binderPath/$p2.canvas']);
        await ended();
        await savedAndWorking(s.box, s.alias, s.first);
      });
    }

    // Whether the plan is still pending; asking settles nothing.
    bool pending(String box) => nb.issuePendingForTest(box);

    // [text]'s replacement code, by its id: the last entry of the box's codes.
    String lastCodeOf(String text, String box) {
      late String id;
      editedAccess(text, box, (a) => id = lastEntry(a)['id'] as String);
      return id;
    }

    // The code of the page [published] can't be used, whatever its file says now.
    Future<void> neverValid(String published, String box) async {
      expect(await nb.aiCodeState(lastCodeOf(published, box)) == AiAliasCodeState.revoked, isTrue, reason: 'the undelivered code is revoked');
      expect(pending(box), isFalse);
    }

    // With the platform's separator, as an event names it.
    File page2() => File('$binderPath${Platform.pathSeparator}$p2.canvas');

    Future<void> changed(String path) async {
      await nb.filesChanged([path]);
      await ended();
    }

    test('R-1: the OS refuses the publication with nothing at the page\'s place: no tombstone and no alias, the plan goes and the earlier Writer works', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final first = codesOf(await ask(code, one(p2, box))).single;
      await nb.flush();
      final original = page2().readAsStringSync();
      var refusals = 0;
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) {
          hook?.call();
          if (from.endsWith('.tmp')) {
            refusals++;
            throw FileSystemException('the OS refused the publish', to, OSError('', openFilesStay ? 5 : 13));
          }
          File(from).renameSync(to);
          return true;
        };
      };
      final args = one(p2, box);
      final second = codesOf(await ask(code, args)).single;
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
      await ended();
      expect(refusals, greaterThan(0), reason: 'the publication was refused');
      expect(second.containsKey('code'), isFalse);
      expect(page2().readAsStringSync() == original, isTrue, reason: 'nothing is written, so nothing is revoked');
      expect(pending(box), isFalse, reason: 'the plan is dropped');
      expect(service.aliases!.read().named(args['alias']! as String) == null, isTrue);
      expect(await write(first['code']! as String, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the earlier Writer works');
    });

    test('R-2: a reading that cannot tell runs once and starts no other; an unrelated page\'s event runs none and does not read the page', () async {
      await boot();
      final s = await pendingReplacement();
      s.show(editedAccess(s.published, s.box, (a) => lastEntry(a)['box'] = 'other-box'));
      var passes = nb.issuePassesForTest;
      await changed(page2().path);
      expect(nb.issuePassesForTest - passes, 1, reason: 'one run for one event');
      expect(pending(s.box), isTrue);
      expect(nb.backoffScheduledForTest, isFalse, reason: 'no retry: it waits for the page\'s event');
      passes = nb.issuePassesForTest;
      var reads = 0;
      addTearDown(() => storedReadObserver = null);
      storedReadObserver = (path) {
        if (path.contains(p2)) reads++;
      };
      await changed('$binderPath/$p1.canvas');
      storedReadObserver = null;
      expect(nb.issuePassesForTest, passes, reason: 'no settlement for another page');
      expect(reads, 0);
    });

    // Fails the reads of the page as a file another program holds, while [held].
    void holdPageFile(bool Function() held) {
      addTearDown(() => storedReadObserver = null);
      storedReadObserver = (path) {
        if (path.contains(p2) && held()) throw FileSystemException('held', path, const OSError('', 32));
      };
    }

    test('ruling 1: a page file that is there but held by another program schedules the retry', () async {
      await boot(busyReadWindow: Duration.zero);
      final s = await pendingReplacement();
      s.show(s.published);
      holdPageFile(() => true);
      await changed(page2().path);
      expect(pending(s.box), isTrue);
      expect(nb.backoffScheduledForTest, isTrue);
      nb.cancelBackoffForTest();
    });

    test('ruling 1: the retry settles the plan once the file is let go, with no event', () async {
      await boot(backoffFirst: const Duration(milliseconds: 1), busyReadWindow: Duration.zero);
      final s = await pendingReplacement();
      s.show(s.published);
      var held = true;
      holdPageFile(() => held);
      final passes = nb.issuePassesForTest;
      await changed(page2().path);
      await realIoUntil(() => nb.issuePassesForTest - passes >= 3, 'the retry to run again');
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
      held = false;
      await realIoUntil(() => service.aliases!.read().named(s.alias) != null, 'the retry to settle the plan');
      storedReadObserver = null;
      await ended();
      expect(nb.backoffScheduledForTest, isFalse, reason: 'nothing waits any more');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    // The box's `noted` members, as the page file holds them.
    String editedNoted(String text, String box, void Function(Map<String, dynamic> noted) edit) => editedJson(text, (top) {
      final n = (top['nodes'] as List).cast<Map<String, dynamic>>().firstWhere((n) => n['id'] == box);
      edit(n['noted'] as Map<String, dynamic>);
    });

    for (final MapEntry(key: what, value: damage) in <String, String? Function(String text, String box)>{
      'missing': (text, box) => null,
      'truncated': (text, box) => '{',
      'sealed at the box': (text, box) => editedNoted(text, box, (n) => n['seal'] = {'box': box, 'at': 1}),
      'in conflict at the box': (text, box) => editedNoted(text, box, (n) => n['conflicts'] = [{'deleted': true, 'at': 1}]),
      'holding the code for another box': (text, box) => editedAccess(text, box, (a) => lastEntry(a)['box'] = 'other-box'),
    }.entries) {
      test('ruling 1: a page $what waits for its event, without a retry, and nothing is written; the valid page back saves the alias', () async {
        await boot();
        final s = await pendingReplacement();
        final earlier = service.aliases!.read().aliases.length;
        final bad = damage(s.published, s.box);
        s.show(bad ?? '');
        if (bad == null) await userDelete(page2());
        await changed(page2().path);
        await service.sweepAliases();
        expect(pending(s.box), isTrue, reason: 'the plan stays');
        expect(nb.backoffScheduledForTest, isFalse);
        expect(service.aliases!.read().aliases.length, earlier, reason: 'the earlier alias is kept, and none is added');
        expect(page2().existsSync(), bad != null);
        if (bad != null) expect(page2().readAsStringSync() == bad, isTrue, reason: 'nothing is written');
        page2().writeAsStringSync(s.published);
        await changed(page2().path);
        expect(pending(s.box), isFalse, reason: 'the event settled the plan');
        await savedAndWorking(s.box, s.alias, s.first);
      });
    }

    test('ruling 1: the version kept by the publication is merged into a page sealed at the box: the codes and the seal stay, and so does the plan; the valid page back saves the alias', () async {
      await boot();
      final s = await pendingReplacement(keepCopy: true);
      s.show(editedNoted(s.published, s.box, (n) => n['seal'] = {'box': s.box, 'at': 1}));
      await changed(page2().path);
      expect(keptCopies(), isEmpty, reason: 'the copy is merged');
      final merged = page2().readAsStringSync();
      final top = jsonDecode(merged) as Map<String, dynamic>;
      final noted = (top['nodes'] as List).cast<Map<String, dynamic>>().firstWhere((n) => n['id'] == s.box)['noted'] as Map<String, dynamic>;
      expect(noted['seal'] != null, isTrue);
      expect(noted['conflicts'] as List, hasLength(1), reason: 'the kept version, for the user to choose');
      expect(merged.contains(lastCodeOf(s.published, s.box)), isTrue, reason: 'the replacement is still in the page');
      expect(revokedIn(merged, s.box).contains(lastCodeOf(s.published, s.box)), isFalse, reason: 'nothing is revoked');
      expect(pending(s.box), isTrue, reason: 'the plan stays');
      page2().writeAsStringSync(s.published);
      await changed(page2().path);
      expect(pending(s.box), isFalse);
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('0305: the page is gone and the version kept by the publication is its file now: the code is revoked there, and stays so when the published version comes back', () async {
      await boot();
      final s = await pendingReplacement(keepCopy: true);
      s.show(s.published);
      await userDelete(page2());
      await changed(page2().path);
      final copy = keptCopies().single;
      expect(page2().existsSync(), isFalse);
      expect(revokedIn(copy.readAsStringSync(), s.box).contains(lastCodeOf(s.published, s.box)), isTrue);
      await neverValid(s.published, s.box);
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
      page2().writeAsStringSync(s.published);
      await changed(page2().path);
      await neverValid(s.published, s.box);
    });

    test('ruling 2: a restore landing while a revocation runs is settled by the run after it, with no other event', () async {
      await boot();
      final s = await pendingReplacement();
      final h = holdRead(p2);
      final passes = nb.issuePassesForTest;
      s.show(s.original);
      final first = nb.filesChanged([page2().path]);
      await until(h.reached);
      page2().writeAsStringSync(s.published);
      final second = nb.filesChanged([page2().path]);
      h.release.complete();
      await first;
      await second;
      await ended();
      expect(pending(s.box), isFalse, reason: 'settled');
      expect(nb.issuePassesForTest - passes, greaterThan(1), reason: 'by a run after the first');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('ruling 2: a wake while a run is under way is followed by exactly one more run', () async {
      await boot();
      final s = await pendingReplacement();
      final h = holdRead(p2);
      final passes = nb.issuePassesForTest;
      s.show(s.original);
      final event = nb.filesChanged([page2().path]);
      await until(h.reached);
      final bad = editedAccess(s.published, s.box, (a) => lastEntry(a)['box'] = 'other-box');
      page2().writeAsStringSync(bad);
      for (var i = 0; i < 2; i++) {
        nb.setBusyForTest(p2, true);
        nb.setBusyForTest(p2, false); // the page is let go: a wake
      }
      h.release.complete();
      await event;
      await ended();
      expect(nb.issuePassesForTest - passes, 2);
      expect(pending(s.box), isTrue);
      expect(page2().readAsStringSync() == bad, isTrue, reason: 'nothing is written over it');
    });

    test('R-3: the page is held by something else while its revocation is under way: nothing is written, and letting it go settles the plan', () async {
      await boot();
      final s = await pendingReplacement();
      final h = holdRead(p2);
      s.show(s.original);
      final event = nb.filesChanged([page2().path]);
      await until(h.reached);
      nb.setBusyForTest(p2, true);
      h.release.complete();
      await event;
      await ended();
      expect(page2().readAsStringSync() == s.original, isTrue, reason: 'nothing is written');
      expect(pending(s.box), isTrue);
      nb.setBusyForTest(p2, false);
      await ended();
      expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
      expect(pending(s.box), isFalse);
    });

    test('ruling 1: the retry\'s tick coming while a run waits its turn is not lost: that run writes the revocation', () async {
      await boot(backoffFirst: const Duration(milliseconds: 200));
      final s = await pendingReplacement();
      void failing(Object? e) {
        for (final g in gates) {
          g.failReplace = e;
        }
      }

      failing(const FileSystemException('the page cannot be written'));
      s.show(s.original);
      await changed(page2().path);
      await realIoUntil(() => nb.backoffScheduledForTest, 'the retry to be scheduled');
      expect(pending(s.box), isTrue);
      failing(null);
      final turn = Completer<void>();
      final before = nb.runOnChainForTest(() => turn.future);
      nb.aiBoxIssuing(s.box); // a lookup: a run is queued
      await realIoUntil(() => !nb.backoffScheduledForTest, 'the tick');
      turn.complete();
      await before;
      await ended();
      expect(pending(s.box), isFalse, reason: 'settled');
      expect(nb.backoffScheduledForTest, isFalse);
      expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
    });

    Future<String> otherBinder() async {
      final other = (await nb.addBinder((await Directory('${root.path}/Other').create()).path)).path;
      await nb.setBinderAiAccess(other, AiAccess.open);
      return other;
    }

    test('R-3: the page moves while its revocation is under way: one tombstone, in the page at its new place only', () async {
      await boot();
      final s = await pendingReplacement();
      final other = await otherBinder();
      final h = holdRead(p2);
      s.show(s.original);
      final event = nb.filesChanged([page2().path]);
      await until(h.reached);
      final move = nb.moveToLocation(p2, binderPath: other);
      h.release.complete();
      await event;
      expect(await move, isTrue);
      await ended();
      expect(page2().existsSync(), isFalse, reason: 'nothing is written back at the old place');
      expect(revokedIn(File('$other/$p2.canvas').readAsStringSync(), s.box).length, 1);
      expect(pending(s.box), isFalse);
      expect(await write(s.first, s.box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the earlier Writer works');
    });

    test('R-3: a move that is rolled back: the plan is settled at the place the page kept', () async {
      await boot();
      final s = await pendingReplacement();
      final other = await otherBinder();
      s.show(s.published);
      nb.syncHook = (point, path) async {
        if (point != 'move-before-rename') return;
        nb.syncHook = null;
        throw const FileSystemException('the move failed');
      };
      try {
        await nb.moveToLocation(p2, binderPath: other);
      } on Object {
        // Rolled back.
      }
      await ended();
      expect(nb.syncHook == null, isTrue, reason: 'the move was tried');
      expect(page2().existsSync(), isTrue);
      expect(File('$other/$p2.canvas').existsSync(), isFalse);
      expect(pending(s.box), isFalse, reason: 'settled');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('R-3: an old copy put back at the place the page left is not read for the plan, nor written', () async {
      await boot();
      final s = await pendingReplacement();
      final other = await otherBinder();
      s.show(editedAccess(s.published, s.box, (a) => lastEntry(a)['box'] = 'other-box'));
      await nb.moveToLocation(p2, binderPath: other);
      await ended();
      final now = File('$other/$p2.canvas');
      expect(now.existsSync(), isTrue);
      expect(pending(s.box), isTrue);
      page2().writeAsStringSync(s.original);
      final before = now.readAsStringSync();
      await changed(page2().path);
      expect(now.readAsStringSync() == before, isTrue, reason: 'the old copy revoked nothing');
      expect(pending(s.box), isTrue);
      if (page2().existsSync()) expect(page2().readAsStringSync() == s.original, isTrue);
      now.writeAsStringSync(s.published);
      await changed(now.path);
      expect(pending(s.box), isFalse);
      expect(service.aliases!.read().named(s.alias) != null, isTrue);
    });

    test('the page is deleted with a plan pending and put back by Undo: the plan is settled from the page put back', () async {
      await boot();
      final s = await pendingReplacement();
      s.show(s.published);
      final deleted = await nb.delete(p2);
      await ended();
      // Sync puts the file back while the delete can still be undone, and takes
      // it away again.
      s.show(s.published);
      await changed(page2().path);
      expect(service.aliases!.read().named(s.alias) == null, isTrue, reason: 'no alias for a deleted page');
      expect(pending(s.box), isTrue, reason: 'the plan waits');
      await userDelete(page2());
      await changed(page2().path);
      await nb.undoDelete(deleted);
      await ended();
      expect(pending(s.box), isFalse, reason: 'settled');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('the binder is removed with a plan pending: it waits without a retry, and adding the binder again settles it', () async {
      await boot();
      final s = await pendingReplacement();
      await nb.removeBinder(binderPath);
      s.show(s.published);
      await changed(page2().path);
      expect(pending(s.box), isTrue);
      expect(nb.backoffScheduledForTest, isFalse);
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
      await nb.addBinder(binderPath);
      await ended();
      expect(pending(s.box), isFalse, reason: 'settled');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('AI boxes disallowed in the binder with a plan pending: it waits without a retry, and allowing them settles it', () async {
      await boot();
      final s = await pendingReplacement();
      await nb.setBinderBoxType(binderPath, aiBoxTypeId, false);
      s.show(s.published);
      await changed(page2().path);
      expect(pending(s.box), isTrue);
      expect(nb.backoffScheduledForTest, isFalse);
      expect(page2().readAsStringSync() == s.published, isTrue);
      await nb.setBinderBoxType(binderPath, aiBoxTypeId, null);
      await ended();
      expect(pending(s.box), isFalse, reason: 'settled');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('the page is opened, its box deleted and put back with a plan pending: the plan is settled from the saved page', () async {
      await boot();
      final s = await pendingReplacement();
      s.show(editedAccess(s.published, s.box, (a) => lastEntry(a)['box'] = 'other-box'));
      await nb.open(p2);
      nb.current!.delete(s.box);
      await ended();
      expect(readPage(page2().readAsStringSync()).node(s.box) == null, isTrue);
      expect(pending(s.box), isTrue, reason: 'a page without the box cannot tell');
      nb.current!.undo();
      await ended();
      expect(pending(s.box), isTrue);
      page2().writeAsStringSync(s.published);
      await changed(page2().path);
      expect(pending(s.box), isFalse, reason: 'settled');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('a held code whose alias cannot be saved is revoked, and stays refused when sync brings the publication back', () async {
      late FlakyAliasStore aliases;
      await boot(aliasStore: (dir) => aliases = FlakyAliasStore(dir));
      final s = await pendingReplacement();
      aliases.failures = 1;
      s.show(s.published);
      await changed(page2().path);
      expect(pending(s.box), isFalse);
      final revoked = revokedIn(page2().readAsStringSync(), s.box);
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
      final token = aliases.refused!;
      expect(revoked.contains(parseAiToken(token)!.id), isTrue, reason: 'the code nobody was given is tombstoned');
      page2().writeAsStringSync(s.published);
      await changed(page2().path);
      expect(refused(await write(token, s.box, AiLinkMode.append)), isTrue);
      expect(refused(await read(token, s.box)), isTrue);
      expect(await nb.aiCodeState(parseAiToken(token)!.id) == AiAliasCodeState.revoked, isTrue);
    });

    test('a revocation the coordinator refuses is tried again by the retry, and revokes once', () async {
      await boot(backoffFirst: const Duration(milliseconds: 1));
      final s = await pendingReplacement();
      for (final g in gates) {
        g.failReplace = StorageBusy(StorageBusyReason.coordination, const []);
      }
      s.show(s.original);
      final passes = nb.issuePassesForTest;
      await changed(page2().path);
      await realIoUntil(() => nb.issuePassesForTest - passes >= 2, 'the retry to run');
      expect(pending(s.box), isTrue);
      expect(page2().readAsStringSync() == s.original, isTrue);
      for (final g in gates) {
        g.failReplace = null;
      }
      await realIoUntil(() => !pending(s.box), 'the retry to revoke the code');
      await ended();
      expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
      expect(nb.backoffScheduledForTest, isFalse);
      expect(await write(s.first, s.box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    for (final holds in [true, false]) {
      test('on a volume without file stamps, a page that ${holds ? 'holds the code: the alias is saved' : 'lacks the code: it is revoked once'}', () async {
        await boot();
        final s = await pendingReplacement();
        addTearDown(() => noFileStampsForTest = false);
        noFileStampsForTest = true;
        s.show(holds ? s.published : s.original);
        await changed(page2().path);
        expect(pending(s.box), isFalse, reason: 'settled');
        if (holds) {
          await savedAndWorking(s.box, s.alias, s.first);
        } else {
          expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
          expect(service.aliases!.read().named(s.alias) == null, isTrue);
          expect(await write(s.first, s.box, AiLinkMode.append), isA<AiLinkWritten>());
        }
      });
    }

    test('while a replacement is pending the earlier code is neither accepted nor called gone', () async {
      await boot();
      final s = await pendingReplacement();
      s.show(editedAccess(s.published, s.box, (a) => lastEntry(a)['box'] = 'other-box'));
      await changed(page2().path);
      expect(refused(await write(s.first, s.box, AiLinkMode.append)), isTrue);
      await expectLater(nb.aiCodeState(parseAiToken(s.first)!.id), throwsA(isA<AiLookupBusy>()));
      expect(pending(s.box), isTrue);
    });

    // Types a paragraph into [box] on the open page.
    void typeOnScreen(String box) {
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = ((nb.current!.page.node(box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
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
      expect(nb.current!.replaceBoxData({box: codec.decode({...d, 'document': doc}, 1)}), 1);
    }

    // Whether what [typeOnScreen] typed is on the screen or in a recovery entry.
    bool typedKept(String page) =>
        (nb.current?.page.id == page && writePage(nb.current!.page).contains('typed')) ||
        Directory('${root.path}/recovery').listSync(recursive: true).whereType<File>().any((f) => utf8.decode(f.readAsBytesSync(), allowMalformed: true).contains('typed'));

    // A plan is settled again, with nobody looking at the page's file first.
    Future<void> wake() async {
      nb.setBusyForTest(p2, true);
      nb.setBusyForTest(p2, false);
      await ended();
    }

    String cantTellOf(({String box, String first, String alias, String original, String published, void Function(String) show}) s) =>
        editedAccess(s.published, s.box, (a) => lastEntry(a)['box'] = 'other-box');

    // Discovery 2, R-1: a text that isn't this page's never becomes the page's
    // known text, so the next save sees another file and leaves it alone.
    for (final malformed in [false, true]) {
      final what = malformed ? 'a file that is no page' : 'another page\'s file';
      String theirs(String other) => malformed ? '{' : File('$binderPath/$other.canvas').readAsStringSync();

      test('discovery 2 R-1: $what at the open page\'s place in a later reconciliation: the user\'s edit does not overwrite it', () async {
        await boot();
        final s = await pendingReplacement();
        s.show(cantTellOf(s));
        await nb.open(p2);
        await ended();
        expect(pending(s.box), isTrue);
        final other = theirs(p1);
        page2().writeAsStringSync(other);
        await wake();
        typeOnScreen(s.box);
        await ended();
        expect(page2().readAsStringSync() == other, isTrue, reason: 'the other file is unchanged');
        expect(typedKept(p2), isTrue, reason: 'the edit is kept');
        expect(pending(s.box), isTrue);
      });

      test('discovery 2 R-1: $what at the open page\'s place in the first reconciliation: the user\'s edit does not overwrite it', () async {
        await boot();
        final code = await connected();
        final box = await makeAi(code);
        await nb.flush();
        final other = theirs(p2);
        addTearDown(() => nb.asideFinalReadHookForTest = null);
        nb.syncHook = (point, path) async {
          if (point != 'closed-update-read' || !path.contains(p1)) return;
          nb.syncHook = null;
          nb.asideFinalReadHookForTest = (_) async {
            nb.asideFinalReadHookForTest = null;
            File(path).writeAsStringSync(other);
          };
        };
        final entry = codesOf(await ask(code, one(p1, box))).single;
        expect((entry['message']! as String).contains('Not confirmed'), isTrue);
        typeOnScreen(box);
        await ended();
        expect(File('$binderPath/$p1.canvas').readAsStringSync() == other, isTrue, reason: 'the other file is unchanged');
        expect(typedKept(p1), isTrue, reason: 'the edit is kept');
      });

      test('discovery 2 R-1: $what at the open page\'s place during the revocation: the user\'s edit does not overwrite it', () async {
        await boot();
        final s = await pendingReplacement();
        s.show(cantTellOf(s));
        await nb.open(p2);
        await ended();
        final other = theirs(p1);
        replaceAtRevocationRead(other);
        page2().writeAsStringSync(s.original);
        await wake();
        expect(nb.syncHook == null, isTrue, reason: 'a revocation was tried');
        typeOnScreen(s.box);
        await ended();
        expect(page2().readAsStringSync() == other, isTrue, reason: 'the other file is unchanged');
        expect(typedKept(p2), isTrue, reason: 'the edit is kept');
      });
    }

    // Discovery 2, R-2: the reason is the failed check's own.
    test('discovery 2 R-2: only the check before the alias is saved cannot read the file: the retry is scheduled and settles the plan', () async {
      await boot(backoffFirst: const Duration(milliseconds: 200), busyReadWindow: Duration.zero);
      final s = await pendingReplacement();
      s.show(s.published);
      var reads = 0;
      addTearDown(() => storedReadObserver = null);
      storedReadObserver = (path) {
        // The first read is the settlement's, the second its check's.
        if (path.contains(p2) && ++reads == 2) throw FileSystemException('held', path, const OSError('', 32));
      };
      await wake();
      expect(reads, 2, reason: 'the check failed and nothing read the file again');
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
      expect(nb.backoffScheduledForTest, isTrue);
      await realIoUntil(() => !pending(s.box), 'the retry to settle the plan');
      storedReadObserver = null;
      await ended();
      expect(nb.backoffScheduledForTest, isFalse);
      await savedAndWorking(s.box, s.alias, s.first);
    });

    // Discovery 2, R-3: the page can't be settled while a run is under way.
    for (final (what, take, giveBack, taken) in <(String, Future<void> Function(), Future<void> Function(), bool Function())>[
      ('AI boxes disallowed', () => nb.setBinderBoxType(binderPath, aiBoxTypeId, false), () => nb.setBinderBoxType(binderPath, aiBoxTypeId, null), () => true),
      ('AI boxes disallowed on the open parent page', () => nb.setBoxType(p1, aiBoxTypeId, false), () => nb.setBoxType(p1, aiBoxTypeId, null), () => true),
      ('the page busy', () async => nb.setBusyForTest(p2, true), () async => nb.setBusyForTest(p2, false), () => true),
      ('the binder removed', () => nb.removeBinder(binderPath), () => nb.addBinder(binderPath), () => nb.binders.every((b) => b.path != binderPath)),
    ]) {
      test('discovery 2 R-3: $what during a revocation and given back after it: the plan is settled, and no run loops', () async {
        await boot();
        await nb.move(p2, parentId: p1);
        final s = await pendingReplacement();
        final h = holdRead(p2);
        s.show(s.original);
        final event = nb.filesChanged([page2().path]);
        await until(h.reached);
        final taking = take();
        await Future<void>.delayed(Duration.zero);
        await realIoUntil(taken, 'the page to be out of reach');
        h.release.complete();
        await event;
        await taking;
        await ended();
        expect(page2().readAsStringSync() == s.original, isTrue, reason: 'nothing is written');
        expect(pending(s.box), isTrue);
        // Leaving the open page of a removed binder schedules a retry of its own.
        if (what != 'the binder removed') expect(nb.backoffScheduledForTest, isFalse);
        final passes = nb.issuePassesForTest;
        await ended();
        expect(nb.issuePassesForTest, passes, reason: 'it waits');
        await giveBack();
        await ended();
        expect(pending(s.box), isFalse, reason: 'settled');
        expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
        expect(nb.issuePassesForTest - passes, lessThanOrEqualTo(2));
      });
    }

    test('discovery 2 R-3: AI boxes disallowed on the open parent page during a revocation, allowed again before anything else happens: the plan is settled', () async {
      await boot();
      await nb.move(p2, parentId: p1);
      final s = await pendingReplacement();
      final h = holdRead(p2);
      s.show(s.original);
      final event = nb.filesChanged([page2().path]);
      await until(h.reached);
      await nb.setBoxType(p1, aiBoxTypeId, false);
      Future<void>? on;
      final user = Zone.current; // the user's change, not the save's
      addTearDown(() => storedReadObserver = null);
      // The parent's save is the next job after the run.
      storedReadObserver = (path) {
        if (path.contains(p1)) on ??= user.run(() => nb.setBoxType(p1, aiBoxTypeId, null));
      };
      final passes = nb.issuePassesForTest;
      h.release.complete();
      await event;
      await ended();
      storedReadObserver = null;
      expect(on != null, isTrue);
      await on;
      await ended();
      expect(pending(s.box), isFalse, reason: 'settled');
      expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
      expect(nb.issuePassesForTest - passes, lessThanOrEqualTo(2));
    });
    // A binder file is read between runs only, so its hold begins during a run
    // when that run waits for the read's folder lock.
    test('discovery 2 R-3: the binder held (its file damaged) as a run starts, and let go after it: the plan is settled', () async {
      await boot();
      final s = await pendingReplacement();
      s.show(s.original);
      final binderFile = File('$binderPath/$binderFileName');
      final good = binderFile.readAsStringSync();
      binderFile.writeAsStringSync('{');
      final passes = nb.issuePassesForTest;
      var woken = false;
      addTearDown(() => storedReadObserver = null);
      storedReadObserver = (path) {
        if (woken || !path.endsWith(binderFileName)) return;
        woken = true;
        nb.setBusyForTest(p2, true);
        nb.setBusyForTest(p2, false);
      };
      await nb.checkBinderFile(binderFile.path);
      storedReadObserver = null;
      await ended();
      expect(woken, isTrue);
      expect(nb.holdOfFolder(binderPath) != null, isTrue);
      expect(nb.issuePassesForTest - passes, 1);
      expect(page2().readAsStringSync() == s.original, isTrue, reason: 'nothing is written');
      expect(pending(s.box), isTrue);
      binderFile.writeAsStringSync(good);
      await nb.checkBinderFile(binderFile.path);
      await ended();
      expect(nb.holdOfFolder(binderPath) == null, isTrue);
      expect(pending(s.box), isFalse, reason: 'settled');
      expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
    });

    test('discovery 2 R-3: AI boxes disallowed and allowed again on the open parent page during one revocation: the next run settles the plan', () async {
      await boot();
      await nb.move(p2, parentId: p1);
      final s = await pendingReplacement();
      Future<void>? off, on;
      final user = Zone.current; // the user's change, not the save's
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(p2)) return;
        nb.syncHook = null;
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) {
          // Disallowed at the last check, allowed again as the original goes back.
          if (off == null && from.endsWith('.tmp')) {
            off = user.run(() => nb.setBoxType(p1, aiBoxTypeId, false));
          } else {
            on ??= user.run(() => nb.setBoxType(p1, aiBoxTypeId, null));
          }
          hook?.call();
          File(from).renameSync(to);
          return true;
        };
      };
      final passes = nb.issuePassesForTest;
      s.show(s.original);
      await changed(page2().path);
      await off;
      await on;
      await ended();
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
      expect(on != null, isTrue);
      expect(pending(s.box), isFalse, reason: 'settled');
      expect(revokedIn(page2().readAsStringSync(), s.box).length, 1);
      expect(nb.issuePassesForTest - passes, inInclusiveRange(2, 3));
    });

    test('a page is moved and the first alias for it can not be restricted: refused, no code or alias is left, and the next request works', () async {
      var asked = 0, failAt = 0;
      await boot(aliasStore: (dir) => InProcessAliasStore(dir, restricts: () => ++asked != failAt));
      await nb.move(p2, parentId: p1);
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final before = (await saved(p2, box)).data!.decode()! as Map;
      failAt = asked + 2; // the check before the question is the first
      final no = codesOf(await ask(code, one(p2, box))).single;
      expect(no['refused'], 'save_failed');
      expect(no['message'], contains('the new code was revoked'));
      expect(service.aliases!.read().aliases, isEmpty);
      expect(aliasFolderOf(data).listSync().map((f) => f.path), everyElement(isNot(endsWith('.tmp'))));
      expect(pending(box), isFalse);
      final access = (await settingsOf(p2, box)).access!;
      expect(access.revoked, hasLength(1));
      expect(access.codes.where((c) => !access.revoked.contains(c.id)), isEmpty, reason: 'no code that works is left');
      expect(((await saved(p2, box)).data!.decode()! as Map)['document'], before['document'], reason: 'the text is as it was');
      expect(readPage(page2().readAsStringSync()).meta.parentId, p1, reason: 'the move stays');
      final yes = codesOf(await ask(code, one(p2, box))).single;
      expect(await write(yes['code']! as String, box, AiLinkMode.append), isA<AiLinkWritten>());
    });

    // Discovery 2, R-4: "held" and "absent" need every stored entry and
    // tombstone to be readable; the code's own tombstone decides alone.
    for (final MapEntry(key: what, value: damage) in <String, void Function(Map<String, dynamic> access)>{
      'another code\'s entry has no hash': (a) => a['codes'] = [...?(a['codes'] as List?), {'id': newAiToken().id, 'role': 'writer'}],
      'a tombstone is not a code id': (a) => a['revoked'] = [...?(a['revoked'] as List?), 'x'],
    }.entries) {
      for (final holds in [true, false]) {
        final file = holds ? 'holds' : 'lacks';
        test('discovery 2 R-4: the page $file the code and $what: it cannot tell, in the first reconciliation and later', () async {
          await boot();
          final code = await connected();
          final box = await makeAi(code, page: p2);
          final first = codesOf(await ask(code, one(p2, box))).single;
          await nb.flush();
          final original = page2().readAsStringSync();
          late String published, bad;
          addTearDown(() => nb.asideFinalReadHookForTest = null);
          nb.syncHook = (point, path) async {
            if (point != 'closed-update-read' || !path.contains(p2)) return;
            nb.syncHook = null;
            nb.asideFinalReadHookForTest = (_) async {
              nb.asideFinalReadHookForTest = null;
              published = File(path).readAsStringSync();
              bad = editedAccess(holds ? published : original, box, damage);
              File(path).writeAsStringSync(bad);
            };
          };
          final args = one(p2, box);
          final alias = args['alias']! as String;
          final second = codesOf(await ask(code, args)).single;
          expect((second['message']! as String).contains('Not confirmed'), isTrue);
          await ended();
          for (var i = 0; i < 2; i++) {
            expect(pending(box), isTrue, reason: 'the plan stays');
            expect(service.aliases!.read().named(alias) == null, isTrue);
            // (A copy kept by the publish may be merged in.)
            expect(revokedIn(page2().readAsStringSync(), box).length, revokedIn(bad, box).length, reason: 'nothing is revoked');
            expect(nb.backoffScheduledForTest, isFalse);
            await changed(page2().path);
          }
          page2().writeAsStringSync(published);
          await changed(page2().path);
          expect(pending(box), isFalse);
          await savedAndWorking(box, alias, first['code']! as String);
        });
      }

      test('discovery 2 R-4: $what when the revocation reads the page: nothing is written', () async {
        await boot();
        final s = await pendingReplacement();
        final bad = editedAccess(s.original, s.box, damage);
        replaceAtRevocationRead(bad);
        s.show(s.original);
        await wake();
        expect(nb.syncHook == null, isTrue, reason: 'a revocation was tried');
        expect(page2().readAsStringSync() == bad, isTrue);
        expect(pending(s.box), isTrue);
      });
    }

    // Verification RV-2: the publish of the new page reports another file at the
    // page's place ("exists"). [place] puts there what it found.
    Future<({String box, String first, String alias, Map<String, Object?> answer, String original})> publishedOverExisting(void Function(String from, String to, String original, String box) place, {String? page, void Function()? back}) async {
      page ??= p2;
      final code = await connected();
      final box = await makeAi(code, page: page);
      final first = codesOf(await ask(code, one(page, box))).single;
      await nb.flush();
      final original = File('$binderPath/$page.canvas').readAsStringSync();
      nb.syncHook = (point, path) async {
        if (point != 'closed-update-read' || !path.contains(page!)) return;
        // The next read of the page is the revocation's (or another try's),
        // which the OS lets land.
        if (debugPublishAsAndroid != null) {
          debugPublishAsAndroid = null;
          nonLinkPublisher = null;
          return;
        }
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) {
          hook?.call();
          if (from.endsWith('.tmp')) {
            place(from, to, original, box);
          } else {
            back?.call();
          }
          if (File(to).existsSync()) return false;
          File(from).renameSync(to);
          return true;
        };
      };
      final args = one(page, box);
      final answer = codesOf(await ask(code, args)).single;
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
      nb.syncHook = null;
      await ended();
      return (box: box, first: first['code']! as String, alias: args['alias']! as String, answer: answer, original: original);
    }

    test('RV-2: the new page is installed and reported as another file: its alias is saved and works', () async {
      await boot();
      final s = await publishedOverExisting((from, to, original, box) => File(from).copySync(to));
      expect(s.answer.containsKey('refused'), isFalse);
      expect(pending(s.box), isFalse);
      expect(revokedIn(page2().readAsStringSync(), s.box).length, lessThanOrEqualTo(1), reason: 'at most the earlier Writer');
      await savedAndWorking(s.box, s.alias, s.first);
    });

    // Verification 3, R-9: a publish that reports another file at the page's
    // place may have installed the page all the same, so the file is read as any
    // other: without the code it is revoked, without the box it can't tell.
    for (final installed in [true, false]) {
      final first = installed ? 'the new page is installed and replaced by sync, then reported as another file' : 'another device\'s file is there';
      test('verification 3 R-9: $first, a newer version without the code: the code is revoked, and stays so when the published version comes back', () async {
        await boot();
        late String published;
        final s = await publishedOverExisting((from, to, original, box) {
          published = File(from).readAsStringSync();
          if (installed) File(from).copySync(to);
          File(to).writeAsStringSync(typedInto(original, box));
        });
        expect(s.answer['refused'] == AiLinkCode.busy.wire, isTrue);
        expect((s.answer['message'] as String?)?.contains('Not confirmed') ?? false, isTrue);
        final text = page2().readAsStringSync();
        expect(text.contains('typed'), isTrue, reason: 'the other device\'s edit stays');
        expect(revokedIn(text, s.box).length, 1);
        expect(revokedIn(text, s.box).contains(lastCodeOf(published, s.box)), isTrue);
        expect(service.aliases!.read().named(s.alias) == null, isTrue);
        expect(await write(s.first, s.box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the earlier Writer works');
        await neverValid(published, s.box);
        page2().writeAsStringSync(published);
        await changed(page2().path);
        await neverValid(published, s.box);
      });

      test('verification 3 R-9: $first, a version without the box: nothing is written and the plan stays, and the published version back saves the alias', () async {
        await boot();
        late String published, other;
        final s = await publishedOverExisting((from, to, original, box) {
          published = File(from).readAsStringSync();
          other = editedJson(original, (top) => (top['nodes'] as List).removeWhere((n) => (n as Map)['id'] == box));
          if (installed) File(from).copySync(to);
          File(to).writeAsStringSync(other);
        });
        expect(s.answer['refused'] == AiLinkCode.busy.wire, isTrue);
        expect((s.answer['message'] as String?)?.contains('Not confirmed') ?? false, isTrue);
        expect(pending(s.box), isTrue, reason: 'the plan stays');
        expect(service.aliases!.read().named(s.alias) == null, isTrue);
        page2().writeAsStringSync(published);
        await changed(page2().path);
        expect(pending(s.box), isFalse);
        await savedAndWorking(s.box, s.alias, s.first);
      });
    }

    // Verification 3, R-7: a try installs the page and fails, the next is
    // refused, and the folder is unavailable while the original goes back.
    test('verification 3 R-7: installed by a try that fails, the next refused, and the original cannot go back: the alias is saved and works', () async {
      await boot();
      var backs = 0;
      final s = await publishedOverExisting((from, to, original, box) {
        File(from).copySync(to);
        nb.current!.setEditing(box, true); // the next last check says no
        throw FileSystemException('unavailable', to, const OSError('', 64));
      }, page: p1, back: () {
        backs++;
        throw const FileSystemException('unavailable', '', OSError('', 64));
      });
      expect(backs, greaterThan(0));
      nb.current!.setEditing(s.box, false);
      await ended();
      expect(pending(s.box), isFalse);
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('verification 3 R-7: the same, and the published page is out of reach until later: the plan stays, then the alias is saved', () async {
      await boot();
      final file = File('$binderPath/$p1.canvas');
      late String published;
      final s = await publishedOverExisting((from, to, original, box) {
        published = File(from).readAsStringSync();
        nb.current!.setEditing(box, true);
        throw FileSystemException('unavailable', to, const OSError('', 64));
      }, page: p1, back: () => throw const FileSystemException('unavailable', '', OSError('', 64)));
      nb.current!.setEditing(s.box, false);
      expect(pending(s.box), isTrue, reason: 'the plan stays');
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
      file.writeAsStringSync(published);
      await changed(file.path);
      await ended();
      expect(pending(s.box), isFalse);
      await savedAndWorking(s.box, s.alias, s.first);
    });

    // Verification 3, R-8: the page was there and sync took it away, so the
    // original could go back.
    for (final (what, codes) in [
      ('network errors', [64]),
      ('one unknown error among definite ones', [openFilesStay ? 5 : 13, 64, openFilesStay ? 5 : 13]),
    ]) {
      test('verification 3 R-8: installed, taken away by sync, and the original back, with $what: the code is revoked, and stays so when the published version comes back', () async {
        await boot();
        late String published;
        var tries = 0;
        final s = await publishedOverExisting((from, to, original, box) {
          published = File(from).readAsStringSync();
          File(from).copySync(to);
          File(to).deleteSync();
          throw FileSystemException('failed', to, OSError('', codes[tries++ % codes.length]));
        });
        expect(tries, 4);
        expect(s.answer['refused'] == AiLinkCode.busy.wire, isTrue);
        final revoked = revokedIn(page2().readAsStringSync(), s.box);
        expect(revoked.length, 1);
        expect(revoked.contains(lastCodeOf(published, s.box)), isTrue);
        expect(await write(s.first, s.box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the earlier Writer works');
        await neverValid(published, s.box);
        page2().writeAsStringSync(published);
        await changed(page2().path);
        await neverValid(published, s.box);
      });
    }

    test('verification 3 R-8: installed by a try that fails, taken away by sync, the next try refused and the original back: the code is revoked, and stays so when the published version comes back', () async {
      await boot();
      final file = File('$binderPath/$p1.canvas');
      late String published;
      var tries = 0;
      final s = await publishedOverExisting((from, to, original, box) {
        tries++;
        published = File(from).readAsStringSync();
        File(from).copySync(to);
        File(to).deleteSync();
        nb.current!.setEditing(box, true); // the next last check says no
        throw FileSystemException('failed', to, const OSError('', 64));
      }, page: p1);
      nb.current!.setEditing(s.box, false);
      await ended();
      expect(tries, 1);
      expect(s.answer['refused'] == AiLinkCode.busy.wire, isTrue);
      final revoked = revokedIn(file.readAsStringSync(), s.box);
      expect(revoked.length, 1);
      expect(revoked.contains(lastCodeOf(published, s.box)), isTrue);
      expect(await write(s.first, s.box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the earlier Writer works');
      await neverValid(published, s.box);
      await nb.flush();
      file.writeAsStringSync(published);
      await changed(file.path);
      await neverValid(published, s.box);
    });

    test('another file is found at the page\'s place before the new page is published: known not to be there, so it is issued over that file', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final first = codesOf(await ask(code, one(p2, box))).single;
      await nb.flush();
      final original = page2().readAsStringSync();
      addTearDown(() => debugAfterMoveAside = null);
      var kept = 0;
      debugAfterMoveAside = (target) async {
        if (!target.contains(p2)) return;
        debugAfterMoveAside = null;
        // The page set aside is not the one read, and sync wrote a newer one.
        final aside = Directory(binderPath).listSync().whereType<File>().singleWhere((f) => f.path.endsWith(asideSuffix));
        aside.writeAsStringSync('$original\n');
        File(target).writeAsStringSync(editedJson(original, (top) => top['fromSync'] = true));
        kept++;
      };
      final args = one(p2, box);
      final second = codesOf(await ask(code, args)).single;
      await ended();
      expect(kept, 1);
      expect(second.containsKey('refused'), isFalse);
      expect(pending(box), isFalse);
      expect(page2().readAsStringSync().contains('fromSync'), isTrue);
      await savedAndWorking(box, args['alias']! as String, first['code']! as String);
    });

    test('a definite refusal by the OS, and the next try refused by the last check: the plan is dropped and nothing is revoked', () async {
      await boot();
      var tries = 0;
      final s = await publishedOverExisting((from, to, original, box) {
        tries++;
        nb.current!.setEditing(box, true); // the next last check says no
        throw FileSystemException('held', to, OSError('', openFilesStay ? 32 : 13));
      }, page: p1);
      nb.current!.setEditing(s.box, false);
      await ended();
      expect(tries, 1);
      expect(pending(s.box), isFalse, reason: 'dropped');
      expect((s.answer['message'] as String?)?.contains('Not confirmed') ?? false, isFalse, reason: 'known not to be there');
      expect(File('$binderPath/$p1.canvas').readAsStringSync() == s.original, isTrue, reason: 'nothing is revoked');
      expect(service.aliases!.read().named(s.alias) == null, isTrue);
      expect(await write(s.first, s.box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the earlier Writer works');
    });
    test('RV-2: the file reported there cannot be read: the plan is kept, and the readable page saves the alias', () async {
      await boot();
      addTearDown(() => debugUnmarkDataless(page2().path));
      final s = await publishedOverExisting((from, to, original, box) {
        File(from).copySync(to);
        debugMarkDataless(page2().path);
      });
      expect((s.answer['message']! as String).contains('Not confirmed'), isTrue);
      expect(pending(s.box), isTrue);
      debugUnmarkDataless(page2().path);
      await changed(page2().path);
      expect(pending(s.box), isFalse);
      await savedAndWorking(s.box, s.alias, s.first);
    });

    test('RV-2: the new page is installed by a try that fails, and the next try is refused: the file decides', () async {
      await boot();
      var tries = 0;
      final s = await publishedOverExisting((from, to, original, box) {
        tries++;
        File(from).copySync(to);
        nb.current!.setEditing(box, true); // the next last check says no
        throw FileSystemException('held', to, const OSError('', 32));
      }, page: p1);
      expect(tries, 1, reason: 'the second try was refused');
      nb.current!.setEditing(s.box, false);
      await ended();
      expect(pending(s.box), isFalse);
      await savedAndWorking(s.box, s.alias, s.first);
    });

    // Verification RV-3: what the user does on the page while a plan is pending.
    // Sync puts the replacement's page back with nobody told; the user's own
    // action settles the plan.
    for (final what in ['closed', 'closed and opened again', 'edited', 'labelled']) {
      test('RV-3: the page is $what with a plan pending: the user\'s edit survives and the plan ends', () async {
        await boot();
        final s = await pendingReplacement();
        s.show(cantTellOf(s));
        await nb.open(p2);
        typeOnScreen(s.box);
        await ended();
        expect(page2().readAsStringSync().contains('typed'), isTrue);
        expect(pending(s.box), isTrue);
        void restore() => page2().writeAsStringSync(editedAccess(page2().readAsStringSync(), s.box, (a) => lastEntry(a)['box'] = s.box));
        const label = BoxLabel.digest;
        switch (what) {
          case 'closed':
            restore();
            await nb.open(p1);
          case 'closed and opened again':
            await nb.open(p1);
            await ended();
            expect(pending(s.box), isTrue);
            restore();
            await nb.open(p2);
          case 'edited':
            restore();
            typeOnScreen(s.box);
          case 'labelled':
            restore();
            expect(nb.current!.setLabel(s.box, label), isTrue);
        }
        await ended();
        await realIoUntil(() => !pending(s.box), 'the plan to be settled');
        await ended();
        final text = page2().readAsStringSync();
        expect('typed'.allMatches(text).length, greaterThanOrEqualTo(what == 'edited' ? 2 : 1));
        if (what == 'labelled') expect((readPage(text).node(s.box)! as BoxRecord).label, label);
        if (what == 'edited') {
          // Both sides changed the box since its last save: a conflict, which an
          // AI can't write into until the user settles it.
          expect(service.aliases!.read().named(s.alias) != null, isTrue);
          expect((readPage(text).node(s.box)! as BoxRecord).conflicts, isNotEmpty);
          return;
        }
        await savedAndWorking(s.box, s.alias, s.first);
      });
    }
  });

  group('the cutoff and the question', () {
    test('a request arriving with less than 5 s before its deadline: busy, no question, nothing published', () async {
      await boot(timings: const AiLinkTimings(deadline: Duration(seconds: 3)));
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await nb.flush();
      final fileBefore = File('$binderPath/$p2.canvas').readAsBytesSync();
      final r = await ask(code, one(p2, box));
      expect(r, isA<AiLinkError>(), reason: '$r');
      expect((r as AiLinkError).code, AiLinkCode.busy);
      await Future<void>.delayed(const Duration(milliseconds: 300)); // the job, if it ran, has had its time
      expect(asked, isEmpty, reason: 'no question was shown');
      expect(File('$binderPath/$p2.canvas').readAsBytesSync(), fileBefore, reason: 'nothing was published');
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'nothing was retired');
    });

    test('eligibility held past the cutoff: busy at the cutoff, no question afterwards, and the same code\'s next request is not blocked', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code, page: p2);
      await nb.flush();
      final reached = Completer<void>();
      final release = heldAtMostToTheEnd();
      // Holds the eligibility read (the one made inside aiCheckWriterCodes); the steward check before the job reads freely.
      late Future<void> Function() arm;
      arm = () async {
        gates.single.beforeReadOnce = arm;
        if (!StackTrace.current.toString().contains('aiCheckWriterCodes')) return;
        gates.single.beforeReadOnce = null;
        reached.complete();
        await release.future;
      };
      gates.single.beforeReadOnce = arm;
      final (:answer, :sw) = await startCut(timings, code, one(p2, box), reached: () => reached.isCompleted);
      final r = await answer;
      expect(reached.isCompleted, isTrue, reason: 'the eligibility read was held');
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(sw.elapsed, lessThan(bound));
      release.complete();
      await Future<void>.delayed(const Duration(milliseconds: 500)); // the held check ends
      expect(asked, isEmpty, reason: 'no question after the request was answered');
      final next = codesOf(await ask(code, one(p2, box))).single;
      expect(next['code'], isA<String>(), reason: '$next');
      expect(asked, hasLength(1), reason: 'only the second request asked');
    });

    // A blocker that stays on screen on its own deadline: a write with a Writer
    // code of an older build that this machine has not approved asks its own
    // question, which the steward's cutoff does not touch.
    Future<({Completer<bool> hold, Future<AiLinkResponse> request, String box})> blocker(String code) async {
      final box = await makeAi(code, page: p2);
      final token = await service.issue(AiCodeTarget.box(box, page: p2), role: AiCodeRole.writer, label: 'blocker');
      final hold = Completer<bool>();
      final base = decide;
      decide = (r) => r.writerCodes != null || r.autoCommitName != null ? base(r) : hold.future;
      final request = write(token, box, AiLinkMode.append);
      for (var i = 0; i < 200 && asked.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(asked, hasLength(1), reason: 'the blocker\'s question is on screen');
      return (hold: hold, request: request, box: box);
    }

    test('a question queued behind another one that stays up past its cutoff is never shown, then or after the blocker goes (R-2)', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final b = await blocker(code);
      final box = await makeAi(code);
      final shown = asked.length;
      final (:answer, :sw) = await startCut(timings, code, one(p1, box));
      final entry = codesOf(await answer).single;
      expect(entry['refused'], 'busy', reason: '$entry');
      expect(sw.elapsed, lessThan(bound));
      expect(asked, hasLength(shown), reason: 'the steward\'s question was queued behind the blocker and never shown');
      b.hold.complete(false); // the blocker is answered after the steward's cutoff
      await b.request;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(asked, hasLength(shown), reason: 'still not shown once the queue is free');
      await nb.flush();
      expect((await settingsOf(p1, box)).access?.codes ?? const [], isEmpty, reason: 'nothing was issued');
    });

    test('a question queued with less than a second left to its cutoff is not shown (it would only flash up)', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code);
      final args = one(p1, box);
      final giveUp = DateTime.now().add(const Duration(seconds: 30));
      late AiLinkResponse r;
      late Stopwatch sw;
      late Duration freed;
      const cutoff = Duration(seconds: 3); // after the request began
      do {
        asked.clear();
        final b = await blocker(code);
        timings.current = const Duration(seconds: 8);
        sw = Stopwatch()..start();
        final request = ask(code, args).whenComplete(() => sw.stop());
        await Future<void>.delayed(const Duration(milliseconds: 2600));
        freed = sw.elapsed;
        b.hold.complete(false); // the queue is free with about 0.4 s to the cutoff
        r = await request;
        timings.current = const AiLinkTimings().deadline;
        await b.request;
        // Sent again after a loaded machine: the timer was late and freed the
        // queue after the cutoff, or the request was cut (busy as a whole)
        // before it reached the queue.
      } while ((freed >= cutoff || r is AiLinkError && r.code == AiLinkCode.busy && ranIntoCutoff(sw.elapsed, const Duration(seconds: 8))) &&
          DateTime.now().isBefore(giveUp));
      expect(freed, lessThan(cutoff), reason: 'the queue was free before the cutoff');
      final entry = codesOf(r).single;
      expect(entry['refused'], 'busy', reason: '$entry');
      expect(asked, hasLength(1), reason: 'only the blocker: no question for the last fraction of a second');
    });

    test('a question on screen at the cutoff is closed: timeout, nothing issued, no Deny cooldown for the next request (R-2)', () async {
      final timings = SwitchableTimings();
      await boot(timings: timings);
      final code = await connected();
      final box = await makeAi(code);
      await nb.flush();
      final fileBefore = File('$binderPath/$p1.canvas').readAsBytesSync();
      final hold = Completer<bool>();
      decide = (_) => hold.future;
      final cut = await startCut(timings, code, one(p1, box), reached: () => asked.isNotEmpty);
      final answer = await cut.answer;
      expect((answer as AiLinkError).code, AiLinkCode.timeout, reason: 'a question on screen when the cutoff passed was not answered');
      expect(asked, hasLength(1));
      await asked.single.expired.timeout(const Duration(seconds: 2)); // the visible question was closed
      hold.complete(true); // a late Allow on the closed question changes nothing
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await nb.flush();
      expect(File('$binderPath/$p1.canvas').readAsBytesSync(), fileBefore, reason: 'nothing was issued');
      decide = (_) async => true;
      final next = codesOf(await ask(code, one(p1, box))).single;
      expect(next['code'], isA<String>(), reason: 'asked normally: $next');
      expect(asked, hasLength(2));
    });

    group('the B8 confirm of a loosened Organize before the issue question', () {
      // A box this code made, with a stored Organize this machine confirmed as Read (another computer's change).
      Future<(String, String, String)> loosened({String? other}) async {
        final code = await connected();
        final id = parseAiToken(code)!.id;
        final box = await makeAi(code);
        await nb.setStewardLevel(box, id, StewardLevel.read);
        await nb.setStewardLevel(box, id, StewardLevel.organize);
        final hit = (await nb.aiFindStewardCode(id))!;
        service.store.confirmStewardLevelFor(binder: hit.binderId, steward: hit.boundId, page: p1, box: box, level: StewardLevel.read);
        asked.clear();
        return (code, id, box);
      }

      test('the confirm on screen at the cutoff: timeout, nothing confirmed, no cooldown', () async {
        // Only the request that is to be cut runs against the short deadline.
        final timings = SwitchableTimings();
        await boot(timings: timings);
        final (code, id, box) = await loosened();
        final hold = Completer<bool>();
        decide = (_) => hold.future;
        final cut = await startCut(timings, code, one(p1, box), reached: () => asked.isNotEmpty);
        final r = await cut.answer;
        expect((r as AiLinkError).code, AiLinkCode.timeout);
        expect(asked.single.autoCommitName, isNotNull);
        await asked.single.expired.timeout(const Duration(seconds: 2));
        hold.complete(true);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(service.store.confirmedStewardLevel(StewardRef(id: (await nb.aiFindStewardCode(id))!.boundId, held: {id}, live: {id}), binderId: (await nb.aiFindStewardCode(id))!.binderId, page: p1, box: box), StewardLevel.read, reason: 'a late Allow confirms nothing');
        decide = (_) async => true;
        asked.clear();
        final next = codesOf(await ask(code, one(p1, box))).single;
        expect(next['code'], isA<String>(), reason: 'no Deny cooldown: $next');
        expect(asked, hasLength(2), reason: 'the confirm, then the issue question');
      });

      test('a batch: a refused box 1 is named by its index and nothing is asked or issued; a denied confirm of box 1 too', () async {
        await boot();
        final (code, _, box) = await loosened();
        final users = nb.modules.codecs.codecFor(aiBoxTypeId)!;
        nb.current!.insertBox(createBox(users, const Bounds(40, 900, 300, 100)).withId('userAi'));
        final refusedAt1 = await ask(code, {'boxes': [one(p1, box), one(p1, 'userAi')]});
        expect((refusedAt1 as AiLinkError).message, startsWith('boxes[1]:'));
        expect(asked, isEmpty, reason: 'refused before any question');
        await nb.flush();
        // box 0 fine (a second owned box), box 1 needing the confirm, denied
        final second = await makeAi(code);
        asked.clear();
        decide = (_) async => false;
        final denied = await ask(code, {'boxes': [one(p1, second), one(p1, box)]});
        expect((denied as AiLinkError).code, AiLinkCode.notPermitted);
        expect(denied.message, startsWith('boxes[1]:'));
        expect(asked, hasLength(1));
        expect(asked.single.writerCodes, isNull, reason: 'no issue question after a refused confirm');
        expect((await settingsOf(p1, box)).access?.codes ?? const [], isEmpty);
        expect((await settingsOf(p1, second)).access?.codes ?? const [], isEmpty, reason: 'nothing was issued for any box');
      });

      test('a confirm that cannot be recorded: busy, nothing issued', () async {
        await boot();
        final (code, _, box) = await loosened();
        nb.confirmLevelFailsForTest = const FileSystemException('disk');
        addTearDown(() => nb.confirmLevelFailsForTest = null);
        final r = await ask(code, one(p1, box));
        expect((r as AiLinkError).code, AiLinkCode.busy);
        expect(asked, hasLength(1), reason: 'only the confirm was asked');
        expect((await settingsOf(p1, box)).access?.codes ?? const [], isEmpty);
      });
    });

    test('the page file turned Guarded during the question: refused, nothing published, the old Writer still works (R-1)', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final earlier = await service.connect(box, role: AiCodeRole.writer, label: 'earlier');
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      decide = (_) async {
        final page = readPage(file.readAsStringSync());
        file.writeAsStringSync(writePage(page.withMeta(page.meta.withAiAccess(AiAccess.guarded))));
        return true;
      };
      final r = await ask(code, one(p2, box));
      final refusal = r is AiLinkError ? r : null;
      final entry = refusal == null ? codesOf(r).single : <String, Object?>{};
      expect(refusal?.code ?? entry['refused'], 'no_box', reason: '$r');
      expect(entry['message'] ?? refusal?.message, 'No such page, or this steward does not reach it.');
      final onDisk = readPage(file.readAsStringSync());
      final settings = BoxSettings.read(settingsOfData(((onDisk.node(box)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>()))!;
      expect(settings.access?.codes ?? const [], isEmpty, reason: 'no new entry');
      expect(settings.access?.revoked ?? const <String>[], isEmpty);
      expect(await write(earlier, box, AiLinkMode.append), isA<AiLinkWritten>(), reason: 'the old Writer still works');
    });
  });

  group('reads honor the tombstones (round-1 R-2, for reads)', () {
    // A Reader of an older build, tombstoned in the box's settings without a
    // code entry; its store row is still live.
    Future<(String, String, String)> tombstoned({bool closed = false}) async {
      await boot();
      final page = closed ? p2 : null;
      final code = await connected();
      final box = await makeAi(code, page: page);
      final reader = await service.issue(AiCodeTarget.box(box, page: page ?? p1), role: AiCodeRole.reader, label: 'reader');
      final id = parseAiToken(reader)!.id;
      service.store.approveLocal(id, grantedUnder: AiGrantedUnder.narrowest, box: box, page: page ?? p1);
      expect(await read(reader, box), isA<AiLinkGranted>(), reason: 'it reads before');
      return (code, box, reader);
    }

    test('a tombstone without a code entry refuses read_box in the app and in the closed server path, with the store row still live', () async {
      final (_, box, reader) = await tombstoned(closed: true);
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      final page = readPage(file.readAsStringSync());
      final b = page.node(box)! as BoxRecord;
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final withTomb = boxSettingsRevoke(d['settings'], [parseAiToken(reader)!.id]);
      file.writeAsStringSync(writePage(page.replaceNode(commitBox(b, codec, codec.decode({...d, 'settings': withTomb}, 1), device: 'PC-B', at: 5))));
      expect(service.store.read().code(parseAiToken(reader)!.id)!.isRevoked, isFalse, reason: 'its store row is live');
      expect(refused(await read(reader, box)), isTrue, reason: 'the app');
      expect((await closedToolbox().readBox(box, code: reader)).isError, isTrue, reason: 'the closed server path');
    });

    test('an unreadable page (the code names it): busy; unknown settings and a disallowed type: not_writable', () async {
      final (_, box, reader) = await tombstoned(closed: true);
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      final good = file.readAsStringSync();
      file.writeAsStringSync('{ not json');
      expect(codeOf(await read(reader, box)), AiLinkCode.busy, reason: 'the app');
      expect((await closedToolbox().readBox(box, code: reader)).isError, isTrue, reason: 'the closed path');
      // Settings of a version this build doesn't know.
      final page = readPage(good);
      final b = page.node(box)! as BoxRecord;
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      file.writeAsStringSync(writePage(page.replaceNode(commitBox(b, codec, codec.decode({...d, 'settings': {'v': 9}}, 1), device: 'PC-B', at: 5))));
      expect(codeOf(await read(reader, box)), AiLinkCode.notWritable, reason: 'unknown settings, the app');
      expect((await closedToolbox().readBox(box, code: reader)).isError, isTrue);
      // A type the page disallows.
      file.writeAsStringSync(writePage(page.withMeta(page.meta.withBoxType(aiBoxTypeId, false))));
      expect(codeOf(await read(reader, box)), AiLinkCode.notWritable, reason: 'a disallowed type, the app');
      expect((await closedToolbox().readBox(box, code: reader)).isError, isTrue);
    });

    test('a page the code names that is not listed: refused, whichever code', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final reader = await service.issue(AiCodeTarget.box(box, page: 'ffffffffffffffff'), role: AiCodeRole.reader, label: 'stray');
      service.store.approveLocal(parseAiToken(reader)!.id, grantedUnder: AiGrantedUnder.narrowest, box: box, page: 'ffffffffffffffff');
      expect(refused(await read(reader, box)), isTrue);
      expect((await closedToolbox().readBox(box, code: reader)).isError, isTrue);
    });

    test('a code naming no page, its box on two pages and the tombstone on one: refused on both paths', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final reader = await service.issue(AiCodeTarget.box(box), role: AiCodeRole.reader, label: 'reader');
      service.store.approveLocal(parseAiToken(reader)!.id, grantedUnder: AiGrantedUnder.narrowest, box: box);
      await nb.flush();
      // The same box id on another page (a copy), tombstoning the reader.
      final p3 = await nb.createPage(binderPath: binderPath);
      await nb.open(p1);
      final page2 = readPage(File('$binderPath/$p2.canvas').readAsStringSync());
      final b = page2.node(box)! as BoxRecord;
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final tomb = boxSettingsRevoke(d['settings'], [parseAiToken(reader)!.id]);
      final p3File = File('$binderPath/$p3.canvas');
      final page3 = readPage(p3File.readAsStringSync());
      p3File.writeAsStringSync(writePage(page3.insertNode(commitBox(b, codec, codec.decode({...d, 'settings': tomb}, 1), device: 'PC-B', at: 5))));
      expect(refused(await read(reader, box)), isTrue, reason: 'the app');
      expect((await closedToolbox().readBox(box, code: reader)).isError, isTrue, reason: 'the closed path');
    });

    test('a code naming no page, next to an unrelated unreadable page: accepted on both paths', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final reader = await service.issue(AiCodeTarget.box(box), role: AiCodeRole.reader, label: 'reader');
      service.store.approveLocal(parseAiToken(reader)!.id, grantedUnder: AiGrantedUnder.narrowest, box: box);
      final p3 = await nb.createPage(binderPath: binderPath);
      await nb.open(p1);
      await nb.flush();
      File('$binderPath/$p3.canvas').writeAsStringSync('{ not json');
      expect(await read(reader, box), isA<AiLinkGranted>(), reason: 'the app');
      final out = await closedToolbox().readBox(box, code: reader);
      expect(out.isError, isFalse, reason: out.text);
    });

    test('a disallowed AI box on the page: its decoder is never called', () async {
      final spy = SpyAiCodec();
      await boot(
        modules: () => ModuleRegistry()
          ..register(const NoteModule(), alwaysOn: true, isDefault: true)
          ..register(SpyAiModule(spy))
          ..register(StewardBoxModule(codec: const StewardBoxCodec(mergeRules: mergeNoteJson)))
          ..register(const StewardInboxModule()),
      );
      final code = await connected();
      final box = await makeAi(code, page: p2);
      final reader = await service.issue(AiCodeTarget.box(box, page: p2), role: AiCodeRole.reader, label: 'reader');
      service.store.approveLocal(parseAiToken(reader)!.id, grantedUnder: AiGrantedUnder.narrowest, box: box, page: p2);
      await nb.flush();
      final file = File('$binderPath/$p2.canvas');
      final p = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
      spy.decodes = 0;
      expect(codeOf(await read(reader, box)), AiLinkCode.notWritable);
      expect(spy.decodes, 0, reason: 'a disallowed type is never decoded');
    });
  });

  // An error of a steward's write after its page file took it (a network folder
  // that lost the answer): "Nothing was changed" would be sent again, and an
  // append or a new box would be there twice.
  group('a steward write that fails after the last check said yes', () {
    late String code;
    late String note; // a note box of the steward on p2, 'one'
    const late_ = FileSystemException('late error');
    GateStore gate() => gates.singleWhere((g) => g.directory.path == binderPath);
    File fileOf(String page) => File('$binderPath/$page.canvas');
    NotedPage onDisk(String page) => readPage(fileOf(page).readAsStringSync());
    int boxes(String page) => onDisk(page).nodes.whereType<BoxRecord>().length;
    int pageFiles() => Directory(binderPath).listSync().where((f) => f.path.endsWith('.canvas')).length;
    String textOf(String box) => (onDisk(p2).node(box)! as BoxRecord).snapshotText;
    Map<String, Object?> more() => {'page_id': p2, 'box_id': note, 'content': 'wombat', 'mode': 'append'};

    Future<void> ready() async {
      await boot();
      code = await connected();
      await nb.flush();
      final r = await tool(code, 'create_box', {'page_id': p2, 'content': 'one'});
      note = (r as AiLinkStewardDone).result['box']! as String;
    }

    void expectError(AiLinkResponse r, String message) {
      expect(r, isA<AiLinkError>(), reason: '$r');
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, message);
    }

    for (final (op, args, check) in <(String, Map<String, Object?> Function(), void Function(Map<String, Object?> done))>[
      ('edit_box', more, (_) => expect('wombat'.allMatches(textOf(note)), hasLength(1))),
      ('create_box', () => {'page_id': p2, 'content': 'two'}, (_) => expect(boxes(p2), 2)),
      ('create_ai_box', () => {'page_id': p2}, (_) => expect(boxes(p2), 2)),
      ('create_flow_box', () => {'page_id': p2, 'ops': const [{'op': 'addItem', 'id': 'p1', 'title': 'Core'}]}, (_) => expect(boxes(p2), 2)),
      ('move_box', () => {'page_id': p2, 'box_id': note, 'x': 500, 'y': 600}, (_) => expect((onDisk(p2).node(note)! as BoxRecord).bounds.x, 500)),
      ('set_page_layout', () => {'page_id': p2, 'layout': 'managed'}, (_) => expect(onDisk(p2).meta.isManaged, isTrue)),
      ('rename_page', () => {'page_id': p2, 'title': 'Renamed'}, (_) {
        expect(onDisk(p2).meta.title, 'Renamed');
      }),
      ('move_page', () => {'page_id': p2, 'parent_id': p1}, (_) => expect(onDisk(p2).meta.parentId, p1)),
    ]) {
      test('$op that lands and then fails is answered as done, and is there once', () async {
        await ready();
        gate().afterSaveOnce = () async => throw late_;
        final r = await tool(code, op, args());
        expect(gate().afterSaveOnce == null, isTrue, reason: 'the write failed after it landed');
        expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
        check((r as AiLinkStewardDone).result);
      });
    }

    test('an inbox entry that lands and then fails is answered as done, and is there once', () async {
      await ready();
      await nb.open(p2); // the inbox page is closed
      gate().afterSaveOnce = () async => throw late_;
      final r = await tool(code, 'add_inbox_entry', {'text': 'wombat'});
      expect(gate().afterSaveOnce == null, isTrue);
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
      final id = (r as AiLinkStewardDone).result['entry']! as String;
      expect(fileOf(p1).readAsStringSync(), contains(id));
    });

    test('create_page that lands and then fails is answered as done, one page, listed', () async {
      await ready();
      final before = pageFiles();
      gate().afterNewOnce = () async => throw late_;
      final r = await tool(code, 'create_page', {'title': 'New', 'parent_id': p1});
      expect(gate().afterNewOnce == null, isTrue);
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
      final id = (r as AiLinkStewardDone).result['page']! as String;
      expect(pageFiles(), before + 1);
      expect(onDisk(id).meta.title, 'New');
      await nb.open(id);
      expect(nb.currentId, id);
    });

    test('create_page that fails with its file not to be found: it may have been created', () async {
      await ready();
      final before = {for (final f in Directory(binderPath).listSync()) f.path};
      gate().afterNewOnce = () async {
        final made = Directory(binderPath).listSync().whereType<File>().where((f) => f.path.endsWith('.canvas') && !before.contains(f.path));
        made.single.deleteSync();
        throw late_;
      };
      expectError(await tool(code, 'create_page', {'title': 'New', 'parent_id': p1}), 'The page may have been created. List the binder before trying again.');
      expect(gate().afterNewOnce == null, isTrue);
    });

    test('an append that fails with another version in the file since: it may have been saved', () async {
      await ready();
      final before = fileOf(p2).readAsStringSync();
      gate().afterSaveOnce = () async {
        expect(textOf(note), contains('wombat'), reason: 'it landed');
        fileOf(p2).writeAsStringSync(before);
        throw late_;
      };
      expectError(await tool(code, 'edit_box', more()), aiPublicationUnsureText);
    });

    test('an append whose place another file takes during the publish: it may have been saved, and it is not applied again', () async {
      await ready();
      final older = fileOf(p2).readAsStringSync();
      final newer = writePage(readPage(older).withMeta(readPage(older).meta.withTitle('Synced')));
      addTearDown(() => debugAfterMoveAside = null);
      debugAfterMoveAside = (target) async {
        debugAfterMoveAside = null;
        File(target).writeAsStringSync(newer);
      };
      expectError(await tool(code, 'edit_box', more()), aiPublicationUnsureText);
      expect(fileOf(p2).readAsStringSync(), newer);
    });

    test('an append that fails before its publish: nothing was changed, and sent again it is there once', () async {
      await ready();
      final before = fileOf(p2).readAsStringSync();
      gate().failReplace = const FileSystemException('disk full');
      expectError(await tool(code, 'edit_box', more()), AiLinkCode.saveFailed.defaultMessage);
      expect(fileOf(p2).readAsStringSync(), before);
      gate().failReplace = null;
      expect((await tool(code, 'edit_box', more())).ok, isTrue);
      expect('wombat'.allMatches(textOf(note)), hasLength(1));
    });

    test('an append that stops with an error nothing expects: it may have been saved', () async {
      await ready();
      nb.syncHook = (point, _) async {
        if (point == 'closed-update-read') throw StateError('unexpected');
      };
      expectError(await tool(code, 'edit_box', more()), aiPublicationUnsureText);
    });

    test("an append on the open page that can't be saved: kept on screen, and not to be sent again", () async {
      await ready();
      await nb.open(p2);
      gate().failReplace = const FileSystemException('disk full');
      expectError(await tool(code, 'edit_box', more()), aiKeptText);
      gate().failReplace = null;
      await nb.retrySave();
      expect('wombat'.allMatches(textOf(note)), hasLength(1));
    });

    test('create_page that fails before its publish: nothing was changed, no page', () async {
      await ready();
      final before = pageFiles();
      nb.syncHook = (point, _) async {
        if (point == 'new-before-publish') throw const FileSystemException('disk full');
      };
      expectError(await tool(code, 'create_page', {'title': 'New', 'parent_id': p1}), AiLinkCode.saveFailed.defaultMessage);
      expect(pageFiles(), before);
    });

    test('create_page whose publish the system refuses for certain: nothing was changed, no page', () async {
      await ready();
      final before = pageFiles();
      var refused = 0;
      debugPublishAsAndroid = true;
      nonLinkPublisher = (from, to, hook, {retainLink = false}) {
        hook?.call();
        refused++;
        throw FileSystemException('no space', to, OSError('', Platform.isWindows ? 112 : 28));
      };
      final r = await tool(code, 'create_page', {'title': 'New', 'parent_id': p1});
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
      expect(refused, 1);
      expectError(r, AiLinkCode.saveFailed.defaultMessage);
      expect(pageFiles(), before);
    });

    for (final (op, args) in <(String, Map<String, Object?> Function())>[
      ('edit_box', more),
      ('create_box', () => {'page_id': p2, 'content': 'two'}),
      ('rename_page', () => {'page_id': p2, 'title': 'Renamed'}),
    ]) {
      test('$op on a closed page whose file is damaged: unreadable, the file unchanged', () async {
        await ready();
        fileOf(p2).writeAsStringSync('{"nodes": [');
        expectError(await tool(code, op, args()), "This page's file can't be read as a page, so it was left as it is.");
        expect(fileOf(p2).readAsStringSync(), '{"nodes": [');
      });
    }

    // Lets the steward roll [note] over.
    void allowRollover() {
      final live = onDisk(p2);
      final b = live.node(note)! as BoxRecord;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final set = dataWithSettings(d, boxSettingsWithRollover(settingsOfData(d), mode: RolloverMode.fromWire('steward')!));
      fileOf(p2).writeAsStringSync(
        writePage(live.replaceNode(b.withContent(data: RawJson.encode(set), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'set'))),
      );
    }

    Future<AiLinkResponse> roll(String archive) =>
        tool(code, 'rollover_box', {'page_id': p2, 'box_id': note, 'archive_page': archive, 'reason': 'stage closed'});

    test("a rollover to the steward's own closed page whose copy lands and then fails goes on: one copy, the box cleared", () async {
      await ready();
      allowRollover();
      await nb.open(await nb.createPage(binderPath: binderPath)); // the steward's page is closed
      final before = boxes(p1);
      gate().afterSaveOnce = () async => throw late_;
      final r = await roll(p1);
      expect(gate().afterSaveOnce == null, isTrue, reason: 'the write failed after it landed');
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
      expect(boxes(p1), before + 1);
      expect(textOf(note), isNot(contains('one')));
    });

    test('a rollover whose archive page is damaged: unreadable, both files unchanged', () async {
      await ready();
      allowRollover();
      final p3 = await nb.createPage(binderPath: binderPath);
      fileOf(p3).writeAsStringSync('{"nodes": [');
      final live = fileOf(p2).readAsStringSync();
      expectError(await roll(p3), "This page's file can't be read as a page, so it was left as it is.");
      expect(fileOf(p3).readAsStringSync(), '{"nodes": [');
      expect(fileOf(p2).readAsStringSync(), live);
    });

    for (final (what, answer) in [
      ('meets a file error', 'The app could not save the change.'),
      ('finds the page damaged', "The box's page file can't be read as a page."),
      ('finds the box turned off', 'This box does not take writes from an AI.'),
      // Codex 2026-12-29 R-11: these two answered that the copy stays.
      ('finds the archive page gone', 'Noted is busy (it may still be starting). Try again in a moment.'),
      ('keeps meeting a changed page, the archive page gone', 'The page keeps changing. Try again.'),
    ]) {
      test('a rollover whose clear $what: the answer says that a copy may be there, and sent again there is one copy', () async {
        await ready();
        allowRollover();
        final p3 = await nb.createPage(binderPath: binderPath);
        final live = fileOf(p2).readAsStringSync();
        addTearDown(() => nb.rolloverHookForTest = null);
        nb.rolloverHookForTest = (s) async {
          if (s != 'verified') return;
          switch (what) {
            case 'meets a file error':
              gate().failReplace = const FileSystemException('disk full');
            case 'finds the page damaged':
              fileOf(p2).writeAsStringSync('{"nodes": [');
            case 'finds the box turned off':
              final p = onDisk(p2);
              fileOf(p2).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType('noted.note', false))));
            default:
              final changes = what.startsWith('keeps') ? 4 : 1;
              var reads = 0;
              nb.syncHook = (point, _) async {
                if (point != 'closed-update-read') return;
                if (++reads == changes) {
                  fileOf(p3).renameSync('${fileOf(p3).path}.away');
                } else {
                  fileOf(p2).writeAsStringSync('$live${' ' * reads}');
                }
              };
          }
        };
        final r = await roll(p3);
        expect((r as AiLinkError).message, '$answer A copy may be on the archive page: check it before trying again. The live entries were not cleared.');
        nb.rolloverHookForTest = null;
        nb.syncHook = null;
        gate().failReplace = null;
        final away = File('${fileOf(p3).path}.away');
        if (away.existsSync()) away.renameSync(fileOf(p3).path);
        fileOf(p2).writeAsStringSync(live);
        expect(boxes(p3), 1);
        final again = await roll(p3);
        expect(again, isA<AiLinkStewardDone>(), reason: again is AiLinkError ? again.message : '$again');
        expect(boxes(p3), 1);
        expect(textOf(note), isNot(contains('one')));
      });
    }

    for (final step in ['copy', 'clear']) {
      test('a rollover whose $step lands and then fails goes on as if it had not failed: one copy, the box cleared', () async {
        await ready();
        allowRollover();
        final p3 = await nb.createPage(binderPath: binderPath);
        void arm() => gate().afterSaveOnce = () async => throw late_;
        if (step == 'copy') {
          arm();
        } else {
          nb.rolloverHookForTest = (s) async {
            if (s == 'verified') arm();
          };
          addTearDown(() => nb.rolloverHookForTest = null);
        }
        final r = await roll(p3);
        expect(gate().afterSaveOnce == null, isTrue, reason: 'the write failed after it landed');
        expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? '${r.code} ${r.message}' : '$r');
        expect(boxes(p3), 1);
        expect((onDisk(p3).nodes.single as BoxRecord).snapshotText, contains('one'));
        expect(textOf(note), isNot(contains('one')));
      });
    }
  });
}
