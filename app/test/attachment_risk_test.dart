// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_risk.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

// Which embedded files a page version is the last to hold, and the page with
// them embedded again (lane data-safety, class 2).
void main() {
  const codec = FileCodec();
  final bytes = Uint8List.fromList(utf8.encode('the bytes'));
  final hash = contentHash(bytes);
  final name = '$hash.txt';
  final identity = ContentIdentity.ofBytes(bytes);
  final embedded = AttachmentRef(name: 'a.txt', size: bytes.length, hash: hash, bytes: bytes);
  final folder = embedded.inFolder(name);

  CodecRegistry codecs({bool file = true}) {
    final r = CodecRegistry();
    for (final c in buildModules().codecs.codecs) {
      r.register(c, enabled: file || c.typeId != FileCodec.id);
    }
    return r;
  }

  BoxRecord box(String id, AttachmentRef ref, {String rev = 'r'}) => BoxRecord.create(
    id: id,
    typeId: FileCodec.id,
    dataVersion: 1,
    bounds: const Bounds(0, 0, 100, 50),
    data: RawJson.encode(codec.encode(FileData(ref: ref))),
    snapshotText: '',
    rev: rev,
  );
  NotedPage page(List<BoxRecord> boxes) {
    var p = NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 0));
    for (final b in boxes) {
      p = p.insertNode(b);
    }
    return p;
  }

  AttachmentRef refOf(NotedPage p, String id) => (codec.decode((p.node(id)! as BoxRecord).data!.decode(), 1)!).ref;
  AttachmentRisk risk(List<BoxRecord> older, List<BoxRecord> now, {CodecRegistry? by, Iterable<AttachmentMove> moves = const []}) =>
      attachmentsAtRisk(older: [page(older)], remaining: [page(now)], codecs: by ?? codecs(), moves: moves);

  test('a file moved to the folder is at risk until the folder holds it, and goes back', () {
    final r = risk([box('a', embedded)], [box('a', folder, rev: 'r2')]);
    expect(r.names, {name: identity});
    expect(r.heldBesides({}), isTrue);
    expect(r.heldBesides({name}), isFalse);
    final now = page([box('a', folder, rev: 'r2')]);
    expect(identical(repairAttachments(now, r, {}, codecs()), now), isTrue);
    final back = repairAttachments(now, r, {name}, codecs());
    expect(refOf(back, 'a').bytes, bytes);
    expect((back.node('a')! as BoxRecord).rev, isNot('r2'));
  });

  test('a pasted copy with a new id counts by hash; every reference goes back', () {
    final now = [box('b', folder), box('c', folder)];
    final r = risk([box('a', embedded)], now);
    final back = repairAttachments(page(now), r, {name}, codecs());
    expect([refOf(back, 'b').bytes, refOf(back, 'c').bytes], [bytes, bytes]);
  });

  test('nothing is at risk for a deleted box, another file, the same box, or a copy that stays embedded', () {
    final other = AttachmentRef(name: 'b.txt', size: 1, hash: contentHash([1]), file: '${contentHash([1])}.txt');
    expect(risk([box('a', embedded)], []).isEmpty, isTrue);
    expect(risk([box('a', embedded)], [box('a', other, rev: 'r2')]).isEmpty, isTrue);
    expect(risk([box('a', embedded)], [box('a', embedded)]).isEmpty, isTrue);
    expect(risk([box('a', embedded)], [box('a', folder, rev: 'r2'), box('b', embedded)]).isEmpty, isTrue);
    expect(risk([box('a', folder)], [box('a', folder, rev: 'r2')]).isEmpty, isTrue);
  });

  test('any remaining page that embeds the file holds it (an entry\'s base)', () {
    final r = attachmentsAtRisk(
      older: [page([box('a', embedded)])],
      remaining: [page([box('a', folder, rev: 'r2')]), page([box('a', embedded, rev: 'r0')])],
      codecs: codecs(),
    );
    expect(r.isEmpty, isTrue);
  });

  test('a reference with a refused name is never held by the folder', () {
    final r = risk([box('a', embedded)], [box('a', embedded.inFolder('../x.txt'), rev: 'r2')]);
    expect(r.names, isEmpty);
    expect(r.heldBesides({}), isFalse);
  });

  test('a file only a recorded conflict refers to stays at risk after the repair', () {
    final now = box('a', AttachmentRef(name: 'n', size: 1, hash: contentHash([1]), file: '${contentHash([1])}.txt'), rev: 'r2')
        .withConflicts([BoxConflict.other(node: box('a', folder, rev: 'r3').toRaw(), at: 1)]);
    final r = risk([box('a', embedded)], [now]);
    expect(r.names, {name: identity});
    final back = repairAttachments(page([now]), r, {name}, codecs());
    expect(attachmentsAtRisk(older: [page([box('a', embedded)])], remaining: [back], codecs: codecs()).isEmpty, isFalse);
  });

  group('a box that can\'t be decoded', () {
    final off = codecs(file: false);
    final was = box('a', embedded), now = box('a', folder, rev: 'r2');
    final move = AttachmentMove(embedded: was, folder: now, name: name, identity: identity);

    test('counts by the move this session made, and its data goes back whole, where the box is now', () {
      expect(risk([was], [now], by: off).isEmpty, isTrue, reason: 'nothing is known of it');
      final moved = now.withBounds(const Bounds(5, 5, 100, 50));
      final r = risk([was], [moved], by: off, moves: [move]);
      expect(r.names, {name: identity});
      final back = repairAttachments(page([moved]), r, {name}, off).node('a')! as BoxRecord;
      expect((back.data, back.bounds), (was.data, moved.bounds));
      expect(risk([now], [was], by: off, moves: [move]).isEmpty, isTrue);
    });

    test('that changed since the move is not touched, and stays at risk', () {
      final moved = box('a', folder.inFolder('other-$name'), rev: 'r3');
      final r = risk([was], [moved], by: off, moves: [move]);
      expect(r.heldBesides({name}), isFalse);
      final p = page([moved]);
      expect(identical(repairAttachments(p, r, {name}, off), p), isTrue);
    });
  });
}
