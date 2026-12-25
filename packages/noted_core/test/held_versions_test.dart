// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the checks that let the last other copy of a version go may accept as
// proof that it is held: a sealed predecessor, a version placed under a new
// id, a recorded version this build can't read, and a published file that was
// replaced during the cleanup.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

const _sealS1 = '{"box":"s","rev":"s1","at":1000,"by":"steward","reason":"Stage 1"}';
const _unreadable = '{"at":5,"variant":{"text":"only here"}}';

// A box as stored; [data] is its text.
BoxRecord _node(String id, String data, String rev, {String? baseRev, String? seal, String? conflicts}) {
  final noted = [
    '"type":"test.plain","v":1,"rev":"$rev","data":${jsonEncode(data)}',
    if (baseRev != null) '"baseRev":"$baseRev"',
    if (seal != null) '"seal":$seal',
    if (conflicts != null) '"conflicts":$conflicts',
  ].join(',');
  final raw = RawJson.trusted(
    '{"id":"$id","type":"text","x":0,"y":0,"width":100,"height":50,"text":${jsonEncode(data)},"noted":{$noted}}',
  );
  return readNode(raw, fallbackId: id) as BoxRecord;
}

NotedPage _page(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

NotedPage _saved(NotedPage p) => readPage(writePage(p));

void main() {
  group('a sealed version is held only as itself or recorded (area 2026-12-16 R-2)', () {
    final certified = _node('s', 'one', 's1', seal: _sealS1);
    final edited = _node('s', 'two', 's2', baseRev: 's1', seal: _sealS1);

    test('the re-check: an older build\'s edit that names it as base does not hold it', () {
      final merged = _saved(mergeConflictCopy(_page([edited]), _page([certified]), CodecRegistry(), copyTime: 5, topOfChain: true).page);
      expect(consumedCopyHeld(merged, _page([certified]), topOfChain: true), isNull, reason: 'the merge itself holds it');
      expect(
        consumedCopyHeld(_page([edited]), _page([certified]), topOfChain: true),
        isNotNull,
        reason: 'the pre-merge file has only s2: "one" is nowhere in it',
      );
    });

    test('the merge check: a page with only the edit lost the certified version', () {
      expect(verifyConflictCopyMerge(_page([edited]), _page([edited]), _page([certified]), topOfChain: true), isNotNull);
      expect(verifyConflictCopyMerge(_page([edited]), _page([certified]), _page([edited]), topOfChain: true), isNotNull);
    });
  });

  test('Place both holds the other version under its new id (area 2026-12-16 R-5)', () {
    final mine = _node('a', 'mine', 'm1', baseRev: 'b0');
    final theirs = _node('a', 'theirs', 't1', baseRev: 'b0');
    final merged = mergeConflictCopy(_page([mine]), _page([theirs]), CodecRegistry(), copyTime: 5, topOfChain: true).page;
    final placed = _saved(placeBoth(merged, 'a'));
    expect([for (final n in placed.nodes) (n as BoxRecord).snapshotText], ['mine', 'theirs']);
    expect(consumedCopyHeld(placed, _page([theirs]), topOfChain: true), isNull);
  });

  test('Place both holds a version whose settings the copy lost (area 2026-12-16 R-5)', () {
    BoxRecord note(String text, String rev) {
      final data = jsonEncode(stewardNewNoteData(text, code: '3200000000000001'));
      return readNode(
        RawJson.trusted(
          '{"id":"a","type":"text","x":0,"y":0,"width":100,"height":50,"text":"$text",'
          '"noted":{"type":"noted.note","v":1,"rev":"$rev","baseRev":"b0","data":$data}}',
        ),
        fallbackId: 'a',
      ) as BoxRecord;
    }

    final theirs = note('theirs', 't1');
    final merged = mergeConflictCopy(_page([note('mine', 'm1')]), _page([theirs]), CodecRegistry(), copyTime: 5, topOfChain: true).page;
    final placed = _saved(placeBoth(merged, 'a'));
    final copy = placed.nodes.whereType<BoxRecord>().singleWhere((b) => b.id != 'a');
    expect(copy.snapshotText, 'theirs');
    expect(copy.data, isNot(theirs.data), reason: 'the owner is dropped from the copy');
    expect(consumedCopyHeld(placed, _page([theirs]), topOfChain: true), isNull);
  });

  test('Place both: a box whose number differs only in digits a double can\'t hold is not the other version', () {
    BoxRecord note(String text, String rev) {
      final data = jsonEncode({...stewardNewNoteData(text, code: '3200000000000001'), 'later': 0}).replaceFirst('"later":0', '"later":12345678901234567890');
      return readNode(
        RawJson.trusted(
          '{"id":"a","type":"text","x":0,"y":0,"width":100,"height":50,"text":"$text",'
          '"noted":{"type":"noted.note","v":1,"rev":"$rev","baseRev":"b0","data":$data}}',
        ),
        fallbackId: 'a',
      ) as BoxRecord;
    }

    final theirs = note('theirs', 't1');
    final merged = mergeConflictCopy(_page([note('mine', 'm1')]), _page([theirs]), CodecRegistry(), copyTime: 5, topOfChain: true).page;
    final text = writePage(placeBoth(merged, 'a'));
    expect('12345678901234567890'.allMatches(text), hasLength(2));
    expect(consumedCopyHeld(readPage(text), _page([theirs]), topOfChain: true), isNull);
    final id = readPage(text).nodes.whereType<BoxRecord>().singleWhere((b) => b.id != 'a').id;
    final at = text.indexOf('12345678901234567890', text.indexOf('"$id"'));
    final other = text.replaceRange(at, at + 20, '12345678901234567891');
    expect(consumedCopyHeld(readPage(other), _page([theirs]), topOfChain: true), isNotNull);
  });

  group('Place both: what does not stand for the other version (area 2026-12-16 R-5)', () {
    final mine = _node('a', 'mine', 'm1', baseRev: 'b0');
    final theirs = _node('a', 'theirs', 't1', baseRev: 'b0');
    String? held(List<CanvasNode> disk, List<CanvasNode> copy) =>
        consumedCopyHeld(_page(disk), _page(copy), topOfChain: true);

    test('a box edited after it was placed, or with other content', () {
      expect(held([mine, _node('n', 'theirs', 't1', baseRev: 'b0')], [theirs]), isNull, reason: 'control');
      expect(held([mine, _node('n', 'theirs, edited', 't2', baseRev: 't1')], [theirs]), isNotNull);
      expect(held([mine, _node('n', 'other text', 't1', baseRev: 'b0')], [theirs]), isNotNull);
      expect(held([mine, _node('n', 'theirs', 'x9')], [theirs]), isNotNull, reason: 'a box of its own with the same text');
    });

    test('one box for two copy boxes, or a box the copy has by its id', () {
      final other = _node('b', 'theirs', 't1', baseRev: 'b0');
      final placed = _node('n', 'theirs', 't1', baseRev: 'b0');
      expect(held([mine, _node('b', 'mine', 'm1'), placed], [theirs, other]), isNotNull);
      expect(held([mine, _node('b', 'mine', 'm1'), placed, placed.withId('n2')], [theirs, other]), isNull);
      expect(held([mine, other], [theirs, other]), isNotNull, reason: 'b stands for itself');
    });

    test('the copy\'s own recorded versions are still required', () {
      final recording = _node('a', 'theirs', 't1', baseRev: 'b0', conflicts: '[$_unreadable]');
      final placed = _node('n', 'theirs', 't1', baseRev: 'b0');
      expect(held([mine, placed], [recording]), isNotNull);
      expect(held([_node('a', 'mine', 'm1', conflicts: '[$_unreadable]'), placed], [recording]), isNull);
    });
  });

  group('a merge never drops an unreadable recorded version unseen (t1-storage V-7)', () {
    final a = _node('a', 'base', 'r1', conflicts: '[$_unreadable]');
    BoxRecord edit(String text, String rev) => _node('a', text, rev, baseRev: 'r1', conflicts: '[$_unreadable]');
    bool holds(NotedPage p) => writePage(p).contains(_unreadable);

    test('page merge: the entry is there, or the merge is reported as losing it', () {
      final base = _page([a]);
      for (final (mine, theirs) in [
        (_page([edit('mine', 'm1')]), _page([edit('theirs', 't1')])),
        (_page([edit('mine', 'm1')]), _page([])),
        (_page([]), _page([edit('theirs', 't1')])),
      ]) {
        final merged = mergePage(base, mine, theirs, CodecRegistry(), theirsTime: 5).page;
        expect(holds(merged) || mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: merged) != null, isTrue);
      }
    });

    test('conflict-copy merge and the recovery merge: the same', () {
      final original = _page([edit('mine', 'm1')]);
      final copy = _page([edit('theirs', 't1')]);
      for (final forRecovery in [false, true]) {
        final merged = mergeConflictCopy(original, copy, CodecRegistry(), copyTime: 5, topOfChain: true, forRecovery: forRecovery).page;
        final why = verifyConflictCopyMerge(_saved(merged), original, copy, topOfChain: true, forRecovery: forRecovery);
        // As an entry of the box itself: inside another recorded version it isn't shown.
        final field = (merged.node('a')! as BoxRecord).noted['conflicts'];
        final own = field != null && JsonSpanReader.readArray(field.text).any((e) => e.text == _unreadable);
        expect(own || why == 'a recorded version of box a was lost', isTrue, reason: '$why');
      }
    });

    test('replay put right after an overwrite: the same', () {
      final base = _page([a]);
      final mine = _page([edit('mine', 'm1')]);
      final r = recordLostEdits(base, mine, mine, _page([edit('theirs', 't1')]), at: 5);
      expect(holds(r.page) || r.recordsLost, isTrue);
    });
  });

  group('a published file replaced during the cleanup (area 2026-12-20 R-2)', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('noted_held'));
    tearDown(() => dir.deleteSync(recursive: true));

    // The displaced version holds a change nothing else has; sync puts an
    // older file at the target while the set-aside is about to go.
    Future<List<String>> replacedDuringCleanup(String name) async {
      final target = '${dir.path}/$name';
      File(target).writeAsStringSync('displaced');
      final tmp = File('${dir.path}/new.tmp')..writeAsStringSync('published');
      await replaceIfUnchanged(
        tmp,
        target,
        utf8.encode('displaced'),
        beforeAsideDelete: (_) async => File(target).writeAsStringSync('older'),
      );
      return [for (final f in dir.listSync().whereType<File>()) f.readAsStringSync()];
    }

    for (final name in ['0123456789abcdef.canvas', binderFileName, 'folder-access.json', 'photo.png']) {
      test('$name: the displaced version is still on disk', () async {
        expect(await replacedDuringCleanup(name), contains('displaced'));
      });
    }

    test('a binder change: an older binder file put back during the cleanup leaves the displaced one on disk', () async {
      final store = BinderStore(dir, retryDelay: Duration.zero);
      final original = Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first);
      expect(await store.create(original), BinderCreated.created);
      final file = File('${dir.path}/$binderFileName');
      final older = file.readAsStringSync();
      // A change made here that hasn't been uploaded.
      file.writeAsStringSync(original.withOwner('only here').write());
      store.beforeFinalCheck = (_) async => file.writeAsStringSync(older);
      final r = await store.update(BinderDelta(binderId: 'aa11', kind: BinderDeltaKind.cover, apply: (b) => b.withTitle('Renamed')));
      final onDisk = [for (final f in dir.listSync().whereType<File>()) f.readAsStringSync()];
      expect(onDisk.any((t) => t.contains('only here')), isTrue, reason: 'answered ${r.runtimeType}; on disk: ${onDisk.length} file(s)');
    });

    test('a binder change: the file put back is left as it is, and the kept version is listed after a reopen', () async {
      final store = BinderStore(dir, retryDelay: Duration.zero);
      final original = Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first);
      expect(await store.create(original), BinderCreated.created);
      final file = File('${dir.path}/$binderFileName');
      final older = file.readAsStringSync();
      file.writeAsStringSync(original.withOwner('only here').write());
      var put = false;
      store.beforeFinalCheck = (_) async {
        if (put) return;
        put = true;
        file.writeAsStringSync(older);
      };
      final d = BinderDelta(binderId: 'aa11', kind: BinderDeltaKind.cover, apply: (b) => b.withTitle('Renamed'));
      final r = await store.update(d);
      expect((r as BinderRefused).kind, BinderRefusal.unconfirmed);
      expect(file.readAsStringSync(), older);
      expect(d.temps, isEmpty);
      expect(r.kept, hasLength(1));
      final sweep = await BinderStore(dir).sweepLeftovers(restore: true);
      expect(sweep.copies.map((c) => (c.path, c.binder?.owner)), [(r.kept.single, 'only here')]);
    });

    test('a binder change that landed but can\'t be confirmed is not applied twice', () async {
      final store = BinderStore(dir, retryDelay: Duration.zero);
      expect(await store.create(Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first)), BinderCreated.created);
      addTearDown(() => stampDoubtForTest = false);
      store.beforeFinalCheck = (_) async => stampDoubtForTest = true;
      var applied = 0;
      final r = await store.update(
        BinderDelta(
          binderId: 'aa11',
          kind: BinderDeltaKind.cover,
          apply: (b) {
            applied++;
            return b.withTitle('${b.title}!');
          },
        ),
      );
      stampDoubtForTest = false;
      expect(applied, 1);
      expect((r as BinderUpdated).wrote, isTrue);
      expect(r.binder.title, 'Work!');
      expect(Binder.parse(File('${dir.path}/$binderFileName').readAsStringSync()).title, 'Work!');
    });

    group('a binder change published in doubt is never told as not saved', () {
      late BinderStore store;
      late File file;
      late String older;
      final d = BinderDelta(binderId: 'aa11', kind: BinderDeltaKind.cover, apply: (b) => b.withTitle('Renamed'));

      Future<void> start({int tries = 5}) async {
        store = BinderStore(dir, retryDelay: Duration.zero, tries: tries);
        expect(await store.create(Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first)), BinderCreated.created);
        file = File('${dir.path}/$binderFileName');
        older = file.readAsStringSync();
        file.writeAsStringSync(Binder.parse(older).withOwner('only here').write());
      }

      void expectUnsure(BinderUpdate r) {
        expect(r, isA<BinderRefused>());
        expect((r as BinderRefused).kind, BinderRefusal.unconfirmed);
        expect(r.reason, contains('may have been saved'));
      }

      test('the last try: unsure when the file is another one, saved when it holds the change', () async {
        await start(tries: 1);
        store.beforeFinalCheck = (_) async => file.writeAsStringSync(older);
        expectUnsure(await store.update(d));

        addTearDown(() => stampDoubtForTest = false);
        store.beforeFinalCheck = (_) async => stampDoubtForTest = true;
        final r = await store.update(d);
        stampDoubtForTest = false;
        expect((r as BinderUpdated).wrote, isTrue);
        expect(Binder.parse(file.readAsStringSync()).title, 'Renamed');
      });

      // What the file is replaced with, and what the next try then meets.
      final ends = <String, String Function(String older)>{
        'unreadable': (_) => '{ not json',
        'another binder\'s': (o) => o.replaceFirst('aa11', 'bb22'),
        'gone': (_) => '',
        'no longer allowed': (o) => o,
        'an error of the change': (o) => o,
      };
      for (final e in ends.entries) {
        test('a later try ends: ${e.key}', () async {
          await start();
          var put = false;
          store.beforeFinalCheck = (_) async {
            if (put) return;
            put = true;
            final text = e.value(older);
            text.isEmpty ? file.deleteSync() : file.writeAsStringSync(text);
          };
          final r = await store.update(
            BinderDelta(
              binderId: 'aa11',
              kind: BinderDeltaKind.cover,
              apply: (b) => put && e.key == 'an error of the change' ? throw const FormatException('refused') : b.withTitle('Renamed'),
            ),
            stillAllowed: () => !put || e.key != 'no longer allowed',
          );
          expect(put, isTrue);
          expectUnsure(r);
          expect([for (final p in r.kept) Binder.parse(File(p).readAsStringSync()).owner], ['only here']);
        });
      }

      for (final failing in [false, true]) {
        // A failed publish says nothing on whether the file got there.
        test('replaced once after ${failing ? 'a failed' : 'the'} publish: the newer file stays, the change is applied once', () async {
          await start();
          final theirs = Binder.parse(older).withTitle('Theirs').write();
          var publishes = 0, applied = 0;
          store.beforeFinalCheck = (path) async {
            if (path.contains('.cas-') && publishes++ == 0 && !failing) file.writeAsStringSync(theirs);
          };
          final r = await store.update(
            BinderDelta(
              binderId: 'aa11',
              kind: BinderDeltaKind.cover,
              apply: (b) {
                applied++;
                return b.withTitle('Mine');
              },
            ),
            beforePublish: () {
              if (!failing || applied > 1) return;
              dir.listSync().whereType<File>().firstWhere((f) => f.path.endsWith('.tmp')).deleteSync();
            },
            beforeRestore: () => file.writeAsStringSync(theirs),
          );
          expect(file.readAsStringSync(), theirs);
          expectUnsure(r);
          expect(applied, 1);
          expect(publishes, failing ? 0 : 1);
        });
      }

      test('one kept file per distinct older content', () async {
        await start();
        final r = await store.update(d, beforePublish: () => file.writeAsStringSync(older));
        expect((r as BinderRefused).kind, BinderRefusal.keepsChanging);
        expect({for (final p in r.kept) File(p).readAsStringSync()}, {older, Binder.parse(older).withOwner('only here').write()});
        expect(r.kept, hasLength(2));
        expect((await store.sweepLeftovers(restore: false)).copies.map((c) => c.path), containsAll(r.kept));
      });
    });

    // POSIX: a writer that opened the file before the move aside follows it.
    test('a writer with the file open writes before the last read: its bytes are kept', () async {
      final target = '${dir.path}/0123456789abcdef.canvas';
      File(target).writeAsStringSync('displaced');
      final open = File(target).openSync(mode: FileMode.append);
      final tmp = File('${dir.path}/new.tmp')..writeAsStringSync('published');
      await replaceIfUnchanged(
        tmp,
        target,
        utf8.encode('displaced'),
        beforeAsideDelete: (_) async => open.writeStringSync(' and more'),
      );
      open.closeSync();
      expect([for (final f in dir.listSync().whereType<File>()) f.readAsStringSync()], contains('displaced and more'));
    }, skip: Platform.isWindows ? 'POSIX only' : false);
  });
}
