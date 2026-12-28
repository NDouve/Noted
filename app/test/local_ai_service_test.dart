// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/local_ai_service.dart';
import 'package:noted/src/notebook.dart' show BinderSection;
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError;

import 'support/local_ai_world.dart';

const _read = LocalChoice(permission: LocalGrantPermission.read);
const _nothing = LocalChoice(permission: null);

LocalChoice _bound(String? phrase, [LocalGrantFallback fallback = LocalGrantFallback.nothing]) =>
    LocalChoice(permission: LocalGrantPermission.read, fallback: fallback, phrase: phrase);

void main() {
  late LocalAiWorld w;

  setUp(() async {
    w = await LocalAiWorld.boot();
    await w.ai.refresh();
  });
  tearDown(() => w.close());

  test('looking at the setup makes no file and no code, and every binder starts at nothing', () {
    expect(w.ai.problemText, isNull);
    expect(w.ai.rows.map((r) => r.nowText).toSet(), {'Allowed now: nothing'});
    expect(w.row(w.first).state, LocalBinderState.ready);
    expect(w.file.existsSync(), isFalse);
    expect(w.liveReaders, isEmpty);
  });

  test('Read makes a saved, approved Reader for the binder first and publishes last', () async {
    Set<String>? atPublish;
    w.onStep = (step) {
      if (step == 'lock') atPublish = w.readerNames;
    };
    expect(await w.ai.save({w.first: _read}), isNull);
    final g = w.onDisk.single;
    expect(atPublish, {g.readerAlias});
    expect(w.liveReaders, {g.readerAlias});
    final id = w.access.aliases!.read().named(g.readerAlias)!.codeId!;
    final c = w.access.store.read().code(id)!;
    expect((c.role, c.isApproved, c.target.id), (AiCodeRole.reader, true, w.row(w.first).binderId));
    expect(g.identity, w.row(w.first).identity);
    expect(w.row(w.first).nowText, 'Allowed now: read');
    expect(w.row(w.second).nowText, 'Allowed now: nothing');
  });

  test('a failure at each step of an addition allows nothing, leaves no code, and says so', () async {
    final steps = <String, (void Function(), void Function())>{
      'issue': (() => w.access.failIssue = true, () => w.access.failIssue = false),
      'save the name': (() => w.access.names.fail = true, () => w.access.names.fail = false),
      'approve': (
        () =>
            w.access.onIssued = (id) =>
                w.access.store.update((d) => d.put(d.code(id)!.copyWith(revoked: DateTime.now()))),
        () => w.access.onIssued = null,
      ),
      'publish': (() => w.mayRestrict = false, () => w.mayRestrict = true),
      'stop in the publication': (
        () => w.onStep = (s) => s == 'written' ? throw StateError('stopped') : null,
        () => w.onStep = null,
      ),
    };
    for (final MapEntry(key: step, value: (fail, mend)) in steps.entries) {
      fail();
      expect(await w.ai.save({w.first: _read}), isNotNull, reason: step);
      mend();
      expect(w.onDisk, isEmpty, reason: step);
      expect(w.liveReaders, isEmpty, reason: step);
      expect(w.readerNames, isEmpty, reason: step);
      expect(w.row(w.first).nowText, 'Allowed now: nothing', reason: step);
      expect(w.ai.busy, isFalse);
    }
    expect(await w.ai.save({w.first: _read}), isNull);
  });

  test('Nothing publishes first and revokes the Reader after', () async {
    await w.allow([w.first]);
    List<LocalGrant>? atRevoke;
    w.access.onRevoke = () => atRevoke = w.onDisk;
    expect(await w.ai.save({w.first: _nothing}), isNull);
    expect(atRevoke, isEmpty);
    expect(w.liveReaders, isEmpty);
    expect(w.readerNames, isEmpty);
  });

  test(
    'a removal that is not published keeps the Reader; one whose Reader stays revokes it at the next save',
    () async {
      await w.allow([w.first]);
      w.mayRestrict = false;
      expect(await w.ai.save({w.first: _nothing}), contains('the old list stays'));
      expect(w.onDisk, hasLength(1));
      expect(w.liveReaders, hasLength(1));
      expect(w.row(w.first).nowText, 'Allowed now: read');

      w.mayRestrict = true;
      w.access.failRevoke = true;
      expect(await w.ai.save({w.first: _nothing}), contains("couldn't be revoked"));
      expect(w.onDisk, isEmpty);
      expect(w.liveReaders, hasLength(1));
      w.access.failRevoke = false;
      expect(await w.ai.save({}), isNull);
      expect(w.liveReaders, isEmpty);
    },
  );

  test('a removal holds when the addition saved with it fails, and the message says so', () async {
    await w.allow([w.first]);
    w.access.failIssue = true;
    expect(await w.ai.save({w.first: _nothing, w.second: _read}), contains('Your other changes were saved'));
    expect(w.onDisk, isEmpty);
    expect(w.liveReaders, isEmpty);
  });

  test('a save that changes nothing writes nothing and keeps the Reader', () async {
    await w.allow([w.first]);
    final (text, readers) = (w.file.readAsStringSync(), w.liveReaders);
    expect(await w.ai.save({w.first: _read}), isNull);
    expect(w.file.readAsStringSync(), text);
    expect(w.liveReaders, readers);
  });

  test('a Reader that was revoked or has expired is replaced at the next save', () async {
    for (final spoil in <AiCode Function(AiCode)>[
      (c) => c.copyWith(revoked: DateTime.now()),
      (c) => c.withExpires(DateTime.utc(2020)),
    ]) {
      await w.allow([w.first]);
      final old = w.onDisk.single.readerAlias;
      final id = w.access.aliases!.read().named(old)!.codeId!;
      w.access.store.update((d) => d.put(spoil(d.code(id)!)));
      await w.ai.refresh();
      expect(w.row(w.first).nowText, 'Allowed now: nothing');
      expect(w.row(w.first).problemText, contains('Save makes a new one'));
      expect(await w.ai.save({}), isNull);
      expect(w.onDisk.single.readerAlias, isNot(old));
      expect(w.readerNames, {w.onDisk.single.readerAlias});
      expect(w.row(w.first).nowText, 'Allowed now: read');
    }
  });

  test('Readers of Noted\'s own that no grant names go at the next save; the user\'s own codes stay', () async {
    final target = AiCodeTarget.binder(w.row(w.first).binderId!);
    final mine = await w.access.issue(target, role: AiCodeRole.reader, label: 'Mine');
    w.access.names.save('Mine', mine);
    final lone = localReaderAlias(newId()), named = localReaderAlias(newId());
    await w.access.issue(target, role: AiCodeRole.reader, label: lone);
    w.access.names.save(named, await w.access.issue(target, role: AiCodeRole.reader, label: 'x'));
    expect(await w.ai.save({w.second: _read}), isNull);
    expect(w.liveReaders, {w.onDisk.single.readerAlias});
    expect(w.readerNames, {w.onDisk.single.readerAlias});
    expect(w.access.names.read().named('Mine'), isNotNull);
    expect(w.access.store.read().code(parseAiToken(mine)!.id)!.isRevoked, isFalse);
  });

  test('a phrase is kept only as a salted hash of its key, once per phrase, and trimmed', () async {
    expect(await w.ai.save({w.first: _bound('  quiet harbour 41 '), w.second: _bound('quiet harbour 41')}), isNull);
    expect(w.derived, 1);
    final set = w.grants.read().grants!;
    expect(w.file.readAsStringSync(), isNot(contains('harbour')));
    final key = deriveProjectKey('quiet harbour 41', set.salt, iterations: 1);
    for (final g in set.grants) {
      expect(g.binding!.hash, projectKeyHash(key, g.binding!.salt));
    }
    expect(set.grants[0].binding!.hash, isNot(set.grants[1].binding!.hash));
    expect(w.row(w.first).nowText, 'Allowed now: read. Without the project phrase: nothing, not even Open pages');
  });

  test('the fallback changes without the phrase being typed again; the phrase goes when it is not asked for', () async {
    await w.allow([w.first], fallback: LocalGrantFallback.nothing, phrase: 'p1');
    final hash = w.onDisk.single.binding!.hash;
    expect(await w.ai.save({w.first: _bound(null, LocalGrantFallback.readOnly)}), isNull);
    expect((w.onDisk.single.binding!.hash, w.onDisk.single.binding!.fallback), (hash, LocalGrantFallback.readOnly));
    expect(w.row(w.first).nowText, 'Allowed now: read. Without the project phrase: read only');
    expect(await w.ai.save({w.first: _read}), isNull);
    expect(w.onDisk.single.binding, isNull);
  });

  test('no phrase, or a blank one, is refused before anything is made', () async {
    for (final phrase in [null, '', '   ']) {
      expect(await w.ai.save({w.first: _bound(phrase)}), 'Type the project phrase for Work.');
    }
    expect(w.file.existsSync(), isFalse);
    expect(w.liveReaders, isEmpty);
  });

  test('a list another window changed is not overwritten, and nothing is made', () async {
    await w.allow([w.first]);
    final other = w.service();
    addTearDown(other.dispose);
    await other.refresh();
    expect(await other.save({w.first: _nothing}), isNull);
    expect(await w.ai.save({w.second: _read}), contains('changed meanwhile'));
    expect(w.onDisk, isEmpty);
    expect(w.liveReaders, isEmpty);
    // The rows were read again, so the next save goes through.
    expect(await w.ai.save({w.second: _read}), isNull);
  });

  test('a folder on a drive without folder ids is refused, with the reason', () async {
    debugFileIdError = 1;
    addTearDown(() => debugFileIdError = null);
    await w.ai.refresh();
    expect(w.row(w.first).state, LocalBinderState.noIdentity);
    expect(await w.ai.save({w.first: _read}), contains("can't tell Noted whether the folder is still the same one"));
    expect(w.file.existsSync(), isFalse);
    expect(w.liveReaders, isEmpty);
  });

  test('a replaced folder gives nothing until it is allowed again; its phrase stays asked for', () async {
    await w.allow([w.first], fallback: LocalGrantFallback.nothing, phrase: 'p1');
    final old = w.onDisk.single;
    final sections = w.world.nb.binders;
    Directory(w.first).renameSync('${w.first}-away');
    Directory(w.first).createSync();
    File('${w.first}-away/$binderFileName').copySync('${w.first}/$binderFileName');
    final ai = w.ai = w.service(binders: () => sections);
    await ai.refresh();
    expect(w.row(w.first).moved, isTrue);
    expect(w.row(w.first).nowText, startsWith('Allowed now: nothing. Without the project phrase: nothing'));
    expect(await ai.save({w.second: _read}), isNull);
    expect(w.onDisk.first, old);

    expect(
      await ai.save({
        w.first: const LocalChoice(
          permission: LocalGrantPermission.read,
          fallback: LocalGrantFallback.nothing,
          again: true,
        ),
      }),
      isNull,
    );
    final now = w.onDisk.first;
    expect((now.identity, now.binding, now.readerAlias), (w.row(w.first).identity, old.binding, old.readerAlias));
    expect(now.identity, isNot(old.identity));
    expect(w.row(w.first).moved, isFalse);
  });

  test("an unavailable folder can't be allowed; what it had is kept, or taken away", () async {
    await w.allow([w.first]);
    final sections = w.world.nb.binders;
    final ai = w.ai = w.service(binders: () => sections);
    for (final p in [w.first, w.second]) {
      Directory(p).renameSync('$p-away');
    }
    await ai.refresh();
    expect(w.row(w.second).state, LocalBinderState.unavailable);
    expect(w.row(w.first).nowText, 'Allowed now: nothing');
    expect(await ai.save({w.second: _read}), "Home: This folder can't be read now.");
    final kept = w.onDisk;
    expect(await ai.save({}), isNull);
    expect(w.onDisk, kept);
    expect(await ai.save({w.first: _nothing}), isNull);
    expect(w.onDisk, isEmpty);
    expect(w.liveReaders, isEmpty);
    for (final p in [w.first, w.second]) {
      Directory('$p-away').renameSync(p);
    }
  });

  test('a binder in two folders, and a locked one, are refused', () async {
    BinderSection at(String path) => w.world.nb.binders.singleWhere((s) => s.path == path);
    final (work, home) = (at(w.first), at(w.second));
    final own = home.binder;
    addTearDown(() => home.binder = own);
    home.binder = work.binder;
    await w.ai.refresh();
    expect(w.row(w.first).state, LocalBinderState.twice);
    expect(await w.ai.save({w.first: _read}), contains('Two folders hold this binder'));
    final text = File('${w.second}/$binderFileName').readAsStringSync();
    home.binder = Binder.parse(jsonEncode({...(jsonDecode(text) as Map), 'locked': true}));
    await w.ai.refresh();
    expect(w.row(w.second).state, LocalBinderState.locked);
    expect(await w.ai.save({w.second: _read}), contains("locked binder can't be read"));
    expect(w.liveReaders, isEmpty);
  });
  test('a grant whose binder left Noted is shown and can be taken away', () async {
    await w.allow([w.first]);
    final id = w.onDisk.single.binderId;
    final ai = w.ai = w.service(binders: () => const []);
    await ai.refresh();
    expect(w.row(id).problemText, 'This binder is no longer in Noted.');
    expect(await ai.save({id: _nothing}), isNull);
    expect(w.onDisk, isEmpty);
    expect(ai.rows, isEmpty);
  });

  test('a Guarded binder says that nothing in it is read', () async {
    await w.allow([w.first]);
    await w.world.nb.setBinderAiAccess(w.first, AiAccess.guarded);
    await w.ai.refresh();
    expect(w.row(w.first).nowText, 'Allowed now: nothing');
    expect(w.row(w.first).problemText, contains('is Guarded'));
  });

  test('a damaged list is said, and Start over keeps it beside an empty one and revokes its Readers', () async {
    await w.allow([w.first]);
    w.file.writeAsStringSync('{broken');
    await w.ai.refresh();
    expect(w.ai.problemText, contains("project phrases don't hold now"));
    expect(await w.ai.save({w.first: _read}), w.ai.problemText);
    expect(w.liveReaders, hasLength(1));
    expect(await w.ai.startOver(), isNull);
    expect(w.ai.problemText, isNull);
    expect(w.grants.read().grants!.grants, isEmpty);
    expect(w.liveReaders, isEmpty);
    final kept = w.file.parent.listSync().whereType<File>().where((f) => f.path.contains('.damaged-'));
    expect(kept.single.readAsStringSync(), '{broken');
  });

  test('a list a newer Noted made is left as it is by every change', () async {
    await w.allow([w.first]);
    final json = jsonDecode(w.file.readAsStringSync()) as Map<String, Object?>;
    final newer = jsonEncode({...json, 'format': 99});
    w.file.writeAsStringSync(newer);
    await w.ai.refresh();
    expect(w.ai.problem, LocalGrantsProblem.newer);
    expect(w.ai.problemText, contains('A newer Noted made'));
    for (final change in [
      () => w.ai.save({w.first: _nothing}),
      w.ai.disconnectAll,
      w.ai.startOver,
    ]) {
      expect(await change(), isNotNull);
      expect(w.file.readAsStringSync(), newer);
      expect(w.liveReaders, hasLength(1));
    }
  });

  test('Disconnect all empties the list first and then revokes every Reader', () async {
    await w.allow([w.first, w.second], fallback: LocalGrantFallback.readOnly, phrase: 'p1');
    expect((w.ai.anyAllowed, w.ai.anyPhrase), (true, true));
    List<LocalGrant>? atRevoke;
    w.access.onRevoke = () => atRevoke ??= w.onDisk;
    expect(await w.ai.disconnectAll(), isNull);
    expect(atRevoke, isEmpty);
    expect(w.liveReaders, isEmpty);
    expect((w.ai.anyAllowed, w.ai.anyPhrase), (false, false));
  });

  test('without a folder of its own Noted sets nothing up', () async {
    final access = AiAccessService(dataFolder: w.world.data);
    addTearDown(access.dispose);
    final ai = LocalAiService(access: access, grants: null, binders: () => w.world.nb.binders, findServer: () => null);
    addTearDown(ai.dispose);
    await ai.refresh();
    expect(ai.problemText, contains("can't find its own folder"));
    expect(await ai.save({w.first: _read}), ai.problemText);
  });

  test('the server is looked for in its folder, then beside the app, and the configuration names it', () async {
    final name = Platform.isWindows ? 'noted_mcp.exe' : 'noted_mcp';
    final own = Directory('${w.world.root.path}/own')..createSync();
    final app = Directory('${w.world.root.path}/app')..createSync();
    String? find() => LocalAiService.installedServer(own, app: '${app.path}/noted.exe');
    expect(find(), isNull);
    File('${app.path}/$name').createSync();
    expect(File(find()!).parent.path, app.path);
    File('${own.path}/$name').createSync();
    expect(File(find()!).parent.path, own.path);
    final ai = LocalAiService(access: w.access, grants: w.grants, binders: () => const [], findServer: find);
    addTearDown(ai.dispose);
    expect(ai.configuration, isNull);
    await ai.refresh();
    expect(jsonDecode(ai.configuration!), {
      'mcpServers': {
        'noted': {'command': find(), 'args': <Object?>[]},
      },
    });
  });
}
