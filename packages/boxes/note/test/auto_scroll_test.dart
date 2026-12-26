// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:appflowy_editor/src/flutter/scrollable_helpers.dart' as editor;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A phone scrolls to the caret with a target of 220 pixels, also in a small
  // box. It went up and down by turns with no frame between: a frozen app.
  testWidgets('scrolling at once to a target taller than the view ends', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300,
            height: 34,
            child: SingleChildScrollView(child: SizedBox(width: 300, height: 56)),
          ),
        ),
      ),
    );
    final scrollable = t.state<ScrollableState>(find.byType(Scrollable));
    scrollable.position.jumpTo(19.5);
    await t.pump();
    var steps = 0;
    final scroller = editor.EdgeDraggingAutoScroller(
      scrollable,
      velocityScalar: 0.02,
      onScrollViewScrolled: () {
        if (++steps > 1000) throw StateError('it goes on for ever');
      },
    );
    scroller.startAutoScrollIfNecessary(const Rect.fromLTWH(0, -90, 220, 220), duration: Duration.zero);
    await t.pump();
    expect(steps, lessThan(1000));
    expect(scroller.scrolling, isFalse);
  });
}
