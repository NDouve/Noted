// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/sheet.dart';

/// The engine's functions that Excel files name with a prefix, because they
/// came after the format.
const Set<String> _prefixed = {
  'CONCAT', 'IFNA', 'IFS', 'RANK.EQ', 'STDEV.S', 'TEXTJOIN', 'VAR.S', 'XLOOKUP', //
};

final RegExp _quotedOrPrefix = RegExp(
  '"(?:[^"]|"")*"|\'(?:[^\']|\'\')*\''
  '|_xlfn\\.(?:_xlws\\.)?(?=[a-z0-9_.]+\\s*\\()',
  caseSensitive: false,
);

/// The source of a cell for a formula as an Excel file has it: `=` first and
/// no `_xlfn.` before a newer function's name. The letters stay where no call
/// follows, as in a sheet's name.
String formulaFromExcel(String stored) {
  final source = stored.startsWith('=') ? stored : '=$stored';
  return source.replaceAllMapped(_quotedOrPrefix, (match) => match[0]!.startsWith('_') ? '' : match[0]!);
}

/// [formula] as an Excel file has it, without its `=`.
String formulaToExcel(Formula formula) {
  final source = formula.source;
  final result = StringBuffer();
  var at = 1;
  final calls = formula.calls.where((call) => _prefixed.contains(call.name)).toList()
    ..sort((a, b) => a.start - b.start);
  for (final call in calls) {
    result
      ..write(source.substring(at, call.start))
      ..write('_xlfn.');
    at = call.start;
  }
  result.write(source.substring(at));
  return result.toString();
}

/// Whether Noted calculates [formula] fully in a box with [sheetNames] (folded
/// with [foldText]): it can be read, and it names no unknown function, no
/// other workbook and no missing sheet.
bool isSupportedFormula(Formula formula, Set<String> sheetNames) =>
    !formula.isBroken &&
    formula.unknownNames.isEmpty &&
    formula.references.every((reference) => reference.sheet == null || sheetNames.contains(foldText(reference.sheet!)));

/// Whether Excel reads [formula], a supported one, without calling the file
/// damaged. It refuses a wrong number of arguments, error values only Noted
/// has, a cell outside the sheet, characters XML can't hold, a text over
/// [_excelText] characters, and a formula its prefixes make too long.
bool excelReads(Formula formula) {
  for (final call in formula.calls) {
    final count = call.arguments.length;
    if (count < call.function!.least || count > call.function!.most) return false;
  }
  if (_xmlUnsafe.hasMatch(formula.source)) return false;
  // Excel counts the `=`, which the file leaves out.
  if (formulaToExcel(formula).length + 1 > FormulaLimits.formulaLength) return false;
  final literals = _literalsIn(formula.root!);
  if (literals.any((value) => value is TextValue && value.value.length > _excelText)) return false;
  final errors = [
    for (final value in literals)
      if (value is ErrorValue) value.error,
  ];
  if (errors.any((error) => error == FormulaError.cycle || error == FormulaError.parse)) return false;
  // `A0` is a `#REF!` that isn't written as one.
  final written = RegExp('#REF!', caseSensitive: false).allMatches(formula.source.replaceAll(_quoted, '')).length;
  return errors.where((error) => error == FormulaError.reference).length <= written;
}

/// The most characters of a text written in an Excel formula.
const int _excelText = 255;

final RegExp _quoted = RegExp('"(?:[^"]|"")*"');
final RegExp _xmlUnsafe = RegExp(
  '[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffe\uffff]|[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]',
);

List<CellValue> _literalsIn(FormulaNode root) {
  final literals = <CellValue>[];
  final open = [root];
  while (open.isNotEmpty) {
    switch (open.removeLast()) {
      case LiteralNode(:final value):
        literals.add(value);
      case ChainNode(:final first, :final rest):
        open
          ..add(first)
          ..addAll(rest.map((part) => part.operand));
      case SignNode(:final operand) || PercentNode(:final operand):
        open.add(operand);
      case FormulaCall(:final arguments):
        open.addAll(arguments);
      case EmptyNode() || FormulaReference():
        break;
    }
  }
  return literals;
}
