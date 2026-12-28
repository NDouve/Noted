// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/format/link_filter.dart';

import 'support/link_strings.dart';

void main() {
  for (final MapEntry(key: name, value: target) in linkTargets.entries) {
    test('$name addresses: as the old expression, on $linkStringCount random texts', () {
      var links = 0;
      for (final text in linkStrings()) {
        links += oldLink.allMatches(text).length;
        expect(filterMarkdownLinks(text, target), oldMarkdownPart(text, target), reason: '"$text"');
      }
      expect(links, greaterThan(linkStringCount ~/ 20), reason: 'the texts hold links');
    });
  }

  // What made the old expression, or a filter that starts again at each `[`,
  // look at the same characters over and over.
  const size = 256 * 1024;
  for (final piece in ['[', '[a](', '[](', '[a](b', '[a](b ', '[a]', '[\n', '[a]()', '[a](noted:b)']) {
    test('the work is linear in a text of "${piece.replaceAll('\n', r'\n')}"', () {
      final text = piece * (size ~/ piece.length);
      for (final target in linkTargets.values) {
        resetLinkFilterSteps();
        filterMarkdownLinks(text, target);
        expect(linkFilterSteps, inInclusiveRange(text.length ~/ 2, 3 * text.length));
      }
    });
  }

  for (final tail in [']', '\n', '](noted:a)', '](noted:a ']) {
    test('the work is linear in a long line of "[" that ends in "${tail.replaceAll('\n', r'\n')}"', () {
      final text = '[' * size + tail;
      resetLinkFilterSteps();
      filterMarkdownLinks(text, (a) => a);
      expect(linkFilterSteps, inInclusiveRange(size, 3 * size));
    });
  }
}
