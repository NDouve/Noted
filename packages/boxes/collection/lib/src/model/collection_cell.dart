// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show notedPageLink, parseFlowDate, parseNotedLink;

import 'collection_data.dart';
import 'json_value.dart';

/// Stands for no stored value where a JSON null could be one.
const Object noValue = _NoValue();

final class _NoValue {
  const _NoValue();
}

/// How many values were read, all boxes together, for the tests that count
/// reads.
int cellReads = 0;

/// The value of a record in one field.
sealed class CollectionCell {
  const CollectionCell();

  /// What the cell shows; empty for a blank.
  String get text;

  /// The text that a copy, a CSV file and a type change take: [text], and a
  /// page as its address, so that nothing is lost.
  String get plainText => text;

  /// The stored value; [noValue] for a blank.
  Object? get json;

  /// Whether the value can be edited; else it can only be cleared.
  bool get isEditable => true;
}

final class BlankCell extends CollectionCell {
  const BlankCell();

  @override
  String get text => '';

  @override
  Object? get json => noValue;
}

/// A text, a long text or a web address.
final class TextCell extends CollectionCell {
  const TextCell(this.text);

  @override
  final String text;

  @override
  Object? get json => text.isEmpty ? noValue : text;
}

final class NumberCell extends CollectionCell {
  const NumberCell(this.value);

  final num value;

  @override
  String get text => plainDecimal(value);

  @override
  Object? get json => jsonNumber(value);
}

final class DateCell extends CollectionCell {
  const DateCell(this.text);

  /// `2026-12-24`.
  @override
  final String text;

  @override
  Object? get json => text;
}

final class CheckboxCell extends CollectionCell {
  // ignore: avoid_positional_boolean_parameters
  const CheckboxCell(this.isOn);

  final bool isOn;

  @override
  String get text => isOn ? 'Yes' : 'No';

  @override
  Object? get json => isOn;
}

/// The value of a choice field, or of one for several choices.
final class ChoicesCell extends CollectionCell {
  const ChoicesCell(this.choices) : isSingle = false;

  ChoicesCell.single(CollectionChoice choice) : choices = [choice], isSingle = true;

  final List<CollectionChoice> choices;

  /// Whether the field takes one choice.
  final bool isSingle;

  @override
  String get text => choices.map((choice) => choice.name).join('; ');

  @override
  Object? get json => choices.isEmpty
      ? noValue
      : isSingle
      ? choices.single.id
      : [for (final choice in choices) choice.id];
}

final class PageCell extends CollectionCell {
  const PageCell(this.page, this.title);

  /// The page's id.
  final String page;

  /// Its title when it was picked; empty when only its address was given.
  final String title;

  @override
  String get text => title.isEmpty ? plainText : title;

  @override
  String get plainText => notedPageLink(page);

  @override
  Object? get json => {'page': page, 'title': title};
}

/// A kept text: something the field's type can't hold.
final class KeptCell extends CollectionCell {
  const KeptCell(this.text);

  @override
  final String text;

  @override
  Object? get json => {'text': text};
}

/// A value this version doesn't read. It shows `?` and stays as it is.
final class UnreadableCell extends CollectionCell {
  const UnreadableCell(this.json);

  @override
  final Object? json;

  @override
  String get text => '?';

  @override
  bool get isEditable => false;
}

/// The value of [record] in [field].
CollectionCell cellOf(CollectionField field, CollectionRecord record) {
  cellReads++;
  final stored = record.values[field.id];
  return stored == null && !record.values.containsKey(field.id) ? const BlankCell() : readStored(field, stored);
}

/// The [stored] value as [field] has it.
CollectionCell readStored(CollectionField field, Object? stored) {
  final read = switch (field.type) {
    CollectionFieldType.text ||
    CollectionFieldType.longText ||
    CollectionFieldType.url => stored is String ? _text(stored) : null,
    CollectionFieldType.number => stored is num ? NumberCell(stored) : null,
    CollectionFieldType.date => stored is String && parseFlowDate(stored) != null ? DateCell(stored) : null,
    CollectionFieldType.checkbox => stored is bool ? CheckboxCell(stored) : null,
    CollectionFieldType.choice => switch (stored is String ? field.choice(stored) : null) {
      null => null,
      final choice => ChoicesCell.single(choice),
    },
    CollectionFieldType.choices => stored is List ? _choices(field, stored) : null,
    CollectionFieldType.page => stored is Map ? _page(stored) : null,
    null => null,
  };
  if (read != null) return read;
  if (stored is Map && stored['text'] is String) return KeptCell(stored['text']! as String);
  return UnreadableCell(stored);
}

CollectionCell _text(String text) => text.isEmpty ? const BlankCell() : TextCell(text);

CollectionCell? _choices(CollectionField field, List<Object?> ids) {
  if (ids.isEmpty) return const BlankCell();
  final choices = [
    for (final id in ids)
      if (id is String) ?field.choice(id),
  ];
  return choices.length == ids.length ? ChoicesCell(choices) : null;
}

CollectionCell? _page(Map<Object?, Object?> json) {
  final page = json['page'], title = json['title'] ?? '';
  if (page is! String || title is! String) return null;
  return parseNotedLink(notedPageLink(page))?.id == page ? PageCell(page, title) : null;
}

/// The shortest decimal that reads back as [value], without an exponent.
String plainDecimal(num value) {
  if (value == value.truncateToDouble() && value.abs() < 1e21) return jsonNumber(value).toStringAsFixed(0);
  final text = value.toString();
  final e = text.indexOf('e');
  if (e < 0) return text;
  final sign = text.startsWith('-') ? '-' : '';
  final parts = text.substring(sign.length, e).split('.');
  final fraction = parts.length > 1 && parts[1] != '0' ? parts[1] : '';
  final digits = '${parts[0]}$fraction';
  final point = parts[0].length + int.parse(text.substring(e + 1));
  if (point <= 0) return '${sign}0.${'0' * -point}$digits';
  return point >= digits.length
      ? '$sign${digits.padRight(point, '0')}'
      : '$sign${digits.substring(0, point)}.${digits.substring(point)}';
}
