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
}
