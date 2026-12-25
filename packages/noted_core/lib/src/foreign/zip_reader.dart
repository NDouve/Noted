// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

import 'foreign_limits.dart';

/// Reads entries of a zip file by name, from its central directory. Stored
/// and deflate entries only. Nothing is extracted to disk: an entry is
/// inflated in memory, up to the limits, and counted while it inflates, so a
/// zip bomb stops at the limit. Encrypted, zip64, truncated and inconsistent
/// archives are refused with an [ImportException].
///
/// With `zip64` a small archive in the zip64 form is read too, as some programs
/// write every file: its zip64 records are used only where a 32-bit field says
/// so, and must agree with the fields that don't.
final class ZipReader {
  ZipReader._(this._bytes, this._limits, this._entries, this.entries);

  /// Reads the central directory of [bytes].
  factory ZipReader(Uint8List bytes, ZipLimits limits, {bool zip64 = false}) {
    const bad = ImportException('can’t be read');
    if (bytes.length < 22) throw bad;
    final d = ByteData.sublistView(bytes);
    // The end record is in the last 22 + 65,535 bytes.
    var eocd = -1;
    final from = bytes.length - 22;
    final to = from - 65535 < 0 ? 0 : from - 65535;
    for (var i = from; i >= to; i--) {
      if (d.getUint32(i, Endian.little) == 0x06054b50) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) throw bad;
    final disk = d.getUint16(eocd + 4, Endian.little);
    final cdDisk = d.getUint16(eocd + 6, Endian.little);
    var count = d.getUint16(eocd + 10, Endian.little);
    var cdSize = d.getUint32(eocd + 12, Endian.little);
    var cdOffset = d.getUint32(eocd + 16, Endian.little);
    if (eocd >= 20 && d.getUint32(eocd - 20, Endian.little) == 0x07064b50) {
      final wide = zip64 ? _Zip64End.read(d, eocd - 20) : null;
      if (wide == null) throw bad;
      // A field that isn't at its highest has to say the same.
      if (count != 0xFFFF && count != wide.count) throw bad;
      if (cdSize != 0xFFFFFFFF && cdSize != wide.size) throw bad;
      if (cdOffset != 0xFFFFFFFF && cdOffset != wide.offset) throw bad;
      count = wide.count;
      cdSize = wide.size;
      cdOffset = wide.offset;
    } else if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
      throw bad;
    }
    if (disk != 0 || cdDisk != 0) throw bad;
    if (count > limits.entries) throw const ImportException('has too many parts to import');
    if (cdOffset + cdSize > eocd) throw bad;
    final entries = <String, _Entry>{};
    final listed = <ZipEntryInfo>[];
    var p = cdOffset;
    for (var i = 0; i < count; i++) {
      if (p + 46 > bytes.length || d.getUint32(p, Endian.little) != 0x02014b50) throw bad;
      final madeBy = d.getUint16(p + 4, Endian.little);
      final flags = d.getUint16(p + 8, Endian.little);
      final method = d.getUint16(p + 10, Endian.little);
      final crc = d.getUint32(p + 16, Endian.little);
      var csize = d.getUint32(p + 20, Endian.little);
      var usize = d.getUint32(p + 24, Endian.little);
      final nameLen = d.getUint16(p + 28, Endian.little);
      final extraLen = d.getUint16(p + 30, Endian.little);
      final commentLen = d.getUint16(p + 32, Endian.little);
      final diskStart = d.getUint16(p + 34, Endian.little);
      final external = d.getUint32(p + 38, Endian.little);
      var local = d.getUint32(p + 42, Endian.little);
      if (p + 46 + nameLen + extraLen + commentLen > bytes.length) throw bad;
      final rawName = Uint8List.sublistView(bytes, p + 46, p + 46 + nameLen);
      // A name flagged UTF-8 must be valid UTF-8. One that isn't keeps its
      // lossy text for messages only, is listed with `invalidName` and isn't
      // served by name, so nothing reads or writes a part under altered bytes.
      var invalidName = false;
      if (flags & 0x800 != 0) {
        // Any silent change counts: replaced bytes, a dropped leading BOM.
        final decoded = utf8.decode(rawName, allowMalformed: true);
        final again = utf8.encode(decoded);
        invalidName = again.length != rawName.length || !_sameBytes(again, rawName);
      }
      final name = utf8.decode(rawName, allowMalformed: true);
      if (csize == 0xFFFFFFFF || usize == 0xFFFFFFFF || local == 0xFFFFFFFF) {
        if (!zip64) throw bad;
        final wide = _zip64Extra(d, p + 46 + nameLen, extraLen);
        // Only the values whose field is at its highest are there, in this order.
        var at = 0;
        int next() => at < wide.length ? wide[at++] : throw bad;
        if (usize == 0xFFFFFFFF) usize = next();
        if (csize == 0xFFFFFFFF) csize = next();
        if (local == 0xFFFFFFFF) local = next();
      }
      if (!invalidName) entries[name] = _Entry(flags, method, csize, usize, local, crc);
      listed.add(
        ZipEntryInfo(
          name: name,
          rawName: rawName,
          flags: flags,
          method: method,
          compressedSize: csize,
          size: usize,
          crc: crc,
          madeBy: madeBy,
          externalAttributes: external,
          diskStart: diskStart,
          invalidName: invalidName,
        ),
      );
      p += 46 + nameLen + extraLen + commentLen;
    }
    return ZipReader._(bytes, limits, entries, List.unmodifiable(listed));
  }

  /// Every central-directory entry, in the archive's order, two with the same
  /// name included (the name lookup keeps the last).
  final List<ZipEntryInfo> entries;

  final Uint8List _bytes;
  final ZipLimits _limits;
  final Map<String, _Entry> _entries;
  int _total = 0;

  /// Whether the archive lists [name].
  bool has(String name) => _entries.containsKey(name);

  /// The entry names.
  Iterable<String> get names => _entries.keys;

  /// The bytes of the entry [name], or null if there is none. Throws an
  /// [ImportException] for an entry that is encrypted, uses another method,
  /// is over a limit, or doesn't agree with its own header.
  Uint8List? read(String name) {
    final e = _entries[name];
    if (e == null) return null;
    const bad = ImportException('can’t be read');
    if (e.flags & 1 != 0 || e.flags & 0x40 != 0) throw const ImportException('is encrypted and can’t be imported');
    if (e.method != 0 && e.method != 8) throw const ImportException('can’t be read');
    final d = ByteData.sublistView(_bytes);
    final o = e.local;
    if (o + 30 > _bytes.length || d.getUint32(o, Endian.little) != 0x04034b50) throw bad;
    final start = o + 30 + d.getUint16(o + 26, Endian.little) + d.getUint16(o + 28, Endian.little);
    final end = start + e.csize;
    if (end > _bytes.length) throw const ImportException('can’t be read');
    if (e.usize > _limits.entryBytes || _total + e.usize > _limits.archiveBytes) {
      throw const ImportException('is too large to import');
    }
    final data = Uint8List.sublistView(_bytes, start, end);
    if (e.method == 0) {
      if (e.csize != e.usize) throw bad;
      _total += e.usize;
      if (_crc32(data) != e.crc) throw bad;
      return data;
    }
    final out = BytesBuilder(copy: false);
    final room = _limits.entryBytes < _limits.archiveBytes - _total ? _limits.entryBytes : _limits.archiveBytes - _total;
    var size = 0;
    final sink = ZLibDecoder(raw: true).startChunkedConversion(
      _Collect((chunk) {
        size += chunk.length;
        // A bomb stops here, at the limit, not at what its header says.
        if (size > room) throw const ImportException('is too large to import');
        if (size > e.usize) throw bad;
        out.add(chunk);
      }),
    );
    try {
      const step = 64 * 1024;
      for (var i = 0; i < data.length; i += step) {
        sink.add(Uint8List.sublistView(data, i, i + step < data.length ? i + step : data.length));
      }
      sink.close();
    } on ImportException {
      rethrow;
    } on Object {
      throw bad;
    }
    if (size != e.usize) throw bad;
    _total += size;
    final inflated = out.takeBytes();
    if (_crc32(inflated) != e.crc) throw bad;
    return inflated;
  }
}

