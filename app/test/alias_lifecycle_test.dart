// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/alias_helpers.dart';
import 'support/alias_world.dart';
import 'support/counting_io.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

// What happens to an alias when its code changes, through a real notebook
// (0272). The alias store is the only copy of a saved code, so most tests here
// protect a live alias from being removed, and the others check that a revoked
// code's alias does go. Every folder is a scratch folder.

void main() {
  late AliasWorld w;

  tearDown(() => w.close());

  // Revokes [id] in the box's settings the way a synced change would: not
  // through the service, so no alias is removed by it.
  Future<void> tombstone(String id) async {
    expect(
      await w.nb.aiCommitBoxSettings(
        w.box,
        (cur) => boxSettingsRevoke(cur, [id]),
      ),
      isTrue,
    );
    await w.nb.flush();
  }

  group('revoke', () {
    test('a code whose page is not open is not revoked here, so its alias stays and the call fails', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Mine');
      final id = parseAiToken(token)!.id;
      await w.nb.open(w.p2); // the box's page is closed now
      await expectLater(
        w.service.revoke(id),
        throwsA(isA<AiAccessException>().having((e) => e.toString(), 'message', contains('Open its page'))),
      );
      expect(w.aliasNames(), {
        'Mine',
      }, reason: 'the code is still live, so its only copy stays');
      expect(await w.service.aliasCodeState(id), AiAliasCodeState.live);
    });

    test('an open box: the tombstone is saved, then the alias goes and the others stay', () async {
      w = await AliasWorld.boot();
      final a = await w.issueWithAlias('A');
      await w.issueWithAlias('B', role: AiCodeRole.reader);
      await w.service.revoke(parseAiToken(a)!.id);
      expect(w.aliasNames(), {'B'});
      expect(w.pageText(w.p1), contains(parseAiToken(a)!.id));
    });

    test('a new Writer retires the old one and its aliases', () async {
      w = await AliasWorld.boot();
      await w.issueWithAlias('One');
      await w.issueWithAlias('Keep', role: AiCodeRole.reader);
      await w.service.connect(w.box, role: AiCodeRole.writer, label: 'Two');
      expect(w.aliasNames(), {'Keep'});
    });
  });

  group('what the sweep treats as revoked', () {
    test('an expired code is not revoked: its alias stays and the name asks before it is taken', () async {
      w = await AliasWorld.boot();
      final expires = DateTime.now().add(const Duration(seconds: 1));
      final token = await w.issueWithAlias('Old', expires: expires);
      final id = parseAiToken(token)!.id;
      await realIoUntil(
        () => DateTime.now().isAfter(expires),
        'the code to expire',
      );
      expect(await w.service.aliasCodeState(id), AiAliasCodeState.expired);
      await w.service.sweepAliases();
      expect(w.aliasNames(), {'Old'});
      final held = await w.service.aliasOffer(token)!.check('Old');
      expect(
        held!.revoked,
        isFalse,
        reason: 'taking an expired code\'s name needs Replace?',
      );
    });

    test('an expired steward code is not revoked: its alias stays through the sweep', () async {
      w = await AliasWorld.boot();
      final expires = DateTime.now().add(const Duration(seconds: 1));
      final token = await w.nb.connectBinderSteward(w.binderPath, 'S', expires: expires);
      final id = parseAiToken(token)!.id;
      expect(w.service.aliases!.save('Steward', token), AiAliasSave.saved);
      w.service.changed();
      await w.nb.flush();
      await realIoUntil(() => DateTime.now().isAfter(expires), 'the code to expire');
      expect(await w.service.aliasCodeState(id), AiAliasCodeState.expired);
      await w.service.sweepAliases();
      expect(w.aliasNames(), {'Steward'});
    });

    test('a lookup that fails is not revoked: the alias stays', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Mine');
      final id = parseAiToken(token)!.id;
      expect(
        await w.nb.aiFindCode(id),
        isNotNull,
        reason: 'its page is remembered',
      );
      await w.nb.open(w.p2);
      await w.nb.flush();
      final file = File('${w.binderPath}/${w.p1}.canvas');
      final good = file.readAsStringSync();
      file.writeAsStringSync('not a page file');
      await expectLater(w.nb.aiCodeState(id), throwsA(isA<AiLookupBusy>()));
      await w.service.sweepAliases();
      expect(w.aliasNames(), {'Mine'});
      file.writeAsStringSync(good);
    });

    test('a code on no loaded page is not revoked: its alias stays', () async {
      w = await AliasWorld.boot();
      // A code of another computer's page: this one has no row and no page for it.
      final far = AiAccessStore(File('${w.data.path}/other-computer.json'))
          .issue(
            target: const AiCodeTarget.box('zz', page: 'p9'),
            role: AiCodeRole.reader,
            label: 'Far',
          )
          .code;
      expect(w.service.aliases!.save('Far', far), AiAliasSave.saved);
      expect(
        await w.service.aliasCodeState(parseAiToken(far)!.id),
        AiAliasCodeState.notFound,
      );
      await w.service.sweepAliases();
      expect(w.aliasNames(), {'Far'});
      expect((await w.service.aliasOffer(far)!.check('Far'))!.revoked, isFalse);
    });

    test('a tombstone in the open page reads as revoked: the sweep removes the alias', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Gone');
      await w.issueWithAlias('Stays', role: AiCodeRole.reader);
      final id = parseAiToken(token)!.id;
      await tombstone(id);
      expect(w.aliasNames(), {'Gone', 'Stays'}, reason: 'nothing swept yet');
      expect(await w.service.aliasCodeState(id), AiAliasCodeState.revoked);
      await w.service.sweepAliases();
      expect(w.aliasNames(), {'Stays'});
    });

    test('a tombstone in a closed page reads as revoked too', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Gone');
      final id = parseAiToken(token)!.id;
      await tombstone(id);
      await w.nb.open(w.p2);
      await w.nb.flush();
      expect(await w.service.aliasCodeState(id), AiAliasCodeState.revoked);
      await w.service.sweepAliases();
      expect(w.aliasNames(), isEmpty);
    });

    test('the sweep runs once the notebook has loaded, the app starting in its own order (polling first)', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Gone');
      await tombstone(parseAiToken(token)!.id);
      await w.restart();
      await realIoUntil(() => w.aliasNames().isEmpty, 'the start-up sweep');
    });

    test('a revoke that arrives as a synced page file removes the alias, with no sweep called', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Gone');
      final id = parseAiToken(token)!.id;
      final live = w.pageText(w.p1);
      await tombstone(id);
      final revoked = w.pageText(w.p1);
      final file = File('${w.binderPath}/${w.p1}.canvas');
      file.writeAsStringSync(live); // as it was before the other device revoked
      await w.nb.open(w.p2); // the box's page is closed
      await w.nb.flush();

      expect(w.aliasNames(), {'Gone'});
      file.writeAsStringSync(revoked); // the sync brings the revoke
      await w.nb.filesChanged([file.path]);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias of the synced revoke to go');
    });

    // The binder's folder doesn't answer (0316) until the returned function is called.
    // [after]: so many questions are answered first.
    void Function() silence({int after = 0}) {
      final answer = Completer<Object?>();
      var silent = true, asked = 0;
      w.nb.driveGateForTest
        ..limit = const Duration(milliseconds: 60)
        ..question = (f) => silent && samePath(f, w.binderPath) && asked++ >= after ? answer.future : Future.value();
      return () {
        silent = false;
        answer.complete(null);
      };
    }

    test('a page file synced to a silent drive: a sweep is asked for when it is looked at, as filesChanged does', () async {
      w = await AliasWorld.boot();
      await w.issueWithAlias('Stays');
      await w.nb.open(w.p2);
      await w.nb.flush();
      final answer = silence();
      // The file is as it was, so the look itself lands nothing and asks for no sweep.
      await w.nb.filesChanged(['${w.binderPath}/${w.p1}.canvas']);
      await w.settleSweeps(); // the one filesChanged asked for at once
      final runs = w.service.aliasSweepRuns;
      answer();
      await realIoUntil(() => w.service.aliasSweepRuns > runs, 'the sweep after the look');
    });

    test('a binder file synced to a silent drive with a steward code revoked: the alias goes when it is read', () async {
      w = await AliasWorld.boot();
      final token = await w.stewardCode('A');
      final file = File('${w.binderPath}/$binderFileName');
      final live = file.readAsStringSync();
      await w.nb.revokeBinderSteward(w.binderPath, parseAiToken(token)!.id);
      await w.nb.flush();
      final revoked = file.readAsStringSync();
      file.writeAsStringSync(live); // as it was before the other device revoked
      await w.nb.filesChanged([file.path]);
      expect(w.service.aliases!.save('Steward', token), AiAliasSave.saved);
      await w.settleSweeps();
      expect(w.aliasNames(), {'Steward'});

      final answer = silence();
      await w.nb.filesChanged([file.path]);
      // The sweep filesChanged asks for at once can't read a drive that hangs: here it
      // reads the file as it was.
      await w.settleSweeps();
      expect(w.aliasNames(), {'Steward'});
      file.writeAsStringSync(revoked); // what the sync brought
      answer();
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias of the synced revoke to go');
    });

    test('a binder file whose look is put off again: a sweep only when it is read', () async {
      w = await AliasWorld.boot();
      await w.issueWithAlias('Stays');
      final gate = w.nb.driveGateForTest;
      final answers = <Completer<Object?>>[];
      gate
        ..limit = const Duration(milliseconds: 60)
        ..question = (f) {
          if (!samePath(f, w.binderPath)) return Future.value();
          answers.add(Completer());
          return answers.last.future;
        };
      await w.nb.checkBinderFile('${w.binderPath}/$binderFileName');
      await w.settleSweeps();
      final runs = w.service.aliasSweepRuns;
      // Its folder answers, and is silent again when its turn comes.
      final hold = Completer<void>();
      final saving = w.nb.runOnChainForTest(() => hold.future);
      answers.single.complete(null);
      await realIoUntil(() => !w.nb.checkQueueIdleForTest, 'the look to be queued');
      while (await gate.answers(w.binderPath)) {}
      hold.complete();
      await saving;
      await realIoUntil(() => w.nb.checkQueueIdleForTest, 'its turn');
      await w.settleSweeps();
      expect(w.service.aliasSweepRuns, runs);
      expect(answers, hasLength(2));
      answers.last.complete(null);
      await realIoUntil(() => w.service.aliasSweepRuns > runs, 'the sweep after the look');
    });

    test('a sync that brings no revoke leaves the alias', () async {
      w = await AliasWorld.boot();
      await w.issueWithAlias('Stays');
      final file = File('${w.binderPath}/${w.p1}.canvas');
      await w.nb.open(w.p2);
      await w.nb.flush();
      await w.nb.filesChanged([file.path]);
      await realIoUntil(() => w.service.aliasSweepRuns > 0, 'a sweep to run');
      expect(w.aliasNames(), {'Stays'}, reason: 'live, expired or not found is never removed');
    });

    // The revoked version of the box's page, and the file it is read from, with
    // the page closed and the file holding the live version, as before a sync.
    Future<({File file, String live, String revoked, String id})> syncSetup(String alias) async {
      final token = await w.issueWithAlias(alias);
      final id = parseAiToken(token)!.id;
      final live = w.pageText(w.p1);
      await tombstone(id);
      final revoked = w.pageText(w.p1);
      final file = File('${w.binderPath}/${w.p1}.canvas');
      file.writeAsStringSync(live); // put back before the page closes
      await w.nb.open(w.p2);
      await w.nb.flush();
      return (file: file, live: live, revoked: revoked, id: id);
    }

    for (final kind in ['a box', 'the steward', 'the steward, once its pages were read,']) {
      test('a sweep while the drive of a revoked code of $kind does not answer: not read; the alias goes when it answers', () async {
        final io = IoLog();
        await countingIo(io, () async {
          w = await AliasWorld.boot();
          if (kind == 'a box') {
            final s = await syncSetup('Gone');
            s.file.writeAsStringSync(s.revoked);
          } else {
            final token = await w.stewardCode('A');
            final file = File('${w.binderPath}/$binderFileName');
            final live = file.readAsStringSync();
            await w.nb.revokeBinderSteward(w.binderPath, parseAiToken(token)!.id);
            await w.nb.flush();
            final revoked = file.readAsStringSync();
            file.writeAsStringSync(live);
            await w.nb.filesChanged([file.path]);
            expect(w.service.aliases!.save('Gone', token), AiAliasSave.saved);
            await w.settleSweeps();
            file.writeAsStringSync(revoked);
          }
          expect(w.aliasNames(), {'Gone'});
          // No reading of the steward is under way when the drive falls silent.
          await settleNotebooks(notebooks: [w.nb]);
          final read = kind.contains('once');
          final answer = silence(after: read ? 1 : 0);
          io.blocking.clear();
          expect(await w.service.sweepAliases(), isFalse, reason: 'tried again');
          expect(io.blockingIn(w.binderPath).where((c) => !read || c.path.endsWith(binderFileName)), isEmpty);
          expect(w.aliasNames(), {'Gone'});
          answer();
          await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go');
        });
      });
    }

    test("the steward's own reading while its drive does not answer: no call there, and it is read once it answers (0316)", () async {
      final io = IoLog();
      await countingIo(io, () async {
        w = await AliasWorld.boot();
        await w.stewardCode('A');
        await settleNotebooks(notebooks: [w.nb]);
        final answer = silence();
        io.blocking.clear();
        expect(await w.nb.stewardView(w.binderPath, settle: false), isNull);
        expect(io.blockingIn(w.binderPath), isEmpty);
        NotebookSteward.refreshedForTest = [];
        addTearDown(() => NotebookSteward.refreshedForTest = null);
        answer();
        await realIoUntil(() => NotebookSteward.refreshedForTest!.isNotEmpty, 'the reading after the answer');
        await settleNotebooks(notebooks: [w.nb]);
        expect(await w.nb.stewardView(w.binderPath, settle: false), isNotNull);
      });
    });

    test('a remote version with the revoke, merged by the sync, removes the alias', () async {
      w = await AliasWorld.boot();
      final s = await syncSetup('Gone');
      expect(w.aliasNames(), {'Gone'});
      final r = await w.nb.mergeRemote(s.file.path, utf8.encode(s.live), utf8.encode(s.revoked));
      expect(r.outcome, isNot(RemoteMergeOutcome.refused), reason: r.reason);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias of the merged revoke to go');
    });

    test('the watcher looking at the changed file removes the alias', () async {
      w = await AliasWorld.boot();
      final s = await syncSetup('Gone');
      s.file.writeAsStringSync(s.revoked);
      await w.nb.watcherLookForTest(s.file.path);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go after the watcher');
    });

    test('the folder check\'s fallback sweep (once per 5 minutes, here at once) removes the alias of a revoke nothing else saw', () async {
      w = await AliasWorld.boot();
      final s = await syncSetup('Gone');
      // The folder check does not read the pages: its fallback asks for the sweep.
      w.nb.aliasFolderFallback = Duration.zero;
      s.file.writeAsStringSync(s.revoked);
      await w.nb.checkFolders();
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go after the folder check');
    });

    test('a page put back by Undo delete, with the revoke in it, removes the alias', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Gone');
      await tombstone(parseAiToken(token)!.id);
      await w.nb.open(w.p2);
      await w.nb.flush();
      final deleted = await w.nb.delete(w.p1);
      expect(w.aliasNames(), {'Gone'}, reason: 'the page is gone: not found keeps the alias');
      await w.nb.undoDelete(deleted);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go once the page is back');
    });

    test('a sweep removes a leftover temporary file of the store although nothing is revoked', () async {
      w = await AliasWorld.boot();
      await w.issueWithAlias('Stays');
      final stale = File('${w.aliasDir.path}/$aiAliasFileName.fedcba9876543210.tmp')..writeAsStringSync('{"format":1}');
      expect(await w.service.sweepAliases(), isTrue);
      expect(stale.existsSync(), isFalse);
      expect(w.aliasNames(), {'Stays'});
    });

    test('a leftover temporary file of the store is removed at start although nothing is revoked', () async {
      w = await AliasWorld.boot();
      await w.issueWithAlias('Stays');
      final stale = File('${w.aliasDir.path}/$aiAliasFileName.0123456789abcdef.tmp')..writeAsStringSync('{"format":1}');
      await w.restart();
      await realIoUntil(() => !stale.existsSync(), 'the start-up sweep to remove the temporary file');
      expect(w.aliasNames(), {'Stays'});
    });

    test('a page that cannot be read for now is tried again', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Gone');
      await tombstone(parseAiToken(token)!.id);
      final host = _FlakyHost(w.nb, failures: 2);
      w.service.boxSettingsHost = host;
      w.service.requestAliasSweep();
      await realIoUntil(() => w.aliasNames().isEmpty, 'the retried sweep to remove it');
      expect(host.asked, greaterThanOrEqualTo(3), reason: 'two failures first');
    });

    test('a removal that did not land is tried again', () async {
      late FlakyRemoveStore flaky;
      w = await AliasWorld.boot(store: (dir) => flaky = FlakyRemoveStore(dir));
      final token = await w.issueWithAlias('Gone');
      await tombstone(parseAiToken(token)!.id);
      flaky.failures = 2;
      w.service.requestAliasSweep();
      await realIoUntil(() => w.aliasNames().isEmpty, 'the retried removal');
      expect(flaky.failures, 0, reason: 'it failed twice first');
    });

    test('closing the service cancels a waiting sweep', () async {
      w = await AliasWorld.boot();
      final dir = Directory.systemTemp.createTempSync('noted_sweep_timer');
      addTearDown(() => dir.deleteSync(recursive: true));
      final own = AiAccessService(dataFolder: dir, aliasFolder: aliasFolderOf(dir));
      own.requestAliasSweep();
      expect(own.aliasSweepPending, isTrue);
      own.dispose();
      expect(own.aliasSweepPending, isFalse);
    });

    test('a code found on no page is not looked for page by page again until the documents change', () async {
      w = await AliasWorld.boot();
      final other = AiAccessStore(File('${w.data.path}/other.json')).issue(target: const AiCodeTarget.box('zz', page: 'p9'), role: AiCodeRole.reader, label: 'O').code;
      expect(w.service.aliases!.save('Nowhere', other), AiAliasSave.saved);
      final host = _FlakyHost(w.nb, failures: 0);
      w.service.boxSettingsHost = host;
      expect(await w.service.sweepAliases(), isTrue);
      final first = host.asked;
      expect(first, 1);
      expect(await w.service.sweepAliases(), isTrue);
      expect(host.asked, first, reason: 'the second sweep did not read the pages again');
      w.service.requestAliasSweep(fresh: true);
      await realIoUntil(() => host.asked > first, 'a sweep after a change to look again');
      expect(w.aliasNames(), {'Nowhere'});
    });

    // Three versions of the box's page: before its code, with the code live and
    // with it revoked (as another device's sync would bring them). The page is
    // closed and its file is the version before the code, so the code is on no
    // page here; the alias is 'Gone'.
    Future<({File file, String bare, String live, String revoked, String id})> bareSetup() async {
      final bare = w.pageText(w.p1);
      final token = await w.issueWithAlias('Gone');
      final id = parseAiToken(token)!.id;
      final live = w.pageText(w.p1);
      await tombstone(id);
      final revoked = w.pageText(w.p1);
      final file = File('${w.binderPath}/${w.p1}.canvas');
      file.writeAsStringSync(bare);
      await w.nb.open(w.p2);
      await w.nb.flush();
      await w.settleSweeps();
      return (file: file, bare: bare, live: live, revoked: revoked, id: id);
    }

    test('a sweep that read a code as on no page before a change to the documents does not cache it', () async {
      w = await AliasWorld.boot();
      final s = await bareSetup();
      final host = _HoldHost(w.nb);
      w.service.boxSettingsHost = host;
      w.service.requestAliasSweep(); // reads the page: the code is not on it
      await realIoUntil(() => host.held, 'the sweep to hold inside its page read');
      s.file.writeAsStringSync(s.revoked); // the other device's revoke lands
      w.service.requestAliasSweep(fresh: true); // and the change is told, as filesChanged does
      host.release();
      await realIoUntil(() => w.service.aliasSweepRuns >= 2, 'the sweep the change asked for');
      await w.settleSweeps();
      expect(w.aliasNames(), isEmpty, reason: 'the first sweep must not have cached the code as on no page');
    });

    test('a change to the documents reopens a code cached as on no page', () async {
      w = await AliasWorld.boot();
      final s = await bareSetup();
      final host = _FlakyHost(w.nb, failures: 0);
      w.service.boxSettingsHost = host;
      expect(await w.service.sweepAliases(), isTrue);
      expect(await w.service.sweepAliases(), isTrue);
      expect(host.asked, 1, reason: 'cached as on no page after the first sweep');
      expect(w.aliasNames(), {'Gone'});
      s.file.writeAsStringSync(s.revoked); // the sync brings the revoke
      await w.nb.filesChanged([s.file.path]);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias of the synced revoke to go');
    });

    // These take the file in through checkFile, not filesChanged, which asks
    // for a sweep itself: the landing must.
    test('a closed page taking in a synced file with the revoke removes the alias', () async {
      w = await AliasWorld.boot();
      final s = await bareSetup();
      s.file.writeAsStringSync(s.live);
      await w.nb.checkFile(s.file.path);
      await w.settleSweeps();
      expect(w.aliasNames(), {'Gone'});
      s.file.writeAsStringSync(s.revoked);
      await w.nb.checkFile(s.file.path);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go after the closed page took the file in');
    });

    test('the open page taking in a synced file with the revoke removes the alias', () async {
      w = await AliasWorld.boot();
      final s = await bareSetup();
      s.file.writeAsStringSync(s.live);
      await w.nb.open(w.p1);
      await w.settleSweeps();
      expect(w.aliasNames(), {'Gone'});
      s.file.writeAsStringSync(s.revoked);
      await w.nb.checkFile(s.file.path);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go after the open page took the file in');
    });

    test('a page shown from its conflict copy taking in its original with the revoke removes the alias', () async {
      w = await AliasWorld.boot();
      final s = await bareSetup();
      final copy = File('${w.binderPath}/${w.p1}-NOTED-MCP-0123456789abcdef.canvas');
      await userDelete(s.file);
      copy.writeAsStringSync(s.live);
      await w.nb.filesChanged([s.file.path, copy.path]);
      await w.nb.open(w.p1);
      String norm(String? p) => p!.replaceAll(r'\', '/');
      expect(norm(w.nb.pageFileForTest(w.p1)), norm(copy.path));
      await w.settleSweeps();
      expect(w.aliasNames(), {'Gone'});
      s.file.writeAsStringSync(s.revoked);
      await w.nb.checkFile(s.file.path);
      expect(norm(w.nb.pageFileForTest(w.p1)), norm(s.file.path), reason: 'the copy was merged into its original');
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go after the original was merged in');
    });

    // A revoke whose save is held before it is published: the screen has the
    // tombstone, the file does not.
    Future<
      ({
        String id,
        Completer<void> gate,
        List<GatedPageStore> stores,
        Future<bool> commit,
      })
    >
    heldRevoke() async {
      final stores = <GatedPageStore>[];
      w = await AliasWorld.boot(
        pages: (d) {
          final s = GatedPageStore(d);
          stores.add(s);
          return s;
        },
      );
      final id = parseAiToken(await w.issueWithAlias('Mine'))!.id;
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete(); // a failed expectation must not leave the save held
      });
      for (final s in stores) {
        s.gate = gate;
      }
      final commit = w.nb.aiCommitBoxSettings(w.box, (cur) => boxSettingsRevoke(cur, [id]));
      await realIoUntil(() => stores.any((s) => s.held > 0), 'the revoke\'s save to be held');
      return (id: id, gate: gate, stores: stores, commit: commit);
    }

    test('a revoke not saved yet is not a revoke: the sweep leaves the alias, and a save that fails keeps it', () async {
      final h = await heldRevoke();
      expect(await w.service.aliasCodeState(h.id), AiAliasCodeState.live, reason: 'the screen has the tombstone, the file does not');
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Mine'});
      for (final s in h.stores) {
        s.failWrites = true;
      }
      h.gate.complete();
      expect(await h.commit, isFalse);
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Mine'}, reason: 'the page on disk still allows the code');
      for (final s in h.stores) {
        s.failWrites = false;
      }
    });

    test('the same revoke once its save has landed: the sweep removes the alias', () async {
      final h = await heldRevoke();
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Mine'});
      h.gate.complete();
      expect(await h.commit, isTrue);
      expect(await w.service.aliasCodeState(h.id), AiAliasCodeState.revoked);
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), isEmpty);
    });

    test('idle folder checks do not read the pages again', () async {
      w = await AliasWorld.boot();
      w.nb.aliasFolderFallback = const Duration(days: 1);
      final other = AiAccessStore(File('${w.data.path}/other.json')).issue(target: const AiCodeTarget.box('zz', page: 'p9'), role: AiCodeRole.reader, label: 'O').code;
      expect(w.service.aliases!.save('Nowhere', other), AiAliasSave.saved);
      final host = _FlakyHost(w.nb, failures: 0);
      w.service.boxSettingsHost = host;
      await w.nb.checkFolders(); // the first check asks for one sweep
      await w.settleSweeps();
      final asked = host.asked;
      expect(asked, greaterThan(0));
      final runs = w.service.aliasSweepRuns;
      for (var i = 0; i < 3; i++) {
        await w.nb.checkFolders();
        await w.settleSweeps();
      }
      expect(w.service.aliasSweepRuns, runs, reason: 'a check that found nothing asks for no sweep');
      expect(host.asked, asked);
      expect(w.aliasNames(), {'Nowhere'});
    });

    test('a request while a sweep runs makes exactly one more after it, never one beside it', () async {
      w = await AliasWorld.boot();
      final s = await bareSetup();
      final host = _HoldHost(w.nb);
      w.service.boxSettingsHost = host;
      final runs = w.service.aliasSweepRuns;
      w.service.requestAliasSweep();
      await realIoUntil(() => host.held, 'the sweep to hold inside its page read');
      w.service.requestAliasSweep();
      w.service.requestAliasSweep(fresh: true);
      expect(w.service.aliasSweepPending, isFalse, reason: 'no second sweep is scheduled beside the running one');
      s.file.writeAsStringSync(s.revoked);
      host.release();
      await w.settleSweeps();
      expect(w.service.aliasSweepRuns, runs + 2, reason: 'the first, and one more for the two requests');
      expect(w.aliasNames(), isEmpty);
    });

    test('a page file adopted as the page\'s file, with the revoke in it, removes the alias', () async {
      w = await AliasWorld.boot();
      final s = await bareSetup();
      s.file.writeAsStringSync(s.live);
      await w.nb.checkFile(s.file.path);
      await w.settleSweeps();
      expect(w.aliasNames(), {'Gone'});
      // The same page in a file that was never listed, with the revoke in it.
      final other = File('${w.binderPath}/moved-page.canvas')..writeAsStringSync(s.revoked);
      await w.nb.adoptUnlistedPageFile(other.path, w.p1);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias to go after the file was adopted');
    });

    test('a sweep that cannot finish is tried again', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Gone');
      await tombstone(parseAiToken(token)!.id);
      final file = File('${w.aliasDir.path}/$aiAliasFileName');
      final good = file.readAsStringSync();
      file.writeAsStringSync('{"format":99,"aliases":{}}'); // not readable for now
      w.service.requestAliasSweep();
      await realIoUntil(() => w.service.aliasSweepRuns >= 3, 'the sweep to be tried again');
      expect(file.readAsStringSync(), contains('"format":99'), reason: 'nothing removed from what it could not read');
      file.writeAsStringSync(good);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the retry to remove the alias');
    });
  });

  group('the steward', () {
    test('Replace retires the old code and its aliases', () async {
      w = await AliasWorld.boot();
      final a = await w.stewardCode('A');
      expect(w.service.aliases!.save('Steward', a), AiAliasSave.saved);
      await w.nb.replaceBinderSteward(w.binderPath, parseAiToken(a)!.id, 'B');
      expect(w.aliasNames(), isEmpty);
    });

    test('Revoke removes the aliases of the code', () async {
      w = await AliasWorld.boot();
      final a = await w.stewardCode('A');
      expect(w.service.aliases!.save('Steward', a), AiAliasSave.saved);
      await w.nb.revokeBinderSteward(w.binderPath, parseAiToken(a)!.id);
      expect(w.aliasNames(), isEmpty);
    });
  });

  group('a steward revoke in the binder file that is not saved yet', () {
    Future<
      ({
        String id,
        Completer<void> gate,
        BinderGate control,
        Future<Object?> revoke,
      })
    >
    heldBinderRevoke() async {
      final control = BinderGate();
      w = await AliasWorld.boot(
        binders: (d) => GatedBinderStore(d, control),
      );
      final a = await w.stewardCode('A');
      expect(w.service.aliases!.save('Steward', a), AiAliasSave.saved);
      final id = parseAiToken(a)!.id;
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete(); // a failed expectation must not leave the save held
      });
      control.gate = gate;
      // The error, if any, as the value: the test looks at it after the gate.
      final revoke = w.nb.revokeBinderSteward(w.binderPath, id).then<Object?>((_) => null, onError: (Object e) => e);
      await realIoUntil(() => control.held > 0, 'the binder file\'s save to be held');
      return (id: id, gate: gate, control: control, revoke: revoke);
    }

    test('is no revoke: the sweep leaves the alias, and a save that fails keeps it', () async {
      final h = await heldBinderRevoke();
      expect(await w.service.aliasCodeState(h.id), AiAliasCodeState.live, reason: 'pending in memory, not in the file');
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Steward'});
      h.control.fail = true;
      h.gate.complete();
      expect(await h.revoke, isA<NotebookException>());
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Steward'}, reason: 'the binder file still allows the code');
      expect(await w.service.aliasCodeState(h.id), AiAliasCodeState.live);
    });

    test('of a steward box on the open page is no revoke either, until its save lands', () async {
      final stores = <GatedPageStore>[];
      w = await AliasWorld.boot(
        pages: (d) {
          final s = GatedPageStore(d);
          stores.add(s);
          return s;
        },
      );
      await w.nb.insertSteward(); // the binder file has no steward: the box is where the code is
      final c = w.nb.current!;
      final boxId = c.page.nodes.whereType<BoxRecord>().firstWhere((n) => n.typeId == stewardBoxTypeId).id;
      final token = newAiToken();
      final entry = StewardCode.entry(
        id: token.id,
        label: 'S',
        hash: token.hash,
        created: DateTime.now(),
        binder: w.nb.binders.first.binder!.id,
        box: boxId,
      );
      expect(c.commitBoxSettings(boxId, boxSettingsAddCode(c.boxSettingsOf(boxId), entry)), isNotNull);
      await w.nb.flush();
      expect(w.service.aliases!.save('Legacy', token.token), AiAliasSave.saved);
      expect(await w.service.aliasCodeState(token.id), AiAliasCodeState.live, reason: 'found in the steward box');
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete(); // a failed expectation must not leave the save held
      });
      for (final s in stores) {
        s.gate = gate;
      }
      expect(c.commitBoxSettings(boxId, boxSettingsRevoke(c.boxSettingsOf(boxId), [token.id])), isNotNull);
      final saved = w.nb.flush();
      await realIoUntil(() => stores.any((s) => s.held > 0), 'the page save to be held');
      expect(await w.service.aliasCodeState(token.id), AiAliasCodeState.live, reason: 'the box on the screen has the tombstone, the file does not');
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Legacy'});
      for (final s in stores) {
        s.failWrites = true;
      }
      gate.complete();
      await saved;
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Legacy'}, reason: 'the page on disk still allows the code');
      for (final s in stores) {
        s.failWrites = false;
      }
    });

    test('is a revoke once its save has landed: the alias goes', () async {
      final h = await heldBinderRevoke();
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), {'Steward'});
      h.gate.complete();
      expect(await h.revoke, isNull);
      expect(await w.service.aliasCodeState(h.id), AiAliasCodeState.revoked);
      expect(await w.service.sweepAliases(), isTrue);
      expect(w.aliasNames(), isEmpty);
    });
  });

  group('restart', () {
    test('a saved alias works after the app and the server start again; a revoked one is refused', () async {
      w = await AliasWorld.boot();
      final token = await w.issueWithAlias('Mine');
      final id = parseAiToken(token)!.id;
      Future<AiLinkResponse> write(String code) => w.nb.handleAiLink(
        AiLinkWriteBox(
          code: code,
          session: 's',
          app: 'Chat',
          box: w.box,
          mode: AiLinkMode.append,
          content: 'hi',
        ),
      );
      await w.restart();
      // The server is a new reader over the same folder.
      expect(await AliasReader(w.aliasDir).resolve('Mine'), token);
      final first = await write(token);
      expect(
        first,
        isA<AiLinkWritten>(),
        reason: first is AiLinkError ? first.message : '$first',
      );
      await w.service.revoke(id);
      await w.restart();
      expect(await AliasReader(w.aliasDir).resolve('Mine'), isNull);
      final refused = await write(token);
      expect(refused, isA<AiLinkError>());
      expect((refused as AiLinkError).code, AiLinkCode.badCode);
    });
  });
}

