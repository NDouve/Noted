// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/foreign_files.dart';

const ZipLimits _limits = ZipLimits(entryBytes: 1000, archiveBytes: 1000, entries: 3);

/// Where the records of [_archive] begin.
typedef _Places = ({int central, int extra, int record, int locator, int end});

/// A small zip64 archive of one stored entry, `a.txt`. With [wide] every 32-bit
/// field that can says to look in the zip64 records; without it none does.
/// [change] damages it.
Uint8List _archive({required bool wide, void Function(ByteData data, _Places at)? change}) {
  final name = utf8.encode('a.txt'), content = utf8.encode('hello');
  final central = 30 + name.length + content.length, extra = central + 46 + name.length;
  final record = extra + 28, locator = record + 56, end = locator + 20;
  final d = ByteData(end + 22);
  void u16(int at, int value) => d.setUint16(at, value, Endian.little);
  void u32(int at, int value) => d.setUint32(at, value, Endian.little);
  void u64(int at, int value) => u32(at, value);
  const none = 0xFFFFFFFF;
  u32(0, 0x04034b50);
  u32(central, 0x02014b50);
  for (final (at, offset) in [(0, 0), (central, 2)]) {
    u32(at + offset + 14, zipCrc32(content));
    u32(at + offset + 18, wide ? none : content.length);
    u32(at + offset + 22, wide ? none : content.length);
    u16(at + offset + 26, name.length);
  }
  u16(central + 30, 28);
  u32(central + 42, wide ? none : 0);
  d.buffer.asUint8List()
    ..setAll(30, name)
    ..setAll(35, content)
    ..setAll(central + 46, name);
  u16(extra, 1);
  u16(extra + 2, 24);
  u64(extra + 4, content.length);
  u64(extra + 12, content.length);
  u32(record, 0x06064b50);
  u64(record + 4, 44);
  u64(record + 24, 1);
  u64(record + 32, 1);
  u64(record + 40, record - central);
  u64(record + 48, central);
  u32(locator, 0x07064b50);
  u64(locator + 8, record);
  u32(locator + 16, 1);
  u32(end, 0x06054b50);
  u16(end + 8, wide ? 0xFFFF : 1);
  u16(end + 10, wide ? 0xFFFF : 1);
  u32(end + 12, wide ? none : record - central);
  u32(end + 16, wide ? none : central);
  change?.call(d, (central: central, extra: extra, record: record, locator: locator, end: end));
  return d.buffer.asUint8List();
}

String _read(Uint8List bytes) => utf8.decode(ZipReader(bytes, _limits, zip64: true).read('a.txt')!);

