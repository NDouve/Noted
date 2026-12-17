// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

// The canvas-level "commit open editors" hook: a module registers a commit
// while it holds a draft; the host calls it before it saves and closes a page.
void main() {
  // removeEditorCommit schedules a post-frame notification.
  TestWidgetsFlutterBinding.ensureInitialized();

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

  group('hasOpenEditorCommits (Box API 0.24)', () {
    test('add notifies only from none to one', () {
      final c = make();
      addTearDown(c.dispose);
      var told = 0;
      c.addListener(() => told++);
      expect(c.hasOpenEditorCommits, isFalse);
      void a() {}
      void b() {}
      c.addEditorCommit(a);
      expect((c.hasOpenEditorCommits, told), (true, 1));
      c.addEditorCommit(b);
      c.addEditorCommit(a);
      expect(told, 1);
    });

    testWidgets('remove never notifies at once; emptying schedules one notify after the frame', (t) async {
      final c = make();
      addTearDown(c.dispose);
      void a() {}
      void b() {}
      c.addEditorCommit(a);
      c.addEditorCommit(b);
      var told = 0;
      c.addListener(() => told++);
      c.removeEditorCommit(a);
      expect(told, 0, reason: 'one commit is still registered');
      c.removeEditorCommit(b);
      expect((c.hasOpenEditorCommits, told), (false, 0), reason: 'never synchronously');
      await t.pump();
      expect(told, 1);
      c.removeEditorCommit(b); // not registered: nothing scheduled
      await t.pump();
      expect(told, 1);
    });

    testWidgets('a controller disposed before the frame is not notified', (t) async {
      final c = make();
      void a() {}
      c.addEditorCommit(a);
      c.removeEditorCommit(a);
      c.dispose();
      await t.pump();
      expect(t.takeException(), isNull);
    });
  });

  group('recordContentStep (Box API 0.24)', () {
    testWidgets('records a step with no page change and no onChanged, also read-only', (t) async {
      final box = BoxRecord.create(
        id: 'b',
        typeId: 'test.text',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 40),
        data: RawJson.encode('x'),
        snapshotText: 'x',
        rev: 'r',
      );
      var saved = 0;
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
        ModuleRegistry(),
        readOnly: true,
        onChanged: (_) => saved++,
      );
      addTearDown(c.dispose);
      final before = c.page;
      var told = 0;
      c.addListener(() => told++);
      expect(c.recordContentStep('b', const _Noop()), isTrue);
      expect(identical(c.page, before), isTrue);
      expect(saved, 0);
      expect(told, 1);
      expect(c.canUndo, isTrue);
      expect(c.recordContentStep('gone', const _Noop()), isFalse);
    });
  });
}

class _Noop implements BoxEdit {
  const _Noop();
  @override
  (Object?, BoxEdit) apply(Object? data) => (data, this);
}
