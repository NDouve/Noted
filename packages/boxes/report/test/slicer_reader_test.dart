// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_core/noted_core.dart' show BoxRecord;

import 'page_test_support.dart';

const _rows = [
  ['Region', 'Amount'],
  ['North', 1],
  ['South', 2],
  [null, 4],
  ['East', 8],
];

void main() {
  /// The sum over every region that is shown, and the names in the notice.
  double sum(VisualReader reader) =>
      rowsOf(reader.state).fold<double>(0, (sum, row) => sum + ((row.last as double?) ?? 0));

  VisualFilters filters(VisualReader reader) => (reader.state! as VisualReady).filters;

  group('a chart is filtered', () {
    reportTest(
      'by every Slicer with its source, and its pick only',
      [
        sheet(_rows),
        visual('v', sumJson()),
        slicer('f', regionSlicer(values(['North', 'South', null]), title: 'Where')),
        slicer('g', regionSlicer({'mode': 'range', 'min': 2}, field: 'Amount', type: 'number', title: 'How much')),
        slicer('h', regionSlicer({'mode': 'all'}, title: 'All')),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(sum(reader), 6.0);
        expect(filters(reader).active, [(id: 'f', name: 'Where'), (id: 'g', name: 'How much')]);
        expect(filterNotice(reader.state! as VisualReady), 'Filtered by “Where”, “How much”.');

        rig.edit<SlicerData>('f', SlicerCommands.pickNone);
        await rig.wait();
        expect(reader.state, isA<NothingMatches>());
        expect((reader.state! as NothingMatches).filters.active, hasLength(2));

        rig.edit<SlicerData>('f', SlicerCommands.pickAll);
        await rig.wait();
        expect(sum(reader), 14.0);
        rig.remove('g');
        await rig.wait();
        expect(sum(reader), 15.0);
        expect(filterNotice(reader.state! as VisualReady), isNull);
      },
    );

    reportTest(
      'not by one on another source, and asks nothing again for its pick',
      [
        sheet(_rows),
        sheet(_rows, id: 'other'),
        visual('v', sumJson()),
        slicer('f', regionSlicer(values(['North']), source: {...mainSheet, 'box': 'other'})),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(sum(reader), 15.0);
        rig.edit<SlicerData>('f', SlicerCommands.pickNone);
        await rig.wait();
        expect(sum(reader), 15.0);
        expect(filters(reader), const VisualFilters());
        expect(rig.report.queries, 1);
      },
    );

    reportTest(
      'not by one whose column it does not have, and says so',
      [
        sheet(_rows),
        visual('v', sumJson()),
        slicer('f', regionSlicer(values(['x']), field: 'Area', title: 'Where')),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(sum(reader), 15.0);
        expect(filters(reader).skipped, [(id: 'f', name: 'Where')]);
        expect(
          filterNotice(reader.state! as VisualReady),
          'Not filtered by “Where”: its column can\'t be found in the source.',
        );
      },
    );

    reportTest(
      'not by one that can not be read, and says so; one that is not allowed is not there',
      [
        sheet(_rows),
        visual('v', sumJson()),
        boxOf('a', 'noted.slicer', 'secret', isEncrypted: true),
        // Not a Slicer, so not named.
        boxOf('x', 'noted.sheet', 'secret', isEncrypted: true),
        boxOf('b', 'noted.slicer', 3),
        slicer('c', regionSlicer({'mode': 'like'}, title: 'New')),
        slicer('d', regionSlicer({'mode': 'range', 'min': 'x'}, title: 'Odd')),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(sum(reader), 15.0);
        expect([for (final slicer in filters(reader).unreadable) slicer.id], ['a', 'b', 'c', 'd']);
        expect(filterNotice(reader.state! as VisualReady), allOf(contains('Encrypted box'), contains('“New”')));
        expect(filterNotice(reader.state! as VisualReady), isNot(contains('secret')));
        rig.controller.fileDisallowedTypes = {'noted.slicer'};
        await rig.wait();
        // What an encrypted box is comes before what the page allows.
        expect(filters(reader), const VisualFilters(unreadable: [(id: 'a', name: 'Encrypted box')]));
      },
    );

    reportTest(
      'by a Slicer that is switched off: no, and says so',
      [
        sheet(_rows),
        visual('v', sumJson()),
        slicer('f', regionSlicer(values(['North']))),
      ],
      (rig) async {
        final reader = rig.read('v');
        await rig.wait();
        expect(sum(reader), 1.0);
        rig.controller.disallowedTypes = {'noted.slicer'};
        await rig.wait();
        expect(sum(reader), 15.0);
        expect(filters(reader).unreadable.single.id, 'f');
      },
    );
  });

  test('without a filter there is no notice', () async {
    expect(const VisualFilters(), const VisualFilters());
    expect(const VisualFilters(active: [(id: 'a', name: 'x')]), isNot(const VisualFilters()));
  });

  group('a Slicer', () {
    reportTest(
      'whose column got a double works again when its column is picked again',
      [
        sheet(_rows),
        slicer('f', regionSlicer({'mode': 'all'})),
      ],
      (rig) async {
        final reader = rig.readSlicer('f');
        await rig.wait();
        rig.editSheet([
          ['Region', 'Amount', 'Region'],
          ['North', 1, 'x'],
        ]);
        await rig.wait();
        expect((reader.settled! as SlicerBlocked).why, isA<FieldMissing>());
        rig.edit<SlicerData>(
          'f',
          (data) => SlicerCommands.pickField(data, const TableColumn('Region', 0, 2), FieldType.text),
        );
        reader.show(rig.slicerData('f'), attachments: rig.files);
        await rig.wait();
        expect((reader.settled! as SlicerReady).choices, [(value: 'North', rows: 1)]);
      },
    );

    reportTest(
      'offers every value of the whole source in order, no value last',
      [
        sheet([..._rows, _rows[1]]),
        slicer('f', regionSlicer(values(['North']))),
      ],
      (rig) async {
        final reader = rig.readSlicer('f');
        await rig.wait();
        final ready = reader.settled! as SlicerReady;
        expect(ready.choices, [
          (value: 'East', rows: 1),
          (value: 'North', rows: 2),
          (value: 'South', rows: 1),
          (value: null, rows: 1),
        ]);
        expect((ready.min, ready.max), ('East', 'South'));
        rig.edit<SlicerData>('f', SlicerCommands.pickNone);
        reader.show(rig.slicerData('f'), attachments: rig.files);
        expect((reader.settled! as SlicerReady).data.isFiltering, isTrue);
        await rig.wait();
        expect(rig.report.queries, 1);
      },
    );

    reportTest(
      'offers no list for too many values, only the ends',
      [
        sheet(_rows),
        slicer('f', regionSlicer({'mode': 'all'}, field: 'Amount', type: 'number')),
      ],
      (rig) async {
        rig.report.limits = const ReportLimits(groups: 2);
        final reader = rig.readSlicer('f');
        await rig.wait();
        final ready = reader.settled! as SlicerReady;
        expect((ready.choices, ready.min, ready.max), (null, 1.0, 8.0));
      },
    );

    void blocked<T extends VisualState>(String name, List<BoxRecord> boxes) => reportTest(name, boxes, (rig) async {
      final reader = rig.readSlicer('f');
      await rig.wait();
      expect(reader.settled, isA<SlicerBlocked>().having((state) => state.why, 'why', isA<T>()));
    });

    blocked<NoSource>('without a source', [
      slicer('f', {'v': 1}),
    ]);
    blocked<SourceGone>('whose Sheet is gone', [
      slicer('f', regionSlicer({'mode': 'all'})),
    ]);
    blocked<FieldMissing>('whose column is gone', [
      sheet(_rows),
      slicer('f', regionSlicer({'mode': 'all'}, field: 'Area')),
    ]);
    blocked<CannotDraw>('without a field', [
      sheet(_rows),
      slicer('f', {'v': 1, 'source': mainSheet}),
    ]);
    blocked<CannotDraw>('from a newer version', [
      sheet(_rows),
      slicer('f', regionSlicer({'mode': 'like'})),
    ]);
    blocked<SourceGone>('of a file that no Visual has', [
      slicer('f', regionSlicer({'mode': 'all'}, source: {'kind': 'file', 'hash': 'h'})),
    ]);

    reportTest(
      'whose column got a double is told so, and filters nothing',
      [
        sheet([
          ['Region', 'Region', 'Amount'],
          ['a', 'North', 1],
        ]),
        visual('v', sumJson(chart: {'dimension': null, 'kind': 'kpi'})),
        slicer('f', regionSlicer(values(['North']))),
      ],
      (rig) async {
        final reader = rig.readSlicer('f'), chart = rig.read('v');
        await rig.wait();
        expect((reader.settled! as SlicerBlocked).why.text, contains('several columns “Region”'));
        expect(filters(chart).skipped, hasLength(1));
      },
    );

    final file = fileJson('Region,Amount\nNorth,1\nSouth,2\n', isEmbedded: true);
    reportTest(
      'of a file reads it through the Visual that has it, and filters that',
      [
        visual('v', sumJson(source: {'kind': 'file', 'format': 'csv', 'delimiter': ',', 'header': true, 'file': file})),
        slicer('f', regionSlicer(values(['South']), source: {'kind': 'file', 'hash': file['hash']})),
      ],
      (rig) async {
        final reader = rig.readSlicer('f'), chart = rig.read('v');
        await rig.wait();
        expect((reader.settled! as SlicerReady).choices, hasLength(2));
        expect(rowsOf(chart.settled).single, ['South', 2.0]);
        expect(rig.report.loads, 1);
      },
    );
  });
}
