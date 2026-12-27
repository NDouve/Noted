// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import '../box_api/box_codec.dart' show BoxAttachment;
import 'attachments.dart';

/// Every stored reference to a file in [json], however deep, for
/// `BoxCodec.attachments` of a type that keeps its data as JSON.
///
/// A reference is an object with a text `hash` and a `name`, `file` or `data`
/// (`{"name", "size", "hash", "file" or "data"}`). One that can't be used counts
/// too: its file is still referred to.
List<BoxAttachment> attachmentsIn(Object? json) {
  final found = <BoxAttachment>[];
  void walk(Object? value) {
    if (value is List) {
      value.forEach(walk);
    } else if (_hashOf(value) case final hash?) {
      final file = (value! as Map)['file'];
      found.add(
        BoxAttachment(
          hash: hash,
          file: file is String && isAttachmentFileName(file) ? file : null,
          bytes: _heldBytes((value as Map)['data'], hash),
        ),
      );
    } else if (value is Map) {
      value.values.forEach(walk);
    }
  }

  walk(json);
  return found;
}

/// [json] with [bytes] embedded for every reference to [hash] that isn't
/// embedded ([attachmentsIn]), for `BoxCodec.embedAttachment`; everything else
/// stays, in its place. Null if there is none, or [bytes] don't have that hash.
/// A reference with embedded data (damaged too) or a `file` that is no text is
/// left as it is.
Object? embedAttachmentIn(Object? json, String hash, List<int> bytes) {
  if (contentHash(bytes) != hash) return null;
  var changed = false;
  Object? put(Object? value) {
    if (value is List) return [for (final item in value) put(item)];
    if (value is! Map) return value;
    if (_hashOf(value) case final own?) {
      if (own != hash || value['data'] != null || value['file'] is! String?) return value;
      changed = true;
      return <String, Object?>{
        for (final MapEntry(:key, value: stored) in value.entries)
          if (key != 'file' && key != 'data') key as String: key == 'size' && stored != bytes.length ? bytes.length : stored,
        'data': base64Encode(bytes),
      };
    }
    return <String, Object?>{for (final MapEntry(:key, value: inner) in value.entries) key as String: put(inner)};
  }

  final after = put(json);
  return changed ? after : null;
}

String? _hashOf(Object? value) => switch (value) {
  {'hash': final String hash} when value['name'] != null || value['file'] != null || value['data'] != null => hash,
  _ => null,
};

Uint8List? _heldBytes(Object? data, String hash) {
  if (data is! String) return null;
  try {
    final bytes = base64Decode(data);
    return contentHash(bytes) == hash ? bytes : null;
  } on FormatException {
    return null; // damaged: kept as it is, and it holds nothing
  }
}
