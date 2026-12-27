// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The revision a box gets when a conflict is settled, or a step puts a whole box
// back (0315, amending 0120 and 0204), and what compared revisions there.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/line_support.dart';

BoxRecord _sealed(BoxRecord b) =>
    b.withSeal(BoxSeal.tryRead(RawJson.parse('{"box":"${b.id}","rev":"${b.rev}","at":1,"by":"steward"}'))!);

void main() {
  final x = para(['x'], rev: 'x', at: 1), y = para(['y'], rev: 'y', at: 2);
  BoxRecord over(BoxRecord live, BoxRecord other) => live.withConflict(BoxConflict.other(node: other.toRaw(), at: 5));
  final page = pageOf([over(x, y)]);

  group('settling', () {
    test('each choice gives a new revision made from the version kept, as late as the later of the two', () {
      for (final (name, settle, text) in [
        ('keepMine', keepMine, 'x'),
        ('keepOther', keepOther, 'y'),
        ('placeBoth', placeBoth, 'x'),
      ]) {
        final b = boxOf(settle(page, 'b'));
        expect(linesOf(b), [text], reason: name);
        expect(b.rev, isNot(anyOf('x', 'y')), reason: name);
        expect((b.baseRev, b.editedAt), (text, 2), reason: name);
        expect(boxOf(settle(reread(page), 'b')).rev, b.rev, reason: '$name, on another device');
      }
      final copy = placeBoth(page, 'b').nodes.last as BoxRecord;
      expect(copy.rev, 'y', reason: 'the copy is a box of its own');
    });

    test('the same choice under the other name: the same version', () {
      final there = pageOf([over(y, x)]);
      expect(boxOf(keepMine(page, 'b')).rev, boxOf(keepOther(there, 'b')).rev);
      expect(boxOf(keepOther(page, 'b')).rev, boxOf(keepMine(there, 'b')).rev);
      expect(boxOf(keepMine(page, 'b')).rev, isNot(boxOf(keepOther(page, 'b')).rev));
    });

    test('the same choice, whichever button makes it: the same file on every device', () {
      final there = pageOf([over(y, x)]);
      expect(writePage(keepMine(page, 'b')), writePage(keepOther(there, 'b')));
      expect(writePage(keepOther(page, 'b')), writePage(keepMine(there, 'b')));
      // Another device's name, and settled at another time.
      expect(
        writePage(keepMine(page, 'b', device: 'A', at: 50)),
        writePage(keepOther(there, 'b', device: 'B', at: 70)),
      );
    });

    test('also when the settings of the two are merged into it', () {
      final codec = const _Set();
      BoxRecord set(String text, String revoked, int at) => BoxRecord.create(
        id: 'b',
        typeId: 'x.set',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 1, 1),
        data: RawJson.encode({
          't': text,
          's': {
            'v': 1,
            'access': {'codes': <Object?>[], 'revoked': [revoked]},
          },
        }),
        snapshotText: text,
        rev: text,
        at: at,
      );
      final x = set('x', 'one', 1), y = set('y', 'two', 2);
      final here = keepMine(pageOf([over(x, y)]), 'b', codec: codec, device: 'A', at: 50);
      expect('${boxOf(here).data!.decode()}', contains('[one, two]'), reason: 'control');
      expect(writePage(here), writePage(keepOther(pageOf([over(y, x)]), 'b', codec: codec, device: 'B', at: 70)));
    });

    test('one version with other stamps: the file\'s, and nothing left to save', () {
      final one = pageOf([para(['x'], rev: 'x', at: 1)]);
      final versions = [
        one,
        pageOf([para(['x'], rev: 'x')]),
        pageOf([para(['x'], rev: 'x', at: 3)]),
        pageOf([para(['x'], rev: 'x', at: 1).withLayoutRestored(null, rev: 'x', baseRev: 'q')]),
      ];
      for (final m in versions) {
        for (final t in versions) {
          for (final b in [m, pageOf([para(['0'], rev: '0')])]) {
            expect(writePage(mergePage(b, m, t, CodecRegistry(), theirsTime: 9).page), writePage(t));
          }
        }
      }
    });

    test('the same edit in a file without its revision: ours stays', () {
      final m = pageOf([para(['x'], rev: 'x', at: 1)]);
      final t = pageOf([para(['x'], rev: 'x', at: 3).withLayoutRestored(null, rev: null, baseRev: null)]);
      expect(boxOf(mergePage(pageOf([para(['0'], rev: '0')]), m, t, CodecRegistry(), theirsTime: 9).page).rev, 'x');
    });

    test('made on two updated devices while a third has an older build: it ends', () {
      // The older build's choice keeps the version's own revision and stamps, and of
      // one version with two stamps it keeps its own.
      NotedPage older(NotedPage file, NotedPage arrives) {
        final m = boxOf(file), t = boxOf(arrives);
        return sameBoxVersion(m, t) ? file : arrives;
      }

      final there = pageOf([over(y, x)]);
      final asOlder = pageOf([
        para(['x'], rev: boxOf(keepMine(page, 'b')).rev!, at: 1).withLayoutRestored(null, rev: boxOf(keepMine(page, 'b')).rev, baseRev: 'x'),
      ]);
      for (var old in [asOlder, pageOf([x]), keepMine(page, 'b')]) {
        final a = Device(page)..save(), b = Device(there, name: 'B')..save();
        a.page = keepMine(a.page, 'b');
        b.page = keepOther(b.page, 'b');
        var last = a.save();
        b.save();
        var saves = 0;
        for (var before = ''; before != writePage(last);) {
          before = writePage(last);
          for (final d in [b, a]) {
            d.take(last);
            if (writePage(d.page) != writePage(d.file)) {
              last = d.save();
              saves++;
            }
          }
          old = older(old, last);
          if (writePage(old) != writePage(last)) {
            last = old;
            saves++;
          }
          expect(saves, lessThan(6));
        }
        expect({for (final p in [a.page, b.page, old]) writePage(p)}, hasLength(1));
      }
    });

    test('a device that knows only one of the two versions takes the settled one', () {
      final there = pageOf([over(y, x)]);
      for (final settled in [
        keepMine(page, 'b'),
        keepOther(page, 'b'),
        keepMine(there, 'b'),
        keepOther(there, 'b'),
      ]) {
        for (final only in [x, y]) {
          for (final minutes in [0, 60]) {
            final d = Device(pageOf([only]))..save();
            d.clock = minutes * minute;
            final m = d.take(settled);
            expect(m.conflictedIds, isEmpty);
            expect(writePage(d.page), writePage(settled));
          }
        }
      }
    });

    test('settled twice, or undone, before another device sees it: no conflict there', () {
      final z = para(['z'], rev: 'z', at: 0);
      final late = para(['x'], rev: 'x', at: 60 * minute);
      final first = pageOf([over(over(late, para(['y'], rev: 'y', at: 0)), z)]);
      final a = Device(first)..save(), b = Device(first, name: 'B')..save();
      for (var i = 0; i < 2; i++) {
        a.page = keepOther(a.page, 'b', conflict: a.box().conflicts.first);
        a.save();
      }
      expect(texts(a.page), [
        ['z'],
      ], reason: 'control');
      expect(b.take(a.file).conflictedIds, isEmpty);
      expect(writePage(b.page), writePage(a.page));

      final c = Device(pageOf([para(['v'], rev: 'v', at: 0)]))..save(), d = Device(c.file, name: 'D')..save();
      final before = c.box();
      c.clock = 70 * minute;
      d.take(c.saved('1'));
      c.saved('2');
      c.page = (PageHistory()..record(PageChange.replaced(before))).undo(c.page, c.codecs).page!;
      expect(c.box().editedAt, 72 * minute);
      c.put(c.box().withLayoutChange(RawJson.parse('{"col":0,"span":4,"order":"a"}'), newRev: 'l'));
      expect(c.box().editedAt, 72 * minute, reason: 'a layout keeps it');
      c.save();
      expect(d.take(c.file).conflictedIds, isEmpty);
      expect(writePage(d.page), writePage(c.page));
    });

    test('a sealed box, one without a revision and a kept deletion keep theirs', () {
      final sealed = _sealed(x);
      expect(boxOf(keepMine(pageOf([over(sealed, y)]), 'b')).toRaw(), sealed.toRaw());
      expect(boxOf(keepOther(pageOf([over(_sealed(y), _sealed(x))]), 'b')).rev, 'x');
      final bare = x.withLayoutRestored(null, rev: null, baseRev: null);
      expect(boxOf(keepMine(pageOf([over(bare, y)]), 'b')).toRaw(), bare.toRaw());
      final deleted = pageOf([x.withConflict(BoxConflict.deleted(at: 3))]);
      expect(boxOf(keepBox(deleted, 'b')).toRaw(), x.toRaw());
    });
  });

  group('undo and redo of a whole box', () {
    test('a new revision each time, made from the one replaced', () {
      final after = keepOther(page, 'b');
      final h = PageHistory()..record(PageChange.replaced(boxOf(page)));
      final undone = h.undo(after, CodecRegistry()).page!;
      final redone = h.redo(undone, CodecRegistry()).page!;
      expect(texts(undone), texts(page));
      expect(texts(redone), texts(after));
      expect(boxOf(undone).baseRev, boxOf(after).rev);
      expect(boxOf(redone).baseRev, boxOf(undone).rev);
      expect({for (final p in [page, after, undone, redone]) boxOf(p).rev}, hasLength(4));
    });

    test('a sealed box, one without a revision, and the version there already: as recorded', () {
      final bare = x.withLayoutRestored(null, rev: null, baseRev: null);
      for (final (before, now) in [(_sealed(x), y), (bare, y), (over(x, y), x)]) {
        final h = PageHistory()..record(PageChange.replaced(before));
        expect(boxOf(h.undo(pageOf([now]), CodecRegistry()).page!).toRaw(), before.toRaw());
      }
    });

    test('with the settings of now: made from the version replaced, not from one never saved', () {
      final codecs = CodecRegistry()..register(const _Set());
      BoxRecord set(String text, String settings, String rev, int at) => BoxRecord.create(
        id: 'b',
        typeId: 'x.set',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 1, 1),
        data: RawJson.encode({'t': text, 's': settings}),
        snapshotText: text,
        rev: rev,
        at: at,
      );
      final h = PageHistory(settings: CodecBoxSettingsGraft(codecs))
        ..record(PageChange.replaced(set('old', 'code', 'r1', 5)));
      final b = boxOf(h.undo(pageOf([set('new', 'revoked', 'r2', 9)]), codecs).page!);
      expect(b.data!.decode(), {'t': 'old', 's': 'revoked'});
      expect((b.baseRev, b.editedAt), ('r2', 9));
    });
  });

  // The seal certifies the revision, so none of these may give a sealed box
  // another one.
  group('a sealed box keeps its revision, its content and its seal', () {
    void intact(BoxRecord b, BoxRecord sealed) {
      expect(b.isCertifiedSeal, isTrue);
      expect(b.noted['seal'], sealed.noted['seal']);
      expect(sameBoxVersion(b, sealed), isTrue);
      expect(b.baseRev, sealed.baseRev);
    }

    test('settled: kept, chosen, or beside a copy', () {
      final sealed = _sealed(x);
      for (final settled in [
        keepMine(pageOf([over(sealed, y)]), 'b'),
        placeBoth(pageOf([over(sealed, y)]), 'b'),
        keepOther(pageOf([over(y, sealed)]), 'b'),
      ]) {
        intact(boxOf(settled), sealed);
      }
    });

    test('undone and redone, also when it was the version chosen', () {
      final sealed = _sealed(x);
      final open = pageOf([over(y, sealed)]);
      final h = PageHistory()..record(PageChange.replaced(boxOf(open)));
      final undone = h.undo(keepOther(open, 'b'), CodecRegistry()).page!;
      expect(texts(undone), texts(open));
      intact(readNode(boxOf(undone).conflicts.single.node!, fallbackId: 'b') as BoxRecord, sealed);
      intact(boxOf(h.redo(undone, CodecRegistry()).page!), sealed);
    });

    test('a step from before the box was sealed is dropped: it stays sealed', () {
      final sealed = _sealed(y);
      final h = PageHistory()..record(PageChange.replaced(x));
      expect(h.undo(pageOf([sealed]), CodecRegistry()).page, isNull);
      expect(h.canUndo, isFalse);
      expect(h.canRedo, isFalse);
    });

    test('put back by a step: no settings grafted into it', () {
      final codecs = CodecRegistry()..register(const _Set());
      final now = BoxRecord.create(
        id: 'b',
        typeId: 'x.set',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 1, 1),
        data: RawJson.encode({'t': 'new', 's': 'revoked'}),
        snapshotText: 'new',
        rev: 'r2',
      );
      final sealed = _sealed(
        now.withContent(data: RawJson.encode({'t': 'old', 's': 'code'}), dataVersion: 1, snapshotText: 'old', newRev: 'r3'),
      );
      final h = PageHistory(settings: CodecBoxSettingsGraft(codecs))..record(PageChange.replaced(sealed));
      expect(boxOf(h.undo(pageOf([now]), codecs).page!).toRaw(), sealed.toRaw());
    });

    test('merged: with an edit, a layout or other stamps on the other side', () {
      final codecs = CodecRegistry()..register(const ParagraphCodec());
      final base = para(['0'], type: 'x.para', rev: 'r0', at: 1);
      final sealed = _sealed(edited(base, ['0', 's'], rev: 's', at: 2));
      for (final (name, there) in [
        ('an edit', edited(base, ['0', 't'], rev: 't', at: 3)),
        ('an edit of the sealed box', edited(edited(base, ['0', 's'], rev: 's', at: 2), ['0', 's', 't'], rev: 't', at: 3)),
        ('a layout', base.withLayoutChange(RawJson.parse('{"col":0,"span":4,"order":"a"}'), newRev: 'l')),
        ('later stamps', edited(base.withLayoutRestored(null, rev: 'q', baseRev: null), ['0', 's'], rev: 's', at: 9)),
      ]) {
        for (final b in [base, sealed]) {
          for (final (m, t) in [(sealed, there), (there, sealed)]) {
            final merged = mergePage(pageOf([b]), pageOf([m]), pageOf([t]), codecs, theirsTime: 9);
            final r = boxOf(merged.page);
            expect(r.isCertifiedSeal, isTrue, reason: name);
            expect(linesOf(r), ['0', 's'], reason: name);
            expect((r.rev, r.baseRev, r.editedAt), ('s', 'r0', 2), reason: name);
          }
        }
      }
    });

    test('merged with a new layout, neither side having changed the content', () {
      final base = para(['0'], rev: 'r0', at: 1);
      final sealed = _sealed(base.withLayoutRestored(null, rev: 's', baseRev: 'r0'));
      final moved = base.withLayoutChange(RawJson.parse('{"col":0,"span":4,"order":"a"}'), newRev: 'l');
      for (final (m, t) in [(sealed, moved), (moved, sealed)]) {
        final r = boxOf(mergePage(pageOf([base]), pageOf([m]), pageOf([t]), CodecRegistry(), theirsTime: 9).page);
        intact(r, sealed);
      }
    });
  });

  group('the same content under two revisions is one version', () {
    final chosen = keepOther(page, 'b'); // shows y, under a revision of its own
    final copy = pageOf([y]);

    test('a conflict copy that holds the chosen version: no conflict, and it passes the check', () {
      final revs = <String?>{};
      for (final (o, c) in [(chosen, copy), (copy, chosen)]) {
        final m = mergeConflictCopy(o, c, CodecRegistry(), copyTime: 9, topOfChain: true);
        expect(m.conflictedIds, isEmpty);
        expect(texts(m.page), [
          ['y'],
        ]);
        expect(verifyConflictCopyMerge(m.page, o, c, topOfChain: true), isNull);
        revs.add(boxOf(m.page).rev);
      }
      expect(revs, hasLength(1), reason: 'the same on every device');
    });

    test('the re-check of a merged copy (0183): the chosen version holds it', () {
      expect(consumedCopyHeld(chosen, copy, topOfChain: true), isNull);
      expect(consumedCopyHeld(keepMine(page, 'b'), copy, topOfChain: true), isNotNull, reason: 'it was not chosen');
      expect(consumedCopyHeld(placeBoth(page, 'b'), copy, topOfChain: true), isNull, reason: 'in the box beside it');
      expect(consumedCopyHeld(pageOf([boxOf(placeBoth(page, 'b'))]), copy, topOfChain: true), isNotNull, reason: 'that box is gone');
      expect(consumedCopyHeld(pageOf([x]), copy, topOfChain: true), isNotNull, reason: 'control');
    });

    test('a version taken from the recorded ones is no edit of its own (0183)', () {
      expect(nextOwnEnd(copied: y, end: null, from: over(y, x), to: boxOf(keepOther(pageOf([over(y, x)]), 'b'))), isNull);
      final edit = edited(over(y, x), ['y', 'more'], rev: 'z');
      expect(nextOwnEnd(copied: y, end: null, from: over(y, x), to: edit), same(edit), reason: 'control');
      final kept = boxOf(keepMine(pageOf([over(edit, x)]), 'b'));
      expect(nextOwnEnd(copied: y, end: edit, from: over(edit, x), to: kept), same(kept), reason: 'its own was kept');
    });

    test('a merge of the page on both sides: no conflict, and nothing left to save', () {
      final base = pageOf([para(['0'], rev: '0')]);
      for (final (m, t) in [(chosen, copy), (copy, chosen)]) {
        final merged = mergePage(base, m, t, CodecRegistry(), theirsTime: 9);
        expect(merged.conflictedIds, isEmpty);
        expect(writePage(merged.page), writePage(t));
      }
    });

    test('recordLostEdits: a conflict settled by keeping this version records nothing', () {
      final kept = keepMine(page, 'b');
      final now = pageOf([edited(x, ['x', 'there'], rev: 'n')]);
      expect(texts(recordLostEdits(page, kept, kept, now, at: 9).page), [
        ['x', 'there'],
      ]);
    });

    test('recordLostEdits: an edit that is there under another revision records nothing', () {
      final base = pageOf([para(['0'], rev: '0')]);
      final mine = pageOf([edited(boxOf(base), ['x'], rev: 'm')]);
      for (final (text, versions) in [('x', 1), ('q', 2)]) {
        final now = pageOf([para([text], rev: 'n')]);
        expect(texts(recordLostEdits(base, mine, mine, now, at: 9).page), hasLength(versions), reason: text);
      }
    });

    test('settledInFile: a box settled offline is the one the file learned something of', () {
      final other = para(['q'], rev: 'q');
      final theirs = pageOf([over(over(x, y), other)]);
      final r = settledInFile(page, keepMine(page, 'b'), theirs);
      expect(texts(r), texts(theirs));
    });
  });

  group('a merge says which two versions it was made from', () {
    final codecs = CodecRegistry()..register(const ParagraphCodec());
    BoxRecord p(List<String> t, String rev) => para(t, type: 'x.para', rev: rev, at: 1);
    final base = pageOf([p(['0'], 'r0')]);
    final a = pageOf([edited(boxOf(base), ['0', 'a'], rev: 'ra')]);
    final b = pageOf([edited(boxOf(base), ['0', 'b'], rev: 'rb')]);

    test('the revision follows from the two and the text', () {
      final one = boxOf(mergePage(base, a, b, codecs, theirsTime: 9).page);
      final again = boxOf(mergePage(base, a, b, codecs, theirsTime: 10).page);
      final other = boxOf(mergePage(base, b, a, codecs, theirsTime: 9).page);
      expect(again.rev, one.rev);
      expect(other.rev, isNot(one.rev), reason: 'its text is in another order');
      expect((one.baseRev, other.baseRev), ('rb', 'rb'), reason: 'the later, whichever side it is on');
      for (final m in [one, other]) {
        // The one it names. By its revision alone the other can't be told from one
        // a choice was made against.
        expect(consumedCopyHeld(pageOf([m]), b, topOfChain: true), isNull);
        expect(consumedCopyHeld(pageOf([m]), a, topOfChain: true), isNotNull);
        expect(consumedCopyHeld(pageOf([m]), pageOf([p(['q'], 'rq')]), topOfChain: true), isNotNull, reason: 'control');
      }
    });

    test('the same text merged on two devices: the same file, stamps too', () {
      BoxRecord by(BoxRecord b, List<String> text, String rev, String device, int at) => b.withContent(
        data: RawJson.encode(text), dataVersion: 1, snapshotText: text.join('\n'), newRev: rev, device: device, at: at,
      );
      final base = pageOf([p(['0', '1'], 'r0')]);
      // One takes a paragraph out and the other adds one: either way round it reads alike.
      final a = pageOf([by(boxOf(base), ['0'], 'ra', 'A', 5)]), b = pageOf([by(boxOf(base), ['0', '1', 'b'], 'rb', 'B', 3)]);
      final here = mergePage(base, a, b, codecs, theirsTime: 9).page, there = mergePage(base, b, a, codecs, theirsTime: 9).page;
      expect(writePage(here), writePage(there));
      expect((boxOf(here).device, boxOf(here).editedAt), ('A', 5));
    });

    test('the other device takes it, though it names only the version of the first', () {
      final d = Device(base);
      d
        ..save()
        ..page = b
        ..save()
        // It has the other's version too, before its own.
        ..take(a);
      expect(linesOf(d.box()), ['0', 'b', 'a'], reason: 'control');
      final mergedThere = mergePage(b, b, a, codecs, theirsTime: 9);
      expect(mergedThere.conflictedIds, isEmpty);
      final e = Device(b)..line = PageLine();
      e.line
        ..saved(null, base, at: 0)
        ..saved(base, a, at: 1)
        ..saved(a, b, at: 2);
      e.take(mergePage(base, a, b, codecs, theirsTime: 9).page);
      expect(linesOf(e.box()), ['0', 'a', 'b'], reason: 'not b twice');
    });
  });
}

class _Set extends BoxCodec<Map<String, Object?>> {
  const _Set();
  @override
  String get typeId => 'x.set';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => const {};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => json! as Map<String, Object?>;
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => '${data['t']}';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => const AiHidden();
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(Map<String, Object?> data) => data['s'];
  @override
  Map<String, Object?>? withBoxSettings(Map<String, Object?> data, Object? settings) => {...data, 's': settings};
}
