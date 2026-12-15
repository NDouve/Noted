// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/alias_world.dart';
import 'support/real_io.dart';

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
      await w.nb.open(w.p2); // the box's page is closed
      await w.nb.flush();
      file.writeAsStringSync(live); // as it was before the other device revoked
      expect(w.aliasNames(), {'Gone'});
      file.writeAsStringSync(revoked); // the sync brings the revoke
      await w.nb.filesChanged([file.path]);
      await realIoUntil(() => w.aliasNames().isEmpty, 'the alias of the synced revoke to go');
    });

    test('a sync that brings no revoke leaves the alias, and a merge of a remote page is looked at too', () async {
      w = await AliasWorld.boot();
      await w.issueWithAlias('Stays');
      final file = File('${w.binderPath}/${w.p1}.canvas');
      await w.nb.open(w.p2);
      await w.nb.flush();
      await w.nb.filesChanged([file.path]);
      await realIoUntil(() => w.service.aliasSweepRuns > 0, 'a sweep to run');
      expect(w.aliasNames(), {'Stays'}, reason: 'live, expired or not found is never removed');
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
