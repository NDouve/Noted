// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:noted_core/noted_core.dart' as core show newId;
import 'package:noted_core/noted_core.dart' show NotedLinkKind, parseNotedLink;

import 'json_value.dart';
import 'plan_analysis.dart';
import 'plan_data.dart';
import 'plan_edit.dart';
import 'plan_geometry.dart';
import 'plan_items.dart';
import 'plan_joints.dart';
import 'plan_limits.dart';
import 'plan_snapshot.dart' show controlCharacters, roomName;
import 'plan_units.dart';
import 'plan_walls.dart';

/// What an edit came to.
sealed class PlanOutcome {
  const PlanOutcome();
}

/// The changed plan, which can always be saved, and the edit that takes the
/// change back: one undo step.
final class PlanChanged extends PlanOutcome {
  const PlanChanged(this.data, this.undo, {this.note, this.created = const []});

  final PlanData data;

  /// Null only after [PlanCommands.removeUnwritable]: the plan before it can't
  /// be saved again.
  final PlanSwap? undo;

  /// What else the edit did, for the user, or null.
  final String? note;

  /// The ids of the new items.
  final List<String> created;
}

/// There was nothing to change.
final class PlanUnchanged extends PlanOutcome {
  const PlanUnchanged();
}

/// Nothing was changed, because of a limit or a rule.
final class PlanRefused extends PlanOutcome {
  const PlanRefused(this.reason, {this.isUnchecked = false}) : _message = null;

  /// [data] holds a number that can't be saved.
  PlanRefused._unwritable(PlanData data)
    : reason = PlanRefusalReason.unwritable,
      isUnchecked = false,
      _message = data.hasUnwritableField
          ? 'This plan holds a number outside its items that can\'t be saved, so the plan can\'t be changed.'
          : '${unwritableText(data).$1} in this plan can\'t be saved. Remove ${unwritableText(data).$2} first.';

  final String? _message;

  final PlanRefusalReason reason;

  /// Whether the plan is over the cap [reason] names, so it takes no edit of
  /// this kind until something is deleted.
  final bool isUnchecked;

  /// The notice for the user, naming the limit.
  String get message =>
      _message ??
      (isUnchecked
          ? 'This plan is too large to check. ${refusalMessage(reason)} Delete items first.'
          : refusalMessage(reason));
}

/// What of [data] can't be saved and can be removed, to begin a sentence with,
/// and `it` or `them`.
(String, String) unwritableText(PlanData data) {
  final count = data.unwritableCount;
  final items = '${groupedCount(count)} ${count == 1 ? 'item' : 'items'}';
  if (data.isImageWritable) return (items, count == 1 ? 'it' : 'them');
  return count == 0 ? ('The tracing image', 'it') : ('$items and the tracing image', 'them');
}

/// How a mirror flips a selection.
enum PlanFlip { leftToRight, topToBottom }

/// Ends an edit from inside its helpers; never leaves [PlanCommands].
final class _Refusal implements Exception {
  const _Refusal(this.reason);

  final PlanRefusalReason reason;
}

/// The edits on one version of a plan. Each gives a whole change or none;
/// [data] stays as it is.
///
/// An edit builds its result, then compares it with [data]: it may not go over
/// a cap or have a problem [data] didn't have. A plan that is unchecked takes
/// only what can't add a problem: [delete], [setLayer], [setUnits],
/// [setDisplay], [removeImage] and how the image shows. One that can't be saved takes [removeUnwritable] only.
/// Coordinates and lengths are in meters.
final class PlanCommands {
  const PlanCommands(this.data, {String Function()? newId}) : _newId = newId ?? core.newId;

  final PlanData data;
  final String Function() _newId;

  WallGraph get _graph => data.analysis.walls;

  // Walls

  PlanOutcome addWall(PlanPoint a, PlanPoint b) => _edit(() {
    _open(PlanLayer.structure);
    return _add(PlanList.walls, {'a': _pointJson(a), 'b': _pointJson(b)});
  });

  /// Moves an end of a wall, and every wall end joined to it.
  PlanOutcome moveWallEnd(String id, WallEnd end, PlanPoint to) => _edit(() {
    final wall = _item<PlanWall>(id);
    return _finish(_withJoints({_graph.jointOf(_graph.indexOf(wall.id)!, end): _checked(to)}));
  });

  /// Sets a wall's length: its `a` stays, its `b` moves along it.
  PlanOutcome setWallLength(String id, double length) => _edit(() {
    final wall = _item<PlanWall>(id);
    if (!(length > 0) || !length.isFinite) throw const _Refusal(PlanRefusalReason.invalidLength);
    if (wall.length == 0) throw const _Refusal(PlanRefusalReason.tinySegment);
    final joint = _graph.jointOf(_graph.indexOf(id)!, WallEnd.b);
    return _finish(_withJoints({joint: _checked(wall.pointAt(length))}));
  });

  // Openings

  PlanOutcome addOpening(
    OpeningKind kind,
    String wall, {
    required double offset,
    double? width,
    WallEnd hinge = WallEnd.a,
    WallSide swing = WallSide.left,
  }) => _edit(() {
    _item<PlanWall>(wall);
    return _add(PlanList.openings, {
      'kind': kind.name,
      'wall': wall,
      'offset': _numberJson(offset),
      'width': _sizeJson(width ?? kind.width),
      if (kind == OpeningKind.door) ...{'hinge': hinge.name, 'swing': swing.name},
    });
  });

