// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page under one that is missing, unreadable or only previewed is Guarded,
// and stays so until a readable file is there (0109).

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/parent_world.dart';

void main() {
  late ParentWorld w;

  setUp(() async {
    w = ParentWorld();
    await w.start();
  });
  tearDown(() => w.stopAll());

  // Codex R-15: without it nothing tells a later loss of the file, and the pages
  // under it would stay Guarded for good.
  group('a page whose file went while it was open is registered again', () {
    setUp(() async {
      await w.nb.open(w.parent);
      await w.spoil(Bad.gone);
      await w.check();
      expect(w.nb.registeredPathForTest(w.parent), isNull);
    });

    for (final back in [AiAccess.open, AiAccess.guarded]) {
      test('when a check reads the file that is back (${back.name})', () async {
        await w.put(back);
        await w.check();
        expect(w.nb.registeredPathForTest(w.parent), isNotNull);
      });

      test('when it is opened again before a check (${back.name})', () async {
        await w.nb.open(w.grandchild);
        await w.put(back);
        await w.nb.open(w.parent);
        expect(w.nb.registeredPathForTest(w.parent), isNotNull);
      });
    }
  });
}
