// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_sheet/sheet_model.dart';

import 'excel_number_format.dart';
import 'mini_xml.dart';

final RegExp _escape = RegExp('_x([0-9A-Fa-f]{4})_');

/// The text of an Excel string, where `_xHHHH_` is that character.
String excelText(String text) => text.contains('_x')
    ? text.replaceAllMapped(_escape, (match) => String.fromCharCode(int.parse(match[1]!, radix: 16)))
    : text;

/// Whether an XML boolean says yes; [absent] when it isn't there.
bool xmlFlag(String? value, {bool absent = false}) =>
    value == null ? absent : value == '1' || value == 'true' || value == 'on';

/// A cell format of a workbook.
final class XlsxStyle {
  const XlsxStyle({this.style, this.number = const ExcelNumberFormat(null), this.code, this.hasMore = false});

  /// What a Sheet box has of it; null for a plain cell.
  final SheetStyle? style;
  final ExcelNumberFormat number;

  /// The code of [number]; null if the file has none for it.
  final String? code;

  /// Whether it has colours, borders, a font or the like, which the box
  /// doesn't.
  final bool hasMore;
}

typedef _Font = ({bool bold, String rest});

typedef _Format = ({int number, int font, int fill, int border, SheetAlignment? alignment, bool more});

/// `xl/styles.xml`, read as it comes: a file may have tens of thousands of
/// formats.
final class XlsxStyles implements XmlHandler {
  final Map<int, String> _codes = {};
  final List<_Font> _fonts = [];
  final List<bool> _fills = [];
  final List<bool> _borders = [];
  final List<_Format> _formats = [];
  final Map<int, XlsxStyle> _made = {};

  final List<String> _path = [];
  bool _bold = false;
  final StringBuffer _rest = StringBuffer();
  bool _drawn = false;
  _Format? _format;

  /// The cell format [index]; null if the file has none.
  XlsxStyle? at(int index) {
    if (index < 0 || index >= _formats.length) return null;
    return _made[index] ??= _make(_formats[index]);
  }

  XlsxStyle _make(_Format format) {
    T? of<T>(List<T> list, int index) => index >= 0 && index < list.length ? list[index] : null;
    final font = of(_fonts, format.font);
    final number = excelNumberFormat(format.number, _codes[format.number]);
    var style = styleWithBold(null, font?.bold ?? false);
    style = styleWithAlignment(style, format.alignment);
    if (number.format != null) style = styleWithFormat(style, number.format);
    return XlsxStyle(
      style: style,
      number: number,
      code: excelFormatCode(format.number, _codes[format.number]),
      hasMore:
          format.more ||
          (font != null && font.rest != _fonts.first.rest) ||
          (of(_fills, format.fill) ?? false) ||
          (of(_borders, format.border) ?? false),
    );
  }

  @override
  void start(String name, Map<String, String> attributes) {
    _path.add(name);
    if (_path.length < 3) return;
    final item = _path.length == 3;
    switch (_path[1]) {
      case 'numFmts':
        final id = int.tryParse(attributes['numFmtId'] ?? ''), code = attributes['formatCode'];
        if (item && id != null && code != null) _codes[id] = excelText(code);
      case 'fonts':
        if (item) {
          _bold = false;
          _rest.clear();
        } else {
          _fontPart(name, attributes);
        }
      case 'fills':
        if (item) {
          _drawn = false;
        } else if (name == 'gradientFill') {
          _drawn = true;
        } else if (name == 'patternFill') {
          _drawn = (attributes['patternType'] ?? 'none') != 'none';
        }
      case 'borders':
        if (item) {
          _drawn = false;
        } else if ((attributes['style'] ?? 'none') != 'none') {
          _drawn = true;
        }
      case 'cellXfs':
        int number(String key) => int.tryParse(attributes[key] ?? '') ?? 0;
        if (item) {
          _format = (
            number: number('numFmtId'),
            font: number('fontId'),
            fill: number('fillId'),
            border: number('borderId'),
            alignment: null,
            more: false,
          );
        } else if (name == 'alignment') {
          _alignment(attributes);
        } else if (name == 'protection') {
          _format = _with(more: true);
        }
    }
  }

  void _fontPart(String name, Map<String, String> attributes) {
    final value = attributes['val'];
    // Set to nothing is the same as not set.
    if (value == '0' || value == 'false' || value == 'none') return;
    switch (name) {
      case 'b':
        _bold = true;
      case 'family' || 'scheme' || 'charset':
        break;
      default:
        _rest.write('$name$attributes;');
    }
  }

  void _alignment(Map<String, String> attributes) {
    final across = attributes['horizontal'] ?? 'general';
    final alignment = SheetAlignment.values.asNameMap()[across];
    bool set(String key) => !const [null, '0', 'false'].contains(attributes[key]);
    _format = _with(
      alignment: alignment,
      more:
          (alignment == null && across != 'general') ||
          !const [null, 'bottom'].contains(attributes['vertical']) ||
          ['wrapText', 'textRotation', 'indent', 'shrinkToFit', 'readingOrder'].any(set),
    );
  }

  _Format _with({SheetAlignment? alignment, required bool more}) {
    final format = _format!;
    return (
      number: format.number,
      font: format.font,
      fill: format.fill,
      border: format.border,
      alignment: alignment ?? format.alignment,
      more: more || format.more,
    );
  }

  @override
  void end(String name) {
    if (_path.length == 3) {
      switch (_path[1]) {
        case 'fonts':
          _fonts.add((bold: _bold, rest: '$_rest'));
        case 'fills':
          // The second fill is a pattern no cell uses; Excel puts it there.
          _fills.add(_drawn);
        case 'borders':
          _borders.add(_drawn);
        case 'cellXfs':
          _formats.add(_format!);
      }
    }
    _path.removeLast();
  }

  @override
  void text(String text) {}
}

/// `xl/sharedStrings.xml`: the texts cells share.
final class XlsxStrings implements XmlHandler {
  final List<XlsxString> _all = [];

  final List<String> _path = [];
  final StringBuffer _text = StringBuffer();
  bool _rich = false, _phonetic = false;

  /// The text [index]; null if the file has none.
  XlsxString? at(int index) => index >= 0 && index < _all.length ? _all[index] : null;

  @override
  void start(String name, Map<String, String> attributes) {
    _path.add(name);
    if (_path.length == 2) {
      _text.clear();
      _rich = _phonetic = false;
    } else if (_path.length == 3) {
      if (name == 'r') _rich = true;
      if (name == 'rPh') _phonetic = true;
    }
  }

  @override
  void end(String name) {
    if (_path.length == 2 && name == 'si') {
      _all.add((text: excelText('$_text'), isRich: _rich, hasPhonetic: _phonetic));
    }
    _path.removeLast();
  }

  @override
  void text(String text) {
    if (_path.length > 2 && _path.last == 't' && _path[2] != 'rPh') _text.write(text);
  }
}

/// A text, whether parts of it have their own style, and whether it says how
/// it is read.
typedef XlsxString = ({String text, bool isRich, bool hasPhonetic});
