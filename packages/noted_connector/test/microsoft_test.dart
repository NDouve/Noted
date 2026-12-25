// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:noted_connector/src/microsoft.dart';

void main() {
  final addresses = MicrosoftAddresses();
  const signIn = 'https://login.microsoftonline.com/common/oauth2/v2.0';

  /// Sends a request to [url], where every host name stands for [found], and gives
  /// the addresses that were dialled. No connection is ever made.
  Future<List<String>> dialled(
    String method,
    String url, {
    bool token = false,
    List<String> found = const ['93.184.216.34'],
    Map<String, String> headers = const {},
    String body = '',
  }) async {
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
    request
      ..headers.addAll(headers)
      ..body = body;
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

  group('onlyInboxWrites:', () {
    const items = 'https://graph.microsoft.com/v1.0/drives/d/items';
    const behavior = '@microsoft.graph.conflictBehavior';
    const version = {'If-Match': 'e1'};
    String session({String name = 'Inbox.md', String conflict = 'replace', bool defer = true, Map<String, Object?> more = const {}}) =>
        jsonEncode({'item': {'name': name, behavior: conflict, ...more}, 'deferCommit': defer});
    String commit({String name = 'Inbox.md', String conflict = 'replace', Map<String, Object?> more = const {}}) =>
        jsonEncode({'name': name, behavior: conflict, ...more});

    test('the two requests of an inbox go to Graph, each only over a version or where nothing is', () async {
      Future<List<String>> post(String at, String body, [Map<String, String> headers = version]) =>
          dialled('POST', '$items/$at', token: true, headers: headers, body: body);
      Future<List<String>> put(String at, String body, [Map<String, String> headers = version]) =>
          dialled('PUT', '$items/$at', token: true, headers: headers, body: body);
      expect(await post('i/createUploadSession', session()), hasLength(1));
      expect(await post('f:/Inbox.md:/createUploadSession', session(conflict: 'fail'), {}), hasLength(1));
      expect(await put('f:/Inbox.md', commit()), hasLength(1));
      expect(await put('f:/Inbox.md', commit(conflict: 'fail'), {}), hasLength(1));

      for (final (why, sent) in [
        ('no version', post('i/createUploadSession', session(), {})),
        ('any version', post('i/createUploadSession', session(), {'If-Match': '*'})),
        ('another name', post('i/createUploadSession', session(name: 'page.canvas'))),
        ('another folder', post('i/createUploadSession', session(more: {'parentReference': {'id': 'x'}}))),
        ('published at once', post('i/createUploadSession', session(defer: false))),
        ('another path', post('f:/page.canvas:/createUploadSession', session())),
        ('a deeper path', post('f:/Sub/Inbox.md:/createUploadSession', session())),
        ('no body', post('i/createUploadSession', '')),
        ('a copy', post('i/copy', session())),
        ('no version', put('f:/Inbox.md', commit(), {})),
        ('any version', put('f:/Inbox.md', commit(), {'If-Match': '*'})),
        ('another name', put('f:/Inbox.md', commit(name: 'page.canvas'))),
        ('another folder', put('f:/Inbox.md', commit(more: {'parentReference': {'id': 'x'}}))),
        ('another path', put('f:/page.canvas', commit())),
        ('the contents at once', put('f:/Inbox.md:/content', commit())),
        ('a query', put('f:/Inbox.md?x=1', commit())),
        ('a delete', dialled('DELETE', '$items/f:/Inbox.md', token: true, headers: version)),
        ('a patch', dialled('PATCH', '$items/f:/Inbox.md', token: true, headers: version, body: commit())),
      ]) {
        expect(await sent, isEmpty, reason: why);
      }
    });

    test('the bytes go to the upload address in one request, without a token, over https and to a public address', () async {
      const whole = {'Content-Range': 'bytes 0-2/3'}, to = 'https://files.example.com/upload';
      expect(await dialled('PUT', to, headers: whole, body: 'abc'), hasLength(1));
      expect(await dialled('PUT', 'https://graph.microsoft.com/upload/1', headers: whole, body: 'abc'), hasLength(1));
      for (final (why, sent) in [
        ('a token on Graph\'s host', dialled('PUT', 'https://graph.microsoft.com/upload/1', token: true, headers: whole, body: 'abc')),
        ('a token', dialled('PUT', to, token: true, headers: whole, body: 'abc')),
        ('a part', dialled('PUT', to, headers: {'Content-Range': 'bytes 0-2/9'}, body: 'abc')),
        ('no range', dialled('PUT', to, body: 'abc')),
        ('in the clear', dialled('PUT', 'http://files.example.com/upload', headers: whole, body: 'abc')),
        ('a user', dialled('PUT', 'https://a:b@files.example.com/upload', headers: whole, body: 'abc')),
        ('a private address', dialled('PUT', to, headers: whole, body: 'abc', found: ['93.184.216.34', '10.0.0.1'])),
        ('Graph itself', dialled('PUT', '$items/f:/Inbox.md', headers: whole, body: 'abc')),
        ('the sign-in', dialled('PUT', '$signIn/x', headers: whole, body: 'abc')),
        ('another method', dialled('POST', to, headers: whole, body: 'abc')),
      ]) {
        expect(await sent, isEmpty, reason: why);
      }
    });

    test('a write is sent once, whatever the answer or a lost connection asks for', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final asked = <String>[];
      void Function(HttpRequest r) answer = (_) {};
      server.listen((r) async {
        asked.add('${r.method} ${r.uri.path}');
        await r.drain<void>();
        answer(r);
      });
      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final client = MicrosoftHttp(
        MicrosoftAddresses(graph: origin, authority: origin.resolve('/common')),
        dial: (address, port, host) => Socket.connect(address, port),
      );
      addTearDown(client.close);
      Future<http.StreamedResponse> put() => client.send(
        http.Request('PUT', origin.resolve('/v1.0/drives/d/items/f:/Inbox.md'))
          ..headers.addAll({'Authorization': 'Bearer t', ...version})
          ..body = commit(),
      );
      void status(int code, [Map<String, String> headers = const {}]) => answer = (r) {
        r.response.statusCode = code;
        headers.forEach(r.response.headers.set);
        r.response.close();
      };
      for (final code in [301, 302, 303, 307, 308]) {
        status(code, {'location': '/elsewhere'});
        expect((await put()).statusCode, code);
      }
      status(401, {'www-authenticate': 'Bearer realm="x"'});
      expect((await put()).statusCode, 401);
      status(401, {'www-authenticate': 'Basic realm="x"'});
      expect((await put()).statusCode, 401);
      for (final code in [408, 429, 503]) {
        status(code, {'retry-after': '0'});
        expect((await put()).statusCode, code);
      }
      answer = (r) async => (await r.response.detachSocket(writeHeaders: false)).destroy();
      await expectLater(put(), throwsA(isA<http.ClientException>()));
      expect(asked, List.filled(11, 'PUT /v1.0/drives/d/items/f:/Inbox.md'));
    });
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