  /// Changes what is given. A window made a door gets [hinge] and [swing], or
  /// `a` and left.
  PlanOutcome changeOpening(
    String id, {
    OpeningKind? kind,
    String? wall,
    double? offset,
    double? width,
    WallEnd? hinge,
    WallSide? swing,
  }) => _edit(() {
    final old = _item<PlanOpening>(id);
    if (wall != null) _item<PlanWall>(wall);
    final isDoor = (kind ?? old.kind) == OpeningKind.door;
    return _change(old, {
      'kind': ?kind?.name,
      'wall': ?wall,
      if (offset != null) 'offset': _numberJson(offset),
      if (width != null) 'width': _sizeJson(width),
      if (isDoor) ...{
        'hinge': (hinge ?? old.hinge ?? WallEnd.a).name,
        'swing': (swing ?? old.swing ?? WallSide.left).name,
      } else if (old.kind == OpeningKind.door) ...{
        'hinge': null,
        'swing': null,
      },
    });
  });

  // Rooms

  /// Names the closed room around [inside].
  PlanOutcome nameRoom(PlanPoint inside, String name) => _edit(() {
    _open(PlanLayer.structure);
    final face = _nameableFace(inside);
    return _add(PlanList.rooms, {'name': _textJson(name), 'face': face.key, 'at': _pointJson(face.labelPoint)});
  });

  PlanOutcome renameRoom(String id, String name) =>
      _edit(() => _change(_item<PlanRoom>(id), {'name': _textJson(name)}));

  /// Puts a room's name on the closed room around [inside].
  PlanOutcome assignRoom(String id, PlanPoint inside) => _edit(() {
    final room = _item<PlanRoom>(id);
    final face = _nameableFace(inside);
    return _change(room, {'face': face.key, 'at': _pointJson(face.labelPoint)});
  });

  /// The face around [inside], when it can take a name. That it has another one
  /// is a problem [_finish] finds.
  PlanFace _nameableFace(PlanPoint inside) {
    final face = _graph.faceAt(inside);
    if (face == null) throw const _Refusal(PlanRefusalReason.notClosed);
    if (face.ambiguous) throw const _Refusal(PlanRefusalReason.ambiguousFace);
    return face;
  }

  // Symbols and pins

  PlanOutcome addSymbol(
    SymbolKind kind,
    PlanPoint at, {
    PlanLayer? layer,
    double? width,
    double? height,
    double angle = 0,
    bool mirrored = false,
    String label = '',
  }) => _edit(() {
    final on = layer ?? kind.layer;
    _checkSymbolLayer(on);
    return _add(PlanList.symbols, {
      'kind': kind.id,
      'layer': on.name,
      'at': _pointJson(at),
      'size': [_sizeJson(width ?? kind.width), _sizeJson(height ?? kind.height)],
      'angle': _angleJson(angle),
      'mirrored': mirrored,
      if (label.trim().isNotEmpty) 'label': _textJson(label),
    });
  });

  /// Changes what is given; an empty [label] takes it away.
  PlanOutcome changeSymbol(
    String id, {
    SymbolKind? kind,
    PlanLayer? layer,
    PlanPoint? at,
    double? width,
    double? height,
    double? angle,
    bool? mirrored,
    String? label,
  }) => _edit(() {
    final old = _item<PlanSymbol>(id);
    if (layer != null) _checkSymbolLayer(layer);
    return _change(old, {
      'kind': ?kind?.id,
      'layer': ?layer?.name,
      if (at != null) 'at': _pointJson(at),
      if (width != null || height != null) 'size': [_sizeJson(width ?? old.width), _sizeJson(height ?? old.height)],
      if (angle != null) 'angle': _angleJson(angle),
      'mirrored': ?mirrored,
      if (label != null) 'label': label.trim().isEmpty ? null : _textJson(label),
    });
  });

  void _checkSymbolLayer(PlanLayer layer) {
    if (layer == PlanLayer.structure) throw ArgumentError.value(layer, 'layer', 'holds no symbols');
    _open(layer);
  }

  /// Adds a pin that links to a page: [href] is a `noted:page/` link.
  PlanOutcome addPin(PlanPoint at, String href) => _edit(() {
    _open(PlanLayer.structure);
    return _add(PlanList.pins, {'at': _pointJson(at), 'href': _linkJson(href)});
  });

  PlanOutcome changePin(String id, {PlanPoint? at, String? href}) => _edit(
    () =>
        _change(_item<PlanPin>(id), {if (at != null) 'at': _pointJson(at), if (href != null) 'href': _linkJson(href)}),
  );

  // Selections

