// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/local_ai_service.dart';
import 'package:noted/src/ai/local_server.dart';
import 'package:noted/src/notebook.dart' show BinderHold, BinderSection;
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError;

import 'support/local_ai_world.dart';

const _read = LocalChoice(permission: LocalGrantPermission.read);
const _nothing = LocalChoice(permission: null);

// A binder of Noted's list whose folder is now at [path].
class _At implements BinderSection {
  _At(this.section, this.path);
  final BinderSection section;
  @override
  final String path;
  @override
  String get title => section.title;
  @override
  Binder? get binder => section.binder;
  @override
  bool get available => true;
  @override
  bool get missing => false;
  @override
  Binder? get other => null;
  @override
  BinderHold? get hold => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

  test("a Reader's label is plain, and isn't the name it is saved under", () async {
    await w.allow([w.first]);
    final name = w.onDisk.single.readerAlias;
    final id = w.access.aliases!.read().named(name)!.codeId!;
    expect(w.access.store.read().code(id)!.label, 'AI apps on this computer');
    expect(w.access.store.codes().where((c) => isLocalReaderAlias(c.label)), isEmpty);
  });

  test('only a code with the name, the label, the role and the target of a setup Reader is cleaned up', () async {
    final binder = AiCodeTarget.binder(w.row(w.first).binderId!);
    Future<String> make(
      String? name, {
      String label = localReaderLabel,
      AiCodeRole role = AiCodeRole.reader,
      AiCodeTarget? target,
    }) async {
      final code = await w.access.issue(target ?? binder, role: role, label: label);
      if (name != null) w.access.names.save(name, code);
      return parseAiToken(code)!.id;
    }

    String own() => localReaderAlias(newId());
    final leftover = await make(own());
    final kept = {
      'another name': await make('Mine'),
      'no name': await make(null),
      'another label': await make(own(), label: 'x'),
      'a label like the name': await make(null, label: own()),
      'another role': await make(own(), role: AiCodeRole.organize),
      'another target': await make(own(), target: AiCodeTarget.page(newId())),
    };
    expect(await w.ai.save({w.second: _read}), isNull);
    final codes = w.access.store.read();
    expect(codes.code(leftover)!.isRevoked, isTrue);
    for (final MapEntry(key: what, value: id) in kept.entries) {
      expect(codes.code(id)!.isRevoked, isFalse, reason: what);
    }
    expect(w.row(w.second).readerGone, isFalse, reason: 'the one a grant uses');
  });

  // Codex 2026-12-29 run-diff R-1: the saved name can be removed in the settings.
  String readerId(String key) =>
      w.access.store.codes().singleWhere((c) => !c.isRevoked && c.target.id == w.row(key).binderId).id;

  for (final how in ['Disconnect all', 'the next save']) {
    test('$how revokes a Reader whose saved name was removed and whose label was changed', () async {
      await w.allow([w.first, w.second]);
      final id = readerId(w.first);
      expect(await w.access.removeAlias(w.onDisk.first.readerAlias, id), isNull);
      await w.access.rename(id, 'Mine');
      w.access.store.recordUse(id);
      await w.access.setExpires(id, DateTime.now().add(const Duration(days: 9)));
      if (how == 'Disconnect all') {
        expect(await w.ai.disconnectAll(), isNull);
        expect(w.liveReaders, isEmpty);
      } else {
        expect(await w.ai.save({w.first: _nothing}), isNull);
        expect(w.liveReaders, {w.onDisk.single.readerAlias});
      }
      expect(w.access.store.read().code(id)!.isRevoked, isTrue);
    });
  }

  test('a Reader that a grant names by one of its saved names stays, whatever its other names are', () async {
    await w.allow([w.first]);
    final id = readerId(w.first);
    for (final name in ['A name', 'Zed', localReaderAlias('0' * 16), localReaderAlias('f' * 16)]) {
      expect(w.access.names.save(name, w.access.names.lastCode!), AiAliasSave.saved);
    }
    expect(await w.ai.save({}), isNull);
    expect(w.access.store.read().code(id)!.isRevoked, isFalse);
    expect(w.row(w.first).readerGone, isFalse);
    expect(await w.ai.disconnectAll(), isNull);
    expect(w.access.store.read().code(id)!.isRevoked, isTrue);
  });

  test('a stop at each step of making a Reader leaves none that the next save does not find', () async {
    for (final (step, fail, mend) in <(String, void Function(), void Function())>[
      ('save the name', () => w.access.names.fail = true, () => w.access.names.fail = false),
      ('approve', () => w.access.onIssued = (_) => throw StateError('stopped'), () => w.access.onIssued = null),
    ]) {
      fail();
      w.access.failRevoke = true;
      expect(await w.ai.save({w.first: _read}), isNotNull, reason: step);
      expect(w.liveReaders, hasLength(1), reason: step);
      expect(w.readerNames, isEmpty, reason: step);
      mend();
      w.access.failRevoke = false;
      expect(await w.ai.save({}), isNull, reason: step);
      expect(w.liveReaders, isEmpty, reason: step);
    }
  });

