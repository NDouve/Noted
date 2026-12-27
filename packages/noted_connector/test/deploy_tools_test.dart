// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/microsoft.dart' show FileTokenStore;
import 'package:noted_connector/src/store.dart';

import '../tool/look.dart';
import '../tool/store.dart';
import 'support/drive_bench.dart';

/// The bytes of every file in [dir], by path.
Map<String, String> filesOf(String dir) => {
  for (final f in Directory(dir).listSync(recursive: true).whereType<File>()) f.path: base64.encode(f.readAsBytesSync()),
};

void main() {
  (int, String, String) store(List<String> arguments) {
    final out = StringBuffer(), err = StringBuffer();
    return (runStore(arguments, out: out, err: err), '$out', '$err');
  }

  group('store account', () {
    test('tells the account of a connector that runs, without its name, and changes nothing', () async {
      final d = await DriveBench.start();
      addTearDown(d.close);
      final (code, mark, _) = store(['account', d.bench.dataPath]);
      expect(code, 0);
      expect(mark.trim(), matches(RegExp(r'^[0-9a-f]{16,}$')));
      expect(store(['account', d.bench.dataPath]).$2, mark);
      expect((await d.ai.call('list_pages')).$1, 'ok', reason: 'it still runs');

      d.microsoft.account = 'account-2';
      await d.press('microsoft-signout');
      expect(store(['account', d.bench.dataPath]).$1, 3);
      await d.signIn();
      expect(store(['account', d.bench.dataPath]).$2, isNot(mark));

      await d.bench.stop();
      final before = filesOf(d.bench.dataPath);
      expect(store(['account', d.bench.dataPath]).$1, 0);
      expect(filesOf(d.bench.dataPath), before);
    });

    test('tells an account that is only remembered from one with a sign-in', () async {
      final d = await DriveBench.start();
      addTearDown(d.close);
      final (_, mark, _) = store(['account', d.bench.dataPath]);
      // The owner takes the access back at Microsoft; the next use meets it.
      d.microsoft.renewError = 'invalid_grant';
      d.microsoft.graph.expectedToken = 'another';
      d.clock.time = d.clock.time.add(const Duration(hours: 2));
      expect(store(['account', d.bench.dataPath]), (0, mark, ''), reason: 'nothing has met it');
      expect((await d.ai.call('list_pages')).$1, 'storage_unavailable');
      expect(store(['account', d.bench.dataPath]), (4, mark, ''));
      d.microsoft.renewError = null;
      await d.signIn();
      expect(store(['account', d.bench.dataPath]), (0, mark, ''));
      File('${d.bench.dataPath}/${FileTokenStore.name}').writeAsStringSync('{');
      expect(store(['account', d.bench.dataPath]), (4, mark, ''));
    });

    test('says what is wrong with a folder that has no store, or a damaged one', () {
      final temp = Directory.systemTemp.createTempSync('noted_store_tool');
      addTearDown(() => temp.deleteSync(recursive: true));
      expect(store(['account', temp.path]), (1, '', 'There is no store in this folder.\n'));
      expect(store(['x']).$1, 64);
      final folder = DataFolder.open('${temp.path}/data', create: true);
      ConnectorStore.create(StoreFiles(folder));
      folder.close();
      expect(store(['account', folder.path]).$1, 3);
      final journal = File('${folder.path}/state.v1.jsonl');
      journal.writeAsStringSync(journal.readAsStringSync().replaceFirst('{', '{"x":1,'));
      final (code, _, why) = store(['account', folder.path]);
      expect(code, 1);
      expect(why, isNotEmpty);
    });
  });

  // An app asks to be let in with the address [uri]: its answer's status.
  Future<int> registers(DriveBench d, String uri) async =>
      (await d.bench.postJson('/register', {'client_name': 'Helper', 'redirect_uris': [uri], 'token_endpoint_auth_method': 'none'})).status;

  test('store forget ends all access of a backup, also one from before the last renewal', () async {
    final d = await DriveBench.start();
    addTearDown(d.close);
    final data = d.bench.dataPath;
    expect((await d.ai.call('list_pages')).$1, 'ok');
    const helper = 'https://helper.example.com/callback';
    await d.press('callback', {'uri': helper});
    expect(await registers(d, helper), 201);
    final state = d.bench.store.state;
    expect([state.connections, state.defaults, state.oneDrive!.isSignedIn], [isNotEmpty, isNotEmpty, true]);
    expect(state.callbacks, [helper]);
    await d.bench.stop();
    expect(File('$data/${FileTokenStore.name}').existsSync(), isTrue);
    expect(Directory('$data/${DataFolder.cacheName}').existsSync(), isTrue);

    expect(store(['forget', data]), (0, '', ''));
    // A stop in the middle is put right by doing it again.
    expect(store(['forget', data]), (0, '', ''));

    expect(File('$data/${FileTokenStore.name}').existsSync(), isFalse);
    expect(Directory('$data/${DataFolder.cacheName}').existsSync(), isFalse);
    expect(store(['account', data]).$1, 3);
    await d.bench.restart();
    final now = d.bench.store.state;
    expect(now.callbacks, isEmpty);
    expect(await registers(d, helper), isNot(201));
    expect([now.connections, now.defaults, now.oneDrive?.isSignedIn ?? false], [isEmpty, isEmpty, false]);
    expect((await d.ai.send({'id': 1, 'method': 'tools/list'})).status, 401);
    await expectLater(Owner(d.bench).signIn(), throwsStateError);
  });

  group('look', () {
    Future<(int, String)> look(List<String> arguments, {int? to, Object? failing}) async {
      final client = HttpClient();
      // In place of the way through the internet: a connection in the clear.
      if (to != null || failing != null) {
        client.connectionFactory = (uri, _, _) => failing != null ? throw failing : Socket.startConnect('127.0.0.1', to!);
      }
      final out = StringBuffer();
      return (await runLook(arguments, client, out: out), '$out'.trim());
    }

    Future<int> server(int status, [Object? Function(String path)? answer]) async {
      final s = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => s.close(force: true));
      s.listen((r) async {
        r.response
          ..statusCode = status
          ..write(answer == null ? 'hello' : jsonEncode(answer(r.uri.path)));
        await r.response.close();
      });
      return s.port;
    }

    Future<int> closed() async {
      final s = await ServerSocket.bind('127.0.0.1', 0);
      final port = s.port;
      await s.close();
      return port;
    }

    late Bench bench;
    setUp(() async => bench = await Bench.start());
    tearDown(() => bench.dispose());

    test('local: the connector, with its own address only', () async {
      final port = bench.port;
      expect(await look(['local', '$port', origin]), (0, 'The connector answers on this computer, at 127.0.0.1:$port.'));
      expect(await look(['local', '$port', 'https://other.example.com']), (
        1,
        'The connector answers at 127.0.0.1:$port, but it is set to another address than https://other.example.com.',
      ));
      final other = await server(200);
      expect(await look(['local', '$other', origin]), (1, 'Something else than the connector answers at 127.0.0.1:$other (HTTP 200).'));
      final none = await closed();
      expect(await look(['local', '$none', origin]), (1, 'The connector doesn\'t answer at 127.0.0.1:$none.'));
    });

    test('tunnel: connected or not', () async {
      const down = 'The tunnel isn\'t connected to Cloudflare. Check this computer\'s internet connection and the tunnel\'s token.';
      expect(await look(['tunnel', '127.0.0.1:${await server(200)}']), (0, 'The tunnel is connected to Cloudflare.'));
      expect(await look(['tunnel', '127.0.0.1:${await server(503)}']), (1, down));
      expect(await look(['tunnel', '127.0.0.1:${await closed()}']), (1, down));
    });

    test('public: the way there, the certificate, and that it is this connector', () async {
      expect(await look(['public', origin], to: bench.port), (0, 'The public address leads to the connector, with a valid certificate: $origin'));
      Future<void> says(String what, {int? to, Object? failing, String at = origin}) async {
        final (code, said) = await look(['public', at], to: to, failing: failing);
        expect(code, 1);
        expect(said, contains(what));
      }

      await says('the Host header is changed on the way', to: bench.port, at: 'https://other.example.com');
      await says('answers, but not with the connector (HTTP 502)', to: await server(502));
      await says('a connector that is set to another address than $origin', to: await server(200, (_) => {'resource': 'https://a.example.com/mcp'}));
      await says('The certificate of $origin isn\'t valid.', failing: const HandshakeException('x'));
      await says('isn\'t known in DNS yet', failing: const SocketException('Failed host lookup: \'x\''));
      await says('can\'t be reached', failing: const SocketException('refused'));
    });

    test('anything else shows how it is used', () async {
      expect((await look([])).$1, 64);
      expect((await look(['local'])).$1, 64);
    });
  });
}