  /// The box around the items with [ids], as its low and its high corner; null
  /// when none has a place of its own.
  (PlanPoint, PlanPoint)? boundsOf(Iterable<String> ids) {
    final points = [
      for (final id in ids)
        ...switch (data[id]) {
          PlanWall(:final a, :final b) => [a, b],
          PlanSymbol(:final corners) => corners,
          PlanPin(:final at) => [at],
          final PlanRoom room when !data.analysis.faceOfRoom.containsKey(id) => [room.at],
          _ => const <PlanPoint>[],
        },
    ];
    if (points.isEmpty) return null;
    return (
      PlanPoint(points.map((p) => p.x).reduce(math.min), points.map((p) => p.y).reduce(math.min)),
      PlanPoint(points.map((p) => p.x).reduce(math.max), points.map((p) => p.y).reduce(math.max)),
    );
  }

  /// Moves the items with [ids]. An opening goes with its wall; one selected
  /// without it slides along the wall.
  PlanOutcome move(Iterable<String> ids, double dx, double dy) {
    final by = PlanPoint(normalize(dx), normalize(dy));
    return _transform(ids, (point) => point + by, slide: by);
  }

  /// Turns the items with [ids] by [degrees], counter-clockwise, around the
  /// center of the box around them.
  PlanOutcome rotate(Iterable<String> ids, double degrees) => _edit(() {
    if (!degrees.isFinite) throw const _Refusal(PlanRefusalReason.invalidAngle);
    final center = _centerOf(ids), across = directionOf(degrees);
    return _transform(ids, (point) {
      final from = point - center;
      return center + PlanPoint(from.x * across.x - from.y * across.y, from.x * across.y + from.y * across.x);
    }, turn: degrees);
  });

  /// Mirrors the items with [ids] about the center of the box around them.
  PlanOutcome mirror(Iterable<String> ids, PlanFlip flip) {
    final center = _centerOf(ids);
    return _transform(
      ids,
      (point) => flip == PlanFlip.leftToRight
          ? PlanPoint(2 * center.x - point.x, point.y)
          : PlanPoint(point.x, 2 * center.y - point.y),
      flip: flip,
    );
  }

  PlanPoint _centerOf(Iterable<String> ids) => switch (boundsOf(ids)) {
    null => const PlanPoint(0, 0),
    (final low, final high) => (low + high) * 0.5,
  };

  PlanOutcome _transform(
    Iterable<String> ids,
    PointChange change, {
    PlanPoint? slide,
    double turn = 0,
    PlanFlip? flip,
  }) => _edit(() {
    final selected = {for (final id in ids) id: _item(id)};
    final graph = _graph;
    final joints = _jointsOf(selected.keys.toSet());
    final at = _moved(joints, change);

    /// Whether both ends of a wall moved, so it is the wall it was elsewhere.
    bool moved(String wall) => switch (graph.indexOf(wall)) {
      null => false,
      final i => WallEnd.values.every((end) => joints.contains(graph.jointOf(i, end))),
    };
    final after = _withJoints(at);
    return _finish(
      after.change(
        lists: {
          PlanList.openings: _mapItems<PlanOpening>(PlanList.openings, (opening) {
            if (moved(opening.wall)) {
              final swing = opening.swing;
              return flip == null || swing == null ? const {} : {'swing': swing.other.name};
            }
            if (slide == null || !selected.containsKey(opening.id)) return const {};
            final wall = data[opening.wall];
            if (wall is! PlanWall || wall.length == 0) return const {};
            return {'offset': _numberJson(opening.offset + slide.dot(wall.b - wall.a) / wall.length)};
          }),
          PlanList.rooms: _mapItems<PlanRoom>(PlanList.rooms, (room) {
            if (data.analysis.faceOfRoom.containsKey(room.id)) {
              // A mirror turns the walls' order round.
              return flip == null || !room.face.every(moved)
                  ? const {}
                  : {'face': leastRotation(room.face.reversed.toList())};
            }
            return selected.containsKey(room.id) ? {'at': _pointJson(change(room.at))} : const {};
          }),
          PlanList.symbols: _mapItems<PlanSymbol>(PlanList.symbols, (symbol) {
            if (!selected.containsKey(symbol.id)) return const {};
            return {
              'at': _pointJson(change(symbol.at)),
              if (turn != 0) 'angle': _angleJson(symbol.angle + turn),
              if (flip != null) ...{
                'angle': _angleJson((flip == PlanFlip.topToBottom ? 180 : 0) - symbol.angle),
                'mirrored': !symbol.mirrored,
              },
            };
          }),
          PlanList.pins: _mapItems<PlanPin>(
            PlanList.pins,
            (pin) => selected.containsKey(pin.id) ? {'at': _pointJson(change(pin.at))} : const {},
          ),
        },
      ),
      keeps: (room) => room.face.every(moved),
    );
  });

  /// The joints at the ends of the walls in [ids].
  Set<int> _jointsOf(Set<String> ids) => {
    for (final (i, wall) in _graph.walls.indexed)
      if (ids.contains(wall.id))
        for (final end in WallEnd.values) _graph.jointOf(i, end),
  };

  Map<int, PlanPoint> _moved(Set<int> joints, PointChange change) =>
      moveJoints(_graph, joints, (point) => _checked(change(point))) ??
      (throw const _Refusal(PlanRefusalReason.jointLost));

