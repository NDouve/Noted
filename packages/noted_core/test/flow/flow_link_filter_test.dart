// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/format/link_filter.dart' show linkFilterSteps, resetLinkFilterSteps;

import '../support/link_strings.dart';
import 'flow_fixtures.dart';

// The notes of a flow box as an AI reads them, through the link filter.

List<Object?> _notesRead(List<String> notes, String? Function(String) target, {required bool anyCase}) {
  final text = flowAiText(
    flow(items: [for (final (n, note) in notes.indexed) item('i$n', order: 'a${'$n'.padLeft(4, '0')}5', more: {'notes': note})]),
    linkTarget: target,
    anyCase: anyCase,
  );
  const fence = '```json\n';
  final json = jsonDecode(text.substring(text.indexOf(fence) + fence.length, text.length - 4)) as Map<String, Object?>;
  final byId = {for (final i in (json['items']! as List).cast<Map<String, Object?>>()) i['id']: i['notes']};
  return [for (var n = 0; n < notes.length; n++) byId['i$n']];
}

void main() {
  for (final anyCase in [false, true]) {
    test('notes read as with the old expression, on $linkStringCount random texts${anyCase ? ', any case' : ''}', () {
      final bare = RegExp(r'noted:[^\s)\]]+', caseSensitive: !anyCase);
      final texts = linkStrings().toList();
      const batch = 1000;
      for (final target in linkTargets.values) {
        for (var from = 0; from < texts.length; from += batch) {
          final notes = texts.sublist(from, from + batch);
          expect(_notesRead(notes, target, anyCase: anyCase), [
            for (final t in notes) oldMarkdownPart(t, target).replaceAllMapped(bare, (m) => target(m[0]!) ?? ''),
          ]);
        }
      }
    });
  }

  test('a note of 256 Ki "[" is read in linear work', () {
    final note = '[' * (256 * 1024);
    resetLinkFilterSteps();
    expect(_notesRead([note], (a) => a, anyCase: true), [note]);
    expect(linkFilterSteps, inInclusiveRange(note.length, 3 * note.length));
  });

  test('a note of bare addresses hands each character to the filter once', () {
    for (final piece in ['noted:', 'noted:)', 'noted:a ', '[noted:']) {
      final note = piece * (256 * 1024 ~/ piece.length);
      var seen = 0;
      _notesRead([note], (a) {
        seen += a.length;
        return a;
      }, anyCase: true);
      expect(seen, lessThanOrEqualTo(note.length), reason: piece);
    }
  });
}
