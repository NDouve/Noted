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
  r'(^|[^A-Za-z0-9_])(readText|readAsString|readAsStringSync|readAsBytes|readAsBytesSync|readAsLines|readAsLinesSync|openRead|sweepLeftovers|_loadPage)\(',
);

/// Unguarded calls that are not steward page reads: `file|name` -> (how many,
/// why it is not a page read).
const Map<String, (int, String)> _allowed = {
  'app/lib/src/ai/access_log_trim.dart|readAsBytesSync': (
    1,
    'the receipts kept beside the MCP access log in the data folder, not a page file',
  ),
  'app/lib/src/ai/ai_access_service.dart|readAsBytesSync': (
    2,
    'the AI-link and MCP log files in the data folder, not a page file',
  ),
  'app/lib/src/ai/ai_entry_log.dart|readAsBytesSync': (
    2,
    'the logs of entry_id appends in the data folder (ids and hashes), not a page file',
  ),
  'app/lib/src/ai/ai_link_server.dart|readAsStringSync': (
    1,
    'the ai-link file (port and secret) of this app, not a page file',
  ),
  'app/lib/src/ai/local_server.dart|readAsBytesSync': (
    2,
    'the installed AI server and the one beside the app, not a page file',
  ),
  'app/lib/src/ai/local_server.dart|readAsStringSync': (
    1,
    'the version file beside the app, not a page file',
  ),
  'app/lib/src/steward_history.dart|readAsBytes': (
    6,
    "the kept texts in the app's own folder, not a page file",
  ),
};

