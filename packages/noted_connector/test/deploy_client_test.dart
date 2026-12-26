// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';

import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/store.dart';

import '../tool/store.dart' show forget;
import 'container_client.dart' show Unexpected;
import 'deploy_client.dart';
import 'support/bench.dart';
import 'support/fake_microsoft.dart';

void main() {
  // So that a mistake in the steps isn't first seen in the containers.
  test('the steps of the test with real containers go well without one', () async {
    final microsoft = await FakeMicrosoft.start();
    final bench = await Bench.start(
      onDrive: (files, store) => driveOn(microsoft, files: files, store: store, isFilingOn: true),
    );
    addTearDown(microsoft.close);
    addTearDown(bench.dispose);
    final world = World(microsoft, (_) => bench);

    microsoft.clientId = 'another';
    await world.step('wrong-app');
    microsoft.clientId = null;
    final first = await world.step('connect');
    await world.step('read', secret: first);
    await expectLater(world.step('refused', secret: first), throwsA(isA<Unexpected>()));
    await expectLater(world.step('read', secret: 'none'), throwsA(anything));
    await world.step('another-ai');
    await world.step('file', secret: '${bench.ownerKey}\n$first');

    await bench.stop();
    forget(bench.dataPath);
    final folder = DataFolder.open(bench.dataPath);
    bench.ownerKey = ConnectorStore.open(StoreFiles(folder)).replaceOwner();
    folder.close();
    await bench.restart();
    await world.step('refused', secret: first);
    final again = await world.step('connect-again');
    await world.step('read', secret: again);
  });
}
