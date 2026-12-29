// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The right to replace text a steward didn't write
// (`settings.steward.replaceOthers`): how it reads, merges, copies and is
// confirmed on a machine, and what a replace is refused with.

const _s = 'stewardbox000001';
const _other = 'stewardbox000002';
const _code = 'aaaa0000aaaa0000';
const _later = '{"replaceOthers":{"$_s":true}}';
const _ref = StewardRef(id: _s, held: {_code}, live: {_code});
const _otherRef = StewardRef(id: _other, held: {'bbbb0000bbbb0000'}, live: {'bbbb0000bbbb0000'});

Map<String, Object?> _doc(String text) => {
  'type': 'page',
  'children': [
    {
      'type': 'paragraph',
      'data': {
        'delta': [
          {'insert': text},
        ],
      },
    },
  ],
};

Map<String, Object?> _settings({Object? replaceOthers, String level = 'write', String? text}) => {
  'v': 1,
  'steward': {
    'access': {_s: level},
    'text': ?text,
    'replaceOthers': ?replaceOthers,
  },
};

Map<String, Object?> _note(Object? settings, {String text = 'mine'}) => {'document': _doc(text), 'settings': settings};

({String? refusal, bool correction}) _verdict(
  Object? settings, {
  StewardRef ref = _ref,
  StewardLevel confirmed = StewardLevel.organize,
  bool here = true,
}) => stewardReplaceVerdict(_note(settings), ref.held.first, confirmedHere: confirmed, replaceConfirmed: here, steward: ref);

BoxRecord _box(Map<String, Object?> data, {String id = 'b1', String type = 'noted.note', String rev = 'r'}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: const Bounds(0, 0, 100, 50),
  data: RawJson.encode(data),
  snapshotText: 'x',
  rev: rev,
);

NotedPage _page(List<CanvasNode> nodes) =>
    nodes.fold(NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 1)), (p, n) => p.insertNode(n));

class _NoteCodec extends BoxCodec<Map<String, Object?>> {
  const _NoteCodec();

  @override
  String get typeId => 'noted.note';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {'document': _doc('')};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => (json! as Map).map((k, v) => MapEntry('$k', v));
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => 'x';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => const AiText('x');
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(Map<String, Object?> data) => settingsOfData(data);
  @override
  Map<String, Object?>? withBoxSettings(Map<String, Object?> data, Object? settings) => dataWithSettings(data, settings);
  @override
  MergeResult<Map<String, Object?>> merge(Map<String, Object?> base, Map<String, Object?> mine, Map<String, Object?> theirs) =>
      const Conflicted();
}

Object? _on(Object? settings) => ((settings as Map?)?['steward'] as Map?)?['replaceOthers'];

