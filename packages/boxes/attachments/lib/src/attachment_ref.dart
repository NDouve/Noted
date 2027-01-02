// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: no Flutter imports, so the codecs can be loaded by a process
// that has no UI (such as a future MCP server, 0034).

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

/// The file an image or file box holds, as stored in its data:
///
/// ```json
/// {"name": "Plan.pdf", "size": 48213, "hash": "9f86d0…",
///  "file": "9f86d0….pdf"}                // in the page's assets folder
/// {"name": "Plan.pdf", "size": 48213, "hash": "9f86d0…",
///  "data": "JVBERi0xLjcK…"}              // embedded, base64
/// ```
///
/// `file` is relative to the page's assets folder (`<page id>.assets/`), so
/// a page that gets a new id (made from a template) keeps its boxes as they
/// are. A ref may hold both; the embedded bytes win.
final class AttachmentRef {
  const AttachmentRef({
    required this.name,
    required this.size,
    required this.hash,
    this.file,
    this.bytes,
    this.damagedData,
    this.asStored = const {},
    this.extra = const {},
  });

  /// The name the user sees, with its extension.
  final String name;

  /// The size in bytes.
  final int size;

  /// The [contentHash] of the bytes.
  final String hash;

  /// The file name in the page's assets folder, or null if embedded.
  final String? file;

  /// The embedded bytes, or null if in the folder.
  final Uint8List? bytes;

  /// The base64 of embedded data that did not match [hash] when it was read,
  /// or null. It is not used, but written back unchanged so the damaged copy
  /// is kept in the page (invariant 2: the hash is the identity).
  final String? damagedData;

  /// The stored values of the known keys that hold another type than [toJson]
  /// writes (`"size": 77.0`, a number as the name), written back unchanged:
  /// the fields hold only what could be read of them.
  final Map<String, Object?> asStored;

  /// Keys this version doesn't know, written back unchanged. They stay with
  /// the file when it moves between the folder and the page.
  final Map<String, Object?> extra;

  bool get isEmbedded => bytes != null;

  /// Whether [inFolder] or [embedded] would drop a stored `file` or `data`
  /// that this version can't read (null holds nothing to lose).
  bool get moveLosesStored => asStored['file'] != null || asStored['data'] != null;

  /// Embedded data that does not match its hash and no folder file to use
  /// instead.
  bool get isDamaged => damagedData != null && file == null;

  /// The extension of [name], lowercase.
  String get extension => normalizedExtension(name);

  /// Reads a ref written by [toJson]; null if [json] isn't one.
  static AttachmentRef? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'];
    final size = json['size'];
    final hash = json['hash'];
    final file = json['file'];
    final data = json['data'];
    Uint8List? bytes;
    String? damaged;
    if (data is String) {
      try {
        bytes = base64Decode(data);
      } on FormatException {
        bytes = null;
        damaged = data; // not base64: kept as it is, like damaged data
      }
    }
    // Embedded bytes are used only if they hold the hash recorded with them;
    // otherwise they are kept aside, unused (see [damagedData]).
    final decodedLength = bytes?.length;
    if (hash is String && bytes != null && contentHash(bytes) != hash) {
      bytes = null;
      damaged = data as String;
    }
    if (hash is! String || (file is! String && bytes == null && damaged == null)) return null;
    return AttachmentRef(
      name: name is String ? name : (file is String ? file : 'file'),
      // Used embedded bytes have their own length; a size of another type is
      // only a hint for the folder file.
      size: size is int ? size : bytes?.length ?? wholeNumber(size) ?? decodedLength ?? 0,
      hash: hash,
      file: file is String ? file : null,
      bytes: bytes,
      damagedData: damaged,
      asStored: valuesAsStored(json, {
        'name': name is String,
        'size': size is int,
        'file': file is String,
        'data': data is String,
      }),
      extra: extraKeys(json, const {'name', 'size', 'hash', 'file', 'data'}),
    );
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'size': size,
    'hash': hash,
    'file': ?file,
    if (bytes != null) 'data': base64Encode(bytes!) else 'data': ?damagedData,
    ...asStored,
    ...extra,
  };

  /// The same file kept in the assets folder as [fileName].
  AttachmentRef inFolder(String fileName) => _moved(file: fileName);

  /// The same file embedded as [data].
  AttachmentRef embedded(Uint8List data) => _moved(bytes: data);

  /// This reference with [length], the real length of its bytes, as its size:
  /// a move writes it over a stored size that says anything else.
  AttachmentRef withSize(int length) => AttachmentRef(
    name: name,
    size: length,
    hash: hash,
    file: file,
    bytes: bytes,
    damagedData: damagedData,
    asStored: {...asStored}..remove('size'),
    extra: extra,
  );

  /// This reference as a codec lists it ([BoxCodec.attachments]).
  BoxAttachment get asBoxAttachment {
    final name = file;
    return BoxAttachment(hash: hash, file: name != null && isAttachmentFileName(name) ? name : null, bytes: bytes);
  }

  /// This reference with [data] embedded, for [BoxCodec.embedAttachment]: null
  /// if it is embedded already, is to another file than [hash], [data] doesn't
  /// have that hash, or a stored value would be dropped.
  AttachmentRef? embeddedAgain(String hash, Uint8List data) =>
      isEmbedded || hash != this.hash || damagedData != null || moveLosesStored || contentHash(data) != hash
      ? null
      : embedded(data).withSize(data.length);

  // `file` and `data` are replaced, every other stored value stays.
  AttachmentRef _moved({String? file, Uint8List? bytes}) => AttachmentRef(
    name: name,
    size: size,
    hash: hash,
    file: file,
    bytes: bytes,
    asStored: {
      for (final e in asStored.entries)
        if (e.key != 'file' && e.key != 'data') e.key: e.value,
    },
    extra: extra,
  );

  @override
  bool operator ==(Object other) =>
      other is AttachmentRef &&
      other.name == name &&
      other.size == size &&
      other.hash == hash &&
      other.file == file &&
      other.isEmbedded == isEmbedded &&
      other.damagedData == damagedData &&
      sameStoredValues(other.asStored, asStored) &&
      sameStoredValues(other.extra, extra);

  @override
  int get hashCode => Object.hash(name, size, hash, file, isEmbedded, damagedData);
}

