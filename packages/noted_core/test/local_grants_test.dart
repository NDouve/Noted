// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The grants file of the AI apps on this computer: a parse that gives the whole
// set or none of it, and the app's publisher. Scratch folders only.
void main() {
  final salt = newProjectSalt();
  final bindingSalt = newProjectSalt();
  final hash = projectKeyHash(deriveProjectKey('a phrase', salt, iterations: 1), bindingSalt);
  final revision = 'r' * 43;

  LocalGrant grant(String id, {LocalGrantBinding? binding}) => LocalGrant(
    binderId: id,
    folderId: '/notes/$id',
    identity: 'volume-$id',
    permission: LocalGrantPermission.read,
    readerAlias: 'Local reader $id',
    binding: binding,
  );
  final bound = LocalGrantBinding(bindingSalt, hash, LocalGrantFallback.readOnly);

  test('the names setup gives its Reader codes are saved names, known by their form', () {
    final name = localReaderAlias('00112233445566ff');
    expect(cleanAiAliasName(name), name);
    expect(isLocalReaderAlias(name), isTrue);
    for (final other in ['Local reader', 'Local reader mine', 'My $name', '$name 2']) {
      expect(isLocalReaderAlias(other), isFalse, reason: other);
    }
  });

  test('a folder that only has another name is found by binder, identity and parent; two of them are none', () {
    final g = grant('a');
    ({String path, String? binderId, String? identity}) at(String path, {String? binder = 'a', String? identity = 'volume-a'}) =>
        (path: path, binderId: binder, identity: identity);
    final renamed = at('/notes/new name');
    expect(renamedGrantFolder(g, [at('/notes/b', binder: 'b', identity: 'volume-b'), renamed]), '/notes/new name');
    expect(renamedGrantFolder(g, [renamed, at('/notes/new name/')]), isNotNull, reason: 'one folder, listed twice');
    for (final (why, folders) in [
      ('none', [at('/notes/b', binder: 'b')]),
      ('moved elsewhere', [at('/other/a')]),
      ('moved into a folder beside it', [at('/notes/in/a')]),
      ('another identity', [at('/notes/x', identity: 'volume-x')]),
      ('no identity', [at('/notes/x', identity: null)]),
      ('another binder', [at('/notes/x', binder: 'x')]),
      ('two of them', [renamed, at('/notes/second')]),
    ]) {
      expect(renamedGrantFolder(g, folders), isNull, reason: why);
    }
    final windows = LocalGrant(
      binderId: 'a',
      folderId: r'C:\Notes\A',
      identity: 'volume-a',
      permission: LocalGrantPermission.read,
      readerAlias: 'x',
    );
    expect(renamedGrantFolder(windows, [at('c:/notes/New')]), 'c:/notes/New');
  });

  group('the parse', () {
    Map<String, Object?> file() =>
        jsonDecode(LocalGrants(revision: revision, salt: salt, grants: [grant('a', binding: bound), grant('b')]).write())
            as Map<String, Object?>;
    Map<String, Object?> first(Map<String, Object?> f) => (f['grants']! as List).first as Map<String, Object?>;

    test('gives back what was written', () {
      final r = LocalGrantsFile.parse(jsonEncode(file()));
      expect(r.problem, isNull);
      expect(r.grants!.revision, revision);
      expect(r.grants!.salt, salt);
      expect(r.grants!.grants, [grant('a', binding: bound), grant('b')]);
    });

    final wrong = <String, void Function(Map<String, Object?>)>{
      'an unknown key': (f) => f['more'] = 1,
      'an unknown key in a grant': (f) => first(f)['more'] = 1,
      'an unknown key in a binding': (f) => (first(f)['binding']! as Map)['more'] = 1,
      'no revision': (f) => f.remove('revision'),
      'a short revision': (f) => f['revision'] = 'r',
      'a bad salt': (f) => f['salt'] = 'salt',
      'grants that are no list': (f) => f['grants'] = <String, Object?>{},
      'a grant that is no object': (f) => (f['grants']! as List)[1] = 'b',
      'an old format': (f) => f['format'] = 0,
      'a format that is text': (f) => f['format'] = '1',
      'no binder': (f) => first(f).remove('binderId'),
      'an empty binder': (f) => first(f)['binderId'] = '',
      'a relative folder': (f) => first(f)['folderId'] = 'notes/a',
      'a folder with ..': (f) => first(f)['folderId'] = '/notes/../a',
      'no identity': (f) => first(f)['identity'] = '',
      'an unknown permission': (f) => first(f)['permission'] = 'write',
      'a name that is none': (f) => first(f)['readerAlias'] = 'noted_x',
      'a null binding': (f) => first(f)['binding'] = null,
      'an unknown fallback': (f) => (first(f)['binding']! as Map)['fallback'] = 'all',
      'a bad hash': (f) => (first(f)['binding']! as Map)['hash'] = 'x',
      'a binder twice': (f) => first(f)['binderId'] = 'b',
      'a folder twice': (f) => first(f)['folderId'] = '/notes/b/',
      'an identity twice': (f) => first(f)['identity'] = 'volume-b',
    };
    for (final MapEntry(key: name, value: change) in wrong.entries) {
      test('$name: no grants at all', () {
        final f = file();
        change(f);
        final r = LocalGrantsFile.parse(jsonEncode(f));
        expect((r.grants, r.problem), (null, LocalGrantsProblem.damaged));
      });
    }

    test('two folders with one inode, on two volumes, are two folders', () {
      final f = file();
      for (final g in f['grants']! as List) {
        (g as Map)['identity'] = '0000000000000002';
      }
      expect(LocalGrantsFile.parse(jsonEncode(f)).grants!.grants, hasLength(2));
    });

    test('one Windows folder written two ways is there twice', () {
      final f = file();
      first(f)['folderId'] = r'C:\Notes\B';
      ((f['grants']! as List)[1] as Map)['folderId'] = 'c:/notes/b/';
      expect(LocalGrantsFile.parse(jsonEncode(f)).problem, LocalGrantsProblem.damaged);
    });

    test('a key there twice, at any depth: no grants at all', () {
      final text = jsonEncode(file());
      for (final (key, again) in [
        ('"salt":"$salt"', '"salt":"$salt"'),
        ('"grants":[', r'"\u0067rants":[],"grants":['),
        ('"identity":"volume-a"', '"identity":"volume-c"'),
        ('"fallback":"readOnly"', '"fallback":"nothing"'),
      ]) {
        final twice = again.endsWith('[') ? text.replaceFirst(key, again) : text.replaceFirst(key, '$again,$key');
        expect(twice, isNot(text));
        expect(jsonDecode(twice), isA<Map<String, Object?>>(), reason: 'a plain reader takes it');
        expect(LocalGrantsFile.parse(twice).problem, LocalGrantsProblem.damaged, reason: key);
      }
    });

    test('text that is no store, and a newer format', () {
      for (final t in ['', '[]', '{', '{}', 'null', '${jsonEncode(file())} x']) {
        expect(LocalGrantsFile.parse(t).problem, LocalGrantsProblem.damaged, reason: t);
      }
      final f = file()
        ..['format'] = 2
        ..['more'] = 1;
      expect(LocalGrantsFile.parse(jsonEncode(f)).problem, LocalGrantsProblem.newer);
    });
  });

  group('the publisher', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('noted_local_grants'));
    tearDown(() => dir.deleteSync(recursive: true));

    LocalGrantStore store({
      void Function(String)? onStep,
      bool Function(File)? restrict,
      bool Function(Directory)? restrictFolder,
      Duration lockTimeout = const Duration(milliseconds: 100),
    }) => LocalGrantStore(
      dir,
      lockTimeout: lockTimeout,
      renameWindow: const Duration(milliseconds: 100),
      restrict: restrict ?? (_) => true,
      restrictFolder: restrictFolder ?? (_) => true,
      onStep: onStep,
    );
    List<String> temporaries() => [
      for (final e in dir.listSync())
        if (e.path.endsWith('.tmp')) e.path,
    ];
    List<int> bytes() => store().file.readAsBytesSync();
    LocalGrants now() => store().read().grants!;

    void first() =>
        expect(store().publish([grant('a', binding: bound), grant('b')], salt: salt, replaces: null), LocalGrantSave.saved);

    test('publishes a whole set, reads it back, and each publish has a new revision', () {
      expect(store().read().problem, LocalGrantsProblem.missing);
      first();
      final one = now();
      expect(one.grants, [grant('a', binding: bound), grant('b')]);
      expect(one.salt, salt);
      expect(store().publish([grant('b')], salt: salt, replaces: one.revision), LocalGrantSave.saved);
      expect(now().grants, [grant('b')]);
      expect(now().revision, isNot(one.revision));
      expect(temporaries(), isEmpty);
    });

    test('a set over one the caller did not read changes nothing', () {
      first();
      final before = bytes();
      expect(store().publish([], salt: salt, replaces: null), LocalGrantSave.changed);
      expect(store().publish([], salt: salt, replaces: 'x' * 43), LocalGrantSave.changed);
      expect(bytes(), before);
    });

    test('a set the server would refuse is not written', () {
      first();
      final before = bytes();
      final r = now().revision;
      expect(store().publish([grant('a'), grant('a')], salt: salt, replaces: r), LocalGrantSave.invalid);
      expect(store().publish([grant('a')], salt: 'x', replaces: r), LocalGrantSave.invalid);
      expect(bytes(), before);
      expect(temporaries(), isEmpty);
    });

    test('a stop at any step before the rename leaves the old file whole', () {
      first();
      final before = bytes();
      final r = now().revision;
      for (final at in ['lock', 'read', 'created', 'restricted', 'written']) {
        expect(
          () => store(onStep: (s) => s == at ? throw const _Crash() : null).publish([], salt: salt, replaces: r),
          throwsA(isA<_Crash>()),
          reason: at,
        );
        expect(bytes(), before, reason: at);
      }
      // What the stop left behind goes with the next change.
      expect(temporaries(), isNotEmpty);
      expect(store().publish([], salt: salt, replaces: r), LocalGrantSave.saved);
      expect(temporaries(), isEmpty);
    });

    test('says which revision it wrote, whatever another window writes right after it', () {
      LocalGrants? other;
      final s = store(onStep: (step) {
        if (step != 'renamed' || other != null) return;
        final one = now();
        other = one;
        store().file.writeAsStringSync(LocalGrants(revision: revision, salt: salt, grants: [grant('c')]).write());
      });
      expect(s.wrote, isNull);
      expect(s.publish([grant('a')], salt: salt, replaces: null), LocalGrantSave.unconfirmed);
      expect(s.wrote, other!.revision);
      expect(s.publish([grant('b')], salt: salt, replaces: s.wrote), LocalGrantSave.changed);
      expect(s.wrote, isNull);
      expect(now().grants, [grant('c')]);
    });

    test('rights that can not be limited, a lock held and a failed write leave the old file', () async {
      first();
      final before = bytes();
      final r = now().revision;
      expect(store(restrict: (_) => false).publish([], salt: salt, replaces: r), LocalGrantSave.notRestricted);
      expect(store(restrictFolder: (_) => false).publish([], salt: salt, replaces: r), LocalGrantSave.notRestricted);
      expect(store(restrictFolder: (_) => false).removeAll(), LocalGrantSave.notRestricted);
      // Held by another process: file locks are per process on Linux and macOS.
      final holder = await Process.start('dart', ['test/lock_holder.dart', '${store().file.path}.lock', 'keep'], runInShell: true);
      addTearDown(() => holder.stdin.close());
      expect(await holder.stdout.transform(utf8.decoder).transform(const LineSplitter()).first, 'locked');
      expect(store().removeAll(), LocalGrantSave.busy);
      await holder.stdin.close();
      await holder.exitCode;
      // The temporary file is gone when it is time to rename it.
      expect(
        store(onStep: (s) {
          if (s == 'written') File(temporaries().single).deleteSync();
        }).removeAll(),
        LocalGrantSave.failed,
      );
      expect(bytes(), before);
      expect(temporaries(), isEmpty);
    });

    test('what is taken away is gone the moment the rename is done, and a file that changed after it is not called saved', () {
      first();
      List<LocalGrant>? atRename;
      final saved = store(onStep: (s) {
        if (s == 'renamed') atRename = now().grants;
      }).publish([grant('b'), grant('c')], salt: salt, replaces: now().revision);
      expect(saved, LocalGrantSave.saved);
      expect(atRename, [grant('b'), grant('c')]);
      expect(
        store(onStep: (s) {
          if (s == 'renamed') store().file.writeAsStringSync('x');
        }).removeAll(),
        LocalGrantSave.unconfirmed,
      );
    });

    test('removing everything keeps the salt, and makes no file where there is none', () {
      expect(store().removeAll(), LocalGrantSave.saved);
      expect(dir.listSync(), isEmpty);
      first();
      final before = now().revision;
      expect(store().removeAll(), LocalGrantSave.saved);
      expect(now().grants, isEmpty);
      expect(now().salt, salt);
      expect(now().revision, isNot(before));
    });

    test('a damaged or newer file is never overwritten', () {
      for (final (text, problem) in [
        ('{"format":1', LocalGrantsProblem.damaged),
        ('{"format":2}', LocalGrantsProblem.newer),
      ]) {
        store().file.writeAsStringSync(text);
        expect(store().read().problem, problem);
        expect(store().publish([], salt: salt, replaces: null), LocalGrantSave.unusable);
        expect(store().removeAll(), LocalGrantSave.unusable);
        expect(store().file.readAsStringSync(), text);
      }
    });

    test('starting over keeps the damaged file beside an empty new set', () {
      List<File> kept() => [
        for (final e in dir.listSync())
          if (e is File && e.path.contains('$localGrantsFileName.damaged-')) e,
      ];
      store().file.writeAsStringSync('{"format":1');
      expect(store().startOver(), LocalGrantSave.saved);
      expect(kept().single.readAsStringSync(), '{"format":1');
      expect(now().grants, isEmpty);
      // The next change doesn't take it for a leftover.
      expect(store().publish([grant('a')], salt: now().salt, replaces: now().revision), LocalGrantSave.saved);
      expect(kept(), hasLength(1));
      // A second one is kept beside the first.
      store().file.writeAsStringSync('again');
      expect(store().startOver(), LocalGrantSave.saved);
      expect({for (final f in kept()) f.readAsStringSync()}, {'{"format":1', 'again'});
    });

    test('starting over touches no file but a damaged one', () {
      expect(store().startOver(), LocalGrantSave.changed);
      expect(store().file.existsSync(), isFalse);
      first();
      for (final text in ['{"format":2}', store().file.readAsStringSync()]) {
        store().file.writeAsStringSync(text);
        expect(store().startOver(), LocalGrantSave.changed);
        expect(store().file.readAsStringSync(), text);
      }
      store().file.writeAsStringSync('x');
      expect(store(restrictFolder: (_) => false).startOver(), LocalGrantSave.notRestricted);
      expect(store().file.readAsStringSync(), 'x');
    });

    test('a stop while starting over loses nothing and grants nothing', () {
      for (final at in ['read', 'kept', 'created', 'written']) {
        for (final e in dir.listSync()) {
          e.deleteSync();
        }
        store().file.writeAsStringSync('damaged');
        expect(
          () => store(onStep: (s) => s == at ? throw const _Crash() : null).startOver(),
          throwsA(isA<_Crash>()),
          reason: at,
        );
        expect(store().read().grants, isNull, reason: at);
        expect(
          [for (final e in dir.listSync().whereType<File>()) if (!e.path.endsWith('.lock')) e.readAsStringSync()],
          contains('damaged'),
          reason: at,
        );
      }
    });

    test('the file is limited to the current user before it holds anything', () {
      final sizes = <int>[];
      expect(
        store(restrict: (f) {
          sizes.add(f.lengthSync());
          return restrictToCurrentUser(f);
        }).publish([grant('a')], salt: salt, replaces: null),
        LocalGrantSave.saved,
      );
      expect(sizes, [0]);
    });
  });
}

final class _Crash implements Exception {
  const _Crash();
}
