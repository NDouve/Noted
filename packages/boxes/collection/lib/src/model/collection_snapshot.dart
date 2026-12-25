// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_data.dart';
import 'collection_limits.dart';
import 'collection_table.dart';
import 'json_value.dart';

/// The most characters of one value in the snapshot.
const int snapshotValueLength = 200;

/// The most UTF-8 bytes of the snapshot.
const int snapshotBytes = 32 * 1024;

/// Room for the last line, which says how many records are left out.
const int _room = 32;

/// The text snapshot of [data] (0035), which search reads: a line of headings,
/// then the records in saved order, tab between values. It reads no further
/// than it writes.
String collectionSnapshot(CollectionData data) {
  if (data.fields.isEmpty) return '';
  final table = readTable(data)!;
  final text = StringBuffer();
  var bytes = 0;
  // Whether the line fitted.
  bool add(Iterable<String> values) {
    final line = values.map(_short).join('\t');
    final size = utf8Bytes(line) + 1;
    if (bytes + size > snapshotBytes - _room) return false;
    if (bytes > 0) text.write('\n');
    text.write(line);
    bytes += size;
    return true;
  }

  add(table.columns.map((column) => column.field.heading));
  for (var row = 0; row < table.length; row++) {
    if (add(table.rowAt(row).map((value) => value.cell.text))) continue;
    final left = table.length - row;
    text.write('${bytes > 0 ? '\n' : ''}… ${groupedCount(left)} more ${left == 1 ? 'record' : 'records'}');
    break;
  }
  return text.toString();
}

/// A value stays on its line and in its column.
String _short(String value) {
  final cut = cutText(value, snapshotValueLength);
  return '${cut.replaceAll(RegExp(r'[\t\r\n]+'), ' ')}${cut.length < value.length ? '…' : ''}';
}
