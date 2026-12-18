// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_core/noted_core.dart';

import 'encrypted_codec.dart';

/// The pages of one scope that can be read now: a loader for each (read-only),
/// and whether some pages of the notebook couldn't be listed or read.
final class ScopePages {
  const ScopePages(this.loaders, {required this.skipped});

  static const ScopePages none = ScopePages([], skipped: false);

  final List<Future<NotedPage> Function()> loaders;
  final bool skipped;
}

/// What an encrypted box needs from the app. The app implements it and hands
/// it to `EncryptedModule`'s constructor; it is not part of the Box API.
///
/// It never sees plaintext or a data key. It sees a scope's KEK only to keep
/// it in secure storage when the user chose "Remember on this device".
abstract class EncryptedBoxAccess {
  /// The scope of a box created on the open page: [appScope] on a standalone
  /// page, [binderScope] in a binder.
  String scopeOfOpenPage();

  /// A short name for [scope] the user recognizes ("All standalone pages",
  /// the binder's title).
  String scopeLabel(String scope);

  /// The readable pages of [scope] (design B1), for finding a box to join.
  ScopePages pagesOfScope(String scope);

  /// Whether page [pageId] allows encrypted boxes (its own choice and the ones
  /// it inherits, 0111, 0166). A page that doesn't holds unsupported data: its
  /// boxes are never decoded for scope discovery.
  bool pageAllowsEncrypted(String pageId);

  /// Whether a KEK can be remembered on this device (not on Linux or the
  /// web, 0009).
  bool get canRemember;

  /// Whether copying from an encrypted box is available: where the copy can
  /// be kept out of clipboard history (not on the web or Linux, 0010).
  bool get canCopy;

  /// Whether this build may create, unlock or derive keys for encrypted boxes.
  /// False on the web until its Argon2id is checked against the RFC 9106
  /// known answer in CI (design N12): boxes show locked, with why.
  bool get canOpen;

  /// The remembered KEK stored under [name], or null.
  Future<List<int>?> readKek(String name);

  /// Remembers [kek] under [name].
  Future<void> writeKek(String name, List<int> kek);

  /// Forgets every remembered KEK on this device ("Forget on this device").
  Future<void> forgetKeks();

  /// Asks for the device's biometrics or PIN before a remembered KEK is used.
  /// False when it fails, is cancelled or isn't available.
  Future<bool> authenticate(String reason);

  /// Puts [text] on the clipboard as a secure copy (0010): kept out of
  /// clipboard history and cloud sync, cleared after the timeout, on lock and
  /// on quit. True once the text is copied; false when copying is
  /// unavailable or failed (Cut then keeps the text).
  ///
  /// [origin] is the editor generation that asks (an opaque object that
  /// reaches nothing), [boxId] the box and [pageId] its page (a copy of a page
  /// has the same box ids). A copy still waiting for its turn when
  /// its generation ends ([cancelCopies]) answers false and sends nothing.
  Future<bool> secureCopy(String text, {required Object origin, required String boxId, required String pageId});

  /// Cancels the copies of [origin] that still wait for their turn (an editor
  /// generation ended); null cancels every waiting copy (Lock all, quit). A
  /// copy already sent finishes.
  void cancelCopies({Object? origin});

  /// A box's own Lock (0010): cancels that box's waiting copies and clears the
  /// clipboard if it still holds the live secure copy of [boxId], whichever
  /// editor generation made it; another box's copy, or the same box id on
  /// another page ([pageId]), is left. Both are required: a box id alone does
  /// not say whose copy it is.
  void clearBoxCopy({required String boxId, required String pageId});

  /// Cancels every waiting copy and clears the clipboard if it holds a live
  /// secure copy, whichever box made it.
  void clearSecureCopy();

  /// Notifies when every box must lock: the timeout, the app going to the
  /// background, quit, or [lockAllNow].
  Listenable get lockAll;

  /// Locks every box now (the `noted.encrypted.lockAll` command).
  void lockAllNow();

  /// Whether any encrypted box is unlocked, for screen capture and task
  /// snapshot protection. The module calls it when that changes.
  void setAnyUnlocked(bool any);

  /// Whether the module holds any scope KEK (kept until lock all, N2), box
  /// mounted or not. The auto-lock runs while one is held, so leaving a page
  /// doesn't keep the scope open past the timeout (review R-3).
  void setKeysHeld(bool held);

  /// A context for the module's dialogs when a command has none (creating a
  /// box), or null while there is no window.
  BuildContext? get dialogContext;
}

/// A [Listenable] that notifies when [fire] is called: the "lock all"
/// signal of an [EncryptedBoxAccess].
class LockPulse extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// An [EncryptedBoxAccess] with no app behind it (tests, a host without
/// one): no remembering, no biometrics, copy does nothing.
class NoEncryptedBoxAccess implements EncryptedBoxAccess {
  NoEncryptedBoxAccess({this.context});

  /// Returns the dialog context, if any.
  final BuildContext? Function()? context;

  final LockPulse _lockAll = LockPulse();

  @override
  String scopeOfOpenPage() => appScope;

  @override
  String scopeLabel(String scope) => scope == appScope ? 'All standalone pages' : 'This binder';

  @override
  ScopePages pagesOfScope(String scope) => ScopePages.none;

  @override
  bool pageAllowsEncrypted(String pageId) => true;

  @override
  bool get canRemember => false;

  @override
  bool get canCopy => false;

  @override
  bool get canOpen => true;

  @override
  Future<List<int>?> readKek(String name) async => null;

  @override
  Future<void> writeKek(String name, List<int> kek) async {}

  @override
  Future<void> forgetKeks() async {}

  @override
  Future<bool> authenticate(String reason) async => false;

  @override
  Future<bool> secureCopy(String text, {required Object origin, required String boxId, required String pageId}) async => false;

  @override
  void cancelCopies({Object? origin}) {}

  @override
  void clearBoxCopy({required String boxId, required String pageId}) {}

  @override
  void clearSecureCopy() {}

  @override
  Listenable get lockAll => _lockAll;

  @override
  void lockAllNow() => _lockAll.fire();

  @override
  void setAnyUnlocked(bool any) {}

  @override
  void setKeysHeld(bool held) {}

  @override
  BuildContext? get dialogContext => context?.call();
}
