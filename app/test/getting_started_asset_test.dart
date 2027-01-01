// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The shipped sample binder is what its generator makes.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/getting_started.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/zip_reader.dart';

import 'support/getting_started_sample.dart';

void main() {
  test('the shipped sample is what its generator makes', () {
    final asset = File(gettingStartedAsset);
    final files = gettingStartedSample();
    if (Platform.environment['NOTED_WRITE_SAMPLE'] == '1') {
      asset.parent.createSync(recursive: true);
      asset.writeAsBytesSync(gettingStartedZip(files));
    }
    expect(asset.existsSync(), isTrue, reason: 'run with NOTED_WRITE_SAMPLE=1 to write it');
    final zip = ZipReader(asset.readAsBytesSync(), ImportLimits.desktop);
    expect(zip.names.toSet(), files.keys.toSet());
    for (final e in files.entries) {
      expect(zip.read(e.key), e.value, reason: e.key);
    }
  });
}
