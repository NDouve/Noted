// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// "As a sheet" in the import: when it is offered, the delimiter question, the
// box it makes and what its grid shows, and the report dialog.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/convert.dart';
import 'package:noted/src/import/csv_delimiter.dart';
import 'package:noted/src/import/import_dialog.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/sheet_box_import.dart';
import 'package:noted/src/import/sheet_report_dialog.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' hide foldText;

import 'support/sheet_import.dart';
import 'support/shell_world.dart';

Future<R> _inline<R>(R Function() work) async => work();

void main() {
  group('choices', () {
    const caps = ImportCapabilities(sheetImages: true);
    List<ImportChoice> choices(ImportFormat format, {bool flowHeader = false}) => [
      for (final o in importOptions(format, caps, sheetBox: true, flowHeader: flowHeader)) o.choice,
    ];

    test('As a sheet comes after As a table, which stays the default', () {
      expect(choices(ImportFormat.sheet), [
        ImportChoice.asTable, ImportChoice.asSheet, ImportChoice.asImage, ImportChoice.asFile, //
      ]);
      expect(choices(ImportFormat.csv, flowHeader: true), [
        ImportChoice.asTable, ImportChoice.asSheet, ImportChoice.asFlow, ImportChoice.asImage, ImportChoice.asFile, //
      ]);
      for (final format in ImportFormat.values) {
        if (format == ImportFormat.sheet || format == ImportFormat.csv) continue;
        expect(choices(format), isNot(contains(ImportChoice.asSheet)), reason: format.name);
      }
      expect(ImportFormat.of('a.TSV'), ImportFormat.csv);
    });

    test('off with its reason when the type is off or not allowed', () {
      String? off({Set<String> disallowed = const {}, Set<String> switchedOff = const {}}) => importOptions(
        ImportFormat.sheet,
        caps,
        disallowed: disallowed,
        switchedOff: switchedOff,
        sheetBox: true, //
      ).firstWhere((o) => o.choice == ImportChoice.asSheet).off;
      expect(off(), isNull);
      expect(off(disallowed: {'noted.sheet'}), 'Not allowed on this page');
      expect(off(switchedOff: {'noted.sheet'}), 'Switched off');
    });
  });

  group('the delimiter in the dialog', () {
    Future<ImportDecision? Function()> open(WidgetTester t, List<CsvDelimiter> delimiters) async {
      ImportDecision? got;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showImportDialog(
                context,
                fileName: 'a.csv',
                options: importOptions(ImportFormat.csv, const ImportCapabilities(), sheetBox: true),
                delimiters: delimiters,
              ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      return () => got;
    }

    Finder chip(CsvDelimiter d) => find.byKey(ValueKey('import-delimiter-${d.name}'));

    testWidgets('is asked for a sheet when two fit, the likelier one set', (t) async {
      final got = await open(t, const [CsvDelimiter.semicolon, CsvDelimiter.comma]);
      expect(chip(CsvDelimiter.comma), findsNothing, reason: 'a table asks nothing');
      await t.tap(find.byKey(const ValueKey('import-choice-asSheet')));
      await t.pumpAndSettle();
      expect(t.widget<ChoiceChip>(chip(CsvDelimiter.semicolon)).selected, isTrue);
      expect(chip(CsvDelimiter.tab), findsNothing);
      await t.tap(chip(CsvDelimiter.comma));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('import-ok')));
      await t.pumpAndSettle();
      expect((got()!.choice, got()!.delimiter), (ImportChoice.asSheet, CsvDelimiter.comma));
    });

    testWidgets('a chip that has the keyboard shows a ring', (t) async {
      await open(t, const [CsvDelimiter.semicolon, CsvDelimiter.comma]);
      await t.tap(find.byKey(const ValueKey('import-choice-asSheet')));
      await t.pumpAndSettle();
      BorderSide side(CsvDelimiter d) {
        final ink = find.descendant(of: chip(d), matching: find.byType(Ink));
        return ((t.widget<Ink>(ink).decoration! as ShapeDecoration).shape as OutlinedBorder).side;
      }

      final color = Theme.of(t.element(chip(CsvDelimiter.comma))).colorScheme.primary;
      for (final d in [CsvDelimiter.semicolon, CsvDelimiter.comma]) {
        expect(side(d).color, isNot(color));
        for (var i = 0; i < 20 && !Focus.of(t.element(find.text(d.label))).hasPrimaryFocus; i++) {
          await t.sendKeyEvent(LogicalKeyboardKey.tab);
          await t.pumpAndSettle();
        }
        expect((side(d).color, side(d).width), (color, 2.0));
      }
    });

    testWidgets('isn\'t asked when one fits', (t) async {
      final got = await open(t, const [CsvDelimiter.semicolon]);
      await t.tap(find.byKey(const ValueKey('import-choice-asSheet')));
      await t.pumpAndSettle();
      expect(chip(CsvDelimiter.semicolon), findsNothing);
      await t.tap(find.byKey(const ValueKey('import-ok')));
      await t.pumpAndSettle();
      expect(got()!.delimiter, isNull);
    });

    testWidgets('fits a small window', (t) async {
      t.view.physicalSize = const Size(480, 320);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await open(t, const [CsvDelimiter.semicolon, CsvDelimiter.comma]);
      await t.ensureVisible(find.byKey(const ValueKey('import-choice-asSheet')));
      await t.tap(find.byKey(const ValueKey('import-choice-asSheet')));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.ensureVisible(chip(CsvDelimiter.comma));
    });
  });

  test('the isolate gives the same result', () async {
    final bytes = sheetFixture('phantom-date-1900.xlsx');
    final here = convertToSheetBoxNow(ImportFormat.sheet, 'p.xlsx', bytes, ImportLimits.desktop);
    final there = await convertToSheetBox(ImportFormat.sheet, 'p.xlsx', bytes, ImportLimits.desktop);
    // Each import gives its sheets new ids.
    expect(
      [for (final sheet in sheetDataOf(there).sheets) sheet.filled],
      [for (final sheet in sheetDataOf(here).sheets) sheet.filled],
    );
    expect(there.report, here.report);
    expect(there.report, hasLength(3));
  });

  group('import', () {
    late List<String> notices;
    late StreamSubscription<String> sub;

    setUp(() {
      notices = [];
      importRunner = _inline;
      importCapabilities = const ImportCapabilities();
    });

    tearDown(() {
      importRunner = runInIsolate;
      importCapabilities = const ImportCapabilities();
      importLimits = () => ImportLimits.desktop;
      importPicker = pickImportSources;
    });

    Future<ShellWorld> open(WidgetTester t) async {
      final w = await ShellWorld.open(t, size: const Size(1440, 900));
      sub = w.nb.attachmentNotices.listen(notices.add);
      addTearDown(sub.cancel);
      return w;
    }

    Future<void> until(WidgetTester t, bool Function() done) async {
      for (var tries = 0; !done(); tries++) {
        if (tries == 300) fail('waited too long');
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
    }

    /// Runs the Import command with [files].
    void start(WidgetTester t, ShellWorld w, Map<String, List<int>> files) {
      importPicker = () async => [
        for (final MapEntry(key: name, value: bytes) in files.entries)
          ImportSource(name, length: () async => bytes.length, read: () async => Uint8List.fromList(bytes)),
      ];
      unawaited(w.canvas(t).commands.invoke('app.import'));
    }

    Future<void> choose(WidgetTester t, String file, {bool all = false, CsvDelimiter? delimiter}) async {
      await until(
        t,
        () =>
            find.byKey(const ValueKey('import-dialog')).evaluate().length == 1 && find.text(file).evaluate().isNotEmpty,
      );
      await t.tap(find.byKey(const ValueKey('import-choice-asSheet')));
      await t.pump();
      if (delimiter != null) await t.tap(find.byKey(ValueKey('import-delimiter-${delimiter.name}')));
      if (all) await t.tap(find.byKey(const ValueKey('import-use-all')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('import-ok')));
      await t.pump();
    }

    bool done() => importsRunning.value == 0;
    List<BoxRecord> boxes(ShellWorld w) => w.nb.current!.page.nodes.whereType<BoxRecord>().toList();
    SheetData dataIn(BoxRecord box) => const SheetCodec().decode(box.data!.decode(), box.dataVersion);
    final report = find.byKey(const ValueKey('sheet-report'));

    testWidgets('an xlsx makes one sheet box, and what didn\'t come over is listed and copied', (t) async {
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final w = await open(t);
      start(t, w, {'m.xlsx': sheetFixture('multi-sheet-1900.xlsx')});
      await choose(t, 'm.xlsx');
      await until(t, () => report.evaluate().isNotEmpty);
      expect(boxes(w).map((box) => box.typeId), ['noted.sheet']);
      expect(sheetContent(dataIn(boxes(w).single), 'A1'), const TextValue('Energy sample'));
      expect(find.text('Merged cells (the first value is kept): 1 (Main!A1)'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('sheet-report-copy')));
      await t.pump();
      expect(
        copied,
        'm.xlsx\nMerged cells (the first value is kept): 1 (Main!A1)\n'
        'Formulas Noted doesn\'t calculate: 2 (Main!F3, Main!F4)',
      );
      expect(find.text('Copied'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('sheet-report-close')));
      await t.pumpAndSettle();
      expect(report, findsNothing);
      expect(notices, isEmpty);
      await w.close(t);
    });

    testWidgets('a list longer than the dialog shows its scrollbar, a short one none', (t) async {
      for (final (lines, scrolls) in [(1, false), (60, true)]) {
        await t.pumpWidget(
          MaterialApp(
            home: SheetReportDialog(
              key: ValueKey(lines),
              reports: [
                for (final name in ['a.xlsx', 'b.xlsx'])
                  (fileName: name, lines: [for (var i = 0; i < lines; i++) '$name $i']),
              ],
            ),
          ),
        );
        await t.pumpAndSettle();
        final bar = find.descendant(of: report, matching: find.byType(Scrollbar));
        expect(bar, scrolls ? (paints..rect()) : isNot(paints..rect()));
        expect(find.text("Some things didn't import"), findsOneWidget);
        // A line is nearer to its own file's name than to the next one's.
        final gap = t.getTopLeft(find.text('a.xlsx 0')).dy - t.getBottomLeft(find.text('a.xlsx')).dy;
        final next = t.getTopLeft(find.text('b.xlsx')).dy - t.getBottomLeft(find.text('a.xlsx ${lines - 1}')).dy;
        expect((gap, next), (8, 16));
      }
    });

    testWidgets('a file that comes over whole shows no list', (t) async {
      final w = await open(t);
      start(t, w, {'a.csv': utf8.encode('a,b\n1,2\n')});
      await choose(t, 'a.csv');
      await until(t, done);
      await t.pumpAndSettle();
      expect(report, findsNothing);
      expect(dataIn(boxes(w).single).filled, 4);
      await w.close(t);
    });

    for (final (name, bytes, cells) in [
      ('a.csv', utf8.encode('name,cost\ntea,2.5\n'), ['A1, name', 'B2, 2.5']),
      ('m.xlsx', sheetFixture('multi-sheet-1900.xlsx'), ['A1, Energy sample']),
    ]) {
      testWidgets('$name is shown in the grid, and one undo takes it back', (t) async {
        final semantics = t.ensureSemantics();
        final w = await open(t);
        start(t, w, {name: bytes});
        await choose(t, name);
        await until(t, () => done() || report.evaluate().isNotEmpty);
        await t.pumpAndSettle();
        if (report.evaluate().isNotEmpty) {
          await t.tap(find.byKey(const ValueKey('sheet-report-close')));
          await t.pumpAndSettle();
        }
        for (final cell in cells) {
          expect(find.semantics.byLabel(cell), findsOne, reason: cell);
        }
        final c = w.nb.current!;
        expect(c.canUndo, isTrue);
        c.undo();
        await t.pump();
        expect((boxes(w).length, c.canUndo), (0, false));
        expect(find.semantics.byLabel(cells.first), findsNothing);
        semantics.dispose();
        await w.close(t);
      });
    }

    testWidgets('Use for all asks again for a CSV two delimiters fit, and uses the one chosen', (t) async {
      final w = await open(t);
      start(t, w, {'a.csv': utf8.encode('a;b\n'), 'b.csv': utf8.encode('c;d\n'), 'c.csv': utf8.encode('1,5;2,5\n')});
      await choose(t, 'a.csv', all: true);
      await choose(t, 'c.csv', delimiter: CsvDelimiter.comma);
      await until(t, done);
      expect([for (final box in boxes(w)) dataIn(box).filled], [2, 2, 3]);
      expect(notices.join(' '), '"a.csv": columns split at semicolons. "b.csv": columns split at semicolons.', reason: 'c.csv was asked');
      await w.close(t);
    });

    testWidgets('a CSV that isn\'t UTF-8 is read as Western European, and that is said', (t) async {
      final w = await open(t);
      start(t, w, {'a.csv': latin1.encode('José,Málaga\n')});
      await choose(t, 'a.csv');
      await until(t, done);
      expect(find.byKey(const ValueKey('sheet-report')), findsNothing);
      final data = dataIn(boxes(w).single);
      expect(sheetContent(data, 'A1'), const TextValue('José'));
      expect(sheetContent(data, 'B1'), const TextValue('Málaga'));
      expect(notices.join(' '), contains('"a.csv" isn\'t UTF-8: read as Western European. Check the accents.'));
      await w.close(t);
    });

    testWidgets('a file over a cap makes no box and says the limit; the next one goes on', (t) async {
      final w = await open(t);
      start(t, w, {'big.csv': utf8.encode('1\n' * 120001), 'ok.csv': utf8.encode('1\n')});
      await choose(t, 'big.csv', all: true);
      await until(t, done);
      expect(boxes(w), hasLength(1));
      expect(notices, [
        '"big.csv" has more than 120,000 filled cells. A Sheet box holds 120,000 filled cells.', //
      ]);
      await w.close(t);
    });

    testWidgets('a source over the size limit is refused', (t) async {
      final w = await open(t);
      importLimits = () => const ImportLimits(sourceBytes: 100, entryBytes: 100, archiveBytes: 100);
      start(t, w, {'m.xlsx': sheetFixture('multi-sheet-1900.xlsx')});
      await choose(t, 'm.xlsx');
      await until(t, done);
      expect(boxes(w), isEmpty);
      expect(notices.single, '"m.xlsx" is too large to import or could not be read.');
      await w.close(t);
    });

    testWidgets('a page that changes during the conversion gets nothing, and no list', (t) async {
      final w = await open(t);
      final gate = Completer<void>();
      importRunner = <R>(work) async {
        await gate.future;
        return work();
      };
      start(t, w, {'m.xlsx': sheetFixture('multi-sheet-1900.xlsx')});
      await choose(t, 'm.xlsx');
      await t.runAsync(() => w.nb.open(w.second));
      await t.pump();
      gate.complete();
      await until(t, done);
      await t.pumpAndSettle();
      expect(boxes(w), isEmpty);
      expect(report, findsNothing);
      expect(notices.single, importStoppedNotice);
      await w.close(t);
    });

    testWidgets('switched off, it is shown but can\'t be chosen', (t) async {
      final w = await open(t);
      w.nb.current!.modules.setEnabled(SheetCodec.id, false);
      start(t, w, {'a.csv': utf8.encode('a,b\n')});
      await until(t, () => find.byKey(const ValueKey('import-dialog')).evaluate().isNotEmpty);
      expect(t.widget<ListTile>(find.byKey(const ValueKey('import-choice-asSheet'))).enabled, isFalse);
      await t.tap(find.byKey(const ValueKey('import-cancel')));
      await until(t, done);
      await w.close(t);
    });
  });
}
