// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

// The canvas-level "commit open editors" hook: a module registers a commit
// while it holds a draft; the host calls it before it saves and closes a page.
void main() {
  CanvasController make({bool readOnly = false}) => CanvasController(
    NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)),
    ModuleRegistry(),
    readOnly: readOnly,
  );

  test('commitOpenEditors calls every registered commit once', () {
    final c = make();
    addTearDown(c.dispose);
    var a = 0, b = 0;
    void ca() => a++;
    void cb() => b++;
    c.addEditorCommit(ca);
    c.addEditorCommit(ca); // the same one twice is one registration
    c.addEditorCommit(cb);
    c.commitOpenEditors();
    expect((a, b), (1, 1));
    c.removeEditorCommit(ca);
    c.removeEditorCommit(ca); // not registered: no effect
    c.commitOpenEditors();
    expect((a, b), (1, 2));
  });

  test('a commit that throws loses only its own draft', () {
    final c = make();
    addTearDown(c.dispose);
    var after = 0;
    void bad() => throw StateError('draft');
    void good() => after++;
    c.addEditorCommit(bad);
    c.addEditorCommit(good);
    expect(c.commitOpenEditors, returnsNormally);
    expect(after, 1);
  });

  test(
    'a commit that unregisters itself or another doesn\'t break the walk',
    () {
      final c = make();
      addTearDown(c.dispose);
      var other = 0;
      void second() => other++;
      void first() {
        c.removeEditorCommit(first);
        c.removeEditorCommit(second);
      }

      c.addEditorCommit(first);
      c.addEditorCommit(second);
      c.commitOpenEditors();
      c.commitOpenEditors();
      expect(
        other,
        1,
        reason: 'the walk is over a copy; the second pass finds none',
      );
    },
  );

  test('a read-only or disposed canvas commits nothing', () {
    final ro = make(readOnly: true);
    addTearDown(ro.dispose);
    var n = 0;
    ro.addEditorCommit(() => n++);
    ro.commitOpenEditors();
    final gone = make()..addEditorCommit(() => n++);
    gone.dispose();
    gone.commitOpenEditors();
    expect(n, 0);
  });
}
