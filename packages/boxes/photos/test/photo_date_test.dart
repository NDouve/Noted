// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_box_photos/src/model/photo_date.dart' show readPhotoDateFrom;

const String taken = '2026:05:01 10:30:00';
const String scanned = '2026:06:02 11:31:01';
const String saved = '2026:07:03 12:32:02';

List<int> number(int value, int size, {bool little = false}) {
  final bytes = [for (var i = size - 1; i >= 0; i--) (value ~/ (1 << (8 * i))) % 256];
  return little ? bytes.reversed.toList() : bytes;
}

/// An entry of a list: its value is [value], or a text put in the data area.
typedef Entry = ({int tag, int type, int? count, Object value});

Entry text(int tag, String value, {int type = 2, int? count}) => (tag: tag, type: type, count: count, value: value);
Entry long(int tag, int value, {int type = 4, int count = 1}) => (tag: tag, type: type, count: count, value: value);

/// Where the lists of [tiff] are.
const int mainAt = 8;
const int exifAt = 200;
const int gpsAt = 400;
const int textsAt = 600;

/// A TIFF block with its lists at fixed places, and the texts after them.
Uint8List tiff({
  List<Entry> main = const [],
  List<Entry>? exif,
  List<int> gps = const [],
  bool little = false,
  int magic = 42,
  int start = mainAt,
}) {
  final bytes = Uint8List(1000);
  var free = textsAt;
  void put(int at, List<int> what) => bytes.setAll(at, what);
  void list(int at, List<Entry> entries) {
    put(at, number(entries.length, 2, little: little));
    for (final (index, entry) in entries.indexed) {
      final to = at + 2 + index * 12;
      final value = entry.value;
      put(to, number(entry.tag, 2, little: little));
      put(to + 2, number(entry.type, 2, little: little));
      put(to + 4, number(entry.count ?? (value as String).length + 1, 4, little: little));
      put(to + 8, number(value is int ? value : free, 4, little: little));
      if (value is String) {
        put(free, latin1.encode(value));
        free += value.length + 1;
      }
    }
  }

  put(0, latin1.encode(little ? 'II' : 'MM'));
  put(2, number(magic, 2, little: little));
  put(4, number(start, 4, little: little));
  list(mainAt, [...main, if (exif != null) long(0x8769, exifAt)]);
  if (exif != null) list(exifAt, exif);
  put(gpsAt, gps);
  return bytes;
}

Uint8List goodTiff({bool little = false}) =>
    tiff(little: little, main: [text(0x0132, saved)], exif: [text(0x9003, taken), text(0x9004, scanned)]);

Uint8List jpeg(List<int> exif, {List<int> before = const []}) => Uint8List.fromList([
  0xff, 0xd8, //
  0xff, 0xe0, 0, 4, 1, 2,
  ...before,
  0xff, 0xe1, ...number(exif.length + 8, 2), ...latin1.encode('Exif\u0000\u0000'), ...exif,
  0xff, 0xda, 0, 2, 5, 6, 7, 0xff, 0xd9,
]);

List<int> chunk(String type, List<int> data) => [
  ...number(data.length, 4),
  ...latin1.encode(type),
  ...data,
  0, 0, 0, 0, //
];

Uint8List png(List<int> exif, {List<int> before = const []}) => Uint8List.fromList([
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
  ...chunk('IHDR', List.filled(13, 1)),
  ...before,
  ...chunk('eXIf', exif),
  ...chunk('IEND', const []),
]);

List<int> riffChunk(String type, List<int> data) => [
  ...latin1.encode(type),
  ...number(data.length, 4, little: true),
  ...data,
  if (data.length.isOdd) 0,
];

Uint8List webp(List<int> exif, {List<int> before = const []}) {
  final chunks = [
    ...latin1.encode('WEBP'),
    ...riffChunk('VP8 ', const [1, 2, 3]),
    ...before,
    ...riffChunk('EXIF', exif),
  ];
  return Uint8List.fromList([...latin1.encode('RIFF'), ...number(chunks.length, 4, little: true), ...chunks]);
}

final Map<String, Uint8List Function(List<int> exif)> containers = {'JPEG': jpeg, 'PNG': png, 'WebP': webp};

