// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Picture files made in code, and what counts the decoded ones.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';

List<int> _uint32(int value) => (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
List<int> _uint16(int value) => (ByteData(2)..setUint16(0, value)).buffer.asUint8List();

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

/// A gray PNG of one shade, so files of other shades differ. With one bit for
/// each pixel 100 megapixels are 12 KB. With [isEmpty] only the header has the
/// size, and nothing can be decoded. [padding] bytes that no reader looks at
/// make the file larger, and [taken] is its own date.
Uint8List pngOf(int width, int height, {int shade = 0, bool isEmpty = false, int padding = 0, String? taken}) {
  final file = BytesBuilder()..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String name, List<int> data, {bool checked = true}) {
    file
      ..add(_uint32(data.length))
      ..add(ascii.encode(name))
      ..add(data)
      ..add(_uint32(checked ? _crc([...ascii.encode(name), ...data]) : 0));
  }

  final row = 1 + (width + 7) ~/ 8;
  final rows = Uint8List(isEmpty ? 1 : row * height);
  chunk('IHDR', [..._uint32(width), ..._uint32(height), 1, 3, 0, 0, 0]);
  chunk('PLTE', [shade, shade, shade, 255, 255, 255]);
  if (taken != null) chunk('eXIf', _dateExif(taken));
  chunk('IDAT', zlib.encode(rows));
  // The checksum of what no reader looks at would only take time.
  if (padding > 0) chunk('paDd', Uint8List(padding), checked: false);
  chunk('IEND', const []);
  return file.takeBytes();
}

/// A TIFF block with [date], such as `2026:05:01 10:30:00`, as its time.
List<int> _dateExif(String date) => [
  ...ascii.encode('MM'), 0, 42, ..._uint32(8), //
  0, 1, 0x01, 0x32, 0, 2, ..._uint32(20), ..._uint32(26), ..._uint32(0),
  ...ascii.encode(date), 0,
];

/// A gray JPEG of blocks of 8 by 8 pixels, [columns] of them in a row, that
/// says how it is to be turned: [orientation] is EXIF's, 1 to 8.
Uint8List jpegOf(List<int> levels, {required int columns, int orientation = 1, int block = 1}) {
  final rows = levels.length ~/ columns;
  List<int> segment(int marker, List<int> data) => [0xFF, marker, ..._uint16(data.length + 2), ...data];
  // The sizes 0 to 11 have a code of four bits each, and the end of a block is
  // the only other code, of one bit.
  final bits = StringBuffer();
  var last = 0;
  for (var y = 0; y < rows * block; y++) {
    for (var x = 0; x < columns * block; x++) {
      final level = (levels[y ~/ block * columns + x ~/ block] - 128) * 8;
      final step = level - last, size = step.abs().bitLength;
      bits.write(size.toRadixString(2).padLeft(4, '0'));
      if (size > 0) bits.write((step < 0 ? step + (1 << size) - 1 : step).toRadixString(2).padLeft(size, '0'));
      bits.write('0');
      last = level;
    }
  }
  while (bits.length % 8 != 0) {
    bits.write('1');
  }
  final text = '$bits';
  final scan = [for (var i = 0; i < text.length; i += 8) int.parse(text.substring(i, i + 8), radix: 2)];
  return Uint8List.fromList([
    0xFF, 0xD8, //
    ...segment(0xE1, [
      ...ascii.encode('Exif'), 0, 0, ...ascii.encode('MM'), 0, 42, 0, 0, 0, 8, //
      0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0, 0, 0, 0, 0,
    ]),
    ...segment(0xDB, [0, ...List.filled(64, 1)]),
    ...segment(0xC0, [8, ..._uint16(rows * block * 8), ..._uint16(columns * block * 8), 1, 1, 0x11, 0]),
    ...segment(0xC4, [0, 0, 0, 0, 12, ...List.filled(12, 0), for (var i = 0; i < 12; i++) i]),
    ...segment(0xC4, [0x10, 1, ...List.filled(15, 0), 0]),
    ...segment(0xDA, [1, 1, 0, 0, 63, 0]),
    for (final byte in scan) ...[byte, if (byte == 0xFF) 0],
    0xFF, 0xD9,
  ]);
}

/// The gray at the middle of each cell of a grid laid over [image].
Future<List<int>> graysOf(ui.Image image, {required int columns, required int rows}) async {
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
  return [
    for (var y = 0; y < rows; y++)
      for (var x = 0; x < columns; x++)
        data.getUint8(
          ((2 * y + 1) * image.height ~/ (2 * rows) * image.width + (2 * x + 1) * image.width ~/ (2 * columns)) * 4,
        ),
  ];
}

