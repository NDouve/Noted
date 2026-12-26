// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The picture snapshot (0035, `noted.picture`, Box API 0.36): written with the
// content, and never lost, stale or leaked by what rewrites a box.

/// A PNG chunk, its CRC left 0: a picture snapshot's isn't checked.
List<int> chunk(String type, [List<int> data = const []]) => [
  ...(ByteData(4)..setUint32(0, data.length)).buffer.asUint8List(),
  ...ascii.encode(type),
  ...data,
  0, 0, 0, 0, //
];

/// A PNG as far as a picture snapshot is checked: the signature, an IHDR, the
/// chunks [before] and an IDAT of [more].
Uint8List png({int width = 4, int height = 3, List<int> before = const [], List<int> more = const []}) {
  final d = ByteData(33)
    ..setUint32(0, 0x89504E47)
    ..setUint32(4, 0x0D0A1A0A)
    ..setUint32(8, 13)
    ..setUint32(12, 0x49484452)
    ..setUint32(16, width)
    ..setUint32(20, height)
    ..setUint8(24, 8)
    ..setUint8(25, 6);
  return Uint8List.fromList([...d.buffer.asUint8List(), ...before, ...chunk('IDAT', more)]);
}

/// The picture [_Codec] gives for the text [text].
Uint8List pictureOf(String text) => png(more: utf8.encode(text));

String stored(String text) => base64Encode(pictureOf(text));

/// Its data is a text and settings; its picture shows both. A text in [odd]
/// gives that picture instead.
class _Codec extends BoxCodec<Map<String, Object?>> {
  const _Codec({this.odd = const {}, this.merges = false});

  final Map<String, Uint8List? Function()> odd;
  final bool merges;

  @override
  String get typeId => 'test.pic';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {'t': 'new'};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => json! as Map<String, Object?>;
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => data['t']! as String;
  @override
  Uint8List? snapshotPicture(Map<String, Object?> data) {
    final text = data['t']! as String;
    final give = odd[text];
    return give == null ? pictureOf('$text${data['settings'] ?? ''}') : give();
  }

  @override
  AiExposure aiExposure(Map<String, Object?> data) => AiText(data['t']! as String);
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(Map<String, Object?> data) => data['settings'];
  @override
  Map<String, Object?>? withBoxSettings(Map<String, Object?> data, Object? settings) => {
    't': data['t'],
    'settings': ?settings,
  };
  @override
  MergeResult<Map<String, Object?>> merge(
    Map<String, Object?> base,
    Map<String, Object?> mine,
    Map<String, Object?> theirs,
  ) => merges ? Merged({'t': '${mine['t']}+${theirs['t']}'}) : const Conflicted();
}

const _codec = _Codec();

CodecRegistry _registry([_Codec codec = _codec]) => CodecRegistry()..register(codec);

BoxRecord box(String text) => commitBox(createBox(_codec, const Bounds(0, 0, 100, 50)), _codec, {'t': text});

NotedPage pageOf(BoxRecord b) => NotedPage.create(PageMeta.create(id: 'p1', title: 'T', order: 0)).insertNode(b);

BoxRecord only(NotedPage p) => p.nodes.single as BoxRecord;

