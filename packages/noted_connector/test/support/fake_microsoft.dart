// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:noted_connector/src/microsoft.dart';
import 'package:noted_connector/src/onedrive.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_sync/noted_sync.dart';

import '../../../noted_sync/test/fake_graph.dart';

/// The parts of Microsoft's sign-in a device code uses, in front of a fake Graph on
/// the same server. The owner's side is [approve] and its like.
final class FakeMicrosoft {
  FakeMicrosoft(this.graph) {
    graph.before = _login;
  }

  static Future<FakeMicrosoft> start() async => FakeMicrosoft(await FakeGraph.start());

  final FakeGraph graph;

  /// The interval it asks for, told from every other wait in [TestClock].
  static const Duration interval = Duration(seconds: 7);

  String account = 'account-1';
  String verificationUri = 'https://microsoft.com/devicelogin';

  /// What the next polls are answered: an `error`, or null for tokens.
  String? pollError = 'authorization_pending';

  /// What a renewal is answered: an `error`, or null for tokens.
  String? renewError;

  /// Makes every request to the sign-in fail as when it is out of reach.
  bool isDown = false;

  /// Runs before a token request is answered.
  Future<void> Function(Map<String, String> form)? beforeToken;
  int expiresIn = 3600;

  /// The only app it knows, or null for any.
  String? clientId;

  /// Whether every refresh token it gave is still good, for several programs that are
  /// signed in at once.
  bool keepsOldTokens = false;

  final List<Map<String, String>> forms = [];
  int _made = 0;

  /// The refresh token that is good now.
  String get refresh => 'refresh-$_made';

  void approve() => pollError = null;

  Future<bool> _login(HttpRequest r) async {
    final path = r.uri.path;
    if (!path.contains('/oauth2/v2.0/')) return false;
    final form = Uri.splitQueryString(await utf8.decodeStream(r));
    forms.add({'path': path, ...form});
    void send(int status, Map<String, Object?> json) {
      r.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(json));
    }

    await beforeToken?.call(form);
    if (isDown) {
      send(503, {});
    } else if (clientId != null && form['client_id'] != clientId) {
      send(400, {
        'error': 'unauthorized_client',
        'error_description': 'AADSTS700016: Application with identifier \'${form['client_id']}\' was not found in the directory \'Microsoft Accounts\'.',
      });
    } else if (path.endsWith('/devicecode')) {
      pollError ??= 'authorization_pending';
      send(200, {
        'device_code': 'device-secret',
        'user_code': 'ABCD-1234',
        'verification_uri': verificationUri,
        'expires_in': 900,
        'interval': interval.inSeconds,
      });
    } else {
      final isRenewal = form['grant_type'] == 'refresh_token';
      final error = isRenewal ? renewError ?? (form['refresh_token'] == refresh || keepsOldTokens ? null : 'invalid_grant') : pollError;
      if (error != null) {
        send(400, {'error': error, 'error_description': 'no'});
      } else {
        _made++;
        String part(Map<String, Object?> json) => base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
        send(200, {
          'access_token': graph.expectedToken,
          'refresh_token': refresh,
          'expires_in': expiresIn,
          'id_token': '${part({'alg': 'none'})}.${part({'tid': 'tenant', 'oid': account, 'preferred_username': '$account@example.com'})}.x',
        });
      }
    }
    await r.response.close();
    return true;
  }

  Future<void> close() => graph.close();
}

/// Time a test moves. A wait between two polls of the sign-in ends with [poll];
/// every other one ends at once, and time moves on by it.
final class TestClock implements Clock {
  TestClock([DateTime? start]) : time = start ?? DateTime.utc(2026, 12, 24, 10);

  DateTime time;
  final List<Duration> polls = [];
  final List<(Duration, Completer<void>)> _waiting = [];

  @override
  DateTime now() => time;

  @override
  Future<void> delay(Duration d) {
    if (d < FakeMicrosoft.interval || d.inSeconds % 5 != FakeMicrosoft.interval.inSeconds % 5) {
      time = time.add(d);
      return Future.value();
    }
    polls.add(d);
    final done = Completer<void>();
    _waiting.add((d, done));
    return done.future;
  }

  /// Lets the sign-in ask once more, and waits until it waits again or has ended.
  Future<void> poll(MicrosoftSignIn signIn) async {
    final all = [..._waiting];
    _waiting.clear();
    final before = polls.length;
    for (final (d, done) in all) {
      time = time.add(d);
      done.complete();
    }
    while (polls.length == before && signIn.pending != null) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }
}

/// [OneDriveStorage] on [microsoft], reached in the clear on this computer.
OneDriveStorage driveOn(
  FakeMicrosoft microsoft, {
  required StoreFiles files,
  required ConnectorStore store,
  bool isFilingOn = false,
  String? filingFor,
  String? clientId = 'app-id',
  Clock? clock,
  Duration wait = const Duration(seconds: 60),
  Duration setupWait = const Duration(seconds: 60),
  Duration? filingTimeout,
}) => OneDriveStorage(
  files: files,
  choices: StoredOneDrive(store),
  receipts: StoredReceipts(store),
  isFilingOn: isFilingOn,
  filingFor: filingFor,
  filingTimeout: filingTimeout,
  clientId: clientId,
  addresses: MicrosoftAddresses(graph: microsoft.graph.origin, authority: microsoft.graph.origin.resolve('/common')),
  dial: (address, port, host) => Socket.connect(address, port),
  clock: clock,
  wait: wait,
  setupWait: setupWait,
);
