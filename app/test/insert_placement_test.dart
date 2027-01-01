// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The real Insert commands, one after another without moving anything: no box
// lands on another.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/shell_world.dart';

void main() {
  testWidgets('boxes inserted from the toolbar lie clear of each other', (t) async {
    final w = await ShellWorld.open(t);
    final seen = <String>{};
    final overlaps = <String>[];
    const ids = [
      'noted.code.insert',
      'noted.flow.insert',
      'noted.sheet.insert',
      'noted.plan.insert',
      'noted.map.insert',
      'noted.textfile.new',
      'noted.code.insert',
      'noted.ai.insert',
    ];
    for (final id in ids) {
      await t.runAsync(() => w.canvas(t).commands.invoke(id));
      await w.settle(t);
      // Checked after each one: a sheet left empty is discarded later on.
      final boxes = [
        for (final n in w.nb.current!.page.nodes)
          (n.id, Rect.fromLTWH(n.bounds!.x, n.bounds!.y, n.bounds!.width, n.bounds!.height)),
      ];
      final (newest, at) = boxes.last;
      seen.add(newest);
      for (final (other, there) in boxes) {
        if (other != newest && at.overlaps(there)) overlaps.add('$id: $at over $there');
      }
    }
    await w.close(t);
    expect(seen, hasLength(ids.length));
    expect(overlaps, isEmpty);
  });
}