void main() {
  Matcher refuses(String text) => throwsA(isA<ImportException>().having((e) => e.reason, 'reason', contains(text)));

  test('a small zip64 archive is read when asked, and only then', () {
    for (final wide in [false, true]) {
      expect(_read(_archive(wide: wide)), 'hello');
      expect(ZipReader(_archive(wide: wide), _limits, zip64: true).entries.single.size, 5);
      expect(() => ZipReader(_archive(wide: wide), _limits), refuses('can’t be read'));
    }
  });

  test('without its records the highest values are refused, asked or not', () {
    final bytes = _archive(wide: true, change: (d, at) => d.setUint32(at.locator, 0));
    expect(() => ZipReader(bytes, _limits), refuses('can’t be read'));
    expect(() => _read(bytes), refuses('can’t be read'));
  });

  test('entries whose 32-bit fields are whole don’t need their extra field', () {
    expect(_read(_archive(wide: false, change: (d, at) => d.setUint32(at.extra + 4, 0xFFFFFFFF))), 'hello');
    expect(_read(_archive(wide: false, change: (d, at) => d.setUint16(at.extra, 0x9999))), 'hello');
  });

  test('an entry can ask for its zip64 field where the archive has no record', () {
    final bytes = _archive(
      wide: false,
      change: (d, at) => d
        ..setUint32(at.locator, 0)
        ..setUint32(at.central + 24, 0xFFFFFFFF),
    );
    expect(_read(bytes), 'hello');
    expect(() => ZipReader(bytes, _limits), refuses('can’t be read'));
  });

  test('two zip64 fields are refused, though each would do', () {
    Uint8List archive(int second) => _archive(
      wide: false,
      change: (d, at) => d
        ..setUint32(at.central + 24, 0xFFFFFFFF)
        ..setUint16(at.extra + 2, 8, Endian.little)
        ..setUint16(at.extra + 12, second, Endian.little)
        ..setUint16(at.extra + 14, 12, Endian.little)
        ..setUint32(at.extra + 16, 5, Endian.little),
    );
    expect(_read(archive(0x9999)), 'hello');
    expect(() => _read(archive(1)), refuses('can’t be read'));
  });

  test('only the values that are asked for are in the extra field', () {
    final bytes = _archive(
      wide: true,
      change: (d, at) {
        // The unpacked size is in the entry itself.
        d
          ..setUint32(at.central + 24, 5, Endian.little)
          ..setUint16(at.extra + 2, 16, Endian.little)
          ..setUint32(at.extra + 12, 0)
          // The rest is another field.
          ..setUint16(at.extra + 20, 0x9999, Endian.little)
          ..setUint16(at.extra + 22, 4, Endian.little);
      },
    );
    expect(_read(bytes), 'hello');
  });

  test('an archive over the caps is refused by its zip64 count', () {
    final bytes = _archive(
      wide: true,
      change: (d, at) => d
        ..setUint32(at.record + 24, 4, Endian.little)
        ..setUint32(at.record + 32, 4, Endian.little),
    );
    expect(() => _read(bytes), refuses('too many parts'));
  });

  test('records that aren’t well formed, agree or fit are refused', () {
    // The low and the high half of a 64-bit number, set to what is hostile.
    const huge = [(0, 0xFFFFFFFF), (0, 0x7FFFFFFF), (4, 1), (4, 0x7FFFFFFF), (4, 0x80000000), (4, 0xFFFFFFFF)];
    final cases = <(String, void Function(ByteData, _Places))>[
      for (final (name, at) in [
        ('size of the record', 4),
        ('entries here', 24),
        ('entries', 32),
        ('size of the directory', 40),
        ('place of the directory', 48),
      ])
        for (final (half, value) in huge)
          ('$name: $half $value', (d, places) => d.setUint32(places.record + at + half, value, Endian.little)),
      for (final (half, value) in huge)
        ('place of the record: $half $value', (d, at) => d.setUint32(at.locator + 8 + half, value, Endian.little)),
      for (final (name, at) in [('unpacked size', 4), ('packed size', 12), ('place of the entry', 20)])
        for (final (half, value) in huge)
          ('$name: $half $value', (d, places) => d.setUint32(places.extra + at + half, value, Endian.little)),
      ('entries here and in all differ', (d, at) => d.setUint32(at.record + 24, 0, Endian.little)),
      ('record without its mark', (d, at) => d.setUint32(at.record, 0)),
      ('record shorter than it is', (d, at) => d.setUint32(at.record + 4, 43, Endian.little)),
      ('this disk', (d, at) => d.setUint32(at.record + 16, 1, Endian.little)),
      ('disk of the directory', (d, at) => d.setUint32(at.record + 20, 1, Endian.little)),
      ('disk of the record', (d, at) => d.setUint32(at.locator + 4, 1, Endian.little)),
      ('two disks', (d, at) => d.setUint32(at.locator + 16, 2, Endian.little)),
      ('directory in the record', (d, at) => d.setUint32(at.record + 40, at.record - at.central + 1, Endian.little)),
      ('no zip64 field', (d, at) => d.setUint16(at.extra, 2, Endian.little)),
      ('a field past its entry', (d, at) => d.setUint16(at.extra + 2, 25, Endian.little)),
      ('a field too short', (d, at) => d.setUint16(at.extra + 2, 20, Endian.little)),
      (
        'two zip64 fields',
        (d, at) => d
          ..setUint16(at.extra + 2, 8, Endian.little)
          ..setUint16(at.extra + 12, 1, Endian.little)
          ..setUint16(at.extra + 14, 12, Endian.little),
      ),
    ];
    for (final (name, change) in cases) {
      expect(() => _read(_archive(wide: true, change: change)), throwsA(isA<ImportException>()), reason: name);
    }
  });

  test('a 32-bit field that isn’t at its highest has to agree', () {
    for (final (name, at) in [('entries', 10), ('size', 12), ('place', 16)]) {
      final bytes = _archive(wide: true, change: (d, places) => d.setUint16(places.end + at, 2, Endian.little));
      // The other half of a 32-bit field is still 0xFFFF, which is a number.
      expect(() => _read(bytes), refuses('can’t be read'), reason: name);
    }
    for (final at in [32, 40, 48]) {
      final bytes = _archive(
        wide: false,
        change: (d, places) {
          final value = d.getUint32(places.record + at, Endian.little) - 1;
          d.setUint32(places.record + at, value, Endian.little);
          if (at == 32) d.setUint32(places.record + 24, value, Endian.little);
        },
      );
      expect(() => _read(bytes), refuses('can’t be read'), reason: '$at');
    }
  });
}
