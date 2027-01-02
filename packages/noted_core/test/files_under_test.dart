// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/files_under.dart';

// The listing the tests poll while the app empties a folder (CI 51873401119,
// seed 33: a set-aside went between the check for it and its listing).

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_files_under');
    File('${root.path}/a/b/one.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('1');
    File('${root.path}/c/two.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('2');
  });
  tearDown(() => root.deleteSync(recursive: true));

  List<String> names(List<File> files) => [for (final f in files) f.uri.pathSegments.last]..sort();

  test('every file below the folder is found', () {
    expect(names(filesUnder(root)), ['one.txt', 'two.txt']);
  });

  test('a folder deleted between its parent\'s listing and its own holds nothing, the others are still listed', () {
    final gone = Directory('${root.path}/a');
    final files = filesUnder(
      root,
      beforeListing: (d) {
        if (d.path.endsWith('a') && gone.existsSync()) gone.deleteSync(recursive: true);
      },
    );
    expect(gone.existsSync(), isFalse);
    expect(names(files), ['two.txt']);
  });

  test('a folder that is not there holds nothing', () {
    expect(filesUnder(Directory('${root.path}/none')), isEmpty);
  });

  test('a path that is no folder is an error', () {
    expect(() => filesUnder(Directory('${root.path}/c/two.txt')), throwsA(isA<FileSystemException>()));
  });
}
