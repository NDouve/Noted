// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The same text kept in recovery twice, the second time replayed over an older
// file that was put back (0315): the text beside it stays on the page.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/versions_world.dart';

void main() {
  for (final sameRev in [true, false]) {
    for (final back in ['OLD', 'NEW', 'LATER']) {
      test('${sameRev ? 'the same revision' : 'another revision'}, over $back', () async {
        final d = VersionsDevice(versionsFolder(), copyRetire: const Duration(milliseconds: 50));
        await d.start();
        await d.newPage();
        final files = {
          for (final t in ['OLD', 'NEW', 'LATER']) t: await d.save(t),
        };
        await d.leave();
        await d.quit();
        // Made from NEW, and never saved.
        final kept = typedInto(files['NEW']!, d.box, 'KEPT');
        Future<void> keep(String page) => RecoveryStore(
          d.recovery,
        ).write(folder: d.pages.path, page: readPage(page), baseText: files['NEW']!, time: DateTime.now());
        await keep(kept);
        await d.start();
        await d.pass(const Duration(minutes: 2));
        expect(d.texts(), ['KEPT', 'LATER'], reason: 'control');
        await d.quit();
        await keep(sameRev ? kept : typedInto(files['NEW']!, d.box, 'KEPT'));
        await d.arrives(files[back]!, seen: false);
        await d.start();
        await d.leave();
        for (var i = 0; i < 2; i++) {
          await d.pass(const Duration(minutes: 2));
          await d.check();
        }
        expect(d.texts(), containsAll(['KEPT', 'LATER']));
      });
    }
  }
}
