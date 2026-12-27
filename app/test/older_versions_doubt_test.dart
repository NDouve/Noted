// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Older files put back (0315) around a save whose publish gives no answer, one
// that hangs and lands late, and changes kept in recovery.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/lost_publish.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/stop_store.dart';
import 'support/versions_world.dart';

const _minute = Duration(minutes: 1);

void main() {
  late VersionsDevice d;
  late StopStore store;
  late String old, newer;

  setUp(() async {
    d = VersionsDevice(
      versionsFolder(),
      storeFactory: (folder) => store = StopStore(folder),
      leaveLimit: const Duration(milliseconds: 100),
      backoff: const Duration(milliseconds: 50),
      copyRetire: const Duration(milliseconds: 50),
    );
    await d.start();
    await d.newPage();
    old = await d.save('OLD');
    newer = await d.save('NEW');
  });

  // Everything that waits has its turn, also after a restart.
  Future<void> rest() async {
    await d.settle();
    await d.leave();
    for (var i = 0; i < 2; i++) {
      await d.pass(_minute * 2);
      // A merged conflict copy is looked at again first (0183).
      for (var left = 100; d.nb.consumedCopiesForTest.values.any((parked) => !parked); left--) {
        if (left == 0) fail('a merged copy stays');
        await d.pass(const Duration(seconds: 1));
        await realIoPause(20);
      }
      await d.settle();
      await d.check();
      await d.pass(_minute * 2);
      await d.restart();
      await d.leave();
    }
    expect((await d.nb.pendingRecovery()).entries, isEmpty);
  }

  for (final (what, how) in [
    ('landed', Lost.landed),
    ('did not land', Lost.notLanded),
    ('landed and was replaced by the older file', Lost.replaced),
  ]) {
    for (final open in [true, false]) {
      test('a save whose answer is lost $what, then the older file, the page ${open ? 'open' : 'left'}', () async {
        loseNextPublish(isAt(d.file.path), how, newer: (_) => old);
        d.type('LAST');
        await d.nb.flush();
        if (!open) await d.leave();
        await d.arrives(old);
        await d.pass(_minute);
        if (open) expect(d.shown.first, 'LAST');
        await rest();
        // The file that was set aside by the save is a conflict copy: once merged
        // it is looked at again before any repair, and then recorded too (0183).
        final copy = how == Lost.replaced && !open;
        expect(d.texts(), ['LAST', 'OLD', if (copy) 'NEW']);
      });
    }
  }

  test('a save that landed without an answer is in the line once the file says so', () async {
    loseNextPublish(isAt(d.file.path), Lost.landed);
    d.type('LAST');
    await d.nb.flush();
    await d.settle();
    final last = d.file.readAsStringSync();
    expect(textsOf(readPage(last), d.box), ['LAST'], reason: 'control');
    d.type('MORE');
    await d.saved();
    // The version of the save in doubt is an older one now.
    await d.arrives(last);
    expect(d.shown, ['MORE', 'LAST']);
    await rest();
    expect(d.texts(), ['MORE', 'LAST']);
  });

  test('and is a text of this device: an older file after it is repaired in 10 s', () async {
    loseNextPublish(isAt(d.file.path), Lost.landed);
    d.type('LAST');
    await d.nb.flush();
    await d.leave();
    await d.arrives(old);
    await d.pass(const Duration(seconds: 10));
    expect(d.texts(), ['LAST', 'OLD']);
  });

  test('what a save without an answer did not write, and Discard threw away, does not come back', () async {
    d.nb.questioner = (_, _) async => true;
    loseNextPublish(
      isAt(d.file.path),
      Lost.replaced,
      newer: (_) => newer,
      then: () => store.failWith = const FileSystemException('The disk is full'),
    );
    d.type('LAST');
    await d.nb.flush();
    await untilTrue(() => d.nb.trouble.isTrouble, 'the trouble');
    await d.nb.discardChanges();
    store.failWith = null;
    await d.settle();
    expect(d.shown, ['NEW']);
    await rest();
    expect(d.texts(), ['NEW']);
    expect(d.kept, isNot(contains('LAST')));
  });

  test('a repair is not tried while changes of the page wait in recovery', () async {
    final log = IoLog();
    await countingIo(log, () async {
      await d.leave();
      await d.quit();
      await RecoveryStore(d.recovery).write(
        folder: d.pages.path,
        page: readPage(typedInto(newer, d.box, 'KEPT')),
        baseText: newer,
        time: DateTime.now(),
      );
      // The entry can't be put in the page: it waits.
      d.backoff = const Duration(hours: 1);
      log.failChange = (kind, path) => pathKey(path).startsWith(pathKey(d.pages.path));
      await d.start();
      await d.leave();
      expect((await d.nb.pendingRecovery()).entries, isNotEmpty, reason: 'control');
      await d.arrives(old);
      final reads = log.ops.length;
      await d.pass(const Duration(seconds: 10));
      expect(log.ops.skip(reads).where((o) => o.kind == 'read' && samePath(o.path, d.file.path)), isEmpty);
      log.failChange = null;
      d.backoff = const Duration(milliseconds: 50);
      await d.restart();
      await rest();
      expect(d.texts(), containsAll(['KEPT', 'OLD']));
    });
  });

  test('a repair that gives no answer is worked out from the file at the next check', () async {
    await d.leave();
    await d.arrives(old);
    store.unconfirmed = true;
    await d.pass(const Duration(seconds: 10));
    expect(store.unconfirmed, isFalse, reason: 'control');
    final repaired = d.file.readAsStringSync();
    await d.check();
    await d.pass(_minute * 2);
    expect(d.file.readAsStringSync(), repaired);
    expect(d.texts(), ['NEW', 'OLD']);
    await rest();
    expect(d.file.readAsStringSync(), repaired);
  });

  for (final (what, stop) in [('before it writes', Stop.write), ('once its page is in place', Stop.check)]) {
    test('a save that hangs $what and ends after the older file came and its repair was due', () async {
      d.type('LAST');
      store.stopAt(d.nb, stop);
      unawaited(d.nb.flush());
      await untilTrue(() => store.waiting > 0, 'the save');
      final other = d.nb.tree.roots.where((p) => p.id != d.page).firstOrNull?.id;
      other == null ? await d.nb.createPage() : await d.nb.open(other);
      File('${d.file.path}.t')
        ..writeAsStringSync(old)
        ..renameSync(d.file.path);
      await d.nb.filesChanged([d.file.path]);
      await d.time.pass(_minute * 2, () => realIoPause(60));
      store.stopAt(d.nb, null);
      store.returns.complete();
      await rest();
      expect(d.texts().first, 'LAST');
      expect(d.texts().toSet().length, d.texts().length, reason: 'each version once');
      expect('${d.texts()}${d.kept}', contains('OLD'));
    });
  }

  test('a repair waits while a merged conflict copy is still looked at (0183)', () async {
    await d.leave();
    await d.quit();
    d.copyRetire = const Duration(hours: 1);
    await d.start();
    await d.leave();
    final copy = File('${d.pages.path}${Platform.pathSeparator}${d.page}-DESKTOP-2.canvas')
      ..writeAsStringSync(typedInto(newer, d.box, 'COPY'));
    await d.nb.filesChanged([copy.path]);
    await d.settle();
    expect(d.texts(), contains('COPY'), reason: 'control: merged');
    expect(d.nb.consumedCopiesForTest.values, [false], reason: 'control: looked at again');
    await d.arrives(old);
    await d.pass(_minute);
    await d.check();
    expect(d.texts(), ['OLD']);
    await d.quit();
    d.copyRetire = const Duration(milliseconds: 50);
    await d.start();
    await rest();
    expect(d.texts(), containsAll(['COPY', 'OLD']));
  });

  test('kept changes go into the file in the order they were made; what the page was saved as since stays', () async {
    await d.leave();
    await d.quit();
    final first = typedInto(newer, d.box, 'KEPT 1');
    final at = DateTime.now();
    final kept = RecoveryStore(d.recovery);
    await kept.write(folder: d.pages.path, page: readPage(first), baseText: newer, time: at);
    await kept.write(
      folder: d.pages.path,
      page: readPage(typedInto(first, d.box, 'KEPT 2')),
      baseText: newer,
      time: at.add(const Duration(seconds: 1)),
    );
    await d.arrives(old, seen: false);
    await d.start();
    await d.pass(_minute * 2);
    await rest();
    expect(d.texts(), ['KEPT 2', 'OLD']);
  });

  for (final older in [false, true]) {
    test('kept changes of a page that was saved again since, over ${older ? 'an older' : 'its last'} file: '
        'both texts stay', () async {
      final later = await d.save('LATER');
      await d.leave();
      await d.quit();
      await RecoveryStore(d.recovery).write(
        folder: d.pages.path,
        page: readPage(typedInto(newer, d.box, 'KEPT')),
        baseText: newer,
        time: DateTime.now(),
      );
      await d.arrives(older ? old : later, seen: false);
      await d.start();
      await rest();
      expect(d.texts(), older ? ['LATER', 'OLD', 'KEPT'] : ['KEPT', 'LATER']);
    });
  }
}
