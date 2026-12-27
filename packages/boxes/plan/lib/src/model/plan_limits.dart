// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'plan_data.dart';

/// Every cap of a Plan box.
abstract final class PlanLimits {
  static const int walls = 1000;
  static const int openings = 1000;
  static const int rooms = 500;
  static const int symbols = 2000;
  static const int pins = 200;

  /// The most wall crossings and T-joints.
  static const int crossings = 4000;

  /// The most problems. A stored plan can hold many more than it has items.
  static const int problems = 4000;

  /// The most UTF-8 bytes of the box's encoded data.
  static const int encodedBytes = 1024 * 1024;

  /// The most characters (UTF-16 code units) in a room's name or a symbol's
  /// label.
  static const int textLength = 100;

  /// How far from the origin a coordinate may be, in meters.
  static const double coordinate = 100000;

  /// The shortest wall, in meters.
  static const double wallLength = 0.01;

  static const int decimals = 4;

  /// The most pixels of a tracing image.
  static const int imagePixels = 100 * 1000 * 1000;

  /// The shortest a tracing image's longer side may be, in meters.
  static const double imageLength = 0.01;

  /// The least opacity a tracing image can be given.
  static const double imageOpacity = 0.1;

  static int of(PlanList list) => switch (list) {
    PlanList.walls => walls,
    PlanList.openings => openings,
    PlanList.rooms => rooms,
    PlanList.symbols => symbols,
    PlanList.pins => pins,
  };

  /// Why an edit that takes [list] over its cap is refused.
  static PlanRefusalReason refusalOf(PlanList list) => switch (list) {
    PlanList.walls => PlanRefusalReason.tooManyWalls,
    PlanList.openings => PlanRefusalReason.tooManyOpenings,
    PlanList.rooms => PlanRefusalReason.tooManyRooms,
    PlanList.symbols => PlanRefusalReason.tooManySymbols,
    PlanList.pins => PlanRefusalReason.tooManyPins,
  };
}

/// `1,000`.
String groupedCount(int count) => count.toString().replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

/// Why an edit changed nothing.
enum PlanRefusalReason {
  tooManyWalls,
  tooManyOpenings,
  tooManyRooms,
  tooManySymbols,
  tooManyPins,
  tooManyCrossings,
  tooManyProblems,
  tooLarge,

  /// The data holds a number JSON can't write, or would.
  unwritable,

  invalidLength,
  invalidAngle,
  invalidDecimals,

  /// A wall, an opening or a symbol without a length worth the name.
  tinySegment,
  outOfBounds,

  /// Two walls would lie on each other.
  overlap,

  /// The two points of a scale are one.
  samePoint,

  /// Rounding would open a wall joint.
  jointLost,

  /// A named room that moved as a whole would not be a closed room any more.
  roomLost,

  openingOutsideWall,
  openingsOverlap,
  jointInOpening,

  invalidText,
  invalidLink,

  /// No closed room there.
  notClosed,

  /// A loop of walls is inside the room.
  ambiguousFace,

  /// The room has a name.
  faceTaken,

  layerLocked,
  layerHidden,

  /// The item isn't in the plan.
  notFound,

  /// This version can't use the item, or one in its way.
  unusableItem,

  /// An item with the same id would take the deleted one's place.
  repeatedId,

  /// The plan has a tracing image.
  imageThere,
  noImage,

  /// This version can't use the tracing image.
  unreadableImage,
  imageLocked,
  imageTooSmall,
  invalidOpacity,
}

/// The notice for [reason], naming the limit.
String refusalMessage(PlanRefusalReason reason) => switch (reason) {
  PlanRefusalReason.tooManyWalls => 'A plan holds ${groupedCount(PlanLimits.walls)} walls.',
  PlanRefusalReason.tooManyOpenings => 'A plan holds ${groupedCount(PlanLimits.openings)} doors and windows.',
  PlanRefusalReason.tooManyRooms => 'A plan holds ${groupedCount(PlanLimits.rooms)} named rooms.',
  PlanRefusalReason.tooManySymbols => 'A plan holds ${groupedCount(PlanLimits.symbols)} symbols.',
  PlanRefusalReason.tooManyPins => 'A plan holds ${groupedCount(PlanLimits.pins)} pins.',
  PlanRefusalReason.tooManyCrossings =>
    'A plan holds ${groupedCount(PlanLimits.crossings)} places where walls cross or meet along their length.',
  PlanRefusalReason.tooManyProblems =>
    'A plan is checked for up to ${groupedCount(PlanLimits.problems)} problems, such as walls on each other.',
  PlanRefusalReason.tooLarge => 'A plan holds ${PlanLimits.encodedBytes ~/ (1024 * 1024)} MB of data.',
  PlanRefusalReason.unwritable => 'That would make a number that can\'t be saved.',
  PlanRefusalReason.invalidLength => 'Type a length above 0, such as 2.5 m or 5\' 6".',
  PlanRefusalReason.invalidAngle => 'Type an angle in degrees.',
  PlanRefusalReason.invalidDecimals => 'Labels have 0 to ${PlanLimits.decimals} decimals.',
  PlanRefusalReason.tinySegment => 'That is too short. A wall is at least 1 cm long.',
  PlanRefusalReason.outOfBounds => 'A plan reaches ${groupedCount(PlanLimits.coordinate.toInt())} m from its origin.',
  PlanRefusalReason.overlap => 'Two walls would lie on each other.',
  PlanRefusalReason.samePoint => 'Pick two different points.',
  PlanRefusalReason.jointLost => 'That would pull joined walls apart.',
  PlanRefusalReason.roomLost => 'A named room wouldn\'t be closed there any more.',
  PlanRefusalReason.openingOutsideWall => 'The door or window doesn\'t fit on its wall.',
  PlanRefusalReason.openingsOverlap => 'Two doors or windows would overlap.',
  PlanRefusalReason.jointInOpening => 'Another wall would meet this one inside a door or window.',
  PlanRefusalReason.invalidText => 'Type 1 to ${PlanLimits.textLength} characters on one line.',
  PlanRefusalReason.invalidLink => 'A pin links to a page.',
  PlanRefusalReason.notClosed => 'The walls there don\'t close a room.',
  PlanRefusalReason.ambiguousFace => 'Another loop of walls is inside this room, so it can\'t have a name.',
  PlanRefusalReason.faceTaken => 'This room has a name.',
  PlanRefusalReason.layerLocked => 'The layer is locked.',
  PlanRefusalReason.layerHidden => 'The layer is hidden.',
  PlanRefusalReason.notFound => 'The item isn\'t in the plan any more.',
  PlanRefusalReason.unusableItem => 'An item needs repair. Delete it first.',
  PlanRefusalReason.repeatedId => 'Another item has the same id. Delete that one, which needs repair, first.',
  PlanRefusalReason.imageThere => 'A plan has one tracing image. Replace it, or remove it first.',
  PlanRefusalReason.noImage => 'The plan has no tracing image any more.',
  PlanRefusalReason.unreadableImage => 'The tracing image can\'t be read. Remove it first.',
  PlanRefusalReason.imageLocked => 'The tracing image is locked.',
  PlanRefusalReason.imageTooSmall => 'The tracing image would be too small.',
  PlanRefusalReason.invalidOpacity =>
    'Type an opacity from ${(PlanLimits.imageOpacity * 100).round()} to 100 %.',
};
