// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/ended_app.dart';
import 'support/io_trace.dart' show IoTrace, TracingFile;
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/test_clock.dart';
import 'support/trouble_world.dart';

// New edits kept for recovery while the page folder's drive has stopped
// answering, with kept entries that hold embedded files: their files are looked
// for in that folder before they go. The clock is a test clock that only moves
// while something waits for the drive.
void main() {
  late TroubleWorld w;
  late TestClock clock;
  late _HungFolder io;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    clock = TestClock();
    io = _HungFolder(w.pages.path, clock);
  });

  tearDown(() async {
    io.hung = false;
    // In real time: it waits for what still runs, and no wait ends on a clock that stands still.
    await w.dispose();
  });

  Future<void> inHungWorld(Future<void> Function() body) => IOOverrides.runWithIOOverrides(() => clock.run(body), io);

  Future<Notebook> start({Duration backoff = const Duration(hours: 1), Duration? most}) async {
    final nb = w.make(leaveLimit: const Duration(seconds: 5), busyWindow: const Duration(seconds: 5), backoffFirst: backoff, backoffMax: most ?? backoff);
    await nb.load();
    nb.recoveryStoreForTest!.uptime = () => clock.now;
    return nb;
  }

  NotedPage withFile(NotedPage page, int n) {
    final bytes = Uint8List.fromList(utf8.encode('the bytes of file $n of ${page.id}'));
    const codec = FileCodec();
    final ref = AttachmentRef(name: '$n.txt', size: bytes.length, hash: contentHash(bytes), bytes: bytes);
    return page.insertNode(commitBox(createBox(codec, Bounds(0, 100.0 * n, 100, 50)), codec, FileData(ref: ref)));
  }

  // What the user typed: a box that names no bytes.
  BoxRecord words(String text) {
    const codec = FileCodec();
    final ref = AttachmentRef(name: text, size: 1, hash: contentHash([1])).inFolder('x.txt');
    return commitBox(createBox(codec, const Bounds(300, 0, 100, 50)), codec, FileData(ref: ref));
  }

  NotedPage typed(NotedPage page, String text) => page.insertNode(words(text));

  // A saved page that is not open.
  NotedPage closed(String id) {
    final page = NotedPage.create(PageMeta.create(id: id, title: id, order: 5));
    File('${w.pages.path}/$id.canvas').writeAsStringSync(writePage(page));
    return page;
  }

  // Six kept entries of [page], each the last holder of a file.
  Future<List<RecoveryEntry>> holders(Notebook nb, NotedPage page) async => [
    for (var n = 0; n < 6; n++)
      await nb.recoveryStoreForTest!.write(
        folder: w.pages.path,
        page: page,
        baseText: writePage(withFile(page, n)),
        time: DateTime.utc(2026, 1, 1, 0, n),
        freshSlot: true,
      ),
  ];

  // What the recovery files hold, read past the test's own overrides.
  List<String> kept() => w.keptTexts();
  bool holds(String text) => kept().any((t) => t.contains(text));
  void expectFilesKept(String id) {
    for (var n = 0; n < 6; n++) {
      final coded = base64Encode(utf8.encode('the bytes of file $n of $id'));
      expect(holds(coded), isTrue, reason: 'file $n of $id has a holder');
    }
  }

  void expectFilesKeptOf(String id, int count) {
    for (var n = 0; n < count; n++) {
      expect(holds(base64Encode(utf8.encode('the bytes of file $n of $id'))), isTrue, reason: 'file $n of $id has a holder');
    }
  }

  // The next transaction runs: none is left behind.
  Future<void> expectStoreWorks(Notebook nb) async {
    final rec = nb.recoveryStoreForTest!;
    expect(rec.hasAbandonedJob, isFalse, reason: 'no job was left running');
    await rec.transaction((tx) async {});
  }

  test('a closed page: new edits are kept before the folder is asked, and it is asked once', () => inHungWorld(() async {
    final nb = await start();
    final disk = closed('disk');
    await holders(nb, disk);
    final typedAtAsk = <bool>[];
    io
      ..hung = true
      ..onAsk = () => typedAtAsk.add(holds('typed words'));
    final out = await nb.keepClosedForTest(typed(disk, 'typed words'), disk, w.pages.path);
    expect((out.kind, out.why), (KeepKind.kept, null));
    expect(holds('typed words'), isTrue);
    expect(typedAtAsk, [true], reason: 'one look, after the edits were written');
    expect(clock.now, lessThanOrEqualTo(const Duration(milliseconds: 2500)));
    expect(io.blocked, 0, reason: 'nothing waits for the drive synchronously');
    expectFilesKept(disk.id);
    await expectStoreWorks(nb);
  }));

  test('the open page: the same', () => inHungWorld(() async {
    final nb = await start();
    final page = nb.current!.page;
    for (final e in await holders(nb, page)) {
      nb.recoveryStoreForTest!.markLanded(e.gen);
    }
    w.storeFor(w.pages).failWith = accessDenied();
    final typedAtAsk = <bool>[];
    io
      ..hung = true
      ..onAsk = () => typedAtAsk.add(holds('typed words'));
    nb.current!.insertBox(words('typed words'));
    await nb.flush();
    expect(holds('typed words'), isTrue);
    expect(typedAtAsk, [true], reason: 'one look, after the edits were written');
    expect(io.blocked, 0);
    expectFilesKept(page.id);
    await expectStoreWorks(nb);
  }));

  test('two pages at once: the second does not wait for the looks of the first', () => inHungWorld(() async {
    final nb = await start();
    final a = closed('a'), b = closed('b');
    await holders(nb, a);
    await holders(nb, b);
    final typedAtAsk = <(bool, bool)>[];
    io
      ..hung = true
      ..onAsk = () => typedAtAsk.add((holds('typed in A'), holds('typed in B')));
    final outs = await Future.wait([
      nb.keepClosedForTest(typed(a, 'typed in A'), a, w.pages.path),
      nb.keepClosedForTest(typed(b, 'typed in B'), b, w.pages.path),
    ]);
    expect([for (final o in outs) o.kind], [KeepKind.kept, KeepKind.kept]);
    expect((holds('typed in A'), holds('typed in B')), (true, true));
    expect(typedAtAsk, [(true, true)], reason: 'only the last one looks');
    expectFilesKept(a.id);
    expectFilesKept(b.id);
    await expectStoreWorks(nb);
  }));

  test('a second page kept while the first is looking ends that look', () => inHungWorld(() async {
    final nb = await start();
    final a = closed('a'), b = closed('b');
    await holders(nb, a);
    io.hung = true;
    late Future<KeepOutcome> second;
    var asked = 0;
    clock.held = true; // the drive's time stands still: only the second keep ends the look
    io.onAsk = () {
      if (asked++ == 0) second = nb.keepClosedForTest(typed(b, 'typed in B'), b, w.pages.path);
    };
    expect((await nb.keepClosedForTest(typed(a, 'typed in A'), a, w.pages.path)).kind, KeepKind.kept);
    expect((await second).kind, KeepKind.kept);
    expect((asked, clock.now), (1, Duration.zero));
    expect((holds('typed in A'), holds('typed in B')), (true, true));
    expectFilesKept(a.id);
  }));

  test('edits that only name a file an entry holds are written first, then with the file', () => inHungWorld(() async {
    final nb = await start();
    final disk = closed('disk');
    final embedded = withFile(disk, 0);
    // An edit the page took in already.
    NotedPage renamed(NotedPage p) => p.withMeta(p.meta.withTitle('Renamed'));
    await nb.recoveryStoreForTest!.write(folder: w.pages.path, page: renamed(embedded), baseText: writePage(embedded), time: DateTime.utc(2026));
    const codec = FileCodec();
    final box = embedded.nodes.whereType<BoxRecord>().single;
    final ref = codec.decode(box.data!.decode(), 1)!.ref;
    final names = renamed(embedded.replaceNode(commitBox(box, codec, FileData(ref: ref.inFolder('${ref.hash}.txt')))));
    final typedAtAsk = <bool>[];
    io
      ..hung = true
      ..onAsk = () => typedAtAsk.add(holds('typed words'));
    expect((await nb.keepClosedForTest(typed(names, 'typed words'), names, w.pages.path)).kind, KeepKind.kept);
    expect(typedAtAsk, [true]);
    final left = kept();
    expect(left, hasLength(1), reason: 'the one with the edits took the place of the others');
    expect(left.single, allOf(contains('typed words'), contains(base64Encode(ref.bytes!))));
    await expectStoreWorks(nb);
  }));

  // A crash at any moment of a keep: what the recovery folder held then, after a
  // restart. The page file is as it was before both keeps.
  for (final byName in [false, true]) {
    test('a crash at any moment of a keep leaves the older edits or the newer, never both (${byName ? 'the file named' : 'the file deleted'})', () => inHungWorld(() async {
      const codec = FileCodec();
      var nb = await start();
      final st = w.storeFor(w.pages);
      final id = nb.currentId!;
      final moved = words('to be moved'), added = words('to be deleted');
      nb.current!.insertBox(moved);
      await nb.flush();
      final file = File('${w.pages.path}/$id.canvas');
      final saved = file.readAsStringSync();

      st.failWith = accessDenied();
      final box = withFile(nb.current!.page, 0).nodes.whereType<BoxRecord>().last;
      final ref = codec.decode(box.data!.decode(), 1)!.ref;
      final before = nb.current!.page.node(moved.id)! as BoxRecord;
      nb.current!.insertBox(box);
      nb.current!.insertBox(added);
      nb.current!.replaceBoxData({moved.id: codec.decode(words('changed').data!.decode(), 1)});
      await nb.flush();
      expect(kept(), hasLength(1), reason: 'set-up');

      // The newer edits take back all of it but the file's name.
      nb.current!.delete(added.id);
      nb.current!.replaceBoxData({moved.id: codec.decode(before.data!.decode(), 1)});
      if (byName) {
        nb.current!.replaceBoxData({box.id: FileData(ref: ref.inFolder('${ref.hash}.txt'))});
      } else {
        nb.current!.delete(box.id);
      }
      nb.current!.insertBox(words('typed words'));
      final moments = <(String, Map<String, List<int>>)>[];
      Map<String, List<int>> now() => {for (final f in w.rec.listSync().whereType<File>()) f.path: f.readAsBytesSync()};
      io
        ..hung = true
        ..onAsk = () => moments.add(('look', now()));
      nb.recoveryStoreForTest!.hook = (point) async => moments.add((point, now()));
      await nb.flush();
      moments.add(('end', now()));
      expect(moments.map((m) => m.$1), containsAll(['tmp-written', 'look']), reason: 'set-up');
      nb.recoveryStoreForTest!.hook = null;
      w.crash(nb);
      io
        ..hung = false
        ..onAsk = null;
      // No process is killed here: what still runs must not write into the next start.
      await endedWork(nb);
      st.failWith = null;

      for (final (i, (point, files)) in moments.indexed) {
        await putDiskBack(files, [w.rec], nb: nb);
        file.writeAsStringSync(saved);
        nb = await start();
        await nb.recoverNowForTest();
        await nb.open(id);
        // A file given back to the page is a save of its own, and a save moves the
        // page file aside for a moment.
        await realIoUntil(() {
          unawaited(nb.flush());
          return nb.inFlightForTest == null;
        }, 'the saves to end');
        final page = readPage(file.readAsStringSync());
        final text = writePage(page);
        final newer = text.contains('typed words');
        final why = 'crash $i, at $point';
        if (files.keys.any((k) => k.endsWith('.entry') && utf8.decode(files[k]!).contains('typed words'))) expect(newer, isTrue, reason: why);
        expect(text.contains('to be deleted'), !newer, reason: why);
        expect(text.contains('changed'), !newer, reason: why);
        expect((page.node(moved.id)! as BoxRecord).conflicts, isEmpty, reason: why);
        expect(page.node(box.id) != null, !newer || byName, reason: why);
        if (!newer || byName) {
          expect(holds(base64Encode(ref.bytes!)) || text.contains(base64Encode(ref.bytes!)) || File('${w.pages.path}/$id.assets/${ref.hash}.txt').existsSync(), isTrue, reason: '$why: the file');
        }
        w.crash(nb);
      }
    }));
  }

  // An entry of [page] with a file in each of its versions, none of them on the page.
  Future<RecoveryEntry> twoVersions(Notebook nb, NotedPage page) => nb.recoveryStoreForTest!.write(
    folder: w.pages.path,
    page: withFile(page, 1),
    baseText: writePage(withFile(page, 0)),
    time: DateTime.utc(2026),
    freshSlot: true,
  );
  // The open page takes back what [twoVersions] added, and has new words.
  Future<Notebook> takenBack(NotedPage Function(Notebook nb) page) async {
    final nb = await start();
    final e = await twoVersions(nb, page(nb));
    nb.recoveryStoreForTest!.markLanded(e.gen);
    w.storeFor(w.pages).failWith = accessDenied();
    nb.current!.insertBox(words('typed words'));
    return nb;
  }

  for (final room in [0, 1, 2]) {
    test('a recovery disk with room for ${1 + room} more: the new edits are kept', () => inHungWorld(() async {
      final nb = await takenBack((nb) => nb.current!.page);
      io
        ..hung = true // nothing says that a file may go
        ..disk = _Disk(w.rec, room: 2 + room);
      final disk = io.disk!;
      await nb.flush();
      io.disk = null;
      expect(holds('typed words'), isTrue);
      for (final n in [0, 1]) {
        expect(holds(base64Encode(utf8.encode('the bytes of file $n of ${nb.currentId}'))), isTrue, reason: 'file $n');
      }
      final files = [for (final f in w.rec.listSync()) f.path];
      expect(files.where((f) => f.endsWith('.tmp')), isEmpty, reason: 'nothing half written');
      if (room < 2) expect(files.where((f) => f.endsWith('.entry')), hasLength(2), reason: 'the older entry and the edits: no useless copy');
      expect(disk.copies, 2, reason: 'none is tried again after one that failed');
      await expectStoreWorks(nb);
    }));
  }

  test('kept copies whose writes never return: the new edits are kept in time, and the late copy leaves nothing', () => inHungWorld(() async {
    final nb = await takenBack((nb) => nb.current!.page);
    io.hung = true; // nothing says that a file may go
    // New edits wait for kept copies a fifth of the transaction's time at most (`_copying`).
    // No more of it passes for the copy: with a longer wait the edits are never written.
    final limit = nb.recoveryStoreForTest!.transactionLimit ~/ 5;
    final disk = io.disk = _Disk(w.rec, hangCopies: limit, edits: 'typed words');
    addTearDown(() => disk.release.isCompleted ? null : disk.release.complete());
    final saved = nb.flush();
    await realIoUntil(() => disk.editsAt != null, 'the new edits to be written');
    await saved;
    expect(disk.hung, 1, reason: 'one copy is tried');
    expect(holds('typed words'), isTrue);
    expect(disk.editsAt! - disk.hungAt!, lessThanOrEqualTo(limit));
    // Later edits are kept meanwhile.
    nb.current!.insertBox(words('typed more'));
    await nb.flush();
    expect((holds('typed more'), disk.hung), (true, 1));
    // Its slot is free again when the write goes on.
    for (final f in w.rec.listSync().whereType<File>()) {
      if (f.path.endsWith('.entry') && f.readAsStringSync().contains('typed words')) f.deleteSync();
    }
    disk.release.complete();
    await realIoUntil(() => !nb.recoveryStoreForTest!.hasAbandonedJob && w.rec.listSync().every((f) => !f.path.endsWith('.tmp')), 'the late copy to go');
    expect(kept(), hasLength(1), reason: 'the older entry');
    expectFilesKeptOf(nb.currentId!, 2);
    await expectStoreWorks(nb);
  }));

  test('an entry of the same page in another folder does not let the last holder go', () => inHungWorld(() async {
    final nb = await start();
    final disk = closed('disk');
    final e = await twoVersions(nb, disk);
    await nb.recoveryStoreForTest!.write(folder: w.other.path, page: e.page, baseText: e.baseText, time: e.time);
    io.hung = true; // nothing says that a file may go
    expect((await nb.keepClosedForTest(typed(disk, 'typed words'), disk, w.pages.path)).kind, KeepKind.kept);
    final here = [
      for (final t in kept())
        if (samePath((jsonDecode(t) as Map)['folder'] as String, w.pages.path)) t,
    ];
    for (final n in [0, 1]) {
      expect(here.any((t) => t.contains(base64Encode(utf8.encode('the bytes of file $n of disk')))), isTrue, reason: 'file $n');
    }
  }));

  // The page is read back before an entry it justifies goes, and again,
  // synchronously, at the unlink. The drive stops in between.
  void hangAtDelete(Notebook nb) => nb.recoveryStoreForTest!.hook = (point) async {
    if (point == 'delete') io.hung = true;
  };

  test('an entry that landed: the folder that stopped answering is not read synchronously', () => inHungWorld(() async {
    final nb = await start();
    final disk = closed('disk');
    await nb.recoveryStoreForTest!.write(
      folder: w.pages.path,
      page: typed(disk, 'typed words'),
      baseText: writePage(withFile(disk, 0)),
      time: DateTime.utc(2026),
    );
    hangAtDelete(nb);
    await nb.recoverNowForTest();
    expect(File('${w.pages.path}/disk.canvas').readAsStringSync(), contains('typed words'), reason: 'set-up: it landed');
    expect(io.hung, isTrue, reason: 'set-up');
    expect(io.blocked, 0);
    expect(kept(), hasLength(1));
    await expectStoreWorks(nb);
  }));

  // The mark is written after the last look at the page, before the delete.
  void hangBeforeDelete(Notebook nb) => nb.recoveryStoreForTest!.hook = (point) async {
    if (point == 'mark-landed') io.hung = true;
  };

  test('nor for an entry that holds no file, when it stopped before the delete began', () => inHungWorld(() async {
    final nb = await start();
    final disk = closed('disk');
    final edited = typed(disk, 'typed words');
    File('${w.pages.path}/disk.canvas').writeAsStringSync(writePage(edited));
    await nb.recoveryStoreForTest!.write(folder: w.pages.path, page: edited, baseText: writePage(disk), time: DateTime.utc(2026));
    hangBeforeDelete(nb);
    await nb.recoverNowForTest();
    expect(io.hung, isTrue, reason: 'set-up');
    expect(io.blocked, 0);
    expect(kept(), hasLength(1));
    await expectStoreWorks(nb);
  }));

  test('a drive that stops while a keep waits is not read synchronously, asked or not', () => inHungWorld(() async {
    final nb = await start();
    final disk = closed('disk'), other = closed('other');
    final edited = typed(disk, 'typed words');
    File('${w.pages.path}/disk.canvas').writeAsStringSync(writePage(edited));
    await nb.recoveryStoreForTest!.write(folder: w.pages.path, page: edited, baseText: writePage(disk), time: DateTime.utc(2026));
    hangBeforeDelete(nb);
    clock.held = true; // only the other page's keep ends the look
    Future<KeepOutcome>? second;
    io.onAsk = () => second ??= nb.keepClosedForTest(typed(other, 'typed in other'), other, w.pages.path).whenComplete(() {
      clock.held = false; // for the looks after it
      clock.pass(const Duration(seconds: 10));
    });
    await nb.recoverNowForTest();
    expect(second, isNotNull, reason: 'set-up');
    expect((await second!).kind, KeepKind.kept);
    expect(io.blocked, 0);
    expect((holds('typed words'), holds('typed in other')), (true, true));
    await expectStoreWorks(nb);
  }));

  test('nor for the open page\'s own entry then', () => inHungWorld(() async {
    final nb = await start();
    final st = w.storeFor(w.pages)..failWith = accessDenied();
    nb.current!.insertBox(words('typed words'));
    await nb.flush();
    expect(kept(), hasLength(1), reason: 'set-up');
    nb.current!.insertBox(words('typed more'));
    st.failWith = null;
    hangBeforeDelete(nb);
    await nb.flush();
    expect(File('${w.pages.path}/${nb.currentId}.canvas').readAsStringSync(), contains('typed more'), reason: 'set-up: it was saved');
    expect(io.hung, isTrue, reason: 'set-up');
    expect(io.blocked, 0);
    expect(kept(), hasLength(1));
    await expectStoreWorks(nb);
  }));

  test('the open page\'s own entry after a save: the same', () => inHungWorld(() async {
    final nb = await start();
    final st = w.storeFor(w.pages)..failWith = accessDenied();
    final box = withFile(nb.current!.page, 0).nodes.whereType<BoxRecord>().last;
    nb.current!.insertBox(box);
    await nb.flush();
    expect(kept(), hasLength(1), reason: 'set-up');
    nb.current!.delete(box.id);
    nb.current!.insertBox(words('typed words'));
    st.failWith = null;
    hangAtDelete(nb);
    await nb.flush();
    expect(File('${w.pages.path}/${nb.currentId}.canvas').readAsStringSync(), contains('typed words'), reason: 'set-up: it was saved');
    expect(io.hung, isTrue, reason: 'set-up');
    expect(io.blocked, 0);
    expect(kept(), hasLength(1));
    await expectStoreWorks(nb);
  }));

  test('quitting in that state keeps the edits and ends', () => inHungWorld(() async {
    final nb = await start();
    final page = nb.current!.page;
    for (final e in await holders(nb, page)) {
      nb.recoveryStoreForTest!.markLanded(e.gen);
    }
    w.storeFor(w.pages).failWith = accessDenied();
    io.hung = true;
    nb.current!.insertBox(words('typed words'));
    expect(await nb.prepareToExit(), isTrue);
    expect(holds('typed words'), isTrue);
    expect(io.blocked, 0);
    expectFilesKept(page.id);
    await expectStoreWorks(nb);
  }));

  test('once the folder answers, the entries go at the next try', () => inHungWorld(() async {
    final nb = await start();
    final disk = closed('disk');
    await holders(nb, disk);
    io.hung = true;
    expect((await nb.keepClosedForTest(typed(disk, 'typed words'), disk, w.pages.path)).kind, KeepKind.kept);
    io.hung = false;
    expect((await nb.keepClosedForTest(typed(disk, 'typed more'), disk, w.pages.path)).kind, KeepKind.kept);
    // The page file, read whole, mentions none of the files.
    await nb.recoverNowForTest();
    await realIoUntil(() => kept().isEmpty, 'the entries to go');
    expect(File('${w.pages.path}/${disk.id}.canvas').readAsStringSync(), contains('typed more'));
  }));

  // What a look without an answer keeps is asked about again, with nothing else
  // happening: the backoff's wait is real here, and nobody calls recovery.
  group('kept for want of an answer: tried again', () {
    const soon = Duration(milliseconds: 50);

    // An entry of [page] that is there only for its files.
    Future<RecoveryEntry> keptCopy(Notebook nb, NotedPage page, String folder) => nb.recoveryStoreForTest!.write(
      folder: folder,
      page: page,
      baseText: writePage(page),
      time: DateTime.utc(2026),
      freshSlot: true,
      landed: RecoveryLanded.settle(out: writePage(page), superseded: true),
    );

    Future<void> goesOnceAnswered(Notebook nb) async {
      expect(kept(), isNotEmpty, reason: 'nothing answered: kept');
      io.hung = false;
      await realIoUntil(() => kept().isEmpty, 'the entries to go');
      await expectStoreWorks(nb);
    }

    test('a kept copy', () => inHungWorld(() async {
      final disk = closed('disk');
      final nb = await start(backoff: soon);
      await keptCopy(nb, withFile(disk, 0), w.pages.path);
      io.hung = true;
      await nb.recoverNowForTest();
      await goesOnceAnswered(nb);
    }));

    test('an entry that was deleted for the user, whose file is still looked for', () => inHungWorld(() async {
      final disk = closed('disk');
      final nb = await start(backoff: soon);
      final e = await nb.recoveryStoreForTest!.write(folder: w.pages.path, page: withFile(disk, 0), baseText: null, time: DateTime.utc(2026));
      nb.recoveryStoreForTest!.markLanded(e.gen);
      io.hung = true;
      await nb.recoverNowForTest();
      await goesOnceAnswered(nb);
    }));

    test('an entry whose edits a later save holds', () => inHungWorld(() async {
      final nb = await start(backoff: soon);
      final disk = closed('disk');
      final saved = typed(disk, 'typed words');
      File('${w.pages.path}/disk.canvas').writeAsStringSync(writePage(saved));
      await nb.recoveryStoreForTest!.write(
        folder: w.pages.path,
        page: saved,
        baseText: writePage(disk),
        time: DateTime.utc(2026),
        landed: RecoveryLanded.settle(out: writePage(saved), superseded: true),
      );
      hangAtDelete(nb);
      await nb.recoverNowForTest();
      expect(io.hung, isTrue, reason: 'set-up');
      nb.recoveryStoreForTest!.hook = null;
      await goesOnceAnswered(nb);
    }));

    test('an entry that was written again for the folder its page is in now', () => inHungWorld(() async {
      final disk = closed('disk');
      final nb = await start(backoff: soon);
      await nb.addStandaloneFolder(w.other.path);
      final rec = nb.recoveryStoreForTest!;
      final page = withFile(disk, 0);
      // The page's folder has the same entry already, so the one here goes.
      for (final folder in [w.pages.path, w.other.path]) {
        await rec.write(folder: folder, page: page, baseText: writePage(page), time: DateTime.utc(2026));
      }
      await nb.open((await nb.createPage()));
      expect(nb.backoffScheduledForTest, isFalse, reason: 'set-up');
      io.hung = true;
      await nb.recoverNowForTest(onlyLoc: w.other.path);
      expect(kept(), hasLength(2), reason: 'nothing answered: kept');
      expect(nb.backoffScheduledForTest, isTrue);
    }));

    test('the whole list, when the recovery folder could not be listed', () => inHungWorld(() async {
      final nb = await start(backoff: soon);
      final disk = closed('disk');
      await nb.recoveryStoreForTest!.write(folder: w.pages.path, page: typed(disk, 'typed words'), baseText: writePage(disk), time: DateTime.utc(2026));
      var failed = 0;
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'list' && failed++ == 0) throw accessDenied();
      };
      await nb.recoverNowForTest();
      expect(failed, 1, reason: 'set-up');
      await realIoUntil(() => kept().isEmpty, 'the edits to land');
      expect(File('${w.pages.path}/disk.canvas').readAsStringSync(), contains('typed words'));
    }));
  });

  // Nothing is asked, written or listed without end: what one try in each state
  // does, and what ten minutes of tries do.
  group('ten minutes of tries', () {
    late int lists, writes;
    void count(Notebook nb, {Future<void> Function(String point)? then}) {
      lists = writes = 0;
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'list') lists++;
        if (point == 'write') writes++;
        await then?.call(point);
      };
    }

    Future<void> tenMinutes(Notebook nb) => clock.forward(
      const Duration(minutes: 10),
      () async {
        // However slow the machine is: while something is kept, a try ends by
        // scheduling the next. With nothing kept it need not: idle for a while then,
        // as a try has moments with nothing in flight.
        bool keeps() => w.rec.listSync().any((f) => f.path.endsWith('.entry'));
        var idle = 0;
        await realIoUntil(
          () => nb.backoffScheduledForTest || (idle = !keeps() && nb.inFlightForTest == null ? idle + 1 : 0) > 50,
          'the try to end',
          limit: const Duration(minutes: 1),
        );
        // It can schedule the next one before it is over.
        Future<void> landed() => realIoUntil(() => nb.inFlightForTest == null, 'the rest of the try', limit: const Duration(minutes: 1));
        await landed();
        await nb.recoveryStoreForTest!.transaction((tx) async {}).catchError((Object _) {}, test: (e) => e is RecoveryTimeout);
        await landed();
      },
    );

    // 2, 4, 8, 16 and then every 30 seconds.
    final polls = allOf(greaterThan(15), lessThan(27));

    // A page in the default folder that is not the open one.
    Future<(Notebook, NotedPage)> withClosed() async {
      final disk = closed('disk');
      final nb = await start(backoff: const Duration(seconds: 2), most: const Duration(seconds: 30));
      await nb.addStandaloneFolder(w.other.path);
      await nb.open(await nb.createPage());
      await nb.flush();
      expect(nb.backoffScheduledForTest, isFalse, reason: 'set-up');
      return (nb, disk);
    }

    Future<RecoveryEntry> edits(Notebook nb, NotedPage disk, String folder, {NotedPage? page, RecoveryLanded? landed}) => nb.recoveryStoreForTest!.write(
      folder: folder,
      page: page ?? typed(disk, 'typed words'),
      baseText: writePage(disk),
      time: DateTime.utc(2026),
      landed: landed,
    );

    for (final kind in ['a kept copy', 'an entry deleted for the user']) {
      test('$kind, the folder hung: one look waits for it, nothing is written', () => inHungWorld(() async {
        final (nb, disk) = await withClosed();
        final page = withFile(disk, 0);
        final copy = kind == 'a kept copy';
        final e = await nb.recoveryStoreForTest!.write(
          folder: w.pages.path,
          page: page,
          baseText: copy ? writePage(page) : null,
          time: DateTime.utc(2026),
          landed: copy ? RecoveryLanded.settle(out: writePage(page), superseded: true) : null,
        );
        if (!copy) nb.recoveryStoreForTest!.markLanded(e.gen);
        count(nb);
        var asked = 0;
        io
          ..hung = true
          ..onAsk = () => asked++;
        await nb.recoverNowForTest();
        final files = kept().length;
        await tenMinutes(nb);
        expect((asked, io.blocked), (1, 0));
        expect(lists, polls);
        expect(writes, lessThanOrEqualTo(copy ? 0 : 1));
        expect(kept(), hasLength(files));
        io.hung = false;
        await tenMinutes(nb);
        expect(kept(), isEmpty, reason: 'it answered: they went');
        expect(nb.backoffScheduledForTest, isFalse);
      }));
    }

    test('an entry whose edits a later save holds, the folder hung: one look waits for it, nothing is written', () => inHungWorld(() async {
      final (nb, disk) = await withClosed();
      final saved = typed(disk, 'typed words');
      File('${w.pages.path}/disk.canvas').writeAsStringSync(writePage(saved));
      await edits(nb, disk, w.pages.path, landed: RecoveryLanded.settle(out: writePage(saved), superseded: true));
      var asked = 0;
      io.onAsk = () => asked++;
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'delete') throw accessDenied();
      };
      await nb.recoverNowForTest();
      expect(kept(), hasLength(1), reason: 'set-up');
      io.hung = true;
      count(nb);
      await tenMinutes(nb);
      expect((asked, io.blocked), (1, 0));
      expect(lists, polls);
      expect(writes, 0);
      nb.recoveryStoreForTest!.hook = null;
      io.hung = false;
      await tenMinutes(nb);
      expect(kept(), isEmpty);
    }));

    test('edits in two folders of a page listed nowhere: nothing is written', () => inHungWorld(() async {
      final (nb, _) = await withClosed();
      final page = NotedPage.create(PageMeta.create(id: 'gone', title: 'gone', order: 5));
      await edits(nb, page, w.pages.path);
      await nb.recoveryStoreForTest!.write(folder: w.other.path, page: typed(page, 'other words'), baseText: writePage(page), time: DateTime.utc(2026));
      count(nb);
      await nb.recoverNowForTest();
      await tenMinutes(nb);
      expect(lists, polls);
      expect(writes, 0);
      expect(kept(), hasLength(2));
    }));

    test('recovery can not be listed, with something kept: tried again; with nothing kept: not', () => inHungWorld(() async {
      final (nb, disk) = await withClosed();
      Future<void> fails(String point) async {
        if (point == 'list') throw accessDenied();
      }

      count(nb, then: fails);
      await nb.recoverNowForTest();
      await tenMinutes(nb);
      expect((lists, nb.backoffScheduledForTest), (1, false), reason: 'nothing kept');
      await edits(nb, disk, w.pages.path);
      count(nb, then: fails);
      await nb.recoverNowForTest();
      await tenMinutes(nb);
      expect(lists, polls);
      expect(writes, 0);
    }));

    test('a list of recovery that never returns: no second one is started', () => inHungWorld(() async {
      final (nb, disk) = await withClosed();
      await edits(nb, disk, w.pages.path);
      final returns = Completer<void>();
      count(nb, then: (point) async {
        if (point == 'list') await returns.future;
      });
      final first = nb.recoverNowForTest();
      await realIoUntil(() => lists == 1, 'the list to start');
      clock.pass(const Duration(seconds: 11));
      await first;
      await tenMinutes(nb);
      expect((lists, writes), (1, 0));
      returns.complete();
      nb.recoveryStoreForTest!.hook = null;
      // Until that list has ended, every try fails at once: ten minutes of them could
      // pass first on a slow machine.
      await realIoUntil(() => !nb.recoveryStoreForTest!.hasAbandonedJob, 'the late list to end');
      await tenMinutes(nb);
      expect(kept(), isEmpty, reason: 'it returned: the edits land');
    }));

    test('the page file can not be written: the edits land at a later try', () => inHungWorld(() async {
      final (nb, disk) = await withClosed();
      await edits(nb, disk, w.pages.path);
      final pages = w.storeFor(w.pages)
        ..failWith = accessDenied()
        ..attempts = 0;
      count(nb);
      await nb.recoverNowForTest();
      expect(nb.backoffScheduledForTest, isTrue);
      await tenMinutes(nb);
      expect(pages.attempts, polls, reason: 'one write a try');
      expect(writes, 0);
      expect(kept(), hasLength(1));
      pages.failWith = null;
      await tenMinutes(nb);
      expect(kept(), isEmpty);
      expect(File('${w.pages.path}/disk.canvas').readAsStringSync(), contains('typed words'));
      expect(nb.backoffScheduledForTest, isFalse);
    }));

    for (final what in ['can not be read', 'changes at each write', 'changes at each read']) {
      test('the page file $what: the edits wait, and go at a later try', () => inHungWorld(() async {
        final store = w.stores[w.pages.path] = _ChangingStore(w.pages);
        final (nb, disk) = await withClosed();
        final file = File('${w.pages.path}/disk.canvas');
        final page = typed(disk, 'typed words');
        var n = 0;
        void change() => file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).withMeta(disk.meta.withTitle('title ${n++}'))));
        await edits(nb, disk, w.pages.path, page: page);
        switch (what) {
          case 'can not be read':
            io.locked = true;
          case 'changes at each write':
            store.onAttempt = change;
          default:
            file.writeAsStringSync(writePage(page)); // it holds the edits: nothing to write
            store.onRead = change;
        }
        store.attempts = 0;
        count(nb);
        await nb.recoverNowForTest();
        expect(nb.backoffScheduledForTest, isTrue);
        await tenMinutes(nb);
        expect(lists, polls);
        expect(store.attempts, what == 'changes at each write' ? lessThanOrEqualTo(5 * lists) : 0);
        expect((writes, kept().length), (0, 1));
        io.locked = false;
        store
          ..onAttempt = null
          ..onRead = null;
        await tenMinutes(nb);
        expect(kept(), isEmpty);
        expect(file.readAsStringSync(), contains('typed words'));
      }));
    }

    // An entry under the key of a folder its page is not in is written again for
    // the page's folder, and that fails.
    for (final (what, point, marked) in [
      ('the entry can not be written', 'write', false),
      ('the marked copy can not be written', 'write', true),
      ('the marked copy does not read back', 'verify', true),
      ('the mark can not be written to the same entry there', 'mark-landed', true),
    ]) {
      test('a page in another folder than its entry, $what', () => inHungWorld(() async {
        final (nb, disk) = await withClosed();
        final saved = typed(disk, 'typed words');
        await edits(nb, disk, w.other.path, page: saved, landed: marked ? RecoveryLanded.settle(out: writePage(saved)) : null);
        if (point == 'mark-landed') await edits(nb, disk, w.pages.path, page: saved);
        count(nb, then: (at) async {
          if (at != point) return;
          if (point != 'verify') throw accessDenied();
          // The copy that was just written.
          for (final f in w.rec.listSync().whereType<File>()) {
            if (f.path.endsWith('.entry') && samePath((jsonDecode(f.readAsStringSync()) as Map)['folder'] as String, w.pages.path)) f.deleteSync();
          }
        });
        await nb.recoverNowForTest();
        expect(nb.backoffScheduledForTest, isTrue);
        expect(kept(), hasLength(1), reason: 'the same entry there has landed, if there was one');
        await tenMinutes(nb);
        if (point != 'mark-landed') {
          expect(lists, polls);
          expect(writes, lessThanOrEqualTo(lists), reason: 'at most one write a try');
          expect(kept(), hasLength(1), reason: 'and none that stays');
        }
        nb.recoveryStoreForTest!.hook = null;
        await tenMinutes(nb);
        expect(kept(), isEmpty);
      }));
    }
  });

  // One step of a pass never returns: the rest goes on, and it is not started twice.
  group('a replay that does not return', () {
    late Completer<void> returns;
    late int started;

    // Two pages in the default folder and one in another, each with kept edits. A
    // replay in the default folder stops until [returns].
    Future<Notebook> begin({bool openPage = false}) async {
      returns = Completer<void>();
      started = 0;
      final page = closed('disk'), second = closed('second');
      final good = NotedPage.create(PageMeta.create(id: 'good', title: 'good', order: 5));
      File('${w.other.path}/good.canvas').writeAsStringSync(writePage(good));
      final nb = await start(backoff: const Duration(seconds: 2), most: const Duration(seconds: 30));
      await nb.addStandaloneFolder(w.other.path);
      await nb.open(await nb.createPage());
      await nb.flush();
      for (final (p, d) in [(page, w.pages), (second, w.pages), (good, w.other)]) {
        await nb.recoveryStoreForTest!.write(folder: d.path, page: typed(p, 'words of ${p.id}'), baseText: writePage(p), time: DateTime.utc(2026));
      }
      nb.syncHook = (point, path) async {
        if (point != 'recover-reread' || !path.startsWith(w.pages.path)) return;
        started++;
        await returns.future;
      };
      return nb;
    }

    String good() => File('${w.other.path}/good.canvas').readAsStringSync();
    // What a timer started has run, up to where it waits: no transaction is cut short.
    Future<void> Function() ioOf(Notebook nb) => () async {
      for (var i = 0; i < 3; i++) {
        await realIoPause(20);
        if (!await recoveryEnds(nb.recoveryStoreForTest!)) return;
      }
    };

    test('the entries of other folders land, and those of its folder go when it returns', () => clock.run(() async {
      final nb = await begin();
      var over = false;
      unawaited(nb.recoverNowForTest().whenComplete(() => over = true));
      await realIoUntil(() => started == 1, 'the replay to start');
      await clock.forward(const Duration(seconds: 6), ioOf(nb));
      await realIoUntil(() => over, 'the pass to go on');
      expect(good(), contains('words of good'));
      expect(kept(), hasLength(2));
      expect(nb.isBusy('disk') || nb.isBusy('second'), isTrue);
      // Later passes, and ten minutes: no second operation there.
      final later = NotedPage.create(PageMeta.create(id: 'later', title: 'later', order: 6));
      File('${w.other.path}/later.canvas').writeAsStringSync(writePage(later));
      await nb.recoveryStoreForTest!.write(folder: w.other.path, page: typed(later, 'words of later'), baseText: writePage(later), time: DateTime.utc(2026));
      await nb.recoverNowForTest();
      expect(File('${w.other.path}/later.canvas').readAsStringSync(), contains('words of later'));
      await clock.forward(const Duration(minutes: 10), ioOf(nb));
      await nb.recoverNowForTest();
      expect(started, 1);
      expect(kept(), hasLength(2));
      returns.complete();
      await realIoUntil(() => kept().length == 1, 'the late one to land');
      await realIoUntil(() => nb.backoffScheduledForTest, 'the other one of the folder to be tried again');
      await clock.forward(const Duration(seconds: 31), ioOf(nb));
      await realIoUntil(() => kept().isEmpty, 'the other to land');
      for (final id in ['disk', 'second']) {
        expect(File('${w.pages.path}/$id.canvas').readAsStringSync(), contains('words of $id'));
      }
      expect(nb.isBusy('disk') || nb.isBusy('second'), isFalse);
    }));

    test('exit returns', () => clock.run(() async {
      final nb = await begin();
      unawaited(nb.recoverNowForTest());
      await realIoUntil(() => started == 1, 'the replay to start');
      await clock.forward(const Duration(seconds: 6), ioOf(nb));
      await realIoUntil(() => kept().length == 2, 'the entry of the other folder to land');
      var gone = false;
      unawaited(nb.prepareToExit().then((v) => gone = v));
      for (var i = 0; i < 20 && !gone; i++) {
        await clock.forward(const Duration(seconds: 1), ioOf(nb));
      }
      expect(gone, isTrue);
      expect(kept(), hasLength(2), reason: 'the next start has them');
      returns.complete();
    }));

    test('the save of the open page that does not return: the entries of other folders land', () => clock.run(() async {
      final nb = await begin();
      returns.complete();
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      nb.current!.insertBox(words('typed words'));
      await nb.flush();
      expect(nb.trouble.isTrouble, isTrue, reason: 'set-up');
      expect(good(), isNot(contains('words of good')), reason: 'set-up');
      final open = nb.currentId!;
      final stall = store.stall = Completer<void>();
      store
        ..stallId = open
        ..attempts = 0;
      await clock.forward(const Duration(minutes: 2), ioOf(nb));
      await realIoUntil(() => good().contains('words of good'), 'the entry of the other folder to land');
      store
        ..stall = null
        ..failWith = null;
      stall.complete();
      // A retry is set only once what runs has ended, on real file work, and it comes
      // only as the clock moves: the clock moves for each one, once it is set.
      final inTime = inRealTime();
      while (kept().isNotEmpty && inTime()) {
        await realIoUntil(() => kept().isEmpty || nb.backoffScheduledForTest, 'all to land, or the next try');
        await clock.forward(const Duration(seconds: 31), ioOf(nb));
      }
      expect(kept(), isEmpty, reason: 'all land');
      expect(File('${w.pages.path}/$open.canvas').readAsStringSync(), contains('typed words'));
    }));
  });

  // The two-key rule: a page that is listed nowhere is not made in one folder
  // while an entry for it waits in another.
  group('a page listed nowhere, kept for two folders', () {
    for (final editsFirst in [true, false]) {
      test('a kept copy is no second key: the edits land (${editsFirst ? 'the edits' : 'the copy'} listed first)', () => inHungWorld(() async {
        final nb = await start();
        await nb.addStandaloneFolder(w.other.path);
        final rec = nb.recoveryStoreForTest!;
        // The order of the list is the file system's: the folders and the
        // order of writing change until it is the one asked for.
        late Directory at;
        var found = false;
        for (var n = 0; n < 200 && !found; n++) {
          final page = NotedPage.create(PageMeta.create(id: 'gone$n', title: 'gone', order: 5));
          at = n.isEven ? w.other : w.pages;
          Future<void> copy() => rec.write(
            folder: n.isEven ? w.pages.path : w.other.path,
            page: page,
            baseText: writePage(page),
            time: DateTime.utc(2026),
            landed: RecoveryLanded.settle(out: writePage(page), superseded: true),
          );
          Future<void> edits() => rec.write(folder: at.path, page: typed(page, 'typed words'), baseText: writePage(page), time: DateTime.utc(2026));
          for (final write in n % 4 < 2 ? [copy, edits] : [edits, copy]) {
            await write();
          }
          final listed = (await rec.transaction((tx) => tx.list())).entries;
          expect(listed, hasLength(2));
          found = samePath(listed.first.folder, at.path) == editsFirst;
          if (!found) {
            for (final e in listed) {
              e.file.deleteSync();
            }
          }
        }
        expect(found, isTrue, reason: 'set-up: that order');
        await nb.recoverNowForTest();
        expect(kept(), isEmpty);
        final made = at.listSync().whereType<File>().where((f) => f.path.contains('gone'));
        expect(made.single.readAsStringSync(), contains('typed words'));
      }));
    }

    test('edits in both wait, and land once the other entry is gone', () => inHungWorld(() async {
      final nb = await start(backoff: const Duration(milliseconds: 50));
      await nb.addStandaloneFolder(w.other.path);
      final page = NotedPage.create(PageMeta.create(id: 'gone', title: 'gone', order: 5));
      final there = await nb.recoveryStoreForTest!.write(folder: w.pages.path, page: typed(page, 'other words'), baseText: writePage(page), time: DateTime.utc(2026));
      await nb.recoveryStoreForTest!.write(folder: w.other.path, page: typed(page, 'typed words'), baseText: writePage(page), time: DateTime.utc(2026));
      await nb.recoverNowForTest();
      expect(kept(), hasLength(2), reason: 'neither makes the page');
      there.file.deleteSync();
      await realIoUntil(() => kept().isEmpty, 'the edits to land');
      expect(File('${w.other.path}/gone.canvas').readAsStringSync(), contains('typed words'));
    }));
  });
}

