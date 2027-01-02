// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart' show TroubleKind;
import 'package:noted_core/noted_core.dart';

import 'support/held_reads.dart';
import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';

// rollover_box in the running app (task 8): one steward job copies a box's
// entries to a sealed archive box, verifies it from the archive file and
// clears them, each page published by compare-and-swap on its file, open or
// not. Each race the design names is a hook between two of the steps.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String p1; // opened first
  late String p2;
  late String code;
  late String codeId;

  Future<AiLinkResponse> tool(String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_rollover_app');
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
    p1 = await nb.createPage(binderPath: binderPath);
    p2 = await nb.createPage(binderPath: binderPath);
    await nb.open(p1);
    await nb.insertSteward();
    final box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
    code = await nb.connectSteward(box, 'Mine');
    codeId = parseAiToken(code)!.id;
    expect((await tool('steward_info')).ok, isTrue);
  });
  tearDown(() async {
    nb.rolloverHookForTest = null;
    nb.syncHook = null;
    nb.asideDeleteHookForTest = null;
    nb.asideFinalReadHookForTest = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  File fileOf(String page) => File('$binderPath/$page.canvas');
  NotedPage saved(String page) => readPage(fileOf(page).readAsStringSync());
  List<String> texts(BoxRecord b) => [for (final x in rolloverBlocksOf(b.data)!) aiBlockText(x as Map)];
  List<String> strays(String page) => [
    for (final f in Directory(binderPath).listSync())
      if (f is File && f.path.contains(page) && !f.path.endsWith('$page.canvas') && !f.path.endsWith('.tmp')) f.path,
  ];

  // Changes [page]'s header on disk, as a sync brings it: the notebook hasn't read it yet.
  void headerOnDisk(String page, PageMeta Function(PageMeta m) change) {
    final p = saved(page);
    fileOf(page).writeAsStringSync(writePage(p.withMeta(change(p.meta))));
  }

  Future<void> setRollover(String page, String box, String mode, {int? limitKb}) async {
    final c = nb.current;
    if (c != null && c.page.id == page) {
      c.commitBoxSettings(box, boxSettingsWithRollover(c.boxSettingsOf(box), mode: RolloverMode.fromWire(mode)!, limitKb: limitKb));
      await nb.flush();
      return;
    }
    final p = saved(page);
    final b = p.node(box)! as BoxRecord;
    final d = (b.data!.decode()! as Map).cast<String, Object?>();
    final next = dataWithSettings(d, boxSettingsWithRollover(settingsOfData(d), mode: RolloverMode.fromWire(mode)!, limitKb: limitKb));
    fileOf(page).writeAsStringSync(
      writePage(p.replaceNode(b.withContent(data: RawJson.encode(next), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'set-$mode'))),
    );
  }

  // A steward-made note box on [page] (closed or open) with [text] as entries
  // and rollover set to [mode].
  Future<String> makeBox(String page, List<String> entries, {String mode = 'steward', int? limitKb}) async {
    final r = await tool('create_box', {'page_id': page, 'content': entries.join('\n\n')});
    expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
    final id = (r as AiLinkStewardDone).result['box']! as String;
    await setRollover(page, id, mode, limitKb: limitKb);
    return id;
  }

  // Appends an entry to a closed page's box on disk, as an AI Writer's closed
  // write or a sync would.
  void appendOnDisk(String page, String box, String t) {
    final p = saved(page);
    final b = p.node(box)! as BoxRecord;
    final d = (b.data!.decode()! as Map).cast<String, Object?>();
    final doc = Map<String, Object?>.from(d['document']! as Map);
    doc['children'] = [
      ...(doc['children']! as List),
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': t},
          ],
        },
      },
    ];
    fileOf(page).writeAsStringSync(
      writePage(p.replaceNode(b.withContent(data: RawJson.encode({...d, 'document': doc}), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'app-$t'))),
    );
  }

  Map<String, Object?> args(String page, String box, String archive, {String? reason = 'stage closed'}) => {
    'page_id': page,
    'box_id': box,
    'reason': ?reason,
    'archive_page': archive,
  };

  List<BoxRecord> copies(String page) => [for (final n in saved(page).nodes) if (n is BoxRecord && n.isSealed) n];

  String err(AiLinkResponse r) {
    expect(r, isA<AiLinkError>(), reason: r is AiLinkError ? r.message : '$r');
    return (r as AiLinkError).message;
  }

  void expectReload(String page) {
    final text = fileOf(page).readAsStringSync();
    expect(writePage(readPage(text)), text, reason: 'reload equivalence of $page');
    final c = nb.current;
    if (c != null && c.page.id == page) {
      expect(writePage(c.page), text, reason: 'the open page equals its file');
    }
  }

  group('the rollover', () {
    test('closed live page, closed archive page: copy, verify, clear; reload equal; no stray file', () async {
      await nb.open(p1);
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final before = saved(p2).node(id)! as BoxRecord;
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      final c = copies(p1).single;
      expect(c.label, BoxLabel.snapshot);
      expect(c.changedAfterSealing, isFalse);
      expect(texts(c), ['one', 'two', 'three']);
      expect(c.data!.text, isNot(contains('owner')));
      final live = saved(p2).node(id)! as BoxRecord;
      expect(texts(live), ['']);
      final s = (live.data!.decode()! as Map)['settings']! as Map;
      final s0 = (before.data!.decode()! as Map)['settings']! as Map;
      expect(s['owner'], s0['owner']);
      expect((s['rollover']! as Map)['mode'], 'steward');
      expect((s['rollover']! as Map)['last']['id'], c.seal!.rollover);
      expect((s['rollover']! as Map)['last']['at'], c.seal!.to);
      expect(strays(p1), isEmpty);
      expect(strays(p2), isEmpty);
      expectReload(p1);
      expectReload(p2);
    });

    test('a managed archive page: the sealed copy gets its layout before it is sealed, in the flow below the rest', () async {
      await nb.open(p1);
      await nb.setManagedLayout(p2, false);
      await nb.setManagedLayout(p1, true);
      final id = await makeBox(p2, ['one', 'two']);
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      final c = copies(p1).single;
      expect(c.layout, isNotNull, reason: 'placed on the managed page');
      expect(c.layout!.area, LayoutArea.main);
      expect(c.bounds.x, 0);
      expect(c.bounds.y % 8, 0);
      expect(c.isCertifiedSeal, isTrue);
      expect(c.changedAfterSealing, isFalse);
      expectReload(p1);
    });

    test('a managed archive page: the copy sits below a main-area box already there, and a copy wider than the live box is an estimated height', () async {
      await nb.open(p1);
      await nb.setManagedLayout(p2, false);
      await nb.setManagedLayout(p1, true);
      final firstId = (await tool('create_box', {'page_id': p1, 'content': 'first', 'area': 'main'}) as AiLinkStewardDone).result['box']! as String;
      final id = await makeBox(p2, ['one', 'two']);
      expect((saved(p2).node(id)! as BoxRecord).bounds.width, isNot(LayoutArea.main.width));
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      final first = saved(p1).node(firstId)! as BoxRecord;
      final c = copies(p1).single;
      expect(first.layout!.area, LayoutArea.main);
      expect(c.bounds.y, greaterThanOrEqualTo(first.bounds.bottom + 24));
      expect(c.layout!.estimated, isTrue);
    });

    test('the open live page: the clear lands on screen as an outside edit and Undo of an earlier step is refused', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['one', 'two']);
      final steps = <String>[];
      nb.rolloverHookForTest = (step) async {
        steps.add(step);
        // The archive holds the copy, and the live file still its entries, when the clear starts.
        if (step == 'verified') {
          expect(texts(copies(p1).single), ['one', 'two']);
          expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two']);
        }
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      await nb.flush();
      expect(texts(nb.current!.page.node(id)! as BoxRecord), ['']);
      expect(steps, ['copied', 'verified']);
      expect(texts(saved(p2).node(id)! as BoxRecord), ['']);
      expectReload(p2);
      expectReload(p1);
      // An earlier step (the create) can't be undone over the cleared box.
      nb.current!.undo();
      final after = nb.current!.page.node(id);
      expect(after, isA<BoxRecord>(), reason: 'the box is still there');
      expect(texts(after! as BoxRecord), [''], reason: 'its text is unchanged by the Undo');
      expect(texts(copies(p1).single), ['one', 'two']);
    });

    test('the open archive page takes the copy in as an outside edit', () async {
      await nb.open(p1);
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      await nb.flush();
      final shown = nb.current!.page.nodes.whereType<BoxRecord>().where((b) => b.isSealed).single;
      expect(texts(shown), ['one', 'two', 'three']);
      expect(shown.changedAfterSealing, isFalse);
      expectReload(p1);
    });

    test('a second rollover of the emptied box is refused; entries added since stay and roll next time', () async {
      final id = await makeBox(p2, ['one', 'two']);
      expect(await tool('rollover_box', args(p2, id, p1)), isA<AiLinkStewardDone>());
      expect(err(await tool('rollover_box', args(p2, id, p1))), 'This box is empty.');
      appendOnDisk(p2, id, 'later');
      expect(texts(saved(p2).node(id)! as BoxRecord), ['', 'later']);
      expect(await tool('rollover_box', args(p2, id, p1)), isA<AiLinkStewardDone>());
      expect(copies(p1), hasLength(2));
      expect(texts(copies(p1).last).any((t) => t == 'later') || texts(copies(p1).first).any((t) => t == 'later'), isTrue);
    });
  });

  group('the append race', () {
    test('an entry appended after verify and before the clear stays after the removed prefix', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      nb.rolloverHookForTest = (step) async {
        if (step == 'verified') appendOnDisk(p2, id, 'appended');
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      expect(texts(copies(p1).single), ['one', 'two', 'three']);
      expect(texts(saved(p2).node(id)! as BoxRecord), ['appended']);
    });

    test('an entry appended while the live page is read (the file changes under the publish) is retried', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      var done = false;
      nb.syncHook = (point, path) async {
        if (point == 'closed-update-read' && path.contains(p2) && !done && copies(p1).isNotEmpty) {
          done = true;
          appendOnDisk(p2, id, 'mid');
        }
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      expect(texts(saved(p2).node(id)! as BoxRecord), ['mid']);
      expect(copies(p1), hasLength(1), reason: 'the copy is not redone');
    });

    test('open live page, an unsaved append when the clear publishes: both versions kept, no entry lost', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['one', 'two']);
      var done = false;
      nb.syncHook = (point, path) async {
        if (point == 'closed-update-read' && path.contains(p2) && !done && copies(p1).isNotEmpty) {
          done = true;
          // Typed (or an AI append taken into the model) and not yet saved.
          final c = nb.current!;
          final b = c.page.node(id)! as BoxRecord;
          final d = (b.data!.decode()! as Map).cast<String, Object?>();
          final doc = Map<String, Object?>.from(d['document']! as Map);
          doc['children'] = [
            ...(doc['children']! as List),
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {'insert': 'unsaved'},
                ],
              },
            },
          ];
          c.replaceBoxData({id: nb.modules.codecs.codecFor('noted.note')!.decode({...d, 'document': doc}, 1)});
        }
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      await nb.flush();
      expect(texts(copies(p1).single), ['one', 'two']);
      final all = jsonEncode(nb.current!.page.node(id)!.toRaw().text);
      expect(all, contains('unsaved'), reason: 'the unsaved entry is on the page, as the box or in its conflict');
      // Both versions are kept in the box's conflict, and a rollover is refused.
      final live = nb.current!.page.node(id)! as BoxRecord;
      expect(live.isConflicted, isTrue);
      final versions = [live.toRaw().text, for (final c in live.conflicts) c.node?.text ?? ''];
      expect(versions.where((v) => v.contains('unsaved')), hasLength(1), reason: 'the typed version');
      expect(versions.where((v) => !v.contains('unsaved')), hasLength(1), reason: 'the version the rollover made');
      expect(err(await tool('rollover_box', args(p2, id, p1))), contains('conflict'));
    });
  });

  group('verify before clear', () {
    test('the archive replaced without the copy, then with a changed block: no clear, the live bytes unchanged', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final archiveBefore = fileOf(p1).readAsStringSync();
      final liveBefore = fileOf(p2).readAsStringSync();
      nb.rolloverHookForTest = (step) async {
        if (step == 'copied') fileOf(p1).writeAsStringSync(archiveBefore);
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(err(r), 'The archive copy could not be verified. $aiRolloverNotClearedText');
      expect(fileOf(p2).readAsStringSync(), liveBefore);
      nb.rolloverHookForTest = (step) async {
        if (step != 'copied') return;
        final c = copies(p1).single;
        final text = fileOf(p1).readAsStringSync().replaceFirst('"one"', '"ONE"');
        expect(text, isNot(fileOf(p1).readAsStringSync()));
        expect(readPage(text).node(c.id), isNotNull);
        fileOf(p1).writeAsStringSync(text);
      };
      // A copy with a changed block does not verify either: no clear.
      final r2 = await tool('rollover_box', args(p2, id, p1));
      expect(err(r2), contains('could not be verified'));
      expect(fileOf(p2).readAsStringSync(), liveBefore);
      // Without interference the rerun makes a good copy and clears.
      nb.rolloverHookForTest = null;
      final r3 = await tool('rollover_box', args(p2, id, p1));
      expect(r3, isA<AiLinkStewardDone>(), reason: r3 is AiLinkError ? r3.message : '$r3');
    });

    // Area invariants R-4: at each step between the copy and the removal. An AI box: a
    // note's type can't be turned off (0111).
    group('the archive page no longer allows the type, so the copy is not decoded', () {
      var decoded = 0;
      late String parent;
      late String archive; // not the steward's page, whose file the job watches
      late String strict; // a page that turns the type off
      late Zone outside; // the job's own zone may not queue a save
      final ways = <String, Future<void> Function()>{
        // As a sync brings it: the notebook hasn't read it yet.
        'its own header': () async {
          final p = saved(archive);
          fileOf(archive).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
        },
        'a page above': () => nb.setBoxType(parent, aiBoxTypeId, false),
        // The user's choice counts at once; its save waits behind the job.
        'the binder': () async => outside.run(() => unawaited(nb.setBinderBoxType(binderPath, aiBoxTypeId, false))),
        // R-2: on disk only, above the archive page.
        'a page above, on disk': () async => headerOnDisk(parent, (m) => m.withBoxType(aiBoxTypeId, false)),
        'the binder, on disk': () async {
          final f = File('$binderPath/$binderFileName');
          f.writeAsStringSync(Binder.parse(f.readAsStringSync()).withBoxType(aiBoxTypeId, false).write());
        },
        // R-1: moved by a sync, the watcher not run yet.
        'moved on disk under a page that turns it off': () async => headerOnDisk(archive, (m) => m.withParent(strict)),
        'moved on disk under a page not listed yet': () async => headerOnDisk(archive, (m) => m.withParent(newId())),
      };
      setUp(() async {
        outside = Zone.current;
        decoded = 0;
        parent = await nb.createPage(binderPath: binderPath);
        archive = await nb.createPage(binderPath: binderPath, parentId: parent);
        strict = await nb.createPage(binderPath: binderPath);
        await nb.setBoxType(strict, aiBoxTypeId, false);
        await nb.open(parent); // so its header changes without a wait
      });
      tearDown(() => archiveDecodeHookForTest = null);

      Future<String> makeAiBox([String? page]) async {
        final on = page ?? p2;
        final r = await tool('create_ai_box', {'page_id': on});
        expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
        final id = (r as AiLinkStewardDone).result['box']! as String;
        await setRollover(on, id, 'steward');
        for (final t in ['one', 'two', 'three']) {
          appendOnDisk(on, id, t);
        }
        return id;
      }

      Future<void> turnOff(String way) async {
        await ways[way]!();
        archiveDecodeHookForTest = (_) => decoded++;
      }

      for (final way in ways.keys) {
        for (final at in ['copied', 'verified', 'the live page is read']) {
          test('$way, at $at: nothing leaves the live box', () async {
            final id = await makeAiBox();
            final before = fileOf(p2).readAsBytesSync();
            final entries = texts(saved(p2).node(id)! as BoxRecord);
            expect(entries, containsAllInOrder(['one', 'two', 'three']));
            var done = false;
            Future<void> once() async {
              if (done) return;
              done = true;
              await turnOff(way);
            }

            nb.rolloverHookForTest = (step) async => step == at ? await once() : null;
            nb.syncHook = (point, path) async {
              if (at == 'the live page is read' && point == 'closed-update-read' && path.contains(p2)) await once();
            };
            final said = err(await tool('rollover_box', args(p2, id, archive)));
            expect(done, isTrue);
            expect(said, endsWith(aiRolloverNotClearedText));
            // From the clear on, the live page is asked first: the binder is above both.
            if (at == 'copied') expect(said, startsWith('The archive page does not allow this kind of box.'));
            if (at != 'copied' && way.startsWith('the binder')) expect(said, startsWith('This box does not take writes'));
            expect(decoded, 0);
            expect(fileOf(p2).readAsBytesSync(), before);
            expect(copies(archive).single.typeId, aiBoxTypeId);
            expect(texts(copies(archive).single), entries);
          });
        }

        test('$way, once the live file is replaced: the old bytes are kept', () async {
          final id = await makeAiBox();
          final before = fileOf(p2).readAsStringSync();
          final kept = <String>[];
          nb.asideDeleteHookForTest = (path) async {
            if (!path.contains(p2)) return;
            nb.asideDeleteHookForTest = null;
            await turnOff(way);
          };
          final r = await tool('rollover_box', args(p2, id, archive));
          expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
          expect(decoded, 0);
          kept.addAll([for (final s in strays(p2)) File(s).readAsStringSync()]);
          expect(kept, contains(before));
        });

        if (way == 'a page above, on disk' || way == 'the binder, on disk' || way.startsWith('moved')) {
          test('$way, before the copy is made: refused, nothing is written', () async {
            final id = await makeAiBox();
            await turnOff(way);
            final before = [for (final p in [p2, archive]) fileOf(p).readAsBytesSync()];
            expect((await tool('rollover_box', args(p2, id, archive))).ok, isFalse);
            expect([for (final p in [p2, archive]) fileOf(p).readAsBytesSync()], before);
            expect(decoded, 0);
          });
        }
      }

      group('the page above the live page turns the type off on disk', () {
        late String liveParent, live, id;
        setUp(() async {
          liveParent = await nb.createPage(binderPath: binderPath);
          live = await nb.createPage(binderPath: binderPath, parentId: liveParent);
          await nb.open(parent);
          id = await makeAiBox(live);
        });
        tearDown(() => archiveReadHookForTest = null);
        void off() => headerOnDisk(liveParent, (m) => m.withBoxType(aiBoxTypeId, false));

        test('when its file is read: refused, the live file unchanged', () async {
          final before = fileOf(live).readAsBytesSync();
          nb.rolloverHookForTest = (step) async => step == 'verified' ? off() : null;
          final said = err(await tool('rollover_box', args(live, id, archive)));
          expect(said, allOf(startsWith('This box does not take writes'), endsWith(aiRolloverNotClearedText)));
          expect(fileOf(live).readAsBytesSync(), before);
        });

        test('right before its file is replaced: refused, the live file unchanged', () async {
          final before = fileOf(live).readAsBytesSync();
          var read = false;
          // Inside the publish's first check, after the page's own answer.
          archiveReadHookForTest = (_) {
            archiveReadHookForTest = null;
            read = true;
            off();
          };
          final said = err(await tool('rollover_box', args(live, id, archive)));
          expect(read, isTrue);
          expect(said, endsWith(aiRolloverNotClearedText));
          expect(fileOf(live).readAsBytesSync(), before);
          expect(strays(live), isEmpty);
        });
      });
    });

    test('the archive replaced after verify, when the live page is read: the publish is refused and nothing is cleared', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final archiveBefore = fileOf(p1).readAsStringSync();
      final liveBefore = fileOf(p2).readAsStringSync();
      nb.syncHook = (point, path) async {
        if (point == 'closed-update-read' && path.contains(p2)) fileOf(p1).writeAsStringSync(archiveBefore);
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r.ok, isFalse, reason: r is AiLinkError ? r.message : '$r');
      expect(fileOf(p2).readAsStringSync(), liveBefore);
      expect(strays(p2), isEmpty);
    });

    test('the archive replaced after the live publish, before retirement: the old bytes are kept as a conflict copy', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final archiveBefore = fileOf(p1).readAsStringSync();
      nb.asideDeleteHookForTest = (path) async {
        if (path.contains(p2)) fileOf(p1).writeAsStringSync(archiveBefore);
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      nb.asideDeleteHookForTest = null;
      await nb.flush();
      // Every removed entry is in a file on disk: the live page (the merged
      // conflict copy brings them back as a conflict) or the kept copy.
      var found = fileOf(p2).readAsStringSync().contains('"three"');
      for (final s in strays(p2)) {
        found = found || File(s).readAsStringSync().contains('"three"');
      }
      expect(found, isTrue);
    });

    test('2c-prime: the archive replaced at the drop\'s final read: the set-aside is kept as a conflict copy', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final archiveBefore = fileOf(p1).readAsStringSync();
      nb.asideFinalReadHookForTest = (path) async {
        if (path.contains(p2)) fileOf(p1).writeAsStringSync(archiveBefore);
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      nb.asideFinalReadHookForTest = null;
      await nb.flush();
      var found = fileOf(p2).readAsStringSync().contains('"three"');
      for (final s in strays(p2)) {
        found = found || File(s).readAsStringSync().contains('"three"');
      }
      expect(found, isTrue, reason: 'every removed entry is in a file on disk');
      expect(strays(p2), isNotEmpty, reason: 'the old bytes are kept');
    });

    test('the open page\'s file is read slowly after an unconfirmed clear: the folder is free meanwhile, and the page takes in what the file holds by then', () async {
      final id = await makeBox(p1, ['one', 'two', 'three']);
      await nb.flush();
      final before = saved(p1);
      String titled(String t) => writePage(before.withMeta(before.meta.withTitle(t)));
      final reads = HeldReads.install();
      final read = Completer<HeldRead>();
      nb.asideFinalReadHookForTest = (path) async {
        if (!path.contains(p1)) return;
        nb.asideFinalReadHookForTest = null;
        fileOf(p1).writeAsStringSync(titled('Older'));
        read.complete(reads.hold(fileOf(p1).path));
      };
      final r = tool('rollover_box', args(p1, id, p2));
      final held = await read.future;
      await realIoUntil(() => held.asked, 'the read of the open page\'s file');
      await nb.folderLocks.run(Directory(binderPath), () async => fileOf(p1).writeAsStringSync(titled('Newer'))).timeout(const Duration(seconds: 5));
      held.end();
      expect((await r as AiLinkError).message, '$aiPublicationUnsureText $aiRolloverCopyText');
      expect(nb.current!.page.id, p1);
      expect(nb.current!.page.meta.title, 'Newer');
    });

    test('the read of the open page\'s file never returns after an unconfirmed clear: the answer comes, the page says it is not saved until a later try takes in what the file holds, and typing is saved', () async {
      final id = await makeBox(p1, ['one', 'two', 'three']);
      await nb.flush();
      final before = saved(p1);
      final reads = HeldReads.install();
      late HeldRead held;
      nb.asideFinalReadHookForTest = (path) async {
        if (!path.contains(p1)) return;
        nb.asideFinalReadHookForTest = null;
        fileOf(p1).writeAsStringSync(writePage(before.withMeta(before.meta.withTitle('Theirs'))));
        held = reads.hold(fileOf(p1).path);
      };
      final r = await tool('rollover_box', args(p1, id, p2)).timeout(const Duration(seconds: 20));
      expect(held.asked, isTrue, reason: 'set-up');
      expect((r as AiLinkError).message, '$aiPublicationUnsureText $aiRolloverCopyText');
      expect(nb.trouble.kind, TroubleKind.failing);
      Future<void> settled(String what) => realIoUntil(() => !nb.trouble.isTrouble && nb.inFlightForTest == 'a read for the save chain running', what);
      await settled('a later try');
      expect(nb.current!.page.meta.title, 'Theirs');
      nb.current!.createBoxAt(const Bounds(900, 900, 0, 0));
      final typed = nb.current!.page.nodes.last.id;
      await nb.flush();
      await settled('the save');
      expect(saved(p1).node(typed), isNotNull);
      expect(saved(p1).meta.title, 'Theirs');
      fileOf(p1).writeAsStringSync(writePage(saved(p1).withMeta(before.meta.withTitle('Newer'))));
      await nb.checkFile(fileOf(p1).path);
      held.end();
      await settleNotebooks(notebooks: [nb]);
      expect(nb.current!.page.meta.title, 'Newer', reason: 'the late answer is not used');
      expect(saved(p1).node(typed), isNotNull);
    });

    // Discovery 2, R-1: the page a steward job published is read back for the
    // session that shows it; a text that isn't that page's is not taken as known.
    for (final malformed in [false, true]) {
      test('discovery 2 R-1: ${malformed ? 'a file that is no page' : 'another page\'s file'} at the open page\'s place after the clear: the user\'s edit does not overwrite it', () async {
        final id = await makeBox(p1, ['one', 'two', 'three']);
        await nb.flush();
        final other = malformed ? '{' : fileOf(p2).readAsStringSync();
        nb.asideFinalReadHookForTest = (path) async {
          if (!path.contains(p1)) return;
          nb.asideFinalReadHookForTest = null;
          fileOf(p1).writeAsStringSync(other);
        };
        final r = await tool('rollover_box', args(p1, id, p2));
        expect(nb.asideFinalReadHookForTest, isNull, reason: 'the clear was published');
        expect((r as AiLinkError).message, '$aiPublicationUnsureText $aiRolloverCopyText');
        final c = nb.current!;
        expect(c.page.id, p1);
        final codec = nb.modules.codecs.codecFor((c.page.node(id)! as BoxRecord).typeId)!;
        final d = ((c.page.node(id)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();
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
        expect(c.replaceBoxData({id: codec.decode({...d, 'document': doc}, 1)}), 1);
        await nb.flush();
        await Future<void>.delayed(Duration.zero);
        expect(fileOf(p1).readAsStringSync() == other, isTrue, reason: 'the other file is unchanged');
        expect(writePage(nb.current!.page).contains('typed'), isTrue, reason: 'the edit is kept');
      });
    }
    test('R-2: the archive put back while the live publication is read for the drop: the set-aside is kept', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final archiveBefore = fileOf(p1).readAsStringSync();
      String same(String path) => File(path).absolute.path.replaceAll('\\', '/').toLowerCase();
      final live = same(fileOf(p2).path);
      var restored = false;
      addTearDown(() => storedReadObserver = null);
      nb.asideFinalReadHookForTest = (path) async {
        if (!path.contains(p2)) return;
        nb.asideFinalReadHookForTest = null;
        // The next read of the live page is the publication's.
        storedReadObserver = (path) {
          if (same(path) != live) return;
          storedReadObserver = null;
          fileOf(p1).writeAsStringSync(archiveBefore);
          restored = true;
        };
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(restored, isTrue, reason: 'the archive was put back during the publication read');
      expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '$r');
      await nb.flush();
      var found = fileOf(p2).readAsStringSync().contains('"three"');
      for (final s in strays(p2)) {
        found = found || File(s).readAsStringSync().contains('"three"');
      }
      expect(found, isTrue, reason: 'every removed entry is in a file on disk');
      expect(strays(p2), isNotEmpty, reason: 'the old bytes are kept');
    });

    // Verification R-1 (V-1): the older archive renamed over its path while
    // the drop's own archive read is under way (on POSIX the open handle still
    // gives the copy): the read's identity bracket sees the replace.
    test('V-1: the archive replaced during the drop\'s archive read itself: the set-aside is kept', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final archiveBefore = fileOf(p1).readAsStringSync();
      var replaced = false;
      addTearDown(() => archiveReadHookForTest = null);
      nb.asideFinalReadHookForTest = (path) async {
        if (!path.contains(p2)) return;
        nb.asideFinalReadHookForTest = null;
        // The next archive read is stillRedundant's, inside the drop.
        archiveReadHookForTest = (path) {
          archiveReadHookForTest = null;
          final older = File('${fileOf(p1).path}.older')..writeAsStringSync(archiveBefore);
          older.renameSync(fileOf(p1).path);
          replaced = true;
        };
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(replaced, isTrue, reason: 'the archive was replaced during its read');
      expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '$r');
      await nb.flush();
      var found = fileOf(p2).readAsStringSync().contains('"three"') || fileOf(p1).readAsStringSync().contains('"three"');
      for (final s in strays(p2)) {
        found = found || File(s).readAsStringSync().contains('"three"');
      }
      expect(found, isTrue, reason: 'every removed entry is in a file on disk');
      expect(strays(p2), isNotEmpty, reason: 'the old bytes are kept');
    });

    // Verification 2, R-1 (VR-1): the identity brackets the validation too.
    test('VR-1: the archive replaced while its bytes are validated, after the read: the set-aside is kept', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      final archiveBefore = fileOf(p1).readAsStringSync();
      var replaced = false;
      addTearDown(() => archiveValidatedHookForTest = null);
      nb.asideFinalReadHookForTest = (path) async {
        if (!path.contains(p2)) return;
        nb.asideFinalReadHookForTest = null;
        // The next archive check is stillRedundant's, inside the drop.
        archiveValidatedHookForTest = (path) {
          archiveValidatedHookForTest = null;
          final older = File('${fileOf(p1).path}.older')..writeAsStringSync(archiveBefore);
          older.renameSync(fileOf(p1).path);
          replaced = true;
        };
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(replaced, isTrue, reason: 'the archive was replaced during its validation');
      expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '$r');
      await nb.flush();
      var found = fileOf(p2).readAsStringSync().contains('"three"') || fileOf(p1).readAsStringSync().contains('"three"');
      for (final s in strays(p2)) {
        found = found || File(s).readAsStringSync().contains('"three"');
      }
      expect(found, isTrue, reason: 'every removed entry is in a file on disk');
      expect(strays(p2), isNotEmpty, reason: 'the old bytes are kept');
    });
  });

  group('crash and resume', () {
    test('a crash after the copy: the rerun resumes it, one copy, the clear completes', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      nb.rolloverHookForTest = (step) async {
        if (step == 'copied') throw const NotebookException('crash');
      };
      expect((await tool('rollover_box', args(p2, id, p1))).ok, isFalse);
      nb.rolloverHookForTest = null;
      expect(copies(p1), hasLength(1));
      expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two', 'three']);
      expect(await tool('rollover_box', args(p2, id, p1)), isA<AiLinkStewardDone>());
      expect(copies(p1), hasLength(1), reason: 'resumed, not copied again');
      expect(texts(saved(p2).node(id)! as BoxRecord), ['']);
    });
  });

  group('aborts at the clear leave the live box untouched', () {
    test('an early entry edited mid-flight', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      nb.rolloverHookForTest = (step) async {
        if (step == 'verified') {
          final text = fileOf(p2).readAsStringSync().replaceFirst('"one"', '"ONE"');
          fileOf(p2).writeAsStringSync(text);
        }
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r.ok, isFalse);
      expect(texts(saved(p2).node(id)! as BoxRecord), ['ONE', 'two', 'three']);
      expect(copies(p1), hasLength(1));
    });

    // Codex 2026-12-29 R-14: the answer looked the copy up, and decoded it.
    for (final inherited in [false, true]) {
      test('AI boxes turned off ${inherited ? 'in the binder' : 'on both pages'} before the clear: the archive page is not read again', () async {
        final p3 = await nb.createPage(binderPath: binderPath);
        await nb.open(p1);
        final id = ((await tool('create_ai_box', {'page_id': p2})) as AiLinkStewardDone).result['box']! as String;
        await setRollover(p2, id, 'steward');
        appendOnDisk(p2, id, 'one');
        Future<void>? off;
        nb.rolloverHookForTest = (step) async {
          if (step != 'verified') return;
          if (inherited) {
            off = Zone.root.run(() => nb.setBinderBoxType(binderPath, 'noted.ai', false));
          } else {
            for (final page in [p2, p3]) {
              final p = saved(page);
              fileOf(page).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType('noted.ai', false))));
            }
          }
        };
        var clearing = false;
        nb.syncHook = (point, path) async {
          if (point == 'closed-update-read' && path.contains(p2)) clearing = true;
        };
        final opened = <String>[];
        final r = await IOOverrides.runWithIOOverrides(
          () => tool('rollover_box', args(p2, id, p3)),
          _FilesOpened((path) {
            if (clearing && path.endsWith('$p3.canvas')) opened.add(path);
          }),
        );
        await off;
        expect(clearing, isTrue);
        expect(opened, isEmpty, reason: 'nothing of the archive page is read or decoded for the refusal');
        expect(err(r), 'This box does not take writes from an AI. $aiRolloverNotClearedText');
        expect(copies(p3), hasLength(1));
        expect(texts(saved(p2).node(id)! as BoxRecord), contains('one'));
      });
    }

    test('the code revoked before the clear: the answer says that a copy may be there', () async {
      final id = await makeBox(p2, ['one', 'two']);
      final box = saved(p1).nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
      Future<void>? revoked;
      nb.rolloverHookForTest = (step) async {
        if (step == 'verified') revoked = Zone.root.run(() => nb.revokeSteward(box, codeId));
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      await revoked;
      expect(err(r), 'The code or alias is no longer valid or allowed. Ask the user to check it in Noted. $aiRolloverNotClearedText');
      expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two']);
    });

    test('Off chosen on screen while the rollover runs stops the clear (R-3)', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['one', 'two', 'three']);
      Future<void>? off;
      nb.rolloverHookForTest = (step) async {
        // The controller takes Off now; its save waits behind this job.
        if (step == 'verified') off = Zone.root.run(() => nb.setBoxRollover(id, 'off'));
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      await off;
      expect(r.ok, isFalse, reason: r is AiLinkError ? r.message : '$r');
      expect(
        err(r),
        '$rolloverOffText $aiRolloverNotClearedText',
        reason: 'the answer says why, and that a copy may be there',
      );
      await nb.flush();
      expect(texts(nb.current!.page.node(id)! as BoxRecord), ['one', 'two', 'three']);
      expect(nb.rolloverModeOf(id), 'off');
    });

    test('the level lowered, or rollover turned off, between the copy and the clear', () async {
      for (final change in ['level', 'off']) {
        final id = await makeBox(p2, ['one', 'two', 'three']);
        nb.rolloverHookForTest = (step) async {
          if (step != 'verified') return;
          final p = saved(p2);
          final b = p.node(id)! as BoxRecord;
          final d = (b.data!.decode()! as Map).cast<String, Object?>();
          final s = Map<String, Object?>.from(d['settings']! as Map);
          if (change == 'level') {
            s['steward'] = {
              'access': {codeId: 'write'},
            };
          } else {
            s['rollover'] = {'mode': 'off'};
          }
          fileOf(p2).writeAsStringSync(
            writePage(p.replaceNode(b.withContent(data: RawJson.encode({...d, 'settings': s}), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'x$change'))),
          );
        };
        final r = await tool('rollover_box', args(p2, id, p1));
        expect(r.ok, isFalse, reason: change);
        expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two', 'three'], reason: change);
        nb.rolloverHookForTest = null;
      }
    });

    for (final unreadable in [false, true]) {
    test('the box gets ${unreadable ? 'an unreadable recorded version (area 2 R-6)' : 'a conflict'} between the copy and the clear', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      nb.rolloverHookForTest = (step) async {
        if (step != 'verified') return;
        final p = saved(p2);
        final b = p.node(id)! as BoxRecord;
        final other = b.withContent(data: b.data!, dataVersion: 1, snapshotText: 'x', newRev: 'other');
        fileOf(p2).writeAsStringSync(
          writePage(p.replaceNode(unreadable ? withRawRecords(b, '[$newerRecord]') : b.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]))),
        );
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r.ok, isFalse);
      expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two', 'three']);
    });
    }
  });

  group('refusals', () {
    Future<void> refused(Map<String, Object?> a, {String? text, bool unchanged = true}) async {
      final live = fileOf(p2).readAsStringSync();
      final archive = fileOf(p1).readAsStringSync();
      final r = await tool('rollover_box', a);
      expect(r.ok, isFalse, reason: r is AiLinkError ? r.message : '$r');
      if (text != null) expect(err(r), contains(text));
      if (unchanged) {
        expect(fileOf(p2).readAsStringSync(), live);
        expect(fileOf(p1).readAsStringSync(), archive, reason: 'no archive copy on a refusal');
      }
    }

    test('no archive page, the live page as the archive, an unreached page', () async {
      final id = await makeBox(p2, ['a', 'b']);
      final noArchive = args(p2, id, p1)..remove('archive_page');
      await refused(noArchive, text: rolloverNoArchiveText);
      await refused(args(p2, id, p2), text: "can't be the page");
      await refused(args(p2, id, 'nope'));
    });

    test('off, no reason, a long reason, level Write, a box the steward made no level in', () async {
      final id = await makeBox(p2, ['a', 'b'], mode: 'off');
      await refused(args(p2, id, p1), text: rolloverOffText);
      await setRollover(p2, id, 'steward');
      await refused(args(p2, id, p1, reason: null), text: 'reason');
      await refused(args(p2, id, p1, reason: 'x' * 201));
      final p = saved(p2);
      final b = p.node(id)! as BoxRecord;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final s = Map<String, Object?>.from(d['settings']! as Map)
        ..['steward'] = {
          'access': {codeId: 'write'},
        };
      fileOf(p2).writeAsStringSync(writePage(p.replaceNode(b.withContent(data: RawJson.encode({...d, 'settings': s}), dataVersion: 1, snapshotText: '', newRev: 'w'))));
      await refused(args(p2, id, p1), text: 'Organize');
    });

    test('a sealed box, an empty box, and a flow box', () async {
      final empty = await makeBox(p2, ['a']);
      await tool('edit_box', {'page_id': p2, 'box_id': empty, 'content': '', 'mode': 'replace'});
      final p = saved(p2);
      final b = p.node(empty)! as BoxRecord;
      // Empty it on disk, as a cleared box looks.
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final doc = Map<String, Object?>.from(d['document']! as Map)
        ..['children'] = [
          {'type': 'paragraph', 'data': {'delta': <Object?>[]}},
        ];
      fileOf(p2).writeAsStringSync(writePage(p.replaceNode(b.withContent(data: RawJson.encode({...d, 'document': doc}), dataVersion: 1, snapshotText: '', newRev: 'e'))));
      await refused(args(p2, empty, p1), text: 'empty');
      final sealedBox = await makeBox(p2, ['s1']);
      final p3 = saved(p2);
      final sb = p3.node(sealedBox)! as BoxRecord;
      fileOf(p2).writeAsStringSync(writePage(p3.replaceNode(sb.withSeal(BoxSeal(rev: sb.rev, at: 1, by: 'steward')))));
      await refused(args(p2, sealedBox, p1), text: sealedBoxText);
      final flow = await tool('create_flow_box', {'page_id': p2, 'ops': <Object?>[]});
      await refused(args(p2, (flow as AiLinkStewardDone).result['box']! as String, p1));
    });

    test('a box a Writer code is being issued for is refused busy, before the copy and at the clear', () async {
      final id = await makeBox(p2, ['one', 'two']);
      final mark = nb.holdIssuingForTest(p2, id)!;
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r.ok, isFalse);
      expect(err(r), aiBoxIssuingText);
      expect(copies(p1), isEmpty);
      nb.releaseIssuingForTest(mark);
      // Marked between the copy and the clear: the copy stays, nothing is cleared.
      Object? late;
      nb.rolloverHookForTest = (step) async {
        if (step == 'verified') late = nb.holdIssuingForTest(p2, id);
      };
      final r2 = await tool('rollover_box', args(p2, id, p1));
      expect(r2.ok, isFalse);
      expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two']);
      expect(copies(p1), hasLength(1));
      nb.releaseIssuingForTest(late!);
    });

    test('the box being edited, or with unsaved changes on screen, is refused', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['a', 'b']);
      nb.current!.setEditing(id, true);
      expect(err(await tool('rollover_box', args(p2, id, p1))), contains('being edited'));
      nb.current!.setEditing(id, false);
      expect(copies(p1), isEmpty);
    });

    for (final unreadable in [false, true]) {
    test('an archive page with ${unreadable ? 'an unreadable recorded version (area 2 R-6)' : 'a conflict'} is refused before the copy', () async {
      final id = await makeBox(p2, ['a', 'b']);
      final box = await makeBox(p1, ['x']);
      await nb.flush();
      final p = saved(p1);
      final b = p.node(box)! as BoxRecord;
      final other = b.withContent(data: b.data!, dataVersion: 1, snapshotText: 'y', newRev: 'o');
      fileOf(p1).writeAsStringSync(
        writePage(p.replaceNode(unreadable ? withRawRecords(b, '[$newerRecord]') : b.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]))),
      );
      await refused(
        args(p2, id, p1),
        text: unreadable
            ? "The archive page holds another version that can't be read here, so the box can't be rolled over."
            : 'The archive page has a conflict to settle first.',
        unchanged: false,
      );
      expect(texts(saved(p2).node(id)! as BoxRecord), ['a', 'b']);
      expect(copies(p1), isEmpty);
    });
    }

    test('a box with an unreadable recorded version is not rolled over, moved or offered a rollover setting (area 2 R-6)', () async {
      final id = await makeBox(p2, ['a', 'b']);
      final p = saved(p2);
      fileOf(p2).writeAsStringSync(writePage(p.replaceNode(withRawRecords(p.node(id)! as BoxRecord, '[$newerRecord]'))));
      await refused(args(p2, id, p1), text: "This box holds another version that can't be read here");
      final before = fileOf(p2).readAsStringSync();
      expect((await tool('move_box', {'page_id': p2, 'box_id': id, 'x': 900, 'y': 900})).ok, isFalse);
      expect((await tool('edit_box', {'page_id': p2, 'box_id': id, 'content': 'x', 'mode': 'append'})).ok, isFalse);
      await nb.open(p2);
      expect(nb.rolloverModeOf(id), isNull);
      expect((await tool('move_box', {'page_id': p2, 'box_id': id, 'x': 900, 'y': 900})).ok, isFalse);
      await nb.flush();
      expect(fileOf(p2).readAsStringSync(), before);
    });
  });

  group('two rollovers on stale bytes', () {
    // Another writer's whole rollover (copy then clear, its own id) lands on disk.
    void otherRollover(String box) {
      final live = saved(p2);
      final b = live.node(box)! as BoxRecord;
      final c = buildArchiveCopy(
        live: b,
        newBoxId: 'aaaaaaaaaaaaaaaa',
        bounds: const Bounds(40, 900, 360, 200),
        rolloverId: 'aaaaaaaaaaaaaaaa',
        after: null,
        from: null,
        to: 5000,
        reason: 'other',
        sourcePage: p2,
        rev: 'aaaaaaaaaaaaaaab',
      )!;
      fileOf(p1).writeAsStringSync(writePage(saved(p1).insertNode(c.box)));
      final cleared = clearRolledBlocks(b, c.blocks, rolloverId: 'aaaaaaaaaaaaaaaa', after: null, at: 5000, mode: RolloverMode.steward, newRev: 'aaaaaaaaaaaaaaac');
      fileOf(p2).writeAsStringSync(writePage(live.replaceNode(cleared.box!)));
    }

    test('A clears while B holds its copy: B\'s clear is refused, B reruns with a fresh copy, nothing is lost', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      nb.rolloverHookForTest = (step) async {
        if (step == 'verified') otherRollover(id);
      };
      final b1 = await tool('rollover_box', args(p2, id, p1));
      expect(b1.ok, isFalse, reason: b1 is AiLinkError ? b1.message : '$b1');
      nb.rolloverHookForTest = null;
      expect(texts(saved(p2).node(id)! as BoxRecord), ['']);
      expect(copies(p1), hasLength(2), reason: 'A\'s copy and B\'s unfinished copy');
      appendOnDisk(p2, id, 'later');
      final b2 = await tool('rollover_box', args(p2, id, p1));
      expect(b2, isA<AiLinkStewardDone>(), reason: b2 is AiLinkError ? b2.message : '$b2');
      expect(copies(p1), hasLength(3), reason: 'a fresh copy, B\'s stale one is not resumed');
      expect(texts(saved(p2).node(id)! as BoxRecord), ['']);
      final all = {for (final c in copies(p1)) ...texts(c)};
      expect(all, containsAll(['one', 'two', 'three', 'later']));
    });

    test('A cleared and the same entries are back: B\'s clear reaches the last.id check and is refused', () async {
      final id = await makeBox(p2, ['one', 'two', 'three']);
      nb.rolloverHookForTest = (step) async {
        if (step != 'verified') return;
        otherRollover(id);
        // The same entries again, in the box the other rollover cleared.
        final p = saved(p2);
        final b = p.node(id)! as BoxRecord;
        final d = (b.data!.decode()! as Map).cast<String, Object?>();
        final doc = Map<String, Object?>.from(d['document']! as Map);
        doc['children'] = [
          for (final t in ['one', 'two', 'three'])
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {'insert': t},
                ],
              },
            },
        ];
        fileOf(p2).writeAsStringSync(writePage(p.replaceNode(b.withContent(data: RawJson.encode({...d, 'document': doc}), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'again'))));
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r.ok, isFalse);
      expect(err(r), contains(rolloverMovedText));
      expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two', 'three']);
    });
  });

  group('an AI Writer write reports rollover_due', () {
    Future<(String, String)> aiBoxOn(String page) async {
      await nb.open(page);
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      nb.current!.insertBox(createBox(codec, const Bounds(10, 300, 200, 80)).withId('aiW'));
      await nb.flush();
      final w = await service.issue(AiCodeTarget.box('aiW'), role: AiCodeRole.writer, label: 'Chat');
      await service.setWriterPermission('aiW', AiWriterPermission.append);
      service.store.approveCode(parseAiToken(w)!.id);
      service.store.recordUse(parseAiToken(w)!.id);
      final c = nb.current!;
      c.commitBoxSettings('aiW', boxSettingsWithRollover(c.boxSettingsOf('aiW'), mode: RolloverMode.size, limitKb: 1));
      await nb.flush();
      return (w, 'aiW');
    }

    Future<AiLinkResponse> write(String w, String box, String text) =>
        nb.handleAiLink(AiLinkWriteBox(code: w, session: 's2', app: 'Chat', box: box, mode: AiLinkMode.append, content: text));

    test('open page: false while under the limit, true once over', () async {
      final (w, box) = await aiBoxOn(p2);
      final small = await write(w, box, 'x');
      expect(small, isA<AiLinkWritten>(), reason: small is AiLinkError ? small.message : '$small');
      expect((small as AiLinkWritten).rolloverDue, isFalse);
      final big = await write(w, box, 'y' * 2000);
      expect(big, isA<AiLinkWritten>());
      expect((big as AiLinkWritten).rolloverDue, isTrue);
      expect(jsonDecode(big.encode())['rollover_due'], isTrue);
    });

    // The user types past the limit on screen while the save of the write is in
    // flight: the answer reflects the saved bytes only (invariant 4).
    void typeOnScreen(String id, String text) {
      final c = nb.current!;
      final b = c.page.node(id)! as BoxRecord;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final doc = Map<String, Object?>.from(d['document']! as Map);
      doc['children'] = [
        ...(doc['children']! as List),
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': text},
            ],
          },
        },
      ];
      c.replaceBoxData({id: nb.modules.codecs.codecFor(b.typeId)!.decode({...d, 'document': doc}, b.dataVersion)});
    }

    test('open page: typing past the limit while the answer is read: rollover_due follows the saved file, not the screen', () async {
      final (w, box) = await aiBoxOn(p2);
      var typed = false;
      bool? savedDueThen;
      var screenDue = false;
      // The reading of the saved file for the answer: the user types past the
      // limit on screen first, unsaved (a save waits for the reading).
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase != 'reading' || typed || !fileOf(p2).readAsStringSync().contains('zz-marker')) return null;
        typed = true;
        savedDueThen = rolloverDue(saved(p2).node(box)! as BoxRecord);
        typeOnScreen(box, 'z' * 3000);
        screenDue = rolloverDue(nb.current!.page.node(box)! as BoxRecord);
        return null;
      };
      final r = await write(w, box, 'zz-marker');
      NotebookSteward.stewardPageReadHookForTest = null;
      expect(typed, isTrue, reason: 'the typing happened during the reading');
      expect(r, isA<AiLinkWritten>(), reason: r is AiLinkError ? r.message : '$r');
      expect(savedDueThen, isFalse, reason: 'the saved file is under the limit');
      expect(screenDue, isTrue, reason: 'the screen is over it');
      expect((r as AiLinkWritten).rolloverDue, isFalse, reason: 'the answer follows the saved file (invariant 4)');
    });

    test('closed page: true once over', () async {
      final (w, box) = await aiBoxOn(p2);
      await nb.open(p1);
      final big = await write(w, box, 'y' * 2000);
      expect(big, isA<AiLinkWritten>(), reason: big is AiLinkError ? big.message : '$big');
      expect((big as AiLinkWritten).rolloverDue, isTrue);
    });
  });

  group('the steward page as the archive page', () {
    test('a revocation synced into the steward page during the archive publish stops the clear (R-2)', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['one', 'two', 'three']);
      var done = false;
      nb.asideDeleteHookForTest = (path) async {
        if (done || !path.contains(p1) || copies(p1).isEmpty) return;
        done = true;
        // A sync client replaces the steward page: the snapshot stays, the code is revoked.
        final p = saved(p1);
        var next = p;
        for (final b in p.nodes.whereType<BoxRecord>()) {
          if (b.typeId != stewardBoxTypeId || b.isSealed) continue;
          final d = (b.data!.decode()! as Map).cast<String, Object?>();
          next = next.replaceNode(b.withContent(data: RawJson.encode({...d, 'revoked': [codeId]}), dataVersion: b.dataVersion, snapshotText: b.snapshotText, newRev: 'revoked'));
        }
        fileOf(p1).writeAsStringSync(writePage(next));
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(done, isTrue, reason: 'the hook ran');
      expect(r.ok, isFalse, reason: r is AiLinkError ? r.message : '$r');
      expect(texts(saved(p2).node(id)! as BoxRecord), ['one', 'two', 'three']);
    });
  });

  group('the box setting', () {
    test('mode and limit are stored in the box, one saved change, and a sealed box is offered none', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['a'], mode: 'off');
      expect(nb.rolloverModeOf(id), 'off');
      await nb.setBoxRollover(id, 'size', limitKb: 64);
      expect(nb.rolloverModeOf(id), 'size');
      expect(nb.rolloverLimitKbOf(id), 64);
      final stored = (saved(p2).node(id)! as BoxRecord).data!.text;
      expect(stored, contains('"limitKb":64'));
      await nb.setBoxRollover(id, 'steward');
      expect(nb.rolloverModeOf(id), 'steward');
      expect((saved(p2).node(id)! as BoxRecord).data!.text, isNot(contains('limitKb')));
      expectReload(p2);
    });

    test('a sealed box is offered no rollover setting', () async {
      final id = await makeBox(p2, ['a']);
      final p = saved(p2);
      final b = p.node(id)! as BoxRecord;
      fileOf(p2).writeAsStringSync(writePage(p.replaceNode(b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')))));
      await nb.open(p2);
      expect(nb.rolloverModeOf(id), isNull);
    });
  });

  group('size', () {
    test('a steward edit_box on the open page over the limit says rollover_due, from the saved file', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['seed'], mode: 'size', limitKb: 1);
      final r = await tool('edit_box', {'page_id': p2, 'box_id': id, 'content': 'y' * 2000, 'mode': 'append'});
      expect((r as AiLinkStewardDone).result['rollover_due'], isTrue);
    });

    test('two queued steward edit_box jobs on the open page: each answer carries only its own box\'s rollover_due', () async {
      await nb.open(p2);
      final x = await makeBox(p2, ['seed'], mode: 'size', limitKb: 1);
      final y = await makeBox(p2, ['seed'], mode: 'size', limitKb: 1);
      final a = tool('edit_box', {'page_id': p2, 'box_id': x, 'content': 'small', 'mode': 'append'});
      final b = tool('edit_box', {'page_id': p2, 'box_id': y, 'content': 'y' * 2000, 'mode': 'append'});
      final ra = await a, rb = await b;
      expect(ra, isA<AiLinkStewardDone>(), reason: ra is AiLinkError ? ra.message : '$ra');
      expect(rb, isA<AiLinkStewardDone>(), reason: rb is AiLinkError ? rb.message : '$rb');
      expect((ra as AiLinkStewardDone).result['box'], x);
      expect(ra.result.containsKey('rollover_due'), isFalse, reason: 'X is under its limit');
      expect((rb as AiLinkStewardDone).result['box'], y);
      expect(rb.result['rollover_due'], isTrue, reason: 'Y is over its limit');
    });

    test('a steward edit_box on the open page: typing past the limit while the answer is read: rollover_due follows the saved file', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['seed'], mode: 'size', limitKb: 1);
      var typed = false;
      bool? savedDueThen;
      var screenDue = false;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase != 'reading' || typed || !fileOf(p2).readAsStringSync().contains('zz-marker')) return null;
        typed = true;
        savedDueThen = rolloverDue(saved(p2).node(id)! as BoxRecord);
        final c = nb.current!;
        final b = c.page.node(id)! as BoxRecord;
        final d = (b.data!.decode()! as Map).cast<String, Object?>();
        final doc = Map<String, Object?>.from(d['document']! as Map);
        doc['children'] = [
          ...(doc['children']! as List),
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': 'z' * 3000},
              ],
            },
          },
        ];
        c.replaceBoxData({id: nb.modules.codecs.codecFor(b.typeId)!.decode({...d, 'document': doc}, b.dataVersion)});
        screenDue = rolloverDue(nb.current!.page.node(id)! as BoxRecord);
        return null;
      };
      final r = await tool('edit_box', {'page_id': p2, 'box_id': id, 'content': 'zz-marker', 'mode': 'append'});
      NotebookSteward.stewardPageReadHookForTest = null;
      expect(typed, isTrue, reason: 'the typing happened during the reading');
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      expect(savedDueThen, isFalse, reason: 'the saved file is under the limit');
      expect(screenDue, isTrue, reason: 'the screen is over it');
      expect((r as AiLinkStewardDone).result.containsKey('rollover_due'), isFalse, reason: 'the answer follows the saved file (invariant 4)');
    });

    test('a write to a box over its limit says rollover_due', () async {
      final id = await makeBox(p2, ['seed'], mode: 'size', limitKb: 1);
      final small = await tool('edit_box', {'page_id': p2, 'box_id': id, 'content': 'x', 'mode': 'append'});
      expect((small as AiLinkStewardDone).result.containsKey('rollover_due'), isFalse);
      final big = await tool('edit_box', {'page_id': p2, 'box_id': id, 'content': 'y' * 2000, 'mode': 'append'});
      expect((big as AiLinkStewardDone).result['rollover_due'], isTrue);
    });
  });

  group('the steward page-read gate', () {
    tearDown(() => NotebookSteward.stewardPageReadHookForTest = null);

    Future<void> within(Future<void> f, String what) =>
        f.timeout(const Duration(seconds: 20), onTimeout: () => throw TestFailure('Timed out: $what'));

    // The rollover reads the live box's file before the copy: through the gate,
    // so a closed-page rename (a write outside the job) holds back while it runs.
    test("the rollover's reading of the live file is a gated reading: a closed-page rename waits for it", () async {
      final id = await makeBox(p2, ['one', 'two']);
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      final held = Completer<void>();
      final release = Completer<void>();
      var armed = false;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (!armed) return null;
        if (phase == 'reading' && !held.isCompleted && StackTrace.current.toString().contains('_stewardRollover')) {
          held.complete();
          return release.future;
        }
        return null;
      };
      armed = true;
      final rolling = tool('rollover_box', args(p2, id, p1));
      await within(held.future, 'the rollover did not read through the gate');
      final before = saved(other).meta.title;
      final renaming = nb.rename(other, 'Renamed');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(saved(other).meta.title, before, reason: "the rename waits for the rollover's reading");
      release.complete();
      expect(await rolling, isA<AiLinkStewardDone>());
      await renaming;
      await nb.flush();
      expect(saved(other).meta.title, 'Renamed');
    });

    // The verify of the archive file, between the archive publish and the clear,
    // is a gated reading too: no read of a page file outside the gate.
    test("the rollover's verify of the archive file is a gated reading", () async {
      final id = await makeBox(p2, ['one', 'two']);
      await nb.flush();
      var step = '';
      nb.rolloverHookForTest = (s) async => step = s;
      var duringVerify = 0;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading' && step == 'copied') duringVerify++;
        return null;
      };
      final r = await tool('rollover_box', args(p2, id, p1));
      expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
      expect(duringVerify, 1, reason: 'one gated reading between the archive publish and the verified step');
    });

    // The check of rollover_due after a write on an open page reads the saved
    // file: a gated reading, made after the save landed (no other steward reading
    // of the job comes after it).
    test('rollover_due after a write is read through the gate', () async {
      await nb.open(p2);
      final id = await makeBox(p2, ['seed'], mode: 'size', limitKb: 1);
      var after = 0;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading' && fileOf(p2).readAsStringSync().contains('zz-marker')) after++;
        return null;
      };
      final r = await tool('edit_box', {'page_id': p2, 'box_id': id, 'content': 'zz-marker${'y' * 2000}', 'mode': 'append'});
      expect((r as AiLinkStewardDone).result['rollover_due'], isTrue);
      expect(after, 1, reason: 'the saved-bytes check of rollover_due is a gated reading');
    });
  });
}

// Tells [seen] the path of every file the code asks for.
final class _FilesOpened extends IOOverrides {
  _FilesOpened(this.seen);

  final void Function(String path) seen;

  @override
  File createFile(String path) {
    seen(path);
    return super.createFile(path);
  }
}
