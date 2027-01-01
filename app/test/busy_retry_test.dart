// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';

// The reads that run beside the app's writes try again for those writes only.
void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('noted_busy_retry'));
  tearDown(() => deleteTestFolder(root));

  const inUse = PathAccessException('f', OSError('in use', 32));
  const denied = PathAccessException('f', OSError('denied', 5));
  const missing = PathNotFoundException('f', OSError('missing', 2));

  // A read that throws [first] once, and gives its number of tries after that.
  (int Function(), int Function()) failing(Object first) {
    var tries = 0;
    return (() => ++tries == 1 ? throw first : tries, () => tries);
  }

  test('a file in use is read again', () {
    expect(readInUse(failing(inUse).$1), 2);
    expect(readNow(failing(inUse).$1), 2);
  }, skip: Platform.isWindows ? false : 'sharing violations are of Windows');

  test(
    'a refusal of another kind, or what the text is, is not tried again',
    () {
      for (final e in [denied, const FormatException('not JSON')]) {
        for (final read in [readInUse<int>, readNow<int>]) {
          final (run, tries) = failing(e);
          expect(() => read(run), throwsA(same(e)));
          expect(tries(), 1);
        }
      }
    },
  );

  test('a missing file is null for a poll, and an error for a file that is never missing', () {
    expect(readNow(failing(missing).$1), isNull);
    expect(() => readInUse(failing(missing).$1), throwsA(same(missing)));
  });

  test('a read of the binder list waits for a rename over it that is under way', () async {
    final file = File('${root.path}${Platform.pathSeparator}binders.json')..writeAsStringSync('0');
    final tmp = File('${file.path}.tmp');
    for (var i = 1; i <= 1000; i++) {
      tmp.writeAsStringSync('$i');
      final renamed = tmp.rename(file.path);
      expect(savedText(file), '$i');
      await renamed;
    }
  });

  test('a file set aside while it is replaced is waited for, and its text is given as it is', () async {
    final file = File('${root.path}${Platform.pathSeparator}page.canvas');
    final text = textWhenThere(file);
    await pumpEventQueue();
    file.writeAsStringSync('the new text');
    expect(await text, 'the new text');
  });
}
