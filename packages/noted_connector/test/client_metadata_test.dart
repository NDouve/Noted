// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/client_metadata.dart';
import 'package:noted_connector/src/outgoing.dart';
import 'package:noted_connector/src/clients.dart';

const _id = 'https://client.example.com/oauth/metadata';

void main() {
  late HttpServer documents;
  late Future<void> Function(HttpRequest r) serve;
  late List<InternetAddress> dialled;

  setUp(() async {
    dialled = [];
    serve = (r) async {
      r.response.write(
        jsonEncode({
          'client_id': _id,
          'client_name': 'Claude',
          'redirect_uris': [claudeCallback],
        }),
      );
      await r.response.close();
    };
    documents = await HttpServer.bind('127.0.0.1', 0);
    documents.listen((r) => unawaited(serve(r).catchError((Object _) {})));
  });
  tearDown(() => documents.close(force: true));

  ClientMetadata metadata(List<String> addresses, {Duration limit = const Duration(seconds: 5), LookUp? lookUp}) => ClientMetadata(
    lookUp: lookUp ?? (_) async => [for (final a in addresses) InternetAddress(a)],
    dial: (address, port, host) {
      dialled.add(address);
      expect((port, host), (443, 'client.example.com'));
      return Socket.connect('127.0.0.1', documents.port);
    },
    timeLimit: limit,
  );

  test('a document on a public address names its client', () async {
    final client = await metadata(['93.184.216.34']).read(_id);
    expect((client!.name, client.host, client.id), ('Claude', 'client.example.com', _id));
    expect(client.redirectUris, [claudeCallback]);
  });

  const private = [
    '0.0.0.0', '10.1.2.3', '100.64.0.1', '127.0.0.1', '169.254.169.254', '172.16.0.1', '172.31.255.255', '192.0.0.8', '192.0.2.1', //
    '192.88.99.1',
    '192.168.1.1',
    '198.18.0.1',
    '198.19.255.255',
    '198.51.100.7',
    '203.0.113.9',
    '224.0.0.1',
    '240.0.0.1',
    '255.255.255.255',
    '::', '::1', '::ffff:127.0.0.1', '::ffff:93.184.216.34', '::127.0.0.1', '64:ff9b::7f00:1', '64:ff9b:1::1', '100::1', '2001::1', //
    '2001:20::1', '2001:db8::1', '2002:7f00:1::', '3fff::1', 'fc00::1', 'fd12:3456::1', 'fe80::1', 'fec0::1', 'ff02::1',
  ];
  for (final address in private) {
    test('a client metadata address that leads to $address is never contacted', () async {
      expect(isPublicAddress(InternetAddress(address)), isFalse);
      expect(await metadata([address]).read(_id), isNull);
      expect(dialled, isEmpty);
    });
  }

  test('public addresses beside the special ranges are public', () {
    for (final a in [
      '9.255.255.255',
      '11.0.0.1',
      '100.63.0.1',
      '100.128.0.1',
      '172.15.0.1',
      '172.32.0.1',
      '192.167.0.1',
      '198.17.0.1',
      '198.20.0.1',
      '223.0.0.1',
      '2606:4700::1',
      '2001:4860::1',
      '3ffe::1',
    ]) {
      expect(isPublicAddress(InternetAddress(a)), isTrue, reason: a);
    }
  });

  test('one private address among public ones is enough to refuse', () async {
    expect(await metadata(['93.184.216.34', '10.0.0.1']).read(_id), isNull);
    expect(await metadata([]).read(_id), isNull);
    expect(dialled, isEmpty);
  });

  test('rebinding: the address that was checked is the one connected to, and the name is asked for once', () async {
    final answers = ['93.184.216.34', '127.0.0.1'];
    var asked = 0;
    final m = metadata(const [], lookUp: (_) async => [InternetAddress(answers[asked++])]);
    expect(await m.read(_id), isNotNull);
    expect((asked, dialled.single.address), (1, '93.184.216.34'));
  });

  test('an address that refuses, fails its certificate or never answers gives way to the next, within the time for all', () async {
    const hosts = ['2606:4700::1', '2606:4700::2', '2606:4700::3', '93.184.216.34'];
    final late = Completer<Socket>();
    Future<Socket> dial(InternetAddress address, int port, String host) {
      dialled.add(address);
      return switch (dialled.length) {
        1 => Future.error(const SocketException('refused')),
        2 => Future.error(const HandshakeException('not its certificate')),
        3 => late.future,
        _ => Socket.connect('127.0.0.1', documents.port),
      };
    }

    ClientMetadata reader(List<String> addresses) => ClientMetadata(
      lookUp: (_) async => [for (final a in addresses) InternetAddress(a)],
      dial: dial,
      timeLimit: const Duration(seconds: 2),
    );
    expect((await reader(hosts).read(_id))?.name, 'Claude');
    expect([for (final a in dialled) a.address], hosts);

    // One that connects after its turn is let go.
    final server = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(server.close);
    final closed = server.first.then((s) => s.drain<void>().catchError((Object _) {}));
    late.complete(Socket.connect('127.0.0.1', server.port));
    await closed.timeout(const Duration(seconds: 10));

    // None answers: given up at the limit, each asked once.
    dialled.clear();
    final since = Stopwatch()..start();
    final silent = ClientMetadata(
      lookUp: (_) async => [for (final a in hosts) InternetAddress(a)],
      dial: (address, _, _) {
        dialled.add(address);
        return Completer<Socket>().future;
      },
      timeLimit: const Duration(milliseconds: 400),
    );
    expect(await silent.read(_id), isNull);
    expect(since.elapsed, lessThan(const Duration(seconds: 5)));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect([for (final a in dialled) a.address], hosts);
  });

  test('a redirect is not followed, wherever it leads', () async {
    final whole = serve;
    for (final to in ['http://127.0.0.1/x', 'https://client.example.com/other', 'https://10.0.0.1/']) {
      dialled.clear();
      var asked = 0;
      serve = (r) async {
        // Whoever follows it gets a document that would be accepted.
        if (asked++ > 0) return whole(r);
        r.response
          ..statusCode = 302
          ..headers.set('location', to);
        await r.response.close();
      };
      expect(await metadata(['93.184.216.34']).read(_id), isNull, reason: to);
      expect((asked, dialled.length), (1, 1), reason: to);
    }
  });

  test('ids that aren\'t a plain https address of a named host are refused before anything is asked', () async {
    var asked = 0;
    final m = metadata(
      const [],
      lookUp: (_) async {
        asked++;
        return [InternetAddress('93.184.216.34')];
      },
    );
    for (final id in [
      'http://client.example.com/m', 'https://client.example.com', 'https://client.example.com/', 'https://client.example.com:8443/m', //
      'https://user@client.example.com/m',
      'https://client.example.com/m#f',
      'https://127.0.0.1/m',
      'https://2130706433/m',
      'https://127.1/m', //
      'https://[::1]/m',
      'https://localhost/m',
      'https://CLIENT.example.com/m',
      'https://client.example.com/a/../m',
      'https://client.example.com/m m', //
      'https://cl\u0456ent.example.com/m', 'https://client.example.com\\@evil.example.com/m', 'file:///etc/hosts', '',
    ]) {
      expect(await m.read(id), isNull, reason: id);
    }
    expect((asked, dialled.length), (0, 0));
  });

  test('a document that doesn\'t name its own address, or isn\'t whole, names nobody', () async {
    final good = <String, Object?>{
      'client_id': _id,
      'client_name': 'Claude',
      'redirect_uris': [claudeCallback],
    };
    for (final document in <Object?>[
      {...good, 'client_id': 'https://client.example.com/oauth/other'},
      {...good, 'client_id': null},
      {...good, 'redirect_uris': <String>[]},
      {
        ...good,
        'redirect_uris': [1],
      },
      {...good, 'client_name': 7},
      {...good, 'token_endpoint_auth_method': 'client_secret_basic'},
      [good],
    ]) {
      serve = (r) async {
        r.response.write(jsonEncode(document));
        await r.response.close();
      };
      expect(await metadata(['93.184.216.34']).read(_id), isNull, reason: jsonEncode(document));
    }
  });

  test('a document over 64 KiB is given up', () async {
    var sent = 0;
    serve = (r) async {
      r.response.bufferOutput = false;
      r.response.write('{"client_id":"$_id","redirect_uris":["$claudeCallback"],"x":"');
      for (var i = 0; i < 200; i++) {
        sent++;
        r.response.write('a' * 1024);
        await r.response.flush();
      }
      r.response.write('"}');
      await r.response.close();
    };
    expect(await metadata(['93.184.216.34']).read(_id), isNull);
    expect(sent, greaterThan(0));
  });

  test('a document that never ends is given up at the time limit', () async {
    final hold = Completer<void>();
    serve = (r) async {
      await hold.future;
    };
    expect(await metadata(['93.184.216.34'], limit: const Duration(milliseconds: 100)).read(_id).timeout(const Duration(seconds: 10)), isNull);
    hold.complete();
  });

  test('the connection is checked for the host the id names, not for the address', () async {
    String fixture(String name) => 'test/fixtures/$name';
    final secure = await HttpServer.bindSecure(
      '127.0.0.1',
      0,
      SecurityContext()
        ..useCertificateChain(fixture('tls_cert.pem'))
        ..usePrivateKey(fixture('tls_key.pem')),
    );
    addTearDown(() => secure.close(force: true));
    secure.listen((_) {}, onError: (_) {});
    final trusts = SecurityContext()..setTrustedCertificates(fixture('tls_cert.pem'));
    final loopback = InternetAddress.loopbackIPv4;
    final socket = await dialTls(loopback, secure.port, 'client.example.com', context: trusts);
    socket.destroy();
    await expectLater(dialTls(loopback, secure.port, 'other.example.com', context: trusts), throwsA(isA<HandshakeException>()));
    await expectLater(dialTls(loopback, secure.port, 'client.example.com'), throwsA(isA<HandshakeException>()));
  });
}
