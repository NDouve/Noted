// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'json_value.dart';
import 'plan_data.dart';
import 'plan_geometry.dart';
import 'plan_items.dart';
import 'plan_limits.dart';
import 'plan_walls.dart';

/// The most UTF-8 bytes of a snapshot.
const int snapshotBytes = 16 * 1024;

/// The plan as plain text, the same for the same plan. It has no ids,
/// coordinates, image name or pin addresses: a reader may not be allowed to know what a
/// pin points at (0253).
///
/// Doors, windows and symbols are written with their rooms, unless finding those
/// is too much work or a list would hold fewer items for it: a line says so then.
String planSnapshot(PlanData data) {
  final places = _Places(data);
  final openings = data.openings.isNotEmpty && places.canPlaceOpenings;
  final symbols = data.symbols.isNotEmpty && places.canPlaceSymbols;
  if (!openings && !symbols) return _snapshotOf(data).toString();
  final whole = _snapshotOf(data, openings: openings ? places : null, symbols: symbols ? places : null);
  if (!whole.isCut) return whole.toString();
  final plain = _snapshotOf(data);
  if (whole.holdsAsMuchAs(plain)) return whole.toString();
  if (openings && symbols) {
    final some = _snapshotOf(data, openings: places);
    if (some.holdsAsMuchAs(plain)) return some.toString();
  }
  return plain.toString();
}

/// The plan's text, with the rooms [openings] and [symbols] give.
_Snapshot _snapshotOf(PlanData data, {_Places? openings, _Places? symbols}) {
  final text = _Snapshot();
  final labels = data.labels, analysis = data.analysis;

  text.line('Floor plan');
  text.line('Units: ${data.units.name}. ${data.scaled ? 'Scaled' : 'Unscaled'}.');
  if (!analysis.isChecked) text.line('The plan is too large to check: its rooms and problems aren\'t known.');
  final without = [
    if (data.openings.isNotEmpty && openings == null) 'doors and windows',
    if (data.symbols.isNotEmpty && symbols == null) 'symbols',
  ];
  if (analysis.faces.isNotEmpty && without.isNotEmpty) {
    text.line('The plan is too large to say which rooms its ${without.join(' and ')} are in.');
  }

  final named = [
    for (final room in data.rooms)
      if (analysis.faceOfRoom[room.id] case final face?) (room, face),
  ];
  text.list('Rooms (centerline area, perimeter)', 5000, named, (_, entry) {
    final (room, face) = entry;
    return switch (face.area) {
      final area? => '${roomName(room)}: ${labels.area(area)}, ${labels.length(face.perimeter!)}',
      null => '${roomName(room)}: no area, another loop of walls is inside it',
    };
  });
  if (analysis.isChecked) {
    text.list('Names without a room', 1500, [
      for (final room in data.rooms)
        if (!analysis.faceOfRoom.containsKey(room.id)) room,
    ], (_, room) => '${roomName(room)} (not in a closed room)');
  } else {
    text.list('Room names', 1500, data.rooms, (_, room) => roomName(room));
  }
  text.list('Walls', 3000, data.walls, (i, wall) => '${i + 1}: ${labels.length(wall.length)}');
  text.list(
    'Doors and windows',
    3000,
    data.openings,
    (_, opening) =>
        '${opening.kind == OpeningKind.door ? 'Door' : 'Window'}, ${labels.length(opening.width)}, '
        '${switch (analysis.walls.indexOf(opening.wall)) {
          null => 'without a wall',
          final wall => 'wall ${wall + 1}',
        }}${openings?.ofOpening(opening) ?? ''}',
  );

  final byKind = <(PlanLayer, SymbolKind), List<PlanSymbol>>{};
  for (final symbol in data.symbols) {
    (byKind[(symbol.layer, symbol.kind)] ??= []).add(symbol);
  }
  final kinds = byKind.keys.toList()..sort((a, b) => a.$1 != b.$1 ? a.$1.index - b.$1.index : a.$2.index - b.$2.index);
  text.list('Symbols', 1500, kinds, (_, kind) => '${_title(kind.$1.name)}, ${kind.$2.id}: ${byKind[kind]!.length}');
  text.list('Symbol labels', 1500, [
    for (final kind in kinds)
      for (final symbol in byKind[kind]!)
        if (symbol.label.isNotEmpty) symbol,
  ], (_, symbol) => '${_title(symbol.kind.id)}: ${oneLine(symbol.label)}${symbols?.ofSymbol(symbol) ?? ''}');
  if (symbols != null) {
    final unlabelled = <String, int>{};
    for (final kind in kinds) {
      for (final symbol in byKind[kind]!) {
        if (symbol.label.isNotEmpty) continue;
        final place = symbols.ofSymbol(symbol);
        if (place.isEmpty) continue;
        final item = '${_title(symbol.kind.id)}$place';
        unlabelled[item] = (unlabelled[item] ?? 0) + 1;
      }
    }
    if (!text.listIfWhole('Symbols without a label', [for (final e in unlabelled.entries) '${e.key}: ${e.value}'])) {
      text.line('The list of rooms with symbols without a label is too long to show.');
    }
  }

  for (final layer in PlanLayer.values) {
    final state = data.layer(layer);
    if (state.visible && !state.locked) continue;
    text.line('Layer ${layer.name}: ${[if (!state.visible) 'hidden', if (state.locked) 'locked'].join(', ')}');
  }
  if (data.hasImage) {
    final states = [if (data.image?.isVisible == false) 'hidden', if (data.image?.isLocked ?? false) 'locked'];
    text.line(['Tracing image', if (states.isNotEmpty) states.join(', ')].join(': '));
  }
  if (data.pins.isNotEmpty) text.line('Pins: ${data.pins.length}');
  if (analysis.repairCount > 0) text.line('Items that need repair: ${analysis.repairCount}');
  return text;
}

