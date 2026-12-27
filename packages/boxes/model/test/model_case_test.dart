// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';

/// The rack as Bambu Studio lays it out: each part a component in another part
/// of the package, around its own middle, moved to its place.
final _bambuRack = () {
  final objects = <String>[], placed = <String>[];
  for (final (i, (_, solid)) in rack.indexed) {
    final bounds = [
      for (var axis = 0; axis < 3; axis++) [for (var j = axis; j < solid.length; j += 3) solid[j]]..sort(),
    ];
    final middle = [for (final values in bounds) (values.first + values.last) / 2];
    objects.add(objectXml(i + 1, meshXml([for (final (j, value) in solid.indexed) value - middle[j % 3]])));
    placed.add(component(i + 1, path: '/3D/Objects/rack.model', transform: moveBy(middle[0], middle[1], middle[2])));
  }
  return threeMf(
    modelXml(
      attributes: 'unit="millimeter" requiredextensions="p"',
      resources: objectXml(8, components(placed)),
      build: item(8, transform: moveBy(128, 128.5, 0)),
    ),
    more: {
      '3D/Objects/rack.model': modelXml(resources: objects.join()),
      'Metadata/model_settings.config': bambuSettings(8, 'Rack', [
        for (final (i, (name, _)) in rack.indexed) (i + 1, name, 'normal_part'),
      ]),
    },
  );
}();

void main() {
  test('the rack is 450 x 600 x 180 mm in every form', () {
    final files = [
      (ModelFormat.stl, binaryStl([for (final (_, solid) in rack) ...solid])),
      (ModelFormat.stl, bytesOf(textStl(rack))),
      (ModelFormat.threeMf, plainThreeMf(rack)),
      (ModelFormat.threeMf, _bambuRack),
    ];
    for (final (i, (format, bytes)) in files.indexed) {
      final mesh = readModel(bytes, format, ModelLimits.desktop);
      expectWhole(mesh);
      final [width, depth, height] = sizeOf(mesh);
      expect(width, closeTo(450, 0.005), reason: 'file $i');
      expect(depth, closeTo(600, 0.005), reason: 'file $i');
      expect(height, closeTo(180, 0.005), reason: 'file $i');
      expect((mesh.triangleCount, mesh.skipped), (84, 0));
      if (i > 0) expect(namesOf(mesh), [for (final (name, _) in rack) name]);
    }
  });

  test('a prism, far from zero, in inches', () {
    // Numbers a binary STL holds exactly.
    final far = [for (final value in prism(3, 4, 0.5)) value + 1e6];
    for (final (format, bytes) in [
      (ModelFormat.stl, binaryStl(far)),
      (ModelFormat.stl, bytesOf(textStl([('a', far)]))),
      (ModelFormat.threeMf, plainThreeMf([('a', far)], unit: 'inch')),
    ]) {
      final mesh = readModel(bytes, format, ModelLimits.desktop);
      expect(sizeOf(mesh), [3, 4, 0.5]);
      expect(boundsOf(mesh)!.min, (x: 1e6, y: 1e6, z: 1e6));
      expect((mesh.triangleCount, mesh.vertexCount), (8, 6));
      expect(mesh.unit, format == ModelFormat.stl ? null : ModelFileUnit.inch);
    }
  });

  test('bracket-ascii.stl', () {
    final mesh = readModel(fixture('bracket-ascii.stl'), ModelFormat.stl, ModelLimits.desktop);
    expectWhole(mesh);
    expect(namesOf(mesh), ['Base plate', 'Rib']);
    expect(boundsOf(mesh), const ModelBounds((x: -20, y: -12.5, z: 0), (x: 20, y: 12.5, z: 25)));
    expect(sizeOf(mesh), [40, 25, 25]);
    expect(boundsOf(mesh, shown: {'1'})!.width, 18.25);
    expect(volume6(mesh), closeTo(6 * (40 * 25 * 3 + 18.25 * 3 * 22 / 2), 1e-6));
  });

  test('lid-bambu.3mf', () {
    final mesh = readModel(fixture('lid-bambu.3mf'), ModelFormat.threeMf, ModelLimits.desktop);
    expectWhole(mesh);
    expect(namesOf(mesh), ['Lid', 'Handle']);
    expect(keysOf(mesh), ['0.0', '0.1']);
    expect(mesh.notes, unorderedEquals([ModelNote.modifier, ModelNote.support]));
    expect(boundsOf(mesh), const ModelBounds((x: 98, y: 108, z: 0), (x: 158, y: 148, z: 14)));
  });
}
