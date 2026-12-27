// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A text that another device or program wrote into the file of a closed page, and that
// an older file takes away before the page is looked at (0315): it is kept from its
// arrival on, and the page file isn't written for it. Also: a file that can't be read
// holds up its own folder only.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/versions_world.dart';

const _minute = Duration(minutes: 1);

// [file] with [text] in its box [box], by a program that leaves the revision as it was.
String _unstamped(String file, String box, String text) {
  final page = readPage(file);
  final was = page.node(box)! as BoxRecord, now = readPage(typedInto(file, box, text)).node(box)! as BoxRecord;
  return writePage(
    page.replaceNode(
      was.withContent(
        data: now.data!,
        dataVersion: now.dataVersion,
        snapshotText: now.snapshotText,
        newRev: was.rev!,
        device: was.device,
        at: was.editedAt,
      ),
    ),
  );
}

void main() {
  late VersionsDevice d;
  late String first; // the page as it was saved here, closed since

  setUp(() async {
    d = VersionsDevice(versionsFolder());
    await d.start();
    await d.newPage();
    first = await d.save('FIRST');
    await d.leave();
  });

  Future<void> passes(String file) async {
    await d.arrives(file);
    await d.pass(const Duration(seconds: 9));
    await d.arrives(first);
    await d.pass(_minute * 3);
    expect(d.file.readAsStringSync(), first, reason: 'nothing is written for a passing file');
    await d.quit();
  }

  for (final (by, write) in [('another device', typedInto), ('another program', _unstamped)]) {
    test('by $by', () async {
      await passes(write(first, d.box, 'THEIRS'));
      expect(d.kept, contains('THEIRS'));
    });
  }

  test('in a new box, and in one recorded in another', () async {
    final other = readPage(typedInto(first, d.box, 'RECORDED')).node(d.box)! as BoxRecord;
    final page = readPage(typedInto(first, d.box, 'THEIRS'));
    final box = page.node(d.box)! as BoxRecord;
    final added = readPage(typedInto(first, d.box, 'ADDED')).node(d.box)! as BoxRecord;
    await passes(
      writePage(
        page
            .replaceNode(box.withConflict(BoxConflict.other(node: other.toRaw(), at: 1)))
            .insertNode(added.withId('added')),
      ),
    );
    expect(d.kept, allOf(contains('THEIRS'), contains('RECORDED'), contains('ADDED')));
  });

  test('with a write of this app before the older file', () async {
    await d.arrives(_unstamped(first, d.box, 'THEIRS'));
    await d.nb.setAiAccess(d.page, AiAccess.guarded);
    await d.settle();
    expect(d.texts(), ['THEIRS'], reason: 'control');
    await d.arrives(first);
    final gone = !d.file.readAsStringSync().contains('THEIRS');
    expect(gone, isTrue, reason: 'control');
    await d.quit();
    expect(d.kept, contains('THEIRS'));
  });

  test('that this app writes on before it has seen it', () async {
    await d.arrives(_unstamped(first, d.box, 'THEIRS'), seen: false);
    await d.nb.setAiAccess(d.page, AiAccess.guarded);
    await d.settle();
    expect(d.texts(), ['THEIRS'], reason: 'control');
    await d.arrives(first);
    await d.quit();
    expect(d.kept, contains('THEIRS'));
  });

  test('in a place that can only be read', () async {
    final b = (await d.nb.createBinder(name: 'Work')).path;
    await d.newPage(binder: b);
    first = await d.save('FIRST');
    final at = d.fileIn(Directory(b));
    await d.leave();
    await d.quit();
    d.readOnlyRoots = [b];
    await d.start();
    await d.open();
    expect(d.nb.current!.readOnly, isTrue, reason: 'control');
    await d.arrives(typedInto(first, d.box, 'THEIRS'), at: at);
    await d.arrives(first, at: at);
    await d.quit();
    expect(d.kept, contains('THEIRS'));
  });

  test('files that bring nothing new change nothing in the store', () async {
    await d.open();
    final second = await d.save('SECOND');
    await d.leave();
    await d.pass(_minute);
    final log = IoLog();
    await countingIo(log, () async {
      await d.restart();
      log.clear();
      for (final file in [first, second, first, second]) {
        await d.arrives(file);
        await d.pass(const Duration(seconds: 5));
      }
      await d.nb.coverHidden();
    });
    expect([for (final o in log.ops) if (o.kind != 'read' && d.isKept(o.path)) o], isEmpty);
  });

  group('no text of an encrypted box:', () {
    void nothingPlain() {
      expect(d.kept, contains('noted.encrypted'));
      for (final f in d.versions.listSync().whereType<File>()) {
        expect(f.readAsStringSync(), isNot(contains(RegExp('THEIRS|FIRST'))), reason: f.path);
      }
    }

    test('one that passed goes when the encrypted box arrives', () async {
      await d.arrives(typedInto(first, d.box, 'THEIRS'));
      await d.nb.coverHidden();
      expect(d.kept, contains('THEIRS'), reason: 'control');
      await d.arrives(await encryptedIn(first, d.box));
      await d.nb.coverHidden();
      nothingPlain();
    });

    test('one that passes under a box encrypted here is not kept', () async {
      await d.arrives(await encryptedIn(first, d.box));
      await d.pass(_minute * 2);
      await d.arrives(typedInto(first, d.box, 'THEIRS'));
      await d.nb.coverHidden();
      nothingPlain();
    });

    test('of a new box that was never taken in', () async {
      BoxRecord named(BoxRecord b) => b.withId('added');
      final plain = readPage(typedInto(first, d.box, 'THEIRS')).node(d.box)! as BoxRecord;
      final closed = readPage(await encryptedIn(first, d.box)).node(d.box)! as BoxRecord;
      final page = readPage(first);
      await d.arrives(writePage(page.insertNode(named(plain))));
      await d.nb.coverHidden();
      expect(d.kept, contains('THEIRS'), reason: 'control');
      await d.arrives(writePage(page.insertNode(named(closed))));
      await d.nb.coverHidden();
      expect(d.kept, allOf(contains('noted.encrypted'), isNot(contains('THEIRS'))));
    });
  });

  test("a page file that can't be read: the pages of another folder are still repaired", () async {
    final slow = d.file.path;
    final b = (await d.nb.createBinder(name: 'Work')).path;
    await d.newPage(binder: b);
    final at = d.fileIn(Directory(b));
    final old = await d.save('OLD');
    await d.save('NEW');
    await d.leave();
    await d.quit();
    await d.arrives(old, at: at, seen: false);
    final disk = Completer<void>();
    var held = 0;
    await countingIo(
      IoLog()
        // The read of the look at the files, not that of the load.
        ..holdRead = (path) {
          if (!samePath(path, slow) || !'${StackTrace.current}'.contains('_lookAt')) return Future.value();
          held++;
          return disk.future;
        },
      () async {
        final starts = d.start();
        await untilTrue(() => held > 0, 'the read that hangs');
        bool repaired() {
          try {
            return d.texts(Directory(b)).first == 'NEW';
          } on PathNotFoundException {
            return false; // it is being replaced
          }
        }

        await untilTrue(() {
          unawaited(d.time.pass(const Duration(seconds: 2), () async {}));
          return repaired();
        }, 'the repair in the other folder');
        await d.nb.runOnChainForTest(() async {}); // it has landed
        // And one that is overdue, which a later check makes.
        File('${at.path}.new')
          ..writeAsStringSync(old)
          ..renameSync(at.path);
        await d.nb.filesChanged([at.path]);
        expect(repaired(), isFalse, reason: 'control');
        d.time.ms += _minute.inMilliseconds;
        await d.nb.checkFolders();
        await untilTrue(repaired, 'the repair at a later check');
        await d.nb.runOnChainForTest(() async {});
        disk.complete();
        await starts;
        await d.settle();
      },
    );
  });
}
