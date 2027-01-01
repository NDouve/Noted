// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The last step of both page merges. Not exported.

import '../box_api/codec_registry.dart';
import '../model/box_types.dart';
import '../model/ids.dart';
import '../model/page.dart';
import 'conflict_records.dart';
import 'merge_rules.dart';

/// [merged], a merge of [sides], without a derived saved text
/// ([BoxCodec.savedTextIsDerived]) that fits neither side: a merge can combine
/// the boxes that such a text was worked out from.
///
/// A side fits when it has the box with the same data, and has each box that the
/// text is worked out from ([BoxCodec.savedTextReads]) as it is in [merged].
/// With a fitting side the text is that side's (the later one's of two); without
/// one it is what the codec gives for the data alone, which a device that shows
/// the box replaces. The data never changes. A changed text comes under a new
/// revision, since another device can have the old one with the old text.
///
/// Left as it is: a sealed or encrypted box, one without a `rev`, one this
/// device doesn't read, one of a type that any of the pages disallows (0166), and
/// one that took a new id, which a second merge of the same copy finds by its
/// version (under another revision it would add the box again). Nor is a box
/// touched that another program edited ([isEditedOutside]): its text can be that
/// edit. A three-way merge shows one against its [base] too.
NotedPage settleDerivedTexts(
  NotedPage merged,
  List<NotedPage> sides,
  CodecRegistry codecs, {
  NotedPage? base,
}) {
  final pages = [merged, ...sides];
  var out = merged;
  for (final box in merged.nodes) {
    if (box is! BoxRecord ||
        box.rev == null ||
        box.isSealed ||
        isEncryptedBox(box)) {
      continue;
    }
    if (codecs.codecFor(box.typeId)?.savedTextIsDerived != true) continue;
    if (pages.any((page) => page.meta.boxTypeChoice(box.typeId) == false)) {
      continue;
    }
    if (sides.every((side) => side.node(box.id) is! BoxRecord)) continue;
    if (isEditedOutside([for (final page in [...pages, ?base]) page.node(box.id)])) continue;
    final live = codecs.resolve(box);
    if (live is! LiveBox) continue;
    final BoxRecord? next;
    try {
      final read = {
        for (final page in pages)
          for (final n in page.nodes)
            if (n is BoxRecord &&
                live.codec.savedTextReads(
                  live.data,
                  boxId: n.id,
                  typeId: n.typeId,
                ))
              n.id,
      };
      final fitting = [
        for (final side in sides)
          if (side.node(box.id) case final BoxRecord x
              when x.typeId == box.typeId &&
                  x.dataVersion == box.dataVersion &&
                  x.data == box.data &&
                  read.every(
                    (id) => _isSameInput(side.node(id), merged.node(id)),
                  ))
            x,
      ];
      if (fitting.any((x) => x.snapshotText == box.snapshotText)) continue;
      next = fitting.isEmpty
          ? _withText(box, sides, live.codec.snapshotText(live.data), box)
          : _withText(
              box,
              sides,
              fitting.reduce(laterSavedText).snapshotText,
              fitting.reduce(laterSavedText),
            );
    } on Object {
      continue; // a codec that fails says nothing of the text
    }
    if (next != null) out = out.replaceNode(next);
  }
  return out;
}

/// Whether a text worked out from [a] is worked out from [b] too.
bool _isSameInput(CanvasNode? a, CanvasNode? b) {
  if (a is! BoxRecord || b is! BoxRecord) return a?.toRaw() == b?.toRaw();
  return a.typeId == b.typeId &&
      a.dataVersion == b.dataVersion &&
      a.data == b.data &&
      a.noted['seal'] == b.noted['seal'] &&
      sameEncryptionMark(a, b);
}

/// [box] with [text] and the stamps of [writer]; null when it has that text.
/// It is based on [box], or on what [box] was edited from when a side still has
/// that with other data: a check, or a later merge with that version, would
/// else see two edits. [box] itself then differs from it only in the text.
BoxRecord? _withText(
  BoxRecord box,
  List<NotedPage> sides,
  String text,
  BoxRecord writer,
) {
  if (text == box.snapshotText) return null;
  final rev = newId();
  final next = box.withContent(
    data: box.data!,
    dataVersion: box.dataVersion,
    snapshotText: text,
    newRev: rev,
    device: writer.device,
    at: writer.editedAt,
  );
  // A revision this merge made is in no file, so it is no ancestor.
  final isSaved = sides.any(
    (side) => switch (side.node(box.id)) {
      final BoxRecord x => x.rev == box.rev,
      _ => false,
    },
  );
  final isEdited = sides.any(
    (side) => switch (side.node(box.id)) {
      final BoxRecord x => directlyDescends(box, x) && (x.data != box.data || x.dataVersion != box.dataVersion),
      _ => false,
    },
  );
  return isSaved && !isEdited
      ? next
      : next.withLayoutRestored(box.rawLayout, rev: rev, baseRev: box.baseRev);
}
