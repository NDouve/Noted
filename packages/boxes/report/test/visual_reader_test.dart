// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_core/noted_core.dart';

import 'page_test_support.dart';

const _header = ['Region', 'Amount'];

const _sums = [
  ['North', 4.0],
  ['South', 2.0],
];

/// A visual of a file.
Map<String, Object?> _fileChart(Map<String, Object?> file, {String format = 'csv', bool header = true}) => sumJson(
  source: {
    'kind': 'file',
    'format': format,
    if (format == 'csv') ...{'delimiter': ',', 'header': header},
    'file': file,
  },
);

const _csv = 'Region,Amount\nNorth,1\nSouth,2\nNorth,3\n';

void main() {
  reportTest('a chart of a Sheet', [sheet(regions), visual('v', sumJson())], (rig) async {
    final reader = rig.read('v');
    expect((reader.state, reader.settled), (null, null));
    await rig.wait();
    expect(rowsOf(reader.state), _sums);
    expect(reader.settled, same(reader.state));
    // Not the title of the box, which is text of its cells.
    expect((reader.state! as VisualReady).sourceName, 'Main');  });

  reportTest(
    'a range says so in the name of its source, and blank rows are no group',
    [
      sheet([
        ...regions,
        [null, null],
        [null, null],
        ['East', formula('=1/0')],
      ]),
      visual('v', sumJson()),
      visual(
        'w',
        sumJson(
          source: {
            ...mainSheet,
            'range': {'top': 0, 'left': 0, 'bottom': 2, 'right': 1},
          },
        ),
      ),
    ],
    (rig) async {
      final reader = rig.read('v'), range = rig.read('w');
      await rig.wait();
      expect(rowsOf(reader.state), [
        ['East', null],
        ..._sums,
      ]);
      expect((range.state! as VisualReady).sourceName, 'Main, A1:B3');
      expect(rowsOf(range.state), [
        ['North', 1.0],
        ['South', 2.0],
      ]);
    },
  );

  reportTest('it works without a frame, and asks for none', [sheet(regions), visual('v', sumJson())], (rig) async {
    final reader = rig.read('v');
    await rig.wait();
    rig.editSheet([
      _header,
      ['North', 7],
    ]);
    await rig.wait();
    expect(rowsOf(reader.state).single, ['North', 7.0]);
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
  });

  group('work is done once:', () {
    reportTest(
      'three visuals and a slicer read a source once, and each asks one question',
      [
        sheet(regions),
        for (final id in ['a', 'b', 'c']) visual(id, sumJson()),
        slicer('f', regionSlicer({'mode': 'all'})),
      ],
      (rig) async {
        final readers = [rig.read('a'), rig.read('b'), rig.read('c')], choices = rig.readSlicer('f');
        await rig.wait();
        for (final reader in readers) {
          expect(rowsOf(reader.state), _sums);
        }
        expect(choices.state, isA<SlicerReady>());
        expect((rig.report.loads, rig.report.queries, rig.sheets.decodes), (1, 4, 1));

        rig.replace(sheet([_header], id: 's', rev: 'r2'));
        await rig.wait();
        expect((rig.report.loads, rig.sheets.decodes), (2, 2));
      },
    );

    reportTest(
      'nothing is read or worked out while nothing it reads changes',
      [sheet(regions), visual('v', sumJson()), sheet(regions, id: 'other')],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        final counts = (rig.report.loads, rig.report.queries, rig.sheets.decodes);
        var told = 0;
        reader.addListener(() => told++);
        for (var i = 0; i < 3; i++) {
          rig.replace(sheet([_header], id: 'other', rev: 'x$i'));
          await rig.wait();
          reader.show(rig.visualData('v'), attachments: rig.files);
          await rig.wait();
        }
        rig.files.stir();
        await rig.wait(5000);
        expect((rig.report.loads, rig.report.queries, rig.sheets.decodes), counts);
        expect(told, 0);
      },
    );

    reportTest('the changes of a frame are one', [sheet(regions), visual('v', sumJson())], (rig) async {
      final reader = rig.read('v');
      await rig.wait();
      for (var i = 0; i < 10; i++) {
        rig.editSheet([
          _header,
          ['North', i],
        ]);
        await rig.wait(1);
      }
      await rig.wait();
      expect(rowsOf(reader.state).single, ['North', 9.0]);
      expect(rig.report.loads, 3);
    });

    reportTest('a new title asks nothing again', [sheet(regions), visual('v', sumJson())], (rig) async {
      final reader = rig.read('v');
      await rig.wait();
      rig.edit<VisualData>('v', (data) => VisualCommands.setTitle(data, 'New'));
      reader.show(rig.visualData('v'), attachments: rig.files);
      expect((reader.settled! as VisualReady).data.title, 'New');
      await rig.wait();
      expect(rig.report.queries, 1);
    });

    reportTest('a source nobody shows any more is let go', [sheet(regions), visual('v', sumJson())], (rig) async {
      final first = VisualReader(rig.report)..show(rig.visualData('v'), attachments: rig.files);
      await rig.wait();
      first.dispose();
      rig.editSheet([_header]);
      await rig.wait();
      expect(rig.report.loads, 1);
      final reader = rig.read('v');
      await rig.wait();
      expect(reader.state, isA<NothingMatches>());
      expect(rig.report.loads, 2);
    });
  });

  group('while the next result is worked out', () {
    final file = fileJson(_csv);
    final page = [sheet(regions), visual('v', sumJson()), visual('f', _fileChart(file))];
    void aggregate(ReportRig rig, VisualReader reader, Aggregation aggregation) {
      final data = VisualCommands.setAggregation(rig.visualData('f'), 'm', aggregation);
      reader.show(data, attachments: rig.files);
    }

    reportTest('the last one stays, for 300 ms', page, (rig) async {
      rig.files.folder[file['file']! as String] = bytesOf(_csv);
      final reader = rig.read('v');
      await rig.wait();
      final old = reader.state;
      rig.files.gate = Completer();
      reader.show(rig.visualData('f'), attachments: rig.files);
      await rig.wait(290);
      expect(reader.state, same(old));
      expect(reader.settled, isNull);
      await rig.wait(20);
      expect(reader.state, isA<Calculating>());
      expect(reader.settled, isNull);
      rig.files.gate!.complete();
      await rig.wait();
      expect(rowsOf(reader.state), _sums);
    });

    reportTest('changes that keep coming do not keep the last one longer', page, (rig) async {
      final reader = rig.read('v');
      await rig.wait();
      rig.files.gate = Completer();
      for (var i = 0; i < 7; i++) {
        aggregate(rig, reader, Aggregation.values[i % 2]);
        await rig.wait(50);
      }
      expect(reader.state, isA<Calculating>());
      rig.files.gate!.complete();
      await rig.wait();
    });

    reportTest('the answer to an old question is thrown away', page, (rig) async {
      rig.files.folder[file['file']! as String] = bytesOf(_csv);
      final reader = rig.read('f');
      final seen = <VisualState?>[];
      reader.addListener(() => seen.add(reader.state));
      rig.files.gate = Completer();
      await rig.wait(20);
      aggregate(rig, reader, Aggregation.max);
      reader.show(rig.visualData('v'), attachments: rig.files);
      rig.files.gate!.complete();
      await rig.wait();
      expect(seen, [isA<VisualReady>().having((ready) => ready.sourceName, 'source', 'Main')]);
    });

    reportTest('a question that changes while it is answered is answered once, as it is now', page, (rig) async {
      final reader = rig.read('v');
      final seen = <VisualState?>[];
      reader.addListener(() => seen.add(reader.state));
      await Future<void>.value();
      reader.show(VisualCommands.setAggregation(rig.visualData('v'), 'm', Aggregation.max), attachments: rig.files);
      await rig.wait();
      expect(rowsOf(seen.single).first, ['North', 3.0]);
    });

    reportTest(
      'a run that reads many rows ends when its question changes',
      [
        sheet([
          _header,
          for (var i = 0; i < 9000; i++) ['North', i],
        ]),
        visual('v', sumJson()),
        visual('w', sumJson(chart: {'dimension': null, 'kind': 'kpi'})),
      ],
      (rig) async {
        // The Sheet is read already.
        rig.read('w');
        await rig.wait();
        rig.report.queries = 0;
        final reader = rig.read('v');
        final seen = <VisualState?>[];
        reader.addListener(() => seen.add(reader.state));
        // No timer runs, so the run stops at its first pause.
        for (var i = 0; i < 1000; i++) {
          await Future<void>.value();
        }
        expect((rig.report.queries, seen.length), (1, 0));
        reader.show(VisualCommands.setAggregation(rig.visualData('v'), 'm', Aggregation.max), attachments: rig.files);
        await rig.wait();
        expect(rowsOf(seen.single).first, ['North', 8999.0]);
        expect(rig.report.queries, 2);
      },
    );

    reportTest('a source that can not be read any more shows nothing of it at once', page, (rig) async {
      final reader = rig.read('v');
      await rig.wait();
      final states = <VisualState?>[];
      reader.addListener(() => states.add(reader.state));
      rig.remove('s');
      await rig.wait(0);
      expect(states, [isA<SourceGone>()]);
      expect(rig.report.loads, 1);
    });
  });

  group('says why there is no chart:', () {
    void says<T extends VisualState>(
      String name,
      List<BoxRecord> boxes, {
      String? text,
      void Function(ReportRig rig)? before,
    }) => reportTest(name, boxes, (rig) async {
      before?.call(rig);
      final reader = rig.read('v');
      await rig.wait();
      expect(reader.settled, isA<T>());
      expect(reader.settled!.text, text ?? isNotEmpty);
    });
    final chart = visual('v', sumJson());

    says<NoSource>('no source', [
      visual('v', {'v': 1}),
    ]);
    says<SourceGone>('no such box', [chart]);
    says<SourceGone>('a box of another type', [
      visual('s', {'v': 1}),
      chart,
    ]);
    says<SourceGone>('no such sheet', [
      sheet(regions),
      visual('v', sumJson(source: {...mainSheet, 'sheet': 'other'})),
    ]);
    says<SourceEncrypted>('an encrypted Sheet', [boxOf('s', 'noted.sheet', 'secret', isEncrypted: true), chart]);
    says<SourceUnreadable>('an unreadable Sheet', [boxOf('s', 'noted.sheet', 3), chart]);
    says<SourceNotAllowed>('Sheets not allowed on the page', [
      sheet(regions),
      chart,
    ], before: (rig) => rig.controller.fileDisallowedTypes = {'noted.sheet'});
    says<SourceOff>('Sheets switched off', [
      sheet(regions),
      chart,
    ], before: (rig) => rig.modules.setEnabled('noted.sheet', false));
    says<FieldMissing>('a column that is gone', [
      sheet([
        ['Area', 'Amount'],
        ['North', 1],
      ]),
      chart,
    ], text: 'The source has no column “Region” any more.');
    says<CannotDraw>('a chart from a newer version', [
      sheet(regions),
      visual('v', sumJson(chart: {'kind': 'radar'})),
    ], text: 'A newer version of Noted made this chart.');
    says<CannotDraw>('a chart without a field to group by', [
      sheet(regions),
      visual('v', sumJson(chart: {'dimension': null})),
    ]);
    says<CannotDraw>('a chart of a field it does not have', [
      sheet(regions),
      visual('v', sumJson(chart: {'dimension': 'zz'})),
    ]);
    for (final (amount, text) in [
      (-1, 'A value is below zero, so it has no slice. Pick another chart.'),
      (0, 'The values add up to zero.'),
    ]) {
      says<CannotDraw>('a pie of $amount', [
        sheet([
          _header,
          ['North', amount],
        ]),
        visual('v', sumJson(chart: {'kind': 'pie'})),
      ], text: text);
    }
    says<NothingMatches>('no rows', [
      sheet([_header]),
      chart,
    ]);
    says<TooLarge>(
      'a Sheet over a limit',
      [sheet(regions), chart],
      text: 'The source has more than 2 rows.',
      before: (rig) => rig.report.limits = const ReportLimits(rows: 2),
    );

    reportTest('too many rows of a Sheet, before a question is asked of them', [sheet(regions), chart], (rig) async {
      rig.report.limits = const ReportLimits(rows: 2);
      final reader = rig.read('v');
      await rig.wait();
      expect(reader.settled, isA<TooLarge>());
      expect(rig.report.queries, 0);
    });

    reportTest('each when it happens, and the chart when it is over', [sheet(regions), chart], (rig) async {
      final reader = rig.read('v');
      await rig.wait();
      rig.controller.fileDisallowedTypes = {'noted.sheet'};
      await rig.wait();
      expect(reader.settled, isA<SourceNotAllowed>());
      rig.controller.fileDisallowedTypes = {};
      await rig.wait();
      expect(rowsOf(reader.settled), _sums);
      rig.replace(boxOf('s', 'noted.sheet', 'secret', isEncrypted: true, rev: 'r2'));
      await rig.wait();
      expect(reader.settled, isA<SourceEncrypted>());
    });
  });

  for (final kind in ['matrix', 'histogram', 'combo']) {
    reportTest(
      'a $kind that is stored isn\'t worked out, and its rows stay',
      [
        sheet(regions),
        visual('v', sumJson(chart: {'kind': kind, 'x': 'a', 'series': 'r'}), text: shownRows),
      ],
      (rig) async {
        final reader = rig.watch('v');
        await rig.wait();
        final state = reader.settled!;
        expect(state, isA<CannotDraw>());
        expect(state.text, 'This kind of chart can\'t be drawn yet.');
        rig.editSheet([
          ...regions,
          ['East', 9],
        ]);
        await rig.wait();
        expect((rig.report.queries, rig.commits.length, rig.snapshot('v')), (0, 0, shownRows));
      },
    );
  }

  reportTest(
    'a histogram without bins gets round ones',
    [
      sheet([
        _header,
        for (var i = 0; i < 40; i++) ['x', i],
      ]),
      visual('v', sumJson(chart: {'kind': 'histogram', 'x': 'a'})),
    ],
    (rig) async {
      // As it will be once they are drawn.
      final reader = VisualReader(rig.report, isDrawn: (_) => true);
      addTearDown(reader.dispose);
      reader.show(rig.visualData('v'));
      await rig.wait();
      final rows = rowsOf(reader.state);
      expect(rows.length, greaterThan(2));
      expect(rows.fold<double>(0, (sum, row) => sum + (row.last! as double)), 40);
      expect(rig.visualData('v').chart.bins, isEmpty);
    },
  );

  group('of several columns with one name', () {
    // The second Amount.
    final data = sumJson()
      ..['fields'] = [
        {'id': 'r', 'name': 'Region', 'type': 'text'},
        {'id': 'a', 'name': 'Amount', 'nth': 1, 'of': 2, 'type': 'number'},
      ];
    const both = [
      ['Region', 'Amount', 'Amount'],
      ['North', 1, 10],
    ];
    void says(String name, List<List<Object?>> rows, {Map<String, Object?>? json}) =>
        reportTest(name, [sheet(json == null ? both : regions), visual('v', json ?? data)], (rig) async {
          final reader = rig.read('v');
          await rig.wait();
          expect(rowsOf(reader.state).first, ['North', json == null ? 10.0 : 4.0]);
          rig.editSheet(rows);
          await rig.wait();
          expect(reader.settled, isA<FieldMissing>().having((state) => state.hasSeveral, 'several', isTrue));
          expect(reader.settled!.text, 'The source has or had several columns “Amount”. Pick the column again.');
        });

    says('one that went never leaves its place to another', [
      ['Region', 'Amount'],
      ['North', 10],
    ]);
    says('nor does one that came', [
      ['Region', 'Amount', 'Amount', 'Amount'],
      ['North', 5, 1, 10],
    ]);
    says('nor when the name was the only one', [
      ['Region', 'Amount', 'Amount'],
      ['North', 5, 1],
    ], json: sumJson());
  });

  group('formulas', () {
    Object? invalid(VisualReader reader) => (reader.state! as VisualReady).invalid;

    reportTest(
      'their results are read, and an error is counted, not taken as 0',
      [
        sheet([
          _header,
          ['North', formula('=1+1')],
          ['South', formula('=1/0')],
        ]),
        visual('v', sumJson()),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(rowsOf(reader.state), [
          ['North', 2.0],
          ['South', null],
        ]);
        expect(invalid(reader), [(name: 'Amount', count: 1)]);
        expect((reader.state! as VisualReady).sourceNote, isNull);
      },
    );

    reportTest(
      'over the limit of a Sheet none has a value, and the user is told',
      [
        sheet([
          _header,
          ['North', formula('=1'), for (var i = 0; i < 100; i++) formula('=2')],
          for (var row = 0; row < 500; row++) [null, null, for (var i = 0; i < 100; i++) formula('=2')],
        ]),
        visual('v', sumJson()),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait(2000);
        expect(rowsOf(reader.state).first, ['North', null]);
        expect(invalid(reader), [(name: 'Amount', count: 1)]);
        expect(filterNotice(reader.state! as VisualReady), contains('too many calculations'));
      },
    );

    final today = [
      sheet([
        _header,
        ['North', formula('=DAY(TODAY())')],
      ]),
      visual('v', sumJson()),
    ];
    reportTest('TODAY is worked out again at the first change or read of another day', today, (rig) async {
      var now = DateTime(2024, 3, 5, 12);
      rig.report.clock = () => now;
      final reader = rig.read('v');
      await rig.wait();
      expect(rowsOf(reader.state).single.last, 5.0);

      now = DateTime(2024, 3, 5, 23, 59);
      rig.edit<VisualData>('v', (data) => VisualCommands.setTitle(data, 'a'));
      await rig.wait();
      expect(rig.report.loads, 1);

      now = DateTime(2024, 3, 6);
      rig.edit<VisualData>('v', (data) => VisualCommands.setTitle(data, 'b'));
      await rig.wait();
      expect(rowsOf(reader.state).single.last, 6.0);
      expect(rig.report.loads, 2);

      now = DateTime(2024, 3, 7);
      final other = rig.read('v');
      await rig.wait();
      expect(rowsOf(other.state).single.last, 7.0);
      expect(rowsOf(reader.state).single.last, 7.0);
      expect(rig.report.loads, 3);
    });

    reportTest('without it a Sheet is not read again on another day', [sheet(regions), visual('v', sumJson())], (
      rig,
    ) async {
      var now = DateTime(2024, 3, 5);
      rig.report.clock = () => now;
      rig.read('v');
      await rig.wait();
      now = DateTime(2024, 3, 6);
      rig.edit<VisualData>('v', (data) => VisualCommands.setTitle(data, 'a'));
      await rig.wait();
      expect(rig.report.loads, 1);
    });
  });

  for (final by in ['m', 'nobody', null]) {
    reportTest(
      'a table of rows that is stored with a sort by ${by ?? 'its groups'} shows them in the order of the source',
      [
        sheet(regions),
        visual(
          'v',
          sumJson(
            chart: {
              'kind': 'table',
              'columns': ['r', 'a'],
              'sort': {'by': ?by, 'direction': 'descending'},
            },
          ),
        ),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(rowsOf(reader.state), [
          ['North', 1.0],
          ['South', 2.0],
          ['North', 3.0],
        ]);
      },
    );
  }

  reportTest(
    'a table of rows sorted by a field that the source lost names it',
    [
      sheet([
        ['Region', 'Weight'],
        ['North', 1],
      ]),
      visual(
        'v',
        sumJson(
          chart: {
            'kind': 'table',
            'columns': ['r'],
            'sort': {'by': 'a', 'direction': 'ascending'},
          },
        ),
      ),
    ],
    (rig) async {
      final reader = rig.read('v');
      await rig.wait();
      expect(reader.state, isA<FieldMissing>());
      expect(reader.state!.text, contains('“Amount”'));
    },
  );

  group('a file', () {
    final file = fileJson(_csv), name = file['file']! as String;
    final bytes = bytesOf(_csv);

    reportTest(
      'in the folder is read once for two charts, by its hash',
      [
        visual('v', _fileChart(file)),
        visual('w', _fileChart({...file, 'name': 'copy.csv'})),
      ],
      (rig) async {
        rig.files.folder[name] = bytes;
        final readers = [rig.read('v'), rig.read('w')];
        await rig.wait();
        for (final reader in readers) {
          expect(rowsOf(reader.state), _sums);
        }
        expect((rig.report.loads, rig.files.reads), (1, 1));
        expect((readers.first.state! as VisualReady).sourceName, 'data.csv');
      },
    );

    group('with the same content as another', () {
      String nameOf(VisualState? state) => (state! as VisualReady).sourceName;
      BoxRecord month(String id, String name) => visual(id, _fileChart({...file, 'name': name}));
      final months = [month('v', 'January.csv'), month('w', 'February.csv')];

      reportTest('keeps its own name, in the saved text and an export too', months, (rig) async {
        rig.files.folder[name] = bytes;
        final readers = [rig.watch('v'), rig.watch('w')];
        await rig.wait();
        expect([for (final reader in readers) nameOf(reader.settled)], ['January.csv', 'February.csv']);
        for (final (id, name) in [('v', 'January.csv'), ('w', 'February.csv')]) {
          rig.edit<VisualData>(id, (data) => VisualCommands.setAggregation(data, 'm', Aggregation.max));
          await rig.wait();
          expect(rig.snapshot(id), contains('Source: $name\n'));
          final asked = resultFor(rig.visualData(id), rig.controller.boxes, rig.files);
          await rig.wait();
          expect(nameOf(await asked), name);
        }
        expect(rig.report.loads, 1);
      });

      reportTest('takes a new name without being read again', months, (rig) async {
        rig.files.folder[name] = bytes;
        final reader = rig.watch('v'), other = rig.watch('w');
        await rig.wait();
        rig.replace(month('w', 'March.csv'));
        await rig.wait();
        expect((nameOf(reader.settled), nameOf(other.settled)), ('January.csv', 'March.csv'));
        expect(rig.report.loads, 1);
      });

      reportTest(
        'says its own name when it is not found, as does a slicer and a pick',
        [
          for (final (id, name) in [('v', 'January.csv'), ('w', 'February.csv')])
            visual(id, _fileChart({...file, 'name': name, 'file': '../secret.csv'})),
          slicer('f', regionSlicer(values(['North']), source: {'kind': 'file', 'hash': file['hash']})),
        ],
        (rig) async {
          final reader = rig.read('v'), other = rig.read('w'), filter = rig.readSlicer('f');
          await rig.wait();
          expect(reader.settled!.text, 'File not found: January.csv');
          expect(other.settled!.text, 'File not found: February.csv');
          expect((filter.settled! as SlicerBlocked).why.text, 'File not found: January.csv');
          expect(rig.report.loads, 1);

          var told = 0;
          other
            ..addListener(() => told++)
            ..look();
          expect(told, 0);
          final asked = other.readFields(rig.visualData('w').source!, attachments: rig.files);
          await rig.wait();
          expect((await asked)!.problem!.text, 'File not found: February.csv');

          rig.replace(visual('w', _fileChart({...file, 'name': 'March.csv', 'file': '../secret.csv'})));
          other.show(rig.visualData('w'), attachments: rig.files);
          expect(other.settled!.text, 'File not found: March.csv');
          expect(rig.files.reads, 0);
        },
      );

      reportTest(
        'gives a slicer the name that the first chart with it has',
        [
          ...months,
          slicer('f', regionSlicer(values(['North']), source: {'kind': 'file', 'hash': file['hash']})),
        ],
        (rig) async {
          rig.files.folder[name] = bytes;
          rig.read('w');
          final reader = rig.readSlicer('f');
          await rig.wait();
          expect((reader.settled! as SlicerReady).sourceName, 'January.csv');
          rig.replace(month('v', 'March.csv'));
          reader.look();
          expect((reader.settled! as SlicerReady).sourceName, 'March.csv');
          expect(rig.report.loads, 1);
        },
      );
    });

    reportTest(
      'read another way is another source',
      [visual('v', _fileChart(file)), visual('w', _fileChart(file, header: false))],
      (rig) async {
        rig.files.folder[name] = bytes;
        final reader = rig.read('v'), other = rig.read('w');
        await rig.wait();
        expect(reader.state, isA<VisualReady>());
        expect(other.state, isA<FieldMissing>());
      },
    );

    reportTest(
      'of JSON is read as JSON',
      [
        visual(
          'v',
          _fileChart(
            fileJson('[{"Region":"North","Amount":4},{"Region":"South","Amount":2}]', isEmbedded: true),
            format: 'json',
          ),
        ),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(rowsOf(reader.state), _sums);
      },
    );

    reportTest('that is not there yet is syncing, and is read when it comes', [visual('v', _fileChart(file))], (
      rig,
    ) async {
      final reader = rig.read('v');
      await rig.wait();
      expect(reader.settled, isA<SourceSyncing>());
      rig.files.arrive(name, bytes.sublist(0, 5));
      await rig.wait();
      expect(reader.settled, isA<SourceSyncing>());
      rig.files.arrive(name, bytes);
      await rig.wait();
      expect(rowsOf(reader.settled), _sums);
      expect(rig.report.loads, 3);
    });

    reportTest('that comes while it is looked for is found', [visual('v', _fileChart(file))], (rig) async {
      rig.files.gate = Completer();
      final reader = rig.read('v');
      await rig.wait();
      rig.files.arrive(name, bytes);
      rig.files.gate!.complete();
      await rig.wait();
      expect(rowsOf(reader.state), _sums);
    });

    reportTest(
      'with another content is damaged, also once it is gone, until the right one comes',
      [visual('v', _fileChart(file))],
      (rig) async {
        rig.files.folder[name] = bytesOf(_csv.replaceAll('3', '4'));
        final reader = rig.read('v');
        await rig.wait();
        expect(reader.settled, isA<SourceDamaged>());
        rig.files.folder.remove(name);
        rig.files.stir();
        await rig.wait();
        expect(reader.settled, isA<SourceDamaged>());
        rig.files.arrive(name, bytes);
        await rig.wait();
        expect(rowsOf(reader.settled), _sums);
      },
    );

    reportTest(
      'embedded with another content is damaged',
      [
        visual('v', _fileChart({...fileJson(_csv, isEmbedded: true), 'hash': file['hash']! as String, 'data': 'QUFB'})),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(reader.settled, isA<SourceDamaged>());
      },
    );

    reportTest(
      'another box has is taken from there',
      [visual('v', _fileChart(file)), visual('w', _fileChart(fileJson(_csv, isEmbedded: true)))],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(reader.settled, isA<SourceSyncing>());
        rig.read('w');
        await rig.wait();
        expect(rowsOf(reader.settled), _sums);
      },
    );

    for (final (what, large) in [
      ('in the folder', {...file, 'size': 5 * ReportLimits.megabyte}),
      ('embedded', {'name': 'a', 'size': 1, 'hash': file['hash'], 'data': 'A' * (5 * ReportLimits.megabyte)}),
    ]) {
      reportTest('over the limit is not read, $what', [visual('v', _fileChart(large))], (rig) async {
        rig.report.limits = const ReportLimits(fileBytes: 2 * ReportLimits.megabyte);
        final reader = rig.read('v');
        await rig.wait();
        expect(reader.settled, isA<TooLarge>());
        expect(reader.settled!.text, 'The file is larger than 2 MB.');
        expect(rig.files.reads, 0);
      });
    }

    reportTest(
      'with a name this app does not write is never looked for',
      [
        visual('v', _fileChart({...file, 'file': '../secret.csv'})),
      ],
      (rig) async {
        rig.files.folder['../secret.csv'] = bytes;
        final reader = rig.read('v');
        await rig.wait();
        expect(reader.settled, isA<BadFile>());
        expect(rig.files.reads, 0);
      },
    );

    reportTest(
      'that is not JSON says so',
      [visual('v', _fileChart(fileJson('[1', isEmbedded: true), format: 'json'))],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(reader.settled, isA<BadFile>());
        expect(reader.settled!.text, isNotEmpty);
      },
    );
  });

  group('the columns of a source that is being picked', () {
    reportTest(
      'of whole numbers take a fraction later, in the chart and in a range',
      [
        sheet([
          _header,
          ['North', 1000],
        ]),
        visual('v', {'v': 1}),
        slicer('f', {'v': 1}),
      ],
      (rig) async {
        final reader = rig.read('v'), range = rig.readSlicer('f');
        final ref = SheetRef(box: 's', sheet: 'id-Main', header: true);
        final asked = reader.readFields(ref);
        await rig.wait();
        final fields = (await asked)!;
        rig
          ..edit<VisualData>(
            'v',
            (data) => VisualCommands.pickSource(data, fields.source, fields.columns, fields.types),
          )
          ..edit<SlicerData>(
            'f',
            (data) => SlicerCommands.pickRange(
              SlicerCommands.pickField(SlicerCommands.pickSource(data, ref), fields.columns[1], fields.types[1]),
              12.5,
              null,
            ),
          )
          ..editSheet([
            _header,
            ['North', 1000],
            ['North', 12.5],
          ]);
        reader.show(rig.visualData('v'));
        range.show(rig.slicerData('f'));
        await rig.wait();
        expect(rowsOf(reader.settled), [
          ['North', 1012.5],
        ]);
        expect((reader.settled! as VisualReady).invalid, isEmpty);
        expect((range.settled! as SlicerReady).min, 12.5);
      },
    );

    reportTest(
      'come with their types and the delimiter, and the pick reads nothing again',
      [
        visual('v', {'v': 1}),
      ],
      (rig) async {
        final reader = rig.read('v');
        final ref = FileRef(file: fileJson(_csv.replaceAll(',', ';'), isEmbedded: true), isCsv: true, header: true);
        final asked = reader.readFields(ref, attachments: rig.files);
        await rig.wait();
        final fields = (await asked)!;
        expect([for (final column in fields.columns) column.name], ['Region', 'Amount']);
        expect(fields.types, [FieldType.text, FieldType.number]);
        expect((fields.source as FileRef).delimiter, ';');
        expect(reader.state, isA<NoSource>());
        final data = VisualCommands.pickSource(rig.visualData('v'), fields.source, fields.columns, fields.types);
        reader.show(data, attachments: rig.files);
        await rig.wait();
        expect(rowsOf(reader.state), _sums);
        expect(rig.report.loads, 1);
      },
    );

    reportTest(
      'or why there are none; nothing for one that was replaced, or once the box is gone',
      [
        sheet(regions),
        visual('v', {'v': 1}),
      ],
      (rig) async {
        final reader = VisualReader(rig.report)..show(rig.visualData('v'), attachments: rig.files);
        final gone = reader.readFields(SheetRef(box: 'x', sheet: 'y'));
        await rig.wait();
        expect((await gone)!.problem, isA<SourceGone>());
        final first = reader.readFields(SheetRef(box: 's', sheet: 'id-Main'));
        final second = reader.readFields(SheetRef(box: 's', sheet: 'id-Main', header: true));
        await rig.wait();
        expect(await first, isNull);
        expect((await second)!.columns, hasLength(2));
        final third = reader.readFields(FileRef(file: fileJson(_csv), isCsv: true));
        reader.dispose();
        await rig.wait();
        expect(await third, isNull);
      },
    );
  });

  reportTest(
    'the columns of a source end with nothing when the box shows another one before they are read',
    [
      sheet(regions),
      visual('v', {'v': 1}),
      visual('w', sumJson()),
    ],
    (rig) async {
      rig.files.gate = Completer();
      final reader = rig.read('v');
      final asked = reader.readFields(FileRef(file: fileJson(_csv), isCsv: true));
      await rig.wait();
      reader.show(rig.visualData('w'), attachments: rig.files);
      await rig.wait();
      expect(await asked, isNull);
      expect(rowsOf(reader.settled), _sums);
      rig.files.gate!.complete();
      await rig.wait();
    },
  );

  group('the columns of a missing file that is chosen again', () {
    final missing = fileJson(_csv), name = missing['file']! as String;
    FileRef ref(Map<String, Object?> file) => FileRef(file: file, isCsv: true, delimiter: ',', header: true);
    final chosen = ref(fileJson(_csv, isEmbedded: true));
    final wrong = ref({...missing, 'data': 'QUFB'}..remove('file'));

    reportTest(
      'are read from where it is now, and the box never shows that it is calculating',
      [visual('v', _fileChart(missing))],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(reader.settled, isA<SourceSyncing>());
        final states = <Type>[];
        reader.addListener(() => states.add(reader.state.runtimeType));
        final asked = reader.readFields(chosen, attachments: rig.files);
        // The box looks again meanwhile, for its own place.
        reader.look();
        await rig.wait();
        expect((await asked)!.columns, hasLength(2));
        expect(rowsOf(reader.settled), _sums);
        expect(states, [VisualReady]);
      },
    );

    for (final again in [false, true]) {
      reportTest(
        'are read while it is ${again ? 'looked for again' : 'first looked for'}',
        [visual('v', _fileChart(missing))],
        (rig) async {
          final gate = Completer<void>();
          if (!again) rig.files.gate = gate;
          final reader = rig.read('v');
          await rig.wait();
          if (again) {
            rig.files
              ..gate = gate
              ..stir();
            await rig.wait();
          }
          final asked = reader.readFields(chosen, attachments: rig.files);
          // The old read ends first.
          gate.complete();
          await rig.wait();
          expect((await asked)!.columns, hasLength(2));
          expect(rowsOf(reader.settled), _sums);
        },
      );
    }

    reportTest(
      'end with why there are none, and the file is still found where the box has it',
      [visual('v', _fileChart(missing))],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        final asked = reader.readFields(wrong, attachments: rig.files);
        rig.files.arrive(name, bytesOf(_csv));
        await rig.wait();
        expect((await asked)!.problem, isA<SourceDamaged>());
        expect(rowsOf(reader.settled), _sums);
      },
    );

    reportTest(
      'are those of each box\'s own choice',
      [visual('v', _fileChart(missing)), visual('w', _fileChart(missing))],
      (rig) async {
        final reader = rig.read('v'), other = rig.read('w');
        await rig.wait();
        final failed = reader.readFields(wrong, attachments: rig.files);
        final found = other.readFields(chosen, attachments: rig.files);
        await rig.wait();
        expect((await failed)!.problem, isA<SourceDamaged>());
        expect((await found)!.columns, hasLength(2));
      },
    );

    reportTest('end with nothing once the box is gone', [visual('v', _fileChart(missing))], (rig) async {
      final reader = VisualReader(rig.report)..show(rig.visualData('v'), attachments: rig.files);
      await rig.wait();
      final asked = reader.readFields(chosen, attachments: rig.files);
      reader.dispose();
      await rig.wait();
      expect(await asked, isNull);
    });
  });

  group('a result for an export', () {
    reportTest(
      'is the final state, and leaves nothing running',
      [
        sheet(regions),
        visual('v', sumJson()),
        slicer('f', regionSlicer(values(['South']))),
      ],
      (rig) async {
        final asked = resultFor(rig.visualData('v'), rig.controller.boxes, rig.files);
        await rig.wait();
        expect(rowsOf(await asked).single, ['South', 2.0]);
        rig.editSheet([_header]);
        await rig.wait();
        expect(rig.report.loads, 1);
      },
    );

    reportTest(
      'without a page is one of a file, and never of a Sheet',
      [
        visual('v', _fileChart(fileJson(_csv, isEmbedded: true))),
        visual('w', sumJson()),
        visual('x', {'v': 1}),
      ],
      (rig) async {
        final states = [
          for (final id in ['v', 'w', 'x']) resultFor(rig.visualData(id), null, null),
        ];
        await rig.wait();
        expect(rowsOf(await states[0]), _sums);
        expect(await states[1], isA<SourceGone>());
        expect(await states[2], isA<NoSource>());
      },
    );
  });
}