/// The name of [room] for a text: a file can hold any.
String roomName(PlanRoom room) {
  final name = oneLine(room.name);
  return name.isEmpty ? 'Room without a name' : name;
}

String _title(String word) => word[0].toUpperCase() + word.substring(1);

/// Characters that end a line or don't print.
final RegExp controlCharacters = RegExp('[\u0000-\u001f\u007f-\u009f\u2028\u2029]');

/// Halves of a UTF-16 pair without the other half: text layout throws on one.
final RegExp _halfCharacters = RegExp(r'[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]');

/// A stored text on one line, cut to the longest an edit allows. Another
/// program may have written it.
String oneLine(String text) => cutText(
  text,
  PlanLimits.textLength,
).replaceAll(_halfCharacters, '\ufffd').replaceAll(controlCharacters, ' ').trim();

final class _Snapshot {
  final StringBuffer _text = StringBuffer();
  int _bytes = 0;

  /// What the lists before this one left of their shares.
  int _spare = 0;

  /// How many items of each list are written, and whether that is all of them.
  final Map<String, int> _written = {};
  bool isCut = false;

  bool holdsAsMuchAs(_Snapshot other) => other._written.entries.every((list) => _written[list.key]! >= list.value);

  void line(String line) {
    if (_text.isNotEmpty) _text.write('\n');
    _text.write(line);
    _bytes += utf8Bytes(line) + 1;
  }

  /// Writes [items] under [title], as many as fit in [share] bytes and what
  /// earlier lists left. The shares together with every other line stay under
  /// [snapshotBytes]. An item that isn't written has no text made.
  void list<T>(String title, int share, List<T> items, String Function(int index, T item) textOf) {
    final most = _bytes + share + _spare;
    if (items.isNotEmpty) line('$title:');
    // '… and 2,000 more' and its line end.
    const rest = 20;
    _written[title] = items.length;
    for (final (i, entry) in items.indexed) {
      final item = textOf(i, entry);
      final size = utf8Bytes(item) + 3;
      if (_bytes + size > most - (i == items.length - 1 ? 0 : rest)) {
        line('… and ${groupedCount(items.length - i)} more');
        _written[title] = i;
        isCut = true;
        break;
      }
      line('- $item');
    }
    _spare = most - _bytes;
  }