  /// Copies the items with [ids], one grid cell away. The openings of a copied
  /// wall come with it; one selected without its wall gets its copy next to it.
  /// Names of rooms aren't copied.
  PlanOutcome duplicate(Iterable<String> ids) {
    final cell = data.units.grid;
    final outcome = _duplicate(ids, PlanPoint(cell, -cell));
    // A wall that runs the same way would lie on its copy.
    return outcome is PlanRefused && outcome.reason == PlanRefusalReason.overlap
        ? _duplicate(ids, PlanPoint(cell, cell))
        : outcome;
  }

  PlanOutcome _duplicate(Iterable<String> ids, PlanPoint by) => _edit(() {
    final selected = {for (final id in ids) id: _item(id)};
    final copies = <String, String>{};
    final created = <String>[];
    String copyOf(String id) {
      created.add(_freshId());
      return copies[id] = created.last;
    }

    List<PlanItem> withCopies<T extends UsableItem>(PlanList list, Map<String, Object?>? Function(T item) changes) => [
      ...data.itemsOf(list),
      for (final item in data.itemsOf(list).whereType<T>())
        if (changes(item) case final changed?) _read(list, changedJson(item.json, changed)),
    ];
    Map<String, Object?>? shifted(UsableItem item, PlanPoint at) =>
        selected.containsKey(item.id) ? {'id': copyOf(item.id), 'at': _pointJson(at + by)} : null;

    final graph = _graph;
    final at = _moved(_jointsOf(selected.keys.toSet()), (point) => point + by);
    List<num> endJson(PlanWall wall, WallEnd end) => _pointJson(at[graph.jointOf(graph.indexOf(wall.id)!, end)]!);

    // The walls first: their openings need the copies' ids.
    final walls = withCopies<PlanWall>(
      PlanList.walls,
      (wall) => selected.containsKey(wall.id)
          ? {'id': copyOf(wall.id), 'a': endJson(wall, WallEnd.a), 'b': endJson(wall, WallEnd.b)}
          : null,
    );
    return _finish(
      data.change(
        lists: {
          PlanList.walls: walls,
          PlanList.openings: withCopies<PlanOpening>(PlanList.openings, (opening) {
            final wall = selected[opening.wall] is PlanWall ? copies[opening.wall] : null;
            if (wall != null) return {'id': copyOf(opening.id), 'wall': wall};
            return selected.containsKey(opening.id)
                ? {'id': copyOf(opening.id), 'offset': _numberJson(opening.far)}
                : null;
          }),
          PlanList.symbols: withCopies<PlanSymbol>(PlanList.symbols, (symbol) => shifted(symbol, symbol.at)),
          PlanList.pins: withCopies<PlanPin>(PlanList.pins, (pin) => shifted(pin, pin.at)),
        },
      ),
      created: created,
    );
  });

  /// Deletes the items with [ids], the openings of deleted walls with them,
  /// and the items this version can't use at [places].
  PlanOutcome delete(Iterable<String> ids, {Iterable<PlanPlace> places = const []}) => _edit(addsNothing: true, () {
    final selected = {for (final id in ids) id: _item(id)};
    // By identity: two of them can be equal.
    final unusable = Set<PlanItem>.identity();
    for (final place in places) {
      final items = data.itemsOf(place.list);
      final item = place.index >= 0 && place.index < items.length ? items[place.index] : null;
      if (item is! UnusableItem) throw const _Refusal(PlanRefusalReason.notFound);
      _open(place.list == PlanList.symbols ? item.layer : PlanLayer.structure);
      unusable.add(item);
    }
    // What it names can be another item, in a file.
    bool goesWithWall(PlanItem item) => item is PlanOpening && selected[item.wall] is PlanWall;
    bool isGone(PlanItem item) => switch (item) {
      UnusableItem() => unusable.contains(item),
      UsableItem(:final id) => selected.containsKey(id) || goesWithWall(item),
    };
    final openings = data.openings.where(goesWithWall).length;

    final lists = {
      for (final list in PlanList.values)
        list: [
          for (final item in data.itemsOf(list))
            if (!isGone(item)) item,
        ],
    };
    // The next read would give a deleted id to the item that repeats it, and a
    // room or an opening of the first would be the other's.
    for (final items in lists.values) {
      for (final item in items.whereType<UnusableItem>()) {
        final id = item.repeats;
        if (id == null) continue;
        final first = data[id];
        if (first != null && isGone(first)) throw const _Refusal(PlanRefusalReason.repeatedId);
      }
    }
    return _finish(
      data.change(
        lists: {
          for (final MapEntry(key: list, value: items) in lists.entries)
            if (items.length != data.itemsOf(list).length) list: items,
        },
      ),
      notes: [
        if (openings > 0)
          '${groupedCount(openings)} ${openings == 1 ? 'door or window was' : 'doors and windows were'} deleted with '
              'the walls.',
      ],
    );
  });

  /// Removes every item, and an image, that can't be saved, and nothing else:
  /// an opening of a wall that goes stays, without a wall. It can't be undone.
  /// Locks and caps don't matter, since nothing else can change such a plan.
  PlanOutcome removeUnwritable() {
    if (data.hasUnwritableField) return PlanRefused._unwritable(data);
    if (data.isWritable) return const PlanUnchanged();
    final (what, them) = unwritableText(data);
    return PlanChanged(
      data.withoutUnwritable(),
      null,
      note: '$what that couldn\'t be saved ${them == 'it' ? 'was' : 'were'} removed. This can\'t be undone.',
    );
  }

