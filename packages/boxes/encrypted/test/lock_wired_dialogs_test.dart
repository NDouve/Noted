// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3 (decision 0247): a dialog, sheet, menu or pushed route an
// encrypted box can reach closes when the box locks. This lists every one in
// the note module, the encrypted module and the canvas's open confirmation,
// and fails when one is not wired to a lock signal.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _names =
    'showDialog|showGeneralDialog|showModalBottomSheet|showBottomSheet|showMenu|'
    'showCupertinoDialog|showAdaptiveDialog|showSearch|DialogRoute|PopupRoute|'
    'MaterialPageRoute|PageRouteBuilder|ModalBottomSheetRoute|PopupMenuButton';

final RegExp _starts = RegExp(
  '\\b($_names)\\b|'
  r'\bNavigator\s*(?:\.\s*of\s*\([^)]*\))?\s*\.\s*(push\w*)\b|'
  r'rootNavigator:\s*true',
);

/// Calls that need no lock signal of their own, keyed `file:enclosing:call`,
/// with how many there are and the reason. The count is pinned: a new call of
/// the same kind in the same place fails until it is wired or listed here.
const Map<String, ({int count, String reason})> exempt = {
  'encrypted_module.dart:showPassphraseDialog:showDialog': (
    count: 1,
    reason: 'the passphrase prompt: it shows no decrypted content and holds no plaintext',
  ),
  'math_input.dart:mathMenuItem:rootNavigator': (
    count: 1,
    reason: 'only takes the root navigator context; the dialog is showMathDialog, checked in math_blocks.dart',
  ),
  'math_input.dart:_openBlockMath:rootNavigator': (
    count: 1,
    reason: 'only takes the root navigator context; the dialog is showMathDialog, checked in math_blocks.dart',
  ),
  'note_link_picker.dart:pickPage:showDialog': (
    count: 1,
    reason: 'the page picker lists page titles and paths only; the link dialog offers it only without a lock signal, secure copy or private input, so never in an encrypted box (tested in encrypted_module_test.dart)',
  ),
  'note_link_picker.dart:pickBox:showDialog': (
    count: 1,
    reason: 'the box picker is reached only from the same buttons as the page picker, so never in an encrypted box; an encrypted box in the list is labelled by its type',
  ),
  'table_menu.dart:_Handle:PopupMenuButton': (
    count: 1,
    reason: 'its itemBuilder starts with _MenuLockWatch, which closes the menu route on lock; tested in table_menu_lock_test.dart',
  ),
};

final RegExp _wired = RegExp(r'\blockSignal\s*:\s*(?!null\b)[A-Za-z_(]');

/// The name of the top-level declaration that holds [offset].
String enclosing(String source, int offset) {
  final lines = source.substring(0, offset).split('\n');
  for (var i = lines.length - 1; i >= 0; i--) {
    final line = lines[i];
    if (line.isEmpty || RegExp(r'^[\s})\]/@]').hasMatch(line)) continue;
    final type = RegExp(r'^(?:final |abstract |base |sealed )*(?:class|enum|mixin|extension)\s+(\w+)').firstMatch(line);
    if (type != null) return type.group(1)!;
    final head = line.split(RegExp(r'\(|=')).first;
    final id = RegExp(r'(\w+)\s*$').firstMatch(head);
    if (id != null) return id.group(1)!;
  }
  return '';
}

// The end of the call that starts at [from]: past its generics, to the
// matching close parenthesis. -1 if there is no call.
int _callEnd(String source, int from) {
  var i = from;
  while (i < source.length && source[i] != '(' && source[i] != '<' && source[i] != ';') {
    i++;
  }
  if (i >= source.length || source[i] == ';') return -1;
  if (source[i] == '<') {
    var depth = 0;
    for (; i < source.length; i++) {
      if (source[i] == '<') depth++;
      if (source[i] == '>' && source[i - 1] != '=') depth--;
      if (depth == 0) break;
    }
    i++;
    while (i < source.length && source[i] == ' ') {
      i++;
    }
    if (i >= source.length || source[i] != '(') return -1;
  }
  var depth = 0;
  for (; i < source.length; i++) {
    if (source[i] == '(') depth++;
    if (source[i] == ')' && --depth == 0) return i + 1;
  }
  return -1;
}

