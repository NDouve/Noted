// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'client_metadata.dart';
import 'clients.dart';
import 'state.dart';
import 'store.dart';
import 'tokens.dart';

/// What a client asked for, checked, waiting for the owner.
final class PendingConsent {
  PendingConsent({
    required this.id,
    required this.visit,
    required this.client,
    required this.redirectUri,
    required this.kind,
    required this.state,
    required this.challenge,
    required this.scope,
    required this.arrived,
  });

  final String id;

  /// The hash of the cookie of the browser that brought it: no other can answer
  /// it.
  final String visit;
  final ClientInfo client;
  final String redirectUri;
  final RedirectKind kind;
  final String state;
  final String challenge;
  final String scope;
  final DateTime arrived;
}

/// Who a bearer token stands for.
typedef Caller = ({String connectionId, String tokenHash});

/// Tokens given out.
typedef IssuedTokens = ({String access, String refresh, String scope});

/// The connector's own OAuth 2.1 authorization server: consents, codes and
/// tokens. Every method that gives something out records it first.
final class Authority {
  Authority(this._store, this._metadata, this._clock, {required this.origin});

  final ConnectorStore _store;
  final ClientMetadata _metadata;
  final DateTime Function() _clock;

  /// The public address, `https://host`, without a path.
  final String origin;

  /// What tokens are for, exactly as a client is given it.
  String get resource => '$origin/mcp';

  late final Registrations registrations = Registrations(() => _store.state.registrationKey);

  static const Duration accessLife = Duration(hours: 1);
  static const Duration codeLife = Duration(minutes: 5);

  /// How many consents wait at once, in memory. The oldest goes first.
  static const int maxPending = 64;
  final Map<String, PendingConsent> _pending = {};

  static const Set<String> scopes = {'noted', 'offline_access'};

  int get _now => _clock().millisecondsSinceEpoch;

  /// The client [id] names, or null.
  Future<ClientInfo?> clientOf(String id) async => id.startsWith('https:') ? _metadata.read(id) : registrations.clientOf(id);

  /// Checks an authorization request. Its problem is a fixed text that repeats
  /// nothing of it, and is shown here: a request that isn't right is never sent
  /// on to an address it names.
  Future<({PendingConsent? pending, String? problem})> ask(Map<String, String> q, {required String visit}) async {
    ({PendingConsent? pending, String? problem}) no(String problem) => (pending: null, problem: problem);
    final id = q['client_id'], redirect = q['redirect_uri'], state = q['state'], challenge = q['code_challenge'];
    if (id == null || redirect == null) return no('The request doesn\'t say which app it is from.');
    final client = await clientOf(id);
    if (client == null) return no('The app that asks can\'t be identified. Remove the connector in the app and add it again.');
    final kind = redirectKind(redirect, _store.state.callbacks);
    if (kind == null || !isRegisteredRedirect(redirect, client.redirectUris)) {
      return no('The app wants the answer sent to an address that isn\'t allowed.');
    }
    if (q['response_type'] != 'code') return no('The request isn\'t for a code.');
    if (q['resource'] != resource) return no('The request is for another server address. In the app, use exactly $resource');
    if (state == null || state.isEmpty || state.length > 4096) return no('The request has no usable state.');
    if (q['code_challenge_method'] != 'S256' || challenge == null || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(challenge)) {
      return no('The request leaves out a security step this server needs. Update the app and connect again.');
    }
    final asked = {...(q['scope'] ?? 'noted').split(' ')}..remove('');
    if (!scopes.containsAll(asked)) return no('The request asks for a scope that isn\'t offered.');
    final pending = PendingConsent(
      id: newToken(),
      visit: hashOf(visit),
      client: client,
      redirectUri: redirect,
      kind: kind,
      state: state,
      challenge: challenge,
      scope: [
        for (final s in scopes)
          if (s == 'noted' || asked.contains(s)) s,
      ].join(' '),
      arrived: _clock().toUtc(),
    );
    _pending[pending.id] = pending;
    if (_pending.length > maxPending) _pending.remove(_pending.keys.first);
    return (pending: pending, problem: null);
  }

  /// The consent [id] waiting for the browser [visit].
  PendingConsent? pendingOf(String id, String visit) {
    final p = _pending[id];
    return p != null && p.visit == hashOf(visit) ? p : null;
  }

