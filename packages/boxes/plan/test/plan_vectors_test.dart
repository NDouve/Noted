// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';

import 'plan_test_support.dart';

/// Vectors the model disagrees with, by id, with what the model gives.
///
/// Each expects a new wall where the model gives the same snap, point and
/// label and then refuses the wall. An entry that is accepted fails too.
const Map<String, PlanRefusalReason> disputedVectors = {
  // The new wall runs along wall a: for 1 m, and for 0.08 m. P-REJECT-07 and
  // P-REJECT-08 want just that refused.
  'P-LENGTH-DIR': PlanRefusalReason.overlap,
  'P-BOUND-out': PlanRefusalReason.overlap,
  // The layer of the walls is hidden, so it takes no new one.
  'P-HIDDEN': PlanRefusalReason.layerHidden,
};

/// The step coordinates are saved to, and the noise of a double.
const double _step = 1.0000001e-9;

typedef Json = Map<String, Object?>;

Json _file(String path) => jsonDecode(File('test/fixtures/$path').readAsStringSync()) as Json;

PlanPoint _point(Object? json) {
  final [x as num, y as num] = json! as List<Object?>;
  return PlanPoint(x.toDouble(), y.toDouble());
}

/// The walls of a case, each added by the box's own command.
PlanData _build(List<Object?> walls, {Object? units = 'metric'}) {
  // One of the vectors' own walls hidden is the layer hidden: every case with
  // one has only that.
  final hidden = walls.any((wall) => (wall! as Json)['visible'] == false);
  var data = planOf(more: {'units': units, 'scaled': true});
  for (final Json wall in walls.cast()) {
    final id = wall['id']! as String;
    final added = PlanCommands(data, newId: () => id).addWall(_point(wall['a']), _point(wall['b']));
    data = (added as PlanChanged).data;
  }
  if (!hidden) return data;
  expect(walls, hasLength(1));
  return (PlanCommands(data).setLayer(PlanLayer.structure, visible: false) as PlanChanged).data;
}

String _kebab(String name) => name.replaceAllMapped(RegExp('[A-Z]'), (match) => '-${match[0]!.toLowerCase()}');

void _expectWall(PlanWall wall, Object? expected, PlanLabels labels) {
  final json = expected! as Json;
  final a = _point(json['a']), b = _point(json['b']);
  expectPoint(wall.a, a.x, a.y, _step);
  expectPoint(wall.b, b.x, b.y, _step);
  expect(wall.length, near(json['lengthM']! as num, 2 * _step));
  expect(labels.length(wall.length), json['label']);
}

void _expectRoom(PlanData data, PlanFace face, Json expected) {
  expect(face.area, near(expected['areaM2']! as num));
  expect(face.perimeter, near(expected['perimeterM']! as num));
  expect(data.labels.area(face.area!), expected['areaLabel']);
  expect(data.labels.length(face.perimeter!), expected['perimeterLabel']);
}

/// A wall drawn from an anchor to a snapped or typed point.
void _wallEnd(String id, Json input, Json expected) {
  final data = _build(input['walls']! as List<Object?>, units: input['units']);
  final bytes = encoded(data);
  final raw = _point(input['raw']), anchor = _point(input['anchor']);
  final typed = input['typed']! as Json;
  final override = input['override'] == true;
  final snapped = snapPoint(
    data,
    raw,
    anchor: anchor,
    radius: (input['radiusM']! as num).toDouble(),
    grid: (input['gridM'] as num?)?.toDouble() ?? 0.1,
    kinds: {
      if (!override)
        for (final kind in input['activeSnaps'] as List<Object?>? ?? const [])
          PlanSnapKind.values.byName(kind! as String),
    },
  );
  final (:snap, refused: reason) = typedPoint(
    snapped,
    raw: raw,
    anchor: anchor,
    units: data.units,
    length: typed['length'] as String?,
    angle: typed['angleDeg']?.toString(),
  );
  final outcome = snap == null
      ? PlanRefused(reason!)
      : PlanCommands(data, newId: () => 'drawn').addWall(anchor, snap.point);
  if (expected['status'] == 'reject') {
    expect(outcome, isA<PlanRefused>());
    expect(_kebab((outcome as PlanRefused).reason.name), expected['reason']);
    expect(encoded(data), bytes);
    return;
  }
  expect(expected['status'], 'ok');
  expect(snap!.kind.name, expected['snap']);
  if (disputedVectors[id] case final gives?) {
    expect((outcome as PlanRefused).reason, gives, reason: '$id is no longer disputed');
    final wall = expected['wall']! as Json, end = _point(wall['b']);
    expectPoint(snap.point, end.x, end.y, _step);
    expect(data.labels.length(anchor.distanceTo(snap.point)), wall['label']);
    return;
  }
  expect(outcome, isA<PlanChanged>());
  _expectWall((outcome as PlanChanged).data['drawn']! as PlanWall, expected['wall'], data.labels);
}

void _closedRoom(String id, Json input, Json expected) {
  final data = _build(input['walls']! as List<Object?>, units: input['units']);
  final walls = expected['walls']! as List<Object?>;
  expect(data.walls, hasLength(walls.length));
  for (final (i, wall) in data.walls.indexed) {
    _expectWall(wall, walls[i], data.labels);
  }
  final outcome = PlanCommands(data).nameRoom(_point(input['seed']), input['name']! as String);
  final room = expected['room'] as Json?;
  if (room == null) {
    expect(expected['status'], 'no-room');
    expect((outcome as PlanRefused).reason, PlanRefusalReason.notClosed);
    return;
  }
  expect(expected['status'], 'ok');
  final named = (outcome as PlanChanged).data;
  expect(named.rooms.single.name, room['name']);
  _expectRoom(named, named.analysis.faceOfRoom.values.single, room);
}

