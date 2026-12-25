// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A map's KML export: what is offered, what goes in, what is refused and what
// is said. The places are invented, in open sea.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/export/map_export.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_export_support.dart';
import 'map_ui_support.dart';
import 'reader_support.dart' show smallLimits;

const _href = 'noted:page/0123456789abcdef';

final _linked = {
  'id': 'p1',
  'lon': seaLon,
  'lat': seaLat,
  'name': 'Mooring',
  'href': _href,
};

Future<KmlWritten> _here(KmlWritten Function() work) async => work();

MapModule _module({MapLimits? limits, MapKmlRunner runner = _here}) =>
    MapModule(runner: readHere, kmlRunner: runner, limits: limits);

/// The export's file, or what it threw; null when it gave nothing.
Future<Object?> _kml(
  WidgetTester t,
  MapModule module,
  MapData data,
  MapFolder folder,
) async {
  try {
    return await exportOf(
      t,
      module,
      data,
      format: ExportFormat.kml,
      folder: folder,
    );
  } on ExportRefused catch (e) {
    return e;
  }
}

MapFeatures _read(ExportedFile file) =>
    readKml('written.kml', file.bytes, MapLimits.desktop);

bool _isHere = false;

/// A file in another isolate, a refusal in the test's.
KmlWritten _whereAmI() =>
    _isHere ? const KmlTooLarge() : KmlDone(Uint8List(0));

