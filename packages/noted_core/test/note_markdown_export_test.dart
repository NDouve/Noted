// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

const String eq = '￼';

Map<String, Object?> op(String text, [Map<String, Object?>? attrs]) => {
  'insert': text,
  'attributes': ?attrs,
};

Map<String, Object?> para(List<Object?> delta, {String type = 'paragraph', Map<String, Object?> data = const {}}) => {
  'type': type,
  'data': {'delta': delta, ...data},
};

Map<String, Object?> doc(List<Map<String, Object?>> children) => {
  'document': {'type': 'page', 'children': children},
};

String export(List<Map<String, Object?>> children, {String? Function(String)? linkTarget}) =>
    noteToMarkdown(doc(children), export: true, linkTarget: linkTarget);

String exportOps(List<Object?> delta) => export([para(delta)]);

Map<String, Object?> table(List<List<List<Object?>>> rows) => {
  'type': 'table',
  'data': {'rowsLen': rows.length, 'colsLen': rows.first.length},
  'children': [
    for (var r = 0; r < rows.length; r++)
      for (var c = 0; c < rows[r].length; c++)
        {
          'type': 'table/cell',
          'data': {'rowPosition': r, 'colPosition': c},
          'children': [
            {
              'type': 'paragraph',
              'data': {'delta': rows[r][c]},
            },
          ],
        },
  ],
};

