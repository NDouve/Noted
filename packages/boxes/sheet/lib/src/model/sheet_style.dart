// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';

enum SheetAlignment { left, center, right }

enum SheetFormatKind { number, percent, currency, date, datetime }

/// How a cell shows its number or date.
final class SheetNumberFormat {
  const SheetNumberFormat(this.kind, {this.decimals, this.grouping = false, this.currency, this.excelCode});

  /// An Excel format Noted can't show: the value is shown plain.
  const SheetNumberFormat.excel(String this.excelCode)
    : kind = null,
      decimals = null,
      grouping = false,
      currency = null;

  factory SheetNumberFormat._read(Map<Object?, Object?> json) {
    final decimals = json['p'], currency = json['c'], code = json['x'];
    return SheetNumberFormat(
      SheetFormatKind.values.asNameMap()[json['k']],
      decimals: decimals is num && decimals >= 0 && decimals <= maxDecimals && decimals == decimals.truncate()
          ? decimals.toInt()
          : null,
      grouping: json['g'] == true,
      currency: currency is String ? cutText(currency, maxCurrency) : null,
      excelCode: code is String ? code : null,
    );
  }

  static const int maxDecimals = 10;

  /// The most characters in a currency symbol.
  static const int maxCurrency = 4;

  static const Set<String> _keys = {'k', 'p', 'g', 'c', 'x'};

  /// Null for a kind this version doesn't know, and for an [excelCode] alone.
  final SheetFormatKind? kind;

  /// 0 to [maxDecimals]; null for as many as the number has.
  final int? decimals;
  final bool grouping;
  final String? currency;
  final String? excelCode;

  Map<String, Object?> _write(Map<String, Object?> unknown) => {
    if (kind != null) 'k': kind!.name,
    if (decimals != null) 'p': decimals!.clamp(0, maxDecimals),
    if (grouping) 'g': true,
    if (currency != null) 'c': cutText(currency!, maxCurrency),
    'x': ?excelCode,
    ...unknown,
  };
}

/// A cell's style, as stored: keys and values this version doesn't know stay
/// in [json]. Cells share one object for equal styles.
final class SheetStyle {
  SheetStyle._(this.json);

  /// The style [json] holds; null for an empty one. Throws a
  /// [FormatException] if it can't be kept.
  static SheetStyle? fromJson(Map<Object?, Object?> json) => json.isEmpty ? null : SheetStyle._(freezeJsonMap(json));

  static const Set<String> _keys = {'b', 'a', 'n'};

  final Map<String, Object?> json;

  late final bool bold = json['b'] == true;

  /// Null when the value's kind decides.
  late final SheetAlignment? alignment = SheetAlignment.values.asNameMap()[json['a']];

  /// Null for the general format.
  late final SheetNumberFormat? format = switch (json['n']) {
    final Map<Object?, Object?> stored => SheetNumberFormat._read(stored),
    _ => null,
  };

  /// Whether it holds something this version doesn't know, so it is kept even
  /// when no cell uses it.
  late final bool hasUnknown =
      json.keys.any((key) => !_keys.contains(key)) ||
      (json.containsKey('b') && json['b'] is! bool) ||
      (json.containsKey('a') && alignment == null) ||
      switch (json['n']) {
        null => json.containsKey('n'),
        final Map<Object?, Object?> stored =>
          stored.keys.any((key) => !SheetNumberFormat._keys.contains(key)) ||
              (stored.containsKey('k') && format!.kind == null),
        _ => true,
      };

  /// Its UTF-8 bytes as JSON.
  late final int bytes = jsonBytes(json);

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is SheetStyle && other.hashCode == hashCode && jsonEquals(other.json, json);

  @override
  late final int hashCode = jsonHash(json);
}

SheetStyle? _changed(SheetStyle? style, String key, Object? value) {
  final json = {...?style?.json};
  if (value == null) {
    json.remove(key);
  } else {
    json[key] = value;
  }
  return SheetStyle.fromJson(json);
}

/// [style] with another weight; everything else in it stays.
SheetStyle? styleWithBold(SheetStyle? style, bool bold) => _changed(style, 'b', bold ? true : null);

/// [style] with another alignment (null for the value's own).
SheetStyle? styleWithAlignment(SheetStyle? style, SheetAlignment? alignment) => _changed(style, 'a', alignment?.name);

/// [style] with another format (null for the general one). The unknown keys of
/// the old format stay.
SheetStyle? styleWithFormat(SheetStyle? style, SheetNumberFormat? format) {
  final old = style?.json['n'];
  final unknown = {
    if (old is Map)
      for (final MapEntry(:key, :value) in old.entries)
        if (!SheetNumberFormat._keys.contains(key)) key as String: value,
  };
  final json = format?._write(unknown) ?? unknown;
  return _changed(style, 'n', json.isEmpty ? null : json);
}