/// The end record of a zip64 archive.
final class _Zip64End {
  const _Zip64End._(this.count, this.size, this.offset);

  final int count;
  final int size;
  final int offset;

  /// The record that the locator at [locator] names, or null when either isn't
  /// well formed, or not of an archive in one piece.
  static _Zip64End? read(ByteData d, int locator) {
    final at = _wide(d, locator + 8);
    if (d.getUint32(locator + 4, Endian.little) != 0 || d.getUint32(locator + 16, Endian.little) != 1) return null;
    if (at == null || at + 56 > locator || d.getUint32(at, Endian.little) != 0x06064b50) return null;
    // It ends where the locator begins.
    if (_wide(d, at + 4) != locator - at - 12) return null;
    if (d.getUint32(at + 16, Endian.little) != 0 || d.getUint32(at + 20, Endian.little) != 0) return null;
    final here = _wide(d, at + 24), count = _wide(d, at + 32), size = _wide(d, at + 40), offset = _wide(d, at + 48);
    if (count == null || here != count || size == null || offset == null || offset + size > at) return null;
    return _Zip64End._(count, size, offset);
  }
}

/// The 64-bit number at [at], or null for one of 4 GiB or more: nothing in an
/// archive that is read whole is that large.
int? _wide(ByteData d, int at) =>
    d.getUint32(at + 4, Endian.little) == 0 ? d.getUint32(at, Endian.little) : null;

