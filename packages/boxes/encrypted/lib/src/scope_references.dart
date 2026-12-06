// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'encrypted_access.dart';
import 'encrypted_codec.dart';

/// One box's `kdf`, `kid` and `wrap` per scope, in memory only (design B1).
/// A new box of a scope that has one reuses its salt and cost and must be
/// made with a passphrase that unwraps its `wrap`, so a scope keeps one
/// passphrase.
final class ScopeReferences {
  final Map<String, ScopeReference> _byScope = {};

  /// The reference of [scope] this run has seen, or null.
  ScopeReference? operator [](String scope) => _byScope[scope];

  /// Remembers [data]'s reference unless its scope has one. Called for every
  /// encrypted box the module mounts, creates or unlocks, on any canvas.
  void feed(EncryptedBoxData data) => _byScope.putIfAbsent(data.scope, () => data.reference);

  /// Replaces the reference of [data]'s scope (after a rewrap into it).
  void replace(EncryptedBoxData data) => _byScope[data.scope] = data.reference;

  /// The reference of [scope]: the one already seen, or else the first
  /// encrypted box found on the scope's pages (loaded once, read-only,
  /// through the module's own codec). [skipped] tells whether some pages
  /// couldn't be read, so a missing reference may only be unseen.
  Future<({ScopeReference? reference, bool skipped})> resolve(String scope, EncryptedBoxAccess access) async {
    final known = _byScope[scope];
    if (known != null) return (reference: known, skipped: false);
    final pages = access.pagesOfScope(scope);
    const codec = EncryptedCodec();
    for (final load in pages.loaders) {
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
          if (data.scope != scope) continue;
          feed(data);
          return (reference: data.reference, skipped: pages.skipped);
        } on Object {
          continue;
        }
      }
    }
    return (reference: _byScope[scope], skipped: pages.skipped);
  }

  void clear() => _byScope.clear();
}
