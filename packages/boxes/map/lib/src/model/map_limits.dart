// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/foreign_files.dart' show ImportException, ZipLimits;

const int _kib = 1024;
const int _mib = 1024 * _kib;

/// What a map reads and holds. Plain numbers, so it crosses to the reading
/// isolate. The caps that are the same on every device are constants.
final class MapLimits {
  const MapLimits({
    required this.shpBytes,
    required this.dbfBytes,
    required this.kmlBytes,
    required this.zipBytes,
    required this.unzippedBytes,
    required this.vertices,
    required this.mapVertices,
    required this.heldBytes,
    required this.allHeldBytes,
    this.features = 200000,
    this.mapFeatures = 300000,
  });

  static const MapLimits desktop = MapLimits(
    shpBytes: 100 * _mib,
    dbfBytes: 128 * _mib,
    kmlBytes: 50 * _mib,
    zipBytes: 128 * _mib,
    unzippedBytes: 256 * _mib,
    vertices: 3000000,
    mapVertices: 4000000,
    heldBytes: 384 * _mib,
    allHeldBytes: 512 * _mib,
  );

  /// Phones and tablets.
  static const MapLimits phone = MapLimits(
    shpBytes: 32 * _mib,
    dbfBytes: 48 * _mib,
    kmlBytes: 16 * _mib,
    zipBytes: 64 * _mib,
    unzippedBytes: 96 * _mib,
    vertices: 1000000,
    mapVertices: 1500000,
    heldBytes: 96 * _mib,
    allHeldBytes: 128 * _mib,
  );

  /// The largest `.shp` and `.dbf`.
  final int shpBytes;
  final int dbfBytes;

  /// The largest KML, also inside a KMZ.
  final int kmlBytes;

  /// The largest `.zip` or `.kmz`, and the most read out of one.
  final int zipBytes;
  final int unzippedBytes;

  /// The most in one layer.
  final int features;
  final int vertices;

  /// The most a map shows at once.
  final int mapFeatures;
  final int mapVertices;

  /// The most a map keeps in memory, and all open maps together.
  final int heldBytes;
  final int allHeldBytes;

  static const int shxBytes = 2 * _mib;
  static const int prjBytes = 64 * _kib;
  static const int cpgBytes = _kib;

  /// The most fields in a layer.
  static const int fields = 255;
  static const int zipEntries = 2000;
  static const int xmlDepth = 64;

  static const int layers = 20;
  static const int pins = 500;

  /// The most characters (UTF-16 code units) in a name, and in a field's value
  /// or a description.
  static const int nameLength = 200;
  static const int valueLength = 10000;

  /// The most hosts of network links that are listed.
  static const int hosts = 20;

  /// The most UTF-8 bytes of the box's encoded data, embedded files not
  /// counted.
  static const int encodedBytes = _mib;

  /// The fields a layer's summary lists, and the most characters of each.
  static const int summaryFields = 64;
  static const int summaryFieldLength = 60;

  /// What a zip may hold when no entry read of it is over [entryBytes].
  ZipLimits zip({required int entryBytes}) =>
      ZipLimits(entryBytes: entryBytes, archiveBytes: unzippedBytes, entries: zipEntries);
}

enum MapFileProblem {
  /// Over a cap of this device.
  tooLarge,

  /// Not what its format says it is.
  damaged,

  /// Sound, as far as was read, but not something a map shows.
  unsupported,
}

/// A file, or a set of files, a map refuses whole. [reason] is one or two
/// sentences without their subject: `<file> <reason>`.
final class MapFileException implements Exception {
  MapFileException(String file, this.problem, this.reason) : file = shownFileName(file);

  MapFileException.damaged(String file, String reason) : this(file, MapFileProblem.damaged, reason);

  MapFileException.unsupported(String file, String reason) : this(file, MapFileProblem.unsupported, reason);

