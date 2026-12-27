// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A disk so slow that the older versions of a page (0315) are not read within the
// 2 s that its opening waits for them. The page opens as its file is: until they are
// read, an older file that sync put back is what the user sees. Nothing that was kept
// is lost, whatever is done meanwhile.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/counting_io.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/versions_world.dart';

const _minute = Duration(minutes: 1);

void main() {
  late VersionsDevice d;
  late String old, newer;
  late Completer<void> disk;
  String? held; // the file of the page's versions

  setUp(() async {
    d = VersionsDevice(versionsFolder());
    await d.start();
    await d.newPage();
    old = await d.save('OLD');
    newer = await d.save('NEW');
    await d.leave();
    await d.quit();
    disk = Completer<void>();
    held = null;
  });

  // Until an open waits for the versions.
  Future<void> waits() =>
      untilTrue(() => d.time.next != null && d.time.next! <= const Duration(seconds: 2), 'the wait for the versions');

  // Noted starts with [file] in place and opens the page, while the disk of the
  // store doesn't answer; [then] ends with the read.
  Future<void> slowly(String file, Future<void> Function() then) => countingIo(
    IoLog()..holdRead = (path) => held != null && samePath(path, held!) ? disk.future : Future.value(),
    () async {
      await d.arrives(file, seen: false);
      await d.start();
      expect(d.nb.currentId, isNot(d.page), reason: 'control: the start opened the other page');
      held = [
        for (final f in d.versions.listSync().whereType<File>())
          if (f.readAsStringSync().contains('"id":"${d.page}"')) f.path,
      ].single;
      final opened = d.nb.open(d.page);
      await waits();
      await realIoPause(50);
      expect(d.nb.currentId, isNot(d.page), reason: 'control: it waits');
      await d.time.pass(const Duration(seconds: 2), () => realIoPause(1));
      await opened;
      await then();
      disk.complete();
      await d.settle();
    },
  );

  test('nothing done meanwhile: the newer text comes when it is read', () async {
    await slowly(old, () async => expect(d.shown, ['OLD']));
    expect(d.shown, ['NEW', 'OLD']);
    await d.saved();
    expect(d.texts(), ['NEW', 'OLD']);
  });

  test('typed meanwhile: that stays on screen, and the newer text is recorded', () async {
    await slowly(old, () async => d.type('TYPED'));
    expect(d.shown.first, 'TYPED');
    expect(d.shown, unorderedEquals(['TYPED', 'NEW', 'OLD']));
    await d.saved();
    expect(d.texts(), d.shown);
  });

  test('typed and saved meanwhile, twice, and typed again', () async {
    await slowly(old, () async {
      for (final text in ['ONE', 'TWO']) {
        d.type(text);
        await d.nb.flush();
      }
      expect(d.texts(), ['TWO'], reason: 'control: saved');
      d.type('THREE');
    });
    expect(d.shown.first, 'THREE');
    expect(d.shown, containsAll(['NEW', 'OLD']));
    await d.saved();
    final saved = d.file.readAsStringSync();
    await d.leave();
    await d.restart();
    await d.pass(_minute);
    expect(d.file.readAsStringSync(), saved);
  });

  test('typed over the newest file: no conflict, and an older one after that is told from it', () async {
    await slowly(newer, () async {
      d.type('TYPED');
      await d.nb.flush();
    });
    expect(d.shown, ['TYPED']);
    await d.arrives(newer);
    expect(d.shown, ['TYPED', 'NEW']);
    await d.arrives(old);
    expect(d.shown.first, 'TYPED');
  });

  for (final typed in [false, true]) {
    test('left before it was read${typed ? ', with a change' : ''}: repaired as a closed page', () async {
      await slowly(old, () async {
        if (typed) d.type('TYPED');
        final other = d.nb.tree.roots.where((p) => p.id != d.page).first.id;
        await d.nb.open(other);
        expect(d.texts(), [typed ? 'TYPED' : 'OLD'], reason: 'control');
      });
      await d.check();
      await d.pass(_minute);
      expect(d.texts(), containsAll(['NEW', if (typed) 'TYPED' else 'OLD']));
    });
  }

  test('another file comes meanwhile', () async {
    await slowly(old, () async {
      await d.nb.flush();
      d.file.writeAsStringSync(typedInto(newer, d.box, 'THEIRS'));
      await d.nb.filesChanged([d.file.path]);
      expect(d.shown.first, 'THEIRS', reason: 'control');
    });
    expect(d.shown, contains('THEIRS'));
    await d.arrives(newer);
    expect(d.shown.first, 'THEIRS');
  });

  test('Noted stops before it was read: what is kept is as it was', () async {
    final kept = d.kept;
    await slowly(old, () async {
      d.type('TYPED');
      await d.nb.prepareToExit();
      d.nb.dispose();
      expect(d.kept, kept);
    });
    await d.start();
    await d.leave();
    await d.check();
    await d.pass(_minute);
    expect(d.texts(), containsAll(['NEW', 'TYPED']));
  });
}
