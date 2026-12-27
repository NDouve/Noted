// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two devices on two folders, and a sync client that carries the page's file
// between them in any order, older files too (0315): no text that was saved goes
// without a trace. Also: Noted stops between a save and the store's write.

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'support/counting_io.dart';
import 'support/versions_world.dart';

const _seeds = int.fromEnvironment('SYNC_SEEDS', defaultValue: 200);
const _first = int.fromEnvironment('SYNC_FIRST');

void main() {
  for (var from = _first; from < _first + _seeds; from += 20) {
    test('no text goes without a trace: seeds $from to ${from + 19}', () async {
      for (var seed = from; seed < from + 20; seed++) {
        await _run(seed);
      }
    }, timeout: const Timeout(Duration(minutes: 4)));
  }

  group('Noted stops between a save and the write of the store:', () {
    for (final (what, fails) in [
      ('before the store is written', (String kind) => true),
      ('with a temporary file left', (String kind) => kind != 'write'),
      ('once it is written (control)', (String kind) => false),
    ]) {
      test(what, () async {
        final d = VersionsDevice(versionsFolder());
        await d.start();
        await d.newPage();
        final old = await d.save('FIRST');
        await d.save('SECOND');
        await d.leave();
        final log = IoLog();
        await countingIo(log, () async {
          await d.restart();
          await d.open();
          log.failChange = (kind, path) => path.startsWith(d.versions.path) && fails(kind);
          await d.save('THIRD');
          d.nb.dispose();
          await d.settle();
        });
        final third = d.file.readAsStringSync();
        await d.start();
        await d.leave();
        await d.pass(const Duration(minutes: 1));
        expect(d.file.readAsStringSync(), third, reason: 'the store is older than the file, which is taken');
        expect(d.versions.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
        await d.arrives(old);
        await d.pass(const Duration(minutes: 1));
        expect(d.texts(), ['THIRD', 'FIRST']);
      });
    }
  });
}

Future<void> _run(int seed) async {
  final rng = Random(seed);
  final top = Directory.systemTemp.createTempSync('noted_versions_sync');
  final time = FakeTime();
  final a = VersionsDevice(top, name: 'a', time: time), b = VersionsDevice(top, name: 'b', time: time);
  final trace = <String>['seed $seed'];
  final typed = <String>[];
  await a.start();
  await a.newPage();
  await a.save('T0.');
  typed.add('T0.');
  b
    ..page = a.page
    ..box = a.box;
  final cloud = [a.file.readAsStringSync()];
  b.file.writeAsStringSync(cloud.single);
  await b.start();

  String everything() => [
    for (final d in [a, b]) ...[d.file.readAsStringSync(), d.kept, if (d.nb.currentId == d.page) '${d.shown}'],
  ].join();
  void check() {
    final all = everything();
    for (final t in typed) {
      if (!all.contains(t)) fail('$t is nowhere\n${trace.join('\n')}');
    }
  }

  Future<void> upload(VersionsDevice d) async {
    final text = d.file.readAsStringSync();
    if (cloud.last != text) cloud.add(text);
  }

  for (var step = 0; step < 14; step++) {
    final d = rng.nextBool() ? a : b;
    final name = identical(d, a) ? 'a' : 'b';
    final what = rng.nextInt(10);
    switch (what) {
      case 0 || 1 || 2 when typed.length < 7:
        final text = 'T${typed.length}.';
        trace.add('$name types $text over ${d.nb.currentId == d.page ? d.shown : d.texts()}');
        if (d.nb.currentId != d.page) await d.open();
        await d.save(text);
        typed.add(text);
      case 3:
        trace.add('$name leaves');
        await d.leave();
      case 4:
        trace.add('$name opens');
        await d.open();
        await d.saved();
      case 5 || 6:
        trace.add('$name uploads');
        await upload(d);
      case 7 || 8:
        // The newest file, or an older one.
        final n = rng.nextInt(3) == 0 ? rng.nextInt(cloud.length) : cloud.length - 1;
        trace.add('$name gets file $n of ${cloud.length}');
        await d.arrives(cloud[n]);
        if (d.nb.currentId == d.page) await d.saved();
      default:
        trace.add('time passes');
        await a.pass(const Duration(seconds: 70));
        await b.settle();
        if (rng.nextInt(4) == 0) {
          trace.add('$name starts again');
          await d.restart();
        }
    }
    await a.nb.flush();
    await b.nb.flush();
    await a.settle();
    await b.settle();
    // What is not written yet is in memory only.
    await a.pass(const Duration(seconds: 1));
    trace.add('    a ${a.texts()} b ${b.texts()}');
  }
  await a.quit();
  await b.quit();
  check();
  await a.start();
  await b.start();
  // Each gets the other's newest file until nothing changes.
  var same = false;
  for (var i = 0; i < 10 && !same; i++) {
    for (final (x, y) in [(a, b), (b, a)]) {
      await y.arrives(x.file.readAsStringSync());
      if (y.nb.currentId == y.page) await y.saved();
      await a.pass(const Duration(minutes: 2));
      await b.settle();
      if (y.nb.currentId == y.page) await y.saved();
    }
    same = a.file.readAsStringSync() == b.file.readAsStringSync();
    trace.add('synced: a ${a.texts()} b ${b.texts()}');
  }
  if (!same) fail('the two never agree\n${trace.join('\n')}');
  await a.quit();
  await b.quit();
  check();
  top.deleteSync(recursive: true);
}
