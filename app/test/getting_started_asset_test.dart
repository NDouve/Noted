// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The shipped sample binder is what its generator makes.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/getting_started.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/zip_reader.dart';
import 'package:noted_core/noted_core.dart';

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

  // A new copy gives the box ids a start of their own by replacing this one.
  test('the start of a box id stands for nothing else in the sample', () {
    const start = 'b00000000000';
    final zip = ZipReader(File(gettingStartedAsset).readAsBytesSync(), ImportLimits.desktop);
    final boxes = <String>{
      for (final name in zip.names)
        if (name.endsWith(PageStore.extension))
          for (final node in readPage(utf8.decode(zip.read(name)!)).nodes) node.id,
    };
    expect(boxes, everyElement(startsWith(start)));
    for (final name in zip.names) {
      expect(name, isNot(contains(start)));
      final text = latin1.decode(zip.read(name)!);
      for (final m in start.allMatches(text)) {
        final word = RegExp(r'[0-9a-f]*').matchAsPrefix(text, m.start)![0];
        expect(boxes, contains(word), reason: name);
        expect(m.start == 0 ? '' : text[m.start - 1], isNot(matches(RegExp(r'[0-9a-f]'))), reason: name);
      }
    }
  });
}
