// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'model_data_text.dart';

/// The caps of a Model box's saved data (design section 2).
abstract final class ModelDataLimits {
  static const int measurements = 200;

  /// The most part keys in `hidden`.
  static const int hidden = 5000;

  /// The most characters (UTF-16 code units) of the title and of the link.
  static const int titleLength = 200;
  static const int linkLength = 2000;

  /// The most bytes of the picture's PNG, and the most pixels of each side.
  static const int pictureBytes = 64 * 1024;
  static const int pictureSide = 1024;

  /// The most UTF-8 bytes of the box's encoded data, without the bytes of an
  /// embedded file.
  static const int encodedBytes = 1024 * 1024;

  /// The most parts the summary lists, and the most characters of each name.
  static const int summaryParts = 200;
  static const int partNameLength = 100;
}

/// Why an edit changed nothing.
enum ModelRefusalReason {
  titleTooLong,
  tooManyMeasurements,
  tooManyHidden,
  linkTooLong,
  pictureTooLarge,
  tooLarge,

  /// The data holds a number JSON can't write, or would.
  unwritable,

  invalidTitle,

  /// Neither a web address nor a page.
  invalidLink,

  /// A point of a measurement isn't one.
  invalidPoint,

  /// Not an attachment reference that finds a file.
  invalidFile,

  /// The box has a file, which never changes.
  hasFile,

  /// The file says its own unit.
  unitFromFile,

  /// The measurement isn't in the box.
  notFound,

  /// This version can't use the entry.
  unusableEntry,

  /// An entry with the same id would take this one's place.
  repeatedId,

  /// `measurements` holds something else than a list.
  unusableList,

  /// `hidden` holds something else than a list.
  unusableHidden,
}

/// The notice for [reason], naming the limit.
String refusalMessage(ModelRefusalReason reason) => switch (reason) {
  ModelRefusalReason.titleTooLong => 'A title holds ${groupedCount(ModelDataLimits.titleLength)} characters.',
  ModelRefusalReason.tooManyMeasurements => 'A model holds ${groupedCount(ModelDataLimits.measurements)} measurements.',
  ModelRefusalReason.tooManyHidden => 'A model holds ${groupedCount(ModelDataLimits.hidden)} hidden parts.',
  ModelRefusalReason.linkTooLong => 'A link holds ${groupedCount(ModelDataLimits.linkLength)} characters.',
  ModelRefusalReason.pictureTooLarge => 'A picture holds ${ModelDataLimits.pictureBytes ~/ 1024} KB.',
  ModelRefusalReason.tooLarge =>
    'A model holds ${ModelDataLimits.encodedBytes ~/ (1024 * 1024)} MB of data besides its file.',
  ModelRefusalReason.unwritable => 'That would make a number that can\'t be saved.',
  ModelRefusalReason.invalidTitle => 'Type up to ${ModelDataLimits.titleLength} characters on one line.',
  ModelRefusalReason.invalidLink => 'Type an address that starts with http:// or https://, or pick a page.',
  ModelRefusalReason.invalidPoint => 'That point can\'t be measured.',
  ModelRefusalReason.invalidFile => 'That file can\'t be kept in a model.',
  ModelRefusalReason.hasFile => 'This box already has a file.',
  ModelRefusalReason.unitFromFile => 'The unit comes from the file.',
  ModelRefusalReason.notFound => 'That isn\'t in the model any more.',
  ModelRefusalReason.unusableEntry => 'This needs repair. It can only be deleted.',
  ModelRefusalReason.repeatedId => 'Another entry has the same id. Delete that one, which needs repair, first.',
  ModelRefusalReason.unusableList => 'The measurements need repair. Delete them first.',
  ModelRefusalReason.unusableHidden => 'The list of hidden parts needs repair. Delete it first.',
};
