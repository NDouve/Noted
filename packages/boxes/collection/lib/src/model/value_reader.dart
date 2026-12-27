// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show NotedLinkKind, formatFlowDate, parseFlowDate, parseNotedLink;

import 'collection_cell.dart';
import 'collection_data.dart';
import 'collection_limits.dart';
import 'collection_names.dart';

/// Reads texts as the values of one field. It finds, and with [makeChoices]
/// makes, the field's choices.
final class ValueReader {
  ValueReader(
    this.field, {
    this.makeChoices,
    this.typed = false,
    this.pageTitle,
    this.limits = const CollectionLimits(),
  });

  final CollectionField field;

  /// Gives the ids of missing choices; null to make none.
  final ShortIds? makeChoices;

  /// Whether the texts are typed: a number may have leading zeros.
  final bool typed;

  /// The title of a page by its id, or null when it isn't known.
  final String? Function(String page)? pageTitle;

  final CollectionLimits limits;

  /// The choices made so far, in the order they were met.
  final List<CollectionChoice> made = [];

  /// The names that became a choice whose name differs in case.
  final Set<String> merged = {};

  final Map<String, CollectionChoice> _madeByName = {};

  /// [field] with the choices made so far.
  CollectionField get fieldNow => made.isEmpty ? field : field.copyWith(choices: [...field.choices, ...made]);

  /// The value [text] is; a blank for an empty one, and null when it doesn't
  /// fit the field.
  CollectionCell? read(String text) {
    if (text.isEmpty) return const BlankCell();
    final trimmed = text.trim();
    switch (field.type) {
      case CollectionFieldType.text || CollectionFieldType.longText:
        return TextCell(text);
      case CollectionFieldType.number:
        final number = readNumber(trimmed, unit: field.unit, leadingZeros: typed);
        return number == null ? null : NumberCell(number);
      case CollectionFieldType.date:
        final date = readDate(trimmed);
        return date == null ? null : DateCell(date);
      case CollectionFieldType.checkbox:
        final flag = readCheckbox(trimmed);
        return flag == null ? null : CheckboxCell(flag);
      case CollectionFieldType.url:
        return webAddress(trimmed) == null ? null : TextCell(trimmed);
      case CollectionFieldType.page:
        final link = parseNotedLink(trimmed);
        return link?.kind == NotedLinkKind.page ? PageCell(link!.id, pageTitle?.call(link.id) ?? '') : null;
      case CollectionFieldType.choice:
        final found = _find([trimmed]);
        return found == null ? null : ChoicesCell.single(found.single);
      case CollectionFieldType.choices:
        final names = [
          for (final part in text.split(';'))
            if (part.trim() case final name when name.isNotEmpty) name,
        ];
        final found = names.isEmpty ? null : _find(names);
        return found == null ? null : ChoicesCell(found);
      case null:
        return null;
    }
  }

  /// [read], or the text itself as a kept text.
  CollectionCell readOrKeep(String text) => read(text) ?? KeptCell(text);

  // The choices called [names], each once; null when one is missing and can't
  // be made. Then none is made.
  List<CollectionChoice>? _find(List<String> names) {
    CollectionChoice? there(String name) => field.choiceNamed(name) ?? _madeByName[foldCase(name)];
    final missing = <String, String>{};
    for (final name in names) {
      if (there(name) != null) continue;
      if (makeChoices == null || !isChoiceName(name)) return null;
      missing.putIfAbsent(foldCase(name), () => name);
    }
    if (missing.isNotEmpty && field.choices.length + made.length + missing.length > limits.choices) return null;
    missing.forEach((folded, name) {
      final choice = CollectionChoice(id: makeChoices!.next(), name: name);
      made.add(choice);
      _madeByName[folded] = choice;
    });
    final found = <CollectionChoice>{};
    for (final name in names) {
      final choice = there(name)!;
      if (choice.name != name) merged.add(name);
      found.add(choice);
    }
    return found.toList();
  }

