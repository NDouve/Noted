// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';

import '../../../noted_canvas/test/support/goldens.dart';

void main() {
  test("this package's goldens allow 0.5 % of the pixels to differ at all (0282)", () {
    expect((goldenFileComparator as TolerantGoldenComparator).maxShare, 0.005);
  });
}
