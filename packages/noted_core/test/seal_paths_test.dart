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

  // A certified sealed version is held only by the same sealed version, or by a
  // record of it.
  group('held version', () {
    const sealS2 = '{"box":"s","rev":"s1","at":2000,"by":"user","reason":"Stage 1"}';
    // The same version sealed on another device.
    BoxRecord other({int x = 0, String? conflicts}) =>
        _node('s', rev: 's1', seal: sealS2, label: '"snapshot"', x: x, conflicts: conflicts);
    BoxRecord stripped({String id = 's'}) => _node(id, rev: 's1', label: '"snapshot"');
    BoxRecord noRev(BoxRecord b) =>
        readNode(RawJson.trusted(b.toRaw().text.replaceFirst(RegExp('"rev":"[^"]*",'), '')), fallbackId: b.id) as BoxRecord;
    ForeignNode foreign(String id) => readNode(
      RawJson.trusted('{"id":"$id","type":"text","x":0,"y":0,"width":5,"height":5,"text":"F"}'),
      fallbackId: id,
    ) as ForeignNode;
    NotedPage saved(NotedPage p) => readPage(writePage(p));
    List<String?> recordedSeals(BoxRecord b) => [
      for (final c in b.conflicts)
        if (c.node != null) _seal(readNode(c.node!, fallbackId: b.id) as BoxRecord),
    ];
    NotedPage mergeCopy(NotedPage original, NotedPage copy, {int at = 5, bool forRecovery = false}) => saved(
      mergeConflictCopy(original, copy, _codecs(), copyTime: at, topOfChain: true, forRecovery: forRecovery).page,
    );
    String? verify(NotedPage disk, NotedPage original, NotedPage copy, {bool forRecovery = false}) =>
        verifyConflictCopyMerge(disk, original, copy, topOfChain: true, forRecovery: forRecovery);
    String? held(NotedPage disk, NotedPage copy) => consumedCopyHeld(disk, copy, topOfChain: true);

    test('design-review R-4: the unsealed original put back does not hold the certified copy', () {
      expect(held(_page([stripped()]), _page([_sealed()])), isNotNull);
      final merged = mergeCopy(_page([stripped()]), _page([_sealed()]));
      expect(_seal(_box(merged, 's')), _sealS1);
      expect(_box(merged, 's').isConflicted, isFalse, reason: 'nothing new is asked');
      expect(held(merged, _page([_sealed()])), isNull);
    });

    test('design-review R-4: nor does one with a new id', () {
      expect(held(_page([foreign('s'), stripped(id: 'y')]), _page([_sealed()])), isNotNull);
    });

    test('run-diff-5 R-2: an unsealed box with the same revision and content does not stand for the certified one', () {
      final original = _page([foreign('s'), stripped(id: 'y')]);
      final copy = _page([_sealed()]);
      expect(verify(original, original, copy, forRecovery: true), isNotNull);
      for (final forRecovery in [true, false]) {
        final merged = mergeCopy(original, copy, forRecovery: forRecovery);
        expect(merged.nodes, hasLength(3));
        final z = merged.nodes.whereType<BoxRecord>().singleWhere((b) => b.id != 'y');
        expect(recordedSeals(z), [_sealS1]);
        expect(verify(merged, original, copy, forRecovery: forRecovery), isNull);
        expect(held(merged, copy), isNull);
        final again = mergeCopy(mergeCopy(merged, copy, at: 6, forRecovery: forRecovery), copy, at: 7, forRecovery: forRecovery);
        expect(writePage(again), writePage(merged), reason: 'a repeat adds nothing');
      }
    });

    test('run-diff-7 R-2: the same id, content and seal without a rev is not held', () {
      final bare = noRev(_sealed());
      expect(bare.rev, isNull);
      expect(_seal(bare), _sealS1);
      expect(held(_page([bare]), _page([_sealed()])), isNotNull);
    });

    test('area R-2: a changed-after-sealing record does not hold the certified one it was edited from', () {
      expect(held(_page([_edited()]), _page([_sealed()])), isNotNull);
      expect(verify(_page([_edited()]), _page([_edited()]), _page([_sealed()])), isNotNull);
    });

    test('the check of a merge refuses a page whose certified box lost its seal', () {
      final original = _page([_sealed()]);
      expect(verify(_page([stripped()]), original, _page([stripped()])), isNotNull);
      expect(verify(_page([stripped()]), original, original), isNotNull);
      expect(verify(original, original, _page([stripped()])), isNull);
    });

    test('recordLostEdits: a seal-stripped version of the certified record is recorded, the record kept', () {
      final base = _page([_sealed()]);
      final mine = _page([_sealed(x: 40)]);
      final now = _page([stripped()]);
      final r = saved(recordLostEdits(base, mine, mine, now, at: 7).page);
      expect(_seal(_box(r, 's')), _sealS1);
      expect(_box(r, 's').rev, 's1');
      expect(_recordedRevs(_box(r, 's')), ['s1']);
      expect(identical(recordLostEdits(base, mine, mine, r, at: 8).page, r), isTrue);
    });

    test('recordLostEdits: a seal made here is recorded on the box another device sealed', () {
      final base = _page([stripped()]);
      final mine = _page([_sealed()]);
      final r = saved(recordLostEdits(base, mine, mine, _page([other()]), at: 7).page);
      expect(_seal(_box(r, 's')), sealS2);
      expect(recordedSeals(_box(r, 's')), [_sealS1]);
      expect(identical(recordLostEdits(base, mine, mine, r, at: 8).page, r), isTrue);
    });

    test('recordLostEdits: a certified box the merge kept under a new id is put back when the file loses it', () {
      final mine = _page([_sealed()]);
      final file = _page([stripped(id: 'y'), foreign('s')]);
      final landed = mergeCopy(file, mine, forRecovery: true);
      expect(landed.nodes, hasLength(3));
      final z = landed.nodes.whereType<BoxRecord>().singleWhere((b) => b.id != 'y');
      final r = saved(recordLostEdits(_page([]), mine, landed, file, at: 7, structure: false).page);
      expect(recordedSeals(_box(r, z.id)), contains(_sealS1));
      expect(held(r, mine), isNull);
      expect(identical(recordLostEdits(_page([]), mine, landed, r, at: 8, structure: false).page, r), isTrue);
    });

    test('recordLostEdits: a certified box kept beside a foreign node at its id keeps its seal, once', () {
      final mine = _page([_sealed()]);
      final now = _page([foreign('s')]);
      final r = saved(recordLostEdits(_page([]), mine, mine, now, at: 7).page);
      expect(recordedSeals(r.nodes.whereType<BoxRecord>().single), [_sealS1]);
      expect(recordLostEdits(_page([]), mine, mine, r, at: 8).page.nodes, hasLength(2));
    });

    test('three-way: a certified box beside a foreign node at its id keeps its seal', () {
      final mine = _page([foreign('s')]);
      final merged = saved(mergePage(_page([]), mine, _page([_sealed()]), _codecs(), theirsTime: 5).page);
      expect(recordedSeals(merged.nodes.whereType<BoxRecord>().single), [_sealS1]);
    });

    test('settledInFile: the file\'s unsealed version does not take the certified one\'s place', () {
      final base = _page([stripped()]);
      final mine = _page([_sealed()]);
      final theirs = _page([
        _node('s', rev: 's1', label: '"snapshot"', conflicts: '[{"node":${_edited().toRaw().text},"at":5}]'),
      ]);
      final settled = settledInFile(base, mine, theirs);
      expect(_seal(_box(settled, 's')), _sealS1);
      final merged = mergePage(base, settled, theirs, _codecs(), theirsTime: 5).page;
      expect(_seal(_box(merged, 's')), _sealS1);
      expect(_recordedRevs(_box(merged, 's')), ['s2']);
    });

    test('mergeLosesRecord: a recorded certified version shown without its seal is lost', () {
      final a = _node('s', data: '"m"', text: 'snap:m', rev: 'm1', conflicts: '[{"node":${_sealed().toRaw().text},"at":5}]');
      String? lost(BoxRecord merged) =>
          mergeLosesRecord(base: null, mine: _page([a]), theirs: _page([_node('s')]), merged: _page([merged]));
      expect(lost(stripped()), isNotNull);
      expect(lost(_sealed()), isNull);
    });

    test('settling an unsealed version leaves the certified one with the same content recorded', () {
      final mine = _node('s', data: '"m"', text: 'snap:m', rev: 'm1',
          conflicts: '[{"node":${stripped().toRaw().text},"at":5},{"node":${_sealed().toRaw().text},"at":6}]');
      final out = _box(keepMine(_page([mine]), 's', codec: const _Plain()), 's');
      expect(recordedSeals(out), [_sealS1]);
    });

    test('Keep this version settles another seal of the same content; Place both of it settles nothing', () {
      final p = _page([_sealed(conflicts: '[{"node":${other().toRaw().text},"at":5}]')]);
      List<BoxConflict> settled(NotedPage after) =>
          recordsSettledBetween(_box(p, 's'), _box(after, 's'), after.nodes.whereType<BoxRecord>());
      expect(settled(keepMine(p, 's', codec: const _Plain())), _box(p, 's').conflicts);
      expect(settled(placeBoth(p, 's', codec: const _Plain())), isEmpty);
    });

    test('two seals: both are kept, and a merge repeated three times gives the same bytes', () {
      for (final forRecovery in [true, false]) {
        final original = _page([_sealed()]);
        final copy = _page([other(x: 30)]);
        final first = mergeCopy(original, copy, forRecovery: forRecovery);
        expect(_seal(_box(first, 's')), _sealS1);
        expect(recordedSeals(_box(first, 's')), [sealS2]);
        expect(verify(first, original, copy, forRecovery: forRecovery), isNull);
        expect(held(first, copy), isNull);
        expect(held(original, copy), isNotNull);
        final third = mergeCopy(mergeCopy(first, copy, at: 6, forRecovery: forRecovery), copy, at: 7, forRecovery: forRecovery);
        expect(writePage(third), writePage(first));
        // The other device's page, which kept its own seal.
        final crossed = mergeCopy(copy, original, forRecovery: forRecovery);
        final both = mergeCopy(first, crossed, at: 8, forRecovery: forRecovery);
        expect(writePage(both), writePage(first));
        expect(verify(both, first, crossed, forRecovery: forRecovery), isNull);
        expect(held(first, crossed), isNull);
      }
    });

    // Two devices, one file: each merges what it finds into what it has.
    test('two devices that sealed one box reach one page, and a settled seal is asked about once more at most', () {
      for (final (theirSeal, content) in [(sealS2, 'one'), (sealS2.replaceFirst('"s1"', '"q1"'), 'q')]) {
        final sealedThere = _node('s', data: '"$content"', text: 'snap:$content',
            rev: content == 'one' ? 's1' : 'q1', seal: theirSeal, label: '"snapshot"');
        NotedPage merge(NotedPage base, NotedPage mine, NotedPage theirs) {
          final out = mergePage(base, mine, theirs, _codecs(), theirsTime: 5).page;
          expect(mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: out), isNull);
          return saved(out);
        }

        final start = _page([stripped()]);
        final a = _page([_sealed()]), b = _page([sealedThere]);
        // Both merged the other's file at once.
        var onA = merge(start, a, b), onB = merge(start, b, a);
        expect(recordedSeals(_box(onA, 's')), [theirSeal]);
        expect(recordedSeals(_box(onB, 's')), [_sealS1]);
        onB = merge(a, onB, onA);
        final file = onB;
        onA = merge(onA, onA, file);
        expect(writePage(onA), writePage(file), reason: 'the page stops changing');
        expect(writePage(merge(file, onB, onA)), writePage(file));
        expect(_box(file, 's').conflicts, hasLength(1));
        expect('"seal"'.allMatches(writePage(file)), hasLength(2), reason: 'nothing nests');
        // Settled on one device, either way: the other, which moved it, shows that.
        // Where the version it showed was replaced, that one is recorded there.
        for (final (keep, asked) in [(keepMine, false), (keepOther, true)]) {
          final settled = keep(file, 's', codec: const _Plain());
          expect(_box(settled, 's').isConflicted, isFalse);
          final moved = file.replaceNode(_box(file, 's').withBounds(const Bounds(70, 0, 100, 50)));
          for (final (m, again) in [(merge(file, moved, settled), asked), (merge(file, settled, moved), false)]) {
            expect(_seal(_box(m, 's')), _seal(_box(settled, 's')));
            expect(recordedSeals(_box(m, 's')), [if (again) _seal(_box(file, 's'))]);
          }
        }
      }
    });

    test('three-way: a certified version with other content that neither side records is still recorded', () {
      final theirs = _node('s', data: '"q"', text: 'snap:q', rev: 'q1', seal: '{"box":"s","rev":"q1"}');
      final base = _page([_sealed()]);
      final s = _box(mergePage(base, base, _page([theirs]), _codecs(), theirsTime: 5).page, 's');
      expect(_seal(s), _sealS1);
      expect(_recordedRevs(s), ['q1']);
    });

    test('a seal this build can not read is kept, beside the certified one', () {
      const newer = '{"box":"s","v2":{"rev":["s1"]},"at":9}';
      final odd = _node('s', rev: 's1', seal: newer, label: '"snapshot"');
      final base = _page([stripped()]);
      for (final (m, t) in [(_sealed(), odd), (odd, _sealed())]) {
        final three = _box(mergePage(base, _page([m]), _page([t]), _codecs(), theirsTime: 5).page, 's');
        final copy = _box(mergeCopy(_page([m]), _page([t])), 's');
        for (final s in [three, copy]) {
          expect(_seal(s), _sealS1);
          expect(recordedSeals(s), [newer]);
        }
      }
      expect(held(_page([stripped()]), _page([odd])), isNotNull);
      expect(held(_page([odd]), _page([odd])), isNull);
    });

    // Another version recorded on a box, as an entry of its `conflicts`.
    String entry(String data) => '{"node":${_node('s', data: '"$data"', text: 'snap:$data', rev: data).toRaw().text},"at":3}';

    test('two seals with versions of their own: those are combined, nothing nests, and a moved copy adds nothing', () {
      final original = _page([_sealed(conflicts: '[${entry('e1')}]')]);
      NotedPage copy(int x) => _page([other(x: x, conflicts: '[${entry('e2')}]')]);
      final first = mergeCopy(original, copy(30));
      expect(_box(first, 's').conflicts.map((c) => (readNode(c.node!, fallbackId: 's') as BoxRecord).rev), ['e1', 'e2', 's1']);
      expect(_box(first, 's').conflicts.every((c) => c.inner.isEmpty), isTrue);
      expect(writePage(mergeCopy(first, copy(60), at: 6)), writePage(first));
      expect(verify(first, first, copy(60)), isNull);
      expect(held(first, copy(60)), isNull);
      final base = _page([stripped()]);
      final three = mergePage(base, _page([_sealed()]), copy(30), _codecs(), theirsTime: 5).page;
      expect(_box(three, 's').conflicts.every((c) => c.inner.isEmpty), isTrue);
      expect(_box(three, 's').conflicts, hasLength(2));
    });

    test('the other sealed version with an entry this build can not read is recorded whole', () {
      const newer = '{"v9":{"node":1}}';
      final copy = _page([other(conflicts: '[$newer]')]);
      final known = '[{"node":${other().toRaw().text},"at":4}]';
      for (final original in [_page([_sealed()]), _page([_sealed(conflicts: known)])]) {
        final s = _box(mergeCopy(original, copy), 's');
        expect(s.conflicts.last.node, _box(copy, 's').toRaw());
      }
      expect(held(_page([_sealed(conflicts: known)]), copy), isNotNull);
    });

    test('a certified box beside a foreign node keeps its own versions, once, also when they are not a list', () {
      for (final conflicts in ['[${entry('e1')}]', '{"v9":1}']) {
        final copy = _page([_sealed(conflicts: conflicts)]);
        final merged = mergeCopy(_page([foreign('s')]), copy);
        expect(verify(merged, _page([foreign('s')]), copy), isNull);
        expect(held(merged, copy), isNull);
        expect(writePage(mergeCopy(merged, copy, at: 6)), writePage(merged));
        final z = merged.nodes.whereType<BoxRecord>().single;
        expect(z.toRaw().text, contains(conflicts.substring(1, conflicts.length - 1)));
        if (!conflicts.startsWith('[')) continue;
        // Edited under its new id: the record still holds the certified one.
        final edited = merged.replaceNode(_node(z.id, data: '"z"', text: 'snap:z', rev: 'z2', conflicts: z.noted['conflicts']!.text));
        expect(held(edited, copy), isNull);
      }
    });

    test('the check of a merge refuses the unsealed version for the copy\'s certified one', () {
      expect(verify(_page([stripped()]), _page([stripped()]), _page([_sealed()])), isNotNull);
    });

    test('a record of the certified version goes when the box is that version, unless it says more', () {
      final record = _sealed().toRaw().text;
      final inner = _sealed(conflicts: '[${entry('e1')}]').toRaw().text;
      for (final (e, kept) in [('{"node":$record,"at":5}', false), ('{"node":$inner,"at":5}', true), ('{"node":$record,"at":5,"x":1}', true)]) {
        final original = _page([_node('s', data: '"m"', text: 'snap:m', rev: 'm1', conflicts: '[$e]')]);
        final copy = _page([_sealed()]);
        final merged = mergeCopy(original, copy);
        expect(_seal(_box(merged, 's')), _sealS1);
        expect(_box(merged, 's').conflicts.any((c) => c.raw.text == e), kept);
        expect(verify(merged, original, copy), isNull);
      }
    });

    test('recordLostEdits: another copy of the box does not hide the certified one\'s new id', () {
      final mine = _page([_sealed()]);
      final z = _node('z', rev: 's1', seal: _sealS1, label: '"snapshot"', conflicts: '[{"node":${_sealed().toRaw().text},"at":5}]');
      final now = _page([stripped()]);
      final r = recordLostEdits(_page([]), mine, _page([stripped(), z]), now, at: 7, structure: false).page;
      expect(r.node('z'), isNotNull);
    });

    test('recordLostEdits: a certified version the file records from another place is not recorded twice', () {
      final now = _page([other(conflicts: '[{"node":${_sealed(x: 40).toRaw().text},"at":5}]')]);
      expect(identical(recordLostEdits(_page([stripped()]), _page([_sealed()]), _page([_sealed()]), now, at: 7).page, now), isTrue);
    });

    test('settledInFile: another seal, or a record without the seal, does not take the certified one\'s place', () {
      final base = _page([stripped()]);
      final mine = _page([_sealed()]);
      final q = _node('s', data: '"q"', text: 'snap:q', rev: 'q1', seal: '{"box":"s","rev":"q1"}',
          conflicts: '[{"node":${stripped().toRaw().text},"at":5}]');
      for (final theirs in [_page([q]), _page([other(conflicts: '[${entry('e1')}]')])]) {
        expect(identical(settledInFile(base, mine, theirs), mine), isTrue);
      }
      // Shown without its seal and recorded with it: the certified one is shown.
      final both = _page([_node('s', rev: 's1', label: '"snapshot"', conflicts: '[{"node":${_sealed().toRaw().text},"at":5}]')]);
      expect(identical(settledInFile(base, mine, both), mine), isTrue);
    });

    test('three-way: the other device\'s sealed version is taken where it records the one this device has', () {
      final base = _page([_sealed()]);
      final theirs = _page([other(conflicts: '[{"node":${_sealed().toRaw().text},"at":5}]')]);
      expect(writePage(mergePage(base, base, theirs, _codecs(), theirsTime: 6).page), writePage(theirs));
    });

    test('three-way without landed marks: a certified box beside a foreign node keeps its seal', () {
      final merged = mergePage(_page([]), _page([foreign('s')]), _page([_sealed()]), _codecs(), theirsTime: 5, markLanded: false).page;
      expect(recordedSeals(merged.nodes.whereType<BoxRecord>().single), [_sealS1]);
    });

    // Fix pass 1: a merge of two seals drops neither on the base's word alone.
    String rec(BoxRecord b) => '{"node":${b.toRaw().text},"at":5}';
    BoxRecord third({String? conflicts}) =>
        _node('s', data: '"q"', text: 'snap:q', rev: 'q1', seal: '{"box":"s","rev":"q1"}', conflicts: conflicts);
    NotedPage merge3(NotedPage base, NotedPage mine, NotedPage theirs) {
      final out = mergePage(base, mine, theirs, _codecs(), theirsTime: 5).page;
      expect(mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: out), isNull);
      return saved(out);
    }

    // The result of [merge3], the same when the same page arrives again, twice.
    BoxRecord merged3(BoxRecord base, BoxRecord mine, BoxRecord theirs) {
      final file = _page([theirs]);
      final out = merge3(_page([base]), _page([mine]), file);
      final again = merge3(file, merge3(file, out, file), file);
      expect(writePage(again), writePage(out), reason: 'a repeat adds nothing');
      return _box(out, 's');
    }

    test('RA-1: two seals, the page of before the merge comes back: it is shown, the replaced one recorded', () {
      final base = _sealed(conflicts: '[${rec(other())}]');
      final r = merged3(base, base, other());
      expect(_seal(r), sealS2);
      expect(recordedSeals(r), [_sealS1]);
      expect(mergePage(_page([base]), _page([base]), _page([other()]), _codecs(), theirsTime: 5).conflictedIds, {'s'});
    });

    test('RA-1: two seals, the other settled here and its page comes back: this side\'s is shown, the other recorded', () {
      final base = _sealed(conflicts: '[${rec(other())}]');
      final r = merged3(base, _sealed(), other());
      expect(_seal(r), _sealS1);
      expect(recordedSeals(r), [sealS2]);
    });

    test('RA-1: two seals, the recorded one chosen here and the page of before comes back: it is recorded', () {
      final base = other(conflicts: '[${rec(_sealed())}]');
      final r = merged3(base, _sealed(), other());
      expect(_seal(r), _sealS1);
      expect(recordedSeals(r), [sealS2]);
    });

    test('RA-1: a certified record the arriving page has nowhere is kept with it, at any depth', () {
      final q = rec(third());
      final deep = rec(_node('s', data: '"d"', text: 'snap:d', rev: 'd1', conflicts: '[$q]'));
      for (final (mine, theirs, seal, want) in [
        (_sealed(conflicts: '[${rec(other())},$q]'), other(), sealS2, {'q1', 's1'}),
        (_sealed(conflicts: '[${rec(other())},$deep]'), other(), sealS2, {'d1', 's1'}),
        (_sealed(conflicts: '[$q]'), other(conflicts: '[${rec(_sealed())}]'), sealS2, {'q1', 's1'}),
        (_sealed(conflicts: '[$q]'), stripped(), _sealS1, {'q1'}),
      ]) {
        final r = merged3(mine, mine, theirs);
        expect(_seal(r), seal);
        expect(_recordedRevs(r).toSet(), want);
        expect(r.conflicts, hasLength(want.length));
      }
      // One the arriving page holds inside a record is not taken twice.
      final base = _sealed(conflicts: '[$q]');
      expect(merged3(base, base, other(conflicts: '[${rec(_sealed())},$deep]')).conflicts, hasLength(2));
    });

    test('RA-1: a node that isn\'t a box at a certified box\'s id is recorded on it, once', () {
      final base = _page([_sealed()]);
      final theirs = _page([foreign('s')]);
      final first = mergePage(base, base, theirs, _codecs(), theirsTime: 5);
      final s = _box(saved(first.page), 's');
      expect(_seal(s), _sealS1);
      expect(s.conflicts.single.node, foreign('s').toRaw());
      expect(first.conflictedIds, {'s'});
      expect(writePage(merge3(saved(first.page), saved(first.page), theirs)), writePage(saved(first.page)));
    });

    test('RA-1: a choice between two seals on either device, in any order: one page, one more question at most', () {
      for (final keep in [keepMine, keepOther]) {
        for (final otherMoved in [true, false]) {
          for (final order in ['chooser first', 'other first', 'crossed']) {
            final why = '${keep == keepMine ? 'mine' : 'other'}, moved: $otherMoved, $order';
            final start = _page([_sealed(conflicts: '[${rec(other())}]')]);
            var file = start;
            final page = [
              saved(keep(start, 's', codec: const _Plain())),
              if (otherMoved) start.replaceNode(_box(start, 's').withBounds(const Bounds(70, 0, 100, 50))) else start,
            ];
            final chosen = _seal(_box(page[0], 's'));
            final base = [start, start];
            void sync(int d, NotedPage from) {
              final out = merge3(base[d], page[d], from);
              expect(writePage(merge3(from, merge3(from, out, from), from)), writePage(out), reason: why);
              base[d] = page[d] = file = out; // saved: the base is what was written
            }

            void round() {
              for (final d in order == 'other first' ? [1, 0] : [0, 1]) {
                sync(d, file);
              }
            }

            if (order == 'crossed') {
              final [a, b] = [...page];
              sync(0, b);
              sync(1, a);
            }
            for (var i = 0; i < 3; i++) {
              round();
            }
            final settled = writePage(page[0]);
            expect(writePage(page[1]), settled, reason: why);
            for (var i = 0; i < 3; i++) {
              round();
              expect([writePage(page[0]), writePage(page[1])], [settled, settled], reason: '$why: it stops changing');
            }
            final s = _box(page[0], 's');
            expect(_seal(s), chosen, reason: why);
            expect(s.conflicts.length, lessThanOrEqualTo(1), reason: why);
            expect(s.conflicts.every((c) => c.inner.isEmpty), isTrue, reason: why);
            if (keep == keepOther) expect(recordedSeals(s), [_sealS1], reason: '$why: the replaced one stays recorded');
            // Asked once more, on the other device: the same answer ends it.
            page[1] = saved(keepMine(page[1], 's', codec: const _Plain()));
            for (var i = 0; i < 3; i++) {
              round();
            }
            for (final p in page) {
              expect(_seal(_box(p, 's')), chosen, reason: why);
              expect(_box(p, 's').isConflicted, isFalse, reason: why);
            }
          }
        }
      }
    });

    test('RA-1: recordLostEdits: a certified version of a settled record is recorded when the file has the other alone', () {
      final base = _page([_sealed(conflicts: '[${rec(other())}]')]);
      for (final mine in [_page([_sealed()]), _page([_sealed(x: 40, conflicts: '[${rec(other())}]')])]) {
        final r = saved(recordLostEdits(base, mine, mine, _page([other()]), at: 7).page);
        expect(_seal(_box(r, 's')), sealS2);
        expect(recordedSeals(_box(r, 's')), [_sealS1]);
        expect(identical(recordLostEdits(base, mine, mine, r, at: 8).page, r), isTrue);
      }
    });

    test('R-3: the check of a merge takes a sealed version recorded whole as holding its own records', () {
      const newer = '{"v9":{"node":1}}';
      final copy = _page([other(conflicts: '[$newer]')]);
      final original = _page([_sealed()]);
      final merged = mergeCopy(original, copy);
      expect(verify(merged, original, copy), isNull);
      expect(held(merged, copy), isNull);
      expect(verify(merged, merged, copy), isNull);
      // Recorded without it, the entry is lost.
      expect(verify(_page([_sealed(conflicts: '[${rec(other())}]')]), original, copy), isNotNull);
      expect(verify(_page([_sealed(conflicts: '[${rec(other(conflicts: '[{"v9":{"node":2}}]'))}]')]), original, copy), isNotNull);
    });

    test('R-4: a certified box that took a new id with its version recorded is reported as conflicted', () {
      final here = _page([foreign('s')]), there = _page([_sealed()]);
      for (final flag in [true, false]) {
        for (final m in [
          mergePage(_page([]), here, there, _codecs(), theirsTime: 5, markLanded: flag),
          mergeConflictCopy(here, there, _codecs(), copyTime: 5, topOfChain: true, forRecovery: flag),
        ]) {
          expect(m.conflictedIds, {m.page.nodes.whereType<BoxRecord>().single.id});
        }
        // One that isn't sealed is not in conflict under its new id.
        expect(mergePage(_page([]), here, _page([stripped()]), _codecs(), theirsTime: 5, markLanded: flag).conflictedIds, isEmpty);
      }
    });

    // The certified record as another writer left it: a field added, or changed.
    BoxRecord variant(String from, String to) {
      final text = _sealed().toRaw().text.replaceFirst(from, to);
      expect(text, isNot(_sealed().toRaw().text));
      return readNode(RawJson.trusted(text), fallbackId: 's') as BoxRecord;
    }

    test('RA-3: a record of the box\'s own version stays while it says more than where the box is', () {
      for (final (from, to, kept) in [
        ('"type":"text"', '"type":"text","color":"1"', true),
        ('"v":1', '"v":1,"x9":{"a":1}', true),
        ('"v":1', '"v":1,"baseRev":"b0"', true),
        ('"v":1', '"v":1,"at":77', true),
        ('"v":1', '"v":1,"device":"d1"', true),
        ('"x":0', '"x":70', false),
        ('"label":"snapshot"', '"label":"digest"', false),
        ('"v":1', '"v":1,"landed":{"at":5}', false),
        ('"v":1', '"v":1,"fixedHeight":true', false),
      ]) {
        final e = rec(variant(from, to));
        final original = _page([_node('s', data: '"m"', text: 'snap:m', rev: 'm1', conflicts: '[$e]')]);
        final copy = _page([_sealed()]);
        bool has(NotedPage p) => _box(p, 's').conflicts.any((c) => c.raw.text == e);
        final merged = mergeCopy(original, copy);
        expect(has(merged), kept, reason: to);
        expect(verify(merged, original, copy), isNull, reason: to);
        expect(writePage(mergeCopy(mergeCopy(merged, copy, at: 6), copy, at: 7)), writePage(merged), reason: to);
        expect(has(merge3(_page([stripped()]), copy, original)), kept, reason: to);
        // The same at the check for lost records, and in the replay of a landed page.
        final bare = _page([_sealed()]);
        expect(mergeLosesRecord(base: null, mine: original, theirs: copy, merged: bare), kept ? isNotNull : isNull, reason: to);
        final r = saved(recordLostEdits(_page([]), original, original, bare, at: 7).page);
        expect(has(r), kept, reason: to);
        expect(identical(recordLostEdits(_page([]), original, original, r, at: 8).page, r), isTrue, reason: to);
      }
    });

    test('RA-3: two devices with a field this build does not know on their seals: the page stops growing', () {
      final m = variant('"v":1', '"v":1,"x9":1');
      final t = readNode(RawJson.trusted(m.toRaw().text.replaceFirst('"at":1000', '"at":2000')), fallbackId: 's') as BoxRecord;
      final start = _page([stripped()]);
      var a = _page([m]), b = _page([t]);
      // Each merged the other's page at once and saved it, then they share one file.
      (a, b) = (merge3(start, a, b), merge3(start, b, a));
      final pages = <String>{};
      for (var i = 0; i < 4; i++) {
        b = merge3(b, b, a);
        a = merge3(a, a, b);
        pages.addAll([writePage(a), writePage(b)]);
      }
      expect(pages, hasLength(1));
      expect(_box(a, 's').conflicts, hasLength(1));
    });

    test('a page of before revisions merges with no new conflict', () {
      final old = _page([noRev(_node('s')), noRev(_node('t', data: '"two"', text: 'snap:two'))]);
      final now = _page([_node('s'), _node('t', data: '"two"', text: 'snap:two', rev: 'r2')]);
      for (final (o, c) in [(old, now), (now, old), (old, old)]) {
        final m = mergeConflictCopy(o, c, _codecs(), copyTime: 5, topOfChain: true);
        expect(m.conflictedIds, isEmpty);
        expect(writePage(m.page), writePage(o));
        expect(verify(saved(m.page), o, c), isNull);
        expect(held(saved(m.page), c), isNull);
      }
      expect(mergePage(old, old, now, _codecs(), theirsTime: 5).conflictedIds, isEmpty);
      expect(identical(recordLostEdits(_page([]), old, old, now, at: 5, structure: false).page, now), isTrue);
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
