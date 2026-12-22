// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The three answers of publicationStamp (a stamp, noStampsHere, or null for
// doubt).

import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/dataless.dart'
    show debugDatalessAbi, debugDatalessPaths, debugMarkDataless;
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
import 'package:noted_core/src/storage/exclusive_publish.dart'
    show debugFileIdError, fileIdUnsupported, publicationStamp;

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_stamp');
    file = File('${dir.path}${Platform.pathSeparator}a.canvas')
      ..writeAsStringSync('page');
  });
  tearDown(() {
    debugFileIdError = null;
    debugDatalessAbi = null;
    debugDatalessPaths = null;
    dir.deleteSync(recursive: true);
  });

  /// A link to [file], or null where this account may not make one.
  String? link() {
    final path = '${file.path}.link';
    try {
      Link(path).createSync(file.path);
      return path;
    } on FileSystemException {
      return null;
    }
  }

  test('a file on a volume with file ids: a stamp, the same again, another for an equal copy', () {
    // A whole second, so both files get exactly the same time.
    final time = DateTime.utc(2026, 1, 2, 3, 4, 5);
    file.setLastModifiedSync(time);
    final stamp = publicationStamp(file.path);
    expect(stamp, isNotNull);
    expect(stamp, isNot(noStampsHere));
    expect(publicationStamp(file.path), stamp);
    File('${file.path}.swap')
      ..writeAsStringSync('page')
      ..setLastModifiedSync(time)
      ..renameSync(file.path);
    expect(publicationStamp(file.path), isNot(stamp));
  });

  test(
    'only the errors that say "no file ids" are an answer; any other is doubt',
    () {
      for (final error in [1, 50, 87, 124]) {
        expect(fileIdUnsupported(error), isTrue, reason: '$error');
        debugFileIdError = error;
        expect(publicationStamp(file.path), noStampsHere, reason: '$error');
      }
      // No error recorded, not found, access denied, bad handle, not ready,
      // sharing and lock violations, lost networks.
      for (final error in [0, 2, 3, 5, 6, 21, 32, 33, 59, 64, 1117, 1231]) {
        expect(fileIdUnsupported(error), isFalse, reason: '$error');
        debugFileIdError = error;
        expect(publicationStamp(file.path), isNull, reason: '$error');
      }
    },
  );

  for (final (name, arm) in <(String, void Function())>[
    ('no file ids', () => debugFileIdError = 87),
    ('an ABI with no stamps', () => debugDatalessAbi = Abi.linuxArm),
  ]) {
    test(
      '$name: a plain file has no stamps; missing, a folder, a stub or a link is doubt',
      () {
        arm();
        expect(publicationStamp(file.path), noStampsHere);
        expect(publicationStamp('${file.path}.gone'), isNull);
        expect(publicationStamp(dir.path), isNull);
        final l = link();
        if (l != null) expect(publicationStamp(l), isNull);
        File('${dir.path}/.b.canvas.icloud').writeAsStringSync('');
        expect(publicationStamp('${dir.path}/b.canvas'), isNull);
      },
    );
  }

  test('an ABI with no stamps: a file that is not downloaded is doubt', () {
    debugDatalessAbi = Abi.linuxArm;
    debugMarkDataless(file.path);
    expect(publicationStamp(file.path), isNull);
  });
}