  /// What to say when a typed text doesn't fit.
  CollectionRefusalReason get misfit => switch (field.type) {
    CollectionFieldType.number => CollectionRefusalReason.notANumber,
    CollectionFieldType.date => CollectionRefusalReason.notADate,
    CollectionFieldType.checkbox => CollectionRefusalReason.notACheckbox,
    CollectionFieldType.url => CollectionRefusalReason.notAnAddress,
    CollectionFieldType.page => CollectionRefusalReason.notAPage,
    CollectionFieldType.choice || CollectionFieldType.choices => CollectionRefusalReason.noSuchChoice,
    CollectionFieldType.text || CollectionFieldType.longText || null => CollectionRefusalReason.unreadable,
  };
}

final RegExp _number = RegExp(r'^([+-]?)(\d+|\d{1,3}(?:,\d{3})+)?(?:\.(\d*))?$');

/// The number [text] spells, a [unit] after it left out; null when it isn't
/// one, and when a number would lose something of it: a leading zero, or a
/// digit past the 15th.
num? readNumber(String text, {String? unit, bool leadingZeros = false}) {
  final read = _readNumber(text, leadingZeros);
  if (read != null || unit == null || !text.endsWith(unit)) return read;
  return _readNumber(text.substring(0, text.length - unit.length).trimRight(), leadingZeros);
}

num? _readNumber(String text, bool leadingZeros) {
  if (text.length > 64) return null;
  final match = _number.firstMatch(text);
  if (match == null) return null;
  final whole = (match[2] ?? '').replaceAll(',', ''), fraction = match[3] ?? '';
  if (whole.isEmpty && fraction.isEmpty) return null;
  if (!leadingZeros && whole.length > 1 && whole.startsWith('0')) return null;
  if ('$whole$fraction'.replaceFirst(RegExp('^0+'), '').length > 15) return null;
  final size = double.parse('${whole.isEmpty ? '0' : whole}.${fraction}0');
  return size == 0 ? 0 : (NumberCell(match[1] == '-' ? -size : size).json! as num);
}

final RegExp _importedNumber = RegExp(r'^(?!-0(?:\.0*)?$)-?(?:0|[1-9]\d*)(?:\.\d+)?$');

/// The number a field of an imported file spells in plain digits; null for
/// anything a number would write differently, zeros at the end of a decimal
/// aside.
num? readImportedNumber(String text) => _importedNumber.hasMatch(text) ? readNumber(text) : null;

const List<String> _months = [
  'january', 'february', 'march', 'april', 'may', 'june', //
  'july', 'august', 'september', 'october', 'november', 'december',
];

final RegExp _dayFirst = RegExp(r'^(\d{1,2}) ([A-Za-z]{3,9}) (\d{4})$');
final RegExp _monthFirst = RegExp(r'^([A-Za-z]{3,9}) (\d{1,2}), (\d{4})$');

/// [text] as `2026-12-24`: written so, as `24 Dec 2026` or as `Dec 24, 2026`.
/// Null for anything else; `1/2/26` can be two dates.
String? readDate(String text) {
  if (parseFlowDate(text) != null) return text;
  final (day, month, year) = switch ((_dayFirst.firstMatch(text), _monthFirst.firstMatch(text))) {
    (final match?, _) => (match[1]!, match[2]!, match[3]!),
    (_, final match?) => (match[2]!, match[1]!, match[3]!),
    _ => ('', '', ''),
  };
  if (day.isEmpty) return null;
  final name = month.toLowerCase();
  final at = _months.indexWhere((full) => name == full || name == full.substring(0, 3));
  if (at < 0) return null;
  final days = parseFlowDate('$year-${'${at + 1}'.padLeft(2, '0')}-${day.padLeft(2, '0')}');
  return days == null ? null : formatFlowDate(days);
}

bool? readCheckbox(String text) => switch (text.toLowerCase()) {
  'yes' || 'true' => true,
  'no' || 'false' => false,
  _ => null,
};

// A host's last label has a letter, so 3.14 is none.
final RegExp _host = RegExp(
  r'^[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)*\.(?=[^./:?#]*\p{L})[\p{L}\p{N}-]+(?::\d+)?(?:[/?#]\S*)?$',
  unicode: true,
);

/// The `http` or `https` address [text] is, one that is only a host name with
/// `https` before it; null for anything else.
Uri? webAddress(String text) {
  if (text.contains(RegExp(r'\s'))) return null;
  final uri = Uri.tryParse(_host.hasMatch(text) ? 'https://$text' : text);
  return uri != null && (uri.isScheme('http') || uri.isScheme('https')) && uri.host.isNotEmpty ? uri : null;
}
