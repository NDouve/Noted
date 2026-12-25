// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noted_auth/noted_auth.dart';

String _jwt(Map<String, Object?> claims) {
  String part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part(claims)}.sig';
}

void main() {
  late List<http.Request> seen;

  TokenClient client(int status, Object? body) => TokenClient(
    const AuthConfig(clientId: 'test-client'),
    client: MockClient((r) async {
      seen.add(r);
      return http.Response(
        body is String ? body : jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  Matcher fails(AuthErrorKind kind) =>
      throwsA(isA<AuthException>().having((e) => e.kind, 'kind', kind));

  setUp(() => seen = []);

  const started = {
    'device_code': 'DEV-SECRET',
    'user_code': 'ABCD-EFGH',
    'verification_uri': 'https://www.microsoft.com/link',
    'expires_in': 900,
    'interval': 5,
  };

  test('starting a device sign-in sends the client id and the scopes to '
      'Microsoft, and gives back the code and the page', () async {
    final code = await client(200, started).startDeviceCode();
    expect(
      seen.single.url.toString(),
      'https://login.microsoftonline.com/common/oauth2/v2.0/devicecode',
    );
    expect(Uri.splitQueryString(seen.single.body), {
      'client_id': 'test-client',
      'scope': 'Files.ReadWrite offline_access openid profile',
    });
    expect(code.deviceCode, 'DEV-SECRET');
    expect(code.userCode, 'ABCD-EFGH');
    expect(code.verificationUri, Uri.parse('https://www.microsoft.com/link'));
    expect(code.expiresIn, const Duration(minutes: 15));
    expect(code.interval, const Duration(seconds: 5));
  });

  test('a start answer without a code, or with a page that is not https, is '
      'refused', () async {
    for (final bad in [
      {...started, 'device_code': ''},
      {...started, 'user_code': null},
      {...started, 'verification_uri': 'http://www.microsoft.com/link'},
      {...started, 'expires_in': 0},
      'not json',
    ]) {
      await expectLater(
        client(200, bad).startDeviceCode(),
        fails(AuthErrorKind.rejected),
        reason: '$bad',
      );
    }
    await expectLater(
      client(400, {'error': 'unauthorized_client'}).startDeviceCode(),
      fails(AuthErrorKind.rejected),
    );
  });

  test('a poll before the user has finished says so, and says when to slow '
      'down', () async {
    final pending = await client(400, {
      'error': 'authorization_pending',
    }).pollDeviceCode('DEV-SECRET');
    expect(pending, (tokens: null, slowDown: false));
    expect(Uri.splitQueryString(seen.single.body), {
      'client_id': 'test-client',
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      'device_code': 'DEV-SECRET',
    });
    final slow = await client(400, {
      'error': 'slow_down',
    }).pollDeviceCode('DEV-SECRET');
    expect(slow, (tokens: null, slowDown: true));
  });

  test('a refused, expired or unknown code ends the sign-in', () async {
    for (final (error, kind) in [
      ('authorization_declined', AuthErrorKind.cancelled),
      ('access_denied', AuthErrorKind.cancelled),
      ('expired_token', AuthErrorKind.timedOut),
      ('bad_verification_code', AuthErrorKind.timedOut),
      ('invalid_client', AuthErrorKind.rejected),
    ]) {
      await expectLater(
        client(400, {'error': error}).pollDeviceCode('DEV-SECRET'),
        fails(kind),
        reason: error,
      );
    }
  });

  test('the tokens a poll brings sign the session in, and the refresh token '
      'is stored', () async {
    final tokens = client(200, {
      'access_token': 'A1',
      'refresh_token': 'R1',
      'id_token': _jwt({'tid': 't', 'oid': 'o', 'name': 'Ada Test'}),
      'expires_in': 3600,
    });
    final store = MemoryTokenStore();
    final session = AuthSession(tokens: tokens, store: store);
    addTearDown(session.dispose);
    final poll = await tokens.pollDeviceCode('DEV-SECRET');
    await session.accept(poll.tokens!);
    expect(session.state, AuthState.signedIn);
    expect(session.accountKey, 't.o');
    expect(await session.accessToken(), 'A1');
    expect(await store.read(AuthSession.refreshKey('t.o')), 'R1');
  });

  test('tokens without a refresh token leave the session as it was', () async {
    final tokens = client(200, {'access_token': 'A1', 'expires_in': 3600});
    final session = AuthSession(tokens: tokens, store: MemoryTokenStore());
    addTearDown(session.dispose);
    final poll = await tokens.pollDeviceCode('DEV-SECRET');
    await expectLater(
      session.accept(poll.tokens!),
      fails(AuthErrorKind.rejected),
    );
    expect(session.state, AuthState.signedOut);
  });
}
