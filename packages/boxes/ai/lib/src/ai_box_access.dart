// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

import 'ai_alias_offer.dart';

/// A change to a box's connections or settings failed; [message] is fit to
/// show the user.
class AiBoxAccessException implements Exception {
  const AiBoxAccessException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// How a choice on screen stands while the box's page isn't saved.
enum AiUnsaved {
  /// It lets more in, and counts only once the page is saved.
  waiting('Not saved yet, so not in force.'),

  /// It is what counts here, and the page's file still has another.
  inForceHere('In force here, not saved yet.');

  const AiUnsaved(this.text);

  /// What is said beside the control.
  final String text;
}

/// What of a box's settings isn't saved (null: saved), and the ids of the codes
/// that wait for their save.
typedef AiUnsavedSettings = ({AiUnsaved? permission, AiUnsaved? ask, AiUnsaved? closed, Set<String> codes});

const AiUnsavedSettings aiAllSaved = (permission: null, ask: null, closed: null, codes: {});

/// What an AI box needs from the app to manage its own connections (per-box
/// codes, run 2026-11-01-02). The app implements it over its local
/// `ai-access.json` store and activity log and hands it to `AiModule`'s
/// constructor; it is not part of the Box API.
///
/// It notifies its listeners whenever codes, the box's settings or
/// the activity log change, so an open box can refresh.
abstract class AiBoxAccess implements Listenable {
  /// The codes of the box [boxId] (its Writer, if any, and its Readers),
  /// including expired ones. Empty when the store can't be read; see
  /// [problem].
  List<AiCode> connections(String boxId);

  /// Issues a new code for [boxId] with [role] (writer or reader) and the
  /// user's [label], optionally expiring at [expires]. Returns the code text,
  /// shown once and never stored. A new Writer retires the box's old Writer.
  /// Throws when the store can't be written; the message is for the user.
  Future<String> connect(
    String boxId, {
    required AiCodeRole role,
    required String label,
    DateTime? expires,
  });

  /// Revokes the code [codeId]: its requests are rejected at once.
  Future<void> revoke(String codeId);

  /// No longer used: approval is per code now (see [AiCode.approved]). A
  /// no-op kept so existing hosts still compile.
  @Deprecated('Approval is per code now')
  Future<void> revokeSession(String codeId, String sessionId);

  /// Whether every write to [boxId] asks the user first.
  bool askBeforeWrite(String boxId);

  Future<void> setAskBeforeWrite(String boxId, bool value);

  /// What the box's Writer code may do (default [AiWriterPermission.append]).
  AiWriterPermission writerPermission(String boxId);

  Future<void> setWriterPermission(String boxId, AiWriterPermission value);

  /// Whether `noted_mcp` may write this box itself while Noted is closed,
  /// without a question. Always false while [askBeforeWrite] is on.
  bool closedWrites(String boxId);

  Future<void> setClosedWrites(String boxId, bool value);

  /// The box's activity log, newest last, including what `noted_mcp` did
  /// while Noted was closed ([AiActivityEntry.extra] `"closed": true`).
  List<AiActivityEntry> activity(String boxId);

  /// The alias names saved on this computer for the code [codeId] (0272), in
  /// the order saved. Empty when there are none or aliases aren't available.
  List<String> aliasNames(String codeId);

  /// Removes the alias [name] if it still holds the code [codeId]. Returns what
  /// to tell the user when it couldn't be done, else null.
  Future<String?> removeAlias(String name, String codeId);

  /// The offer to save the new code [code] under an alias, or null when this
  /// host has no alias store.
  AiAliasOffer? aliasOffer(String code);

  /// What to say while a change to [boxId] that lets more in waits long for its
  /// save, else null. Until it ends no other such change is made.
  String? waiting(String boxId);

  /// What of the settings of [boxId] isn't saved: a code that waits at once, the
  /// others once the save fails or takes long.
  AiUnsavedSettings unsaved(String boxId);

  /// A short message when the store can't be read right now, else null.
  String? get problem;
}

/// An [AiBoxAccess] with no app behind it (tests, or a host without AI
/// access): no connections, and connecting fails.
final class NoAiBoxAccess extends ChangeNotifier implements AiBoxAccess {
  @override
  List<AiCode> connections(String boxId) => const [];

  @override
  Future<String> connect(
    String boxId, {
    required AiCodeRole role,
    required String label,
    DateTime? expires,
  }) => Future.error(StateError('AI connections are not available here.'));

  @override
  Future<void> revoke(String codeId) async {}

  @override
  Future<void> revokeSession(String codeId, String sessionId) async {}

  @override
  bool askBeforeWrite(String boxId) => false;

  @override
  Future<void> setAskBeforeWrite(String boxId, bool value) async {}

  @override
  AiWriterPermission writerPermission(String boxId) => AiWriterPermission.append;

  @override
  Future<void> setWriterPermission(String boxId, AiWriterPermission value) async {}

  @override
  bool closedWrites(String boxId) => false;

  @override
  Future<void> setClosedWrites(String boxId, bool value) async {}

  @override
  List<AiActivityEntry> activity(String boxId) => const [];

  @override
  List<String> aliasNames(String codeId) => const [];

  @override
  Future<String?> removeAlias(String name, String codeId) async => null;

  @override
  AiAliasOffer? aliasOffer(String code) => null;

  @override
  String? waiting(String boxId) => null;

  @override
  AiUnsavedSettings unsaved(String boxId) => aiAllSaved;

  @override
  String? get problem => null;
}
