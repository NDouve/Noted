// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Whether the files above a page, as they are now, allow a box type.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless, stubNameOf;

const _type = 'noted.ai';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('noted_above'));
  tearDown(() {
    debugDatalessPaths = null;
    dir.deleteSync(recursive: true);
  });

  String pathOf(String name) => '${dir.path}/$name.canvas';
  PageMeta meta(String id, {String? parent}) => PageMeta.create(id: id, title: id, order: 0, parentId: parent);
  void put(PageMeta m, {String? name}) => File(pathOf(name ?? m.id)).writeAsStringSync(writePage(NotedPage.create(m)));
  void putBinder({bool off = false}) {
    final b = Binder.create(id: 'b', title: 'B', color: binderPalette.first);
    File('${dir.path}/$binderFileName').writeAsStringSync((off ? b.withBoxType(_type, false) : b).write());
  }

  final page = PageMeta.create(id: 'page', title: 'page', order: 0, parentId: 'mid');
  bool allowed({PageMeta? of, Iterable<String> Function(String id)? filesOf, bool inBinder = true}) => typeAllowedAboveSync(
    of ?? page,
    _type,
    filesOf: filesOf ?? (id) => [pathOf(id)],
    binderFile: inBinder ? '${dir.path}/$binderFileName' : null,
  );

  setUp(() {
    put(meta('mid', parent: 'top'));
    put(meta('top'));
    putBinder();
  });

  test('every page above and the binder allow it', () {
    expect(allowed(), isTrue);
    expect(allowed(inBinder: false), isTrue);
    expect(allowed(of: meta('alone'), filesOf: (_) => const []), isTrue);
  });

  test('another type turned off above doesn\'t count', () {
    put(meta('top').withBoxType('noted.flow', false));
    expect(allowed(), isTrue);
  });

  final noes = <String, void Function()>{
    'the parent turns it off': () => put(meta('mid', parent: 'top').withBoxType(_type, false)),
    'a page above the parent turns it off': () => put(meta('top').withBoxType(_type, false)),
    'the binder turns it off': () => putBinder(off: true),
    'a page above is missing': () => File(pathOf('top')).deleteSync(),
    'a page above can\'t be read': () => File(pathOf('top')).writeAsStringSync('{"format'),
    'a page above holds another id': () => put(meta('other'), name: 'top'),
    'the pages above loop': () => put(meta('top', parent: 'mid')),
    'the page is above itself': () => put(meta('top', parent: 'page')),
    'a page above is not downloaded': () => debugMarkDataless(pathOf('top')),
    'only the stub of a page above is there': () => File(pathOf('top')).renameSync('${dir.path}/${stubNameOf('top.canvas')}'),
    'the binder file is not downloaded': () => debugMarkDataless('${dir.path}/$binderFileName'),
    'only the stub of the binder file is there': () => File('${dir.path}/$binderFileName').renameSync('${dir.path}/${stubNameOf(binderFileName)}'),
    'the binder file is missing': () => File('${dir.path}/$binderFileName').deleteSync(),
    'the binder file can\'t be read': () => File('${dir.path}/$binderFileName').writeAsStringSync('{'),
  };
  for (final MapEntry(key: name, value: change) in noes.entries) {
    test('$name: no', () {
      if (name == 'the page is above itself') put(page);
      change();
      expect(allowed(), isFalse);
    });
  }

  test('a page above not known, or known in two files: no', () {
    expect(allowed(filesOf: (id) => id == 'top' ? const [] : [pathOf(id)]), isFalse);
    put(meta('top'), name: 'copy');
    expect(allowed(filesOf: (id) => id == 'top' ? [pathOf('top'), pathOf('copy')] : [pathOf(id)]), isFalse);
    expect(allowed(filesOf: (id) => [pathOf(id), pathOf(id)]), isTrue, reason: 'one file named twice');
  });
}
