// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Another binder is put in a binder's folder while Noted hasn't looked: unsaved
// and kept edits never go into it, whatever writes them.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/settle_saves.dart';
import 'support/notebook_folder.dart';
import 'support/user_move.dart';

void main() {
  late Directory root;
  late String work, far, page;
  late Notebook nb;
  String? picked;

  setUp(() async {
    root = Directory((await Directory.systemTemp.createTemp('noted_swapped')).resolveSymbolicLinksSync());
    work = '${root.path}/Work';
    far = '${root.path}/Far';
    picked = null;
    Directory(work).createSync();
    nb = Notebook(
      PageStore(await Directory('${root.path}/pages').create()),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: Directory('${root.path}/recovery'),
      folderCheckInterval: Duration.zero,
      pickFolder: () async => picked,
    );
    nb.questioner = (q, title) async => true;
    await nb.load();
    await nb.addBinder(work);
    page = await nb.createPage(binderPath: nb.binders.single.path);
    await nb.open(page);
    await nb.flush();
  });
  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(root);
  });

  // A box that is not saved yet; then another binder, with a page of the same id,
  // is in the folder, and the first one is in [far].
  Future<String> boxThenSwap() async {
    final box = nb.current!.createBoxAt(const Bounds(40, 40, 0, 0)).id;
    final text = File('$work/$page.canvas').readAsStringSync();
    await userMove(Directory(work), far);
    Directory(work).createSync();
    File('$work/$binderFileName').writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
    File('$work/$page.canvas').writeAsStringSync(text);
    return box;
  }

  bool inFolder(String folder, String box) =>
      Directory(folder).listSync().whereType<File>().any((f) => f.path.endsWith('.canvas') && f.readAsStringSync().contains(box));
  Future<bool> isKept(String box) async =>
      (await nb.recoveryStoreForTest!.list()).entries.any((e) => writePage(e.page).contains(box));

  final writers = <String, Future<void> Function()>{
    'removing the binder': () => nb.removeBinder(nb.binders.single.path),
    'opening another page': () => nb.open(nb.tree.roots.first.id),
    'a flush': () => nb.flush(),
    'a retry': () async {
      await nb.flush();
      await nb.retrySave();
    },
    'quitting': () async => expect(await nb.prepareToExit(), isTrue),
    'a replay': () async {
      await nb.flush();
      await nb.recoverNowForTest();
    await replayEnded(nb);
    },
  };
  for (final MapEntry(key: what, value: act) in writers.entries) {
    test('$what after the swap: the unsaved box is kept, not written into the other binder', () async {
      final box = await boxThenSwap();
      await act();
      expect(inFolder(work, box), isFalse, reason: 'the other binder got the box');
      expect(await isKept(box), isTrue);
    });
  }

  test('a save that still waits for the folder when the binder is removed, and then the swap: nothing is written', () async {
    final box = nb.current!.createBoxAt(const Bounds(40, 40, 0, 0)).id;
    final release = Completer<void>();
    final holding = nb.folderLocks.run(Directory(work), () => release.future);
    await nb.removeBinder(nb.binders.single.path); // leaves the save behind
    await userMove(Directory(work), far);
    Directory(work).createSync();
    File('$work/$binderFileName').writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
    File('$far/$page.canvas').copySync('$work/$page.canvas');
    release.complete();
    await holding;
    await nb.flush();
    await nb.folderLocks.run(Directory(work), () async {});
    expect(inFolder(work, box), isFalse, reason: 'the other binder got the box');
    expect(await isKept(box), isTrue);
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    expect(inFolder(work, box), isFalse, reason: 'the other binder got the box when it was added');
    expect(await isKept(box), isTrue);
  });

  test('edits kept for the folder only after its binder was removed: the next binder there does not get them', () async {
    final text = File('$work/$page.canvas').readAsStringSync(), read = readPage(text);
    final path = nb.binders.single.path;
    await nb.removeBinder(path);
    await nb.recoveryStoreForTest!.write(
      folder: path,
      page: read.withMeta(read.meta.withTitle('Typed before')),
      baseText: text,
      time: DateTime.utc(2026),
    );
    File('$work/$binderFileName').writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    expect(File('$work/$page.canvas').readAsStringSync(), text);
    expect((await nb.recoveryStoreForTest!.list()).entries, hasLength(1));
  });

  test('removed after the swap, and the folder added again: the other binder gets nothing, its own gets the box', () async {
    final box = await boxThenSwap();
    await nb.removeBinder(nb.binders.single.path);
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    expect(inFolder(work, box), isFalse);
    expect(await isKept(box), isTrue);
    await nb.addBinder(far);
    // Both binders have a page with that id: the user selects the one in [far].
    await nb.openOtherVersion(nb.binders.expand((b) => b.unreadable).singleWhere((u) => nb.otherVersion(u) != null));
    await nb.recoverNowForTest();
    await replayEnded(nb);
    await nb.flush();
    expect(inFolder(far, box), isTrue);
    expect(inFolder(work, box), isFalse);
  });

  for (final (what, thenOther) in [('only its own binder', false), ('its own binder, then the other one', true)]) {
    test('removed after the swap, then $what opened where it is now: the kept box is saved there', () async {
      final box = await boxThenSwap();
      // Changed there meanwhile: both changes are in it afterwards.
      final file = File('$far/$page.canvas'), theirs = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(theirs.withMeta(theirs.meta.withTitle('Theirs'))));
      await nb.removeBinder(nb.binders.single.path);
      expect(await isKept(box), isTrue, reason: 'set-up');
      await nb.addBinder(far);
      if (thenOther) await nb.addBinder(work);
      await nb.recoverNowForTest();
    await replayEnded(nb);
      await nb.flush();
      expect(inFolder(far, box), isTrue, reason: 'the edits are not in their own binder');
      expect(readPage(file.readAsStringSync()).meta.title, 'Theirs');
      expect(inFolder(work, box), isFalse);
      expect(await isKept(box), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
    });
  }

  test('removed after the swap was shown: its own binder opened elsewhere takes nothing, the folder added again gets the box (0184)', () async {
    final box = await boxThenSwap();
    await nb.checkBinderFile('$work/$binderFileName');
    await nb.afterHoldForTest(work);
    expect(nb.binders.single.hold, BinderHold.otherBinder, reason: 'set-up');
    await nb.removeBinder(nb.binders.single.path);
    Future<List<(String, String)>> entries() async => [for (final e in (await nb.recoveryStoreForTest!.list()).entries) (e.folder, e.gen)];
    final before = await entries();
    expect(before, hasLength(1), reason: 'set-up');
    await nb.addBinder(far);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    await nb.flush();
    expect(await entries(), before, reason: 'the entry was taken to another folder');
    expect(inFolder(far, box), isFalse);
    expect(nb.recoveryDamaged.single.reason, contains('If its folder is still there, add it again to save them there'));
    // Out of the list first: while the page is listed there, the edits wait.
    await nb.removeBinder(nb.binders.single.path);
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    await nb.flush();
    expect(inFolder(work, box), isTrue);
    expect(inFolder(far, box), isFalse);
    expect(await isKept(box), isFalse);
  });

  test('its own binder opened from a copy while the old folder still holds it: nothing moves, and the row says so', () async {
    final box = nb.current!.createBoxAt(const Bounds(40, 40, 0, 0)).id;
    final file = File('$work/$binderFileName'), own = file.readAsStringSync();
    file.writeAsStringSync('{ not json');
    await nb.removeBinder(nb.binders.single.path); // the box is kept
    file.writeAsStringSync(own);
    Directory(far).createSync();
    for (final f in Directory(work).listSync().whereType<File>()) {
      f.copySync('$far/${f.uri.pathSegments.last}');
    }
    await nb.addBinder(far);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    expect(inFolder(far, box), isFalse);
    expect(await isKept(box), isTrue);
    expect(nb.recoveryDamaged.single.reason, contains('To save them here, remove that binder from the sidebar and open this folder'));
    // What it says works.
    await nb.removeBinder(nb.binders.single.path);
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    await nb.flush();
    expect(inFolder(work, box), isTrue);
    expect(inFolder(far, box), isFalse);
  });

  test('its own binder opened while the old folder can not be told: the box is saved there once it can', () async {
    final box = await boxThenSwap();
    final file = File('$work/$binderFileName'), other = file.readAsStringSync();
    await nb.removeBinder(nb.binders.single.path);
    file.writeAsStringSync('{ not json');
    await nb.addBinder(far);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    expect(inFolder(far, box), isFalse, reason: 'the first folder may still hold the binder');
    expect(await isKept(box), isTrue);
    file.writeAsStringSync(other);
    await recoverUntil(nb, () => inFolder(far, box), 'the box to be saved there');
    await nb.flush();
    expect(inFolder(far, box), isTrue);
  });

  test('a removed binder whose file was made again: its row opens the kept box, to save a copy in the folder', () async {
    final box = nb.current!.createBoxAt(const Bounds(40, 40, 0, 0)).id;
    File('$work/$binderFileName').writeAsStringSync(Binder.create(title: 'Work', color: binderPalette[2]).write());
    await nb.removeBinder(nb.binders.single.path);
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    final before = File('$work/$page.canvas').readAsStringSync();
    final row = nb.recoveryDamaged.single;
    expect(row.reason, contains('select this row to read them and save a copy elsewhere'));
    await nb.openKept(row.path);
    expect(writePage(nb.current!.page), contains(box));
    picked = work;
    await nb.saveCopyElsewhere();
    expect(inFolder(work, box), isTrue);
    expect(File('$work/$page.canvas').readAsStringSync(), before, reason: 'the page there is as it was');
    expect(await isKept(box), isTrue);
  });

  test('Use this binder after an earlier removal: the kept box is saved there, as the user chose', () async {
    final box = await boxThenSwap();
    await nb.removeBinder(nb.binders.single.path);
    // Its own binder is back at the folder, away for writing, then swapped again.
    await userMove(Directory(work), '${root.path}/other');
    await userMove(Directory(far), work);
    await userMove(File('$work/$page.canvas'), '${root.path}/aside');
    final own = File('$work/$binderFileName').readAsStringSync();
    nb.syncHook = (what, path) async {
      if (what == 'recover-reread') File('$work/$binderFileName').writeAsStringSync(own.replaceFirst(Binder.parse(own).id, newId()));
    };
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    nb.syncHook = null;
    await userMove(File('${root.path}/aside'), '$work/$page.canvas');
    await nb.checkFolders();
    await nb.afterHoldForTest(work);
    expect(nb.binders.single.hold, BinderHold.otherBinder, reason: 'set-up');
    expect(inFolder(work, box), isFalse, reason: 'set-up');
    await nb.useThisBinder(nb.binders.single.path);
    await nb.recoverNowForTest();
    await replayEnded(nb);
    expect(inFolder(work, box), isTrue);
  });

  // More: --dart-define=SWAP_FROM=1 --dart-define=SWAP_TO=300
  const from = int.fromEnvironment('SWAP_FROM', defaultValue: 60), to = int.fromEnvironment('SWAP_TO', defaultValue: 80);
  for (var seed = from; seed <= to; seed++) {
    test('random swaps, seed $seed', () => _randomSwaps(seed));
  }
}

