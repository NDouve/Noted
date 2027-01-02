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
}