/// Counts the images that are decoded and freed, until the test ends. Freeing
/// one twice throws by itself.
final class DecodedImages {
  DecodedImages() {
    ui.Image.onCreate = (image) {
      made++;
      alive.add(image);
      onMade?.call();
    };
    ui.Image.onDispose = alive.remove;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
  }

  int made = 0;
  final Set<ui.Image> alive = Set.identity();
  void Function()? onMade;
}

String fileNameOf(Uint8List bytes) => attachmentFileName(contentHash(bytes), 'png');

/// The stored photo with [bytes] as its file.
Map<String, Object?> pictureJson(String id, Uint8List bytes, {bool embedded = false, String? name}) => {
  'id': id,
  'file': {
    'name': name ?? '$id.png',
    'size': bytes.length,
    'hash': contentHash(bytes),
    if (embedded) 'data': base64Encode(bytes) else 'file': fileNameOf(bytes),
  },
  'width': 400,
  'height': 300,
};

Photo pictureOf(String id, Uint8List bytes, {bool embedded = false}) =>
    boxOf(photos: [pictureJson(id, bytes, embedded: embedded)]).photos.single;

/// An [AttachmentStore] that keeps the page's folder in memory.
class MemoryStore extends ChangeNotifier implements AttachmentStore {
  @override
  AttachmentStorage storage = AttachmentStorage.folder;

  final Map<String, Uint8List> folder = {};
  final List<String> notices = [];

  int reads = 0;
  bool fails = false;
  int puts = 0;

  /// Holds what they are called for until completed.
  Completer<void>? readGate;
  Completer<void>? putGate;
  Completer<void>? pickGate;

  /// Throws for the bytes it doesn't store.
  void Function(Uint8List bytes)? onPut;

  int picks = 0;
  List<IncomingFile> toPick = const [];

  @override
  Directory get cacheDirectory => throw StateError('Nothing is written to the display cache.');

  @override
  Listenable get changes => this;

  /// [bytes] arrive in the folder, under the name of [as].
  void arrive(Uint8List bytes, {Uint8List? as}) {
    folder[fileNameOf(as ?? bytes)] = bytes;
    notifyListeners();
  }

  void tell() => notifyListeners();

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    puts++;
    await putGate?.future;
    onPut?.call(bytes);
    final hash = contentHash(bytes), name = attachmentFileName(hash, extension);
    final wantsEmbedded = (storage ?? this.storage) == AttachmentStorage.embedded;
    final isEmbedded = wantsEmbedded && canEmbed(bytes);
    if (wantsEmbedded && !isEmbedded) notices.add('Files over 5 MB are kept in the folder.');
    if (!isEmbedded) folder[name] = bytes;
    return StoredAttachment(hash: hash, fileName: name, embedded: isEmbedded ? bytes : null);
  }

  @override
  Future<Uint8List?> read(String fileName) async {
    reads++;
    if (fails) throw const FileSystemException('The folder is away');
    final bytes = folder[fileName];
    await readGate?.future;
    return bytes;
  }

  @override
  bool exists(String fileName) => folder.containsKey(fileName);

  @override
  void notify(String message) => notices.add(message);

  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) => throw UnimplementedError();

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async {
    expect(imagesOnly, isTrue);
    picks++;
    await pickGate?.future;
    return toPick;
  }
}

/// A [MemoryStore] that checks files as the app's does: a damaged one is set
/// aside, which is a change of the folder too.
class CheckingStore extends MemoryStore implements PageFolderAttachmentStore {
  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) async {
    final bytes = await read(fileName);
    if (bytes == null || bytes.length < size) return const VerifiedAttachment(AttachmentState.syncing);
    if (contentHash(bytes) == fileName.split('.').first) return VerifiedAttachment(AttachmentState.ok, bytes: bytes);
    folder.remove(fileName);
    notifyListeners();
    return const VerifiedAttachment(AttachmentState.damaged, keptAs: 'kept');
  }

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) => readVerified(fileName, size: size);

  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) =>
      readVerified(fileName, size: size);

  @override
  Future<StoredAttachment> putInPageFolder(Uint8List bytes, {required String extension, AttachmentStorage? storage}) =>
      put(bytes, extension: extension, storage: storage);
}

