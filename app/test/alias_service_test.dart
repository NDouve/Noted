// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';

// What the service does with the aliases of codes (0272): removal by code id
// after a revoke, the sweep, the prune, and the offer the code dialog uses.
// The store is a scratch folder beside the data folder.

void main() {
  late Directory data;
  late AiAccessService service;
  var n = 0;

  setUp(() {
    data = Directory.systemTemp.createTempSync('noted_alias_service');
    service = AiAccessService(
      dataFolder: data,
      aliasFolder: aliasFolderOf(data),
    );
  });

  tearDown(() {
    service.dispose();
    data.deleteSync(recursive: true);
  });

  ({String code, String id}) issue() {
    final i = service.store.issue(
      target: AiCodeTarget.box('b${n++}', page: 'p1'),
      role: AiCodeRole.reader,
      label: 'L',
    );
    return (code: i.code, id: i.record.id);
  }

  test(
    'revoking a code removes its aliases by code id and leaves the others',
    () async {
      final a = issue();
      final b = issue();
      expect(service.aliases!.save('A1', a.code), AiAliasSave.saved);
      expect(service.aliases!.save('A2', a.code), AiAliasSave.saved);
      expect(service.aliases!.save('B', b.code), AiAliasSave.saved);
      await service.revoke(a.id);
      expect(service.aliases!.read().aliases.map((e) => e.name), ['B']);
      expect(service.aliasNames(b.id), ['B']);
    },
  );

  test('a code that is not found keeps its alias through the sweep; a revoked one loses it', () async {
    final lost = issue();
    expect(service.aliases!.save('Lost', lost.code), AiAliasSave.saved);
    // A code the store has never heard of (another computer, or a page not
    // reachable): not found, so never removed for that.
    final stranger = AiAccessStore(File('${data.path}/other-computer.json'))
        .issue(
          target: const AiCodeTarget.box('zz', page: 'p9'),
          role: AiCodeRole.reader,
          label: 'S',
        )
        .code;
    expect(service.aliases!.save('Stranger', stranger), AiAliasSave.saved);
    final gone = issue();
    expect(service.aliases!.save('Gone', gone.code), AiAliasSave.saved);
    service.store.revoke(gone.id);
    await service.sweepAliases();
    expect(service.aliases!.read().aliases.map((e) => e.name).toSet(), {
      'Lost',
      'Stranger',
    });
  });

  test('a revoked record an alias still names is not pruned', () {
    final a = issue();
    service.aliases!.save('A', a.code);
    service.store.revoke(a.id);
    expect(service.pruneRevokedCodes(), 0);
    expect(service.store.codes().map((c) => c.id), [a.id]);
    service.removeAliasesOf([a.id]);
    expect(service.pruneRevokedCodes(), 1);
  });

  test(
    'the offer saves a free name, and a name of a revoked code silently',
    () async {
      final a = issue();
      final b = issue();
      final c = issue();
      final offer = service.aliasOffer(a.code)!;
      expect(await offer.check('N'), isNull);
      expect((await offer.save('N', null)).ok, isTrue);
      expect(service.aliases!.read().named('N')!.code, a.code);
      service.store.revoke(a.id);
      final held = await service.aliasOffer(b.code)!.check('N');
      expect(held!.revoked, isTrue);
      expect((await service.aliasOffer(b.code)!.save('N', held)).ok, isTrue);
      expect(service.aliases!.read().named('N')!.code, b.code);
      // Another code now holds it, live: seen as free it can't be taken.
      final late = await service.aliasOffer(c.code)!.save('N', null);
      expect(late.ok, isFalse);
      expect(
        service.aliases!.read().named('N')!.code,
        b.code,
        reason: 'untouched',
      );
      // Replace? was confirmed against what was seen: it saves.
      final seen = await service.aliasOffer(c.code)!.check('N');
      expect(seen!.revoked, isFalse);
      expect((await service.aliasOffer(c.code)!.save('N', seen)).ok, isTrue);
      expect(service.aliases!.read().named('N')!.code, c.code);
    },
  );

  test("a name of the kind Noted makes for its own Readers can't be taken", () async {
    final offer = service.aliasOffer(issue().code)!;
    final own = localReaderAlias(newId());
    for (final name in [own, '  $own ']) {
      expect((await offer.save(name, null)).message, aliasReservedText);
    }
    expect(service.aliases!.read().aliases, isEmpty);
    expect((await offer.save('Local reader', null)).ok, isTrue);
  });

  test('a store that cannot be read prunes nothing: it may name any revoked record', () {
    final a = issue();
    service.store.revoke(a.id);
    final dir = aliasFolderOf(data)..createSync(recursive: true);
    File('${dir.path}/$aiAliasFileName').writeAsStringSync('{"format":99,"aliases":{}}');
    expect(service.pruneRevokedCodes(), 0);
    expect(service.store.codes().map((c) => c.id), [a.id]);
    File('${dir.path}/$aiAliasFileName').deleteSync();
    expect(service.pruneRevokedCodes(), 1, reason: 'a missing store names nothing');
  });

  test('with no folder for aliases the offer says names cannot be saved here', () {
    final bare = AiAccessService(dataFolder: data);
    addTearDown(bare.dispose);
    final a = bare.store.issue(target: const AiCodeTarget.box('b1', page: 'p1'), role: AiCodeRole.writer, label: 'W');
    final offer = bare.aliasOffer(a.code);
    expect(offer, isNotNull);
    expect(offer!.unavailableText, aliasesUnavailableText);
    expect(bare.aliasOffer('not a code'), isNull);
  });

  test('a read that fails for now keeps the last list and is tried again the next time', () {
    final held = HeldReadAliasStore(aliasFolderOf(data));
    final other = AiAccessService(dataFolder: data, aliasStore: held);
    addTearDown(other.dispose);
    final a = other.store.issue(target: const AiCodeTarget.box('b1', page: 'p1'), role: AiCodeRole.writer, label: 'W');
    held.save('One', a.code);
    other.changed();
    expect(other.aliasNames(a.record.id), ['One']);
    held.save('Two', a.code);
    held.held = true;
    other.changed(); // a change, and the file can't be read just now
    expect(other.aliasNames(a.record.id), ['One'], reason: 'not an empty list');
    held.held = false;
    expect(other.aliasNames(a.record.id).toSet(), {'One', 'Two'}, reason: 'read again once it can be');
  });

  test('with no alias folder nothing is pruned: a revoked record may still be named by an alias', () {
    final bare = AiAccessService(dataFolder: data);
    addTearDown(bare.dispose);
    final a = bare.store.issue(target: const AiCodeTarget.box('b1', page: 'p1'), role: AiCodeRole.writer, label: 'W');
    bare.store.revoke(a.record.id);
    expect(bare.aliases, isNull);
    expect(bare.pruneRevokedCodes(), 0);
    expect(bare.store.codes().map((c) => c.id), [a.record.id]);
  });

  test('the notice of the service is on its offer', () {
    final noted = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data), aliasNotice: 'Elsewhere.');
    addTearDown(noted.dispose);
    final a = noted.store.issue(target: const AiCodeTarget.box('b1', page: 'p1'), role: AiCodeRole.writer, label: 'W');
    expect(noted.aliasOffer(a.code)!.notice, 'Elsewhere.');
    expect(service.aliasOffer(issue().code)!.notice, isNull);
  });

  test('the names of a code are read once after each change, not on every build', () {
    final a = issue();
    service.aliases!.save('One', a.code);
    service.changed();
    expect(service.aliasNames(a.id), ['One']);
    service.aliases!.save('Two', a.code); // a change that told nobody
    expect(service.aliasNames(a.id), ['One'], reason: 'the same read as before');
    service.changed();
    expect(service.aliasNames(a.id).toSet(), {'One', 'Two'});
  });

  test('without an alias store the offer is the unavailable one and there is nothing to remove', () {
    final other = AiAccessService(
      dataFolder: Directory.systemTemp.createTempSync('noted_alias_none'),
    );
    addTearDown(() {
      other.dispose();
      other.store.file.parent.deleteSync(recursive: true);
    });
    expect(other.aliases, isNull);
    expect(other.aliasOffer(issue().code)?.unavailableText, aliasesUnavailableText);
    expect(other.removeAliasesOf(['x']), isEmpty);
  });
}