  // The plan

  /// Null leaves one as it is.
  PlanOutcome setLayer(PlanLayer layer, {bool? visible, bool? locked}) => _edit(addsNothing: true, () {
    final layers = data.json['layers'] as Map<String, Object?>? ?? const {};
    final old = layers[layer.name] ?? const <String, Object?>{};
    // Not one this version knows how to change.
    if (old is! Map<String, Object?>) throw const _Refusal(PlanRefusalReason.unusableItem);
    final state = data.layer(layer);
    if ((visible ?? state.visible) == state.visible && (locked ?? state.locked) == state.locked) {
      return const PlanUnchanged();
    }
    final next = changedJson(old, {
      if (visible != null && visible != state.visible) 'visible': visible ? null : false,
      if (locked != null && locked != state.locked) 'locked': locked ? true : null,
    });
    return _finish(_withKey('layers', changedJson(layers, {layer.name: next.isEmpty ? null : next})));
  });

  /// Imperial comes with feet and inches; decimal feet is set after it.
  PlanOutcome setUnits(PlanUnits units) => _edit(addsNothing: true, () {
    final after = data.change(keys: {'units': units.name});
    if (units != PlanUnits.imperial || data.units == units) return _finish(after);
    final display = data.json['display'] as Map<String, Object?>? ?? const {};
    return _finish(after.change(keys: {'display': freezeJson(changedJson(display, {'feetInches': true}))}));
  });

  /// Null leaves one as it is.
  PlanOutcome setDisplay({int? decimals, bool? feetInches}) => _edit(addsNothing: true, () {
    if (decimals != null && (decimals < 0 || decimals > PlanLimits.decimals)) {
      throw const _Refusal(PlanRefusalReason.invalidDecimals);
    }
    final old = data.json['display'] as Map<String, Object?>? ?? const {};
    final labels = data.labels;
    if ((decimals ?? labels.decimals) == labels.decimals && (feetInches ?? labels.feetInches) == labels.feetInches) {
      return const PlanUnchanged();
    }
    return _finish(
      _withKey(
        'display',
        changedJson(old, {
          if (decimals != null && decimals != labels.decimals) 'decimals': decimals == 2 ? null : decimals,
          if (feetInches != null && feetInches != labels.feetInches) 'feetInches': feetInches ? true : null,
        }),
      ),
    );
  });

  /// Takes the plan's meters as real ones.
  PlanOutcome acceptScale() => _edit(() => _finish(data.change(keys: {'scaled': true})));

  /// Scales the whole plan about [first], so that [second] is [length] away.
  /// Locks don't matter: this changes the unit, not the drawing. The tracing
  /// image goes with it, and is locked then.
  PlanOutcome setScale(PlanPoint first, PlanPoint second, double length) => _edit(() {
    final factor = _factorOf(first, second, length), image = data.image;
    if (PlanList.values.any((list) => data.itemsOf(list).any((item) => item is UnusableItem))) {
      throw const _Refusal(PlanRefusalReason.unusableItem);
    }
    if (data.hasImage && image == null) throw const _Refusal(PlanRefusalReason.unreadableImage);
    PlanPoint scaled(PlanPoint point) => first + (point - first) * factor;

    final graph = _graph;
    final at = _moved({for (var joint = 0; joint < graph.joints.length; joint++) joint}, scaled);
    final after = _withJoints(at);
    final intervals = _scaledOpenings(after, at, factor);
    return _finish(
      after.change(
        lists: {
          PlanList.openings: _mapItems<PlanOpening>(PlanList.openings, (opening) {
            final (start, end) = intervals[opening.id] ?? (opening.offset * factor, opening.far * factor);
            final width = normalize(end) - normalize(start);
            if (width < _leastSize) throw const _Refusal(PlanRefusalReason.tinySegment);
            return {'offset': _numberJson(start), 'width': _sizeJson(width)};
          }),
          PlanList.rooms: _mapItems<PlanRoom>(PlanList.rooms, (room) => {'at': _pointJson(scaled(room.at))}),
          PlanList.symbols: _mapItems<PlanSymbol>(
            PlanList.symbols,
            (symbol) => {
              'at': _pointJson(scaled(symbol.at)),
              'size': [_sizeJson(symbol.width * factor), _sizeJson(symbol.height * factor)],
            },
          ),
          PlanList.pins: _mapItems<PlanPin>(PlanList.pins, (pin) => {'at': _pointJson(scaled(pin.at))}),
        },
        keys: {
          'scaled': true,
          if (image != null) 'image': _scaledImage(image, scaled, factor),
        },
      ),
      place: scaled,
    );
  });

  static double _factorOf(PlanPoint first, PlanPoint second, double length) {
    final distance = first.distanceTo(second);
    if (!distance.isFinite) throw const _Refusal(PlanRefusalReason.outOfBounds);
    if (distance <= joinDistance) throw const _Refusal(PlanRefusalReason.samePoint);
    if (!(length > 0) || !length.isFinite) throw const _Refusal(PlanRefusalReason.invalidLength);
    return length / distance;
  }

