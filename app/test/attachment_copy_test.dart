// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The attachment copy helpers delete only what they can verify (0124, 0130):
// the rollback of a copy, the removal of a copied source and the sweep of
// what a crashed delete left aside.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted_core/noted_core.dart' show storedReadObserver;
import 'support/notebook_folder.dart';
import 'package:noted_canvas/noted_canvas.dart' show AttachmentState;
import 'package:noted_core/noted_core.dart' show ContentIdentity, StorageBusy, attachmentFileName, contentHash;
import 'package:noted_core/noted_core.dart'
    show CoordinatedWrite, CoordinationKind, StorageCoordinator, registerCoordinator, unregisterCoordinator;
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;
import 'support/io_trace.dart' show IoTrace, TracingIoOverrides;

void main() {
  late Directory root;
  late Directory from;
  late Directory to;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_attcopy');
    from = await Directory('${root.path}/from').create();
    to = Directory('${root.path}/to');
  });

  tearDown(() async {
    await deleteTestFolder(root);
  });

  File f(Directory d, String name) => File('${d.path}/$name');

  // Codex discovery 3, R-9 (D-9): with createParents false no folder above the
  // one being made is ever made again, at the top or in the descent.
  group('createParents false makes no missing ancestor', () {
    test('a missing parent of the destination: the copy throws and the parent is not made', () async {
      f(from, 'x.txt').writeAsStringSync('one');
      final missing = Directory('${root.path}/gone');
      final dest = Directory('${missing.path}/to');
      await expectLater(copyAttachmentTree(from, dest, AttachmentCopy(), createParents: false), throwsA(isA<FileSystemException>()));
      expect(missing.existsSync(), isFalse, reason: 'no ancestor recreated');
    });

    test('a folder removed during the descent: the copy throws and the folder is not made again', () async {
      Directory('${from.path}/a/b').createSync(recursive: true);
      f(Directory('${from.path}/a/b'), 'z.txt').writeAsStringSync('z');
      final real = root.resolveSymbolicLinksSync();
      final a = '$real${Platform.pathSeparator}to${Platform.pathSeparator}a';
      // Removes to/a (still empty) as the descent is about to make to/a/b in it.
      final c = _BeforeWriteIn(a, () => Directory(a).deleteSync());
      registerCoordinator(real, c);
      addTearDown(() => unregisterCoordinator(real));
      await expectLater(
        copyAttachmentTree(Directory('$real/from'), Directory('$real/to'), AttachmentCopy(), createParents: false),
        throwsA(isA<FileSystemException>()),
      );
      expect(c.fired, isTrue);
      expect(Directory(a).existsSync(), isFalse, reason: 'no ancestor recreated in the descent');
    });
  });

  test('R-1: the rollback of a copy keeps a file that changed after it was published', () async {
    f(from, 'x.txt').writeAsStringSync('one');
    f(from, 'y.txt').writeAsStringSync('two');
    final r = AttachmentCopy();
    await copyAttachmentTree(from, to, r);
    expect(r.created, hasLength(3), reason: 'the folder and two files');

    f(to, 'x.txt').writeAsStringSync('changed by a sync client');

    expect(await removeCreated(r), isFalse, reason: 'something was kept');
    expect(f(to, 'x.txt').readAsStringSync(), 'changed by a sync client');
    expect(
      f(to, 'y.txt').existsSync(),
      isFalse,
      reason: 'the unchanged copy goes',
    );
    expect(
      to.existsSync(),
      isTrue,
      reason: 'the folder still holds the kept file',
    );
    expect(to.listSync().where((e) => e.path.contains('.cas-')), isEmpty);
  });

  test(
    'the rollback of an unchanged copy removes every file and folder it made',
    () async {
      f(from, 'x.txt').writeAsStringSync('one');
      final r = AttachmentCopy();
      await copyAttachmentTree(from, to, r);
      expect(await removeCreated(r), isTrue);
      expect(to.existsSync(), isFalse);
    },
  );

  test(
    'R-1: an original set aside by a crashed delete is swept back, and copied',
    () async {
      // What deleteFileIfMatches leaves when the process stops after the move aside.
      f(from, 'x.txt.4242-1a-2b.cas-old').writeAsStringSync('one');

      final r = AttachmentCopy();
      await copyAttachmentTree(from, to, r);

      expect(
        f(from, 'x.txt').readAsStringSync(),
        'one',
        reason: 'put back where it was',
      );
      expect(
        f(to, 'x.txt').readAsStringSync(),
        'one',
        reason: 'and copied with the rest',
      );
      expect(
        from.listSync().where((e) => e.path.endsWith('.cas-old')),
        isEmpty,
      );
      expect(r.keptAside, isEmpty);
    },
  );

  test(
    'a swept-back original never replaces a file that is there now',
    () async {
      f(from, 'x.txt.4242-1a-2b.cas-old').writeAsStringSync('old');
      f(from, 'x.txt').writeAsStringSync('newer');

      final r = AttachmentCopy();
      await sweepAttachmentLeftovers(from, r);
      expect(
        r.keptAside.single,
        contains('-recovered-'),
        reason: 'reported, not silent',
      );

      expect(f(from, 'x.txt').readAsStringSync(), 'newer');
      final kept = from.listSync().whereType<File>().where(
        (e) => e.path.contains('-recovered-'),
      );
      expect(kept.map((e) => e.readAsStringSync()), [
        'old',
      ], reason: 'kept as a copy, not deleted');
    },
  );

  test('10: a hash-named target that fails its hash is kept as .damaged-<hex> and the good copy takes its name (what templates use)', () async {
    final good = List<int>.generate(40, (i) => i);
    final hash = contentHash(good);
    final name = '$hash.png';
    f(from, name).writeAsBytesSync(good);
    to.createSync();
    final old = List<int>.filled(40, 9);
    f(to, name).writeAsBytesSync(old);
    final r = AttachmentCopy();
    await copyAttachmentTree(from, to, r);
    final aside = damagedCopyName(name, contentHash(old));
    expect(f(to, name).readAsBytesSync(), good);
    expect(f(to, aside).readAsBytesSync(), old);
    expect(r.damagedKept, hasLength(1));
    expect(r.damagedKept.single.aside, aside);
    expect(r.damagedKept.single.name, name);
    expect(r.damagedKept.single.incomplete, isFalse);
    expect(r.differing, isEmpty);
    expect(r.stillChanging, isEmpty);
    expect(r.verified, hasLength(1));
  });

  test('a shorter target is recorded as incomplete', () async {
    final good = List<int>.generate(40, (i) => i);
    final name = contentHash(good);
    f(from, name).writeAsBytesSync(good);
    to.createSync();
    f(to, name).writeAsBytesSync([1, 2]);
    final r = AttachmentCopy();
    await copyAttachmentTree(from, to, r);
    expect(r.damagedKept.single.incomplete, isTrue);
    expect(f(to, name).readAsBytesSync(), good);
    expect(f(to, damagedCopyName(name, contentHash([1, 2]))).readAsBytesSync(), [1, 2]);
  });

  // --- t2a: nothing is read, copied or written in a not-downloaded file's place -

  group('a file that is not downloaded (t2a)', () {
    late _Opens trace;
    final good = List<int>.generate(40, (i) => i);
    final name = '${contentHash(good)}.bin';

    setUp(() {
      trace = _Opens();
      storedReadObserver = null;
    });
    tearDown(() => debugDatalessPaths = null);

    // Runs [body] with every file operation recorded.
    Future<T> traced<T>(Future<T> Function() body) =>
        IOOverrides.runWithIOOverrides(body, TracingIoOverrides(trace));

    void expectNoOpen(String path) {
      final key = path.replaceAll(r'\', '/').toLowerCase();
      expect(
        trace.opens.where((o) => o.toLowerCase().endsWith(key)),
        isEmpty,
        reason: 'nothing opened or read $path: ${trace.opens}',
      );
    }

    test('checkAttachmentFile answers syncing with notDownloaded, before any stat or open', () async {
      f(from, name).writeAsBytesSync(good);
      debugMarkDataless(f(from, name).path);
      final c = await traced(() => checkAttachmentFile(f(from, name), contentHash(good), good.length));
      expect(c.state, AttachmentState.syncing);
      expect(c.notDownloaded, isTrue);
      expect(trace.ops.where((o) => o.endsWith(name)), isEmpty, reason: 'not even a stat: ${trace.ops}');
    });

    test('checkAttachmentFile: a stub with no file is not downloaded', () async {
      f(from, '.$name.icloud').writeAsStringSync('');
      final c = await checkAttachmentFile(f(from, name), contentHash(good), good.length);
      expect(c.notDownloaded, isTrue);
      expect(c.state, AttachmentState.syncing);
    });

    test('copyAttachmentFile: a source that is not downloaded is not read, and nothing is made', () async {
      f(from, name).writeAsBytesSync(good);
      debugMarkDataless(f(from, name).path);
      to.createSync();
      final r = AttachmentCopy();
      await traced(() => copyAttachmentFile(f(from, name), f(to, name).path, name, r));
      expect(_n(r.notDownloaded), _n([f(from, name).path]));
      expect(r.created, isEmpty);
      expect(to.listSync(), isEmpty, reason: 'not even a temporary file stays');
      expectNoOpen(f(from, name).path);
    });

    test('copyAttachmentFile: a target that is not downloaded is not read and not set aside', () async {
      f(from, name).writeAsBytesSync(good);
      to.createSync();
      f(to, name).writeAsBytesSync(good.sublist(0, 5));
      debugMarkDataless(f(to, name).path);
      final r = AttachmentCopy();
      await traced(() => copyAttachmentFile(f(from, name), f(to, name).path, name, r));
      expect(_n(r.notDownloaded), _n([f(to, name).path]));
      expect(r.damagedKept, isEmpty);
      expect(r.verified, isEmpty);
      expect(to.listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last), [name]);
      expectNoOpen(f(to, name).path);
    });

    test('copyAttachmentFile: only a stub at the target counts as taken, and is not downloaded', () async {
      f(from, name).writeAsBytesSync(good);
      to.createSync();
      f(to, '.$name.icloud').writeAsStringSync('');
      final r = AttachmentCopy();
      await copyAttachmentFile(f(from, name), f(to, name).path, name, r);
      expect(_n(r.notDownloaded), _n([f(to, name).path]));
      expect(f(to, name).existsSync(), isFalse);
    });

    test('_settleExisting: a source that is not downloaded is not hashed', () async {
      // A different file is at the target, so the settle would hash the source.
      f(from, name).writeAsBytesSync(good);
      to.createSync();
      f(to, name).writeAsBytesSync([1, 2, 3]);
      debugMarkDataless(f(from, name).path);
      final r = AttachmentCopy();
      await traced(() => copyAttachmentFile(f(from, name), f(to, name).path, name, r));
      expect(_n(r.notDownloaded), contains(_n([f(from, name).path]).single));
      expect(r.damagedKept, isEmpty);
      expect(f(to, name).readAsBytesSync(), [1, 2, 3], reason: 'the target was not touched');
      expectNoOpen(f(from, name).path);
    });

    test('attachmentNameToTake: an unfinished write that is not downloaded is not hashed, and is listed', () async {
      final tmp = f(from, '$name.tmp');
      f(from, '$name.tmp').writeAsBytesSync(good);
      debugMarkDataless(tmp.path);
      final r = AttachmentCopy();
      final taken = await traced(() => attachmentNameToTake(tmp, '$name.tmp', r));
      expect(taken, isNull);
      expect(_n(r.notDownloaded), _n([tmp.path]));
      expectNoOpen(tmp.path);
    });

    test('sweepAttachmentLeftovers: a leftover that is not downloaded is not hashed or put back', () async {
      final left = f(from, '$name.1700000000000000-1.tmp');
      left.writeAsBytesSync(good);
      debugMarkDataless(left.path);
      final r = AttachmentCopy();
      await traced(() => sweepAttachmentLeftovers(from, r));
      expect(_n(r.notDownloaded), _n([left.path]));
      expect(left.existsSync(), isTrue);
      expect(f(from, name).existsSync(), isFalse, reason: 'not put back');
      expectNoOpen(left.path);
    });

    test('sweepAttachmentLeftovers: the target of a leftover that is not downloaded is not compared', () async {
      final left = f(from, '$name.1700000000000000-1.tmp');
      left.writeAsBytesSync(good);
      f(from, name).writeAsBytesSync(good);
      debugMarkDataless(f(from, name).path);
      final r = AttachmentCopy();
      await traced(() => sweepAttachmentLeftovers(from, r));
      expect(_n(r.notDownloaded), _n([f(from, name).path]));
      expect(left.existsSync(), isTrue, reason: 'the leftover is not deleted as a duplicate');
      expectNoOpen(f(from, name).path);
    });

    test('copyAttachmentTree: a stub is asked for, never copied as a file', () async {
      f(from, name).writeAsBytesSync(good);
      f(from, '.other.bin.icloud').writeAsStringSync('');
      final r = AttachmentCopy();
      await copyAttachmentTree(from, to, r);
      expect(_n(r.notDownloaded), _n(['${from.path}${Platform.pathSeparator}other.bin']));
      expect(to.listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last), [name]);
    });

    test('keepGoodCopy: a kept copy that is not downloaded is not used, and no second one is written', () async {
      final bytes = Uint8List.fromList(good);
      to.createSync();
      final kept = f(to, '$name.kept-1');
      kept.writeAsBytesSync(good);
      debugMarkDataless(kept.path);
      await expectLater(
        keepGoodCopy(to, name, bytes),
        throwsA(isA<StorageBusy>().having((e) => _n(e.paths), 'paths', _n([kept.path]))),
      );
      expect(to.listSync().length, 1);
    });

    test('restoreKeptCopy: a kept copy that is not downloaded is not used', () async {
      to.createSync();
      final kept = f(to, '$name.kept-1');
      kept.writeAsBytesSync(good);
      debugMarkDataless(kept.path);
      final held = <String>[];
      expect(await restoreKeptCopy(to, name, contentHash(good), good.length, notDownloaded: held), isFalse);
      expect(_n(held), _n([kept.path]));
      expect(f(to, name).existsSync(), isFalse);
    });
  });

  group('R-1 (t2): a delete justified by another copy re-checks that copy', () {
    final data = Uint8List.fromList([1, 2, 3, 4]);
    final hashName = '${contentHash(data)}.txt';
    final id = ContentIdentity(data.length, contentHash(data));
    bool never(String _) => false;

    test('the duplicate leftover stays when the target is rewritten in place (same size, time put back) inside the checked delete', () async {
      f(from, hashName).writeAsBytesSync(data);
      final left = f(from, '$hashName.1700000000000-3.tmp')..writeAsBytesSync(data);
      attachmentLeftoverBeforeFinalCheckHook = (_) async {
        final t = f(from, hashName);
        final when = t.lastModifiedSync();
        t.writeAsBytesSync([9, 9, 9, 9]);
        t.setLastModifiedSync(when);
      };
      addTearDown(() => attachmentLeftoverBeforeFinalCheckHook = null);
      final r = AttachmentCopy();
      await sweepAttachmentLeftovers(from, r);
      expect(left.readAsBytesSync(), data, reason: 'the only good copy stays under its name');
      expect(f(from, hashName).readAsBytesSync(), [9, 9, 9, 9]);
      expect(r.keptAside.map((p) => p.replaceAll(r'\', '/')), ['${from.path.replaceAll(r'\', '/')}/${left.path.split(RegExp(r'[\/]')).last}']);
    });

    test('(regression) the duplicate leftover goes when the target still holds it', () async {
      f(from, hashName).writeAsBytesSync(data);
      final left = f(from, '$hashName.1700000000000-3.tmp')..writeAsBytesSync(data);
      final r = AttachmentCopy();
      await sweepAttachmentLeftovers(from, r);
      expect(left.existsSync(), isFalse);
      expect(r.keptAside, isEmpty);
    });

    test('a duplicate leftover whose target is evicted is kept', () async {
      f(from, hashName).writeAsBytesSync(data);
      final left = f(from, '$hashName.1700000000000-3.tmp')..writeAsBytesSync(data);
      final target = f(from, hashName).path;
      final r = AttachmentCopy();
      await sweepAttachmentLeftovers(from, r, isPlaceholder: (p) => _n([p]).single == _n([target]).single);
      expect(left.existsSync(), isTrue);
      expect(f(from, hashName).readAsBytesSync(), data);
    });

    test('(regression) a -recovered- file in an assets folder is still copied (the shared rule is unchanged)', () async {
      f(from, 'photo-recovered-0123abcd.txt').writeAsStringSync('kept');
      await copyAttachmentTree(from, to, AttachmentCopy());
      expect(f(to, 'photo-recovered-0123abcd.txt').readAsStringSync(), 'kept');
    });

    group('copyHeldSync', () {
      test('a file that holds the identity is held', () {
        f(from, 'a').writeAsBytesSync(data);
        expect(copyHeldSync(f(from, 'a').path, id, isPlaceholder: never), CopyHeld.held);
      });

      test('a same-size rewrite with the time put back is changed', () {
        final a = f(from, 'a')..writeAsBytesSync(data);
        final when = a.lastModifiedSync();
        a.writeAsBytesSync([9, 9, 9, 9]);
        a.setLastModifiedSync(when);
        expect(copyHeldSync(a.path, id, isPlaceholder: never), CopyHeld.changed);
      });

      test('another length is changed', () {
        f(from, 'a').writeAsBytesSync([1, 2, 3]);
        expect(copyHeldSync(f(from, 'a').path, id, isPlaceholder: never), CopyHeld.changed);
      });

      test('a folder is changed', () {
        Directory('${from.path}/a').createSync();
        expect(copyHeldSync('${from.path}/a', id, isPlaceholder: never), CopyHeld.changed);
      });

      test('a link is changed, not followed', () {
        f(from, 'a').writeAsBytesSync(data);
        try {
          Link('${from.path}/l').createSync(f(from, 'a').path);
        } on FileSystemException {
          markTestSkipped('links need rights here');
          return;
        }
        expect(copyHeldSync('${from.path}/l', id, isPlaceholder: never), CopyHeld.changed);
      });

      test('a placeholder is notDownloaded, also when its path is absent', () {
        f(from, 'a').writeAsBytesSync(data);
        expect(copyHeldSync(f(from, 'a').path, id, isPlaceholder: (_) => true), CopyHeld.notDownloaded);
        expect(copyHeldSync(f(from, 'stub').path, id, isPlaceholder: (_) => true), CopyHeld.notDownloaded);
      });

      test('a dataless file is notDownloaded', () {
        f(from, 'a').writeAsBytesSync(data);
        debugMarkDataless(f(from, 'a').path);
        addTearDown(() => debugDatalessPaths = null);
        expect(copyHeldSync(f(from, 'a').path, id, isPlaceholder: never), CopyHeld.notDownloaded);
      });

      test('a missing file is unreadable, never a throw', () {
        expect(copyHeldSync(f(from, 'nope').path, id, isPlaceholder: never), CopyHeld.unreadable);
      });

      test('a throwing placeholder check is unreadable, never a throw', () {
        f(from, 'a').writeAsBytesSync(data);
        expect(copyHeldSync(f(from, 'a').path, id, isPlaceholder: (_) => throw StateError('x')), CopyHeld.unreadable);
      });

      test('a file that can not be read is unreadable', () {
        final a = f(from, 'a')..writeAsBytesSync(data);
        final raf = a.openSync(mode: FileMode.append);
        try {
          raf.lockSync(FileLock.exclusive);
        } on Object {
          raf.closeSync();
          markTestSkipped('a read-blocking lock is a Windows case');
          return;
        }
        addTearDown(raf.closeSync);
        if (!Platform.isWindows) {
          markTestSkipped('a read-blocking lock is a Windows case');
          return;
        }
        expect(copyHeldSync(a.path, id, isPlaceholder: never), CopyHeld.unreadable);
      });
    });
  });

  group('a copy is deleted only while its other copy holds the bytes (run 2026-12-01-02, task 4)', () {
    tearDown(() {
      attachmentAfterPublishHook = null;
      debugDatalessPaths = null;
    });

    // Equal-length other bytes with the modified time put back: only a read sees it.
    void rewrite(File file, List<int> bytes) {
      final t = file.lastModifiedSync();
      file.writeAsBytesSync(bytes);
      file.setLastModifiedSync(t);
    }

    test('P2: a source that changed after the publish keeps the copy and the source', () async {
      final src = f(from, 'x.txt')..writeAsStringSync('original');
      final published = ContentIdentity(8, contentHash(Uint8List.fromList('original'.codeUnits)));
      attachmentAfterPublishHook = (s, t) async => rewrite(s, 'OTHERBYT'.codeUnits);
      await to.create();
      final r = AttachmentCopy();
      await expectLater(
        copyAttachmentFile(src, '${to.path}/x.txt', 'x.txt', r),
        throwsA(isA<FileSystemException>().having((e) => e.message, 'message', contains('both are kept'))),
      );
      expect(f(to, 'x.txt').readAsStringSync(), 'original', reason: 'the published bytes are kept');
      expect(await ContentIdentity.ofFile(f(to, 'x.txt').path), published);
      expect(src.readAsStringSync(), 'OTHERBYT', reason: 'the source is not touched');
      expect(r.sourceChanged.single.target.path, f(to, 'x.txt').path);
      expect(r.created, isEmpty, reason: 'no rollback deletes it');
      expect(r.verified, isEmpty);
      expect(await removeCreated(r), isTrue);
      expect(f(to, 'x.txt').existsSync(), isTrue);
    });

    test('P2: a target replaced after the publish is not deleted and is reported as differing', () async {
      final src = f(from, 'x.txt')..writeAsStringSync('original');
      attachmentAfterPublishHook = (s, t) async => rewrite(File(t), 'someone!'.codeUnits);
      await to.create();
      final r = AttachmentCopy();
      await expectLater(copyAttachmentFile(src, '${to.path}/x.txt', 'x.txt', r), throwsA(isA<FileSystemException>()));
      expect(f(to, 'x.txt').readAsStringSync(), 'someone!');
      expect(r.differing, [f(to, 'x.txt').path]);
      expect(r.created, isEmpty);
      expect(r.sourceChanged, isEmpty);
    });

    test('P2: a hash-named copy whose source changed during the stream is also differing', () async {
      final good = Uint8List.fromList(List.generate(30, (i) => i));
      final name = attachmentFileName(contentHash(good), 'bin');
      final src = f(from, name)..writeAsBytesSync(List.filled(30, 7)); // not the bytes its name says
      attachmentAfterPublishHook = (s, t) async => rewrite(s, List.filled(30, 8));
      await to.create();
      final r = AttachmentCopy();
      await expectLater(copyAttachmentFile(src, '${to.path}/$name', name, r), throwsA(isA<FileSystemException>()));
      expect(f(to, name).readAsBytesSync(), List.filled(30, 7), reason: 'kept');
      expect(r.sourceChanged, hasLength(1));
      expect(r.differing, [f(to, name).path], reason: 'not trusted under its name');
    });

    test('P2: a target that is not downloaded after the publish stays in created (regression)', () async {
      final src = f(from, 'x.txt')..writeAsStringSync('original');
      attachmentAfterPublishHook = (s, t) async => debugMarkDataless(t);
      await to.create();
      final r = AttachmentCopy();
      await copyAttachmentFile(src, '${to.path}/x.txt', 'x.txt', r);
      expect(r.notDownloaded, contains(f(to, 'x.txt').path));
      expect(r.created, [f(to, 'x.txt').path]);
      expect(r.verified, isEmpty);
      expect(r.sourceChanged, isEmpty);
    });

    test('P2: an unchanged source verifies the copy (regression)', () async {
      final src = f(from, 'x.txt')..writeAsStringSync('original');
      await to.create();
      final r = AttachmentCopy();
      await copyAttachmentFile(src, '${to.path}/x.txt', 'x.txt', r);
      expect(r.verified, hasLength(1));
      expect(r.sourceChanged, isEmpty);
      expect(r.created, [f(to, 'x.txt').path]);
      expect(r.createdFrom[f(to, 'x.txt').path], src.path);
    });

    Future<AttachmentCopy> copied([Map<String, String> files = const {'x.txt': 'one'}]) async {
      for (final e in files.entries) {
        f(from, e.key).writeAsStringSync(e.value);
      }
      final r = AttachmentCopy();
      await copyAttachmentTree(from, to, r);
      return r;
    }

    test('P3: a source replaced with other bytes keeps the copy, with its reason and folder', () async {
      final r = await copied();
      rewrite(f(from, 'x.txt'), 'two'.codeUnits);
      final res = await removeCreatedDetailed(r);
      expect(res.complete, isFalse);
      expect(res.retained.single.reason, RetainReason.sourceChanged);
      expect(res.retained.single.folder.replaceAll(r'\', '/'), to.path.replaceAll(r'\', '/'));
      expect(r.retained, hasLength(1));
      expect(f(to, 'x.txt').readAsStringSync(), 'one', reason: 'the copy is the only good one');
      expect(to.existsSync(), isTrue, reason: 'its folder stays');
    });

    test('P3: a deleted, evicted or unreadable source keeps the copy', () async {
      var r = await copied();
      f(from, 'x.txt').deleteSync();
      var res = await removeCreatedDetailed(r);
      expect(res.retained.single.reason, RetainReason.sourceUnreadable);
      expect(f(to, 'x.txt').existsSync(), isTrue);

      to.deleteSync(recursive: true);
      r = await copied();
      res = await removeCreatedDetailed(r, isPlaceholder: (p) => p.endsWith('x.txt'));
      expect(res.retained.single.reason, RetainReason.sourceNotDownloaded);
      expect(f(to, 'x.txt').existsSync(), isTrue);
      expect(f(from, 'x.txt').readAsStringSync(), 'one', reason: 'a placeholder is not read');
    });

    test('P3: a copy that changed itself is targetChanged, and the last look is per file', () async {
      final r = await copied({'a.txt': 'aaa', 'b.txt': 'bbb'});
      // created reversed: b.txt goes first (its source changed), then a.txt (its copy changed).
      rewrite(f(from, 'b.txt'), 'BBB'.codeUnits);
      rewrite(f(to, 'a.txt'), 'AAA'.codeUnits);
      final res = await removeCreatedDetailed(r);
      final byName = {for (final c in res.retained) c.path.split(RegExp(r'[\\/]')).last: c.reason};
      expect(byName, {'b.txt': RetainReason.sourceChanged, 'a.txt': RetainReason.targetChanged});
    });

    test('P3: a source that can not be read keeps the copy; so does a copy the delete can not settle', () async {
      final r = await copied();
      var raf = f(from, 'x.txt').openSync(mode: FileMode.append);
      try {
        raf.lockSync(FileLock.exclusive);
      } on Object {
        raf.closeSync();
        markTestSkipped('a read-blocking lock is a Windows case');
        return;
      }
      if (!Platform.isWindows) {
        raf.closeSync();
        markTestSkipped('a read-blocking lock is a Windows case');
        return;
      }
      var res = await removeCreatedDetailed(r);
      raf.closeSync();
      expect(res.retained.single.reason, RetainReason.sourceUnreadable);
      expect(f(to, 'x.txt').readAsStringSync(), 'one');

      // The copy itself held open without sharing: kept, with a reason either way.
      raf = f(to, 'x.txt').openSync(mode: FileMode.append);
      raf.lockSync(FileLock.exclusive);
      res = await removeCreatedDetailed(r);
      raf.closeSync();
      expect(res.complete, isFalse);
      expect(res.retained.single.reason, anyOf(RetainReason.uncertain, RetainReason.targetChanged));
      expect(f(to, 'x.txt').readAsStringSync(), 'one');
    });

    test('P2: the message calls a copy removable only when it does not match its name', () async {
      final src = f(from, 'x.txt')..writeAsStringSync('original');
      attachmentAfterPublishHook = (s, t) async => rewrite(s, 'OTHERBYT'.codeUnits);
      await to.create();
      Object? plain;
      try {
        await copyAttachmentFile(src, '${to.path}/x.txt', 'x.txt', AttachmentCopy());
      } on FileSystemException catch (e) {
        plain = e.message;
      }
      expect(plain, allOf(contains('both are kept'), isNot(contains('deleted'))));
    });

    test('P3: the callers allow check keeps a copy, checked per file just before the unlink', () async {
      final r = await copied({'a.txt': 'aaa', 'b.txt': 'bbb'});
      var calls = 0;
      attachmentBeforeRemoveHook = (p) async {
        if (++calls == 2) f(root, 'marker').writeAsStringSync('x'); // between the two deletes
      };
      addTearDown(() => attachmentBeforeRemoveHook = null);
      final res = await removeCreatedDetailed(r, allow: () => !f(root, 'marker').existsSync());
      attachmentBeforeRemoveHook = null;
      expect(res.retained.single.reason, RetainReason.blocked);
      expect(to.listSync().whereType<File>(), hasLength(1), reason: 'the first went, the second was refused');
    });

    test('P3: a held source removes the copy (regression), and damagedKept.replaced follows the copy', () async {
      final good = Uint8List.fromList(List.generate(30, (i) => i + 1));
      final name = attachmentFileName(contentHash(good), 'bin');
      f(from, name).writeAsBytesSync(good);
      to.createSync();
      f(to, name).writeAsBytesSync(List.filled(30, 9)); // a damaged file at the hash name
      final r = AttachmentCopy();
      await copyAttachmentTree(from, to, r);
      expect(r.damagedKept.single.replaced, isTrue);

      rewrite(f(from, name), List.filled(30, 5));
      var res = await removeCreatedDetailed(r);
      expect(res.complete, isFalse);
      expect(r.damagedKept.single.replaced, isTrue, reason: 'the good copy is still in place');

      rewrite(f(from, name), good);
      res = await removeCreatedDetailed(r);
      expect(res.complete, isTrue);
      expect(f(to, name).existsSync(), isFalse);
      expect(r.damagedKept.single.replaced, isFalse);
    });
  });
}

// Records the operations that open or read a file.
class _Opens extends IoTrace {
  final List<String> ops = [];

  List<String> get opens => [
    for (final o in ops)
      if (o.startsWith('open') || o.startsWith('read')) o,
  ];

  @override
  int begin(String op, String path, {String? to}) {
    ops.add('$op ${path.replaceAll(r'\', '/')}');
    return super.begin(op, path, to: to);
  }
}

List<String> _n(Iterable<String> paths) => [for (final p in paths) p.replaceAll(r'\', '/')];

// A coordinator that runs [action] once, before the body of the first write
// that names [folder] as the folder written in.
class _BeforeWriteIn implements StorageCoordinator {
  _BeforeWriteIn(this.folder, this.action);

  final String folder;
  final void Function() action;
  bool fired = false;

  static String _n(String p) => p.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '').toLowerCase();

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    if (!fired && write.intents.any((i) => i.kind == CoordinationKind.write && _n(i.path) == _n(folder))) {
      fired = true;
      action();
    }
    return body();
  }
}
