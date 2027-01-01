// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two kept entries of a page, the newer made over the older one's page, and the newer one
// can't be saved, and is then lost: what the older one holds is never let go of on the
// strength of the newer one. After every start it is in the page, a conflict, a copy or a
// kept entry (0137, 0156, 0184).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/ended_app.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

/// Refuses each page that [refuses] says, as a locked file would.
class _Store extends FailStore {
  _Store(super.directory);

  static bool Function(NotedPage page)? refuses;

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) {
    if (refuses?.call(page) ?? false) throw accessDenied();
    return super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      onPublishStamp: onPublishStamp,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
  }
}

const _id = 'aaaabbbbccccdddd';
const _codec = FileCodec();
final _bytes = Uint8List.fromList(utf8.encode('the bytes of the only copy'));

BoxRecord _words(String text, double y) {
  final ref = AttachmentRef(name: text, size: 1, hash: contentHash([1])).inFolder('x.txt');
  return commitBox(createBox(_codec, Bounds(300, y, 100, 50)), _codec, FileData(ref: ref));
}

BoxRecord _file({required bool embedded}) {
  final ref = AttachmentRef(name: 'a.txt', size: _bytes.length, hash: contentHash(_bytes), bytes: _bytes);
  return commitBox(createBox(_codec, const Bounds(300, 100, 100, 50)), _codec, FileData(ref: embedded ? ref : ref.inFolder('${ref.hash}.txt')));
}

BoxRecord _sealed(String cipher) => BoxRecord.create(
  id: 'sealed',
  typeId: 'noted.encrypted',
  dataVersion: 1,
  bounds: const Bounds(300, 100, 360, 120),
  data: RawJson.encode({'cipher': cipher}),
  snapshotText: 'Encrypted box',
  rev: 'r-$cipher',
);

// [box] encrypted again after an edit, as the module writes it: over that version.
BoxRecord _edited(BoxRecord box, String cipher) =>
    box.withContent(data: RawJson.encode({'cipher': cipher}), dataVersion: 1, snapshotText: 'Encrypted box', newRev: 'r-$cipher');

// What the older entry adds, what the newer one makes of it (null: removes it), and the
// texts that hold it, any of them.
typedef _Case = ({String name, BoxRecord box, BoxRecord? later, List<String> held});

List<_Case> _cases() {
  final words = _words('older-words', 100), file = _file(embedded: true), sealed = _sealed('older-cipher');
  final coded = base64Encode(_bytes);
  return [
    (name: 'words, removed', box: words, later: null, held: ['older-words']),
    (name: 'words, edited', box: words, later: _words('later-words', 100).withId(words.id), held: ['older-words', 'later-words']),
    (name: 'an embedded file, removed', box: file, later: null, held: [coded]),
    (name: 'an embedded file, only referred to', box: file, later: _file(embedded: false).withId(file.id), held: [coded]),
    (name: 'an encrypted box, removed', box: sealed, later: null, held: ['older-cipher']),
    (name: 'an encrypted box, edited', box: sealed, later: _edited(sealed, 'later-cipher'), held: ['older-cipher', 'later-cipher']),
  ];
}

enum _Mark { none, superseded, settled }

/// Where the page is when its entries are of the folder it was in: still there, in another
/// folder, or moved there in Noted while the newer entry can't be saved.
enum _Place { same, other, moved }

enum _Fate { lands, unreadable, halfWritten, dropped }

