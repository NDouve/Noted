// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../ai/ai_box.dart' show unrecognizedDocumentShape;
import '../ai/box_settings.dart';
import 'steward_write.dart';

// A correction: a steward replaces a note box whose text isn't its own last
// write, where the user allowed it (`settings.steward.replaceOthers`). The app
// is the only one that makes it; the closed server uses the rules here only to
// answer.

/// The `edit_box` argument that names the revision a replace is made over.
const String stewardExpectRevisionKey = 'expect_revision';

/// The refusal of a correction that names no revision.
const String stewardCorrectionNeedsRevisionText =
    'The box holds text this steward didn\'t write last. Read the box and send its revision as expect_revision to replace it.';

/// The refusal of an `edit_box` with both a label and a revision: the label is
/// its own write, so it can't depend on the revision.
const String stewardLabelWithRevisionText = 'Send the label in its own edit_box call, without expect_revision. Nothing was changed.';

/// The refusal of a `replace` without `content`; an empty string empties the box.
const String stewardReplaceNeedsContentText = 'replace needs content (send "" to empty the box). Nothing was changed.';

/// The closed server's answer to a correction.
const String stewardCorrectionClosedText = 'Noted must be open for this: the box holds text this steward didn\'t write last. Nothing was changed.';

/// What [stewardReplaceVerdict] refuses with when the right was switched on on
/// another computer and not confirmed here: the app asks the user.
const String stewardReplaceUnconfirmed = 'pending_replace_approval';

/// Whether the steward of [code] may replace the note box whose data is [data]:
/// [refusal] as [stewardEditRefusal] gives it for text that is the steward's own
/// last write. For any other text ([correction]) the user must have allowed it
/// for this steward ([BoxSettings.replacesOthers]) and confirmed it here
/// ([replaceConfirmed]; [stewardReplaceUnconfirmed] otherwise), on top of the
/// level. A box where it is off is refused as without the setting.
({String? refusal, bool correction}) stewardReplaceVerdict(
  Map<String, Object?> data,
  String code, {
  required StewardLevel confirmedHere,
  required bool replaceConfirmed,
  StewardRef? steward,
}) {
  final why = stewardEditRefusal(data, code, StewardWriteMode.replace, confirmedHere: confirmedHere, steward: steward);
  if (why != stewardReplaceChangedText) return (refusal: why, correction: false);
  final allowed = BoxSettings.read(settingsOfData(data))?.replacesOthers(steward ?? StewardRef.forCode(code)) ?? false;
  if (!allowed) return (refusal: why, correction: false);
  if (data['document'] is! Map) return (refusal: 'This box can\'t be read.', correction: true);
  if (unrecognizedDocumentShape(data) case final shape?) return (refusal: shape, correction: true);
  return (refusal: replaceConfirmed ? null : stewardReplaceUnconfirmed, correction: true);
}

/// [settings] without the steward's text mark: a correction never makes the
/// text the steward's own, so its next replace needs the right and the revision
/// again. [settings] itself when there is no mark.
Object? settingsWithoutStewardText(Object? settings) {
  if (BoxSettings.read(settings)?.stewardText == null) return settings;
  return boxSettingsWith(settings, (s) {
    final st = {for (final e in (s['steward']! as Map).entries) '${e.key}': e.value}..remove('text');
    if (st.isEmpty) {
      s.remove('steward');
    } else {
      s['steward'] = st;
    }
  });
}
