// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The steward's pure parts (0239; design 2026-12-06-lane-steward, revision 2,
// phase 1): its box and inbox records and their merges, its note writes and
// their rights, its reach helpers and the page splices it publishes with.

const _a = '00000000000000a1';
const _b = '00000000000000b2';

Map<String, Object?> _code(String id, {String binder = 'bdr', String box = 'stw'}) => StewardCode.entry(
  id: id,
  label: 'L$id',
  hash: aiKeyHash('k$id'),
  created: DateTime.utc(2026, 12, 6),
  binder: binder,
  box: box,
);

Map<String, Object?> _para(String text) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      if (text.isNotEmpty) {'insert': text},
    ],
  },
};

Map<String, Object?> _note(List<String> lines, {Object? settings}) => {
  'document': {
    'type': 'page',
    'children': [for (final l in lines) _para(l)],
  },
  'settings': ?settings,
};

Map<String, Object?>? _rulesMerge(Map<String, Object?> b, Map<String, Object?> m, Map<String, Object?> t) {
  if (stewardJsonEquals(m, t) || stewardJsonEquals(b, t)) return m;
  if (stewardJsonEquals(b, m)) return t;
  return null;
}

void main() {
  group('the steward box', () {
    test('a revocation from either side wins; closed writes false when both changed it', () {
      final base = StewardBoxData.empty().withCode(_code(_a)).withClosedWrites(false);
      final mine = base.withRevoked([_a]).withClosedWrites(true);
      final theirs = base.withCode(_code(_b)).withClosedWrites(true);
      final m = mergeStewardBox(base, mine, theirs, _rulesMerge)!;
      expect(m.revoked, {_a});
      expect(m.codes.map((c) => c.id).toSet(), {_a, _b});
      expect(m.closedWrites, isTrue, reason: 'both turned it on the same way');
      final off = mergeStewardBox(base.withClosedWrites(true), mine.withClosedWrites(false), theirs.withClosedWrites(true), _rulesMerge)!;
      expect(off.closedWrites, isFalse);
    });

    test('rules both changed are a conflict, and the steward is then refused', () {
      final base = StewardBoxData.empty();
      final mine = base.withRules({'document': {'type': 'page', 'children': [_para('a')]}});
      final theirs = base.withRules({'document': {'type': 'page', 'children': [_para('b')]}});
      expect(mergeStewardBox(base, mine, theirs, _rulesMerge), isNull);
    });

    test('a code binds to its own box and binder only', () {
      final c = StewardCode.fromJson(_code(_a))!;
      expect(c.boundTo(box: 'stw', binder: 'bdr'), isTrue);
      expect(c.boundTo(box: 'other', binder: 'bdr'), isFalse);
      expect(c.boundTo(box: 'stw', binder: 'copy'), isFalse);
      final ai = c.toAiCode();
      expect(ai.role, AiCodeRole.organize);
      expect(ai.canRead, isFalse, reason: 'an Organize code is no Reader code');
      expect(ai.target.kind, AiCodeTargetKind.binder);
      expect(verifyAiCode('noted_${_a}_${'k' * 43}', [ai], DateTime.utc(2026)).ok, isFalse);
    });

    test('a copy keeps tombstones and no codes', () {
      final copy = StewardBoxData.empty().withCode(_code(_a)).withRevoked([_b]).withClosedWrites(true).forCopy();
      expect(copy.codes, isEmpty);
      expect(copy.revoked, {_b});
      expect(copy.closedWrites, isFalse);
    });
  });

  group('the inbox', () {
    Map<String, Object?> entry(String id, String text, {String code = _a}) => StewardEntry.bySteward(
      id: id,
      code: code,
      label: 'S',
      text: text,
      type: 'finding',
      commitment: 'none',
      reason: 'r',
      source: 's',
      created: DateTime.utc(2026, 12, 6),
    );

    test('status precedence: filed beats dismissed beats open', () {
      final base = StewardInboxData.empty().withEntry(entry('e1', 'x'));
      final mine = base.withStatus('e1', 'dismissed');
      final theirs = base.withStatus('e1', 'filed', filed: (page: 'p', box: null));
      final m = mergeStewardInbox(base, mine, theirs);
      expect(m.findEntry('e1')!.status, 'filed');
      expect(m.findEntry('e1')!.filed!.page, 'p');
      expect(mergeStewardInbox(base, theirs, mine).findEntry('e1')!.status, 'filed');
    });

    test('a text both sides changed is split, with the same ids on both machines', () {
      final base = StewardInboxData.empty().withEntry(entry('e1', 'x'));
      final mine = base.withEntry(entry('e1', 'mine'));
      final theirs = base.withEntry(entry('e1', 'theirs'));
      final one = mergeStewardInbox(base, mine, theirs);
      final two = mergeStewardInbox(base, theirs, mine);
      Set<(String, String)> pairs(StewardInboxData d) => {for (final e in d.entries) (e.id, e.text)};
      expect(pairs(one), pairs(two));
      expect(one.entries, hasLength(2));
      expect(one.entries.map((e) => e.id), contains('e1'));
    });

    test('entries are unioned by id and never deleted by a merge', () {
      final base = StewardInboxData.empty();
      final m = mergeStewardInbox(base, base.withEntry(entry('e1', 'a')), base.withEntry(entry('e2', 'b')));
      expect(m.entries.map((e) => e.id).toSet(), {'e1', 'e2'});
    });

    test('a steward sees only its own entries and those addressed to it (B9)', () {
      final d = StewardInboxData.empty()
          .withEntry(entry('e1', 'a'))
          .withEntry(entry('e2', 'b', code: _b))
          .withEntry({'id': 'e3', 'text': 'for b', 'by': {'kind': 'user', 'device': 'pc'}, 'to': _b, 'status': 'open'});
      expect(d.entriesFor(_a).map((e) => e.id), ['e1']);
      expect(d.entriesFor(_b).map((e) => e.id), ['e2', 'e3']);
    });

    test('status never moves back', () {
      final d = StewardInboxData.empty().withEntry(entry('e1', 'a')).withStatus('e1', 'filed', filed: (page: 'p', box: 'b'));
      expect(d.withStatus('e1', 'dismissed').findEntry('e1')!.status, 'filed');
    });
  });

  group('note writes', () {
    test('create: owned by the code, with steward.text the hash of the new document', () {
      final d = stewardNewNoteData('# Plan', code: _a);
      final s = BoxSettings.read(settingsOfData(d))!;
      expect(s.ownerCode, _a);
      expect(s.stewardText, stewardDocumentHash(d['document']));
    });

    test('replace only in an owned box whose text is still the code\'s own', () {
      final d = stewardNewNoteData('one', code: _a);
      expect(stewardEditRefusal(d, _a, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNull);
      expect(stewardEditRefusal(d, _b, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNotNull);
      // The user typed into it: its document no longer matches steward.text.
      final edited = {
        ...d,
        'document': {
          'type': 'page',
          'children': [_para('typed by the user')],
        },
      };
      expect(stewardEditRefusal(edited, _a, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNotNull);
      expect(stewardEditRefusal(edited, _a, StewardWriteMode.append, confirmedHere: StewardLevel.read), isNull);
    });

    test('append to a box auto-committing for the code only once confirmed here; never for another code', () {
      final d = _note(['x'], settings: {
        'v': 1,
        'steward': {'autoCommit': [_a]},
      });
      expect(stewardEditRefusal(d, _a, StewardWriteMode.append, confirmedHere: StewardLevel.read), stewardAutoCommitUnconfirmed);
      expect(stewardEditRefusal(d, _a, StewardWriteMode.append, confirmedHere: StewardLevel.write), isNull);
      expect(stewardEditRefusal(d, _b, StewardWriteMode.append, confirmedHere: StewardLevel.write), isNotNull);
    });

    test('a settings object of version 2 leaves the box readable only', () {
      final d = _note(['x'], settings: {
        'v': 2,
        'owner': {'kind': 'steward', 'code': _a},
      });
      expect(stewardEditRefusal(d, _a, StewardWriteMode.append, confirmedHere: StewardLevel.write), isNotNull);
    });

    test('a write changes the document and steward.text together, and keeps every other key', () {
      final d = {...stewardNewNoteData('one', code: _a), 'future': 1};
      final w = applyStewardNoteWrite(d, const StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a));
      expect(w['future'], 1);
      expect(BoxSettings.read(settingsOfData(w))!.stewardText, stewardDocumentHash(w['document']));
      final children = (w['document']! as Map)['children']! as List;
      expect(children, hasLength(2));
      // An append by an auto-commit code leaves steward.text alone.
      final other = applyStewardNoteWrite(w, const StewardWrite(content: 'three', mode: StewardWriteMode.append, code: _b));
      expect(BoxSettings.read(settingsOfData(other))!.stewardText, BoxSettings.read(settingsOfData(w))!.stewardText);
    });

    test('an append to children that is not a list is refused, the record kept', () {
      final d = <String, Object?>{
        'document': {'type': 'page', 'children': {'type': 'paragraph', 'data': {'delta': [{'insert': 'recover me'}]}}},
      };
      final before = jsonEncode(d);
      const append = StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a);
      expect(stewardNoteWriteRefusal(d, append), isNotNull);
      expect(() => applyStewardNoteWrite(d, append), throwsFormatException);
      expect(jsonEncode(d), before);
      const replace = StewardWrite(content: 'two', mode: StewardWriteMode.replace, code: _a);
      expect(stewardNoteWriteRefusal(d, replace), isNull);
      expect(stewardNoteWriteRefusal({'document': {'type': 'page'}}, append), isNull);
    });

    test('an append to a document that is not an object is refused, the record kept', () {
      final d = <String, Object?>{
        'document': [{'type': 'paragraph', 'data': {'delta': [{'insert': 'recover me'}]}}],
      };
      final before = jsonEncode(d);
      const append = StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a);
      expect(stewardNoteWriteRefusal(d, append), isNotNull);
      expect(() => applyStewardNoteWrite(d, append), throwsFormatException);
      expect(jsonEncode(d), before);
      const replace = StewardWrite(content: 'two', mode: StewardWriteMode.replace, code: _a);
      expect(stewardNoteWriteRefusal(d, replace), isNull);
      expect(stewardNoteWriteRefusal({'document': null}, append), isNull);
      expect(stewardNoteWriteRefusal(<String, Object?>{}, append), isNull);
    });

    test('an append after a user edit keeps the box the user\'s: a later replace is refused', () {
      final d = stewardNewNoteData('one', code: _a);
      // The user edits the steward's box.
      final doc = Map<String, Object?>.from(d['document']! as Map);
      doc['children'] = [
        ...(doc['children']! as List),
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': 'mine'},
            ],
          },
        },
      ];
      final edited = {...d, 'document': doc};
      expect(stewardEditRefusal(edited, _a, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNotNull);
      // The steward appends; the user's edit must still block a replace.
      final appended = applyStewardNoteWrite(edited, const StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a));
      expect(BoxSettings.read(settingsOfData(appended))!.stewardText, BoxSettings.read(settingsOfData(d))!.stewardText);
      expect(stewardEditRefusal(appended, _a, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNotNull);
    });

    test('an append after an empty paragraph with indented text keeps the paragraph and its children (storage R-1)', () {
      final d = stewardNewNoteData('first', code: _a);
      // The user adds an empty paragraph and indents a line of text under it.
      final parent = {
        ..._para(''),
        'children': [_para('indented')],
      };
      final doc = Map<String, Object?>.from(d['document']! as Map);
      final before = [...(doc['children']! as List), parent];
      doc['children'] = before;
      final edited = {...d, 'document': doc};
      final appended = applyStewardNoteWrite(edited, const StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a));
      final children = (appended['document']! as Map)['children']! as List;
      expect(children, [...before, ...markdownToNoteBlocks('two')]);
      // The user's edit still keeps the box the user's: steward.text unchanged,
      // a later replace refused.
      expect(BoxSettings.read(settingsOfData(appended))!.stewardText, BoxSettings.read(settingsOfData(d))!.stewardText);
      expect(stewardEditRefusal(appended, _a, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNotNull);
    });

    test('an append trims a trailing paragraph only when it and every descendant are empty (storage R-1)', () {
      Map<String, Object?> empty([Object? children]) => {
        ..._para(''),
        'children': ?children,
      };
      final kept = <String, Map<String, Object?>>{
        'deep nesting': empty([
          empty([
            empty([_para('deep')]),
          ]),
        ]),
        'an embed below': empty([
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {
                  'insert': {'formula': 'x'},
                },
              ],
            },
          },
        ]),
        'whitespace below': empty([_para(' ')]),
        'another block type below': empty([
          {
            'type': 'heading',
            'data': {'delta': <Object?>[], 'level': 1},
          },
        ]),
        'children not a list': empty('oops'),
        'a child not a block': empty([42]),
        'a child without data': empty([
          {'type': 'paragraph'},
        ]),
        'an operation without an insert': {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'retain': 1},
            ],
          },
        },
      };
      final written = markdownToNoteBlocks('two');
      for (final e in kept.entries) {
        final data = {
          'document': {
            'type': 'page',
            'children': [_para('first'), e.value],
          },
        };
        final w = applyStewardNoteWrite(data, const StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a));
        expect((w['document']! as Map)['children'], [_para('first'), e.value, ...written], reason: e.key);
      }
      final trimmed = <String, Map<String, Object?>>{
        'an empty leaf': _para(''),
        'an empty insert': {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': ''},
            ],
          },
        },
        'no children': empty(<Object?>[]),
        'an entirely empty tree': empty([
          empty([empty(), _para('')]),
        ]),
      };
      for (final e in trimmed.entries) {
        final data = {
          'document': {
            'type': 'page',
            'children': [_para('first'), e.value],
          },
        };
        final w = applyStewardNoteWrite(data, const StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a));
        expect((w['document']! as Map)['children'], [_para('first'), ...written], reason: e.key);
      }
      // At most one trailing paragraph goes.
      final two = {
        'document': {
          'type': 'page',
          'children': [_para('first'), _para(''), _para('')],
        },
      };
      final w = applyStewardNoteWrite(two, const StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a));
      expect((w['document']! as Map)['children'], [_para('first'), _para(''), ...written]);
    });

    test('a settlement that removed steward.text leaves the box untrusted: an append adopts nothing, a replace is refused, the user text stays (R-1)', () {
      final d = stewardNewNoteData('one', code: _a);
      expect(BoxSettings.read(settingsOfData(d))!.stewardText, isNotNull, reason: 'creation sets the hash explicitly');
      // Two versions whose steward.text differ settle to a box without it.
      final other = boxSettingsWith(settingsOfData(d), (s) {
        s['steward'] = {...(s['steward']! as Map).cast<String, Object?>(), 'text': 'f' * 64};
      });
      final merged = mergeBoxSettingsTwoWay(settingsOfData(d), other).value;
      final settled = dataWithSettings(d, merged);
      expect(BoxSettings.read(settingsOfData(settled))!.ownerCode, _a);
      expect(BoxSettings.read(settingsOfData(settled))!.stewardText, isNull);
      // The user edits the retained note, then the steward appends.
      final doc = Map<String, Object?>.from(settled['document']! as Map);
      doc['children'] = [...(doc['children']! as List), _para('typed by the user')];
      final edited = {...settled, 'document': doc};
      final appended = applyStewardNoteWrite(edited, const StewardWrite(content: 'two', mode: StewardWriteMode.append, code: _a));
      expect(BoxSettings.read(settingsOfData(appended))!.stewardText, isNull, reason: 'the whole document is not the steward\'s write');
      expect(stewardEditRefusal(appended, _a, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNotNull);
      expect('${appended['document']}', contains('typed by the user'));
      expect(stewardEditRefusal(appended, _a, StewardWriteMode.append, confirmedHere: StewardLevel.read), isNull);
    });

    test('the note codec takes the same write', () {
      final codec = _NoteLike();
      expect(codec.stewardWrite(const {}, const StewardWrite(content: 'x', mode: StewardWriteMode.append, code: _a)), isNull);
    });
  });

  group('reach', () {
    test('Open and Privileged are reached; Guarded never', () {
      expect(stewardReaches(AiAccess.open), isTrue);
      expect(stewardReaches(AiAccess.privileged), isTrue);
      expect(stewardReaches(AiAccess.guarded), isFalse);
    });

    test('nextOrder counts every sibling, unreadable ones included', () {
      expect(stewardNextOrder([0, 5, 2]), 6);
      expect(stewardNextOrder(const []), 0);
    });

    test('a move under its own descendant is a loop', () {
      final parent = {'c': 'b', 'b': 'a', 'a': null};
      expect(stewardMoveCycles('a', 'c', (id) => parent[id]), isTrue);
      expect(stewardMoveCycles('c', 'a', (id) => parent[id]), isFalse);
      final kids = {'a': ['b'], 'b': ['c'], 'c': <String>[]};
      expect(stewardDescendants('a', (id) => kids[id] ?? const []), ['b', 'c']);
    });

    test('a move that loosens access or a box type is refused', () {
      bool loosens(AiAccess before, AiAccess after, Set<String> offBefore, Set<String> offAfter) => stewardMoveLoosens(
        pages: ['p'],
        accessBefore: (_) => before,
        accessAfter: (_) => after,
        disallowedBefore: (_) => offBefore,
        disallowedAfter: (_) => offAfter,
      );
      expect(loosens(AiAccess.privileged, AiAccess.open, {}, {}), isTrue);
      expect(loosens(AiAccess.open, AiAccess.privileged, {}, {}), isFalse);
      expect(loosens(AiAccess.open, AiAccess.open, {'noted.ai'}, {}), isTrue);
      expect(loosens(AiAccess.open, AiAccess.open, {}, {'noted.ai'}), isFalse);
    });
  });

  group('splices', () {
    BoxRecord box(String id, {Object? data, Bounds at = const Bounds(0, 0, 100, 40)}) => BoxRecord.create(
      id: id,
      typeId: 'noted.note',
      dataVersion: 1,
      bounds: at,
      data: RawJson.encode(data ?? _note(['x'])),
      snapshotText: 'x',
      rev: 'r-$id',
    );
    final foreign = BoxRecord.create(
      id: 'enc',
      typeId: 'noted.encrypted',
      dataVersion: 3,
      bounds: const Bounds(0, 100, 50, 50),
      data: RawJson.trusted('{"cipher":"AAAA",  "pad" : 1}'),
      snapshotText: '[encrypted]',
      rev: 'r-enc',
    );
    NotedPage page(List<CanvasNode> nodes) {
      var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
      for (final n in nodes) {
        p = p.insertNode(n);
      }
      return p;
    }

    test('append keeps every byte before it, a BOM and an encrypted box included', () {
      final text = '﻿${writePage(page([box('a'), foreign]))}';
      final out = spliceAppendNode(text, box('b'))!;
      expect(out.startsWith('﻿'), isTrue);
      final read = readPage(out.substring(1));
      expect(read.node('b'), isNotNull);
      expect((read.node('enc')! as BoxRecord).data!.text, foreign.data!.text);
      final cut = out.indexOf(box('b').toRaw().text);
      expect(out.substring(0, cut - 1), text.substring(0, cut - 1));
      expect(spliceAppendNode(out, box('b')), isNull, reason: 'an id already there');
    });

    test('append to an empty page', () {
      final out = spliceAppendNode(writePage(page(const [])), box('a'))!;
      expect(readPage(out).node('a'), isNotNull);
    });

    test('bounds change only the geometry of that record; rev stays', () {
      final text = writePage(page([box('a'), foreign]));
      final out = spliceNodeBounds(text, 'a', const Bounds(10, 20, 100, 40))!;
      final a = readPage(out).node('a')! as BoxRecord;
      expect(a.bounds, const Bounds(10, 20, 100, 40));
      expect(a.rev, 'r-a');
      expect(out.contains(foreign.toRaw().text), isTrue);
      expect(spliceNodeBounds(text, 'missing', const Bounds(0, 0, 1, 1)), isNull);
    });

    test('meta fields change only the header', () {
      final text = writePage(page([box('a'), foreign]));
      final out = spliceMetaFields(text, (m) => m.withTitle('New'))!;
      final p = readPage(out);
      expect(p.meta.title, 'New');
      expect(out.contains(foreign.toRaw().text), isTrue);
      expect(out.contains(box('a').toRaw().text), isTrue);
    });
  });
}

class _NoteLike extends BoxCodec<Map<String, Object?>> {
  @override
  String get typeId => 'test.plain';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => const {};
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => '';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => const AiText('');
}
