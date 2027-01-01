// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An AI client on a computer without a browser or a Noted app. It gives itself its
// own name, is allowed by the owner once, in a browser on any computer, and from
// then on goes on with what it kept in one file.

import 'dart:convert';
import 'dart:io';

import 'support/site.dart';

/// What the client calls itself, to the server and in `initialize`.
const String headlessName = 'Home server AI client';
const String headlessClientInfo = 'home-server-client';

/// A callback on the client's own computer. Nothing has to listen there: the owner
/// can paste the address the browser ends on.
const String headlessCallback = 'http://127.0.0.1:49152/callback';

/// The client can't go on by itself: the owner has to allow it again.
final class NeedsOwner implements Exception {
  NeedsOwner(this.status, this.body);

  final int status;
  final String body;

  @override
  String toString() => 'NeedsOwner($status $body)';
}

final class HeadlessClient {
  HeadlessClient._(this.ai, this.state);

  final Client ai;

  /// The only thing it keeps: its id and the refresh token to use next.
  final File state;

  /// The first connection. [owner] is the browser the owner opens the client's
  /// address in: they sign in with the owner key and press Allow. The client takes
  /// the code from the address the browser is sent to.
  static Future<HeadlessClient> connect(Site site, File state, Browser owner) async {
    final made = await site.postJson('/register', {
      'client_name': headlessName,
      'redirect_uris': [headlessCallback],
    });
    if (made.status != 201) throw StateError('register: ${made.status} ${made.body}');
    final ai = Client(site, id: made.json['client_id']! as String, redirect: headlessCallback);
    final to = await ai.consent(owner);
    if (to.queryParameters['state'] != 'state-1') throw StateError('another state');
    final got = await ai.exchange(to.queryParameters['code']!);
    if (got.status != 200) throw StateError('token: ${got.status} ${got.body}');
    return HeadlessClient._(ai, state).._keep();
  }

  /// A client that was started anew: all it has is [state].
  static Future<HeadlessClient> resume(Site site, File state) async {
    final kept = jsonDecode(state.readAsStringSync()) as Map<String, Object?>;
    final client = HeadlessClient._(
      Client(site, id: kept['client_id']! as String, redirect: headlessCallback)..refresh = kept['refresh_token']! as String,
      state,
    );
    await client.renew();
    return client;
  }

  /// New tokens for the refresh token. Kept before they are used.
  Future<void> renew() async {
    final a = await ai.renew();
    if (a.status != 200) throw NeedsOwner(a.status, a.body);
    _keep();
  }

  void _keep() => state.writeAsStringSync(jsonEncode({'client_id': ai.id, 'refresh_token': ai.refresh}), flush: true);

  /// One request; an access token that has ended is renewed and the request sent
  /// once more.
  Future<Answer> send(Map<String, Object?> message) async {
    var a = await ai.send(message);
    if (a.status == 401) {
      await renew();
      a = await ai.send(message);
    }
    return a;
  }

  /// `initialize` and `tools/list`: the names of the tools.
  Future<List<String>> tools() async {
    final hello = await send({
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': '2025-11-25',
        'capabilities': <String, Object?>{},
        'clientInfo': {'name': headlessClientInfo, 'version': '1'},
      },
    });
    if (hello.status != 200) throw StateError('initialize: ${hello.status}');
    await send({'method': 'notifications/initialized'});
    final list = (await send({'id': 2, 'method': 'tools/list'})).json['result']! as Map<String, Object?>;
    return [for (final t in list['tools']! as List<Object?>) (t! as Map<String, Object?>)['name']! as String];
  }

  /// What a tool call is answered: the tool's text, or `<HTTP status> <body>` or the
  /// protocol's error message when no tool ran.
  Future<String> answer(String tool, [Map<String, Object?> arguments = const {}]) async {
    final a = await send({
      'id': 3,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': arguments},
    });
    if (a.status != 200) return '${a.status} ${a.body}';
    if (a.json['error'] case final Map<String, Object?> error) return '${error['code']} ${error['message']}';
    final content = (a.json['result']! as Map<String, Object?>)['content']! as List<Object?>;
    return (content.single! as Map<String, Object?>)['text']! as String;
  }
}
