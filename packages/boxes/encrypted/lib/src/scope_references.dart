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
///
/// Each reference remembers the page its box was seen on. A page that doesn't
/// allow encrypted boxes (its own choice or an inherited one, 0111, 0166) is
/// unsupported data: its references are not used, even when they were seen
/// before the page disallowed the type ([pageAllowed] is asked at every read).
final class ScopeReferences {
  final Map<String, _Seen> _verified = {};
  final Map<String, List<_Seen>> _candidates = {};

  /// Whether a page allows encrypted boxes now. Null: every page does.
  bool Function(String pageId)? pageAllowed;

  /// The most candidates kept per scope.
  static const int maxCandidates = 8;

  bool _usable(_Seen s) {
    final id = s.pageId;
    final allowed = pageAllowed;
    if (allowed == null) return true;
    // Fail closed: a reference with no known page can't show its page allows it.
    return id != null && allowed(id);
  }

  /// The verified reference of [scope], or null.
  ScopeReference? operator [](String scope) {
    final v = _verified[scope];
    return v != null && _usable(v) ? v.ref : null;
  }

  /// Keeps [data]'s reference as a candidate of its scope (every encrypted box
  /// the module mounts, creates or unlocks, on any canvas), seen on page
  /// [pageId]. Boxes whose key parameters this build won't derive with are
  /// left out.
  void feed(EncryptedBoxData data, {String? pageId}) {
    if (!data.kdf.withinBounds) return;
    final list = _candidates.putIfAbsent(data.scope, () => []);
    final at = list.indexWhere((s) => s.ref.kid == data.kid && s.ref.kdf == data.kdf);
    if (at >= 0) {
      // Seen again, perhaps on a page that allows it.
      if (pageId != null && !_usable(list[at])) list[at] = _Seen(list[at].ref, pageId);
      return;
    }
    if (list.length >= maxCandidates) {
      // Don't let references of disallowed pages crowd out usable ones.
      final dead = list.indexWhere((s) => !_usable(s));
      if (dead < 0) return;
      list.removeAt(dead);
    }
    list.add(_Seen(data.reference, pageId));
  }

  /// [data]'s box opened with the real key of its scope: its reference is the
  /// scope's verified one. Also called after a rewrap into a scope.
  void verify(EncryptedBoxData data, {String? pageId}) {
    if (!data.kdf.withinBounds) return;
    _verified[data.scope] = _Seen(data.reference, pageId);
    feed(data, pageId: pageId);
  }

  /// After a rewrap into [data]'s scope (design: a rewrap replaces the scope
  /// reference).
  void replace(EncryptedBoxData data, {String? pageId}) => verify(data, pageId: pageId);

  /// The candidates of [scope] seen so far, verified one first.
  List<ScopeReference> candidates(String scope) {
    final v = _verified[scope];
    final vRef = v != null && _usable(v) ? v.ref : null;
    return [
      ?vRef,
      for (final s in _candidates[scope] ?? const <_Seen>[])
        if (_usable(s) && s.ref.kid != vRef?.kid) s.ref,
    ];
  }

  int _usableCount(String scope) => (_candidates[scope] ?? const <_Seen>[]).where(_usable).length;

  /// What a new box of [scope] can join: the verified reference, or else the
  /// candidates (those seen, then those on the scope's pages, loaded once,
  /// read-only, through the module's own codec). [skipped] tells whether some
  /// pages couldn't be read, so an empty answer may only be unseen.
  ///
  /// A page that doesn't allow encrypted boxes is not decoded: the access
  /// leaves out the pages it knows disallow them, and a page whose own header
  /// disallows them is skipped once loaded (0166).
  Future<({ScopeReference? verified, List<ScopeReference> candidates, bool skipped})> resolve(
    String scope,
    EncryptedBoxAccess access,
  ) async {
    pageAllowed ??= access.pageAllowsEncrypted;
    final known = this[scope];
    if (known != null) return (verified: known, candidates: [known], skipped: false);
    final pages = access.pagesOfScope(scope);
    const codec = EncryptedCodec();
    for (final load in pages.loaders) {
      if (_usableCount(scope) >= maxCandidates) break;
      final NotedPage page;
      try {
        page = await load();
      } on Object {
        continue;
      }
      if (page.meta.boxTypeChoice(encryptedBoxTypeId) == false || !access.pageAllowsEncrypted(page.id)) continue;
      for (final node in page.nodes) {
        if (node is! BoxRecord || node.typeId != encryptedBoxTypeId) continue;
        if (node.dataVersion > codec.dataVersion) continue;
        try {
          final data = codec.decode(node.data?.decode(), node.dataVersion);
          if (data.scope == scope) feed(data, pageId: page.id);
        } on Object {
          continue;
        }
      }
    }
    return (verified: this[scope], candidates: candidates(scope), skipped: pages.skipped);
  }

  void clear() {
    _verified.clear();
    _candidates.clear();
  }
}

final class _Seen {
  const _Seen(this.ref, this.pageId);

  final ScopeReference ref;
  final String? pageId;
}
