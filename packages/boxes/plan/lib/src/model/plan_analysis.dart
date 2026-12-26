// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'plan_data.dart';
import 'plan_geometry.dart';
import 'plan_items.dart';
import 'plan_limits.dart';
import 'plan_walls.dart';

/// How many problems were found, for the tests that count work.
int debugProblemsFound = 0;

enum PlanProblemKind {
  unusableItem,
  wallTooShort,
  outOfBounds,

  /// Two walls lie on each other for some length.
  wallsOverlap,

  openingWithoutWall,
  openingOutsideWall,
  openingsOverlap,

  /// Another wall meets the opening's wall inside it.
  jointInOpening,

  /// Two names are for one room.
  roomsShareFace,

  /// This version can't use the tracing image.
  unreadableImage,

  /// A corner of the tracing image is out of bounds.
  imageOutOfBounds,
  imageTooSmall;

  /// Whether it is about the tracing image, which is no item.
  bool get isOfImage => index >= unreadableImage.index;
}

/// Something that needs repair, by its kind and the items in it.
final class PlanProblem {
  const PlanProblem._(this.kind, this._id, [this._other]) : place = null;

  const PlanProblem._at(PlanPlace this.place) : kind = PlanProblemKind.unusableItem, _id = '', _other = null;

  const PlanProblem._ofImage(this.kind) : place = null, _id = '', _other = null;

  /// A problem two items share, whichever comes first in the plan.
  factory PlanProblem._pair(PlanProblemKind kind, String one, String two) =>
      one.compareTo(two) <= 0 ? PlanProblem._(kind, one, two) : PlanProblem._(kind, two, one);

  final PlanProblemKind kind;

  /// Where an item this version can't use is; null for the other kinds.
  final PlanPlace? place;

  final String _id;
  final String? _other;

  /// The items, empty for one this version can't use and for the image.
  List<String> get ids => place != null || kind.isOfImage ? const [] : [_id, ?_other];

  @override
  bool operator ==(Object other) =>
      other is PlanProblem && other.kind == kind && other._id == _id && other._other == _other && other.place == place;

  @override
  int get hashCode => Object.hash(kind, _id, _other, place);

  @override
  String toString() => [kind.name, if (!kind.isOfImage) place ?? ids.join(' ')].join(' ');
}

/// What a plan's data comes to: its closed rooms, which name is on which, and
/// its problems.
///
/// A file can hold more than can be checked. The work stops at the first cap
/// the plan is over: it is unchecked then, and has no rooms and no problem
/// list.
final class PlanAnalysis {
  PlanAnalysis(this._data, this.walls);

  final PlanData _data;

  final WallGraph walls;

  /// The cap the plan is over, or null when it is checked.
  late final PlanRefusalReason? overCap =
      PlanList.values
          .where((list) => _data.itemsOf(list).length > PlanLimits.of(list))
          .map(PlanLimits.refusalOf)
          .firstOrNull ??
      walls.overCap ??
      (_found.length > PlanLimits.problems ? PlanRefusalReason.tooManyProblems : null);

  bool get isChecked => overCap == null;

  List<PlanFace> get faces => isChecked ? walls.faces : const [];

  /// The smallest face around [point].
  PlanFace? faceAt(PlanPoint point) => isChecked ? walls.faceAt(point) : null;

  late final Map<String, List<PlanRoom>> _roomsByKey = () {
    final byKey = <String, List<PlanRoom>>{};
    for (final room in _data.rooms) {
      (byKey[keyText(room.face)] ??= []).add(room);
    }
    return byKey;
  }();

  /// The face each assigned room is on, by room id. A room is assigned only
  /// when one face has its key and no other room has that key.
  late final Map<String, PlanFace> faceOfRoom = {
    if (isChecked)
      for (final rooms in _roomsByKey.values)
        if (rooms case [final room]) room.id: ?walls.faceOf(room.face),
  };

  List<PlanProblem> get problems => isChecked ? _found : const [];

  /// The problems, or one too many of them.
  late final List<PlanProblem> _found = List.unmodifiable(
    _problems().take(PlanLimits.problems + 1).map((problem) {
      debugProblemsFound++;
      return problem;
    }),
  );

