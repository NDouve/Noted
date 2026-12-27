// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_cell.dart';
import 'collection_data.dart';
import 'collection_limits.dart';

int _choices(CollectionField field) => field.choices.length;
int _rules(CollectionView view) => view.filter?.rules.length ?? 0;
int _sorts(CollectionView view) => view.sort.length;

/// The cap [after] is over and grew past from [before], or null.
///
/// The time of a record's change isn't growth: a box over the cap takes an
/// edit that makes a value no longer.
CollectionRefusalReason? overCap(CollectionData before, CollectionData after, CollectionLimits limits) {
  bool over(int now, int most, int old) => now > most && now > old;
  if (over(after.records.length, limits.records, before.records.length)) return CollectionRefusalReason.tooManyRecords;
  if (over(after.fields.length, limits.fields, before.fields.length)) return CollectionRefusalReason.tooManyFields;
  if (over(after.views.length, limits.views, before.views.length)) return CollectionRefusalReason.tooManyViews;
  for (final field in after.fields) {
    if (_choices(field) <= limits.choices) continue;
    final old = before.field(field.id);
    if (old == null || _choices(field) > _choices(old)) return CollectionRefusalReason.tooManyChoices;
  }
  for (final view in after.views) {
    final old = before.view(view.id);
    if (over(_rules(view), limits.rules, old == null ? 0 : _rules(old))) return CollectionRefusalReason.tooManyRules;
    if (over(_sorts(view), limits.sorts, old == null ? 0 : _sorts(old))) return CollectionRefusalReason.tooManySorts;
  }
  return after.bytes > limits.encodedBytes && after.contentBytes > before.contentBytes
      ? CollectionRefusalReason.tooLarge
      : null;
}

/// The first cap [data] is over, or null.
CollectionRefusalReason? firstCapOver(CollectionData data, CollectionLimits limits) {
  if (overCap(CollectionData(), data, limits) case final reason?) return reason;
  for (final field in data.fields) {
    if (field.name.length > CollectionLimits.nameLength) return CollectionRefusalReason.badName;
    if ((field.unit?.length ?? 0) > CollectionLimits.unitLength) return CollectionRefusalReason.badUnit;
    if (field.choices.any((choice) => choice.name.length > CollectionLimits.nameLength)) {
      return CollectionRefusalReason.badChoiceName;
    }
  }
  if (data.views.any((view) => view.name.length > CollectionLimits.nameLength)) return CollectionRefusalReason.badName;
  for (final record in data.records) {
    for (final field in data.fields) {
      if (!record.values.containsKey(field.id)) continue;
      final cell = cellOf(field, record);
      if ((cell is TextCell || cell is KeptCell) && cell.text.length > limits.textLength) {
        return CollectionRefusalReason.textTooLong;
      }
    }
  }
  return null;
}