  /// Makes the connection [p] asked for, with the default binders and
  /// permissions, and returns where the browser goes with its code, or null when the
  /// owner took that address away meanwhile. The caller has checked that the owner
  /// said so.
  Uri? allow(PendingConsent p) {
    if (_pending.remove(p.id) == null) throw StateError('Answered already.');
    if (!_mayReturn(p)) return null;
    final code = newToken();
    final name = p.client.name.isEmpty ? 'AI' : p.client.name;
    _store.change('connect', {
      'id': newConnectionId(),
      'label': name,
      'clientName': name,
      'clientHost': p.client.host,
      'clientHash': hashOf(p.client.id),
      'redirectHost': Uri.parse(p.redirectUri).host,
      'resource': resource,
      'scope': p.scope,
      'created': _now,
      'code': {
        'hash': hashOf(code),
        'challenge': p.challenge,
        'redirectUri': p.redirectUri,
        'expires': _clock().add(codeLife).millisecondsSinceEpoch,
      },
    });
    return _back(p, {'code': code});
  }

  /// Turns [p] down. Null as in [allow].
  Uri? deny(PendingConsent p) {
    _pending.remove(p.id);
    if (!_mayReturn(p)) return null;
    return _back(p, {'error': 'access_denied'});
  }

  bool _mayReturn(PendingConsent p) => redirectKind(p.redirectUri, _store.state.callbacks) != null;

  Uri _back(PendingConsent p, Map<String, String> answer) {
    final to = Uri.parse(p.redirectUri);
    return to.replace(queryParameters: {...to.queryParametersAll, ...answer, 'state': p.state});
  }

  /// The tokens for [code], or null. A code works once: one that comes again
  /// while it could still be used ends the tokens it gave.
  IssuedTokens? exchange({
    required String code,
    required String clientId,
    required String redirectUri,
    required String verifier,
    required String resource,
  }) {
    final hash = hashOf(code);
    final c = _store.state.connections.values.where((c) => c.code?.hash == hash).firstOrNull;
    final issued = c?.code;
    if (c == null || issued == null || _now >= issued.expires) return null;
    if (c.codeUsed) {
      if (c.isSignedIn) _store.change('end_tokens', {'connection': c.id});
      return null;
    }
    if (c.clientHash != hashOf(clientId) || issued.redirectUri != redirectUri) return null;
    if (resource != this.resource || c.resource != resource) return null;
    if (!RegExp(r'^[A-Za-z0-9._~-]{43,128}$').hasMatch(verifier) || !sameText(challengeOf(verifier), issued.challenge)) return null;
    final refresh = newToken(), access = newToken();
    _store.change('exchange', {
      'connection': c.id,
      'refresh': hashOf(refresh),
      'access': hashOf(access),
      'expires': _clock().add(accessLife).millisecondsSinceEpoch,
    });
    return (access: access, refresh: refresh, scope: c.scope);
  }

  /// The tokens after [refresh], or null. While the next refresh token wasn't
  /// used the same request gets the same answer, for a client that lost it. After
  /// that the token was used by two, and the connection's tokens end.
  IssuedTokens? refresh({required String refresh, required String clientId, required String resource}) {
    final hash = hashOf(refresh);
    final c = _store.state.connections.values
        .where((c) => c.refresh == hash || c.previousRefresh == hash || c.spentRefresh.contains(hash))
        .firstOrNull;
    if (c == null) return null;
    if (c.spentRefresh.contains(hash)) {
      _store.change('end_tokens', {'connection': c.id});
      return null;
    }
    if (c.clientHash != hashOf(clientId) || resource != this.resource || c.resource != resource) return null;
    final next = tokensAfter(refresh);
    final again = c.previousRefresh == hash;
    _store.change('refresh', {
      'connection': c.id,
      if (again) 'again': true else 'refresh': hashOf(next.refresh),
      'access': hashOf(next.access),
      'now': _now,
      'expires': _clock().add(accessLife).millisecondsSinceEpoch,
    });
    return (access: next.access, refresh: next.refresh, scope: c.scope);
  }

  /// Whose access token [token] is, or null: unknown, ended, revoked, or for
  /// another address.
  Caller? callerOf(String token) {
    final hash = hashOf(token);
    for (final c in _store.state.connections.values) {
      if (c.access.containsKey(hash)) return _isLive(c, hash) ? (connectionId: c.id, tokenHash: hash) : null;
    }
    return null;
  }

  /// Whether [caller] still stands: for the check in the same step as an
  /// answer's release.
  bool stands(Caller caller) => switch (_store.state.connections[caller.connectionId]) {
    final c? => _isLive(c, caller.tokenHash),
    null => false,
  };

  bool _isLive(ConnectionRecord c, String tokenHash) => c.resource == resource && (c.access[tokenHash] ?? 0) > _now;
}
