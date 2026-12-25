// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Image files made in code, and what counts the decoded ones.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_test_support.dart';

/// A color for each pixel.
typedef Paper = ui.Color Function(int x, int y);

const ui.Color red = ui.Color(0xFFFF0000);
const ui.Color green = ui.Color(0xFF00FF00);
const ui.Color blue = ui.Color(0xFF0000FF);
const ui.Color white = ui.Color(0xFFFFFFFF);

/// Red, green, blue and white, from the top left quarter clockwise.
Paper quarters(int width, int height) =>
    (x, y) => switch ((x * 2 < width, y * 2 < height)) {
      (true, true) => red,
      (false, true) => green,
      (false, false) => blue,
      (true, false) => white,
    };

/// A scan of a plan of 10.5 by 6 meters: black walls on white paper.
Uint8List scanOfFlat() => pngOf(1050, 600, (x, y) {
  bool on(num at, num line) => (at - line).abs() < 8;
  final isWall = on(x, 12) || on(x, 505) || on(x, 846) || on(y, 12) || on(y, 588) || (x > 505 && x < 846 && on(y, 340));
  return isWall ? const ui.Color(0xFF101010) : (x + y) % 97 == 0 ? const ui.Color(0xFFD8D8D0) : white;
});

/// A dark photo of the same size, brown to blue.
Uint8List darkPhoto() => pngOf(
  1050,
  600,
  (x, y) => ui.Color.fromARGB(255, 60 - x ~/ 30 + ((x ~/ 40 + y ~/ 40).isEven ? 3 : 0), 35 + y ~/ 40, 20 + x ~/ 25),
);

int _byte(double channel) => (channel * 255).round();

/// A PNG file.
Uint8List pngOf(int width, int height, [Paper? paper]) {
  final color = paper ?? quarters(width, height);
  final rows = BytesBuilder();
  for (var y = 0; y < height; y++) {
    rows.addByte(0);
    for (var x = 0; x < width; x++) {
      final at = color(x, y);
      rows.add([_byte(at.r), _byte(at.g), _byte(at.b)]);
    }
  }
  return _png(width, height, depth: 8, color: 2, rows: rows.takeBytes());
}

/// A white PNG with one bit for a pixel: 100 megapixels are 12 KB. With
/// [isEmpty] it has the size in its header only.
Uint8List hugePng(int width, int height, {bool isEmpty = false}) => _png(
  width,
  height,
  depth: 1,
  color: 0,
  rows: isEmpty ? Uint8List(1) : (Uint8List(((width + 7) ~/ 8 + 1) * height)),
);

Uint8List _png(int width, int height, {required int depth, required int color, required Uint8List rows}) {
  final file = BytesBuilder()..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String name, List<int> data) {
    final body = [...ascii.encode(name), ...data];
    file
      ..add(_uint32(data.length))
      ..add(body)
      ..add(_uint32(_crc(body)));
  }

  chunk('IHDR', [..._uint32(width), ..._uint32(height), depth, color, 0, 0, 0]);
  chunk('IDAT', zlib.encode(rows));
  chunk('IEND', const []);
  return file.takeBytes();
}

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

/// A GIF of 4 by 3 pixels with two frames: a red one, then a blue one.
Uint8List movingGif() => Uint8List.fromList([
  ...ascii.encode('GIF89a'), 4, 0, 3, 0, 0x91, 0, 0, //
  255, 0, 0, 0, 0, 255, 255, 255, 255, 0, 0, 0,
  for (final color in [0, 1]) ...[
    0x21, 0xF9, 4, 4, 50, 0, 0, 0, //
    0x2C, 0, 0, 0, 0, 4, 0, 3, 0, 0,
    ..._lzw(List.filled(12, color)),
  ],
  0x3B,
]);

// Codes of three bits, with a new table before they would need four.
List<int> _lzw(List<int> pixels) {
  final codes = [
    for (final (i, pixel) in pixels.indexed) ...[if (i.isEven) 4, pixel],
    5,
  ];
  var bits = 0, count = 0;
  final bytes = <int>[];
  for (final code in codes) {
    bits |= code << count;
    count += 3;
    while (count >= 8) {
      bytes.add(bits & 0xFF);
      bits >>= 8;
      count -= 8;
    }
  }
  if (count > 0) bytes.add(bits);
  return [2, bytes.length, ...bytes, 0];
}

