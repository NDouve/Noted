// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'encrypted_access.dart';
import 'encrypted_codec.dart';

/// The boxes per scope that a new box can join, in memory only (design B1).
/// A new box of a scope reuses the salt and cost of a box that opens with the
/// scope's passphrase, so a scope keeps one passphrase.
///
/// A reference is *verified* once its box has been unlocked with the real key
/// (review N3); until then boxes are only *candidates*, so a foreign or
/// tampered box seen first never blocks the scope: a new box adopts the
/// candidate that the passphrase opens.
final class ScopeReferences {
  final Map<String, ScopeReference> _verified = {};
  final Map<String, List<ScopeReference>> _candidates = {};

  /// The most candidates kept per scope.
  static const int maxCandidates = 8;

  /// The verified reference of [scope], or null.
  ScopeReference? operator [](String scope) => _verified[scope];

  /// Keeps [data]'s reference as a candidate of its scope (every encrypted box
  /// the module mounts, creates or unlocks, on any canvas). Boxes whose key
  /// parameters this build won't derive with are left out.
  void feed(EncryptedBoxData data) {
    if (!data.kdf.withinBounds) return;
    final list = _candidates.putIfAbsent(data.scope, () => []);
    if (list.any((r) => r.kid == data.kid && r.kdf == data.kdf) || list.length >= maxCandidates) return;
    list.add(data.reference);
  }

  /// [data]'s box opened with the real key of its scope: its reference is the
  /// scope's verified one. Also called after a rewrap into a scope.
  void verify(EncryptedBoxData data) {
    if (!data.kdf.withinBounds) return;
    _verified[data.scope] = data.reference;
    feed(data);
  }

  /// After a rewrap into [data]'s scope (design: a rewrap replaces the scope
  /// reference).
  void replace(EncryptedBoxData data) => verify(data);

  /// The candidates of [scope] seen so far, verified one first.
  List<ScopeReference> candidates(String scope) {
    final v = _verified[scope];
    return [?v, for (final r in _candidates[scope] ?? const <ScopeReference>[]) if (r.kid != v?.kid) r];
  }

  /// What a new box of [scope] can join: the verified reference, or else the
  /// candidates (those seen, then those on the scope's pages, loaded once,
  /// read-only, through the module's own codec). [skipped] tells whether some
  /// pages couldn't be read, so an empty answer may only be unseen.
  Future<({ScopeReference? verified, List<ScopeReference> candidates, bool skipped})> resolve(
    String scope,
    EncryptedBoxAccess access,
  ) async {
    final known = _verified[scope];
    if (known != null) return (verified: known, candidates: [known], skipped: false);
    final pages = access.pagesOfScope(scope);
    const codec = EncryptedCodec();
    for (final load in pages.loaders) {
      if ((_candidates[scope]?.length ?? 0) >= maxCandidates) break;
      final NotedPage page;
      try {
        page = await load();
      } on Object {
        continue;
      }
      for (final node in page.nodes) {
        if (node is! BoxRecord || node.typeId != encryptedBoxTypeId) continue;
        if (node.dataVersion > codec.dataVersion) continue;
        try {
          final data = codec.decode(node.data?.decode(), node.dataVersion);
          if (data.scope == scope) feed(data);
        } on Object {
          continue;
        }
      }
    }
    return (verified: _verified[scope], candidates: candidates(scope), skipped: pages.skipped);
  }

  void clear() {
    _verified.clear();
    _candidates.clear();
  }
}
