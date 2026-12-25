// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// HTML from the clipboard of other programs as note blocks, tab-separated text,
// and HTML made to do harm.

import 'dart:convert';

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

  test('white space is kept where the page keeps it, and in what is inside', () {
    for (final value in ['pre-wrap', 'break-spaces', 'PRE-WRAP !important']) {
      expect(
        from('<div style="white-space: $value;"><b>Hi</b>\nsecond  line\n\tthird</div>'),
        '**Hi**\nsecond  line\n\tthird',
        reason: value,
      );
      expect(
        from('a <span style="white-space:$value">b  c\n<i>d\te</i></span>\n f'),
        'a b  c\n_d\te_ f',
        reason: value,
      );
    }
    expect(from('<div style="white-space: pre">a  b\n  c</div>'), '`a  b\n  c`');
    expect(from('x<span style="white-space:pre">\t</span>y<span style="white-space:pre">\n</span>z'), 'x\ty\nz');
    expect(
      from('<div style="white-space:pre-wrap">\n<p>a  b</p>\n<p style="white-space:normal">c  d</p></div>'),
      'a  b\nc d',
    );
    expect(from('<div style="white-space:pre-line">a  b\n c</div>'), 'a b\nc');
    expect(from('<pre style="white-space:pre-wrap">a\n  b</pre>c'), '`a\n  b`\nc');
    expect(from('<table style="white-space:pre-wrap"><tr>\n<td>a\nb</td>\n<td>c</td></tr></table>'), '| a\nb | c |');
  });

  test('the caption of a table is a paragraph before it', () {
    const rows = '<tr><td>a</td><td>b</td></tr>';
    expect(from('<table><caption>Table <b>1</b></caption>$rows</table>x'), 'Table **1**\n| a | b |\nx');
    expect(from('<table><caption>Table 1<tbody>$rows</table>'), 'Table 1\n| a | b |');
    expect(from('<table>stray$rows</table>'), 'stray\n| a | b |');
    expect(from('$rows<p>after</p>'), '| a | b |\nafter', reason: 'rows without their table');
  });

  test('what the page hides is not pasted, unless there is nothing else', () {
    for (final hide in ['hidden', 'style="color:red; display: none"', 'style="DISPLAY:none!important"']) {
      expect(
        from('a<span $hide>no<p>no</p><table><tr><td>no</td></tr></table><ul><li>no</ul></span>b'),
        'ab',
        reason: hide,
      );
      expect(from('<p>a</p><div $hide><p>no<p>no<hr><img alt="no"></div><p>b</p>'), 'a\nb', reason: hide);
      expect(
        from('<table><tr><td>a<td>b<tr $hide><td>no<td>no<tr><td>c<td $hide>no<td>d</table>'),
        '| a | b |\n| c | d |',
      );
      expect(from('<div $hide><h1>only</h1></div>'), '# only', reason: hide);
    }
    expect(from('<p hidden style="display:block">a</p>b'), 'a\nb');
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

    // The work (characters and open elements looked at) and the time, at one size
    // and at eight times that. In step with the size is about 8; with its square
    // it would be 64. The time also sees what isn't counted, as a search by a
    // regular expression.
    final shapes = <String, String Function(int n)>{
      'open <b>': (n) => '<b>' * n,
      'open <div>': (n) => '${'<div>' * n}x',
      'open <p>': (n) => '${'<p><b>' * n}x',
      'many open tags': (n) => '${[for (var i = 0; i < n; i++) '<t$i>'].join()}x',
      'closed tables under many open tags': (n) =>
          '${[for (var i = 0; i < n; i++) '<t$i>'].join()}${'<table></table><p hidden>x</p>' * n}',
      'nested lists': (n) => '${'<ul><li>' * n}x',
      'nested lists, closed': (n) => '${'<ul><li>x' * n}${'</li></ul>' * n}',
      'nested tables': (n) => '${'<table><tr><td>' * n}x',
      'nested tables, closed': (n) => '${'<table><tr><td>x' * n}${'</table>' * n}',
      'nested quotes': (n) => '${'<blockquote>x' * n}${'</blockquote>' * n}',
      'end tags without a start': (n) => '${'<div>' * 90}${'</b></i>' * n}',
      'open brackets': (n) => '<' * n,
      'open comments': (n) => '<!--' * n,
      'comments without an end': (n) => '<!-- x > ' * n,
      'open quotes': (n) => '<a href="' * n,
      'many attributes': (n) => '<a ${'x=1 ' * n}>',
      'many attributes of one name': (n) => '<a ${'style="mso-list:x" ' * n}>',
      'many entities': (n) => '&amp;&#x41;&' * n,
      'entities without an end': (n) => '&#${'1' * n}&${'a' * n}',
      'entities in a style': (n) => '<p style="${'&amp;' * n}">x',
      'a style of lists': (n) => '<p style="${'mso-list:' * n}">x',
      'a style of lists with an end': (n) => '<p style="${'mso-list:l;' * n}">x',
      'a style of levels': (n) => '<p style="mso-list:${' level' * n}">x',
      'a style of spaces': (n) => '<p style="white-space:${' ' * n}x">x',
      'a style of white-space': (n) => '<p style="${'white-space:pre ' * n}">x',
      'unclosed scripts': (n) => '<script></' * n,
      'closed scripts': (n) => '<script></script>' * n,
      'wide cells': (n) => '<table>${'<tr><td colspan=9999 rowspan=9999>' * n}',
      'many wide tables': (n) => '<table><tr><td colspan=99><td>x</table>' * n,
      'many captions': (n) => '<table>${'<caption>x' * n}',
      'hidden subtrees': (n) => '<div hidden><p>x</p></div>' * n,
      'hidden subtrees under a deep page': (n) => '${'<div>' * 200}${'<b><p style="display:none">x</p>' * n}',
      'nested hidden': (n) => '${'<div hidden>' * n}x${'</div>' * n}',
      'a link of many pieces': (n) => '<a href="https://example.com/${'a' * n}">${'x<b>x</b>' * n}',
      'a long header': (n) => '<table><tr><td>${'x' * n}<td>x${'<tr><td>x' * (n ~/ 20)}',
      'many paragraphs': (n) => '<p>x' * n,
      'white space': (n) => '<p>${' \n' * n}x',
      'kept white space': (n) => '<p style="white-space:pre-wrap">${' \n<b> </b>' * n}x',
      'kept line breaks': (n) => '<p style="white-space:pre-line">${' \n' * n}x',
      'pre lines': (n) => '<pre>${'x\n' * n}',
    };
    for (final MapEntry(key: name, value: make) in shapes.entries) {
      test('$name: bounded, and in step with the size', () {
        // As long as fits; a long shape is made shorter.
        String sized(int length) => make((length * 1000 / make(1000).length).floor());
        (int, int) cost(String html) {
          var best = 1 << 40;
          for (var i = 0; i < 2; i++) {
            final watch = Stopwatch()..start();
            htmlToNoteBlocks(html, partial: true);
            best = watch.elapsedMicroseconds < best ? watch.elapsedMicroseconds : best;
          }
          return (debugPasteHtmlWork, best);
        }

        cost(sized(10000)); // warm
        final (smallWork, smallTime) = cost(sized(20000));
        final (largeWork, largeTime) = cost(sized(160000));
        expect(largeWork, lessThan(smallWork * 12 + 1000), reason: '$smallWork, then $largeWork');
        expect(largeWork, lessThan(160000 * 100));
        expect(largeTime, lessThan(smallTime * 30 + 60000), reason: '$smallTime µs, then $largeTime µs');

        final blocks = htmlToNoteBlocks(sized(160000), partial: true)!;
        expect(blocks.length, lessThanOrEqualTo(20000));
        expect(jsonEncode(blocks).length, lessThan(12 * 1000 * 1000), reason: 'a little HTML makes no huge note');
        int depth(Object? block) {
          final kids = (block! as Map)['children'] as List?;
          return 1 + (kids ?? const []).fold(0, (m, k) => depth(k) > m ? depth(k) : m);
        }

        if (blocks.length < 100) {
          expect(blocks.fold(0, (m, b) => depth(b) > m ? depth(b) : m), lessThanOrEqualTo(8));
        }
      });
    }

    test('a longer page is not read, unless there is no plain text', () {
      final html = '<b>x</b> ' * (maxPasteHtmlChars ~/ 9 + 1);
      expect(htmlToNoteBlocks(html), isNull);
      expect(htmlToNoteBlocks(html, partial: true), hasLength(1));
      expect(htmlToNoteBlocks('<hr>' * 30000, partial: true), hasLength(20000));
    });

    test('a list mark is read from its own declaration', () {
      expect(from('<p style="mso-list:l0; x:level3">a</p>'), 'a');
      expect(from('<p style="${'mso-list:' * 10000}">a</p>'), 'a');
    });

    test('past 100 open elements nothing is lost, and a table still ends', () {
      final deep = '<div>' * 90;
      const after = '</table><p>after</p><p>last</p>';
      for (final open in [20, 200]) {
        for (final tag in ['<p>', '<b>', '<div>', '<x-y>', '<table>', '<table><tr><td>', '<ul><li>']) {
          final got = from('<table><tr><td>a</td><td>${tag * open}b$after');
          final want = tag.startsWith('<table>') ? contains('after') : endsWith('|\nafter\nlast');
          expect(got, want, reason: '$open $tag');
          expect(got, contains('b'));
        }
      }
      expect(
        from('<table><tr><td>a<td>${'<b>' * 200}b<tr><td>c<td>d$after'),
        '| a | ${'**b**'} |\n| c | d |\nafter\nlast',
      );
      // No room for its cells: its text as lines.
      expect(from('$deep$deep<table><tr><td>a</td><td>b</td></tr>$after'), 'a\nb\nafter\nlast');
      expect(from('$deep<div><div><div><div><div><table><tr><td>a</td><td>b</td></tr>$after'), 'a\nb\nafter\nlast');
      expect(from('$deep<table><tr><td>a</td><td>b</td></tr>$after'), '| a | b |\nafter\nlast');
      expect(from('$deep$deep<p>a<p hidden>no</p>b</p><p>c'), 'a\nb\nc');
    });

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

    test('two columns whose first is only list marks are a list, or text', () {
      String list(String text) =>
          tabSeparatedBlocks(text) == null ? 'text' : show(tabSeparatedBlocks(text)).trimRight();
      expect(list('•\tFirst\n•\tSecond'), '- First\n- Second');
      expect(list('·\tFirst\r\n–\tSecond\r\n'), '- First\n- Second');
      expect(list('1.\tFirst\n2.\tSecond'), '1. First\n1. Second');
      for (final other in ['3.\ta\n4.\tb', 'a)\ta\nb)\tb', '1)\ta\n2)\tb', '1.\ta\n•\tb', 'i.\ta\nii.\tb']) {
        expect(list(other), 'text', reason: other);
      }
      expect(list('1\tFirst\n2\tSecond'), '| 1 | First |\n| 2 | Second |');
      expect(list('•\tA\no\tsub\n•\tB'), '- A\n- sub\n- B', reason: "Word's second level");
      expect(list('o\tA\no\tB'), '| o | A |\n| o | B |');
      expect(list('1.\ta\tb\n2.\tc\td'), '| 1. | a | b |\n| 2. | c | d |');
      expect(list('No.\tName\n1.\ta'), '| No. | Name |\n| 1. | a |');
      expect(list('\tif (x)\n\t\ty();'), 'text');
      expect(list('\ta\tb\n\tc\td'), 'text');
    });

    test('plus and minus are only marks if they can be no signs', () {
      String list(String text) => show(tabSeparatedBlocks(text)).trimRight();
      expect(list('-\tFirst\n-\tSecond'), '- First\n- Second');
      expect(list('+\tFirst\n+\t2 more'), '- First\n- 2 more');
      // Signs, not marks.
      expect(list('+\tfast\n-\texpensive'), '| + | fast |\n| - | expensive |');
      expect(list('•\ta\n-\tb'), '| • | a |\n| - | b |');
      for (final n in ['5', '1,234.50', '€ 5', '12 %', '.5', '1e5']) {
        expect(list('-\ta\n-\t$n'), '| - | a |\n| - | $n |', reason: n);
      }
      // A long cell takes no time.
      final watch = Stopwatch()..start();
      final long = '5${' ' * 200000}x';
      expect(tabSeparatedBlocks('-\ta\n-\t$long'), hasLength(2));
      expect(watch.elapsedMilliseconds, lessThan(1000));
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
