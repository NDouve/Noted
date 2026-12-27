// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

// The two built-in toolbars, drawn from a registry of stand-in commands with
// the real ids.
void main() {
  late CommandRegistry registry;
  late ValueNotifier<bool> pen;
  late ValueNotifier<bool> caret;
  late ValueNotifier<bool> sheet;
  late ValueNotifier<bool> plan;
  late ValueNotifier<bool> map;
  late ValueNotifier<bool> model;
  late ValueNotifier<bool> collection;
  late ValueNotifier<bool> photos;

  Command cmd(
    String id, {
    ValueNotifier<bool>? checked,
    ValueNotifier<bool>? enabled,
    bool readOnly = false,
  }) => Command(
    id: id,
    label: id,
    icon: Icons.circle,
    checked: checked == null ? null : () => checked.value,
    enabled: enabled == null ? null : () => enabled.value,
    listenable: Listenable.merge([?checked, ?enabled]),
    whileReadOnly: readOnly,
    invoke: () {},
  );

  setUp(() {
    pen = ValueNotifier(false);
    caret = ValueNotifier(false);
    sheet = ValueNotifier(false);
    plan = ValueNotifier(false);
    map = ValueNotifier(false);
    model = ValueNotifier(false);
    collection = ValueNotifier(false);
    photos = ValueNotifier(false);
    const view = {
      'canvas.zoomOut',
      'canvas.zoomReset',
      'canvas.zoomIn',
      'canvas.fitAll',
      'canvas.pageBackground',
      'canvas.find',
      'app.search',
    };
    final ids = <String>{
      for (final l in [tabbedToolbarLayout, contextualToolbarLayout])
        ...switch (l) {
          TabbedToolbarLayout() => [
            ...l.leading.expand((g) => g),
            ...l.tabs.expand((t) => t.groups.expand((g) => g)),
            ...l.trailing.expand((g) => g),
          ],
          ContextualToolbarLayout() => [
            ...l.leading.expand((g) => g),
            ...l.sections.expand((s) => s.groups.expand((g) => g)),
            ...l.trailing.expand((g) => g),
          ],
        },
    }..removeAll(toolbarPlaceholders.keys);
    registry = CommandRegistry()
      ..registerAll([
        for (final id in ids)
          cmd(
            id,
            checked: id == 'noted.drawing.pen' ? pen : null,
            enabled: id.startsWith('noted.note.')
                ? caret
                : id.startsWith('noted.sheet.') && id != 'noted.sheet.insert'
                ? sheet
                : id.startsWith('noted.plan.') && id != 'noted.plan.insert'
                ? plan
                : id.startsWith('noted.map.') && id != 'noted.map.insert'
                ? map
                : id.startsWith('noted.model.') && id != 'noted.model.insert'
                ? model
                : id.startsWith('noted.collection.') && id != 'noted.collection.insert'
                ? collection
                : id.startsWith('noted.photos.') && id != 'noted.photos.insert'
                ? photos
                : null,
            readOnly: view.contains(id),
          ),
      ]);
    registry.registerAll(placeholderCommands(registry));
  });

  tearDown(() {
    registry.dispose();
    pen.dispose();
    caret.dispose();
    sheet.dispose();
    plan.dispose();
    map.dispose();
    model.dispose();
    collection.dispose();
    photos.dispose();
  });

  Future<void> pump(
    WidgetTester t,
    ToolbarArrangement layout, {
    bool readOnly = false,
    Brightness brightness = Brightness.light,
    double width = 2400,
  }) async {
    t.view.physicalSize = Size(width, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(brightness),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: CommandToolbar(
              registry: registry,
              layout: layout,
              readOnly: readOnly,
            ),
          ),
        ),
      ),
    );
  }

  bool shown(String id) => find.byKey(ValueKey(id)).evaluate().isNotEmpty;

  group('Tabs', () {
    testWidgets('Home is chosen first; each tab shows its own commands', (
      t,
    ) async {
      await pump(t, tabbedToolbarLayout);
      for (final tab in ['home', 'insert', 'draw', 'view']) {
        expect(find.byKey(CommandToolbar.tabKey(tab)), findsOneWidget);
      }
      expect(shown('noted.note.bold'), isTrue);
      expect(shown('noted.note.insertTable'), isFalse);

      final cases = {
        'insert': ['noted.note.insertTable', 'noted.ai.insert'],
        'draw': [
          'noted.drawing.pen',
          'noted.drawing.lasso',
          'canvas.bringToFront',
          'canvas.sendToBack',
          'noted.drawing.color.0',
        ],
        'view': ['canvas.zoomIn', 'canvas.fitAll', 'canvas.find'],
        'home': ['noted.note.bold', 'noted.note.clearFormatting'],
      };
      for (final MapEntry(key: tab, value: ids) in cases.entries) {
        await t.tap(find.byKey(CommandToolbar.tabKey(tab)));
        await t.pump();
        for (final id in ids) {
          expect(shown(id), isTrue, reason: '$id on $tab');
        }
        // Undo, Redo and Search stay.
        for (final id in ['canvas.undo', 'canvas.redo', 'app.search']) {
          expect(shown(id), isTrue, reason: '$id on $tab');
        }
        if (tab != 'draw') expect(shown('noted.drawing.pen'), isFalse);
      }
      expect(t.takeException(), isNull);
    });

    testWidgets('two rows: the tabs above a 52px bar', (t) async {
      await pump(t, tabbedToolbarLayout);
      final h = t.getSize(find.byType(CommandToolbar)).height;
      expect(h, CommandToolbar.heightFor(tabbedToolbarLayout));
      expect(CommandToolbar.heightFor(tabbedToolbarLayout), 40 + 52);
      // Undo sits on the row of the tabs, Bold on the bar under it.
      final tab = t.getCenter(find.byKey(CommandToolbar.tabKey('home')));
      expect(t.getCenter(find.byKey(const ValueKey('canvas.undo'))).dy, tab.dy);
      expect(
        t.getCenter(find.byKey(const ValueKey('noted.note.bold'))).dy,
        greaterThan(tab.dy + 20),
      );
      // Search at the far right.
      expect(
        t.getCenter(find.byKey(const ValueKey('app.search'))).dx,
        greaterThan(t.getCenter(find.byKey(CommandToolbar.tabKey('view'))).dx),
      );
    });

    testWidgets('placeholders are disabled and say "coming later"', (t) async {
      await pump(t, tabbedToolbarLayout);
      await t.tap(find.byKey(CommandToolbar.tabKey('insert')));
      await t.pump();
      for (final label in ['AI box', 'Encrypted box']) {
        final b = find.descendant(
          of: find.byTooltip('$label (coming later)'),
          matching: find.byType(TextButton),
        );
        expect(t.widget<TextButton>(b).onPressed, isNull, reason: label);
      }
      await t.tap(find.byKey(CommandToolbar.tabKey('draw')));
      await t.pump();
      for (final tip in ['Highlighter (coming later)', 'Lasso select (coming later)']) {
        final b = find.ancestor(
          of: find.byTooltip(tip),
          matching: find.byType(IconButton),
        );
        expect(t.widget<IconButton>(b).onPressed, isNull, reason: tip);
      }
    });

    testWidgets('the Sheet tab comes and is chosen with its box; another tab stays chosen until the next one', (
      t,
    ) async {
      await pump(t, tabbedToolbarLayout);
      final tab = find.byKey(CommandToolbar.tabKey('sheet'));
      expect(tab, findsNothing);
      sheet.value = true;
      await t.pump();
      expect(tab, findsOneWidget);
      expect(shown('noted.sheet.headerRow'), isTrue);
      await t.tap(find.byKey(CommandToolbar.tabKey('insert')));
      await t.pump();
      expect((shown('noted.sheet.headerRow'), shown('noted.ai.insert')), (false, true));
      expect(tab, findsOneWidget);
      sheet.value = false;
      await t.pump();
      expect(tab, findsNothing);
      expect(shown('noted.ai.insert'), isTrue);
      sheet.value = true;
      await t.pump();
      expect(shown('noted.sheet.headerRow'), isTrue);
      sheet.value = false;
      await t.pump();
      expect(shown('noted.ai.insert'), isTrue, reason: 'the tab from before is back');
    });

    testWidgets('the Plan tab and section come with a plan that is edited, and go with it', (t) async {
      await pump(t, tabbedToolbarLayout);
      final tab = find.byKey(CommandToolbar.tabKey('plan'));
      expect(tab, findsNothing);
      plan.value = true;
      await t.pump();
      expect(tab, findsOneWidget);
      expect(shown('noted.plan.wall'), isTrue);
      plan.value = false;
      await t.pump();
      expect(tab, findsNothing);

      await pump(t, contextualToolbarLayout);
      final section = find.byKey(CommandToolbar.sectionKey('plan'));
      expect(section, findsNothing);
      plan.value = true;
      await t.pump();
      expect(section, findsOneWidget);
      expect((shown('noted.plan.wall'), shown('noted.plan.insert')), (true, false));
      plan.value = false;
      await t.pump();
      expect(section, findsNothing);
      expect(shown('noted.plan.insert'), isTrue);
    });

    testWidgets('the Map tab and section come with a map that is edited, and go with it', (t) async {
      await pump(t, tabbedToolbarLayout);
      final tab = find.byKey(CommandToolbar.tabKey('map'));
      expect(tab, findsNothing);
      map.value = true;
      await t.pump();
      expect(tab, findsOneWidget);
      expect(shown('noted.map.distance'), isTrue);
      map.value = false;
      await t.pump();
      expect(tab, findsNothing);

      await pump(t, contextualToolbarLayout);
      final section = find.byKey(CommandToolbar.sectionKey('map'));
      expect(section, findsNothing);
      map.value = true;
      await t.pump();
      expect(section, findsOneWidget);
      expect((shown('noted.map.distance'), shown('noted.map.insert')), (true, false));
      map.value = false;
      await t.pump();
      expect(section, findsNothing);
      expect(shown('noted.map.insert'), isTrue);
    });

    testWidgets('the Model tab and section come with a model that is in Focus view, and go with it', (t) async {
      await pump(t, tabbedToolbarLayout);
      final tab = find.byKey(CommandToolbar.tabKey('model'));
      expect(tab, findsNothing);
      model.value = true;
      await t.pump();
      expect(tab, findsOneWidget);
      expect(shown('noted.model.fit'), isTrue);
      model.value = false;
      await t.pump();
      expect(tab, findsNothing);

      await pump(t, contextualToolbarLayout);
      final section = find.byKey(CommandToolbar.sectionKey('model'));
      expect(section, findsNothing);
      model.value = true;
      await t.pump();
      expect(section, findsOneWidget);
      expect((shown('noted.model.fit'), shown('noted.model.insert')), (true, false));
      model.value = false;
      await t.pump();
      expect(section, findsNothing);
      expect(shown('noted.model.insert'), isTrue);
    });

    testWidgets('the Collection tab and section come with a collection that is worked in, and go with it', (t) async {
      await pump(t, tabbedToolbarLayout);
      final tab = find.byKey(CommandToolbar.tabKey('collection'));
      expect(tab, findsNothing);
      collection.value = true;
      await t.pump();
      expect(tab, findsOneWidget);
      expect(shown('noted.collection.addRecord'), isTrue);
      collection.value = false;
      await t.pump();
      expect(tab, findsNothing);

      await pump(t, contextualToolbarLayout);
      final section = find.byKey(CommandToolbar.sectionKey('collection'));
      expect(section, findsNothing);
      collection.value = true;
      await t.pump();
      expect(section, findsOneWidget);
      expect((shown('noted.collection.addRecord'), shown('noted.collection.insert')), (true, false));
      collection.value = false;
      await t.pump();
      expect(section, findsNothing);
      expect(shown('noted.collection.insert'), isTrue);
    });

    testWidgets('the Photos tab and section come with a box that is edited, and go with it', (t) async {
      await pump(t, tabbedToolbarLayout);
      final tab = find.byKey(CommandToolbar.tabKey('photos'));
      expect(tab, findsNothing);
      photos.value = true;
      await t.pump();
      expect(tab, findsOneWidget);
      expect(shown('noted.photos.pin'), isTrue);
      photos.value = false;
      await t.pump();
      expect(tab, findsNothing);

      await pump(t, contextualToolbarLayout);
      final section = find.byKey(CommandToolbar.sectionKey('photos'));
      expect(section, findsNothing);
      photos.value = true;
      await t.pump();
      expect(section, findsOneWidget);
      expect((shown('noted.photos.pin'), shown('noted.photos.insert')), (true, false));
      photos.value = false;
      await t.pump();
      expect(section, findsNothing);
    });

    testWidgets('on a read-only page only View is left', (t) async {
      await pump(t, tabbedToolbarLayout, readOnly: true);
      expect(find.byKey(CommandToolbar.tabKey('home')), findsNothing);
      expect(find.byKey(CommandToolbar.tabKey('view')), findsOneWidget);
      expect(shown('canvas.fitAll'), isTrue);
      expect(shown('app.search'), isTrue);
      expect(shown('canvas.undo'), isFalse);
    });
  });

  group('Contextual', () {
    Finder section(String id) => find.byKey(CommandToolbar.sectionKey(id));

    testWidgets('one 52px bar; tools and history left, view right', (t) async {
      await pump(t, contextualToolbarLayout);
      expect(t.getSize(find.byType(CommandToolbar)).height, 52);
      double x(String id) => t.getCenter(find.byKey(ValueKey(id))).dx;
      expect(x('canvas.select'), lessThan(x('noted.drawing.pen')));
      expect(x('noted.drawing.eraser'), lessThan(x('canvas.undo')));
      expect(x('canvas.redo'), lessThan(t.getCenter(section('insert')).dx));
      expect(t.getCenter(section('insert')).dx, lessThan(x('app.search')));
      expect(x('app.search'), lessThan(x('canvas.fitAll')));
      expect(x('canvas.fitAll'), lessThan(x('canvas.zoomReset')));
      expect(x('canvas.zoomReset'), lessThan(x('canvas.pageBackground')));
    });

    testWidgets('the insert section keeps its Insert tools and ends with the layering commands', (t) async {
      await pump(t, contextualToolbarLayout);
      for (final id in ['noted.note.insertTable', 'noted.image.insert', 'noted.ai.insert']) {
        expect(shown(id), isTrue, reason: id);
      }
      final layering = ['canvas.bringToFront', 'canvas.bringForward', 'canvas.sendBackward', 'canvas.sendToBack'];
      double x(String id) => t.getCenter(find.byKey(ValueKey(id))).dx;
      for (final id in layering) {
        expect(shown(id), isTrue, reason: id);
        expect(x(id), greaterThan(x('noted.encrypted.insert')), reason: id);
      }
      for (var i = 1; i < layering.length; i++) {
        expect(x(layering[i]), greaterThan(x(layering[i - 1])));
      }
    });

    testWidgets('the middle swaps: insert, text with a caret, ink with the pen', (
      t,
    ) async {
      await pump(t, contextualToolbarLayout);
      expect(section('insert'), findsOneWidget);
      expect(shown('noted.ai.insert'), isTrue);
      expect(shown('noted.note.bold'), isFalse);

      caret.value = true;
      await t.pump();
      expect(section('text'), findsOneWidget);
      expect(section('insert'), findsNothing);
      expect(shown('noted.note.bold'), isTrue);
      expect(shown('noted.note.insertTable'), isTrue);

      pen.value = true;
      await t.pump();
      expect(section('pen'), findsOneWidget);
      expect(shown('noted.drawing.color.0'), isTrue);
      expect(shown('noted.drawing.width.8'), isTrue);
      expect(shown('noted.note.bold'), isFalse);

      pen.value = false;
      caret.value = false;
      await t.pump();
      expect(section('insert'), findsOneWidget);
      // The ends never change.
      for (final id in ['canvas.select', 'canvas.undo', 'app.search', 'canvas.zoomReset']) {
        expect(shown(id), isTrue, reason: id);
      }
    });

    for (final b in Brightness.values) {
      testWidgets('the middle is shaded with surface-hover (${b.name})', (
        t,
      ) async {
        await pump(t, contextualToolbarLayout, brightness: b);
        final box = t.widget<Container>(section('insert')).decoration! as BoxDecoration;
        expect(box.color, notedThemeData(b).colorScheme.surfaceContainerHighest);
        expect(box.color, isNot(notedThemeData(b).colorScheme.surface));
      });
    }
  });

  group('At 400 px', () {
    testWidgets('tabs: all tabs fit the row and no icon overlaps them', (
      t,
    ) async {
      await pump(t, tabbedToolbarLayout, width: 400);
      final strip = t.getRect(find.byType(SingleChildScrollView));
      final tabs = [
        for (final id in ['home', 'insert', 'draw', 'view'])
          t.getRect(find.byKey(CommandToolbar.tabKey(id))),
      ];
      // Each tab is whole inside the strip, so none is cut off at its end.
      for (final r in tabs) {
        expect(strip.contains(r.centerRight), isTrue);
        expect(strip.contains(r.centerLeft), isTrue);
      }
      // No command button shares the row of the tabs.
      for (final id in ['canvas.undo', 'canvas.redo', 'app.search']) {
        final f = find.byKey(ValueKey(id));
        if (f.evaluate().isEmpty) continue;
        expect(t.getRect(f).overlaps(strip), isFalse, reason: id);
      }
      expect(t.takeException(), isNull);
    });
    testWidgets('contextual: the ends keep full size, the rest is in More', (
      t,
    ) async {
      await pump(t, contextualToolbarLayout, width: 400);
      for (final id in ['canvas.select', 'canvas.undo']) {
        // The rect includes any scaling; the size alone would not.
        expect(t.getRect(find.byKey(ValueKey(id))).width, closeTo(36, 0.01), reason: id);
      }
      expect(find.byTooltip('More'), findsOneWidget);
      final bar = t.getRect(find.byType(CommandToolbar));
      expect(bar.contains(t.getRect(find.byTooltip('More')).centerRight), isTrue);
      expect(t.takeException(), isNull);
    });

    testWidgets('contextual: the section stays shaded as one strip', (t) async {
      await pump(t, contextualToolbarLayout, width: 400);
      final first = find.byKey(CommandToolbar.sectionKey('insert'));
      expect(first, findsOneWidget);
      final box = t.widget<Container>(first).decoration! as BoxDecoration;
      expect(box.color, notedThemeData(Brightness.light).colorScheme.surfaceContainerHighest);
    });

    testWidgets('contextual: the separator before the section is outside the shaded strip', (t) async {
      await pump(t, contextualToolbarLayout, width: 700);
      final first = find.byKey(CommandToolbar.sectionKey('insert'));
      expect(first, findsOneWidget);
      expect(find.descendant(of: first, matching: find.byType(ToolbarSeparator)), findsNothing);
      final strip = t.getRect(first);
      // Units hidden in More are in the tree but never positioned.
      final seps = [
        for (final s in find.byType(ToolbarSeparator).evaluate())
          if (s.renderObject case final RenderBox b when b.hasSize && b.attached)
            b.localToGlobal(Offset.zero) & b.size,
      ];
      expect(seps.any((r) => r.right <= strip.left + 0.5 && strip.left - r.right < 24), isTrue);
      expect(t.takeException(), isNull);
    });

    testWidgets('the bar width decides, not the window width', (t) async {
      t.view.physicalSize = const Size(2400, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 400,
                child: CommandToolbar(registry: registry, layout: contextualToolbarLayout),
              ),
            ),
          ),
        ),
      );
      expect(t.getRect(find.byKey(const ValueKey('canvas.undo'))).width, closeTo(36, 0.01));
      expect(find.byTooltip('More'), findsOneWidget);
    });

    testWidgets('desktop width: the ends and shaded middle are unchanged', (
      t,
    ) async {
      await pump(t, contextualToolbarLayout, width: 1200);
      expect(
        t.getSize(find.byKey(const ValueKey('canvas.select'))),
        const Size.square(36),
      );
      expect(find.byKey(CommandToolbar.sectionKey('insert')), findsOneWidget);
    });
  });
}
