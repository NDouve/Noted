// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3 (decision 0247): a dialog an encrypted box can reach closes when
// the box locks. This lists every dialog, sheet and root-navigator push in the
// note module, the encrypted module and the canvas's open confirmation, and
// fails when one is not wired to a lock signal.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _calls = RegExp(
  r'\b(showDialog|showGeneralDialog|showModalBottomSheet|showMenu|showCupertinoDialog|showAdaptiveDialog)\b\s*(<[^>(]*>)?\s*\(|rootNavigator:\s*true',
);

/// Calls that show no decrypted content and need no lock signal, by file and
/// call name, with the reason.
const Map<String, String> exempt = {
  'encrypted_module.dart:showDialog': 'the passphrase prompt: shows no decrypted content and holds no plaintext',
  'math_input.dart:rootNavigator': 'only takes the root navigator context; the dialog is showMathDialog, checked in math_blocks.dart',
};

/// The calls in [source] (of [file]) that neither pass a lock signal in their
/// arguments nor are in [exempt].
List<String> unwired(String file, String source) {
  final bad = <String>[];
  for (final m in _calls.allMatches(source)) {
    final name = m.group(1) ?? 'rootNavigator';
    if (exempt.containsKey('$file:$name')) continue;
    // The call's own text: balanced parentheses from its opening one. A
    // `rootNavigator: true` argument is read as the call it belongs to.
    var start = m.start;
    var open = source.indexOf('(', m.group(1) == null ? _callStart(source, m.start) : m.end - 1);
    if (m.group(1) == null) start = _callStart(source, m.start);
    if (open < 0) open = m.end;
    var depth = 0;
    var end = open;
    for (; end < source.length; end++) {
      final c = source[end];
      if (c == '(') depth++;
      if (c == ')' && --depth == 0) break;
    }
    final text = source.substring(start, end.clamp(start, source.length));
    if (!text.contains('lockSignal')) {
      final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
      bad.add('$file:$line $name');
    }
  }
  return bad;
}

// The start of the call whose argument is at [at]: the last `Navigator.of(`
// before it.
int _callStart(String source, int at) {
  final i = source.lastIndexOf('Navigator.of(', at);
  return i < 0 ? at : i;
}

String _read(String path) => File(path).readAsStringSync();

void main() {
  const files = [
    '../note/lib/src',
    'lib/src',
    '../../noted_canvas/lib/src/open_confirm.dart',
  ];

  List<File> sources() => [
    for (final p in files)
      if (File(p).existsSync())
        File(p)
      else
        ...Directory(p).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
  ];

  test('every dialog reachable from an encrypted box is wired to the lock signal', () {
    final all = sources();
    expect(all.length, greaterThan(10), reason: 'the source folders were found');
    final bad = <String>[];
    var seen = 0;
    for (final f in all) {
      final name = f.path.split(RegExp(r'[\\/]')).last;
      final text = f.readAsStringSync();
      seen += _calls.allMatches(text).length;
      bad.addAll(unwired(name, text));
    }
    expect(seen, greaterThanOrEqualTo(7), reason: 'the known dialogs are all listed');
    expect(bad, isEmpty, reason: 'a dialog reachable from an encrypted box is not wired to the lock signal');
  });

  test('the check fails on an unwired variant', () {
    final wired = _read('../../noted_canvas/lib/src/open_confirm.dart');
    expect(unwired('open_confirm.dart', wired), isEmpty);
    final variant = wired.replaceAll('lockSignal', 'unused');
    expect(unwired('open_confirm.dart', variant), hasLength(2));
    final link = _read('../note/lib/src/note_link.dart');
    expect(unwired('note_link.dart', link), isEmpty);
    expect(unwired('note_link.dart', link.replaceAll('lockSignal', 'unused')), isNotEmpty);
    final math = _read('../note/lib/src/math_blocks.dart');
    expect(unwired('math_blocks.dart', math), isEmpty);
    expect(unwired('math_blocks.dart', math.replaceAll('lockSignal', 'unused')), isNotEmpty);
  });

  test('a new unwired showDialog is caught', () {
    expect(
      unwired('x.dart', 'void f(c) => showDialog<void>(context: c, builder: (_) => const Text("a"));'),
      hasLength(1),
    );
    expect(
      unwired('x.dart', 'void f(c) => showDialog<void>(context: c, builder: (_) => D(lockSignal: s));'),
      isEmpty,
    );
    expect(unwired('x.dart', 'final c = Navigator.of(context, rootNavigator: true).context;'), hasLength(1));
  });
}
