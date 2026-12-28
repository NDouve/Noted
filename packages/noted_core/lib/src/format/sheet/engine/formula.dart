// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'address.dart';
import 'functions.dart';
import 'limits.dart';
import 'value.dart';

/// A parsed formula. A source that can't be read, or that is over a formula
/// limit, gives a broken formula whose value is `#ERROR!`; parsing never
/// throws.
final class Formula {
  Formula._(this.source, this.root, this.references, this.calls, this.unknownNames);

  factory Formula.parse(String source) {
    if (source.startsWith('=') && source.length <= FormulaLimits.formulaLength) {
      try {
        return _Parser(source).parse();
      } on _Unreadable {
        // Broken, below.
      }
    }
    return Formula._(source, null, const [], const [], const []);
  }

  /// The parse of [content], kept with it so an unchanged cell is parsed once.
  factory Formula.of(FormulaContent content) => _parsed[content] ??= Formula.parse(content.source);

  static final Expando<Formula> _parsed = Expando();

  final String source;

  /// The tree; null when the formula is broken.
  final FormulaNode? root;

  /// The cell and range references, in source order. A reference to a cell no
  /// sheet has (`A0`) is a `#REF!` in the tree and isn't listed.
  final List<FormulaReference> references;

  /// The function calls, in source order of their closing parentheses.
  final List<FormulaCall> calls;

  /// Functions and names the engine doesn't know (`#NAME?`), as written.
  final List<String> unknownNames;

  bool get isBroken => root == null;

  /// Whether the formula names another workbook's sheet (`[1]Sheet1!A1`).
  bool get hasExternalReference => references.any((r) => r.sheet?.startsWith('[') ?? false);

  /// Whether it depends on the clock.
  late final bool isVolatile = calls.any((call) => call.function?.isVolatile ?? false);

  /// Whether its value can be another one with every cell the same: it reads
  /// the clock or draws a random number, also with a function the engine
  /// doesn't have or in a source it can't read.
  late final bool isUnsteady = isBroken
      ? _unsteadyCall.hasMatch(source.replaceAll(_quotedText, '""'))
      : isVolatile || calls.any((call) => _random.contains(call.name));

  static const Set<String> _random = {'RAND', 'RANDARRAY', 'RANDBETWEEN'};
  static final RegExp _quotedText = RegExp('"[^"]*"');
  static final RegExp _unsteadyCall = RegExp(
    r'(?<![\w.])(?:TODAY|NOW|RAND|RANDARRAY|RANDBETWEEN)\s*\(',
    caseSensitive: false,
  );
}

/// A node of a formula's tree.
///
/// A run of operators is one node, so only parentheses and calls nest, and
/// their depth is limited.
sealed class FormulaNode {
  const FormulaNode();
}

/// A literal: a number, a text, a boolean or an error.
final class LiteralNode extends FormulaNode {
  const LiteralNode(this.value);

  final CellValue value;
}

/// An argument left empty, as in `IF(A1,,2)`.
final class EmptyNode extends FormulaNode {
  const EmptyNode();
}

/// A run of binary operators of one precedence, applied from left to right.
final class ChainNode extends FormulaNode {
  const ChainNode(this.first, this.rest);

  final FormulaNode first;
  final List<({BinaryOperator operator, FormulaNode operand})> rest;
}

/// The signs before an operand; [negative] when an odd number are minus.
final class SignNode extends FormulaNode {
  const SignNode(this.operand, {required this.numeric, required this.negative});

  final FormulaNode operand;

  /// Whether any sign is a minus. A plus alone leaves its operand as it is.
  final bool numeric;
  final bool negative;
}

/// An operand with [count] `%` after it.
final class PercentNode extends FormulaNode {
  const PercentNode(this.operand, this.count);

  final FormulaNode operand;
  final int count;
}

/// A function call, with the place of its name in the source.
final class FormulaCall extends FormulaNode {
  const FormulaCall(this.name, this.start, this.function, this.arguments);

  /// The name in capitals.
  final String name;

  /// Where the name starts in the source.
  final int start;

  /// Null when the engine doesn't have the function.
  final SheetFunction? function;
  final List<FormulaNode> arguments;
}

