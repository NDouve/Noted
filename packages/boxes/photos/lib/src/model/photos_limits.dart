// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show embedLimitBytes;

import 'photos_text.dart';

/// Every cap of a Photo comparison box.
abstract final class PhotosLimits {
  static const int photos = 200;
  static const int marksOnPhoto = 200;
  static const int marks = 2000;

  /// The most points of one outline.
  static const int outlinePoints = 1000;

  /// The most points of all marks together.
  static const int points = 30000;

  /// The most followed marks.
  static const int tracks = 100;

  // The most characters (UTF-16 code units) of a text.
  static const int captionLength = 500;
  static const int labelLength = 200;
  static const int nameLength = 100;

  /// The most UTF-8 bytes of the encoded data, embedded photos left out.
  static const int encodedBytes = 1024 * 1024;

  /// The most bytes of embedded photos together.
  static const int embeddedBytes = embedLimitBytes;

  static const int fileBytes = 50 * 1024 * 1024;

  /// The most pixels of a photo.
  static const int pixels = 100 * 1000 * 1000;

  /// The highest number of a pin.
  static const int pinNumber = 9999;

  /// How far apart the points of a scale are at least, in pixels.
  static const double scalePixels = 2;

  /// The most a scale's length can be, in meters.
  static const double scaleMeters = 100 * 1000;

  /// How far apart the points of a line-up are at least on each photo, in
  /// pixels.
  static const double alignPixels = 10;

  static const double alignScaleLeast = 0.05;
  static const double alignScaleMost = 20;

  /// How far from the frame's corner a point in it may be.
  static const double frameCoordinate = 1000 * 1000;
}

/// Why an edit changed nothing, or why a photo wasn't added.
enum PhotosRefusalReason {
  tooManyPhotos,
  tooManyMarksOnPhoto,
  tooManyMarks,
  tooManyOutlinePoints,
  tooManyPoints,
  tooManyTracks,
  tooLarge,

  /// The data holds a number JSON can't write.
  unwritable,

  // Of a photo to add.
  fileTooLarge,
  tooManyPixels,
  invalidPhoto,

  /// The box has a photo with the same content.
  duplicate,

  /// Embedded photos would be over their total: this one fits when its file is
  /// in the folder.
  embedTotal,

  /// The item isn't in the box.
  notFound,

  /// This version can't use the item.
  unusableItem,

  /// An item with the same id would take the deleted one's place.
  repeatedId,

  invalidCaption,
  invalidLabel,

  /// A text mark without a text.
  emptyText,
  invalidName,
  invalidNumber,

  /// The mark is no pin.
  notAPin,

  /// The points aren't as many as the kind of mark has.
  invalidPoints,

  /// A line or an outline without a length.
  noLength,
  outsidePhoto,

  scaleTooShort,
  invalidLength,

  // Lining up.
  samePhoto,
  invalidPairs,
  pointsTooClose,
  scaleOutOfRange,
  outsideFrame,

  /// Neither photo is lined up, and others are.
  notInFrame,

  /// Both photos are the frame.
  twoFrames,

  /// Only a line or an outline is followed.
  notMeasured,

  /// Another mark on the photo follows it.
  alreadyFollowed,
}

/// The notice for [reason], naming the limit.
String photosRefusalMessage(PhotosRefusalReason reason) => switch (reason) {
  PhotosRefusalReason.tooManyPhotos => 'A box holds ${groupedCount(PhotosLimits.photos)} photos.',
  PhotosRefusalReason.tooManyMarksOnPhoto => 'A photo holds ${groupedCount(PhotosLimits.marksOnPhoto)} marks.',
  PhotosRefusalReason.tooManyMarks => 'A box holds ${groupedCount(PhotosLimits.marks)} marks.',
  PhotosRefusalReason.tooManyOutlinePoints =>
    'An outline has up to ${groupedCount(PhotosLimits.outlinePoints)} points.',
  PhotosRefusalReason.tooManyPoints => 'The marks of a box have up to ${groupedCount(PhotosLimits.points)} points.',
  PhotosRefusalReason.tooManyTracks => 'A box holds ${groupedCount(PhotosLimits.tracks)} followed marks.',
  PhotosRefusalReason.tooLarge =>
    'A box holds ${PhotosLimits.encodedBytes ~/ (1024 * 1024)} MB of data beside its photos.',
  PhotosRefusalReason.unwritable => 'This box holds a number that can\'t be saved. Remove what can\'t be saved first.',
  PhotosRefusalReason.fileTooLarge => 'A photo is up to ${PhotosLimits.fileBytes ~/ (1024 * 1024)} MB.',
  PhotosRefusalReason.tooManyPixels => 'A photo has up to ${PhotosLimits.pixels ~/ 1000000} megapixels.',
  PhotosRefusalReason.invalidPhoto => 'The photo can\'t be read.',
  PhotosRefusalReason.duplicate => 'The photo is here already.',
  PhotosRefusalReason.embedTotal =>
    'Embedded photos take up to ${PhotosLimits.embeddedBytes ~/ (1024 * 1024)} MB together.',
  PhotosRefusalReason.notFound => 'The item isn\'t here any more.',
  PhotosRefusalReason.unusableItem => 'This item can\'t be shown, so it can\'t be changed. It can be deleted.',
  PhotosRefusalReason.repeatedId => 'Another item has the same id. Delete that one, which can\'t be shown, first.',
  PhotosRefusalReason.invalidCaption => 'A caption is up to ${PhotosLimits.captionLength} characters on one line.',
  PhotosRefusalReason.invalidLabel => 'A label is up to ${PhotosLimits.labelLength} characters on one line.',
  PhotosRefusalReason.emptyText => 'Type a text.',
  PhotosRefusalReason.invalidName => 'Type 1 to ${PhotosLimits.nameLength} characters on one line.',
  PhotosRefusalReason.invalidNumber => 'Type a number from 1 to ${groupedCount(PhotosLimits.pinNumber)}.',
  PhotosRefusalReason.notAPin => 'Only a pin has a number.',
  PhotosRefusalReason.invalidPoints => 'The mark needs another point.',
  PhotosRefusalReason.noLength => 'Pick two different points.',
  PhotosRefusalReason.outsidePhoto => 'That is outside the photo.',
  PhotosRefusalReason.scaleTooShort => 'Pick two points at least ${PhotosLimits.scalePixels.toInt()} pixels apart.',
  PhotosRefusalReason.invalidLength =>
    'Type a length above 0 and up to ${PhotosLimits.scaleMeters ~/ 1000} km, such as 30 cm or 1\' 6".',
  PhotosRefusalReason.samePhoto => 'Pick two different photos.',
  PhotosRefusalReason.invalidPairs => 'Mark 2 or 3 places on both photos.',
  PhotosRefusalReason.pointsTooClose =>
    'Pick places at least ${PhotosLimits.alignPixels.toInt()} pixels apart on each photo.',
  PhotosRefusalReason.scaleOutOfRange =>
    'One photo would be over ${PhotosLimits.alignScaleMost.toInt()} times as large as the other. Check the places.',
  PhotosRefusalReason.outsideFrame => 'The photos are too far apart to line up. Check the places.',
  PhotosRefusalReason.notInFrame => 'Line one of these up with a lined-up photo first.',
  PhotosRefusalReason.twoFrames => 'The others are lined up with both of these. Reset one of them first.',
  PhotosRefusalReason.notMeasured => 'Only a line or an outline can be followed.',
  PhotosRefusalReason.alreadyFollowed => 'Another mark on this photo is followed under that name.',
};
