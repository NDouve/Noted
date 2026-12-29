// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The code block and the text file are registered in the app, can be allowed
// or disallowed per page, and have their Insert commands disabled where
// disallowed.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

void main() {
  test('buildModules registers both types, switchable and enabled', () {
    final modules = buildModules();
    for (final id in ['noted.code', 'noted.textfile']) {
      expect(modules.moduleFor(id), isNotNull, reason: id);
      expect(modules.codecs.isEnabled(id), isTrue, reason: id);
      expect(modules.isSwitchable(id), isTrue, reason: id);
    }
  });

  test(
    'the notebook lists both among the box types a page can allow',
    () async {
      final root = await Directory.systemTemp.createTemp('noted_codereg');
      addTearDown(() => root.delete(recursive: true));
      final nb = Notebook(
        PageStore(Directory('${root.path}/pages')..createSync()),
        buildModules(),
        saveDelay: Duration.zero,
      );
      expect(
        nb.switchableBoxTypes,
        containsAll(['noted.code', 'noted.textfile']),
      );
    },
  );

  testWidgets(
    'a page that disallows the type has its insert commands disabled',
    (t) async {
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)),
        buildModules(),
      );
      addTearDown(c.dispose);
      final key = GlobalKey<PageCanvasState>();
      t.view.physicalSize = const Size(1000, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      Future<void> pump(Set<String> off) async {
        c.disallowedTypes = off;
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PageCanvas(key: key, controller: c, disallowedTypes: off),
            ),
          ),
        );
      }

      await pump({'noted.code', 'noted.textfile'});
      for (final id in [
        'noted.code.insert',
        'noted.textfile.insert',
        'noted.textfile.new',
      ]) {
        final cmd = key.currentState!.commands[id];
        expect(cmd, isNotNull, reason: id);
        expect(cmd!.enabled, isFalse, reason: id);
        expect(cmd.tooltip, contains('not allowed on this page'), reason: id);
      }
      await pump({});
      expect(key.currentState!.commands['noted.code.insert']!.enabled, isTrue);
      // The text file commands also need an attachment store, which this canvas has none of.
      expect(
        key.currentState!.commands['noted.textfile.new']!.tooltip,
        isNot(contains('not allowed')),
      );
    },
  );

  // A store the commands only check for; nothing reads from it. Any call to
  // it throws, and such a throw is a bug in this test, not in the module.
  testWidgets(
    'with an attachment store the text file commands are enabled, and disabled when disallowed',
    (t) async {
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)),
        buildModules(),
      );
      addTearDown(c.dispose);
      final key = GlobalKey<PageCanvasState>();
      t.view.physicalSize = const Size(1000, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      Future<void> pump(Set<String> off) async {
        c.disallowedTypes = off;
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PageCanvas(
                key: key,
                controller: c,
                disallowedTypes: off,
                attachments: _FakeStore(),
              ),
            ),
          ),
        );
      }

      await pump({});
      for (final id in ['noted.textfile.insert', 'noted.textfile.new']) {
        expect(key.currentState!.commands[id]!.enabled, isTrue, reason: id);
      }
      await pump({'noted.textfile'});
      for (final id in ['noted.textfile.insert', 'noted.textfile.new']) {
        final cmd = key.currentState!.commands[id]!;
        expect(cmd.enabled, isFalse, reason: id);
        expect(cmd.tooltip, contains('not allowed on this page'), reason: id);
      }
    },
  );

  group('through the notebook', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_codereg_nb');
      nb = Notebook(
        PageStore(await Directory('${root.path}/pages').create()),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/binders.json'),
      );
      await nb.load();
    });

    tearDown(() async {
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(root);
    });

    Future<T> io<T>(WidgetTester t, Future<T> Function() f) async =>
        (await t.runAsync(f)) as T;

    // Puts a code block in the page that is open and shows its canvas as the
    // app does: the notebook's disallowed set and store.
    // A disallowed type can't be inserted, so the box goes in first.
    void addCodeBlock() {
      nb.current!.insertBox(
        commitBox(
          createBox(const CodeCodec(), const Bounds(50, 50, 400, 120)),
          const CodeCodec(),
          const CodeData(text: 'print(1)'),
        ),
      );
    }

    // Builds the canvas as Home's page canvas does (home.dart: disallowedTypes
    // from disallowedBoxTypesFor, and the attachments).
    Future<GlobalKey<PageCanvasState>> show(WidgetTester t, String id) async {
      final c = nb.current!;
      final key = GlobalKey<PageCanvasState>();
      t.view.physicalSize = const Size(1000, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageCanvas(
              key: key,
              controller: c,
              disallowedTypes: nb.disallowedBoxTypesFor(id),
              attachments: _FakeStore(),
            ),
          ),
        ),
      );
      return key;
    }

    void expectOff(WidgetTester t, GlobalKey<PageCanvasState> key) {
      expect(find.text('Not allowed on this page'), findsOneWidget);
      expect(find.byType(UnsupportedBoxView), findsOneWidget);
      expect(
        find.textContaining('print(1)'),
        findsOneWidget,
        reason: 'the snapshot is shown',
      );
      final cmd = key.currentState!.commands['noted.code.insert']!;
      expect(cmd.enabled, isFalse);
      expect(cmd.tooltip, contains('not allowed on this page'));
    }

    testWidgets(
      'a page that switches the types off shows the code block from its snapshot',
      (t) async {
        final id = nb.currentId!;
        addCodeBlock();
        var key = await show(t, id);
        expect(find.text('Not allowed on this page'), findsNothing);
        expect(
          key.currentState!.commands['noted.code.insert']!.enabled,
          isTrue,
        );

        await io(t, () => nb.setBoxType(id, 'noted.code', false));
        await io(t, () => nb.setBoxType(id, 'noted.textfile', false));
        expect(nb.disallowedBoxTypesFor(id), {'noted.code', 'noted.textfile'});
        key = await show(t, id);
        expectOff(t, key);
        expect(
          key.currentState!.commands['noted.textfile.new']!.enabled,
          isFalse,
        );

        await io(t, () => nb.setBoxType(id, 'noted.code', null));
        key = await show(t, id);
        expect(find.text('Not allowed on this page'), findsNothing);
        expect(
          key.currentState!.commands['noted.code.insert']!.enabled,
          isTrue,
        );
        // The last change is saved, so no timer of it is left.
        await io(t, () => nb.flush());
      },
    );

    testWidgets(
      'a binder that switches the types off does the same for its pages',
      (t) async {
        final dir = await io(t, () => Directory('${root.path}/Work').create());
        final b = await io(t, () => nb.addBinder(dir.path));
        final id = await io(t, () => nb.createPage(binderPath: b.path));
        await io(t, () => nb.open(id));
        addCodeBlock();
        await io(t, () => nb.setBinderBoxType(b.path, 'noted.code', false));
        await io(t, () => nb.setBinderBoxType(b.path, 'noted.textfile', false));
        expect(nb.disallowedBoxTypesFor(id), {'noted.code', 'noted.textfile'});
        final key = await show(t, id);
        expectOff(t, key);
        expect(
          key.currentState!.commands['noted.textfile.insert']!.enabled,
          isFalse,
        );
        // Let the binder setting write and its timers finish.
        await t.pumpWidget(const SizedBox());
        await io(t, () => nb.flush());
        await t.pump(const Duration(seconds: 5));
      },
    );
  });
}

class _FakeStore implements AttachmentStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
