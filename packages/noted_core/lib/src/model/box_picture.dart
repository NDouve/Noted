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

// The longest stored text looked at: base64 of the most bytes, in quotes. Its
// `/` may be written `\/`, so up to twice as long. No other escape is allowed
// for: base64 needs none, and a text that uses them may be refused.
const int _maxStoredText = 2 * ((boxPictureMaxBytes + 2) ~/ 3 * 4) + 2;

/// The stored form of the picture [png], or null when there is none or it
/// can't be one ([isBoxPicture]).
RawJson? encodeBoxPicture(Uint8List? png) =>
    png != null && isBoxPicture(png) ? RawJson.encode(base64Encode(png)) : null;

/// The base64 text of the stored picture [stored], or null when it is absent,
/// isn't a string or is too long to be a picture. The length is checked before
/// anything is decoded.
String? boxPictureText(RawJson? stored) {
  if (stored == null || stored.text.length > _maxStoredText) return null;
  final value = stored.decode();
  return value is String ? value : null;
}

/// The PNG bytes of the stored picture [stored] ([boxPictureText]), or null
/// when it can't be shown: none, not base64, or not a picture ([isBoxPicture]).
/// Never throws for a value read from a page.
Uint8List? decodeBoxPicture(RawJson? stored) {
  final text = boxPictureText(stored);
  if (text == null) return null;
  try {
    final png = base64Decode(text);
    return isBoxPicture(png) ? png : null;
  } on FormatException {
    return null;
  }
}

/// Whether [bytes] may be a picture snapshot: at most [boxPictureMaxBytes], a
/// PNG signature, an IHDR chunk with each side 1 to [boxPictureMaxSide] pixels,
/// and whole chunks up to the first IDAT, none of them `acTL` (an animated
/// PNG would play for ever). The image itself isn't decoded.
bool isBoxPicture(Uint8List bytes) {
  // The signature and one whole IHDR chunk.
  if (bytes.length < 33 || bytes.length > boxPictureMaxBytes) return false;
  final d = ByteData.sublistView(bytes);
  if (d.getUint32(0) != 0x89504E47 || d.getUint32(4) != 0x0D0A1A0A) return false;
  if (d.getUint32(8) != 13 || d.getUint32(12) != 0x49484452) return false;
  final width = d.getUint32(16), height = d.getUint32(20);
  if (width < 1 || width > boxPictureMaxSide || height < 1 || height > boxPictureMaxSide) return false;
  // Each chunk: its length, its type, that many bytes, a CRC.
  for (var at = 33; at + 12 <= bytes.length;) {
    final end = at + 12 + d.getUint32(at);
    if (end > bytes.length) return false;
    final type = d.getUint32(at + 4);
    if (type == 0x49444154) return true; // IDAT
    if (type == 0x6163544C) return false; // acTL
    at = end;
  }
  return false;
}
