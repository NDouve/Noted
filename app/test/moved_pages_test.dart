// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// `movedPages` in `binders.json`: a file without it and one with more in it than
// this build knows. The tests named "older" pass on a build without the field too.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'support/counting_io.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';

void main() {
  late Directory root, pages, work;
  late File list;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_moved');
    pages = await Directory('${root.path}/pages').create();
    work = await Directory('${root.path}/Work').create();
    list = File('${root.path}/app/binders.json');
  });
  tearDown(() async => deleteTestFolder(root));

  Future<Notebook> start() async {
    final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: list, folderLocks: FolderLocks());
    await nb.load();
    return nb;
  }

  Map<String, Object?> read() => (jsonDecode(list.readAsStringSync()) as Map).cast<String, Object?>();
  void change(void Function(Map<String, Object?> json) edit) {
    final json = read();
    edit(json);
    list.writeAsStringSync(jsonEncode(json));
  }

  // A page moved into the binder, whose old file came back; the id.
  Future<String> moved() async {
    final nb = await start();
    final a = nb.currentId!;
    await nb.rename(a, 'old title');
    await nb.flush();
    final old = File('${pages.path}/$a.canvas').readAsStringSync();
    await nb.addBinder(work.path);
    await nb.moveToLocation(a, binderPath: work.path);
    await nb.rename(a, 'typed after the move');
    await nb.flush();
    nb.dispose();
    File('${pages.path}/$a.canvas').writeAsStringSync(old);
    return a;
  }

  test('a move is written, and every other move and unknown field stays', () async {
    final a = await moved();
    expect((read()['movedPages']! as Map).keys, [a]);
    final later = {
      'ffffffffffffffff': {'from': 'C:/gone', 'to': 'C:/elsewhere', 'later': 1},
      'eeeeeeeeeeeeeeee': ['not read by this build'],
    };
    change((json) {
      json['laterField'] = {'x': 1};
      ((json['movedPages']! as Map)[a] as Map)['later'] = {'y': 2};
      (json['movedPages']! as Map).addAll(later);
    });
    final nb = await start();
    expect(nb.pageTitleOf(a), 'typed after the move');
    await nb.addStandaloneFolder((Directory('${root.path}/Extra')..createSync()).path); // written again
    nb.dispose();
    final json = read(), now = json['movedPages']! as Map;
    expect(json['standaloneFolders'], isNotEmpty, reason: 'set-up');
    expect(json['laterField'], {'x': 1});
    expect((now[a] as Map)['later'], {'y': 2});
    expect({for (final id in later.keys) id: (now[id] is Map) ? {'later': (now[id] as Map)['later']} : now[id]}, {
      'ffffffffffffffff': {'later': 1},
      'eeeeeeeeeeeeeeee': ['not read by this build'],
    });
  });

  test('a list without the field is read as before: the folder read first has the page', () async {
    final a = await moved();
    change((json) => json.remove('movedPages'));
    final nb = await start();
    expect(nb.pageTitleOf(a), 'old title');
    expect(nb.unreadable.followedBy(nb.binders.single.unreadable).map((u) => u.duplicateOf), contains(a));
    nb.dispose();
  });

  for (final value in [7, 'text', ['a'], null]) {
    test('older: a field that is no object ($value) is kept, and the list is read', () async {
      await moved();
      change((json) => json['movedPages'] = value);
      final nb = await start();
      expect(nb.binders, hasLength(1));
      await nb.addStandaloneFolder((Directory('${root.path}/Extra')..createSync()).path);
      nb.dispose();
      expect(read()['movedPages'], value);
    });
  }

  test('older: a list with the field opens every folder, and keeps the field', () async {
    final a = await moved();
    final field = {a: {'from': pages.path, 'to': work.path}};
    change((json) => json['movedPages'] = field);
    final nb = await start();
    expect(nb.binders, hasLength(1));
    expect(nb.folderOfPage(a), isNotNull);
    await nb.addStandaloneFolder((Directory('${root.path}/Extra')..createSync()).path);
    nb.dispose();
    expect((read()['movedPages']! as Map).keys, [a]);
  });

  for (final silent in ['pages', 'Work', null]) {
    test('the moved page is shown once both folders answered (${silent ?? 'both do'}); no call waits for a silent one', () async {
      final a = await moved();
      final asked = <String>{};
      final late = Completer<Object?>();
      final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: list, folderLocks: FolderLocks());
      nb.driveGateForTest
        ..limit = const Duration(milliseconds: 60)
        ..question = (f) {
          asked.add(f);
          return samePath(f, '${root.path}/$silent') ? late.future : Future.value(FileSystemEntityType.directory);
        };
      final log = IoLog();
      var loaded = false;
      final load = countingIo(log, nb.load).whenComplete(() => loaded = true);
      if (silent != null) await realIoUntil(() => loaded || nb.driveGateForTest.isSilent('${root.path}/$silent'), 'the folder to be silent');
      // The first page is opened once its folder answers.
      late.complete(FileSystemEntityType.directory);
      await load;
      final calls = [
        for (final c in log.blocking)
          if ('${c.stack}'.contains('adoptUnlistedPageFile')) c.path,
      ];
      expect(asked, contains(isPath(silent == null ? work.path : '${root.path}/$silent')));
      expect(calls, silent == null ? isNotEmpty : isEmpty);
      expect(nb.pageTitleOf(a), silent == null ? 'typed after the move' : 'old title');
      nb.dispose();
    });
  }

  for (final (what, also) in [('the folders it was in before', null), ('a value there that is no list of paths', {'x': 1})]) {
    test('older: a move with $what is used and kept', () async {
      final a = await moved();
      final value = also ?? ['${root.path}/Before'];
      change((json) => ((json['movedPages']! as Map)[a] as Map)['also'] = value);
      final nb = await start();
      expect(nb.pageTitleOf(a), 'typed after the move');
      await nb.addStandaloneFolder((Directory('${root.path}/Extra')..createSync()).path);
      nb.dispose();
      expect(((read()['movedPages']! as Map)[a] as Map)['also'], value);
    });
  }

  // [count] pages moved into the binder, whose old files came back; their ids.
  Future<List<String>> movedMany(int count) async {
    final nb = await start();
    final ids = [nb.currentId!, for (var i = 1; i < count; i++) await nb.createPage()];
    final old = <String, String>{};
    for (final id in ids) {
      await nb.rename(id, 'old title');
      await nb.flush();
      old[id] = File('${pages.path}/$id.canvas').readAsStringSync();
    }
    await nb.addBinder(work.path);
    for (final id in ids) {
      await nb.moveToLocation(id, binderPath: work.path);
      await nb.rename(id, 'typed after the move');
    }
    await nb.flush();
    nb.dispose();
    for (final id in ids) {
      File('${pages.path}/$id.canvas').writeAsStringSync(old[id]!);
    }
    return ids;
  }

  // Runs [comesBack], which brings the binder and with it the new files of [ids],
  // holds the question about its folder that follows, opens [open] meanwhile, and
  // lets the question answer. With [slow] the read of [open] ends only after that.
  Future<void> whileAsked(Notebook nb, List<String> ids, String? open, Future<Object?> Function() comesBack, {bool slow = false}) async {
    final answer = Completer<Object?>();
    var held = false;
    bool listed() => nb.binders.any((b) => ids.every((id) => b.unreadable.any((u) => u.duplicateOf == id)));
    nb.driveGateForTest
      ..limit = const Duration(minutes: 5)
      ..question = (f) {
        if (!samePath(f, work.path) || !listed()) return Future.value(FileSystemEntityType.directory);
        held = true;
        return answer.future;
      };
    var done = false;
    final back = comesBack().whenComplete(() => done = true);
    await realIoUntil(() => held || done, 'the question about the binder folder');
    expect(held, isTrue, reason: 'set-up');
    final read = Completer<void>();
    Future<void>? opening;
    if (open != null && slow) {
      var reading = false;
      nb.syncHook = (point, path) async {
        if (point != 'open-read' || reading) return;
        reading = true;
        await read.future;
      };
      opening = nb.open(open);
      await realIoUntil(() => reading, 'the read of the page');
      expect(nb.currentId, isNot(open), reason: 'set-up');
    } else if (open != null) {
      await nb.open(open);
      expect(nb.currentId, open, reason: 'set-up');
    }
    answer.complete(FileSystemEntityType.directory);
    if (opening != null) {
      await pumpEventQueue(); // what follows the answer, as far as it gets without the read
      read.complete();
      await opening;
    }
    await back;
  }

  // The page [id] is still open from where it was opened, and what is typed in it is saved there.
  Future<void> expectStays(Notebook nb, String id) async {
    expect(nb.currentId, id);
    expect(nb.current!.page.meta.title, 'old title');
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await nb.flush();
    final saved = readPage(File('${pages.path}/$id.canvas').readAsStringSync());
    expect(saved.nodes, hasLength(1));
    expect(saved.meta.title, 'old title');
  }

  for (final back in ['the binder comes back', 'the binder list is read again']) {
    // The moved pages listed from their old files, another page open, and what brings
    // the binder. Its folder is kept away from where a look by its id would find it.
    Future<(Notebook, List<String>, String, Future<Object?> Function())> world(int count) async {
      final ids = await movedMany(count);
      final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: list, folderLocks: FolderLocks(), folderCheckInterval: Duration.zero);
      var locked = back == 'the binder list is read again';
      nb.binderHook = (point, path) async {
        if (point == 'settings-read' && locked) throw FileSystemException('locked by another program', path);
      };
      if (!locked) work.renameSync('${(Directory('${root.path}/off/deep')..createSync(recursive: true)).path}/Away');
      await nb.load();
      final other = await nb.createPage();
      await nb.open(other);
      await nb.flush();
      for (final id in ids) {
        expect(nb.pageTitleOf(id), 'old title', reason: 'set-up');
      }
      Future<Object?> comesBack() {
        if (!locked) {
          Directory('${root.path}/off/deep/Away').renameSync(work.path);
          return nb.checkFolders();
        }
        locked = false;
        return nb.retrySettings();
      }

      return (nb, ids, other, comesBack);
    }

    test('$back: a moved page opened while its folders are asked stays open', () async {
      final (nb, ids, _, comesBack) = await world(1);
      await whileAsked(nb, ids, ids.single, comesBack);
      await expectStays(nb, ids.single);
      nb.dispose();
    });

    test('$back: a moved page still being read when its folders answered opens, and stays', () async {
      final (nb, ids, _, comesBack) = await world(1);
      await whileAsked(nb, ids, ids.single, comesBack, slow: true);
      await expectStays(nb, ids.single);
      nb.dispose();
    });

    test('$back: a moved page is shown from its new place when nothing is opened meanwhile', () async {
      final (nb, ids, other, comesBack) = await world(1);
      await whileAsked(nb, ids, null, comesBack);
      expect(nb.currentId, other);
      expect(nb.pageTitleOf(ids.single), 'typed after the move');
      await nb.open(ids.single);
      expect(nb.current!.page.meta.title, 'typed after the move');
      nb.dispose();
    });

    test('$back: a second moved page opened while the first one\'s folders are asked stays open', () async {
      final (nb, ids, _, comesBack) = await world(2);
      await whileAsked(nb, ids, ids.last, comesBack);
      expect(nb.pageTitleOf(ids.first), 'typed after the move');
      await expectStays(nb, ids.last);
      nb.dispose();
    });
  }
}
