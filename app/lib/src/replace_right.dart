// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show AiAccessStore;

/// What [switchReplaceRight] answers when the page was saved and the confirmation
/// is still there.
const String replaceRightKeptText =
    "The steward can't replace your text now, but Noted couldn't clear the permission saved on this computer. "
    'If it is allowed again on another computer, Noted may not ask you here first.';

/// What it answers when neither the page nor the confirmation could be changed.
const String replaceRightNothingText =
    "Noted couldn't save the page or clear the permission saved on this computer, so the steward may be able to "
    'replace your text again later. Once saving works, switch this on and off again.';

/// Switches the right of [steward] to replace text it didn't write in [box] on
/// or off: [savePage] puts it in the page, and [store] confirms it on this
/// device (0340).
///
/// [savePage] gets what it runs once the page is saved, if the right was not
/// taken back meanwhile. On, that confirms it: the page is saved first. Off, the
/// confirmation goes first, so the right has ended here also when the page can't
/// be saved and recovery saves the change later. The page is saved whether or not the confirmation could be
/// removed, and the removal is then tried again. Null, or what to tell the user when
/// it is still there; throws what [savePage] throws when it is not.
Future<String?> switchReplaceRight(
  AiAccessStore? store, {
  required String binder,
  required String steward,
  required String page,
  required String box,
  required bool on,
  required Future<void> Function(void Function()? inForce) savePage,
}) async {
  void confirm() => store?.confirmStewardReplaceFor(binder: binder, steward: steward, page: page, box: box, on: on);
  if (on) {
    await savePage(confirm);
    return null;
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
    await savePage(null);
  } on Object {
    if (gone || ended()) rethrow;
    return replaceRightNothingText;
  }
  if (!gone) gone = ended();
  return gone ? null : replaceRightKeptText;
}
