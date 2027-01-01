// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// A box type whose data is `{"text": ..., "settings"?: ...}`: the text merges
// only when one side changed it; settings merge by rule.
class _SettingsCodec extends BoxCodec<Map<String, Object?>> {
  const _SettingsCodec();

  @override
  String get typeId => aiBoxTypeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {'text': ''};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) =>
      (json! as Map).map((k, v) => MapEntry('$k', v));
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => '${data['text']}';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => AiText(snapshotText(data));
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(Map<String, Object?> data) => settingsOfData(data);
  @override
  Map<String, Object?>? withBoxSettings(Map<String, Object?> data, Object? settings) =>
      dataWithSettings(data, settings);
  @override
  MergeResult<Map<String, Object?>> merge(
    Map<String, Object?> base,
    Map<String, Object?> mine,
    Map<String, Object?> theirs,
  ) {
    final m = mergeDataWithSettings(base, mine, theirs, (b, m, t) {
      if (jsonEncode(m) == jsonEncode(t) || jsonEncode(b) == jsonEncode(t)) return m;
      if (jsonEncode(b) == jsonEncode(m)) return t;
      return null;
    });
    return m == null ? const Conflicted() : Merged(m);
  }
}

const _codec = _SettingsCodec();

class _StewardLikeCodec extends _SettingsCodec {
  const _StewardLikeCodec();

  @override
  String get typeId => stewardBoxTypeId;
}

// Tells which boxes it decoded, by their text.
class _CountingSettingsCodec extends _SettingsCodec {
  _CountingSettingsCodec(this.typeId);

  final decoded = <Object?>[];

  @override
  final String typeId;
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) {
    decoded.add((json! as Map)['text']);
    return super.decode(json, storedVersion);
  }
}

// A note codec that rejects data carrying a `bad` key.
class _NoteCodecRejectingBad extends _SettingsCodec {
  const _NoteCodecRejectingBad();

  @override
  String get typeId => 'noted.note';
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) {
    if ((json! as Map).containsKey('bad')) throw const FormatException('bad');
    return super.decode(json, storedVersion);
  }
}

CodecRegistry _registry() => CodecRegistry()..register(_codec);

Map<String, Object?> _code(String id, {String box = 'b1', String page = 'p', AiCodeRole role = AiCodeRole.writer}) =>
    BoxSettingsCode.entry(
      id: id,
      role: role,
      label: 'L$id',
      hash: aiKeyHash('key-$id'),
      created: DateTime.utc(2026, 12, 1),
      box: box,
      page: page,
    );

const _a = '00000000000000a1';
const _b = '00000000000000b2';
const _c = '00000000000000c3';

Object? _settingsWith(List<Map<String, Object?>> codes, {List<String> revoked = const [], Map<String, Object?> extra = const {}}) => {
  'v': 1,
  'access': {'codes': codes, if (revoked.isNotEmpty) 'revoked': revoked, ...extra},
};

BoxRecord _box(String id, Map<String, Object?> data, {String rev = 'r'}) => BoxRecord.create(
  id: id,
  typeId: aiBoxTypeId,
  dataVersion: 1,
  bounds: const Bounds(0, 0, 100, 50),
  data: RawJson.encode(data),
  snapshotText: '${data['text']}',
  rev: rev,
);

