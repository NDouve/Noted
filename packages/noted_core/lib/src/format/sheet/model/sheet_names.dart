// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../engine/text.dart';
import 'json_value.dart';
import 'sheet_limits.dart';

final RegExp _badCharacters = RegExp(r'[\[\]:*?/\\]');

/// Whether [name] can be a sheet's name, others aside.
bool isSheetName(String name) =>
    name.isNotEmpty &&
    name.length <= SheetLimits.nameLength &&
    !_badCharacters.hasMatch(name) &&
    !name.startsWith("'") &&
    !name.endsWith("'");

/// Whether two sheet names are the same: they are, whatever their case.
bool sameSheetName(String a, String b) => foldText(a) == foldText(b);

/// [wanted] if no name in [taken] is the same, else with the first free number
/// from 2 after it, within the length of a name.
String freeSheetName(String wanted, Iterable<String> taken) {
  final folded = {for (final name in taken) foldText(name)};
  var name = wanted;
  for (var n = 2; folded.contains(foldText(name)); n++) {
    final tail = ' $n';
    final room = SheetLimits.nameLength - tail.length;
    name = '${cutText(wanted, room)}$tail';
  }
  return name;
}

/// The first free `Sheet 1`, `Sheet 2` and so on.
String nextSheetName(Iterable<String> taken) {
  final folded = {for (final name in taken) foldText(name)};
  var n = 1;
  while (folded.contains('sheet $n')) {
    n++;
  }
  return 'Sheet $n';
}

/// [name] with what a sheet's name can't have taken out; `Sheet` if nothing is
/// left.
String cleanSheetName(String name) {
  String trimmed(String text) => text.replaceAll(RegExp(r"^[\s']+|[\s']+$"), '');
  var clean = trimmed(name.replaceAll(_badCharacters, '_'));
  clean = trimmed(cutText(clean, SheetLimits.nameLength));
  return clean.isEmpty ? 'Sheet' : clean;
}
