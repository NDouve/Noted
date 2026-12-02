// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// dropVerified's final read seen from another process: a child `dart` process
// rewrites (or locks) the drop at a fixed point, through a file handshake. A
// pass shows the check works across processes at that point, not exclusion in
// the last microseconds before the unlink (0131's limit stands).

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// Waits for `<dir>/<name>` to appear; the child's side of the handshake.
const String _child = r'''
import 'dart:io';

Future<void> waitFor(String path) async {
  for (var i = 0; i < 2000; i++) {
    if (File(path).existsSync()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  exit(3);
}

Future<void> main(List<String> args) async {
  final mode = args[0];
  final dir = args[1];
  await waitFor('$dir/go');
  final target = File(File('$dir/go').readAsStringSync().trim());
  if (mode == 'rewrite') {
    final time = target.lastModifiedSync();
    target.writeAsBytesSync([9, 9, 9]);
    target.setLastModifiedSync(time);
    File('$dir/done').writeAsStringSync('1');
  } else {
    final hold = target.openSync()..lockSync(FileLock.exclusive);
    File('$dir/done').writeAsStringSync('1');
    await waitFor('$dir/release');
    hold.closeSync();
  }
}
''';

Future<bool> _haveDart() async {
  try {
    final r = await Process.run('dart', ['--version'], runInShell: true);
    return r.exitCode == 0;
  } on Object {
    return false;
  }
}

void main() {
  late Directory dir;
  late String script;
  var dart = false;

  setUpAll(() async => dart = await _haveDart());
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_extproc');
    script = '${dir.path}${Platform.pathSeparator}child.dart';
    File(script).writeAsStringSync(_child);
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } on Object {
      // A child may still hold a file for a moment.
    }
  });

  String p(String n) => '${dir.path}${Platform.pathSeparator}$n';
  Future<void> waitFor(String path) async {
    for (var i = 0; i < 2000; i++) {
      if (File(path).existsSync()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('timed out waiting for $path');
  }

  Future<Process> startChild(String mode) async {
    final c = await Process.start('dart', [script, mode, dir.path], runInShell: true);
    unawaited(c.stdout.drain<void>());
    unawaited(c.stderr.drain<void>());
    return c;
  }

  List<List<int>> bytesOfAll() => [
    for (final f in dir.listSync().whereType<File>())
      if (!f.path.endsWith('.dart') && f.uri.pathSegments.last.startsWith('a'))
        f.readAsBytesSync(),
  ];

  for (final byIdentity in [false, true]) {
    test(
      'another process rewrites the drop, equal length, time put back: kept '
      '(${byIdentity ? 'identity' : 'bytes'})',
      () async {
        if (!dart) markTestSkipped('no dart on PATH');
        if (!dart) return;
        File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
        final child = await startChild('rewrite');
        final r = await deleteFileIfMatches(
          p('a.bin'),
          bytes: byIdentity ? null : [1, 2, 3],
          identity: byIdentity ? ContentIdentity.ofBytes([1, 2, 3]) : null,
          afterFinalRead: (drop) async {
            File(p('go')).writeAsStringSync(drop);
            await waitFor(p('done'));
          },
        );
        expect(await child.exitCode, 0);
        expect(r.deleted, isFalse);
        expect(bytesOfAll(), [
          [9, 9, 9],
        ]);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  test(
    'another process holds the drop without sharing: kept or failed, never deleted',
    () async {
      if (!dart) markTestSkipped('no dart on PATH');
      if (!dart) return;
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final child = await startChild('hold');
      Object? error;
      DeleteResult? r;
      try {
        r = await deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          beforeFinalCheck: (drop) async {
            File(p('go')).writeAsStringSync(drop);
            await waitFor(p('done'));
          },
        );
      } on Object catch (e) {
        error = e;
      }
      File(p('release')).writeAsStringSync('1');
      expect(await child.exitCode, 0);
      expect(r?.deleted ?? false, isFalse, reason: '$error');
      expect(bytesOfAll(), [
        [1, 2, 3],
      ]);
    },
    skip: Platform.isWindows ? false : 'a lock without sharing is Windows-only',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
