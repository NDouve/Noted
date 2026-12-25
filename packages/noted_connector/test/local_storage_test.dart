// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/local_storage.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_mcp/noted_mcp.dart';

import '../../noted_mcp/test/fixture.dart';

void main() {
  late Directory temp;
  late String root;
  late LocalStorage storage;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('noted_connector_local');
    root = '${temp.path}/binders';
    Directory(root).createSync();
    storage = LocalStorage(root);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void put(String folder, String id, {AiAccess access = AiAccess.open, List<NotedPage> pages = const []}) {
    final d = Directory('$root/$folder')..createSync();
    final b = Binder.create(id: id, title: 'Name of $id', color: binderPalette.first).withAiAccess(access);
    File('${d.path}/$binderFileName').writeAsStringSync(b.write());
    for (final p in pages) {
      File('${d.path}/${p.id}.canvas').writeAsStringSync(writePage(p));
    }
  }

  const page1 = 'a000000000000001';
  Grant grant(String folder, String id) => Grant(id, '$id/$folder', Permission.read);
  Future<BinderFolder> one(String folder, String id) async => (await storage.read([grant(folder, id)])).singleWhere((f) => f.granted);

  // A link to a folder: a junction on Windows, which needs no right.
  Future<void> link(String at, String to) async {
    if (Platform.isWindows) {
      final made = await Process.run('cmd', ['/c', 'mklink', '/J', at.replaceAll('/', r'\'), to.replaceAll('/', r'\')]);
      expect(made.exitCode, 0);
    } else {
      Link(at).createSync(to);
    }
  }

  test('finds the binders directly in the folder, and says when all pages are Guarded', () async {
    put('One', 'b1', pages: [page(page1, 'Page')]);
    put('Two', 'b2', access: AiAccess.guarded, pages: [page('a000000000000002', 'Page')]);
    put('Empty', 'b3', access: AiAccess.guarded);
    Directory('$root/Other').createSync();
    Directory('$root/Other/Deeper').createSync();
    File('$root/file.txt').writeAsStringSync('x');
    expect(await storage.discover(), [
      (binderId: 'b1', folderId: 'b1/One', name: 'Name of b1', allGuarded: false),
      (binderId: 'b2', folderId: 'b2/Two', name: 'Name of b2', allGuarded: true),
      (binderId: 'b3', folderId: 'b3/Empty', name: 'Name of b3', allGuarded: false),
    ]);
  });

  test('a grant reads its folder, and the other binders only as not granted', () async {
    put('One', 'b1', pages: [page(page1, 'Page')]);
    put('Two', 'b2');
    final read = await storage.read([grant('One', 'b1')]);
    expect(read.map((f) => (f.binderId, f.state, f.granted)), [('b1', FolderState.listed, true), ('b2', FolderState.listed, false)]);
    expect(read.first.files.keys, unorderedEquals([binderFileName, '$page1.canvas']));
    expect(read.first.folderId, 'b1/One');
  });

  test('a renamed folder is found by its binder id; another binder in its place is never read for it', () async {
    put('One', 'b1');
    Directory('$root/One').renameSync('$root/New');
    expect((await one('One', 'b1')).state, FolderState.listed);
    put('One', 'b2', pages: [page(page1, 'Not yours')]);
    final f = await one('One', 'b1');
    expect((f.state, f.files.containsKey('$page1.canvas')), (FolderState.listed, false));
    Directory('$root/New').deleteSync(recursive: true);
    expect((await one('One', 'b1')).state, FolderState.absent);
  });

  test('a copy of a binder folder: the granted one is read; when it is gone and two are left, neither is guessed', () async {
    put('One', 'b1');
    put('One copy', 'b1');
    put('One copy 2', 'b1');
    expect((await one('One', 'b1')).state, FolderState.listed);
    Directory('$root/One').deleteSync(recursive: true);
    expect((await one('One', 'b1')).state, FolderState.failed);
  });

  test('a folder that is a link is no binder, and a page that is a link is not read', () async {
    final outside = Directory('${temp.path}/outside')..createSync();
    final b = Binder.create(id: 'b9', title: 'Outside', color: binderPalette.first).withAiAccess(AiAccess.open);
    File('${outside.path}/$binderFileName').writeAsStringSync(b.write());
    await link('$root/Linked', outside.path);
    expect(await storage.discover(), isEmpty);
    expect((await one('Linked', 'b9')).state, FolderState.absent);

    put('One', 'b1');
    await link('$root/One/$page1.canvas', outside.path);
    final f = await one('One', 'b1');
    expect(f.files, containsPair('$page1.canvas', null));
  });

  test('a page that is a link to a page elsewhere is not read', () async {
    final outside = File('${temp.path}/outside.canvas')..writeAsStringSync(writePage(page(page1, 'Outside')));
    put('One', 'b1');
    try {
      Link('$root/One/$page1.canvas').createSync(outside.path);
    } on FileSystemException {
      // Windows without the right to make one.
      return markTestSkipped('This account can\'t make a link to a file.');
    }
    expect((await one('One', 'b1')).files, containsPair('$page1.canvas', null));
  });

  test('a file that is only in the cloud is not fetched', () async {
    put('One', 'b1', pages: [page(page1, 'Page')]);
    // As iCloud leaves it on older systems: a stub in its place.
    const stub = '.a000000000000002.canvas.icloud';
    File('$root/One/$stub').writeAsStringSync('');
    debugMarkDataless('$root/One/$page1.canvas');
    addTearDown(() => debugUnmarkDataless('$root/One/$page1.canvas'));
    final files = (await one('One', 'b1')).files;
    expect(files, containsPair('$page1.canvas', null));
    expect(files, containsPair(stub, null), reason: 'a page is there that can\'t be read');
  });

  test('a file that leaves this computer between its two reads is not fetched again', () async {
    put('One', 'b1', pages: [page(page1, 'Page')]);
    final path = '$root/One/$page1.canvas';
    var reads = 0;
    storage = LocalStorage(
      root,
      afterRead: (read) {
        if (!read.endsWith('.canvas')) return;
        reads++;
        debugMarkDataless(path);
      },
    );
    addTearDown(() => debugUnmarkDataless(path));
    expect((await one('One', 'b1')).files, containsPair('$page1.canvas', null));
    expect(reads, 1);
  });

  test('a file that changes while it is read is read again', () async {
    put('One', 'b1', pages: [page(page1, 'Old')]);
    var changed = false;
    storage = LocalStorage(
      root,
      afterRead: (path) {
        if (changed || !path.endsWith('.canvas')) return;
        changed = true;
        File(path).writeAsStringSync(writePage(page(page1, 'New title')));
      },
    );
    final bytes = (await one('One', 'b1')).files['$page1.canvas']!;
    expect(readPage(String.fromCharCodes(bytes)).meta.title, 'New title');
  });

  test('files that never hold still fail the read instead of giving half of it', () async {
    put('One', 'b1', pages: [page(page1, 'Page')]);
    var n = 0;
    storage = LocalStorage(root, afterRead: (path) => File('$root/One/a${n++}.canvas').writeAsStringSync('x'));
    expect((await one('One', 'b1')).state, FolderState.failed);

    storage = LocalStorage(root, afterRead: (path) => File(path).writeAsStringSync('${n++}'));
    Directory('$root/One').deleteSync(recursive: true);
    put('One', 'b1');
    expect((await storage.read([grant('One', 'b1')])).first.files[binderFileName], isNull);
  });

  test('a root that can\'t be listed fails every grant', () async {
    Directory(root).deleteSync(recursive: true);
    expect((await one('One', 'b1')).state, FolderState.failed);
    expect(await storage.discover(), isEmpty);
  });

  test('its inbox files nothing', () async {
    expect(storage.canFile, isFalse);
    expect(storage.inbox((_) => true), isA<NoInboxStore>());
  });
}
