// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'authority.dart';
import 'consent.dart';
import 'journal.dart';
import 'store.dart';
import 'web.dart';

/// Answers a request, or has written the answer itself and gives null.
typedef Handler = FutureOr<Reply?> Function(WebRequest request);

/// The one HTTP server: OAuth, the owner's pages and `/mcp`. It speaks plain HTTP
/// behind the owner's tunnel or proxy, and believes no forwarded header.
final class ConnectorServer {
  ConnectorServer._(this._server, this._origin, this._routes, this._problem, this._bodyTime) {
    _server.listen((r) {
      late final Future<void> one;
      one = _handle(r).whenComplete(() => _running.remove(one));
      _running.add(one);
    }, onError: (_) {});
  }

  /// Listens on [address] and [port] (0: any). [mcp] answers `/mcp`, whatever the
  /// method; [setup] shows and answers `/setup`. [problem] is told of a request that
  /// failed, without anything of it.
  static Future<ConnectorServer> start({
    required ConnectorStore store,
    required Authority authority,
    required ConsentPages consent,
    required Handler mcp,
    required ({Handler show, Handler answer}) setup,
    required void Function(String text) problem,
    String address = '127.0.0.1',
    int port = 0,
    Duration bodyTime = maxBodyTime,
  }) async {
    final origin = authority.origin;
    final oauth = _OAuth(store, authority);
    final server = await HttpServer.bind(address, port);
    server.serverHeader = null;
    server.defaultResponseHeaders.clear();
    return ConnectorServer._(server, origin, {
      '/.well-known/oauth-protected-resource/mcp': {'GET': oauth.resource},
      '/.well-known/oauth-protected-resource': {'GET': oauth.resource},
      '/.well-known/oauth-authorization-server': {'GET': oauth.server},
      '/.well-known/openid-configuration': {'GET': oauth.server},
      '/register': {'POST': oauth.register},
      '/token': {'POST': oauth.token},
      '/authorize': {'GET': consent.show, 'POST': (r) => _ownForm(r, origin, consent.answer)},
      '/setup': {'GET': setup.show, 'POST': (r) => _ownForm(r, origin, setup.answer)},
      '/mcp': {'*': mcp},
    }, problem, bodyTime);
  }

  final HttpServer _server;
  final String _origin;
  final Map<String, Map<String, Handler>> _routes;
  final void Function(String text) _problem;
  final Duration _bodyTime;

  // The requests being answered.
  final Set<Future<void>> _running = {};
  bool _stopping = false;

  int get port => _server.port;

  /// Takes no new request, drops every client, and waits until the requests that
  /// run have ended, at most for [grace].
  Future<void> close({Duration grace = const Duration(seconds: 5)}) async {
    _stopping = true;
    await Future.wait([_server.close(force: true), ..._running]).timeout(grace, onTimeout: () => const []);
  }

  // A form of the owner's pages: the browser says it comes from this very site.
  static FutureOr<Reply?> _ownForm(WebRequest r, String origin, Handler handler) =>
      r.header('origin') == origin ? handler(r) : Reply.error(403, 'forbidden');

  Future<void> _handle(HttpRequest raw) async {
    Reply? reply;
    try {
      reply = _stopping ? Reply.error(503, 'unavailable') : await _answer(WebRequest(raw, bodyTime: _bodyTime));
    } on Refusal catch (e) {
      reply = e.reply;
    } on StoreUnavailable catch (e) {
      if (!_stopping) _problem(e.message);
      reply = Reply.error(503, 'unavailable');
    } on Object catch (e) {
      // Only its kind: a message could hold what was sent.
      if (e is! HttpException && !_stopping) _problem('A request failed (${e.runtimeType}).');
      reply = Reply.error(500, 'server_error');
    }
    if (reply == null) return;
    try {
      final out = raw.response..statusCode = reply.status;
      ({...commonHeaders, ...reply.headers}).forEach((k, v) => out.headers.set(k, v));
      if (reply.type case final type?) out.headers.set('content-type', type);
      final bytes = utf8.encode(reply.body);
      out.contentLength = bytes.length;
      out.add(bytes);
      await out.close();
    } on Object {
      // The client has gone.
    }
  }

