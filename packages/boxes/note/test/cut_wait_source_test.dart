// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: a Cut waits for the secure copy to answer. What a function waits
// with stays reachable while it waits, and a String (the selected text) cannot
// be held weakly, so the waiting functions take a fingerprint and the answer,
// never the text, the field's value or (in the editor) the editor itself. The
// encrypted box's `editor_released_test.dart` shows the editor collected during
// a pending Cut; the dialogs' waits are guarded here.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _parameters(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNonNegative, reason: '$signature moved: update this guard');
  return source.substring(start, source.indexOf(') async {', start));
}

void main() {
  test('the editor\'s cut waits with a weak editor and a fingerprint', () {
    final source = File('lib/src/note_module.dart').readAsStringSync();
    final p = _parameters(source, 'Future<void> _copyThenCut(');
    expect(p, contains('WeakReference<EditorState>'));
    expect(p, isNot(contains('String')));
    expect(p, isNot(contains('FutureOr<bool> Function')), reason: 'the text goes to the handler before the wait');
  });

  for (final signature in ['Future<void> _afterCopy(']) {
    test('the dialogs\' cut waits carry no text ($signature)', () {
      final source = File('lib/src/note_link.dart').readAsStringSync();
      var from = 0;
      var seen = 0;
      while (true) {
        final start = source.indexOf(signature, from);
        if (start < 0) break;
        seen++;
        final p = source.substring(start, source.indexOf(') async {', start));
        expect(p, isNot(contains('String')));
        expect(p, isNot(contains('TextEditingValue')));
        // Before the wait nothing of the field is read into the frame.
        // Comments and string literals are stripped (in one pass, so a quote in
        // a comment or a slash in a string cannot confuse it): neither can
        // shorten the slice.
        final rest = source
            .substring(start + p.length)
            .replaceAll(RegExp(r'''//[^\n]*|/\*[\s\S]*?\*/|'(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*"'''), ' ');
        final body = rest.substring(0, rest.indexOf('await '));
        expect(body, isNot(contains('ontroller')), reason: 'the field is read after the wait, not before');
        expect(body, isNot(contains('.value')));
        expect(body, isNot(contains('.text')));
        from = start + 1;
      }
      expect(seen, 2, reason: 'the link dialog and the field scope each have one');
    });
  }
}