void main() {
  late TroubleWorld w;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });
  tearDown(() async {
    _Store.refuses = null;
    await w.dispose();
  });

  Future<List<String>> run(_Case c, _Mark mark, _Fate fate, {required bool older, required _Place place}) async {
    final bad = <String>[];
    w.stores[w.pages.path] = _Store(w.pages);
    w.stores[w.other.path] = _Store(w.other);
    var nb = w.make();
    await nb.load(); // makes a page, which stays the open one
    await nb.flush();
    if (place != _Place.same) await nb.addStandaloneFolder(w.other.path);
    final front = nb.currentId!;
    final page0 = NotedPage.create(PageMeta.create(id: _id, title: 'P', order: 9)).insertNode(_words('from-before', 10));
    final page1 = page0.insertNode(c.box).insertNode(_words('left-alone', 150));
    final later = c.later;
    final page2 = (later == null ? page1.removeNode(c.box.id) : page1.replaceNode(later)).insertNode(_words('newer-box', 200));
    w.pageFile(_id, place == _Place.other ? w.other : w.pages).writeAsStringSync(writePage(older ? page0 : page1));
    final rec = nb.recoveryStoreForTest!;
    Future<RecoveryEntry> keep(NotedPage p, NotedPage base, int at, [RecoveryLanded? landed]) => rec.write(
      folder: w.pages.path,
      page: p,
      baseText: writePage(base),
      time: DateTime.utc(2026).add(Duration(minutes: at)),
      freshSlot: true,
      landed: landed,
    );
    await keep(page1, page0, 0, switch (mark) {
      _Mark.none => null,
      _Mark.superseded => RecoveryLanded.settle(out: writePage(page1), superseded: true),
      _Mark.settled => RecoveryLanded.settle(out: writePage(page1)),
    });
    await keep(page2, page1, 1);
    w.crash(nb);

    // What has to be somewhere is looked for in the page files and the pages of the kept
    // entries, not in their bases.
    Future<bool> holds(String text) async {
      for (final d in [w.pages, w.other]) {
        for (final f in d.listSync(recursive: true).whereType<File>()) {
          final b = f.readAsBytesSync();
          if (utf8.decode(b, allowMalformed: true).contains(text) || base64Encode(b) == text) return true;
        }
      }
      return (await nb.recoveryStoreForTest!.list()).entries.any((e) => e.pageText.contains(text));
    }

    var waiting = 0;
    Future<void> start(String when, {required bool newerLost, Future<void> Function()? then}) async {
      nb = w.make();
      await nb.load();
      await nb.open(front);
      for (final open in [false, true]) {
        if (open) await then?.call();
        if (open) await nb.open(_id).then<void>((_) {}, onError: (Object _) {});
        for (var pass = 0; pass < 3; pass++) {
          await nb.recoverNowForTest();
        }
        final at = '$when${open ? ', opened' : ''}';
        final file = [for (final d in [w.pages, w.other]) if (w.pageFile(_id, d).existsSync()) w.pageFile(_id, d).readAsStringSync()].join();
        final landed = file.contains('newer-box');
        var held = later == null && landed; // the user's removal is in the page
        for (final t in c.held) {
          held = held || await holds(t);
        }
        if (!held) bad.add('$at: what the older entry holds is nowhere');
        if (!await holds('left-alone')) bad.add('$at: the older box that the newer entry left alone is nowhere');
        if (!await holds('from-before')) bad.add('$at: the page is not whole');
        if (!newerLost && !await holds('newer-box')) bad.add('$at: what the newer entry holds is nowhere');
      }
      waiting = (await nb.recoveryStoreForTest!.list()).entries.where(nb.isKeptEdit).length;
      w.crash(nb);
    }

    _Store.refuses = (p) => writePage(p).contains('newer-box');
    await start('the newer one can not be saved', newerLost: false, then: () async {
      if (place == _Place.moved) {
        await nb.moveToFolder(_id, w.other.path).then<void>((_) {}, onError: (Object _) {});
        await nb.recoverNowForTest();
      }
    });
    _Store.refuses = null;
    final lost = fate != _Fate.lands;
    if (lost) {
      for (final f in w.recFiles()) {
        final text = f.readAsStringSync();
        if (!((jsonDecode(text) as Map)['page'] as String).contains('newer-box')) continue;
        switch (fate) {
          case _Fate.dropped:
            await userDelete(f);
          case _Fate.halfWritten:
            f.writeAsStringSync(text.substring(0, text.length ~/ 2));
          case _:
            f.writeAsBytesSync(List.filled(text.length, 0));
        }
      }
    }
    await start('the next start', newerLost: lost);
    await start('the start after it', newerLost: lost);
    if (!lost) {
      final at = [for (final d in [w.pages, w.other]) if (w.pageFile(_id, d).existsSync()) w.pageFile(_id, d).readAsStringSync()].join();
      for (final text in ['newer-box', 'left-alone']) {
        if (!at.contains(text)) bad.add('at last: $text is not in the page');
      }
      if (later == null && at.contains(c.held.first)) bad.add('at last: what the newer entry removed is back');
      if (later != null && !c.held.any(at.contains)) bad.add('at last: what the older entry holds is not in the page');
      // A copy that is kept for a file or a box that can't be read is no edit that waits.
      if (waiting > 0) bad.add('at last: $waiting edits wait');
    }
    return bad;
  }

  Future<void> all(_Case c, _Mark mark, {required bool combined}) async {
    final bad = <String>[];
    for (final fate in _Fate.values) {
      for (final older in [false, true]) {
        for (final place in _Place.values) {
          if ((mark == _Mark.none && older && place == _Place.other) != combined) continue;
          for (final b in await run(c, mark, fate, older: older, place: place)) {
            bad.add('${fate.name}${older ? ', an older page file' : ''}${place == _Place.same ? '' : ', the page ${place.name}'}: $b');
          }
          await w.dispose();
          w = TroubleWorld();
          await w.init();
        }
      }
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  }

  for (final c in _cases()) {
    for (final mark in _Mark.values) {
      test('${c.name} by a newer entry that is not saved; the older one is marked: ${mark.name}', () => all(c, mark, combined: false));
    }
    test('${c.name} by a newer entry that is not saved, an older page file is in another folder, neither is marked', () => all(c, _Mark.none, combined: true));
  }

  // The page in the file is older than both entries.
  Future<(Notebook, String)> two(NotedPage page0, List<({NotedPage page, NotedPage base, Directory at, RecoveryLanded? landed})> entries, Directory at) async {
    var nb = w.make();
    await nb.load();
    await nb.flush();
    final front = nb.currentId!;
    if (!identical(at, w.pages)) await nb.addStandaloneFolder(w.other.path);
    w.pageFile(_id, at).writeAsStringSync(writePage(page0));
    for (final (n, e) in entries.indexed) {
      await nb.recoveryStoreForTest!.write(
        folder: e.at.path,
        page: e.page,
        baseText: writePage(e.base),
        time: DateTime.utc(2026).add(Duration(minutes: n)),
        freshSlot: true,
        landed: e.landed,
      );
    }
    w.crash(nb);
    nb = w.make();
    await nb.load();
    await nb.open(front);
    for (var pass = 0; pass < 3; pass++) {
      await nb.recoverNowForTest();
    }
    expect((await nb.recoveryStoreForTest!.list()).entries.where(nb.isKeptEdit), isEmpty);
    return (nb, w.pageFile(_id, at).readAsStringSync());
  }

  final page0 = NotedPage.create(PageMeta.create(id: _id, title: 'P', order: 9)).insertNode(_words('from-before', 10));
  final page1 = page0.insertNode(_words('left-alone', 150)).insertNode(_words('older-words', 100));
  final page2 = page1.removeNode(page1.nodes.last.id).insertNode(_words('newer-box', 200));

  test('both had landed, and Noted ended before the older one was marked with that: what was removed stays removed', () async {
    final (_, text) = await two(page0, [
      (page: page1, base: page0, at: w.pages, landed: RecoveryLanded.settle(out: writePage(page1))),
      (page: page2, base: page1, at: w.pages, landed: RecoveryLanded.settle(out: writePage(page2))),
    ], w.pages);
    expect(text, allOf(contains('left-alone'), contains('newer-box'), isNot(contains('older-words'))));
  });

  test('re-keyed, and the base of the newer one holds more than the older one: nothing it left alone is lost', () async {
    final more = page1.withMeta(page1.meta.withTitle('Titled between'));
    final (_, text) = await two(page0, [
      (page: page1, base: page0, at: w.pages, landed: null),
      (page: more.insertNode(_words('newer-box', 200)), base: more, at: w.pages, landed: null),
    ], w.other);
    expect(text, allOf(contains('left-alone'), contains('older-words'), contains('newer-box')));
  });

  for (final removes in [false, true]) {
  test('moved in Noted into a folder that keeps an entry of the page: each of the three is in the page${removes ? ', and what the newer one removed is not' : ''}', () async {
    w.stores[w.pages.path] = _Store(w.pages);
    w.stores[w.other.path] = _Store(w.other);
    _Store.refuses = (p) => writePage(p).contains('left-alone') || writePage(p).contains('there-before');
    final nb = w.make();
    await nb.load();
    await nb.flush();
    await nb.addStandaloneFolder(w.other.path);
    w.pageFile(_id).writeAsStringSync(writePage(page0));
    await nb.checkFile(w.pageFile(_id).path);
    var at = 0;
    Future<void> keep(Directory d, NotedPage p, NotedPage base) => nb.recoveryStoreForTest!.write(
      folder: d.path,
      page: p,
      baseText: writePage(base),
      time: DateTime.utc(2026).add(Duration(minutes: at++)),
      freshSlot: true,
    );
    await keep(w.pages, page1, page0);
    final newer = removes ? page2 : page1.insertNode(page2.nodes.last);
    await keep(w.pages, newer, page1);
    await keep(w.other, page0.insertNode(_words('there-before', 250)), page0);
    await nb.refreshRecoveryIndexForTest();
    expect(await nb.moveToFolder(_id, w.other.path), isTrue);
    _Store.refuses = null;
    for (var pass = 0; pass < 4; pass++) {
      await nb.recoverNowForTest();
    }
    final text = w.pageFile(_id, w.other).readAsStringSync();
    for (final each in ['left-alone', 'newer-box', 'there-before', 'from-before']) {
      expect(text, contains(each));
    }
    expect(text.contains('older-words'), !removes);
    expect((await nb.recoveryStoreForTest!.list()).entries.where(nb.isKeptEdit), isEmpty);
  });
  }

  // The order in which they are listed says nothing about their age.
  for (final more in [false, true]) {
    test('two entries, the newer listed first, moved in Noted into a folder that keeps an entry of the page${more ? ', its base holds more than the older one' : ''}: what the newer one removed stays removed', () async {
      w.stores[w.pages.path] = _Store(w.pages);
      w.stores[w.other.path] = _Store(w.other);
      _Store.refuses = (p) => writePage(p).contains('left-alone') || writePage(p).contains('there-before');
      final nb = w.make();
      await nb.load();
      await nb.flush();
      await nb.addStandaloneFolder(w.other.path);
      w.pageFile(_id).writeAsStringSync(writePage(page0));
      await nb.checkFile(w.pageFile(_id).path);
      Future<void> keep(Directory d, NotedPage p, NotedPage base, int at) => nb.recoveryStoreForTest!.write(
        folder: d.path,
        page: p,
        baseText: writePage(base),
        time: DateTime.utc(2026).add(Duration(minutes: at)),
        freshSlot: true,
      );
      NotedPage titled(NotedPage p) => more ? p.withMeta(p.meta.withTitle('Titled between')) : p;
      await keep(w.pages, titled(page2), titled(page1), 1);
      await keep(w.pages, page1, page0, 0);
      await keep(w.other, page0.insertNode(_words('there-before', 250)), page0, 2);
      expect(await nb.moveToFolder(_id, w.other.path), isTrue);
      final kept = [...nb.recoveryStoreForTest!.entriesFor(w.other.path, _id)]..sort((a, b) => a.time.compareTo(b.time));
      expect(
        [for (final e in kept) if (e.pageText.contains('left-alone')) e.pageText.contains('newer-box')],
        [false, true],
        reason: 'the older one is still the older one',
      );
      _Store.refuses = null;
      for (var pass = 0; pass < 4; pass++) {
        await nb.recoverNowForTest();
      }
      final text = w.pageFile(_id, w.other).readAsStringSync();
      expect(text, allOf(contains('left-alone'), contains('newer-box'), isNot(contains('older-words'))));
      expect(text, contains('there-before'));
      expect((await nb.recoveryStoreForTest!.list()).entries.where(nb.isKeptEdit), isEmpty);
    });
  }

  // The newer entry is combined with a third one, which the folder of the page keeps: the
  // older one, which is marked, waits for that as it does for the newer one.
  for (final mark in [_Mark.superseded, _Mark.settled]) {
    for (final moved in [false, true]) {
      for (final lost in [false, true]) {
        test('the newer one is combined with another by a ${moved ? 'move' : 're-key'}${lost ? ' and then lost' : ''}; the older one is marked: ${mark.name}', () async {
          w.stores[w.pages.path] = _Store(w.pages);
          w.stores[w.other.path] = _Store(w.other);
          _Store.refuses = (p) => writePage(p).contains('newer-box') || writePage(p).contains('there-before');
          var nb = w.make();
          await nb.load();
          await nb.flush();
          await nb.addStandaloneFolder(w.other.path);
          final at = w.pageFile(_id, moved ? w.pages : w.other)..writeAsStringSync(writePage(page0));
          await nb.checkFile(at.path);
          var n = 0;
          Future<void> keep(Directory d, NotedPage p, NotedPage base, [RecoveryLanded? landed]) => nb.recoveryStoreForTest!.write(
            folder: d.path,
            page: p,
            baseText: writePage(base),
            time: DateTime.utc(2026).add(Duration(minutes: n++)),
            freshSlot: true,
            landed: landed,
          );
          await keep(w.other, page0.insertNode(_words('there-before', 250)), page0);
          await keep(w.pages, page1, page0, RecoveryLanded.settle(out: writePage(page1), superseded: mark == _Mark.superseded));
          await keep(w.pages, page2, page1);
          await nb.refreshRecoveryIndexForTest();
          if (moved) await nb.moveToFolder(_id, w.other.path).then<void>((_) {}, onError: (Object _) {});
          Future<void> passes() async {
            for (var pass = 0; pass < 4; pass++) {
              await nb.recoverNowForTest();
            }
          }

          Future<String> all() async => [
            for (final d in [w.pages, w.other])
              if (w.pageFile(_id, d).existsSync()) w.pageFile(_id, d).readAsStringSync(),
            for (final e in (await nb.recoveryStoreForTest!.list()).entries) e.pageText,
          ].join();

          await passes();
          for (final each in ['from-before', 'left-alone', 'older-words', 'newer-box', 'there-before']) {
            expect(await all(), contains(each));
          }
          w.crash(nb);
          await endedWork(nb);
          if (lost) {
            for (final f in w.recFiles()) {
              if (((jsonDecode(f.readAsStringSync()) as Map)['page'] as String).contains('newer-box')) await userDelete(f);
            }
          }
          _Store.refuses = null;
          nb = w.make();
          await nb.load();
          await passes();
          for (final each in ['from-before', 'left-alone', if (lost) 'older-words' else ...['newer-box', 'there-before']]) {
            expect(await all(), contains(each));
          }
        });
      }
    }
  }

  // Another binder is in the folder, with a page of the same id and text (0184).
  group('entries of a binder whose folder holds another one now', () {
    late Notebook nb;
    late String path;
    late File file;
    final removed = page1.removeNode(page1.nodes.last.id);

    Future<void> keep(NotedPage p, NotedPage base, int at, [RecoveryLanded? landed]) => nb.recoveryStoreForTest!.write(
      folder: path,
      page: p,
      baseText: writePage(base),
      time: DateTime.utc(2026).add(Duration(minutes: at)),
      freshSlot: true,
      landed: landed,
    );
    Future<List<RecoveryEntry>> kept() async => (await nb.recoveryStoreForTest!.list()).entries;
    Future<void> passes() async {
      for (var pass = 0; pass < 3; pass++) {
        await nb.recoverNowForTest();
      }
    }

    // [entries] are kept for a binder that is removed; then another one is there.
    Future<void> swapped(Future<void> Function() entries) async {
      final work = Directory('${w.root.path}/Work')..createSync();
      nb = w.make();
      nb.questioner = (q, title) async => true;
      await nb.load();
      await nb.addBinder(work.path);
      await nb.flush();
      path = nb.binders.single.path;
      file = w.pageFile(_id, work)..writeAsStringSync(writePage(page1));
      await nb.removeBinder(path);
      await entries();
      File('${work.path}/$binderFileName').writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
      await nb.addBinder(work.path);
    }

    for (final mark in _Mark.values) {
      test('stay, also behind a newer one of that; the older one is marked: ${mark.name}', () async {
        await swapped(() async {
          await keep(page1, page0, 0, switch (mark) {
            _Mark.none => null,
            _Mark.superseded => RecoveryLanded.settle(out: writePage(page1), superseded: true),
            _Mark.settled => RecoveryLanded.settle(out: writePage(page1)),
          });
          await keep(removed.insertNode(_words('its-newer-box', 200)), page1, 1);
        });
        await passes();
        expect(file.readAsStringSync(), writePage(page1), reason: 'the other binder got something');
        expect(await kept(), hasLength(2));

        // An edit of that binder's own page, over the same text: only that one goes.
        await keep(removed.insertNode(_words('of-the-other', 300)), page1, 2);
        await passes();
        final texts = [for (final e in await kept()) e.pageText];
        expect(texts, contains(contains('older-words')));
        expect(texts, contains(contains('its-newer-box')));
        expect(file.readAsStringSync(), isNot(contains('its-newer-box')));
      });
    }

    test('a save of the page that is there does not move a superseded one on', () async {
      await swapped(() => keep(page1, page0, 0, RecoveryLanded.settle(out: writePage(page1), superseded: true)));
      await passes();
      await nb.open(_id);
      nb.current!.updateMeta(nb.current!.page.meta.withTitle('Of the other'));
      await nb.flush();
      await passes();
      expect(file.readAsStringSync(), contains('Of the other'));
      expect((await kept()).single.landed?.out, writePage(page1));
    });
  });
}
