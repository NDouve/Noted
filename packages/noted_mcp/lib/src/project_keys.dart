// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:isolate';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart';

/// Derives a project phrase with a grant store's salt ([deriveProjectKey]).
typedef DeriveProjectKey = Future<Uint8List> Function(String phrase, String salt);

/// As [DeriveProjectKey], for a server that gives connections turns: [connectionId] is
/// whose call waits for it.
typedef DeriveForConnection = Future<Uint8List> Function(String connectionId, String phrase, String salt);

/// Compares a derived key with one binding ([projectKeyMatches]).
typedef MatchProjectKey = bool Function(Uint8List key, {required String salt, required String hash});

/// The project phrases a server was called with (0309), remote or local: each is
/// derived once in an isolate of its own, and its key kept in memory. The phrase
/// itself is never kept.
final class ProjectKeys {
  ProjectKeys({DeriveProjectKey? deriveKey, DeriveForConnection? deriveFor, MatchProjectKey? matchKey})
    : _derive = deriveFor ?? ((_, phrase, salt) => (deriveKey ?? _deriveInIsolate)(phrase, salt)),
      _match = matchKey ?? projectKeyMatches;

  final DeriveForConnection _derive;
  final MatchProjectKey _match;

  /// How many derived keys are kept, of every connection together and of right and
  /// wrong phrases alike.
  static const int kept = 64;

  // The derived keys by [projectCacheId], the least recently used first. Never
  // a phrase. What a key opens is still checked against the grants every call.
  final Map<String, Future<Uint8List>> _keys = {};
  final Uint8List _secret = newProjectCacheSecret();

  // An isolate of its own, so one call's derivation never blocks another call.
  static Future<Uint8List> _deriveInIsolate(String phrase, String salt) => Isolate.run(() => deriveProjectKey(phrase, salt));

  // The derived key of [phrase] for one connection, from [_keys] or worked out
  // now. Its equal calls at once share one derivation; a failed one isn't kept.
  Future<Uint8List> _keyOf(String connectionId, String phrase, String salt) {
    final id = projectCacheId(_secret, connectionId: connectionId, phrase: phrase, salt: salt);
    final kept = _keys.remove(id);
    if (kept != null) return _keys[id] = kept; // now the last used
    final made = _keys[id] = Future.sync(() => _derive(connectionId, phrase, salt));
    if (_keys.length > ProjectKeys.kept) _keys.remove(_keys.keys.first);
    made.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_keys[id], made)) _keys.remove(id);
      },
    );
    return made;
  }

  /// Whether [phrase] is a binding's, for each binding asked. Without a phrase
  /// nothing is worked out and none is; with one the work is the same whether it
  /// is right or not: one derivation with the grant store's [salt] the first time
  /// this connection sends it, and one comparison for each binding every time.
  Future<bool Function({required String salt, required String hash})> opener(
    String connectionId,
    String? phrase,
    String salt,
  ) async {
    if (phrase == null || phrase.isEmpty) return ({required String salt, required String hash}) => false;
    final key = await _keyOf(connectionId, phrase, salt);
    return ({required String salt, required String hash}) => _match(key, salt: salt, hash: hash);
  }
}