NotedPage _page(List<CanvasNode> nodes, {String id = 'p'}) {
  var p = NotedPage.create(PageMeta.create(id: id, title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

Object? _settingsOf(BoxRecord b) => settingsOfData((b.data!.decode()! as Map).cast<String, Object?>());

AiAccessSettings _access(Object? s) => BoxSettings.read(s)!.access!;

void main() {
  group('the version gate', () {
    test('only v 1 is read; anything else grants nothing', () {
      expect(isKnownBoxSettings({'v': 1}), isTrue);
      expect(isKnownBoxSettings({'v': 2, 'access': {}}), isFalse);
      expect(isKnownBoxSettings(null), isFalse);
      expect(isKnownBoxSettings('x'), isFalse);
      expect(BoxSettings.read({'v': 2, 'owner': {'kind': 'steward', 'code': _a}}), isNull);
    });

    test('a v 2 object lists no code and is never rewritten by a merge it did not change', () {
      final v2 = {
        'v': 2,
        'access': {
          'codes': [_code(_a)],
        },
      };
      final page = _page([
        _box('b1', {'text': 'x', 'settings': v2}),
      ]);
      expect(findDocCode(page, _a, _settingsOf), isEmpty);
      final r = mergeBoxSettings(v2, v2, {'v': 1});
      expect(r.ok, isTrue);
      expect(r.value, {'v': 1});
      expect(mergeBoxSettings(null, v2, null).value, same(v2));
    });

    test('both sides changing an unknown version is a conflict', () {
      expect(mergeBoxSettings(null, {'v': 2, 'a': 1}, {'v': 2, 'a': 2}).ok, isFalse);
    });

    test('changing a settings object of an unknown version throws', () {
      expect(() => boxSettingsRevoke({'v': 2}, [_a]), throwsStateError);
    });
  });

  group('merge', () {
    test('a revocation from either side wins', () {
      final base = _settingsWith([_code(_a)]);
      final mine = boxSettingsRevoke(base, [_a]);
      final theirs = boxSettingsSetAccess(base, 'closedWrites', true);
      final r = mergeBoxSettings(base, mine, theirs);
      expect(r.ok, isTrue);
      expect(_access(r.value).revoked, {_a});
      expect(_access(r.value).closedWritesSwitch, isTrue);
      // The other way round gives the same.
      final r2 = mergeBoxSettings(base, theirs, mine);
      expect(jsonEncode(r2.value), jsonEncode(r.value));
    });

    test('a removal of a code from either side wins; additions are kept by id', () {
      final base = _settingsWith([_code(_a), _code(_b)]);
      final mine = _settingsWith([_code(_a), _code(_b), _code(_c)]);
      final theirs = _settingsWith([_code(_a)]);
      final codes = _access(mergeBoxSettings(base, mine, theirs).value).codes.map((c) => c.id);
      expect(codes, [_a, _c]);
    });

    test('a one-sided scalar change survives a merge with an unrelated document edit', () {
      final base = {'text': 'a', 'settings': _settingsWith([_code(_a)])};
      final mine = {'text': 'a', 'settings': boxSettingsSetAccess(base['settings'], 'writerPermission', 'full')};
      final theirs = {'text': 'b', 'settings': base['settings']};
      final m = _codec.merge(base, mine, theirs);
      expect(m, isA<Merged<Map<String, Object?>>>());
      final out = (m as Merged<Map<String, Object?>>).data;
      expect(out['text'], 'b');
      expect(_access(out['settings']).writerPermission, AiWriterPermission.full);
    });

    test('both sides changed a scalar: the restrictive value wins', () {
      final base = _settingsWith([], extra: {'writerPermission': 'edit', 'askBeforeWrite': false});
      final mine = boxSettingsWith(base, (s) {
        s['access'] = {...(s['access']! as Map<String, Object?>), 'writerPermission': 'full', 'askBeforeWrite': true, 'closedWrites': true};
      });
      final theirs = boxSettingsWith(base, (s) {
        s['access'] = {...(s['access']! as Map<String, Object?>), 'writerPermission': 'append', 'closedWrites': false};
      });
      final a = _access(mergeBoxSettings(base, mine, theirs).value);
      expect(a.writerPermission, AiWriterPermission.append);
      expect(a.askBeforeWrite, isTrue);
      expect(a.closedWritesSwitch, isFalse);
    });

    test('both machines produce the same merge', () {
      final base = _settingsWith([_code(_a)]);
      final mine = boxSettingsAddCode(boxSettingsRevoke(base, [_a]), _code(_b));
      final theirs = boxSettingsAddCode(boxSettingsSetAccess(base, 'askBeforeWrite', true), _code(_c));
      final one = mergeBoxSettings(base, mine, theirs).value;
      final two = mergeBoxSettings(base, theirs, mine).value;
      final a1 = _access(one), a2 = _access(two);
      expect(a1.codes.map((c) => c.id).toSet(), a2.codes.map((c) => c.id).toSet());
      expect(a1.revoked, a2.revoked);
      expect(a1.askBeforeWrite, a2.askBeforeWrite);
    });

    test('owner: both changed it, so the box belongs to the user', () {
      final base = {'v': 1, 'owner': {'kind': 'steward', 'code': _a}};
      final mine = {'v': 1, 'owner': {'kind': 'steward', 'code': _b}};
      final theirs = {'v': 1, 'owner': {'kind': 'steward', 'code': _c}};
      expect(BoxSettings.read(mergeBoxSettings(base, mine, theirs).value)!.ownerCode, isNull);
    });

    test('steward text both changed is removed; auto-commit merges as a set', () {
      final base = {
        'v': 1,
        'steward': {'autoCommit': [_a, _b], 'text': 'x'},
      };
      final mine = {
        'v': 1,
        'steward': {'autoCommit': [_a, _b, _c], 'text': 'y'},
      };
      final theirs = {
        'v': 1,
        'steward': {'autoCommit': [_a], 'text': 'z'},
      };
      final s = BoxSettings.read(mergeBoxSettings(base, mine, theirs).value)!;
      expect(s.stewardText, isNull);
      expect(s.autoCommit, [_a, _c]);
    });

    test('two-way: codes and tombstones are a union, auto-commit an intersection, differences restrictive', () {
      final mine = {
        'v': 1,
        'access': {
          'codes': [_code(_a)],
          'writerPermission': 'full',
        },
        'steward': {'autoCommit': [_a, _b]},
      };
      final theirs = {
        'v': 1,
        'access': {
          'codes': [_code(_b)],
          'revoked': [_a],
          'writerPermission': 'edit',
        },
        'steward': {'autoCommit': [_b]},
      };
      final r = mergeBoxSettingsTwoWay(mine, theirs);
      final s = BoxSettings.read(r.value)!;
      expect(s.access!.codes.map((c) => c.id).toSet(), {_a, _b});
      expect(s.access!.revoked, {_a});
      expect(s.access!.writerPermission, AiWriterPermission.edit);
      expect(s.autoCommit, [_b]);
      expect(mergeBoxSettingsTwoWay({'v': 2}, mine).ok, isFalse);
    });
  });

  group('copies', () {
    test('a copy keeps tombstones and scalars, and loses codes, owner and auto-commit', () {
      final s = {
        'v': 1,
        'owner': {'kind': 'steward', 'code': _a},
        'access': {
          'codes': [_code(_a)],
          'revoked': [_b],
          'askBeforeWrite': true,
        },
        'steward': {'autoCommit': [_a], 'text': 'h'},
      };
      final copy = BoxSettings.read(boxSettingsForCopy(s))!;
      expect(copy.ownerCode, isNull);
      expect(copy.access!.codes, isEmpty);
      expect(copy.access!.revoked, {_b});
      expect(copy.access!.askBeforeWrite, isTrue);
      expect(copy.autoCommit, isEmpty);
      expect(copy.stewardText, isNull);
      expect(boxSettingsForCopy({'v': 2}), isNull);
    });

    test('keep both: the copy carries no codes, and a code grants only in its own box', () {
      final settings = _settingsWith([_code(_a)]);
      final mine = _box('b1', {'text': 'm', 'settings': settings});
      final theirs = _box('b1', {'text': 't', 'settings': settings}, rev: 'r2');
      final conflicted = mine.withConflicts([BoxConflict.other(node: theirs.toRaw(), at: 1)]);
      final page = placeBoth(_page([conflicted]), 'b1', codec: _codec);
      final copy = page.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != 'b1');
      expect(_access(_settingsOf(copy)).codes, isEmpty);
      // Without the codec (a disallowed type) the AI box's copy loses them too.
      final raw = placeBoth(_page([conflicted]), 'b1');
      final rawCopy = raw.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != 'b1');
      expect(_access(_settingsOf(rawCopy)).codes, isEmpty);
      expect(findDocCode(raw, _a, _settingsOf).single.box.id, 'b1');
      // A box of a type the core doesn't own keeps its data; its entry is inert.
      BoxRecord vendor(String text, {String rev = 'r'}) => BoxRecord.create(
        id: 'v1',
        typeId: 'vendor.chart',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode({'text': text, 'settings': settings}),
        snapshotText: text,
        rev: rev,
      );
      final vc = vendor('m').withConflicts([BoxConflict.other(node: vendor('t', rev: 'r2').toRaw(), at: 1)]);
      final vraw = placeBoth(_page([vc]), 'v1');
      final vcopy = vraw.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != 'v1');
      expect(vcopy.data!.text, vendor('t', rev: 'r2').data!.text);
    });

    test('with a codec that cannot decode the copy (note v1 data it rejects), the copy still loses owner and levels', () {
      const codec = _NoteCodecRejectingBad();
      const settings = '{"v":1,"owner":{"kind":"steward","code":"C1"},"steward":{"access":{"C1":"organize"}}}';
      BoxRecord note(String data, {String rev = 'r'}) => BoxRecord.create(
        id: 'n1',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.trusted(data),
        snapshotText: 's',
        rev: rev,
      );
      const theirsData = '{"bad":true,"document":{"type":"page"},"settings":$settings}';
      final mine = note('{"text":"m"}').withConflicts([BoxConflict.other(node: note(theirsData, rev: 'r2').toRaw(), at: 1)]);
      final page = placeBoth(_page([mine]), 'n1', codec: codec);
      final copy = page.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != 'n1');
      final s = BoxSettings.read((jsonDecode(copy.data!.text) as Map)['settings'])!;
      expect(s.ownerCode, isNull);
      expect(s.stewardAccess, isEmpty);
      expect(copy.data!.text, startsWith('{"bad":true,"document":{"type":"page"},"settings":{'));
    });

    test('a code on another page id is inert there', () {
      final page = _page([
        _box('b1', {'text': 'x', 'settings': _settingsWith([_code(_a, page: 'other')])}),
      ]);
      expect(findDocCode(page, _a, _settingsOf).single.bound, isFalse);
    });
  });

  group('conflict choices', () {
    BoxRecord conflicted({required Object? mine, required Object? theirs}) {
      final m = _box('b1', {'text': 'm', 'settings': mine});
      final t = _box('b1', {'text': 't', 'settings': theirs}, rev: 'r2');
      return m.withConflicts([BoxConflict.other(node: t.toRaw(), at: 1)]);
    }

    final live = _settingsWith([_code(_a)]);
    final revoked = boxSettingsRevoke(live, [_a]);

    test('keep mine, resolved to the side without the tombstone, keeps the revocation', () {
      final page = keepMine(_page([conflicted(mine: live, theirs: revoked)]), 'b1', codec: _codec);
      final b = page.node('b1')! as BoxRecord;
      expect(b.isConflicted, isFalse);
      expect(_access(_settingsOf(b)).revoked, {_a});
      expect(b.data!.decode(), containsPair('text', 'm'));
    });

    test('keep theirs keeps a revocation made on this side', () {
      final page = keepOther(_page([conflicted(mine: revoked, theirs: live)]), 'b1', codec: _codec);
      final b = page.node('b1')! as BoxRecord;
      expect(_access(_settingsOf(b)).revoked, {_a});
      expect(b.data!.decode(), containsPair('text', 't'));
    });

    test('an accepted merge keeps the revocation whatever the merged data carried', () {
      final page = acceptMerged(
        _page([conflicted(mine: live, theirs: revoked)]),
        'b1',
        _codec,
        {'text': 'merged', 'settings': live},
      );
      final b = page.node('b1')! as BoxRecord;
      expect(_access(_settingsOf(b)).revoked, {_a});
    });

    test('without a codec (the box is not decoded here) the raw choice is unchanged', () {
      final before = conflicted(mine: live, theirs: revoked);
      final page = keepMine(_page([before]), 'b1');
      expect((page.node('b1')! as BoxRecord).data!.text, before.data!.text);
    });

    test('the closed check takes the union of tombstones over conflict versions', () {
      final page = _page([conflicted(mine: live, theirs: revoked)]);
      final hit = findDocCode(page, _a, _settingsOf).single;
      expect(hit.isRevoked, isTrue);
      expect(hit.toAiCode(null).isRevoked, isTrue);
    });
  });

  // Discovery 2026-12-26, r3-nested R-2: settling leaves out a version found
  // inside the settled one when another box holds it, but never what it revokes.
  group('a version inside the settled one that another box holds', () {
    final live = _settingsWith([_code(_a)], extra: {'closedWrites': true});
    final revoked = _settingsWith([_code(_a), _code(_b)], revoked: [_a]);
    BoxRecord recording(BoxRecord b, List<BoxRecord> versions) =>
        b.withConflicts([for (final v in versions) BoxConflict.other(node: v.toRaw(), at: 1)]);
    BoxRecord typed(BoxRecord b, String type) {
      final fields = b.fields.set('noted', b.noted.set('type', RawJson.encode(type)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    // `b1` with B recorded on it, C recorded on B, and box `y` with C's content.
    NotedPage page({Object? mine, Object? inner, String type = aiBoxTypeId, BoxRecord Function(BoxRecord b)? as}) {
      final c = typed(_box('b1', {'text': 'c', 'settings': inner ?? revoked}, rev: 'rc'), type);
      final b = typed(_box('b1', {'text': 'b', 'settings': live}, rev: 'rb'), type);
      final m = typed(_box('b1', {'text': 'm', 'settings': mine ?? live}, rev: 'rm'), type);
      return _page([(as ?? (x) => x)(recording(m, [recording(b, [c])])), c.withId('y')]);
    }

    BoxRecord b1(NotedPage p) => readPage(writePage(p)).node('b1')! as BoxRecord;
    final choices = <String, NotedPage Function(NotedPage p, BoxCodec<Object?>? codec)>{
      'keepMine': (p, codec) => keepMine(p, 'b1', codec: codec),
      'keepOther': (p, codec) => keepOther(p, 'b1', codec: codec),
      'placeBoth': (p, codec) => placeBoth(p, 'b1', codec: codec),
      'acceptMerged': (p, codec) => acceptMerged(p, 'b1', codec!, {'text': 'merged', 'settings': live}),
    };

    for (final MapEntry(key: name, value: choose) in choices.entries) {
      test('$name: what it revokes stays revoked, nothing it grants is granted, and it isn\'t asked about', () {
        final p = page();
        expect(boxRefusesCode(b1(p), _a, _settingsOf), isTrue, reason: 'the control');
        final r = b1(choose(p, _codec));
        expect(r.conflicts, isEmpty);
        expect(_access(_settingsOf(r)).revoked, {_a});
        expect(_access(_settingsOf(r)).codes.map((c) => c.id), [_a]);
        expect(_access(_settingsOf(r)).json['closedWrites'], isTrue, reason: 'only a steward\'s counts from a recorded version');
        expect(boxRefusesCode(r, _a, _settingsOf), isTrue);
      });

      test('$name: one whose settings this build can\'t read waits on the box', () {
        final p = page(inner: {'v': 2, 'access': {'revoked': [_a]}});
        final r = b1(choose(p, _codec));
        expect((r.conflicts.single.node!.decode()! as Map)['text'], 'c');
      });

      test('$name: a steward\'s closed writes off there stay off', () {
        const codec = _StewardLikeCodec();
        final p = page(type: stewardBoxTypeId, inner: _settingsWith([_code(_a)]));
        final r = b1(choose(p, codec));
        expect(r.conflicts, isEmpty);
        expect(_access(_settingsOf(r)).json['closedWrites'], isNot(true));
      });

      test('$name: settled beside a version that records it too, it is taken out there and stays revoked', () {
        final b = recording(_box('b1', {'text': 'b', 'settings': live}, rev: 'rb'), [
          _box('b1', {'text': 'c', 'settings': revoked}, rev: 'rc'),
        ]);
        final p = _page([
          _box('b1', {'text': 'm', 'settings': live}, rev: 'rm').withConflicts([
            ...b.conflicts,
            BoxConflict.other(node: b.toRaw(), at: 9),
          ]),
        ]);
        final r = b1(choose(p, _codec));
        expect(r.conflicts.single.inner, isEmpty);
        expect(_access(_settingsOf(r)).revoked, contains(_a));
        expect(boxRefusesCode(b1(keepMine(_page([r]), 'b1', codec: _codec)), _a, _settingsOf), isTrue);
      });

      if (name == 'acceptMerged') continue; // needs the codec
      test('$name: not decoded here (the type is off), it waits on the box, so the code stays refused', () {
        final r = b1(choose(page(), null));
        expect((r.conflicts.single.node!.decode()! as Map)['text'], 'c');
        expect(boxRefusesCode(r, _a, _settingsOf), isTrue);
      });
    }

    test('on a sealed box, which takes no settings, it waits on the box', () {
      final p = page(
        as: (b) => b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'user', reason: 'x')),
      );
      expect(b1(p).isSealed, isTrue);
      for (final choose in [choices['keepMine']!, choices['placeBoth']!]) {
        final r = b1(choose(p, _codec));
        expect((r.conflicts.single.node!.decode()! as Map)['text'], 'c');
        expect(boxRefusesCode(r, _a, _settingsOf), isTrue);
      }
    });
  });

  // 0313: the settling choices are a reader of recorded versions too.
  group('settling a box or version marked encrypted, its data readable-looking', () {
    BoxRecord marked(BoxRecord b, String mark) {
      final fields = b.fields.set('noted', b.noted.set(mark, const RawJson.trusted('true')).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    BoxRecord version(String text, {String type = aiBoxTypeId}) {
      final b = _box('b1', {'text': text, 'settings': _settingsWith([_code(_a)])}, rev: 'r-$text');
      final fields = b.fields.set('noted', b.noted.set('type', RawJson.encode(type)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    BoxRecord recording(BoxRecord b, BoxRecord v) => b.withConflicts([BoxConflict.other(node: v.toRaw(), at: 1)]);

    for (final mark in ['encrypted', 'cipher']) {
      final cases = {
        'the box': (marked(recording(version('m'), version('b')), mark), 'm'),
        'the recorded version': (recording(version('m'), marked(version('b'), mark)), 'b'),
      };
      for (final MapEntry(key: name, value: (box, text)) in cases.entries) {
        test('$name ($mark) is never decoded, and nothing is merged into it', () {
          final codec = _CountingSettingsCodec(aiBoxTypeId);
          final p = _page([box]);
          keepMine(p, 'b1', codec: codec);
          keepOther(p, 'b1', codec: codec);
          final placed = placeBoth(p, 'b1', codec: codec);
          expect(acceptMerged(p, 'b1', codec, {'text': 'merged'}), same(p));
          expect(codec.decoded, isNot(contains(text)));
          if (text == 'b') {
            final copy = placed.nodes.singleWhere((n) => n.id != 'b1') as BoxRecord;
            expect(copy.data, version('b').data, reason: 'as it was');
          }
        });
      }

      test('a steward with a version marked $mark inside the recorded one: none of it is decoded', () {
        final codec = _CountingSettingsCodec(stewardBoxTypeId);
        BoxRecord v(String text) => version(text, type: stewardBoxTypeId);
        final p = _page([recording(v('m'), recording(v('b'), marked(v('c'), mark)))]);
        keepMine(p, 'b1', codec: codec);
        keepOther(p, 'b1', codec: codec);
        placeBoth(p, 'b1', codec: codec);
        expect(acceptMerged(p, 'b1', codec, {'text': 'merged'}), same(p));
        expect(codec.decoded, isEmpty);
      });

      test('a box marked $mark is copied as it is, its data never read', () {
        final box = marked(version('m'), mark);
        expect(rawBoxForCopy(box), same(box));
        expect(rawBoxForCopy(version('m')).data, isNot(version('m').data), reason: 'the control');
      });
    }
  });

  // Discovery 2026-12-22, R-4.
  group('a recorded version this build can not read', () {
    BoxRecord recorded(String conflicts) {
      final b = _box('b1', {'text': 'm', 'settings': _settingsWith([_code(_a)])});
      final fields = b.fields.set('noted', b.noted.set('conflicts', RawJson.trusted(conflicts)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    final node = _box('b1', {'text': 't', 'settings': boxSettingsRevoke(_settingsWith([_code(_a)]), [_a])}, rev: 'r2').toRaw().text;

    test('with a field twice: its revocations can not be checked, so the box refuses every code, listed or not', () {
      for (final entry in [
        '{"node":$node,"at":1,"at":1}',
        '{"node":${node.replaceFirst('{', '{"x":0,')},"at":1}',
      ]) {
        final box = recorded('[$entry]');
        expect(box.hasRepeatingConflict, isTrue, reason: entry);
        final hit = findDocCode(_page([box]), _a, _settingsOf).single;
        expect(hit.isRefused, isTrue);
        expect(hit.toAiCode(null).isRevoked, isTrue);
        expect(hit.isRevoked, isFalse, reason: 'not told as revoked: it may pass');
        expect(boxRefusesCode(box, 'another', _settingsOf), isTrue);
      }
    });

    test('of a newer format: the codes work as without it', () {
      for (final conflicts in ['[{"at":5,"variant":{"text":"x"}}]', '[7]', '{"v":2}', '[{"node":$node,"later":1,"later":2,"at":1}]']) {
        expect(recorded(conflicts).hasRepeatingConflict, isFalse, reason: conflicts);
      }
      final box = recorded('[{"at":5,"variant":{"text":"x"}}]');
      expect(findDocCode(_page([box]), _a, _settingsOf).single.isRefused, isFalse);
      expect(boxRefusesCode(box, _a, _settingsOf), isFalse);
    });

    // Verification 2026-12-23, R-1.
    String under(String entry, int levels) {
      var out = entry;
      for (var i = 0; i < levels; i++) {
        out = '{"node":${recorded('[$out]').toRaw().text},"at":1}';
      }
      return out;
    }

    test('with a field twice, inside another recorded version: refused at every depth', () {
      for (final levels in [1, 2, 40]) {
        final box = recorded('[${under('{"node":$node,"at":1,"at":1}', levels)}]');
        expect(box.conflicts, hasLength(1), reason: 'the version around it reads');
        expect(findDocCode(_page([box]), _a, _settingsOf).single.isRefused, isTrue, reason: '$levels');
        expect(boxRefusesCode(box, 'another', _settingsOf), isTrue, reason: '$levels');
      }
    });

    test('a three-way merge that records such a version refuses the code as the version did', () {
      BoxRecord changed(BoxRecord b, String text, String rev) => b.withContent(
        data: RawJson.encode({'text': text, 'settings': _settingsWith([_code(_a)])}),
        dataVersion: 1,
        snapshotText: text,
        newRev: rev,
      );
      final base = _box('b1', {'text': 'm', 'settings': _settingsWith([_code(_a)])});
      final mine = changed(base, 'mine', 'r-mine');
      final theirs = changed(recorded('[{"node":$node,"at":1,"at":1}]'), 'theirs', 'r-theirs');
      expect(boxRefusesCode(theirs, _a, _settingsOf), isTrue, reason: 'the control');
      final merged = mergePage(_page([base]), _page([mine]), _page([theirs]), CodecRegistry(), theirsTime: 5).page;
      final box = merged.node('b1')! as BoxRecord;
      expect(box.conflicts.single.node, theirs.toRaw(), reason: 'both versions survive');
      expect(mergeLosesRecord(base: _page([base]), mine: _page([mine]), theirs: _page([theirs]), merged: merged), isNull);
      expect(boxRefusesCode(box, _a, _settingsOf), isTrue);
      expect(findDocCode(merged, _a, _settingsOf).single.isRefused, isTrue);
    });

    test('deeper than the reader goes: refused', () {
      final deep = '${'{"node":{"noted":{"conflicts":[' * 200}{"node":$node,"at":1}${']}},"at":1}' * 200}';
      final box = recorded('[]').withConflict(BoxConflict.other(node: RawJson.trusted(deep), at: 1));
      expect(box.conflicts, isEmpty, reason: 'too deep to read');
      expect(boxRefusesCode(box, _a, _settingsOf), isTrue);
    });

    // Review 2026-12-26, run-diff R-1.
    test('a revocation in a version inside another recorded one refuses the code, at any depth', () {
      for (final levels in [1, 2, 40]) {
        final box = recorded('[${under('{"node":$node,"at":1}', levels)}]');
        expect(box.hasRepeatingConflict, isFalse);
        expect(boxRefusesCode(box, _a, _settingsOf), isTrue, reason: '$levels');
        expect(boxRefusesCode(box, 'another', _settingsOf), isFalse, reason: '$levels');
        expect(findDocCode(_page([box]), _a, _settingsOf).single.isRevoked, isTrue, reason: '$levels');
      }
    });

    test('a code only a version inside another lists grants nothing', () {
      final b = _box('b1', {'text': 'm', 'settings': _settingsWith([])});
      final box = b.withConflict(BoxConflict.other(node: recorded('[{"node":${recorded('[]').toRaw().text},"at":1}]').toRaw(), at: 1));
      expect(findDocCode(_page([box]), _a, _settingsOf), isEmpty);
    });

    test('a readable version, or one of a newer format, inside another changes nothing', () {
      final plain = _box('b1', {'text': 't', 'settings': _settingsWith([_code(_a)])}, rev: 'r3').toRaw().text;
      for (final entry in ['{"node":$plain,"at":1}', '{"at":5,"variant":{"text":"x"}}', '7', '{"node":7,"at":1}', '{"node":{"noted":7},"at":1}', '{"node":{"noted":{"conflicts":{"v":2}}},"at":1}']) {
        final box = recorded('[${under(entry, 2)}]');
        expect(box.hasRepeatingConflict, isFalse, reason: entry);
        expect(boxRefusesCode(box, _a, _settingsOf), isFalse, reason: entry);
      }
    });
  });

  group('undo', () {
    test('undo after a revoke keeps the revocation', () {
      final codecs = _registry();
      final h = PageHistory(settings: CodecBoxSettingsGraft(codecs));
      final live = _settingsWith([_code(_a)]);
      final b0 = _box('b1', {'text': 'one', 'settings': live});
      var page = _page([b0]);
      // An edit of the text, recorded as a replace.
      final b1 = commitBox(b0, _codec, {'text': 'two', 'settings': live});
      h.record(PageChange.replaced(b0));
      page = page.replaceNode(b1);
      // The revoke: outside the history.
      final b2 = commitBox(b1, _codec, {'text': 'two', 'settings': boxSettingsRevoke(live, [_a])});
      final revokedPage = page.replaceNode(b2);
      h.changedElsewhere(page, revokedPage);
      page = revokedPage;
      // The edit is still undoable, and the revocation stays.
      final step = h.undo(page, codecs);
      expect(step.page, isNotNull);
      final b = step.page!.node('b1')! as BoxRecord;
      expect(b.data!.decode(), containsPair('text', 'one'));
      expect(_access(_settingsOf(b)).revoked, {_a});
      // And redo too.
      final again = h.redo(step.page!, codecs);
      final r = again.page!.node('b1')! as BoxRecord;
      expect(r.data!.decode(), containsPair('text', 'two'));
      expect(_access(_settingsOf(r)).revoked, {_a});
    });

    test('a content change from outside still makes the step stale', () {
      final codecs = _registry();
      final h = PageHistory(settings: CodecBoxSettingsGraft(codecs));
      final b0 = _box('b1', {'text': 'one'});
      var page = _page([b0]);
      final b1 = commitBox(b0, _codec, {'text': 'two'});
      h.record(PageChange.replaced(b0));
      page = page.replaceNode(b1);
      final outside = page.replaceNode(commitBox(b1, _codec, {'text': 'three'}));
      h.changedElsewhere(page, outside);
      expect(h.undo(outside, codecs).isChangedElsewhere, isTrue);
    });

    test('a box of a disallowed type is never decoded for the graft', () {
      final codecs = _registry();
      final graft = CodecBoxSettingsGraft(codecs, disallowed: () => {aiBoxTypeId});
      final a = _box('b1', {'text': 'x', 'settings': _settingsWith([_code(_a)])});
      final b = commitBox(a, _codec, {'text': 'x', 'settings': boxSettingsRevoke(_settingsOf(a), [_a])});
      expect(graft.onlySettingsDiffer(a, b), isFalse);
      expect(graft.graft(a, b), isNull);
    });
  });

  group('the code from the record', () {
    test('composes the record with the local row', () {
      final page = _page([
        _box('b1', {'text': 'x', 'settings': _settingsWith([_code(_a)])}),
      ]);
      final hit = findDocCode(page, _a, _settingsOf).single;
      final local = AiLocalRow.fromJson({
        'id': _a,
        'local': true,
        'approved': '2026-12-02T00:00:00.000Z',
      });
      final code = hit.toAiCode(local);
      expect(isDocumentCode(code), isTrue);
      expect(code.isApproved, isTrue);
      expect(code.canWriteBox, isTrue);
      expect(code.target.id, 'b1');
      expect(verifyAiCode('noted_${_a}_${'k' * 43}', [code], DateTime.utc(2026, 12, 3)).ok, isFalse);
      // Without a local row it is not approved here (approval never syncs).
      expect(hit.toAiCode(null).isApproved, isFalse);
    });

    test('an unparseable expiry counts as expired', () {
      final entry = {..._code(_a), 'expires': 'soon'};
      final c = BoxSettingsCode.fromJson(entry)!.toAiCode();
      expect(c.isExpired(DateTime.utc(2026)), isTrue);
    });
  });

  group('granted under', () {
    test('a loosening asks again; tightening needs nothing', () {
      const g = AiGrantedUnder(writerPermission: AiWriterPermission.edit, closedWrites: false, askBeforeWrite: true);
      expect(g.loosenedBy(const AiGrantedUnder(writerPermission: AiWriterPermission.full, closedWrites: false, askBeforeWrite: true)), isTrue);
      expect(g.loosenedBy(const AiGrantedUnder(writerPermission: AiWriterPermission.edit, closedWrites: true, askBeforeWrite: true)), isTrue);
      expect(g.loosenedBy(const AiGrantedUnder(writerPermission: AiWriterPermission.edit, closedWrites: false, askBeforeWrite: false)), isTrue);
      expect(g.loosenedBy(const AiGrantedUnder(writerPermission: AiWriterPermission.append, closedWrites: false, askBeforeWrite: true)), isFalse);
      expect(AiGrantedUnder.fromJson(g.toJson())!.writerPermission, AiWriterPermission.edit);
    });
  });

  group('the local store', () {
    late Directory dir;
    late AiAccessStore store;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('box_settings_');
      store = AiAccessStore(File('${dir.path}${Platform.pathSeparator}$aiAccessFileName'));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('a local-only row holds approval and what it was granted under, and older builds skip it', () {
      store.approveLocal(_a, grantedUnder: AiGrantedUnder.narrowest, box: 'b1', page: 'p');
      final row = store.read().localRow(_a)!;
      expect(row.isApproved, isTrue);
      expect(row.grantedUnder!.askBeforeWrite, isTrue);
      expect(row.box, 'b1');
      // No hash: it is no code to a build that reads `codes`.
      expect(store.codes(), isEmpty);
      expect(store.verify('noted_${_a}_${'k' * 43}').ok, isFalse);
      store.recordLocalUse(_a);
      expect(store.read().localRow(_a)!.lastUsed, isNotNull);
      expect(store.dropLocal(_a), isTrue);
      expect(store.read().localRow(_a), isNull);
    });

    test('a moved entry keeps its approval and stops being a code of its own', () {
      final issued = store.issue(target: const AiCodeTarget.box('b1', page: 'p'), role: AiCodeRole.writer, label: 'w');
      store.approveCode(issued.record.id);
      store.markMoved([issued.record.id], AiGrantedUnder.narrowest);
      final c = store.codes().single;
      expect(isMovedToDocument(c), isTrue);
      expect(c.isApproved, isTrue);
      expect(store.read().localRow(c.id)!.movedToDocument, isTrue);
    });
  });

  group('a code entry both sides changed (N8)', () {
    test('the earlier expiry wins; a changed binding drops the code', () {
      final base = _code(_a);
      final early = {...base, 'expires': '2026-12-10T00:00:00.000Z'};
      final late = {...base, 'expires': '2027-01-10T00:00:00.000Z'};
      expect(restrictiveCodeEntry(late, early), early);
      expect(restrictiveCodeEntry(early, {...base, 'label': 'x'}), early, reason: 'no expiry counts as latest');
      final s = mergeBoxSettings(_settingsWith([base]), _settingsWith([early]), _settingsWith([{...base, 'page': 'elsewhere'}]));
      expect(_access(s.value).codes, isEmpty);
    });
  });
}
