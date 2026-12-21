// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart' show TextFileCodec, TextFileData;
import 'package:noted_core/noted_core.dart';

/// The box types whose decoded data holds one attachment ([attachmentRefOf]).
const Set<String> attachmentTypeIds = {ImageCodec.id, FileCodec.id, TextFileCodec.id};

/// The attachment a decoded image, file or text file box holds; null for any
/// other data. Read through the modules' decoded data, never their JSON.
AttachmentRef? attachmentRefOf(Object? data) => switch (data) {
  final ImageData d => d.ref,
  final FileData d => d.ref,
  final TextFileData d => d.file,
  _ => null,
};

/// The folder files that retiring the page version [before] for [after]
/// relies on, each with the identity of the embedded bytes it replaces.
///
/// For every box of an attachment type that changed from [before] to [after]
/// (its record or a recorded other version, to depth 64), a folder reference
/// in [after] whose hash only [before] held embedded is a move to the folder:
/// its file must hold those bytes. The reference must name the canonical file
/// for that hash ([attachmentFileName]), with the bytes' length, and the
/// codec must list it ([BoxCodec.folderFiles]).
///
/// Empty when nothing moved to the folder: a deleted box, a box embedded
/// again, other content, and boxes [codecs] can't decode (disallowed,
/// switched off, sealed, unsupported) need no proof. Null when a move can't
/// be checked (an inconsistent reference, two identities for one name, a
/// record nested too deep): the caller keeps [before].
Map<String, ContentIdentity>? attachmentRetirementProofs(NotedPage before, NotedPage after, CodecRegistry codecs) {
  try {
    final proofs = <String, ContentIdentity>{};
    for (final a in after.nodes) {
      if (a is! BoxRecord || !attachmentTypeIds.contains(a.typeId)) continue;
      final b = before.node(a.id);
      if (b is! BoxRecord) continue; // a new box replaces nothing
      if (b.toRaw().text == a.toRaw().text) continue;
      final embeddedBefore = <String, Uint8List>{};
      final embeddedAfter = <String>{};
      final folderAfter = <(AttachmentRef, List<String>)>[];
      if (!_walk(b, codecs, 0, (ref, _) {
        final bytes = ref.bytes;
        if (bytes != null) embeddedBefore[ref.hash] = bytes;
      })) {
        return null;
      }
      if (!_walk(a, codecs, 0, (ref, named) {
        if (ref.isEmbedded) {
          embeddedAfter.add(ref.hash);
        } else if (ref.file != null) {
          folderAfter.add((ref, named));
        }
      })) {
        return null;
      }
      for (final (ref, named) in folderAfter) {
        final bytes = embeddedBefore[ref.hash];
        if (bytes == null || embeddedAfter.contains(ref.hash)) continue;
        final identity = ContentIdentity.ofBytes(bytes);
        final name = ref.file!;
        if (identity.sha256 != ref.hash ||
            identity.length != ref.size ||
            name != attachmentFileName(ref.hash, ref.extension) ||
            !named.contains(name)) {
          return null;
        }
        final had = proofs[name];
        if (had != null && had != identity) return null;
        proofs[name] = identity;
      }
    }
    return proofs;
  } on Object {
    return null;
  }
}

/// Calls [visit] with the attachment and folder files of [n] and of every
/// recorded other version under it that [codecs] can decode. False when a
/// version is nested deeper than 64.
bool _walk(BoxRecord n, CodecRegistry codecs, int depth, void Function(AttachmentRef ref, List<String> named) visit) {
  final r = codecs.resolve(n);
  if (r is LiveBox) {
    final ref = attachmentRefOf(r.data);
    if (ref != null) visit(ref, r.codec.folderFiles(r.data));
  }
  for (final k in n.conflicts) {
    final node = k.node;
    if (node == null) continue; // the other side deleted the box
    BoxRecord? other;
    try {
      other = BoxRecord.tryRead(RawObject.parse(node.text), node);
    } on FormatException {
      other = null;
    }
    if (other == null) continue; // unreadable: opaque, carried as it is
    if (depth >= 64 || !_walk(other, codecs, depth + 1, visit)) return false;
  }
  return true;
}
