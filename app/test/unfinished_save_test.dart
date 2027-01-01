// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The temporary file of a page save cut short by a crash is listed as an
// unfinished save. It never lands by itself: the user keeps both or deletes it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_parts.dart' show forKeepBoth;
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart' show RecoveryAiOrigin;
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/trouble_world.dart';

const _id = '3228df0a9d05254f';
const _begun = 1700000000000000; // a save of 14 November 2023

String _note(String id, String text, {String? rev}) =>
    '{"id":"$id","type":"text","x":40,"y":40,"width":200,"height":60,"text":"$text",'
    '"noted":{"type":"noted.note","v":1,${rev == null ? '' : '"rev":"$rev",'}"data":{"text":"$text"}}}';

const _sealed =
    '{"id":"00000000000000ee","type":"text","x":300,"y":40,"width":200,"height":60,"text":"Encrypted box",'
    '"noted":{"type":"noted.encrypted","v":1,"rev":"00000000000000e1","data":{"body":{"n":"bm9uY2U=","c":"U0VBTEVELUJPRFk="},"k" : [1, 2.50]}}}';

String _page(
  List<String> nodes, {
  String id = _id,
  String title = 'Plan',
}) => writePage(
  readPage(
    '{"nodes":[${nodes.join(',')}],"edges":[],'
    '"noted":{"format":1,"pageId":"$id","parentId":null,"title":"$title","order":0}}',
  ),
);

final _old = _page([_note('00000000000000a1', 'first')]);
final _more = _page([
  _note('00000000000000a1', 'first'),
  _note('00000000000000b1', 'only in the save'),
]);
// The page went on without the box of the save.
final _since = _page([
  _note('00000000000000a1', 'first'),
  _note('00000000000000c1', 'only in the page'),
]);

// A comparable form of [path], whatever its spelling.
String _same(String path) {
  final p = File(path).absolute.uri.normalizePath().toFilePath();
  return Platform.isWindows ? p.toLowerCase() : p;
}

// A recovery lock another Noted holds.
class _HeldElsewhere extends RecoveryLock {
  _HeldElsewhere(super.file);

  @override
  bool check() => false;

  @override
  RecoveryLockResult tryOnce() => RecoveryLockResult.heldByOther;
}

