// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'address.dart';
import 'decimal.dart';
import 'evaluator.dart';
import 'functions.dart';
import 'limits.dart';
import 'text.dart';
import 'value.dart';

const int _many = FormulaLimits.arguments;

const List<SheetFunction> textFunctions = [
  SheetFunction('CONCAT', 1, _many, _concat),
  SheetFunction('TEXTJOIN', 3, _many, _textJoin),
  SheetFunction('LEFT', 1, 2, _left),
  SheetFunction('RIGHT', 1, 2, _right),
  SheetFunction('MID', 3, 3, _mid),
  SheetFunction('LEN', 1, 1, _len),
  SheetFunction('TRIM', 1, 1, _trim),
  SheetFunction('UPPER', 1, 1, _upper),
  SheetFunction('LOWER', 1, 1, _lower),
  SheetFunction('PROPER', 1, 1, _proper),
  SheetFunction('FIND', 2, 3, _find),
  SheetFunction('SEARCH', 2, 3, _search),
  SheetFunction('SUBSTITUTE', 3, 4, _substitute),
  SheetFunction('TEXT', 2, 2, _text),
  SheetFunction('VALUE', 1, 1, _value),
];

const CellValue _wrong = ErrorValue(FormulaError.value);

/// Builds a text, and stops with `#VALUE!` once it is too long.
final class _Builder {
  _Builder(this._meter, [this._delimiter = '']);

  final WorkMeter _meter;
  final String _delimiter;
  final StringBuffer _text = StringBuffer();
  int _fields = 0;

  void add(String field) {
    if (_fields++ > 0) _write(_delimiter);
    _write(field);
  }

  /// Adds [count] empty fields.
  void addEmpty(int count) {
    if (count == 0) return;
    final delimiters = _fields == 0 ? count - 1 : count;
    _fields += count;
    // The length first: a whole column has a million fields.
    if (_text.length + delimiters * _delimiter.length > FormulaLimits.textLength) {
      throw const FormulaFailure(FormulaError.value);
    }
    _write(_delimiter * (_delimiter.isEmpty ? 0 : delimiters));
  }

  void _write(String part) {
    _meter.charge(part.length);
    if (_text.length + part.length > FormulaLimits.textLength) throw const FormulaFailure(FormulaError.value);
    _text.write(part);
  }

  CellValue finish() => TextValue(_text.toString());
}

CellValue _concat(Arguments a) {
  final builder = _Builder(a.meter);
  _join(a, 0, builder, ignoreEmpty: true);
  return builder.finish();
}

CellValue _textJoin(Arguments a) {
  final builder = _Builder(a.meter, a.text(0));
  _join(a, 2, builder, ignoreEmpty: a.logical(1));
  return builder.finish();
}

/// Adds the arguments from [first] on, ranges row by row.
void _join(Arguments a, int first, _Builder builder, {required bool ignoreEmpty}) {
  for (var i = first; i < a.length; i++) {
    final range = a.reference(i);
    if (range == null) {
      final text = a.scalar(i).text;
      if (text.isNotEmpty || !ignoreEmpty) builder.add(text);
      continue;
    }
    var next = 0;
    a.evaluator.visit(range, (row, column, value) {
      if (value is ErrorValue) throw FormulaFailure(value.error);
      final position = _positionIn(range, row, column);
      if (!ignoreEmpty) builder.addEmpty(position - next);
      next = position + 1;
      if (value.text.isNotEmpty || !ignoreEmpty) builder.add(value.text);
      return true;
    });
    if (!ignoreEmpty) builder.addEmpty(range.cells - next);
  }
}

int _positionIn(CellRange range, int row, int column) => (row - range.top) * range.columns + column - range.left;

CellValue _left(Arguments a) {
  final text = a.text(0);
  final count = a.length > 1 ? a.integer(1) : 1;
  return count < 0 ? _wrong : textResult(scalarSlice(text, 0, _upTo(count)));
}

CellValue _right(Arguments a) {
  final text = a.text(0);
  final count = a.length > 1 ? a.integer(1) : 1;
  if (count < 0) return _wrong;
  final length = scalarLength(text);
  return textResult(count >= length ? text : scalarSlice(text, length - count, count));
}

CellValue _mid(Arguments a) {
  final text = a.text(0);
  final start = a.integer(1);
  final count = a.integer(2);
  return start < 1 || count < 0 ? _wrong : textResult(scalarSlice(text, _upTo(start - 1), _upTo(count)));
}

