// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'ai_code_format.dart' show aiKeyHash;
import 'box_settings.dart' show boxSettingsKey;

/// The length of a content revision in hex characters.
const int boxContentRevisionLength = 16;

/// The content revision of a box whose decoded data is [data]: the first
/// [boxContentRevisionLength] hex characters of the SHA-256 of the canonical
/// JSON (keys sorted) of the data without its top-level `settings` (run
/// 2026-12-13-01, task 7).
///
/// It is computed, never stored, so a box's saved form is unchanged. It is not
/// the `rev` (0020, 0199): a move or a resize, which mints a new `rev`, leaves
/// it as it was, and so does a change of the box's settings; two boxes with
/// equal content have the same one. AIs see it on reads and send it back as
/// `expect_revision` on a replacing write.
///
/// Call it only for data the caller already decodes for AI output: a supported
/// type and data version that isn't encrypted (invariant 2).
String boxContentRevision(Object? data) {
  Object? sort(Object? x) {
    if (x is Map) {
      final keys = [for (final k in x.keys) '$k']..sort();
      return {for (final k in keys) k: sort(x[k])};
    }
    if (x is List) return [for (final e in x) sort(e)];
    return x;
  }

  final content = data is Map
      ? {
          for (final e in data.entries)
            if ('${e.key}' != boxSettingsKey) e.key: e.value,
        }
      : data;
  return aiKeyHash(jsonEncode(sort(content))).substring(0, boxContentRevisionLength);
}
