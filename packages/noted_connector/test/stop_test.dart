// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/data_folder.dart';

import 'support/bench.dart';
import 'support/faulty_files.dart';

void main() {
  group('once a stop starts', () {
    late Bench bench;
    late Owner owner;
    late Client client;
    late Completer<void> reached, go;
    setUp(() async {
      bench = await Bench.start();
      owner = Owner(bench);
      await owner.signIn();
      await owner.act('storage', {'kind': 'local'});
      await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'});
      client = Client(bench);
      await client.connect(owner.browser);
      reached = Completer();
      go = Completer();
    });
    tearDown(() => bench.dispose());

    // The three requests that wait on something before they write: a change of
    // the setup, a read (its log line) and a filing.
    final requests = <String, Future<Object?> Function()>{
      'a change of the setup': () {
        bench.derive = (phrase, salt) async {
          reached.complete();
          await go.future;
          return Bench.quickKey(phrase, salt);
        };
        return owner.act('bind', {'binder': 'b1', 'phrase': 'p', 'fallback': 'nothing'});
      },
      for (final (tool, arguments) in [
        ('read_page', {'page_id': lisbon}),
        ('file_to_inbox', {'text': 'x', 'entry_id': 'e'}),
      ])
        tool: () {
          bench.storage.onRead = () async {
            reached.complete();
            await go.future;
          };
          return client.call(tool, arguments);
        },
    };

    for (final MapEntry(key: name, value: send) in requests.entries) {
      test('$name that is under way writes nothing, and the lock is held until it has ended', () async {
        unawaited(send().then<void>((_) {}, onError: (_) {}));
        await reached.future;
        final before = filesOf(bench.dataPath);
        var stopped = false;
        final stopping = bench.stop().then((_) => stopped = true);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        // The setup waits for a derivation only, which the stop ends.
        if (name != 'a change of the setup') expect(stopped, isFalse, reason: 'it still runs');
        go.complete();
        await stopping;
        await pumpEventQueue();
        expect(filesOf(bench.dataPath), before);
        expect(bench.inbox.writes, 0);
      });

      test('$name that never ends is left behind and can\'t touch the folder', () async {
        unawaited(send().then<void>((_) {}, onError: (_) {}));
        await reached.future;
        final before = filesOf(bench.dataPath);
        await bench.stop(grace: const Duration(milliseconds: 50));
        // Another server may have the folder now.
        final next = DataFolder.open(bench.dataPath);
        go.complete();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(filesOf(bench.dataPath), before);
        expect(bench.inbox.writes, 0);
        next.close();
      });
    }
  });

  test('every operation of a stopped store that writes, and every one on a closed folder, is refused', () {
    final temp = Directory.systemTemp.createTempSync('noted_connector_stopped');
    addTearDown(() => temp.deleteSync(recursive: true));
    final folder = DataFolder.open('${temp.path}/data', create: true);
    final files = StoreFiles(folder)..create('a.new', [1]);
    final before = filesOf(folder.path);
    final writes = <String, void Function()>{
      'create': () => files.create('b', [1]),
      'append': () => files.append('a.new', [1]),
      'replace': () => files.replace('a.new', 'c'),
      'dropTemporary': () => files.dropTemporary('a.new'),
    };
    files.stopWriting();
    expect(files.read('a.new'), [1]);
    for (final w in writes.entries) {
      expect(w.value, throwsA(isA<FileSystemException>()), reason: w.key);
    }
    folder.close();
    // One that wasn't told of the stop.
    final late = StoreFiles(folder);
    for (final w in {
      'create': () => late.create('b', [1]),
      'append': () => late.append('a.new', [1]),
      'replace': () => late.replace('a.new', 'c'),
      'dropTemporary': () => late.dropTemporary('a.new'),
      'read': () => late.read('a.new'),
      'tail': () => late.tail('a.new', 1),
      'exists': () => late.exists('a.new'),
    }.entries) {
      expect(w.value, throwsA(isA<FileSystemException>()), reason: w.key);
    }
    expect(filesOf(folder.path), before);
  });

  group('the executable', () {
    late Directory temp;
    late String program;
    setUpAll(() async {
      temp = Directory.systemTemp.createTempSync('noted_connector_process');
      program = '${temp.path}${Platform.pathSeparator}noted_connector.exe';
      final made = await Process.run('dart', ['compile', 'exe', 'bin/noted_connector.dart', '-o', program], runInShell: true);
      expect(made.exitCode, 0, reason: '${made.stdout}${made.stderr}');
      if (Platform.isWindows) {
        // No dialog, whatever goes wrong: a program inherits this from the one
        // that starts it. And only an image for this machine is started.
        DynamicLibrary.open('kernel32.dll').lookupFunction<Uint32 Function(Uint32), int Function(int)>('SetErrorMode')(0x8003);
        final bytes = File(program).readAsBytesSync();
        final header = ByteData.sublistView(bytes), at = header.getUint32(0x3c, Endian.little);
        expect(latin1.decode(bytes.sublist(0, 2)) + latin1.decode(bytes.sublist(at, at + 4)), 'MZPE\x00\x00');
        expect(header.getUint16(at + 4, Endian.little), Abi.current() == Abi.windowsArm64 ? 0xaa64 : 0x8664);
      }
    });
    tearDownAll(() => temp.deleteSync(recursive: true));

    Future<Process> start(List<String> arguments) async {
      final p = await Process.start(program, arguments);
      addTearDown(p.kill);
      return p;
    }

    List<String> serve(String data) => [
      '--data-dir', data, '--binder-root', '${temp.path}/binders', '--public-origin', 'https://noted.example.com', '--port', '0', //
    ];
    const soon = Duration(seconds: 20);

    test('ends by itself when it can\'t start, before and after it holds the folder', () async {
      Directory('${temp.path}/binders').createSync();
      final none = await start(serve('${temp.path}/none'));
      expect(await none.exitCode.timeout(soon), 1);
      final made = await start(['init', '--data-dir', '${temp.path}/damaged']);
      expect(await made.exitCode.timeout(soon), 0);
      File('${temp.path}/damaged/heads.v1.jsonl').writeAsStringSync('x\n');
      final damaged = await start(serve('${temp.path}/damaged'));
      expect(await damaged.exitCode.timeout(soon), 1);
      // The usage is longer than what a pipe of Windows holds: unread, it would wait.
      final wrong = await start(['--data-dir', 'x']);
      unawaited(wrong.stderr.drain<void>());
      expect(await wrong.exitCode.timeout(soon), 64);
    });

    for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
      test('stops at $signal and gives the folder back', () async {
        Directory('${temp.path}/binders').createSync();
        final data = '${temp.path}/data$signal';
        expect(await (await start(['init', '--data-dir', data])).exitCode.timeout(soon), 0);
        final p = await start(serve(data));
        await p.stderr.transform(utf8.decoder).transform(const LineSplitter()).firstWhere((l) => l.startsWith('Listening')).timeout(soon);
        expect(p.kill(signal), isTrue);
        expect(await p.exitCode.timeout(soon), 0);
        DataFolder.open(data).close();
      }, skip: Platform.isWindows ? 'Windows can\'t send another process a signal' : null);
    }
  });
}