// A host that fails the first [failures] questions about a code's state, as a
// page that can't be read for now, and counts what it was asked.
class _FlakyHost implements AiBoxSettingsHost {
  _FlakyHost(this.inner, {required this.failures});

  final AiBoxSettingsHost inner;
  int failures;
  int asked = 0;

  @override
  Future<AiAliasCodeState> aiCodeState(String codeId) async {
    asked++;
    if (failures > 0) {
      failures--;
      throw const FileSystemException('cannot be read for now');
    }
    return inner.aiCodeState(codeId);
  }

  @override
  ({String page, Object? settings})? aiOpenBoxSettings(String boxId) => inner.aiOpenBoxSettings(boxId);

  @override
  String? aiOpenBoxWithCode(String codeId) => inner.aiOpenBoxWithCode(codeId);

  @override
  Future<bool> aiCommitBoxSettings(String boxId, Object? Function(Object? current) change) => inner.aiCommitBoxSettings(boxId, change);

  @override
  Future<BoxSettingsSave> aiChangeBoxSettings(
    String boxId,
    Object? Function(Object? current) change, {
    required bool withdrawal,
    void Function()? inForce,
  }) => inner.aiChangeBoxSettings(boxId, change, withdrawal: withdrawal, inForce: inForce);

  @override
  Object? aiSettledBoxSettings(String boxId) => inner.aiSettledBoxSettings(boxId);