/// The numbers in the one zip64 field among the [length] bytes of extra fields
/// at [from]. Refuses fields that aren't well formed.
List<int> _zip64Extra(ByteData d, int from, int length) {
  const bad = ImportException('can’t be read');
  List<int>? found;
  final end = from + length;
  var at = from;
  while (at + 4 <= end) {
    final id = d.getUint16(at, Endian.little), size = d.getUint16(at + 2, Endian.little);
    at += 4;
    if (at + size > end) throw bad;
    if (id == 1) {
      if (found != null) throw bad;
      found = [for (var i = 0; i + 8 <= size && i < 24; i += 8) _wide(d, at + i) ?? (throw bad)];
    }
    at += size;
  }
  if (found == null) throw bad;
  return found;
}

/// One central-directory entry as the archive states it (nothing is checked
/// beyond what [ZipReader]'s constructor checks).
final class ZipEntryInfo {
  const ZipEntryInfo({
    required this.name,
    required this.rawName,
    required this.flags,
    required this.method,
    required this.compressedSize,
    required this.size,
    required this.crc,
    required this.madeBy,
    required this.externalAttributes,
    required this.diskStart,
    this.invalidName = false,
  });

  /// The name as UTF-8 (malformed bytes replaced).
  final String name;

  /// The name's bytes as stored.
  final Uint8List rawName;

  /// The general-purpose flags (bit 0 encrypted, bit 6 strong encryption,
  /// bit 11 UTF-8 name).
  final int flags;
  final int method;
  final int compressedSize;

  /// The uncompressed size the entry declares.
  final int size;
  final int crc;

  /// "Version made by": the high byte is the host system (3 is Unix).
  final int madeBy;

  /// The external attributes: the DOS attributes in the low 16 bits, the Unix
  /// mode in the high 16 when [madeBy]'s host is Unix.
  final int externalAttributes;

  /// The disk the entry starts on.
  final int diskStart;

  /// Whether the name is flagged as UTF-8 (bit 11) but isn't valid UTF-8.
  /// [name] is then lossy, and the reader doesn't serve the entry by name.
  final bool invalidName;

  /// Whether the name is flagged as UTF-8 (bit 11).
  bool get utf8Name => flags & 0x800 != 0;

  /// Whether the entry is encrypted (bit 0 or bit 6).
  bool get encrypted => flags & 1 != 0 || flags & 0x40 != 0;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The CRC-32 of [data], as zip stores it.
int zipCrc32(List<int> data) => _crc32(data);

/// A CRC-32 computed over chunks, as zip stores it.
final class ZipCrc32 {
  int _c = 0xFFFFFFFF;

  void add(List<int> data) {
    var c = _c;
    for (final b in data) {
      c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
    }
    _c = c;
  }

  int get value => (_c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

final class _Entry {
  const _Entry(this.flags, this.method, this.csize, this.usize, this.local, this.crc);
  final int flags;
  final int method;
  final int csize;
  final int usize;
  final int local;
  final int crc;
}

class _Collect implements Sink<List<int>> {
  _Collect(this._on);
  final void Function(List<int>) _on;
  @override
  void add(List<int> data) => _on(data);
  @override
  void close() {}
}

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    t[n] = c;
  }
  return t;
}();

/// The CRC-32 of [data], as zip stores it.
int _crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
