// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the checks that let the last other copy of a version go may accept as
// proof that it is held: a sealed predecessor, a version placed under a new
// id, a recorded version this build can't read, and a published file that was
// replaced during the cleanup.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

const _sealS1 = '{"box":"s","rev":"s1","at":1000,"by":"steward","reason":"Stage 1"}';
const _unreadable = '{"at":5,"variant":{"text":"only here"}}';

// A box as stored; [data] is its text.
BoxRecord _node(String id, String data, String rev, {String? baseRev, String? seal, String? conflicts}) {
  final noted = [
    '"type":"test.plain","v":1,"rev":"$rev","data":${jsonEncode(data)}',
    if (baseRev != null) '"baseRev":"$baseRev"',
    if (seal != null) '"seal":$seal',
    if (conflicts != null) '"conflicts":$conflicts',
  ].join(',');
  final raw = RawJson.trusted(
    '{"id":"$id","type":"text","x":0,"y":0,"width":100,"height":50,"text":${jsonEncode(data)},"noted":{$noted}}',
  );
  return readNode(raw, fallbackId: id) as BoxRecord;
}

NotedPage _page(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

NotedPage _saved(NotedPage p) => readPage(writePage(p));

void main() {
  group('a sealed version is held only as itself or recorded (area 2026-12-16 R-2)', () {
    final certified = _node('s', 'one', 's1', seal: _sealS1);
    final edited = _node('s', 'two', 's2', baseRev: 's1', seal: _sealS1);

    test('the re-check: an older build\'s edit that names it as base does not hold it', () {
      final merged = _saved(mergeConflictCopy(_page([edited]), _page([certified]), CodecRegistry(), copyTime: 5, topOfChain: true).page);
      expect(consumedCopyHeld(merged, _page([certified]), topOfChain: true), isNull, reason: 'the merge itself holds it');
      expect(
        consumedCopyHeld(_page([edited]), _page([certified]), topOfChain: true),
        isNotNull,
        reason: 'the pre-merge file has only s2: "one" is nowhere in it',
      );
    });

    test('the merge check: a page with only the edit lost the certified version', () {
      expect(verifyConflictCopyMerge(_page([edited]), _page([edited]), _page([certified]), topOfChain: true), isNotNull);
      expect(verifyConflictCopyMerge(_page([edited]), _page([certified]), _page([edited]), topOfChain: true), isNotNull);
    });
  });

  test('Place both holds the other version under its new id (area 2026-12-16 R-5)', () {
    final mine = _node('a', 'mine', 'm1', baseRev: 'b0');
    final theirs = _node('a', 'theirs', 't1', baseRev: 'b0');
    final merged = mergeConflictCopy(_page([mine]), _page([theirs]), CodecRegistry(), copyTime: 5, topOfChain: true).page;
    final placed = _saved(placeBoth(merged, 'a'));
    expect([for (final n in placed.nodes) (n as BoxRecord).snapshotText], ['mine', 'theirs']);
    expect(consumedCopyHeld(placed, _page([theirs]), topOfChain: true), isNull);
  });

  test('Place both holds a version whose settings the copy lost (area 2026-12-16 R-5)', () {
    BoxRecord note(String text, String rev) {
      final data = jsonEncode(stewardNewNoteData(text, code: '3200000000000001'));
      return readNode(
        RawJson.trusted(
          '{"id":"a","type":"text","x":0,"y":0,"width":100,"height":50,"text":"$text",'
          '"noted":{"type":"noted.note","v":1,"rev":"$rev","baseRev":"b0","data":$data}}',
        ),
        fallbackId: 'a',
      ) as BoxRecord;
    }

    final theirs = note('theirs', 't1');
    final merged = mergeConflictCopy(_page([note('mine', 'm1')]), _page([theirs]), CodecRegistry(), copyTime: 5, topOfChain: true).page;
    final placed = _saved(placeBoth(merged, 'a'));
    final copy = placed.nodes.whereType<BoxRecord>().singleWhere((b) => b.id != 'a');
    expect(copy.snapshotText, 'theirs');
    expect(copy.data, isNot(theirs.data), reason: 'the owner is dropped from the copy');
    expect(consumedCopyHeld(placed, _page([theirs]), topOfChain: true), isNull);
  });

  group('Place both: what does not stand for the other version (area 2026-12-16 R-5)', () {
    final mine = _node('a', 'mine', 'm1', baseRev: 'b0');
    final theirs = _node('a', 'theirs', 't1', baseRev: 'b0');
    String? held(List<CanvasNode> disk, List<CanvasNode> copy) =>
        consumedCopyHeld(_page(disk), _page(copy), topOfChain: true);

    test('a box edited after it was placed, or with other content', () {
      expect(held([mine, _node('n', 'theirs', 't1', baseRev: 'b0')], [theirs]), isNull, reason: 'control');
      expect(held([mine, _node('n', 'theirs, edited', 't2', baseRev: 't1')], [theirs]), isNotNull);
      expect(held([mine, _node('n', 'other text', 't1', baseRev: 'b0')], [theirs]), isNotNull);
      expect(held([mine, _node('n', 'theirs', 'x9')], [theirs]), isNotNull, reason: 'a box of its own with the same text');
    });

    test('one box for two copy boxes, or a box the copy has by its id', () {
      final other = _node('b', 'theirs', 't1', baseRev: 'b0');
      final placed = _node('n', 'theirs', 't1', baseRev: 'b0');
      expect(held([mine, _node('b', 'mine', 'm1'), placed], [theirs, other]), isNotNull);
      expect(held([mine, _node('b', 'mine', 'm1'), placed, placed.withId('n2')], [theirs, other]), isNull);
      expect(held([mine, other], [theirs, other]), isNotNull, reason: 'b stands for itself');
    });

    test('the copy\'s own recorded versions are still required', () {
      final recording = _node('a', 'theirs', 't1', baseRev: 'b0', conflicts: '[$_unreadable]');
      final placed = _node('n', 'theirs', 't1', baseRev: 'b0');
      expect(held([mine, placed], [recording]), isNotNull);
      expect(held([_node('a', 'mine', 'm1', conflicts: '[$_unreadable]'), placed], [recording]), isNull);
    });
  });

  group('a merge never drops an unreadable recorded version unseen (t1-storage V-7)', () {
    final a = _node('a', 'base', 'r1', conflicts: '[$_unreadable]');
    BoxRecord edit(String text, String rev) => _node('a', text, rev, baseRev: 'r1', conflicts: '[$_unreadable]');
    bool holds(NotedPage p) => writePage(p).contains(_unreadable);

    test('page merge: the entry is there, or the merge is reported as losing it', () {
      final base = _page([a]);
      for (final (mine, theirs) in [
        (_page([edit('mine', 'm1')]), _page([edit('theirs', 't1')])),
        (_page([edit('mine', 'm1')]), _page([])),
        (_page([]), _page([edit('theirs', 't1')])),
      ]) {
        final merged = mergePage(base, mine, theirs, CodecRegistry(), theirsTime: 5).page;
        expect(holds(merged) || mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: merged) != null, isTrue);
      }
    });

    test('conflict-copy merge and the recovery merge: the same', () {
      final original = _page([edit('mine', 'm1')]);
      final copy = _page([edit('theirs', 't1')]);
      for (final forRecovery in [false, true]) {
        final merged = mergeConflictCopy(original, copy, CodecRegistry(), copyTime: 5, topOfChain: true, forRecovery: forRecovery).page;
        final why = verifyConflictCopyMerge(_saved(merged), original, copy, topOfChain: true, forRecovery: forRecovery);
        expect(holds(merged) || why != null, isTrue);
      }
    });

    test('replay put right after an overwrite: the same', () {
      final base = _page([a]);
      final mine = _page([edit('mine', 'm1')]);
      final r = recordLostEdits(base, mine, mine, _page([edit('theirs', 't1')]), at: 5);
      expect(holds(r.page) || r.recordsLost, isTrue);
    });
  });

}