  /// Writes [items] under [title] when all of them fit in what the lists before
  /// this one left. False when they don't, and nothing is written.
  bool listIfWhole(String title, List<String> items) {
    if (items.isEmpty) return true;
    final size = items.fold(utf8Bytes(title) + 2, (sum, item) => sum + utf8Bytes(item) + 3);
    if (size > _spare) return false;
    line('$title:');
    for (final item in items) {
      line('- $item');
    }
    _spare -= size;
    return true;
  }

  @override
  String toString() => _text.toString();
}

/// The most corners and walls looked at to find the rooms of the openings, and
/// again of the symbols.
const int _placeWork = 1000000;

/// A stretch of a wall that bounds a room: from and to along the wall, and
/// whether the room is to the left of the way from its `a` to its `b`.
typedef _Bound = ({double from, double to, bool left, PlanFace face});

/// Which rooms an opening or a symbol is in, in words. The rooms are those of
/// [PlanAnalysis]; what isn't certain is left out.
final class _Places {
  _Places(this._data);

  final PlanData _data;

  List<PlanFace> get _faces => _data.analysis.faces;
  List<PlanWall> get _walls => _data.analysis.walls.walls;

  late final int _corners = _faces.fold(0, (sum, face) => sum + face.points.length);

  bool get canPlaceOpenings => _faces.isNotEmpty && _corners * _data.openings.length <= _placeWork;
  bool get canPlaceSymbols => _faces.isNotEmpty && (_corners + _walls.length) * _data.symbols.length <= _placeWork;

  /// Where each wall bounds a room, by its index.
  late final Map<int, List<_Bound>> _bounds = () {
    final bounds = <int, List<_Bound>>{};
    for (final face in _faces) {
      for (final (i, id) in face.key.indexed) {
        final index = _data.analysis.walls.indexOf(id);
        if (index == null) continue;
        final wall = _walls[index];
        double along(PlanPoint point) => footOf(point, wall.a, wall.b) * wall.length;
        // A face runs counter-clockwise: it is on the left of its walls.
        final start = along(face.points[i]), end = along(face.points[(i + 1) % face.points.length]);
        (bounds[index] ??= []).add((
          from: math.min(start, end),
          to: math.max(start, end),
          left: end > start,
          face: face,
        ));
      }
    }
    return bounds;
  }();

  /// Walls that take no part in the rooms.
  late final Set<int> _unused = {
    for (var i = 0; i < _walls.length; i++)
      if (_data.analysis.walls.isOutOfBounds(i) || _data.analysis.walls.isTooShort(i)) i,
    for (final pair in _data.analysis.walls.overlaps) ...[pair.first, pair.second],
  };

  /// The rooms on the two sides of a wall between [from] and [to] along it, or
  /// null when another wall meets it there: a side can have more than one then.
  ({PlanFace? left, PlanFace? right})? _sidesOf(int index, double from, double to) {
    final wall = _walls[index];
    if (_unused.contains(index) || !(from >= -openingSlack && to <= wall.length + openingSlack)) return null;
    for (final station in _data.analysis.walls.stationsOf(index)) {
      if (station.distance > from + openingSlack && station.distance < to - openingSlack) return null;
    }
    PlanFace? left, right;
    final beside = <PlanFace>{};
    for (final bound in _bounds[index] ?? const <_Bound>[]) {
      if (bound.to <= from + openingSlack || bound.from >= to - openingSlack) continue;
      if (bound.from > from + openingSlack || bound.to < to - openingSlack) return null;
      if ((bound.left ? left : right) != null) return null;
      bound.left ? left = bound.face : right = bound.face;
      beside.add(bound.face);
    }
    // A wall that stands in a room, or a loop of them, is no bound of it.
    final around = left != null && right != null ? null : _smallestAround(wall.pointAt((from + to) / 2), except: beside);
    return (left: left ?? around, right: right ?? around);
  }

