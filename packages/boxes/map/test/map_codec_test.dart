// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/model/json_value.dart' show debugLongCompared;
import 'package:noted_core/noted_core.dart';

import 'map_data_support.dart';

void main() {
  test('a new box is metric without imagery, and the canvas never discards one as empty', () {
    final data = codec.create();
    expect(encoded(data), '{"units":"metric"}');
    expect(data.isImageryOn, isFalse);
    expect(codec.isEmpty(data), isFalse);
    expect(codec.typeId, 'noted.map');
    expect(codec.dataVersion, 1);
    expect(codec.sizing, BoxSizing.fixed);
    expect(codec.permissions, {const BoxPermission('attachments'), const BoxPermission('network')});
  });

  test('what is absent is the default', () {
    final data = decoded(<String, Object?>{});
    expect((data.title, data.units, data.view), ('', MapUnits.metric, null));
    expect((data.isImageryOn, data.isImageryKnown), (false, true));
    expect(data.layers.isEmpty && data.pins.isEmpty && data.problems.isEmpty, isTrue);
    expect(data.encodedBytes, 2);
    expect(encoded(data), '{}');

    final bare = mapOf(
      layers: [kmlLayer('k')],
      pins: [
        {'id': 'p', 'lon': 0, 'lat': 0},
      ],
    );
    final layer = bare.layers.single, pin = bare.pins.single;
    expect((layer.isVisible, layer.color, layer.width, layer.label, layer.member), (true, null, null, null, null));
    expect((layer.summary.features, layer.summary.bounds, layer.summary.fieldCount), (0, null, 0));
    expect((pin.name, pin.href), ('', null));
  });

  /// Every known key and an unknown one at every level, in an odd order.
  Map<String, Object?> full() => {
    'later': {
      'k': [1, null, 'x'],
    },
    'pins': [
      {'name': 'Gate', 'href': pageLink, 'icon': 1, 'lat': 40.0, 'lon': -7.5, 'id': 'p1'},
    ],
    'view': {
      'tilt': 5,
      'bounds': [-10, 20, -9, 21.5],
    },
    'layers': [
      {
        'opacity': 0.5,
        'summary': {
          'hash': 'x',
          'fieldCount': 70,
          'features': 3,
          'points': 1,
          'lines': 1,
          'polygons': 1,
          'empty': 0,
          'bounds': [-10, 20, -9.0, 21],
          'fields': [
            {'width': 9, 'name': 'LABEL', 'type': 'text'},
            {'name': 'NEW', 'type': 'blob'},
          ],
          'notes': ['zValues', 'later'],
        },
        'crs': {'epoch': 2010, 'name': 'Picked', 'id': 'EPSG:2272', 'from': 'user'},
        'member': 'parcels',
        'files': {
          'sbn': 7,
          'shp': {'mime': 'x', ...fileRef('aa')},
        },
        'format': 'shapefile',
        'label': 'LABEL',
        'width': 2.0,
        'color': '#a0B0c0',
        'visible': false,
        'name': 'Parcels',
        'id': 'l1',
      },
      kmlLayer('k'),
    ],
    'imagery': {'source': 'usgs-imagery', 'opacity': 1, 'on': true},
    'title': 'Site',
    'units': 'imperial',
  };

  test('what no edit touched has the same bytes, order and unknown keys included', () {
    final json = full(), data = decoded(full());
    expect(encoded(data), jsonEncode(json));
    expect(encoded(reread(data)), jsonEncode(json));
    expect(data.encodedBytes, utf8.encode(jsonEncode(json)).length);
    expect(data.problems, isEmpty);

    expect((data.title, data.units, data.isImageryOn), ('Site', MapUnits.imperial, true));
    expect(data.view, MapBounds.tryOf(-10, 20, -9, 21.5));
    final layer = data.layers.first;
    expect(
      (layer.name, layer.isVisible, layer.color, layer.width, layer.label),
      (
        'Parcels', false, 0xa0b0c0, 2.0, 'LABEL', //
      ),
    );
    expect((layer.system.from, layer.system.id, layer.system.name), (MapSystemSource.user, 'EPSG:2272', 'Picked'));
    expect((layer.format, layer.member, layer.files.keys.single), (MapLayerFormat.shapefile, 'parcels', 'shp'));
    expect(layer.summary.fieldCount, 70);
    expect(layer.summary.fields.last, (name: 'NEW', type: MapFieldType.text));
    expect(layer.summary.notes, ['zValues', 'later']);
    expect((data.pins.single.longitude, data.pins.single.latitude, data.pins.single.href), (-7.5, 40.0, pageLink));

    // An edit leaves everything else in its place.
    final moved = after(data, (c) => c.movePin('p1', 5, 6));
    final entry = (json['pins']! as List).single as Map;
    entry['lon'] = 5;
    entry['lat'] = 6;
    expect(encoded(moved), jsonEncode(json));
  });

  test('an unknown key stays with its level through every kind of edit', () {
    var data = decoded(full());
    void run(MapOutcome Function(MapCommands commands) command) => data = after(data, command);
    run((c) => c.setTitle('Other'));
    run((c) => c.setView(MapBounds.tryOf(0, 0, 1, 1)!));
    run((c) => c.setImagery(on: false));
    run((c) => c.renameLayer('l1', 'Lots'));
    run((c) => c.showLayer('l1', visible: true));
    run((c) => c.setLayerColor('l1', 1));
    run((c) => c.changeLayerSystem('l1', 'EPSG:4326', name: 'WGS84', bounds: null));
    run((c) => c.storeFiles({'aa': (file: null, data: 'QUJD')}));
    run((c) => c.moveLayerUp('l1'));
    run((c) => c.renamePin('p1', ''));
    run((c) => c.linkPin('p1', null));
    final json = data.json, layer = data['l1']!.json;
    expect(json['later'], full()['later']);
    expect((json['view']! as Map)['tilt'], 5);
    expect(json['imagery'], {'source': 'usgs-imagery', 'opacity': 1, 'on': false});
    expect(layer['opacity'], 0.5);
    expect(layer['crs'], {'epoch': 2010, 'name': 'WGS84', 'id': 'EPSG:4326', 'from': 'user'});
    final summary = layer['summary']! as Map;
    expect((summary['hash'], summary['features'], summary.containsKey('bounds')), ('x', 3, false));
    expect(layer['files'], {
      'sbn': 7,
      'shp': {'mime': 'x', 'name': 'Source.shp', 'size': 100, 'hash': 'aa', 'data': 'QUJD'},
    });
    expect(data['p1']!.json, {'icon': 1, 'lat': 40.0, 'lon': -7.5, 'id': 'p1'});
  });

  test('an explicit empty list stays while no edit touches it', () {
    final data = decoded({'layers': <Object?>[], 'pins': <Object?>[]});
    expect(encoded(after(data, (c) => c.addPin(1, 2))), '{"layers":[],"pins":[{"id":"new1","lon":1,"lat":2}]}');
  });

  test('decode refuses what isn\'t a map', () {
    for (final json in <Object?>[
      null, 5, 'x', <Object?>[], //
      for (final key in ['layers', 'pins']) ...[
        {key: <String, Object?>{}},
        {key: null},
      ],
    ]) {
      expect(() => decoded(json), throwsFormatException, reason: '$json');
    }
  });

  test('units, a view and imagery this version doesn\'t know are kept, and the default holds', () {
    for (final units in <Object?>['furlong', 5, null]) {
      final data = decoded({'units': units});
      expect(data.units, MapUnits.metric);
      expect(encoded(data), jsonEncode({'units': units}));
      expect(encoded(after(data, (c) => c.setUnits(MapUnits.metric))), '{"units":"metric"}');
    }
    for (final bounds in <Object?>[
      null, 'x', [0, 0, 1], [0, 0, 1, 1, 1], [0, 0, 1, '1'], [1, 0, 0, 1], [0, 1, 1, 0], [0, 0, 0, 1], //
      [-181, 0, 1, 1], [0, 0, 1, 91],
    ]) {
      final json = {
        'view': {'bounds': bounds},
      };
      expect(decoded(json).view, isNull, reason: '$bounds');
      expect(encoded(decoded(json)), jsonEncode(json));
    }
    final other = decoded({
      'imagery': {'on': true, 'source': 'elsewhere'},
    });
    expect((other.isImageryOn, other.isImageryKnown), (true, false));
    for (final on in <Object?>['yes', 1, null]) {
      final json = {
        'imagery': {'on': on},
      };
      expect(decoded(json).isImageryOn, isFalse);
      expect(encoded(decoded(json)), jsonEncode(json));
    }
  });

  test('a stored width outside the limits is shown within them', () {
    final data = mapOf(
      layers: [
        layer('a', more: {'width': 0}),
        layer('b', more: {'width': 1e300}),
      ],
    );
    expect(data.layers.map((layer) => layer.width), [0.5, 12]);
  });

  test('a summary that can\'t be used costs a layer nothing', () {
    for (final summary in <Object?>[
      null, 5, <Object?>[], //
      {'features': -1, 'points': '1', 'bounds': 'x', 'fields': 5, 'notes': 5},
      {
        'features': 1.5,
        'bounds': [0, 0, 0, 500],
        'fields': [
          5,
          {'name': 5},
        ],
        'notes': [5, null],
      },
    ]) {
      final data = mapOf(
        layers: [
          layer('a', more: {'summary': summary}),
        ],
      );
      final read = data.layers.single.summary;
      expect((read.features, read.points, read.bounds, read.fieldCount), (0, 0, null, 0), reason: '$summary');
      expect(read.notes, isEmpty);
      expect(jsonEncode(data.layers.single.json['summary']), jsonEncode(summary));
    }
  });

  group('what this version can\'t read of how a map shows is absent, and stays until it is set:', () {
    /// Each value as what is stored at [path] of a map with the layer `u` and
    /// the pin `p`: the map shows it as [shown] says, another edit leaves it,
    /// and each of [sets] writes over it.
    void check(
      String name,
      List<Object> path,
      List<Object?> values,
      Object? Function(MapData data) shown,
      Object? expected,
      Map<MapOutcome Function(MapCommands commands), Object?> sets,
    ) {
      test(name, () {
        Object? at(Map<String, Object?> json) => path.fold<Object?>(
          json,
          (node, key) => key is int ? (node! as List<Object?>)[key] : (node! as Map<String, Object?>)[key],
        );
        for (final value in values) {
          final json =
              jsonDecode(
                    jsonEncode({
                      'layers': [
                        layer('u', more: {'crs': userSystem('EPSG:2272')}),
                      ],
                      'pins': [pin('p')],
                    }),
                  )
                  as Map<String, Object?>;
          final node = path.take(path.length - 1).fold<Object?>(
            json,
            (node, key) => key is int ? (node! as List<Object?>)[key] : (node! as Map<String, Object?>)[key],
          );
          (node! as Map<String, Object?>)[path.last as String] = value;

          final data = decoded(json);
          expect(data.problems, isEmpty, reason: '$value');
          expect((data.layers.length, data.pins.length), (1, 1));
          expect(shown(data), expected, reason: '$value');
          expect(encoded(data), jsonEncode(json));
          expect(codec.snapshotText(data), isNotEmpty);
          // Another edit leaves it.
          final other = after(data, (c) => c.addPin(5, 5));
          expect(jsonEncode(at(other.json)), jsonEncode(value));
          final moved = after(data, (c) => c.movePin('p', 5, 5));
          expect(jsonEncode(at(moved.json)), jsonEncode(value));
          sets.forEach((set, written) => expect(at(after(data, set).json), written, reason: '$value'));
        }
      });
    }

    const inLayer = ['layers', 0], inPin = ['pins', 0];
    check(
      'a layer\'s color',
      [...inLayer, 'color'],
      ['#FF000080', '#fff', '#gggggg', 'red', 5, null],
      (data) => data.layers.single.color,
      null,
      {(c) => c.setLayerColor('u', 1): '#000001', (c) => c.setLayerColor('u', null): null},
    );
    check(
      'a layer\'s width',
      [...inLayer, 'width'],
      ['thin', '2', true, null],
      (data) => data.layers.single.width,
      null,
      {(c) => c.setLayerWidth('u', 3): 3, (c) => c.setLayerWidth('u', null): null},
    );
    check(
      'a layer\'s label',
      [...inLayer, 'label'],
      [
        5,
        null,
        ['A', 'B'],
      ],
      (data) => data.layers.single.label,
      null,
      {(c) => c.setLayerLabel('u', 'A'): 'A', (c) => c.setLayerLabel('u', null): null},
    );
    check(
      'whether a layer is visible',
      [...inLayer, 'visible'],
      ['no', 0, null],
      (data) => data.layers.single.isVisible,
      true,
      {(c) => c.showLayer('u', visible: false): false, (c) => c.showLayer('u', visible: true): null},
    );
    check(
      'a layer\'s name',
      [...inLayer, 'name'],
      [5, null],
      (data) => data.layers.single.name,
      '',
      {(c) => c.renameLayer('u', 'Lots'): 'Lots'},
    );
    check(
      'the name of a layer\'s system',
      [...inLayer, 'crs', 'name'],
      [5, null],
      (data) => data.layers.single.system.name,
      '',
      {(c) => c.changeLayerSystem('u', 'EPSG:4326', name: 'WGS84', bounds: null): 'WGS84'},
    );
    check(
      'a layer\'s summary',
      [...inLayer, 'summary'],
      [5, null, 'x'],
      (data) => data.layers.single.summary.features,
      0,
      const {},
    );
    test('a summary that can\'t be read stays when the system changes', () {
      final data = mapOf(
        layers: [
          layer('u', more: {'crs': userSystem('EPSG:2272'), 'summary': 'x'}),
        ],
      );
      final changed = after(data, (c) => c.changeLayerSystem('u', 'EPSG:4326', name: 'WGS84', bounds: null));
      expect(changed['u']!.json['summary'], 'x');
    });
    for (final key in ['name', 'size']) {
      check(
        'the $key of a layer\'s file',
        [...inLayer, 'files', 'shp', key],
        [
          <Object?>[],
          -1.5,
          null,
        ],
        (data) => data.layers.single.files['shp']!['hash'],
        'hu',
        const {},
      );
    }
    check(
      'a pin\'s name',
      [...inPin, 'name'],
      [5, null],
      (data) => data.pins.single.name,
      '',
      {(c) => c.renamePin('p', 'Well'): 'Well', (c) => c.renamePin('p', ''): null},
    );
    check(
      'a pin\'s page',
      [...inPin, 'href'],
      [5, null],
      (data) => data.pins.single.href,
      null,
      {(c) => c.linkPin('p', pageLink): pageLink, (c) => c.linkPin('p', null): null},
    );
    check('the title', ['title'], [5, null], (data) => data.title, '', {
      (c) => c.setTitle('Site'): 'Site',
      (c) => c.setTitle(''): null,
    });
    check('the units', ['units'], ['furlong', 5, null], (data) => data.units, MapUnits.metric, {
      (c) => c.setUnits(MapUnits.imperial): 'imperial',
      (c) => c.setUnits(MapUnits.metric): 'metric',
    });
    check('the view', ['view'], ['x', <Object?>[], null], (data) => data.view, null, {
      (c) => c.setView(MapBounds.tryOf(0, 0, 1, 1)!): {
        'bounds': [0, 0, 1, 1],
      },
    });
    test('the view is cleared too', () {
      expect(encoded(after(decoded({'title': 'a', 'view': 5}), (c) => c.clearView())), '{"title":"a"}');
    });
    check('the imagery', ['imagery'], [true, 'usgs-imagery', null], (data) => data.isImageryOn, false, {
      (c) => c.setImagery(on: true): {'on': true, 'source': 'usgs-imagery'},
      (c) => c.setImagery(on: false): {'on': false},
    });
    test('whether imagery is on', () {
      for (final on in <Object?>['yes', 1, null]) {
        final data = decoded({
          'imagery': {'on': on, 'k': 1},
        });
        expect(data.isImageryOn, isFalse);
        expect(jsonEncode(after(data, (c) => c.addPin(1, 1)).json['imagery']), jsonEncode({'on': on, 'k': 1}));
        expect(after(data, (c) => c.setImagery(on: false)).json['imagery'], {'on': false, 'k': 1});
        expect(after(data, (c) => c.setImagery(on: true)).isImageryOn, isTrue);
      }
    });
  });

  group('an entry this version can\'t use', () {
    final good = {MapList.layers: layer('x'), MapList.pins: pin('x')};
    Map<String, Object?> files(Map<String, Object?> files) => {...good[MapList.layers]!, 'files': files};
    Map<String, Object?> having(String key, Object? value) => {...good[MapList.layers]!, key: value};
    Map<String, Object?> without(MapList list, String key) => {...good[list]!}..remove(key);
    final ref = fileRef('aa');
    final bad = <(String, MapList, Object?, MapUnusableReason)>[
      for (final list in MapList.values) ...[
        ('null', list, null, MapUnusableReason.notAnObject),
        ('a number', list, 7, MapUnusableReason.notAnObject),
        ('a list', list, [1], MapUnusableReason.notAnObject),
        ('no id', list, without(list, 'id'), MapUnusableReason.noId),
        ('an empty id', list, {...good[list]!, 'id': ''}, MapUnusableReason.noId),
        ('a number for an id', list, {...good[list]!, 'id': 5}, MapUnusableReason.noId),
        ('a repeated id', list, {...good[list]!, 'id': 'first'}, MapUnusableReason.repeatedId),
      ],
      for (final (name, json) in [
        ('an unknown format', having('format', 'geojson')),
        ('no format', without(MapList.layers, 'format')),
        ('no system', without(MapList.layers, 'crs')),
        ('a system from nowhere', having('crs', {'from': 'later', 'name': 'x'})),
        ('a picked system without an id', having('crs', {'from': 'user', 'name': 'x'})),
        ('a shapefile that says its own system', having('crs', {'from': 'file'})),
        ('a KML with a picked system', {...kmlLayer('x'), 'crs': userSystem('EPSG:4326')}),
        ('no files', without(MapList.layers, 'files')),
        ('files in a list', having('files', [ref])),
        ('no .shp', files({'dbf': ref})),
        (
          'a .shp and a .zip',
          {
            ...files({'shp': ref, 'zip': ref}),
            'member': 'a',
          },
        ),
        ('a .zip without its member', files({'zip': ref})),
        ('the file of another format', files({'kml': ref})),
        (
          'a KML with a .shp',
          {
            ...kmlLayer('x'),
            'files': {'kml': ref, 'shp': ref},
          },
        ),
        ('a null file', files({'shp': ref, 'dbf': null})),
        (
          'a file without a hash',
          files({
            'shp': {...ref}..remove('hash'),
          }),
        ),
        (
          'a file kept nowhere',
          files({
            'shp': {...ref}..remove('file'),
          }),
        ),
      ])
        (name, MapList.layers, json, MapUnusableReason.badValue),
      for (final (name, json) in [
        ('no longitude', without(MapList.pins, 'lon')),
        ('a text latitude', {...pin('x'), 'lat': '2'}),
        ('a longitude past 180', {...pin('x'), 'lon': 180.0001}),
        ('a latitude past 90', {...pin('x'), 'lat': -91}),
      ])
        (name, MapList.pins, json, MapUnusableReason.badValue),
    ];
    for (final (name, list, json, reason) in bad) {
      test('${list.name}: $name', () {
        final first = {...good[list]!, 'id': 'first'}, last = {...good[list]!, 'id': 'last'};
        final data = mapOf(
          layers: list == MapList.layers ? [first, json, last] : const [],
          pins: list == MapList.pins ? [first, json, last] : const [],
        );
        final place = (list: list, index: 1);
        // Kept in its place, and one problem.
        expect(jsonEncode(data.itemsOf(list)[1].json), jsonEncode(json));
        expect(data.problems, [(place: place, reason: reason)]);
        // Other edits go on, and leave it there.
        final other = after(data, (c) => c.addPin(5, 5));
        expect(jsonEncode(other.itemsOf(list)[1].json), jsonEncode(json));
        // It can be deleted, by its place only.
        final gone = after(data, (c) => c.deleteEntry(place));
        expect(gone.problems, isEmpty);
        expect([for (final item in gone.itemsOf(list)) (item as UsableMapItem).id], ['first', 'last']);
      });
    }

    test('can\'t be edited by its id, and a usable one isn\'t deleted as one', () {
      final data = mapOf(
        layers: [
          {'id': 'broken'},
          layer('a'),
        ],
        pins: [
          {'id': 'half'},
          pin('p'),
        ],
      );
      expectRefused(data, MapRefusalReason.unusableEntry, (c) => c.renameLayer('broken', 'x'));
      expectRefused(data, MapRefusalReason.unusableEntry, (c) => c.removeLayer('broken'));
      expectRefused(data, MapRefusalReason.unusableEntry, (c) => c.deletePin('half'));
      for (final (list, index) in [(MapList.layers, 1), (MapList.layers, 2), (MapList.pins, -1)]) {
        expectRefused(data, MapRefusalReason.notFound, (c) => c.deleteEntry((list: list, index: index)));
      }
    });

    test('a pin that repeats a layer\'s id is one', () {
      final data = mapOf(layers: [layer('a')], pins: [pin('a')]);
      expect(data.problems.single, (place: (list: MapList.pins, index: 0), reason: MapUnusableReason.repeatedId));
      expect(data['a'], isA<MapLayer>());
      // Else the pin would be `a` at the next read.
      expectRefused(data, MapRefusalReason.repeatedId, (c) => c.removeLayer('a'));
    });
  });

  test('a layer\'s files can be a zip with a member, a KMZ, or embedded', () {
    final data = mapOf(
      layers: [
        layer(
          'z',
          more: {
            'files': {'zip': fileRef('zz', 'zip')},
            'member': 'dir/a',
          },
        ),
        {
          ...kmlLayer('k'),
          'format': 'kmz',
          'files': {'kmz': fileRef('mm', 'kmz')},
        },
        layer(
          'e',
          more: {
            'files': {'shp': embeddedRef('ee', 'not base64!')},
          },
        ),
        layer('u', more: {'crs': userSystem('EPSG:999999')}),
      ],
    );
    expect(data.problems, isEmpty);
    expect(data.layers[0].member, 'dir/a');
    // Kept for a newer Noted to know.
    expect(data.layers[3].system.id, 'EPSG:999999');
  });

  test('folderFiles has every file in every entry once, unusable ones too', () {
    final data = mapOf(
      layers: [
        layer(
          'a',
          more: {
            'files': {'shp': fileRef('s1'), 'dbf': fileRef('d1', 'dbf'), 'later': fileRef('l1', 'x')},
          },
        ),
        layer(
          'b',
          more: {
            'files': {'zip': fileRef('z1', 'zip')},
            'member': 'one',
          },
        ),
        layer(
          'c',
          more: {
            'files': {'zip': fileRef('z1', 'zip')},
            'member': 'two',
          },
        ),
        layer(
          'a',
          more: {
            'files': {'shp': fileRef('repeated')},
          },
        ),
        {
          'files': {
            'shp': {'file': 'no-id.shp'},
            'kml': 5,
            'more': [
              {'file': 'nested.bin'},
            ],
          },
        },
        layer(
          'e',
          more: {
            'files': {'shp': embeddedRef('e1', 'QUJD')},
          },
        ),
        {
          'files': {
            'shp': {'file': ''},
            'dbf': {'file': 5},
          },
        },
        {'file': 'elsewhere.shp'},
        5,
      ],
      pins: [
        {
          'files': {
            'photo': {'file': 'pin.jpg'},
          },
        },
      ],
    );
    expect(codec.folderFiles(data), [
      's1.shp', 'd1.dbf', 'l1.x', 'z1.zip', 'repeated.shp', 'no-id.shp', 'nested.bin', 'pin.jpg', //
    ]);
    expect(codec.folderFiles(codec.create()), isEmpty);
  });

  group('hostile data', () {
    test('nested too deep isn\'t a map', () {
      Object? deep(int depth) {
        Object? value = 1;
        for (var i = 0; i < depth; i++) {
          value = [value];
        }
        return value;
      }

      expect(encoded(decoded({'later': deep(99)})), hasLength(greaterThan(200)));
      for (final depth in [101, 100000]) {
        expect(() => codec.decode({'later': deep(depth)}, 1), throwsFormatException);
        expect(
          () => codec.decode({
            'layers': [deep(depth)],
          }, 1),
          throwsFormatException,
        );
      }
    });

    test('numbers that aren\'t any are never a width, a count or a place', () {
      for (final number in [double.nan, double.infinity, double.negativeInfinity]) {
        final data = codec.decode({
          'layers': [
            layer('a', more: {'width': number}),
            layer(
              'b',
              more: {
                'summary': {
                  'features': number,
                  'bounds': [number, 0, 1, 1],
                },
              },
            ),
          ],
          'pins': [
            {...pin('p'), 'lon': number},
            {...pin('q'), 'lat': number},
          ],
        }, 1);
        expect(data.layers.map((layer) => layer.width), [null, null]);
        expect((data.layers.last.summary.features, data.layers.last.summary.bounds), (0, null));
        expect(data.pins, isEmpty);
        expect(codec.snapshotText(data), isNot(contains('$number')));
      }
      expect(
        decoded({
          'pins': [pin('p', 1e308, 1)],
        }).pins,
        isEmpty,
      );
    });

    test('isn\'t JSON: refused', () {
      for (final value in <Object?>[
        DateTime(2000),
        {5: 1},
        Object(),
      ]) {
        expect(() => codec.decode({'later': value}, 1), throwsFormatException);
      }
    });

    test('of any type anywhere decodes or throws a FormatException, and keeps its bytes', () {
      const values = <Object?>[
        null,
        true,
        -1,
        1e300,
        'x',
        <Object?>[],
        <String, Object?>{},
        [<Object?>[]],
        [null],
      ];
      var kept = 0;
      final root = jsonDecode(jsonEncode(full())) as Map<String, Object?>;
      void check() {
        final text = jsonEncode(root);
        final MapData data;
        try {
          data = codec.decode(jsonDecode(text), 1);
        } on FormatException {
          return;
        }
        kept++;
        expect(encoded(data), text);
        expect(data.encodedBytes, utf8.encode(text).length);
        codec.snapshotText(data);
        codec.folderFiles(data);
        (data.view, data.layers.map((layer) => (layer.summary, layer.files)).toList(), data.problems);
      }

      /// Puts each value in each place inside [node], one at a time.
      void inside(Object? node) {
        final children = switch (node) {
          final Map<String, Object?> map => {for (final key in map.keys.toList()) key: map[key]},
          final List<Object?> list => {for (var i = 0; i < list.length; i++) i: list[i]},
          _ => const <Object, Object?>{},
        };
        children.forEach((key, child) {
          for (final value in values) {
            if (node is Map<String, Object?>) node[key as String] = value;
            if (node is List<Object?>) node[key as int] = value;
            check();
          }
          if (node is Map<String, Object?>) node[key as String] = child;
          if (node is List<Object?>) node[key as int] = child;
          inside(child);
        });
      }

      inside(root);
      expect(jsonEncode(root), jsonEncode(full()));
      expect(kept, greaterThan(300));
    });
  });

  group('a number JSON can\'t write', () {
    MapData stored(String text) => codec.decode(jsonDecode(text), 1);

    test('keeps the map from being saved or edited until its entry is removed', () {
      final good = jsonEncode(pin('p')), repeat = jsonEncode(pin('u', 7, 7));
      final data = stored('{"pins":[{"id":"u","lon":1,"lat":1,"x":1e999},$good,{"id":"b","lon":1e999},$repeat]}');
      expect(data.pins.map((pin) => pin.id), ['u', 'p']);
      expect((data.unwritableCount, data.isWritable), (2, false));
      expect(() => codec.encode(data), throwsA(isA<JsonUnsupportedObjectError>()));
      expect(codec.snapshotText(data), contains('Pins:'));
      final refused = edit(data).deletePin('p') as MapRefused;
      expect(refused.reason, MapRefusalReason.unwritable);
      expect(refused.message, '2 entries in this map can\'t be saved. Remove them first.');

      final change = edit(data).removeUnwritable() as MapChanged;
      expect(change.undo, isNull);
      expect(change.note, '2 entries in this map that couldn\'t be saved were removed. This can\'t be undone.');
      // The entry that repeated the id is usable now.
      expect(encoded(change.data), '{"pins":[$good,$repeat]}');
      expect(change.data.problems, isEmpty);
      expect(edit(change.data).removeUnwritable(), isA<MapUnchanged>());
    });

    test('outside the entries can\'t be removed', () {
      for (final text in ['{"later":[1e999]}', '{"view":{"bounds":[0,0,1,1e999]}}']) {
        final data = stored(text);
        expect(data.hasUnwritableField, isTrue);
        for (final outcome in [edit(data).removeUnwritable(), edit(data).setTitle('x')]) {
          expect((outcome as MapRefused).message, contains('outside its layers and pins'));
        }
      }
    });
  });

  group('equality', () {
    MapData withData(String data, {String title = 'a'}) => mapOf(
      layers: [
        layer(
          'a',
          more: {
            'files': {'shp': embeddedRef('h', data)},
          },
        ),
      ],
      more: {'title': title},
    );

    test('is by value, whatever the order of keys', () {
      final data = decoded(full());
      expect(data == reread(data), isTrue);
      expect(data.hashCode, reread(data).hashCode);
      final json = full();
      final turned = decoded({for (final key in json.keys.toList().reversed) key: json[key]});
      expect((data == turned, data.hashCode == turned.hashCode), (true, true));
      expect(data == after(data, (c) => c.renamePin('p1', 'x')), isFalse);
    });

    test('compares embedded files last, and only of the same length', () {
      final big = 'A' * 1000000;
      final data = withData(big);
      debugLongCompared = 0;
      expect(data == withData(big, title: 'b'), isFalse);
      expect(data == withData('${big}A'), isFalse);
      expect(data == (edit(data).setTitle('c') as MapChanged).data, isFalse);
      expect(data.hashCode, withData(big).hashCode);
      expect(debugLongCompared, 0);
      expect(data == withData('${big.substring(1)}B'), isFalse);
      expect(data == withData(big), isTrue);
      expect(debugLongCompared, 2000000);
    });
  });

  test('two different edits of one map are a conflict', () {
    final base = decoded(full());
    final mine = after(base, (c) => c.renamePin('p1', 'Mine'));
    final theirs = after(base, (c) => c.renameLayer('l1', 'Theirs'));
    expect(codec.merge(base, mine, theirs), isA<Conflicted<MapData>>());
  });
}
