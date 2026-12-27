// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The copies other apps get in place of attachments: whatever happens to one,
// the stored file, the other boxes and every earlier copy stay as they were.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/attachment_platform.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted/src/working_copies.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart'
    show debugMarkDataless, debugResetDataless;

import 'support/counting_io.dart';
import 'support/working_copies.dart';

void main() {
  late Directory root;
  late List<File> opened;
  late List<String> notices;
  late PageAttachments store;
  // Runs between the two looks of a check.
  Future<void> Function()? between;

  final good = Uint8List.fromList(List.generate(300, (i) => i % 251));
  final edited = Uint8List.fromList(good)..[10] ^= 0xff;
  final hash = contentHash(good);
  final name = '$hash.txt';

  File asset() => File('${root.path}/pages/p.assets/$name');
  Directory copiesRoot() => Directory('${root.path}/device/Noted/open');

  PageAttachments make({
    Directory? pages,
    Future<void> Function(File file)? opener,
    Directory? copies,
    Future<bool> Function()? driveAnswers,
  }) {
    final s = PageAttachments(
      pageFolder: pages ?? Directory('${root.path}/pages'),
      pageId: 'p',
      storage: () => AttachmentStorage.folder,
      cacheDirectory: Directory('${root.path}/cache'),
      onNotice: notices.add,
      opener: opener ?? (f) async => opened.add(f),
      workingCopies: copies != null
          ? WorkingCopies(
              copies,
              legacyRoot: Directory('${root.path}/legacy'),
              settle: () async {},
            )
          : testCopies(root, settle: () async => between?.call()),
      watch: false,
      driveAnswers: driveAnswers,
    );
    addTearDown(s.dispose);
    return s;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_copies');
    opened = [];
    notices = [];
    between = null;
    asset()
      ..createSync(recursive: true)
      ..writeAsBytesSync(good);
    addTearDown(() {
      debugResetDataless();
      noFileStampsForTest = false;
      attachmentPublishHook = null;
      root.deleteSync(recursive: true);
    });
    store = make();
  });

  CopySource source([String box = 'b', String called = 'Notes.txt']) => CopySource(
    boxId: box,
    name: called,
    hash: hash,
    size: good.length,
    fileName: name,
  );
  Future<List<CopyState>> states([
    String box = 'b',
    PageAttachments? s,
  ]) async => [for (final e in await (s ?? store).copies(source(box))) e.state];

  // The save styles of other apps.
  void inPlace(File f) => f.writeAsBytesSync(edited, flush: true);
  void tempThenRename(File f) {
    final tmp = File('${f.path}.tmp')..writeAsBytesSync(edited, flush: true);
    if (Platform.isWindows) f.deleteSync();
    tmp.renameSync(f.path);
  }

  final volumes = <String, void Function()>{
    'file stamps': () {},
    'no file stamps': () => noFileStampsForTest = true,
    'no hard links': () =>
        attachmentPublishHook = (_, _) async =>
            throw const FileSystemException('no hard links'),
  };

  test("a file on a drive that doesn't answer isn't looked at: it can't be opened right now (0316)", () async {
    final io = IoLog();
    await countingIo(io, () => make(driveAnswers: () async => false).openCopy(source()));
    expect(io.blockingIn('${root.path}/pages'), isEmpty);
    expect(opened, isEmpty);
    expect(notices, ["This file can't be opened right now. Try again in a moment."]);
    await make(driveAnswers: () async => true).openCopy(source());
    expect(opened, hasLength(1));
  });

  for (final v in volumes.entries) {
    group('on a volume with ${v.key}', () {
      setUp(() => v.value());

      for (final save in {
        'in place': inPlace,
        'by temp and rename': tempThenRename,
      }.entries) {
        test(
          'a save ${save.key} leaves the stored file and the other boxes verified; a reopen keeps it',
          () async {
            await store.openCopy(source());
            await store.openCopy(source('other'));
            final first = opened.first;
            save.value(first);
            expect(asset().readAsBytesSync(), good);
            expect(
              (await store.verify(name, size: good.length)).state,
              AttachmentState.ok,
            );
            expect(await states(), [CopyState.edited]);
            expect(await states('other'), [CopyState.unchanged]);

            await store.openCopy(source());
            expect(opened.last.path, isNot(first.path));
            expect(opened.last.readAsBytesSync(), good);
            expect(first.readAsBytesSync(), edited);
            expect(await states(), [CopyState.edited, CopyState.unchanged]);
          },
        );
      }

      test('an unchanged copy is opened again, not made again', () async {
        await store.openCopy(source());
        final before = opened.single.statSync().modified;
        await store.openCopy(source());
        expect(opened.last.path, opened.first.path);
        expect(opened.last.statSync().modified, before);
      });

      test('two opens at once share one copy', () async {
        await Future.wait([store.openCopy(source()), store.openCopy(source())]);
        expect(opened, hasLength(2));
        expect(opened.last.path, opened.first.path);
        expect(await states(), [CopyState.unchanged]);
      });

      test('an edit of the same length with the old time put back is still an edit', () async {
        await store.openCopy(source());
        final f = opened.single;
        final time = f.lastModifiedSync();
        f
          ..writeAsBytesSync(edited, flush: true)
          ..setLastModifiedSync(time);
        expect(await states(), [CopyState.edited]);
        await store.openCopy(source());
        expect(opened.last.path, isNot(f.path));
        expect(f.readAsBytesSync(), edited);
      });

      test(
        'an app that kept the file open can still save after a reopen',
        () async {
          await store.openCopy(source());
          final held = opened.single.openSync(mode: FileMode.append);
          addTearDown(held.closeSync);
          held
            ..writeFromSync([1])
            ..flushSync();
          await store.openCopy(source());
          held
            ..writeFromSync([2])
            ..flushSync();
          expect(opened.first.readAsBytesSync(), [...good, 1, 2]);
          expect(opened.last.readAsBytesSync(), good);
          expect(asset().readAsBytesSync(), good);
        },
      );

      test('an edit is found again after a restart', () async {
        await store.openCopy(source());
        inPlace(opened.single);
        final again = make();
        final e = (await again.copies(source())).single;
        expect(e.state, CopyState.edited);
        expect(e.hash, contentHash(edited));
        expect(e.length, edited.length);
        expect(e.modified, isNotNull);
      });
    });
  }

  test('a file that changes between the looks is busy, and one between two names too', () async {
    await store.openCopy(source());
    final f = opened.single;
    between = () async => f.writeAsBytesSync(edited, flush: true);
    expect(await states(), [CopyState.busy]);
    // Saving by rename: gone at one look, back at the other.
    f.deleteSync();
    expect(await states(), [CopyState.busy]);
    between = null;
    expect(await states(), [CopyState.edited]);
    f.deleteSync();
    expect(await states(), [CopyState.missing]);
  });

  test(
    'a copy that can\'t be read is busy and never reused or changed',
    () async {
      await store.openCopy(source());
      final f = opened.single;
      debugMarkDataless(f.path);
      expect(await states(), [CopyState.busy]);
      await store.openCopy(source());
      expect(opened.last.path, isNot(f.path));
      debugResetDataless();
      expect(f.readAsBytesSync(), good);
    },
  );

  test('a copy locked by its app is busy', () async {
    await store.openCopy(source());
    final held = opened.single.openSync(mode: FileMode.append)..lockSync();
    addTearDown(held.closeSync);
    expect(await states(), [CopyState.busy]);
  }, skip: Platform.isWindows ? null : 'locks are advisory here');

  test('a locked stored file opens nothing and says to try again', () async {
    final held = asset().openSync(mode: FileMode.append)..lockSync();
    addTearDown(held.closeSync);
    await store.openCopy(source());
    expect(opened, isEmpty);
    expect(notices.single, contains('Try again'));
  }, skip: Platform.isWindows ? null : 'locks are advisory here');

  test('a copy interrupted before it was complete is ignored', () async {
    // Quit part way: some bytes are at the name, and no `ready`.
    late File partial;
    attachmentPublishHook = (_, target) async {
      partial = File(target)..writeAsBytesSync(good.sublist(0, 50));
      throw const FileSystemException('interrupted');
    };
    await store.openCopy(source());
    expect(opened, isEmpty);
    expect(notices.single, openCopyFailedNotice);
    expect(await states(), isEmpty);
    attachmentPublishHook = null;
    await store.openCopy(source());
    expect(opened.single.readAsBytesSync(), good);
    expect(partial.lengthSync(), 50, reason: 'left alone');
    expect(await states(), [CopyState.unchanged]);
  });

  test('a failed launch keeps the copy and says so', () async {
    final failing = make(
      opener: (f) async {
        opened.add(f);
        throw const FileSystemException('No app');
      },
    );
    await failing.openCopy(source());
    expect(notices.single, openLaunchFailedNotice);
    expect(opened.single.readAsBytesSync(), good);
    expect(await states('b', failing), [CopyState.unchanged]);
  });

  test(
    'a kept copy opens when nothing else verifies, and stays as it was',
    () async {
      final kept = File('${asset().path}.kept-1')..writeAsBytesSync(good);
      asset().writeAsBytesSync(edited);
      await store.openCopy(source());
      expect(opened.single.path, endsWith('Notes.txt'));
      inPlace(opened.single);
      expect(kept.readAsBytesSync(), good);
    },
  );

  test('a source whose name or bytes are not the recorded attachment opens nothing', () async {
    await store.openCopy(
      CopySource(
        boxId: 'b',
        name: 'a.txt',
        hash: contentHash(edited),
        size: 300,
        fileName: name,
      ),
    );
    await store.openCopy(
      CopySource(
        boxId: 'b',
        name: 'a.txt',
        hash: hash,
        size: 300,
        bytes: edited,
      ),
    );
    expect(opened, isEmpty);
    expect(notices, [contains('damaged'), contains('damaged')]);
    expect(copiesRoot().existsSync(), isFalse);
  });

  test(
    'a moved page keeps its copies; another box, page or attachment has none',
    () async {
      await store.openCopy(source());
      inPlace(opened.single);
      final moved = make(pages: Directory('${root.path}/binder')..createSync());
      expect(await states('b', moved), [CopyState.edited]);
      expect(await states('duplicate', moved), isEmpty);
      expect(
        WorkingCopies.keyOf('p', 'b', hash),
        isNot(WorkingCopies.keyOf('q', 'b', hash)),
      );
    },
  );

  test(
    'copies are never kept in the notebook folder or under a link',
    () async {
      final inside = make(copies: Directory('${root.path}/pages/open'));
      await inside.openCopy(source());
      expect(Directory('${root.path}/pages/open').existsSync(), isFalse);
      final target = Directory('${root.path}/target')..createSync();
      try {
        Link('${root.path}/link').createSync(target.path);
      } on FileSystemException {
        markTestSkipped('This system does not allow creating links here.');
        return;
      }
      final linked = make(copies: Directory('${root.path}/link'));
      await linked.openCopy(source());
      expect(opened, isEmpty);
      expect(notices, [openCopyFailedNotice, openCopyFailedNotice]);
      expect(target.listSync(), isEmpty);
    },
  );

  test('a rename keeps the copies: each is listed and read under the name it was opened with', () async {
    await store.openCopy(source());
    inPlace(opened.single);
    for (final s in [store, make()]) {
      final e = (await s.copies(source('b', 'Report.txt'))).single;
      expect(e.state, CopyState.edited);
      expect(e.name, 'Notes.txt');
      final read = await s.snapshot(source('b', 'Report.txt'), e);
      expect(read.name, 'Notes.txt');
      expect(read.bytes, edited);
    }
    await store.openCopy(source('b', 'Report.txt'));
    expect(opened.last.path, endsWith('Report.txt'));
    expect([for (final e in await store.copies(source())) e.name], ['Notes.txt', 'Report.txt']);
  });

  test('an unedited copy is opened again only under its own name', () async {
    await store.openCopy(source());
    await store.openCopy(source('b', 'Report.txt'));
    expect(opened.last.path, endsWith('Report.txt'));
    expect(opened.last.readAsBytesSync(), good);
    expect(opened.first.existsSync(), isTrue);
    await store.openCopy(source());
    expect(opened.last.path, opened.first.path);
    expect(await states(), [CopyState.unchanged, CopyState.unchanged]);
  });

  test('a copy whose recorded name can\'t be used is busy, never read or dropped', () async {
    await store.openCopy(source());
    inPlace(opened.single);
    final e = (await store.copies(source())).single;
    final own = opened.single.parent.parent.path;
    File('$own/secret.txt').writeAsBytesSync(edited);
    File('$own/name').writeAsStringSync('../secret.txt');
    final now = (await store.copies(source())).single;
    expect((now.state, now.name), (CopyState.busy, null));
    await expectLater(store.snapshot(source(), e), throwsA(isA<FileSystemException>()));
    expect(opened.single.readAsBytesSync(), edited);
  });

  test('a snapshot refuses other bytes of the same length and time', () async {
    await store.openCopy(source());
    inPlace(opened.single);
    final e = (await store.copies(source())).single;
    final time = opened.single.lastModifiedSync();
    opened.single
      ..writeAsBytesSync(Uint8List.fromList(edited)..[20] ^= 0xff, flush: true)
      ..setLastModifiedSync(time);
    await expectLater(store.snapshot(source(), e), throwsA(isA<FileSystemException>()));
  });

  test('a snapshot is only the bytes that were listed', () async {
    await store.openCopy(source());
    inPlace(opened.single);
    final e = (await store.copies(source())).single;
    expect((await store.snapshot(source(), e)).bytes, edited);
    opened.single.writeAsBytesSync([1, 2, 3]);
    await expectLater(
      store.snapshot(source(), e),
      throwsA(isA<FileSystemException>()),
    );
    final outside = CopyEdit(
      id: '../b',
      state: CopyState.edited,
      hash: e.hash,
      length: e.length,
    );
    await expectLater(
      store.snapshot(source(), outside),
      throwsA(isA<FileSystemException>()),
    );
  });

  test(
    'an edited file of an earlier version is named once and left alone',
    () async {
      final old = File('${root.path}/legacy/${hash.substring(0, 16)}/Notes.txt')
        ..createSync(recursive: true)
        ..writeAsBytesSync(edited);
      await store.openCopy(source());
      await store.openCopy(source());
      expect(notices.single, allOf(contains('Notes.txt'), contains('legacy')));
      expect(old.readAsBytesSync(), edited);
    },
  );

  // What the build before working copies made of a name.
  final long = '${'Quarterly plan ' * 8}end.txt';
  for (final (what, name, before) in [
    ('a long name', long, long),
    ('a name with reordering characters', 'Plan\u202egnp\u200b.txt', 'Plan\u202egnp\u200b.txt'),
    ('a name with path characters', 'a/b:c.txt', 'a_b_c.txt'),
    ('a device name', 'nul.txt', 'file.txt'),
  ]) {
    test('an edited file of an earlier version is found under $what, and left alone', () async {
      final old = File('${root.path}/legacy/${hash.substring(0, 16)}/$before')
        ..createSync(recursive: true)
        ..writeAsBytesSync(edited);
      final at = old.lastModifiedSync();
      await store.openCopy(CopySource(boxId: 'b', name: name, hash: hash, size: good.length, fileName: asset().uri.pathSegments.last));
      expect(opened, hasLength(1));
      expect(notices.single, contains('An earlier edit of'));
      expect(notices.single, isNot(matches(RegExp('[\u200b\u202e]'))));
      expect(old.readAsBytesSync(), edited);
      expect(old.lastModifiedSync(), at);
    });
  }

  test('iOS and Android have no folder, so nothing is copied, and the user is told so', () async {
    for (final os in ['ios', 'android']) {
      expect(defaultWorkingCopiesDirectory(platform: os, environment: {'HOME': root.absolute.path}), isNull);
    }
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(defaultWorkingCopiesDirectory(environment: {'HOME': root.absolute.path}), isNull);
    final s = PageAttachments(
      pageFolder: Directory('${root.path}/pages'),
      pageId: 'p',
      storage: () => AttachmentStorage.folder,
      cacheDirectory: Directory('${root.path}/cache'),
      onNotice: notices.add,
      opener: (f) async => opened.add(f),
      watch: false,
    );
    addTearDown(s.dispose);
    await s.openCopy(source());
    expect(opened, isEmpty);
    expect(notices, ["Files can't be opened in another app on this device."]);
    expect(await s.copies(source()), isEmpty);
  });

  test('the folder is this device\'s own app data, never the roaming one', () {
    String? at(String platform, Map<String, String> env) =>
        defaultWorkingCopiesDirectory(
          platform: platform,
          environment: env,
        )?.path.replaceAll(r'\', '/');
    final home = root.absolute.path.replaceAll(r'\', '/');
    expect(
      at('windows', {'LOCALAPPDATA': home, 'APPDATA': '$home/Roaming'}),
      '$home/Noted/open',
    );
    expect(at('windows', {'APPDATA': '$home/Roaming'}), isNull);
    expect(at('windows', {'LOCALAPPDATA': 'relative'}), isNull);
    expect(
      at('macos', {'HOME': home}),
      '$home/Library/Application Support/Noted/open',
    );
    expect(at('linux', {'HOME': home}), '$home/.local/share/Noted/open');
    expect(
      at('linux', {'HOME': home, 'XDG_DATA_HOME': '$home/data'}),
      '$home/data/Noted/open',
    );
    expect(at('linux', {}), isNull);
  });

  group('no copy is made under a linked folder (run-diff-2 R-4)', () {
    // [at] becomes a link to a folder elsewhere, which takes over what was
    // there. False where links can't be made.
    bool relink(String at) {
      final target = Directory('${root.path}/target');
      final there = Directory(at);
      there.existsSync() ? there.renameSync(target.path) : target.createSync();
      there.parent.createSync(recursive: true);
      try {
        Link(at).createSync(target.path);
      } on FileSystemException {
        markTestSkipped('This system does not allow creating links here.');
        return false;
      }
      return true;
    }

    // The files below the folder a link leads to.
    List<File> written() =>
        Directory('${root.path}/target').listSync(recursive: true).whereType<File>().toList();

    for (final (what, at) in [
      ('the app data folder', 'device'),
      ('a folder above it', 'above'),
    ]) {
      for (final slash in ['', '/']) {
        test('$what is a link${slash.isEmpty ? '' : ', written with a slash at its end'}', () async {
          if (!relink('${root.path}/$at')) return;
          final below = at == 'above' ? '/data' : '';
          final copies = Directory('${root.path}/$at$slash$below/Noted/open');
          await make(copies: copies).openCopy(source());
          expect(opened, isEmpty);
          expect(notices, [openCopyFailedNotice]);
          expect(Directory('${root.path}/target').listSync(), isEmpty, reason: 'not even a folder');
        });
      }
    }

    test('the folder of this attachment\'s copies is a link', () async {
      if (!relink('${copiesRoot().path}/${WorkingCopies.keyOf('p', 'b', hash)}')) return;
      await store.openCopy(source());
      expect(opened, isEmpty);
      expect(notices, [openCopyFailedNotice]);
      expect(Directory('${root.path}/target').listSync(), isEmpty);
      await store.openCopy(source('other'));
      expect(opened, hasLength(1), reason: 'only that one is refused');
    });

    test('an edit made before the folder was a link is still listed and read; no new copy is made', () async {
      await store.openCopy(source());
      inPlace(opened.single);
      if (!relink('${root.path}/device')) return;
      final before = written().length;
      final e = (await store.copies(source())).single;
      expect(e.state, CopyState.edited);
      expect((await store.snapshot(source(), e)).bytes, edited);
      await store.openCopy(source());
      expect(opened, hasLength(1));
      expect(notices, [openCopyFailedNotice]);
      expect(written(), hasLength(before));
    });

    // A store whose copies are in [root], where [linked] says what is a link.
    PageAttachments pretending(bool Function(String path) linked) {
      final s = PageAttachments(
        pageFolder: Directory('${root.path}/pages'),
        pageId: 'p',
        storage: () => AttachmentStorage.folder,
        cacheDirectory: Directory('${root.path}/cache'),
        onNotice: notices.add,
        opener: (f) async => opened.add(f),
        workingCopies: WorkingCopies(
          copiesRoot(),
          legacyRoot: Directory('${root.path}/legacy'),
          settle: () async {},
          typeAt: (path) => linked(path)
              ? FileSystemEntityType.link
              : FileSystemEntityType.directory,
        ),
        watch: false,
      );
      addTearDown(s.dispose);
      return s;
    }

    test('a link directly under the root is the system\'s own, except on Windows; one below it is refused', () async {
      // The folders above the copies, the one directly under the root first.
      final above = <String>[];
      for (var at = copiesRoot().absolute; at.parent.path != at.path; at = at.parent) {
        above.insert(0, at.path);
      }
      await pretending((path) => path == above.first).openCopy(source());
      expect(opened, hasLength(Platform.isWindows ? 0 : 1));
      expect(notices, Platform.isWindows ? [openCopyFailedNotice] : isEmpty);
      opened.clear();
      notices.clear();
      await pretending((path) => path == above[1]).openCopy(source('other'));
      expect(opened, isEmpty);
      expect(notices, [openCopyFailedNotice]);
    });

    test('a folder that becomes a link while the copy\'s folders are made: no bytes are written', () async {
      final own = RegExp(r'copy-[^\\/]*$');
      await pretending(own.hasMatch).openCopy(source());
      expect(opened, isEmpty);
      expect(notices, [openCopyFailedNotice]);
      expect(copiesRoot().listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('an unchanged copy that is under a link now is not opened again; an edit there is still listed', () async {
      await store.openCopy(source());
      await store.openCopy(source('other'));
      inPlace(opened.last);
      if (!relink('${root.path}/device')) return;
      final before = written().length;
      await store.openCopy(source());
      expect(opened, hasLength(2));
      expect(notices, [openCopyFailedNotice]);
      expect(written(), hasLength(before));
      expect(await states(), [CopyState.unchanged]);
      final e = (await store.copies(source('other'))).single;
      expect(e.state, CopyState.edited);
      expect((await store.snapshot(source('other'), e)).bytes, edited);
    });
  });
}
