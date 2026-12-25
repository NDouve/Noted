// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Export of a Photo comparison in the real window: the host's picture of it, and
// that no file has what the camera wrote in the photos.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_box_photos/src/ui/photos_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

const int _width = 400, _height = 300;

/// What only the camera's own data has.
const String _camera = 'SecretCam 7', _taken = '2031:03:04 05:06:07', _gpsDate = '2032:07:08';

List<int> _uint32(int value) => (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

int _crc(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = crc.isOdd ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

/// A TIFF block with the camera, the time, and a place with its own date.
List<int> _exif() {
  final camera = [...ascii.encode(_camera), 0],
      taken = [...ascii.encode(_taken), 0],
      day = [...ascii.encode(_gpsDate), 0];
  const start = 8, gps = start + 2 + 3 * 12 + 4, data = gps + 2 + 2 * 12 + 4;
  List<int> entry(int tag, int type, int count, List<int> value) => [
    tag >> 8, tag & 0xFF, 0, type, ..._uint32(count), ...value, //
  ];
  return [
    ...ascii.encode('MM'), 0, 42, ..._uint32(start), //
    0, 3,
    ...entry(0x0110, 2, camera.length, _uint32(data)),
    ...entry(0x0132, 2, taken.length, _uint32(data + camera.length)),
    ...entry(0x8825, 4, 1, _uint32(gps)),
    ..._uint32(0),
    0, 2,
    ...entry(0x0001, 2, 2, [...ascii.encode('N'), 0, 0, 0]),
    ...entry(0x001D, 2, day.length, _uint32(data + camera.length + taken.length)),
    ..._uint32(0),
    ...camera, ...taken, ...day,
  ];
}

/// A photo of one [gray] with the camera's data in it.
Uint8List _photo(int gray) {
  final file = BytesBuilder()..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String name, List<int> data) {
    final body = [...ascii.encode(name), ...data];
    file
      ..add(_uint32(data.length))
      ..add(body)
      ..add(_uint32(_crc(body)));
  }

  final rows = Uint8List((_width + 1) * _height)..fillRange(0, (_width + 1) * _height, gray);
  for (var y = 0; y < _height; y++) {
    rows[y * (_width + 1)] = 0;
  }
  chunk('IHDR', [..._uint32(_width), ..._uint32(_height), 8, 0, 0, 0, 0]);
  chunk('eXIf', _exif());
  chunk('tEXt', ascii.encode('Comment\x00$_camera'));
  chunk('IDAT', zlib.encode(rows));
  chunk('IEND', const []);
  return file.takeBytes();
}

/// The names of the chunks of a PNG, after checking that they are all of it.
List<String> _chunks(Uint8List png) {
  final names = <String>[], data = ByteData.sublistView(png);
  var at = 8;
  while (at < png.length) {
    names.add(latin1.decode(png.sublist(at + 4, at + 8)));
    at += 12 + data.getUint32(at);
  }
  expect((at, names.first, names.last), (png.length, 'IHDR', 'IEND'));
  return names;
}

void main() {
  late Directory out;
  late List<String> notices;
  var format = ExportFormat.png;
  var offered = const <ExportFormat>[];

  setUp(() {
    out = Directory.systemTemp.createTempSync('noted_photos_export');
    notices = [];
    final picker = exportFormatPicker, save = exportSavePicker;
    exportFormatPicker = (context, label, formats) async {
      offered = formats;
      return format;
    };
    exportSavePicker = (name, format) async => '${out.path}${Platform.pathSeparator}${notices.length} $name';
    addTearDown(() {
      exportFormatPicker = picker;
      exportSavePicker = save;
      out.deleteSync(recursive: true);
    });
  });

  /// A box with a dark and a light photo, whose files are in the page itself.
  Future<(ShellWorld, String)> open(WidgetTester t, {bool isFollowed = true}) async {
    final w = await ShellWorld.open(t);
    final sub = w.nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    const codec = PhotosCodec();
    Map<String, Object?> photo(String id, int gray, String date, num length) {
      final bytes = _photo(gray);
      return {
        'id': id,
        'file': {'name': '$id.png', 'size': bytes.length, 'hash': contentHash(bytes), 'data': base64Encode(bytes)},
        'width': _width,
        'height': _height,
        'date': date,
        'scale': {
          'a': [0, 0],
          'b': [100, 0],
          'meters': 1,
        },
        'marks': [
          {
            'id': 'line-$id',
            'kind': 'line',
            'points': [
              [20, 280],
              [20 + length, 280],
            ],
            if (isFollowed) 'track': 't',
          },
        ],
      };
    }

    final data = codec.decode({
      'v': 1,
      if (isFollowed)
        'tracks': [
          {'id': 't', 'name': 'Crack'},
        ],
      'photos': [photo('old', 60, '2026-05-01', 100), photo('new', 200, '2026-07-01', 150)],
    }, 1);
    final box = commitBox(createBox(codec, const Bounds(100, 100, 480, 360)), codec, data);
    w.nb.current!.insertBox(box);
    w.nb.current!.select(box.id);
    await w.settle(t);
    return (w, box.id);
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 300 && !done(); i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    if (!done()) fail('waited too long');
  }

  /// The file and what was said of it.
  Future<(Uint8List, String)> export(WidgetTester t, ShellWorld w, ExportFormat as) async {
    format = as;
    final said = notices.length;
    final command = w.canvas(t).commands[CanvasCommands.exportBox]!;
    expect(command.enabled, isTrue);
    command.run();
    await until(t, () => notices.length > said);
    final files = out.listSync().whereType<File>().where((f) => f.uri.pathSegments.last.startsWith('$said '));
    return (files.single.readAsBytesSync(), notices.last);
  }

  Future<ExportRgba> pixels(WidgetTester t, Uint8List bytes) async =>
      (await t.runAsync(() => decodeToRgba(bytes, 'x')))!;

  /// The gray at a share of the picture.
  int gray(ExportRgba picture, double x, double y) =>
      picture.rgba[((picture.height * y).floor() * picture.width + (picture.width * x).floor()) * 4];

  void hasNothingOfTheCamera(Uint8List file) {
    final text = latin1.decode(file);
    for (final secret in [_camera, _taken, _gpsDate, '2031', 'Exif', 'eXIf', 'GPS', 'old.png', 'new.png']) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
  }

  test('the photos have what must not come out', () {
    final text = latin1.decode(_photo(60));
    expect(text, allOf(contains(_camera), contains(_taken), contains(_gpsDate), contains('eXIf')));
  });

  testWidgets('the photo on the page as PNG, JPEG and PDF, without the camera\'s data', (t) async {
    final (w, _) = await open(t);
    final (png, said) = await export(t, w, ExportFormat.png);
    expect(said, 'Exported 0 Alpha - Photo comparison.png.');
    expect(offered, [ExportFormat.png, ExportFormat.jpeg, ExportFormat.pdf, ExportFormat.csv]);
    expect(
      _chunks(png).toSet().difference({'IHDR', 'PLTE', 'IDAT', 'IEND', 'sRGB', 'gAMA', 'cHRM', 'sBIT', 'pHYs'}),
      isEmpty,
    );
    hasNothingOfTheCamera(png);
    final picture = await pixels(t, png);
    expect((picture.width, picture.height), (960, 720));
    // The newest photo, on white.
    expect((gray(picture, 0.5, 0.4), gray(picture, 0, 0)), (200, 255));

    final (jpeg, _) = await export(t, w, ExportFormat.jpeg);
    expect(jpeg.sublist(0, 2), [0xFF, 0xD8]);
    hasNothingOfTheCamera(jpeg);
    expect(gray(await pixels(t, jpeg), 0.5, 0.4), closeTo(200, 4));

    final (pdf, _) = await export(t, w, ExportFormat.pdf);
    expect(latin1.decode(pdf), startsWith('%PDF-1.4'));
    hasNothingOfTheCamera(pdf);
    await w.close(t);
  });

  testWidgets('in Focus view it is the comparison, and nothing of the box or its view changes', (t) async {
    final (w, id) = await open(t);
    w.settings.theme = ThemeSetting.dark;
    expect(w.nb.current!.enterFocusView(id), isTrue);
    await w.settle(t);
    final PhotosBoxViewState view = t.state(find.byType(PhotosBoxView));
    view.active!.setMode(CompareMode.slider);
    await w.settle(t);
    view.active!.zoomBy(1.5);
    await w.settle(t);
    final canvas = w.nb.current!, page = canvas.page, scale = view.pane!.viewport.scale;
    final (slider, said) = await export(t, w, ExportFormat.png);
    expect(said, 'Exported 0 Alpha - Photo comparison.png.');
    final picture = await pixels(t, slider);
    expect((gray(picture, 0.3, 0.4), gray(picture, 0.7, 0.4)), (60, 200));
    hasNothingOfTheCamera(slider);
    expect(_chunks(slider), isNot(contains('eXIf')));

    view.active!.setMode(CompareMode.overlay);
    await w.settle(t);
    final (overlay, _) = await export(t, w, ExportFormat.png);
    expect(gray(await pixels(t, overlay), 0.5, 0.4), closeTo(130, 2));
    expect(canvas.page, same(page));
    expect((canvas.focusViewId, view.active!.mode, view.pane!.viewport.scale), (id, CompareMode.overlay, scale));

    // A line-up under way stays too.
    view.active!.toggleLineUp();
    await w.settle(t);
    final points = view.active!.input.lineUp!..put(PhotoSide.before, const PhotoPoint(10, 10));
    await export(t, w, ExportFormat.png);
    expect(view.active!.input.lineUp, same(points));
    expect(points.before, hasLength(1));
    expect(t.takeException(), isNull);
    await w.close(t);
  });

  testWidgets('the table is a CSV, offered while a mark is followed', (t) async {
    final (w, _) = await open(t);
    final (csv, _) = await export(t, w, ExportFormat.csv);
    final rows = const LineSplitter().convert(utf8.decode(csv));
    expect(rows, [
      endsWith('Mark,Date,Date from,Caption,Length,Unit,Change'),
      startsWith('Crack,2026-05-01,typed,'),
      'Crack,2026-07-01,typed,,150.00,cm,50.00',
    ]);
    hasNothingOfTheCamera(csv);
    await w.close(t);
  });

  testWidgets('without a followed mark there is no table to pick', (t) async {
    final (w, _) = await open(t, isFollowed: false);
    await export(t, w, ExportFormat.png);
    expect(offered, [ExportFormat.png, ExportFormat.jpeg, ExportFormat.pdf]);
    await w.close(t);
  });
}