  PlanFace? _smallestAround(PlanPoint point, {Set<PlanFace> except = const {}}) {
    if (except.isEmpty) return _data.analysis.faceAt(point);
    PlanFace? smallest;
    var size = double.infinity;
    for (final face in _faces) {
      if (except.contains(face) || !face.contains(point)) continue;
      final its = signedArea(face.points);
      if (its < size) (smallest, size) = (face, its);
    }
    return smallest;
  }

  final Map<String, String> _ofOpening = {};

  /// `, between Kitchen and Hall`, or nothing.
  String ofOpening(PlanOpening opening) => _ofOpening[opening.id] ??= switch (_data.analysis.walls.indexOf(opening.wall)) {
    null => '',
    final wall => switch (_sidesOf(wall, opening.offset, opening.far)) {
      null || (left: null, right: null) => '',
      (left: final one?, right: final other?) =>
        identical(one, other) ? ', ${_nameOf(one)} on both sides' : ', ${_between(one, other)}',
      (:final left, :final right) => ', ${_nameOf((left ?? right)!)} on one side, no closed room on the other',
    },
  };

  final Map<String, String> _ofSymbol = {};

  /// `, in Kitchen`, or nothing.
  String ofSymbol(PlanSymbol symbol) => _ofSymbol[symbol.id] ??= _symbolPlace(symbol.at);

  String _symbolPlace(PlanPoint at) {
    int? on;
    for (final (i, wall) in _walls.indexed) {
      if (!_isNear(at.x, wall.a.x, wall.b.x) || !_isNear(at.y, wall.a.y, wall.b.y)) continue;
      if (!isOnSegment(at, wall.a, wall.b)) continue;
      // In a corner it is in no one room.
      if (on != null) return '';
      on = i;
    }
    if (on == null) {
      final face = _data.analysis.faceAt(at);
      return face == null ? '' : ', in ${_nameOf(face)}';
    }
    // A stretch around it, as a door there has.
    const half = 2 * openingSlack;
    final along = _walls[on].a.distanceTo(at);
    return switch (_sidesOf(on, along - half, along + half)) {
      null || (left: null, right: null) => '',
      (left: final one?, right: final other?) =>
        identical(one, other) ? ', in ${_nameOf(one)}' : ', on the wall ${_between(one, other)}',
      (:final left, :final right) => ', on a wall of ${_nameOf((left ?? right)!)}',
    };
  }

  static bool _isNear(double value, double a, double b) =>
      value >= math.min(a, b) - joinDistance && value <= math.max(a, b) + joinDistance;

  /// The faces with more than one name.
  late final Set<PlanFace> _severalNames = () {
    final once = <String>{}, again = <String>{};
    for (final room in _data.rooms) {
      final key = keyText(room.face);
      if (!once.add(key)) again.add(key);
    }
    return {
      if (again.isNotEmpty)
        for (final face in _faces)
          if (again.contains(keyText(face.key))) face,
    };
  }();

  /// The name of each face with one name; empty when it has none.
  late final Map<PlanFace, String> _names = Map.identity()
    ..addAll({
      for (final room in _data.rooms) ?_data.analysis.faceOfRoom[room.id]: oneLine(room.name),
    });

  /// How many rooms have each name.
  late final Map<String, int> _count = () {
    final count = <String, int>{};
    for (final name in _names.values) {
      count[name] = (count[name] ?? 0) + 1;
    }
    return count;
  }();

  String _nameOf(PlanFace face) {
    final name = _names[face] ?? '';
    if (name.isEmpty) {
      return _severalNames.contains(face) ? 'a room with more than one name' : 'a room without a name';
    }
    return switch (_count[name]!) {
      1 => name,
      final count => 'one of ${groupedCount(count)} rooms named $name',
    };
  }

  String _between(PlanFace one, PlanFace other) {
    final name = _names[one] ?? '';
    if (name.isEmpty || name != _names[other]) return 'between ${_nameOf(one)} and ${_nameOf(other)}';
    final count = _count[name]!;
    return 'between ${count == 2 ? 'the 2' : 'two of ${groupedCount(count)}'} rooms named $name';
  }
}
