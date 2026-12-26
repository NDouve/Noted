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

import 'support/same_path.dart';
import 'support/trouble_world.dart';

const codec = FileCodec();
Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));
final picture = bytesOf('the picture');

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
    Directory('${w.pages.path}/$id.assets').renameSync('${w.pages.path}/$id.deleted-0123456789ab.assets');
    a = await start('a', id);
    expect(await shown(a, picture), AttachmentState.ok);
    beside(id, picture, pages: [w.pages]);
    expect(File('${w.pages.path}/$id.deleted-0123456789ab.assets/${nameOf(picture)}').existsSync(), isTrue);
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
    w.pages.renameSync('${w.pages.path}2');
    expect(await shown(a, picture), isNot(AttachmentState.ok));
    expect(w.pages.existsSync(), isFalse);
    Directory('${w.pages.path}2').renameSync(w.pages.path);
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
      away.renameSync('${away.path}2');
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