/// The merged value of one field, or null if both sides changed it
/// differently.
T? pickMerged<T>(T base, T mine, T theirs) {
  if (mine == theirs || theirs == base) return mine;
  if (mine == base) return theirs;
  return null;
}

/// [v] as an int: an int, or a whole number written with a fraction or an
/// exponent (800.0). Null for anything else, or past what a double holds
/// exactly.
int? wholeNumber(Object? v) => switch (v) {
  int() => v,
  double() when v.abs() <= 9007199254740992 && v == v.truncateToDouble() => v.toInt(),
  _ => null,
};

/// The values of [json] at the keys of [usual] marked false (not the type this
/// version writes), as they are stored. A missing key isn't one, nor is a value
/// holding a number JSON can't write (`1e999` is read as infinity).
Map<String, Object?> valuesAsStored(Map<Object?, Object?> json, Map<String, bool> usual) => {
  for (final e in usual.entries)
    if (!e.value && json.containsKey(e.key) && canEncodeJson(json[e.key])) e.key: json[e.key],
};

/// Whether JSON can write [v], a decoded value: it holds no number that was
/// read as infinity (`1e999`), at any depth.
bool canEncodeJson(Object? v) => switch (v) {
  double() => v.isFinite,
  List() => v.every(canEncodeJson),
  Map() => v.values.every(canEncodeJson),
  _ => true,
};

/// Whether [a] and [b], stored values, are the same as they would be written
/// (the order of keys counts, and 1 isn't 1.0). A number JSON can't write is
/// the same only as itself.
bool sameStoredValues(Map<String, Object?> a, Map<String, Object?> b) => _sameValue(a, b);

bool _sameValue(Object? a, Object? b) {
  if (a is Map && b is Map) return _sameList([...a.keys], [...b.keys]) && _sameList([...a.values], [...b.values]);
  if (a is List && b is List) return _sameList(a, b);
  // compareTo and not ==: NaN is itself, and -0.0 isn't 0.0.
  if (a is num && b is num) return a is int == b is int && a.compareTo(b) == 0;
  return a == b;
}

bool _sameList(List<Object?> a, List<Object?> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_sameValue(a[i], b[i])) return false;
  }
  return true;
}

/// Keys of [json] other than [known], kept so a newer version's fields
/// survive.
Map<String, Object?> extraKeys(Map<Object?, Object?> json, Set<String> known) =>
    {
      for (final e in json.entries)
        if (e.key is String && !known.contains(e.key)) e.key as String: e.value,
    };