/// A page folder whose files change as they are read.
class _ChangingStore extends FailStore {
  _ChangingStore(super.directory);
  void Function()? onRead;

  @override
  Future<String> readText(String pageId) {
    onRead?.call();
    return super.readText(pageId);
  }
}

/// While [hung], nothing under [folder] answers: an async question ends (in an
/// error) only when it is not hung any more, and a synchronous one, which would
/// hang the app, is counted and refused. While [locked], its files can't be read.
base class _HungFolder extends IOOverrides {
  _HungFolder(this.folder, this.clock);
  final String folder;
  final TestClock clock;
  bool locked = false;

  bool get hung => _hung;
  bool _hung = false;
  final List<void Function()> _waiting = [];
  set hung(bool value) {
    _hung = value;
    if (value) return;
    for (final end in [..._waiting]) {
      end();
    }
    _waiting.clear();
  }

  /// The synchronous questions from recovery.
  int blocked = 0;

  /// Told of each async question.
  void Function()? onAsk;

  /// The disk of the recovery folder, when it is not a good one.
  _Disk? disk;

  static final IOOverrides _plain = _Plain();
  T _past<T>(T Function() f) => IOOverrides.runWithIOOverrides(f, _plain);
  bool _stuck(String p) => hung && pathKey(p).startsWith(pathKey(folder));

  Future<T> never<T>() {
    clock.pass(const Duration(milliseconds: 2600));
    final c = Completer<T>();
    _waiting.add(() => c.completeError(const FileSystemException('it was gone')));
    final f = c.future;
    final told = onAsk;
    if (told != null) scheduleMicrotask(() => _past(told));
    return f;
  }

  Never block(String p) {
    // A save asks it as well, outside recovery.
    if ('${StackTrace.current}'.contains(RegExp(r'RecoveryStore\.|_checkPageHolds|_retireSuperseded'))) blocked++;
    throw FileSystemException('never answers', p);
  }

  // A save asks the drive first and goes no further without an answer
  // (slow_save_test). Here the drive hangs after that, and the save fails.
  static bool _first() => '${StackTrace.current}'.contains('Notebook._driveAnswers');

  @override
  File createFile(String path) {
    final f = _past(() => File(path));
    if (disk case final d? when path.startsWith(d.folder.path) && path.endsWith('.tmp')) return _DiskFile(f, d, this);
    if (locked && path.startsWith(folder)) return _LockedFile(f);
    return _stuck(path) ? _HungFile(f, this) : f;
  }

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) =>
      _stuck(path) && !_first() ? never() : _past(() => FileSystemEntity.type(path, followLinks: followLinks));

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) =>
      _stuck(path) ? block(path) : _past(() => FileSystemEntity.typeSync(path, followLinks: followLinks));
}