// Two binders and two more that are put in the place of another one, with random
// boxes, renames, copies, removals and folder checks. Every box ends in a binder
// it was drawn in, or waits in recovery; the one exception is [promised].
Future<void> _randomSwaps(int seed) async {
  final r = Random(seed);
  final root = Directory(Directory.systemTemp.createTempSync('noted_swaps').resolveSymbolicLinksSync());
  final base = '${root.path}/app/binders';
  Directory(base).createSync(recursive: true);
  final trail = <String>[];
  Notebook? nb;
  Future<void> start() async {
    nb = Notebook(PageStore(Directory('${root.path}/pages')..createSync()), buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        recoveryDirectory: Directory('${root.path}/rec'),
        folderCheckInterval: Duration.zero);
    nb!.questioner = (q, t) async => true;
    await nb!.load();
    await nb!.discoverBinders();
  }

  // Decision 0184: a folder that Noted showed as holding another binder when it was
  // removed gets the edits kept for it when it is added again. By box id.
  final promised = <String>{};
  Future<void> remove(String path) async {
    final shown = nb!.binders.where((s) => s.path == path).firstOrNull?.hold == BinderHold.otherBinder;
    await nb!.removeBinder(path);
    if (!shown) return;
    for (final e in (await nb!.recoveryStoreForTest!.list()).entries) {
      if (e.folder == path) promised.addAll(e.page.nodes.map((n) => n.id));
    }
  }

  Future<void> settle() async {
    await nb!.flush();
    await nb!.checkFolders();
    await nb!.flush();
  }

  Future<void> guard(String what, Future<void> Function() f) async {
    try {
      await f();
    } on NotebookException catch (e) {
      trail.add('  $what refused: ${e.message}');
    }
  }

  // binder folder name on disk -> the binder's number
  final onDisk = <String, int>{};
  final names = ['Work', 'Job', 'Old', 'New', 'Home', 'Alt'];
  // box id -> (binder, page)
  final boxes = <String, (int, String)>{};
  await start();
  for (var b = 0; b < 2; b++) {
    final path = '$base/${names[b]}';
    Directory(path).createSync();
    await nb!.addBinder(path);
    onDisk[names[b]] = b;
    await nb!.createPage(binderPath: nb!.binders.last.path);
    await settle();
  }
  String nameOf(String path) => path.split(RegExp(r'[\\/]')).last;
  final copies = <String>{};
  // two more binders, made and set aside, to be put at another one's path
  final spare = <int>[];
  Directory('${root.path}/spare').createSync();
  for (var b = 2; b < 4; b++) {
    final path = '$base/spare$b';
    Directory(path).createSync();
    await nb!.addBinder(path);
    await settle();
    await nb!.removeBinder(path);
    await userMove(Directory(path), '${root.path}/spare/$b');
    spare.add(b);
  }
  for (var step = 0; step < 18; step++) {
    final op = r.nextInt(12);
    switch (op) {
      case 0 || 1 || 2: // a box on some listed page
        final ids = <(BinderSection, String)>[
          for (final s in nb!.binders)
            for (final e in Directory(s.path).existsSync() ? Directory(s.path).listSync() : <FileSystemEntity>[])
              if (e is File && e.path.endsWith('.canvas')) (s, nameOf(e.path).replaceAll('.canvas', ''))
        ];
        // also the open page, though its folder may be gone
        final cur = nb!.currentId;
        final pick = r.nextBool() && cur != null ? null : ids.isEmpty ? null : ids[r.nextInt(ids.length)];
        final target = pick?.$2 ?? cur;
        if (target == null) break;
        await guard('open', () => nb!.open(target));
        final c = nb!.current;
        if (c == null || c.page.id != target || c.readOnly) break;
        final at = nb!.binders.where((s) => (pick?.$1.path ?? '') == s.path).firstOrNull;
        final renameFirst = r.nextInt(3) == 0 && at != null && Directory(at.path).existsSync();
        final owner = at == null ? boxes.values.where((v) => v.$2 == target).firstOrNull?.$1 : onDisk[nameOf(at.path)];
        String? moved;
        if (renameFirst) {
          final free = names.where((n) => !onDisk.containsKey(n)).toList();
          if (free.isNotEmpty) {
            moved = free[r.nextInt(free.length)];
            await userMove(Directory(at.path), '$base/$moved');
            onDisk[moved] = onDisk.remove(nameOf(at.path))!;
            if (copies.remove(nameOf(at.path))) copies.add(moved);
          }
        }
        final box = c.createBoxAt(Bounds(40.0 + step, 40, 0, 0));
        if (owner != null) boxes[box.id] = (owner, target);
        trail.add('box ${box.id.substring(12)} page ${target.substring(0, 4)} b$owner ${at == null ? '' : nameOf(at.path)}${moved == null ? '' : ' renamedFirst->$moved'}');
        await guard('flush', () => nb!.flush());
      case 3: // rename outside
        if (onDisk.isEmpty) break;
        final a = onDisk.keys.elementAt(r.nextInt(onDisk.length));
        final free = names.where((n) => !onDisk.containsKey(n)).toList();
        if (free.isEmpty) break;
        final z = free[r.nextInt(free.length)];
        trail.add('rename $a->$z');
        await userMove(Directory('$base/$a'), '$base/$z');
        onDisk[z] = onDisk.remove(a)!;
        if (copies.remove(a)) copies.add(z);
      case 4: // remove a missing binder
        final m = r.nextInt(3) == 0 ? nb!.binders.toList() : nb!.binders.where((s) => !Directory(s.path).existsSync()).toList();
        if (m.isEmpty) break;
        final p = m[r.nextInt(m.length)].path;
        trail.add('remove ${nameOf(p)}');
        await guard('remove', () => remove(p));
      case 5: // add a folder that is there
        if (onDisk.isEmpty) break;
        final a = onDisk.keys.elementAt(r.nextInt(onDisk.length));
        trail.add('add $a');
        await guard('add', () => nb!.addBinder('$base/$a'));
      case 10 || 11: // another binder at a binder's path
        if (onDisk.isEmpty || spare.isEmpty) break;
        final a = onDisk.keys.elementAt(r.nextInt(onDisk.length));
        final free = names.where((n) => !onDisk.containsKey(n)).toList();
        if (free.isEmpty) break;
        final z = free[r.nextInt(free.length)];
        final other = spare.removeLast();
        await guard('flush', () => nb!.flush());
        await userMove(Directory('$base/$a'), '$base/$z');
        onDisk[z] = onDisk.remove(a)!;
        if (copies.remove(a)) copies.add(z);
        await userMove(Directory('${root.path}/spare/$other'), '$base/$a');
        onDisk[a] = other;
        trail.add('swap: $a->$z, binder $other at $a');
      case 8: // a swap Noted hasn't seen, the binder removed, and opened where it is now
        final here = [for (final s in nb!.binders) if (onDisk.containsKey(nameOf(s.path))) nameOf(s.path)];
        final room = names.where((n) => !onDisk.containsKey(n)).toList();
        if (here.isEmpty || spare.isEmpty || room.isEmpty) break;
        final a = here[r.nextInt(here.length)], z = room[r.nextInt(room.length)], other = spare.removeLast();
        final thenOther = r.nextBool();
        await userMove(Directory('$base/$a'), '$base/$z');
        onDisk[z] = onDisk.remove(a)!;
        if (copies.remove(a)) copies.add(z);
        await userMove(Directory('${root.path}/spare/$other'), '$base/$a');
        onDisk[a] = other;
        trail.add('swap: $a->$z, binder $other at $a; removed, $z opened${thenOther ? ', then $a' : ''}');
        await guard('remove', () => remove('$base/$a'));
        await guard('add', () => nb!.addBinder('$base/$z'));
        if (thenOther) await guard('add', () => nb!.addBinder('$base/$a'));
      case 7: // a sync client's copy of a binder folder
        if (onDisk.isEmpty || r.nextInt(3) != 0) break;
        final a = onDisk.keys.elementAt(r.nextInt(onDisk.length));
        final free = names.where((n) => !onDisk.containsKey(n)).toList();
        if (free.isEmpty) break;
        final z = free[r.nextInt(free.length)];
        trail.add('copy $a->$z');
        await guard('flush', () => nb!.flush());
        Directory('$base/$z').createSync();
        for (final f in Directory('$base/$a').listSync().whereType<File>()) {
          f.copySync('$base/$z/${nameOf(f.path)}');
        }
        onDisk[z] = onDisk[a]!;
        copies.add(z);
      default:
        trail.add('check');
        await guard('check', settle);
    }
  }
  for (var round = 0; round < 3; round++) {
    for (final s in nb!.binders.where((s) => !Directory(s.path).existsSync()).toList()) {
      await guard('end remove', () => remove(s.path));
    }
    for (final n in onDisk.keys.toList()) {
      await guard('end add', () => nb!.addBinder('$base/$n'));
    }
    await guard('end', settle);
    await guard('end recover', () => nb!.recoverNowForTest());
    await guard('end', settle);
  }

  final found = <String, Set<int>>{};
  final foundPage = <String, Set<String>>{};
  for (final n in onDisk.keys) {
    for (final f in Directory('$base/$n').listSync().whereType<File>()) {
      if (!f.path.contains('.canvas')) continue;
      final text = f.readAsStringSync();
      for (final id in boxes.keys) {
        if (text.contains(id)) {
          found.putIfAbsent(id, () => {}).add(onDisk[n]!);
          foundPage.putIfAbsent(id, () => {}).add(nameOf(f.path).substring(0, 16));
        }
      }
    }
  }
  final keptText = [
    if (Directory('${root.path}/rec').existsSync())
      for (final f in Directory('${root.path}/rec').listSync(recursive: true).whereType<File>())
        String.fromCharCodes(f.readAsBytesSync()),
  ];
  final kept = (await nb!.recoveryStoreForTest!.list()).entries;
  // A folder that Noted has not looked at since a rename still shows its last binder.
  bool seen(BinderSection s) => s.binder?.id == Binder.parse(File('${s.path}/$binderFileName').readAsStringSync()).id;
  final open = {for (final s in nb!.binders) if (s.available && s.hold == null && seen(s)) onDisk[nameOf(s.path)]};
  final bad = <String>[];
  for (final MapEntry(key: id, value: (b, p)) in boxes.entries) {
    final at = found[id];
    // Its own binder is open: the box is in it, or a row says that it waits.
    if (open.contains(b) && !(at?.contains(b) ?? false)) {
      for (final e in kept.where((e) => writePage(e.page).contains(id))) {
        final said = nb!.recoveryDamaged.any((u) => nameOf(u.path).startsWith(e.pageId)) ||
            nb!.trouble.isTrouble && nb!.trouble.pageId == e.pageId; // the open page: the bar says it
        if (!said) bad.add('NOT SAID box ${id.substring(12)} of b$b, kept for ${nameOf(e.folder)}');
      }
    }
    if (at == null) {
      if (!keptText.any((t) => t.contains(id))) bad.add('LOST box ${id.substring(12)} of b$b');
    } else if (at.any((x) => x != b) && !promised.contains(id) || foundPage[id]!.any((x) => x != p)) {
      bad.add('WRONG PLACE box ${id.substring(12)} of b$b/${p.substring(0, 4)} in $at ${foundPage[id]}');
    }
  }
  nb!.dispose();
  await deleteTestFolder(root);
  expect(bad, isEmpty, reason: '$seed\n${trail.join('\n')}');
}
