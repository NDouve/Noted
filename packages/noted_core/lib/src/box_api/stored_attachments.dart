// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import '../attachments/attachments.dart';
import 'box_codec.dart';

/// Every file that [json], a box's data as stored, refers to, at any depth, for
/// [BoxCodec.attachments]: each object with a `hash` and a `file` or `data` (the
/// form of 0098). So an entry this version can't use counts too.
List<BoxAttachment> attachmentsInJson(Object? json) {
  final found = <BoxAttachment>[];
  void look(Object? value) {
    if (value is List) return value.forEach(look);
    if (value is! Map) return;
    if (_isReference(value)) {
      final hash = value['hash'] as String, file = value['file'];
      found.add(
        BoxAttachment(
          hash: hash,
          file: file is String && isAttachmentFileName(file) ? file : null,
          bytes: _embedded(value['data'], hash),
        ),
      );
    }
    value.values.forEach(look);
  }

  look(json);
  return found;
}

/// [json] with [bytes] embedded for every reference to [hash] that isn't
/// embedded, for [BoxCodec.embedAttachment]; every other value is the same.
/// Null as that member says. [json] itself isn't changed.
Object? embedInJson(Object? json, String hash, Uint8List bytes) {
  if (contentHash(bytes) != hash) return null;
  var isLost = false, isChanged = false;
  final text = base64Encode(bytes);
  Object? put(Object? value) {
    if (value is List) return [for (final v in value) put(v)];
    if (value is! Map) return value;
    if (!_isReference(value) || value['hash'] != hash || _embedded(value['data'], hash) != null) {
      return <String, Object?>{for (final e in value.entries) e.key as String: put(e.value)};
    }
    // Damaged data, or a name of another type, is never dropped (0132).
    if (value['data'] != null || value['file'] is! String) isLost = true;
    isChanged = true;
    return <String, Object?>{
      for (final e in value.entries)
        if (e.key != 'file' && e.key != 'data') e.key as String: put(e.value),
      'data': text,
    };
  }

  final next = put(json);
  return isLost || !isChanged ? null : next;
}

bool _isReference(Map<Object?, Object?> value) => value['hash'] is String && (value['file'] is String || value['data'] is String);

Uint8List? _embedded(Object? data, String hash) {
  if (data is! String) return null;
  try {
    final bytes = base64Decode(data);
    return contentHash(bytes) == hash ? bytes : null;
  } on FormatException {
    return null;
  }
}
