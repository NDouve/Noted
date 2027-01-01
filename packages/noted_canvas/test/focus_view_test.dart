// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Focus view: one box over the whole canvas area (Box API 0.27). What it
// leaves unchanged, what ends it, and what the canvas does while it is on.

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_canvas/src/box_host.dart' show BoxPresentation;
import 'package:noted_core/noted_core.dart';

import 'context_menu_world.dart' show TCodec, TPen, tbox, tpage;

// A box whose typing stays in its field until it is asked to commit, as a flow
// cell's does.
class _DraftModule extends BoxModule<String> {
  const _DraftModule(this.controller);
  final CanvasController Function() controller;

  @override
  BoxCodec<String> get codec => const TCodec('test.draft');
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) =>
      _Draft(box, controller());
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) =>
      Text('view ${box.data}');
}

class _Draft extends StatefulWidget {
  const _Draft(this.box, this.controller);
  final BoxContext<String> box;
  final CanvasController controller;
  @override
  State<_Draft> createState() => _DraftState();
}

class _DraftState extends State<_Draft> {
  late final TextEditingController text = TextEditingController(
    text: widget.box.data,
  );

  void _commit() {
    widget.controller.removeEditorCommit(_commit);
    if (text.text != widget.box.data) widget.box.commit(text.text);
  }

  @override
  void dispose() {
    widget.controller.removeEditorCommit(_commit);
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: text,
    maxLines: null,
    onChanged: (_) => widget.controller.addEditorCommit(_commit),
  );
}

// A tool that records where each of its updates was, in page coordinates.
class _TraceTool extends CanvasTool {
  final List<Offset> at = [];
  @override
  String get id => 'test.trace';
  @override
  String get label => id;
  @override
  IconData get icon => Icons.gesture;
  @override
  ToolSession? start(ToolContext context, ToolPointer pointer) => _Trace(at);
}

class _Trace extends ToolSession {
  _Trace(this.at);
  final List<Offset> at;
  @override
  void update(ToolPointer pointer) => at.add(pointer.position);
  @override
  void end() {}
  @override
  void cancel() {}
  @override
  void paint(Canvas canvas, double scale) {}
}

class _DrawModule extends BoxModule<String> {
  const _DrawModule(this.tools);
  @override
  final List<CanvasTool> tools;
  @override
  BoxCodec<String> get codec => const TCodec('test.draw');
  @override
  FocusLayout get focusLayout => FocusLayout.scale;
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) =>
      SizedBox.expand(child: RepaintBoundary(child: Text(box.data)));
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) =>
      Text(box.data);
}

// A box that asks for a height and records the bounds it was given.
class _GrowModule extends BoxModule<String> {
  _GrowModule();
  BoxContext<String>? last;
  final _TraceTool trace = _TraceTool();
  @override
  List<CanvasTool> get tools => [trace];
  @override
  BoxCodec<String> get codec => const TCodec('test.grow');
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) {
    last = box;
    return const SizedBox.expand();
  }

  @override
  Widget buildView(BuildContext context, BoxContext<String> box) =>
      const SizedBox.expand();
}