void main() {
  late TroubleWorld w;
  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });
  tearDown(() => w.dispose());

  // Spelled otherwise than the folder listing does, as `pages/x` is on Windows,
  // where it gives `pages\x`: expectations compare with [_same].
  File page([String id = _id, Directory? dir]) =>
      w.pageFile(id, Directory('${(dir ?? w.pages).path}/.'));
  File temp({int at = _begun, String id = _id, Directory? dir}) =>
      File('${page(id, dir).path}.$at-0.tmp');

  Future<Notebook> start({RecoveryLock? lock}) async {
    final nb = w.make(lock: lock);
    await nb.load();
    await nb.unfinishedIdleForTest;
    return nb;
  }

  // The crash, then a new start on the same files.
  Future<Notebook> restart(Notebook nb) async {
    w.crash(nb);
    return start();
  }

  NotedPage onDisk() => readPage(page().readAsStringSync());
  int boxes(String id) => onDisk().nodes.where((n) => n.id == id).length;

  group('listed, and the page is as it was:', () {
    test('a save cut short while the page was set aside', () async {
      File('${page().path}.4242-aaaaaaaa-bbbbbbbb.cas-old')
          .writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      final u = nb.unfinishedSaves.single;
      expect(
        (_same(u.path), u.pageId, u.title, u.canAct),
        (_same(temp().path), _id, 'Plan', true),
      );
      expect(u.time.toUtc(), DateTime.utc(2023, 11, 14, 22, 13, 20));
      expect(page().readAsStringSync(), _old);
      expect(temp().readAsStringSync(), _more);
    });

    // Nothing tells these apart from the case above: the text came back once.
    test(
      'a save that was published, and whose box another device deleted since',
      () async {
        temp().writeAsStringSync(_more);
        page().writeAsStringSync(_old); // the box is gone again
        var nb = await start();
        nb = await restart(nb);
        await nb.checkFolders();
        expect(nb.unfinishedSaves, hasLength(1));
        expect(nb.current!.page.nodes, hasLength(1));
        expect(page().readAsStringSync(), _old);
      },
    );

    test('a save whose changes were discarded', () async {
      page().writeAsStringSync(_old);
      var nb = await start();
      nb.current!.createBoxAt(const Bounds(40, 200, 0, 0));
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      temp().writeAsStringSync(
        writePage(nb.current!.page),
      ); // what that save was writing
      await nb.discardChanges();
      w.storeFor(w.pages).failWith = null;
      nb = await restart(nb);
      nb = await restart(nb);
      expect(nb.unfinishedSaves, hasLength(1));
      expect(page().readAsStringSync(), _old);
      expect(w.recFiles(), isEmpty);
    });

    test('the save that made a page that was deleted since', () async {
      page('aaaaaaaaaaaaaaaa')
          .writeAsStringSync(_page([], id: 'aaaaaaaaaaaaaaaa', title: 'Other'));
      temp().writeAsStringSync(_more);
      var nb = await start();
      nb = await restart(nb);
      expect(nb.unfinishedSaves.single.title, 'Plan');
      expect(
        nb.unfinishedSaves.single.tooltip,
        allOf(
          contains('The page is not here any more.'),
          contains('Keep both makes the page again.'),
          isNot(contains('page file')),
        ),
      );
      expect(nb.tree[_id], isNull);
      expect(page().existsSync(), isFalse);
    });

    test('a whole save beside ones that are cut short', () async {
      page().writeAsStringSync(_old);
      // One that sorts before it and one after.
      temp(at: _begun - 1).writeAsStringSync(_more.substring(0, 90));
      temp().writeAsStringSync(_more);
      temp(at: _begun + 1).writeAsStringSync('');
      final nb = await start();
      expect(_same(nb.unfinishedSaves.single.path), _same(temp().path));
    });

    test('a whole save whose page is damaged; Keep both makes a page of it beside the damaged file', () async {
      page('aaaaaaaaaaaaaaaa')
          .writeAsStringSync(_page([], id: 'aaaaaaaaaaaaaaaa', title: 'Other'));
      final damaged = _old.substring(0, 60);
      page().writeAsStringSync(damaged);
      temp().writeAsStringSync(_more);
      var nb = await start();
      expect(
        nb.unfinishedSaves.single.tooltip,
        allOf(
          contains("The page file can't be read."),
          contains(
            'Keep both makes a page of this save, beside the damaged file.',
          ),
        ),
      );
      await nb.keepUnfinishedSave(temp().path);
      expect(temp().existsSync(), isFalse);
      expect(page().readAsStringSync(), damaged);
      expect(w.recFiles(), isEmpty);
      // The page opens with the text, now and after a restart.
      for (final again in [false, true]) {
        if (again) nb = await restart(nb);
        await nb.unfinishedIdleForTest;
        await nb.open(_id);
        expect(nb.currentId, _id);
        expect(nb.current!.page.node('00000000000000b1'), isNotNull);
        expect(nb.unfinishedSaves, isEmpty);
        expect(
          nb.unreadable.map((u) => _same(u.path)),
          contains(_same(page().path)),
        );
      }
    });

    test('a save whose page is from a newer version, and Keep both puts nothing beside it', () async {
      final newer = _old.replaceFirst(
        RegExp(r'"format"\s*:\s*\d+'),
        '"format": 9999',
      );
      expect(newer, isNot(_old));
      page().writeAsStringSync(newer);
      temp().writeAsStringSync(_more);
      final nb = await start();
      await expectLater(
        nb.keepUnfinishedSave(temp().path),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            contains('newer version'),
          ),
        ),
      );
      expect(page().readAsStringSync(), newer);
      expect(temp().readAsStringSync(), _more);
      expect(
        w.pages.listSync().where(
          (f) => f.path.contains(_id) && f.path.endsWith('.canvas'),
        ),
        hasLength(1),
      );
    });

    test('until its page holds it, also where files have no stamps', () async {
      noFileStampsForTest = true;
      addTearDown(() => noFileStampsForTest = false);
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      expect(nb.unfinishedSaves, hasLength(1));
      page().writeAsStringSync(_more);
      await nb.recoverNowForTest();
      await nb.unfinishedIdleForTest;
      expect(nb.unfinishedSaves, isEmpty);
      expect(temp().existsSync(), isFalse);
    });

    test('a save whose own delete was cut short', () async {
      page().writeAsStringSync(_old);
      File('${temp().path}.4242-aaaaaaaa-bbbbbbbb.cas-verified')
          .writeAsStringSync(_more);
      final nb = await start();
      expect(_same(nb.unfinishedSaves.single.path), _same(temp().path));
      expect(nb.unreadable, isEmpty);
    });
  });

  group('not listed:', () {
    test('one that holds what the page holds is removed', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_old);
      final nb = await start();
      expect(nb.unfinishedSaves, isEmpty);
      expect(temp().existsSync(), isFalse);
      expect(page().readAsStringSync(), _old);
    });

    test('one whose text recovery holds, and it stays', () async {
      page().writeAsStringSync(_old);
      var nb = await start();
      nb.current!.createBoxAt(const Bounds(40, 200, 0, 0));
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      expect(w.recFiles(), hasLength(1));
      temp().writeAsStringSync(writePage(nb.current!.page));
      nb = await restart(nb); // the page still can't be written
      expect(nb.unfinishedSaves, isEmpty);
      expect(temp().existsSync(), isTrue);
    });

    test('one cut short, one of another page and one of something else, and they stay', () async {
      page().writeAsStringSync(_old);
      final files = {
        temp(at: _begun + 1): _more.substring(0, _more.length ~/ 2),
        temp(at: _begun + 2): '',
        temp(at: _begun + 3): _page([], id: 'bbbbbbbbbbbbbbbb'),
        temp(at: _begun + 4): '{"nodes":[],"edges":[]}',
        File('${page().path}.tmp'): _more,
        File('${w.pages.path}/notes.txt.$_begun-0.tmp'): _more,
      };
      files.forEach((f, text) => f.writeAsStringSync(text));
      final nb = await start();
      expect(nb.unfinishedSaves, isEmpty);
      files.forEach((f, text) => expect(f.readAsStringSync(), text));
    });

    // A file with a name of its own names no page: gone or damaged, the save's
    // text does. One that holds another page, or can be a newer one, is not it.
    final others = {
      'holds another page': _page([], id: 'bbbbbbbbbbbbbbbb'),
      'is from a newer version': '{"nodes":[],"edges":[],"noted":{"format":99,"pageId":"$_id"}}',
    };
    for (final MapEntry(key: what, value: text) in others.entries) {
      test('a save of a file that $what', () async {
        File('${w.pages.path}/Trip.canvas').writeAsStringSync(text);
        File('${w.pages.path}/Trip.canvas.$_begun-0.tmp').writeAsStringSync(_more);
        final nb = await start();
        expect(nb.unfinishedSaves, isEmpty);
      });
    }

    test('a save of another page\'s file that is gone', () async {
      File('${page('bbbbbbbbbbbbbbbb').path}.$_begun-0.tmp').writeAsStringSync(_more);
      final nb = await start();
      expect(nb.unfinishedSaves, isEmpty);
    });

    test(
      'a save that runs now, also one that holds what the page holds',
      () async {
        page().writeAsStringSync(_old);
        await start().then(w.crash); // from here on it is this process's
        final now = DateTime.now().microsecondsSinceEpoch;
        temp(at: now).writeAsStringSync(_more);
        temp(at: now + 1).writeAsStringSync(_old);
        final nb = await start();
        expect(nb.unfinishedSaves, isEmpty);
        expect(temp(at: now).readAsStringSync(), _more);
        expect(temp(at: now + 1).readAsStringSync(), _old);
      },
    );
  });

  group('listed, of a file with a name of its own:', () {
    for (final original in ['there', 'missing', 'damaged']) {
      test('the file $original', () async {
        final trip = File('${w.pages.path}/Trip.canvas');
        if (original == 'there') trip.writeAsStringSync(_old);
        if (original == 'damaged') trip.writeAsStringSync(_old.substring(0, 60));
        File('${trip.path}.$_begun-0.tmp').writeAsStringSync(_more);
        final nb = await start();
        expect(nb.unfinishedSaves.single.pageId, _id);
        final before = trip.existsSync() ? trip.readAsStringSync() : null;
        await nb.keepUnfinishedSave(nb.unfinishedSaves.single.path);
        final pages = w.pages.listSync().whereType<File>().where((f) => f.path.endsWith('.canvas'));
        expect(pages.map((f) => f.readAsStringSync()).join(), contains('only in the save'));
        if (original == 'damaged') expect(trip.readAsStringSync(), before);
      });
    }
  });

  test(
    'one whose file is gone leaves the list, and Keep both and Delete say so',
    () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      final gone = throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          'The file of this unfinished save is no longer there.',
        ),
      );
      for (final act in [nb.keepUnfinishedSave, nb.deleteUnfinishedSave]) {
        temp().writeAsStringSync(_more);
        await nb.checkFile(page().path);
        await nb.loadChecked();
        await nb.unfinishedIdleForTest;
        expect(nb.unfinishedSaves, hasLength(1));
        temp().deleteSync();
        await expectLater(act(temp().path), gone);
        expect(nb.unfinishedSaves, isEmpty);
      }
    },
  );

  test(
    'one whose file is gone leaves the list with the next folder check',
    () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      expect(nb.unfinishedSaves, hasLength(1));
      temp().deleteSync();
      await nb.checkFolders();
      await nb.unfinishedIdleForTest;
      expect(nb.unfinishedSaves, isEmpty);
    },
  );

  // The page reader keeps what is no object among the nodes as it is.
  group('one bad file hides no other:', () {
    for (final odd in ['null', '7', '"text"', '[1, 2.50]']) {
      test('a save with $odd among its nodes', () async {
        page().writeAsStringSync(_old);
        final saved = _page([_note('00000000000000a1', 'first'), odd]);
        temp().writeAsStringSync(saved);
        temp(at: _begun + 1).writeAsStringSync(_more);
        final nb = await start();
        expect(
          [for (final u in nb.unfinishedSaves) _same(u.path)],
          [_same(temp().path), _same(temp(at: _begun + 1).path)],
        );
        await nb.keepUnfinishedSave(temp().path);
        expect(
          [
            for (final n in onDisk().nodes)
              if (n is ForeignNode) n.toRaw().text,
          ],
          [odd],
        );
      });
    }

    test('one whose page holds the same null is not listed', () async {
      page().writeAsStringSync(
        _page([
          _note('00000000000000a1', 'first'),
          'null',
          _note('00000000000000c1', 'only in the page'),
        ]),
      );
      temp().writeAsStringSync(
        _page([_note('00000000000000a1', 'first'), 'null']),
      );
      temp(at: _begun + 1).writeAsStringSync(_more);
      final nb = await start();
      expect(
        _same(nb.unfinishedSaves.single.path),
        _same(temp(at: _begun + 1).path),
      );
    });

    test('a save that fails to be looked at; one listed before stays', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      temp(at: _begun + 1).writeAsStringSync(_since);
      var bad = temp().path;
      final nb = w.make();
      nb.syncHook = (p, path) async {
        if (p == 'unfinished-read' && _same(path) == _same(bad)) {
          throw StateError('not looked at');
        }
      };
      await nb.load();
      await nb.unfinishedIdleForTest;
      final second = _same(temp(at: _begun + 1).path);
      expect([for (final u in nb.unfinishedSaves) _same(u.path)], [second]);
      bad = temp(at: _begun + 1).path;
      temp(at: _begun + 1).writeAsStringSync('$_since\n');
      await nb.checkFolders();
      await nb.recoverNowForTest();
      await nb.unfinishedIdleForTest;
      expect(
        [for (final u in nb.unfinishedSaves) _same(u.path)],
        [_same(temp().path), second],
      );
    });
  });

  group(
    'with nothing the page does not hold it is not listed, and it stays:',
    () {
      final moved = _more
          .replaceFirst(RegExp(r'"order"\s*:\s*0'), '"order": 7')
          .replaceFirst(
            RegExp(r'"parentId"\s*:\s*null'),
            '"parentId": "aaaaaaaaaaaaaaaa"',
          )
          .replaceFirst(RegExp(r'"x"\s*:\s*40'), '"x": 90');

      test('only the places differ', () async {
        expect(readPage(moved).meta.order, 7);
        expect(readPage(moved).meta.parentId, isNotNull);
        page().writeAsStringSync(_more);
        temp().writeAsStringSync(moved);
        final nb = await start();
        expect(nb.unfinishedSaves, isEmpty);
        expect(temp().readAsStringSync(), moved);
        expect(page().readAsStringSync(), _more);
      });

      test('the page went on, and holds all of it', () async {
        page().writeAsStringSync(_more);
        temp().writeAsStringSync(_old);
        final nb = await start();
        expect(nb.unfinishedSaves, isEmpty);
        expect(temp().readAsStringSync(), _old);
      });

      test('a title, a line or a word the page has not is listed', () async {
        page().writeAsStringSync(_more);
        temp().writeAsStringSync(moved.replaceFirst('"Plan"', '"Plan B"'));
        temp(at: _begun + 1)
            .writeAsStringSync(moved.replaceFirst('"first"', '"first word"'));
        temp(at: _begun + 2).writeAsStringSync(
          moved.replaceFirst(
            RegExp(r'"edges"\s*:\s*\[\s*\]'),
            '"edges": [{"id":"e1","fromNode":"00000000000000a1","toNode":"00000000000000b1","label":"why"}]',
          ),
        );
        final nb = await start();
        expect(nb.unfinishedSaves, hasLength(3));
      });
    },
  );

  group('one dated ahead of the clock', () {
    // Windows' clock can give two calls the same time.
    var last = 0;
    int inAnHour() {
      final at = DateTime.now()
          .add(const Duration(hours: 1))
          .microsecondsSinceEpoch;
      return last = at > last ? at : last + 1;
    }

    test('is listed once its file has stayed as it is', () async {
      page().writeAsStringSync(_old);
      final file = temp(at: inAnHour())..writeAsStringSync(_more);
      final nb = w.make()..unfinishedAheadWait = Duration.zero;
      await nb.load();
      await nb.unfinishedIdleForTest; // the first look finds the file
      await nb.checkFolders();
      await nb.unfinishedIdleForTest;
      expect(nb.unfinishedSaves.map((u) => _same(u.path)), [_same(file.path)]);
      await nb.keepUnfinishedSave(file.path);
      expect(boxes('00000000000000b1'), 1);
      expect(file.existsSync(), isFalse);
    });

    test('is left alone until then, and a save dated now always', () async {
      page().writeAsStringSync(_old);
      final now = DateTime.now().microsecondsSinceEpoch;
      final files = [temp(at: inAnHour()), temp(at: inAnHour()), temp(at: now)];
      files[0].writeAsStringSync(_more);
      files[1].writeAsStringSync(
        _old,
      ); // held by the page, and still not removed
      files[2].writeAsStringSync(_more);
      final nb = await start();
      await nb.checkFolders();
      await nb.unfinishedIdleForTest;
      expect(nb.unfinishedSaves, isEmpty);
      expect(files.map((f) => f.existsSync()), everyElement(isTrue));

      // Written on since: another computer is saving.
      files[0].writeAsStringSync(_since);
      files[1].deleteSync();
      nb.unfinishedAheadWait = Duration.zero;
      await nb.checkFolders();
      await nb.unfinishedIdleForTest;
      expect(nb.unfinishedSaves, isEmpty);
      await nb.checkFolders();
      await nb.unfinishedIdleForTest;
      expect(nb.unfinishedSaves.map((u) => _same(u.path)), [
        _same(files[0].path),
      ]);
      expect(files[2].existsSync(), isTrue);
    });
  });

  group('Keep both', () {
    test(
      'adds the box only the save has, and both versions of one that differs',
      () async {
        page().writeAsStringSync(
          _page([
            _note('00000000000000a1', 'now', rev: '0000000000000001'),
            _note('00000000000000c1', 'only in the page'),
          ]),
        );
        temp().writeAsStringSync(
          _page([
            _note('00000000000000a1', 'then', rev: '0000000000000002'),
            _note('00000000000000b1', 'only in the save'),
          ]),
        );
        var nb = await start();
        await nb.keepUnfinishedSave(temp().path);
        final text = page().readAsStringSync();
        for (final part in [
          'now',
          'then',
          'only in the page',
          'only in the save',
        ]) {
          expect(text, contains(part));
        }
        expect(hasConflicts(onDisk()), isTrue);
        expect(temp().existsSync(), isFalse);
        expect(w.recFiles(), isEmpty);
        expect(nb.unfinishedSaves, isEmpty);
        expect(nb.currentId, _id);
        expect(nb.readOnlyReason, isNull);
        nb = await restart(nb);
        expect(nb.unfinishedSaves, isEmpty);
        expect(page().readAsStringSync(), text);
      },
    );

    // What the merge can't put on the page (it keeps the page's own title,
    // lines and fields) goes on a page of its own beside it.
    final savedAs = <String, String Function(String)>{
      'title': (t) => t.replaceFirst('"Plan"', '"Plan B"'),
      'line': (t) => t.replaceFirst(
        RegExp(r'"edges"\s*:\s*\[\s*\]'),
        '"edges": [{"id":"e1","fromNode":"00000000000000a1","toNode":"00000000000000b1","label":"why"}]',
      ),
      'field of another app': (t) =>
          t.replaceFirst('{', '{"other": {"x": [1, 2.50]},'),
    };
    List<File> beside() => [
      for (final f in w.pages.listSync().whereType<File>())
        if (f.path.endsWith('.canvas') && _same(f.path) != _same(page().path))
          f,
    ];
    for (final MapEntry(key: what, value: change) in savedAs.entries) {
      for (final open in [true, false]) {
        test('a $what only the save has goes on a page beside the original, the page ${open ? 'open' : 'closed'}', () async {
          page().writeAsStringSync(_more);
          temp().writeAsStringSync(change(_more));
          var nb = await start();
          if (!open) {
            final other = await nb.createPage();
            await nb.open(other);
            await nb.flush();
          }
          final before = beside().map((f) => f.path).toSet();
          // The copy holds it before the save goes.
          nb.syncHook = (p, _) async {
            if (p == 'unfinished-removed') expect(beside().length, before.length + 1);
          };
          await nb.keepUnfinishedSave(temp().path);
          expect(temp().existsSync(), isFalse);
          expect(onDisk().meta.title, 'Plan');
          final file = beside().singleWhere((f) => !before.contains(f.path));
          final kept = readPage(file.readAsStringSync());
          expect(kept.id, isNot(_id));
          expect(kept.meta.title, what == 'title' ? 'Plan B' : 'Plan');
          if (what == 'field of another app') {
            expect(kept.top['other']!.text, '{"x": [1, 2.50]}');
          }
          if (what == 'line') {
            final line = (kept.top['edges']!.decode()! as List).single as Map;
            expect(line['label'], 'why');
            expect(
              [line['fromNode'], line['toNode']],
              [for (final n in kept.nodes) n.id],
            );
          }
          expect(nb.tree[kept.id]?.title, kept.meta.title);
          nb = await restart(nb);
          expect(nb.unfinishedSaves, isEmpty);
          expect(nb.tree[kept.id]?.title, kept.meta.title);
        });
      }
    }

    // Sync brings the page back after Keep both looked for it, so the merge
    // meets a page nothing was made beside.
    for (final MapEntry(key: what, value: change) in savedAs.entries) {
      for (final cut in [false, true]) {
        test('a $what only the save has is kept when sync brings the page back meanwhile${cut ? ', over a restart' : ''}', () async {
          temp().writeAsStringSync(change(_more));
          var nb = await start();
          final reached = Completer<void>(), never = Completer<void>();
          nb.syncHook = (p, _) async {
            if (p != 'unfinished-kept') return;
            page().writeAsStringSync(_more);
            if (!cut) return;
            reached.complete();
            await never.future;
          };
          final before = beside().map((f) => f.path).toSet();
          final keeping = nb.keepUnfinishedSave(temp().path);
          if (cut) {
            unawaited(keeping.catchError((Object _) {}));
            await reached.future;
            nb = await restart(nb);
            never.complete();
          } else {
            await keeping;
          }
          expect(temp().existsSync(), isFalse, reason: 'control');
          expect(w.recFiles(), isEmpty, reason: 'control');
          expect(onDisk().meta.title, 'Plan');
          final kept = [
            for (final f in beside())
              if (!before.contains(f.path)) readPage(f.readAsStringSync()),
          ].where((p) => p.nodes.length == 2).single;
          expect(kept.meta.title, what == 'title' ? 'Plan B' : 'Plan');
          expect(writePage(kept), contains(switch (what) {
            'title' => 'Plan B',
            'line' => '"why"',
            _ => '{"x": [1, 2.50]}',
          }));
        });
      }
    }

    test('a title only the save has is kept when sync puts another file in place of the page made again', () async {
      temp().writeAsStringSync(_more.replaceFirst('"Plan"', '"Plan B"'));
      final nb = await start();
      nb.syncHook = (p, _) async {
        if (p == 'recover-published') page().writeAsStringSync(_more);
      };
      await nb.keepUnfinishedSave(temp().path);
      expect(onDisk().meta.title, 'Plan', reason: 'control');
      expect(w.recFiles(), isEmpty, reason: 'control');
      expect([for (final f in beside()) readPage(f.readAsStringSync()).meta.title], contains('Plan B'));
    });

    test('a title only the save has is kept when the page then turns unreadable', () async {
      temp().writeAsStringSync(_more.replaceFirst('"Plan"', '"Plan B"'));
      final nb = await start();
      nb.syncHook = (p, _) async {
        if (p == 'unfinished-kept') page().writeAsStringSync(_old);
        if (p == 'recover-published') page().writeAsStringSync('not a page');
      };
      await nb.keepUnfinishedSave(temp().path);
      expect(page().readAsStringSync(), 'not a page', reason: 'control');
      expect(w.recFiles(), isEmpty, reason: 'control');
      expect([for (final f in beside()) readPage(f.readAsStringSync()).meta.title], contains('Plan B'));
    });

    // The page made of a box drops what it was edited from, a Flow box's tracker
    // history and the steward's boxes.
    const note = '00000000000000a1', rev = '0000000000000002';
    final from = _note(note, 'first', rev: rev);
    String adding(String member) => from.replaceFirst('"rev":"$rev",', '"rev":"$rev",$member,');
    const flow =
        '{"id":"00000000000000f1","type":"text","x":300,"y":40,"width":200,"height":60,"text":"Tracker",'
        '"noted":{"type":"noted.flow","v":1,"rev":"00000000000000f2","data":{"view":"roadmap","layout":"auto","tracker":{"v":1,"applied":["proposal-1"]},"statuses":[],"lanes":[],"items":[],"links":[]}}}';
    const steward =
        '{"id":"00000000000000f3","type":"text","x":300,"y":140,"width":200,"height":60,"text":"Steward",'
        '"noted":{"type":"noted.steward","v":1,"rev":"00000000000000f4","data":{}}}';
    final copied = <String, List<String>>{
      '': [from],
      ', of an edited box': [adding('"baseRev":"0000000000000001"')],
      ', of a box with another version kept': [adding('"conflicts":[{"node":${_note(note, 'other')},"at":1}]')],
      ', of a Flow box with a tracker history': [from, flow],
      ', of a page with a steward box': [from, steward],
      ', of a box the page holds otherwise, with no revision': [_note(note, 'first')],
    };
    for (final MapEntry(key: what, value: nodes) in copied.entries) {
      test('a page made beside the original is not made twice, over a restart$what', () async {
        final text = _page(nodes);
        page().writeAsStringSync(what.contains('otherwise') ? _page([_note(note, 'now')]) : text);
        temp().writeAsStringSync(text.replaceFirst('"Plan"', '"Plan B"'));
        var nb = await start();
        final reached = Completer<void>(), never = Completer<void>();
        nb.syncHook = (p, _) async {
          if (p != 'unfinished-removed') return;
          reached.complete();
          await never.future;
        };
        unawaited(nb.keepUnfinishedSave(temp().path).catchError((Object _) {}));
        await reached.future;
        nb = await restart(nb);
        never.complete();
        expect(w.recFiles(), isEmpty);
        expect(readPage(beside().single.readAsStringSync()).meta.title, 'Plan B');
      });
    }

    test('a page made beside and changed since is not the one of the save', () async {
      final text = _page([from, flow]);
      page().writeAsStringSync(text);
      temp().writeAsStringSync(text.replaceFirst('"Plan"', '"Plan B"'));
      var nb = await start();
      final reached = Completer<void>(), never = Completer<void>();
      nb.syncHook = (p, _) async {
        if (p != 'unfinished-removed') return;
        reached.complete();
        await never.future;
      };
      unawaited(nb.keepUnfinishedSave(temp().path).catchError((Object _) {}));
      await reached.future;
      final made = beside().single;
      made.writeAsStringSync(made.readAsStringSync().replaceAll('roadmap', 'board'));
      nb = await restart(nb);
      never.complete();
      expect(beside(), hasLength(2));
    });

    // A page of the same title was already there. It is the one made of the save
    // only if it differs in ids alone: text that reads like an id is text.
    group('a page of the same title that differs in its', () {
      const a = '00000000000000a1', b = '00000000000000b1', a2 = '00000000000000a2', b2 = '00000000000000b2';
      const other = '3228df0a9d052550';
      const ra = '00000000000000f1', rb = '00000000000000f2';
      String withLine(String page, String from, String to, String label) => page.replaceFirst(
        RegExp(r'"edges"\s*:\s*\[\s*\]'),
        '"edges": [{"id":"e1","fromNode":"$from","toNode":"$to","label":"$label"}]',
      );
      String saved(String label, {String text = 'first'}) => withLine(
        _page([_note(a, text, rev: ra), _note(b, 'second', rev: rb)]),
        a,
        b,
        label,
      );
      String there(String label, {String from = a2, String to = b2, String text = 'first'}) => withLine(
        _page([_note(a2, text, rev: '00000000000000f3'), _note(b2, 'second', rev: '00000000000000f4')], id: other),
        from,
        to,
        label,
      );
      final cases = <String, (String, String, bool)>{
        "label, a box's id in the save": (saved(a), there('#0'), false),
        "label, the page's id in the save": (saved(_id), there('#'), false),
        "label, a box's revision in the save": (saved(ra), there('@'), false),
        "label, each page's own box": (saved(a), there(a2), false),
        "text, a box's id in the save": (saved('why', text: a), there('why', text: '#0'), false),
        "line's ends": (saved('why'), there('why', from: b2, to: a2), false),
        "line's end, which is no box": (saved('why'), there('why', to: b), false),
        'ids alone': (saved(a), there(a), true),
      };
      for (final MapEntry(key: what, value: (save, page2, isSame)) in cases.entries) {
        test('$what: ${isSame ? 'it is the page of the save' : 'the save gets its own'}', () async {
          page(other).writeAsStringSync(page2);
          temp().writeAsStringSync(save);
          final nb = await start();
          nb.syncHook = (p, _) async {
            if (p == 'unfinished-kept') {
              page().writeAsStringSync(_page([_note(a, 'first', rev: ra), _note(b, 'second', rev: rb)]));
            }
          };
          final before = beside().map((f) => f.path).toSet();
          await nb.keepUnfinishedSave(temp().path);
          expect(temp().existsSync(), isFalse, reason: 'control');
          expect(w.recFiles(), isEmpty, reason: 'control');
          expect(onDisk().top['edges']!.decode(), isEmpty, reason: 'control');
          expect(page(other).readAsStringSync(), page2);
          final made = [
            for (final f in beside())
              if (!before.contains(f.path)) readPage(f.readAsStringSync()),
          ].where((p) => p.nodes.length == 2);
          expect(made, hasLength(isSame ? 0 : 1));
          if (isSame) return;
          final line = (made.single.top['edges']!.decode()! as List).single as Map;
          expect([line['fromNode'], line['toNode']], [for (final n in made.single.nodes) n.id]);
          expect(line['label'], (readPage(save).top['edges']!.decode()! as List).single['label']);
        });
      }
    });

    test('the page beside the original gives no more AI access than either', () async {
      page().writeAsStringSync(
        _more.replaceFirst('"title"', '"ai": "guarded", "title"'),
      );
      temp().writeAsStringSync(
        _more
            .replaceFirst('"title"', '"ai": "open", "title"')
            .replaceFirst('"Plan"', '"Plan B"'),
      );
      final nb = await start();
      await nb.keepUnfinishedSave(temp().path);
      final kept = readPage(beside().single.readAsStringSync());
      expect(kept.meta.title, 'Plan B');
      expect(kept.meta.aiAccess, AiAccess.guarded);
    });

    test('without the page beside the original the save stays', () async {
      page().writeAsStringSync(_more);
      final saved = _more.replaceFirst('"Plan"', '"Plan B"');
      temp().writeAsStringSync(saved);
      final nb = await start();
      nb.syncHook = (p, _) async {
        if (p == 'new-before-publish') {
          throw const FileSystemException('disk full');
        }
      };
      await expectLater(
        nb.keepUnfinishedSave(temp().path),
        throwsA(isA<NotebookException>()),
      );
      expect(temp().readAsStringSync(), saved);
      expect(page().readAsStringSync(), _more);
      expect(w.recFiles(), isEmpty);
      expect(beside(), isEmpty);
    });

    // Another writer may switch a type off after the app read the page's header.
    test('a box type the page file has switched off meanwhile is copied undecoded', () async {
      const flow =
          '{"id":"00000000000000f1","type":"text","x":300,"y":40,"width":200,"height":60,"text":"Tracker",'
          '"noted":{"type":"noted.flow","v":1,"rev":"00000000000000f2","data":{"view":"roadmap","layout":"auto","tracker":{"v":1,"applied":["proposal-1"]},"statuses":[],"lanes":[],"items":[],"links":[]}}}';
      page().writeAsStringSync(_page([flow]));
      temp().writeAsStringSync(_page([flow], title: 'Plan B'));
      final nb = await start();
      final there = readPage(_page([flow]));
      page().writeAsStringSync(writePage(there.withMeta(there.meta.withBoxType('noted.flow', false))));
      await nb.keepUnfinishedSave(temp().path);
      final box = readPage(beside().single.readAsStringSync()).nodes.single as BoxRecord;
      expect(box.data!.text, contains('proposal-1'));
    });

    test('a box type the save disallows and the page allows is copied undecoded', () async {
      const flow =
          '{"id":"00000000000000f1","type":"text","x":300,"y":40,"width":200,"height":60,"text":"Tracker",'
          '"noted":{"type":"noted.flow","v":1,"rev":"00000000000000f2","data":{"view":"roadmap","layout":"auto","tracker":{"v":1,"applied":["proposal-1"]},"statuses":[],"lanes":[],"items":[],"links":[]}}}';
      final saved = readPage(_page([flow], title: 'Plan B'));
      page().writeAsStringSync(_page([flow]));
      temp().writeAsStringSync(writePage(saved.withMeta(saved.meta.withBoxType('noted.flow', false))));
      final nb = await start();
      await nb.keepUnfinishedSave(temp().path);
      final box = readPage(beside().single.readAsStringSync()).nodes.single as BoxRecord;
      expect(box.data!.text, contains('proposal-1'));
    });

    // The entry must still be the one Keep both wrote: another may not hold the
    // box after its replay.
    final replaced = <String, void Function(Map<String, Object?>)>{
      'an older one': (e) => e['time'] = DateTime.fromMicrosecondsSinceEpoch(_begun - 1000000).toUtc().toIso8601String(),
      'a done one': (e) => e['landed'] = {'done': true},
      'one with a settle mark': (e) => e['landed'] = {'out': _old, 'theirs': null, 'copy': null, 'superseded': true},
      'one based on the page': (e) => e['base'] = _old,
      'one of another text': (e) => e['page'] = _old,
      'one of another folder': (e) => e['folder'] = '${e['folder']}/other',
      'one of another page': (e) => e['pageId'] = 'aaaaaaaaaaaaaaaa',
      'an AI write': (e) => e['ai'] = const RecoveryAiOrigin(code: 'c', hash: 'h', box: '00000000000000b1', mode: 'replace').toJson(),
      'a merged copy': (e) => e['consumed'] = <String, Object?>{},
    };
    for (final MapEntry(key: what, value: change) in replaced.entries) {
      test('the save stays when its entry is replaced by $what before the delete', () async {
        page().writeAsStringSync(_old);
        temp().writeAsStringSync(_more);
        final nb = await start();
        nb.syncHook = (p, _) async {
          if (p != 'unfinished-kept') return;
          final f = w.recFiles().single;
          final envelope = (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>();
          change(envelope);
          f.writeAsStringSync(jsonEncode(envelope));
        };
        await expectLater(nb.keepUnfinishedSave(temp().path), throwsA(isA<NotebookException>()));
        expect(temp().existsSync(), isTrue);
        expect(temp().readAsStringSync(), _more);
      });
    }

    test('a save with only another box makes no second page', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      await nb.keepUnfinishedSave(temp().path);
      expect(beside(), isEmpty);
    });

    test('makes a deleted page again', () async {
      page('aaaaaaaaaaaaaaaa')
          .writeAsStringSync(_page([], id: 'aaaaaaaaaaaaaaaa', title: 'Other'));
      temp().writeAsStringSync(_more);
      final nb = await start();
      nb.questioner = (_, _) async => true;
      nb.syncHook = (p, path) async {
        if (p != 'unfinished-kept') return;
        await expectLater(
          nb.deleteUnfinishedSave(path),
          throwsA(isA<NotebookException>()),
        );
        expect(temp().existsSync(), isTrue);
      };
      await nb.keepUnfinishedSave(temp().path);
      expect(boxes('00000000000000b1'), 1);
      expect(nb.tree[_id], isNotNull);
      expect(temp().existsSync(), isFalse);
    });

    test('saves what is being typed on the page first, and leaves all as it is when that fails', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      final typed = nb.current!.createBoxAt(const Bounds(40, 200, 0, 0)).id;
      final rec = w.rec;
      if (rec.existsSync()) rec.deleteSync(recursive: true);
      (File(
        rec.path,
      )..parent.createSync(recursive: true)).writeAsStringSync('in the way');
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.keepUnfinishedSave(temp().path).catchError((Object _) {});
      expect(temp().readAsStringSync(), _more);
      expect(nb.current!.page.node(typed), isNotNull);
      expect(nb.current!.readOnly, isFalse);
      File(rec.path).deleteSync();
      w.storeFor(w.pages).failWith = null;
      await nb.keepUnfinishedSave(temp().path);
      expect((boxes(typed), boxes('00000000000000b1')), (1, 1));
    });

    for (final point in [
      'unfinished-kept',
      'unfinished-removed',
      'recover-published',
    ]) {
      test(
        'cut short at $point: the text is in the page once, and is not offered again',
        () async {
          page().writeAsStringSync(_since);
          temp().writeAsStringSync(_more);
          var nb = await start();
          final reached = Completer<void>(), never = Completer<void>();
          nb.syncHook = (p, _) async {
            if (p != point) return;
            if (!reached.isCompleted) reached.complete();
            await never.future;
          };
          unawaited(
            nb.keepUnfinishedSave(temp().path).catchError((Object _) {}),
          );
          await reached.future;
          // At each step the text is in the temp, the entry or the page.
          expect(
            temp().existsSync() ||
                w.recFiles().any(
                  (f) => f.readAsStringSync().contains('only in the save'),
                ),
            isTrue,
          );
          nb = await restart(nb);
          expect(
            (boxes('00000000000000b1'), boxes('00000000000000c1')),
            (1, 1),
          );
          expect(hasConflicts(onDisk()), isFalse);
          expect(nb.unfinishedSaves, isEmpty);
          expect(temp().existsSync(), isFalse);
          expect(w.recFiles(), isEmpty);
          final text = page().readAsStringSync();
          nb = await restart(nb);
          expect(nb.unfinishedSaves, isEmpty);
          expect(page().readAsStringSync(), text);
          never.complete();
        },
      );
    }

    test(
      'cut short while the save was being removed: it is not offered again',
      () async {
        page().writeAsStringSync(_since);
        temp().writeAsStringSync(_more);
        var nb = await start();
        final reached = Completer<void>(), never = Completer<void>();
        nb.syncHook = (p, _) async {
          if (p != 'unfinished-kept') return;
          reached.complete();
          await never.future;
        };
        unawaited(nb.keepUnfinishedSave(temp().path).catchError((Object _) {}));
        await reached.future;
        temp().renameSync('${temp().path}.4242-aaaaaaaa-bbbbbbbb.cas-old');
        // The box is deleted after it landed: it must not be offered once more.
        nb = await restart(nb);
        expect(boxes('00000000000000b1'), 1);
        page().writeAsStringSync(_old);
        nb = await restart(nb);
        expect(nb.unfinishedSaves, isEmpty);
        expect(page().readAsStringSync(), _old);
        never.complete();
      },
    );

    test('keeps the entry when the save it could not remove goes before the unlink', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      nb.syncHook = (p, _) async {
        if (p == 'unfinished-kept') endCoordinator(w.pages.path); // the temp can't be removed now
      };
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete' && temp().existsSync()) temp().deleteSync(); // another program
      };
      addTearDown(() => debugResetCoordination([w.pages.path]));
      await expectLater(
        nb.keepUnfinishedSave(temp().path),
        throwsA(isA<NotebookException>()),
      );
      expect(
        temp().existsSync() || w.recFiles().any((f) => f.readAsStringSync().contains('only in the save')),
        isTrue,
      );
    });

    test('an AI write of the same text and time does not stand in for the entry that was written', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      final rec = nb.recoveryStoreForTest!;
      final ai = await rec.write(
        folder: w.pages.path,
        page: forKeepBoth(readPage(temp().readAsStringSync()), readPage(_old)),
        baseText: null,
        time: DateTime.fromMicrosecondsSinceEpoch(_begun),
        ai: const RecoveryAiOrigin(code: 'c', hash: 'h', box: '00000000000000b1', mode: 'replace'),
      );
      // Another program takes the new entry before it is read back.
      var sameGen = false;
      rec.hook = (p) async {
        if (p != 'verify') return;
        final own = rec.indexEntries.where((e) => e.ai == null).single;
        sameGen = own.gen == ai.gen;
        if (own.file.existsSync()) own.file.deleteSync();
      };
      await expectLater(
        nb.keepUnfinishedSave(temp().path),
        throwsA(isA<NotebookException>()),
      );
      expect(sameGen, isTrue, reason: 'control');
      expect(temp().existsSync(), isTrue);
      expect(page().readAsStringSync(), _old);
    });

    test('leaves a save that changed meanwhile, and says so', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      final nb = await start();
      final other = _page([_note('00000000000000d1', 'another text')]);
      temp().writeAsStringSync(other);
      await expectLater(
        nb.keepUnfinishedSave(temp().path),
        throwsA(isA<NotebookException>()),
      );
      expect(temp().readAsStringSync(), other);
      expect(page().readAsStringSync(), _old);
      expect(w.recFiles(), isEmpty);
    });
  });

  group('Keep both keeps two versions:', () {
    const a = '00000000000000a1', r0 = '00000000000000c0', r1 = '00000000000000c1', r2 = '00000000000000c2', r3 = '00000000000000c3';

    String version(String text, String rev, [String? base, String? records]) {
      var node = _note(a, text, rev: rev);
      if (base != null) node = node.replaceFirst('"rev":"$rev",', '"rev":"$rev","baseRev":"$base",');
      if (records != null) {
        node = node.replaceFirst('"rev":"$rev",', '"rev":"$rev","conflicts":[{"node":$records,"at":1}],');
      }
      return node;
    }

    BoxRecord box() => onDisk().node(a)! as BoxRecord;
    List<String> texts() => [
      box().data!.text,
      for (final c in box().conflicts) BoxRecord.tryRead(RawObject.parse(c.node!.text), c.node!)!.data!.text,
    ];
    String data(String text) => '{"text":"$text"}';

    Future<Notebook> keep(String there, String saved, {Future<void> Function()? between}) async {
      page().writeAsStringSync(there);
      temp().writeAsStringSync(saved);
      final nb = await start();
      nb.syncHook = (p, _) async {
        if (p == 'unfinished-kept') await between?.call();
      };
      await nb.keepUnfinishedSave(temp().path);
      expect(temp().existsSync(), isFalse);
      expect(w.recFiles(), isEmpty);
      expect(nb.unfinishedSaves, isEmpty);
      return nb;
    }

    test('where the page is one step newer', () async {
      await keep(_page([version('now', r2, r1)]), _page([version('then', r1)]));
      expect(texts(), [data('now'), data('then')]);
    });

    test('where the save is one step newer', () async {
      await keep(_page([version('then', r1)]), _page([version('now', r2, r1)]));
      expect(texts(), [data('then'), data('now')]);
    });

    for (final (what, there, saved) in [
      ('another revision', version('same', r2), version('same', r1)),
      ('both naming another base', version('same', r3, r1), version('same', r2, r0)),
    ]) {
      test('but one box for equal content of $what', () async {
        // With a box only the save has, so it is listed.
        await keep(_page([there]), _page([saved, _note('00000000000000b1', 'only in the save')]));
        expect(box().hasRecordedConflicts, isFalse);
        expect(box().rev, RegExp(r'"rev":"(\w+)"').firstMatch(there)![1]);
      });
    }

    // A label is no content, but it is lost with the box that has it.
    String labelled(String node) => node.replaceFirst('"type":"noted.note",', '"type":"noted.note","label":"red",');
    List<String?> labels() => [
      box().rawLabel?.text,
      for (final c in box().conflicts) BoxRecord.tryRead(RawObject.parse(c.node!.text), c.node!)!.rawLabel?.text,
    ];

    for (final (what, there, saved, expected) in [
      ('the page', version('then', r1), labelled(version('then', r2, r1)), [null, '"red"']),
      ('a recorded version', version('now', r3, r1, version('then', r1)), labelled(version('then', r2, r1)), [null, null, '"red"']),
    ]) {
      test('where only the label of the save differs from $what', () async {
        await keep(_page([there]), _page([saved]));
        expect(labels(), expected);
      });
    }

    test('but one box where only the page has a label: none of the save is lost', () async {
      await keep(
        _page([labelled(version('then', r2, r1))]),
        _page([version('then', r1), _note('00000000000000b1', 'only in the save')]),
      );
      expect(labels(), ['"red"']);
    });

    test('but one box where the label is the same too', () async {
      await keep(
        _page([labelled(version('then', r1))]),
        _page([labelled(version('then', r2, r1)), _note('00000000000000b1', 'only in the save')]),
      );
      expect(labels(), ['"red"']);
    });

    test('where the page is then edited from the revision of the save', () async {
      await keep(
        _old.replaceFirst(a, '00000000000000d1'),
        _page([version('then', r1)]),
        between: () async => page().writeAsStringSync(_page([version('now', r2, r1)])),
      );
      expect(texts(), [data('now'), data('then')]);
    });

    test('and no second record where the page records the version already', () async {
      final saved = _page([version('then', r1)]);
      var nb = await keep(_page([version('now', r2, r1, version('then', r1))]), saved);
      expect(texts(), [data('now'), data('then')]);
      temp().writeAsStringSync(saved);
      nb = await restart(nb);
      await nb.keepUnfinishedSave(temp().path);
      expect(texts(), [data('now'), data('then')]);
    });

    test('once, when the same save is kept twice', () async {
      final saved = _page([version('then', r1)]);
      var nb = await keep(_page([version('now', r2, r1)]), saved);
      temp().writeAsStringSync(saved);
      nb = await restart(nb);
      expect(nb.unfinishedSaves, hasLength(1), reason: 'control');
      await nb.keepUnfinishedSave(temp().path);
      expect(texts(), [data('now'), data('then')]);
    });

    for (final point in ['unfinished-kept', 'unfinished-removed']) {
      test('once, cut short at $point', () async {
        page().writeAsStringSync(_page([version('now', r2, r1)]));
        temp().writeAsStringSync(_page([version('then', r1)]));
        var nb = await start();
        final reached = Completer<void>(), never = Completer<void>();
        nb.syncHook = (p, _) async {
          if (p != point) return;
          reached.complete();
          await never.future;
        };
        unawaited(nb.keepUnfinishedSave(temp().path).catchError((Object _) {}));
        await reached.future;
        nb = await restart(nb);
        never.complete();
        expect(texts(), [data('now'), data('then')]);
        expect(temp().existsSync(), isFalse);
        expect(w.recFiles(), isEmpty);
        expect(nb.unfinishedSaves, isEmpty);
      });
    }

    test('and makes the page of the entry when its file is gone at the next start', () async {
      page().writeAsStringSync(_page([version('now', r2, r1)]));
      temp().writeAsStringSync(_page([version('then', r1)]));
      var nb = await start();
      final reached = Completer<void>(), never = Completer<void>();
      nb.syncHook = (p, _) async {
        if (p != 'unfinished-removed') return;
        reached.complete();
        await never.future;
      };
      unawaited(nb.keepUnfinishedSave(temp().path).catchError((Object _) {}));
      await reached.future;
      final entry = (jsonDecode(w.recFiles().single.readAsStringSync()) as Map)['page'] as String;
      final kept = readPage(entry).nodes.single as BoxRecord;
      w.crash(nb);
      page().deleteSync();
      nb = await start();
      never.complete();
      expect(texts(), [data('then')]);
      expect(box().rev, kept.rev);
      expect(box().rev, isNot(r1));
      expect(w.recFiles(), isEmpty);
      expect(nb.unfinishedSaves, isEmpty);
    });

    test('and does not list a save whose entry still waits', () async {
      page().writeAsStringSync(_page([version('now', r2, r1)]));
      temp().writeAsStringSync(_page([version('then', r1)]));
      var nb = await start();
      final reached = Completer<void>();
      nb.syncHook = (p, _) async {
        if (p != 'unfinished-kept') return;
        reached.complete();
        await Completer<void>().future;
      };
      unawaited(nb.keepUnfinishedSave(temp().path).catchError((Object _) {}));
      await reached.future;
      w.crash(nb);
      nb = await start(lock: _HeldElsewhere(File('${w.rec.path}.held')));
      expect(temp().existsSync(), isTrue, reason: 'control');
      expect(w.recFiles(), isNotEmpty, reason: 'control');
      expect(nb.unfinishedSaves, isEmpty);
    });

    test('and changes only the revisions of a box it cannot read, none of a sealed one', () {
      final other = _sealed.replaceFirst('U0VBTEVELUJPRFk=', 'T1RIRVI=').replaceFirst('00000000000000e1', r1);
      final saved = readPage(_page([other]));
      final kept = forKeepBoth(saved, readPage(_page([_sealed]))).nodes.single as BoxRecord;
      expect(kept.rev, isNot(r1));
      expect(kept.baseRev, isNull);
      expect(kept.data!.text, (saved.nodes.single as BoxRecord).data!.text);
      expect(kept.toRaw().text.replaceFirst(kept.rev!, r1), saved.nodes.single.toRaw().text);
      final sealed = readPage(_page([other.replaceFirst('"v":1,', '"v":1,"seal":{},')]));
      expect(identical(forKeepBoth(sealed, null).nodes.single, sealed.nodes.single), isTrue);
    });

    // A sync client's copy is merged as before: there the older form goes.
    test('while the sync copy of the same two versions takes the newer one', () async {
      page().writeAsStringSync(_page([version('then', r1)]));
      File('${w.pages.path}/$_id-DESKTOP-4QK2N8L.canvas').writeAsStringSync(_page([version('now', r2, r1)]));
      await start();
      expect(texts(), [data('now')]);
    });
  });

  group('beside the replay:', () {
    // Quits when Keep both has written its entry and has not deleted the temp.
    Future<void> cutShort() async {
      page().writeAsStringSync(_since);
      temp().writeAsStringSync(_more);
      final nb = await start();
      final reached = Completer<void>();
      nb.syncHook = (p, _) async {
        if (p != 'unfinished-kept') return;
        reached.complete();
        await Completer<void>().future;
      };
      unawaited(nb.keepUnfinishedSave(temp().path).catchError((Object _) {}));
      await reached.future;
      w.crash(nb);
    }

    test(
      'the entry of Keep both waits while its save cannot be read',
      () async {
        await cutShort();
        var nb = w.make();
        var held = true;
        nb.syncHook = (p, path) async {
          if (held &&
              p == 'unfinished-read' &&
              _same(path) == _same(temp().path)) {
            throw accessDenied(path);
          }
        };
        await nb.load();
        await nb.unfinishedIdleForTest;
        expect(page().readAsStringSync(), _since);
        expect(w.recFiles(), hasLength(1));
        expect(temp().existsSync(), isTrue);
        held = false;
        await nb.recoverNowForTest();
        expect(boxes('00000000000000b1'), 1);
        expect((w.recFiles().length, temp().existsSync()), (0, false));
        // The box is deleted after it landed: it is not offered once more.
        page().writeAsStringSync(_since);
        nb = await restart(nb);
        expect(nb.unfinishedSaves, isEmpty);
        expect(page().readAsStringSync(), _since);
      },
    );

    test(
      'an entry Keep both did not write lands, and a save with its text stays',
      () async {
        page().writeAsStringSync(_since);
        var nb = await start();
        await nb.recoveryStoreForTest!.transaction(
          (tx) => tx.write(
            folder: w.pages.absolute.path,
            page: readPage(_more),
            baseText: null,
            time: DateTime.now(),
            freshSlot: true,
          ),
        );
        temp().writeAsStringSync(_more);
        nb = await restart(nb);
        expect((boxes('00000000000000b1'), boxes('00000000000000c1')), (1, 1));
        expect(w.recFiles(), isEmpty);
        expect(temp().readAsStringSync(), _more);
        expect(nb.unfinishedSaves, isEmpty); // the page holds its text
      },
    );

    for (final stamps in [true, false]) {
      test(
        '300 pages and 50 saves are read once, ${stamps ? 'and one that changed again' : 'also without file stamps'}',
        () async {
          noFileStampsForTest = !stamps;
          addTearDown(() => noFileStampsForTest = false);
          String idOf(int i) => i.toRadixString(16).padLeft(16, '0');
          for (var i = 1; i <= 300; i++) {
            final id = idOf(i);
            page(id).writeAsStringSync(_page([], id: id));
            if (i > 50) continue;
            temp(id: id).writeAsStringSync(
              _page([_note('00000000000000b1', 'only in the save')], id: id),
            );
          }
          final reads = <String>[];
          final nb = w.make();
          nb.syncHook = (p, path) async {
            if (p == 'unfinished-read') reads.add(_same(path));
          };
          await nb.load();
          await nb.unfinishedIdleForTest;
          expect(nb.unfinishedSaves, hasLength(50));
          expect(reads.toSet(), hasLength(reads.length), reason: 'each once');
          expect(reads, hasLength(100), reason: '50 saves and their pages');
          reads.clear();
          await nb.recoverNowForTest();
          await nb.unfinishedIdleForTest;
          expect(
            reads.where((p) => stamps || p.endsWith('.tmp')),
            isEmpty,
            reason: 'the second pass',
          );
          reads.clear();
          final one = temp(id: idOf(7));
          one.writeAsStringSync(
            _page([
              _note('00000000000000b1', 'another text, longer'),
            ], id: idOf(7)),
          );
          await nb.recoverNowForTest(onlyLoc: '${w.root.path}/elsewhere');
          await nb.unfinishedIdleForTest;
          expect(reads, isEmpty, reason: 'a pass of another folder');
          await nb.recoverNowForTest();
          await nb.unfinishedIdleForTest;
          expect(
            reads.where((p) => p.endsWith('.tmp')),
            stamps ? [_same(one.path)] : isEmpty,
          );
          // An action always reads: what was listed is not there any more.
          reads.clear();
          if (!stamps) {
            nb.questioner = (_, _) async => true;
            await expectLater(
              nb.deleteUnfinishedSave(one.path),
              throwsA(isA<NotebookException>()),
            );
            expect(reads, contains(_same(one.path)));
            expect(one.existsSync(), isTrue);
          }
        },
      );
    }

    test('a scan held in a sweep does not make the folder again once the notebook is disposed', () async {
      page().writeAsStringSync(_old);
      final nb = await start();
      final reached = Completer<void>(), release = Completer<void>();
      debugSweepExists = () async {
        if (reached.isCompleted) return;
        reached.complete();
        await release.future;
      };
      addTearDown(() => debugSweepExists = null);
      final scan = nb
          .scanLocationForTest('')
          .then<void>((_) {}, onError: (Object _) {});
      await reached.future;
      w.crash(nb);
      w.pages.deleteSync(recursive: true);
      release.complete();
      await scan;
      expect(w.pages.existsSync(), isFalse);
    });

    test('a folder that answers slowly holds up neither the first page nor another folder', () async {
      page().writeAsStringSync(_since);
      final first = await start();
      await first.addBinder(w.other.path);
      final other = await first.createPage(binderPath: w.other.absolute.path);
      await first.flush();
      w.crash(first);
      final text = page(other, w.other).readAsStringSync();
      final slow = temp(id: other, dir: w.other)
        ..writeAsStringSync(
          writePage(
            readPage(text).insertNode(
              readPage(_more).node('00000000000000b1')! as BoxRecord,
            ),
          ),
        );
      temp().writeAsStringSync(_more);
      final nb = w.make();
      final gate = Completer<void>();
      nb.syncHook = (p, path) async {
        if (p != 'unfinished-read' || _same(path) != _same(slow.path)) return;
        await gate.future;
      };
      await nb.load().timeout(const Duration(seconds: 20));
      expect(nb.currentId, _id);
      await until(
        () => nb.unfinishedSaves.length == 1,
        what: 'the quick folder',
      );
      await nb.keepUnfinishedSave(temp().path);
      expect(boxes('00000000000000b1'), 1);
      gate.complete();
      await nb.unfinishedIdleForTest;
      expect(_same(nb.unfinishedSaves.single.path), _same(slow.path));
    });
  });

  test('Keep both and Delete take the path in another spelling', () async {
    page().writeAsStringSync(_old);
    temp().writeAsStringSync(_more);
    temp(at: _begun + 1).writeAsStringSync(_since);
    final nb = await start();
    nb.questioner = (_, _) async => true;
    final listed = [for (final u in nb.unfinishedSaves) u.path];
    expect(listed, hasLength(2));
    expect(listed, isNot(contains(temp().path)));
    expect(await nb.deleteUnfinishedSave(temp(at: _begun + 1).path), isTrue);
    await nb.keepUnfinishedSave(temp().path);
    expect(nb.unfinishedSaves, isEmpty);
    expect(listed.map((p) => File(p).existsSync()), everyElement(isFalse));
    expect(boxes('00000000000000b1'), 1);
  });

  test('Delete asks first, and deletes only that save', () async {
    page().writeAsStringSync(_old);
    temp().writeAsStringSync(_more);
    final nb = await start();
    final asked = <(UserQuestion, String)>[];
    var answer = false;
    nb.questioner = (q, title) async {
      asked.add((q, title));
      return answer;
    };
    expect(await nb.deleteUnfinishedSave(temp().path), isFalse);
    final when = nb.unfinishedSaves.single.when;
    expect(when, matches(RegExp(r'^2023-11-1[45] \d\d:\d\d$')));
    expect(asked, [(UserQuestion.deleteUnfinishedSave, '"Plan" on $when')]);
    expect(temp().existsSync(), isTrue);
    answer = true;
    expect(await nb.deleteUnfinishedSave(temp().path), isTrue);
    expect(temp().existsSync(), isFalse);
    expect(nb.unfinishedSaves, isEmpty);
    expect(page().readAsStringSync(), _old);
  });

  test('Delete leaves a save that took the place of the one asked about', () async {
    page().writeAsStringSync(_old);
    temp().writeAsStringSync(_more);
    final other = _page([_note('00000000000000b1', 'never asked about')]);
    final nb = await start();
    nb.questioner = (_, _) async {
      // Listed again while the question is open.
      temp().writeAsStringSync(other);
      await nb.recoverNowForTest();
      await nb.unfinishedIdleForTest;
      return true;
    };
    await expectLater(
      nb.deleteUnfinishedSave(temp().path),
      throwsA(isA<NotebookException>()),
    );
    expect(temp().readAsStringSync(), other);
    expect(nb.unfinishedSaves, hasLength(1));
  });

  group('no actions, and nothing is removed,', () {
    Future<void> refused(Notebook nb, File file) async {
      expect(nb.unfinishedSaves.map((u) => (_same(u.path), u.canAct)), [
        (_same(file.path), false),
      ]);
      nb.questioner = (_, _) async => true;
      await expectLater(
        nb.keepUnfinishedSave(file.path),
        throwsA(isA<NotebookException>()),
      );
      await expectLater(
        nb.deleteUnfinishedSave(file.path),
        throwsA(isA<NotebookException>()),
      );
      expect(file.readAsStringSync(), _more);
    }

    test('without the recovery lock', () async {
      page().writeAsStringSync(_old);
      temp().writeAsStringSync(_more);
      temp(at: _begun + 1).writeAsStringSync(_old);
      final nb = await start(
        lock: _HeldElsewhere(File('${w.root.path}/app/lock')),
      );
      await refused(nb, temp());
      expect(temp(at: _begun + 1).existsSync(), isTrue);
    });

    // A binder with one page, whose save was cut short.
    Future<(File, File)> inBinder() async {
      final nb = await start();
      await nb.addBinder(w.other.path);
      await nb.flush();
      w.crash(nb);
      page(_id, w.other).writeAsStringSync(_old);
      final same = temp(at: _begun + 1, dir: w.other)..writeAsStringSync(_old);
      return (temp(dir: w.other)..writeAsStringSync(_more), same);
    }

    Notebook downloadOnly() {
      final nb = Notebook(
        w.storeFor(w.pages),
        buildModules(),
        saveDelay: const Duration(hours: 1),
        bindersFile: w.settings,
        recoveryDirectory: w.rec,
        folderCheckInterval: Duration.zero,
        readOnlyRoots: [w.other.path],
      );
      w.opened.add(nb);
      return nb;
    }

    test('in a folder that is download only', () async {
      final (file, same) = await inBinder();
      final nb = downloadOnly();
      await nb.load();
      await nb.unfinishedIdleForTest;
      await refused(nb, file);
      expect(same.existsSync(), isTrue);
    });

    test('and one whose text a copy of the page holds is not listed', () async {
      final (file, _) = await inBinder();
      File('${w.other.path}/$_id-conflict-0a0b0c0d.canvas')
          .writeAsStringSync(_more);
      final nb = downloadOnly();
      await nb.load();
      await nb.unfinishedIdleForTest;
      expect(nb.unfinishedSaves, isEmpty);
      expect(file.existsSync(), isTrue);
    });

    test('in a folder that holds another binder now', () async {
      final (file, same) = await inBinder();
      final nb = await start();
      // Listed with actions, and one that holds the page's text is gone.
      expect(nb.unfinishedSaves.single.canAct, isTrue);
      expect(same.existsSync(), isFalse);
      File(
        '${w.other.path}/$binderFileName',
      ).writeAsStringSync(Binder.create(title: 'Other', color: 'blue').write());
      await nb.checkBinderFile('${w.other.path}/$binderFileName');
      expect(nb.binders.single.hold, isNotNull);
      await refused(nb, file);
    });
  });

  test('an encrypted box is byte-equal in the listed save, the page and after Keep both', () async {
    page().writeAsStringSync(_page([_sealed]));
    temp().writeAsStringSync(
      _page([_sealed, _note('00000000000000b1', 'only in the save')]),
    );
    final nb = await start();
    final u = nb.unfinishedSaves.single;
    for (final said in [u.title, u.when, u.tooltip]) {
      expect(
        said,
        isNot(
          anyOf(
            contains('only in the save'),
            contains('Encrypted'),
            contains('U0VB'),
          ),
        ),
      );
    }
    expect(temp().readAsStringSync(), contains(_sealed));
    await nb.keepUnfinishedSave(temp().path);
    expect(page().readAsStringSync(), contains(_sealed));
    expect(boxes('00000000000000b1'), 1);
    expect(hasConflicts(onDisk()), isFalse);
  });

  testWidgets(
    'its row names the page and the time, Delete asks, and Keep both adds it to the page',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      late Directory root;
      late Notebook nb;
      late File file, kept;
      await t.runAsync(() async {
        root = await Directory.systemTemp.createTemp('noted_unfinished');
        final pages = await Directory('${root.path}/pages').create();
        File('${pages.path}/$_id.canvas').writeAsStringSync(_old);
        kept = File('${pages.path}/./$_id.canvas.${_begun + 60000000}-0.tmp')
          ..writeAsStringSync(_since);
        file = File('${pages.path}/./$_id.canvas.$_begun-0.tmp')
          ..writeAsStringSync(_more);
        nb = Notebook(
          PageStore(pages),
          buildModules(),
          saveDelay: Duration.zero,
          bindersFile: File('${root.path}/binders.json'),
          recoveryDirectory: Directory('${root.path}/recovery'),
          folderCheckInterval: Duration.zero,
        );
        await nb.load();
        await nb.unfinishedIdleForTest;
      });
      await t.pumpWidget(NotedApp(notebook: nb));
      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 50));
          await t.runAsync(() => realIoPause(10));
        }
      }

      await settle();
      expect(find.text('Unfinished save of'), findsNWidgets(2));
      expect(find.text('"Plan"'), findsNWidgets(2));
      expect(find.textContaining('2023-11-1'), findsNWidgets(2));
      final when = nb.unfinishedSaves
          .firstWhere((u) => _same(u.path) == _same(file.path))
          .when;
      // The path as it is listed, which the row's keys have.
      String of(File f) => nb.unfinishedSaves
          .firstWhere((u) => _same(u.path) == _same(f.path))
          .path;
      expect(find.textContaining('only in the save'), findsNothing);
      expect(
        find.byKey(ValueKey('unfinished-save-keep-${of(file)}')),
        findsOneWidget,
      );
      await t.tap(find.byKey(ValueKey('unfinished-save-delete-${of(file)}')));
      await settle();
      expect(
        find.byKey(const ValueKey('trouble-question-deleteUnfinishedSave')),
        findsOneWidget,
      );
      expect(find.textContaining('"Plan" on $when'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('trouble-question-cancel')));
      await settle();
      expect(file.existsSync(), isTrue);
      await t.tap(find.byKey(ValueKey('unfinished-save-delete-${of(file)}')));
      await settle();
      await t.tap(find.byKey(const ValueKey('trouble-question-yes')));
      await settle();
      for (var i = 0; i < 100 && nb.unfinishedSaves.length > 1; i++) {
        await settle();
      }
      await settle();
      expect(file.existsSync(), isFalse);
      expect(find.textContaining('Unfinished save'), findsOneWidget);
      await t.tap(find.byKey(ValueKey('unfinished-save-keep-${of(kept)}')));
      // 18 turns on an idle computer.
      for (var i = 0; i < 100 && nb.unfinishedSaves.isNotEmpty; i++) {
        await settle();
      }
      await settle();
      expect(find.textContaining('Unfinished save'), findsNothing);
      expect(kept.existsSync(), isFalse);
      expect(
        File('${kept.parent.path}/$_id.canvas').readAsStringSync(),
        contains('only in the page'),
      );
      await t.pumpWidget(const SizedBox());
      await settleSaves(t, nb);
      await t.runAsync(() async {
        nb.dispose();
        await deleteTestFolder(root);
      });
    },
  );

  // The app's own font: the test font's letters are twice as wide.
  Future<void> loadInter() async {
    final inter = FontLoader('Inter');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      inter.addFont(rootBundle.load('assets/fonts/Inter/Inter-$weight.ttf'));
    }
    await inter.load();
  }

  for (final (width, scale) in [
    (1280.0, 1.0),
    (1280.0, 2.0),
    (390.0, 1.0),
    (390.0, 2.0),
  ]) {
    testWidgets(
      'two saves of a page with a long title are told apart by their times, $width wide, text $scale',
      (t) async {
        await loadInter();
        t.view.physicalSize = Size(width, 900);
        t.view.devicePixelRatio = 1;
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        const title = 'A long title that never fits on one line of the sidebar';
        late Directory root;
        late Notebook nb;
        await t.runAsync(() async {
          root = await Directory.systemTemp.createTemp('noted_unfinished');
          final pages = await Directory('${root.path}/pages').create();
          final file = '${pages.path}/$_id.canvas';
          final first = _note(
            '00000000000000a1',
            'first',
          ).replaceFirst('"height":60', '"height":300');
          File(file).writeAsStringSync(_page([first], title: title));
          for (final minutes in [0, 1]) {
            File('$file.${_begun + minutes * 60000000}-0.tmp')
                .writeAsStringSync(
                  _page([
                    first,
                    _note('00000000000000b1', 'later $minutes'),
                  ], title: title),
                );
          }
          nb = Notebook(
            PageStore(pages),
            buildModules(),
            saveDelay: Duration.zero,
            bindersFile: File('${root.path}/binders.json'),
            recoveryDirectory: Directory('${root.path}/recovery'),
            folderCheckInterval: Duration.zero,
          );
          await nb.load();
          await nb.unfinishedIdleForTest;
        });
        await t.pumpWidget(NotedApp(notebook: nb));
        await t.pumpAndSettle();
        if (width < 700) {
          await t.tap(find.byKey(const ValueKey('sidebar-menu')));
          await t.pumpAndSettle();
        }
        final muted = Theme.of(t.element(find.byType(Scaffold).first))
            .colorScheme
            .onSurfaceVariant;
        final wrong = <String>[], times = <String>{};
        for (final u in nb.unfinishedSaves) {
          final row = find.byKey(ValueKey('unfinished-save-${u.path}'));
          final time = RegExp(r'\d{4}-\d\d-\d\d \d\d:\d\d$');
          var whole = false;
          for (final p in t.renderObjectList<RenderParagraph>(
            find.descendant(of: row, matching: find.byType(RichText)),
          )) {
            final text = p.text.toPlainText();
            final color = p.text.style?.color;
            if (text.contains('save') || text.contains('title')) {
              if (color != muted) wrong.add('$text is $color');
            }
            final at = time.firstMatch(text);
            if (at == null) continue;
            times.add(at[0]!);
            whole =
                !p.didExceedMaxLines &&
                p
                    .getBoxesForSelection(
                      TextSelection(baseOffset: at.start, extentOffset: at.end),
                    )
                    .isNotEmpty;
          }
          if (!whole) wrong.add('${u.path}: the time is cut');
        }
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(const Offset(1, 1));
        await t.pumpAndSettle(); // rows are lower with a mouse
        for (final u in nb.unfinishedSaves) {
          await mouse.moveTo(
            t.getCenter(find.byKey(ValueKey('unfinished-save-${u.path}'))),
          );
          for (var i = 0; i < 4; i++) {
            await t.pump(const Duration(milliseconds: 500));
          }
          final tip = t.getRect(find.text(u.tooltip));
          for (final act in ['keep', 'delete']) {
            final button = t.getRect(
              find.byKey(ValueKey('unfinished-save-$act-${u.path}')),
            );
            if (tip.overlaps(button)) {
              wrong.add('the explanation $tip covers $act $button');
            }
          }
        }
        await mouse.removePointer();
        await t.pumpWidget(const SizedBox());
        await settleSaves(t, nb);
        await t.runAsync(() async {
          nb.dispose();
          await deleteTestFolder(root);
        });
        expect(wrong, isEmpty);
        expect(times, hasLength(2));
      },
    );
  }
}
