// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The names of kept entries: one for the same edits of one binder, another for
// those of another binder (EntryNames).

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/entry_names.dart';

void main() {
  test('the files of one binder with the same edits share the name, those of another and of none have their own', () {
    final names = EntryNames();
    expect(names.of('h', 'a', 'one'), 'h');
    expect(names.of('h', 'b', 'one'), 'h');
    final two = names.of('h', 'c', 'two'), none = names.of('h', 'd', null);
    expect({'h', two, none}, hasLength(3));
    expect(names.of('h', 'e', 'two'), two);
    expect(names.of('h', 'a', 'one'), 'h', reason: 'the order of reading changes nothing');
    expect(names.of('other', 'c', 'two'), 'other');
  });

  test('a file that names another binder than before is another entry', () {
    final names = EntryNames();
    names.of('h', 'a', 'one');
    expect(names.of('h', 'a', 'two'), isNot('h'));
    expect(names.of('h', 'b', 'one'), 'h');
  });

  test('an entry given to a binder stays the same one, and later ones of none are others', () {
    final names = EntryNames();
    names.of('h', 'a', null);
    names.given('h', 'a', 'one');
    expect(names.of('h', 'a', null), 'h', reason: 'the mark is not written yet');
    expect(names.of('h', 'a', 'one'), 'h');
    expect(names.of('h', 'b', 'one'), 'h');
    expect(names.of('h', 'c', null), isNot('h'));
  });

  test('an entry given to a binder that has one with the same edits keeps its own name', () {
    final names = EntryNames();
    names.of('h', 'a', 'one');
    final b = names.of('h', 'b', null);
    names.given('h', 'b', 'one');
    expect(names.of('h', 'b', 'one'), b);
    expect(names.of('h', 'a', 'one'), 'h');
  });
}
