// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/command_line.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/microsoft.dart' show MicrosoftAddresses;
import 'package:noted_connector/src/onedrive.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_connector/src/tokens.dart';
import 'package:noted_core/noted_core_read.dart' show binderFileName, inboxNewFileBytes;

import 'support/faulty_files.dart';
import 'support/drive_bench.dart';
import 'support/listening.dart';

void main() {
  late Directory temp;
  late String data;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('noted_connector_start');
    data = '${temp.path}/data';
  });
  tearDown(() => temp.deleteSync(recursive: true));

  // The program that runs these tests isn't noted_connector: stop_test.dart has the
  // lock check as it is, in the compiled one.
  Future<bool> isHeld(String path) async => true;

  Future<(int, String, String)> run(List<String> arguments, {Future<bool> Function(String)? isLockHeld}) async {
    final out = StringBuffer(), err = StringBuffer();
    return (await runConnector(arguments, out: out, err: err, environment: const {}, isLockHeld: isLockHeld ?? isHeld), '$out', '$err');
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
    for (final made in [false, true]) {
      if (made) Directory(data).createSync();
      final (code, out, err) = await run(['replace-owner', '--data-dir', data]);
      expect((code, out), (1, ''));
      expect(err, contains('Run "noted_connector init" first.'));
      expect(made ? filesOf(data) : Directory(data).existsSync(), made ? isEmpty : isFalse);
    }
  });

  group('nothing is made, the lock included,', () {
    late String binder;
    setUp(() {
      binder = '${temp.path}/binders/Trips';
      Directory(binder).createSync(recursive: true);
    });
    // Everything under the test's folder, by path.
    Map<String, String> tree() => {
      for (final e in temp.listSync(recursive: true)) e.path.substring(temp.path.length).replaceAll(r'\', '/'): e is File ? e.readAsStringSync() : 'a folder',
    };
    Future<void> refused(List<String> arguments, String says) async {
      final before = tree();
      final (code, out, err) = await run(arguments);
      expect(tree(), before, reason: '$arguments');
      expect((code, out), (1, ''), reason: '$arguments');
      expect(err, contains(says), reason: '$arguments');
    }

    test('by the lock check where there is no lock', () async {
      File('$binder/$binderFileName').writeAsStringSync('{}');
      final before = tree();
      final (code, _, _) = await run(['is-lock-refused', '--data-dir', binder]);
      expect(tree(), before);
      expect(code, 1, reason: 'no lock was refused');
    });

    const inBinder = 'is a binder, or lies in one';
    for (final (what, name) in [
      ('a binder', binderFileName),
      ('a binder whose file is only in the cloud', '.$binderFileName.icloud'),
      ('a folder with a page', 'a000000000000001.canvas'),
      ('a folder with a page that is only in the cloud', '.a000000000000001.canvas.icloud'),
    ]) {
      test('by any command in $what, or in a folder in it', () async {
        File('$binder/$name').writeAsStringSync('{}');
        final serve = ['--binder-root', '${temp.path}/binders', '--public-origin', 'https://noted.example.com', '--port', '0'];
        for (final at in [binder, '$binder/made']) {
          Directory(at).createSync();
          await refused(['--data-dir', at, ...serve], 'There is no store in this folder');
          await refused(['replace-owner', '--data-dir', at], 'There is no store in this folder');
          await refused(['init', '--data-dir', at], inBinder);
        }
        await refused(['init', '--data-dir', '$binder/new/er'], inBinder);
        // Nor with a store in it, from before the binder.
        File('$binder/made/state.v1.jsonl').writeAsStringSync('x');
        await refused(['replace-owner', '--data-dir', '$binder/made'], inBinder);
        await refused(['--data-dir', '$binder/made', ...serve], inBinder);
      });
    }

    for (final name in [binderFileName, '.$binderFileName.icloud']) {
      test('by init under a binder that can\'t be listed, known by $name', () async {
        File('$binder/$name').writeAsStringSync('{}');
        final inside = Directory('$binder/made')..createSync();
        Process.runSync('chmod', ['700', inside.path]);
        Process.runSync('chmod', ['300', binder]);
        addTearDown(() => Process.runSync('chmod', ['700', binder]));
        final (code, out, err) = await run(['init', '--data-dir', inside.path]);
        expect((code, out), (1, ''));
        expect(err, contains(inBinder));
        expect(inside.listSync(), isEmpty);
      }, skip: Platform.isWindows ? 'dart:io has no ACLs' : null);
    }

    test('by init in a folder that holds something else', () async {
      Directory(data).createSync();
      File('$data/letter.txt').writeAsStringSync('x');
      await refused(['init', '--data-dir', data], 'a new or an empty folder');
    });

    test('by the server for a data folder among the binders, or without the binder folder', () async {
      final inside = '${temp.path}/binders/data';
      for (final (at, root, says) in [
        (inside, 'binders', 'The data folder is in the binder folder'),
        (data, 'none', 'There is no binder folder there'),
      ]) {
        await run(['init', '--data-dir', at]);
        File('$at/${DataFolder.lockName}').deleteSync();
        await refused(['--data-dir', at, '--binder-root', '${temp.path}/$root', '--public-origin', 'https://noted.example.com', '--port', '0'], says);
      }
    });

    test('by any command over a store of the older format, or a damaged one, whose lock is gone', () async {
      await run(['init', '--data-dir', data]);
      withStore((s) => s.change('storage', {'kind': 'local'}));
      File('$data/${DataFolder.lockName}').deleteSync();
      final serve = ['--binder-root', '${temp.path}/binders', '--public-origin', 'https://noted.example.com', '--port', '0'];
      for (final (version, at, says) in [
        (1, null, 'This connector store uses an older permission format. Start with a new data folder. Nothing was changed.'),
        (3, null, 'The store is damaged'),
        (1, 2, 'The store is damaged'),
      ]) {
        writeAsVersion(data, 2);
        writeAsVersion(data, version, at: at);
        await refused(['--data-dir', data, ...serve], says);
        await refused(['replace-owner', '--data-dir', data], says);
      }
      File('$data/heads.v1.jsonl').deleteSync();
      await refused(['replace-owner', '--data-dir', data], 'A file of the store is missing');
    });
  });

  test('init can be run again after a disk that was full', () async {
    final folder = DataFolder.open(data, create: true);
    final files = FaultyFiles(folder)..failAt = (operation) => operation.startsWith('create state');
    expect(() => ConnectorStore.create(files), throwsA(isA<FileSystemException>()));
    folder.close();
    expect((await run(['init', '--data-dir', data])).$1, 0);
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

  group('the server', () {
    late String binders;
    setUp(() => Directory(binders = '${temp.path}/binders').createSync());
    List<String> start([Map<String, String?> changes = const {}]) => [
      for (final e in {'data-dir': data, 'binder-root': binders, 'public-origin': 'https://noted.example.com', 'port': '0', ...changes}.entries)
        if (e.value case final value?) ...['--${e.key}', value],
    ];

    test('starts without a key on any output, says which folders it uses, answers on this computer, and stops', () async {
      final key = (await run(['init', '--data-dir', data])).$2.trim();
      final out = StringBuffer(), err = StringBuffer();
      final stop = Completer<void>();
      final ended = runConnector(start(), out: out, err: err, stop: stop.future, isLockHeld: isHeld);
      await untilListening(ended, err);
      expect('$err', allOf(contains('Data folder: ${Directory(data).resolveSymbolicLinksSync()}'), contains('Binder folder: ')));
      expect('$err', contains('Listening on 127.0.0.1 port '));
      final port = RegExp(r'port (\d+)').firstMatch('$err')![1]!;
      final http = HttpClient();
      final request = await http.getUrl(Uri.parse('http://127.0.0.1:$port/.well-known/oauth-protected-resource/mcp'));
      request.headers.set('host', 'noted.example.com');
      expect((await request.close()).statusCode, 200);
      http.close(force: true);
      stop.complete();
      expect(await ended, 0);
      expect('$out', '');
      expect('$err', isNot(contains(key)));
      DataFolder.open(data).close();
    });

    test('with OneDrive: starts, with the app id from the environment and without one, and health finds it', () async {
      await run(['init', '--data-dir', data]);
      for (final id in ['an-app-id', null]) {
        final err = StringBuffer(), stop = Completer<void>();
        final ended = runConnector(
          start({'binder-root': null, 'storage': 'onedrive'}),
          out: StringBuffer(), err: err, stop: stop.future, environment: {'NOTED_MS_CLIENT_ID': ?id}, isLockHeld: isHeld, //
        );
        await untilListening(ended, err);
        expect('$err', contains('Binders: on OneDrive, filing to inboxes off\n'));
        final port = RegExp(r'port (\d+)').firstMatch('$err')![1]!;
        expect((await run(['health', '--port', port])).$1, 0);
        stop.complete();
        expect(await ended, 0);
        expect((await run(['health', '--port', port])).$1, 1, reason: 'nothing answers there now');
        DataFolder.open(data).close();
      }
      expect((await run(['health', '--port', 'x'])).$1, 64);
    });

    test('files on OneDrive only when --onedrive-filing asks for it', () async {
      await run(['init', '--data-dir', data]);
      final err = StringBuffer(), stop = Completer<void>();
      final ended = runConnector(
        ['--onedrive-filing', ...start({'binder-root': null, 'storage': 'onedrive'})],
        out: StringBuffer(), err: err, stop: stop.future, environment: const {}, isLockHeld: isHeld, //
      );
      await untilListening(ended, err);
      expect('$err', contains('Binders: on OneDrive, filing to inboxes on\n'));
      stop.complete();
      expect(await ended, 0);
      for (final wrong in [
        [...start(), '--onedrive-filing'],
        [...start({'binder-root': null, 'storage': 'onedrive'}), '--onedrive-filing', 'yes'],
        [...start({'binder-root': null, 'storage': 'onedrive'}), '--onedrive-filing', '--onedrive-filing'],
        [...start({'binder-root': null, 'storage': 'onedrive'}), '--onedrive-filing-account', 'a' * 64],
        [...start(), '--onedrive-filing-account', 'a' * 64],
        for (final mark in ['', 'a', 'A' * 64, 'a' * 65, 'yes'])
          ['--onedrive-filing', ...start({'binder-root': null, 'storage': 'onedrive'}), '--onedrive-filing-account', mark],
        ['health', '--onedrive-filing'],
        ['init', '--data-dir', '$data-2', '--onedrive-filing'],
      ]) {
        expect(await run(wrong), (64, '', usage), reason: '$wrong');
      }
      DataFolder.open(data).close();
    });

    for (final (how, options, isFiled, line) in [
      ('without --onedrive-filing', (String _) => <String>[], false, 'off'),
      ('with --onedrive-filing', (String _) => ['--onedrive-filing'], true, 'on'),
      ('with --onedrive-filing for this account', (String mark) => ['--onedrive-filing', '--onedrive-filing-account', mark], true, 'on'),
      (
        'with --onedrive-filing for another account',
        (String _) => ['--onedrive-filing', '--onedrive-filing-account', 'a' * 64],
        false,
        'on, but not for the account that is chosen',
      ),
    ]) {
      test('with OneDrive and $how, an AI that may file ${isFiled ? 'files' : 'sends Microsoft no write'}', () async {
        final drive = await DriveBench.start(holding: inboxNewFileBytes());
        addTearDown(drive.close);
        drive.bench.now = DateTime.now().toUtc();
        await drive.restart();
        final ai = await drive.connect();
        final mark = OneDriveStorage.markOf(drive.bench.store.state.oneDrive!.account);
        await drive.bench.stop();
        drive.graph.requests.clear();

        final err = StringBuffer(), stop = Completer<void>();
        final graph = drive.graph.origin;
        final ended = runConnector(
          [...options(mark), ...start({'data-dir': drive.bench.dataPath, 'binder-root': null, 'storage': 'onedrive'})],
          out: StringBuffer(),
          err: err,
          stop: stop.future,
          environment: const {'NOTED_MS_CLIENT_ID': 'app-id'},
          isLockHeld: isHeld,
          addresses: MicrosoftAddresses(graph: graph, authority: graph.resolve('/common')),
          dial: (address, port, host) => Socket.connect('127.0.0.1', graph.port),
        );
        await untilListening(ended, err);
        final program = _Program(int.parse(RegExp(r'port (\d+)').firstMatch('$err')![1]!));
        final (status, _) = await (Client(program)..access = ai.access).call('file_to_inbox', {'text': 'Book the tram.', 'entry_id': 'e1'});
        stop.complete();
        expect(await ended, 0);

        // Nothing but a filing writes.
        expect('$err', contains('filing to inboxes $line\n'));
        expect(status, isFiled ? 'filed' : 'not_filed');
        expect([for (final r in drive.graph.requests) if (r.method != 'GET') r.path], isFiled ? isNotEmpty : isEmpty);
        expect(drive.graph.writes(WriteStep.commit), hasLength(isFiled ? 1 : 0));
      });
    }

    test('does not start on a disk whose lock keeps nobody out, and asks once, while it holds it', () async {
      await run(['init', '--data-dir', data]);
      final before = filesOf(data);
      final asked = <String>[];
      final (code, out, err) = await run(
        start(),
        isLockHeld: (path) async {
          expect(() => DataFolder.open(path), throwsA(isA<DataFolderProblem>()), skip: Platform.isWindows ? null : 'a lock of this process');
          asked.add(path);
          return false;
        },
      );
      expect((code, out), (1, ''));
      expect(err, contains('doesn\'t keep a second noted_connector out'));
      expect(asked, [Directory(data).resolveSymbolicLinksSync()]);
      expect(filesOf(data), before);
      DataFolder.open(data).close();
    });

    test('another process is refused the lock while a server holds it, and gets it after', () async {
      await run(['init', '--data-dir', data]);
      Future<int> ask() async => (await Process.run('dart', ['bin/noted_connector.dart', 'is-lock-refused', '--data-dir', data], runInShell: true)).exitCode;
      final held = DataFolder.open(data);
      expect(await ask(), 0);
      held.close();
      expect(await ask(), 1);
    });

    test('without a store it says which command to run, prints no key and makes nothing', () async {
      for (final made in [false, true]) {
        if (made) Directory(data).createSync();
        final (code, out, err) = await run(start());
        expect((code, out), (1, ''));
        expect(err, contains('Run "noted_connector init" first.'));
        expect(made ? filesOf(data) : Directory(data).existsSync(), made ? isEmpty : isFalse);
      }
    });

    test('refuses a public address that isn\'t a plain https origin, and other wrong options', () async {
      await run(['init', '--data-dir', data]);
      for (final changes in [
        for (final origin in [
          'http://noted.example.com', 'https://noted.example.com/mcp', 'https://u:p@noted.example.com', 'https://noted.example.com?x', //
          'https://noted.example.com#x', 'noted.example.com', null,
        ])
          {'public-origin': origin},
        {'listen': 'localhost'},
        {'port': '70000'},
        {'port': 'x'},
        {'binder-root': null},
        {'binder-root': ''},
        {'storage': 'onedrive'},
        {'binder-root': null, 'storage': 'dropbox'},
        {'more': 'x'},
      ]) {
        final (code, out, err) = await run(start(changes));
        expect((code, out), (64, ''), reason: '$changes');
        expect(err, usage);
      }
    });

    test('refuses a data folder among the binders, a binder folder that isn\'t there, and an address in use', () async {
      await run(['init', '--data-dir', data]);
      expect((await run(start({'binder-root': temp.path}))).$3, contains('The data folder is in the binder folder'));
      expect((await run(start({'binder-root': '${temp.path}/none'}))).$3, contains('no binder folder'));
      final taken = await ServerSocket.bind('127.0.0.1', 0);
      final (code, _, err) = await run(start({'port': '${taken.port}'}));
      expect(code, 1);
      expect(err, contains('Can\'t listen there'));
      await taken.close();
      DataFolder.open(data).close();
    });
  });
}

// The program, listening at [port].
final class _Program extends Site {
  _Program(this.port);

  @override
  final int port;
  @override
  String get ownerKey => throw UnsupportedError('Nobody signs in to it here.');
}
