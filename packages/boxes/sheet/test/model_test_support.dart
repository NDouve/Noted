// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/sheet_rows.dart';

const SheetCodec codec = SheetCodec();

/// The box stored as [json], through the text it is saved as.
SheetData decoded(Object? json) => codec.decode(jsonDecode(jsonEncode(json)), 1);

/// The stored text of [data].
String encoded(SheetData data) => jsonEncode(codec.encode(data));

/// A stored sheet; its id is its name with `id-` before it.
Map<String, Object?> sheetJson(List<Object?> rows, {String name = 'Main', Map<String, Object?> more = const {}}) => {
  'id': 'id-$name',
  'name': name,
  ...more,
  'rows': rows,
};

/// A box of one sheet, or of [sheets].
SheetData box(List<Object?> rows, {List<Object?> styles = const [], Map<String, Object?> more = const {}}) =>
    boxOf([sheetJson(rows, more: more)], styles: styles);

SheetData boxOf(List<Object?> sheets, {List<Object?> styles = const []}) =>
    decoded({'v': 1, if (styles.isNotEmpty) 'styles': styles, 'sheets': sheets});

/// The place a name such as `B3` or `Other!B3` gives in [data].
CellAddress at(SheetData data, String name) {
  final bang = name.lastIndexOf('!');
  final sheet = bang < 0 ? 0 : data.sheets.indexWhere((sheet) => sheet.name == name.substring(0, bang));
  final reference = Formula.parse('=${name.substring(bang + 1)}').references.single;
  return CellAddress(sheet, reference.first.row!, reference.first.column);
}

/// The range a name such as `A1:B3` gives in [data].
CellRange rangeOf(SheetData data, String name) {
  final ends = name.split(':');
  final first = at(data, ends.first), last = at(data, ends.last);
  return CellRange(first.sheet, first.row, first.column, last.row, last.column);
}

SheetCell? cellOf(SheetData data, String name) => data.cell(at(data, name));

/// The content of a cell as text: a formula's source, or a value and its type.
String? contentAt(SheetData data, String name) => cellOf(data, name)?.content?.toString();

/// The changed box of [outcome].
SheetChanged changed(SheetOutcome outcome) => switch (outcome) {
  final SheetChanged changed => changed,
  SheetUnchanged() => throw StateError('Nothing changed.'),
  SheetRefused(:final reason) => throw StateError('Refused: $reason'),
};

/// Why [outcome] was refused; null when it wasn't.
SheetRefusalReason? refusalOf(SheetOutcome outcome) => outcome is SheetRefused ? outcome.reason : null;

CalculationResult calculated(SheetData data) =>
    (SheetCalculation(data, clock: () => DateTime(2024, 2, 29, 12))..run()).result!;

ShownValues shownOf(SheetData data) => ShownValues(data, calculated(data));

/// Rows on both sides of the first chunks' edges.
const List<int> edgeRows = [0, 1, 2, 3, 254, 255, 256, 257, 511, 512, 700];

/// Styles and cells drawn from [random].
final class RandomCells {
  RandomCells(this.random);

  final Random random;

  T pick<T>(List<T> of) => of[random.nextInt(of.length)];

  late final List<SheetStyle?> styles = [
    null,
    null,
    SheetStyle.fromJson({'b': true}),
    SheetStyle.fromJson({'a': 'right', 'future': 1}),
    SheetStyle.fromJson({
      'n': {'k': 'percent', 'p': 1, 'zz': true},
    }),
    SheetStyle.fromJson({'a': 'middle'}),
    SheetStyle.fromJson({
      'n': {'k': 'currency', 'c': '€'},
      'b': true,
    }),
  ];

  CellContent content() => switch (random.nextInt(8)) {
    0 => NumberValue(pick([0, -1, 12.5, 1e21, 1e-7, 123456789, -0.1, 9007199254740996])),
    1 => TextValue(pick(['', 'a', '=not a formula', "'quoted", 'é\n"\\\t', '🙂', '\ud800', 'a\u0001b'])),
    2 => BooleanValue(random.nextBool()),
    3 => DateValue.ofDay(1 + random.nextInt(60000), random.nextBool() ? null : random.nextInt(86400))!,
    4 => ErrorValue(pick(FormulaError.values)),
    5 => FormulaContent(pick(['=A1', r'=$A$2+B3', '=SUM(A1:C300)', '=Other!A1', '=SUM(B:B)', '=1+', '=NOPE(A1)'])),
    _ => NumberValue(random.nextInt(100).toDouble()),
  };

  SheetCell cell() {
    final value = random.nextInt(8) == 0 ? null : content();
    return SheetCell.of(
          content: value,
          style: pick(styles),
          unknownStyle: random.nextInt(12) == 0 ? 5000 + random.nextInt(3) : null,
          cached: value is FormulaContent && random.nextBool()
              ? pick([
                  1.5,
                  'x',
                  true,
                  {'e': '#SPILL!'},
                ])
              : null,
          extra: random.nextInt(6) == 0
              ? {
                  'note': pick([1, 'two', null]),
                }
              : const {},
        ) ??
        SheetCell.of(content: const NumberValue(1))!;
  }

  /// Some cells around the chunk edges.
  Map<int, SheetCell?> cells(int count) => {
    for (var i = 0; i < count; i++) placeOf(pick(edgeRows), random.nextInt(6)): cell(),
  };

  /// A box of the sheets `Main` and `Other`.
  SheetData data({int cells = 25}) {
    final kept = styles.nonNulls.where((style) => style.hasUnknown).toList();
    return SheetData(
      [
        for (final name in ['Main', 'Other'])
          Worksheet(
            id: 'id-$name',
            name: name,
            header: random.nextBool(),
            widths: {for (var i = 0; i < random.nextInt(4); i++) random.nextInt(8): 40.0 + random.nextInt(200)},
            chunks: ChunkBuilder.change(const [], this.cells(cells)),
            extra: random.nextBool()
                ? const {
                    'later': [
                      1,
                      {'a': null},
                    ],
                  }
                : const {},
          ),
      ],
      keptStyles: kept,
      extra: random.nextBool() ? const {'top': 'x'} : const {},
    );
  }
}