  @override
  bool aiBoxSettingsLate(String boxId) => inner.aiBoxSettingsLate(boxId);

  @override
  ({Object? settings})? aiUnsavedBoxFile(String boxId) => inner.aiUnsavedBoxFile(boxId);

  @override
  bool aiBoxIssuing(String boxId) => inner.aiBoxIssuing(boxId);
}

// A store whose removal by code id fails [failures] times, as one that can't be
// written for now.
class FlakyRemoveStore extends AiAliasStore {
  FlakyRemoveStore(super.dir);

  int failures = 0;

  @override
  AiAliasRemoved removeByCodeIds(Set<String> codeIds) {
    if (failures > 0) {
      failures--;
      return (status: AiAliasSave.failed, names: const <String>[]);
    }
    return super.removeByCodeIds(codeIds);
  }
}

// A host that holds the answer about a code's state after reading it, while
// [held] is set: the sweep stands inside its page read until [release].
class _HoldHost implements AiBoxSettingsHost {
  _HoldHost(this.inner);

  final AiBoxSettingsHost inner;
  bool held = false;
  bool _hold = true;
  final Completer<void> _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<AiAliasCodeState> aiCodeState(String codeId) async {
    final state = await inner.aiCodeState(codeId);
    if (_hold) {
      _hold = false; // only the first question is held
      held = true;
      await _gate.future;
    }
    return state;
  }

  @override
  ({String page, Object? settings})? aiOpenBoxSettings(String boxId) => inner.aiOpenBoxSettings(boxId);

  @override
  String? aiOpenBoxWithCode(String codeId) => inner.aiOpenBoxWithCode(codeId);

  @override
  Future<bool> aiCommitBoxSettings(String boxId, Object? Function(Object? current) change) => inner.aiCommitBoxSettings(boxId, change);

  @override
  Future<BoxSettingsSave> aiChangeBoxSettings(
    String boxId,
    Object? Function(Object? current) change, {
    required bool withdrawal,
    void Function()? inForce,
  }) => inner.aiChangeBoxSettings(boxId, change, withdrawal: withdrawal, inForce: inForce);

  @override
  Object? aiSettledBoxSettings(String boxId) => inner.aiSettledBoxSettings(boxId);

  @override
  bool aiBoxSettingsLate(String boxId) => inner.aiBoxSettingsLate(boxId);

  @override
  ({Object? settings})? aiUnsavedBoxFile(String boxId) => inner.aiUnsavedBoxFile(boxId);

  @override
  bool aiBoxIssuing(String boxId) => inner.aiBoxIssuing(boxId);
}
