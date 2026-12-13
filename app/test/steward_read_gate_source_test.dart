// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Decision 0257: a steward read of a page file goes through
// `_stewardPageRead`, so it never holds the file open while a save of the
// notebook replaces it (errno 32 on Windows). This test flags a direct
// `readText`, `readAsString*`, `readAsBytes*`, `readAsLines*`, `openRead` or
// `_loadPage` call in the steward and AI-link files that is not inside the
// parentheses of a `_stewardPageRead(...)` call (the closure it runs).
//
// A call that is not a page read of the steward goes in [_allowed], with the
// reason. A new unguarded call fails this test until it is wrapped or listed.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _read = RegExp(
  r'(^|[^A-Za-z0-9_])(readText|readAsString|readAsStringSync|readAsBytes|readAsBytesSync|readAsLines|readAsLinesSync|openRead|_loadPage)\(',
);

/// Unguarded calls that are not steward page reads: `file|name` -> (how many,
/// why it is not a page read).
const Map<String, (int, String)> _allowed = {
  'app/lib/src/ai/ai_access_service.dart|readAsBytesSync': (
    2,
    'the AI-link and MCP log files in the data folder, not a page file',
  ),
  'app/lib/src/ai/ai_link_server.dart|readAsStringSync': (
    1,
    'the ai-link file (port and secret) of this app, not a page file',
  ),
};

/// The source with comments blanked (same length, so offsets hold) and the
/// contents of string literals blanked, so that a paren or a call name inside
/// either is not seen.
String _blank(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    final next = i + 1 < s.length ? s[i + 1] : '';
    if (c == '/' && next == '/') {
      while (i < s.length && s[i] != '\n') {
        out.write(' ');
        i++;
      }
    } else if (c == '/' && next == '*') {
      while (i < s.length && !(s[i] == '*' && i + 1 < s.length && s[i + 1] == '/')) {
        out.write(s[i] == '\n' ? '\n' : ' ');
        i++;
      }
      if (i < s.length) {
        out.write('  ');
        i += 2;
      }
    } else if (c == "'" || c == '"') {
      final triple = s.startsWith(c * 3, i);
      final q = triple ? c * 3 : c;
      out.write(q);
      i += q.length;
      while (i < s.length && !s.startsWith(q, i)) {
        if (s[i] == r'\' && i + 1 < s.length) {
          out.write('  ');
          i += 2;
          continue;
        }
        if (!triple && s[i] == '\n') break;
        out.write(s[i] == '\n' ? '\n' : ' ');
        i++;
      }
      if (i < s.length && s.startsWith(q, i)) {
        out.write(q);
        i += q.length;
      }
    } else {
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

/// The offset ranges inside the parentheses of each `_stewardPageRead(` call
/// (the declaration `_stewardPageRead<T>(` is not one: its body is the gate
/// itself and reads through the closure it is given).
List<(int, int)> _gated(String blanked) {
  final ranges = <(int, int)>[];
  for (final m in RegExp(r'_stewardPageRead\(').allMatches(blanked)) {
    var depth = 1;
    var i = m.end;
    while (i < blanked.length && depth > 0) {
      if (blanked[i] == '(') depth++;
      if (blanked[i] == ')') depth--;
      i++;
    }
    ranges.add((m.end, i));
  }
  return ranges;
}

/// The unguarded read calls in [source], as `name` and 1-based line.
List<(String, int)> unguardedReads(String source) {
  final blanked = _blank(source);
  final gated = _gated(blanked);
  final found = <(String, int)>[];
  for (final m in _read.allMatches(blanked)) {
    final at = m.start + m.group(1)!.length;
    if (gated.any((r) => at >= r.$1 && at < r.$2)) continue;
    // `Future<NotedPage> _loadPage(PageStore st, ...) =>` is the declaration.
    final before = blanked.substring(0, at).trimRight();
    if (m.group(2) == '_loadPage' && before.endsWith('>')) continue;
    found.add((m.group(2)!, '\n'.allMatches(blanked.substring(0, at)).length + 1));
  }
  return found;
}

void main() {
  test('a planted direct read is flagged, a guarded one is not', () {
    const planted = '''
Future<void> a() async {
  final p = await _stewardPageRead(() => _loadPage(st, id));
  final q = await _stewardPageRead(() async {
    return File(path).readAsBytes();
  });
  // st.readText(id) in a comment
  final s = 'readText(x)';
  final bad = await st.readText(id);
  final bad2 = await File(path).readAsString();
  final bad3 = await _loadPage(st, id);
}
''';
    final names = unguardedReads(planted).map((e) => '${e.$1}@${e.$2}').toList();
    expect(names, ['readText@8', 'readAsString@9', '_loadPage@10']);
  });

  test('the steward and AI-link files read pages only through _stewardPageRead', () {
    final files = <File>[
      File('lib/src/notebook_steward.dart'),
      File('lib/src/ai_access_note.dart'),
      ...Directory('lib/src').listSync().whereType<File>().where((f) => RegExp(r'[\\/]steward_[^\\/]*\.dart$').hasMatch(f.path)),
      ...Directory('lib/src/ai').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
    ];
    final seen = <String, int>{};
    final problems = <String>[];
    for (final f in files) {
      final rel = 'app/${f.path.replaceAll('\\', '/')}';
      for (final (name, line) in unguardedReads(f.readAsStringSync())) {
        final key = '$rel|$name';
        seen[key] = (seen[key] ?? 0) + 1;
        if (!_allowed.containsKey(key)) problems.add('$rel:$line: $name( outside _stewardPageRead (decision 0257)');
      }
    }
    for (final e in _allowed.entries) {
      if (seen[e.key] != e.value.$1) {
        problems.add('${e.key}: allow-list says ${e.value.$1} call(s), found ${seen[e.key] ?? 0}; update _allowed');
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
