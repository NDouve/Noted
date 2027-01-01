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
import 'package:noted/src/recovery_store.dart' show RecoveryLanded;
import 'package:noted/src/save_trouble.dart';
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

  for (final both in [false, true]) { test('kept edits follow their binder, when that is removed, to a folder that a removed one had${both ? ' and left edits of a page with the same id' : ''}: they stay its own', () async {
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
  }); }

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
            '${own ? '1 page has unsaved changes kept for this folder. They stay kept and are saved if you open this binder again. ' : ''}'
            'Changes to 1 page of ${known ? 'Work' : 'another binder'} stay kept.';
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
}
