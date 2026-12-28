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
      final own = _settings(text: stewardDocumentHash(_doc('mine')), replaceOthers: {_s: true});
      expect(_verdict(own, here: false), (refusal: null, correction: false));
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
