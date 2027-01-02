// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';

// Lane ai-reads, task 3: a match in a code block, a text file, a sheet or a plan
// says where in the box it is. The other types' matches are pinned byte for byte
// in local_answers_test.dart.

const _page = 'f0000000000000f1';

const _tooLarge = 'it is too large for this search';
const _noRoom = 'this search had no room for it';
const _bySnapshot = 'the whole sheet was not searched, only its stored snapshot';
const _mayBeOld = '; a value in it may be from an imported file and out of date';

BoxRecord _box(String id, String type, Object? data, {int row = 0, String snapshot = ''}) =>
    box(id, type, data, Bounds(0, 100.0 * row, 100, 40), snapshot: snapshot);

BoxRecord _code(String id, String text, {String language = 'dart', int row = 0}) =>
    _box(id, 'noted.code', {'language': language, 'text': text}, row: row);

BoxRecord _file(String id, String name, String preview, {String? draft, int row = 0}) => _box(id, 'noted.textfile', {
  'file': {'name': name, 'size': 9000, 'hash': 'h', 'data': ''},
  'preview': preview,
  'draft': ?draft,
}, row: row);

BoxRecord _sheet(String id, Map<String, List<Object?>> sheets, {int row = 0, String snapshot = '', String? pad}) => _box(
  id,
  'noted.sheet',
  {
    'v': 1,
    'sheets': [
      for (final MapEntry(key: name, value: rows) in sheets.entries) {'id': 'id-$name', 'name': name, 'rows': rows},
    ],
    'pad': ?pad,
  },
  row: row,
  snapshot: snapshot,
);

Map<String, Object?> _formula(String source) => {'f': source};

