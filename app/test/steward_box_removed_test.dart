// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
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

  // The restrictions are read before the binder file's change waits for the
  // saves, and the page is read again when it goes: what arrives in between
  // must count too.
  group('what arrives while the page is being removed:', () {
    tearDown(() => NotebookSteward.stewardPageReadHookForTest = null);

    String codeId() => parseAiToken(token)!.id;

    NotedPage revoked(NotedPage p) {
      final b = p.node(box)! as BoxRecord;
      final d = StewardBoxData.decode(b.data!.decode()).withRevoked([codeId()]);
      return p.replaceNode(
        b.withContent(data: RawJson.encode(d.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'r2'),
      );
    }

    NotedPage marked(NotedPage p) {
      final b = p.node(box)! as BoxRecord;
      final fields = b.fields.set('noted', b.noted.set('encrypted', const RawJson.trusted('true')).toRaw());
      return p.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!);
    }

    void sync(NotedPage Function(NotedPage p) change) => pageFile(home).writeAsStringSync(writePage(change(disk())));
    void breakBinderFile() => File('$binderPath$sep$binderFileName').writeAsStringSync('{"format":1,');
    bool revokedInBinderFile() => savedBinder().steward!.data.revoked.contains(codeId());

    // [job]'s refusal, or null.
    Future<String?> refusalOf(Future<void> Function() job) async {
      try {
        await job();
        return null;
      } on NotebookException catch (e) {
        return e.message;
      }
    }

    // Runs [remove] so that [holdSaves] knows its reads from the background's
    // (the badge is read again 100 ms after a change).
    final removal = Object();
    Future<T> asRemoval<T>(Future<T> Function() remove) => runZoned(remove, zoneValues: {removal: true});

    // Queues a save behind each read of the steward's files that the removal
    // ([asRemoval]) makes outside the chain. It ends once a later read of the
    // removal waits; the one behind the last read is held until [go], and
    // [held] completes once [until] says so. A background read queues and ends
    // none: a save behind it would wait for a read that may never come.
    // [before]: one is held from the start as well.
    ({Future<void> held, Completer<void> go, List<Future<void>> saves}) holdSaves(bool Function() until, {bool before = false}) {
      final held = Completer<void>();
      final go = Completer<void>();
      final saves = <Future<void>>[];
      var waits = 0;
      void hold() {
        final queuedAt = waits;
        saves.add(
          nb.runOnChainForTest(() async {
            while (!until() && !go.isCompleted) {
              if (waits > queuedAt) return;
              await Future<void>.delayed(const Duration(milliseconds: 1));
            }
            if (!held.isCompleted) held.complete();
            await go.future;
          }),
        );
      }

      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (Zone.current[removal] != true) return null;
        if (phase == 'waiting') waits++;
        if (phase == 'reading' && !held.isCompleted) hold();
        return null;
      };
      if (before) hold();
      return (held: held.future, go: go, saves: saves);
    }

    // Runs [remove]; [arrive] runs while its retire waits behind a save.
    // [already]: the binder file says `retired` from before. [beside] starts
    // right before [remove].
    Future<void> inTheWait(
      Future<void> Function() remove,
      FutureOr<void> Function() arrive, {
      bool already = false,
      void Function()? beside,
    }) async {
      await settleNotebooks(notebooks: [nb]);
      var queued = false;
      final h = holdSaves(() => (nb.unsavedDescription ?? '').contains('binder steward change'));
      unawaited(h.held.then((_) => queued = true));
      beside?.call();
      final removing = asRemoval(remove);
      await Future.any([h.held, removing]);
      expect(queued, isTrue, reason: 'the retire waited');
      expect(retired(), already);
      NotebookSteward.stewardPageReadHookForTest = null;
      // Outside the save, as sync and the person act.
      await arrive();
      h.go.complete();
      await removing;
      await Future.wait(h.saves);
    }

    // Runs [remove]; [arrive] runs as soon as its retire has landed.
    Future<void> afterTheRetire(Future<void> Function() remove, void Function() arrive) async {
      await settleNotebooks(notebooks: [nb]);
      var arrived = false;
      void listen() {
        if (arrived || !retired()) return;
        arrived = true;
        arrive();
      }

      nb.addListener(listen);
      try {
        await remove();
      } finally {
        nb.removeListener(listen);
      }
      expect(arrived, isTrue);
    }

    // Runs [remove]; [arrive] runs the first time [at] is reached.
    Future<void> atPoint(String at, Future<void> Function() remove, void Function() arrive) async {
      await settleNotebooks(notebooks: [nb]);
      var arrived = false;
      nb.syncHook = (point, _) async {
        if (point != at || arrived) return;
        arrived = true;
        arrive();
      };
      await remove();
      nb.syncHook = null;
      expect(arrived, isTrue);
    }

    // In the root zone: the readings it starts are the background's, not the
    // removal's ([asRemoval]).
    Future<String> otherBinder() => Zone.root.run(
      () async => (await nb.addBinder((await Directory('${root.path}${sep}Other').create()).path)).path,
    );

    // The move to [to]; a move by copy ends by offering to delete the original.
    Future<CopiedMove?> move(String to, {required bool copy}) async {
      Notebook.forceCopyMoveForTest = copy;
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      try {
        await nb.moveToLocation(home, binderPath: to);
        return null;
      } on OriginalsKeptException catch (e) {
        return e.move;
      }
    }

    Future<void> expectGoneAndRevoked() async {
      expect(pageFile(home).existsSync(), isFalse);
      expect(retired(), isTrue);
      expect(await codeWorks(), isFalse, reason: 'the code was revoked before the page went');
      expect(revokedInBinderFile(), isTrue);
    }

    test('delete, a revocation synced in during the wait: the code stays refused', () async {
      await inTheWait(() => nb.delete(home), () => sync(revoked));
      await expectGoneAndRevoked();
    });

    test('delete, the box gone by sync during the wait: a code it revoked stays refused when an older page comes back', () async {
      final older = pageFile(home).readAsStringSync();
      sync((p) {
        final b = revoked(p).node(box)! as BoxRecord;
        final d = StewardBoxData.decode(b.data!.decode()).withClosedWrites(false);
        return p.replaceNode(
          b.withContent(data: RawJson.encode(d.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'r3'),
        );
      });
      expect(await codeWorks(), isFalse);
      expect(revokedInBinderFile(), isFalse);
      expect(savedBinder().steward!.data.closedWrites, isTrue);
      await inTheWait(() => nb.delete(home), () => sync((p) => p.removeNode(box)));
      expect(pageFile(home).existsSync(), isFalse);
      expect(retired(), isFalse);
      expect(savedBinder().steward!.data.closedWrites, isFalse);

      pageFile(home).writeAsStringSync(older);
      await nb.checkFile(pageFile(home).path);
      expect(await codeWorks(), isFalse, reason: 'the code was revoked before the page went');
      expect(revokedInBinderFile(), isTrue);
    });

    // The first read saw the revocation and closed writes off; an older version
    // of the page, the box still on it, comes back during the wait. One case per
    // removal that reads twice.
    NotedPage revokedAndOff(NotedPage p) {
      final b = revoked(p).node(box)! as BoxRecord;
      final d = StewardBoxData.decode(b.data!.decode()).withClosedWrites(false);
      return p.replaceNode(
        b.withContent(data: RawJson.encode(d.json), dataVersion: stewardBoxVersion, snapshotText: '', newRev: 'r3'),
      );
    }

    for (final (what, remove) in <(String, Future<CopiedMove?> Function())>[
      ('delete', () async {
        await nb.delete(home);
        return null;
      }),
      ('move by rename', () async => move(await otherBinder(), copy: false)),
      ('move by copy', () async => move(await otherBinder(), copy: true)),
    ]) {
      test('$what, an older page with the box synced in during the wait: what was read first stays', () async {
        final older = pageFile(home).readAsStringSync();
        sync(revokedAndOff);
        expect(await codeWorks(), isFalse);
        expect(revokedInBinderFile(), isFalse);
        CopiedMove? kept;
        await inTheWait(() async => kept = await remove(), () => pageFile(home).writeAsStringSync(older));
        expect(savedBinder().steward!.data.closedWrites, isFalse);
        if (kept != null) await nb.deleteOriginals(kept!);
        await expectGoneAndRevoked();
      });

      // Codex 2026-12-29 R-9: the same when the box goes. Closed writes stayed
      // on in a steward that was retired before, so the server accepted them.
      for (final already in [false, true]) {
        test('$what, the box gone by sync during the wait${already ? ', retired before' : ''}: closed writes and the code stay off', () async {
          final full = disk();
          if (already) {
            await nb.open(home);
            nb.current!.delete(box);
            await nb.flush();
            await nb.open(await nb.createPage(binderPath: binderPath));
            await nb.flush();
          }
          expect(retired(), already);
          expect(savedBinder().steward!.data.closedWrites, isTrue);
          pageFile(home).writeAsStringSync(writePage(revokedAndOff(full)));
          CopiedMove? kept;
          await inTheWait(() async => kept = await remove(), () => sync((p) => p.removeNode(box)), already: already);
          if (kept != null) await nb.deleteOriginals(kept!);
          expect(pageFile(home).existsSync(), isFalse);
          expect(savedBinder().steward!.data.closedWrites, isFalse);
          expect(revokedInBinderFile(), isTrue);
          expect(retired(), already, reason: 'nobody retired the box now');
          expect(await codeWorks(), isFalse);
        });
      }
    }

    // CI 2026-12-29: the save held behind the last background read kept adding
    // the other binder waiting for ever.
    for (final readers in [1, 2]) {
      test('move by copy, $readers background reading(s) beside it: the retire still waits, and the move ends', () async {
        CopiedMove? kept;
        final beside = <Future<Object?>>[];
        await inTheWait(
          () async => kept = await move(await otherBinder(), copy: true),
          () => sync(revoked),
          beside: () {
            for (var i = 0; i < readers; i++) {
              beside.add(nb.stewardView(binderPath, settle: false));
            }
          },
        );
        await Future.wait(beside);
        await nb.deleteOriginals(kept!);
        await expectGoneAndRevoked();
      });
    }

    test('delete, the page not readable during the wait: refused, and what was read first stays', () async {
      final full = disk();
      await nb.open(home);
      nb.current!.delete(box);
      await nb.flush();
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      pageFile(home).writeAsStringSync(writePage(revokedAndOff(full)));
      String? refused;
      await inTheWait(() async => refused = await refusalOf(() => nb.delete(home)), () => pageFile(home).writeAsStringSync('{'), already: true);
      expect(refused, stewardRetireRefusedText);
      expect(pageFile(home).existsSync(), isTrue);
      expect(savedBinder().steward!.data.closedWrites, isFalse);
      expect(revokedInBinderFile(), isTrue);
    });

    // On the chain the file is read once, but the text the change is made from
    // was read before it.
    for (final open in [true, false]) {
      for (final gone in [false, true]) {
        final what = open ? 'a save that drops the box' : 'a remote merge without the box';
        final then = gone ? 'the box gone by sync' : 'an older page with the box synced in';
        test('$what, $then once its text was read: what was read first stays', () async {
          final older = gone ? writePage(disk().removeNode(box)) : pageFile(home).readAsStringSync();
          if (open) await nb.open(home);
          sync(revokedAndOff);
          final page = disk();
          final bytes = pageFile(home).readAsBytesSync();
          await nb.checkFile(pageFile(home).path);
          await settleNotebooks(notebooks: [nb]);
          expect(revokedInBinderFile(), isFalse);
          var arrived = false;
          NotebookSteward.stewardPageReadHookForTest = (phase) {
            if (phase == 'reading' && !arrived) {
              arrived = true;
              pageFile(home).writeAsStringSync(older);
            }
            return null;
          };
          if (open) {
            nb.current!.delete(box);
            await nb.flush();
          } else {
            await nb.mergeRemote(pageFile(home).path, bytes, utf8.encode(writePage(moved(page).removeNode(box))));
          }
          expect(arrived, isTrue);
          expect(revokedInBinderFile(), isTrue);
          expect(savedBinder().steward!.data.closedWrites, isFalse);
          if (gone) expect(retired(), isFalse, reason: 'nobody retired the box now');
        });
      }
    }

    test('delete, Revoke in the app during the wait: the code stays refused', () async {
      await nb.open(home);
      late Future<void> revoking;
      await inTheWait(() => nb.delete(home), () {
        // Not awaited: it queues on the chain as well.
        revoking = nb.revokeSteward(box, codeId());
      });
      await revoking;
      await expectGoneAndRevoked();
    });

    for (final open in [false, true]) {
      test('delete${open ? ' of the open page' : ''}, a revocation synced in after the retire: the code stays refused', () async {
        if (open) await nb.open(home);
        await afterTheRetire(() => nb.delete(home), () => sync(revoked));
        await expectGoneAndRevoked();
      });
    }

    test('delete, a revocation synced in after the page was read: the page is kept', () async {
      await atPoint('delete-before-unlink', () => refusalOf(() => nb.delete(home)), () => sync(revoked));
      expect(pageFile(home).existsSync(), isTrue);
      expect(await codeWorks(), isFalse);
    });

    test('delete, an encryption mark synced in during the wait: refused before the open page closes', () async {
      await nb.open(home);
      String? refused;
      await inTheWait(() async => refused = await refusalOf(() => nb.delete(home)), () => sync(marked));
      expect(refused, stewardRemoveRefusedText);
      expect(pageFile(home).existsSync(), isTrue);
      expect(nb.currentId, home);
      expect(retired(), isFalse);
      expect(await codeWorks(), isFalse, reason: 'a marked box may hold a revocation that can not be read');
    });

    test('delete, an encryption mark synced in after the retire: refused, its attachments left in place', () async {
      final image = File('$binderPath$sep${assetsFolderName(home)}${sep}a.png');
      await image.create(recursive: true);
      await image.writeAsBytes([1, 2, 3]);
      String? refused;
      Directory? aside;
      nb.syncHook = (point, _) async {
        if (point == 'delete-before-unlink') aside = image.parent;
      };
      await afterTheRetire(() async => refused = await refusalOf(() => nb.delete(home)), () => sync(marked));
      expect(refused, stewardRemoveRefusedText);
      expect(aside, isNull, reason: 'nothing was set aside');
      expect(pageFile(home).existsSync(), isTrue);
      expect(image.existsSync(), isTrue);
      expect(await codeWorks(), isFalse);
    });

    test('delete, refused after the retire: the earlier delete can still be undone', () async {
      final earlier = await nb.createPage(binderPath: binderPath);
      final deleted = await nb.delete(earlier);
      expect(pageFile(earlier).existsSync(), isFalse);
      String? refused;
      await afterTheRetire(() async => refused = await refusalOf(() => nb.delete(home)), () => sync(marked));
      expect(refused, stewardRemoveRefusedText);
      await nb.undoDelete(deleted);
      expect(pageFile(earlier).existsSync(), isTrue);
    });

    test('delete, the binder file unreadable during the wait: refused, the page kept', () async {
      String? refused;
      await inTheWait(() async => refused = await refusalOf(() => nb.delete(home)), breakBinderFile);
      expect(refused, stewardRetireRefusedText);
      expect(pageFile(home).existsSync(), isTrue);
    });

    test('delete, the binder file unreadable after the retire: refused, the page kept', () async {
      String? refused;
      await afterTheRetire(() async => refused = await refusalOf(() => nb.delete(home)), breakBinderFile);
      expect(refused, stewardRetireRefusedText);
      expect(pageFile(home).existsSync(), isTrue);
    });

    test('delete: just before the page goes, page and binder file both hold the revocation', () async {
      var both = false;
      nb.syncHook = (point, _) async {
        if (point != 'delete-before-unlink') return;
        both = revokedInBinderFile() && writePage(disk()).contains(codeId()) &&
            StewardBoxData.decode((disk().node(box)! as BoxRecord).data!.decode()).revoked.contains(codeId());
      };
      await afterTheRetire(() => nb.delete(home), () => sync(revoked));
      expect(both, isTrue);
    });

    test('delete, nothing new after the retire: no second change of the binder file queues behind a save', () async {
      await settleNotebooks(notebooks: [nb]);
      ({Future<void> held, Completer<void> go, List<Future<void>> saves})? h;
      void listen() {
        if (h != null || !retired()) return;
        h = Zone.root.run(() => holdSaves(() => false, before: true));
      }

      nb.addListener(listen);
      final deleting = asRemoval(() => nb.delete(home));
      try {
        await deleting.timeout(const Duration(seconds: 5));
        expect(h, isNotNull);
        expect(retired(), isTrue);
        expect(pageFile(home).existsSync(), isFalse);
      } finally {
        nb.removeListener(listen);
        NotebookSteward.stewardPageReadHookForTest = null;
        h?.go.complete();
        await Future.wait(h?.saves ?? const []);
        await deleting;
      }
    });

    test('delete of a page without the box while a save hangs: it does not wait for the save', () async {
      final plain = await nb.createPage(binderPath: binderPath);
      await nb.open(home); // the page deleted is not the open one
      await settleNotebooks(notebooks: [nb]);
      final h = holdSaves(() => false, before: true);
      final deleting = asRemoval(() => nb.delete(plain));
      try {
        await deleting.timeout(const Duration(seconds: 5));
        expect(h.go.isCompleted, isFalse);
        expect(h.saves, isNotEmpty);
        expect(pageFile(plain).existsSync(), isFalse);
        expect(retired(), isFalse);
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
        h.go.complete();
        await Future.wait(h.saves);
        await deleting;
      }
    });

    test('a save that drops the box, on the chain already, retires it without waiting on itself', () async {
      await nb.open(home);
      nb.current!.delete(box);
      await nb.flush().timeout(const Duration(seconds: 5));
      expect(disk().node(box), isNull);
      expect(retired(), isTrue);
    });

    test('a save that drops the box, a revocation synced in after the retire: not written over it', () async {
      await nb.open(home);
      await afterTheRetire(() async {
        nb.current!.delete(box);
        await nb.flush();
      }, () => sync(revoked));
      await nb.checkFile(pageFile(home).path);
      await nb.flush();
      expect(await codeWorks(), isFalse);
    });

    test('a merge of an own copy, a revocation synced into the copy after the retire: the copy is kept', () async {
      final base = disk();
      final copy = File('$binderPath$sep$home-NOTED-MCP-0123456789abcdef.canvas');
      await quit();
      copy.writeAsStringSync(writePage(base));
      pageFile(home).deleteSync();
      await launch();
      await nb.open(home);
      pageFile(home).writeAsStringSync(writePage(base.removeNode(box)));
      var deleted = false;
      var arrived = false;
      nb.syncHook = (point, _) async {
        if (point == 'own-copy-original' && !deleted) {
          deleted = true;
          nb.current!.delete(box);
        }
        if (point == 'own-copy-published') {
          expect(retired(), isTrue);
          copy.writeAsStringSync(writePage(revoked(base)));
          arrived = true;
        }
      };
      await nb.checkFile(copy.path);
      nb.syncHook = null;
      expect(deleted, isTrue);
      expect(arrived, isTrue);
      expect(copy.existsSync(), isTrue);
      expect(await codeWorks(), isFalse);
    });

    test('move, a revocation synced in during the wait: the code stays refused', () async {
      final to = await otherBinder();
      await inTheWait(() => move(to, copy: false), () => sync(revoked));
      await expectGoneAndRevoked();
    });

    for (final copy in [true, false]) {
      final by = copy ? 'copy' : 'rename';

      test('move by $by, a revocation synced in after the retire: the code stays refused', () async {
        final to = await otherBinder();
        CopiedMove? kept;
        await atPoint('move-rekeyed', () async => kept = await move(to, copy: copy), () {
          expect(retired(), isTrue);
          sync(revoked);
        });
        expect(revokedInBinderFile(), isTrue);
        expect(kept, copy ? isNotNull : isNull);
        if (kept != null) await nb.deleteOriginals(kept!);
        expect(pageFile(home).existsSync(), isFalse);
        expect(File('$to$sep$home.canvas').existsSync(), isTrue);
        expect(await codeWorks(), isFalse);
      });

      test('move by $by, an encryption mark synced in after the retire: refused, nothing moved', () async {
        final to = await otherBinder();
        String? refused;
        await atPoint('move-rekeyed', () async => refused = await refusalOf(() => move(to, copy: copy)), () => sync(marked));
        expect(refused, stewardRemoveRefusedText);
        expect(pageFile(home).existsSync(), isTrue);
        expect(File('$to$sep$home.canvas').existsSync(), isFalse);
        expect(await codeWorks(), isFalse);
      });
    }

    test('move by rename, the page no longer downloaded after the retire: refused, not read', () async {
      final to = await otherBinder();
      Notebook.syncRootOfForTest = (_) => const SyncRoot(1, 1);
      addTearDown(() {
        Notebook.syncRootOfForTest = null;
        Notebook.placeholderMarksForTest = {};
      });
      final stamp = fileStamp(pageFile(home).path)!;
      String? refused;
      await atPoint(
        'move-rekeyed',
        () async => refused = await refusalOf(() => move(to, copy: false)),
        () => Notebook.placeholderMarksForTest = {stamp},
      );
      expect(refused, stewardRetireRefusedText);
      expect(Notebook.placeholderMarksForTest, contains(stamp), reason: 'nothing downloaded it');
      expect(pageFile(home).existsSync(), isTrue);
      expect(File('$to$sep$home.canvas').existsSync(), isFalse);
    });

    for (final undecodable in [true, false]) {
      final what = undecodable ? 'whose bytes are not text' : 'that can not be read';

      test('move by rename, a page without the box $what: moved', () async {
        final to = await otherBinder();
        final parent = await nb.createPage(binderPath: binderPath);
        final child = await nb.createPage(binderPath: binderPath, parentId: parent);
        await nb.open(home);
        final log = IoLog();
        await countingIo(
          log,
          () => atPoint('move-rekeyed', () => nb.moveToLocation(parent, binderPath: to), () {
            if (undecodable) {
              pageFile(child).writeAsBytesSync([0xff, 0xfe, 0xfd]);
            } else {
              log.failRead = (path) => path.endsWith('$child.canvas');
            }
          }),
        );
        expect(File('$to$sep$parent.canvas').existsSync(), isTrue);
        expect(File('$to$sep$child.canvas').existsSync(), isTrue);
        expect(pageFile(child).existsSync(), isFalse);
      });
    }

    test('move by rename, the steward\'s page not readable after the retire: refused', () async {
      final to = await otherBinder();
      final log = IoLog();
      String? refused;
      await countingIo(
        log,
        () => atPoint(
          'move-rekeyed',
          () async => refused = await refusalOf(() => move(to, copy: false)),
          () => log.failRead = (path) => path.endsWith('$home.canvas'),
        ),
      );
      expect(refused, startsWith(stewardRetireRefusedText));
      expect(pageFile(home).existsSync(), isTrue);
      expect(File('$to$sep$home.canvas').existsSync(), isFalse);
    });

    test('move by copy, a revocation synced in after the copy: Delete the original keeps it', () async {
      final to = await otherBinder();
      final kept = await move(to, copy: true);
      sync(revoked);
      expect(await refusalOf(() => nb.deleteOriginals(kept!)), isNotNull);
      expect(pageFile(home).existsSync(), isTrue);
      expect(await codeWorks(), isFalse);
    });

    test('known limit: move by rename, a revocation synced in right before the rename stays in the moved box only', () async {
      final to = await otherBinder();
      await atPoint('move-before-rename', () => move(to, copy: false), () => sync(revoked));
      final there = readPage(File('$to$sep$home.canvas').readAsStringSync()).node(box)! as BoxRecord;
      expect(StewardBoxData.decode(there.data!.decode()).revoked, contains(codeId()));
      expect(revokedInBinderFile(), isFalse);
    });
  });
}