/// The calls in [source] (of [file]) that neither pass a non-null lock signal
/// nor are exempt. [used] counts the exempt calls met, by key.
List<String> unwired(String file, String source, {Map<String, int>? used}) {
  final bad = <String>[];
  // The text is read as one run of LF lines.
  final text = source.replaceAll('\r\n', '\n');
  for (final m in _starts.allMatches(text)) {
    final name = m.group(1) ?? m.group(2) ?? 'rootNavigator';
    // A `rootNavigator: true` argument belongs to the Navigator.of call before it.
    final isArg = m.group(1) == null && m.group(2) == null;
    final start = isArg ? text.lastIndexOf('Navigator', m.start) : m.start;
    final line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
    final key = '$file:${enclosing(text, m.start)}:$name';
    final end = isArg ? _callEnd(text, start) : _callEnd(text, m.end);
    final call = text.substring(start, end < 0 ? m.end : end);
    // A name that isn't a call (a type annotation, a doc comment) is skipped.
    if (end < 0 && !isArg) continue;
    if (_wired.hasMatch(call)) continue;
    final allowed = exempt[key];
    if (allowed != null) {
      used?.update(key, (n) => n + 1, ifAbsent: () => 1);
      continue;
    }
    bad.add('$file:$line $key');
  }
  return bad;
}

String _read(String path) => File(path).readAsStringSync();

void main() {
  const folders = ['../note/lib/src', 'lib/src', '../../noted_canvas/lib/src/open_confirm.dart'];

  List<File> sources() => [
    for (final p in folders)
      if (File(p).existsSync())
        File(p)
      else
        ...Directory(p).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
  ];

  test('every dialog, menu and route reachable from an encrypted box is wired to the lock signal', () {
    final all = sources();
    expect(all.length, greaterThan(10), reason: 'the source folders were found');
    final bad = <String>[];
    final used = <String, int>{};
    for (final f in all) {
      final name = f.path.split(RegExp(r'[\\/]')).last;
      bad.addAll(unwired(name, f.readAsStringSync(), used: used));
    }
    expect(bad, isEmpty, reason: 'not wired to the lock signal (or listed in exempt with a reason)');
    expect(
      used,
      {for (final e in exempt.entries) e.key: e.value.count},
      reason: 'every exemption is still there, and no more of them than listed',
    );
  });

  test('the check fails on an unwired variant', () {
    for (final (file, path) in [
      ('open_confirm.dart', '../../noted_canvas/lib/src/open_confirm.dart'),
      ('note_link.dart', '../note/lib/src/note_link.dart'),
      ('math_blocks.dart', '../note/lib/src/math_blocks.dart'),
    ]) {
      final text = _read(path);
      expect(unwired(file, text), isEmpty, reason: file);
      expect(unwired(file, text.replaceAll('lockSignal', 'unused')), isNotEmpty, reason: '$file without the signal');
      expect(unwired(file, text.replaceAll(RegExp(r'lockSignal:\s*[\w.?]+'), 'lockSignal: null')), isNotEmpty,
          reason: '$file with a null signal');
    }
    // The table menu is exempt only because of its wrapper; a second menu
    // button in the same class is caught.
    final menu = _read('../note/lib/src/table_menu.dart');
    expect(unwired('table_menu.dart', menu), isEmpty);
    final used = <String, int>{};
    expect(
      unwired(
        'table_menu.dart',
        menu.replaceFirst(
          'class _Handle extends StatelessWidget {',
          'class _Handle extends StatelessWidget {\n  Widget other() => PopupMenuButton<int>(itemBuilder: (_) => []);',
        ),
        used: used,
      ),
      isEmpty,
    );
    // Listed, but more of them than the pinned count: the main test fails.
    expect(used['table_menu.dart:_Handle:PopupMenuButton'], 2);
    expect(used['table_menu.dart:_Handle:PopupMenuButton'], isNot(exempt['table_menu.dart:_Handle:PopupMenuButton']!.count));
  });

  test('a new unwired dialog, menu or route is caught', () {
    const unwiredCalls = [
      'void f(c) => showDialog<void>(context: c, builder: (_) => const Text("a"));',
      'void f(c) => showDialog<Map<String, Object?>>(context: c, builder: (_) => const Text("a"));',
      'void f(c) => showGeneralDialog(context: c, pageBuilder: (_, _, _) => const Text("a"));',
      'void f(c) => showModalBottomSheet<void>(context: c, builder: (_) => const Text("a"));',
      'void f(c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const Text("a")));',
      'void f(c) => Navigator.push(c, DialogRoute<void>(context: c, builder: (_) => const Text("a")));',
      'Widget f() => PopupMenuButton<int>(itemBuilder: (_) => []);',
      'final c = Navigator.of(context, rootNavigator: true).context;',
      'void f(c) => showDialog<void>(context: c, builder: (_) => D(lockSignal: null));',
    ];
    for (final source in unwiredCalls) {
      expect(unwired('x.dart', source), isNotEmpty, reason: source);
    }
    expect(
      unwired('x.dart', 'void f(c) => showDialog<Map<String, Object?>>(context: c, builder: (_) => D(lockSignal: s));'),
      isEmpty,
    );
  });
}
