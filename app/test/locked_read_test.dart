// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The reads of a page or binder file that take their turn under the folder's
// lock let it go when they take long: a read that never returns holds up
// nothing else of the folder, and one whose answer comes after other jobs had
// the folder decides nothing by what it read before them. (The two of a
// steward's work are in steward_issue_publish_test and rollover_app_test.)

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/held_reads.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/user_move.dart';

final _limit = const Duration(seconds: 5) * realIoScale;

void main() {
  late Directory root, dir;
  late Notebook nb;
  late HeldReads reads;
  final bytes = Uint8List.fromList(utf8.encode('the last copy'));
  final sep = Platform.pathSeparator;

  File fileOf(String id, {Directory? folder}) => File('${(folder ?? dir).path}$sep$id.canvas');
  NotedPage saved(String id, {Directory? folder}) => readPage(fileOf(id, folder: folder).readAsStringSync());
  bool embeds(String id) => fileOf(id).readAsStringSync().contains(base64Encode(bytes));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_locked_read');
    dir = await Directory('${root.path}${sep}pages').create();
    nb = Notebook(
      PageStore(dir),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: Directory('${root.path}${sep}rec'),
      bindersFile: File('${root.path}${sep}binders.json'),
      backoffFirst: const Duration(hours: 1),
      backoffMax: const Duration(hours: 1),
      folderCheckInterval: Duration.zero,
      leaveSaveLimit: const Duration(seconds: 2),
    );
    await nb.load();
    reads = HeldReads.install();
  });

  tearDown(() async {
    if (!nb.disposedForTest) nb.dispose();
    await deleteTestFolder(root);
  });

  void retitle(String title) => nb.current!.updateMeta(nb.current!.page.meta.withTitle(title));

  // A closed page, with another one open.
  Future<String> closedPage() async {
    final id = await nb.createPage();
    await nb.createPage();
    await nb.flush();
    return id;
  }

  // A page whose file refers to a folder file that is gone, and a kept entry
  // that embeds it.
  Future<({String id, RecoveryEntry entry})> lastCopy() async {
    final id = await closedPage();
    const codec = FileCodec();
    final ref = AttachmentRef(name: 'a.txt', size: bytes.length, hash: contentHash(bytes), bytes: bytes);
    final box = commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, FileData(ref: ref));
    final page = saved(id);
    fileOf(id).writeAsStringSync(writePage(page.insertNode(commitBox(box, codec, FileData(ref: ref.inFolder('${ref.hash}.txt'))))));
    await nb.checkFile(fileOf(id).path);
    final entry = await nb.recoveryStoreForTest!.write(folder: dir.path, page: page.insertNode(box), baseText: null, time: DateTime.utc(2026));
    return (id: id, entry: entry);
  }

  // Asks for the entry to go; true when it went.
  Future<bool> askToGo(RecoveryEntry e) async {
    try {
      await nb.recoveryStoreForTest!.delete(e);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  // Each locked read, held: what it is for goes on in the background.
  final held = <String, Future<HeldRead> Function()>{
    'recovery\'s look at a page': () async {
      final k = await lastCopy();
      final read = reads.hold(fileOf(k.id).path);
      unawaited(askToGo(k.entry));
      return read;
    },
    'the read that gives a page its file back': () async {
      final k = await lastCopy();
      // The look is answered, the read after it is not.
      final read = reads.hold(fileOf(k.id).path, skip: 1);
      expect(await askToGo(k.entry), isFalse);
      return read;
    },
    'the check of a closed page': () async {
      final id = await closedPage();
      fileOf(id).writeAsStringSync(writePage(saved(id).withMeta(saved(id).meta.withTitle('Elsewhere'))));
      final read = reads.hold(fileOf(id).path);
      unawaited(nb.checkFile(fileOf(id).path));
      return read;
    },
    'the check of the binder file': () async {
      final folder = Directory('${root.path}${sep}Work')..createSync();
      final binder = await nb.addBinder(folder.path);
      await nb.createPage(binderPath: binder.path);
      await nb.flush();
      final path = '${folder.path}$sep$binderFileName';
      final read = reads.hold(path);
      unawaited(nb.checkBinderFile(path, force: true));
      return read;
    },
    'the folder check\'s read of an original': () async {
      final id = await closedPage();
      final text = fileOf(id).readAsStringSync();
      final copy = '${dir.path}$sep$id-icloud-c0ffee01.canvas';
      await userMove(fileOf(id), copy);
      await nb.checkFile(fileOf(id).path);
      await nb.checkFile(copy);
      expect(nb.pageFileForTest(id), copy, reason: 'set-up: the page is shown from the copy');
      fileOf(id).writeAsStringSync(text);
      final read = reads.hold(fileOf(id).path);
      unawaited(nb.checkFolders());
      return read;
    },
    'the read of a page that is deleted': () async {
      final id = await closedPage();
      final read = reads.hold(fileOf(id).path);
      unawaited(nb.delete(id));
      return read;
    },
  };

  for (final MapEntry(key: what, value: start) in held.entries) {
    test('$what never returns: another page is saved and made, the folder is scanned, and Noted quits', () async {
      final read = await start();
      await realIoUntil(() => read.asked, 'the read');
      final open = nb.currentId!;
      final folder = File(nb.pageFileForTest(open)!).parent;
      retitle('Typed meanwhile');
      await nb.flush().timeout(_limit);
      expect(saved(open, folder: folder).meta.title, 'Typed meanwhile');
      expect(await nb.folderLocks.run(folder, () => PageStore(folder).scan()).timeout(_limit), isNotNull);
      final made = await nb.createPage(binderPath: folder.path == dir.path ? null : folder.path).timeout(_limit);
      retitle('Last');
      expect(await nb.prepareToExit().timeout(_limit), isTrue);
      expect(saved(made, folder: folder).meta.title, 'Last');
      read.end();
      await settleNotebooks(notebooks: [nb]);
    });
  }

  // Slow reads: they answer with what the file held when they began.

  // Runs [change] while the read is held, for longer than it keeps the folder.
  Future<void> during(HeldRead read, Future<void> Function() change) async {
    await realIoUntil(() => read.asked, 'the read');
    final clock = Stopwatch()..start();
    await change().timeout(_limit);
    await realIoUntil(() => clock.elapsed > const Duration(milliseconds: 1500), 'the slow read');
    read.end();
  }

  test('a slow check of the open page, saved meanwhile: the save stands, on screen and in the file', () async {
    final id = nb.currentId!;
    retitle('First');
    await nb.flush();
    final read = reads.hold(fileOf(id).path);
    final check = nb.checkFile(fileOf(id).path);
    await during(read, () async {
      retitle('Second');
      await nb.flush();
      expect(saved(id).meta.title, 'Second');
    });
    await check;
    await nb.flush();
    expect(nb.current!.page.meta.title, 'Second');
    expect(saved(id).meta.title, 'Second');
  });

  test('a slow check of the binder file, whose title is changed meanwhile: the change stands', () async {
    final folder = Directory('${root.path}${sep}Work')..createSync();
    final binder = await nb.addBinder(folder.path);
    final path = '${folder.path}$sep$binderFileName';
    final read = reads.hold(path);
    final check = nb.checkBinderFile(path, force: true);
    await during(read, () async => expect(await nb.updateBinder(binder.path, title: 'Renamed'), isTrue));
    await check;
    expect(nb.binders.single.binder!.title, 'Renamed');
    expect(Binder.parse(File(path).readAsStringSync()).title, 'Renamed');
  });

  test('a slow look at a page that loses the file meanwhile: the entry with the last copy stays', () async {
    final k = await lastCopy();
    final without = fileOf(k.id).readAsStringSync();
    // The page has the file as the look begins, so the entry may go.
    fileOf(k.id).writeAsStringSync(k.entry.pageText);
    final read = reads.hold(fileOf(k.id).path);
    final gone = askToGo(k.entry);
    await during(read, () => nb.folderLocks.run(dir, () async => fileOf(k.id).writeAsStringSync(without)));
    expect(await gone, isFalse);
    expect((await nb.recoveryStoreForTest!.list()).entries.map((e) => e.gen), contains(k.entry.gen));
  });

  test('a slow read before a page gets its file back, the page saved meanwhile: tried again, not given up', () async {
    final k = await lastCopy();
    final page = fileOf(k.id).readAsStringSync();
    final read = reads.hold(fileOf(k.id).path, skip: 1);
    expect(await askToGo(k.entry), isFalse);
    await during(read, () => nb.folderLocks.run(dir, () async => fileOf(k.id).writeAsStringSync(page)));
    await settleNotebooks(notebooks: [nb]);
    expect(embeds(k.id), isFalse, reason: 'nothing is decided by the old answer');
    expect(await askToGo(k.entry), isFalse);
    await realIoUntil(() => fileOf(k.id).existsSync() && embeds(k.id), 'the page to embed it again');
  });

  test('a slow read of a page that is deleted, changed meanwhile: the changed file stays', () async {
    final id = await closedPage();
    final changed = writePage(saved(id).withMeta(saved(id).meta.withTitle('Changed')));
    final read = reads.hold(fileOf(id).path);
    final deleted = nb.delete(id).then<Object?>((_) => null, onError: (Object e) => e);
    await during(read, () => nb.folderLocks.run(dir, () async => fileOf(id).writeAsStringSync(changed)));
    expect(await deleted, isNull);
    expect(fileOf(id).readAsStringSync(), changed);
  });
}