enum BinaryOperator {
  power('^', 4),
  multiply('*', 3),
  divide('/', 3),
  add('+', 2),
  subtract('-', 2),
  join('&', 1),
  equal('=', 0),
  notEqual('<>', 0),
  less('<', 0),
  lessOrEqual('<=', 0),
  greater('>', 0),
  greaterOrEqual('>=', 0);

  const BinaryOperator(this.symbol, this.precedence);

  final String symbol;
  final int precedence;

  /// Whether it takes numbers.
  bool get isNumeric => precedence > 1;
}

/// One end of a reference: a cell, or a column when [row] is null.
final class ReferencePoint {
  const ReferencePoint(this.start, this.end, this.column, this.row, this.columnFixed, this.rowFixed);

  /// Its place in the source.
  final int start;
  final int end;
  final int column;
  final int? row;

  /// Whether `$` stands before the column.
  final bool columnFixed;

  /// Whether `$` stands before the row.
  final bool rowFixed;
}

/// A reference to a cell, a rectangle or whole columns.
final class FormulaReference extends FormulaNode {
  const FormulaReference(this.first, this.last, {this.sheet, this.sheetStart = 0, this.sheetEnd = 0});

  final ReferencePoint first;

  /// The other end of a range, as written; null for a single cell.
  final ReferencePoint? last;

  /// The sheet's name without quotes; null for the formula's own sheet.
  final String? sheet;

  /// The place of the sheet's name in the source, its quotes included.
  final int sheetStart;
  final int sheetEnd;

  int get start => sheet == null ? first.start : sheetStart;
  int get end => (last ?? first).end;

  /// The cells it names, on the sheet at position [sheet].
  CellRange range(int sheet) {
    final other = last ?? first;
    int low(int a, int b) => a < b ? a : b;
    int high(int a, int b) => a < b ? b : a;
    return CellRange(
      sheet,
      low(first.row ?? 0, other.row ?? 0),
      low(first.column, other.column),
      high(first.row ?? maxRows - 1, other.row ?? maxRows - 1),
      high(first.column, other.column),
    );
  }
}

/// Thrown and caught inside the parser.
final class _Unreadable implements Exception {
  const _Unreadable();
}

enum _TokenKind { number, text, word, sheet, error, symbol, end }

final class _Token {
  const _Token(this.kind, this.start, this.end, [this.text = '']);

  final _TokenKind kind;
  final int start;
  final int end;

  /// The word, symbol or number as written, or a text or sheet name without
  /// its quotes.
  final String text;
}

final class _Lexer {
  _Lexer(this.source);

  final String source;
  int _at = 1; // After the `=`.

  static final RegExp _number = RegExp(r'(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?');
  // Excel writes `#REF!A1` where a formula names a cell of a deleted sheet.
  static final RegExp _error = RegExp(
    r'(#(?:DIV/0!|N/A|VALUE!|NAME\?|NUM!|CYCLE!|ERROR!|REF!))(?:(?<=REF!)[$A-Z0-9]+(?::[$A-Z0-9]+)?)?',
    caseSensitive: false,
  );

  List<_Token> tokens() {
    final tokens = <_Token>[];
    do {
      tokens.add(_next());
    } while (tokens.last.kind != _TokenKind.end);
    return tokens;
  }

  _Token _next() {
    while (_at < source.length && _isSpace(source.codeUnitAt(_at))) {
      _at++;
    }
    final start = _at;
    if (start == source.length) return _Token(_TokenKind.end, start, start);
    final unit = source.codeUnitAt(start);
    if (unit == 0x22) return _quoted(_TokenKind.text, unit);
    if (unit == 0x27) return _quoted(_TokenKind.sheet, unit);
    if (_isDigit(unit) || (unit == 0x2e && start + 1 < source.length && _isDigit(source.codeUnitAt(start + 1)))) {
      return _matched(_TokenKind.number, _number);
    }
    if (unit == 0x23) return _matched(_TokenKind.error, _error);
    if (unit == 0x5b || _isWord(unit)) return _word();
    if (!'+-*/^&%=<>(),:!'.contains(source[start])) throw const _Unreadable();
    final two = start + 1 < source.length ? source.substring(start, start + 2) : '';
    _at += two == '<=' || two == '>=' || two == '<>' ? 2 : 1;
    return _Token(_TokenKind.symbol, start, _at, source.substring(start, _at));
  }

  _Token _matched(_TokenKind kind, RegExp pattern) {
    final match = pattern.matchAsPrefix(source, _at);
    if (match == null) throw const _Unreadable();
    final start = _at;
    _at = match.end;
    return _Token(kind, start, _at, match[match.groupCount]!);
  }

