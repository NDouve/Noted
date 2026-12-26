// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

/// The check of a page file after a watcher event reads the file. On Windows a
/// file open for reading can't be renamed, so a read that overlapped the
/// notebook's own save of that file (a compare-and-swap replace, which moves
/// the file aside) made the save fail with a sharing violation (errno 32). The
/// read now takes its turn under the folder's lock, as the replace does.
void main() {
  late Directory dir;
  late Notebook nb;
  late PageStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_check_lock');
    store = PageStore(dir);
    nb = Notebook(store, buildModules(), saveDelay: Duration.zero);
    await nb.load();
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(dir);
  });

  test('a check of a page file reads it only when the folder is free', () async {
    final log = IoLog();
    await countingIo(log, () async {
      final other = await nb.createPage();
      await nb.createPage(); // opens another page, so [other] is closed
      await nb.flush();
      final path = store.pathFor(other);
      // Its stamp no longer matches the one Noted recorded, so the check reads it.
      File(path).setLastModifiedSync(DateTime.now().add(const Duration(seconds: 90)));

      // A save (or any other job) is running in the folder.
      final release = Completer<void>();
      final job = nb.folderLocks.run(dir, () => release.future);
      log.clear();

      final check = nb.checkFile(path);
      // Time for a check that doesn't wait for the folder to read the file.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      log.ops.add(const IoOp('marker', 'released'));
      release.complete();
      await job;
      await check;

      final marker = log.ops.indexWhere((o) => o.kind == 'marker');
      final read = log.ops.indexWhere((o) => o.kind == 'read' && o.path.endsWith('$other.canvas'));
      expect(read, isNonNegative, reason: 'the check read the file: ${log.ops}');
      expect(read, greaterThan(marker), reason: 'the read waited for the folder job: ${log.ops}');
    });
  });

  test('a hung job on the folder does not hold the check for long', () async {
    final other = await nb.createPage();
    await nb.createPage();
    await nb.flush();
    final hung = Completer<void>();
    unawaited(nb.folderLocks.run(dir, () => hung.future));
    final watch = Stopwatch()..start();
    // The check reads the file after a short wait, not when the job ends.
    await nb.checkFile(store.pathFor(other)).timeout(const Duration(seconds: 5));
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    hung.complete();
  });
  test('a check run inside a folder job does not wait for the folder', () async {
    final other = await nb.createPage();
    await nb.createPage();
    await nb.flush();
    final watch = Stopwatch()..start();
    // Queued again on the folder it already holds, it would wait on itself
    // until the read gives up waiting (500 ms).
    await nb.folderLocks.run(dir, () => nb.checkFile(store.pathFor(other)));
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 400)));
  });

  // Both reads run beside the saves, not in their queue.
  test('a kept entry that holds the last copy of a file: the page is read for it, and gets the file back, only when the folder is free', () async {
    final rec = await Directory.systemTemp.createTemp('noted_check_lock_rec');
    final kept = Notebook(PageStore(dir), buildModules(), saveDelay: Duration.zero, recoveryDirectory: rec, backoffFirst: const Duration(hours: 1), backoffMax: const Duration(hours: 1));
    addTearDown(() async {
      kept.dispose();
      await settleNotebooks(notebooks: [kept]);
      await rec.delete(recursive: true);
    });
    await kept.load();
    final id = await kept.createPage();
    await kept.createPage();
    await kept.flush();
    final file = File(store.pathFor(id));

    // The page refers to a folder file that isn't there; the entry embeds it.
    final bytes = Uint8List.fromList(utf8.encode('the last copy'));
    const codec = FileCodec();
    final ref = AttachmentRef(name: 'a.txt', size: bytes.length, hash: contentHash(bytes), bytes: bytes);
    final box = commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, FileData(ref: ref));
    final page = readPage(file.readAsStringSync());
    file.writeAsStringSync(writePage(page.insertNode(commitBox(box, codec, FileData(ref: ref.inFolder('${ref.hash}.txt'))))));
    await kept.checkFile(file.path);
    final entries = kept.recoveryStoreForTest!;
    final entry = await entries.write(folder: dir.path, page: page.insertNode(box), baseText: null, time: DateTime.utc(2026));

    final log = IoLog();
    await countingIo(log, () async {
      // no-fixed-wait: a negative check, the page is still not read after it
      Future<void> pause() => Future<void>.delayed(const Duration(milliseconds: 150));
      final first = Completer<void>(), second = Completer<void>();
      unawaited(kept.folderLocks.run(dir, () => first.future));
      final gone = expectLater(entries.delete(entry), throwsA(isA<FileSystemException>()));
      await pause();
      // Queued behind the look, so it has the folder when the file is given back.
      unawaited(kept.folderLocks.run(dir, () => second.future));
      log.ops.add(const IoOp('marker', 'first'));
      first.complete();
      await gone;
      await pause();
      log.ops.add(const IoOp('marker', 'second'));
      second.complete();
      await realIoUntil(() => file.existsSync() && file.readAsStringSync().contains(base64Encode(bytes)), 'the page to embed it again');
    });

    final at = [for (final (i, o) in log.ops.indexed) if (o.kind == 'read' && o.path.endsWith('$id.canvas')) i];
    int marker(String name) => log.ops.indexWhere((o) => o.kind == 'marker' && o.path == name);
    expect(at.where((i) => i < marker('first')), isEmpty, reason: 'the look waited for the folder: ${log.ops}');
    expect(at.where((i) => i > marker('first') && i < marker('second')), hasLength(1), reason: 'the look, and then nothing until the folder is free: ${log.ops}');
  });
}
