// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Every cap of a Collection box.
final class CollectionLimits {
  const CollectionLimits({
    this.encodedBytes = 2 * 1024 * 1024,
    this.records = 10000,
    this.fields = 60,
    this.views = 20,
    this.choices = 200,
    this.textLength = 32767,
    this.rules = 20,
    this.sorts = 3,
  });

  /// The most UTF-8 bytes of the box's encoded data.
  final int encodedBytes;

  final int records;
  final int fields;
  final int views;

  /// The most choices of one field.
  final int choices;

  /// The most characters (UTF-16 code units) in a value's text.
  final int textLength;

  /// The most filter rules, and sort fields, of one view.
  final int rules;
  final int sorts;

  /// The most characters in the name of a field, a choice or a view.
  static const int nameLength = 100;

  static const int unitLength = 12;
}

/// `10,000`.
String groupedCount(int count) => count.toString().replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

/// What stopped a command.
enum CollectionRefusalReason {
  tooLarge,
  tooManyRecords,
  tooManyFields,
  tooManyViews,
  tooManyChoices,
  tooManyRules,
  tooManySorts,
  textTooLong,
  badName,
  badChoiceName,
  fieldNameTaken,
  choiceNameTaken,
  viewNameTaken,
  badUnit,
  lastField,
  lastView,

  // Typed text that doesn't fit its field.
  notANumber,
  notADate,
  notACheckbox,
  notAnAddress,
  notAPage,
  noSuchChoice,

  /// The value isn't one this version reads.
  unreadable,

  /// The field's type is from a newer version, so it can't be changed.
  unknownType,

  /// A paste has more columns than there are fields.
  tooManyColumns,

  /// What the command names isn't there any more.
  gone,
}

/// The notice for [reason], naming the limit.
String collectionRefusalMessage(CollectionRefusalReason reason, CollectionLimits limits) => switch (reason) {
  CollectionRefusalReason.tooLarge => 'A Collection box holds ${_size(limits.encodedBytes)} of data.',
  CollectionRefusalReason.tooManyRecords => 'A Collection box holds ${groupedCount(limits.records)} records.',
  CollectionRefusalReason.tooManyFields => 'A Collection box holds ${limits.fields} fields.',
  CollectionRefusalReason.tooManyViews => 'A Collection box holds ${limits.views} views.',
  CollectionRefusalReason.tooManyChoices => 'A field holds ${limits.choices} choices.',
  CollectionRefusalReason.tooManyRules => 'A filter holds ${limits.rules} rules.',
  CollectionRefusalReason.tooManySorts => 'A view sorts by ${limits.sorts} fields at most.',
  CollectionRefusalReason.textTooLong => 'A value holds ${groupedCount(limits.textLength)} characters.',
  CollectionRefusalReason.badName => 'A name has 1 to ${CollectionLimits.nameLength} characters on one line.',
  CollectionRefusalReason.badChoiceName =>
    'A choice has 1 to ${CollectionLimits.nameLength} characters on one line, and no semicolon.',
  CollectionRefusalReason.fieldNameTaken => 'Another field has that name.',
  CollectionRefusalReason.choiceNameTaken => 'Another choice has that name.',
  CollectionRefusalReason.viewNameTaken => 'Another view has that name.',
  CollectionRefusalReason.badUnit => 'A unit has at most ${CollectionLimits.unitLength} characters on one line.',
  CollectionRefusalReason.lastField => 'A Collection box keeps at least one field.',
  CollectionRefusalReason.lastView => 'A Collection box keeps at least one view.',
  CollectionRefusalReason.notANumber => 'Type a number as 1234.5.',
  CollectionRefusalReason.notADate => 'Type a date as 2026-12-24.',
  CollectionRefusalReason.notACheckbox => 'Type yes or no.',
  CollectionRefusalReason.notAnAddress => 'Type a web address as example.com or https://example.com.',
  CollectionRefusalReason.notAPage => 'Pick a page, or paste its link.',
  CollectionRefusalReason.noSuchChoice => 'No choice has that name.',
  CollectionRefusalReason.unreadable => 'That is from a newer version of Noted. It can only be cleared.',
  CollectionRefusalReason.unknownType => 'This field is from a newer version of Noted.',
  CollectionRefusalReason.tooManyColumns => 'There are more columns than fields.',
  CollectionRefusalReason.gone => 'The collection changed. Try again.',
};

String _size(int bytes) => bytes % (1024 * 1024) == 0 ? '${bytes ~/ (1024 * 1024)} MB' : '${groupedCount(bytes)} bytes';
