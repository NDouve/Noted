// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The alias store (0272): `AiAliasStore` always gets a scratch folder here.
const _key = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ';
String codeWith(String id) => 'noted_${id}_$_key';

final String idA = '1000000000000001';
final String idB = '1000000000000002';
final String idC = '1000000000000003';

class _Crash implements Exception {}

void main() {
  late Directory dir;
  late AiAliasStore store;
  File storeFile() => File('${dir.path}/$aiAliasFileName');
  List<String> leftovers() => [
    for (final f in dir.listSync())
      if (f.path.endsWith('.tmp')) f.path,
  ];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_ai_alias_');
    store = AiAliasStore(dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('names and the file', () {
    test('a name is 1 to 64 trimmed letters, digits, space, - _ and ., never starting with noted_', () {
      expect(cleanAiAliasName('  Feedback chat '), 'Feedback chat');
      expect(cleanAiAliasName('a-b_c.d 9'), 'a-b_c.d 9');
      expect(cleanAiAliasName('Zoë'), 'Zoë');
      expect(cleanAiAliasName('x' * 64), isNotNull);
      for (final bad in [
        '',
        '   ',
        'x' * 65,
        'noted_abc',
        'a/b',
        'a:b',
        'a\nb',
        'a"b',
        r'a\b',
        'a*',
      ]) {
        expect(cleanAiAliasName(bad), isNull, reason: bad);
      }
      expect(
        cleanAiAliasName(codeWith(idA)),
        isNull,
        reason: 'a code is never a name',
      );
    });

    test('the folder per platform, and none without a home', () {
      expect(
        aiAliasDirectoryPath({'LOCALAPPDATA': r'C:\L'}, 'windows'),
        r'C:\L\Noted\mcp',
      );
      expect(aiAliasDirectoryPath({}, 'windows'), isNull);
      expect(
        aiAliasDirectoryPath({'HOME': '/h'}, 'macos'),
        '/h/Library/Application Support/Noted/mcp',
      );
      expect(
        aiAliasDirectoryPath({'HOME': '/h'}, 'linux'),
        '/h/.local/share/noted/mcp',
      );
      expect(
        aiAliasDirectoryPath({'HOME': '/h', 'XDG_DATA_HOME': '/x'}, 'linux'),
        '/x/noted/mcp',
      );
      expect(aiAliasDirectoryPath({}, 'linux'), isNull);
    });

    test('a missing file has no aliases; unreadable and newer files give none and say why', () {
      expect(store.read().aliases, isEmpty);
      expect(store.read().usable, isTrue);
      storeFile().writeAsStringSync('{nope');
      expect(store.read().problem, AiAliasProblem.unreadable);
      storeFile().writeAsStringSync(jsonEncode({'format': 2, 'aliases': {}}));
      expect(store.read().problem, AiAliasProblem.newer);
      storeFile().writeAsStringSync(jsonEncode({'format': 1, 'aliases': []}));
      expect(store.read().problem, AiAliasProblem.unreadable);
    });

    test('a byte order mark is read through, and a written file has none', () {
      storeFile().writeAsBytesSync([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(jsonEncode({'format': 1, 'aliases': {}})),
      ]);
      expect(store.read().usable, isTrue);
      expect(store.save('A', codeWith(idA)), AiAliasSave.saved);
      expect(storeFile().readAsBytesSync().take(3), isNot([0xEF, 0xBB, 0xBF]));
    });
  });

  group('saving', () {
    test('saves, reads back by name, and keeps keys it does not know', () {
      storeFile().writeAsStringSync(
        jsonEncode({
          'format': 1,
          'future': {'x': 1},
          'aliases': {
            'Old': {
              'code': codeWith(idB),
              'created': '2026-01-01T00:00:00Z',
              'note': 'kept',
            },
          },
        }),
      );
      expect(store.save('New one', codeWith(idA)), AiAliasSave.saved);
      final r = store.read();
      expect(r.named('New one')!.code, codeWith(idA));
      expect(r.named('New one')!.codeId, idA);
      expect(r.namesOf(idB), ['Old']);
      final raw =
          jsonDecode(storeFile().readAsStringSync()) as Map<String, Object?>;
      expect(raw['future'], {'x': 1});
      expect(((raw['aliases']! as Map)['Old'] as Map)['note'], 'kept');
      expect(leftovers(), isEmpty);
    });

    test(
      'a name held by another code is taken unless the caller saw that code id',
      () {
        expect(store.save('Chat', codeWith(idA)), AiAliasSave.saved);
        expect(store.save('Chat', codeWith(idB)), AiAliasSave.taken);
        expect(
          store.save('Chat', codeWith(idB), replacesCodeId: idC),
          AiAliasSave.taken,
          reason: 'it holds A, not C',
        );
        expect(store.read().named('Chat')!.codeId, idA);
        expect(
          store.save('Chat', codeWith(idB), replacesCodeId: idA),
          AiAliasSave.saved,
        );
        expect(store.read().named('Chat')!.codeId, idB);
        expect(
          store.save('Chat', codeWith(idB)),
          AiAliasSave.saved,
          reason: 'the same code again changes nothing',
        );
      },
    );

    test('a bad name or a malformed code saves nothing', () {
      expect(store.save('noted_x', codeWith(idA)), AiAliasSave.failed);
      expect(store.save('ok', 'noted_short'), AiAliasSave.failed);
      expect(storeFile().existsSync(), isFalse);
    });

    test('removing is by code id, never by name; several names of one code go together', () {
      store.save('One', codeWith(idA));
      store.save('Two', codeWith(idA));
      store.save('Other', codeWith(idB));
      final r = store.removeByCodeIds({idA});
      expect(r.status, AiAliasSave.saved);
      expect(r.names.toSet(), {'One', 'Two'});
      expect(store.read().aliases.map((a) => a.name), ['Other']);
      expect(store.removeByCodeIds({idC}).names, isEmpty);
      expect(store.removeName('Other', codeId: idC), AiAliasSave.taken);
      expect(store.removeName('Other', codeId: idB), AiAliasSave.saved);
      expect(store.read().aliases, isEmpty);
    });

    test('a newer or unreadable file is never overwritten, by any change', () {
      final newer = jsonEncode({
        'format': 2,
        'aliases': {'X': {}},
      });
      storeFile().writeAsStringSync(newer);
      expect(store.save('A', codeWith(idA)), AiAliasSave.unreadable);
      expect(store.removeByCodeIds({idA}).status, AiAliasSave.unreadable);
      expect(store.check(), AiAliasSave.unreadable);
      expect(storeFile().readAsStringSync(), newer);
      storeFile().writeAsStringSync('garbage');
      expect(store.save('A', codeWith(idA)), AiAliasSave.unreadable);
      expect(storeFile().readAsStringSync(), 'garbage');
      expect(leftovers(), isEmpty);
    });
  });

  group('the temporary file', () {
    test('a crash at each step leaves the old store or the new one, and the next writer removes the leftover', () {
      store.save('Keep', codeWith(idA));
      final before = storeFile().readAsStringSync();
      for (final step in ['created', 'restricted', 'written']) {
        final crashing = AiAliasStore(
          dir,
          onStep: (s) {
            if (s == step) throw _Crash();
          },
        );
        expect(
          () => crashing.save('New', codeWith(idB)),
          throwsA(isA<_Crash>()),
          reason: step,
        );
        expect(
          storeFile().readAsStringSync(),
          before,
          reason: 'the old store is intact at $step',
        );
        expect(
          leftovers(),
          hasLength(1),
          reason: 'the crash left its file at $step',
        );
        // The next writer (even one with nothing to remove) deletes it.
        expect(store.removeByCodeIds({idC}).status, AiAliasSave.saved);
        expect(leftovers(), isEmpty, reason: step);
      }
      final after = AiAliasStore(
        dir,
        onStep: (s) {
          if (s == 'renamed') throw _Crash();
        },
      );
      expect(() => after.save('New', codeWith(idB)), throwsA(isA<_Crash>()));
      expect(
        store.read().named('New'),
        isNotNull,
        reason: 'the rename is the one atomic step',
      );
      expect(leftovers(), isEmpty);
    });

    test('a leftover is removed whatever its age, and only files of this store are touched', () {
      File('${dir.path}/$aiAliasFileName.abc.tmp')
          .writeAsStringSync('holds every code');
      File('${dir.path}/other.tmp').writeAsStringSync('not ours');
      expect(store.removeByCodeIds({}).status, AiAliasSave.saved);
      expect(
        File('${dir.path}/$aiAliasFileName.abc.tmp').existsSync(),
        isFalse,
      );
      expect(File('${dir.path}/other.tmp').existsSync(), isTrue);
    });

    test(
      'if restricting fails nothing is saved and no content was ever written',
      () {
        store.save('Keep', codeWith(idA));
        final before = storeFile().readAsStringSync();
        var lengthWhenRestricted = -1;
        final failing = AiAliasStore(
          dir,
          restrict: (f) {
            lengthWhenRestricted = f.lengthSync();
            return false;
          },
        );
        expect(failing.save('New', codeWith(idB)), AiAliasSave.notRestricted);
        expect(lengthWhenRestricted, 0, reason: 'restricted while still empty');
        expect(storeFile().readAsStringSync(), before);
        expect(leftovers(), isEmpty);
        expect(failing.check(), AiAliasSave.notRestricted);
        expect(leftovers(), isEmpty);
      },
    );

    test('the file is restricted to the current user after the first save and after a replace', () {
      store.save('One', codeWith(idA));
      expectRestricted(storeFile());
      store.save('Two', codeWith(idB));
      expectRestricted(storeFile());
    });

    test(
      'a file that already carries explicit entries for SYSTEM and Administrators is left with the current user only',
      skip: Platform.isWindows ? false : 'Windows access lists',
      () {
        // As a file made by an elevated process where nothing is inherited.
        final f = File('${dir.path}/explicit.tmp')..writeAsStringSync('');
        final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
        Process.runSync('$root\\System32\\icacls.exe', [f.path, '/grant', '*S-1-5-18:F', '*S-1-5-32-544:F']);
        expect(restrictToCurrentUser(f), isTrue);
        expectRestricted(f);
      },
    );

    test('a rename while the server has the file open: Windows refuses it, so it is tried again for the window, then busy; nothing is lost', () {
      store.save('One', codeWith(idA));
      final before = storeFile().readAsStringSync();
      final open = storeFile().openSync();
      final quick = AiAliasStore(
        dir,
        renameWindow: const Duration(milliseconds: 200),
      );
      final r = quick.save('Two', codeWith(idB));
      if (Platform.isWindows) {
        expect(
          r,
          AiAliasSave.busy,
          reason: 'a file open without delete sharing blocks the rename',
        );
        expect(storeFile().readAsStringSync(), before);
        expect(leftovers(), isEmpty);
      } else {
        expect(r, AiAliasSave.saved);
      }
      open.closeSync();
      expect(store.save('Two', codeWith(idB)), AiAliasSave.saved);
      expect(store.read().named('Two'), isNotNull);
    });

    test('a rename that meets a sharing violation is tried again: once the server lets go, the save lands', () {
      store.save('One', codeWith(idA));
      final open = storeFile().openSync();
      var retries = 0;
      final patient = AiAliasStore(
        dir,
        renameWindow: const Duration(seconds: 5),
        onRenameRetry: () {
          retries++;
          if (retries == 2) open.closeSync();
        },
      );
      expect(patient.save('Two', codeWith(idB)), AiAliasSave.saved);
      if (Platform.isWindows) {
        expect(retries, 2, reason: 'refused twice, then the handle was closed');
      } else {
        open.closeSync();
      }
      expect(store.read().aliases.map((a) => a.name).toSet(), {'One', 'Two'});
      expect(leftovers(), isEmpty);
    });

    test('a store that cannot be read is not a missing one: nothing is written over it', () {
      // A folder where the file should be: it exists, and reading it fails.
      Directory(storeFile().path).createSync();
      expect(store.read().problem, AiAliasProblem.unreadable);
      expect(store.save('One', codeWith(idA)), AiAliasSave.unreadable);
      expect(FileSystemEntity.isDirectorySync(storeFile().path), isTrue);
      expect(leftovers(), isEmpty);
    });

    test('bytes that are not UTF-8 are unreadable, never read as altered text and written back', () {
      final bytes = [...utf8.encode('{"format":1,"aliases":{"One":{"code":"x","created":"c'), 0xff, ...utf8.encode('"}}}')];
      storeFile().writeAsBytesSync(bytes);
      expect(store.read().problem, AiAliasProblem.unreadable);
      expect(store.save('Two', codeWith(idB)), AiAliasSave.unreadable);
      expect(storeFile().readAsBytesSync(), bytes);
    });

    test('an entry that is not an alias this build can read is kept, and its name is not free', () {
      storeFile().writeAsStringSync(
        jsonEncode({
          'format': 1,
          'aliases': {
            'Number': 5,
            'NoCode': {'created': 'x'},
            'BadCode': {'code': 'not a code', 'created': 'x'},
            'Good': {'code': codeWith(idA), 'created': 'x'},
          },
        }),
      );
      final before = storeFile().readAsStringSync();
      for (final n in ['Number', 'NoCode', 'BadCode']) {
        expect(store.read().has(n), isTrue, reason: n);
        expect(store.save(n, codeWith(idB)), AiAliasSave.kept, reason: n);
      }
      expect(store.read().has('Free'), isFalse);
      expect(storeFile().readAsStringSync(), before, reason: 'nothing was written');
      // Removing by code id or by name leaves them too.
      expect(store.removeByCodeIds({idA}).names, ['Good']);
      final raw = (jsonDecode(storeFile().readAsStringSync()) as Map)['aliases'] as Map;
      expect(raw.keys.toSet(), {'Number', 'NoCode', 'BadCode'});
    });
  });

  group('writers at once', () {
    test(
      'the lock keeps a second writer out until the first has renamed: both aliases are kept',
      () async {
        final path = dir.path;
        Future<AiAliasSave>? second;
        final first = AiAliasStore(
          dir,
          onStep: (s) {
            if (s != 'read') return;
            // Inside the first writer's lock: the second starts in its own isolate.
            second = Isolate.run(
              () =>
                  AiAliasStore(Directory(path))
                      .save('Second', codeWith('1000000000000002')),
            );
            sleep(const Duration(milliseconds: 400));
          },
        );
        expect(first.save('First', codeWith(idA)), AiAliasSave.saved);
        expect(await second, AiAliasSave.saved);
        expect(store.read().aliases.map((a) => a.name).toSet(), {
          'First',
          'Second',
        });
      },
      skip: Platform.isWindows ? false : 'file locks are per process on this platform; the isolates share one',
    );

    test(
      'a lock held past the wait is busy, and nothing changes',
      () {
        store.save('One', codeWith(idA));
        final lock = File(
          '${storeFile().path}.lock',
        ).openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
        addTearDown(lock.closeSync);
        final quick = AiAliasStore(
          dir,
          lockTimeout: const Duration(milliseconds: 100),
        );
        expect(quick.save('Two', codeWith(idB)), AiAliasSave.busy);
        expect(quick.check(), AiAliasSave.busy);
        expect(store.read().aliases.map((a) => a.name), ['One']);
      },
      skip: Platform.isWindows
          ? false
          : 'file locks are per process on this platform',
    );
  });

  group('the folder', () {
    test('is made and restricted by check() on a missing folder, and again by every save', () {
      final calls = <String>[];
      final fresh = Directory('${dir.path}${Platform.pathSeparator}fresh');
      final s = AiAliasStore(
        fresh,
        restrictFolder: (d) {
          calls.add(d.path);
          if (!d.existsSync()) d.createSync(recursive: true);
          return true;
        },
      );
      expect(s.check(), AiAliasSave.saved);
      expect(calls, [fresh.path], reason: 'check restricts the folder it will use');
      expect(s.save('One', codeWith(idA)), AiAliasSave.saved);
      expect(s.save('Two', codeWith(idB)), AiAliasSave.saved);
      expect(calls, hasLength(3), reason: 'every change, not only the first');
    });

    test('a folder that cannot be restricted stops a check and a save, and nothing is written', () {
      final s = AiAliasStore(dir, restrictFolder: (_) => false);
      expect(s.check(), AiAliasSave.notRestricted);
      expect(s.save('One', codeWith(idA)), AiAliasSave.notRestricted);
      expect(storeFile().existsSync(), isFalse);
    });

    test(
      'has mode 700 after check() on a missing folder, and a folder made with another mode is set to it',
      skip: Platform.isWindows ? 'Windows has no modes' : false,
      () {
        final fresh = Directory('${dir.path}/fresh');
        expect(AiAliasStore(fresh).check(), AiAliasSave.saved);
        expect(fresh.statSync().mode & 0x1ff, 448, reason: 'mode 700');
        final loose = Directory('${dir.path}/loose')..createSync();
        Process.runSync('chmod', ['755', loose.path]);
        expect(AiAliasStore(loose).save('One', codeWith(idA)), AiAliasSave.saved);
        expect(loose.statSync().mode & 0x1ff, 448, reason: 'set again, though it existed');
      },
    );
  });

  test('check() is true for a missing store and a usable folder, and leaves nothing behind', () {
    expect(store.check(), AiAliasSave.saved);
    expect(leftovers(), isEmpty);
    expect(
      storeFile().existsSync(),
      isFalse,
      reason: 'a check creates no store',
    );
  });
}

// The file's access list holds only the current user (Windows), or its mode is
// 600 (elsewhere).
void expectRestricted(File f) {
  if (Platform.isWindows) {
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final out =
        '${Process.runSync('$root\\System32\\icacls.exe', [f.path]).stdout}';
    final user = Platform.environment['USERNAME']!;
    final aces = [
      for (final l in out.split(RegExp(r'\r?\n')))
        if (l.contains(':('))
          l.substring(l.indexOf(f.path) == 0 ? f.path.length : 0).trim(),
    ];
    expect(aces, isNotEmpty, reason: out);
    for (final a in aces) {
      expect(
        a.toLowerCase(),
        contains(user.toLowerCase()),
        reason: 'only the current user: $out',
      );
    }
    expect(out, isNot(contains('Everyone')));
    expect(out, isNot(contains('BUILTIN')));
    expect(out, isNot(contains('NT AUTHORITY')));
  } else {
    expect(f.statSync().mode & 0x1ff, 384, reason: 'mode 600');
  }
}