/// A count no text is longer than, small enough to add up on every platform.
int _upTo(int count) => count < 1 << 30 ? count : 1 << 30;

CellValue _len(Arguments a) => NumberValue(scalarLength(a.text(0)).toDouble());

CellValue _trim(Arguments a) => textResult(trimSpaces(a.text(0)).replaceAll(RegExp(' +'), ' '));

CellValue _upper(Arguments a) => textResult(a.text(0).toUpperCase());

CellValue _lower(Arguments a) => textResult(a.text(0).toLowerCase());

final RegExp _letter = RegExp(r'^\p{L}$', unicode: true);

CellValue _proper(Arguments a) {
  final result = StringBuffer();
  var inWord = false;
  for (final scalar in a.text(0).runes) {
    final character = String.fromCharCode(scalar);
    result.write(inWord ? character.toLowerCase() : character.toUpperCase());
    inWord = _letter.hasMatch(character);
  }
  return textResult(result.toString());
}

/// Where `FIND` and `SEARCH` start, from 0; null when it is outside the text.
int? _startOf(Arguments a, String text) {
  final start = a.length > 2 ? a.integer(2) : 1;
  return start < 1 || start > scalarLength(text) + 1 ? null : start - 1;
}

/// What a literal search may cost where the text almost matches everywhere.
void _chargeSearch(Arguments a, String text, String needle) => a.meter.charge(text.length * needle.length ~/ 64);

CellValue _find(Arguments a) {
  final needle = a.text(0);
  final text = a.text(1);
  final start = _startOf(a, text);
  if (start == null) return _wrong;
  _chargeSearch(a, text, needle);
  final found = text.indexOf(needle, scalarSlice(text, 0, start).length);
  return found < 0 ? _wrong : NumberValue(scalarLength(text.substring(0, found)) + 1);
}

CellValue _search(Arguments a) {
  final needle = a.text(0);
  final text = a.text(1);
  final start = _startOf(a, text);
  if (start == null) return _wrong;
  final found = WildcardPattern(needle).find(text, start, a.meter);
  return found == null ? _wrong : NumberValue(found + 1);
}

CellValue _substitute(Arguments a) {
  final text = a.text(0);
  final old = a.text(1);
  final replacement = a.text(2);
  final occurrence = a.length > 3 ? a.integer(3) : null;
  if (occurrence != null && occurrence < 1) return _wrong;
  if (old.isEmpty) return textResult(text);
  _chargeSearch(a, text, old);
  final builder = _Builder(a.meter);
  var from = 0;
  var seen = 0;
  for (var at = text.indexOf(old); at >= 0; at = text.indexOf(old, at + old.length)) {
    seen++;
    if (occurrence != null && seen != occurrence) continue;
    builder
      ..add(text.substring(from, at))
      ..add(replacement);
    from = at + old.length;
    if (occurrence != null) break;
  }
  builder.add(text.substring(from));
  return builder.finish();
}

final RegExp _numberFormat = RegExp(r'^0(?:\.(0{1,6}))?$');

CellValue _text(Arguments a) {
  final value = a.scalar(0);
  final format = a.text(1);
  switch (format) {
    case 'yyyy-mm-dd':
      return TextValue(toDate(value).dateText);
    case 'yyyy-mm-dd hh:mm:ss':
      final date = toDate(value);
      return TextValue('${date.dateText} ${date.timeText}');
    case '0%':
      return TextValue('${fixedDecimal(toNumber(value), 0, shift: 2)}%');
    case '0.0%':
      return TextValue('${fixedDecimal(toNumber(value), 1, shift: 2)}%');
  }
  final match = _numberFormat.firstMatch(format);
  return match == null ? _wrong : TextValue(fixedDecimal(toNumber(value), match[1]?.length ?? 0));
}

CellValue _value(Arguments a) {
  final value = a.scalar(0);
  if (numericOf(value) case final number?) return NumberValue(number);
  if (value is! TextValue) return _wrong;
  a.meter.charge(value.value.length);
  final text = trimSpaces(value.value);
  final percent = text.endsWith('%');
  final number = percent && !text.endsWith(' %')
      ? parseDecimal(text.substring(0, text.length - 1))
      : parseDecimal(text);
  if (number == null) return _wrong;
  return CellValue.number(percent ? number / 100 : number);
}