  test('while the saved names cannot be read, the Reader a grant uses is not revoked', () async {
    await w.allow([w.first]);
    final id = readerId(w.first);
    final names = w.access.names.file;
    final whole = names.readAsStringSync();
    names.writeAsStringSync('damaged');
    expect(await w.ai.save({}), isNotNull);
    expect(w.access.store.read().code(id)!.isRevoked, isFalse);
    names.writeAsStringSync(whole);
    await w.ai.refresh();
    expect(w.row(w.first).nowText, 'Allowed now: read');
    // With nothing allowed there is no name to look for.
    names.writeAsStringSync('damaged');
    await w.ai.disconnectAll();
    expect(w.access.store.read().code(id)!.isRevoked, isTrue);
  });

  test('a Reader of an earlier Noted without a saved name is kept and named by Disconnect all, not by a save', () async {
    await w.allow([w.first]);
    final binder = AiCodeTarget.binder(w.row(w.second).binderId!);
    Future<String> old(AiCodeTarget target, {String label = localReaderLabel, DateTime? expires}) async =>
        parseAiToken(await w.access.issue(target, role: AiCodeRole.reader, label: label, expires: expires))!.id;
    await old(AiCodeTarget.binder(newId()), label: 'the user\'s own');
    await old(AiCodeTarget.page(newId()));
    await old(AiCodeTarget.binder(newId()), expires: DateTime.utc(2020));
    final id = await old(binder);
    expect(await w.ai.save({}), isNull);
    final said = await w.ai.disconnectAll();
    expect(said, allOf(startsWith('Disconnected. No binder is allowed.'), contains('left for Home.'), contains('Binder settings')));
    expect(w.onDisk, isEmpty);
    expect(w.access.store.read().code(id)!.isRevoked, isFalse);
    await w.access.revoke(id);
    expect(await w.ai.disconnectAll(), isNull);
  });

  test('Disconnect all says when the saved names cannot be read and a Reader may be left', () async {
    await w.allow([w.first]);
    final binder = AiCodeTarget.binder(w.row(w.second).binderId!);
    final token = await w.access.issue(binder, role: AiCodeRole.reader, label: 'Mine now');
    final id = parseAiToken(token)!.id;
    final names = w.access.names.file;
    names.writeAsStringSync('damaged');
    expect(
      await w.ai.disconnectAll(),
      allOf(startsWith('Disconnected. No binder is allowed.'), contains("couldn't read the saved names"), contains('may be left')),
    );
    expect(w.onDisk, isEmpty);
    expect(w.access.store.read().code(id)!.isRevoked, isFalse);
  });

  for (final names in ['readable', 'damaged']) {
    test('Disconnect all says when the codes cannot be read and a Reader may be left, with the saved names $names', () async {
      await w.allow([w.first]);
      if (names == 'damaged') w.access.names.file.writeAsStringSync('damaged');
      w.access.store.file.writeAsStringSync('damaged');
      expect(
        await w.ai.disconnectAll(),
        allOf(startsWith('Disconnected. No binder is allowed.'), contains("couldn't read its codes"), contains('may be left')),
      );
      expect(w.onDisk, isEmpty);
    });
  }

  test('a refresh that began before Disconnect all and ends after it does not bring the old rows back', () async {
    await w.allow([w.first, w.second]);
    final (reached, go) = (Completer<void>(), Completer<void>());
    final late = IOOverrides.runZoned(
      () => w.ai.refresh(),
      createDirectory: (path) => _HeldFolder(Zone.root.run(() => Directory(path)), reached, go.future),
    );
    await reached.future;
    expect(await w.ai.disconnectAll(), isNull);
    expect(w.ai.rows.map((r) => r.grant), everyElement(isNull));
    go.complete();
    await late;
    expect(w.ai.rows.map((r) => r.grant), everyElement(isNull));
  });

