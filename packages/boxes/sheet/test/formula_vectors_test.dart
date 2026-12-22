// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'sheet_test_support.dart';

/// Vectors the engine disagrees with, by id, with what the engine gives. An
/// entry that no longer differs fails too.
const Map<String, CellValue> disputedVectors = {};

void main() {
  final files = Directory('test/fixtures/formula-vectors')
      .listSync()
      .whereType<File>()
      .where((file) => file.path.endsWith('.json'));
  final vectors = [
    for (final file in files)
      for (final vector in jsonDecode(file.readAsStringSync()) as List<Object?>) vector! as Map<String, Object?>,
  ];

  test('all 524 vectors are here, each id once', () {
    expect(vectors, hasLength(524));
    expect(vectors.map((vector) => vector['id']).toSet(), hasLength(524));
    expect(vectors.map((vector) => vector['id']), containsAll(disputedVectors.keys));
  });

  for (final vector in vectors) {
    final id = vector['id']! as String;
    final formula = vector['formula']! as String;
    test('$id: $formula', () {
      final cells = vector['cells']! as Map<String, Object?>;
      final sheets = TestSheets({
        'Main': {'Z99': FormulaContent(formula)},
        for (final key in cells.keys)
          if (key.contains('!')) key.substring(0, key.indexOf('!')): {},
      });
      cells.forEach((key, cell) => sheets.set(key, _content(cell! as Map<String, Object?>)));

      final actual = calculate(sheets).result!.valueAt(0, 98, 25)!;
      final expected = _content(vector['expected']! as Map<String, Object?>);
      final disputed = disputedVectors[id];
      if (disputed != null) expect(_same(actual, expected), isFalse, reason: '$id is no longer disputed');
      expect(_same(actual, disputed ?? expected), isTrue, reason: 'expected ${disputed ?? expected}, got $actual');
    });
  }
}

CellContent _content(Map<String, Object?> cell) => switch ((cell['type'], cell['value'])) {
  ('number', final num value) => NumberValue(value.toDouble()),
  ('text', final String value) => TextValue(value),
  ('boolean', final bool value) => BooleanValue(value),
  ('date', final String value) => DateValue.tryParse(value)!,
  ('blank', null) => const BlankValue(),
  ('error', final String value) => ErrorValue(FormulaError.tryParse(value)!),
  ('formula', final String value) => FormulaContent(value),
  _ => throw FormatException('Unknown vector cell', cell),
};

bool _same(CellValue actual, CellContent expected) {
  if (actual is! NumberValue || expected is! NumberValue) return actual == expected;
  final difference = (actual.value - expected.value).abs();
  return difference <= 1e-12 || difference <= expected.value.abs() * 1e-12;
}
