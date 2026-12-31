// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show AiAccessStore;

/// What the user is told when [switchReplaceRight] answers false.
const String replaceRightKeptText =
    "The steward can't replace your text now, but Noted couldn't clear the permission saved on this computer. "
    'If it is allowed again on another computer, Noted may not ask you here first.';

/// Switches the right of [steward] to replace text it didn't write in [box] on
/// or off: [savePage] puts it in the page, and [store] confirms it on this
/// device (0340).
///
/// On, the page is saved first. Off, the confirmation goes first, so the right
/// has ended here also when the page can't be saved and recovery saves the
/// change later. The page is saved whether or not the confirmation could be
/// removed, and the removal is then tried again. False: it is still there.
Future<bool> switchReplaceRight(
  AiAccessStore? store, {
  required String binder,
  required String steward,
  required String page,
  required String box,
  required bool on,
  required Future<void> Function() savePage,
}) async {
  void confirm() => store?.confirmStewardReplaceFor(binder: binder, steward: steward, page: page, box: box, on: on);
  if (on) {
    await savePage();
    confirm();
    return true;
  }
  bool ended() {
    try {
      confirm();
      return true;
    } on Object {
      return false;
    }
  }

  var gone = ended();
  try {
    await savePage();
  } finally {
    if (!gone) gone = ended();
  }
  return gone;
}
