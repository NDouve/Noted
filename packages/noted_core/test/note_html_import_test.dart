// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// HTML from the clipboard of other programs as note blocks, tab-separated text,
// and HTML made to do harm.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/clipboard_html.dart';

/// [blocks] as text: a line per block, its type and marks written out.
String show(List<Object?>? blocks, [String indent = '']) {
  String run(Object? op) {
    final m = op! as Map;
    var s = m['insert'] as String;
    final a = (m['attributes'] ?? const {}) as Map;
    for (final (key, mark) in [
      ('bold', '**'),
      ('italic', '_'),
      ('underline', '++'),
      ('strikethrough', '~~'),
      ('code', '`'),
    ]) {
      if (a[key] == true) s = '$mark$s$mark';
    }
    return a['href'] == null ? s : '[$s](${a['href']})';
  }

  String text(Map<Object?, Object?> b) =>
      [for (final op in ((b['data']! as Map)['delta'] ?? const []) as List) run(op)].join();

  final out = StringBuffer();
  for (final b in blocks!.cast<Map<Object?, Object?>>()) {
    final data = (b['data'] ?? const {}) as Map;
    final kids = (b['children'] ?? const []) as List;
    if (b['type'] == 'table') {
      final rows = data['rowsLen'] as int;
      for (var r = 0; r < rows; r++) {
        final cells = [
          for (var c = 0; c < (data['colsLen'] as int); c++)
            text(((kids[c * rows + r] as Map)['children'] as List).single as Map),
        ];
        out.writeln('$indent| ${cells.join(' | ')} |');
      }
      continue;
    }
    final head = switch (b['type']) {
      'paragraph' => '',
      'heading' => '${'#' * (data['level'] as int)} ',
      'bulleted_list' => '- ',
      'numbered_list' => '1. ',
      'todo_list' => data['checked'] == true ? '[x] ' : '[ ] ',
      'quote' => '> ',
      final other => '<$other>',
    };
    out.writeln('$indent$head${data['delta'] == null ? '' : text(b)}');
    out.write(show(kids, '$indent  '));
  }
  return '$out';
}

String from(String html) => show(htmlToNoteBlocks(html)).trimRight();

