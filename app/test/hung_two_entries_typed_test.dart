// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'support/hung_save_model.dart';

// The model of support/hung_save_model.dart: two kept entries, and more is typed.
void main() {
  useHungModel();
  movedWhileLookedAtTest();
  slowRestartTest();
  endedTests(['typed, returns', 'typed, fails']);
}
