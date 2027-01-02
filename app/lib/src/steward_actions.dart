// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_core/noted_core.dart' show StewardLevel;

import 'notebook.dart';
import 'previous_versions_dialog.dart';

/// The app's side of the steward's boxes (0239), over the notebook: given
/// lazily because the modules are built before the notebook.
class NotebookStewardActions implements StewardActions {
  NotebookStewardActions(this._notebook);

  final Notebook Function() _notebook;

  Notebook get _nb => _notebook();

  @override
  bool get canInsert {
    final id = _nb.currentId;
    final c = _nb.current;
    return id != null && c != null && !c.readOnly && _nb.binderOfPage(id) != null;
  }

  @override
  Future<void> insert() => _nb.insertSteward();

  @override
  Future<String> connect(String boxId, String label) => _nb.connectSteward(boxId, label);

  @override
  Future<void> revoke(String boxId, String codeId) => _nb.revokeSteward(boxId, codeId);

  @override
  Future<void> setClosedWrites(String boxId, bool value) => _nb.setStewardClosedWrites(boxId, value);

  @override
  String? closedWritesUnsaved(String boxId) => _nb.stewardClosedWritesUnsaved(boxId);

  @override
  bool closedWritesSaving(String boxId) => _nb.stewardClosedWritesSaving(boxId);

  @override
  Listenable get changes => _nb;

  @override
  String? movedToBinderSettings(String boxId) => _nb.stewardBoxMovedText(boxId);

  @override
  Map<String, String> get approvedCodes => _nb.stewardCodesApprovedHere();

  @override
  Future<void> setStewardLevel(String boxId, String code, StewardLevel level) => _nb.setStewardLevel(boxId, code, level);

  @override
  StewardLevel stewardLevelOf(String boxId, String code) => _nb.stewardLevelOf(boxId, code);

  @override
  Set<StewardLevel> stewardLevelsOffered(String boxId, String code) => _nb.stewardLevelsOffered(boxId, code);

  @override
  List<StewardReplaceChoice> replaceChoices(String boxId) => [
    for (final r in _nb.stewardReplaceChoices(boxId))
      StewardReplaceChoice(key: r.key, steward: r.steward, allow: r.allow, on: r.on, run: () => _told(r.run)),
  ];

  @override
  Future<void> chooseReplace(String boxId) => showReplaceChoicesDialog(replaceChoices(boxId));

  // A refusal is told here: neither the box's menu nor the dialog of choices
  // catches one. With no window to tell it in, it stays an error.
  Future<void> _told(Future<void> Function() change) async {
    try {
      await change();
    } on NotebookException catch (e) {
      final context = previousVersionsContextOf?.call();
      if (context == null || !context.mounted) rethrow;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(child: Text(e.message)),
          ),
          actions: [TextButton(autofocus: true, onPressed: () => Navigator.of(context).pop(), child: const Text('OK'))],
        ),
      );
    }
  }

  @override
  bool hasPreviousVersions(String boxId) => _nb.hasPreviousVersions(boxId);

  @override
  Future<void> showPreviousVersions(String boxId) => showPreviousVersionsDialog(_nb, boxId);

  @override
  String? rolloverModeOf(String boxId) => _nb.rolloverModeOf(boxId);

  @override
  int rolloverLimitKbOf(String boxId) => _nb.rolloverLimitKbOf(boxId);

  @override
  Future<void> setRolloverMode(String boxId, String mode, {int? limitKb}) => _nb.setBoxRollover(boxId, mode, limitKb: limitKb);

  @override
  bool isStewardOrphan(String boxId) => _nb.stewardBoxIsOrphan(boxId);

  @override
  Future<void> assignToSteward(String boxId) => _nb.assignStewardOrphan(boxId);

  @override
  Future<void> setEntryStatus(String inboxId, String entryId, String status) => _nb.setInboxEntryStatus(
    inboxId,
    entryId,
    status,
    filedPage: status == 'filed' ? _nb.currentId : null,
  );

  @override
  ({String what, bool isPage}) describeDeleteRequest(String inboxId, String entryId) {
    final t = _nb.stewardDeleteTarget(inboxId, entryId);
    return (what: t.what, isPage: t.box == null);
  }

  @override
  Future<void> deleteRequested(String inboxId, String entryId, String source) =>
      _nb.deleteRequestedBySteward(inboxId, entryId, source);
}
