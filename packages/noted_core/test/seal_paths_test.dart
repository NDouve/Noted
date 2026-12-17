// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Sealed boxes and box labels on the paths that existed before them (task 6):
// merges, conflict settlement, copies, undo. Built from raw node text and
// checked on stored bytes, so each test also runs against a build without
// seals, where it fails.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

class _Plain extends BoxCodec<String> {
  const _Plain();

  @override
  String get typeId => 'test.plain';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => 'snap:$data';
  @override
  AiExposure aiExposure(String data) => AiText(data);
  // Merges by joining, so a codec merge is visible.
  @override
  MergeResult<String> merge(String base, String mine, String theirs) => Merged('$mine+$theirs');
}

// A type whose data holds settings beside its text: {"t": ..., "settings": ...}.
class _WithSettings extends BoxCodec<Map<String, Object?>> {
  const _WithSettings();

  @override
  String get typeId => 'test.settings';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {'t': ''};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => (json! as Map).cast<String, Object?>();
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => 'snap:${data['t']}';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => AiText('${data['t']}');
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(Map<String, Object?> data) => data['settings'];
  @override
  Map<String, Object?>? withBoxSettings(Map<String, Object?> data, Object? settings) => {
    ...data,
    'settings': ?settings,
  };
}

CodecRegistry _codecs() => CodecRegistry()
  ..register(const _Plain())
  ..register(const _WithSettings());

const _sealS1 = '{"box":"s","rev":"s1","at":1000,"by":"steward","reason":"Stage 1"}';

// A box node as stored. [data] is the JSON text of `noted.data`.
BoxRecord _node(
  String id, {
  String type = 'test.plain',
  String data = '"one"',
  String text = 'snap:one',
  String rev = 'r1',
  String? baseRev,
  String? label,
  String? seal,
  String? conflicts,
  int x = 0,
}) {
  final noted = [
    '"type":"$type","v":1,"rev":"$rev","data":$data',
    if (baseRev != null) '"baseRev":"$baseRev"',
    if (label != null) '"label":$label',
    if (seal != null) '"seal":$seal',
    if (conflicts != null) '"conflicts":$conflicts',
  ].join(',');
  final raw = RawJson.trusted(
    '{"id":"$id","type":"text","x":$x,"y":0,"width":100,"height":50,"text":${jsonEncode(text)},"noted":{$noted}}',
  );
  return readNode(raw, fallbackId: id) as BoxRecord;
}

// The certified sealed box: rev s1, sealed at s1.
BoxRecord _sealed({String data = '"one"', String text = 'snap:one', String? conflicts, int x = 0, String? label}) =>
    _node('s', data: data, text: text, rev: 's1', seal: _sealS1, conflicts: conflicts, x: x, label: label ?? '"snapshot"');

// An older build's edit of it: content and rev changed, the seal kept.
BoxRecord _edited({String data = '"two"', String text = 'snap:two', int x = 0}) =>
    _node('s', data: data, text: text, rev: 's2', baseRev: 's1', seal: _sealS1, x: x, label: '"snapshot"');

