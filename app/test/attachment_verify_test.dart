// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A damaged attachment is never trusted and never overwritten or deleted: the
// store keeps it aside as `<name>.damaged-<12 hex>` and tells the user (0098,
// 0131).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show AttachmentRef, readAttachment;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/working_copies.dart';

void main() {
  late Directory root;
  late Directory pages;
  late List<String> notices;
  late List<File> opened;
  late PageAttachments store;

  final good = Uint8List.fromList(List.generate(300, (i) => i % 251));
  final bad = Uint8List.fromList(good)..[10] ^= 0xff;
  final hash = contentHash(good);
  final badHash = contentHash(bad);
  final name = '$hash.bin';

  File asset(String n) => File('${pages.path}/p.assets/$n');
  String damagedName(String n, String h) => '$n.damaged-${h.substring(0, 12)}';

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_verify');
    pages = Directory('${root.path}/pages')..createSync();
    notices = [];
    opened = [];
    store = PageAttachments(
      pageFolder: pages,
      pageId: 'p',
      storage: () => AttachmentStorage.folder,
      cacheDirectory: Directory('${root.path}/cache'),
      onNotice: notices.add,
      opener: (f) async => opened.add(f),
      workingCopies: testCopies(root),
      watch: false,
    );
    addTearDown(() {
      store.dispose();
      root.deleteSync(recursive: true);
    });
  });

  void plant(Uint8List bytes) {
    Directory('${pages.path}/p.assets').createSync(recursive: true);
    asset(name).writeAsBytesSync(bytes);
  }

  group('writing over an existing file', () {
    test('a damaged file under the target name is kept aside and the good copy is written', () async {
      plant(bad);
      final s = await store.put(good, extension: 'bin');
      expect(s.fileName, name);
      expect(asset(name).readAsBytesSync(), good);
      expect(asset(damagedName(name, badHash)).readAsBytesSync(), bad);
      expect(notices.single, contains(damagedName(name, badHash)));
    });

    test('a shorter file is still syncing: left alone, the good bytes kept beside it', () async {
      plant(Uint8List.sublistView(good, 0, 50));
      await store.put(good, extension: 'bin');
      expect(asset(name).lengthSync(), 50);
      final kept = Directory('${pages.path}/p.assets').listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).where((n) => n.contains('.kept-')).single;
      expect(File('${pages.path}/p.assets/$kept').readAsBytesSync(), good);
      expect(notices.single, contains(kept));
    });

    test('when the damaged file cannot be set aside, the good bytes are kept beside it', () async {
      plant(bad);
      attachmentAfterSetAsideHook = (_) => throw const FileSystemException('injected');
      addTearDown(() => attachmentAfterSetAsideHook = null);
      await store.put(good, extension: 'bin');
      final names = Directory('${pages.path}/p.assets').listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toList();
      final kept = names.where((n) => n.contains('.kept-')).single;
      expect(File('${pages.path}/p.assets/$kept').readAsBytesSync(), good);
      expect(File('${pages.path}/p.assets/${damagedName(name, badHash)}').readAsBytesSync(), bad, reason: 'it moved before the failure');
      expect(notices.single, contains('could not be set aside'));
      expect(notices.single, contains(damagedName(name, badHash)), reason: 'says where it is');
    });

    test('a folder at the target is not touched; the good bytes are kept beside it', () async {
      Directory('${pages.path}/p.assets/$name').createSync(recursive: true);
      await store.put(good, extension: 'bin');
      expect(Directory('${pages.path}/p.assets/$name').existsSync(), isTrue);
      expect(Directory('${pages.path}/p.assets').listSync().any((e) => e.path.contains('.kept-')), isTrue);
    });

    test('a good file is left alone', () async {
      plant(good);
      await store.put(good, extension: 'bin');
      expect(asset(name).readAsBytesSync(), good);
      expect(Directory('${pages.path}/p.assets').listSync().length, 1);
      expect(notices, isEmpty);
    });

    test('the same damaged bytes met twice: nothing is deleted, the damaged file stays, one good copy is kept beside it', () async {
      plant(bad);
      await store.put(good, extension: 'bin');
      asset(name).deleteSync();
      plant(bad);
      final before = notices.length;
      await store.put(good, extension: 'bin');
      await store.put(good, extension: 'bin');
      final names = Directory('${pages.path}/p.assets').listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toList();
      expect(names, hasLength(3), reason: 'the file, the earlier aside and one kept copy');
      expect(names, containsAll([name, damagedName(name, badHash)]));
      expect(names.where((n) => n.contains('.kept-')), hasLength(1));
      expect(asset(name).readAsBytesSync(), bad, reason: 'the damaged file stays: it is never deleted');
      expect(notices.length - before, 1, reason: 'said once per page open');
    });

    test('the aside name taken: a read serves the kept good copy and says so once', () async {
      plant(bad);
      await store.put(good, extension: 'bin'); // aside made, the good copy in place
      asset(name).deleteSync();
      plant(bad);
      await store.put(good, extension: 'bin'); // aside taken: damaged stays, one kept copy
      final r1 = await store.readVerified(name, size: good.length);
      expect(r1.state, AttachmentState.ok);
      expect(r1.bytes, good);
      final r2 = await store.readVerified(name, size: good.length);
      expect(r2.bytes, good);
      expect(r2.keptAs, isNull, reason: 'reported once per open');
    });

    test('the aside name taken: the notice names the kept good copy as used and the file at its own name as damaged (discovery 2026-12-21-2, R-10)', () async {
      plant(bad);
      asset(damagedName(name, badHash)).writeAsStringSync('taken');
      asset('$name.kept-1').writeAsBytesSync(good);
      final ref = AttachmentRef(name: 'f.bin', size: good.length, hash: hash, file: name);
      final r = await readAttachment(ref, store);
      expect(r.state, AttachmentState.ok);
      expect(r.bytes, good);
      expect(notices.single, '"f.bin": the file "$name" does not match its hash, so the good copy "$name.kept-1" beside it was used. The damaged file was left where it is.');
      expect(asset(name).readAsBytesSync(), bad);
    });
  });

  group('reading and opening a folder file', () {
    test('a damaged file is kept aside, not returned, and the user is told', () async {
      plant(bad);
      final r = await store.readVerified(name, size: good.length);
      expect(r.state, AttachmentState.damaged);
      expect(r.bytes, isNull);
      expect(asset(name).existsSync(), isFalse);
      expect(asset(damagedName(name, badHash)).readAsBytesSync(), bad);
      expect(r.keptAs, damagedName(name, badHash));
      expect(notices, isEmpty, reason: 'the module tells the user, by the box name');
    });

    test('a file shorter than the recorded size is still syncing and stays', () async {
      plant(Uint8List.sublistView(good, 0, 50));
      final r = await store.readVerified(name, size: good.length);
      expect(r.state, AttachmentState.syncing);
      expect(asset(name).lengthSync(), 50);
      expect(notices, isEmpty);
    });

    test('a good file is read; a missing one is syncing', () async {
      expect((await store.readVerified(name, size: good.length)).state, AttachmentState.syncing);
      plant(good);
      final r = await store.readVerified(name, size: good.length);
      expect(r.state, AttachmentState.ok);
      expect(r.bytes, good);
    });

    test('verify finds a damaged file without keeping bytes', () async {
      plant(bad);
      final v = await store.verify(name, size: good.length);
      expect(v.state, AttachmentState.damaged);
      expect(v.keptAs, damagedName(name, badHash));
      expect(asset(damagedName(name, badHash)).existsSync(), isTrue);
    });

    test('a working copy of an embedded file that changed is kept, and a new one opens', () async {
      await store.open('Report.pdf', bytes: good);
      final copy = opened.single;
      copy.writeAsBytesSync(bad);
      await store.open('Report.pdf', bytes: good);
      expect(opened.last.path, isNot(copy.path));
      expect(opened.last.readAsBytesSync(), good);
      expect(copy.readAsBytesSync(), bad);
    });
  });

  test('a long attachment notice stays longer and can be closed', () {
    final long = attachmentNoticeBar('x' * 120);
    expect(long.duration, greaterThanOrEqualTo(const Duration(seconds: 15)));
    expect(long.showCloseIcon, isTrue);
    final short = attachmentNoticeBar(overLimitNotice);
    expect(short.duration, const Duration(milliseconds: 4000));
    expect(short.showCloseIcon, isFalse);
    expect(
      'A file in this page\'s folder is damaged, so it was not used. The damaged copy was kept as "x.damaged-0123456789ab" beside it.'.length,
      greaterThan(90),
    );
  });

  group('kept copies and the checks', () {
    test('a kept copy that was finished by its writer is put back when the file is missing', () async {
      plant(bad);
      final first = await store.readVerified(name, size: good.length);
      expect(first.state, AttachmentState.damaged);
      // The in-place writer that was mid-write when the file moved aside
      // finishes the job into the file it still holds open.
      asset(damagedName(name, badHash)).writeAsBytesSync(good);
      final again = await store.readVerified(name, size: good.length);
      expect(again.state, AttachmentState.ok);
      expect(again.bytes, good);
      expect(asset(name).readAsBytesSync(), good);
      expect(asset(damagedName(name, badHash)).existsSync(), isFalse);
    });

    test('a kept copy that is still damaged is not put back', () async {
      plant(bad);
      await store.readVerified(name, size: good.length);
      final again = await store.readVerified(name, size: good.length);
      expect(again.state, AttachmentState.syncing);
      expect(asset(name).existsSync(), isFalse);
    });

    test('a folder or link in place of the file is never trusted: syncing', () async {
      Directory('${pages.path}/p.assets/$name').createSync(recursive: true);
      final r = await store.readVerified(name, size: good.length);
      expect(r.state, AttachmentState.syncing);
    });

    test('a link in place of the file is never trusted, even to a good file', () async {
      final real = File('${root.path}/elsewhere.bin')..writeAsBytesSync(good);
      Directory('${pages.path}/p.assets').createSync(recursive: true);
      try {
        Link('${pages.path}/p.assets/$name').createSync(real.path);
      } on FileSystemException {
        return; // links need a privilege on some systems
      }
      final r = await store.readVerified(name, size: good.length);
      expect(r.state, AttachmentState.syncing);
      expect(r.bytes, isNull);
    });

    test('a file that changes while it is hashed is syncing, not damaged', () async {
      plant(bad);
      attachmentAfterHashHook = (f) async => f.writeAsBytesSync([...bad, 1]);
      addTearDown(() => attachmentAfterHashHook = null);
      final c = await checkAttachmentFile(asset(name), hash, good.length, keepBytes: true);
      expect(c.state, AttachmentState.syncing);
    });

    test('a file that is not what was checked when it is moved is put back, not renamed', () async {
      plant(good);
      // The check saw something else (as if the file was replaced since).
      final r = await setAsideDamaged(asset(name), ContentIdentity(good.length, badHash));
      expect(r.name, isNull);
      expect(r.leftAt, name);
      expect(asset(name).readAsBytesSync(), good);
      expect(Directory('${pages.path}/p.assets').listSync().length, 1);
    });

    test('a failure after the move says where the file is', () async {
      plant(bad);
      attachmentAfterSetAsideHook = (_) => throw const FileSystemException('injected');
      addTearDown(() => attachmentAfterSetAsideHook = null);
      final r = await setAsideDamaged(asset(name), ContentIdentity(bad.length, badHash));
      expect(r.name, isNull);
      expect(r.leftAt, damagedName(name, badHash));
    });
  });

  group('older readers ignore a kept damaged copy', () {
    test('it is not an attachment name, not a leftover, and not promoted', () async {
      plant(good);
      final dn = damagedName(name, badHash);
      File('${pages.path}/p.assets/$dn').writeAsBytesSync(bad);
      expect(isDamagedCopyName(dn), isTrue);
      expect(isDamagedCopyName(name), isFalse);
      expect(attachmentNameHash(dn), isNull);

      // The sweep leaves it where it is and reports nothing.
      final r = AttachmentCopy();
      await sweepAttachmentLeftovers(Directory('${pages.path}/p.assets'), r);
      expect(r.keptAside, isEmpty);
      expect(File('${pages.path}/p.assets/$dn').readAsBytesSync(), bad);
      expect(asset(name).readAsBytesSync(), good);

      // A copy of the folder carries it along as it is: both stay, and the
      // damaged one is never renamed to a hash name.
      final to = Directory('${root.path}/copy');
      final c = AttachmentCopy();
      await copyAttachmentTree(Directory('${pages.path}/p.assets'), to, c);
      expect(File('${to.path}/$dn').readAsBytesSync(), bad);
      expect(File('${to.path}/$name').readAsBytesSync(), good);
      expect(c.differing, isEmpty);
      expect(to.listSync().length, 2);
    });
  });
  group('a copy that could not be made is never reported', () {
    Directory rec() => Directory('${root.path}/rec');
    File recAsset(String n) => File('${rec().path}/p.assets/$n');

    PageAttachments withRecovery({Directory? pageFolder}) {
      final s = PageAttachments(
        pageFolder: pageFolder ?? pages,
        pageId: 'p',
        storage: () => AttachmentStorage.folder,
        cacheDirectory: Directory('${root.path}/cache'),
        recoveryDirectory: rec(),
        onNotice: notices.add,
        watch: false,
      );
      addTearDown(() {
        try {
          s.dispose();
        } on FlutterError {
          // Already disposed by the test.
        }
      });
      return s;
    }

    void rejectKept() {
      attachmentBeforeCreateHook = (path) {
        if (path.contains('.kept-')) throw const FileSystemException('injected');
      };
      addTearDown(() => attachmentBeforeCreateHook = null);
    }

    List<String> names() =>
        Directory('${pages.path}/p.assets').listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toList();

    bool recHoldsFiles() => rec().existsSync() && rec().listSync(recursive: true).any((e) => e is File);

    test('put throws when the kept copy cannot be written and there is no recovery folder', () async {
      plant(Uint8List.sublistView(good, 0, 50));
      rejectKept();
      await expectLater(store.put(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      expect(asset(name).lengthSync(), 50);
    });

    test('a bad file at the name: nothing goes to recovery, the file stays, putInPageFolder throws too', () async {
      plant(Uint8List.sublistView(good, 0, 50));
      rejectKept();
      final s = withRecovery();
      await expectLater(s.put(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      await expectLater(s.putInPageFolder(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      expect(recHoldsFiles(), isFalse);
      expect(asset(name).lengthSync(), 50);
    });

    test('a damaged file that cannot be set aside: put throws, nothing in recovery, the notice says where it is', () async {
      plant(bad);
      // Another file already under the damaged copy's name: nothing can be moved there.
      File('${pages.path}/p.assets/${damagedName(name, badHash)}').writeAsBytesSync([1, 2, 3]);
      rejectKept();
      final s = withRecovery();
      await expectLater(s.put(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      expect(recHoldsFiles(), isFalse);
      expect(asset(name).readAsBytesSync(), bad, reason: 'the damaged file is still there');
      expect(notices.single, contains('could not be set aside'));
    });

    test('a folder that rejects new files, nothing at the name: putInPageFolder throws, nothing goes to recovery', () async {
      attachmentBeforeCreateHook = (path) {
        if (path.contains('.assets') && !path.replaceAll('\\', '/').contains('/rec/')) {
          throw const FileSystemException('injected');
        }
      };
      addTearDown(() => attachmentBeforeCreateHook = null);
      final s = withRecovery();
      await expectLater(s.putInPageFolder(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      expect(rec().existsSync(), isFalse);
      // put keeps the file for recovery, as before.
      final kept = await s.put(good, extension: 'bin');
      expect(kept.fileName, name);
      expect(recAsset(name).readAsBytesSync(), good);
    });

    test('a disposed store throws and does not create the assets folder', () async {
      final s = withRecovery();
      s.dispose();
      await expectLater(s.put(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      await expectLater(s.putInPageFolder(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      expect(Directory('${pages.path}/p.assets').existsSync(), isFalse);
      expect(rec().existsSync(), isFalse);
    });

    test('a second put reuses an existing good kept copy', () async {
      plant(Uint8List.sublistView(good, 0, 50));
      await store.put(good, extension: 'bin');
      await store.put(good, extension: 'bin');
      expect(names().where((n) => n.contains('.kept-')), hasLength(1));
    });

    test('kept-copy reuse skips a .tmp file', () async {
      Directory('${pages.path}/p.assets').createSync(recursive: true);
      final tmp = File('${pages.path}/p.assets/$name.kept-1.tmp')..writeAsBytesSync(good);
      final kept = await keepGoodCopy(Directory('${pages.path}/p.assets'), name, good);
      expect(kept, isNotNull);
      expect(kept!.endsWith('.tmp'), isFalse);
      expect(tmp.existsSync(), isTrue, reason: 'not ours to remove');
    });

    test('a file that appears between the check and the publish is not overwritten', () async {
      var armed = true;
      attachmentPublishHook = (tmp, target) async {
        if (armed) {
          armed = false;
          File(target).writeAsBytesSync(Uint8List.sublistView(good, 0, 40));
        }
        return publishExclusive(tmp, target);
      };
      addTearDown(() => attachmentPublishHook = null);
      final s = await store.put(good, extension: 'bin');
      expect(s.fileName, name);
      expect(asset(name).lengthSync(), 40, reason: 'the other writer\'s file is left alone');
      final kept = names().where((n) => n.contains('.kept-')).single;
      expect(File('${pages.path}/p.assets/$kept').readAsBytesSync(), good);
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
    });

    test('with no hard links the copy is published and no .tmp is left', () async {
      attachmentPublishHook = (tmp, target) async => throw const FileSystemException('no hard links');
      addTearDown(() => attachmentPublishHook = null);
      await store.put(good, extension: 'bin');
      expect(asset(name).readAsBytesSync(), good);
      expect(names(), [name]);
    });

    test('a refused publish leaves no .tmp', () async {
      attachmentPublishHook = (tmp, target) async => false;
      addTearDown(() => attachmentPublishHook = null);
      await expectLater(store.put(good, extension: 'bin'), throwsA(isA<FileSystemException>()));
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
    });

    test('a damaged folder file with a good recovery copy reads ok, and the page folder alone has no good copy', () async {
      plant(bad);
      recAsset(name)
        ..createSync(recursive: true)
        ..writeAsBytesSync(good);
      final s = withRecovery();
      final v = await s.readVerified(name, size: good.length);
      expect(v.state, AttachmentState.ok);
      expect(v.bytes, good);
      expect(v.keptAs, damagedName(name, badHash));
      expect(asset(name).existsSync(), isFalse);
      expect((await s.verifyInPageFolder(name, size: good.length)).state, AttachmentState.syncing);
    });

    test('readAttachment tells the user where the damaged copy was kept', () async {
      plant(bad);
      recAsset(name)
        ..createSync(recursive: true)
        ..writeAsBytesSync(good);
      final s = withRecovery();
      final ref = AttachmentRef(name: 'f.bin', size: good.length, hash: hash, file: name);
      final r = await readAttachment(ref, s);
      expect(r.state, AttachmentState.ok);
      expect(notices.single, contains(damagedName(name, badHash)));
    });

    test('the page folder\'s damaged file moved aside, and a kept copy used in recovery: the notice names the moved one; the next read names recovery\'s (R-10)', () async {
      plant(bad);
      final bad2 = Uint8List.fromList(good)..[20] ^= 0xff;
      recAsset(name)
        ..createSync(recursive: true)
        ..writeAsBytesSync(bad2);
      recAsset(damagedName(name, contentHash(bad2))).writeAsStringSync('taken');
      recAsset('$name.kept-1').writeAsBytesSync(good);
      final s = withRecovery();
      final ref = AttachmentRef(name: 'f.bin', size: good.length, hash: hash, file: name);
      final r = await readAttachment(ref, s);
      expect(r.bytes, good);
      expect(asset(damagedName(name, badHash)).readAsBytesSync(), bad);
      expect(notices.single, '"f.bin": the file in the page\'s folder does not match its hash, so the copy kept for recovery was used. The damaged copy was kept as "${damagedName(name, badHash)}" beside it.');
      expect((await readAttachment(ref, s)).bytes, good);
      expect((await readAttachment(ref, s)).bytes, good);
      expect(notices, hasLength(2));
      expect(notices.last, contains('the good copy "$name.kept-1" beside it was used'));
    });

    test('a paste kept in recovery still reads when an incomplete file later appears in the folder', () async {
      final later = Directory('${root.path}/later');
      final s = withRecovery(pageFolder: later);
      final stored = await s.put(good, extension: 'bin');
      expect(recAsset(stored.fileName).readAsBytesSync(), good);
      Directory('${later.path}/p.assets').createSync(recursive: true);
      File('${later.path}/p.assets/$name').writeAsBytesSync(Uint8List.sublistView(good, 0, 50));
      final v = await s.readVerified(name, size: good.length);
      expect(v.state, AttachmentState.ok);
      expect(v.bytes, good);
    });

    group('open hands over the verified copy', () {
      final opened = <String>[];
      PageAttachments withOpener() {
        opened.clear();
        final s = PageAttachments(
          pageFolder: pages,
          pageId: 'p',
          storage: () => AttachmentStorage.folder,
          cacheDirectory: Directory('${root.path}/cache'),
          recoveryDirectory: rec(),
          onNotice: notices.add,
          opener: (f) async => opened.add(f.path),
          workingCopies: testCopies(root),
          watch: false,
        );
        addTearDown(() {
          try {
            s.dispose();
          } on FlutterError {
            // Already disposed.
          }
        });
        return s;
      }

      // The other app got a file of its own with the good bytes, not [stored].
      void expectWorkingCopy(File stored) {
        expect(FileSystemEntity.identicalSync(opened.single, stored.path), isFalse);
        expect(opened.single, endsWith('f.bin'));
        expect(File(opened.single).readAsBytesSync(), good);
        File(opened.single).writeAsBytesSync(bad);
        expect(stored.readAsBytesSync(), good);
      }

      test('an incomplete page-folder copy does not shadow the good recovery copy', () async {
        asset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(Uint8List.sublistView(good, 0, 50));
        recAsset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(good);
        await withOpener().open('f.bin', fileName: name);
        expectWorkingCopy(recAsset(name));
        expect(asset(name).lengthSync(), 50, reason: 'the incomplete copy is left alone');
      });

      test('a good page-folder copy is opened', () async {
        asset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(good);
        recAsset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(good);
        await withOpener().open('f.bin', fileName: name);
        expectWorkingCopy(asset(name));
      });

      test('when both copies are bad nothing is opened and the user is told', () async {
        asset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(bad);
        recAsset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(Uint8List.sublistView(good, 0, 50));
        await withOpener().open('f.bin', fileName: name);
        expect(opened, isEmpty);
        expect(notices, isNotEmpty);
        expect(asset(name).readAsBytesSync(), bad);
        expect(recAsset(name).lengthSync(), 50, reason: 'the recovery copy is left alone');
        expect(notices.last, contains('damaged'));
        expect(notices.last, isNot(contains('Try again')));
      });

      test('a folder at the page-folder name is skipped for the good recovery copy', () async {
        Directory(asset(name).path).createSync(recursive: true);
        recAsset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(good);
        await withOpener().open('f.bin', fileName: name);
        expectWorkingCopy(recAsset(name));
      });

      test('a link at the page-folder name is skipped for the good recovery copy', () async {
        recAsset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(good);
        asset(name).parent.createSync(recursive: true);
        try {
          Link(asset(name).path).createSync(recAsset(name).path);
        } on FileSystemException {
          // Links need a privilege on some systems: say so in the results.
          markTestSkipped('This system does not allow creating links here.');
          return;
        }
        await withOpener().open('f.bin', fileName: name);
        expectWorkingCopy(recAsset(name));
      });

      test('a copy that changes while it is read: the user is told to try again, not that it is damaged', () async {
        asset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(good);
        attachmentAfterHashHook = (f) async => f.writeAsBytesSync([...good, 1]);
        addTearDown(() => attachmentAfterHashHook = null);
        await withOpener().open('f.bin', fileName: name);
        expect(opened, isEmpty);
        expect(notices.last, contains('Try again'));
        expect(notices.last, isNot(contains('damaged')));
      });

      test('a damaged page copy and an unstable recovery copy: the user is told to try again', () async {
        asset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(bad);
        recAsset(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync(good);
        attachmentAfterHashHook = (f) async {
          if (f.path.replaceAll(r'\', '/') == recAsset(name).path.replaceAll(r'\', '/')) f.writeAsBytesSync([...good, 1]);
        };
        addTearDown(() => attachmentAfterHashHook = null);
        await withOpener().open('f.bin', fileName: name);
        expect(opened, isEmpty);
        expect(notices.last, contains('Try again'));
        expect(asset(name).readAsBytesSync(), bad);
      });

      test('nothing at either name: nothing is opened, the user is told to try again', () async {
        await withOpener().open('f.bin', fileName: name);
        expect(opened, isEmpty);
        expect(notices.last, contains('Try again'));
      });
    });
  });
  group('a file another writer put at the name is never deleted', () {
    test('a fill that throws part way, with the target replaced meanwhile: the other file survives', () async {
      Directory('${pages.path}/p.assets').createSync(recursive: true);
      final inner = File('${root.path}/src.bin')..writeAsBytesSync([1, 2, 3]);
      final target = asset(name);
      attachmentPublishHook = (tmp, t) async => throw const FileSystemException('no hard links');
      addTearDown(() => attachmentPublishHook = null);
      final flaky = _FlakyFile(inner, () => target.writeAsBytesSync([9, 9, 9]));
      await expectLater(publishAttachment(flaky, target.path), throwsA(isA<FileSystemException>()));
      expect(target.readAsBytesSync(), [9, 9, 9], reason: 'same length, other bytes: not ours');
    });

    test('a fill that throws part way removes the partial file it wrote', () async {
      Directory('${pages.path}/p.assets').createSync(recursive: true);
      final inner = File('${root.path}/src.bin')..writeAsBytesSync([1, 2, 3]);
      final target = asset(name);
      attachmentPublishHook = (tmp, t) async => throw const FileSystemException('no hard links');
      addTearDown(() => attachmentPublishHook = null);
      await expectLater(publishAttachment(_FlakyFile(inner, () {}), target.path), throwsA(isA<FileSystemException>()));
      expect(target.existsSync(), isFalse);
    });

    test('a target that changes between the fill and the hash check survives', () async {
      var armed = true;
      attachmentPublishHook = (tmp, t) async {
        if (!armed) return publishExclusive(tmp, t);
        throw const FileSystemException('no hard links');
      };
      attachmentAfterFillHook = (t) async {
        armed = false;
        File(t).writeAsBytesSync(Uint8List.fromList(bad));
      };
      addTearDown(() {
        attachmentPublishHook = null;
        attachmentAfterFillHook = null;
      });
      await store.put(good, extension: 'bin');
      // The other writer's file is not deleted and stays at the name; the good
      // bytes go to a .kept- copy beside it.
      expect(asset(name).readAsBytesSync(), bad);
      final kept = Directory('${pages.path}/p.assets').listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).where((n) => n.contains('.kept-'));
      expect(kept, isNotEmpty);
    });
  });
}

/// A file whose stream yields three bytes, runs [onChunk], then fails. A ranged
/// read (the writer hashing what it wrote) reads the real file.
class _FlakyFile implements File {
  _FlakyFile(this.inner, this.onChunk);

  final File inner;
  final void Function() onChunk;

  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    if (start != null) return inner.openRead(start, end);
    return () async* {
      yield [1, 2, 3];
      onChunk();
      throw const FileSystemException('injected');
    }();
  }

  @override
  String get path => inner.path;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
