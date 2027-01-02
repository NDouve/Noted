// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/update/update_feed.dart';
import 'package:noted/src/update/update_run.dart';
import 'package:noted/src/update/update_test_hook.dart';

import 'update_world.dart';

void main() {
  late Directory dir;
  late FakeSystem system;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_update_run');
    system = FakeSystem(dir.path);
    Directory(system.programDirectory!).createSync(recursive: true);
  });
  tearDown(() => dir.delete(recursive: true));

  void marker() => File(joinPath(system.programDirectory!, '.setup-complete')).writeAsStringSync('');

  test('only the installed program with its marker can update', () {
    expect(isInstalledCopy(system), isFalse, reason: 'no marker');
    marker();
    expect(isInstalledCopy(system), isTrue);
    system.runningExe = joinPath(dir.path, 'noted.exe');
    expect(isInstalledCopy(system), isFalse, reason: 'another folder');
  });

  test('a program folder that is a link cannot update', () {
    final real = Directory(joinPath(dir.path, 'elsewhere'))..createSync();
    File(joinPath(real.path, '.setup-complete')).writeAsStringSync('');
    Directory(system.programDirectory!).deleteSync();
    Link(system.programDirectory!).createSync(real.path);
    expect(isInstalledCopy(system), isFalse);
  });

  test('arguments are quoted as the Windows command line reads them', () {
    expect(quoteArgument(r'/NOTEDPID=12'), r'/NOTEDPID=12');
    expect(quoteArgument(r'/NOTEDUPDATE=C:\a b\U'), r'"/NOTEDUPDATE=C:\a b\U"');
    expect(quoteArgument(r'a b\'), r'"a b\\"');
    expect(quoteArgument('a"b'), r'"a\"b"');
  });

  Future<(String, int, String)> attempt() async {
    final folder = joinPath(dir.path, 'a b');
    Directory(folder).createSync();
    final bytes = utf8.encode('setup bytes');
    File(joinPath(folder, 'setup.exe')).writeAsBytesSync(bytes);
    return (folder, bytes.length, hexOf((await Sha256().hash(bytes)).bytes));
  }

  test('the setup is started in U with the fixed command line while held', () async {
    final (folder, size, sha256) = await attempt();
    final started = await startCheckedSetup(system, folder: folder, size: size, sha256: sha256, wanted: () => true);
    expect(started, isNotNull);
    final start = system.starts.single;
    final program = joinPath(folder, 'setup.exe');
    expect((start.program, start.folder), (program, folder));
    expect(start.line, '"$program" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART "/NOTEDUPDATE=$folder" /NOTEDPID=4242');
    final process = system.processes.single;
    expect(started!.ended, isFalse);
    expect((system.held.single.releases, process.releases), (0, 0), reason: 'held while it runs');
    process.ended = true;
    expect((started.ended, started.ended), (true, true));
    expect((system.held.single.releases, process.releases), (1, 1));
  });

  test('a setup changed after the download is not started', () async {
    final (folder, size, sha256) = await attempt();
    system.beforeHold = (path) => File(path).writeAsStringSync('setup BYTES');
    await expectLater(
      startCheckedSetup(system, folder: folder, size: size, sha256: sha256, wanted: () => true),
      throwsA(isA<SetupChanged>()),
    );
    expect(system.starts, isEmpty);
    expect(system.held.single.releases, 1);
  });

  test('earlier attempts are cleared, but none while a previous version is set aside', () {
    final r = system.updateDirectory!;
    final old = joinPath(r, '0' * 32);
    final kept = joinPath(r, '1' * 32);
    for (final folder in [old, kept, joinPath(r, 'other')]) {
      Directory(folder).createSync(recursive: true);
      File(joinPath(folder, 'setup.exe')).writeAsStringSync('');
    }
    File(joinPath(kept, 'mine.txt')).writeAsStringSync('');
    final previous = Directory(joinPath(parentOf(system.programDirectory!), 'Noted.previous'))..createSync();
    newAttemptFolder(system);
    expect(Directory(old).existsSync(), isTrue);
    previous.deleteSync();
    final u = newAttemptFolder(system);
    expect(u.split(Platform.pathSeparator).last, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(Directory(old).existsSync(), isFalse);
    expect(File(joinPath(kept, 'setup.exe')).existsSync(), isFalse);
    expect(File(joinPath(kept, 'mine.txt')).existsSync(), isTrue);
    expect(File(joinPath(joinPath(r, 'other'), 'setup.exe')).existsSync(), isTrue);
  });

  test('an attempt whose setup cannot be deleted keeps its cancel and the rest, until it can', () {
    final old = joinPath(system.updateDirectory!, '0' * 32);
    final setup = joinPath(old, 'setup.exe');
    // A folder with something in it can't be deleted as a file can't that runs.
    Directory(setup).createSync(recursive: true);
    File(joinPath(setup, 'held')).writeAsStringSync('');
    for (final name in ['cancel', 'closing', 'ready']) {
      File(joinPath(old, name)).writeAsStringSync('');
    }
    newAttemptFolder(system);
    expect(
      [for (final e in Directory(old).listSync()) e.path.split(Platform.pathSeparator).last]..sort(),
      ['cancel', 'closing', 'ready', 'setup.exe'],
    );
    Directory(setup).deleteSync(recursive: true);
    File(setup).writeAsStringSync('');
    newAttemptFolder(system);
    expect(Directory(old).existsSync(), isFalse);
  });

  test('R that is a link is refused', () {
    Directory(joinPath(dir.path, 'Noted')).createSync();
    final real = Directory(joinPath(dir.path, 'elsewhere'))..createSync();
    Link(system.updateDirectory!).createSync(real.path);
    expect(() => newAttemptFolder(system), throwsA(isA<FileSystemException>()));
    expect(real.listSync(), isEmpty);
  });

  test('a small JSON file is ASCII whatever the path holds', () {
    final text = asciiJson({'cover': r'C:\Fach\Büro'});
    expect(text.codeUnits.every((c) => c < 128), isTrue);
    expect(jsonDecode(text), {'cover': r'C:\Fach\Büro'});
  });

  test('the test define names a key and a loopback address, nothing else', () {
    final key = base64.encode(List.filled(32, 7));
    expect(parseUpdateTest('$key|http://127.0.0.1:8080')!.base.port, 8080);
    for (final bad in [
      '',
      key,
      '$key|https://api.github.com',
      '$key|http://example.org',
      'PLACEHOLDER|http://127.0.0.1:1',
    ]) {
      expect(parseUpdateTest(bad), isNull, reason: bad);
    }
  });
}
