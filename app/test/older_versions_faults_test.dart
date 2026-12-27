// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Older versions (0315) when something fails, waits or can't be written: what is
// kept stays, what must not stay goes, and nothing else waits for it.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/same_path.dart';
import 'support/versions_world.dart';

const _second = Duration(seconds: 1);
const _minute = Duration(minutes: 1);

// A lock that another process holds until [mine].
class _Lock extends RecoveryLock {
  _Lock(super.file);
  bool mine = false;
  @override
  bool get held => mine;
  @override
  bool check() => mine;
  @override
  bool ensure() => mine;
}

void main() {
  late VersionsDevice d;
  late String old, newer;

  setUp(() async {
    d = VersionsDevice(versionsFolder());
    await d.start();
    await d.newPage();
    old = await d.save('OLD');
    newer = await d.save('NEW');
  });

  // The files of the store that name the page.
  List<File> records() => [
    if (d.versions.existsSync())
      for (final f in d.versions.listSync().whereType<File>())
        if (f.readAsStringSync().contains('"id":"${d.page}"')) f,
  ];
  // The page's text in the store.
  String record() => records().map((f) => f.readAsStringSync()).join();

  group('versions that can not be merged as the page opens:', () {
    setUp(() async {
      await d.leave();
      await d.quit();
      await d.arrives(old, seen: false);
      await d.start();
      await d.leave();
      d.nb.mergeOpenFailsForTest = () => true;
      await d.open();
      expect(d.shown, ['OLD'], reason: 'control');
      expect(record(), contains('NEW'));
    });

    test('they stay, and are there once it works', () async {
      d.nb.mergeOpenFailsForTest = null;
      await d.leave();
      await d.check();
      await d.pass(_minute);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('also after what is typed and saved meanwhile', () async {
      await d.save('TYPED');
      expect(record(), contains('NEW'));
      d.nb.mergeOpenFailsForTest = null;
      await d.leave();
      await d.check();
      await d.pass(_minute);
      expect(d.texts(), containsAll(['TYPED', 'NEW']));
    });
  });

  test('versions that can not be read at a start are not written over, and joined once they can', () async {
    await d.leave();
    await d.quit();
    await d.arrives(old, seen: false);
    final log = IoLog();
    await countingIo(log, () async {
      await d.start();
      await d.leave();
      final held = records().single.path;
      final was = File(held).readAsStringSync();
      log.failRead = (path) => samePath(path, held);
      await d.open();
      await d.save('TYPED');
      log.failRead = null;
      expect(File(held).readAsStringSync(), was);
      await d.pass(_second * 40);
      await d.settle();
      expect(d.shown.first, 'TYPED');
      expect(d.shown, contains('NEW'));
    });
  });

  group('a box encrypted elsewhere', () {
    late String first;

    // Another box of the page, saved as B-OLD and then as B-NEW, is in [d.box].
    setUp(() async {
      first = d.box;
      d.box = d.nb.current!.createBoxAt(const Bounds(400, 10, 0, 0)).id;
      old = await d.save('B-OLD');
      newer = await d.save('B-NEW');
      await d.leave();
    });

    // Neither text of the encrypted box.
    void forgot() {
      expect(record(), contains('noted.encrypted'));
      expect(record(), isNot(contains(RegExp(r'"(NEW|OLD)\\'))));
    }

    test('takes only its own text out of the store: another box is repaired', () async {
      await d.arrives(old);
      await d.arrives(await encryptedIn(old, first));
      forgot();
      expect(record(), contains('B-NEW'));
      await d.pass(_minute * 2);
      expect(d.texts(), ['B-NEW', 'B-OLD']);
      forgot();
    });

    test('also after a write made from the older file', () async {
      await d.arrives(old);
      await d.nb.rename(d.page, 'Title');
      await d.settle();
      expect(record(), contains('B-NEW'), reason: 'control');
      await d.arrives(await encryptedIn(d.file.readAsStringSync(), first));
      forgot();
      expect(record(), contains('B-NEW'));
      await d.pass(_minute * 2);
      expect(d.texts(), ['B-NEW', 'B-OLD']);
      expect(readPage(d.file.readAsStringSync()).meta.title, 'Title');
      forgot();
    });
  });

  test('a box encrypted elsewhere, after a write over a file older than another box: that box stays', () async {
    final first = d.box;
    d.box = d.nb.current!.createBoxAt(const Bounds(400, 10, 0, 0)).id;
    await d.save('ADDED');
    await d.leave();
    await d.arrives(old);
    await d.nb.rename(d.page, 'Title');
    await d.settle();
    expect(d.texts(), ['(no box)'], reason: 'control');
    await d.arrives(await encryptedIn(d.file.readAsStringSync(), first));
    await d.pass(_minute * 2);
    expect(d.texts().first, 'ADDED');
  });

  group('a box encrypted elsewhere, in a place that can not be written here:', () {
    late String b, file;
    late File at;
    setUp(() async {
      b = (await d.nb.createBinder(name: 'Work')).path;
      await d.newPage(binder: b);
      await d.save('OLD');
      newer = await d.save('NEW');
      await d.pass(_minute);
      file = await encryptedIn(newer, d.box);
      at = d.fileIn(Directory(b));
      expect(record(), contains('NEW'), reason: 'control');
    });

    Future<void> lock() async {
      final f = File('$b${Platform.pathSeparator}$binderFileName');
      f.copySync('${f.path}.x');
      f.writeAsStringSync('{');
      await d.nb.checkBinderFile(f.path);
      await d.check();
      expect(d.nb.binders.single.available, isFalse, reason: 'control');
    }

    // Its text is nowhere in the store, and its file is as it arrived.
    void forgot() {
      expect(record(), contains('noted.encrypted'));
      expect(record(), isNot(contains(RegExp(r'NEW|OLD'))));
      expect(at.readAsStringSync(), file);
    }

    test('the open page is read-only', () async {
      await lock();
      expect(d.nb.current!.readOnly, isTrue, reason: 'control');
      await d.arrives(file, at: at);
      forgot();
    });

    test('the page is closed', () async {
      await d.leave();
      await lock();
      await d.arrives(file, at: at);
      await d.check();
      forgot();
    });

    test('it came while Noted was closed', () async {
      await d.leave();
      await lock();
      await d.quit();
      await d.arrives(file, at: at, seen: false);
      await d.start();
      await d.check();
      forgot();
    });

    test('a pull-only place, closed', () async {
      await d.leave();
      await d.quit();
      d.readOnlyRoots = [b];
      await d.start();
      await d.arrives(file, at: at);
      await d.check();
      forgot();
    });

    test('a pull-only place, open', () async {
      await d.leave();
      await d.quit();
      d.readOnlyRoots = [b];
      await d.start();
      await d.open();
      await d.arrives(file, at: at);
      forgot();
    });
  });

  group('the folder checks', () {
    test("don't wait for a store that doesn't answer", () async {
      await d.leave();
      final other = d.nb.currentId!;
      await d.quit();
      final gate = Completer<void>();
      final log = IoLog();
      await countingIo(log, () async {
        await d.start();
        log.holdRead = (path) => d.isKept(path) ? gate.future : Future.value();
        await d.arrives(old, seen: false);
        await d.nb.filesChanged([d.file.path]); // nor does this wait
        d.time.ms += _minute.inMilliseconds;
        await d.nb.checkFolders();
        await untilTrue(() => log.ops.any((o) => o.kind == 'read' && d.isKept(o.path)), 'the read');
        await d.nb.filesChanged([d.file.path.replaceAll(d.page, other)]);
        await d.nb.checkFolders();
        expect(gate.isCompleted, isFalse);
        // Nor does the look itself after its limit, nor the one asked for meanwhile.
        bool looks() => (d.nb.inFlightForTest ?? '').contains(RegExp(r'older versions (x\d+ )?running'));
        expect(looks(), isTrue, reason: 'control');
        await untilTrue(() {
          unawaited(d.time.pass(_second * 2, () async {}));
          return !looks();
        }, 'the end of the look');
        await d.nb.coverHidden().timeout(_second * 10);
        gate.complete();
        log.holdRead = null;
        await d.settle();
        await d.check();
        await d.pass(_minute);
        expect(d.texts(), ['NEW', 'OLD']);
      });
    });

    test('a file that is not there, or not downloaded, is not asked for at every one', () async {
      await d.leave();
      await d.quit();
      final away = d.file.renameSync('${d.file.path}.away');
      await d.start();
      final asked = d.nb.versionFilesAskedForTest;
      for (var i = 0; i < 5; i++) {
        await d.check();
      }
      expect(d.nb.versionFilesAskedForTest, lessThanOrEqualTo(asked + 1));
      away.deleteSync();
      await d.arrives(old);
      await d.pass(_minute);
      expect(d.texts(), ['NEW', 'OLD'], reason: 'a change of it is seen at once');
    });

    test('the lock taken after the start: what was kept is there', () async {
      await d.leave();
      await d.quit();
      await d.arrives(old, seen: false);
      final lock = d.lock = _Lock(File('${d.home.path}/other.lock'));
      await d.start();
      await d.check();
      expect(d.texts(), ['OLD'], reason: 'control');
      lock.mine = true;
      await d.check();
      await d.pass(_minute);
      expect(d.texts(), ['NEW', 'OLD']);
    });
  });

  group('a repair', () {
    // The reads of the page's file that [job] makes.
    Future<int> reads(IoLog log, Future<void> Function() job) async {
      log.clear();
      await job();
      return log.reads('${d.page}.canvas');
    }

    test('that is refused is not counted as put back', () async {
      await d.leave();
      final log = IoLog();
      await countingIo(log, () async {
        await d.arrives(old);
        log.failChange = (kind, path) => pathKey(path).startsWith(pathKey(d.pages.path));
        await d.pass(_second * 10);
        for (var i = 0; i < 6; i++) {
          await d.check();
        }
        expect(d.texts(), ['OLD'], reason: 'control');
        expect(d.notices, isEmpty);
        log.failChange = null;
        await d.check();
        expect(d.texts(), ['NEW', 'OLD']);
      });
    });

    test('is not tried while the page is moved or restored', () async {
      await d.leave();
      final log = IoLog();
      await countingIo(log, () async {
        await d.arrives(old);
        d.nb.setBusyForTest(d.page, true);
        expect(await reads(log, () => d.pass(_second * 10)), 0);
        d.nb.setBusyForTest(d.page, false);
        await d.check();
        expect(d.texts(), ['NEW', 'OLD']);
      });
    });

    test('is not tried while its binder is held', () async {
      final b = (await d.nb.createBinder(name: 'Work')).path;
      await d.newPage(binder: b);
      old = await d.save('OLD');
      await d.save('NEW');
      await d.leave();
      final log = IoLog();
      await countingIo(log, () async {
        await d.arrives(old, at: d.fileIn(Directory(b)));
        final f = File('$b${Platform.pathSeparator}$binderFileName')..writeAsStringSync('{');
        await d.nb.checkBinderFile(f.path);
        await d.settle();
        expect(await reads(log, () => d.pass(_second * 10)), 0);
        expect(d.texts(Directory(b)), ['OLD']);
      });
    });

    test('starts its 10 s again when the older file goes and comes back', () async {
      await d.leave();
      await d.arrives(old);
      await d.pass(_second * 5);
      await d.arrives(newer);
      await d.pass(_second * 3);
      await d.arrives(old);
      await d.pass(_second * 9);
      expect(d.texts(), ['OLD']);
      await d.pass(_second);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('comes after 10 s also when the clock is set back', () async {
      await d.leave();
      await d.arrives(old);
      d.nb.now = () => d.time.now().subtract(const Duration(days: 1));
      await d.pass(_second * 10);
      expect(d.texts(), ['NEW', 'OLD']);
    });
  });
}
