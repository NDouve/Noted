// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/store.dart';

import 'container_client.dart';
import 'support/bench.dart';
import 'support/fake_microsoft.dart';

void main() {
  // So that a mistake in the client isn't first seen in the container.
  test('the container\'s client does its steps against a server without a container', () async {
    final microsoft = await FakeMicrosoft.start();
    final bench = await Bench.start(onDrive: (files, store) => driveOn(microsoft, files: files, choices: StoredOneDrive(store)));
    try {
      final token = await setUpAndRead(bench, microsoft);
      await expectLater(readOffline(bench, token), throwsA(isA<Unexpected>()));
      microsoft.graph.fail('/v1.0/', lose: true, times: 1000);
      await bench.restart();
      await readOffline(bench, token);
    } finally {
      await bench.dispose();
      await microsoft.close();
    }
  });
}
