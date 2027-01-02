// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/exit_requests.dart';

void main() {
  test('a second request while one is answered is cancelled and runs nothing', () async {
    final exits = ExitRequests();
    final saved = Completer<AppExitResponse>();
    var saves = 0;
    Future<AppExitResponse> save() {
      saves++;
      return saved.future;
    }

    final first = exits.answer(save);
    final second = exits.answer(save);
    expect(saves, 1);
    expect(await second, AppExitResponse.cancel);
    saved.complete(AppExitResponse.exit);
    expect(await first, AppExitResponse.exit);
  });

  test('a request after a cancelled or failed one is answered', () async {
    final exits = ExitRequests();
    expect(await exits.answer(() async => AppExitResponse.cancel), AppExitResponse.cancel);
    await expectLater(exits.answer(() async => throw StateError('no')), throwsStateError);
    expect(await exits.answer(() async => AppExitResponse.exit), AppExitResponse.exit);
  });
}
