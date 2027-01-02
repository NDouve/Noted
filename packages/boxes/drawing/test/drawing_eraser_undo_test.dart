// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Undo and redo of one eraser drag over several drawing boxes.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Ctx implements ToolContext {
  _Ctx(this.controller);
  @override
  final CanvasController controller;
  @override
  double get scale => 1;
  @override
  Brightness get brightness => Brightness.light;
  @override
  NotedColors get colors => NotedColors.light;
  @override
  void repaintOverlay() {}
}

ToolPointer _at(double x, double y) =>
    ToolPointer(position: Offset(x, y), kind: PointerDeviceKind.mouse, time: Duration.zero);

Stroke _line(String id, double y) =>
    Stroke(id: id, points: Float64List.fromList([10, y, 0.5, 0, 190, y, 0.5, 10]));

void main() {
  const codec = DrawingCodec();
  late CanvasController c;
  late DrawingModule drawing;
  late List<bool> refused;

  /// Boxes 200 x 100 below each other from (100, 100), [apart], each with a
  /// line at every y given.
  void setup(Map<String, List<double>> boxes, {double apart = 200}) {
    drawing = DrawingModule();
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final (i, MapEntry(key: id, value: ys)) in boxes.entries.indexed) {
      final box = createBox(codec, Bounds(100, 100 + i * apart, 200, 100)).withId(id);
      page = page.insertNode(
        commitBox(box, codec, DrawingData(strokes: [for (final y in ys) _line('$id-${y.toInt()}', y)])),
      );
    }
    refused = [];
    c = CanvasController(page, ModuleRegistry()..register(drawing))..onHistoryRefused = refused.add;
  }

  /// The ids of the strokes of every box on the page, bottom box first.
  Map<String, List<String>> ink() => {
    for (final n in c.page.nodes)
      n.id: [for (final s in codec.decode((n as BoxRecord).data!.decode(), 1).strokes) s.id],
  };

  /// Drags the eraser down x = 200 from [from] to [to]; [during] runs before
  /// the drag ends.
  void erase(double from, double to, {void Function()? during}) {
    c.beginToolMark();
    final s = drawing.eraser.start(_Ctx(c), _at(200, from))!;
    c.beginToolSession();
    s.update(_at(200, to));
    during?.call();
    s.end();
    c.endToolSession();
  }

  test('two boxes that keep strokes: one Undo and one Redo', () {
    setup({'a': [20, 90], 'b': [20, 90]});
    final before = ink();
    erase(180, 330); // a's lower line and b's upper one
    final after = ink();
    expect(after, {'a': ['a-20'], 'b': ['b-90']});
    c.undo();
    expect(ink(), before);
    expect(c.canUndo, isFalse, reason: 'recorded once');
    c.redo();
    expect(ink(), after);
    expect(c.canRedo, isFalse);
    c.undo();
    expect(ink(), before);
    expect(refused, isEmpty);
  });

  test('one of them changed elsewhere during the drag: its part is refused, the other restored', () {
    setup({'a': [20, 90], 'b': [20, 90]});
    erase(180, 330, during: () {
      final a = c.page.node('a')! as BoxRecord;
      final data = codec.decode(a.data!.decode(), 1);
      c.applyExternal(
        c.page.replaceNode(commitBox(a, codec, data.copyWith(strokes: [...data.strokes, _line('m', 50)]))),
      );
    });
    c.undo();
    expect(refused, [false], reason: 'a-90 may be erased there too');
    expect(ink(), {'a': ['a-20', 'm'], 'b': ['b-90']});
    c.undo();
    expect(ink(), {'a': ['a-20', 'm'], 'b': ['b-20', 'b-90']});
    expect(c.canUndo, isFalse);
    c.redo();
    expect(ink(), {'a': ['a-20', 'm'], 'b': ['b-90']});
    expect(refused, [false]);
  });

  /// One drag that left [after], from [before]: one Undo and one Redo.
  void oneStep(NotedPage before, {void Function()? between}) {
    final after = c.page;
    between?.call();
    c.undo();
    expect([for (final n in c.page.nodes) n.id], [for (final n in before.nodes) n.id]);
    // Its own revision apart, the page is what it was; a box put back is the same bytes.
    for (final n in before.nodes) {
      final now = c.page.node(n.id)!;
      after.node(n.id) == null ? expect(now.toRaw(), n.toRaw()) : expect(now.bounds, n.bounds);
    }
    expect(c.canUndo, isFalse, reason: 'recorded once');
    c.redo();
    expect([for (final n in c.page.nodes) n.id], [for (final n in after.nodes) n.id]);
    expect(c.canRedo, isFalse);
    c.undo();
    expect([for (final n in c.page.nodes) n.id], [for (final n in before.nodes) n.id]);
    expect(refused, isEmpty);
  }

  test('two boxes, one emptied', () {
    setup({'a': [20, 90], 'b': [20]});
    final before = c.page, was = ink();
    erase(180, 330);
    expect(ink(), {'a': ['a-20']});
    oneStep(before);
    expect(ink(), was);
  });

  test('one box emptied between two kept', () {
    setup({'a': [20, 90], 'b': [50], 'c': [20, 90]});
    final before = c.page, was = ink();
    erase(180, 530);
    expect(ink(), {'a': ['a-20'], 'c': ['c-90']});
    oneStep(before);
    expect(ink(), was);
  });

  test('all emptied: back in place, in order, in their layout, with label and unknown fields', () {
    setup({'a': [20], 'x': [20], 'b': [20], 'c': [20]});
    c.applyExternal(c.page.replaceNode((c.page.node('x')! as BoxRecord).withBounds(const Bounds(900, 0, 50, 50))));
    var b = c.page.node('b')! as BoxRecord;
    final data = b.data!.text;
    b = b.withContent(
      data: RawJson.trusted('${data.substring(0, data.length - 1)},"later":[1, 2]}'),
      dataVersion: 1,
      snapshotText: '',
      newRev: 'r-later',
    ).withRawLabel(const RawJson.trusted('"DIGEST"'));
    // A key of the record that nothing here knows, in a box that goes.
    final kept = c.page.node('c')! as BoxRecord;
    final fields = kept.fields.set('later', const RawJson.trusted('{"a":[1, 2]}'));
    c.applyExternal(c.page.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!));
    // A group of another JSON Canvas app around them.
    final group = ForeignNode.read(
      const RawJson.trusted('{"id":"g","type":"group","x":80,"y":80,"width":400,"height":900,"label":"both"}'),
      fallbackId: 'g',
    );
    c.applyExternal(c.page.replaceNode(b).insertNode(group, 0));
    final before = c.page;
    expect(before.node('c')!.toRaw().text, contains('"later":{"a":[1, 2]}'));
    erase(110, 1100);
    // A box with a field this version doesn't know is not empty: it stays.
    expect([for (final n in c.page.nodes) n.id], ['g', 'x', 'b']);
    oneStep(before);
  });

  test('a new stroke after Undo ends Redo; the drag stays undone', () {
    setup({'a': [20], 'b': [20]});
    erase(110, 330);
    c.undo();
    c.beginToolMark();
    final s = drawing.pen.start(_Ctx(c), _at(120, 150))!;
    c.beginToolSession();
    s.update(_at(150, 160));
    s.end();
    c.endToolSession();
    expect(c.canRedo, isFalse);
    c.redo();
    expect(ink()['a'], hasLength(2));
    expect(ink()['b'], ['b-20']);
  });

  test('a cancelled drag keeps what it erased, as one step', () {
    setup({'a': [20], 'b': [20, 90]});
    final before = c.page;
    c.beginToolMark();
    final s = drawing.eraser.start(_Ctx(c), _at(200, 110))!;
    c.beginToolSession();
    s.update(_at(200, 330));
    s.cancel();
    c.endToolSession();
    expect(ink(), {'b': ['b-90']});
    oneStep(before);
  });

  group('during the drag', () {
    // Boxes a and c are emptied, b is what [during] is about.
    void run(void Function(BoxRecord b) during, {bool kept = true}) {
      setup({'a': [20], 'b': [20], 'c': [20]});
      erase(110, 530, during: () => during(c.page.node('b')! as BoxRecord));
      expect([for (final n in c.page.nodes) n.id], [if (kept) 'b']);
    }

    // The first press says so and drops b's part (0204); the next one puts the
    // others back, around b as it is.
    void othersComeBack({bool there = true}) {
      final b = c.page.node('b')?.toRaw();
      c.undo();
      expect(refused, [false]);
      expect([for (final n in c.page.nodes) n.id], [if (there) 'b']);
      c.undo();
      expect(refused, [false]);
      expect([for (final n in c.page.nodes) n.id], ['a', if (there) 'b', 'c']);
      expect(c.page.node('b')?.toRaw(), b);
      expect(c.canUndo, isFalse);
      c.redo();
      expect([for (final n in c.page.nodes) n.id], [if (there) 'b']);
      expect(c.page.node('b')?.toRaw(), b);
    }

    test('sync removes it', () {
      run((_) => c.applyExternal(c.page.removeNode('b')), kept: false);
      othersComeBack(there: false);
    });

    test('sync seals it', () {
      run((b) => c.applyExternal(c.page.replaceNode(b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')))));
      othersComeBack();
    });

    test('sync brings a newer version of it', () {
      run((b) => c.applyExternal(c.page.replaceNode(b.withContent(
        data: const RawJson.trusted('{"later":[1, 2]}'), dataVersion: 2, snapshotText: '', newRev: 'r-newer'))));
      othersComeBack();
    });

    test('sync records another version of it: the box is kept, and its strokes come back', () {
      run((b) => c.applyExternal(c.page.replaceNode(b.withConflict(BoxConflict.deleted(at: 1)))));
      c.undo();
      expect(refused, isEmpty, reason: 'its content is as this drag left it');
      expect(ink(), {'a': ['a-20'], 'b': ['b-20'], 'c': ['c-20']});
      expect((c.page.node('b')! as BoxRecord).hasRecordedConflicts, isTrue);
      expect(c.canUndo, isFalse);
    });

    test('the type is disallowed: nothing is deleted, and Undo waits until it is allowed', () {
      setup({'a': [20], 'b': [20]});
      erase(110, 330, during: () => c.disallowedTypes = {codec.typeId});
      expect(ink(), {'a': <String>[], 'b': <String>[]});
      expect(c.canUndo, isFalse);
      c.disallowedTypes = const {};
      c.undo();
      expect(ink(), {'a': ['a-20'], 'b': ['b-20']});
      expect(c.canUndo, isFalse);
    });
  });

  // What another device does to a box in the middle of the drag that empties it.
  // Ink erased before its drawing changed there, and not in it, may be erased
  // there too: that part is refused (0204).
  group('during the drag, a box changed elsewhere keeps the change and gets its own ink back:', () {
    BoxRecord a() => c.page.node('a')! as BoxRecord;
    DrawingData data() => codec.decode(a().data!.decode(), 1);
    void put(BoxRecord b) => c.applyExternal(c.page.replaceNode(b));
    final changes = <String, void Function()>{
      'moved': () => put(a().withBounds(const Bounds(120, 130, 200, 100))),
      'resized': () => put(a().withBounds(const Bounds(100, 100, 300, 60))),
      'a stroke added': () => put(commitBox(a(), codec, data().copyWith(strokes: [...data().strokes, _line('m', 95)]))),
      'reordered': () => c.applyExternal(c.page.moveNode('a', 1)),
      'an unknown field': () {
        final fields = a().fields.set('later', const RawJson.trusted('[1, 2]'));
        put(BoxRecord.tryRead(fields, fields.toRaw())!);
      },
      // The other device has every stroke still, one of them in another color.
      'a stroke changed': () => put(
        commitBox(a(), codec, DrawingData(strokes: [
          for (final y in [20.0, 50.0])
            Stroke(id: 'a-${y.toInt()}', points: _line('', y).points, color: 0xFF123456),
        ])),
      ),
    };
    changes.forEach((what, change) {
      for (final when in ['before the first erased stroke', 'between two', 'after the last']) {
        test('$what $when', () {
          setup({'a': [20, 50], 'b': [20]});
          c.beginToolMark();
          final s = drawing.eraser.start(_Ctx(c), _at(200, 80))!;
          c.beginToolSession();
          if (when == 'before the first erased stroke') change();
          s.update(_at(200, 135));
          if (when == 'between two') change();
          s.update(_at(200, 330));
          if (when == 'after the last') change();
          final during = c.page;
          s.end();
          c.endToolSession();
          final left = ink()['a'] ?? const [];
          final inDoubt = {
            if (what == 'a stroke added' && when != 'before the first erased stroke') 'a-20',
            if (what == 'a stroke added' && when == 'after the last') 'a-50',
          };
          if (inDoubt.isNotEmpty) {
            c.undo();
            expect(refused, [false]);
            expect(ink()['a'], left);
            refused.clear();
          }
          c.undo();
          for (var again = 0; again < 2; again++) {
            expect(refused, isEmpty);
            expect(c.canUndo, isFalse);
            expect(ink()['a'], unorderedEquals({'a-20', 'a-50', if (what == 'a stroke added') 'm'}.difference(inDoubt)));
            expect(ink()['a']!.toSet(), hasLength(ink()['a']!.length), reason: 'each stroke once');
            expect(ink()['b'], ['b-20']);
            final box = a();
            switch (what) {
              case 'moved':
                expect(box.bounds, const Bounds(120, 130, 200, 100));
              case 'resized':
                expect(box.bounds, const Bounds(100, 100, 300, 60));
              case 'reordered':
                expect([for (final n in c.page.nodes) n.id], ['b', 'a']);
              case 'an unknown field':
                expect(box.fields['later']?.text, '[1, 2]');
              case 'a stroke changed' when when != 'after the last':
                expect({for (final s in data().strokes) s.color}, {0xFF123456});
              case 'a stroke changed':
                // Theirs came back over the erased ones: nothing of a is undone.
                expect(box.toRaw(), during.node('a')!.toRaw());
            }
            c.redo();
            expect(refused, isEmpty);
            expect(ink()['a'] ?? const [], left);
            expect(ink().containsKey('b'), isFalse);
            c.undo();
          }
        });
      }
    });
  });

  test('random outside changes during one drag, 500 seeds: Undo gives back all it erased but what is in doubt', () {
    var changed = 0, doubts = 0;
    for (var seed = 1; seed <= 500; seed++) {
      final r = math.Random(seed);
      setup({for (final id in ['a', 'b', 'c']) id: [for (final y in [20.0, 50.0, 80.0]) if (r.nextInt(3) > 0) y]}, apart: 210);
      final all = {for (final ids in ink().values) ...ids};
      // By box, the strokes there so far, and those erased before its drawing changed.
      final had = {for (final MapEntry(:key, :value) in ink().entries) key: value.toSet()};
      final inDoubt = <String>{};
      // Each box as another device last left it: place and size.
      final places = {for (final n in c.page.nodes) n.id: n.bounds};
      c.beginToolMark();
      final s = drawing.eraser.start(_Ctx(c), _at(200, 90))!;
      c.beginToolSession();
      for (var y = 90 + 30.0 * r.nextInt(5); y < 660; y += 30.0 * (1 + r.nextInt(6))) {
        s.update(_at(200, y));
        if (r.nextInt(3) == 0) continue;
        changed++;
        final b = c.page.nodes[r.nextInt(c.page.nodes.length)] as BoxRecord;
        switch (r.nextInt(4)) {
          case 0:
            c.applyExternal(c.page.replaceNode(b.withBounds(places[b.id] = Bounds(b.bounds.x + 10, b.bounds.y + 15, 200, 100))));
          case 1:
            c.applyExternal(c.page.replaceNode(b.withBounds(places[b.id] = Bounds(b.bounds.x, b.bounds.y, 230, 130))));
          case 2:
            final d = codec.decode(b.data!.decode(), 1), id = 'o$changed';
            c.applyExternal(c.page.replaceNode(commitBox(b, codec, d.copyWith(strokes: [...d.strokes, _line(id, 65)]))));
            inDoubt.addAll(had[b.id]!.difference({for (final s in d.strokes) s.id}));
            had[b.id]!.add(id);
            all.add(id);
          case 3:
            c.applyExternal(c.page.moveNode(b.id, r.nextInt(3)));
        }
      }
      final orderThen = order(c.page);
      s.end();
      c.endToolSession();
      final left = ink();
      if (inDoubt.isNotEmpty) {
        doubts++;
        c.undo();
        expect(refused, [false], reason: 'seed $seed');
        expect(ink(), left, reason: 'seed $seed');
        refused.clear();
      }
      c.undo();
      expect(c.canUndo, isFalse, reason: 'seed $seed');
      all.removeAll(inDoubt);
      for (var again = 0; again < 2; again++) {
        expect({for (final ids in ink().values) ...ids}, all, reason: 'seed $seed');
        expect([for (final ids in ink().values) ...ids], hasLength(all.length), reason: 'seed $seed');
        expect({for (final n in c.page.nodes) n.id: n.bounds}, places, reason: 'seed $seed');
        expect(order(c.page), orderThen, reason: 'seed $seed');
        if (!c.canRedo) break; // nothing was hit
        c.redo();
        expect(ink(), left, reason: 'seed $seed');
        c.undo();
      }
      expect(refused, isEmpty, reason: 'seed $seed');
    }
    expect(changed, greaterThan(1000));
    expect(doubts, greaterThan(50));
  });

  test('sealed, newer and conflicted boxes in the way', () {
    setup({'a': [20], 'sealed': [20], 'newer': [20], 'conflicted': [20], 'c': [20]});
    BoxRecord box(String id) => c.page.node(id)! as BoxRecord;
    c.applyExternal(
      c.page
          .replaceNode(box('sealed').withSeal(BoxSeal(rev: box('sealed').rev, at: 1, by: 'steward')))
          .replaceNode(box('newer').withContent(
            data: const RawJson.trusted('{"later":1}'), dataVersion: 2, snapshotText: '', newRev: 'r-newer'))
          .replaceNode(box('conflicted').withConflict(BoxConflict.deleted(at: 1))),
    );
    final before = c.page;
    erase(110, 1000);
    expect([for (final n in c.page.nodes) n.id], ['sealed', 'newer', 'conflicted']);
    expect(codec.decode(box('conflicted').data!.decode(), 1).strokes, isEmpty);
    expect(box('sealed').toRaw(), before.node('sealed')!.toRaw());
    expect(box('newer').toRaw(), before.node('newer')!.toRaw());
    oneStep(before);
  });

  test('after the drag another device changes one: brought back there, it stays theirs', () {
    setup({'a': [20], 'b': [20], 'c': [20]});
    final b = c.page.node('b')! as BoxRecord;
    erase(110, 530);
    final theirs = commitBox(b, codec, DrawingData(strokes: [_line('m', 60)]));
    c.applyExternal(c.page.insertNode(theirs));
    c.undo();
    expect(refused, [false]);
    expect(ink(), {'b': ['m']});
    c.undo();
    expect([for (final n in c.page.nodes) n.id], ['a', 'b', 'c']);
    expect(c.page.node('b')!.toRaw(), theirs.toRaw());
    // The same for Redo.
    final a = c.page.node('a')! as BoxRecord;
    c.applyExternal(c.page.replaceNode(commitBox(a, codec, DrawingData(strokes: [_line('a-20', 20), _line('n', 60)]))));
    c.redo();
    expect(refused, [false, true]);
    c.redo();
    expect(ink(), {'a': ['a-20', 'n'], 'b': ['m']});
  });

  test('the drawing in Focus view, emptied', () {
    setup({'a': [20], 'b': [20]});
    c.enterFocusView('a');
    expect(c.focusViewId, 'a');
    final before = c.page;
    erase(110, 330);
    expect(ink(), {'b': ['b-20']});
    expect(c.focusViewId, isNull);
    oneStep(before);
  });

  test('two pages one after the other: each has its own step', () {
    setup({'a': [20], 'b': [20]});
    final first = c, before = c.page;
    erase(110, 330);
    setup({'d': [20], 'e': [20]});
    final second = c.page;
    erase(110, 330);
    oneStep(second);
    c = first;
    oneStep(before);
  });

  group('on the canvas', () {
    Future<void> pump(WidgetTester t) async {
      final tools = CanvasToolSelection();
      addTearDown(tools.dispose);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: PageCanvas(controller: c, tools: tools)),
      ));
      await t.pump();
    }

    // The eraser end of a pen, over both boxes.
    Future<TestGesture> drag(WidgetTester t) async {
      final view = t.state<PageCanvasState>(find.byType(PageCanvas)).view!;
      final origin = t.getTopLeft(find.byType(PageCanvas)) + const Offset(0, CommandToolbar.height);
      Offset at(double y) => origin + view.toScreen(Offset(200, y));
      final g = await t.startGesture(at(110), kind: PointerDeviceKind.invertedStylus);
      await g.moveTo(at(330));
      await t.pump();
      return g;
    }

    testWidgets('the eraser end of a pen', (t) async {
      setup({'a': [20], 'b': [20]});
      final before = c.page;
      await pump(t);
      final g = await drag(t);
      await g.up();
      await t.pump();
      expect(c.page.nodes, isEmpty);
      oneStep(before);
      await t.pump();
    });

    testWidgets('the page turns read-only during the drag: one Undo when it can be changed again', (t) async {
      setup({'a': [20], 'b': [20, 90]});
      await pump(t);
      final g = await drag(t);
      c.readOnly = true;
      await t.pump();
      await g.up();
      expect(ink(), {'a': <String>[], 'b': ['b-90']}, reason: 'nothing is deleted on a read-only page');
      c.readOnly = false;
      await t.pump();
      c.undo();
      expect(ink(), {'a': ['a-20'], 'b': ['b-20', 'b-90']});
      expect(c.canUndo, isFalse);
      await t.pump();
    });

    testWidgets('and a change made elsewhere before that stays, its part refused', (t) async {
      setup({'a': [20], 'b': [20, 90]});
      await pump(t);
      final g = await drag(t);
      final b = c.page.node('b')! as BoxRecord;
      c.applyExternal(c.page.replaceNode(commitBox(b, codec, DrawingData(strokes: [_line('m', 60)]))));
      c.readOnly = true;
      await g.up();
      c.readOnly = false;
      c.undo();
      expect(refused, [false]);
      c.undo();
      expect(refused, [false]);
      expect(ink(), {'a': ['a-20'], 'b': ['m']});
      expect(c.canUndo, isFalse);
      await t.pump();
    });
  });

  // Fixed seeds. The model holds the stroke ids of each box and, for each step,
  // what its parts put back; an outside change to a box spoils the parts on it.
  // In every other seed nothing comes from outside, and each Undo and Redo is
  // checked against the page as it was, order included.
  test('random drags, strokes, undos, redos and outside changes', () {
    var several = 0, refusals = 0;
    for (var seed = 1; seed <= 500; seed++) {
      final r = math.Random(seed);
      final outside = seed.isOdd;
      setup({for (final id in ['a', 'b', 'c', 'd']) id: [for (final y in [20.0, 50.0, 80.0]) if (r.nextBool()) y]}, apart: 210);
      Map<String, Set<String>> shown() => ink().map((id, ids) => MapEntry(id, ids.toSet()));
      final model = shown();
      final undo = <List<_Part>>[], redo = <List<_Part>>[];
      var refusedTimes = 0, made = 0;
      // The pages before each step that can be undone, and after each undone one.
      final past = <NotedPage>[], future = <NotedPage>[];

      void record(List<_Part> parts) {
        if (parts.isEmpty) return;
        undo.add(parts);
        redo.clear();
        future.clear();
      }

      void spoil(String box) {
        for (final p in [...undo, ...redo].expand((e) => e)) {
          if (p.box == box) p.stale = true;
        }
      }

      double pageY(String box, Stroke s) {
        final b = c.page.node(box)! as BoxRecord;
        return b.bounds.y + codec.decode(b.data!.decode(), 1).originY + s.y(0);
      }

      // Another device adds a stroke to a box, or deletes one. The box, or null.
      String? change() {
        if (c.page.nodes.isEmpty) return null;
        final b = c.page.nodes[r.nextInt(c.page.nodes.length)] as BoxRecord;
        if (r.nextInt(3) == 0) {
          c.applyExternal(c.page.removeNode(b.id));
          model.remove(b.id);
        } else {
          final d = codec.decode(b.data!.decode(), 1);
          final id = 'o${made++}';
          // In the middle of the box, on a line drags cross or miss whole.
          final y = ((b.bounds.y + b.bounds.height / 2 - 120) / 30).round() * 30 + 120.0;
          c.applyExternal(
            c.page.replaceNode(commitBox(b, codec, d.copyWith(strokes: [...d.strokes, _line(id, y - b.bounds.y - d.originY)]))),
          );
          model[b.id] = {...model[b.id]!, id};
        }
        spoil(b.id);
        return b.id;
      }

      void press(List<List<_Part>> from, List<List<_Part>> to, void Function() button) {
        button();
        if (from.isEmpty) return;
        final top = from.last;
        if (top.any((p) => p.stale)) {
          refusedTimes++;
          top.removeWhere((p) => p.stale);
          if (top.isEmpty) from.removeLast();
          return;
        }
        from.removeLast();
        to.add([for (final p in top) p.revert(model)]);
      }

      for (var i = 0; i < 14; i++) {
        final why = 'seed $seed, action $i';
        final before = c.page;
        switch (r.nextInt(outside ? 8 : 6)) {
          case 0 || 1:
            // Lines are 30 apart from 120 on: a drag goes from between two to
            // between two others.
            final from = 105.0 + 30 * r.nextInt(12);
            final to = from + 30 * (1 + r.nextInt(20));
            final hits = <String, Set<String>>{};
            for (final n in before.nodes) {
              final ids = {
                for (final s in codec.decode((n as BoxRecord).data!.decode(), 1).strokes)
                  if (pageY(n.id, s) case final y when y > from && y < to) s.id,
              };
              if (ids.isNotEmpty) hits[n.id] = ids;
            }
            final was = {for (final id in hits.keys) id: model[id]!};
            String? changed;
            hits.forEach((id, ids) => model[id] = model[id]!.difference(ids));
            final during = outside && r.nextInt(3) == 0;
            erase(from, to, during: during ? () => changed = change() : null);
            final parts = [
              for (final id in hits.keys)
                // Emptied: deleted, but for one that another device changed.
                if (id != changed && model[id]!.isEmpty)
                  _Part(id, whole: was[id])
                else
                  _Part(id, give: hits[id]!),
            ];
            for (final p in parts) {
              // Gone, or its drawing changed after the erase: refused.
              if (p.box == changed) p.stale = true;
            }
            for (final p in parts) {
              if (p.whole != null) model.remove(p.box);
            }
            if (parts.length > 1 && parts.any((p) => p.whole != null)) several++;
            if (parts.isNotEmpty) past.add(before);
            record(parts);
          case 2:
            final y = 120.0 + 30 * r.nextInt(24);
            c.beginToolMark();
            final s = drawing.pen.start(_Ctx(c), _at(150, y))!;
            c.beginToolSession();
            s.update(_at(250, y));
            s.end();
            c.endToolSession();
            final now = shown();
            final box = now.keys.singleWhere((id) => !setEquals(now[id], model[id]));
            final id = now[box]!.difference(model[box] ?? const {}).single;
            past.add(before);
            record([model.containsKey(box) ? _Part(box, take: {id}) : _Part(box, added: true)]);
            model[box] = {...?model[box], id};
          case 3 || 4:
            final n = undo.length;
            press(undo, redo, c.undo);
            if (!outside && n > 0) {
              future.add(before);
              final was = past.removeLast();
              expect(order(c.page), order(was), reason: why);
            }
          case 5:
            final n = redo.length;
            press(redo, undo, c.redo);
            if (!outside && n > 0) {
              past.add(before);
              expect(order(c.page), order(future.removeLast()), reason: why);
            }
          default:
            change();
        }
        expect(shown(), model, reason: why);
        expect(refused, hasLength(refusedTimes), reason: why);
        expect((c.canUndo, c.canRedo), (undo.isNotEmpty, redo.isNotEmpty), reason: why);
      }
      refusals += refusedTimes;
    }
    expect(several, greaterThan(100), reason: 'set-up: drags over several boxes that emptied one');
    expect(refusals, greaterThan(50), reason: 'set-up: outside changes in the way');
  });
}

List<String> order(NotedPage page) => [for (final n in page.nodes) n.id];

/// What one part of a step puts back in the model: strokes of a box, or the box.
class _Part {
  _Part(this.box, {this.whole, this.give = const {}, this.take = const {}, this.added = false});

  final String box;
  final Set<String>? whole;
  final Set<String> give;
  final Set<String> take;
  final bool added;
  bool stale = false;

  _Part revert(Map<String, Set<String>> model) {
    if (added) return _Part(box, whole: model.remove(box));
    if (whole case final ids?) {
      model[box] = ids;
      return _Part(box, added: true);
    }
    model[box] = {...model[box]!.difference(take), ...give};
    return _Part(box, give: take, take: give);
  }
}