/// A disk with [room] files at most in [folder], or on which the writes of kept
/// copies stop halfway until [release].
class _Disk {
  _Disk(this.folder, {this.room, this.hangCopies, this.edits});
  final Directory folder;
  final int? room;

  /// Kept copies are never written, and this much time passes for each.
  final Duration? hangCopies;

  /// The new edits, known by this text.
  final String? edits;

  /// When the first copy hung, and when the edits were written.
  Duration? hungAt, editsAt;
  final Completer<void> release = Completer<void>();
  int hung = 0, copies = 0;
}

class _DiskFile extends TracingFile {
  _DiskFile(this._real, this._disk, this._io) : super(_real, IoTrace());
  final File _real;
  final _Disk _disk;
  final _HungFolder _io;

  @override
  Future<File> writeAsString(String contents, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) async {
    final copy = contents.contains('"superseded":true');
    if (copy) _disk.copies++;
    if (_disk.room case final room? when _disk.folder.listSync().whereType<File>().length >= room) {
      _real.writeAsStringSync(contents.substring(0, contents.length ~/ 2));
      throw FileSystemException('No space left on device', path, const OSError('No space left on device', 28));
    }
    if (_disk.hangCopies case final passes? when copy) {
      _disk.hung++;
      _disk.hungAt ??= _io.clock.now;
      _real.writeAsStringSync(contents.substring(0, contents.length ~/ 2));
      _io.clock.pass(passes);
      await _disk.release.future;
    }
    await _real.writeAsString(contents, mode: mode, encoding: encoding, flush: flush);
    if (_disk.edits case final text? when !copy && contents.contains(text)) _disk.editsAt ??= _io.clock.now;
    return this;
  }
}

base class _Plain extends IOOverrides {}

class _LockedFile extends TracingFile {
  _LockedFile(File real) : super(real, IoTrace());

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async => throw accessDenied(path);
  @override
  Future<Uint8List> readAsBytes() async => throw accessDenied(path);
}

class _HungFile extends TracingFile {
  _HungFile(File real, this._io) : super(real, IoTrace());
  final _HungFolder _io;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) => _io.never();
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => _io.block(path);
  @override
  Future<Uint8List> readAsBytes() => _io.never();
  @override
  Uint8List readAsBytesSync() => _io.block(path);
  @override
  Future<bool> exists() => _io.never();
  @override
  bool existsSync() => _io.block(path);
  @override
  Future<int> length() => _io.never();
  @override
  int lengthSync() => _io.block(path);
}