void main() {
  _literalTests();
  group('nested lists', () {
    Map<String, Object?> item(String type, String text, [List<Map<String, Object?>> children = const []]) => {
      ...para([op(text)], type: '${type}_list', data: {if (type == 'todo') 'checked': false}),
      if (children.isNotEmpty) 'children': children,
    };

    /// Type and text of each block, nested as they are.
    List<Object?> outline(List<Object?> blocks) => [
      for (final b in blocks.cast<Map<String, Object?>>())
        [
          b['type'],
          [for (final o in (b['data']! as Map)['delta'] as List) (o as Map)['insert']].join(),
          ...outline(b['children'] as List? ?? const []),
        ],
    ];

    test('begin under the text of the item they are in', () {
      expect(
        export([
          item('numbered', 'one'),
          item('numbered', 'two', [
            item('numbered', 'two-a', [item('bulleted', 'deep', [item('numbered', 'deeper')])]),
            item('numbered', 'two-b'),
          ]),
          item('numbered', 'three', [item('todo', 'check', [item('numbered', 'sub')])]),
        ]),
        '1. one\n2. two\n   1. two-a\n      - deep\n        1. deeper\n   2. two-b\n3. three\n   - [ ] check\n     1. sub',
      );
    });

    test('under a number of two digits too, and come back as the same note', () {
      final note = [
        for (var i = 1; i <= 100; i++)
          item('numbered', 'n$i', [
            item('numbered', 'a$i', [item('numbered', 'deep$i')]),
            item('bulleted', 'b$i', [item('numbered', 'c$i')]),
          ]),
      ];
      final text = export(note);
      expect(text, contains('\n10. n10\n    1. a10\n       1. deep10\n    - b10\n      1. c10\n11. n11'));
      expect(text, contains('\n100. n100\n     1. a100\n'));
      expect(outline(markdownFileToNoteBlocks(text).blocks), outline(note));
      expect(outline(markdownToNoteBlocks(text)), outline(note));
      // Again and again, with nothing changed at all.
      final back = markdownFileToNoteBlocks(text).blocks;
      expect(export(back), text);
      expect(markdownFileToNoteBlocks(export(back)).blocks, back);
    });

    test('a paragraph in an item stays in it', () {
      final text = export([
        item('numbered', 'one', [para([op('more')])]),
        item('numbered', 'two'),
      ]);
      expect(text, '1. one\n\n   more\n2. two');
    });

    test('pin: what AI reads keeps its two spaces', () {
      final note = doc([
        item('numbered', 'one', [item('numbered', 'in', [item('bulleted', 'deep')])]),
      ]);
      expect(noteToMarkdown(note), '1. one\n  1. in\n    - deep');
      expect(noteToMarkdown(note, markAi: true), '1. one\n  1. in\n    - deep');
    });
  });

  group('links', () {
    String link(String href) => exportOps([
      op('x', {'href': href}),
    ]);

    test('http, https and mailto keep their target', () {
      expect(link('https://example.com/a'), '[x](https://example.com/a)');
      expect(link('HTTP://example.com'), '[x](HTTP://example.com)');
      expect(link('mailto:a@example.com'), '[x](mailto:a@example.com)');
    });

    test('noted:, javascript:, data: and no scheme keep only the text', () {
      expect(link('noted:page/1'), 'x');
      expect(link(' JavaScript:x'), 'x');
      expect(link('data:text/html,<b>'), 'x');
      expect(link('/relative'), 'x');
      expect(link('java\tscript:alert(1)'), 'x');
    });

    test('a target with ) ( [ stays one encoded link', () {
      expect(
        link('https://example.com/)[y](javascript:alert(1)'),
        '[x](https://example.com/%29[y]%28javascript:alert%281%29)',
      );
    });

    test('a backslash, spaces, angle brackets and controls are percent-encoded', () {
      expect(link(r'https://e.com/a\b'), '[x](https://e.com/a%5Cb)');
      expect(link('https://e.com/a b'), '[x](https://e.com/a%20b)');
      expect(link('https://e.com/<a>'), '[x](https://e.com/%3Ca%3E)');
      expect(link('https://e.com/a\u0001b'), '[x](https://e.com/a%01b)');
    });

    test('the caller\'s own choice comes first', () {
      expect(
        export([
          para([
            op('x', {'href': 'https://hidden.example'}),
          ]),
        ], linkTarget: (_) => null),
        'x',
      );
    });
  });

  group('text is escaped at every call site', () {
    const bad = '[x](javascript:alert(1)) <img onerror=x> `c` wow!';
    const escaped = r'\[x\]\(javascript:alert\(1\)\) &lt;img onerror=x> \`c\` wow\!';

    test('inline text', () => expect(export([para([op(bad)])]), escaped));
    test('a heading', () => expect(export([para([op(bad)], type: 'heading', data: {'level': 2})]), '## $escaped'));
    test('a quote', () => expect(export([para([op(bad)], type: 'quote')]), '> $escaped'));
    test('a list item', () => expect(export([para([op(bad)], type: 'bulleted_list')]), '- $escaped'));
    test('a table cell', () {
      final out = export([
        table([
          [
            [op(bad)],
            [op('b')],
          ],
        ]),
      ]);
      expect(out.split('\n').first, '| $escaped | b |');
    });
    test('the [type] fallback', () {
      expect(
        export([
          {'type': '<img onerror=x>', 'data': <String, Object?>{}},
        ]),
        r'\[&lt;img onerror=x>\]',
      );
    });

    test('a backslash is escaped', () => expect(exportOps([op(r'a\b')]), r'a\\b'));

    test('text ending in ! before a link stays a link, not an image', () {
      final out = exportOps([
        op('Wow!'),
        op('x', {'href': 'https://example.com'}),
      ]);
      expect(out, r'Wow\![x](https://example.com)');
      // No unescaped `![`: the `!` is preceded by a backslash.
      expect(RegExp(r'(?<!\\)!\[').hasMatch(out), isFalse);
    });

    test('the AI path is unchanged', () {
      expect(noteToMarkdown(doc([para([op('a [b] <c>')])])), 'a [b] <c>');
      expect(noteToMarkdown(doc([para([op('a <c>')])]), markAi: true), 'a &lt;c>');
    });
  });

  group('code is written as code, not escaped', () {
    test('a code run holding backticks gets a longer fence', () {
      expect(exportOps([op('a`b', {'code': true})]), '``a`b``');
      expect(exportOps([op('a``b', {'code': true})]), '```a``b```');
    });

    test('a run that starts or ends with a backtick or space is padded', () {
      expect(exportOps([op('`a', {'code': true})]), '`` `a ``');
      expect(exportOps([op('a`', {'code': true})]), '`` a` ``');
      expect(exportOps([op(' a', {'code': true})]), '`  a `');
      expect(exportOps([op('a', {'code': true})]), '`a`');
    });

    test('backslash, pipe and </script> stay as they are', () {
      expect(exportOps([op(r'a\b|</script>', {'code': true})]), r'`a\b|</script>`');
    });

    test('a code run is written as code at each call site', () {
      final code = [
        op('a`</script>', {'code': true}),
      ];
      const want = '``a`</script>``';
      expect(export([para(code)]), want);
      expect(export([para(code, type: 'heading', data: {'level': 1})]), '# $want');
      expect(export([para(code, type: 'quote')]), '> $want');
      expect(export([para(code, type: 'bulleted_list')]), '- $want');
      expect(
        export([
          table([
            [code, [op('b')]],
          ]),
        ]).split('\n').first,
        '| $want | b |',
      );
    });

    test('a code run that is a link\'s text', () {
      expect(
        exportOps([
          op('a`b', {'code': true, 'href': 'https://e.com'}),
        ]),
        '[``a`b``](https://e.com)',
      );
    });

    test('a pipe in a code span in a table cell is escaped', () {
      final out = export([
        table([
          [
            [
              op('a|b', {'code': true}),
            ],
            [op('c')],
          ],
        ]),
      ]);
      expect(out.split('\n').first, r'| `a\|b` | c |');
    });

    test('line endings in a span are spaces, so no line starts a block', () {
      for (final nl in ['\n', '\r\n', '\r']) {
        final out = exportOps([op('a$nl<script>', {'code': true})]);
        expect(out, '`a <script>`', reason: nl.codeUnits.toString());
        expect(out.split(RegExp(r'\r\n|\r|\n')), hasLength(1));
      }
    });

    test('line endings in a span in a table cell', () {
      for (final nl in ['\n', '\r\n', '\r']) {
        final out = export([
          table([
            [
              [op('a$nl<script>', {'code': true})],
              [op('b')],
            ],
          ]),
        ]);
        expect(out.split('\n').first, '| `a <script>` | b |', reason: nl.codeUnits.toString());
      }
    });

    test('a table cell whose plain text holds \\r and \\r\\n', () {
      for (final nl in ['\r', '\r\n']) {
        final out = export([
          table([
            [
              [op('a${nl}b')],
              [op('c')],
            ],
          ]),
        ]);
        expect(out.split('\n').first, '| a b | c |');
        expect(out, isNot(contains('\r')));
      }
    });

    test('a formula value in a cell is a code span from the raw text', () {
      final out = export([
        {
          'type': 'table',
          'data': {'rowsLen': 1, 'colsLen': 1},
          'children': [
            {
              'type': 'table/cell',
              'data': {'rowPosition': 0, 'colPosition': 0},
              'children': [
                {
                  'type': 'paragraph',
                  'data': {'delta': <Object?>[], 'formulaValue': 'a`b|<x>'},
                },
              ],
            },
          ],
        },
      ]);
      expect(out.split('\n').first, r'| ``a`b\|<x>`` |');
    });

    test('a block equation is a math fence', () {
      expect(
        export([
          {
            'type': 'math_equation',
            'data': {'formula': 'x^2'},
          },
        ]),
        '```math\nx^2\n```',
      );
      expect(
        export([
          {
            'type': 'math_equation',
            'data': {'formula': 'a```b\\|</script>'},
          },
        ]),
        '````math\na```b\\|</script>\n````',
      );
    });

    test('an inline equation is a code span', () {
      expect(exportOps([op(eq, {'formula': r'a`\b'})]), r'``a`\b``');
    });
  });

  group('adjacent code is one span', () {
    Map<String, Object?> code(String t, [String? href]) => op(t, {'code': true, 'href': ?href});

    test('a code run then a backtick run', () {
      expect(exportOps([code('a'), code('`')]), '`` a` ``');
    });

    test('a code run next to an equation', () {
      expect(exportOps([code('a'), op(eq, {'formula': 'b'})]), '`ab`');
      expect(exportOps([op(eq, {'formula': 'a'}), op(eq, {'formula': 'b'})]), '`ab`');
    });

    test('the same link joins, different links do not', () {
      expect(exportOps([code('a', 'https://e.com'), code('b', 'https://e.com')]), '[`ab`](https://e.com)');
      final two = exportOps([code('a', 'https://e.com/1'), code('b', 'https://e.com/2')]);
      expect(two, '[`a`](https://e.com/1)[`b`](https://e.com/2)');
    });

    test('an empty run and a non-string insert between code runs do not separate them', () {
      expect(exportOps([code('a'), op(''), code('b')]), '`ab`');
      expect(
        exportOps([
          code('a'),
          {
            'insert': {'image': 'x'},
          },
          code('b'),
        ]),
        '`ab`',
      );
      expect(exportOps([code('a'), 'not a map', code('b')]), '`ab`');
    });

    test('a dropped link next to a bare code run is one span; so are two different dropped links', () {
      expect(exportOps([code('a', 'javascript:x'), code('b')]), '`ab`');
      expect(exportOps([code('a', 'javascript:x'), code('b', 'noted:y')]), '`ab`');
      expect(exportOps([code('`'), code('`', 'data:z')]), '``` `` ```');
    });

    test('a dropped link next to a kept link do not join', () {
      expect(exportOps([code('a', 'javascript:x'), code('b', 'https://e.com')]), '`a`[`b`](https://e.com)');
    });

    test('plain text between code runs separates them', () {
      expect(exportOps([code('a'), op(' '), code('b')]), '`a` `b`');
    });
  });
}