void main() {
  blockNetwork();

  testWidgets('KML is offered only for a visible layer or a pin', (t) async {
    final folder = MapFolder(), module = _module();
    List<ExportFormat> of(MapData data) => module.exportFormats(data);
    expect(of(MapData.empty()), [ExportFormat.png]);
    final hidden = MapData.read({
      'layers': [
        kmlLayer(
          folder,
          'plots',
          'Plots',
          plotsKml(),
          more: {'visible': false},
        ),
      ],
    });
    expect(of(hidden), [ExportFormat.png]);
    expect(of(seaMap(folder)), [ExportFormat.png, ExportFormat.kml]);
    expect(
      of(
        MapData.read({
          'pins': [_linked],
        }),
      ),
      [ExportFormat.png, ExportFormat.kml],
    );
    expect(await _kml(t, module, hidden, folder), isNull);
  });

  testWidgets(
    'the file holds the visible layers and pins, and says what it left out',
    (t) async {
      final folder = MapFolder(), module = _module();
      final own = MapData.read({
        'title': 'Sea plots',
        'pins': [_linked],
        'layers': [
          kmlLayer(folder, 'plots', 'Plots', plotsKml()),
          kmlLayer(
            folder,
            'old',
            'Old survey',
            trackKml(),
            more: {'visible': false},
          ),
          kmlLayer(
            folder,
            'gone',
            'Wrecks',
            utf8.encode('${utf8.decode(plotsKml())}\n'),
            isThere: false,
          ),
        ],
      });
      final file = (await _kml(t, module, own, folder))! as ExportedFile;
      expect(
        file.notice,
        'Page links of pins left out; hidden layer left out: Old survey; '
        'layer that couldn\'t be read left out: Wrecks.',
      );
      final back = _read(file);
      expect(
        [
          for (var f = 0; f < back.length; f++)
            '${back.values.valueOf(f, 1)}: ${back.values.valueOf(f, 0)}',
        ],
        [
          'Sea plots / Plots: North plot',
          'Sea plots / Plots: Inner plot',
          'Sea plots / Plots: East plot',
          'Sea plots / Pins: Mooring',
        ],
      );
      final text = utf8.decode(file.bytes);
      // No link, id or file name of the map's.
      for (final secret in [
        _href,
        'noted:',
        '0123456789abcdef',
        'p1',
        '.kml',
        own.layers.first.files['kml']!['hash'],
      ]) {
        expect(text, isNot(contains(secret as String)));
      }
      expect((module.exports.length, module.budget.heldBytes), (0, 0));
    },
  );

  testWidgets('features that may look different are counted in the notice', (t) async {
    for (final (count, words) in [
      (1, '1 feature with a crossing or very complex outline may look different.'),
      (3, '3 features with crossing or very complex outlines may look different.'),
    ]) {
      final data = MapData.read({
        'pins': [
          {'id': 'p1', 'lon': seaLon, 'lat': seaLat},
        ],
      });
      final module = _module(
        runner: (work) async => KmlDone((work() as KmlDone).bytes, areasUnlikeMap: count),
      );
      final file = (await _kml(t, module, data, MapFolder()))! as ExportedFile;
      expect(file.notice, words);
    }
  });

  testWidgets('a map of pins alone writes them', (t) async {
    final data = MapData.read({
      'pins': [
        {'id': 'p1', 'lon': seaLon, 'lat': seaLat},
      ],
    });
    final file = (await _kml(t, _module(), data, MapFolder()))! as ExportedFile;
    expect(file.notice, isNull);
    expect(_read(file).values.valueOf(0, 0), 'Pin without a name');
  });

  testWidgets('layers that can\'t be read, and no pin, are refused', (t) async {
    final folder = MapFolder(), module = _module();
    final data = MapData.read({
      'layers': [
        kmlLayer(folder, 'gone', 'Wrecks', plotsKml(), isThere: false),
      ],
    });
    final refused = await _kml(t, module, data, folder);
    expect(
      (refused! as ExportRefused).message,
      'None of the map\'s layers could be read. Nothing was exported.',
    );
    expect(module.exports.length, 0);
  });

  testWidgets('a file over the device\'s KML cap is refused whole', (t) async {
    final folder = MapFolder();
    // The layers' own files are under the cap, and what is written of them over.
    final module = _module(
      limits: smallLimits(bytes: trackKml().length + plotsKml().length),
    );
    final refused = await _kml(t, module, seaMap(folder), folder);
    expect(
      (refused! as ExportRefused).message,
      startsWith('This map is too large for a KML file'),
    );
    expect((module.exports.length, module.budget.heldBytes), (0, 0));
  });

  testWidgets('the file is written off the UI thread', (t) async {
    final folder = MapFolder(), module = MapModule(runner: readHere);
    expect(module.kmlRunner, writeKmlOffUi);
    final data = seaMap(folder);
    Future<ExportedFile?> export(MapModule module) => t.runAsync<ExportedFile?>(
      () async => await module.export(
        data,
        ExportFormat.kml,
        ExportContext(attachments: folder, size: newMapBoxSize),
      ),
    );
    expect(_read((await export(module))!).length, 6);
    // And it is that runner the writing goes through.
    var handed = 0;
    await export(
      _module(
        runner: (work) {
          handed++;
          return _here(work);
        },
      ),
    );
    expect(handed, 1);
  });

  testWidgets('the default writer runs in another isolate', (t) async {
    // Another isolate has its own copy of this, as it started.
    _isHere = true;
    addTearDown(() => _isHere = false);
    final written = await t.runAsync(() => writeKmlOffUi(_whereAmI));
    expect(written, isA<KmlDone>());
  });

  testWidgets(
    'a box that leaves the screen while the file is written gets none',
    (t) async {
      final folder = MapFolder(), release = Completer<void>();
      final w = MapWorld(t, seaMap(folder), folder: folder);
      await w.pump();
      final data = w.state.boxData;
      final module = MapModule(
        runner: readHere,
        kmlRunner: (work) async {
          await release.future;
          return work();
        },
      )..live.add(w.state);
      ExportedFile? file;
      var ended = false;
      unawaited(
        module
            .export(
              data,
              ExportFormat.kml,
              ExportContext(attachments: folder, size: newMapBoxSize),
            )
            .then((value) {
              file = value;
              ended = true;
            }),
      );
      await w.settle();
      expect(ended, isFalse);
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      release.complete();
      await t.pump();
      expect((ended, file), (true, null));
      expect(module.exports.length, 0);
    },
  );
}