  late final Set<PlanProblem> problemSet = problems.toSet();

  /// How many items need repair, the tracing image as one.
  late final int repairCount = <Object>{
    for (final problem in problems)
      ...switch (problem) {
        PlanProblem(:final place?) => [place],
        // No item has an empty id.
        PlanProblem(:final kind) when kind.isOfImage => const [''],
        // The wall that meets the opening's wall isn't at fault.
        PlanProblem(kind: PlanProblemKind.jointInOpening) => [problem.ids.first],
        _ => problem.ids,
      },
  }.length;

  Iterable<PlanProblem> _problems() sync* {
    for (final list in PlanList.values) {
      for (final (index, item) in _data.itemsOf(list).indexed) {
        if (item is UnusableItem) yield PlanProblem._at((list: list, index: index));
      }
    }
    for (final (i, wall) in _data.walls.indexed) {
      if (walls.isOutOfBounds(i)) yield PlanProblem._(PlanProblemKind.outOfBounds, wall.id);
      if (walls.isTooShort(i)) yield PlanProblem._(PlanProblemKind.wallTooShort, wall.id);
    }
    for (final pair in walls.overlaps) {
      yield PlanProblem._pair(PlanProblemKind.wallsOverlap, _data.walls[pair.first].id, _data.walls[pair.second].id);
    }
    yield* _openingProblems();
    for (final rooms in _roomsByKey.values) {
      for (var i = 0; i < rooms.length; i++) {
        for (var j = i + 1; j < rooms.length; j++) {
          yield PlanProblem._pair(PlanProblemKind.roomsShareFace, rooms[i].id, rooms[j].id);
        }
      }
    }
    for (final (id, points) in [
      for (final room in _data.rooms) (room.id, [room.at]),
      // A size is bounded like a coordinate.
      for (final symbol in _data.symbols) (symbol.id, [symbol.at, PlanPoint(symbol.width, symbol.height)]),
      for (final pin in _data.pins) (pin.id, [pin.at]),
    ]) {
      if (points.any(isPointOutOfBounds)) yield PlanProblem._(PlanProblemKind.outOfBounds, id);
    }
    if (!_data.hasImage) return;
    final image = _data.image;
    if (image == null) {
      yield const PlanProblem._ofImage(PlanProblemKind.unreadableImage);
      return;
    }
    if (image.corners.any(isPointOutOfBounds)) yield const PlanProblem._ofImage(PlanProblemKind.imageOutOfBounds);
    if (image.longerSide < PlanLimits.imageLength - 1e-9) {
      yield const PlanProblem._ofImage(PlanProblemKind.imageTooSmall);
    }
  }

  Iterable<PlanProblem> _openingProblems() sync* {
    final onWall = <int, List<PlanOpening>>{};
    for (final opening in _data.openings) {
      final wall = walls.indexOf(opening.wall);
      if (wall == null) {
        yield PlanProblem._(PlanProblemKind.openingWithoutWall, opening.id);
      } else {
        (onWall[wall] ??= []).add(opening);
      }
    }
    for (final MapEntry(key: wall, value: openings) in onWall.entries) {
      final length = walls.walls[wall].length, stations = walls.stationsOf(wall);
      openings.sort((a, b) => a.offset.compareTo(b.offset));
      for (var i = 0; i < openings.length; i++) {
        final opening = openings[i];
        if (opening.offset < -openingSlack || opening.far > length + openingSlack) {
          yield PlanProblem._(PlanProblemKind.openingOutsideWall, opening.id);
        }
        for (var j = i + 1; j < openings.length && openings[j].offset < opening.far - openingSlack; j++) {
          yield PlanProblem._pair(PlanProblemKind.openingsOverlap, opening.id, openings[j].id);
        }
        for (final station in stations) {
          if (station.distance > opening.offset + openingSlack && station.distance < opening.far - openingSlack) {
            yield PlanProblem._(PlanProblemKind.jointInOpening, opening.id, walls.walls[station.other].id);
          }
        }
      }
    }
  }
}