  test('a folder renamed in its parent keeps its grant, and opening the screen writes the new path', () async {
    await w.allow([w.first, w.second], fallback: LocalGrantFallback.nothing, phrase: 'p1');
    final [other, was] = w.onDisk;
    final sections = w.world.nb.binders;
    final to = '${w.second}-renamed';
    Directory(w.second).renameSync(to);
    addTearDown(() => Directory(to).renameSync(w.second));
    final ai = w.ai = w.service(binders: () => [sections.first, _At(sections.last, to)]);
    w.mayRestrict = false;
    await ai.refresh();
    expect(w.onDisk.last, was, reason: 'not written');
    expect((w.row(to).moved, w.row(to).readerGone), (false, false));
    w.mayRestrict = true;
    await ai.refresh();
    final now = w.onDisk.last;
    expect(now.folderId, w.row(to).folderId);
    expect(
      (now.identity, now.binding, now.readerAlias, now.permission),
      (was.identity, was.binding, was.readerAlias, was.permission),
    );
    expect(w.onDisk.first, other);
  });

  test('a save writes the new path of a folder renamed while the screen was open', () async {
    await w.allow([w.second]);
    final sections = w.world.nb.binders;
    final to = '${w.second}-renamed';
    var renamed = false;
    final ai = w.ai = w.service(
      binders: () => [sections.first, renamed ? _At(sections.last, to) : sections.last],
    );
    await ai.refresh();
    Directory(w.second).renameSync(to);
    addTearDown(() => Directory(to).renameSync(w.second));
    renamed = true;
    List<String>? first;
    w.grants.onPublished = (_) => first ??= [for (final g in w.onDisk) g.folderId];
    expect(await ai.save({w.first: _read}), isNull);
    expect(first, [w.row(to).folderId]);
  });

  test('a folder replaced while the screen was open is not allowed', () async {
    final sections = w.world.nb.binders;
    final ai = w.ai = w.service(binders: () => sections);
    await ai.refresh();
    final away = '${w.first}-away';
    Directory(w.first).renameSync(away);
    Directory(w.first).createSync();
    File('$away/$binderFileName').copySync('${w.first}/$binderFileName');
    expect(await ai.save({w.first: _read}), contains('changed meanwhile'));
    expect(w.onDisk, isEmpty);
    expect(w.liveReaders, isEmpty);
    expect(await ai.save({w.first: _read}), isNull);
    expect(w.onDisk.single.identity, folderIdentity(Directory(w.first).resolveSymbolicLinksSync()));
  });

  test('a folder that could not be told apart when it was chosen is not allowed', () async {
    debugFileIdError = 1;
    addTearDown(() => debugFileIdError = null);
    await w.ai.refresh();
    debugFileIdError = null;
    expect(await w.ai.save({w.first: _read}), contains('changed meanwhile'));
    expect(w.onDisk, isEmpty);
    expect(await w.ai.save({w.first: _read}), isNull);
  });

  test('a second publication that is not confirmed is said as that', () async {
    await w.allow([w.first]);
    var written = 0;
    w.onStep = (s) => s == 'renamed' && ++written == 2 ? throw StateError('stopped') : null;
    expect(await w.ai.save({w.first: _nothing, w.second: _read}), LocalAiService.saveText(LocalGrantSave.unconfirmed));
    expect(w.onDisk.single.binderId, w.row(w.second).binderId);
    expect(w.row(w.second).readerGone, isFalse);
  });

  test('what another window writes between the two publications is not overwritten', () async {
    await w.allow([w.first]);
    final other = LocalGrantStore(w.world.aliasDir, restrict: (_) => true, restrictFolder: (_) => true);
    String? theirs;
    w.grants.onPublished = (_) {
      if (theirs != null) return;
      final now = other.read().grants!;
      other.publish(now.grants, salt: now.salt, replaces: now.revision);
      theirs = w.file.readAsStringSync();
    };
    expect(await w.ai.save({w.first: _bound('p1'), w.second: _read}), contains("aren't allowed yet"));
    expect(theirs, isNotNull);
    expect(w.file.readAsStringSync(), theirs);
    expect(w.ai.outdated, isTrue);
  });

  test('a binder taken off Noted meanwhile is not allowed', () async {
    for (final when in ['before the save', 'while its Reader is made', 'while the key is made']) {
      var sections = w.world.nb.binders;
      final ai = w.ai = w.service(binders: () => sections);
      await ai.refresh();
      void leave() => sections = [sections.first];
      if (when == 'before the save') leave();
      w.access.onIssued = when == 'while its Reader is made' ? (_) => leave() : null;
      w.onDerive = when == 'while the key is made' ? leave : null;
      expect(await ai.save({w.second: _bound('p1')}), contains('changed meanwhile'), reason: when);
      expect(w.onDisk, isEmpty, reason: when);
      expect(w.liveReaders, isEmpty, reason: when);
      expect(ai.outdated, isTrue, reason: when);
    }
  });

