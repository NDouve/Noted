// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A markdown file the user imports: nothing of it goes without a trace.
// What an AI writes keeps its own rules (0104).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

List<Map<String, Object?>> _delta(Map<String, Object?> block) => [
  for (final o in ((block['data'] as Map?)?['delta'] as List? ?? const [])) (o as Map).cast<String, Object?>(),
];

String _text(Map<String, Object?> block) => _delta(block).map((o) => o['insert']).join();

List<String> _texts(String markdown) => markdownFileToNoteBlocks(markdown).blocks.map(_text).toList();

const String _images = 'images (their text and address stay)';
const String _addresses = "link addresses that aren't web or mail addresses";

void main() {
  group('footnotes', () {
    test('become paragraphs at the end, by label', () {
      final made = markdownFileToNoteBlocks('Claim[^1].\n\n[^1]: The *note*.\n\nMore[^b], and[^1].\n\n[^b]: Second.\n');
      expect(made.blocks.map(_text), ['Claim[1].', 'More[b], and[1].', '[1] The note.', '[b] Second.']);
      expect(made.blocks.map((b) => b['type']), everyElement('paragraph'));
      expect(jsonEncode(made.blocks[2]), contains('italic'));
      expect(made.left, isEmpty);
    });

    test('one without a reference, of one word, or right after the text is kept', () {
      expect(_texts('Text.\n\n[^1]: Unused.'), ['Text.', '[1] Unused.']);
      expect(_texts('Text[^1].\n\n[^1]: Word'), ['Text[1].', '[1] Word']);
      expect(_texts('Text[^1].\n[^1]: One\n[^2]: Two\nand on'), ['Text[1].', '[1] One', '[2] Two\nand on']);
    });

    test('one far from its reference is kept', () {
      final filler = [for (var i = 0; i < 400; i++) '*a* _b_ `c` $i'].join('\n\n');
      final texts = _texts('Claim[^1].\n\n$filler\n\n[^1]: The note.');
      expect(texts.first, 'Claim[1].');
      expect(texts.last, '[1] The note.');
    });

    test('several paragraphs, a list and code in one', () {
      final blocks = markdownFileToNoteBlocks('A[^1].\n\n[^1]: One.\n\n    Two.\n\n    - x\n\nAfter.\n\n[^2]:\n    - y\n[^3]: ```\n    z\n    ```').blocks;
      expect(blocks.map(_text), ['A[1].', 'After.', '[1] One.', 'Two.', 'x', '[2] ', 'y', '[3] z']);
      expect(blocks[4]['type'], 'bulleted_list');
    });

    test('one in a list or a quote, and a reference without one, are text', () {
      expect(_texts('- a[^1]\n  [^1]: note\n- b'), ['a[1]', 'b', '[1] note']);
      expect(_texts('> [^1]: note'), ['[^1]: note']);
      expect(_texts('A[^9] and `[^1]`.\n\n[^1]: n'), ['A[^9] and [^1].', '[1] n']);
    });
  });

  group('images', () {
    test('a file leaves its text and address, as text', () {
      final made = markdownFileToNoteBlocks('Before\n\n![site plan](img/plan.png)\n\nAfter');
      expect(made.blocks.map(_text), ['Before', 'site plan (img/plan.png)', 'After']);
      expect(jsonEncode(made.blocks), isNot(contains('href')));
      expect(made.left, [_images]);
    });

    test('a web address is a link; no other scheme is', () {
      final web = markdownFileToNoteBlocks('![plan](https://e.com/p.png)').blocks.single;
      expect(_delta(web), [
        {
          'insert': 'plan',
          'attributes': {'href': 'https://e.com/p.png'},
        },
      ]);
      for (final address in ['file:///C:/a.png', 'javascript:alert(1)', r'\\server\a.png']) {
        final made = markdownFileToNoteBlocks('![plan]($address)');
        expect(jsonEncode(made.blocks), isNot(contains('href')), reason: address);
        expect(_text(made.blocks.single), startsWith('plan ('), reason: address);
      }
      expect(jsonEncode(markdownFileToNoteBlocks('![a](https://e.com/p.png)').blocks), isNot(contains('"image"')));
    });

    test('without a text, embedded, inside a line, a list, a heading and a link', () {
      expect(_texts('![](a.png)'), ['a.png']);
      final embedded = markdownFileToNoteBlocks('![](data:image/png;base64,AAAA) ![x](data:image/png;base64,AAAA)');
      expect(_text(embedded.blocks.single), '[image] x');
      expect(embedded.left, ['images embedded in the text']);
      expect(_texts('see ![a](a.png) here'), ['see a (a.png) here']);
      expect(_texts('- ![a](a.png)'), ['a (a.png)']);
      expect(_texts('# T ![a](a.png)'), ['T a (a.png)']);
      final linked = markdownFileToNoteBlocks('[![a](https://e.com/a.png)](https://e.com)').blocks.single;
      expect(_delta(linked).single, {
        'insert': 'a (https://e.com/a.png)',
        'attributes': {'href': 'https://e.com'},
      });
    });
  });

  group('what else would go', () {
    test('link addresses, titles and addresses nothing uses are named', () {
      expect(markdownFileToNoteBlocks('[a](b.md) [c](https://e.com)').left, [_addresses]);
      expect(markdownFileToNoteBlocks('[c](https://e.com "Title")').left, ['titles of links and images']);
      expect(markdownFileToNoteBlocks('Text\n\n[x]: https://e.com').left, ['addresses no link uses']);
      expect(markdownFileToNoteBlocks('[x]\n\n[x]: <https://e.com/a b?c=é>').left, isEmpty);
    });

    test('a table of only a header stays; cells past the header are named', () {
      final header = markdownFileToNoteBlocks('| a | b |\n|---|---|');
      expect(header.blocks.single['type'], 'table');
      expect(jsonEncode(header.blocks), allOf(contains('"a"'), contains('"b"')));
      expect(header.left, isEmpty);
      expect(markdownFileToNoteBlocks('| a | b |\n|---|---|\n| 1 | 2 | 3 |').left, [
        'table cells past the last column of the header',
      ]);
      expect(markdownFileToNoteBlocks('| a | b |\n|---|---|\n| 1 | 2 |\n| 1 \\| 2 |').left, isEmpty);
    });

    test('code and HTML the mapping has no case for are text', () {
      expect(_texts('- a\n\n ```\n code\n ```'), ['a', 'code']);
      expect(_texts('- a\n\n <div>x</div>'), ['a', ' <div>x</div>']);
    });
  });

  // Pin: holds without markdownFileToNoteBlocks's change too.
  test('pin: a file without any of these is what an AI write gives', () {
    const text = '# T\n\n- a\n  1. b\n- [x] c\n\n> q\n\n| a |\n|---|\n| **1** |\n\n---\n\n```\ncode\n```\n\n\$\$x^2\$\$\n\n<b>h</b>';
    final made = markdownFileToNoteBlocks(text);
    expect(jsonEncode(made.blocks), jsonEncode(markdownToNoteBlocks(text)));
    expect(made.left, isEmpty);
    expect(markdownFileToNoteBlocks(' \n').blocks, isEmpty);
  });

  // Pin: what an AI write drops must not change.
  test('pin: an AI write drops images and footnotes as before (0104)', () {
    final json = jsonEncode(markdownToNoteBlocks('Claim[^1].\n\n![plan](https://e.com/p.png)\n\n[^1]: The note.\n'));
    expect(json, isNot(contains('plan')));
    expect(json, isNot(contains('The note.')));
  });

  // Pin: holds for markdownToNoteBlocks too.
  test('pin: a hostile file is bounded', () {
    for (final text in ['[^1]: # x\n' * 100000, '[^' * 500000, '- ' * 300000, '[^1]: [^1]: ' * 90000, '|-' * 500000, '![a](b) ' * 130000]) {
      final watch = Stopwatch()..start();
      markdownFileToNoteBlocks(text);
      expect(watch.elapsed, lessThan(const Duration(seconds: 30)), reason: text.substring(0, 12));
      printOnFailure('${text.substring(0, 12)}: ${watch.elapsed}');
    }
  });
}
