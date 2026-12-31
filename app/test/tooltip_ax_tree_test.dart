// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support/ax_tree_model.dart';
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

  testWidgets('two menu buttons with a child of a bar, in a TooltipAnchor each, are taken', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(
      two(
        (message, child) => TooltipAnchor(
          child: PopupMenuButton<int>(
            tooltip: message,
            itemBuilder: (_) => const [PopupMenuItem(value: 1, child: Text('Item'))],
            child: IgnorePointer(child: child),
          ),
        ),
      ),
    );
    final mouse = await hover(t, t.getCenter(find.text('Two')));
    expect(find.text('Tip Two'), findsOneWidget);
    await mouse.removePointer();
    await t.tap(find.text('Two'));
    await t.pumpAndSettle();
    expect(find.text('Item'), findsOneWidget);
    expect(binding.model.refused, isEmpty);
    handle.dispose();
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
    debugPrint('seen ${seen.length}: $seen');
    expect(refused, isNull);
    expect(seen, containsAll(['Heading 1', 'Heading 3', 'Bold (Ctrl+B)', 'New page']));
  });
}
