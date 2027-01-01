// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';

import 'support/trouble_log.dart';
import 'support/trouble_world.dart';

// The failure text of the reload suites names a keep that recovery refused.

void main() {
  late TroubleWorld w;
  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });
  tearDown(() => w.dispose());

  test('a refused keep gives its reason, also after the save has landed', () async {
    // No settings file, so no recovery folder: every keep is refused.
    final nb = Notebook(
      w.storeFor(w.pages),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      folderCheckInterval: Duration.zero,
      storeFactory: w.storeFor,
      backoffFirst: const Duration(hours: 1),
      backoffMax: const Duration(hours: 1),
    );
    w.opened.add(nb);
    final log = TroubleLog()..watch(nb);
    final id = await w.editedPage(nb);
    w.storeFor(w.pages).failWith = accessDenied();
    await nb.flush();
    const why = 'Noted has no recovery folder';
    expect(log.describe(), contains('now: recoveryFailing, page $id, $why'));

    w.storeFor(w.pages).failWith = null;
    await nb.retrySave();
    expect(log.describe(), contains('now: saved'));
    expect(log.describe(), contains('ms: recoveryFailing, page $id, $why'));
  });

  test('without a notebook it says so', () {
    expect(TroubleLog().describe(), contains('now: no notebook'));
  });
}
