// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the steward's boxes need from the app (0237): inserting them,
/// issuing and revoking Organize codes and the closed-writes switch (box
/// settings, kept out of undo), auto-commit on a note box, and the inbox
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

  /// The Organize codes of the open page's binder that are approved on this
  /// machine, by id with their labels (for "Let my steward add to this box").
  Map<String, String> get approvedCodes;

  /// Sets or clears auto-commit for the code [code] on the note box [boxId].
  Future<void> setAutoCommit(String boxId, String code, bool on);

  /// Files (on the open page) or dismisses the inbox entry [entryId].
  Future<void> setEntryStatus(String inboxId, String entryId, String status);

  /// Delete… on a delete request: runs Noted's own delete of what [source]
  /// names (`page:<id>` or `page:<id> box:<id>`), with its confirmation and
  /// Undo, then dismisses the entry.
  Future<void> deleteRequested(String inboxId, String entryId, String source);
}
