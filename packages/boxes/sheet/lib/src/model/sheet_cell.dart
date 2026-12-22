// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../engine/value.dart';
import 'json_value.dart';
import 'sheet_style.dart';

/// What a stored cell holds. It never changes.
final class SheetCell {
  SheetCell._(this.content, this.style, this.unknownStyle, this.cached, this.extra);

  /// A cell, or null when there is nothing to store.
  ///
  /// [cached] is JSON: a text, number or boolean, or an object with the error
  /// in `e`. A blank [content] is none, and a number that isn't finite is text.
  static SheetCell? of({
    CellContent? content,
    SheetStyle? style,
    int? unknownStyle,
    Object? cached,
    Map<String, Object?> extra = const {},
  }) {
    final kept = switch (content) {
      BlankValue() => null,
      NumberValue(:final value) when !value.isFinite => TextValue('$value'),
      _ => content,
    };
    if (kept == null && style == null && unknownStyle == null && cached == null && extra.isEmpty) return null;
    return SheetCell._(kept, style, style == null ? unknownStyle : null, cached, extra);
  }

  /// The value or formula; null for a cell with only a style, and for an
  /// [isOpaque] one.
  final CellContent? content;

  /// Null for a plain cell.
  final SheetStyle? style;

  /// A stored style index with no style. It is written back as it was.
  final int? unknownStyle;

  /// What the imported file showed for a formula Noted can't calculate.
  final Object? cached;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  /// Whether it holds only things this version doesn't know. It is shown as
  /// `?`.
  bool get isOpaque => content == null && (extra.isNotEmpty || cached != null);

  /// Whether it counts as a filled cell. A style alone doesn't.
  bool get isFilled => content != null || isOpaque;

  /// What the formula engine reads. A cell this version can't read is `#N/A`,
  /// so no formula takes it for a blank without a word.
  CellContent? get engineContent => content ?? (isOpaque ? const ErrorValue(FormulaError.notAvailable) : null);

  /// [cached] as text; null if there is none.
  String? get cachedText => switch (cached) {
    null => null,
    final num number => NumberValue(number.toDouble()).text,
    final bool flag => BooleanValue(flag).text,
    final Map<Object?, Object?> error => '${error['e']}',
    final other => '$other',
  };

  /// This cell with another value. Its style and unknown keys stay, and
  /// [cached] goes. Null when nothing is left.
  SheetCell? withContent(CellContent? content) =>
      of(content: content, style: style, unknownStyle: unknownStyle, extra: extra);

  /// This cell with a formula whose references followed a change elsewhere.
  SheetCell withRewritten(String source) => SheetCell._(FormulaContent(source), style, unknownStyle, cached, extra);

  /// This cell with another style; null when nothing is left.
  SheetCell? withStyle(SheetStyle? style) => of(content: content, style: style, cached: cached, extra: extra);

  bool get _isPlain =>
      style == null &&
      unknownStyle == null &&
      cached == null &&
      extra.isEmpty &&
      (content is TextValue || content is NumberValue || content is BooleanValue);

  /// The cell as stored; [styleIndex] gives the place of its style.
  Object? toJson(int Function(SheetStyle style) styleIndex) {
    final scalar = switch (content) {
      TextValue(:final value) => value,
      NumberValue(:final value) => jsonNumber(value),
      BooleanValue(:final value) => value,
      _ => null,
    };
    if (_isPlain) return scalar;
    return {
      'v': ?scalar,
      if (content case final DateValue date) 'd': date.text,
      if (content case ErrorValue(:final error)) 'e': error.code,
      if (content case FormulaContent(:final source)) 'f': source,
      if (style != null) 's': styleIndex(style!) else 's': ?unknownStyle,
      'c': ?cached,
      ...extra,
    };
  }

  /// The UTF-8 bytes of [toJson], without the digits of a [style]'s index.
  late final int bytes = _bytes();

  int _bytes() {
    final value = switch (content) {
      TextValue(:final value) => jsonTextBytes(value),
      NumberValue(:final value) => '${jsonNumber(value)}'.length,
      BooleanValue(:final value) => value ? 4 : 5,
      DateValue(:final text) || ErrorValue(:final text) => text.length + 2,
      FormulaContent(:final source) => jsonTextBytes(source),
      _ => 0,
    };
    if (_isPlain) return value;
    // Each key is `"v":` and a comma; the braces make up for one comma.
    var bytes = 1 + (content == null ? 0 : value + 5);
    if (style != null) bytes += 5;
    if (unknownStyle != null) bytes += 5 + '$unknownStyle'.length;
    if (cached != null) bytes += 5 + jsonBytes(cached);
    if (extra.isNotEmpty) bytes += jsonBytes(extra) - 1;
    return bytes;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SheetCell &&
          other.content == content &&
          other.style == style &&
          other.unknownStyle == unknownStyle &&
          jsonEquals(other.cached, cached) &&
          jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(content, style, unknownStyle);
}