void main() {
  test('a page part copied from a browser', () {
    expect(
      from(browserHtml),
      '''
## Bathroom plan
Order the **tiles** and the [_grout_](https://example.com/grout?a=1&b=2) today.
- Tiles
  - 60 × 30 cm
  - white
- Grout
1. Measure
1. Cut
> Measure twice.
`let a = 1;
  if (a < 2) run();`
<divider>
| Room | Size |
| Bath | 6 m² |
Plan of the bath'''
          .trim(),
    );
  });

  test('a letter copied from Word', () {
    expect(
      from(wordHtml),
      '''
# Quote
## Work
Remove the **old** floor – “all” of it.
- Tiles
  - White
- Grout
1. Measure
1. Cut
| Item | **Price** |
| Tiles | €120 |
See [the shop](https://example.com/)'''
          .trim(),
    );
  });

  test('cells copied from Excel, with the header of the Windows clipboard', () {
    expect(from(excelHtml), '| Item | Price |  |\n| **Tiles** | 120.50 | total |\n| Grout |  |  |');
  });

  test('a document copied from Google Docs', () {
    expect(
      from(googleDocsHtml),
      '''
# Plan
Some **bold** and _italic_ words, [a link](https://example.com/x).
- One
  - Nested
[x] Done
[ ] Open'''
          .trim(),
    );
  });

  test('marks reach over what is inside them, and a style ends them', () {
    expect(from('<b>a <i>b</i> <span style="font-weight:400">c</span></b><s>d</s>'), '**a **_**b**_** **c~~d~~');
  });

  test('what is not known keeps its text', () {
    expect(
      from('<blink>a</blink> <x-y>b</x-y><dl><dt>c</dt><dd>d</dd></dl>1 < 2 &amp; 3 &unknown; <'),
      'a b\nc\nd\n1 < 2 & 3 &unknown; <',
    );
    expect(from('<p>a<br>b<br></p>'), 'a\nb');
    expect(from('<li>one<li>two<p>x<p>y'), '- one\n- two\nx\ny');
    expect(from(''), '');
    expect(from('<table><tr><td>in a frame</td></tr></table>'), 'in a frame');
    expect(
      from('<table><tr><td>a<table><tr><td>b</td><td>c</td></tr></table></td><td>d</td></tr></table>'),
      '| a\nb\nc | d |',
    );
    expect(
      from('<table><tr><td rowspan="2">a</td><td colspan=2>b</td></tr><tr><td>c</td><td>d</td></tr></table>'),
      '| a | b |  |\n|  | c | d |',
    );
  });

  test('a cell that starts with = is text, not a formula', () {
    final table = htmlToNoteBlocks('<table><tr><td>=1+1</td><td>x</td></tr></table>')!.single;
    expect('$table', contains('\u200B=1+1'));
  });

  group('from outside:', () {
    test('links keep an address only by the rule of the import', () {
      for (final href in [
        'javascript:alert(1)', ' JaVaScRiPt:alert(1)', 'java\nscript:alert(1)', '&#106;avascript:alert(1)', //
        'file:///etc/passwd', r'\\server\share', 'data:text/html,x', 'vbscript:x', '/relative', 'noted:other',
      ]) {
        expect(from('<a href="$href">text</a>'), 'text', reason: href);
      }
      expect(from('<a href=" HTTPS://example.com ">text</a>'), '[text](HTTPS://example.com)');
      expect(from('<a href="mailto:a@example.com">text</a>'), '[text](mailto:a@example.com)');
    });

    test('scripts, styles and pictures are left out, a picture as its description', () {
      const html =
          '<style>@import "https://evil.example/a.css"; p{}</style><script>var a = "<p>no</p>";</script>'
          '<p style="background:url(https://evil.example/b.png)">text <img src="https://evil.example/c.png" alt="a plan"></p>'
          '<svg><text>no</text></svg><iframe src="https://evil.example/">no</iframe><img src="file:///x.png">';
      expect(from(html), 'text a plan');
      expect('${htmlToNoteBlocks(html)}', isNot(contains('evil')));
      // The only thing there is: its address, as a link.
      expect(from('<img src="https://example.com/c.png">'), '[https://example.com/c.png](https://example.com/c.png)');
      expect(from('<img src="file:///x.png">'), '');
    });

    test('text outside the copied fragment is not pasted', () {
      expect(from('<html><body>before<!--StartFragment--><p>in</p><!--EndFragment-->after</body></html>'), 'in');
    });

    // Each shape at one size and at eight times that. In step with the size is
    // about 8; with its square it would be 64.
    final shapes = <String, String Function(int n)>{
      'open <b>': (n) => '<b>' * n,
      'open <div>': (n) => '${'<div>' * n}x',
      'nested lists': (n) => '${'<ul><li>' * n}x',
      'nested tables': (n) => '${'<table><tr><td>' * n}x',
      'nested quotes': (n) => '${'<blockquote>x' * n}${'</blockquote>' * n}',
      'end tags without a start': (n) => '${'<div>' * 90}${'</b></i>' * n}',
      'open brackets': (n) => '<' * n,
      'open comments': (n) => '<!--' * n,
      'comments without an end': (n) => '<!-- x > ' * n,
      'open quotes': (n) => '<a href="' * n,
      'many attributes': (n) => '<a ${'x=1 ' * n}>',
      'many entities': (n) => '&amp;&#x41;&' * n,
      'unclosed scripts': (n) => '<script></' * n,
      'wide cells': (n) => '<table>${'<tr><td colspan=9999 rowspan=9999>' * n}',
      'many paragraphs': (n) => '<p>x' * n,
      'white space': (n) => '<p>${' \n' * n}x',
      'pre lines': (n) => '<pre>${'x\n' * n}',
      'tabs in quotes': (n) => 'x\t"' * n,
    };
    for (final MapEntry(key: name, value: make) in shapes.entries) {
      test('$name: bounded, and in step with the size', () {
        int time(int n) {
          final html = make(n);
          var best = 1 << 40;
          for (var i = 0; i < 3; i++) {
            final watch = Stopwatch()..start();
            htmlToNoteBlocks(html);
            tabSeparatedGrid(html);
            best = watch.elapsedMicroseconds < best ? watch.elapsedMicroseconds : best;
          }
          return best;
        }

        time(2000); // warm
        final small = time(20000);
        final large = time(160000);
        expect(large, lessThan(small * 30 + 60000), reason: '$small µs, then $large µs');
        expect(large, lessThan(5 * 1000 * 1000));

        int depth(Object? block) {
          final kids = (block! as Map)['children'] as List?;
          return 1 + (kids ?? const []).fold(0, (m, k) => depth(k) > m ? depth(k) : m);
        }

        final blocks = htmlToNoteBlocks(make(20000));
        expect(blocks == null || blocks.length <= 20000, isTrue);
        if (blocks != null && blocks.length < 100) {
          expect(blocks.fold(0, (m, b) => depth(b) > m ? depth(b) : m), lessThanOrEqualTo(8));
        }
      });
    }

    test('more blocks than a note should get are refused', () {
      expect(htmlToNoteBlocks('<hr>' * 30000), isNull);
    });
  });

  test('the length of a plain copy leaves out bullets and numbers', () {
    expect(
      plainCopyTextLength('• One\n\t1.\tTwo\no\tThree\n[x] Four\n---\nfive'),
      noteBlocksTextLength(htmlToNoteBlocks('<p>OneTwoThreeFourfive')!),
    );
  });

  group('tab-separated text', () {
    test('is a grid as Excel and Sheets copy it', () {
      expect(tabSeparatedGrid('a\tb\r\n1\t2\r\n'), [
        ['a', 'b'],
        ['1', '2'],
      ]);
      expect(tabSeparatedGrid('a\tb\n\t2'), [
        ['a', 'b'],
        ['', '2'],
      ]);
      expect(tabSeparatedGrid('a\t"two\nlines ""q"""\nc\t5" wide'), [
        ['a', 'two\nlines "q"'],
        ['c', '5" wide'],
      ]);
    });

    test('is no grid with one row, one column, rows of different lengths, or as code', () {
      for (final text in [
        '',
        'a',
        'a\tb',
        'a\tb\n',
        'a\nb',
        'a\tb\nc',
        'a\tb\nc\td\te',
        '\tx = 1\n\ty = 2',
        'a\tb\n\nc\td',
      ]) {
        expect(tabSeparatedGrid(text), isNull, reason: text);
      }
    });
  });
}
