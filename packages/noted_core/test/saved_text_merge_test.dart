// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Boxes two devices wrote that differ only in the saved text, which is derived:
// the page merges. The core compares raw JSON and decodes nothing.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

const _data = RawJson.trusted('{"kind":"column"}');

final BoxRecord _base = BoxRecord.create(
  id: 'v',
  typeId: 'test.chart',
  dataVersion: 1,
  bounds: const Bounds(0, 0, 100, 50),
  data: _data,
  snapshotText: 'Chart',
  rev: 'r0',
);

/// [_base] as a device that wrote [text] to it left it.
BoxRecord _wrote(String text, String rev, {int? at, RawJson data = _data, int version = 1}) => _base.withContent(
  data: data,
  dataVersion: version,
  snapshotText: text,
  newRev: rev,
  device: 'device-$rev',
  at: at,
);

/// [box] with [key] of its node, or of its `noted` header, set to [json].
BoxRecord _with(BoxRecord box, String key, String json, {bool header = true}) {
  final fields = header
      ? box.fields.set('noted', box.noted.set(key, RawJson.trusted(json)).toRaw())
      : box.fields.set(key, RawJson.trusted(json));
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

NotedPage _page(BoxRecord box) => NotedPage.fromParts(
  RawObject.parse('{}'),
  PageMeta.create(id: 'p', title: 'T', order: 0),
  [box],
);

PageMerge _copy(BoxRecord original, BoxRecord copy) =>
    mergeConflictCopy(_page(original), _page(copy), _derived(), copyTime: 9, topOfChain: true);

BoxRecord _boxOf(PageMerge merge) => merge.page.node('v')! as BoxRecord;

void main() {
  group('a conflict copy that differs only in the saved text', () {
    final a = _wrote('rows of A', 'rA', at: 2);
    final b = _wrote('rows of B', 'rB', at: 1);

    test('is no conflict, and both orders keep the later write whole', () {
      for (final (o, c) in [(a, b), (b, a)]) {
        final merge = _copy(o, c);
        expect(merge.conflictedIds, isEmpty);
        expect(_boxOf(merge).toRaw(), a.toRaw());
      }
    });

    test('without times, both orders keep the same one', () {
      final x = _wrote('one', 'r1'), y = _wrote('two', 'r2');
      expect(_boxOf(_copy(x, y)).toRaw(), _boxOf(_copy(y, x)).toRaw());
    });

    test('passes the checks of the merged file, and merging again changes nothing', () {
      for (final (o, c) in [(a, b), (b, a)]) {
        final merged = _copy(o, c).page;
        expect(verifyConflictCopyMerge(merged, _page(o), _page(c), topOfChain: true, codecs: _derived()), isNull);
        expect(consumedCopyHeld(merged, _page(c), topOfChain: true, codecs: _derived()), isNull);
        final again = mergeConflictCopy(merged, _page(c), _derived(), copyTime: 10, topOfChain: true);
        expect(again.conflictedIds, isEmpty);
        expect(again.page.node('v')!.toRaw(), merged.node('v')!.toRaw());
      }
    });

    test('the later check still finds it after the box was moved', () {
      final merged = _copy(a, b).page;
      final moved = _page((merged.node('v')! as BoxRecord).withBounds(const Bounds(5, 5, 100, 50)));
      expect(consumedCopyHeld(moved, _page(b), topOfChain: true, codecs: _derived()), isNull);
    });

    test('the checks excuse the text only with codecs that say it is derived', () {
      final merged = _copy(a, b).page;
      final disallowed = merged.withMeta(merged.meta.withBoxType('test.chart', false));
      for (final codecs in [null, CodecRegistry(), CodecRegistry()..register(const _Chart())]) {
        expect(verifyConflictCopyMerge(merged, _page(a), _page(b), topOfChain: true, codecs: codecs), isNotNull);
        expect(consumedCopyHeld(merged, _page(b), topOfChain: true, codecs: codecs), isNotNull);
      }
      expect(consumedCopyHeld(disallowed, _page(b), topOfChain: true, codecs: _derived()), isNotNull);
    });

    test('anything else that differs is recorded as before', () {
      final others = <String, BoxRecord>{
        'data': _wrote('rows of B', 'rB', data: const RawJson.trusted('{"kind":"line"}')),
        'data formatting': _wrote('rows of B', 'rB', data: const RawJson.trusted('{ "kind":"column"}')),
        'data version': _wrote('rows of B', 'rB', version: 2),
        'frame': b.withBounds(const Bounds(1, 0, 100, 50)),
        'label': _with(b, 'label', '"SOURCE"'),
        'unknown header key': _with(b, 'future', '1'),
        'unknown node key': _with(b, 'color', '"1"', header: false),
        'stored conflicts': b.withConflict(BoxConflict.deleted(at: 1)),
        'same rev': _wrote('rows of B', 'rA', at: 1),
        'no rev': _with(b, 'rev', 'null'),
      };
      for (final MapEntry(:key, :value) in others.entries) {
        final merge = _copy(a, value);
        expect(merge.conflictedIds, {'v'}, reason: key);
        expect(_boxOf(merge).conflicts.any((c) => c.node == value.toRaw()) || key == 'stored conflicts', isTrue, reason: key);
      }
    });

    test('a sealed box is recorded as before', () {
      final merge = _copy(_with(a, 'seal', '{}'), _with(b, 'seal', '{}'));
      expect(merge.conflictedIds, {'v'});
    });
  });

  group('a text difference stays a conflict', () {
    final a = _wrote('rows of A', 'rA', at: 2);
    final b = _wrote('rows of B', 'rB', at: 1);
    PageMerge merge(CodecRegistry codecs, {NotedPage? original, NotedPage? copy, BoxRecord? x, BoxRecord? y}) =>
        mergeConflictCopy(original ?? _page(x ?? a), copy ?? _page(y ?? b), codecs, copyTime: 9, topOfChain: true);
    NotedPage off(BoxRecord box) {
      final page = _page(box);
      return page.withMeta(page.meta.withBoxType('test.chart', false));
    }

    test('for an unknown type', () => expect(merge(CodecRegistry()).conflictedIds, {'v'}));
    test('for a type whose text is not derived', () {
      expect(merge(CodecRegistry()..register(const _Chart())).conflictedIds, {'v'});
    });
    test('for a module that is off', () {
      expect(merge(CodecRegistry()..register(const _Derived(), enabled: false)).conflictedIds, {'v'});
    });
    test('for a newer data version on either side', () {
      final newer = _wrote('rows of B', 'rB', version: 2), same = _wrote('rows of A', 'rA', version: 2);
      expect(merge(_derived(), x: same, y: newer).conflictedIds, {'v'});
    });
    test('for a type either page disallows', () {
      expect(merge(_derived(), original: off(a)).conflictedIds, {'v'});
      expect(merge(_derived(), copy: off(b)).conflictedIds, {'v'});
    });
    test('for an encrypted or sealed box', () {
      for (final key in ['encrypted', 'cipher', 'seal']) {
        expect(merge(_derived(), x: _with(a, key, '{}'), y: _with(b, key, '{}')).conflictedIds, {'v'}, reason: key);
      }
    });
  });

  group('a three-way merge whose data is a side\'s', () {
    final codecs = _derived();
    PageMerge three(BoxRecord mine, BoxRecord theirs) =>
        mergePage(_page(_base), _page(mine), _page(theirs), codecs, theirsTime: 9);
    const line = RawJson.trusted('{"kind":"line"}');

    test('keeps that side\'s saved text, whichever side it is', () {
      final edited = _wrote('rows of the line', 'rA', at: 1, data: line);
      final rewritten = _wrote('other rows', 'rB', at: 2);
      for (final merge in [three(edited, rewritten), three(rewritten, edited)]) {
        expect(merge.conflictedIds, isEmpty);
        final box = _boxOf(merge);
        expect(box.data, line);
        expect((box.snapshotText, box.device, box.editedAt), ('rows of the line', 'device-rA', 1));
      }
    });

    test('of two such sides keeps the later text, and merging again keeps it', () {
      final a = _wrote('rows of A', 'rA', at: 2);
      final b = _wrote('rows of B', 'rB', at: 1);
      for (final (m, t) in [(a, b), (b, a)]) {
        final box = _boxOf(three(m, t));
        expect(box.snapshotText, 'rows of A');
        for (final again in [three(box, t), three(box, m), three(t, box)]) {
          expect(again.conflictedIds, isEmpty);
          expect(_boxOf(again).snapshotText, 'rows of A');
        }
      }
    });

    test('without times keeps the same text, also when merged again', () {
      final a = _wrote('rows of A', 'rA'), b = _wrote('rows of B', 'rB');
      for (final (m, t) in [(a, b), (b, a)]) {
        final box = _boxOf(three(m, t));
        expect(box.snapshotText, 'rows of B');
        expect(_boxOf(three(box, a)).snapshotText, 'rows of B');
      }
    });

    test('builds the saved text of data neither side has', () {
      final merged = three(_wrote('rows of A', 'rA', data: line), _wrote('rows of B', 'rB', data: const RawJson.trusted('{"title":1}')));
      expect(_boxOf(merged).snapshotText, 'Chart');
    });

    test('of a type whose text is not derived is a conflict when a text is not its own', () {
      final codecs = CodecRegistry()..register(const _Chart());
      final merge = mergePage(
        _page(_base),
        _page(_wrote('rows of A', 'rA', data: line)),
        _page(_wrote('rows of B', 'rB')),
        codecs,
        theirsTime: 9,
      );
      expect(merge.conflictedIds, {'v'});
    });
  });
}

/// A chart whose saved text, built from the data alone, has no rows. Data that
/// both sides changed differently merges into a third value.
class _Chart extends BoxCodec<Map<String, Object?>> {
  const _Chart();

  @override
  String get typeId => 'test.chart';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => (json! as Map).cast();
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => 'Chart';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => const AiHidden();

  @override
  MergeResult<Map<String, Object?>> merge(
    Map<String, Object?> base,
    Map<String, Object?> mine,
    Map<String, Object?> theirs,
  ) {
    final b = '$base', m = '$mine', t = '$theirs';
    if (m == t || t == b) return Merged(mine);
    if (m == b) return Merged(theirs);
    return Merged({...mine, ...theirs});
  }
}

CodecRegistry _derived() => CodecRegistry()..register(const _Derived());

/// A [_Chart] that says its saved text is derived.
class _Derived extends _Chart {
  const _Derived();

  @override
  bool get savedTextIsDerived => true;
}