  test('a new Reader another window took away before its grant was there is said', () async {
    w.grants.onPublished = (_) {
      for (final c in w.access.store.codes()) {
        w.access.store.revoke(c.id);
      }
    };
    expect(await w.ai.save({w.first: _read}), "The Reader code for Work can't be used now. Save again.");
    w.grants.onPublished = null;
    expect(await w.ai.save({}), isNull);
    expect(w.row(w.first).nowText, 'Allowed now: read');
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
    expect(w.row(w.first).nowText, 'Allowed now: read. Without the project phrase: read, no changes');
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
    expect(w.row(id).problemText, 'This binder is no longer in Noted. Choose Nothing and Save to remove it.');
    expect(await ai.save({id: _nothing}), isNull);
    expect(w.onDisk, isEmpty);
    expect(ai.rows, isEmpty);
  });

  test('a Guarded binder says that nothing in it is read', () async {
    await w.allow([w.first]);
    await w.world.nb.setBinderAiAccess(w.first, AiAccess.guarded);
    await w.ai.refresh();
    expect(w.row(w.first).nowText, 'Allowed now: nothing');
    expect(
      w.row(w.first).problemText,
      'Guarded: AI reads nothing here. To change that, open Binder settings, AI access.',
    );
    expect(await w.ai.save({w.first: const LocalChoice(permission: LocalGrantPermission.readAndFile)}), isNull);
    expect(w.row(w.first).nowText, 'Allowed now: file to Inbox');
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
    expect(w.ai.anyAllowed, isTrue);
    List<LocalGrant>? atRevoke;
    w.access.onRevoke = () => atRevoke ??= w.onDisk;
    expect(await w.ai.disconnectAll(), isNull);
    expect(atRevoke, isEmpty);
    expect(w.liveReaders, isEmpty);
    expect(w.ai.anyAllowed, isFalse);
  });

  test('without a folder of its own Noted sets nothing up', () async {
    final access = AiAccessService(dataFolder: w.world.data);
    addTearDown(access.dispose);
    final ai = LocalAiService(access: access, grants: null, binders: () => w.world.nb.binders);
    addTearDown(ai.dispose);
    await ai.refresh();
    expect(ai.problemText, contains("can't find its own folder"));
    expect(await ai.save({w.first: _read}), ai.problemText);
  });

  test('only an installed server that is the one packaged with this app is offered; the rest say why not', () async {
    // Never started: files of a few bytes stand for the programs.
    final name = Platform.isWindows ? 'noted_mcp.exe' : 'noted_mcp';
    final own = Directory('${w.world.root.path}/own')..createSync();
    final app = Directory('${w.world.root.path}/app')..createSync();
    final installed = File('${own.path}/$name'), packaged = File('${app.path}/$name');
    final version = File('${app.path}/noted_mcp.version');
    final ai = LocalAiService(
      access: w.access,
      grants: w.grants,
      binders: () => const [],
      findServer: () => findLocalServer(own, app: '${app.path}/noted.exe'),
    );
    addTearDown(ai.dispose);
    Future<String?> said() async {
      await ai.refresh();
      expect(ai.configuration == null, ai.serverText != null);
      return ai.serverText;
    }

    final missing = startsWith("The Noted server isn't installed on this computer.");
    final unconfirmed = startsWith("The Noted server on this computer isn't confirmed as this Noted's version.");
    packaged.writeAsBytesSync([1, 2, 3]);
    version.writeAsStringSync('$notedServerVersion\r\n');
    expect(await said(), missing, reason: 'the packaged copy is not the installation');
    installed.writeAsBytesSync([1, 2, 4]);
    expect(await said(), unconfirmed, reason: 'another file');
    installed.writeAsBytesSync([1, 2, 3]);
    version.writeAsStringSync('0.15.0');
    expect(await said(), unconfirmed, reason: 'the package is of another version');
    version.deleteSync();
    expect(await said(), unconfirmed, reason: 'no version');
    version.writeAsStringSync(notedServerVersion);
    expect(await said(), isNull);
    final command = ((jsonDecode(ai.configuration!) as Map)['mcpServers'] as Map)['noted'] as Map;
    expect(File(command['command'] as String).resolveSymbolicLinksSync(), installed.resolveSymbolicLinksSync());
    expect(command['args'], isEmpty);
    packaged.deleteSync();
    expect(await said(), unconfirmed, reason: 'nothing to compare it with');
    expect((await findLocalServer(null)).state, LocalServerState.missing);
  });
}

/// A folder whose real path isn't told before [_go].
class _HeldFolder extends Fake implements Directory {
  _HeldFolder(this._folder, this._reached, this._go);

  final Directory _folder;
  final Completer<void> _reached;
  final Future<void> _go;

  @override
  Future<String> resolveSymbolicLinks() async {
    if (!_reached.isCompleted) _reached.complete();
    await _go;
    return _folder.resolveSymbolicLinks();
  }
}
