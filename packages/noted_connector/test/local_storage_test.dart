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
    Directory('$root/Pages').createSync();
    File('$root/Pages/$page1.canvas').writeAsStringSync('x');
    final found = await storage.discover();
    expect(found.unreadable, {'Pages'});
    expect(found.all, [
      (binderId: 'b1', folderId: 'b1/One', folder: 'One', name: 'Name of b1', allGuarded: false),
      (binderId: 'b2', folderId: 'b2/Two', folder: 'Two', name: 'Name of b2', allGuarded: true),
      (binderId: 'b3', folderId: 'b3/Empty', folder: 'Empty', name: 'Name of b3', allGuarded: false),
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
    expect((await storage.discover()).all, isEmpty);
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

  group('a page is not given out while a copy may be in a folder that can\'t be read for now:', () {
    const copyIn = 'Two';
    Future<bool> given(List<Grant> grants) async {
      final tools = NotedTools.remote(NotedLibrary.fromFolders(await storage.read(grants)), {for (final g in grants) g.binderId: g.permission});
      return !tools.readPage(page1).isError;
    }

    setUp(() {
      put('One', 'b1', pages: [page(page1, 'Page')]);
      put(copyIn, 'b2', pages: [page(page1, 'Page')]);
    });
    final binderFile = '$copyIn/$binderFileName';

    test('its binder file is a stub', () async {
      File('$root/$binderFile').deleteSync();
      File('$root/$copyIn/.$binderFileName.icloud').writeAsStringSync('');
      expect(await given([grant('One', 'b1')]), isFalse);
      expect(await given([grant('One', 'b1'), grant(copyIn, 'b2')]), isFalse);
    });

    test('its binder file is not downloaded', () async {
      debugMarkDataless('$root/$binderFile');
      addTearDown(() => debugUnmarkDataless('$root/$binderFile'));
      expect(await given([grant('One', 'b1')]), isFalse);
    });

    test('its binder file is missing, for this connection\'s grant and for another\'s', () async {
      File('$root/$binderFile').deleteSync();
      expect(await given([grant('One', 'b1'), grant(copyIn, 'b2')]), isFalse);
      expect(await given([grant('One', 'b1')]), isFalse);
      expect((await one(copyIn, 'b2')).state, FolderState.listed);
      expect(await given([grant(copyIn, 'b2')]), isFalse, reason: 'it serves nothing itself');
    });

    test('it goes when that folder does', () async {
      Directory('$root/$copyIn').deleteSync(recursive: true);
      expect(await given([grant('One', 'b1'), grant(copyIn, 'b2')]), isTrue);
    });
  });

  test('a copy isn\'t read in place of a granted folder whose binder file can\'t be read for now', () async {
    put('One', 'b1');
    put('One copy', 'b1', pages: [page(page1, 'Page')]);
    File('$root/One/$binderFileName').renameSync('$root/One/.$binderFileName.icloud');
    final read = await storage.read([grant('One', 'b1')]);
    expect(NotedLibrary.fromFolders(read).page(page1), isNull);
  });

  test('a folder is read as it was at one moment: no old AI access beside newer pages', () async {
    // In a file that a list gives last, so what decides its access is read before.
    const child = 'a000000000000002';
    for (final how in ['binder', 'parent page']) {
      put('One', 'b1', pages: [page(page1, 'Parent')]);
      final at = File('$root/One/z.canvas')..writeAsStringSync(writePage(page(child, 'Old', parent: page1)));
      var changed = false;
      storage = LocalStorage(
        root,
        afterRead: (path) {
          if (changed || !path.endsWith('z.canvas')) return;
          changed = true;
          if (how == 'binder') {
            put('One', 'b1', access: AiAccess.guarded);
          } else {
            put('One', 'b1', pages: [page(page1, 'Parent', ai: 'guarded')]);
          }
          at.writeAsStringSync(writePage(page(child, 'Said after Guarded', parent: page1)));
        },
      );
      final p = NotedLibrary.fromFolders(await storage.read([grant('One', 'b1')])).page(child);
      expect(changed, isTrue);
      expect((how, p?.access, p?.title), anyOf((how, AiAccess.open, 'Old'), (how, AiAccess.guarded, 'Said after Guarded')));
    }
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

  group('the folders are read as they all were at one moment:', () {
    // Calls [then] after the [n]th read of the binder file in [folder].
    void after(int n, String folder, void Function() then) {
      var reads = 0;
      storage = LocalStorage(
        root,
        afterRead: (path) {
          if (path.replaceAll(r'\', '/').endsWith('/$folder/$binderFileName') && ++reads == n) then();
        },
      );
    }

    Future<bool> given() async {
      final library = NotedLibrary.fromFolders(await storage.read([grant('One', 'b1')]));
      return !NotedTools.remote(library, const {'b1': Permission.read}).readPage(page1).isError;
    }

    // Two more binders, in the order they are read in.
    late String first, last;
    setUp(() {
      put('One', 'b1', pages: [page(page1, 'Page')]);
      put('Two', 'b2');
      put('Three', 'b3');
      [first, last] = [
        for (final e in Directory(root).listSync())
          if (!e.path.endsWith('One')) e.path.replaceAll(r'\', '/').split('/').last,
      ];
    });
    File copyIn(String folder) => File('$root/$folder/$page1.canvas');

    for (final n in [1, 2]) {
      test('a copy that moves from a folder still to be read to one already read is counted (pass $n)', () async {
        copyIn(last).writeAsStringSync(writePage(page(page1, 'Page')));
        var moved = false;
        after(n, first, () {
          copyIn(last).renameSync(copyIn(first).path);
          moved = true;
        });
        expect(await given(), isFalse);
        expect(moved, isTrue);
      });

      test('and one that moves the other way (pass $n)', () async {
        copyIn(first).writeAsStringSync(writePage(page(page1, 'Page')));
        after(n, last, () => copyIn(first).renameSync(copyIn(last).path));
        expect(await given(), isFalse);
      });
    }

    test('a folder with a copy that appears while they are read is counted', () async {
      after(1, last, () => put('Another', 'b4', pages: [page(page1, 'Page')]));
      expect(await given(), isFalse);
    });

    test('one that disappears before they are read again isn\'t', () async {
      copyIn(first).writeAsStringSync(writePage(page(page1, 'Page')));
      after(1, last, () => Directory('$root/$first').deleteSync(recursive: true));
      expect(await given(), isTrue);
    });

    test('one that is renamed is read under its new name', () async {
      after(1, first, () => Directory('$root/$last').renameSync('$root/Renamed'));
      final id = last == 'Two' ? 'b2' : 'b3';
      final f = (await storage.read([grant(last, id)])).where((f) => f.binderId == id).single;
      expect((f.state, f.granted, f.files.keys.single), (FolderState.listed, true, binderFileName));
      final names = (await storage.discover()).all.map((b) => b.folderId);
      expect(names, unorderedEquals(['b1/One', '$id/Renamed', '${id == 'b2' ? 'b3' : 'b2'}/$first']));
    });
  });

  test('folders that never hold still fail the read instead of giving half of it', () async {
    put('One', 'b1', pages: [page(page1, 'Page')]);
    var n = 0;
    storage = LocalStorage(root, afterRead: (path) => File('$root/One/a${n++}.canvas').writeAsStringSync('x'));
    await expectLater(one('One', 'b1'), throwsA(isA<FileSystemException>()));
    expect((await storage.discover()).settled, isFalse);

    storage = LocalStorage(root, afterRead: (path) => File(path).writeAsStringSync('${n++}'));
    Directory('$root/One').deleteSync(recursive: true);
    put('One', 'b1');
    await expectLater(one('One', 'b1'), throwsA(isA<FileSystemException>()));

    storage = LocalStorage(root);
    expect((await storage.discover()).settled, isTrue);
  });

  test('a root that can\'t be listed fails every grant', () async {
    Directory(root).deleteSync(recursive: true);
    expect((await one('One', 'b1')).state, FolderState.failed);
    expect((await storage.discover()).all, isEmpty);
  });

  test('its inbox files nothing', () async {
    expect(storage.canFile, isFalse);
    final inbox = storage.inbox((_) => true) as ExplainedInboxStore;
    const request = InboxRequest(connectionId: 'c', entryId: 'e', binderId: 'b1', folderId: 'b1/One', revision: 'r', label: 'AI', text: 'x');
    expect(await inbox.append(request), InboxOutcome.notFiled);
    expect(await inbox.file(request), (outcome: InboxOutcome.notFiled, why: LocalStorage.noFiling));
    expect(inbox.mayHold('c', 'e'), isFalse);
  });

  group('names that can\'t be told apart', () {
    const why = 'Binder folder names are ambiguous. Check the folders and try again.';

    // Lists what is in the folder [at] of the root, and [more] after it, as a system
    // that has both.
    void listing(String at, List<FileSystemEntity> Function() more) {
      String plain(String p) => p.replaceAll(Platform.pathSeparator, '/');
      IOOverrides.global = _Listing((p) => plain(p) == plain('$root$at'), more);
      addTearDown(() => IOOverrides.global = null);
    }

    Future<void> nothingIsGiven() async {
      await expectLater(storage.read([grant('One', 'b1')]), throwsA(isA<StorageUnavailable>().having((e) => e.message, 'message', why)));
      final found = await storage.discover();
      expect([found.all, found.settled, found.unsettledText], [isEmpty, false, why]);
    }

    test('two folders with one name: nothing is served, and nothing can be chosen', () async {
      put('One', 'b1', pages: [page(page1, 'Page')]);
      final other = Directory('${temp.path}/other/One')..createSync(recursive: true);
      File('${other.path}/$page1.canvas').writeAsStringSync(writePage(page(page1, 'Page')));
      listing('', () => [Directory('${temp.path}/other${Platform.pathSeparator}One')]);
      await nothingIsGiven();
      // One without a binder's files is a folder of that name too.
      other.deleteSync(recursive: true);
      other.createSync();
      await nothingIsGiven();
    });

    test('two files with one name', () async {
      put('One', 'b1', pages: [page(page1, 'Page')]);
      Directory('${temp.path}/other').createSync();
      final other = File('${temp.path}/other${Platform.pathSeparator}$page1.canvas')..writeAsStringSync('x');
      listing('/One', () => [other]);
      await nothingIsGiven();
    });

    test('a folder "backup\\Notes" beside "Notes" is another folder, and each is served under its name', () async {
      put('Notes', 'b1', pages: [page(page1, 'Page')]);
      put(r'backup\Notes', 'b2', pages: [page('a000000000000002', 'Other')]);
      expect((await storage.discover()).all.map((b) => b.folderId), unorderedEquals(['b1/Notes', r'b2/backup\Notes']));
      final both = [grant('Notes', 'b1'), grant(r'backup\Notes', 'b2')];
      expect(NotedLibrary.fromFolders(await storage.read(both)).pages.map((p) => p.title), unorderedEquals(['Page', 'Other']));
      // The page in both is in two folders, so it is given from neither.
      put(r'backup\Notes', 'b2', pages: [page(page1, 'Page')]);
      final tools = NotedTools.remote(NotedLibrary.fromFolders(await storage.read(both)), const {'b1': Permission.read, 'b2': Permission.read});
      expect(tools.readPage(page1).isError, isTrue);
    }, skip: Platform.isWindows ? 'A name can\'t hold a backslash on Windows.' : null);

    test('a page file whose name holds a backslash: nothing is served', () async {
      put('One', 'b1', pages: [page(page1, 'Page')]);
      File('$root/One/x\\$page1.canvas').writeAsStringSync('x');
      await nothingIsGiven();
    }, skip: Platform.isWindows ? 'A name can\'t hold a backslash on Windows.' : null);
  });
}

/// Lists more than there is in the folders [_isIt] says.
final class _Listing extends IOOverrides {
  _Listing(this._isIt, this._more);

  final bool Function(String path) _isIt;
  final List<FileSystemEntity> Function() _more;

  @override
  Directory createDirectory(String path) => _isIt(path) ? _Listed(super.createDirectory(path), _more) : super.createDirectory(path);
}

final class _Listed implements Directory {
  _Listed(this._to, this._more);

  final Directory _to;
  final List<FileSystemEntity> Function() _more;

  @override
  String get path => _to.path;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) async* {
    yield* _to.list(recursive: recursive, followLinks: followLinks);
    yield* Stream.fromIterable(_more());
  }

  @override
  Object? noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}
