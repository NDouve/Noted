// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/install_id.dart';

final _hex32 = RegExp(r'^[0-9a-f]{32}$');

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('noted-install-id'));
  tearDown(() => root.deleteSync(recursive: true));

  File idFile() => File('${root.path}/cache/install-id');

  test('it is null until loaded', () {
    expect(InstallId(directory: Directory('${root.path}/cache')).value, isNull);
  });

  test('made once: 32 lowercase hex, written, no temporary file left', () {
    final id = InstallId(directory: Directory('${root.path}/cache'));
    final v = id.load();
    expect(v, matches(_hex32));
    expect(id.value, v);
    expect(idFile().readAsStringSync(), v);
    expect(File('${idFile().path}.tmp').existsSync(), isFalse);
  });

  test('reused by the next run', () {
    final first = InstallId(directory: Directory('${root.path}/cache')).load();
    final second = InstallId(directory: Directory('${root.path}/cache')).load();
    expect(second, first);
  });

  test('two installs make different ids', () {
    final a = InstallId(directory: Directory('${root.path}/a')).load();
    final b = InstallId(directory: Directory('${root.path}/b')).load();
    expect(a, isNot(b));
  });

  for (final damaged in ['', 'short', 'A' * 32, '${'a' * 31}g', '${'a' * 32}\nmore']) {
    test('replaced when damaged: "${damaged.replaceAll('\n', r'\n')}"', () {
      Directory('${root.path}/cache').createSync();
      idFile().writeAsStringSync(damaged);
      final v = InstallId(directory: Directory('${root.path}/cache')).load();
      expect(v, matches(_hex32));
      expect(idFile().readAsStringSync(), v);
    });
  }

  test('unreadable (a folder in its place): an id for this run, the folder untouched', () {
    Directory('${root.path}/cache/install-id').createSync(recursive: true);
    final a = InstallId(directory: Directory('${root.path}/cache')).load();
    expect(a, matches(_hex32));
    expect(FileSystemEntity.isDirectorySync(idFile().path), isTrue);
    final b = InstallId(directory: Directory('${root.path}/cache')).load();
    expect(b, isNot(a), reason: 'nothing was saved, so the next run makes another');
  });

  test('a leftover install-id.tmp is overwritten, and no .tmp remains', () {
    Directory('${root.path}/cache').createSync();
    File('${idFile().path}.tmp').writeAsStringSync('stale');
    final v = InstallId(directory: Directory('${root.path}/cache')).load();
    expect(idFile().readAsStringSync(), v);
    expect(File('${idFile().path}.tmp').existsSync(), isFalse);
  });

  test('a valid id with a trailing newline is accepted as it is (load trims)', () {
    Directory('${root.path}/cache').createSync();
    final id = 'ab12' * 8;
    idFile().writeAsStringSync('$id\r\n');
    expect(InstallId(directory: Directory('${root.path}/cache')).load(), id);
  });

  group('the call order in main.dart', () {
    String code() => File('lib/main.dart')
        .readAsStringSync()
        .split(RegExp(r'\r?\n'))
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');

    test('appInstallId.load() runs inside the onOwned passed to openWhenOwned', () {
      final src = code();
      final open = src.indexOf('await openWhenOwned(');
      final onOwned = src.indexOf('onOwned: () {', open);
      final load = src.indexOf('appInstallId.load()', open);
      final start = src.indexOf('startOwned(cleaner:', onOwned);
      expect(open, greaterThan(0));
      expect(onOwned, greaterThan(open));
      expect(load, greaterThan(onOwned), reason: 'the load is in the onOwned closure');
      expect(load, lessThan(start), reason: 'before anything else that starts when owned');
    });

    test('openWhenOwned calls onOwned before the first load', () {
      final src = code();
      final fn = src.indexOf('Future<({AiRunningLock? lock, AiLinkServer? link})> openWhenOwned(');
      final owned = src.indexOf('onOwned?.call()', fn);
      final load = src.indexOf('notebook.loadChecked()', fn);
      expect(fn, greaterThan(0));
      expect(owned, greaterThan(fn));
      expect(load, greaterThan(owned));
    });
  });

  test('not writable: the id lives in memory for this run', () {
    // The cache folder's name is taken by a file.
    File('${root.path}/cache').writeAsStringSync('x');
    final id = InstallId(directory: Directory('${root.path}/cache'));
    final v = id.load();
    expect(v, matches(_hex32));
    expect(id.load(), v, reason: 'the same for the whole run');
    expect(File('${root.path}/cache').readAsStringSync(), 'x');
  });

  test('Windows without LOCALAPPDATA: in memory only, nothing written', () {
    final id = InstallId(directory: Directory('${root.path}/cache'), environment: const {}, windows: true);
    expect(id.load(), matches(_hex32));
    expect(Directory('${root.path}/cache').existsSync(), isFalse);
  });

  test('Windows with LOCALAPPDATA: written', () {
    final id = InstallId(
      directory: Directory('${root.path}/cache'),
      environment: const {'LOCALAPPDATA': r'C:\Local'},
      windows: true,
    );
    expect(id.load(), idFile().readAsStringSync());
  });
}
