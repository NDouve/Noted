// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/csv_delimiter.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/sheet_box_import.dart';
import 'package:noted_box_sheet/sheet_model.dart';

/// A file of `test/fixtures/sheet` (its README says what each one gives).
Uint8List sheetFixture(String name) => File('test/fixtures/sheet/$name').readAsBytesSync();

/// The import of [bytes] as a sheet box.
ConvertedSheetBox importSheet(
  String name,
  List<int> bytes, {
  CsvDelimiter? delimiter,
  SheetLimits caps = const SheetLimits(),
  ImportLimits limits = ImportLimits.desktop,
}) => convertToSheetBoxNow(
  ImportFormat.of(name)!,
  name,
  Uint8List.fromList(bytes),
  limits,
  delimiter: delimiter,
  caps: caps,
);

/// The box in [made]'s file, read as the module reads it.
SheetData sheetDataOf(ConvertedSheetBox made) {
  expect(made.error, isNull);
  return switch (decodeSheetFile(made.file!.bytes)) {
    SheetFileOk(:final data) => data,
    SheetFileRefused(:final reason) => throw StateError(reason),
  };
}

/// The cell `B3` of a sheet of [data].
SheetCell? sheetCell(SheetData data, String place, {int sheet = 0}) {
  final reference = Formula.parse('=$place').references.single.first;
  return data.sheets[sheet].cellAt(reference.row!, reference.column);
}

/// What the cell `B3` holds, null for a blank one.
CellContent? sheetContent(SheetData data, String place, {int sheet = 0}) =>
    sheetCell(data, place, sheet: sheet)?.content;

/// The results of [data]'s formulas.
CalculationResult sheetResults(SheetData data) => (SheetCalculation(data, clock: DateTime.now)..run()).result!;

/// The text the cell `B3` shows.
String sheetShown(SheetData data, String place, {int sheet = 0}) {
  final reference = Formula.parse('=$place').references.single.first;
  return ShownValues(data, sheetResults(data)).textAt(sheet, reference.row!, reference.column);
}
