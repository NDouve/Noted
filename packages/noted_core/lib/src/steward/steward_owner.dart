// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../ai/ai_box.dart' show aiBoxTypeId;
import '../ai/box_settings.dart';
import '../format/flow/flow_data.dart' show flowDataVersion, flowTypeId;
import '../model/box_types.dart' show isEncryptedBox;
import '../model/page.dart';
import 'steward_write.dart' show stewardNewAiDataVersion;

// Box ownership belongs to the binder's steward, not to the code that made the
// box (task 4b). The pure parts: which boxes a steward owns, and which are
// orphans (a steward owner that no steward resolves to).

/// What a box's owner says about the steward [ref] (see [stewardOwnershipOf]).
enum StewardOwnership {
  /// The box is the user's, or isn't a type a steward owns.
  none,

  /// The owner resolves to the steward (`owner.steward` is its id, or
  /// `owner.code` is a code it holds).
  resolves,

  /// A steward owner that doesn't resolve to the steward: reassign recovers it.
  orphan,

  /// A steward owner in settings of a version this build doesn't read: it
  /// can't be resolved or reassigned.
  orphanUnreadable,
}

/// Whether [typeId] at [dataVersion] is a box a steward owns: a note, flow or AI
/// box at data version 1 (invariant 2, 0250).
bool isStewardOwnableType(String typeId, int dataVersion) => switch (typeId) {
  'noted.note' => dataVersion == 1,
  flowTypeId => dataVersion == flowDataVersion,
  aiBoxTypeId => dataVersion == stewardNewAiDataVersion,
  _ => false,
};

/// What the owner of [box] says about the steward [ref], from the box's saved
/// data (read time only, nothing is written). An encrypted box takes no owner.
StewardOwnership stewardOwnershipOf(BoxRecord box, StewardRef ref) {
  if (!isStewardOwnableType(box.typeId, box.dataVersion) || isEncryptedBox(box)) return StewardOwnership.none;
  final raw = box.data;
  if (raw == null) return StewardOwnership.none;
  final Object? json;
  try {
    json = raw.decode();
  } on FormatException {
    return StewardOwnership.none;
  }
  if (json is! Map) return StewardOwnership.none;
  final settings = json[boxSettingsKey];
  final owner = settings is Map ? settings['owner'] : null;
  if (owner is! Map || owner['kind'] != 'steward') return StewardOwnership.none;
  final s = BoxSettings.read(settings);
  if (s == null) return StewardOwnership.orphanUnreadable;
  return s.ownedBy(ref) ? StewardOwnership.resolves : StewardOwnership.orphan;
}