void _scale(String id, Json input, Json expected) {
  final points = input['imagePoints']! as List<Object?>;
  final first = _point(points[0]), second = _point(points[1]);
  final length = parseLength((input['typed']! as Json)['length']! as String, PlanUnits.metric);
  final scale = length == null ? null : ImageScale.of(first, second, length);
  if (expected['status'] == 'reject') {
    expect(scale, isNull);
    return;
  }
  expect(expected['status'], 'ok');
  expect(scale!.metersPerPixel, near(expected['metersPerImagePixel']! as num, 1e-9));
  final drawn = PlanCommands(planOf(more: {'scaled': true})).addWall(scale.toPlan(first), scale.toPlan(second));
  final data = (drawn as PlanChanged).data;
  _expectWall(data.walls.single, expected['wall'], data.labels);
}

/// A whole plan of the fixtures' own form, built with the box's commands.
void _fixture(String id, Json input, Json expected) {
  final name = input['fixture']! as String;
  final fixture = _file('vectors/$name');
  var data = _build(fixture['walls']! as List<Object?>);
  final walls = expected['walls']! as List<Object?>;
  expect(data.walls, hasLength(expected['wallCount']! as int));
  for (final (i, wall) in data.walls.indexed) {
    _expectWall(wall, walls[i], data.labels);
  }
  final rejected = <Object?>[];
  for (final Json opening in (fixture['openings'] as List<Object?>? ?? const []).cast()) {
    final bytes = encoded(data);
    final outcome = PlanCommands(data).addOpening(
      OpeningKind.values.byName(opening['kind']! as String),
      opening['wall']! as String,
      offset: (opening['offsetM']! as num).toDouble(),
      width: (opening['widthM']! as num).toDouble(),
    );
    if (outcome is PlanChanged) {
      data = outcome.data;
    } else {
      expect((outcome as PlanRefused).reason, PlanRefusalReason.openingOutsideWall);
      expect(encoded(data), bytes);
      rejected.add(opening['id']);
    }
  }
  expect(data.openings, hasLength(expected['openingCount']! as int));
  expect(rejected, expected['rejectedOpeningIds']);
  for (final Json item in [
    ...(fixture['symbols'] as List<Object?>? ?? const []).cast<Json>(),
    ...(fixture['furniture'] as List<Object?>? ?? const []).cast<Json>(),
  ]) {
    final kind = SymbolKind.values.singleWhere((kind) => kind.id == item['kind']);
    expect(kind.layer.name, item['layer']);
    data = changed(data, PlanCommands(data).addSymbol(kind, _point(item['at']))).data;
  }
  for (final Json item in (fixture['pins'] as List<Object?>? ?? const []).cast()) {
    data = changed(data, PlanCommands(data).addPin(_point(item['at']), item['href']! as String)).data;
  }
  final room = expected['room'] as Json?;
  if (room == null) return;
  final json = (fixture['rooms']! as List<Object?>).single! as Json;
  final outline = [for (final corner in json['outline']! as List<Object?>) _point(corner)];
  final face = data.analysis.faces.single;
  expect(face.points.toSet(), outline.toSet());
  _expectRoom(data, face, room);
  data = changed(data, PlanCommands(data).nameRoom(face.labelPoint, json['name']! as String)).data;
  expect(data.analysis.problems, isEmpty);
  expect(data.analysis.faceOfRoom, hasLength(1));
}

void main() {
  const families = {
    'original-fixture-expectations.json': (3, _fixture),
    'precise-entry.json': (39, _wallEnd),
    'rooms.json': (32, _closedRoom),
    'scale.json': (9, _scale),
    'snapping.json': (95, _wallEnd),
  };
  final cases = {
    for (final name in families.keys) name: (_file('vectors/$name')['cases']! as List<Object?>).cast<Json>(),
  };

  test('all 178 cases are here, each id once', () {
    final ids = [for (final list in cases.values) ...list.map((vector) => vector['id'])];
    expect(ids, hasLength(178));
    expect(ids.toSet(), hasLength(178));
    expect(ids, containsAll(disputedVectors.keys));
    for (final MapEntry(key: name, value: (count, _)) in families.entries) {
      expect(cases[name], hasLength(count), reason: name);
    }
  });

  test('the eight files and the three fixtures are here, the fixtures the same twice', () {
    List<String> names(String folder) =>
        [for (final file in Directory('test/fixtures/$folder').listSync()) file.uri.pathSegments.last]..sort();
    expect(names('vectors'), hasLength(8));
    expect(names('plans'), ['concave.json', 'invalid-opening.json', 'rectangle.json']);
    for (final name in names('plans')) {
      expect(_file('plans/$name'), _file('vectors/$name'));
    }
  });

  for (final MapEntry(key: name, value: (_, run)) in families.entries) {
    group(name, () {
      for (final vector in cases[name]!) {
        final id = vector['id']! as String;
        test(id, () => run(id, vector['input']! as Json, vector['expected']! as Json));
      }
    });
  }
}
