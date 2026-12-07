// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:cryptography/cryptography.dart';

import 'encrypted_codec.dart';

/// The scope KEKs unlocked in this run, in memory only, by scope and KDF
/// (design N2). Data keys are never kept here: each box keeps its own while
/// it is unlocked. Emptied by "lock all" (timeout, background, quit, the
/// command); a box's own Lock leaves it.
final class KeySession {
  final Map<String, SecretKeyData> _keks = {};

  /// Called after the set of KEKs held changes (a put, a remove, a clear), so
  /// the module can tell the app whether any KEK is held (R-3).
  void Function()? onChange;

  /// Bumped by every [clear] (lock all). An unlock or create that awaited
  /// something compares it with the value it started with and gives up, its
  /// keys destroyed, when a lock all happened meanwhile (review B1).
  int get generation => _generation;
  int _generation = 0;

  static String _key(String scope, KdfParams kdf) => '$scope\n${kdf.aadString}';

  /// The KEK of [scope] with [kdf], or null.
  SecretKeyData? kek(String scope, KdfParams kdf) {
    final k = _keks[_key(scope, kdf)];
    return k == null || k.hasBeenDestroyed ? null : k;
  }

  /// Keeps [kek] for [scope] with [kdf], replacing (and destroying) any other.
  void put(String scope, KdfParams kdf, SecretKeyData kek) {
    final key = _key(scope, kdf);
    final old = _keks[key];
    if (identical(old, kek)) return;
    old?.destroy();
    _keks[key] = kek;
    onChange?.call();
  }

  /// Drops the KEK of [scope] with [kdf] (it no longer opens its boxes).
  void remove(String scope, KdfParams kdf) {
    final old = _keks.remove(_key(scope, kdf));
    if (old == null) return;
    old.destroy();
    onChange?.call();
  }

  bool get isEmpty => _keks.isEmpty;

  int get length => _keks.length;

  /// Destroys every KEK (their bytes are overwritten where Noted owns them).
  void clear() {
    _generation++;
    for (final k in _keks.values) {
      k.destroy();
    }
    _keks.clear();
    onChange?.call();
  }
}