/// [b] with [value] as its `noted.picture`, as another program could write it.
BoxRecord withStored(BoxRecord b, Object? value) {
  final fields = b.fields.set('noted', b.noted.set('picture', RawJson.encode(value)).toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

/// A `noted.note` box at data version 1 holding a rollover setting a copy
/// drops, with [picture] in its header.
BoxRecord noteWith(Object? picture) => withStored(
  BoxRecord.create(
    id: 'n1',
    typeId: 'noted.note',
    dataVersion: 1,
    bounds: const Bounds(0, 0, 100, 50),
    data: RawJson.encode({
      'document': {'type': 'page', 'children': <Object?>[]},
      'settings': {
        'v': 1,
        'steward': {'access': 'write'},
      },
    }),
    snapshotText: 'note',
    rev: 'r1',
  ),
  picture,
);

void main() {
  group('what may be a picture', () {
    test('at most 64 KiB', () {
      final most = png(more: Uint8List(boxPictureMaxBytes - 45));
      expect(most, hasLength(64 * 1024));
      expect(isBoxPicture(most), isTrue);
      expect(decodeBoxPicture(RawJson.encode(base64Encode(most))), most);
      final over = png(more: Uint8List(boxPictureMaxBytes - 44));
      expect(isBoxPicture(over), isFalse);
      expect(encodeBoxPicture(over), isNull);
      expect(decodeBoxPicture(RawJson.encode(base64Encode(over))), isNull);
    });

    test('stored text too long to be one is refused by its length, before it is decoded', () {
      // The largest picture with every "/" escaped is still read.
      final most = png(more: List.filled(boxPictureMaxBytes - 45, 0xFF));
      final slashes = RawJson.parse('"${base64Encode(most).replaceAll('/', r'\/')}"');
      expect(slashes.text.length, greaterThan(170000));
      expect(decodeBoxPicture(slashes), most);

      // A good picture, had it been decoded.
      final good = base64Encode(png(more: Uint8List(30000)));
      String escaped(int c) => '\\u${c.toRadixString(16).padLeft(4, '0')}';
      final long = RawJson.parse('"${good.codeUnits.map(escaped).join()}"');
      expect(long.decode(), good);
      expect(boxPictureText(long), isNull);
      expect(decodeBoxPicture(long), isNull);
    });

    test('not an animated PNG, whatever stands before its acTL', () {
      final still = [
        ...chunk('gAMA', [0, 0, 0, 1]),
        ...chunk('PLTE', [1, 2, 3]),
      ];
      expect(isBoxPicture(png(before: still)), isTrue);
      expect(isBoxPicture(png(before: chunk('acTL', Uint8List(8)))), isFalse);
      expect(isBoxPicture(png(before: [...still, ...chunk('acTL', Uint8List(8))])), isFalse);
      // The letters in another chunk's data are not a chunk.
      expect(isBoxPicture(png(before: chunk('tEXt', chunk('acTL')))), isTrue);
    });

    test('whole chunks up to the first IDAT', () {
      final good = png(more: [1, 2, 3]);
      expect(isBoxPicture(good), isTrue);
      expect(isBoxPicture(Uint8List.sublistView(good, 0, 33)), isFalse, reason: 'no IDAT');
      expect(isBoxPicture(Uint8List.sublistView(good, 0, good.length - 1)), isFalse, reason: 'cut off');
      for (final length in [0x7FFFFFFF, 0xFFFFFFFF]) {
        final long = png(before: chunk('gAMA', [0, 0, 0, 1]));
        ByteData.sublistView(long).setUint32(33, length);
        expect(isBoxPicture(long), isFalse, reason: '$length');
      }
      expect(isBoxPicture(png(before: const [0, 0, 0])), isFalse, reason: 'out of step');
    });

    test('a PNG signature and a whole IHDR first', () {
      expect(isBoxPicture(png()), isTrue);
      expect(isBoxPicture(Uint8List(0)), isFalse);
      expect(isBoxPicture(Uint8List.sublistView(png(), 0, 32)), isFalse);
      for (final at in [0, 7, 11, 12, 15]) {
        expect(isBoxPicture(png()..[at] ^= 1), isFalse, reason: 'byte $at');
      }
    });

    test('1 to 1,024 pixels on each side', () {
      expect(isBoxPicture(png(width: 1, height: 1)), isTrue);
      expect(isBoxPicture(png(width: 1024, height: 1024)), isTrue);
      for (final (w, h) in [(0, 5), (5, 0), (1025, 5), (5, 1025), (0xFFFFFFFF, 5)]) {
        expect(
          isBoxPicture(png(width: w, height: h)),
          isFalse,
          reason: '$w x $h',
        );
      }
    });

    test('stored text that is not base64 gives none and never throws', () {
      for (final s in ['', '=', 'a', 'not base64!', '\u0000', '\u{1F600}', '%%%%', 'AAAA']) {
        expect(decodeBoxPicture(RawJson.encode(s)), isNull, reason: s);
      }
      expect(decodeBoxPicture(null), isNull);
    });
  });

  group('written with the content', () {
    test('after data on a new box, under the same rev', () {
      final b = createBox(_codec, Bounds.zero, device: 'PC', at: 5);
      expect([for (final (k, _) in b.noted.entries) k], ['type', 'v', 'rev', 'data', 'picture', 'device', 'at']);
      expect(b.picture, stored('new'));
      expect(only(readPage(writePage(pageOf(b)))).picture, stored('new'));
    });

    test('appended when a later write brings the first one, replaced in place after', () {
      const codec = _Codec(odd: {'none': _none});
      final bare = commitBox(createBox(codec, Bounds.zero), codec, {'t': 'none'});
      expect(bare.noted.containsKey('picture'), isFalse);
      final first = commitBox(bare, codec, {'t': 'a'});
      expect(first.noted.entries.map((e) => e.$1), containsAllInOrder(['data', 'baseRev', 'picture']));
      // Written after data by createBox: it stays there.
      final made = createBox(_codec, Bounds.zero);
      final next = commitBox(commitBox(made, _codec, {'t': 'a'}), _codec, {'t': 'b'});
      expect(next.picture, stored('b'));
      expect([for (final (k, _) in next.noted.entries) k], ['type', 'v', 'rev', 'data', 'picture', 'baseRev']);
    });

    test('a codec that gives none removes it; so does one that throws or gives no picture', () {
      final codec = _Codec(
        odd: {
          'none': _none,
          'throws': () => throw StateError('x'),
          'big': () => png(more: Uint8List(boxPictureMaxBytes)),
          'text': () => Uint8List.fromList(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>')),
          'wide': () => png(width: 1025),
          'animated': () => png(before: chunk('acTL', Uint8List(8))),
        },
      );
      for (final t in codec.odd.keys) {
        final next = commitBox(box('a'), codec, {'t': t});
        expect(next.noted.containsKey('picture'), isFalse, reason: t);
        expect(next.snapshotText, t);
      }
    });

    test('a box type without one stores no key', () {
      final b = createBox(const _NoPicture(), Bounds.zero);
      expect(b.noted.containsKey('picture'), isFalse);
      expect(commitBox(b, const _NoPicture(), 'x').noted.containsKey('picture'), isFalse);
    });

    test('a write past the codec (the MCP server) removes it, never leaves it stale', () {
      final text = writePage(pageOf(noteWith(stored('old'))));
      expect(text, contains(stored('old')));
      final out = spliceBoxContent(
        text,
        'n1',
        data: RawJson.encode({'document': 1}),
        dataVersion: 1,
        snapshotText: 'new',
        newRev: 'r2',
      )!;
      expect(only(readPage(out)).noted.containsKey('picture'), isFalse);
    });
  });

  group('kept by everything that keeps the content', () {
    test('every copy method of the record', () {
      final b = box('a');
      final copies = <String, BoxRecord>{
        'bounds': b.withBounds(const Bounds(9, 9, 200, 90)),
        'fixed height': b.withFixedHeight(true),
        'id': b.withId('other'),
        'unsealed copy': BoxRecord.unsealedCopy(b, newId: 'other'),
        'label': b.withLabel(BoxLabel.digest),
        'layout': b.withLayoutChange(
          BoxLayout(area: LayoutArea.main, order: 'a1').toRaw(),
          newRev: 'r',
        ),
        'landed': b.withLanded(BoxLanded(at: 1)),
        'landed cleared': b.withLanded(BoxLanded(at: 1)).withoutLanded(),
        'conflict': b.withConflict(BoxConflict.deleted(at: 1)),
        'seal': b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'user')),
      };
      for (final MapEntry(:key, :value) in copies.entries) {
        expect(value.picture, stored('a'), reason: key);
      }
    });

    test('without a module, a page read and written, and a move, leave it byte for byte', () {
      // As an older build sees it: a header key it has no meaning for.
      final page = pageOf(box('a'));
      final text = writePage(page);
      final off = CodecRegistry();
      final read = readPage(text);
      expect(off.resolve(only(read)), isA<UnsupportedBox>());
      expect(writePage(read), text);
      final moved = only(read).withBounds(const Bounds(5, 5, 100, 50));
      expect(moved.noted.toRaw().text, only(page).noted.toRaw().text);
    });

    test('a copy made without decoding passes the stored one on, whatever it is', () {
      for (final value in [stored('x'), 'not a picture', 7, null]) {
        final from = noteWith(value);
        final to = rawBoxForCopy(from);
        expect(to.rev, isNot(from.rev));
        expect(to.rawPicture?.text, jsonEncode(value));
      }
    });

    test('a page from a template, decoded or not', () {
      final page = pageOf(box('a'));
      for (final codecs in [_registry(), CodecRegistry()]) {
        final t = withoutCopiedSettings(page, codecs);
        expect(only(t).picture, stored('a'));
      }
      final template = NotedTemplate.forPage(name: 'x', page: page);
      expect(only(template.instantiatePage(order: 0)).picture, stored('a'));
    });
  });

  group('undo', () {
    test('a content step brings the old picture back, redo the new one', () {
      final codecs = _registry();
      final history = PageHistory();
      final after = commitBox(box('old'), _codec, {'t': 'new text'});
      history.record(PageChange.content(after.id, const _Set({'t': 'old'})));
      final undone = history.undo(pageOf(after), codecs).page!;
      expect(only(undone).picture, stored('old'));
      final redone = history.redo(undone, codecs).page!;
      expect(only(redone).picture, stored('new text'));
    });

    test('a replaced box and a deleted one come back with theirs', () {
      final codecs = _registry();
      final before = box('old');
      final after = commitBox(before, _codec, {'t': 'new text'});
      final replaced = PageHistory()..record(PageChange.replaced(before));
      expect(only(replaced.undo(pageOf(after), codecs).page!).picture, stored('old'));
      final removed = PageHistory()..record(PageChange.removed(before, 0));
      expect(only(removed.undo(pageOf(before).removeNode(before.id), codecs).page!).picture, stored('old'));
    });

    test('a settings change that shows in the picture is still only a settings change', () {
      final graft = CodecBoxSettingsGraft(_registry());
      final before = box('a');
      final after = commitBox(before, _codec, {'t': 'a', 'settings': 1});
      expect(after.picture, isNot(before.picture));
      expect(graft.onlySettingsDiffer(before, after), isTrue);
      expect(graft.graft(before, after)!.picture, after.picture);
    });
  });

  group('merge', () {
    PageMerge merge(BoxRecord base, BoxRecord mine, BoxRecord theirs, [_Codec codec = _codec]) =>
        mergePage(pageOf(base), pageOf(mine), pageOf(theirs), _registry(codec), theirsTime: 9);

    test('one side edited: its picture; the other only moved', () {
      final base = box('base');
      final edited = commitBox(base, _codec, {'t': 'edited'});
      final moved = base.withBounds(const Bounds(40, 40, 100, 50));
      for (final m in [merge(base, moved, edited), merge(base, edited, moved)]) {
        expect(only(m.page).picture, stored('edited'));
        expect(only(m.page).bounds.x, 40);
      }
    });

    test('both edited: the kept side has its own, the recorded version its own', () {
      final base = box('base');
      final mine = commitBox(base, _codec, {'t': 'mine'}), theirs = commitBox(base, _codec, {'t': 'theirs'});
      final merged = merge(base, mine, theirs).page;
      expect(only(merged).picture, stored('mine'));
      final other = readNode(only(merged).conflicts.single.node!, fallbackId: 'x') as BoxRecord;
      expect(other.picture, stored('theirs'));

      expect(only(keepMine(merged, mine.id)).picture, stored('mine'));
      expect(only(keepOther(merged, mine.id)).picture, stored('theirs'));
      final both = placeBoth(merged, mine.id).nodes.cast<BoxRecord>();
      expect([for (final b in both) b.picture], [stored('mine'), stored('theirs')]);
    });

    test('merged by its type: the picture of the merged content', () {
      const codec = _Codec(merges: true);
      final base = box('base');
      final m = merge(base, commitBox(base, codec, {'t': 'mine'}), commitBox(base, codec, {'t': 'theirs'}), codec);
      expect(only(m.page).picture, stored('mine+theirs'));
    });

    test('a conflict copy: the version it takes keeps its own', () {
      final base = box('base');
      final edited = commitBox(base, _codec, {'t': 'edited'});
      PageMerge take(BoxRecord original, BoxRecord copy) =>
          mergeConflictCopy(pageOf(original), pageOf(copy), _registry(), copyTime: 9, topOfChain: true);
      expect(only(take(base, edited).page).picture, stored('edited'));
      expect(only(take(edited, base).page).picture, stored('edited'));
      final other = commitBox(base, _codec, {'t': 'other'});
      final both = only(take(edited, other).page);
      expect(both.picture, stored('edited'));
      expect((readNode(both.conflicts.single.node!, fallbackId: 'x') as BoxRecord).picture, stored('other'));
    });
  });
}

Uint8List? _none() => null;

/// A swap of the whole data.
class _Set implements BoxEdit {
  const _Set(this.data);

  final Map<String, Object?> data;

  @override
  (Object?, BoxEdit) apply(Object? now) => (data, _Set(now! as Map<String, Object?>));
}

/// A type that doesn't know the member.
class _NoPicture extends BoxCodec<String> {
  const _NoPicture();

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
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}
