// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The encryption mark (`encrypted` or `cipher` in a box's header) in the page
// merges and the codec registry: part of what is compared, never dropped, and
// a box that carries it never reaches a codec.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

/// Merges any two versions, and counts what it is handed.
class _Codec extends BoxCodec<String> {
  _Codec(this.typeId);

  @override
  final String typeId;
  final decoded = <String>[];
  var merges = 0;

  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) {
    decoded.add(json! as String);
    return json as String;
  }

  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => 'snap:$data';
  @override
  AiExposure aiExposure(String data) => AiText(data);
  @override
  MergeResult<String> merge(String base, String mine, String theirs) {
    merges++;
    return Merged('$mine+$theirs');
  }
}

const _type = 'test.merge';

BoxRecord _box({String type = _type, String data = 'one', String rev = 'r0'}) => BoxRecord.create(
  id: 'a',
  typeId: type,
  dataVersion: 1,
  bounds: const Bounds(0, 0, 100, 50),
  data: RawJson.encode(data),
  snapshotText: 'snap:$data',
  rev: rev,
);

BoxRecord _edit(BoxRecord b, String data, String rev) =>
    b.withContent(data: RawJson.encode(data), dataVersion: 1, snapshotText: 'snap:$data', newRev: rev);

BoxRecord _marked(BoxRecord b, String key) =>
    readNode(RawJson.trusted(b.toRaw().text.replaceFirst('"noted":{', '"noted":{"$key":true,')), fallbackId: b.id) as BoxRecord;

NotedPage _page(BoxRecord b) =>
    NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(b);

BoxRecord _in(NotedPage p) => p.node('a')! as BoxRecord;

// The box's own node and every version recorded in it, as text.
List<String> _held(BoxRecord b) => [
  b.withoutConflicts().toRaw().text,
  for (final c in b.conflictsAtEveryDepth) ?c.node?.text,
];

