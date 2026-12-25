// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/command_line.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_connector/src/tokens.dart';

import 'support/faulty_files.dart';

void main() {
  late Directory temp;
  late String data;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('noted_connector_start');
    data = '${temp.path}/data';
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<(int, String, String)> run(List<String> arguments) async {
    final out = StringBuffer(), err = StringBuffer();
    return (await runConnector(arguments, out: out, err: err), '$out', '$err');
  }

  T withStore<T>(T Function(ConnectorStore store) use) {
    final folder = DataFolder.open(data);
    try {
      return use(ConnectorStore.open(StoreFiles(folder)));
    } finally {
      folder.close();
    }
  }

  test('init prints the owner key once on standard output, and the store keeps only its hash', () async {
    final (code, out, err) = await run(['init', '--data-dir', data]);
    expect(code, 0);
    final key = out.trim();
    expect(key, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(out, '$key\n', reason: 'the key and nothing else');
    expect(err, isNot(contains(key)));
    expect(err, contains('Data folder: '));
    expect(withStore((s) => s.state.ownerHash), hashOf(key));
    expect(filesOf(data).values.join(), isNot(contains(key)));
  });

  test('init never replaces a store', () async {
    await run(['init', '--data-dir', data]);
    final before = filesOf(data);
    final (code, out, err) = await run(['init', '--data-dir', data]);
    expect((code, out), (1, ''));
    expect(err, contains('replace-owner'));
    expect(filesOf(data), before);
  });

  test('replace-owner prints a new key once; the old one is gone and the rest stays', () async {
    final first = (await run(['init', '--data-dir', data])).$2.trim();
    final salt = withStore((s) {
      s.change('callback', {'uri': 'https://example.com/callback'});
      return s.state.salt;
    });
    final (code, out, _) = await run(['replace-owner', '--data-dir', data]);
    expect(code, 0);
    expect(out.trim(), isNot(first));
    withStore((s) {
      expect(s.state.ownerHash, hashOf(out.trim()));
      expect(s.state.salt, salt);
      expect(s.state.callbacks, ['https://example.com/callback']);
    });
  });

  test('replace-owner without a store says which command to run and makes nothing', () async {
    final (code, out, err) = await run(['replace-owner', '--data-dir', data]);
    expect((code, out), (1, ''));
    expect(err, contains('noted_connector init'));
    expect(Directory(data).existsSync(), isFalse);
  });

  test('both commands are refused while a server holds the folder', () async {
    await run(['init', '--data-dir', data]);
    final held = DataFolder.open(data);
    final before = filesOf(data);
    for (final command in ['init', 'replace-owner']) {
      final (code, out, err) = await run([command, '--data-dir', data]);
      expect((code, out), (1, ''), reason: command);
      expect(err, contains('in use'));
    }
    expect(filesOf(data), before);
    held.close();
    expect((await run(['replace-owner', '--data-dir', data])).$1, 0);
  });

  test('another process that holds the lock is seen', () async {
    await run(['init', '--data-dir', data]);
    final other = await Process.start('dart', ['test/support/hold_lock.dart', '$data/${DataFolder.lockName}'], runInShell: true);
    final held = await other.stdout.map(String.fromCharCodes).firstWhere((t) => t.contains('held'), orElse: () => '');
    expect(held, contains('held'));
    try {
      expect(() => DataFolder.open(data), throwsA(isA<DataFolderProblem>()));
    } finally {
      await other.stdin.close();
      await other.exitCode;
    }
    DataFolder.open(data).close();
  });

  test('a wrong command line prints how to start it, and exits with an error', () async {
    for (final args in [
      <String>[],
      ['init'],
      ['init', '--data-dir'],
      ['init', '--data-dir', data, '--extra', 'x'],
      ['start-it', '--data-dir', data],
      ['init', '--data-dir', data, '--data-dir', data],
    ]) {
      final (code, out, err) = await run(args);
      expect((code, out), (64, ''), reason: '$args');
      expect(err, contains('noted_connector init --data-dir'));
    }
  });

  test('a link in the data folder, or the folder being one, is refused', () async {
    await run(['init', '--data-dir', data]);
    // A junction on Windows, a symbolic link elsewhere: neither needs rights.
    void link(String at, String target) => Platform.isWindows
        ? Process.runSync('cmd', ['/c', 'mklink', '/J', at.replaceAll('/', r'\'), target.replaceAll('/', r'\')])
        : Link(at).createSync(target);
    final other = Directory('${temp.path}/other')..createSync();
    link('${temp.path}/linked', data);
    expect(() => DataFolder.open('${temp.path}/linked'), throwsA(isA<DataFolderProblem>()));
    link('$data/elsewhere', other.path);
    expect(() => DataFolder.open(data), throwsA(isA<DataFolderProblem>()));
  });

  test('macOS and Linux: made 0700 and 0600, and refused when others can open one', () async {
    await run(['init', '--data-dir', data]);
    await run(['replace-owner', '--data-dir', data]);
    int mode(String path) => FileStat.statSync(path).mode & 0x1ff;
    expect(mode(data), 0x1c0);
    for (final f in Directory(data).listSync()) {
      expect(mode(f.path), 0x180, reason: f.path);
    }
    Process.runSync('chmod', ['640', '$data/state.v1.jsonl']);
    expect(() => DataFolder.open(data), throwsA(isA<DataFolderProblem>()));
    Process.runSync('chmod', ['600', '$data/state.v1.jsonl']);
    Process.runSync('chmod', ['750', data]);
    expect(() => DataFolder.open(data), throwsA(isA<DataFolderProblem>()));
  }, skip: Platform.isWindows ? 'dart:io has no ACLs' : null);
}
