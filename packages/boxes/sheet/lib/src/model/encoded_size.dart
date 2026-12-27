// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'json_value.dart';
import 'sheet_codec.dart';
import 'sheet_data.dart';
import 'sheet_limits.dart';

/// How often [encodedBytes] ran, for the tests that count encodes.
int exactSizes = 0;

/// The UTF-8 bytes of [data] as stored.
int encodedBytes(SheetData data) {
  exactSizes++;
  return utf8Bytes(jsonEncode(const SheetCodec().encode(data)));
}

/// The cap [after] is over and grew past from [before], or null. The data is
/// encoded only when the estimate says it may be over.
SheetRefusalReason? overCap(SheetData before, SheetData after, SheetLimits limits) {
  bool over(int now, int most, int old) => now > most && now > old;
  if (over(after.sheets.length, limits.sheets, before.sheets.length)) return SheetRefusalReason.tooManySheets;
  if (over(after.filled, limits.cells, before.filled)) return SheetRefusalReason.tooManyCells;
  if (over(after.styles.length, limits.styles, before.styles.length)) return SheetRefusalReason.tooManyStyles;
  if (after.estimatedBytes > limits.encodedBytes) {
    final now = encodedBytes(after);
    if (now > limits.encodedBytes && now > encodedBytes(before)) return SheetRefusalReason.tooLarge;
  }
  return null;
}
