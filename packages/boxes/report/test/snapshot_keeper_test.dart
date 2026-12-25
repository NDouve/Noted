// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/source/snapshot_keeper.dart' show SnapshotRows, isSnapshotDue;
import 'package:noted_core/noted_core.dart';

import 'page_test_support.dart';

const _sealedSheet = 'secret';

/// The stored text without its rows.
const _noRows = 'Column chart';

void main() {
  group('opening a page', () {
    reportTest(
      'writes nothing, also when the rows are other ones by now',
      [sheet(regions), visual('v', sumJson(), text: shownRows), visual('w', sumJson(), text: '')],
      (rig) async {
        final reader = rig.watch('v');
        rig.watch('w');
        await rig.wait(1000);
        expect(reader.settled, isA<VisualReady>());
        expect(rig.commits, isEmpty);
        expect(rig.snapshot('v'), shownRows);
      },
    );

    void opens(String name, List<BoxRecord> boxes, {required String? text, void Function(ReportRig rig)? before}) =>
        reportTest(name, boxes, (rig) async {
          before?.call(rig);
          rig.watch('v');
          await rig.wait(1000);
          expect(rig.commits, text == null ? isEmpty : ['v']);
          expect(rig.snapshot('v'), text ?? shownRows);
          await rig.wait(1000);
          expect(rig.commits.length, lessThanOrEqualTo(1));
        });
    final stored = visual('v', sumJson(), text: shownRows);

    opens('takes the rows out when the Sheet is gone', [stored], text: _noRows);
    opens('takes them out when the Sheet is encrypted', [
      boxOf('s', 'noted.sheet', _sealedSheet, isEncrypted: true),
      stored,
    ], text: _noRows);
    opens(
      'takes them out when Sheets are not allowed',
      [sheet(regions), stored],
      text: _noRows,
      before: (rig) => rig.controller.fileDisallowedTypes = {'noted.sheet'},
    );
    opens('takes them out when the column is gone', [
      sheet([
        ['Area', 'Amount'],
        ['x', 1],
      ]),
      stored,
    ], text: _noRows);
    opens('takes them out when nothing matches', [
      sheet(regions),
      stored,
      slicer('f', regionSlicer({'mode': 'none'})),
    ], text: _noRows);
    opens(
      'takes them out when the source is too large',
      [sheet(regions), stored],
      text: _noRows,
      before: (rig) => rig.report.limits = const ReportLimits(rows: 1),
    );
    opens(
      'leaves them when Sheets are switched off on this device',
      [sheet(regions), stored],
      text: null,
      before: (rig) => rig.controller.disallowedTypes = {'noted.sheet'},
    );
    opens('leaves them when this version can not read the Sheet', [boxOf('s', 'noted.sheet', 3), stored], text: null);
    opens('leaves them when a newer version made the chart', [
      sheet(regions),
      visual('v', sumJson(chart: {'kind': 'radar'}), text: shownRows),
    ], text: null);
    opens('leaves them while the file is syncing', [
      visual('v', sumJson(source: {'kind': 'file', 'format': 'csv', 'file': fileJson('x')}), text: shownRows),
    ], text: null);

    reportTest(
      'takes the name of an encrypted Sheet out, also without rows',
      [
        boxOf('s', 'noted.sheet', _sealedSheet, isEncrypted: true),
        visual('v', sumJson(), text: 'Column chart\nSource: Salaries'),
      ],
      (rig) async {
        rig.watch('v');
        await rig.wait();
        expect(rig.snapshot('v'), _noRows);
        expect(rig.commits, ['v']);
      },
    );
  });

  reportTest('a page that can not be written is left alone', [visual('v', sumJson(), text: shownRows)], (rig) async {
    rig.watch('v');
    await rig.wait();
    expect(rig.commits, isEmpty);
  }, isReadOnly: true);

  reportTest('a sealed box keeps what it has', [visual('v', sumJson(), text: shownRows)], (rig) async {
    rig.watch('v', isSealed: true);
    await rig.wait();
    expect(rig.commits, isEmpty);
  });

  reportTest(
    'after an edit of the user it follows, once, without an undo step',
    [
      sheet(regions),
      visual('v', sumJson()),
      visual('w', sumJson(chart: {'kind': 'pie'})),
    ],
    (rig) async {
      rig
        ..watch('v')
        ..watch('w');
      await rig.wait();
      rig.editSheet([
        ['Region', 'Amount'],
        ['North', 7],
      ]);
      await rig.wait(1000);
      expect(rig.commits.toSet(), {'v', 'w'});
      expect(rig.commits, hasLength(2));
      // The title of a Sheet box is its text.
      expect(rig.snapshot('v'), 'Column chart\nSource: Box · Region Amount North 7\n\nRegion\tSum of Amount\nNorth\t7');
      expect(rig.controller.canUndo, isTrue);
      rig.controller.undo();
      expect(rig.controller.canUndo, isFalse);
    },
  );

  reportTest('a change of another device writes nothing', [sheet(regions), visual('v', sumJson())], (rig) async {
    rig.watch('v');
    await rig.wait();
    rig.replace(
      sheet([
        ['Region', 'Amount'],
        ['North', 7],
      ], rev: 'r2'),
    );
    await rig.wait(1000);
    expect(rig.commits, isEmpty);
  });

  reportTest('one undo step takes a change back, with its snapshot', [sheet(regions), visual('v', sumJson())], (
    rig,
  ) async {
    rig.watch('v');
    await rig.wait();
    final before = rig.visualData('v');
    rig.edit<VisualData>('v', (data) => VisualCommands.setKind(data, ChartKind.pie));
    await rig.wait();
    expect(rig.snapshot('v'), startsWith('Pie chart'));
    rig.controller.undo();
    await rig.wait();
    expect(rig.visualData('v'), before);
    expect(rig.snapshot('v'), startsWith('Column chart'));
    expect(rig.controller.canUndo, isFalse);
    rig.controller.redo();
    await rig.wait();
    expect(rig.visualData('v').chart.kind, ChartKind.pie);
  });

  reportTest(
    'a new title keeps the rows while Sheets are switched off on this device',
    [sheet(regions), visual('v', sumJson())],
    (rig) async {
      rig.watch('v');
      await rig.wait();
      rig.controller.disallowedTypes = {'noted.sheet'};
      await rig.wait();
      rig.edit<VisualData>('v', (data) => VisualCommands.setTitle(data, 'New'));
      await rig.wait();
      expect(rig.snapshot('v'), 'New\nColumn chart\nSource: Box · cells\n\nRegion\tSum of Amount\nNorth\t4\nSouth\t2');
    },
  );

  reportTest(
    'the snapshot of another chart is no edit',
    [sheet(regions), visual('v', sumJson()), visual('w', sumJson())],
    (rig) async {
      final readers = {'v': rig.read('v'), 'w': rig.read('w')};
      bool settle(String id) => SnapshotKeeper(rig.report, id).settleVisual(
        rig.visualData(id),
        readers[id]!.settled,
        stored: rig.snapshot(id),
        isReadOnly: false,
        isSealed: false,
        commit: (data) => rig.controller.commit(id, data),
      );
      await rig.wait();
      rig.editSheet(regions.sublist(0, 2));
      await rig.wait();
      expect((settle('w'), settle('v')), (true, true));
      // Another device sees other rows.
      rig.replace(visual('w', sumJson(), text: shownRows));
      await rig.wait();
      expect((settle('w'), settle('v')), (false, false));
      expect(rig.snapshot('w'), shownRows);
    },
  );

  test('when a snapshot is due', () {
    bool due(
      SnapshotRows rows, {
      String next = 'a',
      String stored = 'b\n\nrow',
      bool isEdited = false,
      bool isEncrypted = false,
    }) => isSnapshotDue(next: next, stored: stored, rows: rows, isEdited: isEdited, isEncrypted: isEncrypted);
    expect(due(SnapshotRows.shown), isFalse);
    expect(due(SnapshotRows.shown, isEdited: true), isTrue);
    expect(due(SnapshotRows.shown, isEdited: true, stored: 'a'), isFalse);
    expect(due(SnapshotRows.keep, isEdited: true), isFalse);
    expect(due(SnapshotRows.none), isTrue);
    expect(due(SnapshotRows.none, stored: 'b'), isFalse);
    expect(due(SnapshotRows.none, stored: 'b\nSource: x'), isFalse);
    expect(due(SnapshotRows.none, stored: 'b\nSource: x', isEncrypted: true), isTrue);
  });

  testWidgets('two devices with other results send each other the page until nobody writes', (tester) async {
    final boxes = [
      sheet([
        ['Region', 'Amount'],
        ['North', formula('=DAY(TODAY())')],
      ]),
      visual('v', sumJson()),
      visual('w', sumJson(chart: {'kind': 'bar'})),
    ];
    final a = ReportRig(tester, boxes), b = ReportRig(tester, boxes);
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    a.report.clock = () => DateTime(2024, 3, 5);
    b.report.clock = () => DateTime(2024, 3, 6);
    for (final rig in [a, b]) {
      rig
        ..watch('v')
        ..watch('w');
    }
    await a.wait();
    a.edit<VisualData>('v', (data) => VisualCommands.setTitle(data, 'A'));
    b.edit<VisualData>('w', (data) => VisualCommands.setTitle(data, 'B'));
    await a.wait();
    final first = a.commits.length + b.commits.length;
    expect(first, greaterThan(0));
    for (var i = 0; i < 10; i++) {
      b.takeIn(a.controller.page);
      await a.wait();
      a.takeIn(b.controller.page);
      await a.wait();
    }
    expect(a.commits.length + b.commits.length, first);
    expect(a.snapshot('v'), b.snapshot('v'));
  });

  group('the pick of a Slicer', () {
    Future<List<SlicerData>> settle(ReportRig rig, {bool isSealed = false}) async {
      final reader = rig.readSlicer('f'), written = <SlicerData>[];
      await rig.wait();
      final keeper = SnapshotKeeper(rig.report, 'f');
      for (var i = 0; i < 3; i++) {
        keeper.settleSlicer(
          rig.slicerData('f'),
          reader.settled,
          isReadOnly: rig.controller.readOnly,
          isSealed: isSealed,
          commit: (data) {
            written.add(data);
            rig.controller.commit('f', data);
          },
        );
        await rig.wait();
      }
      return written;
    }

    final locked = [
      boxOf('s', 'noted.sheet', _sealedSheet, isEncrypted: true),
      slicer('f', regionSlicer(values(['North'])), text: 'Slicer\nRegion: North'),
    ];
    reportTest('is cleared once when its Sheet is encrypted', locked, (rig) async {
      final written = await settle(rig);
      expect(written.single.json['pick'], {'mode': 'all'});
      expect(rig.snapshot('f'), 'Slicer\nRegion: all');
    });
    reportTest('not in a sealed box', locked, (rig) async => expect(await settle(rig, isSealed: true), isEmpty));
    reportTest(
      'not on a page that can not be written',
      locked,
      (rig) async => expect(await settle(rig), isEmpty),
      isReadOnly: true,
    );
    reportTest('not for any other reason', [
      slicer('f', regionSlicer(values(['North']))),
    ], (rig) async => expect(await settle(rig), isEmpty));
  });
}
