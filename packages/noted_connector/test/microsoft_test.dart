// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:noted_connector/src/microsoft.dart';

void main() {
  final addresses = MicrosoftAddresses();
  const signIn = 'https://login.microsoftonline.com/common/oauth2/v2.0';

  /// Sends a request to [url], where every host name stands for [found], and gives
  /// the addresses that were dialled. No connection is ever made.
  Future<List<String>> dialled(String method, String url, {bool token = false, List<String> found = const ['93.184.216.34']}) async {
    final out = <String>[];
    final client = MicrosoftHttp(
      addresses,
      lookUp: (host) async => [for (final a in found) InternetAddress(a)],
      dial: (address, port, host) {
        out.add('$host ${address.address}:$port');
        throw const SocketException('Not in a test.');
      },
    );
    final request = http.Request(method, Uri.parse(url));
    if (token) request.headers['Authorization'] = 'Bearer secret';
    try {
      await client.send(request);
      fail('$method $url was answered');
    } on SocketException {
      // Refused, or dialled and noted.
    } on http.ClientException {
      // The same.
    } finally {
      client.close();
    }
    return out;
  }

  test('allowedOrigins: a token goes to Graph only, and a file is fetched from elsewhere without one', () async {
    expect(await dialled('GET', 'https://graph.microsoft.com/v1.0/me/drive', token: true), ['graph.microsoft.com 93.184.216.34:443']);
    expect(await dialled('GET', 'https://files.example.com/a'), ['files.example.com 93.184.216.34:443']);
    for (final (method, url) in [
      ('GET', 'https://files.example.com/a'),
      ('GET', 'http://graph.microsoft.com/v1.0/me/drive'),
      ('GET', 'https://graph.microsoft.com:8443/v1.0/me/drive'),
      ('GET', 'https://graph.microsoft.com.example.com/v1.0/me/drive'),
      ('GET', 'https://graph.microsoft.com@example.com/v1.0/me/drive'),
      ('GET', 'https://login.microsoftonline.com/common/v2.0/x'),
      ('POST', '$signIn/token'),
    ]) {
      expect(await dialled(method, url, token: true), isEmpty, reason: '$method $url');
    }
  });

  test('a file\'s address must be https, and of a host that is public in every address', () async {
    expect(await dialled('GET', 'http://files.example.com/a'), isEmpty);
    expect(await dialled('GET', 'https://user:word@files.example.com/a'), isEmpty);
    for (final address in ['127.0.0.1', '10.0.0.1', '169.254.169.254', '::1', 'fd00::1']) {
      expect(await dialled('GET', 'https://files.example.com/a', found: ['93.184.216.34', address]), isEmpty, reason: address);
    }
  });

  test('onlyInboxWrites: nothing but the two sign-in requests is sent with another method than GET', () async {
    expect(await dialled('POST', '$signIn/devicecode'), hasLength(1));
    expect(await dialled('POST', '$signIn/token'), hasLength(1));
    for (final method in ['POST', 'PUT', 'PATCH', 'DELETE']) {
      for (final url in [
        'https://graph.microsoft.com/v1.0/drives/d/items/i/content',
        'https://files.example.com/upload',
        if (method != 'POST') '$signIn/token',
      ]) {
        expect(await dialled(method, url), isEmpty, reason: '$method $url');
      }
    }
  });

  test('a redirect is given back, not followed', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final asked = <String>[];
    server.listen((r) {
      asked.add(r.uri.path);
      r.response
        ..statusCode = 302
        ..headers.set('location', '/elsewhere')
        ..close();
    });
    final origin = Uri.parse('http://127.0.0.1:${server.port}');
    final client = MicrosoftHttp(
      MicrosoftAddresses(graph: origin, authority: origin.resolve('/common')),
      dial: (address, port, host) => Socket.connect(address, port),
    );
    addTearDown(client.close);
    final answer = await client.get(origin.resolve('/v1.0/x'));
    expect((answer.statusCode, answer.headers['location']), (302, '/elsewhere'));
    expect(asked, ['/v1.0/x']);
  });

  test('a closed clock ends every wait with an error, and starts none', () async {
    final clock = StoppableClock();
    final waiting = clock.delay(const Duration(hours: 1));
    clock.close();
    await expectLater(waiting, throwsA(isA<FileSystemException>()));
    await expectLater(clock.delay(Duration.zero), throwsA(isA<FileSystemException>()));
  });
}
