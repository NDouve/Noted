// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_limits.dart';
import 'json_value.dart';

/// [text] for comparing without case.
String foldCase(String text) => text.toLowerCase();

final RegExp _lineBreak = RegExp('[\r\n\u0085\u2028\u2029]');

bool hasLineBreak(String text) => text.contains(_lineBreak);

/// Whether [name] can name a field or a view, others aside.
bool isCollectionName(String name) =>
    name.isNotEmpty && name.length <= CollectionLimits.nameLength && name.trim() == name && !hasLineBreak(name);

/// Whether [name] can name a choice, others aside. A `;` separates choices.
bool isChoiceName(String name) => isCollectionName(name) && !name.contains(';');

bool isCollectionUnit(String unit) =>
    unit.isNotEmpty && unit.length <= CollectionLimits.unitLength && unit.trim() == unit && !hasLineBreak(unit);

/// [wanted] if no name in [taken] is the same, else with the first free number
/// from 2 after it, within the length of a name.
String freeName(String wanted, Iterable<String> taken) {
  final folded = {for (final name in taken) foldCase(name)};
  var name = wanted;
  for (var n = 2; folded.contains(foldCase(name)); n++) {
    final tail = ' $n';
    name = '${cutText(wanted, CollectionLimits.nameLength - tail.length).trimRight()}$tail';
  }
  return name;
}

/// [name] on one line and within the length of a name; [or] if nothing is
/// left.
String cleanName(String name, String or) {
  final clean = cutText(oneLine(name), CollectionLimits.nameLength).trim();
  return clean.isEmpty ? or : clean;
}

// `\s` leaves out U+0085, which is a line break too.
final RegExp _spaces = RegExp('[\\s\u0085]+');

/// [name] with each run of spaces and line breaks as one space.
String oneLine(String name) => name.replaceAll(_spaces, ' ').trim();
