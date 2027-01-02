// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two Noteds on one folder: A moves or deletes a page with its attachments
// folder while B takes a new file into it. The page B writes finds its file
// again, and no clean-up removes a file that a page of that id may name.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;

import 'support/io_trace.dart';
import 'support/same_path.dart';
import 'support/scripted_coordinator.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

const codec = FileCodec();
Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));
final picture = bytesOf('the picture');

// Reads of the files at [paths] don't come back before [gate].
base class _StuckReads extends IOOverrides {
  _StuckReads(this.paths);
  final Set<String> paths;
  final gate = Completer<void>();
  int begun = 0;

  @override
  File createFile(String path) {
    final f = super.createFile(path);
    return paths.any((p) => samePath(p, path)) ? _StuckRead(f, this) : f;
  }
}

class _StuckRead extends TracingFile {
  _StuckRead(this._real, this._of) : super(_real, IoTrace());
  final File _real;
  final _StuckReads _of;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    _of.begun++;
    await _of.gate.future;
    return _real.open(mode: mode);
  }
}

// Whether this process has the file at [path] open: Windows then refuses to rename it.
bool _isOpen(String path) {
  if (Platform.isWindows) {
    try {
      File(path).renameSync('$path.free');
      File('$path.free').renameSync(path);
      return false;
    } on FileSystemException {
      return true;
    }
  }
  if (!Platform.isLinux) return false;
  final real = File(path).resolveSymbolicLinksSync();
  return Directory('/proc/self/fd').listSync(followLinks: false).any((l) {
    try {
      return Link(l.path).targetSync() == real;
    } on FileSystemException {
      return false; // closed meanwhile
    }
  });
}

