// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/user_move.dart';

// Every write of a page without the steward box its file holds retires the box
// first, and writes nothing when that is refused (verification 2026-12-23,
// R-2): a replay, the settling after one, a remote merge and the merge of an
// open page's own copy. The save itself is in steward_binder_review_test.

void main() {
  late Directory root;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String home;
  late String box;
  late String token;

  final sep = Platform.pathSeparator;
  Directory recovery() => Directory('${root.path}${sep}recovery');

  // A new run of the app on the same folders.
  Future<void> launch({Future<void> Function(String point, String path)? hook}) async {
    service = AiAccessService(dataFolder: Directory('${root.path}${sep}data'));
    nb = Notebook(
      PageStore(Directory('${root.path}${sep}data${sep}pages')),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      backoffFirst: const Duration(hours: 1),
      backoffMax: const Duration(hours: 1),
      bindersFile: File('${root.path}${sep}data${sep}binders.json'),
      recoveryDirectory: recovery(),
      aiAccess: service,
    );
    nb.aiApprover = (r) async => true;
    nb.syncHook = hook;
    await nb.load();
  }

  Future<void> quit() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
  }

  File pageFile(String id) => File('$binderPath$sep$id.canvas');
  NotedPage disk() => readPage(pageFile(home).readAsStringSync());
  Binder savedBinder() => Binder.parse(File('$binderPath$sep$binderFileName').readAsStringSync());
  bool retired() => savedBinder().steward!.migratedFrom!.retired;
  Future<List<String>> entries() async => [
    for (final e in (await nb.recoveryStoreForTest!.list()).entries) e.page.id,
  ];

  Future<bool> codeWorks() async =>
      (await nb.handleAiLink(AiLinkSteward(code: token, session: 's', app: 'Test', stewardOp: 'list_binder', args: const {}))).ok;

  BoxRecord other(NotedPage p) => p.node('other')! as BoxRecord;
  NotedPage moved(NotedPage p) => p.replaceNode(other(p).withBounds(const Bounds(700, 700, 90, 90)));
  bool isMoved(NotedPage p) => other(p).bounds == const Bounds(700, 700, 90, 90);

  // The steward box of [p] with a version recorded that alone revokes the
  // code: readable, or refused for a field that is there twice ([twice]).
  NotedPage revokedOnlyInRecord(NotedPage p, {required bool twice}) {
    final b = p.node(box)! as BoxRecord;
    final d = StewardBoxData.decode(b.data!.decode());
    BoxRecord version(StewardBoxData d, String rev) =>
        b.withContent(data: RawJson.encode(d.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: rev);
    final revoking = version(d.withRevoked([parseAiToken(token)!.id]), 'r2').toRaw().text;
    final plain = version(d, 'r3').toRaw().text;
    return p.replaceNode(
      withRawRecords(b, twice ? '[{"node":$plain,"at":1},{"node":$revoking,"at":1,"at":1}]' : '[{"node":$revoking,"at":1}]'),
    );
  }

  // A binder with a steward box moved into its settings, and another box on the
  // same page, closed.
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_steward_removed');
    await Directory('${root.path}${sep}data${sep}pages').create(recursive: true);
    await launch();
    final folder = await Directory('${root.path}${sep}Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    home = await nb.createPage(binderPath: binderPath);
    await nb.open(home);
    await nb.insertSteward();
    box = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
    final t = newAiToken();
    token = t.token;
    final d = StewardBoxData.empty()
        .withCode(
          StewardCode.entry(
            id: t.id,
            label: 'Old',
            hash: t.hash,
            created: DateTime.utc(2026, 12, 8),
            binder: savedBinder().id,
            box: box,
          ),
        )
        .withClosedWrites(true);
    final codec = nb.modules.codecs.codecFor(stewardBoxTypeId)!;
    nb.current!.replaceBoxData({box: codec.decode(d.json, stewardBoxVersion)});
    await nb.flush();
    await nb.prepareStewardSettings(binderPath);
    await nb.open(await nb.createPage(binderPath: binderPath));
    await nb.flush();
    final p = disk();
    pageFile(home).writeAsStringSync(
      writePage(
        p.insertNode(
          BoxRecord.create(
            id: 'other',
            typeId: 'test.other',
            dataVersion: 1,
            bounds: const Bounds(40, 600, 100, 40),
            data: RawJson.encode({'n': 1}),
            snapshotText: 'other',
            rev: 'r-other',
          ),
        ),
      ),
    );
    await nb.checkFile(pageFile(home).path);
    expect(retired(), isFalse);
    expect(await codeWorks(), isTrue, reason: 'the control');
  });

  tearDown(() async {
    nb.syncHook = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  Future<void> keep(NotedPage page, String baseText) =>
      RecoveryStore(recovery()).write(folder: binderPath, page: page, baseText: baseText, time: DateTime.now());

  group('a replay', () {
    test('of a deletion the save refused is refused too, after a restart, and the other edit lands once the record is repaired', () async {
      // Deleted once, so the binder file says retired; then it returns by sync
      // with the only revocation in a record that can't be read.
      final before = disk();
      await nb.open(home);
      nb.current!.delete(box);
      await nb.flush();
      expect(retired(), isTrue);
      await nb.open(await nb.createPage(binderPath: binderPath));
      final back = writePage(revokedOnlyInRecord(before, twice: true));
      pageFile(home).writeAsStringSync(back);
      await nb.checkFile(pageFile(home).path);
      expect(await codeWorks(), isFalse);

      await nb.open(home);
      nb.current!.delete(box);
      nb.current!.requestBounds('other', const Bounds(700, 700, 90, 90));
      await nb.flush();
      expect(pageFile(home).readAsStringSync(), back, reason: 'the save is refused');
      expect(nb.trouble.reason, stewardRemoveRefusedText);
      expect(await entries(), [home]);

      await quit();
      await launch();
      expect(pageFile(home).readAsStringSync(), back, reason: 'and so is the replay');
      expect(await entries(), [home]);
      expect(isMoved((await nb.recoveryStoreForTest!.list()).entries.single.page), isTrue);
      expect(
        nb.recoveryOwnDamaged.single.reason,
        allOf(
          startsWith('Recovery is waiting: the changes to '),
          endsWith(" are kept in recovery because the page's steward box holds a version that can't be read."),
        ),
      );
      expect(await codeWorks(), isFalse);

      pageFile(home).writeAsStringSync(writePage(revokedOnlyInRecord(before, twice: false)));
      await nb.checkFile(pageFile(home).path);
      await nb.recoverNowForTest();
      expect(isMoved(disk()), isTrue);
      expect(await entries(), isEmpty);
      expect(await codeWorks(), isFalse, reason: 'revoked in a record that reads');
    });

    test('of an ordinary deletion lands, and retires the box first', () async {
      final text = pageFile(home).readAsStringSync();
      await quit();
      await keep(moved(readPage(text)).removeNode(box), text);
      var retiredBefore = false;
      await launch(
        hook: (point, _) async {
          if (point == 'recover-published') retiredBefore = retired();
        },
      );
      expect(disk().node(box), isNull);
      expect(isMoved(disk()), isTrue);
      expect(await entries(), isEmpty);
      expect(retiredBefore, isTrue);
      expect(await codeWorks(), isTrue);
    });

    test('that landed, and finds the box back as it was, does not take it away again unchecked', () async {
      final base = revokedOnlyInRecord(disk(), twice: true);
      await quit();
      await keep(moved(base).removeNode(box), writePage(base));
      pageFile(home).writeAsStringSync(writePage(base.removeNode(box)));
      var landed = false;
      await launch(
        hook: (point, path) async {
          if (point != 'recover-published' || landed) return;
          landed = true;
          final f = File(path);
          f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).insertNode(base.node(box)!)));
        },
      );
      expect(landed, isTrue);
      expect(disk().node(box), isNotNull);
      expect(await entries(), [home]);
      expect(await codeWorks(), isFalse);
    });
  });

  for (final refused in [true, false]) {
    final outcome = refused ? 'is refused when the box can not be retired' : 'retires the box first';

    test('a remote merge into a closed page $outcome', () async {
      final base = refused ? revokedOnlyInRecord(disk(), twice: true) : disk();
      final text = writePage(base);
      pageFile(home).writeAsStringSync(text);
      await nb.checkFile(pageFile(home).path);
      final r = await nb.mergeRemote(pageFile(home).path, utf8.encode(text), utf8.encode(writePage(moved(base).removeNode(box))));
      if (refused) {
        expect(r.outcome, RemoteMergeOutcome.refused);
        expect(r.reason, stewardRemoveRefusedText);
        expect(pageFile(home).readAsStringSync(), text);
        expect(await codeWorks(), isFalse);
      } else {
        expect(r.outcome, RemoteMergeOutcome.merged, reason: '$r');
        expect(disk().node(box), isNull);
        expect(retired(), isTrue);
      }
    });

    test('the merge of an open page\'s own copy $outcome', () async {
      final base = refused ? revokedOnlyInRecord(disk(), twice: true) : disk();
      final text = writePage(base);
      final copy = File('$binderPath$sep$home-NOTED-MCP-0123456789abcdef.canvas');
      await quit();
      copy.writeAsStringSync(text);
      await userDelete(pageFile(home));
      await launch();
      await nb.open(home);
      expect(nb.pageFileForTest(home), copy.path);
      // The original comes back without the box, which is then deleted on the
      // canvas while the merge runs.
      final original = writePage(base.removeNode(box));
      pageFile(home).writeAsStringSync(original);
      var deleted = false;
      nb.syncHook = (point, _) async {
        if (point != 'own-copy-original' || deleted) return;
        deleted = true;
        nb.current!.delete(box);
        nb.current!.requestBounds('other', const Bounds(700, 700, 90, 90));
      };
      await nb.checkFile(copy.path);
      nb.syncHook = null;
      expect(deleted, isTrue);
      if (refused) {
        expect(copy.readAsStringSync(), text);
        expect(pageFile(home).readAsStringSync(), original);
        expect(await codeWorks(), isFalse);
      } else {
        expect(copy.existsSync(), isFalse);
        expect(isMoved(disk()), isTrue);
        expect(retired(), isTrue);
      }
    });
  }
}
