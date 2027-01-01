// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Rollover (task 8): the copy, the verify, the clear, the refusals, the
// settings merge and the retirement check.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

String _para(String text) => '{"type":"paragraph","data":{"delta":[{"insert":"$text"}]}}';

BoxRecord _box({
  String id = 'live',
  String type = 'noted.note',
  List<String> blocks = const ['a', 'b', 'c'],
  Object? settings,
  String rev = 'r1',
  String? raw,
}) {
  final data =
      raw ??
      '{"document":{"type":"page","children":[${blocks.map(_para).join(',')}]}'
          '${settings == null ? '' : ',"settings":${jsonEncode(settings)}'}}';
  return BoxRecord.create(
    id: id,
    typeId: type,
    dataVersion: 1,
    bounds: const Bounds(0, 0, 300, 200),
    data: RawJson.parse(data),
    snapshotText: blocks.join('\n'),
    rev: rev,
  );
}

/// [b] with a recorded version of a newer format, which this build can't read.
BoxRecord _unreadable(BoxRecord b) {
  final fields = b.fields.set('noted', b.noted.set('conflicts', RawJson.trusted('[{"at":5,"variant":{}}]')).toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

Map<String, Object?> _settings({String? mode = 'steward', int? limitKb, Map<String, Object?>? extra, bool owned = true, String? stewardText}) => {
  'v': 1,
  if (owned) 'owner': {'kind': 'steward', 'code': 'c1'},
  'access': {
    'codes': [
      {'id': 'w1', 'role': 'writer'},
    ],
  },
  'steward': {'access': {'c1': 'organize'}, 'text': ?stewardText},
  'rollover': {'mode': ?mode, 'limitKb': ?limitKb, ...?extra},
};

ArchiveCopy _copy(BoxRecord live, {String rollover = '0123456789abcdef', String? after, String id = 'arc'}) => buildArchiveCopy(
  live: live,
  newBoxId: id,
  bounds: const Bounds(0, 0, 300, 200),
  rolloverId: rollover,
  after: after,
  from: null,
  to: 5000,
  reason: 'stage closed',
  sourcePage: 'p1',
  sourceTitle: 'Log',
  rev: 'arcrev',
)!;

NotedPage _page(String id, List<BoxRecord> boxes) {
  var p = NotedPage.create(PageMeta.create(id: id, title: id, order: 0));
  for (final b in boxes) {
    p = p.insertNode(b);
  }
  return p;
}

void main() {
  group('buildArchiveCopy', () {
    test('a sealed SNAPSHOT of the whole document, with no owner, codes, levels or rollover setting', () {
      final live = _box(settings: _settings(limitKb: 3, extra: {'last': {'id': 'old', 'at': 1}}));
      final c = _copy(live, after: 'old');
      final b = c.box;
      expect(b.isSealed, isTrue);
      expect(b.isCertifiedSeal, isTrue, reason: 'seal.rev is the published rev');
      expect(b.rev, 'arcrev');
      expect(b.label, BoxLabel.snapshot);
      expect(b.typeId, 'noted.note');
      expect(b.id, 'arc');
      final s = b.seal!;
      expect(s.by, 'steward');
      expect(s.source?.page, 'p1');
      expect(s.source?.box, 'live');
      expect(s.source?.title, 'Log');
      expect(s.to, 5000);
      expect(s.reason, 'stage closed');
      expect(s.rollover, '0123456789abcdef');
      expect(s.after, 'old');
      expect(rolloverBlockTexts(b.data), rolloverBlockTexts(live.data), reason: 'byte-faithful');
      final text = b.data!.text;
      expect(text, isNot(contains('"owner"')));
      expect(text, isNot(contains('"codes"')));
      expect(text, isNot(contains('organize')));
      expect(text, isNot(contains('rollover')));
    });

    test('a first rollover records after: null', () {
      final s = _copy(_box(settings: _settings())).box.seal!;
      expect(s.raw.text, contains('"after":null'));
      expect(s.after, isNull);
    });

    test('a copy of a type other than note or AI is not built', () {
      expect(
        buildArchiveCopy(
          live: _box(type: 'noted.flow'),
          newBoxId: 'x',
          bounds: const Bounds(0, 0, 1, 1),
          rolloverId: 'r',
          after: null,
          from: null,
          to: 1,
          reason: '',
          sourcePage: 'p',
          rev: 'v',
        ),
        isNull,
      );
    });
  });

  group('archiveHolds', () {
    test('holds only for the sealed record with the same blocks and rollover id', () {
      final live = _box();
      final c = _copy(live);
      final page = _page('arch', [c.box]);
      bool holds(NotedPage p, {String id = 'arc', String r = '0123456789abcdef', List<Object?>? blocks}) =>
          archiveHolds(p, boxId: id, typeId: 'noted.note', blocks: blocks ?? c.blocks, rollover: r, allowedAbove: (_) => true);
      expect(holds(page), isTrue);
      expect(holds(page, id: 'other'), isFalse);
      expect(holds(page, r: 'fedcba9876543210'), isFalse);
      expect(holds(page, blocks: c.blocks.sublist(0, 2)), isFalse);
      expect(holds(_page('arch', [])), isFalse, reason: 'copy missing');
      final changed = _copy(_box(blocks: const ['a', 'b', 'X']));
      expect(holds(_page('arch', [changed.box])), isFalse, reason: 'a changed block');
      expect(holds(_page('arch', [_box(id: 'arc')])), isFalse, reason: 'an unsealed record is no copy');
    });

    test('a sealed box of another or unsupported type with matching seal fields is no copy and its data is not read (invariant 2)', () {
      final live = _box();
      final c = _copy(live);
      BoxRecord retyped(String type) => BoxRecord.create(
        id: 'arc',
        typeId: type,
        dataVersion: 1,
        bounds: const Bounds(0, 0, 300, 200),
        data: c.box.data!,
        snapshotText: c.box.snapshotText,
        rev: 'arcrev',
      ).withLabel(BoxLabel.snapshot).withSeal(c.box.seal!);
      for (final type in ['x.unknown', 'noted.flow']) {
        final page = _page('arch', [retyped(type)]);
        expect(archiveHolds(page, boxId: 'arc', typeId: 'noted.note', blocks: c.blocks, rollover: '0123456789abcdef', allowedAbove: (_) => true), isFalse, reason: type);
        expect(unfinishedArchiveCopy(page, sourceBox: 'live', typeId: 'noted.note', after: null, live: rolloverBlocksOf(live.data)!), isNull, reason: type);
      }
      // Even when the live box says the same unsupported type, nothing is read.
      final odd = _page('arch', [retyped('x.unknown')]);
      expect(archiveHolds(odd, boxId: 'arc', typeId: 'x.unknown', blocks: c.blocks, rollover: '0123456789abcdef', allowedAbove: (_) => true), isFalse);
    });

    test('a page whose own header turns the type off: no copy, and nothing of it is decoded (invariant 2)', () {
      addTearDown(() => archiveDecodeHookForTest = null);
      var decoded = 0;
      archiveDecodeHookForTest = (_) => decoded++;
      final c = _copy(_box());
      final page = _page('arch', [c.box]);
      bool holds(NotedPage p) =>
          archiveHoldsBytes(utf8.encode(writePage(p)), pageId: 'arch', boxId: 'arc', typeId: 'noted.note', blocks: c.blocks, rollover: '0123456789abcdef', allowedAbove: (_) => true);
      expect(holds(page), isTrue);
      expect(decoded, 1);
      expect(holds(page.withMeta(page.meta.withBoxType('noted.note', false))), isFalse);
      expect(decoded, 1);
    });

    test('the type turned off above the page: no copy, and nothing of it is decoded (invariant 2)', () {
      addTearDown(() => archiveDecodeHookForTest = null);
      var decoded = 0;
      archiveDecodeHookForTest = (_) => decoded++;
      final c = _copy(_box());
      final page = _page('arch', [c.box]);
      final asked = <String>[];
      expect(
        archiveHolds(page, boxId: 'arc', typeId: 'noted.note', blocks: c.blocks, rollover: '0123456789abcdef', allowedAbove: (m) {
          asked.add(m.id);
          return false;
        }),
        isFalse,
      );
      expect(asked, ['arch']);
      expect(decoded, 0);
    });

    test('bytes: an unreadable file, or another page, fails closed', () {
      final live = _box();
      final c = _copy(live);
      final bytes = utf8.encode(writePage(_page('arch', [c.box])));
      bool holds(List<int> b, {String page = 'arch'}) =>
          archiveHoldsBytes(b, pageId: page, boxId: 'arc', typeId: 'noted.note', blocks: c.blocks, rollover: '0123456789abcdef', allowedAbove: (_) => true);
      expect(holds(bytes), isTrue);
      const mark = [0xEF, 0xBB, 0xBF];
      expect(holds([...mark, ...bytes]), isTrue, reason: 'one byte order mark');
      expect(holds([...mark, ...mark, ...bytes]), isFalse, reason: 'two: no reader takes it for a page');
      expect(holds(bytes, page: 'nope'), isFalse);
      expect(holds([1, 2, 3]), isFalse);
      expect(holds(const []), isFalse);
    });

    test('file: no file stamps, both times, leaves it to the bytes; doubt, or one stamp, is false', () {
      final dir = Directory.systemTemp.createTempSync('noted_archive');
      addTearDown(() {
        noFileStampsForTest = false;
        stampDoubtForTest = false;
        archiveReadHookForTest = null;
        dir.deleteSync(recursive: true);
      });
      final c = _copy(_box());
      final file = File('${dir.path}/arch.canvas')..writeAsStringSync(writePage(_page('arch', [c.box])));
      bool holds() =>
          archiveHoldsSync(file.path, pageId: 'arch', boxId: 'arc', typeId: 'noted.note', blocks: c.blocks, rollover: '0123456789abcdef', allowedAbove: (_) => true);
      expect(holds(), isTrue, reason: 'a stamp (control)');
      stampDoubtForTest = true;
      expect(holds(), isFalse, reason: 'doubt');
      stampDoubtForTest = false;
      noFileStampsForTest = true;
      expect(holds(), isTrue, reason: 'no stamps');
      archiveReadHookForTest = (_) => noFileStampsForTest = false;
      expect(holds(), isFalse, reason: 'none, then a stamp');
      archiveReadHookForTest = null;
      noFileStampsForTest = true;
      file.writeAsStringSync(writePage(_page('arch', [])));
      expect(holds(), isFalse, reason: 'no stamps, the copy missing');
    });
  });

  group('clearRolledBlocks', () {
    RolloverClear clear(BoxRecord live, List<Object?> blocks, {String? after, RolloverMode mode = RolloverMode.steward}) =>
        clearRolledBlocks(live, blocks, rolloverId: 'newid', after: after, at: 5000, mode: mode, newRev: 'r2');

    test('removes exactly the verified blocks, keeps the rest byte for byte and sets last', () {
      final live = _box(settings: _settings(mode: null));
      final all = rolloverBlocksOf(live.data)!;
      final grown = _box(blocks: const ['a', 'b', 'c', 'd'], settings: _settings(mode: null));
      final r = clear(grown, all);
      final out = r.box!;
      expect(rolloverBlockTexts(out.data), [_para('d')]);
      final rs = RolloverSettings.read(RawObject.parse(out.data!.text)['settings']!.decode());
      expect(rs.lastId, 'newid');
      expect(rs.lastAt, 5000);
      expect(rs.storedMode, RolloverMode.steward, reason: 'the mode is stored at the first rollover');
      expect(out.id, 'live');
      expect(out.rev, 'r2');
    });

    test('id, codes, access and levels are unchanged', () {
      final live = _box(settings: _settings());
      final out = clear(live, rolloverBlocksOf(live.data)!).box!;
      final before = RawObject.parse(live.data!.text)['settings']!.decode()! as Map;
      final after = RawObject.parse(out.data!.text)['settings']!.decode()! as Map;
      expect(after['owner'], before['owner']);
      expect(after['access'], before['access']);
      expect(after['steward'], before['steward']);
    });

    test('removing everything leaves one empty paragraph', () {
      final live = _box(settings: _settings());
      final out = clear(live, rolloverBlocksOf(live.data)!).box!;
      expect(rolloverBlockTexts(out.data), ['{"type":"paragraph","data":{"delta":[]}}']);
    });

    test('a stored mode is kept, a size limit too', () {
      final live = _box(settings: _settings(mode: 'size', limitKb: 7));
      final out = clear(live, rolloverBlocksOf(live.data)!, mode: RolloverMode.steward).box!;
      final rs = RolloverSettings.read(RawObject.parse(out.data!.text)['settings']!.decode());
      expect(rs.storedMode, RolloverMode.size);
      expect(rs.limitKb, 7);
    });

    test('the prefix check: an edited early block refuses', () {
      final live = _box(settings: _settings());
      final blocks = rolloverBlocksOf(live.data)!;
      final edited = _box(blocks: const ['A', 'b', 'c'], settings: _settings());
      expect(clear(edited, blocks).why, rolloverPrefixText);
      expect(clear(_box(blocks: const ['a'], settings: _settings()), blocks).why, rolloverPrefixText);
    });

    test('last.id must still be the one the copy was made after', () {
      final live = _box(settings: _settings(extra: {'last': {'id': 'other', 'at': 1}}));
      expect(clear(live, rolloverBlocksOf(live.data)!, after: null).why, rolloverMovedText);
      expect(clear(live, rolloverBlocksOf(live.data)!, after: 'other').box, isNotNull);
    });

    test('steward.text follows only when it matched the document before', () {
      Map<String, Object?> doc(List<String> b) => {
        'type': 'page',
        'children': [for (final t in b) jsonDecode(_para(t))],
      };
      final matched = _box(settings: _settings(stewardText: stewardDocumentHash(doc(['a', 'b', 'c']))));
      final out = clear(matched, rolloverBlocksOf(matched.data)!.sublist(0, 2)).box!;
      final st = ((RawObject.parse(out.data!.text)['settings']!.decode()! as Map)['steward']! as Map)['text'];
      expect(st, stewardDocumentHash(doc(['c'])));
      final stale = _box(settings: _settings(stewardText: 'old'));
      final out2 = clear(stale, rolloverBlocksOf(stale.data)!.sublist(0, 2)).box!;
      expect((((RawObject.parse(out2.data!.text)['settings']!.decode()! as Map)['steward']! as Map)['text']), 'old');
    });

    test('steward.text follows for a box whose owner stores only owner.steward', () {
      Map<String, Object?> doc(List<String> b) => {
        'type': 'page',
        'children': [for (final t in b) jsonDecode(_para(t))],
      };
      final settings = _settings(stewardText: stewardDocumentHash(doc(['a', 'b', 'c'])));
      settings['owner'] = {'kind': 'steward', 'steward': 's1'};
      final live = _box(settings: settings);
      final out = clear(live, rolloverBlocksOf(live.data)!.sublist(0, 2)).box!;
      final st = ((RawObject.parse(out.data!.text)['settings']!.decode()! as Map)['steward']! as Map)['text'];
      expect(st, stewardDocumentHash(doc(['c'])));
    });

    test('a sealed box is refused', () {
      final c = _copy(_box());
      expect(clear(c.box, c.blocks).why, sealedBoxText);
    });
  });

  group('rolloverRefusal', () {
    String? why(BoxRecord b, {StewardLevel confirmed = StewardLevel.organize, String? reason = 'r'}) =>
        rolloverRefusal(b, 'c1', confirmedHere: confirmed, reason: reason, steward: StewardRef.forCode('c1'));

    test('a steward-mode box at Organize with a reason passes', () {
      expect(why(_box(settings: _settings())), isNull);
    });

    test('a reason is required in steward mode and limited to 200 characters', () {
      expect(why(_box(settings: _settings()), reason: null), isNotNull);
      expect(why(_box(settings: _settings()), reason: 'x' * 201), isNotNull);
      expect(why(_box(settings: _settings()), reason: 'x' * 200), isNull);
    });

    test('off, and no stored mode on a note box, refuse', () {
      expect(why(_box(settings: _settings(mode: 'off'))), rolloverOffText);
      expect(why(_box(settings: _settings(mode: null))), rolloverOffText);
      expect(why(_box(settings: _settings(mode: 'future'))), rolloverOffText, reason: 'an unknown mode reads as off');
    });

    test('an agent log box (AI, append-only) defaults to steward-controlled', () {
      final s = _settings(mode: null);
      expect(effectiveRolloverMode(aiBoxTypeId, s), RolloverMode.steward);
      expect(effectiveRolloverMode('noted.note', s), RolloverMode.off);
      final edit = {...s, 'access': {'writerPermission': 'edit'}};
      expect(effectiveRolloverMode(aiBoxTypeId, edit), RolloverMode.off);
    });

    test('the level: Write is not enough, and an unconfirmed Organize is pending', () {
      final s = _settings()..['steward'] = {'access': {'c1': 'write'}};
      expect(why(_box(settings: s)), contains('Organize'));
      final org = _settings(owned: false)..['steward'] = {'access': {'c1': 'organize'}};
      expect(why(_box(settings: org), confirmed: StewardLevel.read), stewardAutoCommitUnconfirmed);
    });

    test('box types: flow, drawing, unknown and encrypted are refused', () {
      for (final t in ['noted.flow', 'noted.drawing', 'noted.image', 'x.unknown', 'noted.encrypted']) {
        expect(why(_box(type: t, settings: _settings())), isNotNull, reason: t);
      }
    });

    test('state: sealed, conflicted and empty are refused', () {
      expect(why(_copy(_box()).box), sealedBoxText);
      final conflicted = _box(settings: _settings()).withConflicts([
        BoxConflict.other(node: _box(settings: _settings(), rev: 'z').toRaw(), at: 1),
      ]);
      expect(why(conflicted), "This box has a conflict to settle first, so it can't be rolled over.");
      expect(
        why(_unreadable(_box(settings: _settings()))),
        "This box holds another version that can't be read here, so it can't be rolled over.",
        reason: 'area 2 R-6; no conflict to settle (U-1 of 2026-12-23)',
      );
      expect(why(_box(blocks: const [''], settings: _settings())), 'This box is empty.');
    });

    test('size: due at limitKb * 1024 + 1 bytes, not at limitKb * 1024', () {
      // Pad one block so the canonical document is exactly the wanted length.
      BoxRecord sized(int bytes) {
        final base = rolloverDocumentBytes(_box(blocks: const ['']).data);
        final pad = bytes - base;
        final b = _box(blocks: [''.padRight(pad, 'x')], settings: _settings(mode: 'size', limitKb: 1));
        expect(rolloverDocumentBytes(b.data), bytes);
        return b;
      }

      expect(why(sized(1024)), rolloverUnderLimitText);
      expect(why(sized(1025)), isNull);
      expect(rolloverDue(sized(1024)), isFalse);
      expect(rolloverDue(sized(1025)), isTrue);
    });

    test('a sealed box is never due', () {
      final big = _box(blocks: [''.padRight(5000, 'x')], settings: _settings(mode: 'size', limitKb: 1));
      expect(rolloverDue(big), isTrue);
      expect(rolloverDue(_unreadable(big)), isFalse, reason: 'area 2 R-6');
      final copy = _copy(big).box;
      expect(rolloverDue(copy), isFalse);
    });
  });

  group('unfinishedArchiveCopy', () {
    test('picks a certified copy of this box whose after matches and whose blocks the box starts with', () {
      final live = _box(blocks: const ['a', 'b', 'c', 'd']);
      final small = _box(blocks: const ['a', 'b']);
      final stale = _copy(small, rollover: '1111111111111111', after: 'older', id: 'stale').box;
      final good = _copy(small, rollover: '2222222222222222', id: 'good').box;
      final page = _page('arch', [stale, good]);
      final found = unfinishedArchiveCopy(page, sourceBox: 'live', typeId: 'noted.note', after: null, live: rolloverBlocksOf(live.data)!);
      expect(found?.id, 'good');
      expect(unfinishedArchiveCopy(page, sourceBox: 'other', typeId: 'noted.note', after: null, live: rolloverBlocksOf(live.data)!), isNull);
      expect(unfinishedArchiveCopy(page, sourceBox: 'live', typeId: 'noted.note', after: null, live: rolloverBlocksOf(_box(blocks: const ['z']).data)!), isNull);
    });

    test('ties: the box that holds more is not preferred; the latest at, then the lowest id', () {
      final live = _box(blocks: const ['a', 'b', 'c']);
      BoxRecord copy(String id, int to) => buildArchiveCopy(
        live: _box(blocks: const ['a', 'b']),
        newBoxId: id,
        bounds: const Bounds(0, 0, 1, 1),
        rolloverId: id.padRight(16, '0'),
        after: null,
        from: null,
        to: to,
        reason: '',
        sourcePage: 'p',
        rev: 'v$id',
      )!.box;
      // The source box id in the copy is the live box's id ('live').
      final page = _page('arch', [copy('bb', 10), copy('aa', 10), copy('cc', 9)]);
      expect(unfinishedArchiveCopy(page, sourceBox: 'live', typeId: 'noted.note', after: null, live: rolloverBlocksOf(live.data)!)?.id, 'aa');
      final later = _page('arch', [copy('bb', 10), copy('aa', 9)]);
      expect(unfinishedArchiveCopy(later, sourceBox: 'live', typeId: 'noted.note', after: null, live: rolloverBlocksOf(live.data)!)?.id, 'bb');
    });
  });

  group('settings merge', () {
    Map<String, Object?> s(Map<String, Object?>? rollover) => {'v': 1, 'rollover': ?rollover};
    Object? merged(Map<String, Object?>? b, Map<String, Object?>? m, Map<String, Object?>? t) {
      final r = mergeBoxSettings(s(b), s(m), s(t));
      expect(r.ok, isTrue);
      return ((r.value as Map)['rollover']);
    }

    test('one side changed: that side wins', () {
      expect(merged({'mode': 'off'}, {'mode': 'size', 'limitKb': 5}, {'mode': 'off'}), {'mode': 'size', 'limitKb': 5});
    });

    test('both changed the mode: the side that rolls over less', () {
      expect(merged({'mode': 'off'}, {'mode': 'size', 'limitKb': 5}, {'mode': 'steward'})! as Map, containsPair('mode', 'size'));
      expect((merged({'mode': 'size', 'limitKb': 1}, {'mode': 'off'}, {'mode': 'steward'})! as Map)['mode'], 'off');
    });

    test('both changed the limit: the larger one', () {
      expect((merged({'mode': 'size', 'limitKb': 4}, {'mode': 'size', 'limitKb': 8}, {'mode': 'size', 'limitKb': 6})! as Map)['limitKb'], 8);
    });

    test('last takes the later at, a tie by id', () {
      Map<String, Object?> l(String id, int at) => {'last': {'id': id, 'at': at}};
      expect((merged({}, l('a', 1), l('b', 2))! as Map)['last'], {'id': 'b', 'at': 2});
      expect((merged({}, l('a', 3), l('b', 3))! as Map)['last'], {'id': 'b', 'at': 3});
      expect((merged({}, l('z', 3), l('b', 3))! as Map)['last'], {'id': 'z', 'at': 3});
    });

    test('an unknown mode is kept when unchanged; unknown keys pass through', () {
      final r = merged({'mode': 'future', 'x': 1}, {'mode': 'future', 'x': 1, 'y': 2}, {'mode': 'future', 'x': 1})! as Map;
      expect(r['mode'], 'future');
      expect(r['y'], 2);
    });

    test('the two-way settlement merges rollover the same way', () {
      final r = mergeBoxSettingsTwoWay(s({'mode': 'steward'}), s({'mode': 'size', 'limitKb': 2}));
      expect(((r.value as Map)['rollover'] as Map)['mode'], 'size');
    });
  });

  group('stillRedundant on replaceIfUnchanged', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('noted_rollover_core'));
    tearDown(() async => dir.delete(recursive: true));

    Future<ReplaceResult> run(bool Function()? redundant) async {
      final target = '${dir.path}${Platform.pathSeparator}page.canvas';
      File(target).writeAsStringSync('old');
      final tmp = File('${dir.path}${Platform.pathSeparator}new.tmp')..writeAsStringSync('new');
      final r = await replaceIfUnchanged(tmp, target, utf8.encode('old'), stillRedundant: redundant);
      expect(File(target).readAsStringSync(), 'new');
      return r;
    }

    List<String> names() => dir.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList()..sort();

    test('true (or none) leaves no set-aside', () async {
      expect((await run(() => true)).keptPath, isNull);
      expect(names(), ['page.canvas']);
    });

    test('false keeps the old bytes as a -recovered- conflict copy and still reports replaced', () async {
      final r = await run(() => false);
      expect(r.replaced, isTrue);
      expect(r.keptPath, contains('-recovered-'));
      expect(File(r.keptPath!).readAsStringSync(), 'old');
    });

    test('a throwing check counts as false and does not escape', () async {
      final r = await run(() => throw StateError('x'));
      expect(r.replaced, isTrue);
      expect(File(r.keptPath!).readAsStringSync(), 'old');
    });
  });
}
