// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_box_collection/collection_model.dart';
import 'package:noted_canvas/noted_canvas.dart' show IncomingFile;

import 'convert.dart' show ImportRunner, runInIsolate;
import 'converted_box.dart';
import 'csv.dart';
import 'csv_delimiter.dart';

/// Converts the `.csv` or `.tsv` [bytes] of a file called [name] to a
/// collection's `<stem>.noted-collection.json` in an isolate. Nothing is
/// written. A file over a cap of the box is refused, never cut. [delimiter] is
/// the one the user chose; without it the likeliest is taken.
Future<ConvertedBox> convertToCollection(
  String name,
  Uint8List bytes, {
  CsvDelimiter? delimiter,
  ImportRunner run = runInIsolate,
}) => run(() => convertToCollectionNow(name, bytes, delimiter: delimiter));

/// [convertToCollection] in the calling isolate.
ConvertedBox convertToCollectionNow(
  String name,
  Uint8List bytes, {
  CsvDelimiter? delimiter,
  CollectionLimits caps = const CollectionLimits(),
}) {
  try {
    final (build, unread, openQuote) = _csvToCollection(bytes, delimiter ?? csvDelimiters(name, bytes).first, caps);
    switch (build) {
      case null || CollectionBuilt(data: CollectionData(fields: [])):
        return const ConvertedBox(error: 'has nothing to import');
      case CollectionBuildRefused(:final message):
        // The notice puts its own full stop.
        return ConvertedBox(error: message.replaceFirst(RegExp(r'\.$'), ''));
      case CollectionBuilt(:final data, :final notes):
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        return ConvertedBox(
          file: IncomingFile('$stem$collectionFileSuffix', encodeCollectionFile(data)),
          report: [
            if (openQuote != null)
              'A quote on line $openQuote is never closed, so everything after it is in one value.',
            ...notes,
            if (unread > 0)
              '${unread == 1 ? '1 value has' : '$unread values have'} characters that aren\'t UTF-8, shown as \ufffd.',
          ],
        );
    }
  } on Object {
    return const ConvertedBox(error: 'can’t be read');
  }
}

/// The first line that isn't empty has the names, the others are records. Null
/// when no field has a text. With how many values weren't all UTF-8, and the
/// line of a quote that is never closed.
(CollectionBuild?, int, int?) _csvToCollection(Uint8List bytes, CsvDelimiter delimiter, CollectionLimits caps) {
  final builder = CollectionBuilder(limits: caps);
  String text;
  var isUtf8 = true;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    text = utf8.decode(bytes, allowMalformed: true);
    isUtf8 = false;
  }
  var hasNames = false, isBlank = true, unread = 0;
  var row = <String>[];
  final openQuote = scanCsv(
    text,
    delimiter.character,
    field: (value, quoted) {
      if (value.isNotEmpty) isBlank = false;
      if (!isUtf8 && value.contains('\ufffd')) unread++;
      // One field over the cap says it all. More blank ones are not kept, so
      // that a line of delimiters can't fill the memory.
      if (row.length <= caps.fields) {
        row.add(value);
      } else if (value.isNotEmpty) {
        row.last = value;
      }
      return true;
    },
    endRow: () {
      final done = row;
      row = [];
      if (!hasNames && done.length == 1 && done.single.isEmpty) return true;
      hasNames = true;
      return builder.addRow(done);
    },
  );
  return (isBlank ? null : builder.finish(), unread, openQuote);
}
