// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The store of the older versions kept for 30 days (0315), without a notebook.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/kept_versions.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';

const _day = 24 * 60 * 60 * 1000;

BoxRecord _box(String text, {String type = 'x.box'}) => BoxRecord.create(
  id: 'b',
  typeId: type,
  dataVersion: 1,
  bounds: const Bounds(0, 0, 10, 10),
  data: RawJson.encode({'t': text}),
  snapshotText: text,
  rev: contentHash(utf8.encode(text)).substring(0, 12),
);

NotedPage _page(String id, List<BoxRecord> boxes) {
  var p = NotedPage.create(PageMeta.create(id: id, title: '', order: 0));
  for (final b in boxes) {
    p = p.insertNode(b);
  }
  return readPage(writePage(p));
}

class _Wait implements Timer {
  _Wait(this.after, this.run);
  final Duration after;
  final void Function() run;
  @override
  bool isActive = true;
  @override
  int get tick => 0;
  @override
  void cancel() => isActive = false;
}

void main() {
  late Directory top;
  late Directory dir;
  late int clock;
  late List<_Wait> waits;
  late KeptVersions store;
  final pages = <String, NotedPage>{};

  KeptVersions open() => KeptVersions(
    dir,
    now: () => clock,
    timer: (after, run) {
      final w = _Wait(after, run);
      waits.add(w);
      return w;
    },
  );

  // Saves [text] in the page [id].
  void save(String text, {String id = 'p', String folder = '/notes', String type = 'x.box', bool own = true}) {
    final page = _page(id, [_box(text, type: type)]);
    final base = pages[id];
    pages[id] = page;
    final at = clock;
    store.tell(folder, id, (line) => line.saved(base, page, at: at), own: own);
  }

  List<File> files() => dir.existsSync() ? dir.listSync().whereType<File>().toList() : const [];
  String onDisk() => files().map((f) => f.readAsStringSync()).join();

  // The app starts again.
  Future<void> again() async {
    await store.flush();
    store.dispose();
    store = open();
    await store.start();
  }

  Future<PageLine> lineOf(String id, {String folder = '/notes'}) async {
    store.pin(folder, id);
    final line = (await store.read(folder, id))!;
    store.unpin(folder, id);
    return line;
  }

  setUp(() {
    top = Directory.systemTemp.createTempSync('noted_kept');
    dir = Directory('${top.path}${Platform.pathSeparator}versions');
    clock = 100 * _day;
    waits = [];
    pages.clear();
    store = open();
  });

  tearDown(() async {
    await store.flush();
    store.dispose();
    await store.flush();
    top.deleteSync(recursive: true);
  });

  test('what is known is there after a restart', () async {
    await store.start();
    save('one');
    save('two');
    await again();
    expect(store.knows('/notes', 'p'), isTrue);
    expect(store.holds('/notes', 'p', writePage(pages['p']!)), isTrue);
    expect(store.holds('/notes', 'p', 'other'), isFalse);
    expect(store.isOwn('/notes', 'p'), isTrue);
    final line = await lineOf('p');
    expect(writePage(line.newest!), writePage(pages['p']!));
    expect(jsonEncode(line.toJson()), contains('one'));
  });

  test('a page saved here only has a file, and one page has one', () async {
    await store.start();
    save('one');
    save('two');
    save('x', id: 'q');
    store.tell('/notes', 'r', (line) => false);
    await store.flush();
    expect(files(), hasLength(2));
    expect(store.knows('/notes', 'r'), isFalse);
  });

  test('typing writes at most every 30 s; leaving the page writes at once', () async {
    await store.start();
    store.pin('/notes', 'p');
    save('one');
    await store.flush();
    clock += 1000;
    save('two');
    save('three');
    await pumpEventQueue();
    expect(onDisk(), isNot(contains('two')));
    expect(waits.where((w) => w.isActive).map((w) => w.after), [const Duration(seconds: 29)]);
    clock += 29000;
    waits.last.run();
    await store.flush();
    expect(onDisk(), contains('three'));
    save('four');
    store.unpin('/notes', 'p');
    expect(waits.where((w) => w.isActive), isEmpty);
    await store.flush();
    expect(onDisk(), contains('four'));
  });

  test('bytes that must not stay are written out at once', () async {
    await store.start();
    store.pin('/notes', 'p');
    save('secret');
    save('secret 2');
    await store.flush();
    expect(onDisk(), contains('secret'));
    final log = IoLog();
    await countingIo(log, () async {
      save('sealed', type: 'noted.encrypted');
      await pumpEventQueue(times: 1);
      expect(waits.where((w) => w.isActive), isEmpty, reason: 'not put off');
      await store.flush();
    });
    expect(onDisk(), isNot(contains('secret')));
  });

  group('when that write fails', () {
    late IoLog log;
    setUp(() async {
      await store.start();
      store.pin('/notes', 'p');
      save('secret');
      save('secret 2');
      await store.flush();
      log = IoLog();
    });

    test("the page's file goes", () async {
      await countingIo(log, () async {
        log.failChange = (kind, path) => kind == 'rename';
        store = open()..pin('/notes', 'p');
        await store.read('/notes', 'p');
        save('sealed', type: 'noted.encrypted');
        await store.flush();
      });
      expect(files(), isEmpty, reason: 'no temporary file either');
    });

    test('and if that fails too, it goes at the next write', () async {
      await countingIo(log, () async {
        log.failChange = (kind, path) => kind != 'write';
        store = open()..pin('/notes', 'p');
        await store.read('/notes', 'p');
        save('sealed', type: 'noted.encrypted');
        await store.flush();
        expect(onDisk(), contains('secret'));
        log.failChange = (kind, path) => samePath(path, files().first.path) && kind == 'rename';
        save('x', id: 'q');
        await store.flush();
      });
      expect(onDisk(), isNot(contains('secret')));
    });
  });

  test('a page goes 30 days after its last save, a version 30 days after it was replaced', () async {
    await store.start();
    save('left', id: 'q');
    save('one');
    save('two');
    clock += 20 * _day;
    save('three');
    await again();
    expect(files(), hasLength(2));
    clock += 11 * _day;
    save('now', id: 'r');
    await again();
    expect(files(), hasLength(2), reason: 'q was last saved 31 days ago');
    expect(onDisk(), allOf(isNot(contains('one')), contains('two'), contains('three')));
    clock += 20 * _day;
    save('now', id: 's');
    await store.flush();
    expect(store.knows('/notes', 'p'), isFalse, reason: 'checked at each write too');
    expect(files(), hasLength(2), reason: 'r and s');
  });

  test('a clock far ahead at a start takes nothing while nothing is saved by it', () async {
    await store.start();
    save('one');
    save('two');
    await store.flush();
    final right = clock;
    clock += 400 * _day;
    await again();
    await again();
    expect(onDisk(), allOf(contains('one'), contains('two')));
    clock = right;
    await again();
    expect(store.knows('/notes', 'p'), isTrue);
    expect(onDisk(), allOf(contains('one'), contains('two')));
  });

  test('over 50 MB the page not saved for longest goes first; a page over 10 MB is in memory only', () async {
    await store.start();
    final big = 'x' * (4 * 1024 * 1024); // twice in a page: its data and its text
    for (var i = 0; i < 7; i++) {
      clock += 1000;
      save('$i$big', id: 'p$i');
      await store.flush();
    }
    var bytes = 0;
    for (final f in files()) {
      bytes += f.lengthSync();
    }
    expect(bytes, lessThanOrEqualTo(KeptVersions.totalLimit));
    expect(store.knows('/notes', 'p0'), isFalse);
    expect(store.knows('/notes', 'p6'), isTrue);
    final before = files().length;
    save('$big$big', id: 'large');
    await store.flush();
    expect(files(), hasLength(before));
    expect(store.knows('/notes', 'large'), isTrue);
    save('small', id: 'p6');
    save('$big$big', id: 'p6');
    await store.flush();
    expect(files(), hasLength(before - 1), reason: 'its file from before goes');
  });

  group('nothing is known, and a save works, when the file is', () {
    late File file;
    setUp(() async {
      await store.start();
      save('one');
      save('two');
      await store.flush();
      store.dispose();
      file = files().single;
    });

    Future<void> unknown() async {
      store = open();
      await store.start();
      expect((await lineOf('p')).newest, isNull);
      expect(store.knows('/notes', 'p'), isFalse);
      pages.clear();
      save('three');
      await again();
      expect(store.holds('/notes', 'p', writePage(pages['p']!)), isTrue);
    }

    test('lost', () async {
      file.deleteSync();
      await unknown();
    });
    test('cut short', () async {
      final s = file.readAsStringSync();
      file.writeAsStringSync(s.substring(0, s.length - 40));
      await unknown();
    });
    test('cut in its first line, or empty', () async {
      file.writeAsStringSync(file.readAsStringSync().substring(0, 30));
      await unknown();
      file.writeAsStringSync('');
      await unknown();
    });
    test('changed in the page text', () async {
      file.writeAsStringSync(file.readAsStringSync().replaceFirst('two', 'tXo'));
      await unknown();
    });
    test('of a newer format', () async {
      file.writeAsStringSync(file.readAsStringSync().replaceFirst('"format":1', '"format":2'));
      await unknown();
    });
    test('of another folder', () async {
      file.writeAsStringSync(file.readAsStringSync().replaceFirst('"folder":"/notes"', '"folder":"/other"'));
      await unknown();
    });
    test('of a page that its first line does not name', () async {
      file.writeAsStringSync(file.readAsStringSync().replaceFirst('"text":"', '"text":"0'));
      await unknown();
    });
    test('of another page', () async {
      file.writeAsStringSync(file.readAsStringSync().replaceFirst('"id":"p"', '"id":"q"'));
      await unknown();
    });
  });

  test('read before the files are listed: another page or folder is not known, and a damaged file goes', () async {
    await store.start();
    save('one');
    await store.flush();
    store.dispose();
    final file = files().single;
    final good = file.readAsStringSync();
    for (final bad in [
      good.replaceFirst('"folder":"/notes"', '"folder":"/other"'),
      good.substring(0, good.length - 40),
    ]) {
      expect(bad, isNot(good));
      file.writeAsStringSync(bad);
      store = open();
      expect((await lineOf('p')).newest, isNull);
      expect(files(), isEmpty);
    }
  });

  test('a page is read while the store waits for the file of another one', () async {
    await store.start();
    save('a', id: 'q');
    save('b', id: 'q');
    clock += 20 * _day;
    save('c', id: 'q');
    clock += 9 * _day + _day ~/ 2;
    save('one');
    await store.flush();
    final q = files().singleWhere((f) => f.readAsStringSync().contains('"id":"q"'));
    store.dispose();
    clock += _day * 3 ~/ 4;
    store = open();
    final gate = Completer<void>();
    final log = IoLog()..holdRead = (path) => samePath(path, q.path) ? gate.future : Future.value();
    await countingIo(log, () async {
      final listed = store.start();
      var done = false;
      unawaited(listed.then((_) => done = true));
      await realIoUntil(() => log.ops.any((o) => o.kind == 'read' && samePath(o.path, q.path)), 'the read of q');
      expect((await lineOf('p')).newest, isNotNull);
      expect(done, isFalse, reason: 'control: q is written again without what is too old');
      gate.complete();
      await listed;
    });
  });

  test('a change that fails: nothing is known, on disk neither', () async {
    await store.start();
    save('one');
    await store.flush();
    store.tell('/notes', 'p', (_) => throw StateError('test'));
    await store.flush();
    expect(store.knows('/notes', 'p'), isFalse);
    expect(files(), isEmpty);
  });

  test('told before it was read: an older text is not taken for the newest', () async {
    await store.start();
    save('one');
    final one = writePage(pages['p']!);
    await again();
    expect(store.holds('/notes', 'p', one), isTrue, reason: 'control');
    save('two');
    expect(store.holds('/notes', 'p', one), isFalse);
    await store.flush();
    expect(store.holds('/notes', 'p', writePage(pages['p']!)), isTrue);
  });

  test('a file that could not be deleted goes at the next write', () async {
    final log = IoLog();
    await countingIo(log, () async {
      store = open();
      await store.start();
      save('gone');
      await store.flush();
      log.failChange = (kind, _) => kind == 'delete';
      store.end('/notes', 'p');
      await store.flush();
      expect(onDisk(), contains('gone'));
      log.failChange = null;
      save('x', id: 'q');
      await store.flush();
    });
    expect(onDisk(), isNot(contains('gone')));
  });

  test('a file of a newer format goes 30 days after it was written, a damaged one at once', () async {
    dir.createSync();
    final f = File('${dir.path}/${'0' * 32}.versions')..writeAsStringSync('{"format":2}\nx');
    final damaged = File('${dir.path}/${'1' * 32}.versions')..writeAsStringSync('{"format":1');
    clock = DateTime.now().millisecondsSinceEpoch + 29 * _day;
    await store.start();
    expect(f.existsSync(), isTrue);
    expect(damaged.existsSync(), isFalse);
    clock += 2 * _day;
    save('now');
    await again();
    expect(f.existsSync(), isFalse);
  });

  test('temporary files of a stop go at the start; other files stay', () async {
    dir.createSync();
    final temp = File('${dir.path}/${'0' * 32}.versions.12-3.tmp')..writeAsStringSync('secret');
    final other = File('${dir.path}/notes.txt')..writeAsStringSync('x');
    await store.start();
    expect(temp.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
  });

  test('never through a link', () async {
    await store.start();
    save('one');
    await store.flush();
    final file = files().single;
    final outside = File('${top.path}/outside')..writeAsStringSync('outside');
    file.deleteSync();
    Link(file.path).createSync(outside.path);
    save('two');
    await store.flush();
    expect(outside.readAsStringSync(), 'outside');
    expect(FileSystemEntity.isLinkSync(file.path), isTrue);
    Link(file.path).deleteSync();
    final elsewhere = Directory('${top.path}/elsewhere')..createSync();
    dir.deleteSync(recursive: true);
    Link(dir.path).createSync(elsewhere.path);
    save('three');
    await store.flush();
    expect(elsewhere.listSync(), isEmpty);
    Link(dir.path).deleteSync();
  }, skip: Platform.isWindows ? 'links need a right there' : false);

  test('a page or a folder that moves takes its versions with it', () async {
    await store.start();
    save('one');
    save('two');
    save('x', id: 'q');
    store.move('/notes', '/b', 'p');
    save('three', folder: '/b');
    store.moveFolder('/b', '/c');
    await again();
    expect(files(), hasLength(2));
    expect(store.knows('/notes', 'p'), isFalse);
    expect(store.knows('/b', 'p'), isFalse);
    expect(jsonEncode((await lineOf('p', folder: '/c')).toJson()), allOf(contains('one'), contains('three')));
    // From a file that wasn't read yet.
    store
      ..move('/c', '/d', 'p')
      ..move('/d', '/e', 'p');
    await again();
    expect(store.holds('/e', 'p', writePage(pages['p']!)), isTrue);
    expect(files(), hasLength(2));
  });

  group('before the files are listed, a folder', () {
    setUp(() async {
      await store.start();
      save('zero');
      save('one');
      await store.flush();
      store.dispose();
      store = open();
    });

    test('that ends leaves nothing', () async {
      final listed = store.start();
      store.endFolder('/notes');
      await listed;
      await store.flush();
      expect(store.knows('/notes', 'p'), isFalse);
      expect(files(), isEmpty);
    });

    test('that moves takes its versions with it', () async {
      final listed = store.start();
      store.moveFolder('/notes', '/b');
      await listed;
      await again();
      expect(store.knows('/notes', 'p'), isFalse);
      expect(jsonEncode((await lineOf('p', folder: '/b')).toJson()), contains('one'));
      expect(files(), hasLength(1));
    });

    test('that moves, one of its pages told of a save at the new place at once', () async {
      final listed = store.start();
      store.moveFolder('/notes', '/b');
      save('two', folder: '/b');
      await listed;
      await again();
      expect(
        jsonEncode((await lineOf('p', folder: '/b')).toJson()),
        allOf(contains('zero'), contains('one'), contains('two')),
      );
      expect(files(), hasLength(1));
    });
  });

  test('a page that moves while nothing can be written keeps its old file until it can', () async {
    await store.start();
    save('one');
    await store.flush();
    final was = files().single;
    final log = IoLog()..failChange = (kind, path) => kind == 'rename';
    await countingIo(log, () async {
      store.dispose();
      store = open();
      await store.start();
      store.move('/notes', '/b', 'p');
      await store.flush();
      expect(onDisk(), contains('one'));
      expect(was.existsSync(), isTrue);
      log.failChange = null;
      await again();
      expect(jsonEncode((await lineOf('p', folder: '/b')).toJson()), contains('one'));
    });
    expect(files(), hasLength(1));
    expect(was.existsSync(), isFalse);
  });

  test('what was told before this process could use the files is joined to them', () async {
    await store.start();
    save('one');
    save('two');
    await store.flush();
    store.dispose();
    var mine = false;
    store = KeptVersions(dir, now: () => clock, usable: () => mine, timer: (after, run) => _Wait(after, run));
    await store.start();
    save('three');
    await store.flush();
    expect(onDisk(), isNot(contains('three')), reason: 'control');
    mine = true;
    await store.start();
    await again();
    expect(jsonEncode((await lineOf('p')).toJson()), allOf(contains('one'), contains('two'), contains('three')));
  });

  test('a page or a folder that ends leaves nothing, also of a write that waits', () async {
    await store.start();
    save('one');
    save('x', id: 'q');
    save('y', id: 'r', folder: '/b');
    await store.flush();
    store.pin('/notes', 'p');
    save('two');
    store.end('/notes', 'p');
    expect(store.knows('/notes', 'p'), isFalse);
    await store.flush();
    expect(files(), hasLength(2));
    store.endFolder('/notes');
    await store.flush();
    expect(files(), hasLength(1));
    expect(store.knows('/b', 'r'), isTrue);
    pages.remove('p');
    save('again');
    await store.flush();
    expect(files(), hasLength(2), reason: 'a page brought back starts again');
  });

  test('a failed write is not lost, and never thrown', () async {
    final log = IoLog();
    await countingIo(log, () async {
      store = open();
      await store.start();
      log.failChange = (_, _) => true;
      save('one');
      await store.flush();
      expect(files(), isEmpty);
      log.failChange = null;
      waits.last.run();
      await store.flush();
    });
    expect(onDisk(), contains('one'));
  });

  test('no file call blocks', () async {
    final log = IoLog();
    await countingIo(log, () async {
      store = open();
      await store.start();
      save('one');
      save('two', id: 'q');
      await again();
      await lineOf('p');
      store
        ..move('/notes', '/b', 'p')
        ..end('/notes', 'q');
      clock += 40 * _day;
      await again();
    });
    expect(log.ops.where((o) => o.kind == 'write'), isNotEmpty);
    expect(log.blockingIn(dir.path), isEmpty);
  });

  test('without the lock nothing is written or read', () async {
    var mine = false;
    store = KeptVersions(dir, now: () => clock, usable: () => mine);
    await store.start();
    save('one');
    await store.flush();
    expect(dir.existsSync(), isFalse);
    expect(store.knows('/notes', 'p'), isTrue, reason: 'in memory');
    mine = true;
    save('two');
    await store.flush();
    expect(files(), hasLength(1));
  });
}
