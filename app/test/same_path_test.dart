// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';

import 'support/same_path.dart';

void main() {
  test('one file, spelled as the app, a listing and a test do', () {
    const app = r'C:\t\pages\a.canvas', test = 'C:/t/pages/a.canvas', mixed = r'C:\t/pages\a.canvas';
    expect(samePath(app, test), isTrue);
    expect(isAt(test)(mixed), isTrue);
    expect([mixed], [isPath(app)]);
    expect([mixed, 'C:/t/b'], containsAll([isPath('C:/t//b'), isPath(app)]));
    expect(pathKey(mixed, windows: true), 'c:/t/pages/a.canvas');
  });

  test('another file is another path, and case counts where the system tells it apart', () {
    expect(samePath('/t/pages/a.canvas', '/t/pages/b.canvas'), isFalse);
    expect(isAt('/t/pages')('/t/pages/a.canvas'), isFalse);
    expect(['/t/a'], isNot([isPath('/t/b')]));
    expect(pathKey('/t/A', windows: false), '/t/A');
  });
}
