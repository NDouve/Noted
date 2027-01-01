// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessAbi, debugDatalessPaths, debugMarkDataless, debugResetDataless;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'support/coordination_support.dart';
import 'support/page_save.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('noted_store'));
  tearDown(() async => dir.delete(recursive: true));

  test('saves, scans, overwrites and loads pages', () async {
    final store = PageStore(dir);
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
    await store.save(page);
    // A second save replaces the existing file.
    await store.save(page.withMeta(page.meta.withTitle('Renamed')));

    final fresh = PageStore(dir);
    final entries = await fresh.scan();
    expect(entries.single, isA<ReadablePage>());
    expect((entries.single as ReadablePage).meta.title, 'Renamed');
    expect((await fresh.load('p1')).meta.title, 'Renamed');
    expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
  });

  test('reports unreadable files without touching them', () async {
    final bad = File('${dir.path}/broken.canvas')..writeAsStringSync('{oops');
    final entries = await PageStore(dir).scan();
    expect(entries.single, isA<UnreadablePage>());
    expect(bad.readAsStringSync(), '{oops');
  });

  test('deletes pages', () async {
    final store = PageStore(dir);
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: '', order: 0));
    await store.save(page);
    expect((await store.deleteIfUnchanged('p1', writePage(page))).deleted, isTrue);
    expect(await store.scan(), isEmpty);
  });

  test('an adopted file stays the one kept by later scans, until it is gone', () async {
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
    final text = writePage(page);
    final a = File('${dir.path}/a.canvas')..writeAsStringSync(text);
    final b = File('${dir.path}/b.canvas')..writeAsStringSync(text);
    final store = PageStore(dir)..adopt('p1', b.path);
    for (var i = 0; i < 2; i++) {
      final entries = await store.scan();
      expect(entries.whereType<ReadablePage>().single.path, endsWith('b.canvas'));
      expect(entries.whereType<UnreadablePage>().single.path, endsWith('a.canvas'));
      expect(store.pathFor('p1'), endsWith('b.canvas'));
    }
    b.deleteSync();
    final entries = await store.scan();
    expect(entries.whereType<ReadablePage>().single.path, endsWith('a.canvas'));
    expect(a.readAsStringSync(), text);
  });

  group('an adopted file that cannot be ranked as its page', () {
    String textOf(String id, String title) =>
        writePage(NotedPage.create(PageMeta.create(id: id, title: title, order: 0)));

    for (final locked in [false, true]) {
      test(
        locked
            ? 'one that is locked during the scan stays the page file; the other is a duplicate'
            : 'one that is truncated during the scan stays the page file; the other is a duplicate',
        () async {
          final text = textOf('p1', 'One');
          File('${dir.path}/a.canvas').writeAsStringSync(text);
          final b = File('${dir.path}/b.canvas')..writeAsStringSync(text);
          final store = PageStore(dir)..adopt('p1', b.path);
          RandomAccessFile? raf;
          if (locked) {
            raf = b.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
          } else {
            b.writeAsStringSync(text.substring(0, text.length ~/ 2));
          }
          try {
            for (var i = 0; i < 2; i++) {
              final entries = await store.scan();
              expect(entries.whereType<ReadablePage>(), isEmpty);
              expect(store.pathFor('p1'), endsWith('b.canvas'));
              final bad = {for (final u in entries.whereType<UnreadablePage>()) u.path.split(RegExp(r'[\\/]')).last: u.reason};
              expect(bad['a.canvas'], 'duplicate page id p1');
              expect(bad.containsKey('b.canvas'), isTrue);
              expect(store.releasedAdoptions, isEmpty);
            }
          } finally {
            raf?.unlockSync();
            raf?.closeSync();
          }
          // Readable again: the chosen file is the page's.
          b.writeAsStringSync(text);
          final entries = await store.scan();
          expect(entries.whereType<ReadablePage>().single.path, endsWith('b.canvas'));
        },
        skip: locked && !Platform.isWindows ? 'byte-range locks only block reads on Windows' : null,
      );
    }

    test('one that holds another page is reported, not ranked, and keeps the adoption', () async {
      final a = File('${dir.path}/a.canvas')..writeAsStringSync(textOf('p1', 'One'));
      final b = File('${dir.path}/b.canvas')..writeAsStringSync(textOf('p2', 'Two'));
      final store = PageStore(dir)..adopt('p1', b.path);
      for (var i = 0; i < 2; i++) {
        final entries = await store.scan();
        expect(entries.whereType<ReadablePage>().map((e) => e.path.split(RegExp(r'[\\/]')).last).toSet(), {
          'a.canvas',
          'b.canvas',
        });
        expect(store.pathFor('p1'), endsWith('a.canvas'));
        expect(store.pathFor('p2'), endsWith('b.canvas'));
        expect(store.releasedAdoptions, {'p1': b.path});
      }
      // The caller decides: the store keeps the adoption until it is let go.
      store.unadopt('p1');
      await store.scan();
      expect(store.releasedAdoptions, isEmpty);
      expect(a.existsSync(), isTrue);
    });

    test('load refuses a file that holds another page', () async {
      final store = PageStore(dir);
      File('${dir.path}/p1.canvas').writeAsStringSync(textOf('p2', 'Two'));
      await expectLater(store.load('p1'), throwsA(isA<PageFormatException>()));
      File('${dir.path}/p1.canvas').writeAsStringSync(textOf('p1', 'One'));
      expect((await store.load('p1')).meta.title, 'One');
    });
  });

  test('a page keeps its file while a scan reads the folder', () async {
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
    File('${dir.path}/Named.canvas').writeAsStringSync(writePage(page));
    final store = PageStore(dir);
    await store.scan();
    expect(store.pathFor('p1'), endsWith('Named.canvas'), reason: 'set-up');
    final during = <String>[];
    await store.scan(stamps: true, afterFileRead: (_) => during.add(store.pathFor('p1')));
    expect(during.single, endsWith('Named.canvas'));
  });

  test('a file adopted while a scan reads the folder, which did not list it, is the one kept', () async {
    File('${dir.path}/other.canvas')
        .writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: 'p2', title: 'Two', order: 0))));
    final store = PageStore(dir);
    final late = '${dir.path}/Late.canvas';
    await store.scan(
      stamps: true,
      afterFileRead: (_) {
        File(late).writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0))));
        store.adopt('p1', late);
      },
    );
    expect(store.pathFor('p1'), late);
  });

  group('a page placed while a scan reads the folder', () {
    late PageStore store;
    late String old, named;
    String text(String title, {String id = 'p1'}) => writePage(NotedPage.create(PageMeta.create(id: id, title: title, order: 0)));

    setUp(() {
      store = PageStore(dir);
      old = '${dir.path}/p1.canvas';
      named = '${dir.path}/Named.canvas';
      File(old).writeAsStringSync(text('One'));
    });

    // A scan in which [then] runs once `p1.canvas` was read.
    Future<List<PageEntry>> scanning(void Function() then) {
      var ran = false;
      return store.scan(
        stamps: true,
        afterFileRead: (path) {
          if (ran || !path.endsWith('p1.canvas')) return;
          ran = true;
          then();
        },
      );
    }

    test('keeps its new file, in the next scan too', () async {
      await scanning(() {
        File(old).renameSync(named);
        store.place('p1', named);
      });
      expect(store.pathFor('p1'), named);
      String? during;
      await store.scan(stamps: true, afterFileRead: (_) => during = store.pathFor('p1'));
      // Read from the folder now, which on Windows spells it with '\'.
      String? spelled(String? path) => path?.replaceAll(RegExp(r'[/\\]+'), '/');
      expect((spelled(during), spelled(store.pathFor('p1'))), (spelled(named), spelled(named)));
      expect(store.adoptionOf('p1'), isNull, reason: 'placed, not chosen');
    });

    test('keeps it over another file of its id that was read', () async {
      await scanning(() {
        File(old).copySync(named);
        File(old).writeAsStringSync(text('Another'));
        store.place('p1', named);
      });
      expect(store.pathFor('p1'), named);
    });

    test('and whose new file was read as well: it is the one listed, the other one is a duplicate', () async {
      File(named).writeAsStringSync(text('One'));
      final entries = await scanning(() => store.place('p1', named));
      expect(store.pathFor('p1'), named);
      expect(entries.whereType<ReadablePage>().map((e) => e.path), [endsWith('Named.canvas')]);
      expect(entries.whereType<UnreadablePage>().map((e) => e.path), [endsWith('p1.canvas')]);
    });

    test('and whose file is gone again before the scan ends: the file does not come back', () async {
      await scanning(() {
        File(old).copySync(named);
        store.place('p1', named);
        File(named).deleteSync();
      });
      expect(store.pathFor('p1'), endsWith('p1.canvas'));
    });

    test('and is moved again before the scan ends: the last file counts', () async {
      final last = '${dir.path}/Last.canvas';
      await scanning(() {
        File(old).renameSync(named);
        store.place('p1', named);
        File(named).renameSync(last);
        store.place('p1', last);
      });
      expect(store.pathFor('p1'), last);
    });

    test('and whose new file the scan reads as another page: not that file', () async {
      File(named).writeAsStringSync(text('Two', id: 'p2'));
      await scanning(() => store.place('p1', named));
      expect(store.pathFor('p1'), endsWith('p1.canvas'));
      expect(store.pathFor('p2'), endsWith('Named.canvas'));
    });

    test('and that has a chosen file: the choice stays, before and after', () async {
      final chosen = '${dir.path}/Chosen.canvas';
      File(chosen).writeAsStringSync(text('Chosen'));
      File(named).writeAsStringSync(text('Another'));
      store.adopt('p1', chosen);
      await scanning(() => store.place('p1', named));
      expect(store.adoptionOf('p1'), chosen);
      expect(store.pathFor('p1'), endsWith('Chosen.canvas'));
    });

    test('and whose chosen file was gone, and is back before the scan ends: the choice counts', () async {
      final chosen = '${dir.path}/Chosen.canvas';
      store.adopt('p1', chosen);
      await scanning(() {
        File(old).copySync(named);
        store.place('p1', named);
        File(old).copySync(chosen);
      });
      expect(store.adoptionOf('p1'), chosen);
      expect(store.pathFor('p1'), chosen);
      await store.scan();
      expect(store.pathFor('p1'), endsWith('Chosen.canvas'));
    });

    test('and whose chosen file goes after it was read: the new file counts, the choice stays', () async {
      final chosen = '${dir.path}/Chosen.canvas';
      File(chosen).writeAsStringSync(text('Chosen'));
      store.adopt('p1', chosen);
      final seen = <String>[];
      await store.scan(
        stamps: true,
        afterFileRead: (path) {
          seen.add(path);
          if (seen.length < 2) return;
          File(chosen).renameSync(named);
          store.place('p1', named);
        },
      );
      expect(seen, hasLength(2), reason: 'set-up');
      expect((store.pathFor('p1'), store.adoptionOf('p1')), (named, chosen));
    });

    for (final sweep in [true, false]) {
      test('and one placed before the scan got to read (sweep: $sweep): the new file counts', () async {
        File(named).writeAsStringSync(text('One'));
        final scan = store.scan(sweep: sweep, registered: {'p1': old});
        store.place('p1', named);
        await scan;
        expect(store.pathFor('p1'), endsWith('Named.canvas'));
      });
    }

    test('and one placed before the scan began: the scan decides, as the caller has it registered', () async {
      File(named).writeAsStringSync(text('Another'));
      store.place('p1', named);
      await store.scan(registered: {'p1': old});
      expect(store.pathFor('p1'), endsWith('p1.canvas'));
    });

    test('a choice made after it, during the same scan, counts; taken back, neither does', () async {
      final chosen = '${dir.path}/Chosen.canvas';
      await scanning(() {
        File(old).copySync(named);
        File(old).copySync(chosen);
        store.place('p1', named);
        store.adopt('p1', chosen);
      });
      expect((store.adoptionOf('p1'), store.pathFor('p1')), (chosen, chosen));
      store.unadopt('p1');
      File(named).deleteSync();
      File(chosen).deleteSync();
      await scanning(() {
        File(old).copySync(named);
        File(old).copySync(chosen);
        store.place('p1', named);
        store.adopt('p1', chosen);
        store.unadopt('p1');
      });
      expect(store.adoptionOf('p1'), isNull);
      expect(store.pathFor('p1'), endsWith('p1.canvas'), reason: 'as the scan ranks them');
    });
  });

  test('a page is placed at once; a chosen file stays the page\'s while it is there, and chosen when it is not', () {
    final store = PageStore(dir);
    final named = '${dir.path}/Named.canvas', chosen = '${dir.path}/Chosen.canvas';
    File(chosen).writeAsStringSync('');
    store.place('p1', named);
    expect((store.pathFor('p1'), store.adoptionOf('p1')), (named, null));
    store.adopt('p1', chosen);
    store.place('p1', named);
    expect((store.pathFor('p1'), store.adoptionOf('p1')), (chosen, chosen));
    File(chosen).deleteSync();
    store.place('p1', named);
    expect((store.pathFor('p1'), store.adoptionOf('p1')), (named, chosen));
  });

  test('unadopt forgets the choice', () async {
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
    final text = writePage(page);
    File('${dir.path}/a.canvas').writeAsStringSync(text);
    File('${dir.path}/b.canvas').writeAsStringSync(text);
    final store = PageStore(dir)..adopt('p1', '${dir.path}/b.canvas');
    expect((await store.scan()).whereType<ReadablePage>().single.path, endsWith('b.canvas'));
    store.unadopt('p1');
    // Listing order decides again: only that exactly one file is kept.
    final entries = await store.scan();
    expect(entries.whereType<ReadablePage>(), hasLength(1));
    expect(entries.whereType<UnreadablePage>(), hasLength(1));
  });

  group('which same-id file is the page does not depend on the listing order', () {
    String text(String id) => writePage(NotedPage.create(PageMeta.create(id: id, title: 'T', order: 0)));
    File put(String name, String id) => File('${dir.path}/$name')..writeAsStringSync(text(id));
    String base(String path) => path.split(RegExp(r'[\\/]')).last;

    for (final other in ['copy.canvas', '!first.canvas', 'a b.canvas']) {
      for (final reversed in [false, true]) {
        test('<id>.canvas beats $other, listed ${reversed ? 'last' : 'first'}', () async {
          put('p1.canvas', 'p1');
          put(other, 'p1');
          final store = PageStore(_OrderedDirectory(dir, (names) => reversed ? names.reversed.toList() : names));
          final entries = await store.scan();
          expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['p1.canvas']);
          expect(entries.whereType<UnreadablePage>().map((e) => '${base(e.path)}: ${e.reason}'), [
            '$other: duplicate page id p1',
          ]);
          expect(base(store.pathFor('p1')), 'p1.canvas');
        });
      }
    }

    // Both orders, with the other file listed first and last.
    for (final otherFirst in [true, false]) {
      test('an adopted other file still wins (other listed ${otherFirst ? 'first' : 'last'})', () async {
        put('p1.canvas', 'p1');
        final b = put('zz.canvas', 'p1');
        final store = PageStore(
          _OrderedDirectory(dir, (names) {
            final o = names.where((n) => n == 'zz.canvas').toList();
            final r = names.where((n) => n != 'zz.canvas').toList();
            return otherFirst ? [...o, ...r] : [...r, ...o];
          }),
        )..adopt('p1', b.path);
        final entries = await store.scan();
        expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['zz.canvas']);
        expect(entries.whereType<UnreadablePage>().map((e) => base(e.path)), ['p1.canvas']);
      });
    }

    test('a conflict-copy-named file is still a copy, in either order', () async {
      put('p1.canvas', 'p1');
      put('p1 (1).canvas', 'p1');
      put('other.canvas', 'p1');
      for (final reversed in [false, true]) {
        final store = PageStore(_OrderedDirectory(dir, (names) => reversed ? names.reversed.toList() : names));
        final entries = await store.scan();
        expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['p1.canvas']);
        expect(entries.whereType<ConflictCopyPage>().map((e) => base(e.path)), ['p1 (1).canvas']);
        expect(entries.whereType<UnreadablePage>().map((e) => base(e.path)), ['other.canvas']);
      }
    });

    test('with no file named for the id, listing order still decides', () async {
      put('a.canvas', 'p1');
      put('b.canvas', 'p1');
      for (final reversed in [false, true]) {
        final store = PageStore(_OrderedDirectory(dir, (names) => reversed ? names.reversed.toList() : names));
        final entries = await store.scan();
        expect(entries.whereType<ReadablePage>().single.path, endsWith(reversed ? 'b.canvas' : 'a.canvas'));
      }
    });

    group('a registration passed to scan ranks before <id>.canvas', () {
      Future<List<PageEntry>> scanWith(bool reversed, Map<String, String> registered) => PageStore(
        _OrderedDirectory(dir, (names) => reversed ? names.reversed.toList() : names),
      ).scan(registered: registered);

      for (final reversed in [false, true]) {
        test('the registered file beats <id>.canvas (${reversed ? 'reversed' : 'sorted'} listing)', () async {
          put('p1.canvas', 'p1');
          final x = put('0notes.canvas', 'p1');
          final entries = await scanWith(reversed, {'p1': x.path});
          expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['0notes.canvas']);
          expect(entries.whereType<UnreadablePage>().map((e) => '${base(e.path)}: ${e.reason}'), [
            'p1.canvas: duplicate page id p1',
          ]);
        });

        test('a registered path that no longer holds the id does not count (${reversed ? 'reversed' : 'sorted'})', () async {
          put('p1.canvas', 'p1');
          final x = put('0notes.canvas', 'p2');
          final entries = await scanWith(reversed, {'p1': x.path});
          expect(entries.whereType<ReadablePage>().map((e) => base(e.path)).toSet(), {'p1.canvas', '0notes.canvas'});
          // A registered file that is gone does not count either.
          final gone = await scanWith(reversed, {'p1': '${dir.path}/gone.canvas'});
          expect(gone.whereType<ReadablePage>().map((e) => base(e.path)).toSet(), {'p1.canvas', '0notes.canvas'});
        });
      }

      test('a registered path named as a conflict copy stays a copy; <id>.canvas is the page', () async {
        put('p1.canvas', 'p1');
        final x = put('p1 (1).canvas', 'p1');
        for (final reversed in [false, true]) {
          final entries = await scanWith(reversed, {'p1': x.path});
          expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['p1.canvas']);
          expect(entries.whereType<ConflictCopyPage>().map((e) => base(e.path)), ['p1 (1).canvas']);
        }
      });

      test('a registered path in another folder is ignored', () async {
        put('p1.canvas', 'p1');
        put('0notes.canvas', 'p1');
        final elsewhere = await Directory.systemTemp.createTemp('noted_elsewhere');
        addTearDown(() => elsewhere.delete(recursive: true));
        final entries = await scanWith(false, {'p1': '${elsewhere.path}/0notes.canvas'});
        expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['p1.canvas']);
      });

      test('an adopted file still beats the registered one, and nothing is remembered', () async {
        put('p1.canvas', 'p1');
        final x = put('0notes.canvas', 'p1');
        final b = put('zz.canvas', 'p1');
        final store = PageStore(dir)..adopt('p1', b.path);
        final entries = await store.scan(registered: {'p1': x.path});
        expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['zz.canvas']);
        store.unadopt('p1');
        final again = await store.scan();
        expect(again.whereType<ReadablePage>().map((e) => base(e.path)), ['p1.canvas']);
      });
    });

    test('<id>.canvas is matched without case on Windows', () async {
      put('P1.canvas', 'p1');
      put('a.canvas', 'p1');
      for (final reversed in [false, true]) {
        final entries = await PageStore(
          _OrderedDirectory(dir, (names) => reversed ? names.reversed.toList() : names),
        ).scan();
        expect(entries.whereType<ReadablePage>().map((e) => base(e.path)), ['P1.canvas']);
      }
    }, skip: Platform.isWindows ? false : 'file names are case-sensitive here');
  });

  group('scan flags (binder discovery)', () {
    test('createFolder: false on a missing folder fails and creates nothing', () async {
      final missing = Directory('${dir.path}/nope');
      await expectLater(PageStore(missing).scan(createFolder: false), throwsA(isA<FileSystemException>()));
      expect(missing.existsSync(), isFalse);
      // Control: the default still creates the folder.
      expect(await PageStore(missing).scan(), isEmpty);
      expect(missing.existsSync(), isTrue);
    });

    test('sweep: false leaves set-aside files where they are', () async {
      final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      final aside = File('${dir.path}/p1.canvas.1a2b.cas-old')..writeAsStringSync(writePage(page));
      final entries = await PageStore(dir).scan(sweep: false);
      expect(aside.existsSync(), isTrue);
      expect(File('${dir.path}/p1.canvas').existsSync(), isFalse);
      expect(File(entries.whereType<UnreadablePage>().single.path).uri, aside.uri);
      // Control: the default sweep puts it back.
      await PageStore(dir).scan();
      expect(aside.existsSync(), isFalse);
      expect(File('${dir.path}/p1.canvas').existsSync(), isTrue);
    });
  });

  group('provider conflict-copy names', () {
    String text(String id, {String title = 'T'}) =>
        writePage(NotedPage.create(PageMeta.create(id: id, title: title, order: 0)));
    File put(String name, String id) => File('${dir.path}/$name')..writeAsStringSync(text(id));

    test('a same-id Finder-style or Drive-style name is a copy, not a duplicate', () async {
      put('p1.canvas', 'p1');
      put('p1 2.canvas', 'p1');
      put('p1 (1).canvas', 'p1');
      final entries = await PageStore(dir).scan();
      expect(entries.whereType<ConflictCopyPage>(), hasLength(2));
      expect(entries.whereType<UnreadablePage>(), isEmpty);
      expect(entries.whereType<ReadablePage>().single.path, endsWith('p1.canvas'));
    });

    test('a chain with a missing middle file roots at the original', () async {
      put('p1.canvas', 'p1');
      put('p1-HOST (1).canvas', 'p1');
      final entries = await PageStore(dir).scan();
      expect(entries.whereType<ConflictCopyPage>().single.originalPath, endsWith('p1.canvas'));
    });

    test('a chosen file is never a copy, and copies of it root at it', () async {
      put('p1.canvas', 'p1');
      final b = put('p1 2.canvas', 'p1');
      put('p1 2 (1).canvas', 'p1');
      final store = PageStore(dir)..adopt('p1', b.path);
      final entries = await store.scan();
      expect(entries.whereType<ReadablePage>().single.path, endsWith('p1 2.canvas'));
      final copy = entries.whereType<ConflictCopyPage>().single;
      expect(copy.path, endsWith('p1 2 (1).canvas'));
      expect(copy.originalPath, endsWith('p1 2.canvas'));
      // p1.canvas is a plain duplicate of the chosen file.
      expect(entries.whereType<UnreadablePage>().single.path, endsWith('p1.canvas'));
    });

    test('findConflictOriginal: preferred file wins, is never a copy, and chains', () async {
      put('p1.canvas', 'p1');
      final b = put('p1 2.canvas', 'p1');
      final c = put('p1 2 (1).canvas', 'p1');
      final page = readPage(c.readAsStringSync());
      expect(await PageStore.findConflictOriginal(c.path, page), endsWith('p1.canvas'));
      expect(await PageStore.findConflictOriginal(c.path, page, preferred: b.path), endsWith('p1 2.canvas'));
      expect(await PageStore.findConflictOriginal(b.path, page, preferred: b.path), isNull);
      expect(await PageStore.findConflictOriginal(b.path, page), endsWith('p1.canvas'));
    });

    test('findConflictOriginal: a missing middle file still finds the original', () async {
      put('p1.canvas', 'p1');
      final c = put('p1-HOST (1).canvas', 'p1');
      expect(await PageStore.findConflictOriginal(c.path, readPage(c.readAsStringSync())), endsWith('p1.canvas'));
    });

    test('a candidate with another page id is skipped', () async {
      put('p1.canvas', 'other');
      final c = put('p1 (1).canvas', 'p1');
      expect(await PageStore.findConflictOriginal(c.path, readPage(c.readAsStringSync())), isNull);
    });

    test('a file named like a copy with no original is a plain page', () async {
      put('p1 2.canvas', 'p1');
      put('p1 (1).canvas', 'p1');
      final entries = await PageStore(dir).scan();
      // Neither is a copy of an existing file; the second is a duplicate.
      expect(entries.whereType<ConflictCopyPage>(), isEmpty);
      expect(entries.whereType<ReadablePage>(), hasLength(1));
    });

    test('a lone copy-shaped file is a readable page', () async {
      put('p1 2.canvas', 'p1');
      final entries = await PageStore(dir).scan();
      expect(entries.single, isA<ReadablePage>());
    });

    test('older ownCloud names are copies', () async {
      put('p1.canvas', 'p1');
      put('p1_conflict-20180410-093612.canvas', 'p1');
      final entries = await PageStore(dir).scan();
      expect(entries.whereType<ConflictCopyPage>().single.originalPath, endsWith('p1.canvas'));
      final c = File('${dir.path}/p1_conflict-20180410-093612.canvas');
      expect(await PageStore.findConflictOriginal(c.path, readPage(c.readAsStringSync())), endsWith('p1.canvas'));
    });

    test('findConflictOriginal compares the preferred path as an absolute path with either separator', () async {
      final b = put('p1 2.canvas', 'p1');
      put('p1.canvas', 'p1');
      final c = put('p1 2 (1).canvas', 'p1');
      final page = readPage(c.readAsStringSync());
      final swapped = Platform.isWindows ? b.path.replaceAll(r'\', '/') : b.path;
      final mixed = Platform.isWindows ? b.path.toUpperCase() : b.path;
      for (final pref in [swapped, mixed]) {
        expect(await PageStore.findConflictOriginal(c.path, page, preferred: pref), endsWith('p1 2.canvas'));
        expect(await PageStore.findConflictOriginal(b.path, page, preferred: pref), isNull);
      }
      final before = Directory.current;
      Directory.current = dir;
      try {
        expect(await PageStore.findConflictOriginal(c.path, page, preferred: 'p1 2.canvas'), endsWith('p1 2.canvas'));
        expect(await PageStore.findConflictOriginal('p1 2.canvas', page, preferred: b.path), isNull);
        expect(await PageStore.findConflictOriginal('./p1 2 (1).canvas', page, preferred: './p1 2.canvas'), endsWith('p1 2.canvas'));
      } finally {
        Directory.current = before;
      }
    });

    test('findConflictOriginal collapses . and .. segments in the paths it compares', () async {
      final b = put('p1 2.canvas', 'p1');
      put('p1.canvas', 'p1');
      final c = put('p1 2 (1).canvas', 'p1');
      final page = readPage(c.readAsStringSync());
      final sep = Platform.pathSeparator;
      final dotted = '${dir.path}$sep.${sep}p1 2.canvas';
      final up = '${dir.path}${sep}x$sep..${sep}p1 2.canvas';
      for (final pref in [dotted, up]) {
        // the self check
        expect(await PageStore.findConflictOriginal(b.path, page, preferred: pref), isNull);
        // the preferred candidate
        expect(await PageStore.findConflictOriginal(c.path, page, preferred: pref), endsWith('p1 2.canvas'));
      }
      // and the copy path spelled with the segments
      expect(await PageStore.findConflictOriginal(dotted, page, preferred: b.path), isNull);
      expect(await PageStore.findConflictOriginal(up, page, preferred: b.path), isNull);
    });

    group('lookupConflictOriginal', () {
      NotedPage pageOf(File f) => readPage(f.readAsStringSync());
      Future<ConflictOriginal> look(File c, {String? preferred}) =>
          PageStore.lookupConflictOriginal(c.path, pageOf(c), preferred: preferred);

      test('found, and none for no file or another id', () async {
        final c = put('p1 (1).canvas', 'p1');
        expect(await look(c), isA<NoOriginal>());
        put('p1.canvas', 'other');
        expect(await look(c), isA<NoOriginal>());
        put('p1.canvas', 'p1');
        expect((await look(c) as OriginalFound).path, endsWith('p1.canvas'));
      });

      test('uncertain: a failed read, bytes that are not UTF-8, a bad page', () async {
        final c = put('p1 (1).canvas', 'p1');
        final o = File('${dir.path}/p1.canvas');
        o.writeAsBytesSync([0xff, 0xfe, 0x00, 0xc3]);
        expect(await look(c), isA<OriginalUncertain>());
        o.writeAsStringSync('{oops');
        expect(await look(c), isA<OriginalUncertain>());
        o.writeAsStringSync('');
        expect(await look(c), isA<OriginalUncertain>());
        o.deleteSync();
        Directory(o.path).createSync(); // a read that fails
        final r = await look(c);
        expect(r, isA<OriginalUncertain>());
        expect((r as OriginalUncertain).path, endsWith('p1.canvas'));
        expect(await PageStore.findConflictOriginal(c.path, pageOf(c)), isNull);
      });

      test('uncertain: the preferred file, with another candidate found', () async {
        put('p1.canvas', 'p1');
        final b = put('p1 2.canvas', 'p1');
        final c = put('p1 2 (1).canvas', 'p1');
        expect(await look(c, preferred: b.path), isA<OriginalFound>());
        b.writeAsStringSync('{oops');
        final r = await look(c, preferred: b.path);
        expect(r, isA<OriginalUncertain>());
        expect((r as OriginalUncertain).path, endsWith('p1 2.canvas'));
      });

      test('uncertain: a shorter stem before a found longer one', () async {
        // The shortest stem is tried first: it may be the true end of the chain.
        final c = put('p1 2 (1).canvas', 'p1');
        File('${dir.path}/p1.canvas').writeAsStringSync('{oops');
        put('p1 2.canvas', 'p1');
        final r = await look(c);
        expect(r, isA<OriginalUncertain>());
        expect((r as OriginalUncertain).path, endsWith('p1.canvas'));
        // Without the damaged file the longer stem is found.
        put('p1.canvas', 'other');
        expect((await look(c) as OriginalFound).path, endsWith('p1 2.canvas'));
      });

      test('an uncertain shorter stem does not end the lookup before the chosen file is considered', () async {
        File('${dir.path}/p1.canvas').writeAsStringSync('{oops');
        put('p1 2.canvas', 'p1');
        final chosen = put('p1 2 (1).canvas', 'p1');
        final c = put('p1 2 (1) (2).canvas', 'p1');
        final r = await look(c, preferred: chosen.path);
        expect((r as OriginalFound).path, endsWith('p1 2 (1).canvas'));
        // Without the chosen file found, the earlier uncertain one is the answer.
        chosen.deleteSync();
        expect(await look(c, preferred: chosen.path), isA<OriginalUncertain>());
      });

      test('a not-downloaded original is uncertain (the seam, no throw)', () async {
        final c = put('p1 (1).canvas', 'p1');
        final o = put('p1.canvas', 'p1');
        debugMarkDataless(o.path);
        addTearDown(() {
          debugResetDataless();
          debugDatalessPaths = null;
        });
        final r = await look(c);
        expect(r, isA<OriginalUncertain>());
        expect((r as OriginalUncertain).path, endsWith('p1.canvas'));
      });

      test('findConflictOriginal still skips what can not be told and returns the readable match', () async {
        File('${dir.path}/p1.canvas').writeAsStringSync('{oops');
        final b = put('p1 2.canvas', 'p1');
        final c = put('p1 2 (1).canvas', 'p1');
        final page = pageOf(c);
        expect(await PageStore.findConflictOriginal(c.path, page), endsWith('p1 2.canvas'));
        // An unreadable preferred file is skipped too.
        b.writeAsStringSync('{oops');
        put('p1.canvas', 'p1');
        expect(await PageStore.findConflictOriginal(c.path, page, preferred: b.path), endsWith('p1.canvas'));
        expect(await look(c, preferred: b.path), isA<OriginalUncertain>());
      });
    });
  });
  group('moveTo', () {
    late Directory other;
    setUp(() async => other = await Directory.systemTemp.createTemp('noted_store_to'));
    tearDown(() async => other.delete(recursive: true));

    NotedPage page(String id, [String title = '']) => NotedPage.create(PageMeta.create(id: id, title: title, order: 0));

    test('moves the file by name, and the target store reads it', () async {
      final from = PageStore(dir), to = PageStore(other);
      await from.save(page('p1', 'One'));
      final bytes = File(from.pathFor('p1')).readAsBytesSync();
      final oldPath = from.pathFor('p1');
      expect(await from.moveTo('p1', to), MoveOutcome.moved);
      expect(File(oldPath).existsSync(), isFalse);
      expect(File(to.pathFor('p1')).readAsBytesSync(), bytes);
      expect(File(to.pathFor('p1')).parent.path, other.path);
      expect((await to.load('p1')).meta.title, 'One');
    });

    test('keeps the file stamp (a rename does not change it)', () async {
      final from = PageStore(dir), to = PageStore(other);
      await from.save(page('p1'));
      final before = fileStamp(from.pathFor('p1'));
      await from.moveTo('p1', to);
      expect(fileStamp(to.pathFor('p1')), before);
    });

    test('drops the source path and adoption', () async {
      final from = PageStore(dir), to = PageStore(other);
      final text = writePage(page('p1'));
      File('${dir.path}/chosen.canvas').writeAsStringSync(text);
      from.adopt('p1', '${dir.path}/chosen.canvas');
      expect(await from.moveTo('p1', to), MoveOutcome.moved);
      // The chosen name travels with the file.
      expect(File('${other.path}/chosen.canvas').existsSync(), isTrue);
      expect(to.pathFor('p1'), '${other.path}${Platform.pathSeparator}chosen.canvas');
      // The source forgot it: its path is the default again and a scan does not list it.
      expect(from.pathFor('p1'), '${dir.path}${Platform.pathSeparator}p1.canvas');
      expect(await from.scan(), isEmpty);
      File('${dir.path}/other.canvas').writeAsStringSync(text);
      expect((await from.scan()).whereType<ReadablePage>().single.path, endsWith('other.canvas'));
    });

    test('an adoption the target store held for another file is dropped', () async {
      final from = PageStore(dir), to = PageStore(other);
      final text = writePage(page('p1'));
      // A conflict-copy name, so the outcome doesn't depend on listing order:
      // unadopted it is a copy of p1.canvas; still adopted it would be the page.
      File('${other.path}/p1 (1).canvas').writeAsStringSync(text);
      to.adopt('p1', '${other.path}/p1 (1).canvas');
      await from.save(page('p1', 'Source'));
      // The target holds p1 under another name, so p1.canvas is free there.
      expect(await from.moveTo('p1', to), MoveOutcome.moved);
      expect(to.pathFor('p1'), '${other.path}${Platform.pathSeparator}p1.canvas');
      // Unadopted: a scan lists both files and ranks them, not the old choice.
      final scanned = await to.scan();
      expect(scanned.whereType<UnreadablePage>(), isEmpty);
      expect(scanned.whereType<ReadablePage>().single.path, endsWith('p1.canvas'));
      final copy = scanned.whereType<ConflictCopyPage>().single;
      expect(copy.path, endsWith('p1 (1).canvas'));
      expect(copy.originalPath, endsWith('p1.canvas'));
    });

    test('a file at the target is targetExists: nothing moves, nothing changes', () async {
      final from = PageStore(dir), to = PageStore(other);
      await from.save(page('p1', 'Source'));
      await to.save(page('p1', 'Target'));
      final src = File(from.pathFor('p1')).readAsBytesSync();
      final dst = File(to.pathFor('p1')).readAsBytesSync();
      expect(await from.moveTo('p1', to), MoveOutcome.targetExists);
      expect(File(from.pathFor('p1')).readAsBytesSync(), src);
      expect(File(to.pathFor('p1')).readAsBytesSync(), dst);
      expect((await from.load('p1')).meta.title, 'Source');
    });

    test('a target made at the call is not replaced', () async {
      final from = PageStore(dir), to = PageStore(other);
      await from.save(page('p1', 'Source'));
      final outcome = await from.moveTo('p1', to, beforeOsCall: () => File('${other.path}/p1.canvas').writeAsStringSync('theirs'));
      expect(outcome, MoveOutcome.targetExists);
      expect(File('${other.path}/p1.canvas').readAsStringSync(), 'theirs');
      expect((await from.load('p1')).meta.title, 'Source');
    });

    test('a missing source file throws', () async {
      await expectLater(() => PageStore(dir).moveTo('nope', PageStore(other)), throwsA(isA<FileSystemException>()));
    });
  });

  group('the folder create of scan goes through the coordinator (N4, C2)', () {
    late Directory made;
    late RecordingCoordinator c;

    setUp(() {
      made = Directory('${dir.path}/pages');
      c = RecordingCoordinator();
      registerCoordinator(dir.resolveSymbolicLinksSync(), c);
    });
    tearDown(() => unregisterCoordinator(dir.resolveSymbolicLinksSync()));

    test('a missing folder is one coordinated write on the folder that holds it', () async {
      await PageStore(made).scan();
      expect(made.existsSync(), isTrue);
      expect(c.calls, hasLength(1));
      expect(c.calls.single.intents.single.kind, CoordinationKind.write);
      expect(c.calls.single.intents.single.path, dir.path);
    });

    test('a folder that is there costs no coordinated call', () async {
      made.createSync();
      await PageStore(made).scan();
      expect(c.calls, isEmpty);
    });

    test('a refusal is a StorageBusy: the folder is not made', () async {
      c.refuse = StorageBusy(StorageBusyReason.coordination, [dir.path]);
      await expectLater(PageStore(made).scan(), throwsA(isA<StorageBusy>()));
      expect(made.existsSync(), isFalse);
    });

    test('saveNew publishes through the coordinator, naming the folder', () async {
      made.createSync();
      final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      expect(await PageStore(made).saveNew(page), isTrue);
      expect(c.calls, isNotEmpty);
      expect(c.calls.every((w) => w.intents.any((i) => i.kind == CoordinationKind.write)), isTrue);
    });

    for (final (name, code, sure) in [
      ('disk full', Platform.isWindows ? 112 : 28, true),
      ('an input/output error', Platform.isWindows ? 1117 : 5, false),
    ]) {
      test('saveNew whose publish meets $name: ${sure ? 'known not to be installed' : 'the error as it was'}, no file', () async {
        made.createSync();
        addTearDown(() {
          debugPublishAsAndroid = null;
          nonLinkPublisher = null;
        });
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) => throw FileSystemException(name, to, OSError('', code));
        final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
        await expectLater(
          PageStore(made).saveNew(page),
          throwsA(isA<FileSystemException>().having((e) => e is PublishNotInstalled, 'not installed', sure).having((e) => e.osError?.errorCode, 'code', code)),
        );
        expect(made.listSync(), isEmpty);
      });
    }

    group('saveNew with a guard (R-1, 0229, 0239)', () {
      NotedPage fresh() => NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      List<String> tmps() => made.listSync().map((e) => e.path).where((p) => p.endsWith('.tmp')).toList();

      test('a permission withdrawn during the coordination wait publishes nothing', () async {
        made.createSync();
        var allowed = true;
        var asked = 0;
        c.beforeBody = (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          allowed = false;
        };
        final ok = await PageStore(made).saveNew(
          fresh(),
          stillAllowed: () {
            asked++;
            return allowed;
          },
        );
        expect(ok, isFalse);
        expect(asked, 1, reason: 'asked once, after the wait');
        expect(File('${made.path}/p1.canvas').existsSync(), isFalse);
        expect(tmps(), isEmpty, reason: 'the temporary file is removed');
      });

      test('a guard that stays true publishes', () async {
        made.createSync();
        c.beforeBody = (_) => Future<void>.delayed(const Duration(milliseconds: 20));
        expect(await PageStore(made).saveNew(fresh(), stillAllowed: () => true), isTrue);
        expect(File('${made.path}/p1.canvas').existsSync(), isTrue);
        expect(tmps(), isEmpty);
      });

      test('a coordinator that refuses does not ask the guard', () async {
        made.createSync();
        c.refuse = StorageBusy(StorageBusyReason.coordination, [made.path]);
        var asked = 0;
        await expectLater(
          PageStore(made).saveNew(fresh(), stillAllowed: () => ++asked > 0),
          throwsA(isA<StorageBusy>()),
        );
        expect(asked, 0);
        expect(File('${made.path}/p1.canvas').existsSync(), isFalse);
      });

      test('a taken name is still false, with the other file untouched', () async {
        made.createSync();
        File('${made.path}/p1.canvas').writeAsStringSync('theirs');
        expect(await PageStore(made).saveNew(fresh(), stillAllowed: () => true), isFalse);
        expect(File('${made.path}/p1.canvas').readAsStringSync(), 'theirs');
        expect(tmps(), isEmpty);
      });
    });
  });

  group('files that are not downloaded', () {
    tearDown(() {
      debugDatalessAbi = null;
      debugResetDataless();
    });

    test('a stub is listed as the page file, still downloading, and is not a page', () async {
      final text = writePage(NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0)));
      File('${dir.path}/p2.canvas').writeAsStringSync(text.replaceAll('p1', 'p2'));
      File('${dir.path}/.p1.canvas.icloud').writeAsStringSync('');
      final store = PageStore(dir);
      final entries = await store.scan();
      expect(entries.whereType<ReadablePage>().single.path, endsWith('p2.canvas'));
      final waiting = entries.whereType<UnreadablePage>().single;
      expect(waiting.path, endsWith('p1.canvas'));
      expect(waiting.reason, stillDownloading);
      // Never absent: the load is busy, not a missing file.
      await expectLater(store.load('p1'), throwsA(isA<StorageBusy>()));
    });

    test('a stub beside its file is listed once, as the file', () async {
      final text = writePage(NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0)));
      File('${dir.path}/p1.canvas').writeAsStringSync(text);
      File('${dir.path}/.p1.canvas.icloud').writeAsStringSync('');
      final entries = await PageStore(dir).scan();
      expect(entries.single, isA<ReadablePage>());
    });

    test('copies beside a stub-only original are copies of it, never the page', () async {
      final text = writePage(NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0)));
      File('${dir.path}/.p1.canvas.icloud').writeAsStringSync('');
      File('${dir.path}/p1-recovered-0a1b2c3d.canvas').writeAsStringSync(text);
      File('${dir.path}/p1-icloud-4d5e6f70.canvas').writeAsStringSync(text);
      File('${dir.path}/p1 2.canvas').writeAsStringSync(text);
      final entries = await PageStore(dir).scan();
      expect(entries.whereType<ReadablePage>(), isEmpty, reason: 'no copy is taken for the page');
      expect(entries.whereType<UnreadablePage>().where((u) => u.reason == stillDownloading).single.path, endsWith('p1.canvas'));
      final waiting = entries.whereType<UnreadablePage>().where((u) => u.reason == PageStore.copyOfDatalessReason);
      expect(waiting.map((u) => u.path.split(RegExp(r'[\\/]')).last).toSet(), {
        'p1-recovered-0a1b2c3d.canvas',
        'p1-icloud-4d5e6f70.canvas',
        'p1 2.canvas',
      });
      // When the file arrives it is the page and the copies are its copies.
      File('${dir.path}/.p1.canvas.icloud').deleteSync();
      File('${dir.path}/p1.canvas').writeAsStringSync(text);
      final after = await PageStore(dir).scan();
      expect(after.whereType<ReadablePage>().single.path, endsWith('p1.canvas'));
      expect(after.whereType<ConflictCopyPage>(), hasLength(3));
      expect(after.whereType<UnreadablePage>(), isEmpty);
    });

    test('a copy of a copy beside a stub-only original waits too, and the chain resolves when the file arrives', () async {
      final base = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      final text = writePage(base);
      File('${dir.path}/.p1.canvas.icloud').writeAsStringSync('');
      File('${dir.path}/p1-icloud-aaaaaaaa.canvas').writeAsStringSync(text);
      File('${dir.path}/p1-icloud-aaaaaaaa 2.canvas').writeAsStringSync(text);
      final entries = await PageStore(dir).scan();
      expect(entries.whereType<ReadablePage>(), isEmpty);
      expect(entries.whereType<ConflictCopyPage>(), isEmpty, reason: 'neither is a copy of the other while the root is not there');
      final waiting = entries.whereType<UnreadablePage>().where((u) => u.reason == PageStore.copyOfDatalessReason);
      expect(waiting.map((u) => u.path.split(RegExp(r'[\\/]')).last).toSet(), {'p1-icloud-aaaaaaaa.canvas', 'p1-icloud-aaaaaaaa 2.canvas'});
      File('${dir.path}/.p1.canvas.icloud').deleteSync();
      File('${dir.path}/p1.canvas').writeAsStringSync(text);
      final after = await PageStore(dir).scan();
      expect(after.whereType<ReadablePage>().single.path, endsWith('p1.canvas'));
      expect(after.whereType<ConflictCopyPage>(), hasLength(2));
    });

    test('a dataless page file is listed, not read', () async {
      final text = writePage(NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0)));
      File('${dir.path}/p1.canvas').writeAsStringSync(text);
      debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
      debugResetDataless();
      final store = PageStore(dir);
      final entries = await store.scan();
      expect((entries.single as UnreadablePage).reason, stillDownloading);
      await expectLater(store.readText('p1'), throwsA(isA<StorageBusy>()));
      debugDatalessAbi = null;
      expect(File('${dir.path}/p1.canvas').readAsStringSync(), text);
    }, skip: (Platform.isMacOS || Platform.isIOS) ? 'a real lstat exists: nothing fails closed' : null);

    test('a present dataless page file (the seam) is listed and not read', () async {
      final text = writePage(NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0)));
      File('${dir.path}/p1.canvas').writeAsStringSync(text);
      debugMarkDataless('${dir.path}/p1.canvas');
      addTearDown(() => debugDatalessPaths = null);
      final store = PageStore(dir);
      expect((await store.scan()).single, isA<UnreadablePage>().having((e) => e.reason, 'reason', stillDownloading));
      await expectLater(store.readText('p1'), throwsA(isA<StorageBusy>()));
    });

    test('a page file that is not UTF-8 is listed unreadable, the others normally', () async {
      final good = NotedPage.create(PageMeta.create(id: 'good', title: 'G', order: 0));
      File('${dir.path}/good.canvas').writeAsStringSync(writePage(good));
      File('${dir.path}/bad.canvas').writeAsBytesSync([0x7b, 0xff, 0xfe, 0x7d]);
      final entries = await PageStore(dir).scan();
      expect(entries, hasLength(2));
      expect(entries.whereType<ReadablePage>().single.meta.id, 'good');
      expect(entries.whereType<UnreadablePage>().single.path, endsWith('bad.canvas'));
    });

    test('saving over a stub-only page is busy', () async {
      final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      File('${dir.path}/.p1.canvas.icloud').writeAsStringSync('');
      await expectLater(
        PageStore(dir).saveIfUnchanged(page, writePage(page)),
        throwsA(isA<StorageBusy>()),
      );
      expect(await PageStore(dir).saveNew(page), isFalse, reason: 'a stubbed name is taken');
      expect(dir.listSync().length, 1);
    });
  });

  group('publishAtIfUnchanged', () {
    test('replaces the file at its path only if unchanged, and never changes pathFor', () async {
      final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      final sep = Platform.pathSeparator;
      final copy = File('${dir.path}${sep}p1-NOTED-MCP-0123456789abcdef.canvas')..writeAsStringSync(writePage(page));
      final original = File('${dir.path}${sep}p1.canvas')..writeAsStringSync(writePage(page));
      final store = PageStore(dir)..adopt('p1', copy.path);
      final renamed = page.withMeta(page.meta.withTitle('Merged'));
      FileStamp? stamp;
      final r = await store.publishAtIfUnchanged(original.path, renamed, writePage(page), onPublishStamp: (s) => stamp = s);
      expect(r.replaced, isTrue);
      expect(original.readAsStringSync(), writePage(renamed));
      expect(stamp, isNotNull);
      expect(store.pathFor('p1'), copy.path, reason: 'the store still reads and writes the copy');
      expect(copy.readAsStringSync(), writePage(page));
      // A file that changed since it was read is not replaced.
      final again = await store.publishAtIfUnchanged(original.path, page, writePage(page));
      expect(again.replaced, isFalse);
      expect(original.readAsStringSync(), writePage(renamed));
      expect(store.pathFor('p1'), copy.path);
      expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('a file with a byte order mark is read exactly, replaced with one mark, and deleted', () async {
      final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      final f = File('${dir.path}${Platform.pathSeparator}p1.canvas')..writeAsStringSync('\uFEFF${writePage(page)}');
      final store = PageStore(dir);
      for (final (i, save) in [
        (NotedPage p, String t) => store.saveIfUnchanged(p, t),
        (NotedPage p, String t) => store.publishAtIfUnchanged(f.path, p, t),
      ].indexed) {
        final text = await store.readText('p1');
        expect(text, startsWith('\uFEFF{'));
        final next = page.withMeta(page.meta.withTitle('Edit $i'));
        expect((await save(next, text)).replaced, isTrue);
        expect(f.readAsBytesSync(), [0xEF, 0xBB, 0xBF, ...utf8.encode(writePage(next))]);
        // The text without the mark is not this file.
        expect((await save(page, writePage(next))).replaced, isFalse);
      }
      expect((await store.scan()).single, isA<ReadablePage>());
      expect((await store.deleteIfUnchanged('p1', await store.readText('p1'))).deleted, isTrue);
    });

    test('saveIfUnchanged still points the store at the file it wrote', () async {
      final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
      final store = PageStore(dir);
      final r = await store.saveIfUnchanged(page, null);
      expect(r.replaced, isTrue);
      expect(store.pathFor('p1'), '${dir.path}${Platform.pathSeparator}p1.canvas');
    });
  });
}

/// A folder that lists its files in the order [order] gives (from the names,
/// sorted), as a filesystem that lists unsorted would. Test seam only.
class _OrderedDirectory implements Directory {
  _OrderedDirectory(this._d, this._order);
  final Directory _d;
  final List<String> Function(List<String> sortedNames) _order;

  @override
  String get path => _d.path;
  @override
  Future<bool> exists() => _d.exists();
  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) async* {
    final all = _d.listSync(recursive: recursive, followLinks: followLinks);
    final byName = {for (final e in all) e.path.split(RegExp(r'[\\/]')).last: e};
    final names = byName.keys.toList()..sort();
    for (final n in _order(names)) {
      yield byName[n]!;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}
