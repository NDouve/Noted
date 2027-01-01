// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/source/page_source.dart' show PageSource;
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

    // Once, over a text that says it isn't worked out.
    const pending = 'Column chart\nValues not worked out yet';
    final unsettled = visual('v', sumJson(), text: pending);
    opens(
      'puts the rows where a merge left none',
      [sheet(regions), unsettled],
      text: 'Column chart\nSource: Main\n\nRegion\tSum of Amount\nNorth\t4\nSouth\t2',
    );
    opens('takes the line out when the Sheet is gone', [unsettled], text: _noRows);
    reportTest('leaves it to a device that can write', [sheet(regions), unsettled], isReadOnly: true, (rig) async {
      rig.watch('v');
      await rig.wait(1000);
      expect(rig.commits, isEmpty);
      expect(rig.snapshot('v'), pending);
    });
    reportTest('leaves it while the module is off', [sheet(regions), unsettled], (rig) async {
      rig.modules.setEnabled('noted.sheet', false);
      rig.watch('v');
      await rig.wait(1000);
      expect(rig.commits, isEmpty);
      expect(rig.snapshot('v'), pending);
    });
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
    // Also of a kind that this version doesn't draw: its rows only stay while the
    // source can be read.
    for (final (kind, name) in [('matrix', 'Matrix'), ('histogram', 'Histogram'), ('combo', 'Combo chart')]) {
      final undrawn = visual('v', sumJson(chart: {'kind': kind, 'x': 'a', 'series': 'r'}), text: shownRows);
      opens('leaves those of a $kind', [sheet(regions), undrawn], text: null);
      opens('takes those of a $kind out when the Sheet is gone', [undrawn], text: name);
      opens('takes those of a $kind out when the Sheet is encrypted', [
        boxOf('s', 'noted.sheet', _sealedSheet, isEncrypted: true),
        undrawn,
      ], text: name);
      opens(
        'takes those of a $kind out when Sheets are not allowed',
        [sheet(regions), undrawn],
        text: name,
        before: (rig) => rig.controller.fileDisallowedTypes = {'noted.sheet'},
      );
      opens(
        'takes those of a $kind out when the source is too large',
        [sheet(regions), undrawn],
        text: name,
        before: (rig) => rig.report.limits = const ReportLimits(rows: 1),
      );
      opens(
        'leaves those of a $kind when Sheets are switched off on this device',
        [sheet(regions), undrawn],
        text: null,
        before: (rig) => rig.controller.disallowedTypes = {'noted.sheet'},
      );
      reportTest('takes those of a $kind out when its Sheet gets encrypted', [sheet(regions), undrawn], (rig) async {
        final reader = rig.watch('v');
        await rig.wait();
        expect(reader.settled, isA<CannotDraw>());
        expect(rig.snapshot('v'), shownRows);
        rig.replace(boxOf('s', 'noted.sheet', _sealedSheet, isEncrypted: true, rev: 'r2'));
        await rig.wait();
        expect(rig.snapshot('v'), name);
      });
    }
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
      expect(rig.snapshot('v'), 'Column chart\nSource: Main\n\nRegion\tSum of Amount\nNorth\t7');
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
      expect(rig.snapshot('v'), 'New\nColumn chart\nSource: Main\n\nRegion\tSum of Amount\nNorth\t4\nSouth\t2');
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
      // Another device sees other rows, and its Sheet comes in the same turn.
      rig
        ..replace(visual('w', sumJson(), text: shownRows))
        ..replace(sheet(regions, rev: 'r2'));
      await rig.wait();
      expect((settle('w'), settle('v')), (false, false));
      expect(rig.snapshot('w'), shownRows);
    },
  );

  group('a snapshot is written for a change here of what the chart shows only:', () {
    final other = {...mainSheet, 'box': 'other'};
    final page = [
      sheet(regions),
      visual('v', sumJson(), text: shownRows),
      sheet(regions, id: 'other'),
      slicer('f', regionSlicer({'mode': 'all'})),
      slicer('g', regionSlicer({'mode': 'all'}, source: other)),
    ];
    const north = [
      ['Region', 'Amount'],
      ['North', 7],
    ];

    reportTest('not another box, before the chart is there', page, (rig) async {
      rig.watch('v');
      rig.editSheet(north, id: 'other');
      await rig.wait();
      expect(rig.commits, isEmpty);
    });

    reportTest('not a change of another device after an edit of something else', page, (rig) async {
      rig.watch('v');
      await rig.wait();
      rig.editSheet(north, id: 'other');
      await rig.wait(0);
      rig.replace(sheet(north, rev: 'r2'));
      await rig.wait();
      expect(rig.commits, isEmpty);
      expect(rig.snapshot('v'), shownRows);
    });

    reportTest('not a change of another device after an edit of the chart', page, (rig) async {
      rig.watch('v');
      await rig.wait();
      rig.edit<VisualData>('v', (data) => VisualCommands.setKind(data, ChartKind.bar));
      await rig.wait();
      expect(rig.commits, ['v']);
      rig.replace(sheet(north, rev: 'r2'));
      await rig.wait();
      expect(rig.commits, ['v']);
    });

    reportTest('a Slicer with its source, not another one', page, (rig) async {
      rig.watch('v');
      await rig.wait();
      rig.edit<SlicerData>('g', SlicerCommands.pickNone);
      await rig.wait();
      expect(rig.commits, isEmpty);
      rig.edit<SlicerData>('f', (data) => SlicerCommands.pickValues(data, ['South']));
      await rig.wait();
      expect(rig.commits, ['v']);
      expect(rig.snapshot('v'), endsWith('\nSouth\t2'));
    });

    reportTest(
      'its Sheet, also when the chart is built later than another one',
      [...page, visual('w', sumJson(source: other), text: shownRows), sheet(regions, id: 'unused')],
      (rig) async {
        expect(rig.sheets.decodes, 2, reason: 'each Sheet of a chart once');
        rig.watch('v');
        await rig.wait();
        rig
          ..editSheet(north, id: 'other')
          ..editSheet(north, id: 'unused');
        await rig.wait();
        expect((rig.report.loads, rig.commits.length), (1, 0));
        rig.watch('w');
        await rig.wait();
        expect(rig.commits, ['w']);
        expect(rig.snapshot('w'), endsWith('\nNorth\t7'));

        final decodes = rig.sheets.decodes;
        rig.replace(sheet(regions, id: 'other', rev: 'r2'));
        await rig.wait();
        expect(rig.sheets.decodes - decodes, 1);
      },
    );

    reportTest(
      'and a page without a chart costs nothing',
      [
        sheet(regions),
        slicer('f', regionSlicer({'mode': 'all'})),
      ],
      (rig) async {
        rig.replace(sheet(north, rev: 'r2'));
        await rig.wait();
        expect((rig.sheets.decodes, rig.report.loads), (0, 0));
      },
    );

    reportTest('its Sheet, before the chart is there and while it is not on the screen', page, (rig) async {
      bool settle(VisualReader reader) => SnapshotKeeper(rig.report, 'v').settleVisual(
        rig.visualData('v'),
        reader.settled,
        stored: rig.snapshot('v'),
        isReadOnly: false,
        isSealed: false,
        commit: (data) => rig.controller.commit('v', data),
      );
      Future<bool> visit({List<List<Object?>>? edit}) async {
        final reader = VisualReader(rig.report)..show(rig.visualData('v'), attachments: rig.files);
        if (edit != null) rig.editSheet(edit);
        await rig.wait();
        final isWritten = settle(reader);
        reader.dispose();
        return isWritten;
      }

      expect(await visit(edit: north), isTrue);
      rig.editSheet(regions);
      await rig.wait();
      expect(await visit(), isTrue);
      expect(await visit(), isFalse);
      // Something else here, then the Sheet from another device.
      rig.editSheet(north, id: 'other');
      await rig.wait();
      rig.replace(sheet(north, rev: 'r2'));
      await rig.wait();
      expect(await visit(), isFalse);
    });
  });

  reportTest(
    'a fault of Noted itself says so, and leaves the rows',
    [sheet(regions), visual('v', sumJson(), text: shownRows)],
    (rig) async {
      final reader = _FailingReader(rig.report)..show(rig.visualData('v'), attachments: rig.files);
      addTearDown(reader.dispose);
      await rig.wait();
      expect(reader.settled, isA<ReadingFailed>());
      expect(reader.settled!.text, 'Something went wrong, so there is nothing to show here.');
      rig.edit<VisualData>('v', (data) => VisualCommands.setBucket(data, DateBucket.week));
      final isWritten = SnapshotKeeper(rig.report, 'v').settleVisual(
        rig.visualData('v'),
        reader.settled,
        stored: shownRows,
        isReadOnly: false,
        isSealed: false,
        commit: (_) => fail('written'),
      );
      expect(isWritten, isFalse);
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
    a.edit<VisualData>('v', (data) => VisualCommands.setKind(data, ChartKind.line));
    b.edit<VisualData>('w', (data) => VisualCommands.setKind(data, ChartKind.line));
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
      slicer('f', regionSlicer(values(['North'])), text: 'Chart filter\nRegion: North'),
    ];
    reportTest('is cleared once when its Sheet is encrypted', locked, (rig) async {
      final written = await settle(rig);
      expect(written.single.json['pick'], {'mode': 'all'});
      expect(rig.snapshot('f'), 'Chart filter\nRegion: all');
    });
    reportTest('not in a sealed box', locked, (rig) async => expect(await settle(rig, isSealed: true), isEmpty));
    reportTest(
      'not on a page that can not be written',
      locked,
      (rig) async => expect(await settle(rig), isEmpty),
      isReadOnly: true,
    );
    final file = fileJson('Region,Amount\nNorth,1\n', isEmbedded: true);
    final ofFile = slicer(
      'f',
      regionSlicer(values(['North']), source: {'kind': 'file', 'hash': file['hash']}),
      text: 'Chart filter\nRegion: North',
    );
    final owner = visual('v', sumJson(source: {'kind': 'file', 'format': 'csv', 'header': true, 'file': file}));
    final sealedVisual = boxOf('w', 'noted.visual', _sealedSheet, isEncrypted: true);
    reportTest('is cleared when only an encrypted Visual can have its file', [sealedVisual, ofFile], (rig) async {
      final written = await settle(rig);
      expect(written.single.json['pick'], {'mode': 'all'});
      expect(rig.snapshot('f'), 'Chart filter\nRegion: all');
    });
    reportTest('not while another Visual has the file', [
      sealedVisual,
      owner,
      ofFile,
    ], (rig) async => expect(await settle(rig), isEmpty));
    // Beside an encrypted one, a Visual that may be the one with the file.
    void stays(String name, BoxRecord other, {void Function(ReportRig rig)? before}) =>
        reportTest('not while $name may have the file', [sealedVisual, other, ofFile], (rig) async {
          before?.call(rig);
          expect(await settle(rig), isEmpty);
          expect(rig.snapshot('f'), 'Chart filter\nRegion: North');
          final reader = rig.readSlicer('f');
          await rig.wait();
          expect((reader.settled! as SlicerBlocked).why, isA<SourceGone>());
        });
    stays('one that is off here', owner, before: (rig) => rig.controller.disallowedTypes = {'noted.visual'});
    stays('one the page doesn\'t allow', owner, before: (rig) => rig.controller.fileDisallowedTypes = {'noted.visual'});
    stays('one that can\'t be read', boxOf('v', 'noted.visual', 3));
    stays(
      'one with a file from a newer version',
      visual('v', sumJson(source: {'kind': 'file', 'format': 'parquet', 'file': file})),
    );
    stays(
      'the other version of one',
      visual('v', sumJson()).withConflicts([BoxConflict.other(node: owner.toRaw(), at: 5)]),
    );
    reportTest('is cleared beside a Visual with another source', [
      sealedVisual,
      visual('v', sumJson()),
      ofFile,
    ], (rig) async => expect(await settle(rig), hasLength(1)));
    reportTest('not when its file is gone and no Visual is encrypted', [
      visual('v', sumJson()),
      ofFile,
    ], (rig) async => expect(await settle(rig), isEmpty));
    reportTest('not for any other reason', [
      slicer('f', regionSlicer(values(['North']))),
    ], (rig) async => expect(await settle(rig), isEmpty));
  });
}

/// A reader whose calculation throws.
final class _FailingReader extends SourceReader<VisualData, VisualState> {
  _FailingReader(super.report);

  @override
  VisualState? blockedBy(VisualData data) => null;
  @override
  ReportSource? targetOf(VisualData data) => data.source;
  @override
  VisualState get missing => const NoSource();
  @override
  Object questionOf(VisualData data) => 0;
  @override
  Future<VisualState?> answer(
    VisualData data,
    Object question,
    PageSource source,
    SourceTable table,
    RunToken run,
  ) async => throw StateError('a fault');
  @override
  VisualState? renamed(VisualState state, VisualData data) => null;
  @override
  VisualState blocked(VisualState why) => why;
}
