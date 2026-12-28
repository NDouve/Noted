// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Cloud parity step 6: watching chosen cloud folders (M8, amends 0129): the
// presenter's `changed` events reach the notebook, the 0064 check runs on iOS
// without folder watching, downloads are asked for at open and on each change
// event, and "Still downloading" is listed (R5.5, R5.13), against the fake
// channel.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/icloud_world.dart';
import 'support/scripted_coordinator.dart';
import 'support/user_move.dart';

void main() {
  late IcloudWorld w;

  setUp(() async {
    w = IcloudWorld();
    await w.init();
  });
  tearDown(() => w.dispose());

  String slashes(String s) => s.replaceAll(r'\', '/');

  Future<void> externalPage(String id, {int order = 5}) async {
    await PageStore(w.drive).saveNew(NotedPage.create(PageMeta.create(id: id, title: 'Page $id', order: order)));
  }

  List<String> ids(Notebook nb) => [for (final m in nb.tree.roots) m.id];

  group('presenter events reach the notebook (M8)', () {
    test('a change event for a page another device wrote lists it', () async {
      final f = await w.picked();
      final nb = w.notebook(f);
      await nb.load();
      expect(ids(nb), isNot(contains('ext1')));
      await externalPage('ext1');
      await w.channel.emit('changed', {'path': w.path('ext1.canvas')});
      await waitFor(() => ids(nb).contains('ext1'), what: 'the page to be listed');
    });

    test('a move reports both paths: the old page goes and the new one is listed', () async {
      await externalPage('keep0', order: 0); // the open page, so old1 isn't
      await externalPage('old1');
      final f = await w.picked();
      final nb = w.notebook(f);
      await nb.load();
      expect(ids(nb), contains('old1'));
      await userDelete(File(w.path('old1.canvas')));
      await externalPage('new1');
      await w.channel.emit('changed', {'path': w.path('old1.canvas'), 'to': w.path('new1.canvas')});
      await waitFor(() => ids(nb).contains('new1') && !ids(nb).contains('old1'), what: 'both paths to be looked at');
    });

    test('a stub\'s change is its file\'s: the file that replaced it is looked at', () async {
      final f = await w.picked();
      final nb = w.notebook(f);
      await nb.load();
      await externalPage('ext2');
      await w.channel.emit('changed', {'path': w.path('.ext2.canvas.icloud')});
      await waitFor(() => ids(nb).contains('ext2'), what: 'the page to be listed');
    });

    test('the events of a version temp are not passed on', () async {
      final f = await w.picked();
      final seen = <String>[];
      f.onChanged = (p, to) => seen.add(p);
      await w.channel.emit('changed', {'path': w.path('.x.canvas.noted-version-0123456789abcdef.tmp')});
      await w.channel.emit('changed', {'path': w.path('x.canvas')});
      expect(seen.map(slashes), [slashes(w.path('x.canvas'))]);
    });

    test('with no folder access there is no hook, and a plain notebook is unchanged', () async {
      final nb = Notebook(PageStore(w.drive), buildModules());
      w.notebooks.add(nb);
      await nb.load();
      expect(nb.askDownload, isNull);
      expect(nb.cloudVersionIssues, isEmpty);
    });
  });

  group('the 0064 check on iOS, which has no folder watching', () {
    Future<Notebook> openIn(Directory pages, {required bool withIcloud}) async {
      final IcloudFolders? f = withIcloud ? await w.picked(platform: CloudPlatform.ios) : null;
      final nb = f == null
          ? Notebook(
              PageStore(pages),
              buildModules(),
              bindersFile: File('${w.root.path}/app/binders.json'),
              recoveryDirectory: Directory('${w.root.path}/app/recovery'),
              folderCheckInterval: const Duration(milliseconds: 30),
              saveDelay: const Duration(hours: 1),
            )
          : w.notebook(f, pages: pages, folderCheck: const Duration(milliseconds: 30));
      if (f == null) w.notebooks.add(nb);
      await nb.load();
      return nb;
    }

    test('a chosen iCloud folder that goes away is noticed although watchFiles is false', () async {
      final pages = Directory(w.path('pages'))..createSync();
      final nb = await openIn(pages, withIcloud: true);
      expect(nb.defaultFolderAvailable, isTrue);
      await userDelete(pages, recursive: true);
      await waitFor(() => !nb.defaultFolderAvailable, what: 'the folder check');
      pages.createSync();
      await waitFor(() => nb.defaultFolderAvailable, what: 'the folder to come back');
    });

    test('without folder access (no iCloud) and no watching, nothing is checked', () async {
      final pages = Directory(w.path('pages'))..createSync();
      final nb = await openIn(pages, withIcloud: false);
      await userDelete(pages, recursive: true);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(nb.defaultFolderAvailable, isTrue);
    });
  });

  group('not downloaded (R5.5)', () {
    test('a stub is listed "Still downloading", the download is asked for at open and again on each change event', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      File(w.path('.gone1.canvas.icloud')).writeAsStringSync('');
      final nb = w.notebook(f);
      await nb.load();
      final listed = nb.unreadable.where((u) => u.reason == 'Still downloading').toList();
      expect(listed, hasLength(1));
      expect(slashes(listed.single.path), slashes(w.path('gone1.canvas')));
      List<String> asked() => w.channel.callsOf('startDownloading').map((c) => slashes('${c.args['path']}')).toList();
      expect(asked(), contains(slashes(w.path('gone1.canvas'))), reason: 'asked for at open');
      final before = asked().length;
      await w.channel.emit('changed', {'path': w.path('.gone1.canvas.icloud')});
      await waitFor(() => asked().length > before, what: 'the next request');
      // It arrives: the stub goes, the file is read and listed as a page.
      File(w.path('.gone1.canvas.icloud')).deleteSync();
      await PageStore(w.drive).saveNew(NotedPage.create(PageMeta.create(id: 'gone1', title: 'Arrived', order: 5)));
      await w.channel.emit('changed', {'path': w.path('gone1.canvas')});
      await waitFor(() => nb.tree.roots.any((m) => m.id == 'gone1'), what: 'the page to arrive');
      expect(nb.unreadable.where((u) => u.reason == 'Still downloading'), isEmpty);
    });

    test('t2a: the open page asks for its stub attachment with no widget, and again on a change event; a closed page never', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      await externalPage('keep0', order: 0);
      await externalPage('open1');
      final hash = contentHash([1, 2, 3]);
      final stubOpen = File(w.path('open1.assets/.$hash.bin.icloud'))
        ..createSync(recursive: true)
        ..writeAsStringSync('');
      File(w.path('closed1.assets/.$hash.bin.icloud'))
        ..createSync(recursive: true)
        ..writeAsStringSync('');
      await externalPage('closed1');
      final nb = w.notebook(f);
      var t = DateTime(2031, 1, 1);
      nb.now = () => t;
      await nb.load();
      List<String> asked() => w.channel.callsOf('startDownloading').map((c) => slashes('${c.args['path']}')).toList();
      final want = slashes(w.path('open1.assets/$hash.bin'));
      expect(asked(), isNot(contains(want)), reason: 'not open yet');
      await nb.open('open1');
      await waitFor(() => asked().contains(want), what: 'the open page to ask for its attachment');
      final first = asked().where((p) => p == want).length;
      // A change event within 30 s asks for nothing more.
      await w.channel.emit('changed', {'path': stubOpen.path});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(asked().where((p) => p == want), hasLength(first));
      t = t.add(const Duration(seconds: 31));
      await w.channel.emit('changed', {'path': stubOpen.path});
      await waitFor(() => asked().where((p) => p == want).length > first, what: 'the next request');
      expect(asked().where((p) => p.contains('closed1.assets')), isEmpty, reason: 'a closed page is never asked for');
    });

    test('copies beside a page that is only a stub are copies of it: the page stays listed, no duplicate, and the copies merge when it arrives', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      await externalPage('gone1');
      final nb = w.notebook(f);
      await nb.load();
      expect(ids(nb), contains('gone1'));
      final file = File(w.path('gone1.canvas'));
      final text = file.readAsStringSync();
      final box = BoxRecord.create(
        id: '00000000000000c1',
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 10, 10),
        data: const RawJson.trusted('{"k":1}'),
        snapshotText: 'from the copy',
        rev: 'r',
      );
      final copyText = writePage(readPage(text).insertNode(box));
      // The file is evicted; its copies (a replace's leftover that was kept, a landed version) are there.
      await userDelete(file);
      File(w.path('.gone1.canvas.icloud')).writeAsStringSync('');
      final copies = [
        File(w.path('gone1-recovered-0a1b2c3d.canvas'))..writeAsStringSync(copyText),
        File(w.path('gone1-icloud-4d5e6f70.canvas'))..writeAsStringSync(copyText),
      ];
      for (final c in copies) {
        await w.channel.emit('changed', {'path': c.path});
        await nb.checkFile(c.path);
      }
      expect(ids(nb), contains('gone1'), reason: 'the page is not replaced by a copy, nor dropped');
      expect(nb.unreadable.where((u) => u.reason.startsWith('duplicate page id')), isEmpty);
      expect(nb.unreadable.where((u) => u.reason == PageStore.copyOfDatalessReason), hasLength(2));
      expect(copies.every((c) => c.existsSync()), isTrue, reason: 'nothing is merged into a file that is not there');
      // The file arrives: the copies merge into it and go.
      File(w.path('.gone1.canvas.icloud')).deleteSync();
      file.writeAsStringSync(text);
      await w.channel.emit('changed', {'path': file.path});
      await waitFor(() => copies.every((c) => !c.existsSync()), what: 'the copies to merge');
      expect(ids(nb), contains('gone1'));
      await waitFor(() => nb.unreadable.isEmpty, what: 'the rows of the merged copies to go');
      expect(nb.unreadable, isEmpty);
      expect(readPage(file.readAsStringSync()).node(box.id), isNotNull, reason: 'the copy\'s box is on the page');
    });

    test("a copy whose original is not downloaded at the merge (the open page) is merged on the original's event, with no relaunch", () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      await externalPage('gone1');
      final nb = w.notebook(f);
      await nb.load();
      final file = File(w.path('gone1.canvas'));
      final box = BoxRecord.create(
        id: '00000000000000c2',
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 10, 10),
        data: const RawJson.trusted('{"k":1}'),
        snapshotText: 'from the copy',
        rev: 'r',
      );
      final copy = File(w.path('gone1-icloud-4d5e6f70.canvas'))..writeAsStringSync(writePage(readPage(file.readAsStringSync()).insertNode(box)));
      // The original is evicted while the merge reads it: the merge is refused as busy (dataless).
      final original = file.readAsStringSync();
      var evicted = false;
      var reads = 0;
      storedReadObserver = (p) {
        // The first read of the original finds it (the copy's original); the second is the merge's.
        if (evicted || !p.endsWith('gone1.canvas') || ++reads < 2) return;
        evicted = true;
        file.deleteSync();
        File(w.path('.gone1.canvas.icloud')).writeAsStringSync('');
      };
      addTearDown(() => storedReadObserver = null);
      await w.channel.emit('changed', {'path': copy.path});
      await waitFor(() => nb.unreadable.any((u) => u.reason == PageStore.copyOfDatalessReason), what: 'the refused merge');
      storedReadObserver = null;
      expect(evicted, isTrue, reason: 'the seam fired');
      final row = nb.unreadable.where((u) => u.reason == PageStore.copyOfDatalessReason).toList();
      expect(row, hasLength(1));
      expect(copy.existsSync(), isTrue);
      // The original materialises: the copy merges without a relaunch.
      File(w.path('.gone1.canvas.icloud')).deleteSync();
      file.writeAsStringSync(original);
      await w.channel.emit('changed', {'path': file.path});
      await waitFor(() => !copy.existsSync(), what: 'the copy to merge');
      await waitFor(() => nb.unreadable.isEmpty, what: 'the row to go');
      expect(readPage(file.readAsStringSync()).node(box.id), isNotNull);
    });

    // Four more cases of the retry of a refused conflict-copy merge (t2b review).
    BoxRecord box2(String id, String s) => BoxRecord.create(
      id: id,
      typeId: 'x.unregistered',
      dataVersion: 1,
      bounds: const Bounds(300, 300, 10, 10),
      data: const RawJson.trusted('{"k":1}'),
      snapshotText: s,
      rev: 'r',
    );

    Future<({Notebook nb, File file, File copy, String original})> withCopy(IcloudFolders f, {bool open = false}) async {
      await externalPage('gone1');
      final file = File(w.path('gone1.canvas'));
      file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).insertNode(box2('00000000000000a1', 'the original\'s own'))));
      await externalPage('other', order: 9);
      final nb = w.notebook(f);
      await nb.load();
      await nb.open(open ? 'gone1' : 'other'); // closed: the merge is the closed branch
      final original = file.readAsStringSync();
      final copy = File(w.path('gone1-icloud-4d5e6f70.canvas'))
        ..writeAsStringSync(writePage(readPage(original).insertNode(box2('00000000000000c3', 'from the copy'))));
      return (nb: nb, file: file, copy: copy, original: original);
    }

    // The same on a closed page: the evicted read is the closed merge's read of the
    // original, which is a passing failure, and the original's event merges the copy.
    test("on a closed page the original evicted at the merge's read: the copy waits as still downloading and merges on the original's event", () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f);
      var reads = 0;
      var evicted = false;
      storedReadObserver = (p) {
        // The first read of the original finds it; the second is the closed merge's.
        if (evicted || !p.endsWith('gone1.canvas') || ++reads < 2) return;
        evicted = true;
        s.file.deleteSync();
        File(w.path('.gone1.canvas.icloud')).writeAsStringSync('');
      };
      addTearDown(() => storedReadObserver = null);
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason == PageStore.copyOfDatalessReason), what: 'the copy to wait');
      storedReadObserver = null;
      expect(evicted, isTrue, reason: 'the seam fired');
      expect(s.copy.existsSync(), isTrue);
      File(w.path('.gone1.canvas.icloud')).deleteSync();
      s.file.writeAsStringSync(s.original);
      await w.channel.emit('changed', {'path': s.file.path});
      await waitFor(() => !s.copy.existsSync(), what: 'the copy to merge');
      await waitFor(() => s.nb.unreadable.isEmpty, what: 'the row to go');
      expect(readPage(s.file.readAsStringSync()).node('00000000000000c3'), isNotNull);
    });

    test('a merge that would drop a node of the original writes nothing, stays listed, and a folder check does not retry or clear it', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f);
      var merges = 0;
      s.nb.conflictMergeHook = (merged) {
        merges++;
        return merged.removeNode('00000000000000a1');
      };
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason.startsWith('Could not be merged into its page')), what: 'the refused merge');
      expect(s.file.readAsStringSync(), s.original, reason: 'the original was never replaced by a page that lost a node');
      expect(s.copy.existsSync(), isTrue);
      expect(s.nb.unreadable.single.reason, contains('is missing'));
      expect(merges, 1);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      expect(merges, 1, reason: 'a permanent failure is not retried');
      expect(s.nb.unreadable.single.reason, contains('Could not be merged'));
      expect(s.file.readAsStringSync(), s.original);
      expect(s.copy.existsSync(), isTrue);
    });

    test('on the open page a merge that would drop a node is not applied or saved, stays listed, and a folder check does not retry or clear it', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f, open: true);
      expect(s.nb.currentId, 'gone1');
      var merges = 0;
      s.nb.conflictMergeHook = (merged) {
        merges++;
        return merged.removeNode('00000000000000a1');
      };
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason.startsWith('Could not be merged into its page')), what: 'the refused merge');
      await s.nb.flush();
      expect(s.nb.current!.page.node('00000000000000a1'), isNotNull, reason: 'the node stays on the screen');
      expect(s.file.readAsStringSync(), s.original, reason: 'and in the file');
      expect(s.copy.existsSync(), isTrue);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      expect(merges, 1, reason: 'a permanent failure is not retried');
      expect(s.nb.unreadable.single.reason, contains('is missing'));
      expect(s.nb.current!.page.node('00000000000000a1'), isNotNull);
      expect(s.file.readAsStringSync(), s.original);
      expect(s.copy.existsSync(), isTrue);
    });

    // A passing reason other than not downloaded (the folder is busy): the copy is
    // retried on the original's own event, with no folder check (t2b).
    test("a copy refused as busy is merged on the original's event, with no folder check", () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f);
      final c = ScriptedCoordinator();
      unregisterCoordinator(w.drive.path);
      registerScripted(w.drive, c);
      c.refuse = (write) => true;
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason.startsWith('Could not be merged into its page')), what: 'the refused merge');
      expect(s.copy.existsSync(), isTrue);
      c.refuse = null;
      await w.channel.emit('changed', {'path': s.file.path});
      await waitFor(() => !s.copy.existsSync(), what: 'the copy to merge');
      await waitFor(() => s.nb.unreadable.isEmpty, what: 'the row to go');
      expect(readPage(s.file.readAsStringSync()).node('00000000000000c3'), isNotNull);
    });

    test('the original never sends an event: the folder check merges a copy refused as busy', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f);
      final c = ScriptedCoordinator();
      unregisterCoordinator(w.drive.path);
      registerScripted(w.drive, c);
      c.refuse = (write) => true;
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason.startsWith('Could not be merged into its page')), what: 'the refused merge');
      expect(s.copy.existsSync(), isTrue);
      c.refuse = null;
      await s.nb.checkFolders(); // no event for the original or the copy
      expect(s.copy.existsSync(), isFalse);
      expect(s.nb.unreadable, isEmpty);
      expect(readPage(s.file.readAsStringSync()).node('00000000000000c3'), isNotNull);
    });

    test('a sharing violation (an OS busy code) from the merge is retried at the folder check', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f);
      final code = Platform.isWindows ? 32 : (Platform.isMacOS ? 35 : 11);
      var armed = true;
      s.nb.syncHook = (point, path) async {
        if (armed && point == 'copy-merged') throw FileSystemException('Cannot delete', path, OSError('in a language not English', code));
      };
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason.startsWith('Could not be merged into its page')), what: 'the refused merge');
      expect(s.nb.unreadable.single.reason, isNot(contains('being used by another process')), reason: 'the words are not what is looked at');
      armed = false;
      await s.nb.checkFolders();
      expect(s.copy.existsSync(), isFalse);
      expect(s.nb.unreadable, isEmpty);
    });

    test('a merge that kept hitting a changing original is retried at the folder check', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f);
      var changing = true;
      var n = 0;
      s.nb.syncHook = (point, path) async {
        if (changing && point == 'original-read') {
          s.file.writeAsStringSync(writePage(readPage(s.file.readAsStringSync()).insertNode(box2('00000000000001${(n++).toString().padLeft(2, '0')}', 'edit $n'))));
        }
      };
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason.contains('keep changing')), what: 'the merge to give up');
      changing = false;
      await s.nb.checkFolders();
      expect(s.copy.existsSync(), isFalse);
      expect(s.nb.unreadable, isEmpty);
      expect(readPage(s.file.readAsStringSync()).node('00000000000000c3'), isNotNull);
    });

    test('a delete of the merged copy that is refused as busy keeps one recovery entry however often it is retried', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final s = await withCopy(f);
      final c = ScriptedCoordinator();
      unregisterCoordinator(w.drive.path);
      registerScripted(w.drive, c);
      c.refuse = (write) => write.intents.any((i) => i.kind == CoordinationKind.delete && i.path.contains('-icloud-'));
      await w.channel.emit('changed', {'path': s.copy.path});
      await waitFor(() => s.nb.unreadable.any((u) => u.reason.startsWith('Could not be merged into its page')), what: 'the refused delete');
      int entries() => Directory('${w.root.path}/app/recovery').existsSync() ? Directory('${w.root.path}/app/recovery').listSync().where((e) => e.path.endsWith('.entry')).length : 0;
      final first = entries();
      expect(first, 1);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      expect(entries(), first, reason: 'the entry of the same copy and text is reused');
      c.refuse = null;
      await s.nb.checkFolders();
      expect(s.copy.existsSync(), isFalse);
    });

    test('a copy of a copy beside a stub-only page waits too, and both copies\' edits land when the page arrives', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      await externalPage('gone1');
      final nb = w.notebook(f);
      await nb.load();
      final file = File(w.path('gone1.canvas'));
      final text = file.readAsStringSync();
      BoxRecord box(String id, String s) => BoxRecord.create(
        id: id,
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 10, 10),
        data: const RawJson.trusted('{"k":1}'),
        snapshotText: s,
        rev: 'r',
      );
      await userDelete(file);
      File(w.path('.gone1.canvas.icloud')).writeAsStringSync('');
      final copies = [
        File(w.path('gone1-icloud-aaaaaaaa.canvas'))..writeAsStringSync(writePage(readPage(text).insertNode(box('00000000000000f1', 'edit one')))),
        File(w.path('gone1-icloud-aaaaaaaa 2.canvas'))..writeAsStringSync(writePage(readPage(text).insertNode(box('00000000000000f2', 'edit two')))),
      ];
      for (final c in copies) {
        await w.channel.emit('changed', {'path': c.path});
        await nb.checkFile(c.path);
      }
      expect(nb.unreadable.where((u) => u.reason == PageStore.copyOfDatalessReason), hasLength(2), reason: 'both wait, none is "could not be merged"');
      expect(nb.unreadable.where((u) => u.reason.contains('Could not be merged')), isEmpty);
      File(w.path('.gone1.canvas.icloud')).deleteSync();
      file.writeAsStringSync(text);
      await w.channel.emit('changed', {'path': file.path});
      await waitFor(() => copies.every((c) => !c.existsSync()), what: 'both copies to merge');
      final page = readPage(file.readAsStringSync());
      expect(page.node('00000000000000f1'), isNotNull);
      expect(page.node('00000000000000f2'), isNotNull);
      await waitFor(() => nb.unreadable.isEmpty, what: 'the rows of the merged copies to go');
      expect(nb.unreadable, isEmpty);
      expect(ids(nb), contains('gone1'));
    });

    test('a page that lives at a copy-shaped name keeps its file when a stub of the original name appears', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final page = NotedPage.create(PageMeta.create(id: 'gone1', title: 'Page gone1', order: 5));
      final own = File(w.path('gone1-icloud-0a1b2c3d.canvas'))..writeAsStringSync(writePage(page));
      final nb = w.notebook(f);
      await nb.load();
      expect(ids(nb), contains('gone1'), reason: 'alone, the copy-shaped file is the page');
      File(w.path('.gone1.canvas.icloud')).writeAsStringSync('');
      // The file changes (another device edits it), so it is looked at again.
      own.writeAsStringSync(writePage(page.insertNode(BoxRecord.create(id: '00000000000000e1', typeId: 'x.unregistered', dataVersion: 1, bounds: const Bounds(10, 10, 10, 10), data: const RawJson.trusted('{"k":1}'), snapshotText: 'edited', rev: 'r'))));
      await w.channel.emit('changed', {'path': own.path});
      await nb.checkFile(own.path);
      expect(ids(nb), contains('gone1'));
      expect(nb.unreadable.where((u) => u.reason == PageStore.copyOfDatalessReason), isEmpty);
      expect(own.existsSync(), isTrue);
    });

    test('an edit kept for a page that is still a stub at the next launch waits (not "changed on every attempt") and lands when the page arrives', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final nb = w.notebook(f);
      await nb.load();
      final id = nb.currentId!;
      await nb.flush();
      final file = File(w.path('$id.canvas'));
      final text = file.readAsStringSync();
      final box = BoxRecord.create(
        id: '00000000000000d1',
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 10, 10),
        data: const RawJson.trusted('{"k":1}'),
        snapshotText: 'kept edit',
        rev: 'r',
      );
      nb.current!.insertBox(box);
      await userDelete(file);
      File(w.path('.$id.canvas.icloud')).writeAsStringSync('');
      await nb.flush(); // its save finds a stub: the edit is kept in recovery
      expect((await nb.pendingRecovery()).entries, hasLength(1));
      // A new launch, the page still a stub.
      nb.dispose();
      w.notebooks.remove(nb);
      f.dispose();
      final g = await w.relaunched(platform: CloudPlatform.ios);
      final nb2 = w.notebook(g);
      await nb2.load();
      await nb2.discoveryIdle;
      expect((await nb2.pendingRecovery()).entries, hasLength(1), reason: 'the entry stays');
      expect(nb2.recoveryProblems, isEmpty, reason: 'waiting is not a failure');
      expect(w.channel.callsOf('startDownloading').map((c) => '${c.args['path']}'.replaceAll(r'\', '/')), contains(file.path.replaceAll(r'\', '/')));
      // The page arrives: the kept edit lands without another launch.
      File(w.path('.$id.canvas.icloud')).deleteSync();
      file.writeAsStringSync(text);
      await w.channel.emit('changed', {'path': file.path});
      bool landed() {
        try {
          return file.readAsStringSync().contains('kept edit');
        } on FileSystemException {
          return false; // not there for a moment: the replay swaps the file
        }
      }

      await waitFor(landed, what: 'the kept edit to land');
for (var i = 0; i < 200 && (await nb2.pendingRecovery()).entries.isNotEmpty; i++) {        await Future<void>.delayed(const Duration(milliseconds: 25));      }      expect((await nb2.pendingRecovery()).entries, isEmpty, reason: 'and its entry is retired');
    });

    test('an autosave on a dataless page requests the download, keeps the edit in recovery and saves on the change event', () async {
      final f = await w.picked(platform: CloudPlatform.ios);
      final nb = w.notebook(f);
      await nb.load();
      final id = nb.currentId!;
      await nb.flush();
      final file = File(w.path('$id.canvas'));
      final before = file.readAsStringSync();
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      // The file is evicted: only its stub is there.
      await userDelete(file);
      File(w.path('.$id.canvas.icloud')).writeAsStringSync('');
      await nb.flush();
      expect(nb.trouble.kind, TroubleKind.failing);
      expect(nb.trouble.reason, 'the page file is still downloading');
      expect((await nb.pendingRecovery()).entries, hasLength(1), reason: 'the edit is in recovery');
      expect(w.channel.callsOf('startDownloading').map((c) => slashes('${c.args['path']}')), contains(slashes(file.path)));
      expect(file.existsSync(), isFalse, reason: 'nothing was written over the stub');
      // The download finishes: the file is back and iCloud says so.
      file.writeAsStringSync(before);
      File(w.path('.$id.canvas.icloud')).deleteSync();
      await w.channel.emit('changed', {'path': file.path});
      await waitFor(() => !nb.trouble.isTrouble, what: 'the save on the change event');
      expect(readPage(file.readAsStringSync()).nodes, isNotEmpty, reason: 'the kept edit landed');
      // Its entry goes beside the save, which does not wait for recovery.
      await waitFor(() => nb.recoveryStoreForTest!.indexEntries.isEmpty, what: 'its entry to go');
    });
  });
}