  /// [count] is null when reading stopped at the cap.
  MapFileException.tooManyFeatures(String file, int? count, int most)
    : this(
        file,
        MapFileProblem.tooLarge,
        'has ${count == null ? 'more than ${groupedCount(most)}' : groupedCount(count)} features. '
        'A layer holds ${groupedCount(most)}.',
      );

  MapFileException.tooManyVertices(String file, int most)
    : this(
        file,
        MapFileProblem.tooLarge,
        'has more than ${groupedCount(most)} points in its shapes. A layer holds ${groupedCount(most)}.',
      );

  MapFileException.tooManyFields(String file)
    : this(
        file,
        MapFileProblem.tooLarge,
        'has more than ${MapLimits.fields} fields. A layer holds ${MapLimits.fields}.',
      );

  MapFileException.tooManyBytes(String file, int length, int most)
    : this(file, MapFileProblem.tooLarge, 'is ${_size(length)}. The most this device reads is ${_size(most)}.');

  /// What the zip or XML reader refused in [file].
  factory MapFileException.of(String file, ImportException e) {
    final problem = switch (e.reason) {
      final r when r.contains('too large') || r.contains('too many') => MapFileProblem.tooLarge,
      final r when r.contains('encrypted') || r.contains('declaration') => MapFileProblem.unsupported,
      _ => MapFileProblem.damaged,
    };
    return MapFileException(file, problem, '${e.reason}.');
  }

  final String file;
  final MapFileProblem problem;
  final String reason;

  String get message => '$file $reason';

  @override
  String toString() => 'MapFileException: $message';
}

/// Refuses [file] when its [length] is over [most].
void checkFileLength(String file, int length, int most) {
  if (length > most) throw MapFileException.tooManyBytes(file, length, most);
}

/// `1,000`.
String groupedCount(int count) => count.toString().replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

/// Rounded up, so that what is over a cap never reads as the cap.
String _size(int bytes) =>
    bytes < _mib ? '${groupedCount((bytes / _kib).ceil())} KB' : '${groupedCount((bytes / _mib).ceil())} MB';

final RegExp _unshowable = RegExp('[\u0000-\u001F\u007F-\u009F\u2028-\u202E\u2066-\u2069]');

/// A file's own name as a message can show it: one line, in its own reading
/// order, at most 100 characters.
String shownFileName(String name) => cutText(wellFormed(name).replaceAll(_unshowable, '\uFFFD'), 100);

/// [text] with every surrogate that has no partner replaced.
String wellFormed(String text) {
  StringBuffer? out;
  var from = 0;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit & 0xF800 != 0xD800) continue;
    if (unit < 0xDC00 && i + 1 < text.length && text.codeUnitAt(i + 1) & 0xFC00 == 0xDC00) {
      i++;
      continue;
    }
    (out ??= StringBuffer())
      ..write(text.substring(from, i))
      ..write('\uFFFD');
    from = i + 1;
  }
  return out == null ? text : (out..write(text.substring(from))).toString();
}

/// The first [most] characters of [text], never half of a surrogate pair.
String cutText(String text, int most) {
  if (text.length <= most) return text;
  final split = text.codeUnitAt(most - 1) & 0xFC00 == 0xD800;
  return text.substring(0, split ? most - 1 : most);
}

/// Counts the steps a reader takes, so that a test can hold the work to the
/// size of the file without a clock.
final class MapReadMeter {
  int steps = 0;
}

/// Gives each name of a layer's fields once: a later `AREA` is `AREA 2`.
final class FieldNames {
  final Set<String> _used = {};
  final Map<String, int> _next = {};

  String unique(String name, int position) {
    final trimmed = cutText(name.trim(), MapLimits.nameLength);
    final wanted = trimmed.isEmpty ? 'Field ${position + 1}' : trimmed;
    var given = wanted;
    while (!_used.add(given)) {
      final number = _next[wanted] = (_next[wanted] ?? 1) + 1;
      given = '$wanted $number';
    }
    return given;
  }
}