  /// Where each opening starts and ends on the walls of [after]. An end that
  /// was at the wall's end, a joint or another opening's end is there again:
  /// what rounding left between them would grow with the scale.
  Map<String, (double, double)> _scaledOpenings(PlanData after, Map<int, PlanPoint> at, double factor) {
    final graph = _graph, scaled = after.analysis.walls;
    final onWall = <int, List<PlanOpening>>{};
    for (final opening in data.openings) {
      final wall = graph.indexOf(opening.wall);
      if (wall != null && opening.width > 2 * openingSlack) (onWall[wall] ??= []).add(opening);
    }
    final intervals = <String, (double, double)>{};
    onWall.forEach((index, openings) {
      final wall = scaled.walls[index];
      final marks = [
        (0.0, 0.0),
        (graph.walls[index].length, wall.length),
        for (final station in graph.stationsOf(index))
          if (switch (station.joint) {
                final joint? => at[joint],
                null => lineCrossing(wall.a, wall.b, scaled.walls[station.other].a, scaled.walls[station.other].b),
              }
              case final place?)
            (station.distance, wall.a.distanceTo(place)),
      ];
      final ends = [
        for (final opening in openings) ...[opening.offset, opening.far],
      ]..sort();
      final to = <double, double>{};
      (double, double)? last;
      for (final end in ends) {
        final mark = marks.where((mark) => (mark.$1 - end).abs() <= openingSlack).firstOrNull;
        if (mark != null) {
          last = (end, mark.$2);
        } else if (last == null || end - last.$1 > openingSlack) {
          last = (end, end * factor);
        }
        to[end] = last.$2;
      }
      for (final opening in openings) {
        intervals[opening.id] = (to[opening.offset]!, to[opening.far]!);
      }
    });
    return intervals;
  }

  // The tracing image

  /// Puts the picture in [file] under the plan, unlocked, with its top left
  /// corner at [at]. Its [width] and [height] are in pixels.
  PlanOutcome placeImage(
    Map<String, Object?> file, {
    required int width,
    required int height,
    required PlanPoint at,
    required double metersPerPixel,
  }) => _edit(() {
    if (data.hasImage) throw const _Refusal(PlanRefusalReason.imageThere);
    return _finishImage({
      'file': file,
      'width': width,
      'height': height,
      'at': _pointJson(at),
      'metersPerPixel': _pixelJson(metersPerPixel),
    });
  });

  /// Puts another picture in the place of the tracing image, as wide in meters
  /// and as opaque. It shows, whether or not the old one did.
  PlanOutcome replaceImage(Map<String, Object?> file, {required int width, required int height}) => _edit(() {
    final image = _image();
    return _finishImage(
      changedJson(image.json, {
        'file': file,
        'width': width,
        'height': height,
        'metersPerPixel': _pixelJson(image.metersPerPixel * image.width / width),
        'visible': null,
      }),
    );
  });

  /// Takes the tracing image away, also one that is locked or can't be used.
  PlanOutcome removeImage() => _edit(
    addsNothing: true,
    () => data.hasImage ? _finish(data.change(keys: {'image': null})) : throw const _Refusal(PlanRefusalReason.noImage),
  );

  /// Moves or turns the tracing image, about its top left corner.
  PlanOutcome changeImage({PlanPoint? at, double? angle}) => _edit(() {
    final image = _image(), degrees = angle == null ? null : _angleJson(angle);
    return _finishImage(
      changedJson(image.json, {
        if (at != null && at.normalized != image.at) 'at': _pointJson(at),
        if (degrees != null && degrees != image.angle) 'angle': degrees == 0 ? null : degrees,
      }),
    );
  });

  /// How the tracing image shows, and whether it can change. Null leaves one as
  /// it is.
  PlanOutcome showImage({double? opacity, bool? visible, bool? locked}) => _edit(addsNothing: true, () {
    final image = _image(evenLocked: true);
    if (opacity != null && !(opacity >= PlanLimits.imageOpacity && opacity <= 1)) {
      throw const _Refusal(PlanRefusalReason.invalidOpacity);
    }
    return _finishImage(
      changedJson(image.json, {
        if (opacity != null && normalizeNumber(opacity) != image.opacity)
          'opacity': normalizeNumber(opacity) == PlanImage.newOpacity
              ? null
              : jsonNumber(normalizeNumber(opacity)),
        if (visible != null && visible != image.isVisible) 'visible': visible ? null : false,
        if (locked != null && locked != image.isLocked) 'locked': locked ? true : null,
      }),
    );
  });

  /// Scales the tracing image alone about [first], so that [second] is [length]
  /// away, and locks it.
  PlanOutcome scaleImage(PlanPoint first, PlanPoint second, double length) => _edit(() {
    final image = _image(), factor = _factorOf(first, second, length);
    return _finishImage(_scaledImage(image, (point) => first + (point - first) * factor, factor));
  });

  /// The tracing image, when it can change.
  PlanImage _image({bool evenLocked = false}) {
    final image = data.image;
    if (image == null) {
      throw _Refusal(data.hasImage ? PlanRefusalReason.unreadableImage : PlanRefusalReason.noImage);
    }
    return image.isLocked && !evenLocked ? throw const _Refusal(PlanRefusalReason.imageLocked) : image;
  }

