// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two devices have the same page open and each adds a field to the same box (or
// to the page's header). Their merges give it the same fields in another order:
// that is not a change, or the two save the page for ever with nobody typing.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  final codecs = buildModules().codecs;
  final note = codecs.codecFor('noted.note')!;

  final box = commitBox(createBox(note, const Bounds(0, 0, 200, 40)), note, note.create()).withId('b');
  final other = commitBox(createBox(note, const Bounds(0, 90, 200, 40)), note, note.create()).withId('c');
  NotedPage read(NotedPage p) => readPage(writePage(p));
  final base = read(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box).insertNode(other));

  BoxRecord unknown(BoxRecord b, String key, String value) {
    final fields = b.fields.set('noted', b.noted.set(key, RawJson.parse(value)).toRaw());
    return BoxRecord.tryRead(fields, fields.toRaw())!;
  }

  final label = box.withLabel(BoxLabel.source);
  final landed = box.withLanded(BoxLanded.tryRead(RawJson.parse('{"at":9}'))!);
  final header = base.meta.fields;

  // How often the devices save when each takes the file in turn; the file then.
  (int, String) exchange(NotedPage here, NotedPage there) {
    // [there] is in the file; the device here has its own change unsaved.
    var file = read(there);
    final bases = [base, file];
    final pages = [here, file];
    var saves = 0;
    for (var turn = 0; turn < 40; turn++) {
      final d = turn % 2;
      if (writePage(bases[d]) != writePage(file)) {
        pages[d] = mergePage(bases[d], pages[d], file, codecs, theirsTime: 9).page;
        bases[d] = file;
      }
      if (writePage(pages[d]) == writePage(file)) continue;
      saves++;
      file = bases[d] = pages[d] = read(pages[d]);
    }
    return (saves, writePage(file));
  }

  for (final (name, here, there, both) in [
    ('a label and a landed mark', base.replaceNode(landed), base.replaceNode(label), ['"label"', '"landed"']),
    ('a landed mark and a label', base.replaceNode(label), base.replaceNode(landed), ['"label"', '"landed"']),
    (
      'a height and a label',
      base.replaceNode(box.withFixedHeight(true)),
      base.replaceNode(label),
      ['"label"', '"fixedHeight"'],
    ),
    (
      'two fields of the page',
      base.withMeta(PageMeta.tryRead(header.set('one', RawJson.parse('1')))!),
      base.withMeta(PageMeta.tryRead(header.set('two', RawJson.parse('2')))!),
      ['"one"', '"two"'],
    ),
  ]) {
    test('two devices come to rest: $name', () {
      final (saves, file) = exchange(here, there);
      expect(saves, lessThanOrEqualTo(2));
      for (final field in both) {
        expect(file, contains(field));
      }
    });
  }

  test('files that already differ in order alone: the file is taken, nothing is saved', () {
    final one = read(base.replaceNode(unknown(label, 'x-new', '{"a": 1}')));
    final two = read(base.replaceNode(unknown(box, 'x-new', '{"a": 1}').withLabel(BoxLabel.source)));
    expect(writePage(one), isNot(writePage(two)), reason: 'control');
    expect(writePage(mergePage(one, one, two, codecs, theirsTime: 9).page), writePage(two));
    expect(writePage(mergePage(base, one, two, codecs, theirsTime: 9).page), writePage(two));
  });

  test('a box nobody touched is written as it is in the file, whatever its order (guard)', () {
    final odd = read(base.replaceNode(unknown(other, 'x-new', '{"a": 1}').withLabel(BoxLabel.source)));
    final merged = mergePage(odd, odd.replaceNode(landed), odd.replaceNode(label), codecs, theirsTime: 9).page;
    expect(merged.node('c')!.toRaw(), odd.node('c')!.toRaw());
  });

  test('another value is a change, not another order (guard)', () {
    final one = read(base.replaceNode(unknown(label, 'x-new', '1')));
    final two = read(base.replaceNode(unknown(box, 'x-new', '2').withLabel(BoxLabel.source)));
    final merged = mergePage(one, one.replaceNode(unknown(label, 'x-new', '3')), two, codecs, theirsTime: 9).page;
    expect(writePage(merged), contains('"x-new":3'));
  });
}
