// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A copy waiting for its original is retried when that file is seen again. The
// copy's path comes from a folder listing and the original's from a watcher or
// a caller, so on Windows their separators can differ.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';

void main() {
  const copy = 'p1-conflict-0a1b2c3d.canvas';

  test('a copy is matched to its original however the two paths are spelled', () {
    for (final folder in [r'C:\Notes\pages\', r'C:\Notes/pages\', 'C:/Notes/pages/', '/home/x/pages/']) {
      for (final other in [r'C:\Notes\pages\', 'C:/Notes/pages/']) {
        expect(namesConflictCopyOf('$folder$copy', '${other}p1.canvas'), isTrue, reason: '$folder against $other');
      }
    }
  });

  test('a copy of another file is not matched', () {
    expect(namesConflictCopyOf(r'C:\Notes\pages\' + copy, r'C:\Notes\pages\p2.canvas'), isFalse);
  });
}