/// What a TIFF block in a JPEG says.
String? dateIn(Uint8List exif) => readPhotoDate(jpeg(exif))?.json;

void main() {
  containers.forEach((name, wrap) {
    test('$name: the date in both byte orders', () {
      for (final little in [false, true]) {
        expect(readPhotoDate(wrap(goodTiff(little: little)))?.json, '2026-05-01T10:30:00');
      }
    });

    test('$name: cut anywhere, it gives the date or nothing, and never throws', () {
      final exif = goodTiff(), file = wrap(exif);
      final dates = <String>{};
      // The last byte of the text and what the container puts after the block.
      final whole = file.length - {'JPEG': 9, 'PNG': 12, 'WebP': 0}[name]!;
      for (var length = 0; length < file.length; length++) {
        final date = readPhotoDate(Uint8List.sublistView(file, 0, length));
        if (length < whole) expect(date, isNull, reason: 'cut to $length');
        dates.add('${date?.json}');
      }
      expect(dates, name == 'WebP' ? {'null'} : {'null', '2026-05-01T10:30:00'});
    });

    test('$name: any byte changed never throws', () {
      final file = wrap(goodTiff(little: true));
      for (var at = 0; at < file.length; at++) {
        for (final value in const [0, 1, 0x7f, 0xff]) {
          final old = file[at];
          file[at] = value;
          readPhotoDate(file);
          file[at] = old;
        }
      }
    });

    test('$name: the block itself cut, in a whole file', () {
      final exif = goodTiff();
      for (var length = 0; length < exif.length; length++) {
        final date = readPhotoDate(wrap(exif.sublist(0, length)));
        expect(date?.json, length >= textsAt + 40 ? '2026-05-01T10:30:00' : isNull, reason: 'cut to $length');
      }
    });
  });

  test('a part that ends before it starts, and a WebP date after the file\'s own end', () {
    expect(readPhotoDate(jpeg(goodTiff(), before: const [0xff, 0xe2, 0, 0])), isNull);
    expect(readPhotoDate(jpeg(goodTiff(), before: const [0xff, 0xe2, 0, 1])), isNull);
    final file = webp(goodTiff());
    expect(readPhotoDate(file), isNotNull);
    file.setAll(4, number(file.length - 8 - 2, 4, little: true));
    expect(readPhotoDate(file), isNull);
  });

  test('other files and none at all', () {
    expect(readPhotoDate(Uint8List(0)), isNull);
    expect(readPhotoDate(latin1.encode('GIF89a')), isNull);
    expect(readPhotoDate(latin1.encode('RIFF1234WAVE')), isNull);
    expect(readPhotoDate(goodTiff()), isNull);
  });

  test('a WebP block with the JPEG mark in front', () {
    expect(readPhotoDate(webp([...latin1.encode('Exif\u0000\u0000'), ...goodTiff()]))?.day, '2026-05-01');
  });

  test('taken comes before scanned, and scanned before saved', () {
    final all = [text(0x9004, scanned), text(0x9003, taken)];
    expect(dateIn(tiff(main: [text(0x0132, saved)], exif: all)), '2026-05-01T10:30:00');
    expect(dateIn(tiff(main: [text(0x0132, saved)], exif: [all.first])), '2026-06-02T11:31:01');
    expect(dateIn(tiff(main: [text(0x0132, saved)], exif: const [])), '2026-07-03T12:32:02');
    expect(dateIn(tiff(main: [text(0x0132, saved)])), '2026-07-03T12:32:02');
    expect(dateIn(tiff(main: [text(0x9003, taken)])), isNull, reason: 'only in its own list');
    expect(dateIn(tiff()), isNull);
  });

  test('all zeros, impossible and out of range are no date', () {
    for (final date in [
      '0000:00:00 00:00:00', '    :  :     :  :  ', '2026:02:29 10:00:00', '2026:13:01 10:00:00', //
      '2026:05:01 24:00:00', '2026:05:01 10:60:00', '2026:05:01 10:00:60', '1799:12:31 10:00:00', '2026-05-01 10:00:00',
      '2026:05:01T10:00:00',
    ]) {
      expect(date, hasLength(19));
      expect(dateIn(tiff(exif: [text(0x9003, date)])), isNull, reason: date);
      expect(dateIn(tiff(exif: [text(0x9003, date), text(0x9004, scanned)])), '2026-06-02T11:31:01', reason: date);
    }
    expect(dateIn(tiff(exif: [text(0x9003, '1800:01:01 00:00:00')])), '1800-01-01T00:00:00');
  });

  test('a wrong block, list or entry gives nothing', () {
    final fine = [text(0x9003, taken)];
    final cases = <String, Uint8List>{
      'the magic number': tiff(exif: fine, magic: 43),
      'a list in the header': tiff(exif: fine, start: 4),
      'a list past the end': tiff(exif: fine, start: 1000),
      'a list far past the end': tiff(exif: fine, start: 0xffffffff),
      'a date past the end': tiff(exif: [(tag: 0x9003, type: 2, count: 20, value: 990)]),
      'a date far past the end': tiff(exif: [(tag: 0x9003, type: 2, count: 20, value: 0xffffffff)]),
      'a huge count': tiff(exif: [text(0x9003, taken, count: 0xffffffff)]),
      'a short count': tiff(exif: [text(0x9003, taken, count: 18)]),
      'another type': tiff(exif: [text(0x9003, taken, type: 7)]),
      'a pointer past the end': tiff(main: [text(0x0132, saved), long(0x8769, 0xfffffff0)]),
      'a pointer of another type': tiff(main: [text(0x0132, saved), long(0x8769, exifAt, type: 3)]),
      'two pointers in one': tiff(main: [text(0x0132, saved), long(0x8769, exifAt, count: 2)]),
      'a pointer to its own list': tiff(main: [text(0x0132, saved), long(0x8769, mainAt)]),
    };
    cases.forEach((name, exif) => expect(dateIn(exif), isNull, reason: name));
  });

  test('a list can\'t start in the header, even one that could be read', () {
    Uint8List block(int start) => Uint8List.fromList([
      ...latin1.encode('MM'), ...number(42, 2), ...number(start, 4), if (start == 8) ...number(6, 2), //
      ...number(0x0132, 2),
      ...number(2, 2),
      ...number(20, 4),
      ...number(82, 4),
      ...List.filled(start == 8 ? 60 : 62, 0),
      ...latin1.encode(saved), 0, 0,
    ]);
    expect(dateIn(block(8)), '2026-07-03T12:32:02');
    expect(dateIn(block(6)), isNull);
  });

  test('a list has up to 256 entries', () {
    Uint8List block(int entries) => Uint8List.fromList([
      ...latin1.encode('MM'), ...number(42, 2), ...number(8, 4), ...number(entries, 2), //
      for (var i = 0; i < entries; i++) ...[
        ...number(i == entries - 1 ? 0x0132 : 1, 2),
        ...number(2, 2),
        ...number(20, 4),
        ...number(10 + entries * 12, 4),
      ],
      ...latin1.encode(saved), 0,
    ]);
    expect(dateIn(block(256)), '2026-07-03T12:32:02');
    expect(dateIn(block(257)), isNull);
  });

  test('a file has up to 200 parts before its date', () {
    // With the one part every file starts with.
    List<int> times(int count, List<int> part) => [for (var i = 0; i < count; i++) ...part];
    final good = goodTiff();
    for (final (name, make) in <(String, Uint8List Function(int))>[
      ('JPEG', (count) => jpeg(good, before: times(count, const [0xff, 0xe2, 0, 2]))),
      ('JPEG with filling', (count) => jpeg(good, before: times(count, const [0xff]))),
      ('JPEG with bare markers', (count) => jpeg(good, before: times(count, const [0xff, 0xd0]))),
      ('PNG', (count) => png(good, before: times(count, chunk('IDAT', const [])))),
      ('WebP', (count) => webp(good, before: times(count, riffChunk('ABCD', const [])))),
    ]) {
      expect(readPhotoDate(make(198)), isNotNull, reason: name);
      expect(readPhotoDate(make(199)), isNull, reason: name);
      expect(readPhotoDate(make(5000)), isNull, reason: name);
    }
  });

  test('up to 64 KB of data', () {
    Uint8List block(int length) => Uint8List(length)..setAll(0, goodTiff());
    for (final wrap in [png, webp]) {
      expect(readPhotoDate(wrap(block(64 * 1024))), isNotNull);
      expect(readPhotoDate(wrap(block(64 * 1024 + 1))), isNull);
    }
  });

  group('where the photo was taken is never read:', () {
    /// Reads [exif] as a JPEG that fails the test when it is asked for a byte
    /// from [from] up to [to] of the block.
    String? trapped(Uint8List exif, List<(int from, int to)> traps) {
      final file = jpeg(exif), start = 2 + 6 + 10;
      expect(file[start], exif[0]);
      return readPhotoDateFrom(file.length, (offset) {
        for (final (from, to) in traps) {
          if (offset - start >= from && offset - start < to) throw StateError('Read ${offset - start}');
        }
        return file[offset];
      })?.json;
    }

    for (final (name, place) in [
      ('its own list', gpsAt),
      ('past the end', 0xfffffff0),
      ('the first list again', mainAt),
      ('the date list', exifAt),
    ]) {
      test('a pointer to $name', () {
        final exif = tiff(
          main: [text(0x0132, saved), long(0x8825, place)],
          exif: [text(0x9003, taken)],
          gps: List.filled(200, 0xff),
        );
        // The list, and all of the entry but its tag.
        const entry = mainAt + 2 + 12;
        expect(trapped(exif, [(gpsAt, textsAt), (entry + 2, entry + 12)]), '2026-05-01T10:30:00');
      });
    }

    test('nor any other tag\'s value, the list after the first, or the texts that aren\'t needed', () {
      final exif = tiff(
        main: [text(0x010f, 'Some maker'), text(0x0132, saved)],
        exif: [text(0x927c, 'Notes'), text(0x9003, taken)],
      );
      const maker = mainAt + 2, notes = exifAt + 2, next = mainAt + 2 + 3 * 12;
      expect(
        trapped(exif, [
          (maker + 2, maker + 12), //
          (notes + 2, notes + 12),
          (next, next + 4),
          (gpsAt, textsAt),
          (textsAt, textsAt + 11 + 20 + 6),
        ]),
        '2026-05-01T10:30:00',
      );
    });

    test('the trap works', () {
      expect(() => trapped(goodTiff(), [(textsAt, textsAt + 100)]), throwsStateError);
    });
  });

  test('a stored date: its two forms only, a real one, from 1800 to 9999', () {
    for (final good in ['1800-01-01', '9999-12-31', '2024-02-29', '2026-05-01T00:00:00', '2026-05-01T23:59:59']) {
      expect(PhotoDate.tryParse(good)?.json, good);
    }
    for (final bad in <Object?>[
      null, 1, '', '2026-5-1', '2026-05-01T10:30', '2026-05-01 10:30:00', '2026-05-01T10:30:00Z', '1799-12-31', //
      '2026-04-31', '2023-02-29', '2026-00-01', '2026-01-00', '2026-05-01T10:60:00', '2026-05-01\n', '10000-01-01',
    ]) {
      expect(PhotoDate.tryParse(bad), isNull, reason: '$bad');
    }
  });

  test('a typed date', () {
    expect(PhotoDate.parseTyped(' 2026-5-1 ')?.json, '2026-05-01');
    expect(PhotoDate.parseTyped('2026-05-01 9:05')?.json, '2026-05-01T09:05:00');
    expect(PhotoDate.parseTyped('2026-05-01T09:05:07')?.json, '2026-05-01T09:05:07');
    for (final bad in ['', 'May', '1/5/2026', '2026-02-30', '2026-05-01 25:00', '2026-05', '26-05-01']) {
      expect(PhotoDate.parseTyped(bad), isNull, reason: bad);
    }
    final date = PhotoDate.of(2026, 5, 1, hour: 9, minute: 5)!;
    expect((date.text, date.day, date.hasTime), ('2026-05-01 09:05', '2026-05-01', true));
    expect((PhotoDate.of(2026, 5, 1)!.text, PhotoDate.of(2026, 5, 1)!.hasTime), ('2026-05-01', false));
  });
}