/// A gray JPEG of 16 by 8 pixels as it is stored, black to the left and white
/// to the right, that says to turn it clockwise: 8 by 16, black on top.
Uint8List turnedJpeg() {
  List<int> segment(int marker, List<int> data) => [0xFF, marker, ..._uint32(data.length + 2).sublist(2), ...data];
  // The sizes 0 to 11 have a code of four bits each, and the end of a block is
  // the only other code, of one bit.
  final bits = StringBuffer();
  var last = 0;
  for (final level in [-1016, 1016]) {
    final step = level - last, size = step.abs().bitLength;
    bits
      ..write(size.toRadixString(2).padLeft(4, '0'))
      ..write((step < 0 ? step + (1 << size) - 1 : step).toRadixString(2).padLeft(size, '0'))
      ..write('0');
    last = level;
  }
  while (bits.length % 8 != 0) {
    bits.write('1');
  }
  final scan = [for (var i = 0; i < bits.length; i += 8) int.parse('$bits'.substring(i, i + 8), radix: 2)];
  return Uint8List.fromList([
    0xFF, 0xD8, //
    ...segment(0xE1, [
      ...ascii.encode('Exif'), 0, 0, ...ascii.encode('MM'), 0, 42, 0, 0, 0, 8, //
      0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 6, 0, 0, 0, 0, 0, 0,
    ]),
    ...segment(0xDB, [0, ...List.filled(64, 1)]),
    ...segment(0xC0, [8, 0, 8, 0, 16, 1, 1, 0x11, 0]),
    ...segment(0xC4, [0, 0, 0, 0, 12, ...List.filled(12, 0), for (var i = 0; i < 12; i++) i]),
    ...segment(0xC4, [0x10, 1, ...List.filled(15, 0), 0]),
    ...segment(0xDA, [1, 1, 0, 0, 63, 0]),
    for (final byte in scan) ...[byte, if (byte == 0xFF) 0],
    0xFF, 0xD9,
  ]);
}

/// The file of an image as a plan holds it: in the folder, or embedded.
Map<String, Object?> fileOf(Uint8List bytes, {String name = 'scan.png', bool embedded = false}) => {
  'name': name,
  'size': bytes.length,
  'hash': contentHash(bytes),
  if (embedded) 'data': base64Encode(bytes) else 'file': fileNameOf(bytes, name),
};

String fileNameOf(Uint8List bytes, [String name = 'scan.png']) =>
    attachmentFileName(contentHash(bytes), normalizedExtension(name));

/// [tracing] with the file of [bytes].
Map<String, Object?> tracingOf(Uint8List bytes, {bool embedded = false, Map<String, Object?> more = const {}}) => {
  ...tracing(more: more),
  'file': fileOf(bytes, embedded: embedded),
};

/// Counts the images that are decoded and freed, until the test ends. Freeing
/// one twice throws by itself.
final class DecodedImages {
  DecodedImages() {
    ui.Image.onCreate = (image) {
      made++;
      alive.add(image);
    };
    ui.Image.onDispose = alive.remove;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
  }

  int made = 0;
  final Set<ui.Image> alive = Set.identity();
}

/// The color [image] has at ([x], [y]).
Future<ui.Color> colorAt(ui.Image image, num x, num y) async {
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
  final at = (y.floor() * image.width + x.floor()) * 4;
  return ui.Color.fromARGB(data.getUint8(at + 3), data.getUint8(at), data.getUint8(at + 1), data.getUint8(at + 2));
}

/// Lets files and pictures load, which take real time, until no plan on the
/// screen waits for one.
Future<void> loadFiles(WidgetTester t) async {
  final plans = find.byType(PlanBoxView, skipOffstage: false);
  bool isBusy() => t.stateList<PlanBoxViewState>(plans).any((plan) => plan.image.isBusy);
  for (var i = 0; i < 4 || (isBusy() && i < 2000); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump();
  }
  // What the last pump finished.
  await t.pump();
}

Matcher nearColor(ui.Color color, [int most = 24]) => predicate<ui.Color>(
  (other) =>
      (other.r - color.r).abs() * 255 <= most &&
      (other.g - color.g).abs() * 255 <= most &&
      (other.b - color.b).abs() * 255 <= most,
  'is about $color',
);
