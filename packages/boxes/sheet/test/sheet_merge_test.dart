// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A Sheet's saved text in the three-way page merge: it can't be built again
// from the data alone (a formula of the clock shows its moment), and it isn't.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  test('a three-way merge keeps a side\'s saved text', () {
    const codec = SheetCodec();
    final base = createBox(codec, const Bounds(0, 0, 400, 300));
    BoxRecord wrote(String text, String rev) =>
        base.withContent(data: base.data!, dataVersion: 1, snapshotText: text, newRev: rev);
    NotedPage page(BoxRecord box) =>
        NotedPage.fromParts(RawObject.parse('{}'), PageMeta.create(id: 'p', title: 'T', order: 0), [box]);

    final merged = mergePage(
      page(base),
      page(wrote('shown on A', 'rA')),
      page(wrote('shown on B', 'rB')),
      CodecRegistry()..register(codec),
      theirsTime: 9,
    );
    expect((merged.page.node(base.id)! as BoxRecord).snapshotText, anyOf('shown on A', 'shown on B'));
  });
}