void main() {
  late TroubleWorld w;
  late Directory binder;
  late List<Notebook> made;
  Future<void> Function(String, String)? hook;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    binder = Directory('${w.root.path}/binder')..createSync();
    made = [];
    hook = null;
  });

  tearDown(() async {
    Notebook.forceCopyMoveForTest = false;
    debugDatalessPaths = null;
    attachmentBeforePublishHook = null;
    attachmentBeforeCreateHook = null;
    IOOverrides.global = null;
    Notebook.heldFilesLimit = 64 * 1024 * 1024;
    for (final n in made) {
      if (!n.disposedForTest) n.dispose();
    }
    await w.dispose();
  });

  Future<Notebook> start(String k, [String? open, List<String> readOnly = const []]) async {
    final nb = Notebook(
      PageStore(w.pages),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${w.root.path}/$k/binders.json'),
      recoveryDirectory: Directory('${w.root.path}/$k/recovery'),
      folderCheckInterval: Duration.zero,
      leaveSaveLimit: const Duration(seconds: 1),
      readOnlyRoots: readOnly,
    )..questioner = (q, t) async => true;
    nb.syncHook = (point, path) async => hook?.call(point, path);
    made.add(nb);
    await nb.load();
    if (open != null) await nb.open(open);
    return nb;
  }

  // A page with a box, saved; A knows the binder and has another page.
  Future<(Notebook, String)> pageOnA() async {
    final a = await start('a');
    final id = a.currentId!;
    a.current!.createBoxAt(const Bounds(0, 0, 100, 40));
    await a.flush();
    await a.addBinder(binder.path);
    await a.createPage();
    await a.flush();
    return (a, id);
  }

  FileData dataOf(StoredAttachment s, Uint8List bytes) {
    final ref = AttachmentRef(name: 'a.bin', size: bytes.length, hash: s.hash);
    return FileData(ref: s.embedded == null ? ref.inFolder(s.fileName) : ref.embedded(s.embedded!));
  }

  Future<String> attach(Notebook nb, Uint8List bytes, {AttachmentStorage storage = AttachmentStorage.folder}) async {
    final s = await nb.attachments!.put(bytes, extension: 'bin', storage: storage);
    final box = commitBox(createBox(codec, const Bounds(0, 100, 100, 40)), codec, dataOf(s, bytes));
    nb.current!.insertBox(box);
    return box.id;
  }

  String nameOf(Uint8List b) => attachmentFileName(contentHash(b), 'bin');
  File pageIn(Directory d, String id) => File('${d.path}/$id.canvas');
  File fileIn(Directory d, String id, Uint8List b) => File('${d.path}/$id.assets/${nameOf(b)}');
  Future<AttachmentState> shown(Notebook nb, Uint8List b) async =>
      (await nb.attachments!.readVerified(nameOf(b), size: b.length)).state;

  // Every page file that names [b] has it beside it.
  void beside(String id, Uint8List b, {required List<Directory> pages}) {
    for (final d in pages) {
      expect(pageIn(d, id).readAsStringSync(), contains(nameOf(b)), reason: 'set-up: the page in ${d.path} names it');
      expect(fileIn(d, id, b).existsSync(), isTrue, reason: 'the page in ${d.path} names it and has no file');
      expect(fileIn(d, id, b).readAsBytesSync(), b);
    }
  }

  test('a file added here while another device moves the page is put beside the page again', () async {
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    await attach(b, picture);
    expect(await a.moveToLocation(id, binderPath: binder.path), isTrue);
    expect(fileIn(binder, id, picture).existsSync(), isTrue, reason: 'set-up: the file went along');

    await b.flush();
    beside(id, picture, pages: [w.pages]);
    expect(await shown(b, picture), AttachmentState.ok);
    expect(fileIn(binder, id, picture).existsSync(), isTrue, reason: 'the other one is never moved');
  });

  test('a file that replaces another, and one put back by an undo, are beside the page too', () async {
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    final gone = await attach(b, picture);
    final box = await attach(b, bytesOf('first'));
    await b.flush();
    b.current!.delete(gone);
    await b.flush();
    final next = bytesOf('second');
    b.current!.editBox(box, dataOf(await b.attachments!.put(next, extension: 'bin', storage: AttachmentStorage.folder), next));
    await a.checkFolders();
    expect(await a.moveToLocation(id, binderPath: binder.path), isTrue);
    await b.addBinder(binder.path);

    await b.flush();
    if (!pageIn(w.pages, id).existsSync()) return fail('set-up: the page was not written in its old folder');
    beside(id, next, pages: [w.pages]);
    b.current!.undo();
    b.current!.undo();
    expect(b.current!.page.node(gone), isNotNull, reason: 'set-up: the undo brought the box back');
    await b.flush();
    beside(id, picture, pages: [w.pages]);
    expect(await shown(b, picture), AttachmentState.ok);
  });

  test('a file moved out of the page while another device moves the page is beside the page', () async {
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    await attach(b, picture, storage: AttachmentStorage.embedded);
    await b.flush();
    await a.checkFolders();
    expect((await b.convertAttachments(id, AttachmentStorage.folder)).changed, 1);
    expect(await a.moveToLocation(id, binderPath: binder.path), isTrue);
    await b.flush();
    final page = pageIn(w.pages, id).readAsStringSync();
    expect(page, contains(nameOf(picture)), reason: 'set-up');
    beside(id, picture, pages: [w.pages]);
  });

  test('a file added while another device deletes the page for good is stored again', () async {
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    await attach(b, picture);
    a.discardDeleted(await a.delete(id));
    await until(() => !w.root.listSync(recursive: true).any((e) => e.path.endsWith(nameOf(picture))), what: 'the clean-up');

    await b.flush();
    beside(id, picture, pages: [w.pages]);
    expect(await shown(b, picture), AttachmentState.ok);
  });

  test('stored files are kept in memory up to a limit, the last ones first', () async {
    Notebook.heldFilesLimit = 20;
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    final one = bytesOf('one 12345678'), two = bytesOf('two 12345678'), large = bytesOf('large ${'x' * 30}');
    for (final x in [one, two, large]) {
      await attach(b, x);
    }
    a.discardDeleted(await a.delete(id));
    await until(() => !w.root.listSync(recursive: true).any((e) => e.path.endsWith('.bin')), what: 'the clean-up');
    await b.flush();
    expect([for (final x in [one, two, large]) fileIn(w.pages, id, x).existsSync()], [false, true, false]);
  });

  // The page in the old folder names a file that only the binder's folder has.
  Future<String> apart() async {
    final (a, id) = await pageOnA();
    await a.open(id);
    await attach(a, picture);
    await a.flush();
    final text = pageIn(w.pages, id).readAsStringSync();
    expect(await a.moveToLocation(id, binderPath: binder.path), isTrue);
    a.dispose();
    pageIn(w.pages, id).writeAsStringSync(text);
    expect(fileIn(w.pages, id, picture).existsSync(), isFalse, reason: 'set-up');
    return id;
  }

  test('a device that sees both files of a page gives each its files', () async {
    final id = await apart();
    final a = await start('a');
    beside(id, picture, pages: [w.pages, binder]);
    final row = [...a.unreadable, for (final b in a.binders) ...b.unreadable].firstWhere((u) => u.duplicateOf == id);
    await a.openOtherVersion(row);
    expect(await shown(a, picture), AttachmentState.ok);
    final first = fileIn(w.pages, id, picture), second = fileIn(binder, id, picture);
    first.deleteSync();
    await a.checkFolders();
    expect(first.existsSync(), isTrue, reason: 'again at the next check');
    second.deleteSync();
    await a.checkFolders();
    expect(second.existsSync(), isTrue, reason: 'whichever is shown');
  });

  test('a file that does not hold what its name says is not taken', () async {
    final id = await apart();
    fileIn(binder, id, picture).writeAsBytesSync(bytesOf('the damage!'));
    final a = await start('a');
    await a.checkFolders();
    expect(fileIn(w.pages, id, picture).existsSync(), isFalse);
  });

  test('a page finds its file beside a page file that has gone, and in a set-aside folder', () async {
    final id = await apart();
    pageIn(binder, id).deleteSync();
    var a = await start('a', id);
    expect(await shown(a, picture), AttachmentState.ok);
    beside(id, picture, pages: [w.pages]);
    a.dispose();
    Directory('${binder.path}/$id.assets').deleteSync(recursive: true);
    await userMove(Directory('${w.pages.path}/$id.assets'), '${w.pages.path}/$id.deleted-0123456789ab.assets');
    a = await start('a', id);
    expect(await shown(a, picture), AttachmentState.ok);
    beside(id, picture, pages: [w.pages]);
    expect(File('${w.pages.path}/$id.deleted-0123456789ab.assets/${nameOf(picture)}').existsSync(), isTrue);
  });

  test('a page that another device writes again while its delete can be undone gets its files at the next check', () async {
    final (a, id) = await pageOnA();
    await a.open(id);
    await attach(a, picture);
    await a.flush();
    final b = await start('b', id);
    b.current!.updateMeta(b.current!.page.meta.withTitle('Typed on B'));
    final d = await a.delete(id);
    await b.flush();
    expect(fileIn(w.pages, id, picture).existsSync(), isFalse, reason: 'set-up: only A has it');
    await a.checkFolders();
    beside(id, picture, pages: [w.pages]);
    a.discardDeleted(d);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    beside(id, picture, pages: [w.pages]);
  });

  List<String> leftovers() => [
    for (final e in w.root.listSync(recursive: true))
      if (e.path.endsWith('.tmp')) e.path,
  ];

  // The binder's page names the file, which only the old folder has; and a second
  // page of the binder is open.
  Future<(Notebook, String)> missingInBinder() async {
    final id = await apart();
    fileIn(w.pages, id, picture)
      ..parent.createSync()
      ..writeAsBytesSync(picture);
    fileIn(binder, id, picture).deleteSync();
    final other = pageIn(binder, 'other');
    other.writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: 'other', title: 'Other', order: 9))));
    final a = await start('a', 'other');
    if (fileIn(binder, id, picture).existsSync()) fileIn(binder, id, picture).deleteSync();
    return (a, id);
  }

  Future<void> savesInBinder(Notebook a) async {
    final page = pageIn(binder, 'other');
    a.current!.updateMeta(a.current!.page.meta.withTitle('Saved meanwhile'));
    await a.flush().timeout(const Duration(seconds: 4));
    expect(page.readAsStringSync(), contains('Saved meanwhile'));
  }

  test('a source that stops being read holds up no save and no folder check, and another place is tried', () async {
    final (a, id) = await missingInBinder();
    final stuck = _StuckReads({fileIn(w.pages, id, picture).path});
    IOOverrides.global = stuck;
    final check = a.checkFolders();
    await until(() => stuck.begun > 0, what: 'the read');
    await savesInBinder(a);
    await check.timeout(const Duration(seconds: 6));
    expect(fileIn(binder, id, picture).existsSync(), isFalse, reason: 'set-up: it was the only place');
    final aside = File('${w.pages.path}/$id.deleted-0123456789ab.assets/${nameOf(picture)}')
      ..parent.createSync()
      ..writeAsBytesSync(picture);
    expect(aside.existsSync(), isTrue);
    await a.checkFolders().timeout(const Duration(seconds: 6));
    await until(() => fileIn(binder, id, picture).existsSync(), what: 'the copy from the other place');
    expect(stuck.begun, 1, reason: 'not read again while it hangs');
    stuck.gate.complete();
    await until(() => leftovers().isEmpty, what: 'the temporary files to go');
    expect(fileIn(binder, id, picture).readAsBytesSync(), picture);
    await until(() => !_isOpen(fileIn(w.pages, id, picture).path), what: 'the file that answered late to be closed');
  });

  test('a source is closed when the copy of it can not be begun', () async {
    final from = File('${w.root.path}/from.bin')..writeAsBytesSync(picture);
    attachmentBeforeCreateHook = (path) => throw FileSystemException('disk full', path);
    final over = Completer<void>();
    await expectLater(
      writeAttachmentTemp(
        '${w.root.path}/to.bin',
        contentHash(picture),
        from: from,
        stall: const Duration(seconds: 5),
        stop: () => false,
        onOver: over.complete,
      ),
      throwsA(isA<FileSystemException>()),
    );
    await over.future;
    expect(_isOpen(from.path), isFalse);
  });

  test('many files that stop being read hold up a folder check only once', () async {
    final (a, id) = await missingInBinder();
    final more = [for (var i = 0; i < 8; i++) bytesOf('more $i')];
    final page = pageIn(binder, id);
    var text = page.readAsStringSync();
    for (final b in more) {
      text = text.replaceFirst('"nodes":', '"zz${nameOf(b)}":"${nameOf(b)}","nodes":');
      fileIn(w.pages, id, b).writeAsBytesSync(b);
    }
    page.writeAsStringSync(text);
    final stuck = _StuckReads({for (final b in [picture, ...more]) fileIn(w.pages, id, b).path});
    IOOverrides.global = stuck;
    final time = Stopwatch()..start();
    await a.checkFolders();
    expect(time.elapsed, lessThan(const Duration(milliseconds: 2500)));
    stuck.gate.complete();
    await until(() => a.inFlightForTest == null, what: 'the check to end');
    await a.checkFolders();
    expect(more.every((b) => fileIn(binder, id, b).existsSync()), isTrue, reason: 'once they are read');
    await until(() => ![picture, ...more].any((b) => _isOpen(fileIn(w.pages, id, b).path)), what: 'the files to be closed');
  });

  test('a publish that does not return holds up no save and no folder check, and may land late', () async {
    final (a, id) = await missingInBinder();
    final gate = Completer<void>();
    var tries = 0;
    attachmentBeforePublishHook = (_) {
      tries++;
      return gate.future;
    };
    final check = a.checkFolders();
    await until(() => tries > 0, what: 'the publish');
    await savesInBinder(a);
    await check.timeout(const Duration(seconds: 6));
    await a.checkFolders().timeout(const Duration(seconds: 6));
    expect(tries, 1, reason: 'not begun again while it runs');
    expect(fileIn(binder, id, picture).existsSync(), isFalse);
    gate.complete();
    await until(() => fileIn(binder, id, picture).existsSync(), what: 'the late publish');
    await until(() => leftovers().isEmpty, what: 'the temporary file to go');
    expect(fileIn(binder, id, picture).readAsBytesSync(), picture);
  });

  test('a file that is not whole beside its page is kept aside, and the good one takes its place', () async {
    final id = await apart();
    final half = fileIn(w.pages, id, picture)
      ..parent.createSync()
      ..writeAsBytesSync(picture.sublist(0, 5));
    final a = await start('a');
    beside(id, picture, pages: [w.pages, binder]);
    final kept = half.parent.listSync().whereType<File>().where((f) => isDamagedCopyName(f.uri.pathSegments.last));
    expect(kept.single.readAsBytesSync(), picture.sublist(0, 5));
    // One that is right is never touched.
    final was = (half.statSync().modified, fileStamp(half.path));
    await a.checkFolders();
    expect((half.statSync().modified, fileStamp(half.path)), was);
    expect(half.parent.listSync(), hasLength(2));
  });

  for (final late in [true, false]) {
    final how = late ? 'ends after its time' : 'fails once the damaged file is kept aside';
    test('a repair that $how still says what was kept, once', () async {
      final id = await apart();
      final half = fileIn(w.pages, id, picture)
        ..parent.createSync()
        ..writeAsBytesSync(picture.sublist(0, 5));
      final gate = Completer<void>();
      var begun = false;
      attachmentBeforePublishHook = (_) {
        begun = true;
        return late ? gate.future : Future.value();
      };
      if (!late) attachmentAfterSetAsideHook = (_) => attachmentBeforeCreateHook = (p) => throw FileSystemException('disk full', p);
      addTearDown(() => attachmentAfterSetAsideHook = null);
      final a = Notebook(
        PageStore(w.pages),
        buildModules(),
        saveDelay: const Duration(hours: 1),
        bindersFile: File('${w.root.path}/a/binders.json'),
        recoveryDirectory: Directory('${w.root.path}/a/recovery'),
        folderCheckInterval: Duration.zero,
        leaveSaveLimit: const Duration(seconds: 1),
      );
      made.add(a);
      final said = <String>[];
      a.attachmentNotices.listen((n) {
        if (n.contains(damagedMarker)) said.add(n);
      });
      await a.load();
      await a.checkFolders();
      expect(begun, isTrue, reason: 'set-up');
      gate.complete();
      await until(() => half.parent.listSync().any((f) => isDamagedCopyName(f.uri.pathSegments.last)), what: 'the set-aside');
      attachmentAfterSetAsideHook = attachmentBeforeCreateHook = null;
      await until(() => said.isNotEmpty, what: 'the notice');
      await a.checkFolders();
      await until(() => leftovers().isEmpty, what: 'the temporary file to go');
      expect(half.readAsBytesSync(), picture);
      expect(said, hasLength(1));
    });
  }

  test('a box that reads a file that is not whole gets the good one', () async {
    final id = await apart();
    pageIn(binder, id).deleteSync();
    final half = fileIn(w.pages, id, picture)
      ..parent.createSync()
      ..writeAsBytesSync(picture.sublist(0, 5));
    final a = await start('a', id);
    expect(await shown(a, picture), AttachmentState.ok);
    expect(half.readAsBytesSync(), picture);
  });

  // B took a file while A deleted the page for good, and the first try to store it
  // again fails for want of space.
  Future<(Notebook, String)> diskFull() async {
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    await attach(b, picture);
    a.discardDeleted(await a.delete(id));
    await until(() => !w.root.listSync(recursive: true).any((e) => e.path.endsWith(nameOf(picture))), what: 'the clean-up');
    attachmentBeforeCreateHook = (p) => throw FileSystemException('disk full', p);
    await b.flush();
    expect(pageIn(w.pages, id).readAsStringSync(), contains(nameOf(picture)), reason: 'set-up: the page was saved');
    expect(fileIn(w.pages, id, picture).existsSync(), isFalse, reason: 'set-up');
    expect(b.heldFileBytesForTest, picture.length);
    return (b, id);
  }

  test('a file that could not be stored for want of space is stored at the next folder check', () async {
    final (b, id) = await diskFull();
    await b.checkFolders();
    expect(b.heldFileBytesForTest, picture.length, reason: 'still full');
    attachmentBeforeCreateHook = null;
    await b.checkFolders();
    beside(id, picture, pages: [w.pages]);
    expect(b.heldFileBytesForTest, 0);
  });

  test("a file that could not be stored for want of space is stored with the page's next save", () async {
    final (b, id) = await diskFull();
    attachmentBeforeCreateHook = null;
    b.current!.updateMeta(b.current!.page.meta.withTitle('Again'));
    await b.flush();
    beside(id, picture, pages: [w.pages]);
    expect(b.heldFileBytesForTest, 0);
  });

  test('the bytes of a file go once it is there, once no page names it, and with a page it got into no box of', () async {
    final (b, id) = await diskFull();
    b.current!.delete(b.current!.page.nodes.whereType<BoxRecord>().firstWhere((n) => n.typeId == codec.typeId).id);
    await b.flush();
    expect(b.heldFileBytesForTest, 0, reason: 'the page no longer names it');
    attachmentBeforeCreateHook = null;
    await attach(b, picture);
    expect(b.heldFileBytesForTest, picture.length);
    await b.flush();
    expect(b.heldFileBytesForTest, 0, reason: 'it is beside the saved page');
    await b.attachments!.put(bytesOf('in no box'), extension: 'bin', storage: AttachmentStorage.folder);
    b.current!.updateMeta(b.current!.page.meta.withTitle('Again'));
    await b.flush();
    expect(b.heldFileBytesForTest, isPositive, reason: 'its box may still come');
    await b.open(await b.createPage());
    expect(b.heldFileBytesForTest, 0, reason: 'the page is left');
    expect(pageIn(w.pages, id).existsSync(), isTrue);
  });

  test('a file stored where one that is not whole stays is not taken for right: the next check puts it there', () async {
    final id = await apart();
    final a = await start('a', id);
    beside(id, picture, pages: [w.pages, binder]);
    final half = fileIn(w.pages, id, picture)..writeAsBytesSync(picture.sublist(0, 5));
    await attach(a, picture);
    expect(half.readAsBytesSync(), picture.sublist(0, 5), reason: 'set-up: the good bytes went beside it');
    await a.flush();
    await a.checkFolders();
    beside(id, picture, pages: [w.pages]);
    expect(a.heldFileBytesForTest, 0);
  });

  test('a stored file that another program replaced right after is not taken for right: the next check puts it there', () async {
    final id = await apart(), other = bytesOf('another picture');
    final a = await start('a', id);
    addTearDown(() => attachmentPublishHook = null);
    var replaced = false;
    attachmentPublishHook = (tmp, target) async {
      await tmp.rename(target);
      if (target.endsWith(nameOf(other))) {
        File(target).writeAsBytesSync(bytesOf('another PICTURE'));
        replaced = true;
      }
      return true;
    };
    await attach(a, other);
    attachmentPublishHook = null;
    expect(replaced, isTrue, reason: 'set-up');
    // The page is the one in the binder, where it was moved to; the check finds the file beside the older one.
    expect(fileIn(binder, id, other).readAsBytesSync(), bytesOf('another PICTURE'), reason: 'set-up');
    fileIn(w.pages, id, other)
      ..createSync(recursive: true)
      ..writeAsBytesSync(other);
    await a.flush();
    await a.checkFolders();
    beside(id, other, pages: [binder]);
  });

  test("nothing is stored once the folder's coordination has changed", () async {
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    await attach(b, picture);
    a.discardDeleted(await a.delete(id));
    await until(() => !w.root.listSync(recursive: true).any((e) => e.path.endsWith(nameOf(picture))), what: 'the clean-up');
    registerScripted(w.pages, ScriptedCoordinator());
    attachmentBeforeCreateHook = (p) {
      attachmentBeforeCreateHook = null;
      unregisterCoordinator(w.pages.resolveSymbolicLinksSync());
    };
    await b.flush();
    expect(pageIn(w.pages, id).readAsStringSync(), contains(nameOf(picture)), reason: 'set-up');
    expect(fileIn(w.pages, id, picture).existsSync(), isFalse);
    await b.checkFolders();
    beside(id, picture, pages: [w.pages]);
  });

  test('a page written again while its delete can be undone finds its file in the set-aside', () async {
    final (a, id) = await pageOnA();
    await a.open(id);
    await attach(a, picture);
    await a.flush();
    final text = pageIn(w.pages, id).readAsStringSync();
    final d = await a.delete(id);
    pageIn(w.pages, id).writeAsStringSync(text);
    await a.checkFile(pageIn(w.pages, id).path);
    await a.open(id);
    expect(await shown(a, picture), AttachmentState.ok);
    beside(id, picture, pages: [w.pages]);
    a.discardDeleted(d);
  });

  test('a file that is not downloaded is asked for, and copied once it is here', () async {
    final id = await apart();
    final from = fileIn(binder, id, picture);
    debugMarkDataless(from.path);
    final a = await start('a');
    final asked = <String>[];
    a.askDownload = (p) async {
      asked.add(p);
      return null;
    };
    await a.checkFolders();
    expect(asked, contains(isPath(from.path)));
    expect(fileIn(w.pages, id, picture).existsSync(), isFalse);
    debugDatalessPaths = null;
    await a.checkFolders();
    beside(id, picture, pages: [w.pages]);
  });

  test('nothing is put in a folder that is read-only here', () async {
    final id = await apart();
    fileIn(w.pages, id, picture)
      ..parent.createSync()
      ..writeAsBytesSync(picture);
    fileIn(binder, id, picture).deleteSync();
    final a = await start('a', null, [binder.path]);
    await a.checkFolders();
    expect([...a.unreadable, for (final b in a.binders) ...b.unreadable].map((u) => u.duplicateOf), contains(id), reason: 'set-up');
    expect(fileIn(binder, id, picture).existsSync(), isFalse);
  });

  test('nothing is put in a binder folder that now holds another binder', () async {
    final id = await apart();
    final a = await start('a');
    beside(id, picture, pages: [w.pages, binder]);
    fileIn(binder, id, picture).deleteSync();
    File('${binder.path}/$binderFileName').writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
    await a.checkFolders();
    expect(fileIn(binder, id, picture).existsSync(), isFalse);
  });

  test('a folder that has gone is not made again for a file', () async {
    final id = await apart();
    final a = await start('a', id);
    if (samePath(a.attachments!.pageFolder.path, binder.path)) {
      await a.openOtherVersion([...a.unreadable, for (final b in a.binders) ...b.unreadable].firstWhere((u) => u.duplicateOf == id));
    }
    expect(samePath(a.attachments!.pageFolder.path, w.pages.path), isTrue, reason: 'set-up');
    await userMove(w.pages, '${w.pages.path}2');
    expect(await shown(a, picture), isNot(AttachmentState.ok));
    expect(w.pages.existsSync(), isFalse);
    await userMove(Directory('${w.pages.path}2'), w.pages.path);
  });

  test('a copy that takes long does not hold up the save', () async {
    final (a, id) = await pageOnA();
    final b = await start('b', id);
    await b.addBinder(binder.path);
    await b.open(id);
    await attach(b, picture);
    await a.moveToLocation(id, binderPath: binder.path);
    final gate = Completer<void>(), reached = Completer<void>();
    attachmentBeforePublishHook = (_) {
      if (!reached.isCompleted) reached.complete();
      return gate.future;
    };
    await b.flush().timeout(const Duration(seconds: 5));
    expect(reached.isCompleted, isTrue, reason: 'set-up');
    expect(pageIn(w.pages, id).readAsStringSync(), contains(nameOf(picture)));
    gate.complete();
    await until(() => fileIn(w.pages, id, picture).existsSync(), what: 'the copy');
  });

  group('the clean-up after a delete keeps the files', () {
    Future<void> kept(void Function(String id, String text) meanwhile) async {
      final (a, id) = await pageOnA();
      await a.open(id);
      await attach(a, picture);
      await a.flush();
      final text = pageIn(w.pages, id).readAsStringSync();
      final d = await a.delete(id);
      meanwhile(id, text);
      a.discardDeleted(d);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(
        w.root.listSync(recursive: true).where((e) => e.path.endsWith(nameOf(picture))),
        isNotEmpty,
        reason: 'the page may be back',
      );
    }

    test('while a file in another place that may be the page is not read yet', () => kept((id, text) => pageIn(binder, id).writeAsStringSync(text)));

    test('while a file in another place that may be the page can not be read', () => kept((id, _) => pageIn(binder, id).writeAsStringSync('{"nodes":')));

    test('while another place is away', () async {
      final away = Directory('${w.root.path}/away')..createSync();
      final (a, id) = await pageOnA();
      await a.addStandaloneFolder(away.path);
      await a.open(id);
      await attach(a, picture);
      await a.flush();
      final d = await a.delete(id);
      await userMove(away, '${away.path}2');
      await a.checkFolders();
      a.discardDeleted(d);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(w.root.listSync(recursive: true).where((e) => e.path.endsWith(nameOf(picture))), isNotEmpty);
    });
  });

  test('Delete the original keeps the files of a page that is there again', () async {
    final (a, id) = await pageOnA();
    await a.open(id);
    await attach(a, picture);
    await a.flush();
    final text = pageIn(w.pages, id).readAsStringSync();
    Notebook.forceCopyMoveForTest = true;
    late final CopiedMove move;
    try {
      await a.moveToLocation(id, binderPath: binder.path);
      fail('set-up: the originals are kept');
    } on OriginalsKeptException catch (e) {
      move = e.move;
    }
    hook = (point, path) async {
      if (point == 'originals-file-before-final-check') pageIn(w.pages, id).writeAsStringSync(text);
    };
    await expectLater(a.deleteOriginals(move), throwsA(isA<NotebookException>()));
    beside(id, picture, pages: [w.pages, binder]);
  });
}
