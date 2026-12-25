// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What has to be wide enough for its text in the app's own font.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';

import 'collection_ui_support.dart';

void main() {
  setUpAll(loadFonts);

  for (final start in CollectionStart.values) {
    testWidgets('${start.label}: every heading shows whole, with the mark of the sort', (t) async {
      final data = start.make();
      final w = CollectionWorld(t, data, size: const Size(2300, 300));
      await w.pump(window: const Size(2400, 900));
      for (final view in data.views.where((view) => view.kind == CollectionViewKind.table)) {
        w.editor.showView(view.id);
        await w.settle();
        final headings = find.byType(CollectionHeadingView);
        expect(headings, findsNWidgets(data.fieldsIn(view).length));
        for (final heading in headings.evaluate()) {
          final name = (heading.widget as CollectionHeadingView).field.heading;
          final text = find.descendant(of: find.byWidget(heading.widget), matching: find.text(name));
          final paragraph = t.renderObject<RenderParagraph>(
            find.descendant(of: text, matching: find.byType(RichText)),
          );
          expect(paragraph.didExceedMaxLines, isFalse, reason: '$name in ${view.name}');
        }
      }
    });
  }
}
