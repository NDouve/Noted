// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

final Uint32List _crcTable = Uint32List.fromList([
  for (var n = 0; n < 256; n++)
    () {
      var c = n;
      for (var bit = 0; bit < 8; bit++) {
        c = c.isOdd ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
      }
      return c;
    }(),
]);

/// The CRC-32 a zip has for [bytes].
int crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc = _crcTable[(crc ^ byte) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// A zip of [parts] by name, uncompressed, dated 1980-01-01. The names are
/// ASCII, and all of it is far under the 4 GB of the plain format.
Uint8List storedZip(Map<String, Uint8List> parts) {
  final file = BytesBuilder(copy: false);
  final directory = BytesBuilder(copy: false);
  parts.forEach((name, bytes) {
    final offset = file.length;
    final crc = crc32(bytes);
    // Version 2.0, no flags, stored; time 0; day 1 of month 1 of 1980.
    final common = _fields([
      (2, 20),
      (2, 0),
      (2, 0),
      (2, 0),
      (2, 0x21),
      (4, crc),
      (4, bytes.length),
      (4, bytes.length),
    ]);
    final nameBytes = Uint8List.fromList(name.codeUnits);
    file
      ..add(_fields([(4, 0x04034b50)]))
      ..add(common)
      ..add(_fields([(2, name.length), (2, 0)]))
      ..add(nameBytes)
      ..add(bytes);
    directory
      ..add(_fields([(4, 0x02014b50), (2, 20)]))
      ..add(common)
      ..add(_fields([(2, name.length), (2, 0), (2, 0), (2, 0), (2, 0), (4, 0), (4, offset)]))
      ..add(nameBytes);
  });
  final start = file.length, size = directory.length;
  file
    ..add(directory.takeBytes())
    ..add(
      _fields([(4, 0x06054b50), (2, 0), (2, 0), (2, parts.length), (2, parts.length), (4, size), (4, start), (2, 0)]),
    );
  return file.takeBytes();
}

/// Little-endian fields, each a size in bytes and a value.
Uint8List _fields(List<(int, int)> fields) => Uint8List.fromList([
  for (final (size, value) in fields)
    for (var i = 0; i < size; i++) (value >>> (8 * i)) & 0xff,
]);
