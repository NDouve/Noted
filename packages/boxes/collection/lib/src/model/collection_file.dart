// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'collection_caps.dart';
import 'collection_codec.dart';
import 'collection_data.dart';
import 'collection_limits.dart';
import 'collection_names.dart';

// The `.noted-collection.json` file: `{"format": "noted-collection", "v": 1, "data":
// <the box's data>}`. An import makes it in memory for the module to read.

/// The name ending of a collection file.
const String collectionFileSuffix = '.noted-collection.json';

/// The `format` value of a collection file.
const String collectionFileFormat = 'noted-collection';

/// What the file has around its data, at most.
const int _envelopeBytes = 256;

/// Whether [name] is a collection file's name (any case).
bool isCollectionFileName(String name) => name.toLowerCase().endsWith(collectionFileSuffix);

/// The collection file of [data], ids and unknown keys included.
Uint8List encodeCollectionFile(CollectionData data) => utf8.encode(
  jsonEncode({
    'format': collectionFileFormat,
    'v': const CollectionCodec().dataVersion,
    'data': const CollectionCodec().encode(data),
  }),
);

/// What [decodeCollectionFile] read.
sealed class CollectionFileRead {
  const CollectionFileRead();
}

final class CollectionFileOk extends CollectionFileRead {
  const CollectionFileOk(this.data);

  final CollectionData data;
}

/// The file was refused; [reason] follows the file's name.
final class CollectionFileRefused extends CollectionFileRead {
  const CollectionFileRefused(this.reason);

  final String reason;
}

/// Reads a collection file as saved data is read. Refused: not a collection file, a
/// newer version, data that can't be read, data over a cap, and names that a
/// box wouldn't take ([isCollectionName], [isChoiceName]) or that aren't
/// unique. The size is checked before anything is read.
CollectionFileRead decodeCollectionFile(List<int> bytes, {CollectionLimits limits = const CollectionLimits()}) {
  CollectionFileRefused over(CollectionRefusalReason reason) =>
      CollectionFileRefused('is over a limit. ${collectionRefusalMessage(reason, limits)}');
  if (bytes.length > limits.encodedBytes + _envelopeBytes) return over(CollectionRefusalReason.tooLarge);
  const codec = CollectionCodec();
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return const CollectionFileRefused('is not a collection file');
  }
  if (json is! Map || json['format'] != collectionFileFormat) {
    return const CollectionFileRefused('is not a collection file');
  }
  final version = json['v'];
  if (version is! int || version < 1) return const CollectionFileRefused('is not a collection file');
  if (version > codec.dataVersion) return const CollectionFileRefused('was made by a newer version of Noted');
  final CollectionData data;
  try {
    data = codec.decode(json['data'], version);
  } on FormatException {
    return const CollectionFileRefused('holds a collection that can\'t be read');
  }
  final reason = firstCapOver(data, limits);
  if (reason != null) return over(reason);
  final names = _namesProblem(data);
  return names == null ? CollectionFileOk(data) : CollectionFileRefused(names);
}

/// Why the names of [data] can't come from a file, or null. Data on a page
/// with such names is still read.
String? _namesProblem(CollectionData data) {
  String? of(String kind, Iterable<String> names, [String where = '']) {
    final seen = <String>{};
    for (final name in names) {
      if (hasLineBreak(name)) return 'has a line break in the name of a $kind';
      if (name.trim().isEmpty) return 'has a $kind without a name';
      if (!isCollectionName(name)) return 'has a space at an end of the name of a $kind, "$name"';
      if (!seen.add(foldCase(name))) return 'has two ${kind}s called "$name"$where';
    }
    return null;
  }

  if (of('field', data.fields.map((field) => field.name)) case final problem?) return problem;
  if (of('view', data.views.map((view) => view.name)) case final problem?) return problem;
  for (final field in data.fields) {
    final choices = field.choices.map((choice) => choice.name);
    if (of('choice', choices, ' in the field "${field.name}"') case final problem?) return problem;
    for (final name in choices) {
      if (name.contains(';')) return 'has a choice with a semicolon, "$name". A semicolon separates choices';
    }
  }
  return null;
}
