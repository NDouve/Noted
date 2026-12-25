// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';

ModelMesh _read(
  String model, {
  Map<String, String> more = const {},
  ModelLimits limits = ModelLimits.desktop,
  ModelReadMeter? meter,
}) => readThreeMf(threeMf(model, more: more), limits, meter: meter);

/// A model with one cube of side 1 as object 1, and what is given.
String _cube({String resources = '', String? build, String attributes = 'unit="millimeter"'}) => modelXml(
  attributes: attributes,
  resources: objectXml(1, meshXml(box(1, 1, 1)), name: 'Cube') + resources,
  build: build ?? item(1),
);

/// A mesh of one triangle, with parts of it replaced.
String _mesh({String? vertices, String? triangles}) =>
    '<mesh><vertices>${vertices ?? '<vertex x="0" y="0" z="0"/><vertex x="1" y="0" z="0"/><vertex x="0" y="1" z="0"/>'}'
    '</vertices><triangles>${triangles ?? '<triangle v1="0" v2="1" v3="2"/>'}</triangles></mesh>';

ModelMesh _readMesh(String mesh, [ModelLimits limits = ModelLimits.desktop]) => readThreeMf(oneMesh(mesh), limits);

void main() {
  group('shapes', () {
    test('a cube, stored and deflated', () {
      for (final deflate in [true, false]) {
        final mesh = readThreeMf(plainThreeMf([('Cube', box(10, 20, 30))], deflate: deflate), ModelLimits.desktop);
        expectWhole(mesh);
        expect((mesh.triangleCount, mesh.vertexCount, mesh.skipped), (12, 8, 0));
        expect(sizeOf(mesh), [10, 20, 30]);
        expect(volume6(mesh), 6 * 6000);
        expect([mesh.format, mesh.unit, mesh.notes], [ModelFormat.threeMf, ModelFileUnit.mm, isEmpty]);
        expect([...keysOf(mesh), ...namesOf(mesh)], ['0', 'Cube']);
      }
    });

    test('the unit is the file’s; without one it is the millimeter', () {
      for (final unit in ModelFileUnit.values) {
        final mesh = readThreeMf(plainThreeMf([('a', box(1, 1, 1))], unit: unit.name3mf), ModelLimits.desktop);
        expect([mesh.unit, ...sizeOf(mesh)], [unit, 1, 1, 1]);
      }
      expect(_read(_cube(attributes: '')).unit, ModelFileUnit.mm);
      expect(() => _read(_cube(attributes: 'unit="parsec"')), refuses('has the unit “parsec”, which isn’t known'));
      expect(() => _read(_cube(attributes: 'unit=""')), refuses('which isn’t known'));
    });

    test('the corners are the file’s own numbers', () {
      final mesh = _readMesh(
        _mesh(
          vertices:
              '<vertex x="0.1" y="1e-3" z="-0"/><vertex x="1000000.1" y="0" z="0"/><vertex x=" 0 " y="+1" z="0"/>',
        ),
      );
      expect(mesh.positions, [0.1, 0.001, 0, 1000000.1, 0, 0, 0, 1, 0]);
    });

    test('a point is a row: turned first, then moved', () {
      // A quarter turn about Z: X becomes Y.
      final mesh = _read(
        modelXml(
          resources: objectXml(1, meshXml(box(10, 20, 30))),
          build: item(1, transform: ' 0 1 0\n-1 0 0  0 0 1\t100 0 5 '),
        ),
      );
      final bounds = boundsOf(mesh)!;
      expect(bounds, const ModelBounds((x: 80, y: 0, z: 5), (x: 100, y: 10, z: 35)));
      expect(volume6(mesh), closeTo(6 * 6000, 1e-6));
    });

    test('components in components: the inner transform comes first', () {
      final mesh = _read(
        modelXml(
          resources:
              objectXml(1, meshXml(box(1, 2, 3))) +
              objectXml(2, components([component(1, transform: moveBy(10, 0, 0))])) +
              objectXml(3, components([component(2, transform: '2 0 0 0 2 0 0 0 2 0 0 0'), component(1)])),
          build: item(3, transform: moveBy(0, 0, 100)) + item(1),
        ),
      );
      expect(keysOf(mesh), ['0.0.0', '0.1', '1']);
      expect(boundsOf(mesh, shown: {'0.0.0'}), const ModelBounds((x: 20, y: 0, z: 100), (x: 22, y: 4, z: 106)));
      expect(boundsOf(mesh, shown: {'0.1'}), const ModelBounds((x: 0, y: 0, z: 100), (x: 1, y: 2, z: 103)));
      expect(boundsOf(mesh, shown: {'1'}), const ModelBounds((x: 0, y: 0, z: 0), (x: 1, y: 2, z: 3)));
    });

    test('a transform that mirrors turns the triangles round, one that does twice doesn’t', () {
      const mirror = '-1 0 0 0 1 0 0 0 1 0 0 0';
      ModelMesh mesh(String? inner, String? outer) => _read(
        modelXml(
          resources: objectXml(1, meshXml(box(1, 2, 3))) + objectXml(2, components([component(1, transform: inner)])),
          build: item(2, transform: outer),
        ),
      );
      for (final (inner, outer) in [(mirror, null), (null, mirror), (mirror, mirror), (null, null)]) {
        expect(volume6(mesh(inner, outer)), 36, reason: '$inner, $outer');
      }
      expect(boundsOf(mesh(mirror, null))!.min.x, -1);
    });

    test('one that flattens leaves its item out', () {
      for (final flat in [
        '1 0 0 0 1 0 0 0 0 0 0 0',
        '1 2 3 2 4 6 0 0 1 0 0 0',
        '0.1 0.2 0.3 0.3 0.6 0.9 1 0 0 0 0 0',
      ]) {
        final mesh = _read(_cube(build: item(1, transform: flat) + item(1)));
        expect([...keysOf(mesh), ...mesh.notes], ['1', ModelNote.singular], reason: flat);
      }
      // Nor does it take room: not one in itself, and not two that only flatten
      // together, by rounding.
      const thin = '1 0 0 0 1 0 0 1 1e-7 0 0 0';
      for (final (inner, outer) in [('1 0 0 0 1 0 0 0 0 0 0 0', null), (thin, thin)]) {
        final mesh = _read(
          _cube(
            resources: objectXml(2, components([component(1, transform: inner), component(1)])),
            build: item(1) + item(2, transform: outer),
          ),
          limits: smallLimits(triangles: 24, vertices: 16),
        );
        expect([...keysOf(mesh), ...mesh.notes], ['0', '1.1', ModelNote.singular], reason: '$outer');
      }
      // Very small, or very flat, isn't flat.
      final small = _read(_cube(build: item(1, transform: '1e-9 0 0 0 1e-9 0 0 0 1e-14 0 0 0')));
      expect(small.triangleCount, 12);
      expect(() => _read(_cube(build: item(1, transform: '0 0 0 0 0 0 0 0 0 0 0 0'))), refuses('has no triangles'));
    });

    test('triangles without an area are skipped, and an object of only those is noted', () {
      final mesh = _readMesh(_mesh(triangles: '<triangle v1="0" v2="1" v3="2"/><triangle v1="0" v2="0" v3="2"/>'));
      expect((mesh.triangleCount, mesh.skipped), (1, 1));
      final flat = objectXml(2, _mesh(triangles: '<triangle v1="0" v2="0" v3="2"/>'));
      for (final none in [flat, objectXml(2, ''), objectXml(2, components([]))]) {
        final others = _read(_cube(resources: none, build: item(2) + item(1)));
        expect([...keysOf(others), ...others.notes], ['1', ModelNote.empty], reason: none);
      }
    });

    test('transforms that can’t be read refuse the file', () {
      for (final text in [
        '1 0 0 0 1 0 0 0 1 0 0',
        '1 0 0 0 1 0 0 0 1 0 0 0 0',
        '1 0 0 0 1 0 0 0 1 0 0 nan',
        '1 0 0 0 1 0 0 0 1 0 0 1e999',
        '1,0,0,0,1,0,0,0,1,0,0,0',
        '',
        '1 ' * 5000,
      ]) {
        expect(() => _read(_cube(build: item(1, transform: text))), refuses('has a transform that can’t be read'));
      }
      expect(() => _read(_cube(build: item(1, transform: '1e300 0 0 0 1 0 0 0 1 0 0 0'))), refuses('too far away'));
    });
  });

  group('names and what is left out', () {
    test('supports are left out and noted, wherever they are', () {
      final mesh = _read(
        _cube(
          resources:
              objectXml(2, meshXml(box(9, 9, 9)), type: 'support') +
              objectXml(3, meshXml(box(9, 9, 9)), type: 'solidsupport') +
              objectXml(4, components([component(2), component(1), component(3)])) +
              objectXml(5, components([component(1)]), type: 'support') +
              objectXml(6, meshXml(box(1, 1, 1)), type: 'other'),
          build: item(2) + item(4) + item(5) + item(6),
        ),
      );
      expect([...keysOf(mesh), ...mesh.notes], ['1.1', '3', ModelNote.support]);
      expect(
        () => _read(
          modelXml(
            resources: objectXml(2, meshXml(box(1, 1, 1)), type: 'support'),
            build: item(2),
          ),
        ),
        refuses('has nothing to show besides supports and modifiers'),
      );
    });

    test('Bambu’s settings name parts and say which are none', () {
      final settings = bambuSettings(9, 'Assembly', [
        (1, 'Named here', 'normal_part'),
        (2, 'Side &amp; back', 'normal_part'),
        (3, 'b', 'support_blocker'),
        (4, 'c', 'support_enforcer'),
        (5, 'd', 'modifier_part'),
        (6, 'e', 'negative_part'),
      ]);
      final model = modelXml(
        resources:
            objectXml(1, meshXml(box(1, 1, 1)), name: 'Its own name') +
            [for (var id = 2; id <= 7; id++) objectXml(id, meshXml(box(1, 1, 1)))].join() +
            objectXml(9, components([for (var id = 1; id <= 7; id++) component(id)])) +
            objectXml(10, components([component(3)]), name: 'Group'),
        build: item(9) + item(10) + item(3),
      );
      final mesh = _read(model, more: {'Metadata/model_settings.config': settings});
      expect(keysOf(mesh), ['0.0', '0.1', '0.6', '1.0', '2']);
      // The parts of another object, and an object by itself, aren't meant.
      expect(namesOf(mesh), ['Its own name', 'Side & back', 'Assembly', 'Group', 'Part 5']);
      expect(mesh.notes, unorderedEquals([ModelNote.support, ModelNote.modifier]));
      expect(namesOf(_read(model.replaceFirst(item(9), item(1)))).first, 'Its own name');
    });

    test('an object by itself takes the settings’ name for it', () {
      final mesh = _read(
        modelXml(resources: objectXml(4, meshXml(box(1, 1, 1))), build: item(4)),
        more: {'Metadata/model_settings.config': bambuSettings(4, 'Hook', [])},
      );
      expect(namesOf(mesh), ['Hook']);
    });

    test('settings that can’t be read only cost the names', () {
      final model = modelXml(resources: objectXml(4, meshXml(box(1, 1, 1))), build: item(4));
      final good = bambuSettings(4, 'Hook', []);
      for (final settings in [
        good.substring(0, good.length - 12),
        good.replaceFirst('<object', '<object id="9"/>' * ModelLimits.objects + '<object'),
        good.replaceFirst('</object>', '${'<part id="1"/>' * (ModelLimits.componentVisits + 1)}</object>'),
        '<!DOCTYPE a>$good',
        '',
        good.replaceFirst('<object', '<object ${[for (var i = 0; i < 65; i++) 'a$i=""'].join(' ')}'),
        good.replaceAll('config>', 'other>'),
        good.replaceFirst('id="4"', 'id="four"'),
        good + ' ' * (9 << 20),
      ]) {
        for (final place in ['Metadata/model_settings.config', 'Metadata/Slic3r_PE_model.config']) {
          // They may have named supports, which are now shown.
          final mesh = _read(model, more: {place: settings});
          expect([...namesOf(mesh), ...mesh.notes], ['Part 1', ModelNote.settings]);
        }
      }
      expect(_read(model).notes, isEmpty);
    });

    test('names are on one line, in their own order, and cut', () {
      String named(String name) => namesOf(
        _read(
          modelXml(
            resources: objectXml(1, meshXml(box(1, 1, 1)), name: name),
            build: item(1),
          ),
        ),
      ).single;
      expect(named(' a\n\tb&#x202E;c&#1;d&#x2066; '), 'a b c d');
      expect(named('é' * 300), 'é' * 100);
      expect(named('&#x202E;'), 'Part 1');
    });

    test('materials are noted', () {
      const colors = '<basematerials id="7"><base name="a" displaycolor="#FF0000"/></basematerials>';
      expect(_read(_cube(resources: colors)).notes, [ModelNote.materials]);
      expect(_read(_cube(resources: '<m:colorgroup id="7"><m:color color="#FF0000"/></m:colorgroup>')).notes, [
        ModelNote.materials,
      ]);
    });
  });

  group('PrusaSlicer’s volumes', () {
    // Five cubes in a row in one mesh, of 12 triangles each.
    final model = modelXml(
      resources: objectXml(7, meshXml([for (var i = 0; i < 5; i++) ...box(1, 1, 1, 10.0 * i)])),
      build: item(7, transform: moveBy(100, 0, 0)),
    );
    ModelMesh read(String settings, {String place = 'Metadata/Slic3r_PE_model.config', String? of}) =>
        _read(of ?? model, more: {place: settings});
    double left(ModelMesh mesh, String key) => boundsOf(mesh, shown: {key})!.min.x;

    test('are parts with their own names; what is in none is the object’s', () {
      final mesh = read(prusaSettings(7, 'Rack', [(12, 23, 'Shelf', 'ModelPart'), (36, 47, '', 'ModelPart')]));
      expectWhole(mesh);
      expect([...keysOf(mesh)], ['0.v0', '0.v1', '0']);
      expect(namesOf(mesh), ['Shelf', 'Part 2', 'Rack']);
      expect([for (final key in keysOf(mesh)) left(mesh, key)], [110, 130, 100]);
      expect([for (final part in mesh.parts) part.triangles], [12, 12, 36]);
      expect(boundsOf(mesh, shown: {'0'})!.max.x, 141);
      expect(mesh.notes, isEmpty);
      // In any order in the file, which their keys keep.
      final turned = read(prusaSettings(7, 'Rack', [(36, 47, 'b', 'ModelPart'), (12, 23, 'a', 'ModelPart')]));
      expect([...namesOf(turned), ...turned.notes], ['b', 'a', 'Rack']);
    });

    test('that aren’t parts are left out and noted', () {
      for (final (type, note) in [
        ('SupportBlocker', ModelNote.support),
        ('SupportEnforcer', ModelNote.support),
        ('ParameterModifier', ModelNote.modifier),
        ('NegativeVolume', ModelNote.modifier),
        ('1', ModelNote.modifier),
      ]) {
        final mesh = read(prusaSettings(7, 'Rack', [(0, 11, 'a', type), (12, 59, 'b', 'ModelPart')]));
        // Its place in the file stays its place.
        expect([...keysOf(mesh), ...namesOf(mesh), ...mesh.notes], ['0.v1', 'b', note], reason: type);
        expect(left(mesh, '0.v1'), 110);
      }
      expect(
        () => read(prusaSettings(7, 'Rack', [(0, 59, 'a', 'SupportBlocker')])),
        refuses('has nothing to show besides supports and modifiers'),
      );
    });

    test('older files only mark a modifier, and the type comes before the mark', () {
      final old = prusaSettings(7, 'Rack', [
        (0, 11, 'a', 'ParameterModifier'),
        (12, 59, 'b', 'ModelPart'),
      ]).replaceAll(RegExp('.*volume_type.*\n'), '');
      final mesh = read(old);
      expect([...keysOf(mesh), ...mesh.notes], ['0.v1', ModelNote.modifier]);
      expect(keysOf(read(old.replaceAll('key="modifier" value="1"', 'key="modifier" value="0"'))), ['0.v0', '0.v1']);
      final both = prusaSettings(7, 'Rack', [(0, 11, 'a', 'ParameterModifier'), (12, 59, 'b', 'ModelPart')]);
      final part = both.replaceAll('value="ParameterModifier"', 'value="ModelPart"');
      expect(keysOf(read(part)), ['0.v0', '0.v1']);
    });

    test('that don’t fit the mesh leave the object whole, and that is noted', () {
      const support = 'SupportBlocker';
      for (final volumes in [
        [(0, 12, 'a', support), (12, 59, 'b', 'ModelPart')],
        [(12, 59, 'b', 'ModelPart'), (0, 12, 'a', support)],
        [(11, 0, 'a', support)],
        [(0, 60, 'a', support)],
        [(60, 60, 'a', support)],
        [(-1, 11, 'a', support)],
        [(0, 4294967295, 'a', support)],
      ]) {
        final mesh = read(prusaSettings(7, 'Rack', volumes));
        expect([...keysOf(mesh), ...namesOf(mesh), ...mesh.notes], ['0', 'Rack', ModelNote.settings]);
        expect(mesh.triangleCount, 60);
      }
      final one = read(prusaSettings(7, 'Rack', [(59, 59, 'a', 'ModelPart')]));
      expect([for (final part in one.parts) part.triangles], [1, 59]);
    });

    test('are found in SuperSlicer’s and Slic3r’s settings, once', () {
      final settings = prusaSettings(7, 'Rack', [(0, 59, 'a', 'ModelPart')]);
      for (final place in ['Metadata/SuperSlicer_model.config', 'Metadata/Slic3r_model.config']) {
        expect(keysOf(read(settings, place: place)), ['0.v0']);
        final other = settings.replaceFirst('value="a"', 'value="other"');
        final both = _read(model, more: {'Metadata/Slic3r_PE_model.config': settings, place: other});
        expect([...keysOf(both), ...namesOf(both), ...both.notes], ['0.v0', 'a']);
      }
    });

    test('belong to a mesh of the start part, wherever it is used', () {
      final settings = {
        'Metadata/Slic3r_PE_model.config': prusaSettings(1, 'Pair', [
          (0, 5, 'a', 'ModelPart'),
          (6, 11, 'b', 'SupportBlocker'),
        ]),
        'a.model': modelXml(resources: objectXml(1, meshXml(box(1, 1, 1)), name: 'Other')),
      };
      final mesh = _read(
        _cube(
          resources: objectXml(2, components([component(1), component(1, path: '/a.model'), component(1)])),
          build: item(2),
        ),
        more: settings,
      );
      expect([...keysOf(mesh), ...namesOf(mesh)], ['0.0.v0', '0.1', '0.2.v0', 'a', 'Other', 'a']);
    });

    test('count toward the caps by what is shown, and by how many there are', () {
      final settings = prusaSettings(7, 'Rack', [(0, 11, 'a', 'SupportBlocker'), (12, 23, 'b', 'ModelPart')]);
      final twice = model.replaceFirst('</build>', '${item(7)}</build>');
      ModelMesh limited(int triangles, int vertices) => _read(
        twice,
        more: {'Metadata/Slic3r_PE_model.config': settings},
        limits: smallLimits(triangles: triangles, vertices: vertices),
      );
      // 48 of 60 triangles, two times. The corners are those of the mesh, two
      // times, though those of the support aren't held in the end.
      expect([limited(96, 80).triangleCount, limited(96, 80).vertexCount], [96, 64]);
      expect(() => limited(95, 80), refuses('more than 95 triangles'));
      expect(() => limited(96, 79), refuses('more than 79 corners'));

      final many = objectXml(7, meshXml([for (var i = 0; i < 90; i++) ...box(1, 1, 1, 2.0 * i)]));
      String built(int items) => modelXml(resources: many, build: item(7) * items);
      final all = {
        'Metadata/Slic3r_PE_model.config': prusaSettings(7, 'Rack', [
          for (var i = 0; i < 1001; i++) (i, i, '', i < 1000 ? 'SupportBlocker' : 'ModelPart'),
        ]),
      };
      // 1,002 for each: the item and its volumes.
      expect(_read(built(19), more: all).parts, hasLength(38));
      expect(() => _read(built(20), more: all), refuses('has more than 20,000 components'));
    });

    test('share the corners of their mesh, so any number fits the same caps', () {
      const kind = 'ModelPart';
      final limits = smallLimits(triangles: 60, vertices: 40);
      for (final volumes in [
        [(0, 59, 'a', kind)],
        // Cut through the cubes, so that neighbors have corners in common.
        [(0, 14, 'a', kind), (15, 29, 'b', kind), (30, 44, 'c', kind), (45, 59, 'd', kind)],
        [(3, 14, 'a', kind), (17, 29, 'b', kind)],
        [for (var i = 0; i < 60; i++) (i, i, '', kind)],
      ]) {
        final mesh = _read(
          model,
          more: {'Metadata/Slic3r_PE_model.config': prusaSettings(7, 'Rack', volumes)},
          limits: limits,
        );
        expectWhole(mesh);
        expect([mesh.triangleCount, mesh.vertexCount], [60, 40], reason: '${volumes.length}');
      }
    });

    test('never hold more corners than are counted before', () {
      final twice = model.replaceFirst('</build>', '${item(7)}</build>');
      void check(int shown, List<(int, int, String, String)> volumes) {
        final int counted = 2 * math.min<int>(40, 3 * shown);
        ModelMesh limited(int most) => _read(
          twice,
          more: {'Metadata/Slic3r_PE_model.config': prusaSettings(7, 'Rack', volumes)},
          limits: smallLimits(triangles: 120, vertices: most),
        );
        expect(limited(counted).vertexCount, lessThanOrEqualTo(counted), reason: '$volumes');
        expect(() => limited(counted - 1), refuses('more than ${counted - 1} corners'), reason: '$volumes');
      }

      // The mesh itself has 40, so fewer than 7 triangles can't be told apart.
      check(7, [(0, 52, '', 'SupportBlocker'), (53, 55, '', 'ModelPart')]);
      check(13, [(13, 59, '', 'SupportBlocker')]);
      check(14, [(14, 59, '', 'SupportBlocker')]);
      final random = math.Random(4);
      for (var i = 0; i < 150; i++) {
        final volumes = <(int, int, String, String)>[];
        var shown = 60;
        for (var next = random.nextInt(9); next < 60; next += random.nextInt(9)) {
          final last = math.min(59, next + random.nextInt(12)), isPart = random.nextInt(3) == 0;
          volumes.add((next, last, '', isPart ? 'ModelPart' : 'SupportBlocker'));
          if (!isPart) shown -= last + 1 - next;
          next = last + 1;
        }
        if (shown >= 7) check(shown, volumes);
      }
    });

    test('share no corners with another use of the mesh, also after one without triangles', () {
      // The last volume is a triangle without an area.
      final flat = [
        ...box(1, 1, 1),
        ...const [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0],
      ];
      final mesh = _read(
        modelXml(resources: objectXml(7, meshXml(flat)), build: item(7) + item(7)),
        more: {
          'Metadata/Slic3r_PE_model.config': prusaSettings(7, 'Rack', [
            (0, 11, 'a', 'ModelPart'),
            (12, 12, 'b', 'ModelPart'),
          ]),
        },
      );
      expect([...keysOf(mesh), mesh.vertexCount], ['0.v0', '1.v0', 16]);
    });

    test('have the edges, corners and snaps they would have alone', () {
      // Two cubes, one on the other.
      const kind = 'ModelPart';
      final cubes = [...box(4, 4, 4), ...box(4, 4, 4, 0, 0, 4)];
      ModelMesh cut(List<(int, int, String, String)> volumes) => _read(
        modelXml(resources: objectXml(7, meshXml(cubes)), build: item(7)),
        more: {'Metadata/Slic3r_PE_model.config': prusaSettings(7, 'Rack', volumes)},
      );
      final shared = cut([(0, 11, 'a', kind), (12, 23, 'b', kind)]);
      expect(shared.vertexCount, 12);
      final alone = _read(
        modelXml(
          resources: objectXml(1, meshXml(box(4, 4, 4))) + objectXml(2, meshXml(box(4, 4, 4, 0, 0, 4))),
          build: item(1) + item(2),
        ),
      );
      expect(alone.vertexCount, 16);
      List<Object> lines(ModelMesh mesh) {
        final edges = sharpEdgesOf(mesh);
        return [
          edges.parts,
          {
            for (var i = 0; i < edges.length; i++)
              '${edges.parts[i]} ${([
                for (final end in [0, 1]) '${pointOfVertex(mesh, edges.ends[2 * i + end])}',
              ]..sort())}',
          },
        ];
      }

      SnapCorners cornersOf(ModelMesh mesh) => snapCornersOf(mesh, sharpEdgesOf(mesh));
      Set<String> places(ModelMesh mesh) {
        final corners = cornersOf(mesh);
        return {
          for (var i = 0; i < corners.length; i++) '${corners.parts[i]} ${pointOfVertex(mesh, corners.vertices[i])}',
        };
      }

      expect(lines(shared), lines(alone));
      expect(sharpEdgesOf(shared).length, 24);
      expect(places(shared), places(alone));
      expect(cornersOf(shared).parts, [for (var i = 0; i < 16; i++) i ~/ 8]);

      // Each of the two finds the corner they share, alone or with the other.
      final bounds = boundsOf(shared)!;
      final camera = ModelCamera.fit(bounds, turn: ModelTurn.corner, width: 200, height: 200);
      final at = camera.toScreen((x: 4, y: 0, z: 4));
      for (final shown in [
        null,
        {'0.v0'},
        {'0.v1'},
      ]) {
        final hit = snapToCorner(shared, cornersOf(shared), camera, at.x, at.y, radius: 3, shown: shown);
        expect(hit?.point, (x: 4.0, y: 0.0, z: 4.0), reason: '$shown');
        expect(hit!.part, shown?.single == '0.v1' ? 1 : 0, reason: '$shown');
      }
    });

    test('and there are at most 1,000 parts', () {
      final all = {
        'Metadata/Slic3r_PE_model.config': prusaSettings(7, 'Rack', [
          for (var i = 0; i < 1000; i++) (i, i, '', 'ModelPart'),
        ]),
      };
      String built(int cubes) => modelXml(
        resources: objectXml(7, meshXml([for (var i = 0; i < cubes; i++) ...box(1, 1, 1, 2.0 * i)])),
        build: item(7),
      );
      expect(() => _read(built(90), more: all), refuses('has more than 1,000 parts'));
    });
  });

  group('Cura’s settings of a mesh', () {
    const cura = 'http://software.ultimaker.com/xml/cura/3mf/2015/10';
    String setting(String name, String value) =>
        '<metadatagroup><metadata name="cura:extruder_nr">0</metadata><metadata name="$name">$value</metadata>'
        '</metadatagroup>';
    ModelMesh read(String metadata, {String attributes = 'xmlns:cura="$cura"'}) => _read(
      _cube(
        attributes: attributes,
        resources: objectXml(2, '$metadata${meshXml(box(9, 9, 9))}'),
        build: item(2) + item(1),
      ),
    );

    test('say which aren’t parts', () {
      for (final (name, note) in [
        ('support_mesh', ModelNote.support),
        ('anti_overhang_mesh', ModelNote.support),
        ('infill_mesh', ModelNote.modifier),
        ('cutting_mesh', ModelNote.modifier),
      ]) {
        for (final value in ['True', 'true', '1', ' True\n', 'T<!-- -->rue']) {
          final mesh = read(setting('cura:$name', value));
          expect([...keysOf(mesh), ...mesh.notes], ['1', note], reason: '$name $value');
        }
        for (final value in ['False', '0', '', 'True story, and a long one']) {
          final mesh = read(setting('cura:$name', value));
          expect([...keysOf(mesh), ...mesh.notes], ['0', '1'], reason: '$name $value');
        }
      }
    });

    test('are Cura’s by their namespace', () {
      expect(keysOf(read(setting('c:support_mesh', 'True'), attributes: 'xmlns:c="$cura"')), ['1']);
      // Files from before the prefix was declared.
      expect(keysOf(read(setting('cura:support_mesh', 'True'), attributes: '')), ['1']);
      for (final name in ['support_mesh', 'v:support_mesh', 'cura:other', 'cura:']) {
        expect(keysOf(read(setting(name, 'True'), attributes: 'xmlns:v="urn:v"')), ['0', '1'], reason: name);
      }
      final elsewhere = _cube().replaceFirst('<resources>', '${setting('cura:support_mesh', 'True')}<resources>');
      expect(keysOf(_read(elsewhere)), ['0']);
    });
  });

  group('namespaces', () {
    /// The model with `c:` before each element of the format's own.
    String prefixed(String model) => model
        .replaceAllMapped(RegExp('<(/?)([a-z])'), (match) => '<${match[1]}c:${match[2]}')
        .replaceFirst('xmlns=', 'xmlns:c=');

    test('any prefix, and the older name', () {
      expect(_read(prefixed(_cube())).triangleCount, 12);
      expect(_read(_cube().replaceFirst('core/2015/02', 'core/2013/01')).triangleCount, 12);
    });

    test('another namespace’s elements don’t count, whatever they are called', () {
      const look = '<v:vertex x="99" y="99" z="99"/>';
      const face = '<v:triangle v1="0" v2="1" v3="99"/>';
      final model = _cube(attributes: 'xmlns:v="urn:vendor"')
          .replaceFirst('</vertices>', '$look</vertices>')
          .replaceFirst('</triangles>', '$face</triangles>')
          .replaceFirst('</resources>', '<v:object id="1"><mesh/></v:object><v:object id="x"/></resources>')
          .replaceFirst('</build>', '<v:item objectid="77"/></build>');
      final mesh = _read(model);
      expect([mesh.triangleCount, ...sizeOf(mesh)], [12, 1, 1, 1]);
      // Nor what is inside them, though its own name is the format's.
      final inside = _cube().replaceFirst(
        '</build>',
        '<x xmlns="urn:v"><item xmlns="$coreNamespace" objectid="77"/></x></build>',
      );
      expect(_read(inside).parts, hasLength(1));
      // A prefix nobody declared is nobody's.
      expect(_read(_cube().replaceFirst('</build>', '<q:item objectid="77"/></build>')).parts, hasLength(1));
    });

    test('an element counts only in its place', () {
      final stray = '<item objectid="77"/>${objectXml(1, '')}<vertex x="a"/>';
      expect(_read(_cube().replaceFirst('<resources>', '$stray<resources>')).parts, hasLength(1));
      expect(_read(_cube().replaceFirst('</mesh>', '<triangle v1="9999" v2="0" v3="1"/></mesh>')).triangleCount, 12);
    });

    test('another namespace’s attributes don’t count, before or after the format’s own', () {
      for (final (from, to) in [
        ('x="0.0"', 'v:x="50" x="0.0" v:x2="1"'),
        ('x="0.0"', 'x="0.0" v:x="50"'),
        ('v1="0"', 'v1="0" v:v1="99"'),
        ('objectid="1"', 'objectid="1" v:objectid="77" v:transform="0" v:path="/no.model"'),
      ]) {
        final model = _cube(attributes: 'xmlns:v="urn:vendor" v:unit="inch" unit="millimeter"');
        expect(model, contains(from));
        final mesh = _read(model.replaceAll(from, to));
        expect([mesh.unit, ...sizeOf(mesh)], [ModelFileUnit.mm, 1, 1, 1], reason: to);
      }
      // One the format needs isn't taken from another vendor.
      expect(
        () => _read(_cube(attributes: 'xmlns:v="urn:vendor"').replaceFirst(' x="0.0"', ' v:x="0.0"')),
        refuses('has a number that can’t be read'),
      );
    });

    test('a path is production’s, not the format’s own and not another’s', () {
      final other = {'3D/other.model': modelXml(resources: objectXml(1, meshXml(box(5, 5, 5))))};
      String model(String path) =>
          _cube(attributes: 'xmlns:v="urn:vendor"').replaceFirst('<item objectid="1"', '<item objectid="1" $path');
      const place = '="/3D/other.model"';
      expect(sizeOf(_read(model('p:path$place'), more: other)), [5, 5, 5]);
      expect(sizeOf(_read(model('xmlns:x="$productionNamespace" x:path$place'), more: other)), [5, 5, 5]);
      expect(sizeOf(_read(model('path$place'), more: other)), [1, 1, 1]);
      expect(sizeOf(_read(model('v:path$place'), more: other)), [1, 1, 1]);
      expect(sizeOf(_read(model('xmlns:p="urn:x" p:path$place'), more: other)), [1, 1, 1]);
      // The declaration ends with its element.
      final ended = _cube(
        resources: '<x xmlns:p="urn:x"/>',
        build: item(1, path: '/3D/other.model'),
      );
      expect(sizeOf(_read(ended, more: other)), [5, 5, 5]);
      expect(
        () => _read(model('xmlns:x="$productionNamespace" x:path$place p:path="/3D/3dmodel.model"'), more: other),
        refuses('has XML that can’t be read'),
      );
    });

    test('extensions a file needs: the known ones, and no other', () {
      const triangleSets = 'http://schemas.microsoft.com/3dmanufacturing/trianglesets/2021/07';
      ModelMesh needs(String prefixes, [String declared = '']) =>
          _read(_cube(attributes: 'requiredextensions="$prefixes" xmlns:t="$triangleSets" $declared'));
      expect(needs('p m t').triangleCount, 12);
      expect(needs(' p\n\tm ').triangleCount, 12);
      expect(needs('').triangleCount, 12);
      const lattice = 'http://schemas.microsoft.com/3dmanufacturing/beamlattice/2017/02';
      expect(() => needs('p b', 'xmlns:b="$lattice"'), refuses('uses the 3MF extension “beamlattice”'));
      expect(() => needs('v', 'xmlns:v="urn:vendor"'), refuses('uses the 3MF extension “urn:vendor”'));
      expect(() => needs('q'), refuses('uses the 3MF extension “q”'));
      // The prefix is only a name for the namespace.
      expect(() => needs('m', 'xmlns:z=""').triangleCount, returnsNormally);
      expect(
        () => _read(_cube(attributes: 'requiredextensions="p"').replaceFirst(productionNamespace, lattice)),
        refuses('“beamlattice”'),
      );
      const secure = 'http://schemas.microsoft.com/3dmanufacturing/securecontent/2019/04';
      expect(() => needs('s', 'xmlns:s="$secure"'), refuses('is encrypted'));
      // One that is only used can be passed over.
      expect(_read(_cube(attributes: 'xmlns:b="$lattice"')).triangleCount, 12);
      // Another part needs what it says as well.
      expect(
        () => _read(
          _cube(build: item(1, path: '/a.model')),
          more: {'a.model': _cube(attributes: 'requiredextensions="b" xmlns:b="$lattice"')},
        ),
        refuses('“beamlattice”'),
      );
    });
  });

  group('objects in other parts', () {
    test('are found by part and id, from any part', () {
      final mesh = _read(
        modelXml(
          resources:
              objectXml(1, meshXml(box(1, 1, 1))) +
              objectXml(2, components([component(1), component(1, path: '/3D/Objects/a.model')])),
          build: item(2) + item(3, path: '/3D/Objects/a.model'),
        ),
        more: {
          '3D/Objects/a.model': modelXml(
            // Without a path an id is of the part it is written in.
            resources: objectXml(1, meshXml(box(2, 2, 2))) + objectXml(3, components([component(1)])),
          ),
        },
      );
      expect(keysOf(mesh), ['0.0', '0.1', '1.0']);
      expect(
        [
          for (final key in keysOf(mesh)) boundsOf(mesh, shown: {key})!.width,
        ],
        [1, 2, 2],
      );
    });

    test('another unit than the start part’s is refused', () {
      final other = objectXml(1, meshXml(box(1, 1, 1)));
      expect(
        () => _read(
          _cube(build: item(1, path: '/a.model')),
          more: {'a.model': modelXml(resources: other, attributes: 'unit="inch"')},
        ),
        refuses('has parts in different units'),
      );
      // The millimeter without being said is the same.
      final mesh = _read(
        _cube(build: item(1, path: '/a.model')),
        more: {'a.model': modelXml(resources: other, attributes: '')},
      );
      expect(mesh.triangleCount, 12);
    });

    test('a part that isn’t used isn’t read', () {
      expect(_read(_cube(), more: {'3D/broken.model': '<model'}).triangleCount, 12);
      expect(
        () => _read(
          _cube(build: item(1, path: '/3D/broken.model')),
          more: {'3D/broken.model': '<model'},
        ),
        refuses('has XML that can’t be read'),
      );
    });

    test('cycles, in one part and through two', () {
      expect(
        () => _read(_cube(resources: objectXml(2, components([component(2)])), build: item(2))),
        refuses('has an object that is a part of itself'),
      );
      expect(
        () => _read(
          _cube(
            resources: objectXml(2, components([component(1), component(3, path: '/a.model')])),
            build: item(2),
          ),
          more: {
            'a.model': modelXml(resources: objectXml(3, components([component(2, path: '/3D/3dmodel.model')]))),
          },
        ),
        refuses('has an object that is a part of itself'),
      );
      // The same id in another part is another object, and one object twice in a
      // row is no cycle.
      final mesh = _read(
        _cube(
          resources: objectXml(2, components([component(2, path: '/a.model'), component(1), component(1)])),
          build: item(2),
        ),
        more: {'a.model': modelXml(resources: objectXml(2, meshXml(box(1, 1, 1))))},
      );
      expect(mesh.parts, hasLength(3));
    });
  });

  group('refusals', () {
    test('what a model must have and must not', () {
      for (final (model, reason) in [
        (_cube(build: ''), 'has nothing in its list of what to build'),
        (_cube(build: item(5)), 'has no object 5, which it refers to'),
        (_cube(build: '<item/>'), 'has an object id that can’t be read'),
        for (final id in ['0', '-1', 'a', '1.0', '', '99999999999'])
          (_cube(build: '<item objectid="$id"/>'), 'has an object id that can’t be read'),
        (_cube(resources: objectXml(1, '')), 'has two objects with the id 1'),
        (_cube(resources: '<object/>'), 'has an object id that can’t be read'),
        (_cube().replaceFirst('</mesh>', '</mesh>${_mesh()}'), 'has an object with two shapes'),
        (_cube().replaceFirst('</mesh>', '</mesh>${components([])}'), 'has an object with two shapes'),
        (
          modelXml(
            resources: objectXml(1, _mesh(vertices: '')),
            build: item(1),
          ),
          'has a triangle with a corner that doesn’t exist',
        ),
        ('<html/>', 'has a part that isn’t a 3MF model'),
        ('<model/>', 'has a part that isn’t a 3MF model'),
        ('', 'has a part that isn’t a 3MF model'),
        (_cube().replaceFirst('</build>', ''), 'has XML that can’t be read'),
        ('${_cube()}<model/>', 'has XML that can’t be read'),
        ('<!DOCTYPE model>${_cube()}', 'has a document type declaration'),
        (_cube().replaceFirst('<resources>', '<resources>${'<a>' * 63}${'</a>' * 63}'), 'is nested too deeply'),
      ]) {
        expect(() => _read(model), refuses(reason), reason: reason);
      }
    });

    test('corners that don’t exist, and numbers that aren’t any', () {
      String triangle(String v3) => '<triangle v1="0" v2="1" v3="$v3"/>';
      expect(_readMesh(_mesh(triangles: triangle('2'))).triangleCount, 1);
      expect(() => _readMesh(_mesh(triangles: triangle('3'))), refuses('has a triangle with a corner that doesn’t'));
      for (final text in ['-1', '1.5', 'x', '', '4294967298']) {
        expect(() => _readMesh(_mesh(triangles: triangle(text))), refuses('has a number that can’t be read'));
      }
      expect(() => _readMesh(_mesh(triangles: '<triangle v1="0" v2="1"/>')), refuses('has a number that can’t be'));
      for (final text in ['NaN', 'INF', '0x1', '', '1 2']) {
        expect(
          () => _readMesh(_mesh(vertices: '<vertex x="$text" y="0" z="0"/>')),
          refuses('has a number that can’t be read'),
        );
      }
    });

    test('elements 64 deep are read, and 65 are refused', () {
      // Under the model and its resources.
      String deep(int inside) =>
          _cube().replaceFirst('<resources>', '<resources>${'<a>' * inside}${'</a>' * inside}');
      expect(_read(deep(62)).triangleCount, 12);
      expect(() => _read(deep(63)), refuses('is nested too deeply'));
    });

    test('an element with a million attributes is refused at the 65th', () {
      String vertex(int count) =>
          _mesh().replaceFirst('<vertex ', '<vertex ${[for (var i = 3; i < count; i++) 'a$i=""'].join(' ')} ');
      expect(_readMesh(vertex(64)).triangleCount, 1);
      expect(() => _readMesh(vertex(65)), refuses('too many attributes'));
      expect(() => _readMesh(vertex(1000000)), refuses('too many attributes'));
    });
  });

  group('caps', () {
    test('triangles and corners are counted while they are read, unused ones too', () {
      final meter = ModelReadMeter();
      final many = '<triangle v1="0" v2="1" v3="2"/>' * 20000;
      expect(
        () => readThreeMf(oneMesh(_mesh(triangles: many)), smallLimits(triangles: 100), meter: meter),
        refuses('has more than 100 triangles. A model holds 100'),
      );
      expect(meter.steps, lessThan(150));
      expect(meter.taken, lessThan(5000));
      expect(
        () => _readMesh(_mesh(vertices: '<vertex x="0" y="0" z="0"/>' * 200), smallLimits(vertices: 100)),
        refuses('has more than 100 corners. A model holds 100'),
      );
      // Two cubes, of which one is used, and one in another part.
      final unused = _cube(resources: objectXml(2, meshXml(box(1, 1, 1))));
      expect(_read(unused, limits: smallLimits(triangles: 24, vertices: 16)).triangleCount, 12);
      expect(() => _read(unused, limits: smallLimits(triangles: 23)), refuses('more than 23 triangles'));
      expect(() => _read(unused, limits: smallLimits(vertices: 15)), refuses('more than 15 corners'));
      expect(
        () => _read(
          _cube(build: item(1, path: '/a.model')),
          more: {'a.model': _cube()},
          limits: smallLimits(triangles: 23),
        ),
        refuses('more than 23 triangles'),
      );
    });

    test('repeated components are added up before anything is copied', () {
      // Ten in ten in ten…: ten thousand cubes from a file of a few thousand bytes.
      String tree(int levels, int each) => modelXml(
        resources: [
          objectXml(1, meshXml(box(1, 1, 1))),
          for (var level = 2; level <= levels + 1; level++)
            objectXml(level, components(List.filled(each, component(level - 1)))),
        ].join(),
        build: item(levels + 1),
      );
      expect(_read(tree(2, 10)).triangleCount, 1200);
      expect(_read(tree(2, 10), limits: smallLimits(triangles: 1200, vertices: 800)).triangleCount, 1200);
      final before = ModelReadMeter(), meter = ModelReadMeter();
      expect(_read(_cube(), meter: before).triangleCount, 12);
      for (final (limits, reason) in [
        (smallLimits(triangles: 1199), 'has more than 1,199 triangles'),
        (smallLimits(vertices: 799), 'has more than 799 corners'),
      ]) {
        expect(() => _read(tree(2, 10), limits: limits, meter: meter..taken = 0), refuses(reason));
        expect(meter.taken, lessThanOrEqualTo(before.taken));
      }
      // 1,000 parts are reached before 2,000,000 triangles, and are a cap too.
      expect(_read(tree(3, 10)).parts, hasLength(ModelLimits.parts));
      expect(() => _read(tree(4, 10), meter: meter..steps = 0), refuses('has more than 1,000 parts'));
      expect(meter.steps, lessThan(2000));
    });

    test('a tree that multiplies to billions without a triangle in it ends', () {
      final model = modelXml(
        resources: [
          objectXml(1, ''),
          for (var level = 2; level <= 11; level++) objectXml(level, components(List.filled(10, component(level - 1)))),
        ].join(),
        build: item(11),
      );
      final meter = ModelReadMeter();
      expect(() => _read(model, meter: meter), refuses('has more than 20,000 components'));
      expect(meter.steps, lessThan(21000));
      expect(meter.taken, 0);
    });

    test('components are 16 deep', () {
      String chain(int depth) => _cube(
        resources: [
          for (var i = 2; i <= depth + 1; i++) objectXml(i, components([component(i - 1)])),
        ].join(),
        build: item(depth + 1),
      );
      expect(_read(chain(ModelLimits.componentDepth)).parts.single.key, '0${'.0' * 16}');
      expect(() => _read(chain(ModelLimits.componentDepth + 1)), refuses('nested too deeply'));
    });

    test('objects, build items and components listed', () {
      String objects(int count) => _cube(resources: [for (var i = 2; i <= count; i++) '<object id="$i"/>'].join());
      expect(_read(objects(ModelLimits.objects)).parts, hasLength(1));
      expect(() => _read(objects(ModelLimits.objects + 1)), refuses('has more than 4,096 objects'));
      String items(int count) => _cube(resources: '<object id="2"/>', build: item(2) * (count - 1) + item(1));
      expect(_read(items(ModelLimits.buildItems)).parts, hasLength(1));
      expect(() => _read(items(ModelLimits.buildItems + 1)), refuses('has more than 4,096 items to build'));
      String listed(int count) => _cube(resources: objectXml(2, components(List.filled(count, component(1)))));
      expect(_read(listed(ModelLimits.componentVisits)).parts, hasLength(1));
      expect(() => _read(listed(ModelLimits.componentVisits + 1)), refuses('has more than 20,000 components'));
    });

    test('parts shown', () {
      String shown(int count) => _cube(build: item(1) * count);
      expect(_read(shown(ModelLimits.parts)).parts, hasLength(1000));
      expect(() => _read(shown(ModelLimits.parts + 1)), refuses('has more than 1,000 parts. A model holds 1,000'));
    });

    test('scopes in scopes take no copies', () {
      // Each level declares 60 prefixes; if each took those around it along, the
      // many small elements inside would copy thousands each.
      final deep = [
        for (var level = 0; level < 60; level++)
          '<x ${[for (var i = 0; i < 60; i++) 'xmlns:n${level}_$i="u"'].join(' ')}>',
      ].join();
      final model = _cube().replaceFirst(
        '</resources>',
        '$deep${'<y xmlns:q="u"/>' * 20000}${'</x>' * 60}</resources>',
      );
      final meter = ModelReadMeter();
      expect(_read(model, meter: meter).triangleCount, 12);
      expect(meter.steps, lessThan(21000));
    });
  });
}