void main() {
  late Directory root;
  late Directory data;
  late List<int> decoded; // the length of each sheet's data that was decoded

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_places');
    data = writeFixture(root);
    decoded = [];
  });
  tearDown(() => root.deleteSync(recursive: true));

  void put(List<CanvasNode> nodes) =>
      File('${data.path}/pages/$_page.canvas').writeAsStringSync(writePage(page(_page, 'Places', ai: 'open', nodes: nodes)));

  Future<NotedTools> tools() async => NotedTools(
    await NotedLibrary.load(data),
    decode: (raw) {
      if (raw.text.contains('"sheets"')) decoded.add(raw.length);
      return raw.decode();
    },
  );

  /// The matches on the page, or none.
  Future<List<Object?>> find(String query) async {
    final found = (await tools()).searchEntries(query)!.where((r) => r['id'] == _page).toList();
    return found.isEmpty ? const [] : found.single['matches']! as List<Object?>;
  }

  test('each type in its form, beside a note as before', () async {
    put([
      _box('n1', 'noted.note', simpleNote('okapi note')),
      _code('c1', 'one\n\n  okapi();', row: 1),
      _file('t1', 'a.txt', 'one\nokapi two', row: 2),
      _sheet('s1', {
        'Budget': [
          16,
          [null, 'okapi rent'],
        ],
      }, row: 3),
      _box('p1', 'noted.plan', {'v': 1}, row: 4, snapshot: 'Floor plan\nRooms (centerline area, perimeter):\n- Okapi room: 12 m²'),
    ]);
    expect(await find('okapi'), [
      'box n1: okapi note',
      'box c1 (code, line 3): okapi();',
      'box t1 (text file, line 2): okapi two',
      'box s1 (sheet, Budget!B17): okapi rent',
      'box p1 (plan, Rooms): - Okapi room: 12 m²',
    ]);
    // The search of a running server's own tool call says the same.
    final out = await NotedToolbox(data, session: 's', greetingTimeout: const Duration(milliseconds: 500)).search('okapi');
    expect(out.text, contains('box s1 (sheet, Budget!B17): okapi rent'));
  });

  group('code', () {
    test('lines count from the first line of the saved text, whatever its line breaks', () async {
      put([_code('c1', '\r\n```\r\nokapi\r\rgnu\n')]);
      expect(await find('okapi'), ['box c1 (code, line 3): okapi']);
      expect(await find('gnu'), ['box c1 (code, line 5): gnu']);
    });

    test('the lines that hold every word come first; if none does, those that hold one', () async {
      put([_code('c1', 'gnu a\nokapi\ngnu okapi\nokapi gnu')]);
      expect(await find('okapi gnu'), ['box c1 (code, line 3): gnu okapi', 'box c1 (code, line 4): okapi gnu']);
      expect(await find('okapi a'), [
        'box c1 (code, line 1): gnu a',
        'box c1 (code, line 2): okapi',
        'box c1 (code, line 3): gnu okapi',
        'box c1 (code): and 1 more',
      ]);
      expect(await find('okapi zebu'), isEmpty);
      expect(await find('"a okapi"'), isEmpty, reason: 'a phrase never runs over a line');
    });

    test('three places, then how many more', () async {
      put([_code('c1', List.filled(5, 'okapi').join('\n'))]);
      expect(await find('okapi'), [for (var line = 1; line <= 3; line++) 'box c1 (code, line $line): okapi', 'box c1 (code): and 2 more']);
      put([_code('c1', 'okapi\nokapi\nokapi')]);
      expect(await find('okapi'), hasLength(3));
    });

    test('the language still matches, without a place; data that is no v1 is a placeholder', () async {
      put([
        _code('c1', 'main();', language: 'kotlin'),
        _box('c2', 'noted.code', {'text': 'okapi'}, row: 1),
      ]);
      expect(await find('kotlin'), ['box c1 (code): ```kotlin main(); ```']);
      expect(await find('okapi'), isEmpty);
      expect(await find('unsupported'), ['box c2: [unsupported box]']);
    });
  });

  test('a text file: its name, unescaped, and the lines that are shown', () async {
    put([_file('t1', 'okapi (1)_a.txt', 'gnu', draft: 'x\nnew okapi (1)_a.txt')]);
    expect(await find('okapi'), ['box t1 (text file, name): okapi (1)_a.txt', 'box t1 (text file, line 2): new okapi (1)_a.txt']);
    expect(await find('"(1)_a"'), hasLength(2));
    expect(await find('gnu'), isEmpty, reason: 'the draft is shown, not the preview');
  });

  test('a plan: the heading a line is under, or none', () async {
    put([
      _box(
        'p1',
        'noted.plan',
        {'v': 1},
        snapshot: 'Floor plan\nRooms (centerline area, perimeter):\n- Den: 12 m²\n… and 3 more\nDoors and windows:\n- Door, 0.9 m, wall 1\nLayer walls: hidden\nPins: 2',
      ),
    ]);
    expect(await find('den'), ['box p1 (plan, Rooms): - Den: 12 m²']);
    expect(await find('more'), ['box p1 (plan, Rooms): … and 3 more']);
    expect(await find('door'), ['box p1 (plan, Doors and windows): - Door, 0.9 m, wall 1']);
    expect(await find('hidden'), ['box p1 (plan): Layer walls: hidden']);
    expect(await find('pins'), ['box p1 (plan): Pins: 2']);
  });

  group('sheet', () {
    test('the cells with every word, else the rows, else the cells with one', () async {
      put([
        _sheet('s1', {
          'Budget': [
            ['okapi', 'food'],
            ['gnu', 'okapi rent'],
            ['okapi', null, 'gnu', 'gnu okapi zebu'],
          ],
          'My notes': [
            ['walrus'],
          ],
        }),
      ]);
      expect(await find('zebu gnu'), ['box s1 (sheet, Budget!D3): gnu okapi zebu']);
      expect(await find('food okapi'), ['box s1 (sheet, Budget!A1:B1): okapi … food']);
      expect(await find('gnu rent'), ['box s1 (sheet, Budget!A2:B2): gnu … okapi rent']);
      expect(await find('walrus food'), ['box s1 (sheet, Budget!B1): food', "box s1 (sheet, 'My notes'!A1): walrus"]);
      expect(await find('walrus tapir'), isEmpty);
    });

    test('long texts that differ only at the end are told apart', () async {
      put([
        _sheet('s1', {
          'A': [
            for (final end in ['okapi', 'gnu', 'okapi']) ['${'x' * 300} $end'],
          ],
        }),
      ]);
      expect(await find('gnu'), ['box s1 (sheet, A!A2): …gnu']);
      expect(await find('okapi'), [startsWith('box s1 (sheet, A!A1): '), startsWith('box s1 (sheet, A!A3): ')]);
    });

    test('a phrase in a cell; never one over two cells', () async {
      put([
        _sheet('s1', {
          'Budget': [
            ['a b', 'c d'],
            ['the b c'],
          ],
        }),
      ]);
      expect(await find('"b c"'), ['box s1 (sheet, Budget!A2): the b c']);
      expect(await find('"b c d"'), isEmpty);
      expect(await find('"a b" "c d"'), ['box s1 (sheet, Budget!A1:B1): a b … c d']);
    });

    test('the whole of it: below row 60, a formula, its result, a sheet\'s name', () async {
      put([
        _sheet('s1', {
          'Okapi costs': [
            [
              1200,
              {'f': '=A1*12'},
            ],
            4000,
            ['far below'],
          ],
        }, snapshot: '1200'),
      ]);
      expect(await find('below'), ["box s1 (sheet, 'Okapi costs'!A4002): far below"]);
      expect(await find('14400'), ["box s1 (sheet, 'Okapi costs'!B1): 14400 =A1*12"]);
      expect(await find('"A1*12"'), ["box s1 (sheet, 'Okapi costs'!B1): 14400 =A1*12"]);
      expect(await find('okapi'), ["box s1 (sheet, 'Okapi costs'!A1:B4002): Okapi costs"]);
    });

    group('a value kept from the imported file is marked, as read_box marks it,', () {
      // Noted has no FACT: B1 keeps the 120 of a file whose A1 was 5.
      final fact = {'f': '=FACT(A1)', 'c': 120};

      test('in a cell\'s snippet', () async {
        put([
          _sheet('s1', {
            'A': [
              [6, fact, _formula('=A1*20')],
            ],
          }),
        ]);
        expect(await find('120'), ['box s1 (sheet, A!B1): 120 (from the imported file) =FACT(A1)', 'box s1 (sheet, A!C1): 120 =A1*20']);
        expect(await find('fact'), ['box s1 (sheet, A!B1): 120 (from the imported file) =FACT(A1)']);
        expect(await find('imported'), isEmpty, reason: 'the mark is no text of the sheet');
        expect((await tools()).readBox('s1').text, contains('\t120 (from the imported file) ⟦=FACT(A1)⟧\t120 ⟦=A1*20⟧\n'));
      });

      test('in a row\'s snippet', () async {
        put([
          _sheet('s1', {
            'A': [
              ['okapi', fact],
            ],
          }),
        ]);
        expect(await find('okapi 120'), ['box s1 (sheet, A!A1:B1): okapi … 120 (from the imported file) =FACT(A1)']);
      });

      test('in a snippet of a cell with one of the words', () async {
        put([
          _sheet('s1', {
            'A': [
              ['okapi'],
              [null, fact],
            ],
          }),
        ]);
        expect(await find('okapi 120'), ['box s1 (sheet, A!A1): okapi', 'box s1 (sheet, A!B2): 120 (from the imported file) =FACT(A1)']);
      });

      test('however long the value and the formula are', () async {
        put([
          _sheet('s1', {
            'A': [
              [
                {'f': '=FACT("${'gnu ' * 100}zebu")', 'c': '${'x ' * 100}okapi${' y' * 100}'},
              ],
            ],
          }),
        ]);
        for (final word in ['okapi', 'zebu', 'okapi zebu']) {
          expect(await find(word), [matches(r'^box s1 \(sheet, A!A1\): .*x .*… \(from the imported file\) .*gnu ')], reason: word);
        }
      });

      test('and one whose formula ran out of work is told of too', () async {
        put([
          _sheet('s1', {
            'A': [
              for (var i = 0; i < 2000; i++)
                [i, if (i == 0) {..._formula('=${List.filled(300, 'COUNTIF(A1:A2000,1)').join('+')}'), 'c': 'okapi'}],
            ],
          }),
        ]);
        const rest = 'box s1 (sheet): the result of 1 formula was not searched, they take too much work';
        expect(await find('okapi'), [startsWith('box s1 (sheet, A!B1): okapi (from the imported file) =COUNTIF'), rest]);
        expect(await find('zebu'), [rest]);
        expect((await tools()).readBox('s1').text, contains('1 formula shows the imported file\'s value: it takes more work'));
      });

      test('or, in a stored snapshot that can\'t tell, said to be possible', () async {
        put([
          _sheet(
            's1',
            {
              'A': [
                [6, fact],
              ],
            },
            snapshot: '6\t120',
            pad: 'x' * (4 * 1024 * 1024),
          ),
        ]);
        expect(await find('120'), ['box s1 (sheet): 6 120', 'box s1 (sheet): $_bySnapshot, $_tooLarge$_mayBeOld']);
        expect(await find('okapi'), ['box s1 (sheet): $_bySnapshot, $_tooLarge'], reason: 'no value is shown');
      });
    });

    test('more than three, and every place is a range for read_box', () async {
      put([
        _sheet('s1', {
          "It's": [
            for (var i = 0; i < 30; i++) ['gnu $i', 'okapi'],
          ],
        }),
      ]);
      for (final (query, where) in [('gnu', 'A1'), ('gnu okapi', 'A1:B1')]) {
        final found = await find(query);
        expect(found, hasLength(4));
        expect(found.last, 'box s1 (sheet): and 27 more');
        final place = RegExp(r'^box s1 \(sheet, (.*)\): ').firstMatch(found.first! as String)![1]!;
        expect(place, "'It''s'!$where");
        final read = (await tools()).readBox('s1', range: place);
        expect(read.isError, isFalse);
        expect(read.text, contains('\n1\tgnu 0'));
        expect(read.text, isNot(contains('gnu 1\n')));
      }
    });

    test('a page matches as before: every word in one box, not over two', () async {
      put([
        _sheet('s1', {
          'A': [
            ['okapi'],
          ],
        }),
        _sheet('s2', {
          'A': [
            ['gnu'],
          ],
        }, row: 1),
      ]);
      expect(await find('okapi gnu'), isEmpty);
      expect(await find('okapi'), ['box s1 (sheet, A!A1): okapi']);
    });

    test('results left out are told, with a match in the box or not', () async {
      BoxRecord heavy(String id, String word, int row) => _sheet(id, {
        'A': [
          [word],
          for (var i = 0; i < 2000; i++) [i, if (i < 12) _formula('=${List.filled(60, 'COUNTIF(A1:A2000,$row$i)').join('+')}')],
        ],
      }, row: row);
      Matcher rest(String id) => matches('^box $id \\(sheet\\): the results of \\d+ formulas were not searched, they take too much work\$');
      put([heavy('s1', 'okapi', 0), heavy('s2', 'gnu', 1)]);
      expect(await find('okapi'), ['box s1 (sheet, A!A1): okapi', rest('s1'), rest('s2')]);
      expect(await find('zebu'), [rest('s1'), rest('s2')]);
      // One searched whole has no line.
      put([
        _sheet('s1', {
          'A': [
            ['gnu', _formula('=1+1')],
          ],
        }),
      ]);
      expect(await find('okapi'), isEmpty);
    });

    test('one that can\'t be read is named, with a match on the page or not, and nothing of it is shown', () async {
      put([
        _box('s1', 'noted.sheet', {'v': 1, 'sheets': 'LEAK okapi'}, snapshot: 'LEAK okapi'),
        _box('s2', 'noted.sheet', null, row: 1, snapshot: 'LEAK okapi'),
        _sheet('s3', {
          'A': [
            ['okapi'],
          ],
        }, row: 2),
      ]);
      final said = [for (final id in ['s1', 's2']) 'box $id (sheet): it can\'t be read, so nothing in it was searched'];
      expect(await find('okapi'), [...said, 'box s3 (sheet, A!A1): okapi']);
      expect(await find('zebu'), said);
    });

    test('one line tells of both limits', () async {
      put([
        _sheet('s1', {
          'A': [
            for (var i = 0; i < 2000; i++) [i, if (i == 0) _formula('=${List.filled(300, 'COUNTIF(A1:A2000,1)').join('+')}')],
            ['x' * 32500],
            for (var i = 0; i < 1000; i++) [_formula('=A2001')],
          ],
        }),
      ]);
      expect(await find('okapi'), [
        matches(
          r'^box s1 \(sheet\): nothing from A!A\d+ on was searched, the cells hold too much text; '
          r'before it the result of 1 formula was not searched, they take too much work$',
        ),
      ]);
    });

    test('copies of a long text are searched up to 16 Mi characters a sheet and 64 Mi a search, and the rest is told', () async {
      final long = 'okapi ${'x' * 32494}';
      BoxRecord copies(int i) => _sheet('s$i', {
        'A': [
          ['gnu$i', long],
          for (var i = 0; i < 20000; i++) [_formula('=B1')],
          ['zebu'],
        ],
      }, row: i, snapshot: 'okapi gnu$i');
      const rest = 'nothing from A!A517 on was searched, the cells hold too much text';
      put([copies(0)]);
      final watch = Stopwatch()..start();
      expect(await find('gnu0'), ['box s0 (sheet, A!A1): gnu0', 'box s0 (sheet): $rest']);
      expect(await find('okapi'), [
        for (final at in ['B1', 'A2', 'A3']) startsWith('box s0 (sheet, A!$at): okapi xx'),
        'box s0 (sheet): and 513 more',
        'box s0 (sheet): $rest',
      ]);
      expect(await find('zebu'), ['box s0 (sheet): $rest'], reason: 'it is there, so it isn\'t left unsaid');
      put([for (var i = 0; i < 6; i++) copies(i)]);
      final found = await find('gnu9 gnu5');
      expect(found, [
        for (var i = 0; i < 4; i++) 'box s$i (sheet): $rest',
        for (var i = 4; i < 6; i++) 'box s$i (sheet): $_bySnapshot, $_noRoom',
      ]);
      expect((await find('gnu5')).skip(5), ['box s5 (sheet): okapi gnu5', 'box s5 (sheet): $_bySnapshot, $_noRoom$_mayBeOld']);
      // It took 40 seconds for each search of one sheet.
      expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
    });

    test('one too large to read is searched by its snapshot, filtered and without a place', () async {
      const gone = 'noted:page/${Ids.hidden}';
      const snapshot = 'okapi\t[diary]($gone) $gone end';
      put([
        _sheet(
          'long',
          {
            'A': [
              ['inside'],
            ],
          },
          snapshot: snapshot,
          pad: 'x' * (4 * 1024 * 1024),
        ),
        // A few bytes a sheet, but too many of them.
        _sheet('many', {for (var i = 0; i < 201; i++) 'S$i': []}, snapshot: snapshot, row: 1),
        _sheet(
          'blank',
          {
            'A': [
              ['inside'],
            ],
          },
          pad: 'x' * (4 * 1024 * 1024),
          row: 2,
        ),
      ]);
      final said = [
        for (final id in ['long', 'many']) 'box $id (sheet): $_bySnapshot, $_tooLarge',
        'box blank (sheet): nothing in it was searched, $_tooLarge',
      ];
      expect(await find('okapi'), [
        'box long (sheet): okapi diary  end',
        '${said[0]}$_mayBeOld',
        'box many (sheet): okapi diary  end',
        '${said[1]}$_mayBeOld',
        said[2],
      ]);
      expect(await find('inside'), said, reason: 'it is there, so it isn\'t left unsaid');
      expect(await find(Ids.hidden), said);
      expect(decoded.where((length) => length > 4 * 1024 * 1024), isEmpty);
    });

    test('one search decodes 8 Mi units of sheets, four full ones; those it has no room for are searched by their snapshot', () async {
      const mi = 1024 * 1024;
      put([
        for (var i = 0; i < 6; i++)
          _sheet(
            's$i',
            {
              'A': [
                ['okapi'],
              ],
            },
            snapshot: i < 5 ? 'okapi' : '',
            pad: 'x' * (2 * mi - 1000),
            row: i,
          ),
      ]);
      expect(await find('okapi'), [for (var i = 0; i < 4; i++) 'box s$i (sheet, A!A1): okapi', 'box s4 (sheet): okapi', 'box s4 (sheet): $_bySnapshot, $_noRoom$_mayBeOld','box s5 (sheet): nothing in it was searched, this search had no room for it']);
      expect(decoded, hasLength(4));
      expect(decoded.reduce((a, b) => a + b), inInclusiveRange(7 * mi, 8 * mi));
    });
  });
}
