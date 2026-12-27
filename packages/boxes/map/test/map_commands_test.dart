// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_core/noted_core.dart' show newId;

import 'map_data_support.dart';

void main() {
  List<String> ids(MapData data) => [for (final layer in data.layers) layer.id];

  /// Three layers and two pins.
  MapData some() => mapOf(layers: [layer('a'), layer('b'), kmlLayer('c')], pins: [pin('p'), pin('q', 3, 4)]);

  group('adding layers', () {
    test('several at once is one change, on top and in order', () {
      final data = some();
      final change = changed(data, edit(data).addLayers([newLayer('One'), newLayer('Two', hash: 'h2')]));
      expect(ids(change.data), ['a', 'b', 'c', 'new1', 'new2']);
      expect(change.created, ['new1', 'new2']);
      expect(
        jsonEncode(change.data['new1']!.json),
        '{"id":"new1","name":"One","format":"shapefile",'
        '"files":{"shp":{"name":"Source.shp","size":100,"hash":"new","file":"new.shp"}},'
        '"crs":{"from":"prj","name":"NAD83 / Test"},'
        '"summary":{"features":1,"points":1,"lines":0,"polygons":0,"empty":0,"bounds":[1,2,1,2],'
        '"fields":[],"notes":[]}}',
      );
      expect(edit(data).addLayers(const []), isA<MapUnchanged>());
    });

    test('of every format and system', () {
      final summary = MapSummary();
      final data = after(
        codec.create(),
        (c) => c.addLayers([
          NewMapLayer(
            name: 'k',
            format: MapLayerFormat.kml,
            files: {'kml': fileRef('k', 'kml')},
            system: const MapLayerSystem.file(),
            summary: summary,
          ),
          NewMapLayer(
            name: 'z',
            format: MapLayerFormat.shapefile,
            files: {'zip': fileRef('z', 'zip')},
            member: 'dir/z',
            system: const MapLayerSystem.user('EPSG:2272', 'Picked'),
            summary: summary,
          ),
        ]),
      );
      expect(data.layers.first.json['crs'], {'from': 'file', 'name': 'WGS84'});
      expect(data.layers.last.json['crs'], {'from': 'user', 'id': 'EPSG:2272', 'name': 'Picked'});
      expect(data.layers.last.member, 'dir/z');
      expectRefused(
        data,
        MapRefusalReason.invalidSystem,
        (c) => c.addLayers([
          NewMapLayer(
            name: 'z',
            format: MapLayerFormat.shapefile,
            files: {'shp': fileRef('z')},
            system: const MapLayerSystem.user('2272', 'Picked'),
            summary: summary,
          ),
        ]),
      );
    });

    test('refuses what isn\'t the files of one layer', () {
      final shp = {'shp': fileRef('s')}, zip = {'zip': fileRef('z', 'zip')}, kml = {'kml': fileRef('k', 'kml')};
      Object? deep = 1;
      for (var i = 0; i < 200; i++) {
        deep = [deep];
      }
      const prj = MapLayerSystem.prj('x'), file = MapLayerSystem.file();
      for (final (name, format, files, member, system) in [
        ('a zip with a loose .prj', MapLayerFormat.shapefile, {...zip, 'prj': fileRef('p', 'prj')}, 'a', prj),
        ('a zip without a member', MapLayerFormat.shapefile, zip, null, prj),
        ('a zip with an empty member', MapLayerFormat.shapefile, zip, '', prj),
        ('no files', MapLayerFormat.shapefile, <String, Map<String, Object?>>{}, null, prj),
        ('no .shp', MapLayerFormat.shapefile, {'dbf': fileRef('d', 'dbf')}, null, prj),
        ('a KML as a KMZ', MapLayerFormat.kmz, kml, null, file),
        ('a KML with a .shp', MapLayerFormat.kml, {...kml, ...shp}, null, file),
        ('a KML in a system of its own', MapLayerFormat.kml, kml, null, const MapLayerSystem.user('EPSG:4326', 'x')),
        ('a shapefile without a system', MapLayerFormat.shapefile, shp, null, file),
        ('a file without a hash', MapLayerFormat.kml, {'kml': <String, Object?>{'file': 'a.kml'}}, null, file),
        ('a file kept nowhere', MapLayerFormat.kml, {'kml': <String, Object?>{'hash': 'a'}}, null, file),
        ('no JSON', MapLayerFormat.shapefile, {'shp': {...fileRef('s'), 'at': DateTime(2000)}}, null, prj),
        ('nested too deep', MapLayerFormat.shapefile, {'shp': {...fileRef('s'), 'at': deep}}, null, prj),
      ]) {
        final layer = NewMapLayer(
          name: name,
          format: format,
          files: files,
          member: member,
          system: system,
          summary: MapSummary(),
        );
        final refused = expectRefused(
          some(),
          MapRefusalReason.invalidFiles,
          (c) => c.addLayers([newLayer('Good'), layer]),
        );
        expect(refused.message, 'Those files don\'t make a layer.');
      }
      expectRefused(
        some(),
        MapRefusalReason.unwritable,
        (c) => c.addLayers([
          NewMapLayer(
            name: 'x',
            format: MapLayerFormat.shapefile,
            files: {
              'shp': {...fileRef('s'), 'size': double.nan},
            },
            system: prj,
            summary: MapSummary(),
          ),
        ]),
      );
    });

    test('puts a name from a file on one line and cuts it', () {
      final data = after(
        codec.create(),
        (c) => c.addLayers([
          newLayer('A\nB'),
          newLayer(' \u0000'),
          newLayer('x' * 500),
          newLayer('${'x' * 199}\u{1f600}'),
        ]),
      );
      expect(data.layers.map((layer) => layer.name), ['A B', 'Layer', 'x' * 200, 'x' * 199]);
    });

    test('lists 64 fields of 60 characters, and counts them all', () {
      final data = after(
        codec.create(),
        (c) => c.addLayers([
          newLayer(
            'a',
            summary: MapSummary(
              fields: [for (var i = 0; i < 255; i++) (name: '$i'.padRight(80, 'x'), type: MapFieldType.number)],
              notes: [MapNote.zValues.name],
            ),
          ),
        ]),
      );
      final summary = reread(data).layers.single.summary;
      expect((summary.fields.length, summary.fieldCount), (64, 255));
      expect(summary.fields.first, (name: '0'.padRight(60, 'x'), type: MapFieldType.number));
      expect(summary.notes, ['zValues']);
    });

    test('makes ids of 16 hex digits that no entry has', () {
      final change = MapCommands(some()).addLayers([newLayer('x')]) as MapChanged;
      expect(change.created.single, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(newId(), matches(RegExp(r'^[0-9a-f]{16}$')));

      final taken = mapOf(
        layers: [
          {'id': 'one'},
        ],
        pins: [pin('two')],
      );
      final give = ['one', 'two', 'three', 'three', 'four'].iterator;
      String next() => (give..moveNext()).current;
      expect((MapCommands(taken, newId: next).addLayers([newLayer('x'), newLayer('y')]) as MapChanged).created, [
        'three',
        'four',
      ]);
    });
  });

  test('a layer is removed with nothing else', () {
    final data = after(some(), (c) => c.removeLayer('b'));
    expect(ids(data), ['a', 'c']);
    expectRefused(data, MapRefusalReason.notFound, (c) => c.removeLayer('b'));
    expectRefused(data, MapRefusalReason.notFound, (c) => c.removeLayer('p'));
    expect(after(mapOf(layers: [layer('a')]), (c) => c.removeLayer('a')).json.containsKey('layers'), isFalse);
  });

  group('moving a layer', () {
    test('up, down and to a position', () {
      final data = some();
      expect(ids(after(data, (c) => c.moveLayerUp('a'))), ['b', 'a', 'c']);
      expect(ids(after(data, (c) => c.moveLayerDown('c'))), ['a', 'c', 'b']);
      expect(ids(after(data, (c) => c.moveLayer('a', 2))), ['b', 'c', 'a']);
      expect(ids(after(data, (c) => c.moveLayer('c', 0))), ['c', 'a', 'b']);
      expect(ids(after(data, (c) => c.moveLayer('a', 99))), ['b', 'c', 'a']);
      expect(ids(after(data, (c) => c.moveLayer('c', -5))), ['c', 'a', 'b']);
      expect(edit(data).moveLayerUp('c'), isA<MapUnchanged>());
      expect(edit(data).moveLayerDown('a'), isA<MapUnchanged>());
      expect(edit(data).moveLayer('b', 1), isA<MapUnchanged>());
      expectRefused(data, MapRefusalReason.notFound, (c) => c.moveLayerUp('p'));
    });

    test('counts usable layers only', () {
      final data = mapOf(layers: [5, layer('a'), 6, 7, layer('b'), 8]);
      final moved = after(data, (c) => c.moveLayerUp('a'));
      expect(ids(moved), ['b', 'a']);
      expect(
        [for (final item in moved.itemsOf(MapList.layers)) item is MapLayer ? item.id : item.json],
        [5, 6, 7, 'b', 'a', 8],
      );
    });

    test('never past an entry that repeats its id', () {
      final data = mapOf(
        layers: [
          layer('a'),
          layer('a', name: 'Other'),
          layer('b'),
        ],
      );
      expectRefused(data, MapRefusalReason.repeatedId, (c) => c.moveLayerUp('a'));
      expect(ids(after(data, (c) => c.moveLayerDown('b'))), ['b', 'a']);
      expectRefused(data, MapRefusalReason.repeatedId, (c) => c.removeLayer('a'));
      final repaired = after(data, (c) => c.deleteEntry((list: MapList.layers, index: 1)));
      expect(ids(after(repaired, (c) => c.moveLayerUp('a'))), ['b', 'a']);
    });
  });

  test('a layer is renamed, on one line of 1 to 200 characters', () {
    final data = some();
    expect(after(data, (c) => c.renameLayer('a', '  Lots ')).layers.first.name, 'Lots');
    expect(after(data, (c) => c.renameLayer('a', 'x' * 200)).layers.first.name, hasLength(200));
    expect(edit(data).renameLayer('a', 'Layer a'), isA<MapUnchanged>());
    for (final name in ['', ' ', 'a\nb', 'a\u2028b', 'x' * 201]) {
      expectRefused(data, MapRefusalReason.invalidName, (c) => c.renameLayer('a', name));
    }
  });

  test('a layer is hidden and shown, and shown isn\'t written', () {
    final data = some();
    final hidden = after(data, (c) => c.showLayer('a', visible: false));
    expect((hidden.layers.first.isVisible, hidden['a']!.json['visible']), (false, false));
    expect(encoded(after(hidden, (c) => c.showLayer('a', visible: true))), encoded(data));
    expect(edit(data).showLayer('a', visible: true), isA<MapUnchanged>());
  });

  test('a layer gets a color, or the file\'s own', () {
    final data = some();
    final colored = after(data, (c) => c.setLayerColor('a', 0x0a0b0c));
    expect((colored.layers.first.color, colored['a']!.json['color']), (0x0a0b0c, '#0A0B0C'));
    expect(edit(colored).setLayerColor('a', 0x0a0b0c), isA<MapUnchanged>());
    expect(encoded(after(colored, (c) => c.setLayerColor('a', null))), encoded(data));
    for (final color in [-1, 0x1000000]) {
      expectRefused(data, MapRefusalReason.invalidColor, (c) => c.setLayerColor('a', color));
    }
  });

  test('a layer gets a width of 0.5 to 12, or the file\'s own', () {
    final data = some();
    for (final width in [0.5, 2.0, 12.0]) {
      expect(after(data, (c) => c.setLayerWidth('a', width)).layers.first.width, width);
    }
    final wide = after(data, (c) => c.setLayerWidth('a', 2));
    expect(jsonEncode(wide['a']!.json['width']), '2');
    expect(encoded(after(wide, (c) => c.setLayerWidth('a', null))), encoded(data));
    for (final width in [0.49, 12.01, -1.0, double.nan, double.infinity]) {
      expectRefused(data, MapRefusalReason.invalidWidth, (c) => c.setLayerWidth('a', width));
    }
  });

  test('a layer is labeled by a field, exactly as the file names it', () {
    final data = some();
    final labeled = after(data, (c) => c.setLayerLabel('a', ' OWNER '));
    expect(labeled.layers.first.label, ' OWNER ');
    expect(encoded(after(labeled, (c) => c.setLayerLabel('a', null))), encoded(data));
    expect(edit(data).setLayerLabel('a', null), isA<MapUnchanged>());
    for (final field in ['', 'x' * 201]) {
      expectRefused(data, MapRefusalReason.invalidField, (c) => c.setLayerLabel('a', field));
    }
  });

  test('only a system the user chose changes, with the bounds read with it', () {
    final data = mapOf(
      layers: [
        layer('a'),
        layer('u', more: {'crs': userSystem('EPSG:2272')}),
        kmlLayer('k'),
      ],
    );
    final bounds = MapBounds.tryOf(1, 2, 3, 4);
    final moved = after(data, (c) => c.changeLayerSystem('u', 'EPSG:32618', name: 'UTM', bounds: bounds));
    final layerU = moved.layers[1];
    expect((layerU.system.id, layerU.system.name, layerU.summary.bounds), ('EPSG:32618', 'UTM', bounds));
    expect(layerU.summary.features, 3);
    for (final id in ['a', 'k']) {
      expectRefused(
        data,
        MapRefusalReason.systemFromFile,
        (c) => c.changeLayerSystem(id, 'EPSG:32618', name: 'UTM', bounds: bounds),
      );
    }
    for (final system in ['', '32618', 'EPSG:', 'EPSG:0', 'EPSG:1\n', 'epsg:4326']) {
      expectRefused(
        data,
        MapRefusalReason.invalidSystem,
        (c) => c.changeLayerSystem('u', system, name: 'UTM', bounds: bounds),
      );
    }
  });

  group('storing files another way', () {
    MapData zips() => mapOf(
      layers: [
        layer(
          'a',
          more: {
            'files': {'zip': fileRef('z', 'zip')},
            'member': 'a',
          },
        ),
        layer(
          'b',
          more: {
            'files': {'zip': fileRef('z', 'zip')},
            'member': 'b',
          },
        ),
        layer('c'),
        {
          'files': {'zip': fileRef('z', 'zip')},
        },
      ],
    );

    test('changes every layer with the file, or one', () {
      final data = zips();
      final embedded = after(data, (c) => c.storeFiles({'z': (file: null, data: 'QUJD')}));
      for (final layer in embedded.layers.take(2)) {
        expect(layer.files['zip'], {'name': 'Source.zip', 'size': 100, 'hash': 'z', 'data': 'QUJD'});
      }
      expect(embedded.itemsOf(MapList.layers)[2], same(data.itemsOf(MapList.layers)[2]));
      expect(embedded.itemsOf(MapList.layers)[3].json, data.itemsOf(MapList.layers)[3].json);
      expect(encoded(after(embedded, (c) => c.storeFiles({'z': (file: 'z.zip', data: null)}))), encoded(data));

      final one = after(data, (c) => c.storeFiles({'z': (file: null, data: 'QUJD')}, id: 'b'));
      expect(one.layers.first.files['zip'], containsPair('file', 'z.zip'));
      expect(one.layers[1].files['zip'], containsPair('data', 'QUJD'));
    });

    test('of no layer changes nothing', () {
      expect(edit(zips()).storeFiles({'other': (file: 'x', data: null)}), isA<MapUnchanged>());
      expect(edit(codec.create()).storeFiles({'z': (file: 'x', data: null)}), isA<MapUnchanged>());
      expectRefused(zips(), MapRefusalReason.notFound, (c) => c.storeFiles(const {}, id: 'gone'));
    });

    test('nowhere is refused', () {
      for (final place in <MapFilePlace>[(file: null, data: null), (file: '', data: null)]) {
        expectRefused(zips(), MapRefusalReason.invalidFiles, (c) => c.storeFiles({'z': place}));
      }
    });
  });

  group('a pin', () {
    test('is added with a name and a page, or without', () {
      final data = codec.create();
      final change = changed(data, edit(data).addPin(-7.12345678949, 40, name: ' Gate ', href: pageLink));
      expect(change.created, ['new1']);
      expect(
        jsonEncode(change.data.pins.single.json),
        '{"id":"new1","lon":-7.123456789,"lat":40,"name":"Gate","href":"$pageLink"}',
      );
      expect(jsonEncode(after(data, (c) => c.addPin(180, -90)).pins.single.json), '{"id":"new1","lon":180,"lat":-90}');
    });

    test('is on the earth', () {
      for (final (lon, lat) in [(180.1, 0.0), (0.0, -90.1), (double.nan, 0.0), (0.0, double.infinity)]) {
        expectRefused(some(), MapRefusalReason.outOfBounds, (c) => c.addPin(lon, lat));
        expectRefused(some(), MapRefusalReason.outOfBounds, (c) => c.movePin('p', lon, lat));
      }
    });

    test('is moved, renamed, linked and deleted', () {
      final data = some();
      expect(
        encoded(after(data, (c) => c.movePin('p', 5.5, 6))),
        contains('{"id":"p","lon":5.5,"lat":6,"name":"Gate"}'),
      );
      expect(edit(data).movePin('p', 1, 2), isA<MapUnchanged>());
      expect(after(data, (c) => c.renamePin('p', '')).pins.first.json.containsKey('name'), isFalse);
      expect(edit(data).renamePin('p', 'Gate '), isA<MapUnchanged>());
      expectRefused(data, MapRefusalReason.invalidName, (c) => c.renamePin('p', 'a\tb'));
      expectRefused(data, MapRefusalReason.invalidName, (c) => c.addPin(1, 2, name: 'x' * 201));

      final linked = after(data, (c) => c.linkPin('p', ' $pageLink '));
      expect(linked.pins.first.href, pageLink);
      expect(encoded(after(linked, (c) => c.linkPin('p', null))), encoded(data));
      expect([for (final pin in after(data, (c) => c.deletePin('p')).pins) pin.id], ['q']);
      expectRefused(data, MapRefusalReason.notFound, (c) => c.deletePin('a'));
    });

    test('links to a page only', () {
      for (final href in [
        '', 'https://example.com', 'noted:box/0123456789abcdef', 'noted:page/0123', '$pageLink/x', //
        'noted:page/0123456789ABCDEF',
      ]) {
        expectRefused(some(), MapRefusalReason.invalidLink, (c) => c.linkPin('p', href));
        expectRefused(some(), MapRefusalReason.invalidLink, (c) => c.addPin(1, 1, href: href));
      }
    });
  });

  test('the title, and an empty one isn\'t written', () {
    final data = some();
    final titled = after(data, (c) => c.setTitle(' Site '));
    expect(titled.title, 'Site');
    expect(encoded(after(titled, (c) => c.setTitle(''))), encoded(data));
    expect(edit(data).setTitle(''), isA<MapUnchanged>());
    expect(edit(decoded({'title': ''})).setTitle(''), isA<MapUnchanged>());
    expectRefused(data, MapRefusalReason.invalidName, (c) => c.setTitle('x' * 201));
  });

  test('units', () {
    expect(after(some(), (c) => c.setUnits(MapUnits.imperial)).units, MapUnits.imperial);
    expect(edit(some()).setUnits(MapUnits.metric), isA<MapUnchanged>());
    expect(edit(decoded(<String, Object?>{})).setUnits(MapUnits.metric), isA<MapUnchanged>());
  });

  test('the page\'s view is set and cleared', () {
    final data = some();
    final view = MapBounds.tryOf(-7.00000000049, 1, 2, 3)!;
    final shown = after(data, (c) => c.setView(view));
    expect(shown.json['view'], {
      'bounds': [-7, 1, 2, 3],
    });
    expect(shown.view, MapBounds.tryOf(-7, 1, 2, 3));
    expect(encoded(after(shown, (c) => c.clearView())), encoded(data));
    expect(edit(data).clearView(), isA<MapUnchanged>());
    for (final (w, s, e, n) in [(1.0, 1.0, 1.0, 2.0), (1.0, 1.0, 2.0, 1.0), (1.0, 1.0, 1.0 + 1e-11, 2.0)]) {
      expectRefused(data, MapRefusalReason.emptyView, (c) => c.setView(MapBounds.tryOf(w, s, e, n)!));
    }
  });

  test('imagery is switched on and off, and other imagery only off', () {
    final data = some();
    final on = after(data, (c) => c.setImagery(on: true));
    expect(on.json['imagery'], {'on': true, 'source': 'usgs-imagery'});
    expect(on.isImageryOn, isTrue);
    expect(after(on, (c) => c.setImagery(on: false)).isImageryOn, isFalse);
    expect(edit(data).setImagery(on: false), isA<MapUnchanged>());

    MapData other({required bool on}) => decoded({
      'imagery': {'on': on, 'source': 'elsewhere'},
    });
    expectRefused(other(on: false), MapRefusalReason.unknownImagery, (c) => c.setImagery(on: true));
    expect(after(other(on: true), (c) => c.setImagery(on: false)).json['imagery'], {
      'on': false,
      'source': 'elsewhere',
    });
  });

  test('an undo of another map changes nothing', () {
    final data = some(), change = edit(data).setTitle('x') as MapChanged;
    final other = after(data, (c) => c.setTitle('y'));
    final (held, inverse) = change.undo!.applyTo(other);
    expect(held, same(other));
    expect(inverse.applyTo(other).$1, same(other));
  });

  test('a removed layer leaves the entries that need repair', () {
    final data = mapOf(layers: [5, layer('a'), 6]);
    expect(after(data, (c) => c.removeLayer('a')).json['layers'], [5, 6]);
  });
}
