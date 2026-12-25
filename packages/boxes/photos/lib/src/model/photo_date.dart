// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

/// When a photo was taken: a day, with or without a time, in no time zone.
/// They sort by time, a day alone before its times.
final class PhotoDate implements Comparable<PhotoDate> {
  const PhotoDate._(this.json);

  /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM:SS`, as stored.
  final String json;

  static final RegExp _stored = RegExp(r'^(\d{4})-(\d\d)-(\d\d)(?:T(\d\d):(\d\d):(\d\d))?$');
  static final RegExp _typed = RegExp(r'^(\d{4})-(\d\d?)-(\d\d?)(?:[T ]+(\d\d?):(\d\d)(?::(\d\d))?)?$');

  /// The date [json] is, or null: it must be a real one from 1800 to 9999.
  static PhotoDate? tryParse(Object? json) => json is String ? _match(_stored, json) : null;

  /// A typed date, such as `2026-5-1` or `2026-05-01 10:30`, or null.
  static PhotoDate? parseTyped(String text) => _match(_typed, text.trim());

  /// The date of a picker, or null when there is no such date. Without [hour]
  /// it is the day alone.
  static PhotoDate? of(int year, int month, int day, {int? hour, int minute = 0, int second = 0}) {
    if (year < 1800 || year > 9999 || month < 1 || month > 12) return null;
    if (day < 1 || day > DateTime.utc(year, month + 1, 0).day) return null;
    String two(int value) => '$value'.padLeft(2, '0');
    final date = '$year-${two(month)}-${two(day)}';
    if (hour == null) return PhotoDate._(date);
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59) return null;
    return PhotoDate._('${date}T${two(hour)}:${two(minute)}:${two(second)}');
  }

  static PhotoDate? _match(RegExp form, String text) {
    final match = form.firstMatch(text);
    if (match == null) return null;
    int? part(int group) => match[group] == null ? null : int.parse(match[group]!);
    return of(part(1)!, part(2)!, part(3)!, hour: part(4), minute: part(5) ?? 0, second: part(6) ?? 0);
  }

  bool get hasTime => json.length > 10;

  /// `2026-05-01`.
  String get day => json.substring(0, 10);

  /// `2026-05-01`, or `2026-05-01 10:30` with a time.
  String get text => hasTime ? '$day ${json.substring(11, 16)}' : day;

  @override
  int compareTo(PhotoDate other) => json.compareTo(other.json);

  @override
  bool operator ==(Object other) => other is PhotoDate && other.json == json;

  @override
  int get hashCode => json.hashCode;

  @override
  String toString() => json;
}

/// When the photo in [bytes], a JPEG, PNG or WebP file, says it was taken, or
/// null. It never throws, whatever the bytes are, and reads nothing else: not
/// where the photo was taken either.
PhotoDate? readPhotoDate(Uint8List bytes) => readPhotoDateFrom(bytes.length, (offset) => bytes[offset]);

/// [readPhotoDate] of [length] bytes, each asked for by its offset, so a test
/// sees which are read.
PhotoDate? readPhotoDateFrom(int length, int Function(int offset) byteAt) {
  final file = _Block(byteAt, 0, length);
  final exif = file.startsWith(_jpeg)
      ? _exifOfJpeg(file)
      : file.startsWith(_png)
      ? _exifOfPng(file)
      : file.startsWith(_riff) && file.startsWith(_webp, 8)
      ? _exifOfWebp(file)
      : null;
  return exif == null || exif.length > _mostExif ? null : _dateOf(exif);
}

const int _mostExif = 64 * 1024;
const int _mostParts = 200;
const int _mostEntries = 256;

const List<int> _jpeg = [0xff, 0xd8];
const List<int> _png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const List<int> _riff = [0x52, 0x49, 0x46, 0x46];
const List<int> _webp = [0x57, 0x45, 0x42, 0x50];

/// `Exif` and two zeros.
const List<int> _exifMark = [0x45, 0x78, 0x69, 0x66, 0, 0];

/// A part of the file. Every read is checked against its own length, and gives
/// null past it.
final class _Block {
  _Block(this._byteAt, this._start, this.length);

  final int Function(int offset) _byteAt;
  final int _start;
  final int length;
  bool littleEndian = false;

  int? byte(int at) => at >= 0 && at < length ? _byteAt(_start + at) : null;

  int? number(int at, int size) {
    if (at < 0 || at > length - size) return null;
    var value = 0;
    for (var i = 0; i < size; i++) {
      value = value * 256 + _byteAt(_start + at + (littleEndian ? size - 1 - i : i));
    }
    return value;
  }

  bool startsWith(List<int> bytes, [int at = 0]) {
    if (at < 0 || at > length - bytes.length) return false;
    for (var i = 0; i < bytes.length; i++) {
      if (_byteAt(_start + at + i) != bytes[i]) return false;
    }
    return true;
  }

  _Block? part(int at, int size) =>
      at < 0 || size < 0 || size > length || at > length - size ? null : _Block(_byteAt, _start + at, size);
}

_Block? _exifOfJpeg(_Block file) {
  var at = 2;
  for (var i = 0; i < _mostParts; i++) {
    final marker = file.byte(at + 1);
    if (file.byte(at) != 0xff || marker == null) return null;
    if (marker == 0xff) {
      at++;
      continue;
    }
    // The picture itself, or the end.
    if (marker == 0xda || marker == 0xd9) return null;
    if (marker == 0x01 || marker >= 0xd0 && marker <= 0xd8) {
      at += 2;
      continue;
    }
    final size = file.number(at + 2, 2);
    if (size == null || size < 2) return null;
    final segment = file.part(at + 4, size - 2);
    if (segment == null) return null;
    if (marker == 0xe1 && segment.startsWith(_exifMark)) return segment.part(6, segment.length - 6);
    at += 2 + size;
  }
  return null;
}

_Block? _exifOfPng(_Block file) {
  var at = 8;
  for (var i = 0; i < _mostParts; i++) {
    final size = file.number(at, 4), type = file.number(at + 4, 4);
    // With the checksum after it.
    if (size == null || type == null || file.part(at + 8, size + 4) == null) return null;
    if (type == 0x65584966) return file.part(at + 8, size); // eXIf
    if (type == 0x49454e44) return null; // IEND
    at += 12 + size;
  }
  return null;
}

_Block? _exifOfWebp(_Block file) {
  file.littleEndian = true;
  final size = file.number(4, 4);
  final chunks = size == null ? null : file.part(8, size);
  if (chunks == null) return null;
  chunks.littleEndian = true;
  var at = 4;
  for (var i = 0; i < _mostParts; i++) {
    final type = chunks.number(at, 4), size = chunks.number(at + 4, 4);
    if (type == null || size == null) return null;
    final chunk = chunks.part(at + 8, size);
    if (chunk == null) return null;
    // EXIF, read from its end. Some programs put the JPEG mark in front.
    if (type == 0x46495845) return chunk.startsWith(_exifMark) ? chunk.part(6, chunk.length - 6) : chunk;
    at += 8 + size + size % 2;
  }
  return null;
}

const int _modified = 0x0132;
const int _exifPointer = 0x8769;
const int _original = 0x9003;
const int _digitized = 0x9004;

/// The date in a TIFF block. Null when anything it needs is wrong; a date that
/// is no date, such as all zeros, counts as not there.
PhotoDate? _dateOf(_Block exif) {
  switch (exif.number(0, 2)) {
    case 0x4949:
      exif.littleEndian = true;
    case 0x4d4d:
      break;
    default:
      return null;
  }
  if (exif.number(2, 2) != 42) return null;
  final start = exif.number(4, 4);
  final main = start == null ? null : _entries(exif, start, const {_modified, _exifPointer});
  if (main == null) return null;

  final dates = <int?>[];
  if (main[_exifPointer] case final entry?) {
    final to = exif.number(entry + 2, 2) == 4 && exif.number(entry + 4, 4) == 1 ? exif.number(entry + 8, 4) : null;
    // No list is read twice.
    final own = to == null || to == start ? null : _entries(exif, to, const {_original, _digitized});
    if (own == null) return null;
    dates.addAll([own[_original], own[_digitized]]);
  }
  dates.add(main[_modified]);
  for (final entry in dates.nonNulls) {
    final text = _text(exif, entry);
    if (text == null) return null;
    final match = _exifDate.firstMatch(text);
    if (match == null) continue;
    int part(int group) => int.parse(match[group]!);
    final date = PhotoDate.of(part(1), part(2), part(3), hour: part(4), minute: part(5), second: part(6));
    if (date != null) return date;
  }
  return null;
}

final RegExp _exifDate = RegExp(r'^(\d{4}):(\d\d):(\d\d) (\d\d):(\d\d):(\d\d)$');

/// Where the entries with the [wanted] tags are in the list at [start]. Of any
/// other entry only the tag is read.
Map<int, int>? _entries(_Block exif, int start, Set<int> wanted) {
  final count = start < 8 ? null : exif.number(start, 2);
  if (count == null || count > _mostEntries || exif.part(start + 2, count * 12) == null) return null;
  final found = <int, int>{};
  for (var i = 0; i < count; i++) {
    final entry = start + 2 + i * 12, tag = exif.number(entry, 2)!;
    if (wanted.contains(tag)) found.putIfAbsent(tag, () => entry);
  }
  return found;
}

/// The first 19 characters of an entry that holds a text that long.
String? _text(_Block exif, int entry) {
  final type = exif.number(entry + 2, 2), count = exif.number(entry + 4, 4), at = exif.number(entry + 8, 4);
  if (type != 2 || count == null || count < 19 || at == null || exif.part(at, count) == null) return null;
  return String.fromCharCodes([for (var i = 0; i < 19; i++) exif.byte(at + i)!]);
}