/// Waits, in real time, until [isDone].
Future<void> until(bool Function() isDone, [String what = 'it']) async {
  final watch = Stopwatch()..start();
  while (!isDone()) {
    if (watch.elapsed > const Duration(seconds: 30)) fail('$what never came');
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

/// A GIF with a frame of one color for each of [frames], 0xRRGGBB.
Uint8List gifOf(int width, int height, List<int> frames) => Uint8List.fromList([
  ...ascii.encode('GIF89a'),
  ..._little(width, 2),
  ..._little(height, 2),
  0,
  0,
  0,
  for (final color in frames) ...[
    0x21, 0xF9, 4, 4, 50, 0, 0, 0, //
    0x2C, 0, 0, 0, 0, ..._little(width, 2), ..._little(height, 2), 0x81,
    for (var i = 0; i < 4; i++) ..._little(color, 3).reversed,
    ..._runLzw(width * height),
  ],
  0x3B,
]);

List<int> _little(int value, int bytes) => [for (var i = 0; i < bytes; i++) value >> (8 * i) & 0xFF];

/// [count] pixels of color 0: each code stands for one pixel more than the one
/// before it.
List<int> _runLzw(int count) {
  final data = _Bits();
  var left = count;
  while (left > 0) {
    var width = 3, next = 6;
    data.add(4, width);
    // The code for `run` pixels is `run + 4`, but 0 for one.
    for (var run = 1; left > 0 && next < 4096; run++) {
      final pixels = run < left ? run : left;
      data.add(pixels == 1 ? 0 : pixels + 4, width);
      left -= pixels;
      if (run > 1) next++;
      if (next == 1 << width && width < 12) width++;
    }
    if (left == 0) data.add(5, width);
  }
  final bytes = data.take();
  return [
    2,
    for (var at = 0; at < bytes.length; at += 255) ...[
      bytes.length - at < 255 ? bytes.length - at : 255,
      ...bytes.skip(at).take(255),
    ],
    0,
  ];
}

/// Bits, the lowest first.
final class _Bits {
  final BytesBuilder _bytes = BytesBuilder();
  int _held = 0;
  int _count = 0;

  void add(int value, int bits) {
    _held |= value << _count;
    _count += bits;
    while (_count >= 8) {
      _bytes.addByte(_held & 0xFF);
      _held >>= 8;
      _count -= 8;
    }
  }

  Uint8List take() {
    if (_count > 0) _bytes.addByte(_held);
    return _bytes.takeBytes();
  }
}

/// A WebP with a frame of one color for each of [frames], 0xRRGGBB; one frame is
/// a still one. [orientation] is EXIF's.
Uint8List webpOf(int width, int height, List<int> frames, {int? orientation}) {
  List<int> chunk(String name, List<int> data) => [
    ...ascii.encode(name),
    ..._little(data.length, 4),
    ...data,
    if (data.length.isOdd) 0,
  ];
  // Lossless, and every code has one symbol, so a pixel takes no bits.
  List<int> picture(int color) {
    final bits = _Bits()
      ..add(0x2F, 8)
      ..add(width - 1, 14)
      ..add(height - 1, 14)
      // No alpha, version 0; no transform, no color cache, one set of codes.
      ..add(0, 4)
      ..add(0, 3);
    for (final symbol in [color >> 8 & 0xFF, color >> 16, color & 0xFF, 0xFF, 0]) {
      bits
        ..add(5, 3)
        ..add(symbol, 8);
    }
    return chunk('VP8L', bits.take());
  }

  final isExtended = frames.length > 1 || orientation != null;
  final size = [..._little(width - 1, 3), ..._little(height - 1, 3)];
  final body = [
    ...ascii.encode('WEBP'),
    if (isExtended) ...chunk('VP8X', [(frames.length > 1 ? 2 : 0) | (orientation == null ? 0 : 8), 0, 0, 0, ...size]),
    if (frames.length > 1) ...[
      ...chunk('ANIM', [0, 0, 0, 0, 0, 0]),
      for (final color in frames) ...chunk('ANMF', [0, 0, 0, 0, 0, 0, ...size, 50, 0, 0, 2, ...picture(color)]),
    ] else
      ...picture(frames.single),
    if (orientation != null)
      ...chunk('EXIF', [
        ...ascii.encode('MM'),
        0,
        42,
        0,
        0,
        0,
        8,
        0,
        1,
        1,
        0x12,
        0,
        3,
        0,
        0,
        0,
        1,
        0,
        orientation,
        0,
        0,
        0,
        0,
        0,
        0,
      ]),
  ];
  return Uint8List.fromList([...ascii.encode('RIFF'), ..._little(body.length, 4), ...body]);
}

/// A BMP of one color, 0xRRGGBB.
Uint8List bmpOf(int width, int height, int color) {
  final row = (width * 3 + 3) ~/ 4 * 4, pixels = Uint8List(row * height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      pixels.setAll(y * row + x * 3, _little(color, 3));
    }
  }
  return Uint8List.fromList([
    ...ascii.encode('BM'), ..._little(54 + pixels.length, 4), 0, 0, 0, 0, 54, 0, 0, 0, //
    40, 0, 0, 0, ..._little(width, 4), ..._little(height, 4), 1, 0, 24, 0, ...List.filled(24, 0),
    ...pixels,
  ]);
}

/// The color in the middle of [image], 0xRRGGBB.
Future<int> middleOf(ui.Image image) async {
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
  return data.getUint32((image.height ~/ 2 * image.width + image.width ~/ 2) * 4) >> 8;
}
