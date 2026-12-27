// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Older page files that sync puts back, against what this device keeps for 30
// days (0315). The rule itself is tested in noted_core; the store alone in
// kept_versions_test.dart; the open page also in older_file_back_test.dart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/boxes/encrypted/test/support.dart' show encryptedRecord, noteInner, sealedData;
import 'support/counting_io.dart';
import 'support/page_reads.dart';
import 'support/versions_world.dart';

const _second = Duration(seconds: 1);
const _minute = Duration(minutes: 1);

void main() {
  late Directory top;
  late VersionsDevice d;

  // One page, saved as `old` and then as `new`.
  late String old, newer;
  setUp(() async {
    top = versionsFolder();
    d = VersionsDevice(top);
    await d.start();
    await d.newPage();
    old = await d.save('OLD');
    newer = await d.save('NEW');
  });

  test('open: the newer text stays, at once', () async {
    await d.arrives(old);
    expect(d.shown, ['NEW', 'OLD']);
    await d.saved();
    expect(d.texts(), ['NEW', 'OLD']);
  });

  group('closed:', () {
    setUp(() => d.leave());

    test('after 10 s the newer text is back, and the older one recorded', () async {
      await d.arrives(old);
      await d.pass(_second * 9);
      expect(d.texts(), ['OLD'], reason: 'the file is taken as it is');
      await d.pass(_second);
      expect(d.texts(), ['NEW', 'OLD']);
      await d.open();
      expect(d.shown, ['NEW', 'OLD']);
    });

    test('gone within 10 s: nothing is written', () async {
      await d.arrives(old);
      await d.pass(_second * 5);
      await d.arrives(newer);
      await d.pass(_minute);
      expect(d.file.readAsStringSync(), newer);
      expect(d.time.next, isNull);
    });

    test('a file that is not downloaded is not read, at a start or by a repair, until it is', () async {
      final reads = <String>[];
      final read = storedReadObserver;
      addTearDown(() {
        storedReadObserver = read;
        Notebook.placeholderMarksForTest = {};
      });
      Future<void> unread(Future<void> Function() job) async {
        Notebook.placeholderMarksForTest = {fileStamp(d.file.path)!};
        reads.clear();
        storedReadObserver = pageReadsInto(reads);
        await job();
        storedReadObserver = read;
        Notebook.placeholderMarksForTest = {};
        expect(reads.where((r) => r.endsWith('${d.page}.canvas')), isEmpty);
      }

      await d.arrives(old);
      await unread(() => d.pass(_minute));
      expect(d.texts(), ['OLD']);
      await d.quit();
      await d.start();
      await d.arrives(newer);
      await d.quit();
      File(d.file.path).writeAsStringSync(old);
      await d.start();
      await d.pass(_minute);
      await d.check();
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test("a text another device wrote: after 60 s, as that one's own comes first", () async {
      final theirs = typedInto(newer, d.box, 'theirs');
      await d.arrives(theirs);
      await d.pass(_minute);
      await d.arrives(newer);
      await d.pass(_second * 59);
      expect(d.texts(), ['NEW']);
      await d.pass(_second);
      expect(d.texts(), ['theirs', 'NEW']);
    });

    test('an ordinary change made elsewhere is taken, and nothing is written', () async {
      final theirs = typedInto(newer, d.box, 'theirs');
      await d.arrives(theirs);
      await d.pass(_minute);
      expect(d.file.readAsStringSync(), theirs);
      await d.open();
      expect(d.shown, ['theirs']);
    });

    test('after a restart', () async {
      await d.restart();
      await d.arrives(old);
      await d.pass(_second * 10);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('while Noted was closed', () async {
      await d.quit();
      await d.arrives(old, seen: false);
      await d.start();
      expect(d.nb.currentId, isNot(d.page), reason: 'control');
      await d.pass(_second * 10);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('while Noted was closed, and opened at once', () async {
      await d.quit();
      await d.arrives(old, seen: false);
      await d.start();
      await d.open();
      expect(d.shown, ['NEW', 'OLD']);
      await d.saved();
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('opened within the 10 s', () async {
      await d.arrives(old);
      await d.open();
      expect(d.shown, ['NEW', 'OLD']);
      await d.saved();
      expect(d.texts(), ['NEW', 'OLD']);
      await d.pass(_minute);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('put back five times: each write after the third waits longer, with one notice', () async {
      Future<Duration> putBack() async {
        await d.arrives(old);
        final from = d.time.ms;
        while (d.texts().first != 'NEW') {
          await d.pass(d.time.next!);
        }
        return Duration(milliseconds: d.time.ms - from);
      }

      for (var i = 0; i < 3; i++) {
        expect(await putBack(), _second * 10, reason: '$i');
      }
      expect(d.notices, isEmpty);
      final waits = [for (var i = 0; i < 6; i++) await putBack()];
      expect(waits.map((w) => w.inMinutes), [5, 10, 20, 40, 60, 60]);
      expect(d.notices, ['Sync keeps putting back an older version of Untitled page.']);
      // A change of the page ends it.
      await d.open();
      await d.save('newest');
      await d.leave();
      await d.arrives(old);
      await d.pass(_second * 10);
      expect(d.texts().first, 'newest');
    });
  });

  test('put back five times over the open page: it stays on screen, and only its saving waits', () async {
    for (var i = 0; i < 3; i++) {
      await d.arrives(old);
      expect(d.texts(), ['OLD']);
      await d.saved();
      expect(d.texts(), ['NEW', 'OLD'], reason: '$i');
    }
    await d.arrives(old);
    await d.saved();
    expect(d.shown, ['NEW', 'OLD']);
    expect(d.texts(), ['OLD'], reason: 'it waits');
    expect(d.notices, hasLength(1));
    await d.pass(_minute * 5);
    await d.saved();
    expect(d.texts(), ['NEW', 'OLD']);
    // Typing saves as usual.
    await d.arrives(old);
    await d.saved();
    expect(d.texts(), ['OLD']);
    await d.save('typed');
    expect(d.texts(), ['typed', 'OLD']);
    // The page is left while it waits.
    for (var i = 0; i < 4; i++) {
      await d.arrives(old);
      await d.saved();
    }
    expect(d.texts(), ['OLD']);
    await d.leave();
    await d.pass(_minute * 5);
    expect(d.texts(), ['typed', 'OLD']);
    expect(d.notices, hasLength(2), reason: 'one for each text');
  });

  test('a quit waits until the store is written', () async {
    await d.save('LAST');
    expect(d.kept, isNot(contains('LAST')), reason: 'control: written every 30 s');
    await d.nb.prepareToExit();
    expect(d.kept, contains('LAST'));
  });

  group('without what is known, the file is taken as it is:', () {
    Future<void> taken(void Function(File f) change) async {
      await d.leave();
      await d.quit();
      change(d.versions.listSync().whereType<File>().firstWhere((f) => f.readAsStringSync().contains('"${d.page}"')));
      await d.arrives(old, seen: false);
      await d.start();
      await d.pass(_minute);
      expect(d.file.readAsStringSync(), old);
      await d.open();
      expect(d.shown, ['OLD']);
      await d.save('again');
      expect(d.texts(), ['again'], reason: 'and it is saved');
    }

    test('lost', () => taken((f) => f.deleteSync()));
    test('damaged', () => taken((f) => f.writeAsStringSync(f.readAsStringSync().replaceFirst('NEW', 'nXw'))));
    test(
      'of a newer format',
      () => taken((f) => f.writeAsStringSync(f.readAsStringSync().replaceAll('"format":1', '"format":2'))),
    );
  });

  test('30 days after the last save nothing is known', () async {
    await d.leave();
    await d.quit();
    d.time.ms += const Duration(days: 31).inMilliseconds;
    await d.start();
    await d.nb.createPage(); // the first save since
    await d.settle();
    await d.restart();
    await d.arrives(old);
    await d.pass(_minute);
    expect(d.file.readAsStringSync(), old);
    expect(d.kept, isNot(contains(d.page)));
  });

  test("typed over another device's version as it opens: the newer one put back after that is recorded", () async {
    await d.leave();
    await d.arrives(typedInto(newer, d.box, 'theirs'));
    await d.open(); // before the closed page was looked at
    d.type('typed');
    await d.arrives(newer);
    expect(d.shown, ['typed', 'NEW']);
  });

  group('in a binder:', () {
    late String b;
    setUp(() async {
      b = (await d.nb.createBinder(name: 'Work')).path;
      await d.newPage(binder: b);
      old = await d.save('OLD');
      newer = await d.save('NEW');
      await d.leave();
    });
    File file() => d.fileIn(Directory(b));
    List<String> texts() => d.texts(Directory(b));
    File binderFile() => File('$b${Platform.pathSeparator}$binderFileName');

    for (final (what, away, back) in [
      (
        'locked (its binder file is away)',
        (File f) => f.renameSync('${f.path}.x'),
        (File f) => File('${f.path}.x').renameSync(f.path),
      ),
      (
        'held (its binder file is damaged)',
        (File f) {
          f.copySync('${f.path}.x');
          f.writeAsStringSync('{');
        },
        (File f) => File('${f.path}.x').renameSync(f.path),
      ),
    ]) {
      test('$what: nothing is written until it is back', () async {
        away(binderFile());
        await d.nb.checkBinderFile(binderFile().path);
        await d.check();
        expect(d.nb.binders.single.available, isFalse, reason: 'control');
        await d.arrives(old, at: file());
        await d.pass(_minute);
        await d.check();
        expect(file().readAsStringSync(), old);
        back(binderFile());
        await d.nb.checkBinderFile(binderFile().path);
        await d.check();
        await d.pass(_minute);
        await d.check();
        expect(texts(), ['NEW', 'OLD']);
      });
    }

    test("another device's version that came while the open page was read-only, then typed over", () async {
      await d.open();
      binderFile().copySync('${binderFile().path}.x');
      binderFile().writeAsStringSync('{');
      await d.nb.checkBinderFile(binderFile().path);
      await d.check();
      expect(d.nb.current!.readOnly, isTrue, reason: 'control');
      await d.arrives(typedInto(newer, d.box, 'theirs'), at: file());
      File('${binderFile().path}.x').renameSync(binderFile().path);
      await d.nb.checkBinderFile(binderFile().path);
      await d.check();
      expect(d.nb.current!.readOnly, isFalse, reason: 'control');
      expect(d.shown, ['theirs']);
      d.type('typed');
      await d.arrives(newer, at: file());
      expect(d.shown, ['typed', 'NEW']);
    });

    test('an older file that came while the open page was read-only: shown as it is until it can be typed in', () async {
      await d.open();
      binderFile().copySync('${binderFile().path}.x');
      binderFile().writeAsStringSync('{');
      await d.nb.checkBinderFile(binderFile().path);
      await d.check();
      expect(d.nb.current!.readOnly, isTrue, reason: 'control');
      await d.arrives(old, at: file());
      expect(d.shown, ['OLD']);
      File('${binderFile().path}.x').renameSync(binderFile().path);
      await d.nb.checkBinderFile(binderFile().path);
      await d.check();
      expect(d.nb.current!.readOnly, isFalse, reason: 'control');
      expect(d.shown, ['NEW', 'OLD']);
      await d.saved();
      expect(texts(), ['NEW', 'OLD']);
    });

    test('pull-only: the file is taken as it is', () async {
      await d.quit();
      d.readOnlyRoots = [b];
      await d.start();
      await d.arrives(old, at: file());
      await d.pass(_minute);
      await d.check();
      expect(file().readAsStringSync(), old);
      await d.open();
      expect(d.shown, ['OLD']);
    });

    test('moved to another place, its versions go with it', () async {
      final target = d.nb.tree.roots.first.id;
      expect(await d.nb.move(d.page, parentId: target), isTrue);
      await d.settle();
      expect(d.nb.folderOfPage(d.page), d.pages.path, reason: 'control');
      await d.restart();
      await d.arrives(old);
      await d.pass(_second * 10);
      expect(d.texts(), ['NEW', 'OLD']);
      expect(d.kept.split(d.page).length, greaterThan(1));
      expect(
        d.versions.listSync().where((f) => (f as File).readAsStringSync().contains('"id":"${d.page}"')),
        hasLength(1),
      );
    });

    test('moved while it is open', () async {
      await d.open();
      expect(await d.nb.move(d.page, parentId: d.nb.tree.roots.first.id), isTrue);
      await d.settle();
      expect(d.nb.folderOfPage(d.page), d.pages.path);
      await d.arrives(old);
      expect(d.shown, ['NEW', 'OLD']);
      await d.saved();
      await d.leave();
      await d.restart();
      await d.leave(); // the older file's header made it the first page
      await d.arrives(old);
      await d.pass(_second * 10);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('the folder renamed, its versions go with it', () async {
      await d.nb.updateBinder(b, title: 'Play');
      await d.nb.renameBinderFolderToTitle(b);
      await d.settle();
      b = d.nb.binders.single.path;
      expect(b, endsWith('Play'), reason: 'control');
      await d.arrives(old, at: file());
      await d.pass(_second * 10);
      expect(texts(), ['NEW', 'OLD']);
    });

    test('removed from Noted: nothing is kept', () async {
      expect(d.kept, contains(d.page));
      await d.nb.removeBinder(b);
      await d.settle();
      expect(d.kept, isNot(contains(d.page)));
    });

    test('its page deleted: nothing is kept, and one brought back starts again', () async {
      final deleted = await d.nb.delete(d.page);
      await d.settle();
      expect(d.kept, isNot(contains(d.page)));
      await d.nb.undoDelete(deleted);
      await d.settle();
      expect(texts(), ['NEW']);
      await d.arrives(old, at: file());
      await d.pass(_minute);
      expect(texts().first, 'OLD', reason: 'never seen since');
    });
  });

  test('a page folder removed from Noted: nothing is kept', () async {
    final more = Directory('${top.path}${Platform.pathSeparator}more')..createSync();
    await d.nb.addStandaloneFolder(more.path);
    d.page = await d.nb.createPage(folderPath: more.path);
    await d.nb.open(d.page);
    d.box = d.nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
    await d.save('text');
    await d.leave();
    expect(d.kept, contains(d.page));
    await d.nb.removeStandaloneFolder(more.path);
    await d.settle();
    expect(d.kept, isNot(contains(d.page)));
  });

  test('where files give no stamp', () async {
    noFileStampsForTest = true;
    addTearDown(() => noFileStampsForTest = false);
    await d.leave();
    await d.restart();
    await d.arrives(old);
    await d.pass(_second * 10);
    expect(d.texts(), ['NEW', 'OLD']);
    await d.open();
    await d.arrives(old);
    expect(d.shown, ['NEW', 'OLD']);
  });

  test('changes that wait in recovery go first, and nothing is lost', () async {
    await d.leave();
    await d.quit();
    await RecoveryStore(d.recovery).write(
      folder: d.pages.path,
      page: readPage(typedInto(newer, d.box, 'kept')),
      baseText: newer,
      time: DateTime.now(),
    );
    await d.arrives(old, seen: false);
    await d.start();
    await d.pass(_minute);
    expect(d.texts().first, 'kept');
    expect(d.texts(), containsAll(['kept', 'OLD']));
  });

  group('written while the page is closed:', () {
    setUp(() => d.leave());

    test("the MCP server's change, with Noted closed, is taken; an older file after it isn't", () async {
      await d.quit();
      final theirs = typedInto(newer, d.box, 'by the server');
      await d.arrives(theirs, seen: false);
      await d.start();
      await d.pass(_minute);
      expect(d.file.readAsStringSync(), theirs);
      await d.arrives(old);
      await d.pass(_minute);
      expect(d.texts(), ['by the server', 'OLD']);
    });

    test('a change made from an older file: both texts stay', () async {
      await d.quit();
      await d.arrives(typedInto(old, d.box, 'by the server'), seen: false);
      await d.start();
      await d.pass(_minute);
      expect(d.texts(), unorderedEquals(['NEW', 'by the server']));
    });

    test("this app's own change of the page between an older file and its repair", () async {
      await d.arrives(old);
      await d.nb.rename(d.page, 'Title'); // a closed write, as the steward's
      await d.settle();
      expect(d.texts(), ['OLD'], reason: 'made from the file as it is');
      await d.pass(_second * 10);
      expect(d.texts().first, 'NEW');
      expect(d.nb.pageTitleOf(d.page), 'Title');
      expect(readPage(d.file.readAsStringSync()).meta.title, 'Title');
    });

    test('and one that the store hears of only after the older file came', () async {
      final log = IoLog();
      final gate = Completer<void>();
      await countingIo(log, () async {
        await d.restart();
        await d.leave();
        log.holdRead = (path) async {
          if (d.isKept(path)) await gate.future;
        };
        await d.nb.rename(d.page, 'Title');
        d.file.writeAsStringSync(old);
        await d.nb.filesChanged([d.file.path]);
        gate.complete();
        await d.settle();
      });
      await d.pass(_second * 10);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('and one before: an older file after it is repaired with it', () async {
      await d.nb.rename(d.page, 'Title');
      await d.arrives(old);
      await d.pass(_second * 10);
      expect(d.texts(), ['NEW', 'OLD']);
    });
  });

  group("the sync engine's merge of a file restored in the cloud:", () {
    Future<void> restored() async {
      final r = await d.nb.mergeRemote(d.file.path, utf8.encode(newer), utf8.encode(old));
      expect(r.outcome, RemoteMergeOutcome.merged);
      await d.settle();
    }

    test('open', () async {
      await restored();
      expect(d.shown, ['NEW', 'OLD']);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('closed', () async {
      await d.leave();
      await restored();
      expect(d.texts(), ['NEW', 'OLD']);
      await d.pass(_minute);
      expect(d.texts(), ['NEW', 'OLD']);
    });

    test('closed, over a file that is older itself', () async {
      await d.leave();
      await d.arrives(old);
      final theirs = typedInto(newer, d.box, 'theirs');
      final r = await d.nb.mergeRemote(d.file.path, utf8.encode(newer), utf8.encode(theirs));
      expect(r.outcome, RemoteMergeOutcome.merged);
      await d.pass(_minute);
      expect(d.texts(), ['theirs', 'OLD']);
    });
  });

  group('a box encrypted', () {
    // The page file [text] with the box encrypted.
    Future<String> encrypted(String text) async {
      final (data, _) = await sealedData(inner: noteInner('hidden'));
      final page = readPage(text);
      final was = page.node(d.box)! as BoxRecord;
      final box = encryptedRecord(d.box, data, rev: 'encrypted');
      return writePage(
        page.replaceNode(
          readNode(
            RawJson.encode({
              ...jsonDecode(box.toRaw().text) as Map<String, Object?>,
              'noted': {...jsonDecode(box.noted.toRaw().text) as Map<String, Object?>, 'baseRev': was.rev},
            }),
            fallbackId: '',
          ),
        ),
      );
    }

    setUp(() async {
      await d.pass(_minute);
      expect(d.kept, allOf(contains('NEW'), contains('OLD')), reason: 'control');
    });
    void nothingPlain() {
      expect(d.kept, contains('noted.encrypted'));
      for (final f in d.versions.listSync().whereType<File>()) {
        final text = f.readAsStringSync();
        expect(text, isNot(contains('"insert')), reason: f.path);
        expect(text, isNot(contains(RegExp(r'\\"text\\":\\"(NEW|OLD)'))), reason: f.path);
      }
    }

    test('here: its earlier text leaves the store with that save', () async {
      final page = readPage(await encrypted(newer));
      d.nb.current!.applyExternal(page, save: true);
      await d.saved();
      nothingPlain();
    });

    test('on another device, the page open here: at once', () async {
      await d.arrives(await encrypted(newer));
      nothingPlain();
    });

    test('on another device, the page closed here: at once, not when it is repaired', () async {
      await d.leave();
      await d.arrives(await encrypted(newer));
      nothingPlain();
    });

    test('while Noted was closed: at the start', () async {
      await d.leave();
      await d.quit();
      await d.arrives(await encrypted(newer), seen: false);
      await d.start();
      nothingPlain();
    });

    test("when the store can't be written, its file goes", () async {
      await d.leave();
      await d.quit();
      final log = IoLog();
      await countingIo(log, () async {
        await d.start();
        log.failChange = (kind, path) => kind == 'rename' && d.isKept(path);
        await d.arrives(await encrypted(newer));
        await d.close();
      });
      expect(d.kept, isNot(contains(d.page)));
    });

    test('an older plain file after it: the encrypted box stays, and no text under it', () async {
      final file = await encrypted(newer);
      await d.leave();
      await d.arrives(file);
      await d.pass(_minute);
      await d.arrives(old);
      await d.pass(_minute);
      final box = readPage(d.file.readAsStringSync()).node(d.box)! as BoxRecord;
      expect(box.typeId, 'noted.encrypted');
      expect(box.conflicts, isEmpty);
      nothingPlain();
    });
  });

  group('a sealed box', () {
    String sealed(String text, String by) {
      final page = readPage(text);
      final box = page.node(d.box)! as BoxRecord;
      return writePage(page.replaceNode(box.withSeal(BoxSeal(rev: box.rev, at: 1, by: by))));
    }

    test('sealed elsewhere: its earlier text leaves the store at once', () async {
      await d.leave();
      await d.arrives(sealed(newer, 'steward'));
      await d.pass(_minute);
      expect(d.kept, isNot(contains('OLD')));
      expect(d.file.readAsStringSync(), sealed(newer, 'steward'));
    });

    test('sealed here and there: a closed page is not written for that alone', () async {
      await d.leave();
      await d.arrives(sealed(newer, 'steward'));
      await d.pass(_minute);
      final theirs = sealed(newer, 'someone else');
      for (var i = 0; i < 3; i++) {
        await d.arrives(theirs);
        await d.pass(_minute);
        await d.check();
        expect(d.file.readAsStringSync(), theirs);
      }
      await d.open();
      await d.saved();
      expect(d.file.readAsStringSync(), theirs);
    });
  });

  test('no file call of the store blocks the window', () async {
    await d.close();
    final log = IoLog();
    await countingIo(log, () async {
      await d.start();
      await d.open();
      await d.save('more');
      await d.pass(_minute);
      await d.arrives(old);
      await d.leave();
      await d.arrives(old);
      await d.pass(_minute);
      await d.check();
      await d.restart();
      await d.nb.delete(d.page);
      await d.close();
    });
    expect(log.ops.where((o) => o.kind == 'write' && d.isKept(o.path)), isNotEmpty);
    expect(log.ops.where((o) => o.kind == 'read' && d.isKept(o.path)), isNotEmpty);
    expect(log.blockingIn(d.versions.path), isEmpty);
  });

  group('two devices:', () {
    late VersionsDevice e;
    setUp(() async {
      await d.leave();
      e = VersionsDevice(top, name: 'other', time: d.time)
        ..page = d.page
        ..box = d.box;
      e.file.writeAsStringSync(newer);
      await e.start();
    });

    // Both hold a conflict of two texts, and both have saved the page.
    Future<String> conflicted() async {
      await d.open();
      await e.open();
      await d.save('of one');
      final one = d.file.readAsStringSync();
      await e.save('of the other');
      await d.arrives(e.file.readAsStringSync());
      final both = await d.saved();
      await e.arrives(both);
      await e.saved();
      await e.arrives(one);
      await e.arrives(both);
      await e.saved();
      expect(d.shown, hasLength(2), reason: 'control');
      expect(e.shown, d.shown, reason: 'control');
      return d.shown[1];
    }

    // Each gets the other's file until nothing changes.
    Future<void> exchange() async {
      for (var i = 0; i < 6; i++) {
        final x = d.file.readAsStringSync(), y = e.file.readAsStringSync();
        if (x == y) return;
        await e.arrives(x);
        await d.arrives(y);
        await d.saved();
        await e.saved();
      }
      fail('the two never agree');
    }

    test('a conflict settled on one is settled on the other', () async {
      final other = await conflicted();
      d.nb.current!.applyExternal(keepOther(d.nb.current!.page, d.box), save: true);
      await e.arrives(await d.saved());
      expect(e.shown, [other]);
      await e.saved();
      await exchange();
      expect(d.shown, [other]);
    });

    test('the same choice made on both leaves no conflict', () async {
      final other = await conflicted();
      for (final x in [d, e]) {
        x.nb.current!.applyExternal(keepOther(x.nb.current!.page, x.box), save: true);
        await x.saved();
      }
      await exchange();
      expect(d.shown, [other]);
      expect(e.shown, [other]);
    });
  });
}
