// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The pages above a page that is not the listed one, read in its own folder.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/page_files.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  final ids = RegExp(r'^[0-9a-f]{16}$');
  String id(String c) => c * 16;
  PageMeta meta(String c, [String? parent]) => PageMeta.create(id: id(c), title: c, order: 0).withParent(parent == null ? null : id(parent));

  // The chain of [m] in a folder with the pages [held], those that were read, and whether the type is on.
  Future<String> chain(PageMeta m, Map<String, PageMeta?> held, {PageMeta? listed}) async {
    final asked = <String>[];
    PageMeta? inTree(String x) => x == listed?.id ? listed : null;
    final above = await readAbove([m], ids: ids, listed: inTree, above: const {}, read: (x) async {
      asked.add(x);
      return held.containsKey(x) ? (meta: held[x]) : null;
    });
    final out = chainBeside(m, ids: ids, listed: inTree, above: above, types: const {'test.a'});
    return "${[for (final h in out) h.id[0]].join()} ${asked.map((x) => x[0]).join()} ${allowedOnAll('test.a', [out], null)}";
  }

  test('a loop above ends at its first repeat, and nothing in it is off', () async {
    expect(await chain(meta('a', 'b'), {id('b'): meta('b', 'c'), id('c'): meta('c', 'a')}), 'abc bc true');
    expect(await chain(meta('a', 'a'), {}), 'a  true');
  });

  test('a page above that surely isn\'t there ends the chain; one that can\'t be read has the types off', () async {
    expect(await chain(meta('a', 'b'), {id('b'): null}), 'a b true');
    expect(await chain(meta('a', 'b'), {id('b'): meta('b', 'c')}), 'abc bc false');
  });

  test('a listed page above is not read, but those above it are', () async {
    expect(await chain(meta('a', 'b'), {id('c'): meta('c')}, listed: meta('b', 'c')), 'abc c true');
  });
}
