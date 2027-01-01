// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// The commands of the toolbar's Insert tab that add no box.
const Set<String> _notBoxes = {
  // These act on a box that is there already.
  'noted.flow.makeTracker',
  'noted.visual.setup',
  'noted.slicer.clear',
  'noted.steward.level.read',
  'noted.steward.level.write',
  'noted.steward.level.organize',
  'noted.steward.rollover.off',
  'noted.steward.rollover.size',
  'noted.steward.rollover.steward',
  'noted.steward.rollover.limit.64',
  'noted.steward.rollover.limit.256',
  'noted.steward.rollover.limit.1024',
  'noted.steward.assign',
  'noted.steward.replaceOthers',
  'noted.steward.versions',
  // Actions on every encrypted box of the device (0009).
  'noted.encrypted.lockAll',
  'noted.encrypted.forget',
  // Retired: no module offers it (the steward is set up in Binder settings).
  'noted.steward.insert',
};

void main() {
  test('Edit > Insert has Note and every box the toolbar can insert, in its order', () {
    final insert = tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert');
    // The first group goes into a note; the rest add boxes.
    final boxes = [
      for (final group in insert.groups.skip(1))
        for (final id in group)
          if (!_notBoxes.contains(id)) id,
    ];
    expect(insertBoxTools, ['canvas.insertNote', ...boxes]);
  });
}