void _literalTests() {
  group('literal text is never Markdown', () {
    String t(String s) => exportOps([op(s)]);

    test('emphasis marks', () {
      expect(t('*literal* and _x_ and ~~y~~'), r'\*literal\* and \_x\_ and \~\~y\~\~');
      expect(t('snake_case_name'), r'snake\_case\_name');
    });

    test('a character reference is not one', () {
      expect(t('&copy; &#169; &#xA9; &amp;'), '&amp;copy; &amp;#169; &amp;#xA9; &amp;amp;');
      expect(t('fish & chips &'), 'fish & chips &');
    });

    test('a block marker at the start of a line', () {
      expect(t('# heading'), r'\# heading');
      expect(t('> quote'), r'\> quote');
      expect(t('- item'), r'\- item');
      expect(t('+ item'), r'\+ item');
      expect(t('1. item'), r'1\. item');
      expect(t('12) item'), r'12\) item');
      expect(t('=== under'), r'\=== under');
      expect(t('---'), r'\---');
      expect(t('***'), r'\*\*\*');
      expect(t('___'), r'\_\_\_');
      expect(t('  # indented'), r'  \# indented');
    });

    test('and after a line break inside the text, but not in the middle of a line', () {
      expect(t('a\n# b\n1. c'), 'a\n\\# b\n1\\. c');
      expect(t('a # b - c > d 1. e'), 'a # b - c > d 1. e');
    });

    test('only the start of a run that begins the block counts', () {
      expect(
        exportOps([op('x'), op('# y')]),
        'x# y',
        reason: 'the second run is in the middle of a line',
      );
      expect(exportOps([op(''), op('# y')]), r'\# y', reason: 'an empty run writes nothing');
    });

    test('at each call site, and in a table cell the pipe too', () {
      expect(export([para([op('# x')], type: 'quote')]), r'> \# x');
      expect(export([para([op('- x')], type: 'bulleted_list')]), r'- \- x');
      expect(export([para([op('*x*')], type: 'heading', data: {'level': 1})]), r'# \*x\*');
      final cell = export([
        table([
          [
            [op('a|*b*')],
            [op('c')],
          ],
        ]),
      ]);
      expect(cell.split('\n').first, r'| a\|\*b\* | c |');
    });

    test('formatting from the attributes is still added', () {
      expect(exportOps([op('*a*', {'bold': true})]), r'**\*a\***');
    });

    test('code is untouched', () {
      expect(exportOps([op('*a* # &copy;', {'code': true})]), '`*a* # &copy;`');
    });

    test('what the importer reads back is the original text', () {
      for (final s in ['*literal*', '_x_', '# heading', '- item', '1. item', '> q', '&copy;', 'a ~~b~~ c', '=== u']) {
        final blocks = markdownToNoteBlocks(t(s));
        final text = [
          for (final b in blocks)
            for (final d in ((b['data'] as Map)['delta'] as List? ?? const [])) (d as Map)['insert'],
        ].join();
        expect(blocks.length, 1, reason: s);
        expect(blocks.single['type'], 'paragraph', reason: s);
        expect(text, s, reason: s);
      }
    });
  });
}
