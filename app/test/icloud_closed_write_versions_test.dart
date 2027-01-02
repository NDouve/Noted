// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

// The writer the server uses when Noted is closed; the app must not depend on it.
// ignore: avoid_relative_lib_imports
import '../../packages/noted_mcp/lib/src/closed_writer.dart';

import 'support/icloud_world.dart';
import 'support/user_move.dart';

void main() {
  late IcloudWorld w;
  setUp(() async {
    w = IcloudWorld()..clock = FakeClock();
    await w.init();
  });
  tearDown(() => w.dispose());

  BoxRecord box(int n, String text) => BoxRecord.create(
    id: n.toRadixString(16).padLeft(16, '0'),
    typeId: 'x.unregistered',
    dataVersion: 1,
    bounds: Bounds(10.0 * n, 0, 10, 10),
    data: const RawJson.trusted('{"k":1}'),
    snapshotText: text,
    rev: 'r$n',
  );

  const id = 'thepage';
  late File page;
  late String aside;
  late IcloudFolders f;
  late Notebook nb;

  // An unresolved version comes for a page while Noted is closed, and the server
  // writes the page. [follows]: the version goes with the file when the server
  // moves it aside, and back with it, else it stays with the path. [killed]: the
  // server ends right after that move. [failed]: the write fails there instead,
  // and the server puts the page back.
  Future<void> serverWrites({required bool follows, bool killed = false, bool failed = false}) async {
    final base = NotedPage.create(PageMeta.create(id: id, title: id, order: 5));
    page = w.write('$id.canvas', writePage(base.insertNode(box(1, 'in the file'))));
    final first = await w.picked();
    w.channel.addVersion(page.path, utf8.encode(writePage(base.insertNode(box(2, 'in the version')))));
    first.dispose();
    w.folders.remove(first);
    debugResetCoordination([w.root.path]); // another process
    final writer = ClosedWriter(dataDir: Directory('${w.root.path}/app')..createSync(recursive: true), folders: [w.drive.path]);
    final gone = Completer<PageReplace?>();
    writer.beforePublish = () async {
      aside = w.path(w.names().singleWhere((n) => n.contains('-NOTED-MCP-')));
      if (follows) w.channel.versionsFollow(page.path, aside);
      if (failed) throw StateError('failed');
      if (killed) {
        // A killed process runs nothing more: neither the put-back nor the
        // removal of its temporary file, as an exception would.
        gone.complete(null);
        await Completer<void>().future;
      }
    };
    final text = page.readAsStringSync();
    final result = await Future.any([
      writer.replacePage(page.path, expected: utf8.encode(text), text: utf8.encode(writePage(readPage(text).insertNode(box(3, 'of the server'))))),
      gone.future,
    ]);
    expect(result, killed ? null : failed ? PageReplace.refused : PageReplace.done, reason: 'set-up');
    expect(page.existsSync(), !killed, reason: 'set-up');
    expect(File(aside).existsSync(), killed, reason: 'set-up');
    if (killed) {
      expect(File(aside).readAsStringSync(), text, reason: 'set-up');
      expect(w.names().where((n) => n.endsWith('.tmp')), hasLength(1), reason: 'set-up: its temporary file is left');
    }
    if (failed) {
      expect(page.readAsStringSync(), text, reason: 'set-up');
      if (follows) w.channel.versionsFollow(aside, page.path);
    }
  }

  // Noted looks at the folder, past every wait between two looks for versions.
  Future<void> looks() async {
    for (var i = 0; i < 4; i++) {
      w.clock!.advance(const Duration(minutes: 31));
      await nb.folderTickForTest();
      await f.versionAskIdle;
      await nb.checkFolders();
      await nb.scanLocationForTest('');
      await nb.discoveryIdle;
      await nb.flush();
    }
  }

  Future<void> launch() async {
    f = await w.relaunched();
    nb = w.notebook(f);
    await nb.load();
    await nb.discoveryIdle;
    await looks();
  }

  Future<Set<String>> shown() async {
    await nb.open(id);
    return {for (final n in nb.current!.page.nodes) if (n is BoxRecord) n.snapshotText};
  }

  group('an iCloud version waits while the server writes the page, Noted closed', () {
    test('versions stay with the path: after the write the page has it', () async {
      await serverWrites(follows: false);
      await launch();
      expect(await shown(), {'in the file', 'in the version', 'of the server'});
      expect(w.channel.unresolvedOf(page.path), isEmpty);
    });

    test('versions follow the file: after a kill before the publish the page has it', () async {
      await serverWrites(follows: true, killed: true);
      await launch();
      expect(await shown(), {'in the file', 'in the version'});
      expect(w.channel.unresolvedOf(aside), isEmpty);
    });

    test('versions stay with the path: after a kill it is not let go, and lands once the page has its name again', () async {
      await serverWrites(follows: false, killed: true);
      await launch();
      expect(await shown(), {'in the file'}); // shown from the set-aside file
      expect(w.channel.unresolvedOf(page.path), hasLength(1));
      nb.dispose();
      w.notebooks.remove(nb);
      f.dispose();
      w.folders.remove(f);
      await userMove(File(aside), page.path);
      await launch();
      expect(await shown(), {'in the file', 'in the version'});
      expect(w.channel.unresolvedOf(page.path), isEmpty);
    });

    for (final follows in [false, true]) {
      test('versions ${follows ? 'follow the file' : 'stay with the path'}: after a write that failed, the page put back has it', () async {
        await serverWrites(follows: follows, failed: true);
        await launch();
        expect(await shown(), {'in the file', 'in the version'});
        expect(w.channel.unresolvedOf(page.path), isEmpty);
      });
    }

    // One of the next two is what happens on a Mac: probe I5 (0190) says which.
    test('versions stay with the path: after a kill the page has it', () async {
      await serverWrites(follows: false, killed: true);
      await launch();
      expect(await shown(), {'in the file', 'in the version'});
    }, skip: 'open: Noted never asks for the versions of a name that no file has (0190, probe I5)');

    test('versions follow the file: after the write the page has it', () async {
      await serverWrites(follows: true);
      await launch();
      expect(await shown(), {'in the file', 'in the version', 'of the server'});
    }, skip: 'open: the server drops its set-aside file, and the version with it (0190, probe I5)');
  });
}