  FutureOr<Reply?> _answer(WebRequest r) {
    if (r.header('host') != Uri.parse(_origin).authority) return Reply.error(421, 'wrong_host');
    final from = r.header('origin');
    if (from != null && from != _origin) return Reply.error(403, 'forbidden');
    final route = _routes[r.path];
    if (route == null) return Reply.error(404, 'not_found');
    final handler = route[r.method] ?? route['*'];
    if (handler == null) return Reply.error(405, 'method_not_allowed', headers: {'allow': route.keys.join(', ')});
    return handler(r);
  }
}

final class _OAuth {
  _OAuth(this._store, this._authority);

  final ConnectorStore _store;
  final Authority _authority;

  Reply resource(WebRequest _) => Reply.json({
    'resource': _authority.resource,
    'authorization_servers': [_authority.origin],
    'scopes_supported': ['noted'],
    'bearer_methods_supported': ['header'],
  });

  Reply server(WebRequest _) => Reply.json({
    'issuer': _authority.origin,
    'authorization_endpoint': '${_authority.origin}/authorize',
    'token_endpoint': '${_authority.origin}/token',
    'registration_endpoint': '${_authority.origin}/register',
    'response_types_supported': ['code'],
    'grant_types_supported': ['authorization_code', 'refresh_token'],
    'code_challenge_methods_supported': ['S256'],
    'token_endpoint_auth_methods_supported': ['none'],
    'client_id_metadata_document_supported': true,
    'scopes_supported': [...Authority.scopes],
  });

  Future<Reply> register(WebRequest r) async {
    final bad = Reply.error(400, 'invalid_client_metadata');
    final json = await r.json();
    if (json is! Map<String, Object?>) return bad;
    final name = json['client_name'] ?? '', redirects = json['redirect_uris'];
    bool within(String field, Set<String> known) => switch (json[field]) {
      null => true,
      final List<Object?> l => l.isNotEmpty && known.containsAll(l),
      _ => false,
    };
    if (name is! String || redirects is! List<Object?> || redirects.any((u) => u is! String)) return bad;
    if (!within('grant_types', const {'authorization_code', 'refresh_token'}) || !within('response_types', const {'code'})) return bad;
    final client = _authority.registrations.register(name, redirects.cast<String>(), _store.state.callbacks);
    if (client == null) return bad;
    return Reply.json({
      'client_id': client.id,
      'client_name': client.name,
      'redirect_uris': client.redirectUris,
      'grant_types': ['authorization_code', 'refresh_token'],
      'response_types': ['code'],
      // Whatever was asked for: this server has no client secrets.
      'token_endpoint_auth_method': 'none',
    }, status: 201);
  }

  Future<Reply> token(WebRequest r) async {
    final f = await r.form();
    final client = f['client_id'], resource = f['resource'];
    if (f['grant_type'] == null || client == null || resource == null) return Reply.error(400, 'invalid_request');
    final IssuedTokens? issued;
    switch (f['grant_type']) {
      case 'authorization_code':
        final code = f['code'], redirect = f['redirect_uri'], verifier = f['code_verifier'];
        if (code == null || redirect == null || verifier == null) return Reply.error(400, 'invalid_request');
        issued = _authority.exchange(code: code, clientId: client, redirectUri: redirect, verifier: verifier, resource: resource);
      case 'refresh_token':
        final refresh = f['refresh_token'];
        if (refresh == null) return Reply.error(400, 'invalid_request');
        issued = _authority.refresh(refresh: refresh, clientId: client, resource: resource);
      default:
        return Reply.error(400, 'unsupported_grant_type');
    }
    if (issued == null) return Reply.error(400, 'invalid_grant');
    return Reply.json({
      'access_token': issued.access,
      'token_type': 'Bearer',
      'expires_in': Authority.accessLife.inSeconds,
      'scope': issued.scope,
      'refresh_token': issued.refresh,
    });
  }
}
