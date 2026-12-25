// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Export of a map in the real window: the host's picture of it and the files
// made from that, and its KML, from files in the page's folder. No test here
// reaches the network. The places are invented, in open sea.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'shell_world.dart';

/// Fails every client: a picture for export asks nothing of the network.
final class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw StateError('A test used the network.');
}

const _href = 'noted:page/0123456789abcdef';

Uint8List _kml() => utf8.encode(
  '<kml><Document><Placemark><name>Halyard reef</name><Polygon><outerBoundaryIs><LinearRing>'
  '<coordinates>-30,0 -29.99,0 -29.99,0.01 -30,0.01 -30,0</coordinates>'
  '</LinearRing></outerBoundaryIs></Polygon></Placemark></Document></kml>',
);

/// Run by `map_registration_test.dart`: a test file of its own would shift the
/// app's CI slices, and the two slowest files would land in one.
void mapExportTests() {
  late Directory out;
  late List<String> notices;
  var format = ExportFormat.png;
  var offered = const <ExportFormat>[];
  HttpOverrides? before;

  setUp(() {
    before = HttpOverrides.current;
    HttpOverrides.global = _NoNetwork();
    out = Directory.systemTemp.createTempSync('noted_map_export');
    notices = [];
    final picker = exportFormatPicker, save = exportSavePicker;
    exportFormatPicker = (context, label, formats) async {
      offered = formats;
      return format;
    };
    exportSavePicker = (name, format) async =>
        '${out.path}${Platform.pathSeparator}${notices.length} $name';
    addTearDown(() {
      HttpOverrides.global = before;
      exportFormatPicker = picker;
      exportSavePicker = save;
      out.deleteSync(recursive: true);
    });
  });

  /// A page with one selected map: a layer whose file is in the page's folder,
  /// a hidden one, and a pin linked to a page.
  Future<(ShellWorld, String)> open(WidgetTester t) async {
    final w = await ShellWorld.open(t);
    final sub = w.nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    const codec = MapCodec();
    final store = w.canvas(t).captureExportTarget().store!;
    final bytes = _kml();
    final stored = (await t.runAsync(
      () =>
          store.put(bytes, extension: 'kml', storage: AttachmentStorage.folder),
    ))!;
    Map<String, Object?> layer(String id, String name, {bool visible = true}) =>
        {
          'id': id,
          'name': name,
          'visible': visible,
          'format': 'kml',
          'files': {
            'kml': {
              'name': 'reefs.kml',
              'size': bytes.length,
              'hash': stored.hash,
              'file': stored.fileName,
            },
          },
          'crs': {'from': 'file', 'name': 'WGS84'},
          'summary': {
            'features': 1,
            'bounds': [-30, 0, -29.99, 0.01],
          },
        };
    final data = codec.decode({
      'title': 'Sea chart',
      'units': 'metric',
      'layers': [
        layer('reefs', 'Reefs'),
        layer('old', 'Old soundings', visible: false),
      ],
      'pins': [
        {
          'id': 'p1',
          'lon': -29.995,
          'lat': 0.005,
          'name': 'Mooring',
          'href': _href,
        },
      ],
    }, 1);
    final box = commitBox(
      createBox(codec, const Bounds(100, 100, 480, 360)),
      codec,
      data,
    );
    w.nb.current!
      ..insertBox(box)
      ..select(box.id);
    await w.settle(t);
    return (w, box.id);
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 300 && !done(); i++) {
      await t.pump(const Duration(milliseconds: 50));
      // no-fixed-wait: a bounded poll of the condition.
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    if (!done()) fail('waited too long');
  }

  /// The file and what was said of it.
  Future<(Uint8List, String)> export(
    WidgetTester t,
    ShellWorld w,
    ExportFormat as,
  ) async {
    format = as;
    final said = notices.length;
    final command = w.canvas(t).commands[CanvasCommands.exportBox]!;
    expect(command.enabled, isTrue);
    command.run();
    await until(t, () => notices.length > said);
    final files = out.listSync().whereType<File>().where(
      (f) => f.uri.pathSegments.last.startsWith('$said '),
    );
    return (files.single.readAsBytesSync(), notices.last);
  }

  testWidgets(
    'a map is exported as PNG, JPEG, PDF and KML, each saying what it leaves out',
    (t) async {
      final (w, _) = await open(t);
      w.settings.theme = ThemeSetting.dark;
      await w.settle(t);

      final (png, saidPng) = await export(t, w, ExportFormat.png);
      expect(
        saidPng,
        'Exported 0 Alpha - Map.png. Hidden layer left out: Old soundings.',
      );
      expect(offered, [
        ExportFormat.png,
        ExportFormat.jpeg,
        ExportFormat.pdf,
        ExportFormat.kml,
      ]);
      final picture = (await t.runAsync(() => decodeToRgba(png, 'x')))!;
      expect((picture.width, picture.height), (960, 720));
      // The light paper look, whatever the app's theme, and the layer on it.
      expect(picture.rgba.sublist(0, 3), everyElement(greaterThan(240)));
      var colored = 0;
      for (var i = 0; i < picture.rgba.length; i += 4) {
        final r = picture.rgba[i],
            g = picture.rgba[i + 1],
            b = picture.rgba[i + 2];
        if ((r - g).abs() > 30 || (g - b).abs() > 30) colored++;
      }
      expect(colored, greaterThan(10000));

      final (jpeg, saidJpeg) = await export(t, w, ExportFormat.jpeg);
      expect(
        saidJpeg,
        'Exported 1 Alpha - Map.jpg. Hidden layer left out: Old soundings.',
      );
      expect(jpeg.sublist(0, 2), [0xFF, 0xD8]);
      final (pdf, _) = await export(t, w, ExportFormat.pdf);
      expect(String.fromCharCodes(pdf), startsWith('%PDF-1.4'));

      final (kml, saidKml) = await export(t, w, ExportFormat.kml);
      expect(
        saidKml,
        'Exported 3 Alpha - Map.kml. Page links of pins left out; hidden layer left out: Old soundings.',
      );
      final back = readKml('chart.kml', kml, MapLimits.desktop);
      expect(
        [for (var f = 0; f < back.length; f++) back.values.valueOf(f, 0)],
        ['Halyard reef', 'Mooring'],
      );
      final text = utf8.decode(kml);
      expect(text, isNot(contains('noted:')));
      expect(text, isNot(contains('reefs.kml')));
      await w.close(t);
    },
  );

  testWidgets('a map on a read-only page is exported', (t) async {
    final (w, _) = await open(t);
    w.nb.current!.readOnly = true;
    await w.settle(t);
    final (kml, _) = await export(t, w, ExportFormat.kml);
    expect(utf8.decode(kml), contains('<name>Halyard reef</name>'));
    final (png, _) = await export(t, w, ExportFormat.png);
    expect(png.sublist(1, 4), 'PNG'.codeUnits);
    await w.close(t);
  });
}
