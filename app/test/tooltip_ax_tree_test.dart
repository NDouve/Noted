// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/sidebar_tree_rows.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_core/noted_core.dart';

import 'support/ax_tree_model.dart';
import 'support/notebook_folder.dart';
import 'support/shell_world.dart';

/// A shown tooltip must not make the Windows engine refuse the semantics
/// update ([AxTreeModel]): it keeps an old tree from then on, and a screen
/// reader that reads that tree crashes the app.
void main() {
  final binding = AxModelBinding.ensureInitialized();

  setUp(() => binding.model = AxTreeModel());

  Future<TestGesture> hover(WidgetTester t, Offset at) async {
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await t.pump();
    await mouse.moveTo(at);
    await t.pump(const Duration(seconds: 1));
    return mouse;
  }

  /// The size of the semantics node that says the tooltip [message], and that of
  /// its control: the same where the node is the control's own.
  (Size, Size) sizes(WidgetTester t, String message) {
    final tip = find.byTooltip(message);
    SemanticsNode? node = t.getSemantics(tip);
    while (node != null && node.tooltip != message) {
      node = node.parent;
    }
    return (node!.rect.size, t.getSize(tip));
  }

  Widget two(Widget Function(String message, Widget child) tooltip) => MaterialApp(
    home: Scaffold(
      body: Semantics(
        label: 'Bar',
        container: true,
        child: Row(
          children: [
            for (final name in ['One', 'Two']) tooltip('Tip $name', TextButton(onPressed: () {}, child: Text(name))),
          ],
        ),
      ),
    ),
  );

  testWidgets('Flutter\'s own Tooltip on two controls of a bar is refused', (t) async {
    // Fails once Flutter has fixed flutter/flutter#197194: NotedTooltip and
    // TooltipAnchor can then go.
    final handle = t.ensureSemantics();
    await t.pumpWidget(two((message, child) => Tooltip(message: message, child: child)));
    final mouse = await hover(t, t.getCenter(find.text('Two')));
    expect(find.text('Tip Two'), findsOneWidget);
    expect(binding.model.refused, isNotEmpty);
    expect(binding.model.refused.first, contains('will not be in the tree and is not the new root'));
    await mouse.removePointer();
    handle.dispose();
  });

  testWidgets('NotedTooltip on two controls of a bar is taken', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(two((message, child) => NotedTooltip(message: message, child: child)));
    for (final name in ['One', 'Two']) {
      final mouse = await hover(t, t.getCenter(find.text(name)));
      expect(find.text('Tip $name'), findsOneWidget);
      await mouse.removePointer();
      await t.pumpAndSettle();
    }
    expect(binding.model.updates, greaterThan(2));
    expect(binding.model.refused, isEmpty);
    handle.dispose();
  });

  testWidgets('under a MergeSemantics, the tooltip is taken without a node of its own', (t) async {
    final handle = t.ensureSemantics();
    for (final own in [false, true]) {
      binding.model = AxTreeModel();
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MergeSemantics(
              child: Row(
                children: [
                  const Text('Name'),
                  NotedTooltip(message: 'Tip', ownNode: own, child: const Text('Value')),
                ],
              ),
            ),
          ),
        ),
      );
      final mouse = await hover(t, t.getCenter(find.text('Value')));
      expect(find.text('Tip'), findsOneWidget);
      expect(binding.model.refused, own ? isNotEmpty : isEmpty);
      await mouse.removePointer();
    }
    handle.dispose();
  });

  testWidgets('two menu buttons of a bar are refused without a TooltipAnchor each, and taken with one', (t) async {
    // Disabled, and with no expanded state: nothing else gives each one a node.
    final handle = t.ensureSemantics();
    for (final anchored in [false, true]) {
      binding.model = AxTreeModel();
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(
        two((message, child) {
          final button = PopupMenuButton<int>(
            tooltip: message,
            enabled: false,
            style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.padded),
            itemBuilder: (_) => const [PopupMenuItem(value: 1, child: Text('Item'))],
            child: Text(message.substring(4)),
          );
          return anchored ? TooltipAnchor(child: button) : button;
        }),
      );
      final mouse = await hover(t, t.getCenter(find.text('Two')));
      expect(find.text('Tip Two'), findsOneWidget);
      expect(binding.model.refused, anchored ? isEmpty : isNotEmpty);
      await mouse.removePointer();
      await t.pumpAndSettle();
    }
    handle.dispose();
  });

  testWidgets('a tree row and its disclosure keep their tooltips on their own nodes', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final handle = t.ensureSemantics();
    final w = await ShellWorld.open(t);
    const long = 'A page title that is far too long for the width of the sidebar';
    await w.run(t, () async {
      await w.nb.rename(w.first, long);
      await w.nb.createPage(parentId: w.first);
      await w.nb.open(w.first);
      return null;
    });
    await w.settle(t);

    expect(
      t.getSemantics(find.byIcon(Icons.expand_more_rounded).first),
      isSemantics(tooltip: 'Collapse', hasTapAction: true),
    );

    final row = find.ancestor(of: find.byIcon(Icons.expand_more_rounded).first, matching: find.byType(SidebarPageRow));
    final label = find.descendant(of: row, matching: find.text(long));
    final mouse = await hover(t, t.getCenter(label));
    expect(t.getSemantics(label), isSemantics(label: long, tooltip: long));
    for (final at in [
      find.byIcon(Icons.expand_more_rounded).first,
      find.descendant(of: row, matching: find.byIcon(Icons.more_horiz_rounded)),
      label,
    ]) {
      await mouse.moveTo(t.getCenter(at));
      await t.pump(const Duration(seconds: 1));
    }
    expect(binding.model.refused, isEmpty);
    await mouse.removePointer();
    await w.close(t);
    handle.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('every node of the window with a tap action has a label or a tooltip', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final handle = t.ensureSemantics();
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'n1', 'hello');
    await w.editNote(t, 'n1');
    final unnamed = <String>[];
    var taps = 0;
    void visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (data.hasAction(SemanticsAction.tap)) {
        taps++;
        if (data.label.isEmpty && data.tooltip.isEmpty) {
          unnamed.add('${node.rect.width.round()}x${node.rect.height.round()}');
        }
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(t.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
    await w.close(t);
    handle.dispose();
    debugDefaultTargetPlatformOverride = null;
    expect(taps, greaterThan(10));
    // As before NotedTooltip: the two page rows' tap (the title is on the node
    // around it), the page title field (its value), the canvas and the note box.
    expect(unnamed, ['264x52', '264x52', '663x32', '727x546', '300x34']);
  });

  testWidgets('the status lines of two plan boxes on a page are both taken', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final handle = t.ensureSemantics();
    final w = await ShellWorld.open(t);
    const codec = PlanCodec();
    final plan = codec.decode({
      'v': 1,
      'units': 'metric',
      'scaled': true,
      'walls': [
        {
          'id': 's',
          'a': [0, 0],
          'b': [4, 0],
        },
      ],
    }, 1);
    for (final y in [20.0, 240.0]) {
      w.nb.current!.insertBox(commitBox(createBox(codec, Bounds(40, y, 500, 200)), codec, plan));
    }
    await w.settle(t);
    final lines = find.byWidgetPredicate((x) => x is NotedTooltip && !x.ownNode && (x.excludeFromSemantics ?? false));
    expect(lines.hitTestable(), findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      final before = binding.model.updates;
      final mouse = await hover(t, t.getCenter(lines.at(i)));
      expect(binding.model.updates, greaterThan(before), reason: 'the tooltip shows');
      await mouse.removePointer();
      await t.pump(const Duration(seconds: 1));
    }
    final refused = [...binding.model.refused];
    await w.close(t);
    handle.dispose();
    debugDefaultTargetPlatformOverride = null;
    expect(refused, isEmpty);
  });

  testWidgets('every tooltip of the window is taken', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final handle = t.ensureSemantics();
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'n1', 'hello');
    await w.editNote(t, 'n1');
    final seen = <String>{};
    String? refused;
    final spots = {
      for (final e in find.byType(Tooltip).hitTestable().evaluate())
        (e.widget as Tooltip).message ?? '': t.getCenter(find.byElementPredicate((x) => x == e)),
    };
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    for (final MapEntry(key: message, value: at) in spots.entries) {
      await mouse.moveTo(at);
      await t.pump(const Duration(seconds: 1));
      seen.add(message);
      await mouse.moveTo(Offset.zero);
      await t.pump(const Duration(seconds: 1));
      // The model, like the engine, has an old tree after the first refusal.
      if (binding.model.refused.isNotEmpty) {
        refused = '$message: ${binding.model.refused.first}';
        break;
      }
    }
    await mouse.removePointer();
    await w.close(t);
    handle.dispose();
    debugDefaultTargetPlatformOverride = null;
    expect(refused, isNull);
    expect(seen, containsAll(['Heading 1', 'Heading 3', 'Bold (Ctrl+B)', 'New page']));
  });

  testWidgets('the rows of unfinished saves and a binder not added keep their tooltips on their own nodes', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final handle = t.ensureSemantics();
    t.view.physicalSize = const Size(1200, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const id = '3228df0a9d05254f', held = 'eeeeeeeeeeeeeeee';
    String page(String pageId, List<String> notes) {
      final nodes = [
        for (final n in notes)
          '{"id":"00000000000000$n","type":"text","x":40,"y":40,"width":200,"height":60,"text":"$n"}',
      ];
      return writePage(
        readPage(
          '{"nodes":[${nodes.join(',')}],"edges":[],'
          '"noted":{"format":1,"pageId":"$pageId","parentId":null,"title":"Plan","order":0}}',
        ),
      );
    }

    late Directory root;
    late Notebook nb;
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_tree_tips');
      final pages = Directory('${root.path}/pages')..createSync();
      final file = '${pages.path}/$id.canvas';
      File(file).writeAsStringSync(page(id, ['a1']));
      for (final minutes in [0, 1]) {
        File('$file.${1700000000000000 + minutes * 60000000}-0.tmp').writeAsStringSync(page(id, ['a1', 'b1']));
      }
      nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        folderCheckInterval: Duration.zero,
      );
      await nb.load();
      await nb.unfinishedIdleForTest;
      // Edits kept for a folder in which a binder of another device then arrives.
      final folder = Directory('${root.path}/app/binders/Work');
      await nb.recoveryStoreForTest!.write(
        folder: folder.path,
        page: readPage(page(held, [])),
        baseText: null,
        time: DateTime.now(),
      );
      folder.createSync(recursive: true);
      File('${folder.path}/$binderFileName').writeAsStringSync(
        Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Theirs', color: 'blue').write(),
      );
      File('${folder.path}/$held.canvas').writeAsStringSync(page(held, []));
      await nb.discoverBinders();
    });
    await t.pumpWidget(NotedApp(notebook: nb));
    await t.pumpAndSettle();
    final hold = nb.keptEditsHolds.single;
    final rows = [
      for (final u in nb.unfinishedSaves) (find.byKey(ValueKey('unfinished-save-${u.path}')), u.tooltip),
      (find.byKey(ValueKey('kept-hold-reason-${hold.path}')), hold.path),
    ];
    final refused = <String>[];
    final own = <(Size, Size)>[];
    for (final (row, message) in rows) {
      await t.ensureVisible(row);
      await t.pumpAndSettle();
      final mouse = await hover(t, t.getCenter(row));
      expect(find.text(message), findsOneWidget);
      own.add(sizes(t, message));
      refused.addAll(binding.model.refused);
      await mouse.removePointer();
      await t.pumpAndSettle();
    }
    await t.pumpWidget(const SizedBox());
    await settleNotebooks(tester: t, under: root);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
    handle.dispose();
    debugDefaultTargetPlatformOverride = null;
    expect(rows, hasLength(3));
    expect(refused, isEmpty);
    for (final (node, control) in own) {
      expect(node, control);
    }
  });

  testWidgets('the toolbar button of the picked tool keeps its tooltip on its own node', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final handle = t.ensureSemantics();
    final w = await ShellWorld.open(t);
    w.canvas(t).commands.invoke('noted.drawing.pen');
    await t.pumpAndSettle();
    final button = find.byKey(CommandToolbar.activeToolKey);
    final mouse = await hover(t, t.getCenter(button));
    expect(find.textContaining('is on. Click to go back'), findsOneWidget);
    final (node, control) = sizes(t, 'Pen is on. Click to go back to Select and type (Esc)');
    final refused = [...binding.model.refused];
    await mouse.removePointer();
    await w.close(t);
    handle.dispose();
    debugDefaultTargetPlatformOverride = null;
    expect(refused, isEmpty);
    expect(node, control);
  });
}