void main() {
  late CanvasController c;
  late CanvasToolSelection tools;
  late TPen pen;
  late _GrowModule grow;
  late List<NotedPage> saved;
  late ModuleRegistry modules;
  final key = GlobalKey<PageCanvasState>();

  const at = Bounds(100, 100, 300, 160);
  const beside = Bounds(500, 100, 300, 160);
  final draftA = tbox('a', 'test.draft', at, 'alpha');
  final draftB = tbox('b', 'test.draft', beside, 'bravo');
  final drawing = tbox(
    'd',
    'test.draw',
    const Bounds(100, 400, 200, 100),
    'ink',
  );
  final unknown = tbox(
    'u',
    'test.unknown',
    const Bounds(500, 400, 200, 100),
    'other',
  );

  Future<void> pump(
    WidgetTester t, {
    List<CanvasNode>? nodes,
    bool chrome = false,
    List<Widget> notices = const [],
    CanvasController? controller,
    Size size = const Size(1200, 800),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (controller == null) {
      saved = [];
      pen = TPen('test.pen', StylusRole.pen);
      grow = _GrowModule();
      modules = ModuleRegistry()
        ..register(_DraftModule(() => c), isDefault: true)
        ..register(_DrawModule([pen]))
        ..register(grow);
      c = CanvasController(
        tpage(nodes ?? [draftA, draftB, drawing, unknown]),
        modules,
        onChanged: saved.add,
      );
      tools = CanvasToolSelection();
      addTearDown(tools.dispose);
    }
    Widget field(String id) =>
        SizedBox(width: 200, height: 48, child: TextField(key: ValueKey(id)));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller ?? c,
            builder: (_, _) => PageCanvas(
              key: key,
              controller: controller ?? c,
              disallowedTypes: (controller ?? c).disallowedTypes,
              tools: tools,
              boxTypeName: (id) => id == 'test.draft' ? 'Draft box' : null,
              header: chrome ? field('header') : null,
              notices: notices,
              footer: chrome ? field('footer') : null,
              sidePanel: chrome ? (_, _) => field('panel') : null,
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  Finder boxOf(String id) => find.byWidgetPredicate(
    (w) => w is BoxHost && w.node.id == id,
    skipOffstage: false,
  );
  Finder fieldOf(String id) => find.descendant(
    of: boxOf(id),
    matching: find.byType(TextField, skipOffstage: false),
    skipOffstage: false,
  );
  _DraftState stateOf(WidgetTester t, String id) => t.state(
    find.descendant(
      of: boxOf(id),
      matching: find.byType(_Draft, skipOffstage: false),
      skipOffstage: false,
    ),
  );
  String? textOf(String id) =>
      (c.page.node(id) as BoxRecord?)?.data!.decode() as String?;
  Rect area(WidgetTester t) => t.getRect(find.byKey(PageCanvas.overlayKey));
  final strip = find.byKey(PageCanvas.focusStripKey);
  void moveBox(String id, Bounds to) => c
    ..beginGesture(id)
    ..updateGesture(id, to)
    ..endGesture(id);

  Future<void> enter(WidgetTester t, String id) async {
    expect(c.enterFocusView(id), isTrue);
    await t.pump();
    await t.pump();
  }

  Future<void> f11(WidgetTester t) async {
    await t.sendKeyEvent(LogicalKeyboardKey.f11);
    await t.pump();
  }

  Future<void> escape(WidgetTester t) async {
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
  }

  /// Focus view on [draftA] with 'typed' in its field, not committed.
  Future<_DraftState> typing(WidgetTester t) async {
    await pump(t);
    await enter(t, 'a');
    await t.enterText(fieldOf('a'), 'typed');
    await t.pump();
    expect(textOf('a'), 'alpha');
    return stateOf(t, 'a');
  }

  group('entering and leaving', () {
    testWidgets(
      'changes nothing on the page, in Undo or on disk, and the view comes back',
      (t) async {
        await pump(t);
        key.currentState!.zoomTo(1.5);
        await t.pump();
        final page = c.page;
        final node = page.node('a');
        final view = key.currentState!.view!;
        await enter(t, 'a');
        expect(c.focusViewId, 'a');
        expect(c.selectedId, 'a');
        expect(
          t.getRect(find.byType(_Draft)),
          area(t),
          reason: 'the box fills the area at 100%',
        );
        expect(strip, findsOneWidget);
        expect(find.text('Draft box'), findsOneWidget);
        c.leaveFocusView();
        await t.pump();
        expect(identical(c.page, page), isTrue);
        expect(identical(c.page.node('a'), node), isTrue);
        expect(c.canUndo, isFalse);
        expect(saved, isEmpty);
        expect(key.currentState!.view, view);
        expect(strip, findsNothing);
      },
    );

    testWidgets('keeps every box\'s State, with its draft and caret', (
      t,
    ) async {
      await pump(t);
      await t.tap(fieldOf('a'));
      await t.enterText(fieldOf('a'), 'half typed');
      await t.pump();
      final a = stateOf(t, 'a');
      final b = stateOf(t, 'b');
      a.text.selection = const TextSelection.collapsed(offset: 4);
      await enter(t, 'a');
      expect(stateOf(t, 'a'), same(a));
      expect(stateOf(t, 'b'), same(b));
      expect(a.text.selection.baseOffset, 4);
      expect(
        t.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
        isTrue,
      );
      c.leaveFocusView();
      await t.pump();
      expect(stateOf(t, 'a'), same(a));
      expect(a.text.text, 'half typed');
      expect(a.text.selection.baseOffset, 4);
    });

    testWidgets(
      'a box that fills the area can\'t change its bounds until Focus view ends',
      (t) async {
        await pump(t, nodes: [tbox('g', 'test.grow', at, 'x')]);
        await enter(t, 'g');
        final box = grow.last!;
        expect(box.bounds.topLeft, const Offset(100, 100));
        expect(box.bounds.size, area(t).size);
        expect(box.autoHeight, isFalse);
        box.requestBounds(const Rect.fromLTWH(100, 100, 300, 900));
        expect(c.page.node('g')!.bounds, at);
        c.leaveFocusView();
        await t.pump();
        grow.last!.requestBounds(const Rect.fromLTWH(100, 100, 300, 900));
        expect(c.page.node('g')!.bounds!.height, 900);
      },
    );

    testWidgets(
      'a box that keeps its size is fitted, and refitted when the area changes',
      (t) async {
        await pump(t);
        await enter(t, 'd');
        Rect onScreen() {
          final v = key.currentState!.view!;
          return Rect.fromPoints(
            v.toScreen(const Offset(100, 400)),
            v.toScreen(const Offset(300, 500)),
          );
        }

        expect(onScreen().center.dx, closeTo(area(t).width / 2, 1));
        expect(key.currentState!.view!.scale, greaterThan(1));
        final before = onScreen().width;
        await pump(t, controller: c, size: const Size(500, 800));
        expect(onScreen().width, lessThan(before));
        expect(onScreen().right, lessThanOrEqualTo(500));
        expect(c.page.node('d')!.bounds, const Bounds(100, 400, 200, 100));
      },
    );

    testWidgets(
      'a read-only page shows the read-only view and can be left with Escape',
      (t) async {
        await pump(t);
        await enter(t, 'a');
        c.readOnly = true;
        await t.pump();
        expect(c.focusViewId, 'a');
        expect(find.text('view alpha'), findsOneWidget);
        key.currentState!.focusCanvas();
        await escape(t);
        expect(c.focusViewId, isNull);
        expect(
          c.enterFocusView('a'),
          isTrue,
          reason: 'entering works on a read-only page too',
        );
      },
    );
  });

  group('what ends it', () {
    testWidgets('the strip\'s button; the draft and the caret stay', (t) async {
      final s = await typing(t);
      await t.tap(
        find.byKey(const ValueKey('leave-focus-view')),
        kind: PointerDeviceKind.mouse,
      );
      await t.pump();
      expect(c.focusViewId, isNull);
      expect(stateOf(t, 'a'), same(s));
      expect(s.text.text, 'typed');
      expect(
        t
            .widget<EditableText>(
              find.descendant(
                of: boxOf('a'),
                matching: find.byType(EditableText),
              ),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
    });

    testWidgets(
      'F11 and Escape; the first Escape keeps the editor, the next leaves it',
      (t) async {
        final s = await typing(t);
        await f11(t);
        expect(c.focusViewId, isNull);
        await f11(t);
        expect(c.focusViewId, 'a');
        await escape(t);
        expect(c.focusViewId, isNull);
        expect(c.editingId, 'a');
        expect(s.text.text, 'typed');
        await escape(t);
        expect(c.editingId, isNull);
      },
    );

    testWidgets('Escape closes the find bar first', (t) async {
      await pump(t);
      await enter(t, 'a');
      key.currentState!.openFind();
      await t.pump();
      await escape(t);
      expect(key.currentState!.isFindOpen, isFalse);
      expect(c.focusViewId, 'a');
      await escape(t);
      expect(c.focusViewId, isNull);
    });

    testWidgets('the box deleted, and Undo bringing it back, end it once', (
      t,
    ) async {
      await pump(t);
      await enter(t, 'a');
      c.delete('a');
      await t.pump();
      expect(c.focusViewId, isNull);
      expect(strip, findsNothing);
      c.undo();
      await t.pump();
      expect(c.page.node('a'), isNotNull);
      expect(c.focusViewId, isNull);
    });

    testWidgets('an Undo that removes the box', (t) async {
      await pump(t);
      c.insertBox(tbox('n', 'test.draft', at, 'new'));
      await t.pump();
      await enter(t, 'n');
      c.undo();
      await t.pump();
      expect(c.page.node('n'), isNull);
      expect(c.focusViewId, isNull);
    });

    testWidgets('an Undo or Redo of another box; one of this box doesn\'t', (
      t,
    ) async {
      await pump(t);
      moveBox('b', const Bounds(520, 120, 300, 160));
      await enter(t, 'a');
      c.undo();
      expect(c.focusViewId, isNull);
      expect(c.page.node('b')!.bounds, beside);
      await enter(t, 'a');
      c.redo();
      expect(c.focusViewId, isNull);
      moveBox('a', const Bounds(90, 90, 300, 160));
      await enter(t, 'a');
      c.undo();
      expect(c.focusViewId, 'a');
      expect(c.page.node('a')!.bounds, at);
    });

    testWidgets('another box selected or edited; the typed text stays', (
      t,
    ) async {
      final s = await typing(t);
      c.select(null);
      expect(c.focusViewId, 'a', reason: 'selecting nothing keeps it');
      expect(c.selectedId, 'a');
      c.select('b');
      await t.pump();
      expect(c.focusViewId, isNull);
      expect(c.selectedId, 'b');
      expect(s.text.text, 'typed');
      await enter(t, 'a');
      c.setEditing('b', true);
      expect(c.focusViewId, isNull);
      expect(c.editingId, 'b');
    });

    testWidgets('a box added by the user; one a steward adds doesn\'t', (
      t,
    ) async {
      final s = await typing(t);
      c.insertBox(tbox('n1', 'test.draft', at, 'steward'));
      await t.pump();
      expect(c.focusViewId, 'a');
      c.insertBox(tbox('n2', 'test.draft', at, 'mine'), autofocus: true);
      expect(c.focusViewId, isNull);
      await t.pump();
      expect(s.text.text, 'typed');
      await enter(t, 'a');
      c.createBoxAt(const Bounds(10, 10, 200, 40));
      expect(c.focusViewId, isNull);
      await t.pump();
      await enter(t, 'a');
      c.insertBoxes([tbox('n3', 'test.draft', at, 'several')]);
      expect(c.focusViewId, isNull);
    });

    testWidgets(
      'a find step or a reveal in another box; one in this box doesn\'t',
      (t) async {
        await pump(t);
        final requests = ValueNotifier<FindRequest?>(null);
        addTearDown(requests.dispose);
        await enter(t, 'a');
        key.currentState!.openFind();
        await t.pump();
        final view = key.currentState!.view;
        Future<void> look(String text) async {
          await t.enterText(find.byKey(const ValueKey('find-field')), text);
          for (var i = 0; i < 5; i++) {
            await t.pump(const Duration(milliseconds: 100));
          }
        }

        await look('alpha');
        expect(c.focusViewId, 'a');
        expect(key.currentState!.view, view);
        await look('bravo');
        expect(c.focusViewId, isNull);
        expect(strip, findsNothing);
      },
    );

    testWidgets('an outside change to this box or another doesn\'t', (t) async {
      final s = await typing(t);
      c.applyExternal(
        c.page.replaceNode(tbox('b', 'test.draft', beside, 'other')),
      );
      await t.pump();
      c.applyExternal(
        c.page.replaceNode(
          tbox('a', 'test.draft', const Bounds(0, 0, 200, 200), 'moved'),
        ),
      );
      await t.pump();
      expect(c.focusViewId, 'a');
      expect(stateOf(t, 'a'), same(s));
      expect(s.text.text, 'typed');
    });

    testWidgets('the box deleted by sync with nothing typed', (t) async {
      await pump(t);
      await enter(t, 'a');
      c.applyExternal(c.page.removeNode('a'), save: false);
      await t.pump();
      expect(c.focusViewId, isNull);
      expect(c.page.node('a'), isNull);
      expect(saved, isEmpty);
    });

    testWidgets(
      'not the box deleted by sync while it holds a draft: it is kept with the text and flagged',
      (t) async {
        final s = await typing(t);
        final theirs = c.page
            .removeNode('a')
            .replaceNode(tbox('b', 'test.draft', beside, 'synced'));
        c.applyExternal(theirs, save: false);
        expect(textOf('a'), 'typed');
        expect(
          (c.page.node('a')! as BoxRecord).conflicts.single.deleted,
          isTrue,
        );
        expect(
          textOf('b'),
          'synced',
          reason: 'the rest of the incoming page is taken',
        );
        expect(c.focusViewId, 'a');
        expect(saved, hasLength(1), reason: 'only the merged page is told');
        expect(identical(saved.single, c.page), isTrue);
        await t.pump();
        expect(
          saved,
          hasLength(2),
          reason: 'and once more, after the notebook has marked the tab',
        );
        expect(identical(saved.last, c.page), isTrue);
        expect(stateOf(t, 'a'), same(s));
      },
    );

    testWidgets('the type disallowed: the draft is committed first', (t) async {
      await typing(t);
      c.addListener(
        () => c.disallowedTypes = {'test.draft'},
      ); // the notebook does this at every change
      c.disallowedTypes = {'test.draft'};
      await t.pump();
      expect(c.focusViewId, isNull);
      expect(textOf('a'), 'typed');
      expect(c.disallowedTypes, {'test.draft'});
      expect(c.enterFocusView('a'), isFalse);
      // The other way round is not a commit: another type goes.
      c.disallowedTypes = const {};
    });

    testWidgets('the module switched off', (t) async {
      await pump(t);
      await enter(t, 'a');
      modules.codecs.setEnabled('test.draft', false);
      moveBox('a', beside); // the next notice
      expect(c.focusViewId, isNull);
      expect(c.canFocusView('a'), isFalse);
    });

    testWidgets('another page; the canvas of that page is the normal one', (
      t,
    ) async {
      await pump(t);
      await enter(t, 'a');
      final other = CanvasController(tpage([draftB], id: 'q'), modules);
      await pump(t, controller: other);
      expect(strip, findsNothing);
      expect(boxOf('b'), findsOneWidget);
      expect(
        t.widget<BoxHost>(boxOf('b')).presentation,
        BoxPresentation.normal,
      );
    });

    testWidgets('not Keep both: it stays on the box that was shown', (t) async {
      final other = tbox('a', 'test.draft', at, 'theirs');
      await pump(
        t,
        nodes: [
          draftA.withConflict(BoxConflict.other(node: other.toRaw(), at: 1)),
          draftB,
        ],
      );
      await enter(t, 'a');
      c.resolveKeepBoth('a');
      await t.pump();
      expect(c.page.nodes, hasLength(3));
      expect(c.focusViewId, 'a');
    });
  });

  group('while it is on', () {
    testWidgets('a draft is committed as usual', (t) async {
      final s = await typing(t);
      c.commitOpenEditors();
      await t.pump();
      expect(textOf('a'), 'typed');
      expect(saved, hasLength(1));
      expect(stateOf(t, 'a'), same(s));
    });

    testWidgets('a box knows whether another one is shown in its place', (t) async {
      final growing = tbox('g', 'test.grow', const Bounds(100, 600, 200, 100), 'g');
      await pump(t, nodes: [draftA, draftB, growing]);
      expect(grow.last!.hidden, isFalse);
      await enter(t, 'a');
      expect(grow.last!.hidden, isTrue);
      await enter(t, 'g');
      expect(grow.last!.hidden, isFalse);
      await enter(t, 'b');
      expect(grow.last!.hidden, isTrue);
      c.leaveFocusView();
      await t.pump();
      expect(grow.last!.hidden, isFalse);
    });

    testWidgets('a box shown again is drawn in full', (t) async {
      await pump(t);
      c.select('a');
      await t.pump();
      Future<List<int>> drawn() async => (await t.runAsync(() async {
        final image = await captureImage(boxOf('d').evaluate().single);
        final bytes = await image.toByteData();
        image.dispose();
        return bytes!.buffer.asUint8List();
      }))!;
      final before = await drawn();
      expect(before.toSet().length, greaterThan(1), reason: 'the control: something is drawn');
      await enter(t, 'a');
      c.leaveFocusView();
      c.select('a');
      await t.pump();
      expect(listEquals(await drawn(), before), isTrue);
    });

    testWidgets('a click still waiting on a box that is then hidden doesn\'t select it', (t) async {
      await pump(t);
      await t.tapAt(t.getCenter(boxOf('d')));
      await enter(t, 'a');
      await t.pump();
      expect(c.focusViewId, 'a');
      expect(c.selectedId, 'a');
    });

    testWidgets('a hidden box that gets the focus late isn\'t the one edited', (t) async {
      await pump(t);
      expect(c.enterFocusView('a'), isTrue);
      t.widget<EditableText>(
        find.descendant(of: fieldOf('b'), matching: find.byType(EditableText, skipOffstage: false), skipOffstage: false),
      ).focusNode.requestFocus();
      await t.pump();
      await t.pump();
      expect(c.editingId, isNot('b'));
      expect(c.focusViewId, 'a');
    });

    testWidgets('the hidden boxes take no focus, pointer or semantics', (
      t,
    ) async {
      final semantics = t.ensureSemantics();
      await pump(t);
      await enter(t, 'a');
      expect(find.byType(_Draft), findsOneWidget);
      expect(find.byType(_Draft, skipOffstage: false), findsNWidgets(2));
      expect(find.semantics.byValue('bravo'), findsNothing);
      for (var i = 0; i < 12; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        final focus = FocusManager.instance.primaryFocus?.context;
        expect(
          focus?.findAncestorWidgetOfExactType<BoxHost>()?.node.id,
          isNot('b'),
        );
      }
      final other = stateOf(t, 'b');
      final box = other.context.findRenderObject()! as RenderBox;
      expect(box.hasSize, isTrue);
      await t.tapAt(area(t).center);
      await t.pump();
      expect(c.editingId, isNot('b'));
      expect(c.focusViewId, 'a');
      c.leaveFocusView();
      await t.pump();
      expect(find.semantics.byValue('bravo'), findsOne, reason: 'read again once shown');
      semantics.dispose();
    });

    testWidgets(
      'zoom, Fit all and panning do nothing in a box that fills the area',
      (t) async {
        await pump(t);
        await enter(t, 'a');
        final view = key.currentState!.view;
        final canvas = key.currentState!;
        for (final id in [
          CanvasCommands.zoomIn,
          CanvasCommands.zoomOut,
          CanvasCommands.zoomReset,
          CanvasCommands.fitAll,
        ]) {
          expect(canvas.commands[id]!.enabled, isFalse, reason: id);
        }
        canvas
          ..zoomBy(2)
          ..fitAll();
        await t.sendEventToBinding(
          PointerScrollEvent(
            position: area(t).center,
            scrollDelta: const Offset(0, 80),
          ),
        );
        await t.pump();
        expect(canvas.view, view);
        expect(t.getRect(find.byType(_Draft)), area(t));
        await enterScale(t, c);
        final fitted = canvas.view;
        canvas.zoomBy(0.8);
        await t.pump();
        expect(
          canvas.view,
          isNot(fitted),
          reason: 'zoom is free in a box that keeps its size',
        );
        canvas.fitAll();
        await t.pump();
        expect(canvas.view, fitted, reason: 'Fit all fits the box again');
      },
    );

    testWidgets('a notice that comes during a stroke in a scaled box fits the view only after it', (t) async {
      await pump(t, chrome: true);
      await enter(t, 'd');
      tools.select(pen);
      await t.pump();
      final canvas = key.currentState!;
      final before = canvas.view;
      final g = await t.startGesture(area(t).center, kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(pen.started, 1);
      await pump(
        t,
        chrome: true,
        notices: const [SizedBox(height: 200, child: Text('save trouble'))],
        controller: c,
      );
      expect(canvas.view, before, reason: 'the ink stays under the pointer');
      await g.moveBy(const Offset(5, 5));
      await t.pump();
      expect(canvas.view, before);
      await g.up();
      await t.pump();
      final after = canvas.view;
      expect(after, isNot(before));
      canvas.fitAll();
      await t.pump();
      expect(canvas.view, after, reason: 'it was fitted to the smaller area');
    });

    testWidgets('a tool held at the edge of a box that fills the area doesn\'t pan', (t) async {
      await pump(t, nodes: [tbox('g', 'test.grow', at, 'x')]);
      await enter(t, 'g');
      tools.select(grow.trace);
      await t.pump();
      final g = await t.startGesture(area(t).center, kind: PointerDeviceKind.mouse);
      final edge = area(t).bottomRight - const Offset(4, 4);
      await g.moveTo(edge);
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(grow.trace.at, isNotEmpty);
      final there = const Offset(100, 100) + (edge - area(t).topLeft);
      expect(grow.trace.at.last, within(distance: 0.01, from: there));
      await g.up();
      await t.pump();
    });

    testWidgets('a notice stays, and one that comes or goes moves nothing', (t) async {
      final s = await typing(t);
      final full = area(t);
      for (final notices in [
        const <Widget>[SizedBox(height: 40, child: Text('save trouble'))],
        const <Widget>[SizedBox(height: 40, child: Text('save trouble')), SizedBox(height: 30, child: Text('read only'))],
        const <Widget>[],
      ]) {
        await pump(t, chrome: true, notices: notices, controller: c);
        expect(find.text('save trouble'), notices.isEmpty ? findsNothing : findsOneWidget);
        expect(find.text('read only'), notices.length == 2 ? findsOneWidget : findsNothing);
        expect(find.byKey(const ValueKey('header')), findsNothing);
        expect(area(t).top, full.top + [0, 40, 70][notices.length]);
        expect(stateOf(t, 'a'), same(s));
        expect(s.text.text, 'typed');
        expect(t.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
        expect(textOf('a'), 'alpha');
      }
    });

    testWidgets('a background click and a multi-select click do nothing', (
      t,
    ) async {
      await pump(t);
      await enter(t, 'd');
      final n = c.page.nodes.length;
      final out = area(t).topLeft + const Offset(4, 4);
      await t.tapAt(out, kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.tapAt(area(t).center, kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(c.page.nodes, hasLength(n));
      expect(c.focusViewId, 'd');
      expect(c.selectedId, 'd');
      expect(c.multiSelection, isEmpty);
      expect(c.canToggleMulti('b'), isFalse);
    });

    testWidgets(
      'only the box\'s own tools work: another turns to Select, and a stylus picks none',
      (t) async {
        await pump(t);
        tools.select(pen);
        await t.pump();
        await enter(t, 'a');
        expect(tools.active, isNull);
        expect(key.currentState!.commands['test.pen']!.enabled, isFalse);
        tools.select(pen);
        expect(tools.active, isNull);
        final g = await t.startGesture(
          area(t).center,
          kind: PointerDeviceKind.stylus,
        );
        await g.moveBy(const Offset(30, 30));
        await g.up();
        await t.pump();
        expect(pen.started, 0);
        await enterScale(t, c);
        expect(key.currentState!.commands['test.pen']!.enabled, isTrue);
        final d = await t.startGesture(
          area(t).center,
          kind: PointerDeviceKind.stylus,
        );
        await d.moveBy(const Offset(30, 30));
        await d.up();
        await t.pump();
        expect(pen.started, 1);
      },
    );

    testWidgets(
      'the context menu is the shown box\'s wherever it opens, and leaves Focus view',
      (t) async {
        await pump(t);
        await enter(t, 'd');
        await t.tapAt(
          area(t).topLeft + const Offset(4, 4),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await t.pump();
        await t.pump();
        expect(
          find.byKey(const ValueKey('context-canvas.delete')),
          findsOneWidget,
        );
        final entry = find.byKey(const ValueKey('context-canvas.focusView'));
        expect(
          find.descendant(of: entry, matching: find.text('Leave Focus view')),
          findsOneWidget,
        );
        await t.tap(entry);
        await t.pumpAndSettle();
        expect(c.focusViewId, isNull);
      },
    );

    testWidgets(
      'the header, footer and panel are offstage, take no focus and keep what was typed',
      (t) async {
        await pump(t, chrome: true);
        for (final id in ['header', 'footer', 'panel']) {
          await t.enterText(find.byKey(ValueKey(id)), 'half $id');
        }
        final small = area(t);
        await enter(t, 'a');
        for (final id in ['header', 'footer', 'panel']) {
          expect(find.byKey(ValueKey(id)), findsNothing);
        }
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<BoxHost>()
              ?.node
              .id,
          isNot('b'),
        );
        expect(area(t).width, greaterThan(small.width));
        expect(t.getRect(find.byType(_Draft)), area(t));
        c.leaveFocusView();
        await t.pump();
        for (final id in ['header', 'footer', 'panel']) {
          expect(find.text('half $id'), findsOneWidget);
        }
        expect(area(t), small);
      },
    );
  });

  group('the command', () {
    testWidgets('needs exactly one box this device can run', (t) async {
      await pump(t);
      Command cmd() => key.currentState!.commands[CanvasCommands.focusView]!;
      expect(cmd().enabled, isFalse, reason: 'nothing is selected');
      c.select('u');
      expect(cmd().enabled, isFalse, reason: 'no module runs it');
      c.select('a');
      expect(cmd().enabled, isTrue);
      expect(cmd().checked, isFalse);
      c.toggleMulti('b');
      expect(c.multiSelection, hasLength(2));
      expect(cmd().enabled, isFalse, reason: 'several boxes');
      c.select('a');
      c.disallowedTypes = {'test.draft'};
      expect(cmd().enabled, isFalse, reason: 'not allowed here');
      c.disallowedTypes = const {};
      cmd().run();
      await t.pump();
      expect(c.focusViewId, 'a');
      expect(cmd().checked, isTrue);
    });

    testWidgets('is in a read-only page\'s context menu for a box, and enters and leaves', (t) async {
      await pump(t);
      c.readOnly = true;
      await t.pump();
      final entry = find.byKey(const ValueKey('context-canvas.focusView'));
      Future<void> menuAt(Offset p) async {
        await t.tapAt(p, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
        await t.pump();
        await t.pump();
      }

      Offset on(Offset p) => area(t).topLeft + key.currentState!.view!.toScreen(p);
      await menuAt(on(const Offset(450, 350)));
      expect(find.byKey(const ValueKey('context-canvas.fitAll')), findsOneWidget);
      expect(entry, findsNothing, reason: 'the empty page has no box to show');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await menuAt(on(const Offset(510, 410)));
      expect(t.widget<GestureDetector>(entry).onTap, isNull, reason: 'no module runs this box');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      final page = c.page;
      await menuAt(on(const Offset(110, 410)));
      await t.tap(entry);
      await t.pumpAndSettle();
      expect(c.focusViewId, 'd');
      await menuAt(area(t).center);
      expect(find.descendant(of: entry, matching: find.text('Leave Focus view')), findsOneWidget);
      await t.tap(entry);
      await t.pumpAndSettle();
      expect(c.focusViewId, isNull);
      expect(identical(c.page, page), isTrue);
      expect(saved, isEmpty);
    });

    testWidgets('is in the box\'s context menu and enters', (t) async {
      await pump(t);
      final v = key.currentState!.view!;
      await t.tapAt(
        area(t).topLeft + v.toScreen(const Offset(110, 410)),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await t.pump();
      await t.pump();
      final entry = find.byKey(const ValueKey('context-canvas.focusView'));
      expect(
        find.descendant(of: entry, matching: find.text('Focus view')),
        findsOneWidget,
      );
      await t.tap(entry);
      await t.pumpAndSettle();
      expect(c.focusViewId, 'd');
    });
  });

  group('Delete and Backspace', () {
    for (final id in ['a', 'd']) {
      testWidgets(
        'on the canvas never remove the box shown ($id); after Focus view they do',
        (t) async {
          await pump(t);
          for (final k in [
            LogicalKeyboardKey.delete,
            LogicalKeyboardKey.backspace,
          ]) {
            await enter(t, id);
            final page = c.page;
            key.currentState!.focusCanvas();
            await t.pump();
            await t.sendKeyDownEvent(k);
            await t.sendKeyRepeatEvent(k);
            await t.sendKeyUpEvent(k);
            await t.pump();
            expect(identical(c.page, page), isTrue, reason: k.keyLabel);
            expect(c.canUndo, isFalse, reason: k.keyLabel);
            expect(c.focusViewId, id);
            c.leaveFocusView();
            await t.pump();
            await t.sendKeyEvent(k);
            await t.pump();
            expect(c.page.node(id), isNull, reason: k.keyLabel);
            c.undo();
            await t.pump();
          }
        },
      );
    }

    testWidgets('on a button beside the box don\'t either', (t) async {
      final button = FocusNode();
      addTearDown(button.dispose);
      await pump(
        t,
        notices: [
          TextButton(
            focusNode: button,
            onPressed: () {},
            child: const Text('Try again'),
          ),
        ],
      );
      await enter(t, 'a');
      button.requestFocus();
      await t.pump();
      expect(button.hasPrimaryFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.sendKeyEvent(LogicalKeyboardKey.backspace);
      await t.pump();
      expect(c.page.node('a'), isNotNull);
      expect(c.canUndo, isFalse);
    });

    testWidgets('leave the command itself on for the menus and the toolbar', (
      t,
    ) async {
      await pump(t);
      await enter(t, 'a');
      final delete = key.currentState!.commands[CanvasCommands.delete]!;
      expect(delete.enabled, isTrue);
      expect(await delete.run(), isTrue);
      await t.pump();
      expect(c.page.node('a'), isNull);
      expect(c.focusViewId, isNull);
    });
  });
}

/// Moves Focus view to the drawing.
Future<void> enterScale(WidgetTester t, CanvasController c) async {
  c.leaveFocusView();
  await t.pump();
  expect(c.enterFocusView('d'), isTrue);
  await t.pump();
  await t.pump();
}