void main() {
  group('the setting', () {
    test('off, on, for another steward, with Read, and values it does not know', () {
      expect(_verdict(_settings()).refusal, stewardReplaceChangedText);
      expect(_verdict(_settings(replaceOthers: {_s: true})), (refusal: null, correction: true));
      expect(_verdict(_settings(replaceOthers: {_other: true})).refusal, stewardReplaceChangedText);
      expect(_verdict(_settings(replaceOthers: {_code: true})).refusal, stewardReplaceChangedText, reason: 'a steward with an id goes by it');
      expect(_verdict(_settings(replaceOthers: {_s: true}, level: 'read')).refusal, contains('needs Write'));
      for (final v in [false, 1, 'true', null, <Object?>[], {'on': true}]) {
        expect(_verdict(_settings(replaceOthers: {_s: v})).refusal, stewardReplaceChangedText, reason: '$v');
      }
      for (final v in [true, 'x', <Object?>[_s]]) {
        expect(_verdict(_settings(replaceOthers: v)).refusal, stewardReplaceChangedText, reason: '$v');
      }
    });

    test('the level and the right are each confirmed here', () {
      final on = _settings(replaceOthers: {_s: true});
      expect(_verdict(on, confirmed: StewardLevel.read).refusal, stewardAutoCommitUnconfirmed);
      expect(_verdict(on, here: false), (refusal: stewardReplaceUnconfirmed, correction: true));
    });

    test('its own last text is no correction, whatever the setting', () {
      final own = {
        ..._settings(text: stewardDocumentHash(_doc('mine')), replaceOthers: {_s: true}),
        'owner': stewardOwnerOf(_code, _s),
      };
      expect(_verdict(own, here: false), (refusal: null, correction: false));
    });

    // R-2: the mark says what was written, the owner says by whom.
    test('a mark is its own only in a box whose text belongs to it', () {
      final mark = stewardDocumentHash(_doc('mine'));
      Object? owned(Object? owner) => {..._settings(text: mark), 'owner': ?owner};
      String? why(Object? owner, {StewardRef ref = _ref}) =>
          stewardEditRefusal(_note(owned(owner)), ref.held.first, StewardWriteMode.replace, confirmedHere: StewardLevel.organize, steward: ref);
      const renewed = StewardRef(id: _s, held: {'cccc0000cccc0000'}, live: {'cccc0000cccc0000'});

      expect(why(stewardOwnerOf(_code, _s)), isNull);
      expect(why(stewardOwnerOf(_code, _s), ref: renewed), isNull, reason: 'the same steward with a new code');
      expect(why({'kind': 'steward', 'code': _code}), isNull, reason: 'the old form, a code it holds');
      expect(why(stewardOwnerOf('bbbb0000bbbb0000', _other)), stewardReplaceChangedText, reason: "another steward's text");
      expect(why(stewardOwnerOf(_code, _other)), stewardReplaceChangedText, reason: 'the id goes before the code');
      expect(why({'kind': 'steward', 'code': 'bbbb0000bbbb0000'}), stewardReplaceChangedText, reason: 'a code no steward is known by');
      expect(why(null), stewardReplaceChangedText, reason: 'whose it is cannot be told');
      expect(why({'kind': 'later', 'steward': _s}), stewardReplaceChangedText);
    });

    test("another steward's text is a correction: it needs the right", () {
      final theirs = {
        ..._settings(text: stewardDocumentHash(_doc('mine')), replaceOthers: {_s: true}),
        'owner': stewardOwnerOf('bbbb0000bbbb0000', _other),
      };
      expect(_verdict(theirs), (refusal: null, correction: true));
      expect(_verdict(theirs, here: false), (refusal: stewardReplaceUnconfirmed, correction: true));
    });

    test('a box that goes to another steward loses the mark; one that stays keeps it', () {
      final made = {'v': 1, 'owner': stewardOwnerOf('bbbb0000bbbb0000', _other), 'steward': {'text': 'h'}};
      expect(BoxSettings.read(boxSettingsReassigned(made, _ref, _code))!.stewardText, isNull);
      final kept = {'v': 1, 'owner': stewardOwnerOf('dddd0000dddd0000', _s), 'steward': {'text': 'h'}};
      expect(BoxSettings.read(boxSettingsReassigned(kept, _ref, _code))!.stewardText, 'h');
    });

    test('a merge never hands a mark to another steward', () {
      final base = {'v': 1, 'owner': stewardOwnerOf('bbbb0000bbbb0000', _other), 'steward': {'text': 'one'}};
      final wrote = {...base, 'steward': {'text': 'two'}};
      // As an older Noted reassigns it: the owner alone.
      final older = {...base, 'owner': stewardOwnerOf(_code, _s)};
      for (final moved in [older, boxSettingsReassigned(base, _ref, _code)]) {
        for (final r in [mergeBoxSettings(base, moved, wrote), mergeBoxSettings(base, wrote, moved)]) {
          final s = BoxSettings.read(r.value)!;
          expect(s.ownerStewardId, _s);
          expect(s.stewardText, isNull);
        }
      }
      // The same steward, whatever else changed: kept.
      final r = mergeBoxSettings(base, {...base, 'x': 1}, wrote);
      expect(BoxSettings.read(r.value)!.stewardText, 'two');
    });

    test('settings of a newer version, and a document that does not read, are refused', () {
      expect(_verdict({..._settings(replaceOthers: {_s: true}), 'v': 2}).refusal, contains('newer version'));
      for (final doc in <Object?>[
        null,
        'x',
        {'type': 'page', 'children': 'x'},
      ]) {
        final data = {'document': doc, 'settings': _settings(replaceOthers: {_s: true})};
        final v = stewardReplaceVerdict(data, _code, confirmedHere: StewardLevel.organize, replaceConfirmed: true, steward: _ref);
        expect(v.refusal, isNotNull, reason: '$doc');
      }
    });

    test('a code without a steward goes by the code', () {
      final alone = StewardRef.forCode(_code);
      final s = boxSettingsWithReplaceOthers(null, alone, on: true);
      expect(_on(s), {_code: true});
      expect(BoxSettings.read(s)!.replacesOthers(alone), isTrue);
    });

    test('switching keeps every other key, and an older settings object gains only the key', () {
      final old = {
        'v': 1,
        'x': 1,
        'steward': {
          'access': {_s: 'write'},
          'later': 2,
          'replaceOthers': {_other: true},
        },
      };
      final on = boxSettingsWithReplaceOthers(old, _ref, on: true);
      expect(on['x'], 1);
      expect((on['steward']! as Map)['later'], 2);
      expect(_on(on), {_other: true, _s: true});
      expect(boxSettingsWithReplaceOthers(on, _ref, on: false), old);
      expect(boxSettingsWithReplaceOthers(boxSettingsWithReplaceOthers(null, _ref, on: true), _ref, on: false), {'v': 1});
      expect(() => boxSettingsWithReplaceOthers({'v': 2}, _ref, on: true), throwsStateError);
    });

    test('a correction leaves no text mark, and keeps the rest', () {
      final s = _settings(text: 'h', replaceOthers: {_s: true});
      expect(settingsWithoutStewardText(s), _settings(replaceOthers: {_s: true}));
      expect(settingsWithoutStewardText(_settings()), _settings());
      expect(settingsWithoutStewardText(null), isNull);
    });
  });

  group('merges', () {
    Object? side(bool? on) => _settings(
      replaceOthers: on == null ? null : {_s: on, _other: true},
    );
    // Another key each side changed, so no side is equal to the common version.
    Object? tagged(Object? s, String tag) => {...(s! as Map).cast<String, Object?>(), tag: 1};
    bool isOn(BoxSettingsMerge m) => BoxSettings.read(m.value)!.replacesOthers(_ref);

    test('every old, ours and theirs: the side that switched it wins', () {
      for (final b in [null, false, true]) {
        for (final m in [null, false, true]) {
          for (final t in [null, false, true]) {
            final old = b == true, ours = m == true, theirs = t == true;
            final want = ours == old ? theirs : ours;
            for (final flip in [false, true]) {
              final x = tagged(side(flip ? t : m), 'm'), y = tagged(side(flip ? m : t), 't');
              expect(isOn(mergeBoxSettings(side(b), x, y)), want, reason: 'old $b, ours $m, theirs $t, flipped $flip');
            }
          }
        }
      }
    });

    test('with no common version it is on only where both have it on', () {
      for (final m in [null, false, true]) {
        for (final t in [null, false, true]) {
          expect(isOn(mergeBoxSettingsTwoWay(tagged(side(m), 'm'), tagged(side(t), 't'))), m == true && t == true, reason: '$m, $t');
        }
      }
    });

    test('two computers that disagree settle on the same value, per steward', () {
      final old = _settings();
      final one = tagged(_settings(replaceOthers: {_s: true}), 'm');
      final two = tagged(_settings(replaceOthers: {_other: true}), 't');
      final a = mergeBoxSettings(old, one, two).value, b = mergeBoxSettings(old, two, one).value;
      expect(_on(a), {_s: true, _other: true});
      expect(jsonEncode(_on(a)), jsonEncode(_on(b)));
      expect(_on(mergeBoxSettingsTwoWay(one, two).value), isNull);
    });
  });

  // RA-7: an older Noted merges the key as one it doesn't know, whole.
  test("an older Noted's merge can hand the right on, and a right that comes that way still asks here", () {
    Map<String, Object?> renamed(Object? s, String from, String to) => {
      ...(s! as Map).cast<String, Object?>(),
      'steward': {
        for (final e in ((s as Map)['steward']! as Map).entries) e.key == from ? to : '${e.key}': e.value,
      },
    };
    Object? older(Object? b, Object? m, Object? t) {
      Object? unknown(Object? s) => renamed(s, stewardReplaceOthersKey, 'later');
      final r = mergeBoxSettings(unknown(b), unknown(m), unknown(t));
      expect(r.ok, isTrue);
      return renamed(r.value, 'later', stewardReplaceOthersKey);
    }

    Object? tagged(Object? s, String tag) => {...(s! as Map).cast<String, Object?>(), tag: 1};
    Object? side(bool on, [bool other = false]) => on || other
        ? _settings(replaceOthers: {if (on) _s: true, if (other) _other: true})
        : _settings();
    var handedOn = 0;
    for (final b in [false, true]) {
      for (final m in [false, true]) {
        for (final t in [false, true]) {
          for (final other in [false, true]) {
            final merged = older(side(b), tagged(side(m), 'm'), tagged(side(t, other), 't'));
            final on = BoxSettings.read(merged)!.replacesOthers(_ref);
            expect(on && !m && !t, isFalse, reason: 'on nowhere, on after the merge: $b $m $t $other');
            if (!on) continue;
            handedOn++;
            expect(_verdict(merged, here: false).refusal, stewardReplaceUnconfirmed);
          }
        }
      }
    }
    expect(handedOn, isPositive, reason: 'the control');
  });

  // R-11: a version recorded inside the one that is settled, whose content
  // another box of the page has, is dropped; what it switched off is not.
  group('a nested version that has it off', () {
    final on = _settings(replaceOthers: {_s: true, _other: true});
    final off = _settings(replaceOthers: {_other: true});
    BoxRecord recording(BoxRecord b, BoxRecord v) => b.withConflicts([BoxConflict.other(node: v.toRaw(), at: 1)]);
    NotedPage page(Object? inner, {Object? live}) {
      final c = _box(_note(inner, text: 'c'), rev: 'rc');
      final b = _box(_note(on, text: 'b'), rev: 'rb');
      return _page([recording(_box(_note(live ?? on, text: 'm'), rev: 'rm'), recording(b, c)), c.withId('y')]);
    }

    Object? left(NotedPage p) =>
        _on(settingsOfData((jsonDecode((p.node('b1')! as BoxRecord).data!.text) as Map).cast<String, Object?>()));
    final choices = <String, NotedPage Function(NotedPage p)>{
      'keepMine': (p) => keepMine(p, 'b1', codec: const _NoteCodec()),
      'keepOther': (p) => keepOther(p, 'b1', codec: const _NoteCodec()),
      'placeBoth': (p) => placeBoth(p, 'b1', codec: const _NoteCodec()),
      'acceptMerged': (p) => acceptMerged(p, 'b1', const _NoteCodec(), _note(on, text: 'merged')),
    };
    for (final MapEntry(key: name, value: choose) in choices.entries) {
      test('$name: it is off in the box that stays, for that steward alone', () {
        final r = choose(page(off));
        expect((r.node('b1')! as BoxRecord).conflicts, isEmpty);
        expect(left(r), {_other: true});
        expect(left(choose(page(_settings()))), isNull);
        expect(left(choose(page(on))), {_s: true, _other: true}, reason: 'the control');
      });

      test('$name: it never switches one on', () {
        expect(left(choose(page(on, live: off))), {_other: true});
      });
    }

    test('a right the user switches on after settling stays on when the page is merged later', () {
      final p = _page([recording(_box(_note(on, text: 'm'), rev: 'rm'), _box(_note(off, text: 'b'), rev: 'rb'))]);
      final settled = keepMine(p, 'b1', codec: const _NoteCodec());
      final kept = settled.node('b1')! as BoxRecord;
      final again = kept.withContent(
        data: RawJson.encode(_note(on, text: 'm')),
        dataVersion: 1,
        snapshotText: 'x',
        newRev: 'rn',
      );
      final r = withoutSettledRecords(
        kept,
        recordsSettledBetween(p.node('b1')! as BoxRecord, kept, settled.nodes.whereType<BoxRecord>()),
        settled.replaceNode(again),
        codec: const _NoteCodec(),
      );
      expect(r?.conflicts ?? const <BoxConflict>[], isEmpty);
    });
  });

  group('a copy loses it', () {
    final settings = _settings(replaceOthers: {_s: true});
    Object? of(BoxRecord b) => _on(settingsOfData((jsonDecode(b.data!.text) as Map).cast<String, Object?>()));
    BoxRecord copyIn(NotedPage p) => p.nodes.whereType<BoxRecord>().singleWhere((n) => n.id != 'b1' || p.nodes.length == 1);

    BoxRecord conflicted() {
      final mine = _box(_note(settings)), other = _box(_note(settings, text: 'theirs'), rev: 'r2');
      final entry = '[{"node":${other.toRaw().text},"at":1}]';
      final fields = mine.fields.set('noted', mine.noted.set('conflicts', RawJson.trusted(entry)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    test('the settings of any copy', () => expect(_on(boxSettingsForCopy(settings)), isNull));

    test('a box whose type is switched off, copied as it stands', () {
      expect(of(_box(_note(settings))), {_s: true}, reason: 'the control');
      expect(of(rawBoxForCopy(_box(_note(settings)))), isNull);
    });

    test('keep both, decoded', () {
      expect(of(copyIn(placeBoth(_page([conflicted()]), 'b1', codec: const _NoteCodec()))), isNull);
    });

    test('keep both, not decoded', () {
      expect(of(copyIn(placeBoth(_page([conflicted()]), 'b1'))), isNull);
    });

    test('a template, decoded and not', () {
      final p = _page([_box(_note(settings))]);
      expect(of(copyIn(withoutCopiedSettings(p, CodecRegistry()..register(const _NoteCodec())))), isNull);
      expect(of(copyIn(withoutCopiedSettings(p, CodecRegistry()))), isNull);
    });

    test('the archive copy of a rollover', () {
      final copy = buildArchiveCopy(
        live: _box(_note(settings)),
        newBoxId: 'arc',
        bounds: const Bounds(0, 0, 10, 10),
        rolloverId: '0123456789abcdef',
        after: null,
        from: null,
        to: 5,
        reason: 'r',
        sourcePage: 'p',
        rev: 'v',
      )!;
      expect(of(copy.box), isNull);
    });
  });

  group('Save a copy elsewhere loses only the right (R-18)', () {
    // Odd spacing, a number form and unknown keys: any rewrite would show.
    String data(String right) =>
        '{ "document" : {"type":"page"}, "n": 2e0, "settings" : {"v":1, "new":[1.0],"owner":{"kind":"steward","code":"$_code"},'
        '"steward":{"access":{"$_s":"organize"}$right, "autoCommit":["$_code"]}} }';
    const right = ',"replaceOthers":{"$_s":true}';

    BoxRecord record(String text, {String id = 'b1', String type = 'noted.note', int version = 1, String rev = 'r'}) => BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: version,
      bounds: const Bounds(0, 0, 100, 50),
      data: RawJson.trusted(text),
      snapshotText: 'x',
      rev: rev,
    );
    BoxRecord recording(BoxRecord mine, List<BoxRecord> others) =>
        mine.withConflicts([for (final (i, o) in others.indexed) BoxConflict.other(node: o.toRaw(), at: i, device: 'D')]);
    BoxRecord cleaned(BoxRecord b) => withoutReplaceRight(_page([b])).node(b.id)! as BoxRecord;

    test('every other byte of the data stays, under a new revision', () {
      for (final type in ['noted.note', aiBoxTypeId, flowTypeId]) {
        final b = record(data(right), type: type);
        final c = cleaned(b);
        expect(c.data!.text, data(''), reason: type);
        expect(c.id, 'b1');
        expect(c.rev, isNot('r'));
        expect(c.baseRev, 'r');
      }
    });

    test('left byte for byte: nothing to take, sealed, encrypted, another type or data version, settings or data that do not read', () {
      final sealed = record(data(right));
      final marked = sealed.fields.set('noted', sealed.noted.set('encrypted', const RawJson.trusted('true')).toRaw());
      for (final b in [
        record(data('')),
        sealed.withSeal(BoxSeal(rev: sealed.rev, at: 1, by: 'user')),
        record(data(right), type: 'vendor.chart'),
        record(data(right), version: 2),
        record(data(right).replaceFirst('"v":1', '"v":2')),
        record('{"document":{},"settings":7}'),
        record('[1]'),
        BoxRecord.tryRead(marked, marked.toRaw())!,
      ]) {
        final p = _page([b]);
        expect(identical(withoutReplaceRight(p), p), isTrue, reason: b.toRaw().text);
      }
    });

    test('a recorded version at any depth loses it, and settling brings it back by no choice', () {
      final deep = record(data(right).replaceFirst('2e0', '3e0'), rev: 'r3');
      final other = recording(record(data(right).replaceFirst('2e0', '4e0'), rev: 'r2'), [deep]);
      final vendor = record(data(right), type: 'vendor.chart', rev: 'r4');
      final p = withoutReplaceRight(_page([recording(record(data(right)), [other, vendor])]));
      final b = p.node('b1')! as BoxRecord;
      expect(b.conflicts.last.node, vendor.toRaw(), reason: 'not this build\'s to change');
      expect(b.conflicts.first.device, 'D');
      expect((readNode(b.conflicts.first.node!, fallbackId: 'b1') as BoxRecord).data!.text, data('').replaceFirst('2e0', '4e0'));
      expect((readNode(b.conflicts.first.inner.single.node!, fallbackId: 'b1') as BoxRecord).data!.text, data('').replaceFirst('2e0', '3e0'));
      for (final codec in [null, const _NoteCodec()]) {
        for (final settle in [keepMine, keepOther, placeBoth]) {
          final once = settle(p, 'b1', codec: codec);
          expect(once, isNot(same(p)));
          for (final n in once.nodes.whereType<BoxRecord>()) {
            if (n.typeId == 'noted.note') expect(n.data!.text, isNot(contains('replaceOthers')));
          }
        }
      }
    });

    test('a box whose recorded versions do not all read keeps them as written', () {
      final b = record(data(right));
      final fields = b.fields.set('noted', b.noted.set('conflicts', const RawJson.trusted('[ {"later":$_later} ]')).toRaw());
      final c = cleaned(BoxRecord.tryRead(fields, fields.toRaw())!);
      expect(c.data!.text, data(''));
      expect(c.noted['conflicts']!.text, '[ {"later":$_later} ]');
    });
  });

  group('confirmed on this machine', () {
    late Directory dir;
    late AiAccessStore store;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('noted_steward_correct');
      store = AiAccessStore(File('${dir.path}${Platform.pathSeparator}$aiAccessFileName'));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('per binder, steward, page and box; off forgets it', () {
      bool has({String binder = 'B', StewardRef ref = _ref, String page = 'p', String box = 'b'}) => AiAccessView.parse(
        store.file.readAsStringSync(),
      ).confirmedStewardReplace(ref, binderId: binder, page: page, box: box);
      void put(bool on) => store.confirmStewardReplaceFor(binder: 'B', steward: _s, page: 'p', box: 'b', on: on);
      put(true);
      put(true);
      expect(has(), isTrue);
      expect([has(binder: 'C'), has(ref: _otherRef), has(page: 'q'), has(box: 'c')], everyElement(isFalse));
      put(false);
      expect(has(), isFalse);
    });

    test('a level confirmed here says nothing of it', () {
      store.confirmStewardLevelFor(binder: 'B', steward: _s, page: 'p', box: 'b', level: StewardLevel.organize);
      final view = AiAccessView.parse(store.file.readAsStringSync());
      expect(view.confirmedStewardReplace(_ref, binderId: 'B', page: 'p', box: 'b'), isFalse);
    });
  });
}