/// notebook.dart's unguarded reads: `member|name` -> (how many, why it is not
/// a steward or AI-link read). The steward's members (their reads are wrapped
/// in _stewardPageRead) are not listed: a new bare read there fails.
const Map<String, (int, String)> _userPaths = {
  '_readSettingsBytesInner|readAsBytes': (1, 'settings file'),
  '_hydrate|openRead': (1, 'cloud download of a file the user opened'),
  '_copyAcross|readText': (3, 'copying a binder or page for the user'),
  '_queued|_binderStore.read': (1, 'binders.json read in a user command'),
  '_savePageAsTemplateNow|_loadPage': (1, 'user saves a template'),
  '_saveBinderAsTemplate|_loadPage': (1, 'user saves a template'),
  '_publishBinderFile|sweepLeftovers': (1, 'user creates a binder'),
  '_openBinder|sweepLeftovers': (2, 'user opens a binder'),
  '_listCopiesLockedInner|sweepLeftovers': (1, 'user lists binder copies'),
  'putBackBinderCopy|readAsBytes': (1, 'user restores a binder copy'),
  '_retireOwn|readText': (1, 'recovery store of this app'),
  '_recoverEntry|readText': (1, 'recovery store of this app'),
  '_settleLanded|readText': (1, 'sync settle of this app\'s own save'),
  '_giveBack|readText': (
    1,
    'background repair from the recovery store of this app, started outside any job',
  ),
  '_readAtHeld|readText': (
    2,
    'inside the save chain (the chain is idle for nothing else)',
  ),
  '_updateClosedPageNow|readText': (
    1,
    'inside a closed-page write, which holds its own ticket',
  ),
  '_ancestorsChanged|readText': (
    1,
    'inside a conditional AI write, under its folder lock and its own ticket, which a gated read would wait for',
  ),
  '_mergeRemoteClosed|readText': (1, 'sync merge of a remote copy'),
  '_restoreAside|sweepLeftovers': (1, 'sync restore'),
  '_mergeConflictCopy|readText': (1, 'sync conflict copy'),
  '_rehome|_binderStore.read': (1, 'user moves a binder'),
  '_checkInstall|readText': (1, 'install check of this app'),
  'saveCopyElsewhere|readText': (1, 'user saves a copy'),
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
      while (i < s.length &&
          !(s[i] == '*' && i + 1 < s.length && s[i + 1] == '/')) {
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

/// The offsets of `_binderStore(...).read(` (the binder file `binders.json`
/// read, covered by 0257 like a page read).
List<int> _binderStoreReads(String blanked) {
  final at = <int>[];
  for (final m in RegExp(
    r'(^|[^A-Za-z0-9_])_binderStore\(',
  ).allMatches(blanked)) {
    var depth = 1;
    var i = m.end;
    while (i < blanked.length && depth > 0) {
      if (blanked[i] == '(') depth++;
      if (blanked[i] == ')') depth--;
      i++;
    }
    if (blanked.startsWith('.read(', i)) at.add(m.start + m.group(1)!.length);
  }
  return at;
}

/// The name of the member that holds [offset]: the nearest line above with a
/// class member's 2-space indent that has a call-like signature.
String _enclosing(String blanked, int offset) {
  final lines = blanked.substring(0, offset).split('\n');
  for (var i = lines.length - 1; i >= 0; i--) {
    final m = RegExp(r'^  (?! )(?:[^/}@\s][^(=;]*?\s)?(\w+)\s*(?:<[^>]*>)?\(')
        .firstMatch(lines[i]);
    if (m != null &&
        !const {
          'if',
          'for',
          'while',
          'switch',
          'return',
          'await',
        }.contains(m.group(1))) {
      return m.group(1)!;
    }
  }
  return '?';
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

/// The unguarded read calls in [source], as name, 1-based line and the
/// enclosing member.
List<(String, int, String)> unguardedReads(String source) {
  final blanked = _blank(source);
  final gated = _gated(blanked);
  final found = <(String, int, String)>[];
  void add(String name, int at) {
    if (gated.any((r) => at >= r.$1 && at < r.$2)) return;
    found.add((
      name,
      '\n'.allMatches(blanked.substring(0, at)).length + 1,
      _enclosing(blanked, at),
    ));
  }

  for (final m in _read.allMatches(blanked)) {
    final at = m.start + m.group(1)!.length;
    // `Future<NotedPage> _loadPage(PageStore st, ...) =>` is the declaration.
    final before = blanked.substring(0, at).trimRight();
    if (m.group(2) == '_loadPage' && before.endsWith('>')) continue;
    add(m.group(2)!, at);
  }
  for (final at in _binderStoreReads(blanked)) {
    add('_binderStore.read', at);
  }
  found.sort((a, b) => a.$2.compareTo(b.$2));
  return found;
}

void main() {
  test('a planted direct read is flagged, a guarded one is not', () {
    const planted = '''
class A {
  Future<void> a() async {
    final p = await _stewardPageRead(() => _loadPage(st, id));
    final q = await _stewardPageRead(() async {
      return File(path).readAsBytes();
    });
    // st.readText(id) in a comment
    final s = 'readText(x)';
    final bad = await st.readText(id);
    final bad2 = await File(path).readAsString();
  }

  Future<void> walk() async {
    final bad3 = await _loadPage(st, id);
    final ok = await _stewardPageRead(() => _binderStore(Directory(p)).read());
    final bad4 = await _binderStore(Directory(p)).read();
    await _binderStore(Directory(p)).sweepLeftovers(restore: false);
  }
}
''';
    final names = unguardedReads(planted)
        .map((e) => '${e.$1}@${e.$2} in ${e.$3}')
        .toList();
    expect(names, [
      'readText@9 in a',
      'readAsString@10 in a',
      '_loadPage@14 in walk',
      '_binderStore.read@16 in walk',
      'sweepLeftovers@17 in walk',
    ]);
  });
  test('the steward and AI-link files read pages only through _stewardPageRead', () {
    final files = <File>[
      File('lib/src/notebook_steward.dart'),
      File('lib/src/notebook_correct.dart'),
      File('lib/src/ai_access_note.dart'),
      ...Directory('lib/src').listSync().whereType<File>().where(
        (f) => RegExp(r'[\\/]steward_[^\\/]*\.dart$').hasMatch(f.path),
      ),
      ...Directory('lib/src/ai')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart')),
    ];
    final seen = <String, int>{};
    final problems = <String>[];
    for (final f in files) {
      final rel = 'app/${f.path.replaceAll('\\', '/')}';
      for (final (name, line, _) in unguardedReads(f.readAsStringSync())) {
        final key = '$rel|$name';
        seen[key] = (seen[key] ?? 0) + 1;
        if (!_allowed.containsKey(key)) {
          problems.add(
            '$rel:$line: $name( outside _stewardPageRead (decision 0257)',
          );
        }
      }
    }
    for (final e in _allowed.entries) {
      if (seen[e.key] != e.value.$1) {
        problems.add(
          '${e.key}: allow-list says ${e.value.$1} call(s), found ${seen[e.key] ?? 0}; update _allowed',
        );
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('notebook.dart: an unguarded read is only in a listed user-path member', () {
    final seen = <String, int>{};
    final problems = <String>[];
    // With the binder folders part (its creations, for the user).
    for (final (name, line, member) in unguardedReads(
      File('lib/src/notebook.dart').readAsStringSync() + File('lib/src/notebook_folders.dart').readAsStringSync(),
    )) {
      final key = '$member|$name';
      seen[key] = (seen[key] ?? 0) + 1;
      if (!_userPaths.containsKey(key)) {
        problems.add(
          'notebook.dart:$line: $name( in $member is outside _stewardPageRead; wrap it if the steward or an AI link runs it (0257), else list it in _userPaths',
        );
      }
    }
    for (final e in _userPaths.entries) {
      if (seen[e.key] != e.value.$1) {
        problems.add(
          '${e.key}: _userPaths says ${e.value.$1} call(s), found ${seen[e.key] ?? 0}; update _userPaths',
        );
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
