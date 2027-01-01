// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'auth_config.dart';
import 'auth_exception.dart';

/// What the token endpoint answered with.
class TokenResponse {
  const TokenResponse({
    required this.accessToken,
    this.refreshToken,
    this.idToken,
    required this.expiresIn,
  });

  final String accessToken;

  /// Absent when Microsoft didn't rotate it.
  final String? refreshToken;
  final String? idToken;
  final Duration expiresIn;
}

/// A sign-in started with [TokenClient.startDeviceCode]: the user opens
/// [verificationUri] in any browser and types [userCode] there.
class DeviceCode {
  const DeviceCode({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
  });

  /// What [TokenClient.pollDeviceCode] is called with. Whoever holds it gets
  /// the tokens, so it is never shown or logged.
  final String deviceCode;
  final String userCode;
  final Uri verificationUri;
  final Duration expiresIn;

  /// The least time between two polls.
  final Duration interval;
}

/// What one poll found: [tokens] once the user has signed in, null before.
/// [slowDown] says to wait five seconds longer between polls from now on.
typedef DevicePoll = ({TokenResponse? tokens, bool slowDown});

/// Calls the token endpoint: the authorization-code exchange, the device code
/// and the refresh. A public client, so there is no secret. Tokens are never
/// logged.
class TokenClient {
  TokenClient(
    this.config, {
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  final AuthConfig config;
  final Duration timeout;
  final http.Client _client;

  Future<TokenResponse> exchangeCode({
    required String code,
    required String codeVerifier,
    required String redirectUri,
  }) => _post({
    'grant_type': 'authorization_code',
    'code': code,
    'code_verifier': codeVerifier,
    'redirect_uri': redirectUri,
  });

  Future<TokenResponse> refresh(String refreshToken) =>
      _post({'grant_type': 'refresh_token', 'refresh_token': refreshToken});

  /// Starts a sign-in the user finishes in any browser.
  Future<DeviceCode> startDeviceCode() async {
    final (status, json) = await _send(config.deviceCodeEndpoint, {
      'scope': config.scope,
    });
    if (status != 200) throw _refused(status, json);
    final device = json?['device_code'];
    final user = json?['user_code'];
    final uri = Uri.tryParse('${json?['verification_uri']}');
    final expires = _seconds(json?['expires_in']);
    if (device is! String ||
        device.isEmpty ||
        user is! String ||
        user.isEmpty ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        expires == null) {
      throw _unreadable;
    }
    return DeviceCode(
      deviceCode: device,
      userCode: user,
      verificationUri: uri,
      expiresIn: Duration(seconds: expires),
      interval: Duration(seconds: _seconds(json?['interval']) ?? 5),
    );
  }

  /// Asks once whether the user has finished. Throws an [AuthException]:
  /// `cancelled` if they said no, `timedOut` if the code is no longer good.
  Future<DevicePoll> pollDeviceCode(String deviceCode) async {
    final (status, json) = await _send(config.tokenEndpoint, {
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      'device_code': deviceCode,
    });
    if (status == 200) return (tokens: _tokensOf(json), slowDown: false);
    switch (json?['error']) {
      case 'authorization_pending':
        return (tokens: null, slowDown: false);
      case 'slow_down':
        return (tokens: null, slowDown: true);
      case 'authorization_declined' || 'access_denied':
        throw const AuthException(
          AuthErrorKind.cancelled,
          'The sign-in was refused on the page Microsoft showed.',
        );
      case 'expired_token' || 'bad_verification_code' || 'invalid_grant':
        throw const AuthException(
          AuthErrorKind.timedOut,
          'The sign-in code ran out before it was used.',
        );
    }
    throw _refused(status, json);
  }

  void close() => _client.close();

  static int? _seconds(Object? v) {
    final n = v is int ? v : int.tryParse('$v');
    return n == null || n <= 0 ? null : n;
  }

  Future<TokenResponse> _post(Map<String, String> form) async {
    final (status, json) = await _send(config.tokenEndpoint, {
      'scope': config.scope,
      ...form,
    });
    if (status == 200) return _tokensOf(json);
    if (json?['error'] == 'invalid_grant') {
      throw const AuthException(
        AuthErrorKind.invalidGrant,
        'Microsoft no longer accepts this sign-in.',
      );
    }
    throw _refused(status, json);
  }

  Future<(int, Map<String, dynamic>?)> _send(
    Uri uri,
    Map<String, String> form,
  ) async {
    final http.Response res;
    try {
      res = await _client
          .post(
            uri,
            headers: {'Accept': 'application/json'},
            body: {'client_id': config.clientId, ...form},
          )
          .timeout(timeout);
    } on Object {
      throw const AuthException(
        AuthErrorKind.unreachable,
        'Could not reach Microsoft. Check the connection and try again.',
      );
    }
    Map<String, dynamic>? json;
    try {
      final d = jsonDecode(utf8.decode(res.bodyBytes));
      if (d is Map<String, dynamic>) json = d;
    } on FormatException {
      // Not JSON: handled below.
    }
    return (res.statusCode, json);
  }

  static AuthException _refused(int status, Map<String, dynamic>? json) {
    final error = json?['error'];
    final desc = json?['error_description'];
    // The first line only: later ones are trace and correlation ids.
    final first = desc is String
        ? desc.split(RegExp(r'\r?\n')).first.trim()
        : '';
    return AuthException(
      AuthErrorKind.rejected,
      'Microsoft refused the sign-in${error is String ? ' ($error)' : ' (HTTP $status)'}'
      '${first.isEmpty ? '' : ': $first'}',
    );
  }

  static const _unreadable = AuthException(
    AuthErrorKind.rejected,
    'Microsoft sent an answer Noted could not read.',
  );

  static TokenResponse _tokensOf(Map<String, dynamic>? json) {
    final access = json?['access_token'];
    if (access is! String || access.isEmpty) throw _unreadable;
    final refresh = json?['refresh_token'];
    final id = json?['id_token'];
    final expires = json?['expires_in'];
    final seconds = expires is int ? expires : int.tryParse('$expires') ?? 3600;
    return TokenResponse(
      accessToken: access,
      refreshToken: refresh is String && refresh.isNotEmpty ? refresh : null,
      idToken: id is String ? id : null,
      expiresIn: Duration(seconds: seconds),
    );
  }
}