NotedPage _page(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

BoxRecord _box(NotedPage p, String id) => p.node(id)! as BoxRecord;

String? _seal(BoxRecord b) => b.noted['seal']?.text;
String? _label(BoxRecord b) => b.noted['label']?.text;

List<String> _recordedRevs(BoxRecord b) => [
  for (final c in b.conflicts)
    if (c.node != null) (readNode(c.node!, fallbackId: b.id) as BoxRecord).rev ?? '',
];

class _Edit implements BoxEdit {
  _Edit(this.to);
  final String to;

  @override
  (Object?, BoxEdit) apply(Object? data) => (to, _Edit(data! as String));
}

void main() {
  group('three-way merge (page_merge)', () {
    test('an older build\'s edit of a sealed box is recorded; the certified record stays', () {
      final base = _page([_sealed()]);
      final merged = mergePage(base, base, _page([_edited()]), _codecs(), theirsTime: 5).page;
      final s = _box(merged, 's');
      expect(s.rev, 's1');
      expect(s.data!.text, '"one"');
      expect(_seal(s), _sealS1);
      expect(_recordedRevs(s), ['s2']);
    });

    test('both sides changed a sealed box: no codec merge, mine kept, theirs recorded', () {
      final base = _page([_sealed()]);
      final mine = _page([_node('s', data: '"m"', text: 'snap:m', rev: 'm1', baseRev: 's1', seal: _sealS1)]);
      final theirs = _page([_node('s', data: '"t"', text: 'snap:t', rev: 't1', baseRev: 's1', seal: _sealS1)]);
      final s = _box(mergePage(base, mine, theirs, _codecs(), theirsTime: 5).page, 's');
      expect(s.data!.text, '"m"');
      expect(s.rev, 'm1');
      expect(_seal(s), _sealS1);
      expect(_recordedRevs(s), ['t1']);
    });

    test('the seal is sticky: theirs sealed, mine without the key', () {
      final plain = _node('s', rev: 's1', label: '"snapshot"');
      final merged = mergePage(_page([plain]), _page([plain]), _page([_sealed()]), _codecs(), theirsTime: 5).page;
      expect(_seal(_box(merged, 's')), _sealS1);
    });

    test('the label merges three-way, like fixedHeight', () {
      final base = _page([_node('a')]);
      final theirs = _page([_node('a', label: '"digest"')]);
      expect(_label(_box(mergePage(base, base, theirs, _codecs(), theirsTime: 5).page, 'a')), '"digest"');
      final mine = _page([_node('a', label: '"source"')]);
      expect(_label(_box(mergePage(base, mine, theirs, _codecs(), theirsTime: 5).page, 'a')), '"source"');
      expect(_label(_box(mergePage(theirs, base, theirs, _codecs(), theirsTime: 5).page, 'a')), isNull);
    });

    test('a sealed result keeps the kept side\'s label', () {
      final base = _page([_sealed()]);
      final theirs = _page([_node('s', rev: 's1', seal: _sealS1, label: '"digest"')]);
      expect(_label(_box(mergePage(base, base, theirs, _codecs(), theirsTime: 5).page, 's')), '"snapshot"');
    });
  });

  group('conflict-copy merge', () {
    test('the copy\'s older-build edit is recorded, never taken as newer', () {
      final m = mergeConflictCopy(_page([_sealed()]), _page([_edited()]), _codecs(), copyTime: 5, topOfChain: true);
      final s = _box(m.page, 's');
      expect(s.rev, 's1');
      expect(_seal(s), _sealS1);
      expect(_recordedRevs(s), ['s2']);
      expect(verifyConflictCopyMerge(readPage(writePage(m.page)), _page([_sealed()]), _page([_edited()]), topOfChain: true), isNull);
    });

    test('the copy holds the certified record: it is kept, the original recorded', () {
      final m = mergeConflictCopy(_page([_edited()]), _page([_sealed()]), _codecs(), copyTime: 5, topOfChain: true);
      final s = _box(m.page, 's');
      expect(s.rev, 's1');
      expect(s.data!.text, '"one"');
      expect(_recordedRevs(s), ['s2']);
    });
  });

  group('a sealed copy is held only by its certified record', () {
    test('an older build\'s edit of it does not hold it (consumedCopyHeld)', () {
      expect(consumedCopyHeld(_page([_edited()]), _page([_sealed()]), topOfChain: true), isNotNull);
      expect(consumedCopyHeld(_page([_sealed()]), _page([_sealed()]), topOfChain: true), isNull);
    });

    test('an older build\'s edit of it does not cover it (verifyConflictCopyMerge)', () {
      expect(
        verifyConflictCopyMerge(_page([_edited()]), _page([_edited()]), _page([_sealed()]), topOfChain: true),
        isNotNull,
      );
    });

    test('the same revision, data and snapshot without the seal does not hold it', () {
      final stripped = _node('s', rev: 's1', label: '"snapshot"');
      final copy = _page([_sealed()]);
      expect(consumedCopyHeld(_page([stripped]), copy, topOfChain: true), isNotNull);
      expect(consumedCopyHeld(_page([stripped.withId('n')]), copy, topOfChain: true), isNotNull);
      expect(consumedCopyHeld(_page([_sealed().withId('n')]), copy, topOfChain: true), isNotNull);
      expect(verifyConflictCopyMerge(_page([stripped]), _page([_edited()]), copy, topOfChain: true), isNotNull);
    });

    // Codex run-diff round 1: a seal that names another id no longer certifies.
    test('a box that kept the seal but took another id is not sealed, so it does not hold the sealed box', () {
      final copy = _page([_sealed()]);
      final moved = _sealed().withId('n');
      expect(moved.isSealed, isFalse);
      expect(consumedCopyHeld(_page([moved]), copy, topOfChain: true), isNotNull);
    });

    test('a node foreign to Noted at the box\'s id and an unsealed twin: the certified box is still added', () {
      final foreign = readNode(
        const RawJson.trusted('{"id":"s","type":"text","x":0,"y":0,"width":5,"height":5,"text":"A"}'),
        fallbackId: 's',
      );
      final twin = _node('y', rev: 's1', label: '"snapshot"'); // s1's revision and content, no seal
      final original = _page([foreign, twin]);
      final copy = _page([_sealed()]);
      final m = mergeConflictCopy(original, copy, _codecs(), copyTime: 5, topOfChain: true);
      expect(m.page.nodes.whereType<BoxRecord>().where((b) => b.noted['seal']?.text == _sealS1), hasLength(1), reason: 'the sealed box is kept, under a new id');
      expect(verifyConflictCopyMerge(readPage(writePage(m.page)), original, copy, topOfChain: true), isNull);
      // The page without it does not pass.
      expect(verifyConflictCopyMerge(original, original, copy, topOfChain: true), isNotNull);
    });

    test('a copy box whose seal names another id: the merge still verifies', () {
      final original = _node('s', rev: 's1', label: '"snapshot"');
      final copy = _node('s', rev: 's1', label: '"snapshot"', seal: '{"box":"other","rev":"s1","at":1,"by":"steward"}');
      final m = mergeConflictCopy(_page([original]), _page([copy]), _codecs(), copyTime: 5, topOfChain: true);
      final back = readPage(writePage(m.page));
      expect(verifyConflictCopyMerge(back, _page([original]), _page([copy]), topOfChain: true), isNull);
      expect(consumedCopyHeld(back, _page([copy]), topOfChain: true), isNull);
    });

    test('the same revision, data and snapshot with two different seals: the other sealed version is recorded', () {
      const other = '{"box":"s","rev":"s1","at":2000,"by":"steward","reason":"Other"}';
      final mine = _sealed();
      final theirs = _node('s', rev: 's1', seal: other, label: '"snapshot"');
      final m = mergeConflictCopy(_page([mine]), _page([theirs]), _codecs(), copyTime: 5, topOfChain: true);
      final s = _box(m.page, 's');
      expect(_seal(s), _sealS1);
      expect(s.conflicts, hasLength(1), reason: 'the version with the other seal is recorded');
      expect(verifyConflictCopyMerge(readPage(writePage(m.page)), _page([mine]), _page([theirs]), topOfChain: true), isNull);
    });
  });

  group('conflict settlement', () {
    test('Keep the other version is refused on a sealed box', () {
      final other = _edited().withoutConflicts().toRaw();
      final s = _sealed(conflicts: '[{"node":${other.text},"at":5}]');
      final p = _page([s]);
      expect(identical(keepOther(p, 's', codec: const _Plain()), p), isTrue);
    });

    test('Keep the other version is allowed for the certified record and keeps its bytes', () {
      final certified = _sealed().toRaw();
      final current = _node('s', data: '"two"', text: 'snap:two', rev: 's2', baseRev: 's1', seal: _sealS1,
          conflicts: '[{"node":${certified.text},"at":5}]');
      final out = _box(keepOther(_page([current]), 's', codec: const _Plain()), 's');
      expect(out.toRaw().text, _sealed().toRaw().text);
    });

    test('Keep this version keeps a sealed box\'s rev and bytes; no settings are settled onto it', () {
      final mineData = '{"t":"one","settings":{"v":1,"access":{"revoked":["a"]}}}';
      final otherData = '{"t":"two","settings":{"v":1,"access":{"revoked":["b"]}}}';
      final other = _node('s', type: 'test.settings', data: otherData, text: 'snap:two', rev: 'o1').toRaw();
      final s = _node('s', type: 'test.settings', data: mineData, rev: 's1', seal: _sealS1,
          conflicts: '[{"node":${other.text},"at":5}]');
      final out = _box(keepMine(_page([s]), 's', codec: const _WithSettings()), 's');
      expect(out.rev, 's1');
      expect(out.data!.text, mineData);
      expect(out.isConflicted, isFalse);
      expect(out.toRaw().text, s.withoutConflicts().toRaw().text);
    });

    test('Place both: the copy is unsealed and keeps its label, for a known and an unknown type', () {
      for (final type in ['test.plain', 'test.unknown']) {
        final sealedOther = _node('s', type: type, rev: 's1', seal: _sealS1, label: '"snapshot"').toRaw();
        final mine = _node('s', type: type, data: '"m"', rev: 'm1', conflicts: '[{"node":${sealedOther.text},"at":5}]');
        final p = placeBoth(_page([mine]), 's', codec: type == 'test.plain' ? const _Plain() : null);
        final copy = p.nodes.whereType<BoxRecord>().singleWhere((b) => b.id != 's');
        expect(_seal(copy), isNull, reason: type);
        expect(_label(copy), '"snapshot"', reason: type);
        expect(copy.data!.text, '"one"', reason: type);
        expect(copy.snapshotText, 'snap:one', reason: type);
      }
    });

    test('accepting merged content is refused on a sealed box', () {
      final other = _edited().withoutConflicts().toRaw();
      final p = _page([_sealed(conflicts: '[{"node":${other.text},"at":5}]')]);
      Object? out;
      try {
        out = acceptMerged(p, 's', const _Plain(), 'merged');
      } on Object catch (e) {
        out = e;
      }
      expect(identical(out, p), isTrue);
    });
  });

  group('replay (recordLostEdits, settledInFile)', () {
    test('recordLostEdits keeps the certified record and records the other writer\'s edit', () {
      final base = _page([_sealed()]);
      final mine = _page([_sealed(x: 40)]); // moved here
      final now = _page([_edited()]);
      final r = recordLostEdits(base, mine, mine, now, at: 7).page;
      final s = _box(r, 's');
      expect(s.rev, 's1');
      expect(s.data!.text, '"one"');
      expect(_recordedRevs(s), ['s2']);
    });

    test('settledInFile doesn\'t replace the certified record with the file\'s later rev', () {
      final base = _page([_sealed()]);
      final mine = _page([_sealed()]);
      final recorded = _sealed().toRaw();
      final theirs = _page([
        _node('s', data: '"two"', text: 'snap:two', rev: 's2', baseRev: 's1', seal: _sealS1,
            conflicts: '[{"node":${recorded.text},"at":5}]'),
      ]);
      expect(identical(settledInFile(base, mine, theirs), mine), isTrue);
    });

    // Codex run-diff 2026-12-09 R-1: a label-only change replayed over a file
    // that kept the content and learned a conflict record.
    test('settledInFile keeps mine\'s label change on the file\'s record', () {
      final base = _page([_node('a')]);
      final mine = _page([_node('a', label: '"digest"')]);
      final other = _node('a', data: '"two"', text: 'snap:two', rev: 'r9').toRaw();
      final theirs = _page([_node('a', conflicts: '[{"node":${other.text},"at":5}]')]);
      final out = _box(settledInFile(base, mine, theirs), 'a');
      expect(_label(out), '"digest"');
      expect(out.isConflicted, isTrue, reason: 'the file\'s record is taken');
    });

    test('recordLostEdits puts back mine\'s label change the other writer\'s file lost', () {
      final base = _page([_node('a')]);
      final mine = _page([_node('a', label: '"digest"')]);
      final other = _node('a', data: '"two"', text: 'snap:two', rev: 'r9').toRaw();
      final now = _page([_node('a', conflicts: '[{"node":${other.text},"at":5}]')]);
      final out = _box(recordLostEdits(base, mine, mine, now, at: 7).page, 'a');
      expect(_label(out), '"digest"');
      // Theirs changed the label too and mine didn't: theirs stands.
      final mineSame = _page([_node('a', data: '"one"', x: 9)]);
      final nowLabelled = _page([_node('a', label: '"source"')]);
      expect(_label(_box(recordLostEdits(base, mineSame, mineSame, nowLabelled, at: 7).page, 'a')), '"source"');
    });
  });

  group('copies', () {
    test('a template drops the seal and keeps the label, decoded or not; other bytes unchanged', () {
      final note = _node('s', rev: 's1', seal: _sealS1, label: '"snapshot"');
      final unknown = _node('u', type: 'test.unknown', data: '{"keep":[1, 2]}', rev: 'u1',
          seal: '{"rev":"u1","at":1,"by":"user"}', label: '"source"');
      final out = withoutCopiedSettings(_page([note, unknown]), _codecs());
      final boxes = out.nodes.whereType<BoxRecord>().toList();
      expect(boxes, hasLength(2));
      for (final b in boxes) {
        expect(_seal(b), isNull);
        expect(_label(b), isNotNull);
      }
      expect(boxes[0].data!.text, '"one"');
      expect(boxes[1].data!.text, '{"keep":[1, 2]}');
      expect(boxes[1].snapshotText, 'snap:one');
    });

    test('a template\'s edge naming a sealed box follows its new id', () {
      final note = _node('s', rev: 's1', seal: _sealS1, label: '"snapshot"');
      final other = _node('o', rev: 'o1', x: 200);
      final p = _page([note, other]);
      final page = NotedPage.fromParts(
        p.top.set('edges', RawJson.trusted('[{"id":"e1","fromNode":"s","toNode":"o"}]')),
        p.meta,
        p.nodes,
      );
      final out = withoutCopiedSettings(page, _codecs());
      final copy = out.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != 'o');
      expect(copy.id, isNot('s'));
      expect(out.top['edges']!.text, '[{"id":"e1","fromNode":"${copy.id}","toNode":"o"}]');
    });

    test('a page made from a template holds no seal, even one without "box"', () {
      final t = NotedTemplate.forPage(
        name: 'T',
        page: _page([_node('s', rev: 's1', seal: '{"rev":"s1","at":1,"by":"steward"}', label: '"digest"')]),
      );
      final b = t.instantiatePage(order: 0).nodes.single as BoxRecord;
      expect(_seal(b), isNull);
      expect(_label(b), '"digest"');
    });
  });

  group('undo', () {
    test('a content step whose box is now sealed is dropped, the box left as it is', () {
      final h = PageHistory();
      final before = _page([_node('s', rev: 's1')]);
      h.record(PageChange.content('s', _Edit('zero')));
      // The box is sealed by a synced change that leaves its content alone.
      final now = _page([_node('s', rev: 's1', seal: _sealS1)]);
      h.changedElsewhere(before, now);
      Object? out;
      try {
        out = h.undo(now, _codecs()).page;
      } on Object catch (e) {
        out = e;
      }
      expect(out, isNull);
      expect(h.canUndo, isFalse);
      expect(h.canRedo, isFalse);
    });

    test('undo of a resolution restores the sealed bytes as recorded, never grafted', () {
      final h = PageHistory(settings: CodecBoxSettingsGraft(_codecs()));
      final recordedData = '{"t":"one","settings":{"v":1,"access":{"revoked":["a"]}}}';
      final sealedBox = _node('s', type: 'test.settings', data: recordedData, rev: 's1', seal: _sealS1);
      final current = _node('s', type: 'test.settings', data: '{"t":"one","settings":{"v":1,"access":{"revoked":["b"]}}}', rev: 'x1');
      h.record(PageChange.replaced(sealedBox));
      final out = h.undo(_page([current]), _codecs()).page!;
      expect(_box(out, 's').toRaw().text, sealedBox.toRaw().text);
    });
  });

  test('reload equivalence: labelled and sealed boxes, an older build\'s edit in a conflict copy, Keep this version', () {
    final labelled = _node('a', rev: 'a1', label: '"digest"', x: 300);
    final original = _page([labelled, _sealed()]);
    final copy = _page([labelled, _edited()]);
    final merged = mergeConflictCopy(original, copy, _codecs(), copyTime: 9, topOfChain: true).page;
    final kept = keepMine(merged, 's', codec: const _Plain());
    final reloaded = readPage(writePage(kept));
    expect(writePage(reloaded), writePage(kept));
    final s = _box(reloaded, 's');
    expect(_seal(s), _sealS1);
    expect(s.rev, 's1');
    expect(s.data!.text, '"one"');
    expect(s.isConflicted, isFalse);
    expect(_label(_box(reloaded, 'a')), '"digest"');
  });
}
