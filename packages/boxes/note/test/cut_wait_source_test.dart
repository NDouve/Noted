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

bool _ident(String c) => RegExp(r'[A-Za-z0-9_]').hasMatch(c);

/// [source] without its comments and the text of its string literals, scanned
/// left to right so a quote in a comment or a slash in a string cannot confuse
/// it. The code in `${...}` and the name in `$name` stays; a raw string
/// (`r'...'`) has no escapes and no interpolation.
String stripNonCode(String source) {
  final out = StringBuffer();
  _scan(source, 0, out, inInterpolation: false);
  return out.toString();
}

// Scans code from [i], writing it to [out] without comments and string text.
// In an interpolation it stops after the `}` that closes it. Returns the index
// after what it scanned.
int _scan(String s, int i, StringBuffer out, {required bool inInterpolation}) {
  var depth = 0;
  while (i < s.length) {
    final c = s[i];
    if (s.startsWith('//', i)) {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      out.write(' ');
      continue;
    }
    if (s.startsWith('/*', i)) {
      final end = s.indexOf('*/', i + 2);
      i = end < 0 ? s.length : end + 2;
      out.write(' ');
      continue;
    }
    if (inInterpolation) {
      if (c == '{') depth++;
      if (c == '}') {
        if (depth == 0) return i + 1;
        depth--;
      }
    }
    final raw = c == 'r' && i + 1 < s.length && (s[i + 1] == "'" || s[i + 1] == '"') && (i == 0 || !_ident(s[i - 1]));
    if (raw || c == "'" || c == '"') {
      i = _string(s, raw ? i + 1 : i, out, raw: raw);
      continue;
    }
    out.write(c);
    i++;
  }
  return i;
}

// A string literal whose opening quote is at [i]: a triple quote opens one that
// only the same triple closes. Interpolated code is scanned as code, strings
// inside it included. Returns the index after the literal.
int _string(String s, int i, StringBuffer out, {required bool raw}) {
  final quote = s[i];
  final triple = s.startsWith(quote * 3, i);
  i += triple ? 3 : 1;
  out.write(' ');
  while (i < s.length && !(triple ? s.startsWith(quote * 3, i) : s[i] == quote)) {
    if (!raw && s[i] == r'\') {
      i += 2;
    } else if (!raw && s[i] == r'$' && i + 1 < s.length && s[i + 1] == '{') {
      out.write(' ');
      i = _scan(s, i + 2, out, inInterpolation: true);
      out.write(' ');
    } else if (!raw && s[i] == r'$') {
      i++;
      out.write(' ');
      while (i < s.length && _ident(s[i])) {
        out.write(s[i]);
        i++;
      }
      out.write(' ');
    } else {
      i++;
    }
  }
  out.write(' ');
  return i + (triple ? 3 : 1);
}

void main() {
  test('stripNonCode drops comments and string text but keeps what a string runs', () {
    expect(stripNonCode(r"final a = 'cut ${_controller.text.length}';"), contains('_controller.text.length'));
    expect(stripNonCode(r"final a = '$_controller';"), contains('_controller'));
    expect(stripNonCode(r"""final a = "x ${f('y')} z";"""), allOf(contains('f('), isNot(contains("'y'"))));
    // Triple quotes, nested strings in an interpolation, a raw triple: the code
    // after each stays visible.
    for (final literal in [
      "final a = '''it's''';",
      'final a = """a"b""";',
      r"final a = '${f('}')}';",
      r"final a = r'''a\''';",
      "final a = '''line\none''';",
    ]) {
      final code = stripNonCode('$literal final b = _controller.text;');
      expect(code, contains('final b = _controller.text;'), reason: literal);
      expect(code, isNot(contains('it')), reason: literal);
    }
    expect(stripNonCode(r"final a = r'\' + _controller.text + 'x';"), contains('_controller.text'));
    expect(stripNonCode(r"final a = r'$_controller';"), isNot(contains('_controller')));
    expect(stripNonCode("final u = 'https://x.example/a'; await y;"), allOf(isNot(contains('https')), contains('await y')));
    expect(stripNonCode('/* await */ x'), isNot(contains('await')));
    expect(stripNonCode("// don't\nawait y"), contains('await y'));
    expect(stripNonCode("a /* it's */ b 'c' d"), allOf(contains('a'), contains('b'), contains('d'), isNot(contains('c'))));
  });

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
        // Comments and the text of string literals are stripped (the code in a
        // literal's interpolations stays): neither can shorten the slice or
        // hide a read.
        final rest = stripNonCode(source.substring(start + p.length));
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