void main() {
  late _Codec codec;
  late CodecRegistry codecs;

  setUp(() {
    codec = _Codec(_type);
    codecs = CodecRegistry()..register(codec);
  });

  for (final key in ['encrypted', 'cipher']) {
    group('"$key"', () {
      final base = _box();
      final marked = _marked(base, key);

      group('three-way merge', () {
        BoxRecord merged(BoxRecord b, BoxRecord m, BoxRecord t) =>
            _in(mergePage(_page(b), _page(m), _page(t), codecs, theirsTime: 7).page);

        test('the incoming version only gained the mark: taken byte for byte', () {
          expect(merged(base, base, marked).toRaw().text, marked.toRaw().text);
        });

        test('the incoming version only lost the mark: taken byte for byte', () {
          expect(merged(marked, marked, base).toRaw().text, base.toRaw().text);
        });

        test('this device\'s version only gained the mark: kept', () {
          expect(merged(base, marked, base).toRaw().text, marked.toRaw().text);
        });

        test('no version without the mark is changed: an unmarked edit is still taken', () {
          final t = _edit(base, 'two', 'r1');
          expect(merged(base, base, t).toRaw().text, t.toRaw().text);
        });

        for (final (name, content) in [('only gained the mark', false), ('gained the mark and changed', true)]) {
          test('edited here, the incoming version $name: both kept, none decoded or merged', () {
            final m = _edit(base, 'mine', 'r1');
            final t = content ? _marked(_edit(base, 'secret', 'r2'), key) : marked;
            final r = merged(base, m, t);
            expect(r.data!.decode(), 'mine');
            expect(r.conflicts.single.node!.text, t.toRaw().text);
            expect(codec.merges, 0);
            expect(codec.decoded, isNot(contains('secret')));
          });

          test('edited there, this device\'s version $name: both kept, none decoded or merged', () {
            final m = content ? _marked(_edit(base, 'secret', 'r2'), key) : marked;
            final t = _edit(base, 'theirs', 'r1');
            final r = merged(base, m, t);
            expect(r.withoutConflicts().toRaw().text, m.toRaw().text);
            expect(r.conflicts.single.node!.text, t.toRaw().text);
            expect(codec.merges, 0);
            expect(codec.decoded, isNot(contains('secret')));
          });
        }

        test('both sides changed from a marked base: the codec merges nothing', () {
          final r = merged(_marked(_box(data: 'secret'), key), _edit(base, 'mine', 'r1'), _edit(base, 'theirs', 'r2'));
          expect(r.isConflicted, isTrue);
          expect(codec.merges, 0);
          expect(codec.decoded, isNot(contains('secret')));
        });

        test('control: the same edits without a mark are merged by the codec', () {
          final r = merged(base, _edit(base, 'mine', 'r1'), _edit(base, 'theirs', 'r2'));
          expect(r.data!.decode(), 'mine+theirs');
          expect(codec.merges, 1);
        });

        test('sealed here, the incoming version gained the mark: recorded', () {
          final sealed = readNode(
            RawJson.trusted(base.toRaw().text.replaceFirst('"noted":{', '"noted":{"seal":{"rev":"r0"},')),
            fallbackId: 'a',
          ) as BoxRecord;
          expect(sealed.isSealed, isTrue);
          expect(_held(merged(sealed, sealed, marked)), contains(marked.toRaw().text));
        });
      });

      group('merge without a base', () {
        BoxRecord merged(BoxRecord original, BoxRecord copy) {
          final o = _page(original), c = _page(copy);
          final m = mergeConflictCopy(o, c, codecs, copyTime: 7, topOfChain: false).page;
          final back = readPage(writePage(m));
          expect(verifyConflictCopyMerge(back, o, c, topOfChain: false), isNull);
          expect(consumedCopyHeld(back, c, topOfChain: false), isNull);
          return _in(back);
        }

        test('the copy only gained the mark: recorded', () {
          expect(merged(base, marked).conflicts.single.node!.text, marked.toRaw().text);
        });

        test('the original only gained the mark: kept, the copy recorded', () {
          final r = merged(marked, base);
          expect(r.withoutConflicts().toRaw().text, marked.toRaw().text);
          expect(r.conflicts.single.node!.text, base.toRaw().text);
        });

        test('an unmarked version edited from the marked one\'s revision never replaces it', () {
          final newer = _edit(base, 'two', 'r1');
          for (final (o, c) in [(marked, newer), (newer, marked)]) {
            expect(_held(merged(o, c)), containsAll([marked.toRaw().text, newer.toRaw().text]));
          }
        });

        test('a marked version edited from an unmarked one replaces it', () {
          final newer = _marked(_edit(base, 'two', 'r1'), key);
          for (final (o, c) in [(base, newer), (newer, base)]) {
            expect(merged(o, c).toRaw().text, newer.toRaw().text);
          }
        });

        test('the checks after a merge miss a marked version that was dropped', () {
          final newer = _edit(base, 'two', 'r1');
          for (final file in [base, newer]) {
            expect(verifyConflictCopyMerge(_page(file), _page(file), _page(marked), topOfChain: false), isNotNull);
            expect(consumedCopyHeld(_page(file), _page(marked), topOfChain: false), isNotNull);
          }
        });
      });

      test('a landed version whose mark another writer dropped is recorded', () {
        final mine = _marked(_edit(base, 'mine', 'r1'), key);
        for (final now in [_edit(base, 'mine', 'r1'), _edit(mine, 'two', 'r2')]) {
          final unmarked = readNode(
            RawJson.trusted(now.toRaw().text.replaceFirst('"$key":true,', '')),
            fallbackId: 'a',
          ) as BoxRecord;
          expect(isEncryptedBox(unmarked), isFalse);
          final r = recordLostEdits(_page(base), _page(mine), _page(mine), _page(unmarked), at: 7);
          expect(_held(_in(r.page)), contains(mine.toRaw().text), reason: '${now.rev}');
        }
      });

      test('a box of any type that carries the mark is never decoded', () {
        expect(codecs.resolve(base), isA<LiveBox>());
        expect(codec.decoded, ['one']);
        codec.decoded.clear();
        expect(
          codecs.resolve(marked),
          isA<UnsupportedBox>().having((u) => u.reason, 'reason', UnsupportedReason.unreadable),
        );
        expect(codec.decoded, isEmpty);
      });

      test('a type that is itself encrypted keeps its own codec, which reads its ciphertext', () {
        final own = _Codec('noted.encrypted');
        final registry = CodecRegistry()..register(own);
        final b = _box(type: 'noted.encrypted');
        expect(registry.resolve(_marked(b, key)), isA<LiveBox>());
        final r = mergePage(
          _page(_marked(b, key)),
          _page(_marked(_edit(b, 'mine', 'r1'), key)),
          _page(_marked(_edit(b, 'theirs', 'r2'), key)),
          registry,
          theirsTime: 7,
        );
        expect(r.conflictedIds, isEmpty);
        expect(_in(r.page).data!.decode(), 'mine+theirs');
        expect(isEncryptedBox(_in(r.page)), isTrue);
      });
    });
  }
}
