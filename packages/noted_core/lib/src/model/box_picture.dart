// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import '../json/raw_json.dart';

/// The most bytes of PNG a box's picture snapshot (`noted.picture`,
/// file-format 4.2) holds.
const int boxPictureMaxBytes = 64 * 1024;

/// The most pixels on each side of a picture snapshot.
const int boxPictureMaxSide = 1024;

const int _maxBase64 = (boxPictureMaxBytes + 2) ~/ 3 * 4;

/// The stored form of the picture [png], or null when there is none or it
/// can't be one ([isBoxPicture]).
RawJson? encodeBoxPicture(Uint8List? png) =>
    png != null && isBoxPicture(png) ? RawJson.encode(base64Encode(png)) : null;

/// The PNG bytes of the stored picture [stored], or null when it can't be
/// shown: absent, over [boxPictureMaxBytes] (told from its length, before it
/// is decoded), not base64, or not a picture ([isBoxPicture]). Never throws.
Uint8List? decodeBoxPicture(String? stored) {
  if (stored == null || stored.length > _maxBase64) return null;
  try {
    final png = base64Decode(stored);
    return isBoxPicture(png) ? png : null;
  } on FormatException {
    return null;
  }
}

/// Whether [bytes] may be a picture snapshot: at most [boxPictureMaxBytes],
/// a PNG signature and an IHDR chunk, each side 1 to [boxPictureMaxSide]
/// pixels. The image itself isn't decoded.
bool isBoxPicture(Uint8List bytes) {
  // The signature and one whole IHDR chunk.
  if (bytes.length < 33 || bytes.length > boxPictureMaxBytes) return false;
  final d = ByteData.sublistView(bytes);
  if (d.getUint32(0) != 0x89504E47 || d.getUint32(4) != 0x0D0A1A0A) return false;
  if (d.getUint32(8) != 13 || d.getUint32(12) != 0x49484452) return false;
  final width = d.getUint32(16), height = d.getUint32(20);
  return width >= 1 && width <= boxPictureMaxSide && height >= 1 && height <= boxPictureMaxSide;
}