  _Token _quoted(_TokenKind kind, int quote) {
    final start = _at++;
    final text = StringBuffer();
    var from = _at;
    while (true) {
      final close = source.indexOf(String.fromCharCode(quote), _at);
      if (close < 0) throw const _Unreadable();
      text.write(source.substring(from, close));
      _at = close + 1;
      if (_at == source.length || source.codeUnitAt(_at) != quote) break;
      // A doubled quote is one quote: the next piece starts with it.
      from = _at++;
    }
    return _Token(kind, start, _at, text.toString());
  }

  _Token _word() {
    final start = _at;
    if (source.codeUnitAt(start) == 0x5b) {
      // `[1]Sheet1!A1`: another workbook's sheet.
      final close = source.indexOf(']', start);
      if (close < 0) throw const _Unreadable();
      _at = close + 1;
    }
    while (_at < source.length && _isWord(source.codeUnitAt(_at))) {
      _at++;
    }
    return _Token(_TokenKind.word, start, _at, source.substring(start, _at));
  }

  static bool _isSpace(int unit) => unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d;

  static bool _isDigit(int unit) => unit >= 0x30 && unit <= 0x39;

  /// Letters, digits, `_`, `.`, `$` and everything past ASCII but the
  /// no-break space.
  static bool _isWord(int unit) =>
      _isDigit(unit) ||
      (unit >= 0x41 && unit <= 0x5a) ||
      (unit >= 0x61 && unit <= 0x7a) ||
      unit == 0x5f ||
      unit == 0x2e ||
      unit == 0x24 ||
      (unit >= 0x80 && unit != 0xa0);
}

final class _Parser {
  _Parser(this.source) : _tokens = _Lexer(source).tokens();

  final String source;
  final List<_Token> _tokens;
  int _at = 0;
  int _depth = 0;

  final List<FormulaReference> _references = [];
  final List<FormulaCall> _calls = [];
  final List<String> _unknown = [];

  static final RegExp _cell = RegExp(r'^(\$?)([A-Za-z]{1,3})(\$?)(\d+)$');
  static final RegExp _column = RegExp(r'^(\$?)([A-Za-z]{1,3})$');

  Formula parse() {
    final root = _expression();
    if (_token.kind != _TokenKind.end) throw const _Unreadable();
    return Formula._(
      source,
      root,
      List.unmodifiable(_references),
      List.unmodifiable(_calls),
      List.unmodifiable(_unknown),
    );
  }

  _Token get _token => _tokens[_at];

  bool _isSymbol(String symbol) => _token.kind == _TokenKind.symbol && _token.text == symbol;

  bool _take(String symbol) {
    if (!_isSymbol(symbol)) return false;
    _at++;
    return true;
  }

  void _expect(String symbol) {
    if (!_take(symbol)) throw const _Unreadable();
  }

  FormulaNode _expression([int precedence = 0]) {
    if (precedence > BinaryOperator.power.precedence) return _operand();
    final first = _expression(precedence + 1);
    final rest = <({BinaryOperator operator, FormulaNode operand})>[];
    for (var operator = _operator(precedence); operator != null; operator = _operator(precedence)) {
      _at++;
      rest.add((operator: operator, operand: _expression(precedence + 1)));
    }
    return rest.isEmpty ? first : ChainNode(first, rest);
  }

  BinaryOperator? _operator(int precedence) {
    if (_token.kind != _TokenKind.symbol) return null;
    for (final operator in BinaryOperator.values) {
      if (operator.precedence == precedence && operator.symbol == _token.text) return operator;
    }
    return null;
  }

  FormulaNode _operand() {
    var signs = 0;
    var minuses = 0;
    while (_isSymbol('+') || _isSymbol('-')) {
      if (_token.text == '-') minuses++;
      signs++;
      _at++;
    }
    var node = _primary();
    if (signs > 0) node = SignNode(node, numeric: minuses > 0, negative: minuses.isOdd);
    var percents = 0;
    while (_take('%')) {
      percents++;
    }
    return percents == 0 ? node : PercentNode(node, percents);
  }