  PlanOutcome _finishImage(Map<String, Object?> json) {
    final image = freezeJson(json);
    if (readImage(image) == null) throw StateError('An edit made an image no plan can use.');
    return _finish(data.change(keys: {'image': image}));
  }

  Map<String, Object?> _scaledImage(PlanImage image, PointChange scaled, double factor) => changedJson(image.json, {
    'at': _pointJson(scaled(image.at)),
    'metersPerPixel': _pixelJson(image.metersPerPixel * factor),
    'locked': true,
  });

  // Not rounded: a step is much of a pixel, and there are thousands of them.
  static num _pixelJson(double meters) {
    if (!meters.isFinite) throw const _Refusal(PlanRefusalReason.unwritable);
    return meters > 0 ? jsonNumber(meters) : throw const _Refusal(PlanRefusalReason.imageTooSmall);
  }

  // The parts of an edit

  /// Runs [edit], on a plan that can be saved. Only one that [addsNothing] to
  /// check runs on an unchecked plan.
  PlanOutcome _edit(PlanOutcome Function() edit, {bool addsNothing = false}) {
    if (!data.isWritable) return PlanRefused._unwritable(data);
    if (!addsNothing) {
      if (data.analysis.overCap case final cap?) return PlanRefused(cap, isUnchecked: true);
    }
    try {
      return edit();
    } on _Refusal catch (refusal) {
      return PlanRefused(refusal.reason);
    }
  }

  /// The usable item with [id], when its layer can change.
  T _item<T extends UsableItem>(String id) {
    final item = data[id];
    if (item is! T) {
      throw _Refusal(item == null && data.hasId(id) ? PlanRefusalReason.unusableItem : PlanRefusalReason.notFound);
    }
    _open(item.layer);
    return item;
  }

  void _open(PlanLayer? layer) {
    if (layer == null) return;
    final state = data.layer(layer);
    if (!state.visible) throw const _Refusal(PlanRefusalReason.layerHidden);
    if (state.locked) throw const _Refusal(PlanRefusalReason.layerLocked);
  }

  String _freshId() {
    while (true) {
      final id = _newId();
      if (!data.hasId(id)) return id;
    }
  }

  PlanOutcome _add(PlanList list, Map<String, Object?> json) {
    final id = _freshId();
    final item = _read(list, {'id': id, ...json});
    return _finish(
      data.change(
        lists: {
          list: [...data.itemsOf(list), item],
        },
      ),
      created: [id],
    );
  }

  PlanOutcome _change(UsableItem old, Map<String, Object?> changes) {
    final list = switch (old) {
      PlanWall() => PlanList.walls,
      PlanOpening() => PlanList.openings,
      PlanRoom() => PlanList.rooms,
      PlanSymbol() => PlanList.symbols,
      PlanPin() => PlanList.pins,
    };
    return _finish(
      data.change(
        lists: {
          list: [for (final item in data.itemsOf(list)) identical(item, old) ? _changed(list, old, changes) : item],
        },
      ),
    );
  }

  /// [list] with the changes [changes] gives for each usable item.
  List<PlanItem> _mapItems<T extends UsableItem>(PlanList list, Map<String, Object?> Function(T item) changes) => [
    for (final item in data.itemsOf(list)) item is T ? _changed(list, item, changes(item)) : item,
  ];

  /// [item] itself when the changes change nothing.
  PlanItem _changed(PlanList list, UsableItem item, Map<String, Object?> changes) {
    if (changes.isEmpty) return item;
    final json = changedJson(item.json, changes);
    return jsonEquals(json, item.json) ? item : _read(list, json);
  }

  /// The item the next read makes of [json].
  PlanItem _read(PlanList list, Map<String, Object?> json) {
    final item = readItem(list, freezeJson(json), {});
    if (item is UnusableItem) throw StateError('An edit made an item no plan can use: $json');
    return item;
  }

  /// The plan with its joints at other places; a wall with no end there stays
  /// as it is.
  PlanData _withJoints(Map<int, PlanPoint> at) {
    final graph = _graph;
    if (at.isEmpty) return data;
    return data.change(
      lists: {
        PlanList.walls: _mapItems<PlanWall>(PlanList.walls, (wall) {
          final i = graph.indexOf(wall.id)!;
          return {
            for (final end in WallEnd.values)
              if (at[graph.jointOf(i, end)] case final to?) end.name: _pointJson(to),
          };
        }),
      },
    );
  }

  PlanData _withKey(String key, Map<String, Object?> value) =>
      data.change(keys: {key: value.isEmpty ? null : freezeJson(value)});

  // The checks every edit ends with

