// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The entries of a folder or a page id may be those of two binders. Which binder one
// is of is asked in kept_for.dart only, and what reads entries by folder or page id
// asks it, or is listed here with the reason why it need not.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// What asks [KeptFor].
final _asks = RegExp(r'_ofAnother\(|_ofOtherPage\(|_otherBinderOf\(|_entriesIn\(|_keptBinders\.(isNotOf|isSame|isAnothers)\(');
final _reads = RegExp(r'\.(entriesFor|entriesOfPage)\(');
final _compares = RegExp(r'_keptBinders\.idOf\(|\b(e|x|o|entry)\.binder\s*[!=]=|[!=]=\s*(e|x|o|entry)\.binder\b');

// The members that read entries without asking, each with why.
const _anyBinder = {
  '_keepAsSession': 'lets go only of what this session wrote and what landed, each told by its own key',
  '_replayPageInner': 'goes through each, and _replayEntry asks for each',
};

// The members that compare a binder's id themselves, each with why.
const _ownCompare = {
  '_otherBinderOf': 'gives the title of the one that isAnothers told',
  '_rulesOf': 'looks up where that binder is listed, for its rules; says nothing of whose the entry is',
  '_keptForId': 'the changes that follow a binder to its folder: also those that name none',
  '_rekeyBegin': 'writes the owner into the copy',
  '_homeOfKept': 'a guard\'s HeldPage, whose binder is the one idOf gives',
  '_copyVersions': 'writes the owner into the copy',
  '_notInSidebar': 'the title only',
  '_waitsItsTurn': 'asks isNotOf for the owner of another entry',
  '_dropCarried': 'asks for the same one, not only for no other',
};

/// The members of a source [text] by name, each with its lines: a line with the
/// indent of a member begins one.
Iterable<(String, String)> _members(String text) sync* {
  var name = '', lines = <String>[];
  final begins = RegExp(r'^  (?! |//|///|@|\}|\)|\])');
  for (final line in text.replaceAll('\r\n', '\n').split('\n')) {
    if (begins.hasMatch(line)) {
      if (lines.isNotEmpty) yield (name, lines.join('\n'));
      name = RegExp(r'(\w+)(?:<[^(]*>)?\(').firstMatch(line.replaceFirst(RegExp(r'^  \(\{.*?\}\)\??'), ''))?.group(1) ?? line.trim();
      lines = [];
    }
    if (!line.trimLeft().startsWith('//')) lines.add(line);
  }
  if (lines.isNotEmpty) yield (name, lines.join('\n'));
}

({Set<String> reads, Set<String> compares}) _found(String text) {
  final reads = <String>{}, compares = <String>{};
  for (final (name, body) in _members(text)) {
    if (_reads.hasMatch(body) && !_asks.hasMatch(body)) reads.add(name);
    if (_compares.hasMatch(body)) compares.add(name);
  }
  return (reads: reads, compares: compares);
}

void main() {
  test('what reads the kept entries of a folder or a page id asks which binder they are of', () {
    final reads = <String>{}, compares = <String>{};
    final sources = Directory('lib/src').listSync().whereType<File>().where((f) => RegExp(r'[\\/]notebook(_\w+)?\.dart$').hasMatch(f.path));
    expect(sources.length, greaterThan(5));
    for (final f in sources) {
      final found = _found(f.readAsStringSync());
      reads.addAll(found.reads);
      compares.addAll(found.compares);
    }
    expect(reads, _anyBinder.keys.toSet(), reason: 'ask _entriesIn, _ofAnother or _ofOtherPage, or list it with why not');
    expect(compares, _ownCompare.keys.toSet(), reason: 'ask KeptFor (isNotOf, isSame, isAnothers), or list it with why not');
  });

  test('the check sees a read that asks nothing, and a comparison of its own', () {
    const text = '''
class A {
  int _bad(R rec) {
    return rec.entriesFor(folder, id).length;
  }
  int _good(R rec) => rec.entriesFor(folder, id).where((e) => !_ofAnother(e)).length;
  // rec.entriesFor(folder, id) in a comment
  bool _own(E e) => e.binder == now;
}
''';
    expect(_found(text), isA<({Set<String> reads, Set<String> compares})>().having((f) => f.reads, 'reads', {'_bad'}).having((f) => f.compares, 'compares', {'_own'}));
  });
}
