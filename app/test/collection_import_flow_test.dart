// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// "As a collection" in the import: when it is offered, the delimiter question,
// the box it makes, what is said, and a file from a box's own export.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/convert.dart';
import 'package:noted/src/import/csv_delimiter.dart';
import 'package:noted/src/import/import_dialog.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted_box_collection/collection_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' hide foldText;

import 'support/shell_world.dart';

Future<R> _inline<R>(R Function() work) async => work();

void main() {
  group('choices', () {
    const caps = ImportCapabilities(sheetImages: true);
    List<ImportOption> options(ImportFormat format, {Set<String> disallowed = const {}, Set<String> off = const {}}) =>
        importOptions(
          format,
          caps,
          disallowed: disallowed,
          switchedOff: off,
          sheetBox: true,
          collectionBox: true,
          flowHeader: true,
        );

    test('As a collection comes after As a sheet, for a CSV only; As a table stays the default', () {
      expect(options(ImportFormat.csv).map((o) => o.choice), [
        ImportChoice.asTable, ImportChoice.asSheet, ImportChoice.asCollection, ImportChoice.asFlow, //
        ImportChoice.asImage, ImportChoice.asFile,
      ]);
      expect(ImportChoice.asCollection.label, 'As a collection');
      for (final format in ImportFormat.values) {
        if (format == ImportFormat.csv) continue;
        expect(options(format).map((o) => o.choice), isNot(contains(ImportChoice.asCollection)), reason: format.name);
      }
    });

    test('off with its reason when the type is off or not allowed', () {
      String? why({Set<String> disallowed = const {}, Set<String> off = const {}}) => options(
        ImportFormat.csv,
        disallowed: disallowed,
        off: off,
      ).firstWhere((o) => o.choice == ImportChoice.asCollection).off;
      expect(why(), isNull);
      expect(why(disallowed: {CollectionCodec.id}), 'Not allowed on this page');
      expect(why(off: {CollectionCodec.id}), 'Switched off');
    });

    test('the import asks when it is all that is left besides a file', () {
      const off = {'noted.note', 'noted.sheet', 'noted.image'};
      expect(importAsks(ImportFormat.csv, caps, off, const {}, false, true, true), isTrue);
      expect(importAsks(ImportFormat.csv, caps, off, const {}, false, true), isFalse);
    });
  });

  testWidgets('the dialog asks for the delimiter when two fit', (t) async {
    ImportDecision? got;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => got = await showImportDialog(
              context,
              fileName: 'a.csv',
              options: importOptions(ImportFormat.csv, const ImportCapabilities(), sheetBox: true, collectionBox: true),
              delimiters: const [CsvDelimiter.semicolon, CsvDelimiter.comma],
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    final comma = find.byKey(const ValueKey('import-delimiter-comma'));
    expect(comma, findsNothing);
    await t.tap(find.byKey(const ValueKey('import-choice-asCollection')));
    await t.pumpAndSettle();
    await t.tap(comma);
    await t.pump();
    await t.tap(find.byKey(const ValueKey('import-ok')));
    await t.pumpAndSettle();
    expect((got!.choice, got!.delimiter), (ImportChoice.asCollection, CsvDelimiter.comma));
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
      await t.tap(find.byKey(const ValueKey('import-choice-asCollection')));
      await t.pump();
      if (delimiter != null) await t.tap(find.byKey(ValueKey('import-delimiter-${delimiter.name}')));
      if (all) await t.tap(find.byKey(const ValueKey('import-use-all')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('import-ok')));
      await t.pump();
    }

    bool done() => importsRunning.value == 0;
    List<BoxRecord> boxes(ShellWorld w) => w.nb.current!.page.nodes.whereType<BoxRecord>().toList();
    CollectionData dataIn(BoxRecord box) => const CollectionCodec().decode(box.data!.decode(), box.dataVersion);
    final report = find.byKey(const ValueKey('sheet-report'));

    testWidgets('a CSV makes one collection, shown in its table, and one undo takes it back', (t) async {
      final semantics = t.ensureSemantics();
      final w = await open(t);
      start(t, w, {'tools.csv': utf8.encode('Tool,Power\nJigsaw,650\nDrill,800\n')});
      await choose(t, 'tools.csv');
      await until(t, done);
      await t.pumpAndSettle();
      expect(boxes(w).map((box) => box.typeId), [CollectionCodec.id]);
      final data = dataIn(boxes(w).single);
      expect(data.fields.map((field) => (field.name, field.type)), [
        ('Tool', CollectionFieldType.text),
        ('Power', CollectionFieldType.number),
      ]);
      expect((data.records.length, report.evaluate().length, notices.length), (2, 0, 0));
      expect(find.text('Jigsaw'), findsOneWidget);
      final c = w.nb.current!..undo();
      await t.pump();
      expect((boxes(w).length, c.canUndo), (0, false));
      semantics.dispose();
      await w.close(t);
    });

    testWidgets('a CSV imported while a note is edited: the collection takes the keyboard', (t) async {
      final w = await open(t);
      await w.addNote(t, 'n', 'NOTE');
      await w.editNote(t, 'n');
      expect(w.nb.current!.editingId, 'n');
      start(t, w, {'tools.csv': utf8.encode('Tool,Power\nJigsaw,650\n')});
      await choose(t, 'tools.csv');
      await until(t, done);
      await t.pumpAndSettle();
      final c = w.nb.current!;
      final id = boxes(w).singleWhere((b) => b.typeId == CollectionCodec.id).id;
      expect(c.selectedId, id);
      expect(c.editingId, anyOf(isNull, id), reason: 'the note ended its editing');
      final keyboard = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<BoxHost>();
      expect(keyboard?.node.id, anyOf(isNull, id));
      await w.close(t);
    });

    testWidgets('a box\'s own CSV comes back with the same values', (t) async {
      final w = await open(t);
      final first = utf8.encode('Tool,Power (W),Notes\r\n\'=x,-5,"a\r\nb, ""c"""\r\nDrill,,\r\n');
      start(t, w, {'a.csv': first});
      await choose(t, 'a.csv');
      await until(t, done);
      final module = w.nb.current!.modules.moduleFor(CollectionCodec.id)! as BoxModule<CollectionData>;
      final out = await module.export(dataIn(boxes(w).single), ExportFormat.csv, const ExportContext(size: Size(1, 1)));
      start(t, w, {'b.csv': out!.bytes});
      await choose(t, 'b.csv');
      await until(t, done);
      List<Object?> values(BoxRecord box) => [
        for (final record in dataIn(box).records) record.values.values.toList(),
      ];
      expect(values(boxes(w).last), values(boxes(w).first));
      expect(values(boxes(w).first).first, ['=x', -5, 'a\nb, "c"']);
      expect(notices, isEmpty);
      await w.close(t);
    });

    testWidgets('what was left out is listed', (t) async {
      final w = await open(t);
      start(t, w, {'a.csv': utf8.encode('${'n' * 101},b\n1,2\n,\n3,4\n')});
      await choose(t, 'a.csv');
      await until(t, () => report.evaluate().isNotEmpty);
      expect(find.text('1 blank row was left out.'), findsOneWidget);
      expect(find.textContaining('1 column name was cut to 100 characters'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('sheet-report-close')));
      await t.pumpAndSettle();
      expect(boxes(w), hasLength(1));
      await w.close(t);
    });

    testWidgets('Use for all asks again for a CSV two delimiters fit, and uses the one chosen', (t) async {
      final w = await open(t);
      start(t, w, {
        'a.csv': utf8.encode('a;b\n1;2\n'),
        'b.csv': utf8.encode('c;d\n3;4\n'),
        'c.csv': utf8.encode('1,5;2,5\n3,5;4,5\n'),
      });
      await choose(t, 'a.csv', all: true);
      await choose(t, 'c.csv', delimiter: CsvDelimiter.comma);
      await until(t, done);
      expect([for (final box in boxes(w)) dataIn(box).fields.length], [2, 2, 3]);
      await w.close(t);
    });

    testWidgets('a file over a cap makes no box and says the limit; the next one goes on', (t) async {
      final w = await open(t);
      start(t, w, {'big.csv': utf8.encode('a\n${'1\n' * 10001}'), 'ok.csv': utf8.encode('a\n1\n')});
      await choose(t, 'big.csv', all: true);
      await until(t, done);
      expect(boxes(w), hasLength(1));
      expect(notices, ['"big.csv" has more than 10,000 records. A Collection box holds 10,000 records.']);
      await w.close(t);
    });

    testWidgets('a page that changes during the conversion gets nothing, and no list', (t) async {
      final w = await open(t);
      final gate = Completer<void>();
      importRunner = <R>(work) async {
        await gate.future;
        return work();
      };
      start(t, w, {'a.csv': utf8.encode('a,b\n1,2\n,\n')});
      await choose(t, 'a.csv');
      await t.runAsync(() => w.nb.open(w.second));
      await t.pump();
      gate.complete();
      await until(t, done);
      await t.pumpAndSettle();
      expect((boxes(w).length, report.evaluate().length, notices.single), (0, 0, importStoppedNotice));
      await w.close(t);
    });

    testWidgets('switched off, it is shown but can\'t be chosen', (t) async {
      final w = await open(t);
      w.nb.current!.modules.setEnabled(CollectionCodec.id, false);
      start(t, w, {'a.csv': utf8.encode('a,b\n')});
      await until(t, () => find.byKey(const ValueKey('import-dialog')).evaluate().isNotEmpty);
      expect(t.widget<ListTile>(find.byKey(const ValueKey('import-choice-asCollection'))).enabled, isFalse);
      await t.tap(find.byKey(const ValueKey('import-cancel')));
      await until(t, done);
      await w.close(t);
    });
  });
}