  FormulaNode _primary() {
    final token = _token;
    _at++;
    switch (token.kind) {
      case _TokenKind.number:
        return LiteralNode(CellValue.number(double.parse(token.text)));
      case _TokenKind.text:
        return LiteralNode(TextValue(token.text));
      case _TokenKind.error:
        return LiteralNode(ErrorValue(FormulaError.tryParse(token.text.toUpperCase())!));
      case _TokenKind.sheet:
        return _qualified(token);
      case _TokenKind.word:
        if (_isSymbol('!')) return _qualified(token);
        if (_isSymbol('(')) return _call(token);
        return _name(token);
      case _TokenKind.symbol:
        if (token.text != '(') throw const _Unreadable();
        _open();
        final inner = _expression();
        _expect(')');
        _depth--;
        return inner;
      case _TokenKind.end:
        throw const _Unreadable();
    }
  }

  void _open() {
    if (++_depth > FormulaLimits.nesting) throw const _Unreadable();
  }

  FormulaNode _call(_Token name) {
    _open();
    _expect('(');
    final arguments = <FormulaNode>[];
    if (!_isSymbol(')')) {
      do {
        if (arguments.length == FormulaLimits.arguments) throw const _Unreadable();
        arguments.add(_isSymbol(',') || _isSymbol(')') ? const EmptyNode() : _expression());
      } while (_take(','));
    }
    _expect(')');
    _depth--;
    final function = sheetFunctions[name.text.toUpperCase()];
    if (function == null) _unknown.add(name.text);
    final call = FormulaCall(name.text.toUpperCase(), name.start, function, List.unmodifiable(arguments));
    _calls.add(call);
    return call;
  }

  /// A word that is no call and has no sheet before it.
  FormulaNode _name(_Token token) {
    final reference = _reference(token);
    if (reference != null) return reference;
    switch (token.text.toUpperCase()) {
      case 'TRUE':
        return const LiteralNode(BooleanValue(true));
      case 'FALSE':
        return const LiteralNode(BooleanValue(false));
    }
    if (token.text.startsWith('[')) throw const _Unreadable();
    _unknown.add(token.text);
    return const LiteralNode(ErrorValue(FormulaError.name));
  }

  /// A reference after its sheet's name.
  FormulaNode _qualified(_Token sheet) {
    _expect('!');
    final token = _token;
    _at++;
    if (token.kind == _TokenKind.error && token.text.toUpperCase() == FormulaError.reference.code) {
      return const LiteralNode(ErrorValue(FormulaError.reference));
    }
    final reference = token.kind == _TokenKind.word ? _reference(token, sheet) : null;
    if (reference == null) throw const _Unreadable();
    return reference;
  }

  /// The reference that starts at [token]: a cell, or a range when `:`
  /// follows. Null if the word is no reference.
  FormulaNode? _reference(_Token token, [_Token? sheet]) {
    final isRange = _isSymbol(':');
    final isCell = _cell.hasMatch(token.text);
    if (!isCell && !(isRange && _column.hasMatch(token.text))) return null;
    final first = _point(token);
    ReferencePoint? last;
    if (isRange) {
      _at++;
      final other = _token;
      _at++;
      if (other.kind != _TokenKind.word || !(isCell ? _cell : _column).hasMatch(other.text)) throw const _Unreadable();
      last = _point(other);
    }
    if (first == null || (isRange && last == null)) return const LiteralNode(ErrorValue(FormulaError.reference));
    final reference = sheet == null
        ? FormulaReference(first, last)
        : FormulaReference(first, last, sheet: sheet.text, sheetStart: sheet.start, sheetEnd: sheet.end);
    _references.add(reference);
    return reference;
  }

  /// Null when the point is outside a sheet.
  ReferencePoint? _point(_Token token) {
    final match = _cell.firstMatch(token.text) ?? _column.firstMatch(token.text)!;
    var column = 0;
    for (final unit in match[2]!.toUpperCase().codeUnits) {
      column = column * 26 + unit - 0x40;
    }
    if (column > maxColumns) return null;
    if (match.groupCount == 2) {
      return ReferencePoint(token.start, token.end, column - 1, null, match[1]!.isNotEmpty, false);
    }
    // A row too long for an int is out of range too.
    final row = int.tryParse(match[4]!) ?? 0;
    if (row < 1 || row > maxRows) return null;
    return ReferencePoint(token.start, token.end, column - 1, row - 1, match[1]!.isNotEmpty, match[3]!.isNotEmpty);
  }
}