  /// The outcome for [after]. [place] says where a point of [data] is in it.
  /// A room that [keeps] holds for may not lose its face.
  PlanOutcome _finish(
    PlanData after, {
    List<String> created = const [],
    List<String> notes = const [],
    PointChange? place,
    bool Function(PlanRoom room)? keeps,
  }) {
    if (after == data) return const PlanUnchanged();
    final had = data.analysis;
    // Of an unchecked plan no problem and no room is known. What a delete
    // brings to light was there.
    if (had.isChecked) {
      if (after.analysis.overCap case final cap?) throw _Refusal(cap);
      // An edit never makes an item unusable, and a delete moves the places of
      // the ones there are.
      for (final problem in after.analysis.problems) {
        if (problem.place != null || had.problemSet.contains(problem)) continue;
        throw _Refusal(_reasonFor(problem.kind));
      }
    }

    final faces = had.isChecked ? after.analysis.faceOfRoom : const <String, PlanFace>{};
    final lost = {
      for (final room in after.rooms)
        if (!faces.containsKey(room.id))
          if (had.faceOfRoom[room.id] case final face?) room.id: face.labelPoint,
    };
    if (keeps != null && lost.keys.any((id) => keeps(data[id]! as PlanRoom))) {
      throw const _Refusal(PlanRefusalReason.roomLost);
    }
    var result = after;
    if (lost.isNotEmpty) {
      result = after.change(
        lists: {
          PlanList.rooms: [
            for (final item in after.itemsOf(PlanList.rooms))
              if (item is PlanRoom && lost.containsKey(item.id))
                _changed(PlanList.rooms, item, {'at': _pointJson(place?.call(lost[item.id]!) ?? lost[item.id]!)})
              else
                item,
          ],
        },
      );
    }
    _checkSize(result);
    final note = [
      ...notes,
      if (lost.isNotEmpty) _lostNote([for (final id in lost.keys) data[id]! as PlanRoom]),
    ].join(' ');
    return PlanChanged(
      result,
      PlanSwap(before: data, after: result),
      note: note.isEmpty ? null : note,
      created: List.unmodifiable(created),
    );
  }

  void _checkSize(PlanData after) {
    if (!after.isWritable) throw const _Refusal(PlanRefusalReason.unwritable);
    if (after.encodedBytes <= PlanLimits.encodedBytes || after.encodedBytes <= data.encodedBytes) return;
    throw const _Refusal(PlanRefusalReason.tooLarge);
  }

  static String _lostNote(List<PlanRoom> lost) {
    const most = 3;
    final names = [for (final room in lost.take(most)) roomName(room)];
    if (lost.length > most) names.add('${lost.length - most} more');
    final list = names.length == 1 ? names.single : '${names.take(names.length - 1).join(', ')} and ${names.last}';
    return '$list ${lost.length == 1 ? 'isn\'t' : 'aren\'t'} on a closed room any more.';
  }

  static PlanRefusalReason _reasonFor(PlanProblemKind kind) => switch (kind) {
    PlanProblemKind.unusableItem => PlanRefusalReason.unusableItem,
    PlanProblemKind.wallTooShort => PlanRefusalReason.tinySegment,
    PlanProblemKind.outOfBounds => PlanRefusalReason.outOfBounds,
    PlanProblemKind.wallsOverlap => PlanRefusalReason.overlap,
    PlanProblemKind.openingWithoutWall => PlanRefusalReason.notFound,
    PlanProblemKind.openingOutsideWall => PlanRefusalReason.openingOutsideWall,
    PlanProblemKind.openingsOverlap => PlanRefusalReason.openingsOverlap,
    PlanProblemKind.jointInOpening => PlanRefusalReason.jointInOpening,
    PlanProblemKind.roomsShareFace => PlanRefusalReason.faceTaken,
    PlanProblemKind.unreadableImage => PlanRefusalReason.unreadableImage,
    PlanProblemKind.imageOutOfBounds => PlanRefusalReason.outOfBounds,
    PlanProblemKind.imageTooSmall => PlanRefusalReason.imageTooSmall,
  };

  // Values as the data holds them

  static List<num> _pointJson(PlanPoint point) {
    final at = _checked(point).normalized;
    return [jsonNumber(at.x), jsonNumber(at.y)];
  }

  static PlanPoint _checked(PlanPoint point) =>
      point.isFinite ? point : throw const _Refusal(PlanRefusalReason.outOfBounds);

  static num _numberJson(double value) =>
      value.isFinite ? jsonNumber(normalize(value)) : throw const _Refusal(PlanRefusalReason.invalidLength);

  static num _sizeJson(double value) {
    if (!(value > 0) || !value.isFinite) throw const _Refusal(PlanRefusalReason.invalidLength);
    return value >= _leastSize
        ? jsonNumber(normalize(value))
        : throw const _Refusal(PlanRefusalReason.tinySegment);
  }

  /// The least width of an opening or side of a symbol, in meters. Less counts
  /// as nothing, not as less of it.
  static const double _leastSize = touchDistance / 2;

  static num _angleJson(double degrees) =>
      degrees.isFinite ? jsonNumber(normalizeAngle(degrees)) : throw const _Refusal(PlanRefusalReason.invalidAngle);

  static String _textJson(String text) {
    final typed = text.trim();
    return typed.isEmpty || typed.length > PlanLimits.textLength || typed.contains(controlCharacters)
        ? throw const _Refusal(PlanRefusalReason.invalidText)
        : typed;
  }

  static String _linkJson(String href) => parseNotedLink(href)?.kind == NotedLinkKind.page
      ? href.trim()
      : throw const _Refusal(PlanRefusalReason.invalidLink);
}
