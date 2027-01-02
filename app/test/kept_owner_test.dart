// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two binders that were in one folder, each with a page of one id, left edits in
// recovery: what is asked, counted or let go for the one leaves the other's alone.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/settle_saves.dart';
import 'support/user_move.dart';

void main() {
  late Directory root;
  late String work, far, folder, page, text, loose;
  late Notebook nb;
  final other = Binder.create(title: 'Other', color: binderPalette[2]);
  Future<void> Function()? asking; // runs while a question is open

  Notebook make() => Notebook(
    PageStore(Directory('${root.path}/pages')..createSync()),
    buildModules(),
    saveDelay: const Duration(hours: 1),
    bindersFile: File('${root.path}/app/binders.json'),
    recoveryDirectory: Directory('${root.path}/recovery'),
    folderCheckInterval: Duration.zero,
  )..questioner = (q, title) async {
      await asking?.call();
      return true;
    };

  setUp(() async {
    root = Directory((await Directory.systemTemp.createTemp('noted_kept_owner')).resolveSymbolicLinksSync());
    work = '${root.path}/Work';
    far = '${root.path}/Far';
    asking = null;
    Directory(work).createSync();
    nb = make();
    await nb.load();
    loose = nb.currentId!;
    await nb.addBinder(work);
    folder = nb.binders.single.path;
    page = await nb.createPage(binderPath: folder);
    await nb.flush();
    await nb.open(loose);
    text = File('$work/$page.canvas').readAsStringSync();
  });
  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(root);
  });

  RecoveryStore store() => nb.recoveryStoreForTest!;
  NotedPage titled(String title, [BoxRecord? box]) {
    final was = readPage(text), p = was.withMeta(was.meta.withTitle(title));
    return box == null ? p : p.insertNode(box);
  }

  Future<RecoveryEntry> keep(String title, {int month = 1, RecoveryLanded? landed, String? at, BoxRecord? box, String? base}) =>
      store().write(folder: at ?? folder, page: titled(title, box), baseText: base ?? text, time: DateTime.utc(2026, month), freshSlot: true, landed: landed);
  List<File> files() => [for (final f in Directory('${root.path}/recovery').listSync().whereType<File>()) if (f.path.endsWith('.entry')) f];
  Map<String, Object?> read(File f) => jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  List<String> kept() => [for (final f in files()) readPage(read(f)['page'] as String).meta.title]..sort();

  Future<void> replay() async {
    await nb.recoverNowForTest();
    await replayEnded(nb);
    await nb.flush();
  }

  Future<void> restart() async {
    await nb.flush();
    nb.dispose();
    nb = make();
    await nb.load();
  }

  // The first binder goes to [far], and another one with a page of the same id is in its folder.
  Future<void> swap() async {
    await nb.removeBinder(folder);
    await userMove(Directory(work), far);
    Directory(work).createSync();
    File('$work/$binderFileName').writeAsStringSync(other.write());
    File('$work/$page.canvas').writeAsStringSync(text);
    await nb.addBinder(work);
  }

  for (final restarted in [false, true]) {
    test('both binders are removed, and a copy of the page is listed elsewhere: discarding the edits of the one leaves the other\'s${restarted ? ', also after a restart' : ''}', () async {
      await keep('Of Work');
      await swap();
      await keep('Of Other', month: 2);
      await nb.removeBinder(folder);
      if (restarted) await restart();
      final there = Directory('${root.path}/Third')..createSync();
      File('${there.path}/$page.canvas').writeAsStringSync(text);
      await nb.addStandaloneFolder(there.path);
      await replay();
      expect(kept(), ['Of Other', 'Of Work'], reason: 'set-up');
      final rows = [for (final u in nb.recoveryDamaged) if (nb.canOpenKept(u.path)) u.path];
      expect([for (final r in rows) nb.keptTitle(r)], unorderedEquals(['Of Work', 'Of Other']), reason: 'set-up: a row for each');
      await nb.openKept(rows.firstWhere((r) => nb.keptTitle(r) == 'Of Work'));
      final shown = nb.current!.page.meta.title;
      await nb.discardKept();
      expect(kept(), ['Of Other']);
      expect(shown, 'Of Work');
    });
  }

  test('edits that the user gives to the binder now in the folder while the question is open are not discarded as the first one\'s', () async {
    await keep('Of Work');
    final there = Directory('${root.path}/Third')..createSync();
    final copy = File('${there.path}/$page.canvas')..writeAsStringSync(text);
    await nb.addStandaloneFolder(there.path);
    await nb.openOtherVersion(nb.unreadable.firstWhere((u) => u.duplicateOf == page && samePath(u.path, copy.path)));
    await nb.open(loose);
    await replay();
    final row = nb.recoveryDamaged.firstWhere((u) => nb.canOpenKept(u.path));
    await nb.openKept(row.path);
    expect(nb.current!.page.meta.title, 'Of Work', reason: 'set-up');
    asking = () async {
      asking = null;
      File('$work/$binderFileName').writeAsStringSync(other.write());
      await nb.checkBinderFile('$work/$binderFileName');
      await nb.useThisBinder(folder);
    };
    await expectLater(nb.discardKept(), throwsA(isA<NotebookException>()));
    expect(read(files().single)['binder'], other.id, reason: 'set-up: they were given to it');
    expect(kept(), ['Of Work']);
  });
  test('the other binder\'s page whose own edit landed is editable, though the first one left an edit for it', () async {
    await keep('Of Work');
    await swap();
    await keep('Of Other', month: 2);
    final file = File('$work/$page.canvas')..writeAsStringSync('no page');
    await nb.open(page);
    expect((nb.current!.page.meta.title, nb.current!.readOnly), ('Of Other', true), reason: 'set-up: its own edit is shown');
    file.writeAsStringSync(text);
    await nb.checkFile(file.path);
    await replay();
    expect(readPage(file.readAsStringSync()).meta.title, 'Of Other', reason: 'set-up: it landed');
    expect(kept(), ['Of Work']);
    expect(nb.current!.readOnly, isFalse);
  });

  // An edit of the title that landed, whose entry could not be deleted yet.
  Future<void> landed(String at) async {
    final file = File('$at/$loose.canvas');
    final was = readPage(file.readAsStringSync()), out = was.withMeta(was.meta.withTitle('Landed'));
    await store().write(folder: at, page: out, baseText: writePage(was), time: DateTime.utc(2026, 3), freshSlot: true, landed: RecoveryLanded.settle(out: writePage(out), superseded: true));
    file.writeAsStringSync(writePage(out));
    await nb.checkFile(file.path);
  }

  for (final byHand in [false, true]) {
    test('a page goes ${byHand ? 'by hand' : 'by a move'} into a folder where the first binder left an edit for its id: its own landed edit keeps its mark, and isn\'t made again', () async {
      final at = nb.defaultFolderPath, was = File('$at/$loose.canvas').readAsStringSync();
      await nb.createPage();
      await nb.flush();
      await store().write(folder: folder, page: readPage(was).withMeta(readPage(was).meta.withTitle('Left')), baseText: was, time: DateTime.utc(2026), freshSlot: true);
      await swap();
      await landed(at);
      if (byHand) {
        await userMove(File('$at/$loose.canvas'), '$work/$loose.canvas');
        await nb.filesChanged({'$at/$loose.canvas', '$work/$loose.canvas'});
        await nb.checkFolders();
      } else {
        List<Object?>? marks;
        nb.syncHook = (point, _) async {
          if (point != 'move-rekeyed') return;
          marks = [for (final f in files()) if (read(f) case final m when m['binder'] == other.id) m['landed']];
        };
        await nb.moveToLocation(loose, binderPath: folder);
        nb.syncHook = null;
        expect(marks, [isNotNull], reason: 'the copy was first written as a new edit');
      }
      await replay();
      await replay();
      expect(nb.binderOfPage(loose), folder, reason: 'set-up');
      expect(readPage(File('$work/$loose.canvas').readAsStringSync()).meta.title, 'Landed');
      expect(kept(), ['Left'], reason: 'its own entry is settled');
    });
  }
  test('an unfinished newer entry doesn\'t take the place of the one that has a file\'s bytes because the first binder\'s has them too', () async {
    const codec = FileCodec();
    final bytes = utf8.encode('the bytes of the file'), hash = contentHash(bytes);
    final ref = AttachmentRef(name: 'a.txt', size: bytes.length, hash: hash, bytes: bytes);
    final whole = commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, FileData(ref: ref));
    final named = commitBox(whole, codec, FileData(ref: ref.inFolder(attachmentFileName(hash, 'txt'))));
    await keep('Of Work', box: whole);
    await swap();
    final own = await keep('Of Other', month: 2, box: whole);
    await nb.flush();
    nb.dispose();
    File('$work/$page.canvas').writeAsStringSync(writePage(titled('The page', named)));
    final first = files().singleWhere((f) => f.path != own.file.path);
    final newer = {...read(own.file), 'time': DateTime.utc(2026, 3).toIso8601String(), 'page': writePage(titled('Newer', named))};
    File('${first.path}.1-1.tmp').writeAsStringSync(jsonEncode(newer));
    nb = make();
    await nb.load();
    expect(readPage(File('$work/$page.canvas').readAsStringSync()).meta.title, 'Newer', reason: 'set-up: it landed');
    first.deleteSync(); // the first binder's goes, as it may at any time
    final held = [...files(), ...Directory(work).listSync(recursive: true).whereType<File>()].any((f) {
      final t = latin1.decode(f.readAsBytesSync());
      return t.contains(base64Encode(bytes)) || t == 'the bytes of the file';
    });
    expect(held, isTrue, reason: 'the bytes of the file are lost');
  });

  test('an unfinished save of the other binder\'s page is listed though the first one left the same edit', () async {
    final e = await keep('Of Work');
    await swap();
    await nb.refreshRecoveryIndexForTest();
    File('$work/$page.canvas.1700000000000000-0.tmp').writeAsStringSync(e.pageText);
    await restart();
    await nb.unfinishedIdleForTest;
    expect([for (final u in nb.unfinishedSaves) u.pageId], [page]);
  });

  test('an edit made over the text of the first binder\'s edit doesn\'t wait for that one', () async {
    final first = await keep('Of Work');
    await swap();
    await store().write(folder: folder, page: titled('Of Other'), baseText: first.pageText, time: DateTime.utc(2026, 2), freshSlot: true);
    await replay();
    expect(readPage(File('$work/$page.canvas').readAsStringSync()).meta.title, 'Of Other');
    expect(kept(), ['Of Work']);
  });

  test('an edit kept for a folder that is gone stays when only another binder\'s in the page\'s folder is the same', () async {
    final third = '${root.path}/Third';
    Directory(third).createSync();
    await keep('The same', at: third);
    await keep('The same');
    await swap();
    await restart();
    Directory(third).deleteSync();
    await replay();
    expect(kept(), ['The same', 'The same']);
  });

  test('the page of a folder whose binder file is damaged doesn\'t say that changes are kept when they are the first binder\'s', () async {
    await keep('Of Work');
    await swap();
    await nb.open(page);
    File('$work/$binderFileName').writeAsStringSync('damaged');
    await nb.checkBinderFile('$work/$binderFileName');
    await nb.afterHoldForTest(work);
    expect(nb.readOnlyReason, "This binder's file can't be read, so this page is read-only.");
  });

  test('the counts and the checks of a folder take the first binder\'s edits for no edits of its page', () async {
    expect(nb.binderHasUnsavedEdits(folder), isFalse, reason: 'set-up');
    await keep('Of Work');
    await nb.refreshRecoveryIndexForTest();
    expect((nb.heldPagesFor(folder), nb.binderHasUnsavedEdits(folder), nb.editWaits(folder, page)), (1, true, true), reason: 'set-up: its own count');
    await swap();
    expect((nb.heldPagesFor(folder), nb.binderHasUnsavedEdits(folder), nb.editWaits(folder, page)), (0, false, false));
  });

  group('edits of the first binder are on screen, and the other binder has a page of the same id:', () {
    // The edits, kept before the other binder came: as [change] makes them.
    Future<void> left([PageMeta Function(PageMeta m)? change]) async {
      final p = titled('Of Work');
      await store().write(folder: folder, page: p.withMeta(change?.call(p.meta) ?? p.meta), baseText: text, time: DateTime.utc(2026), freshSlot: true);
      await swap();
    }

    Future<void> show() async {
      await replay();
      await nb.openKept(nb.recoveryDamaged.firstWhere((u) => nb.canOpenKept(u.path)).path);
      expect((nb.current!.page.meta.title, nb.currentId == page), ('Of Work', false), reason: 'set-up');
    }

    test('the pages under that page keep their AI access, also after the edits are left', () async {
      await left();
      await nb.setBinderAiAccess(folder, AiAccess.open);
      await nb.setAiAccess(page, AiAccess.open);
      final under = await nb.createPage(parentId: page);
      await nb.open(loose);
      await nb.flush();
      expect(nb.aiAccessFor(under).value, AiAccess.open, reason: 'set-up');
      await show();
      expect(nb.aiAccessFor(under).value, AiAccess.open);
      await nb.open(loose);
      expect(nb.aiAccessFor(under).value, AiAccess.open);
    });

    test('a box type that is off on the page above the edits is off on them', () async {
      final above = PageMeta.create(id: newId(), title: 'Above', order: 5).withBoxType(aiBoxTypeId, false);
      await left((m) => m.withParent(above.id));
      File('$work/${above.id}.canvas').writeAsStringSync(writePage(NotedPage.create(above)));
      await nb.filesChanged({'$work/${above.id}.canvas'});
      await nb.checkFolders();
      expect(nb.disallowedBoxTypesFor(above.id), {aiBoxTypeId}, reason: 'set-up');
      expect(nb.disallowedBoxTypesFor(page), isEmpty, reason: 'set-up');
      await show();
      expect(nb.disallowedBoxTypesFor(nb.currentId!), {aiBoxTypeId});
      expect(nb.current!.disallowedTypes, contains(aiBoxTypeId));
    });

    test('the binder\'s choice of what AI may do counts for the edits', () async {
      await left((m) => m.withAiAccess(AiAccess.open));
      await nb.setBinderAiAccess(folder, AiAccess.guarded);
      await nb.flush();
      await show();
      expect(nb.aiAccessFor(nb.currentId!).value, AiAccess.guarded);
    });
  });
}
