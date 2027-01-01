// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The longest folder name Noted makes from a title, in UTF-16 units,
/// including the ` N` suffix.
const int binderFolderNameLimit = 80;

/// How many times the final check cuts one more unit before it gives up.
const int _finalCuts = 8;

/// The folder name for a binder titled [title], with the number [number] as
/// ` N` when it is above 1; null when no name can be made (an empty result, or
/// no room for one character plus the suffix).
///
/// [maxUnits] is the room the path budget leaves for the whole name (Windows:
/// the longest existing path inside the folder, with the suffix, stays under
/// 260 characters). It never raises the 80-unit limit.
///
/// Rules (run again on the cut name, and on the final name):
///  - characters invalid in Windows names, and controls, become `_`;
///  - leading and trailing spaces and trailing dots go;
///  - a reserved device name (the stem before the first dot), `.lock` and
///    `desktop.ini` get `_` appended;
///  - a name starting with `~$` or `.` gets a `_` prefix, `_vti_` anywhere in it
///    becomes `_vti-`, and `templates`, `recovery` and `deleted-attachments` get a `_` prefix;
///  - a name ending in `.assets` has that dot replaced by `_`, so that
///    discovery and sync never read the folder as an attachment folder.
String? binderFolderNameForTitle(String title, {int number = 1, int? maxUnits}) {
  final suffix = number > 1 ? ' $number' : '';
  final room = _min(binderFolderNameLimit, maxUnits ?? binderFolderNameLimit) - suffix.length;
  final whole = _sanitize(title);
  if (whole.isEmpty || room < 1) return null;
  for (var i = 0; i < _finalCuts + 1; i++) {
    final limit = room - i;
    if (limit < 1) return null;
    final core = _sanitize(_cut(whole, limit));
    if (core.isEmpty) return null;
    // Sanitizing can add a unit (a `_`): cut again until it fits.
    final name = '$core$suffix';
    if (name.length > _min(binderFolderNameLimit, maxUnits ?? binderFolderNameLimit)) continue;
    if (_final(core, suffix)) return name;
  }
  return null;
}

int _min(int a, int b) => a < b ? a : b;

/// Whether the folder name [folder] is the one for [title], with or without a
/// number, ignoring case. [maxUnits] as for [binderFolderNameForTitle].
bool folderNameFits(String folder, String title, {int? maxUnits}) {
  final name = folder.toLowerCase();
  if (binderFolderNameForTitle(title, maxUnits: maxUnits)?.toLowerCase() == name) return true;
  final n = int.tryParse(RegExp(r' (\d{1,3})$').firstMatch(name)?[1] ?? '') ?? 0;
  return n > 1 && binderFolderNameForTitle(title, number: n, maxUnits: maxUnits)?.toLowerCase() == name;
}

// The cut at [limit] units, never inside a surrogate pair.
String _cut(String s, int limit) {
  if (s.length <= limit) return s;
  var end = limit;
  final last = s.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) end--;
  return s.substring(0, end);
}

final RegExp _invalid = RegExp(r'[<>:"/\\|?*\x00-\x1f]');
final RegExp _reserved = RegExp(r'^(CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³]|CONIN\$|CONOUT\$)$');

String _sanitize(String name) {
  var n = name.replaceAll(_invalid, '_');
  n = n.replaceAll(RegExp(r'^ +'), '').replaceAll(RegExp(r'[. ]+$'), '');
  if (n.isEmpty) return n;
  final dot = n.indexOf('.');
  final stemEnd = dot < 0 ? n.length : dot;
  final stem = n.substring(0, stemEnd);
  final lower = n.toLowerCase();
  if (lower == '.lock' || lower == 'desktop.ini') {
    n = '${n}_';
  } else if (_reserved.hasMatch(stem.trim().toUpperCase())) {
    // The underscore goes on the stem, so the name stays reserved no longer.
    n = '${stem}_${n.substring(stemEnd)}';
  }
  if (n.startsWith('~\$') || n.startsWith('.')) n = '_$n';
  // `_vti_` anywhere in a name is a SharePoint marker: it is made `_vti-`.
  n = n.replaceAll(RegExp('_vti_', caseSensitive: false), '_vti-');
  final k = n.toLowerCase();
  if (k == 'templates' || k == 'recovery' || k == 'deleted-attachments') n = '_$n';
  if (n.toLowerCase().endsWith('.assets')) {
    n = '${n.substring(0, n.length - '.assets'.length)}_${n.substring(n.length - 'assets'.length)}';
  }
  return n;
}

// The final name is a folder discovery reads as a binder folder and no
// attachment path (R-8): not dotted, not `*.assets`, not `templates`, and
// stable under the sanitizer.
bool _final(String core, String suffix) {
  final k = '$core$suffix'.toLowerCase();
  if (k.startsWith('.') || k.endsWith('.assets') || k == 'templates') return false;
  return core == _sanitize(core);
}
