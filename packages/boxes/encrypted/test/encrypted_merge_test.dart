// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

BoxRecord _note(String id, String text) {
  const codec = NoteCodec();
  final data = NoteData(noteDoc(text));
  return BoxRecord.create(
    id: id,
    typeId: NoteCodec.id,
    dataVersion: 1,
    bounds: const Bounds(0, 400, 300, 40),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r-$id-$text',
  );
}

// [box] with [data] committed as an edit (a new rev).
BoxRecord _edited(BoxRecord box, EncryptedBoxData data) => commitBox(box, const EncryptedCodec(), data);

void main() {
  late CodecRegistry codecs;

  setUp(() {
    debugSealCounters.reset();
    codecs = CodecRegistry()
      ..register(const NoteCodec())
      ..register(const EncryptedCodec());
  });

  test('both sides changed the body: a conflict is recorded, and nothing is decrypted', () async {
    final (base, key) = await sealedData(inner: noteInner('base'));
    final b = encryptedRecord('e', base);
    final mine = _edited(b, base.withBody(sealBodyFor(key, base, 'mine')));
    final theirs = _edited(b, base.withBody(sealBodyFor(key, base, 'theirs')));
    debugSealCounters.reset();
    final r = mergePage(pageOf([b]), pageOf([mine]), pageOf([theirs]), codecs, theirsTime: 5);
    expect(r.conflictedIds, {'e'});
    final out = r.page.node('e')! as BoxRecord;
    expect(out.data!.text, mine.data!.text);
    final other = readNode(out.conflicts.single.node!, fallbackId: 'e');
    expect((other as BoxRecord).data!.text, theirs.data!.text);
    expect(debugSealCounters.decryptions, 0);
  });

  test('one side changed: that side is taken', () async {
    final (base, key) = await sealedData(inner: noteInner('base'));
    final b = encryptedRecord('e', base);
    final theirs = _edited(b, base.withBody(sealBodyFor(key, base, 'theirs')));
    final r = mergePage(pageOf([b]), pageOf([b]), pageOf([theirs]), codecs, theirsTime: 5);
    expect(r.conflictedIds, isEmpty);
    expect((r.page.node('e')! as BoxRecord).data!.text, theirs.data!.text);
  });

  test('a rewrap on one device against an edit on the other merges', () async {
    final (base, key) = await sealedData(inner: noteInner('base'));
    final (other, _) = await sealedData(scope: 'binder:b1');
    final b = encryptedRecord('e', base);
    final rewrapped = base.withWrap(scope: 'binder:b1', kdf: other.kdf, wrap: other.wrap);
    final edited = base.withBody(sealBodyFor(key, base, 'edited'));
    final r = mergePage(
      pageOf([b]),
      pageOf([_edited(b, rewrapped)]),
      pageOf([_edited(b, edited)]),
      codecs,
      theirsTime: 5,
    );
    expect(r.conflictedIds, isEmpty);
    final out = storedData(r.page, 'e');
    expect(out.scope, 'binder:b1');
    expect(out.wrap, rewrapped.wrap);
    expect(out.body, edited.body);
    expect(debugSealCounters.decryptions, 0);
  });

  // The authenticated data is the scope, the key id and the KDF, never the box's
  // revision: a settled, undone or merged box opens as before (0315).
  test('settled, undone or merged, the box has another revision and still opens', () async {
    final (base, key) = await sealedData(inner: noteInner('base'));
    final b = encryptedRecord('e', base);
    final mine = _edited(b, base.withBody(sealBodyFor(key, base, 'mine')));
    final theirs = _edited(b, base.withBody(sealBodyFor(key, base, 'theirs')));
    final page = mergePage(pageOf([b]), pageOf([mine]), pageOf([theirs]), codecs, theirsTime: 5).page;
    String opened(BoxRecord box) {
      final d = EncryptedBoxData.read(box.data!.decode());
      return '${openBody(key, d.body!, d.kid)}';
    }

    BoxRecord box(NotedPage p) => readPage(writePage(p)).node('e')! as BoxRecord;
    debugSealCounters.reset();
    final h = PageHistory()..record(PageChange.replaced(box(page)));
    final chosen = keepOther(page, 'e');
    final undone = h.undo(chosen, codecs).page!;
    final both = placeBoth(page, 'e');
    final (other, _) = await sealedData(scope: 'binder:b1');
    final rewrapped = _edited(b, base.withWrap(scope: 'binder:b1', kdf: other.kdf, wrap: other.wrap));
    final merged = mergePage(pageOf([b]), pageOf([rewrapped]), pageOf([theirs]), codecs, theirsTime: 5).page;
    expect(debugSealCounters.decryptions, 0, reason: 'none of it opens the box');
    for (final (name, p, text, source) in [
      ('keep this', keepMine(page, 'e'), 'mine', mine),
      ('keep the other', chosen, 'theirs', theirs),
      ('place both', both, 'mine', mine),
      ('undone', undone, 'mine', mine),
      ('redone', h.redo(undone, codecs).page!, 'theirs', theirs),
      ('merged', merged, 'theirs', theirs),
    ]) {
      expect(box(p).rev, isNot(source.rev), reason: name);
      if (name != 'merged') expect(box(p).data!.text, source.data!.text, reason: name);
      expect(opened(box(p)), contains(text), reason: name);
      expect(writePage(p), isNot(contains('"$text"')), reason: name);
    }
    expect(opened(both.nodes.last as BoxRecord), contains('theirs'));
  });

  test('without the module: the page loads, another box is edited and merged, and the encrypted box passes through byte for byte', () async {
    final (data, key) = await sealedData(inner: noteInner(marker));
    final enc = encryptedRecord('e', data);
    final base = pageOf([enc, _note('n', 'base')]);
    final text = enc.data!.text;
    final noModule = CodecRegistry()..register(const NoteCodec());
    final loaded = readPage(writePage(base));
    expect(noModule.resolve(loaded.node('e')! as BoxRecord), isA<UnsupportedBox>());
    // Mine edits the note; theirs edits the encrypted box (on a device with
    // the module).
    final mine = loaded.replaceNode(commitBox(loaded.node('n')! as BoxRecord, const NoteCodec(), NoteData(noteDoc('mine'))));
    final theirs = base.replaceNode(_edited(enc, data.withBody(sealBodyFor(key, data, 'theirs'))));
    final r = mergePage(loaded, mine, theirs, noModule, theirsTime: 5);
    expect(r.conflictedIds, isEmpty);
    final saved = readPage(writePage(r.page));
    expect((saved.node('e')! as BoxRecord).data!.text, (theirs.node('e')! as BoxRecord).data!.text);
    expect((saved.node('n')! as BoxRecord).snapshotText, contains('mine'));
    // Unchanged on both sides: the very same bytes.
    final r2 = mergePage(loaded, mine, base, noModule, theirsTime: 5);
    expect((readPage(writePage(r2.page)).node('e')! as BoxRecord).data!.text, text);
    expect(writePage(r2.page), isNot(contains(marker)));
  });
}
