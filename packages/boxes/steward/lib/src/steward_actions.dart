// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show Listenable;
import 'package:noted_core/noted_core.dart' show StewardLevel;

/// One thing to switch about a steward replacing text others wrote in a box.
final class StewardReplaceChoice {
  const StewardReplaceChoice({required this.key, required this.steward, required this.allow, required this.on, required this.run});

  /// The steward's id, or its code where it has none.
  final String key;

  /// The steward's name as shown.
  final String steward;

  /// Allows it; false: stops it.
  final bool allow;

  /// Whether the right counts now: stored, confirmed on this machine, and the
  /// steward may write the box.
  final bool on;

  /// Makes the choice; throws what is fit to show when nothing was changed.
  final Future<void> Function() run;

  String get label => allow ? 'Let $steward replace text I wrote' : 'Stop $steward replacing text I wrote';
}

/// What the steward's boxes need from the app (0239): inserting them,
/// issuing and revoking Organize codes and the closed-writes switch (box
/// settings, kept out of undo), a box's steward level, and the inbox
/// actions. The app implements it and hands it to the modules' constructors;
/// it is not part of the Box API. Every method throws an exception whose
/// `toString()` is fit to show the user when nothing was changed.
abstract interface class StewardActions {
  /// Whether Insert → Steward is offered now: a writable binder page whose
  /// binder has no steward box or inbox yet.
  bool get canInsert;

  /// Insert → Steward: both boxes, one undo step.
  Future<void> insert();

  /// Issues an Organize code labelled [label] in the steward box [boxId];
  /// returns the code, shown once.
  Future<String> connect(String boxId, String label);

  Future<void> revoke(String boxId, String codeId);

  Future<void> setClosedWrites(String boxId, bool value);

  /// What to say beside the closed-writes switch of the steward box [boxId] while
  /// it isn't saved, for as long as it isn't; else null. [changes] tells when to ask again.
  String? closedWritesUnsaved(String boxId);

  /// Whether the switch was just turned on and that is being saved.
  bool closedWritesSaving(String boxId);

  Listenable get changes;

  /// The Organize codes of the open page's binder that are approved on this
  /// machine, by id with their labels (for "Steward: Read / Write /
  /// Organize").
  Map<String, String> get approvedCodes;

  /// Sets what the steward of [code] may do in box [boxId] on the open page.
  Future<void> setStewardLevel(String boxId, String code, StewardLevel level);

  /// What the steward of [code] may do in box [boxId] on the open page.
  StewardLevel stewardLevelOf(String boxId, String code);

  /// The levels the box menu offers for box [boxId] and [code]: all three on a
  /// note or flow box; Read and Organize on an AI box that [code] made; none
  /// on any other box, a user's own AI box included.
  Set<StewardLevel> stewardLevelsOffered(String boxId, String code);

  /// What the user can switch about stewards replacing text others wrote in box
  /// [boxId] on the open page: Allow for each steward approved here that has
  /// Write or Organize in a writable note box, Stop for each right the box
  /// holds, whoever it is for. Both while the right waits for its confirmation
  /// on this machine.
  List<StewardReplaceChoice> replaceChoices(String boxId);

  /// Asks which of [replaceChoices] to make, for a button that stands for all.
  Future<void> chooseReplace(String boxId);

  /// Whether box [boxId] on the open page has *Previous versions*.
  bool hasPreviousVersions(String boxId);

  /// Shows the earlier texts kept of box [boxId], each with Restore.
  Future<void> showPreviousVersions(String boxId);

  /// The rollover mode of box [boxId] on the open page, as its wire value
  /// (`off`, `size` or `steward`), or null when the box menu offers none (not a
  /// note or AI box, sealed, or read-only).
  String? rolloverModeOf(String boxId);

  /// The size limit in KB of box [boxId] (the default when none is stored).
  int rolloverLimitKbOf(String boxId);

  /// Sets the rollover mode of box [boxId] (a box setting, kept out of undo);
  /// [limitKb] only for `size`.
  Future<void> setRolloverMode(String boxId, String mode, {int? limitKb});

  /// Whether box [boxId] on the open page is an orphan the binder's steward
  /// could take: its owner no steward resolves to (its code was revoked, not
  /// replaced).
  bool isStewardOrphan(String boxId);

  /// "Assign to the steward": makes the binder's steward the owner of box
  /// [boxId] on the open page, with Organize. Deletes nothing. Throws an
  /// exception fit to show when nothing was changed.
  Future<void> assignToSteward(String boxId);

  /// Files (on the open page) or dismisses the inbox entry [entryId].
  Future<void> setEntryStatus(String inboxId, String entryId, String status);

  /// What the delete request [entryId] names, checked (in the binder,
  /// reached by the steward that asked): [what] in words for a confirmation,
  /// and whether it is a page (the page list confirms and offers Undo itself).
  /// Throws when it can't be deleted.
  ({String what, bool isPage}) describeDeleteRequest(String inboxId, String entryId);

  /// Delete… on a delete request: runs Noted's own delete of what it names
  /// (a page through the page list's confirmation and Undo; a box, confirmed
  /// by the caller, as one undo step), then dismisses the entry.
  Future<void> deleteRequested(String inboxId, String entryId, String source);

  /// What the steward box [boxId] on the open page shows instead of its
  /// settings now that the binder's steward is set up in Binder settings
  /// (curator stage 1): "Moved to Binder settings" for the box the settings
  /// were migrated from, "Not used: …" for any other steward box of a binder
  /// with settings there. Null: the box still holds its binder's steward.
  String? movedToBinderSettings(String boxId);
}
