// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';

import 'container_client.dart';
import 'support/bench.dart';
import 'support/fake_microsoft.dart';

void main() {
  // So that a mistake in the client isn't first seen in the container.
  test('the container\'s client does its steps against a server without a container', () async {
    final microsoft = await FakeMicrosoft.start();
    final bench = await Bench.start(onDrive: (files, store) => driveOn(microsoft, files: files, store: store, isFilingOn: true));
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

  // Its last line is all that is known of a failure in the container.
  group('a step that fails names its cause and no secret:', () {
    Future<String> failure(void Function(FakeMicrosoft microsoft, Bench bench) breakIt) async {
      final microsoft = await FakeMicrosoft.start();
      final bench = await Bench.start(onDrive: (files, store) => driveOn(microsoft, files: files, store: store, isFilingOn: true));
      breakIt(microsoft, bench);
      try {
        await setUpAndRead(bench, microsoft);
        fail('It went well.');
      } on Unexpected catch (e) {
        for (final secret in [bench.ownerKey, 'ABCD-1234', 'device-secret']) {
          expect(e.what, isNot(contains(secret)));
        }
        return e.what;
      } finally {
        await bench.dispose();
        await microsoft.close();
      }
    }

    test('Microsoft is out of reach', () async {
      final what = await failure((m, _) => m.graph.before = (r) async {
        (await r.response.detachSocket(writeHeaders: false)).destroy();
        return true;
      });
      expect(what, contains('setup shows the code for Microsoft'));
      expect(what, contains('The setup page: Could not reach Microsoft.'));
    });

    test('Microsoft\'s answer is another one', () async {
      final what = await failure((m, _) => m.verificationUri = 'https://example.com/ABCD-1234');
      expect(what, contains('The setup page: Microsoft sent an answer Noted could not read.'));
      expect(what, contains('Asked: 127.0.0.1'));
    });

    test('a secret in the text is left out', () async {
      // A key that is what the refused sign-in is answered.
      final what = await failure((_, bench) => bench.ownerKey = '403');
      expect(what, contains('(left out)'));
    });
  });
}
