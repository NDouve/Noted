// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A kept entry says which binder its edits are of (the optional `binder` key), so
// another binder in its folder doesn't get them after a restart either.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart' show RecoveryAiOrigin, RecoveryLanded;
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/user_move.dart';

void main() {
  late Directory root;
  late String work, far, page, text, id;
  late Notebook nb;
  late UserQuestion? no; // the question answered with Cancel
  late List<(UserQuestion, String)> asked;

  Notebook make() => Notebook(
    PageStore(Directory('${root.path}/pages')..createSync()),
    buildModules(),
    saveDelay: const Duration(hours: 1),
    bindersFile: File('${root.path}/app/binders.json'),
    recoveryDirectory: Directory('${root.path}/recovery'),
    folderCheckInterval: Duration.zero,
  )..questioner = (q, title) async {
      asked.add((q, title));
      return q != no;
    };

  setUp(() async {
    root = Directory((await Directory.systemTemp.createTemp('noted_entry_binder')).resolveSymbolicLinksSync());
    work = '${root.path}/Work';
    far = '${root.path}/Far';
    no = null;
    asked = [];
    Directory(work).createSync();
    nb = make();
    await nb.load();
    await nb.addBinder(work);
    id = nb.binders.single.binder!.id;
    page = await nb.createPage(binderPath: nb.binders.single.path);
    await nb.open(page);
    await nb.flush();
    text = File('$work/$page.canvas').readAsStringSync();
  });
  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(root);
  });

  Future<void> restart() async {
    await nb.flush();
    nb.dispose();
    nb = make();
    await nb.load();
  }

  Future<void> replay() async {
    await nb.recoverNowForTest();
    await replayEnded(nb);
    await nb.flush();
  }

  // Its binder goes to [far], and another one with a page of the same id is in the folder.
  Future<void> swap() async {
    await userMove(Directory(work), far);
    Directory(work).createSync();
    File('$work/$binderFileName').writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
    File('$work/$page.canvas').writeAsStringSync(text);
  }

  // A box that is kept and not saved, as [swap] came first.
  Future<String> keptBox() async {
    final box = nb.current!.createBoxAt(const Bounds(40, 40, 0, 0)).id;
    await swap();
    await nb.flush();
    return box;
  }

  // A box with a file, in the page or only named.
  BoxRecord fileBox({required bool embedded}) {
    const codec = FileCodec();
    final bytes = utf8.encode('the bytes of the file'), hash = contentHash(bytes);
    final ref = AttachmentRef(name: 'a.txt', size: bytes.length, hash: hash, bytes: embedded ? bytes : null);
    return commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, FileData(ref: embedded ? ref : ref.inFolder(attachmentFileName(hash, 'txt'))));
  }

  bool inFolder(String folder, String box) =>
      Directory(folder).listSync().whereType<File>().any((f) => f.path.endsWith('.canvas') && f.readAsStringSync().contains(box));
  List<File> entries() => [for (final f in Directory('${root.path}/recovery').listSync().whereType<File>()) if (f.path.endsWith('.entry')) f];
  Map<String, Object?> read(File f) => jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  bool isKept(String box) => entries().any((f) => (read(f)['page'] as String).contains(box));

  test('removed, then after a restart the other binder is opened: it gets nothing, and its own gets the box', () async {
    final box = await keptBox();
    await nb.removeBinder(nb.binders.single.path);
    await restart();
    await nb.addBinder(work);
    await replay();
    expect(inFolder(work, box), isFalse, reason: 'the other binder got the box');
    expect(isKept(box), isTrue);
    expect(nb.recoveryDamaged.single.reason, contains('the edits are for the binder Work'));
    // And after one more.
    await restart();
    await replay();
    expect(inFolder(work, box), isFalse, reason: 'the other binder got the box after the second restart');
    await nb.removeBinder(nb.binders.single.path);
    await nb.addBinder(far);
    await replay();
    expect(inFolder(far, box), isTrue, reason: 'the edits are not in their own binder');
    expect(isKept(box), isFalse);
  });

  test('removed, then after a restart its own binder is opened where it is now: it gets the box', () async {
    final box = await keptBox();
    await nb.removeBinder(nb.binders.single.path);
    await restart();
    await nb.addBinder(far);
    await replay();
    expect(inFolder(far, box), isTrue);
    expect(inFolder(work, box), isFalse);
    expect(isKept(box), isFalse);
  });

  test("the other binder's page, changed and kept in the same folder, takes nothing of it", () async {
    final box = await keptBox();
    await nb.removeBinder(nb.binders.single.path);
    await restart();
    await nb.addBinder(work);
    await nb.open(page);
    expect(writePage(nb.current!.page), isNot(contains(box)), reason: 'shown in the other binder');
    final own = nb.current!.createBoxAt(const Bounds(90, 90, 0, 0)).id;
    await nb.flush();
    await replay();
    expect(inFolder(work, own), isTrue);
    expect(inFolder(work, box), isFalse);
    expect(isKept(box), isTrue);
    // Nor when it is moved to another place.
    await nb.moveToLocation(page);
    await nb.flush();
    await replay();
    expect(inFolder(nb.defaultFolderPath, own), isTrue, reason: 'set-up');
    expect(inFolder(nb.defaultFolderPath, box), isFalse, reason: 'moved with the page');
    expect(isKept(box), isTrue);
  });

  test('Use this binder gives it what was kept, also when that is saved only after a restart', () async {
    final box = await keptBox();
    final file = File('$work/$page.canvas');
    file.writeAsStringSync('no page'); // not complete yet
    await nb.checkBinderFile('$work/$binderFileName');
    await nb.afterHoldForTest(work);
    expect(nb.binders.single.hold, BinderHold.otherBinder, reason: 'set-up');
    await nb.useThisBinder(nb.binders.single.path);
    await nb.flush();
    expect(isKept(box), isTrue, reason: 'set-up');
    await restart();
    file.writeAsStringSync(text);
    await nb.filesChanged({file.path});
    await nb.checkFolders();
    await recoverUntil(nb, () => inFolder(work, box), 'the box to be saved there');
  });

  test('an entry without the key is used as before', () async {
    final box = await keptBox();
    await nb.removeBinder(nb.binders.single.path);
    nb.dispose();
    for (final f in entries()) {
      f.writeAsStringSync(jsonEncode(read(f)..remove('binder')));
    }
    nb = make();
    await nb.load();
    await nb.addBinder(work);
    await replay();
    expect(inFolder(work, box), isTrue);
    expect(isKept(box), isFalse);
  });

  // Also true of a build that doesn't know the key: it ignores it and keeps it.
  for (final value in ['its', 7]) {
    test('an entry with the key ($value) and one from a later build is read, and a mark keeps both', () async {
      await nb.removeBinder(nb.binders.single.path);
      final e = await nb.recoveryStoreForTest!.write(folder: work, page: readPage(text).withMeta(readPage(text).meta.withTitle('Kept')), baseText: text, time: DateTime.utc(2026));
      final extra = {'binder': value == 'its' ? id : value, 'later': {'x': 1}};
      e.file.writeAsStringSync(jsonEncode({...read(e.file), ...extra}));
      nb.dispose();
      nb = make();
      await nb.load();
      final store = nb.recoveryStoreForTest!;
      final listed = (await store.list()).entries.single;
      await store.writeLandedMark(listed, const RecoveryLanded.settle(out: 'x', superseded: true));
      expect(read(e.file), containsPair('landed', anything));
      await store.writeLandedMark(listed, null);
      expect({for (final k in extra.keys) k: read(e.file)[k]}, extra);
      await nb.addBinder(work);
      await replay();
      expect(readPage(File('$work/$page.canvas').readAsStringSync()).meta.title, 'Kept');
      expect(entries(), isEmpty);
    });
  }

  test('only edits of a binder have the key', () async {
    await keptBox();
    expect([for (final f in entries()) read(f)['binder']], [id]);
    final loose = await nb.createPage();
    await nb.flush();
    final folder = nb.defaultFolderPath, was = File('$folder/$loose.canvas').readAsStringSync();
    await nb.recoveryStoreForTest!.write(folder: folder, page: readPage(was), baseText: was, time: DateTime.utc(2026));
    expect(entries().map(read).singleWhere((e) => e['pageId'] == loose), isNot(contains('binder')));
  });

  test('an entry whose file holds the same edits of another binder by then is neither marked nor deleted', () async {
    await keptBox();
    final store = nb.recoveryStoreForTest!, e = (await store.list()).entries.single;
    final theirs = jsonEncode({...read(e.file), 'binder': 'another'});
    e.file.writeAsStringSync(theirs);
    await store.writeLandedMark(e, const RecoveryLanded.settle(out: 'x', superseded: true));
    expect(e.file.readAsStringSync(), theirs);
    await store.delete(e);
    expect(e.file.existsSync(), isTrue);
    expect(e.file.readAsStringSync(), theirs);
  });

  // Another binder whose folder was [name], taken out of the list in this session.
  // [kept]: an edit that is kept for its page of the same id.
  Future<void> removedFrom(String name, {NotedPage? kept}) async {
    final d = Directory('${root.path}/$name')..createSync();
    await nb.addBinder(d.path);
    if (kept != null) await nb.recoveryStoreForTest!.write(folder: nb.binders.last.path, page: kept, baseText: text, time: DateTime.utc(2025));
    await nb.removeBinder(nb.binders.singleWhere((b) => nb.binderIdForTest(b.path) != id).path);
    await userMove(d, '${root.path}/gone');
  }

  for (final named in [true, false]) {
    test('kept edits${named ? '' : ' whose file names no binder'} go with their binder to a folder that a removed one had: they stay its own', () async {
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
      final was = readPage(text);
      final e = await nb.recoveryStoreForTest!.write(folder: nb.binders.single.path, page: was.withMeta(was.meta.withTitle('Kept')), baseText: text, time: DateTime.utc(2026));
      if (!named) {
        nb.dispose();
        e.file.writeAsStringSync(jsonEncode(read(e.file)..remove('binder')));
        nb = make();
        // Its page can't be read, so the edits wait.
        File('$work/$page.canvas').writeAsStringSync('no page');
        await nb.load();
        File('$work/$page.canvas').writeAsStringSync(text);
      }
      await removedFrom('Beside');
      final names = <Object?>[];
      nb.binderHook = (point, _) async {
        if (point == 'find-kept-carried') names.addAll([for (final f in entries()) if ((read(f)['folder'] as String).endsWith('Beside')) read(f)['binder']]);
      };
      await userMove(Directory(work), '${root.path}/Beside');
      await nb.checkFolders();
      nb.binderHook = null;
      expect(names, [id], reason: 'the copy for the new folder');
      await replay();
      expect(readPage(File('${root.path}/Beside/$page.canvas').readAsStringSync()).meta.title, 'Kept');
      expect(entries(), isEmpty);
    });
  }

  test('the folder a binder is in now has the same edit, kept for a removed one that had the folder: that stays', () async {
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
    final was = readPage(text), kept = was.withMeta(was.meta.withTitle('Kept'));
    await nb.recoveryStoreForTest!.write(folder: nb.binders.single.path, page: kept, baseText: text, time: DateTime.utc(2026));
    await removedFrom('Beside', kept: kept);
    final theirs = entries().singleWhere((f) => read(f)['binder'] != id), left = theirs.readAsStringSync();
    await userMove(Directory(work), '${root.path}/Beside');
    await nb.checkFolders();
    await replay();
    expect(theirs.existsSync(), isTrue);
    expect(theirs.readAsStringSync(), left);
  });

  test('the folder a binder is in now has the same edit, kept for a removed one in a file that names no binder: that stays', () async {
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
    final was = readPage(text), kept = was.withMeta(was.meta.withTitle('Kept')), store = nb.recoveryStoreForTest!;
    await store.write(folder: nb.binders.single.path, page: kept, baseText: text, time: DateTime.utc(2026));
    await removedFrom('Beside');
    final theirs = await store.write(folder: '${root.path}/Beside', page: kept, baseText: text, time: DateTime.utc(2025));
    final left = jsonEncode(read(theirs.file)..remove('binder'));
    theirs.file.writeAsStringSync(left); // as an earlier Noted left it
    await store.list();
    await userMove(Directory(work), '${root.path}/Beside');
    await nb.checkFolders();
    await replay();
    expect(theirs.file.existsSync(), isTrue);
    expect(theirs.file.readAsStringSync(), left);
  });

  for (final restarted in [false, true]) {
    test("two files of one key, and the binder's own edit lands while its file can't be deleted: the other one's stays as it was${restarted ? ', also over a restart' : ''}", () async {
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
      final was = readPage(text), edit = was.withMeta(was.meta.withTitle('Own')), folder = nb.binders.single.path, store = nb.recoveryStoreForTest!;
      final theirs = await store.write(folder: folder, page: edit, baseText: text, time: DateTime.utc(2026));
      final left = theirs.file.readAsStringSync();
      await nb.removeBinder(folder);
      await swap();
      await nb.addBinder(work);
      final own = await store.write(folder: folder, page: edit, baseText: text, time: DateTime.utc(2026), freshSlot: true);
      expect(own.file.path, isNot(theirs.file.path), reason: 'set-up');
      store.hook = (point) async {
        if (point == 'delete') throw const FileSystemException('busy');
      };
      await replay();
      store.hook = null;
      expect(readPage(File('$work/$page.canvas').readAsStringSync()).meta.title, 'Own', reason: 'set-up');
      expect(theirs.file.readAsStringSync(), left, reason: "the mark is in the other binder's file");
      expect(read(own.file)['landed'], isNotNull, reason: 'its own file says that it landed');
      if (restarted) await restart();
      for (var i = 0; i < 3; i++) {
        await replay();
        expect(theirs.file.existsSync(), isTrue, reason: 'gone after pass ${i + 1}');
        expect(theirs.file.readAsStringSync(), left);
      }
      expect(own.file.existsSync(), isFalse);
      // And its own binder gets the edit where it is now.
      await nb.removeBinder(nb.binders.single.path);
      await nb.addBinder(far);
      await replay();
      expect(readPage(File('$far/$page.canvas').readAsStringSync()).meta.title, 'Own');
      expect(entries(), isEmpty);
    });
  }

  for (final both in [false, true]) {
    test('kept edits follow their binder, when that is removed, to a folder that a removed one had${both ? ' and left edits of a page with the same id' : ''}: they stay its own', () async {
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
      final was = readPage(text), job = '${root.path}/app/binders/Job';
      final theirs = createBox(buildModules().codecs.codecFor('noted.note')!, const Bounds(5, 5, 200, 40));
      await nb.recoveryStoreForTest!.write(folder: nb.binders.single.path, page: was.withMeta(was.meta.withTitle('Kept')), baseText: text, time: DateTime.utc(2026));
      Directory('${root.path}/app/binders').createSync();
      await removedFrom('app/binders/Job', kept: both ? was.insertNode(theirs) : null);
      await userMove(Directory(work), job);
      await nb.checkFolders();
      await nb.discoverBinders();
      expect(nb.binderMovedTo(nb.binders.single.path), hasLength(1), reason: 'set-up');
      await nb.removeBinder(nb.binders.single.path);
      final mine = [for (final f in entries()) if (!(read(f)['page'] as String).contains(theirs.id)) (read(f)['binder'], (read(f)['folder'] as String).endsWith('Job'))];
      expect(mine, [(id, true)]);
      await nb.addBinder(job);
      await replay();
      expect(readPage(File('$job/$page.canvas').readAsStringSync()).meta.title, 'Kept');
      expect(inFolder(job, theirs.id), isFalse, reason: "the other binder's edit");
      expect(entries(), hasLength(both ? 1 : 0));
    });
  }

  for (final moves in [false, true]) {
    test("edits whose file names no binder, left in the folder by a removed one: ${moves ? 'a page with the same id moved there' : 'an edit of the other one that is kept for its closed page'} goes beside them", () async {
      final loose = await nb.createPage();
      await nb.flush();
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null && p.id != loose).id);
      final at = nb.defaultFolderPath, was = readPage(File('$at/$loose.canvas').readAsStringSync());
      NotedPage titled(String t) => was.withMeta(was.meta.withTitle(t));
      final store = nb.recoveryStoreForTest!;
      final e = await store.write(folder: nb.binders.single.path, page: titled('Theirs'), baseText: writePage(was), time: DateTime.utc(2026));
      e.file.writeAsStringSync(jsonEncode(read(e.file)..remove('binder')));
      await nb.refreshRecoveryIndexForTest();
      await nb.removeBinder(nb.binders.single.path);
      await swap();
      await nb.addBinder(work);
      final folder = nb.binders.single.path;
      if (moves) {
        await store.write(folder: at, page: titled('Own'), baseText: writePage(was), time: DateTime.utc(2026, 2));
        expect(await nb.moveToLocation(loose, binderPath: folder), isTrue);
        await replay();
        expect(readPage(File('$work/$loose.canvas').readAsStringSync()).meta.title, 'Own');
      } else {
        expect((await nb.keepClosedForTest(titled('Own'), was, folder)).safe, isTrue);
        expect([for (final f in entries()) readPage(read(f)['page'] as String).meta.title], unorderedEquals(['Theirs', 'Own']));
      }
      expect(readPage(read(e.file)['page'] as String).meta.title, 'Theirs');
    });
  }

  // A kept copy of a version that embeds a file. The page of its own binder needs the file.
  for (final when in ['and is opened', 'and is not opened yet', 'while the first is still listed']) {
    for (final refers in [false, true]) {
      test('another binder comes into the folder $when, its page ${refers ? 'naming the file too' : 'without the file'}: a copy kept for its file stays, and that page gets nothing of it', () async {
        final was = readPage(text), folder = nb.binders.single.path, file = fileBox(embedded: true);
        await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
        final named = writePage(was.insertNode(fileBox(embedded: false).withId(file.id))), copy = was.insertNode(file);
        await swap();
        File('$far/$page.canvas').writeAsStringSync(named);
        final there = File('$work/$page.canvas')..writeAsStringSync(refers ? named : text);
        await nb.recoveryStoreForTest!.write(folder: folder, page: copy, baseText: writePage(copy), time: DateTime.utc(2026), freshSlot: true, landed: RecoveryLanded.settle(out: writePage(copy), superseded: true));
        if (when != 'while the first is still listed') await nb.removeBinder(folder);
        if (when == 'and is opened') await nb.addBinder(work);
        final before = there.readAsStringSync();
        for (var i = 0; i < 2; i++) {
          await replay();
        }
        expect([for (final f in entries()) (read(f)['binder'], read(f)['page'])], [(id, writePage(copy))]);
        expect(there.readAsStringSync(), before);
      });
    }
  }

  for (final refers in [false, true]) {
    test('edits that landed, the last to hold a file, are of a binder whose folder holds another one now, its page ${refers ? 'naming the file too' : 'without the file'}: a copy for the file stays, of the first alone', () async {
      final was = readPage(text), folder = nb.binders.single.path, file = fileBox(embedded: true);
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
      final named = writePage(was.insertNode(fileBox(embedded: false).withId(file.id)));
      await swap();
      File('$far/$page.canvas').writeAsStringSync(named);
      final there = File('$work/$page.canvas')..writeAsStringSync(refers ? named : text);
      final e = await nb.recoveryStoreForTest!.write(folder: folder, page: was.insertNode(file), baseText: text, time: DateTime.utc(2026));
      // The same copy of a third binder, which was there too.
      const third = 'cccccccccccccccc';
      final copy = writePage(e.page);
      await nb.recoveryStoreForTest!.transaction((tx) => tx.write(folder: folder, page: e.page, baseText: copy, time: DateTime.utc(2026, 2), freshSlot: true, binder: third, landed: RecoveryLanded.settle(out: copy, superseded: true)));
      await nb.removeBinder(folder);
      nb.recoveryStoreForTest!.markLanded(e.name);
      await nb.addBinder(work);
      await replay();
      await restart();
      await replay();
      expect([for (final f in entries()) (read(f)['binder'], read(f)['page'] == copy, read(f)['base'] == copy)], unorderedEquals([(id, true, true), (third, true, true)]));
      expect(there.readAsStringSync(), refers ? named : text);
    });
  }

  test('a kept copy does not go because edits of another binder, whose file names none, hold its file', () async {
    final was = readPage(text), folder = nb.binders.single.path, store = nb.recoveryStoreForTest!, file = fileBox(embedded: true);
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
    final named = writePage(was.insertNode(fileBox(embedded: false).withId(file.id))), copy = was.insertNode(file);
    final theirs = await store.write(folder: folder, page: copy, baseText: text, time: DateTime.utc(2026));
    theirs.file.writeAsStringSync(jsonEncode(read(theirs.file)..remove('binder')));
    await nb.refreshRecoveryIndexForTest();
    await nb.removeBinder(folder);
    await swap();
    File('$work/$page.canvas').writeAsStringSync(named);
    await nb.addBinder(work);
    await store.write(folder: folder, page: copy, baseText: writePage(copy), time: DateTime.utc(2026, 2), freshSlot: true, landed: RecoveryLanded.settle(out: writePage(copy), superseded: true));
    final coded = base64Encode(utf8.encode('the bytes of the file'));
    bool has() => File('$work/$page.canvas').readAsStringSync().contains(coded) || entries().any((f) => read(f)['binder'] != null && (read(f)['page'] as String).contains(coded));
    expect(has(), isTrue, reason: 'set-up');
    for (var i = 0; i < 3; i++) {
      await replay();
      expect(has(), isTrue);
    }
    expect(theirs.file.existsSync(), isTrue);
  });

  test('a save over the last copy of a file keeps its own, also when a copy of another binder holds it', () async {
    final folder = nb.binders.single.path, file = fileBox(embedded: true), store = nb.recoveryStoreForTest!;
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
    final full = readPage(text).insertNode(file);
    File('$work/$page.canvas').writeAsStringSync(writePage(full));
    await store.transaction((tx) => tx.write(folder: folder, page: full, baseText: writePage(full), time: DateTime.utc(2026), freshSlot: true, binder: 'cccccccccccccccc', landed: RecoveryLanded.settle(out: writePage(full), superseded: true)));
    await nb.open(page);
    // A file box that names the file, and can't be read: the file can't be put back in it.
    final ref = (file.data!.decode()! as Map)['file'] as Map;
    final damaged = commitBox(nb.current!.page.node(file.id)! as BoxRecord, const FileCodec(), null).withContent(
      data: RawJson.encode({'file': {...ref, 'file': '${ref['hash']}.txt', 'data': 'no file'}}),
      dataVersion: 1,
      snapshotText: file.snapshotText,
      newRev: newId(),
    );
    expect(nb.current!.putBoxRecord(damaged), isTrue, reason: 'set-up');
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await nb.flush();
    expect(File('$work/$page.canvas').readAsStringSync(), isNot(contains(base64Encode(utf8.encode('the bytes of the file')))), reason: 'set-up');
    expect([for (final f in entries()) read(f)['binder']], unorderedEquals([id, 'cccccccccccccccc']));
  });

  test('a copy that may go stays when another binder came into the folder before it went', () async {
    final folder = nb.binders.single.path, copy = writePage(readPage(text).insertNode(fileBox(embedded: true))), store = nb.recoveryStoreForTest!;
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
    late bool Function() may;
    await store.transaction((tx) async => may = await store.mayGo!((folder: folder, pageId: page, page: copy, base: copy, binder: id), null, () => const [], tx.looks));
    expect(may(), isTrue, reason: 'set-up: its page does not refer to the file');
    await nb.removeBinder(folder);
    await swap();
    await nb.addBinder(work);
    expect(may(), isFalse);
  });

  for (final opened in [false, true]) {
    test('kept edits with a file follow their binder out of a folder that holds another one now${opened ? ', which is opened too' : ''}: nothing of them stays there', () async {
      final folder = nb.binders.single.path, file = fileBox(embedded: true), loose = await nb.createPage();
      await nb.flush();
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null && p.id != loose).id);
      await swap();
      File('$work/$page.canvas').deleteSync();
      await nb.recoveryStoreForTest!.write(folder: folder, page: readPage(text).insertNode(file), baseText: text, time: DateTime.utc(2026));
      await nb.removeBinder(folder);
      if (opened) await nb.addBinder(work);
      await nb.addBinder(far);
      await replay();
      expect(File('$far/$page.canvas').readAsStringSync(), contains(base64Encode(utf8.encode('the bytes of the file'))));
      expect(entries(), isEmpty);
    });
  }

  test('edits whose page is moved by hand into a folder where another binder left the same edits: both are kept or saved', () async {
    final loose = await nb.createPage();
    await nb.flush();
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null && p.id != loose).id);
    final at = nb.defaultFolderPath, folder = nb.binders.single.path, store = nb.recoveryStoreForTest!;
    final was = readPage(File('$at/$loose.canvas').readAsStringSync()), edit = was.withMeta(was.meta.withTitle('Own'));
    final theirs = await store.write(folder: folder, page: edit, baseText: writePage(was), time: DateTime.utc(2026));
    await nb.removeBinder(folder);
    await swap();
    await nb.addBinder(work);
    await userMove(File('$at/$loose.canvas'), '$work/$loose.canvas');
    await nb.filesChanged({'$at/$loose.canvas', '$work/$loose.canvas'});
    await nb.checkFolders();
    expect(nb.binderOfPage(loose), folder, reason: 'set-up');
    await store.write(folder: at, page: edit, baseText: writePage(was), time: DateTime.utc(2026, 2));
    await replay();
    expect(readPage(File('$work/$loose.canvas').readAsStringSync()).meta.title, 'Own');
    expect([for (final f in entries()) f.path], [theirs.file.path]);
  });

  test('edits whose page is moved by hand to where its binder and another one have a file of one key: they stay when the own one goes away before their delete', () async {
    final loose = await nb.createPage();
    await nb.flush();
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null && p.id != loose).id);
    final at = nb.defaultFolderPath, folder = nb.binders.single.path, store = nb.recoveryStoreForTest!;
    final was = readPage(File('$at/$loose.canvas').readAsStringSync()), edit = was.withMeta(was.meta.withTitle('Own'));
    final theirs = await store.write(folder: folder, page: edit, baseText: writePage(was), time: DateTime.utc(2026, 2));
    await nb.removeBinder(folder);
    await swap();
    await nb.addBinder(work);
    await userMove(File('$at/$loose.canvas'), '$work/$loose.canvas');
    await nb.filesChanged({'$at/$loose.canvas', '$work/$loose.canvas'});
    await nb.checkFolders();
    final own = await store.write(folder: folder, page: edit, baseText: writePage(was), time: DateTime.utc(2026, 2), freshSlot: true);
    expect((own.gen, own.file.path == theirs.file.path), (theirs.gen, false), reason: 'set-up');
    final old = await store.write(folder: at, page: edit, baseText: writePage(was), time: DateTime.utc(2026)), there = File('$work/$loose.canvas');
    final text = there.readAsStringSync();
    store.hook = (point) async {
      if (point != 'delete' || !own.file.existsSync()) return;
      own.file.deleteSync(); // another program
      there.writeAsStringSync('no page'); // nor can the edits land
    };
    await replay();
    store.hook = null;
    expect(own.file.existsSync(), isFalse, reason: 'set-up');
    expect([for (final f in entries()) f.path], unorderedEquals([theirs.file.path, old.file.path]));
    there.writeAsStringSync(text);
    await replay();
    expect(readPage(there.readAsStringSync()).meta.title, 'Own');
    expect([for (final f in entries()) f.path], [theirs.file.path]);
  });

  test('edits kept for a folder that is gone do not go because another binder keeps the same for its page with the same id', () async {
    final was = readPage(text), edit = was.withMeta(was.meta.withTitle('Own')), store = nb.recoveryStoreForTest!;
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
    final mine = await store.write(folder: nb.binders.single.path, page: edit, baseText: text, time: DateTime.utc(2026));
    await nb.removeBinder(nb.binders.single.path);
    await userMove(Directory(work), far);
    final other = Directory('${root.path}/Other')..createSync();
    File('${other.path}/$page.canvas').writeAsStringSync(text);
    await nb.addBinder(other.path);
    expect(nb.binderOfPage(page), nb.binders.single.path, reason: 'set-up');
    await store.write(folder: nb.binders.single.path, page: edit, baseText: text, time: DateTime.utc(2026, 2));
    await replay();
    expect(mine.file.existsSync(), isTrue);
    await nb.removeBinder(nb.binders.single.path); // two folders never both list the page
    await nb.addBinder(far);
    await replay();
    expect(readPage(File('$far/$page.canvas').readAsStringSync()).meta.title, 'Own');
  });

  for (final own in [false, true]) {
    test("deleting a page neither names nor deletes what a removed binder left in the folder for its page with the same id${own ? ', and deletes its own' : ''}", () async {
      final was = readPage(text), store = nb.recoveryStoreForTest!, folder = nb.binders.single.path;
      NotedPage titled(String t) => was.withMeta(was.meta.withTitle(t));
      const ai = RecoveryAiOrigin(code: 'c1', hash: 'h1', box: 'b1', mode: 'replace');
      final edit = titled('Edit'), copy = titled('Copy').insertNode(fileBox(embedded: true));
      final left = [
        await store.write(folder: folder, page: edit, baseText: text, time: DateTime.utc(2026)),
        await store.write(folder: folder, page: copy, baseText: writePage(copy), time: DateTime.utc(2026, 2), freshSlot: true, landed: RecoveryLanded.settle(out: writePage(copy), superseded: true)),
        for (final t in ['Held', 'Damaged']) await store.write(folder: folder, page: titled(t), baseText: text, time: DateTime.utc(2026, 3), freshSlot: true, ai: ai),
      ];
      left.last.file.writeAsStringSync(jsonEncode({...read(left.last.file), 'ai': 'unreadable'}));
      await nb.refreshRecoveryIndexForTest();
      await nb.removeBinder(folder);
      await swap();
      await nb.addBinder(work);
      expect(nb.heldAiWrites, hasLength(2));
      if (own) await store.write(folder: folder, page: titled('Own'), baseText: text, time: DateTime.utc(2026, 4), freshSlot: true);
      asked.clear();
      await nb.delete(page);
      expect(File('$work/$page.canvas').existsSync(), isFalse);
      expect([for (final (q, _) in asked) q], own ? [UserQuestion.deleteKept] : isEmpty);
      expect([for (final f in entries()) readPage(read(f)['page'] as String).meta.title], unorderedEquals(['Edit', 'Copy', 'Held', 'Damaged']));
    });
  }

  for (final declined in [true, false]) {
    test('a binder with a kept title and kept edits, ${declined ? 'its removal declined: it has both' : 'removed: the title is gone, the edits wait for it alone'}', () async {
      final box = await keptBox();
      // The folder goes, so a title typed now waits.
      await userMove(Directory(work), '${root.path}/other');
      await nb.checkFolders();
      await nb.afterHoldForTest(work);
      expect(nb.holdTitle(page, 'Typed', nb.pageTitleOf(page) ?? ''), isTrue, reason: 'set-up');
      await nb.flush();
      final titles = (jsonDecode(File('${root.path}/app/binders.json').readAsStringSync()) as Map)['heldTitles'] as List;
      // Both name the same binder.
      expect([(titles.single as Map)['binder'], for (final f in entries()) read(f)['binder']], [id, id]);
      if (declined) no = UserQuestion.removeWithHeldTitles;
      asked.clear();
      final removal = nb.removeBinder(nb.binders.single.path);
      declined ? await expectLater(removal, throwsA(isA<LeaveCancelled>())) : await removal;
      expect(asked, contains((UserQuestion.removeWithHeldTitles, '"Typed"')));
      no = null;
      await restart();
      expect(isKept(box), isTrue);
      if (declined) {
        expect(nb.heldTitleOf(page) ?? nb.titlesWaitFor(nb.binders.single.path), anyOf('Typed', {page}));
        await nb.discoveryIdle;
        await userMove(Directory(far), work);
        await nb.checkFolders();
        await recoverUntil(nb, () => inFolder(work, box), 'the box to be saved there');
        await nb.checkFolders();
        await nb.flush();
        expect(readPage(File('$work/$page.canvas').readAsStringSync()).meta.title, 'Typed');
        return;
      }
      await userMove(Directory('${root.path}/other'), work);
      await nb.addBinder(work);
      await replay();
      expect(inFolder(work, box), isFalse, reason: 'the other binder got the box');
      await nb.removeBinder(nb.binders.single.path);
      await nb.addBinder(far);
      await replay();
      expect(inFolder(far, box), isTrue);
      for (final d in [work, far]) {
        expect(readPage(File('$d/$page.canvas').readAsStringSync()).meta.title, readPage(text).meta.title);
      }
      expect(File('${root.path}/app/binders.json').readAsStringSync(), isNot(contains('"Typed"')));
    });
  }

  test('what is counted and listed for a folder that is away is of the binder listed there alone', () async {
    final box = await keptBox();
    await nb.removeBinder(nb.binders.single.path);
    await restart();
    await nb.addBinder(work);
    final path = nb.binders.single.path;
    await nb.open(page);
    final own = nb.current!.createBoxAt(const Bounds(90, 90, 0, 0)).id;
    await userMove(Directory(work), '${root.path}/other');
    await nb.checkFolders();
    await nb.flush();
    expect(isKept(own), isTrue, reason: 'set-up');
    expect((nb.heldPagesFor(path), nb.keptPagesIn(path).length), (1, 1));
    final shown = writePage(nb.keptPageText(path, page)!);
    expect(shown, contains(own));
    expect(shown, isNot(contains(box)));
    expect(isKept(box), isTrue);
  });

  for (final own in [false, true]) {
    for (final known in [false, true]) {
      test("the question before the other binder is removed says what its folder keeps for ${known ? 'Work' : 'a binder not known'}${own ? ', beside its own' : ''}, and removing keeps it", () async {
        final box = await keptBox();
        await nb.removeBinder(nb.binders.single.path);
        // What a binder that left the list was called is known until Noted closes.
        if (!known) await restart();
        await nb.addBinder(work);
        final path = nb.binders.single.path;
        if (own) {
          await nb.open(page);
          nb.current!.createBoxAt(const Bounds(90, 90, 0, 0));
        }
        await userMove(Directory(work), '${root.path}/other');
        if (known || own) {
          await nb.checkFolders();
          await nb.flush();
        }
        if (!known) await restart();
        final kept = entries().length;
        expect((nb.heldPagesFor(path), kept), (own ? 1 : 0, own ? 2 : 1));
        asked.clear();
        final what =
            '${own ? '1 page has unsaved changes kept for this folder. They stay kept and are saved if you open this binder again.\n\n' : ''}'
            'Changes to 1 page of ${known ? '"Work"' : 'another binder'} stay kept.';
        no = UserQuestion.values.byName('removeWithOthersKept');
        await expectLater(nb.removeBinder(path), throwsA(isA<LeaveCancelled>()));
        expect([for (final (q, t) in asked) (q.name, t)], [('removeWithOthersKept', what)]);
        expect(nb.binders, hasLength(1));
        no = null;
        await nb.removeBinder(path);
        await restart();
        await replay();
        expect(isKept(box), isTrue);
        expect(entries(), hasLength(kept));
      });
    }
  }

  test("a page kept for another binder is not shown by what the listed binder allows, and one of the same name isn't named", () async {
    await keptBox();
    await nb.removeBinder(nb.binders.single.path);
    final file = File('$work/$binderFileName');
    file.writeAsStringSync(Binder.parse(file.readAsStringSync()).withTitle('Work').withBoxType('noted.ai', false).write());
    await nb.addBinder(work);
    final path = nb.binders.single.path;
    final other = nb.keptForOthersIn(path).single;
    expect((other.binderId, other.line), (id, 'Changes to 1 page of another binder are kept'));
    final shown = nb.keptPageText(path, page, of: id)!;
    expect(nb.keptOffTypes(path, shown), contains('noted.ai'), reason: 'set-up');
    expect(nb.keptOffTypes(path, shown, of: id), isNot(contains('noted.ai')));
  });

  // The page of a copy of the folder holds the text that the first binder's entry waits
  // to see in its own page; a save there is not one of that page.
  for (final (what, other) in [('a save', false), ('another device\'s change', true)]) {
    test('$what of the page in a copy of a removed binder\'s folder: what is known of the first one\'s kept edits stays', () async {
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
      final store = nb.recoveryStoreForTest!, was = readPage(text), copy = '${root.path}/Copy';
      await nb.removeBinder(nb.binders.single.path);
      final e = await store.write(folder: work, page: was.withMeta(was.meta.withTitle('Undone')), baseText: text, time: DateTime.utc(2026), landed: RecoveryLanded.settle(out: text, superseded: true));
      await nb.refreshRecoveryIndexForTest();
      expect(nb.supersededCountForTest, 1, reason: 'set-up');
      final left = e.file.readAsStringSync();
      Directory(copy).createSync();
      for (final f in Directory(work).listSync().whereType<File>()) {
        f.copySync('$copy/${f.uri.pathSegments.last}');
      }
      if (other) File('$copy/$page.canvas').writeAsStringSync(writePage(was.withMeta(was.meta.withTitle('Elsewhere'))));
      await nb.addBinder(copy);
      await nb.open(page);
      expect(nb.binderOfPage(page), nb.binders.single.path, reason: 'set-up');
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await nb.flush();
      await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
      expect(File('$copy/$page.canvas').readAsStringSync(), isNot(text), reason: 'set-up');
      expect(e.file.readAsStringSync(), left, reason: "the mark of the first binder's entry changed");
      await nb.removeBinder(nb.binders.single.path);
      await nb.addBinder(work);
      await replay();
      expect(File('$work/$page.canvas').readAsStringSync(), text, reason: 'an edit that was undone came back');
      expect(entries(), isEmpty);
    });
  }
}
