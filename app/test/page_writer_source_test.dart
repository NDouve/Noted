// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Every write that replaces a page file goes through _writeIfUnchangedFull,
// which embeds a file again rather than drop its last copy (lane data-safety,
// class 2), and its callers go on with the page that was written.
void main() {
  final app = {
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.dart')) f.path.replaceAll('\\', '/'): f.readAsStringSync().replaceAll('\r\n', '\n'),
  };
  final notebook = app['lib/src/notebook.dart']!;
  // The members of the notebook, each from its name to the next member's.
  final heads = [...RegExp(r'^  (?:static )?(?:Future<.*>|void|bool|[A-Z]\w*\??) (\w+)\(', multiLine: true).allMatches(notebook)];
  String memberAt(int offset) => heads.lastWhere((m) => m.start <= offset)[1]!;
  String bodyOf(String name) {
    final i = heads.indexWhere((m) => m[1] == name);
    return notebook.substring(heads[i].start, i + 1 < heads.length ? heads[i + 1].start : notebook.length);
  }

  Set<String> callersOf(String call) => {
    for (final m in RegExp('\\b$call\\(').allMatches(notebook))
      if (memberAt(m.start) case final by when by != call && !notebook.substring(notebook.lastIndexOf('\n', m.start) + 1, m.start).contains('//')) by,
  };

  test('only the one writer replaces a page file', () {
    final direct = RegExp(r'\b(saveIfUnchanged|publishAtIfUnchanged)\(');
    for (final e in app.entries) {
      for (final m in direct.allMatches(e.value)) {
        final line = e.value.substring(e.value.lastIndexOf('\n', m.start) + 1, m.start);
        if (line.contains('//')) continue;
        expect(e.key, 'lib/src/notebook.dart');
        expect(memberAt(m.start), '_writeIfUnchangedFull', reason: '${m[1]} drops embedded files unseen');
      }
    }
  });

  test('every caller goes on with the page that was written', () {
    final callers = callersOf('_writeIfUnchangedFull');
    expect(callers, containsAll(['_saveNow', '_updateClosedPageNow', '_mergeConflictCopy', '_writeIfUnchanged']), reason: 'the scan finds the callers');
    for (final c in callers) {
      expect(bodyOf(c), anyOf(contains('.written'), contains('onWriting:')), reason: '$c goes on with the page it asked for');
    }
    // The short form returns that page: a caller that tests it only for null
    // says so by comparing.
    for (final c in callersOf('_writeIfUnchanged')) {
      expect(bodyOf(c), matches(RegExp(r'= await _writeIfUnchanged\(|: await _writeIfUnchanged\(')), reason: '$c ignores what was written');
    }
  });
}
