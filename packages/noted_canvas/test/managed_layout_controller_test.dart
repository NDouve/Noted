// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The managed layout in the canvas controller: reflow after changes, waiting
// for interactions, user actions, undo and heights that settle.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.text';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.growsWithContent;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

BoxRecord _box(String id, String order, {double y = 0, double h = 80, LayoutArea? area = LayoutArea.main, bool pinned = false, String rev = 'r', String typeId = 'test.text'}) {
  final a = area ?? LayoutArea.main;
  final b = BoxRecord.create(
    id: id,
    typeId: typeId,
    dataVersion: 1,
    bounds: Bounds(a.x, y, a.width, h),
    data: RawJson.encode('t'),
    snapshotText: 't',
    rev: '$rev-$id',
  );
  return area == null ? b : b.withRawLayout(BoxLayout(area: a, order: order, pinned: pinned).toRaw());
}

NotedPage _page(List<CanvasNode> nodes, {bool managed = true}) {
  var meta = PageMeta.create(id: 'p', title: '', order: 0);
  if (managed) meta = meta.withManaged(true);
  var p = NotedPage.create(meta);
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return reflowManaged(p);
}

({CanvasController c, List<NotedPage> saved}) _make(NotedPage page) {
  final modules = ModuleRegistry()..register(_Module(), isDefault: true);
  final saved = <NotedPage>[];
  final c = CanvasController(page, modules, onChanged: saved.add);
  addTearDown(c.dispose);
  return (c: c, saved: saved);
}

double _y(CanvasController c, String id) => (c.page.node(id)! as BoxRecord).bounds.y;
BoxRecord _rec(CanvasController c, String id) => c.page.node(id)! as BoxRecord;

void main() {
  rGroup();
  group('putBoxRecord (a box as the page file holds it now)', () {
    BoxRecord written(CanvasController c, String text) => _rec(c, 'a').withContent(
      data: RawJson.encode(text),
      dataVersion: 1,
      snapshotText: text,
      newRev: 'from-file',
    );

    test('puts the record in place as it is, as one undo step, with nothing to save', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b')]));
      final before = _rec(t.c, 'a');
      final next = written(t.c, 'new');
      expect(t.c.putBoxRecord(next), isTrue);
      expect(_rec(t.c, 'a').toRaw(), next.toRaw(), reason: 'no revision and no stamp of its own');
      expect(t.saved, isEmpty, reason: 'the file holds it already');
      t.c.undo();
      final back = _rec(t.c, 'a');
      expect(back.toRaw(), before.withLayoutRestored(before.rawLayout, rev: back.rev, baseRev: next.rev).toRaw());
      expect(back.rev, isNot(anyOf(before.rev, next.rev)), reason: 'a change like any other for another device');
      expect(t.c.canUndo, isFalse, reason: 'one step');
      expect(t.saved, hasLength(1), reason: 'the undo is the user\'s own change');
    });

    test('the measurement after it may shrink the box, and only a reflow that moves something is saved', () {
      final t = _make(_page([_box('a', 'a', h: 200), _box('b', 'b')]));
      expect(t.c.putBoxRecord(written(t.c, 'short')), isTrue);
      expect(t.saved, isEmpty);
      t.c.requestBounds('a', const Bounds(0, 0, 760, 80));
      expect(_rec(t.c, 'a').bounds.height, 80);
      t.saved.clear();
      expect(t.c.putBoxRecord(written(t.c, 'tall').withBounds(const Bounds(0, 0, 760, 160))), isTrue);
      expect(_y(t.c, 'b'), 184);
      expect(t.saved, hasLength(1), reason: 'the file doesn\'t have the new place of b');
    });

    test('refuses a read-only page, a box that is gone and a type the page disallows: nothing changes, no undo step', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b')]));
      final next = written(t.c, 'new');
      final page = t.c.page;
      t.c.readOnly = true;
      expect(t.c.putBoxRecord(next), isFalse);
      t.c.readOnly = false;
      t.c.disallowedTypes = {'test.text'};
      expect(t.c.putBoxRecord(next), isFalse);
      t.c.disallowedTypes = {};
      expect(t.c.putBoxRecord(next.withId('gone')), isFalse);
      expect(t.c.page, same(page));
      expect(t.c.canUndo, isFalse);
    });
  });

  group('reflow', () {
    test('growth pushes later boxes down and saves; shrink and delete let them rise', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b'), _box('c', 'c')]));
      final c = t.c;
      expect([_y(c, 'a'), _y(c, 'b'), _y(c, 'c')], [0, 104, 208]);
      c.editBox('a', 'more'); // a local content edit: the next measurement may shrink
      c.requestBounds('a', const Bounds(0, 0, 760, 160));
      expect([_y(c, 'b'), _y(c, 'c')], [184, 288]);
      expect(t.saved, isNotEmpty);
      c.editBox('a', 'less');
      c.requestBounds('a', const Bounds(0, 0, 760, 40));
      expect(_y(c, 'b'), 64);
      c.delete('b');
      expect(_y(c, 'c'), 64);
    });

    test('a freeform page never reflows', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b', y: 500)], managed: false));
      t.c.requestBounds('a', const Bounds(0, 0, 760, 400));
      expect(_y(t.c, 'b'), 500);
    });

    test('a read-only page is not reflowed', () {
      final modules = ModuleRegistry()..register(_Module(), isDefault: true);
      final c = CanvasController(_page([_box('a', 'a'), _box('b', 'b')]), modules, readOnly: true);
      addTearDown(c.dispose);
      c.requestBounds('a', const Bounds(0, 0, 760, 400));
      expect(_y(c, 'b'), 104);
    });

    test('reflow waits while a tool session runs, then runs once', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b')]));
      final c = t.c;
      c.beginToolSession(); // a pen stroke in progress
      c.editBox('a', 'x');
      c.requestBounds('a', const Bounds(0, 0, 760, 200));
      expect(_y(c, 'b'), 104, reason: 'no reflow during the stroke');
      final before = t.saved.length;
      c.endToolSession();
      expect(_y(c, 'b'), 224);
      expect(t.saved.length, before + 1, reason: 'one reflow, one save');
    });

    test('reflow waits during a drag of another box and runs when it ends', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b'), _box('c', 'c')]));
      final c = t.c;
      c.beginGesture('c');
      c.requestBounds('a', const Bounds(0, 0, 760, 200));
      expect(_y(c, 'b'), 104);
      c.endGesture('c'); // not moved
      expect(_y(c, 'b'), 224);
    });
  });

  group('user actions', () {
    test('a drag of a layout box removes its layout in the same undo step', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b')]));
      final c = t.c;
      final before = _rec(c, 'b');
      c.beginGesture('b');
      c.updateGesture('b', const Bounds(30, 500, 300, 80));
      c.endGesture('b');
      final held = _rec(c, 'b');
      expect(held.rawLayout, isNull);
      expect(held.bounds, const Bounds(30, 500, 300, 80));
      expect(held.rev, isNot(before.rev));
      expect(held.baseRev, before.rev);
      c.undo();
      final back = _rec(c, 'b');
      expect(back.rawLayout, before.rawLayout);
      expect(back.rev, isNot(before.rev), reason: 'undo mints a rev (4.2)');
      expect(back.baseRev, held.rev);
      expect(back.bounds, before.bounds);
      c.redo();
      expect(_rec(c, 'b').rawLayout, isNull);
    });

    test('a drag on a freeform page removes a layout too, and the box stays put when the page becomes managed', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b')], managed: false));
      final c = t.c;
      c.beginGesture('b');
      c.updateGesture('b', const Bounds(30, 700, 300, 80));
      c.endGesture('b');
      expect(_rec(c, 'b').rawLayout, isNull);
      c.setManaged(true);
      expect(_rec(c, 'b').bounds, const Bounds(30, 700, 300, 80));
    });

    test('a click-created note gets a layout on a managed page and none on a freeform one', () {
      final m = _make(_page([_box('a', 'a')])).c;
      final left = m.createBoxAt(const Bounds(100, 600, 0, 0));
      expect(_rec(m, left.id).layout!.area, LayoutArea.main);
      final right = m.createBoxAt(const Bounds(900, 10, 0, 0));
      expect(_rec(m, right.id).layout!.area, LayoutArea.side);
      expect(_rec(m, right.id).bounds.x, 784);
      final f = _make(_page([], managed: false)).c;
      expect(_rec(f, f.createBoxAt(const Bounds(100, 600, 0, 0)).id).rawLayout, isNull);
    });

    test('pin, unpin, area and return to layout mint a rev; undo restores layout and rev', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b')]));
      final c = t.c;
      final orig = _rec(c, 'b');
      expect(c.setPinned('b', true), isTrue);
      expect(_rec(c, 'b').layout!.pinned, isTrue);
      expect(_rec(c, 'b').rev, isNot(orig.rev));
      expect(_rec(c, 'b').baseRev, orig.rev);
      // a reflow happens (a grows) and the undo doesn't fail
      c.editBox('a', 'x');
      c.requestBounds('a', const Bounds(0, 0, 760, 300));
      c.undo(); // undoes the edit of a (content step)? the layout step is below
      c.undo();
      expect(_rec(c, 'b').layout!.pinned, isFalse);
      expect(_rec(c, 'b').rev, isNot(orig.rev), reason: 'undo mints a fresh rev, never the recorded one');

      expect(c.setArea('b', LayoutArea.side), isTrue);
      expect(_rec(c, 'b').bounds.x, 784);
      expect(_rec(c, 'b').rev, isNot(orig.rev));
      c.undo();
      expect(_rec(c, 'b').layout!.area, LayoutArea.main);

      c.beginGesture('b');
      c.updateGesture('b', const Bounds(900, 400, 200, 80));
      c.endGesture('b');
      expect(c.canReturnToLayout('b'), isTrue);
      expect(c.returnToLayout('b'), isTrue);
      expect(_rec(c, 'b').layout!.area, LayoutArea.side);
      expect(_rec(c, 'b').bounds.x, 784);
      expect(c.canReturnToLayout('b'), isFalse);
    });

    test('a pinned box is never moved by the reflow', () {
      final t = _make(_page([_box('a', 'a'), _box('b', 'b')]));
      final c = t.c;
      c.setPinned('b', true);
      final y = _y(c, 'b');
      c.editBox('a', 'x');
      c.requestBounds('a', const Bounds(0, 0, 760, 400));
      expect(_y(c, 'b'), y);
    });

    test('a read-only controller refuses layout commands', () {
      final modules = ModuleRegistry()..register(_Module(), isDefault: true);
      final c = CanvasController(_page([_box('a', 'a')]), modules, readOnly: true);
      addTearDown(c.dispose);
      expect(c.setPinned('a', true), isFalse);
      expect(c.canLayout('a'), isFalse);
    });

    test('the managed setting is one undo step', () {
      final c = _make(_page([_box('a', 'a')], managed: false)).c;
      c.setManaged(true);
      expect(c.page.meta.isManaged, isTrue);
      c.undo();
      expect(c.page.meta.isManaged, isFalse);
    });
  });

  group('undo with the flow', () {
    test('z and a in one column: delete z, undo, redo, with save and reload after each', () {
      final t = _make(_page([_box('a', 'a'), _box('z', 'z')]));
      final c = t.c;
      NotedPage reload() => readPage(writePage(c.page));
      void same() => expect(
        [for (final n in reload().nodes) n.toRaw().text],
        [for (final n in c.page.nodes) n.toRaw().text],
      );
      same();
      c.delete('z');
      same();
      expect(c.page.node('z'), isNull);
      c.undo();
      same();
      expect(_y(c, 'z'), 104);
      c.redo();
      same();
      expect(c.page.node('z'), isNull);
    });
  });

  group('heights settle', () {
    test('a measurement after a load only grows', () {
      final c = _make(_page([_box('a', 'a', h: 200)])).c;
      c.requestBounds('a', const Bounds(0, 0, 760, 100));
      expect((_rec(c, 'a')).bounds.height, 200);
      c.requestBounds('a', const Bounds(0, 0, 760, 300));
      expect(_rec(c, 'a').bounds.height, 300);
    });

    test('the first measurement after a local content edit may shrink, the next may not', () {
      final c = _make(_page([_box('a', 'a', h: 200)])).c;
      c.editBox('a', 'shorter');
      c.requestBounds('a', const Bounds(0, 0, 760, 100));
      expect(_rec(c, 'a').bounds.height, 100);
      c.requestBounds('a', const Bounds(0, 0, 760, 60));
      expect(_rec(c, 'a').bounds.height, 100);
    });

    test('a merge into another box keeps a pending shrink, and lets the boxes it changed or placed shrink once', () {
      TestWidgetsFlutterBinding.ensureInitialized(); // commitMerged asks for the frame's phase
      final c = _make(_page([_box('a', 'a', h: 300), _box('b', 'b', h: 300), _box('d', 'd', h: 300)])).c;
      c.commit('a', 'shorter'); // not measured yet
      final merged = _rec(c, 'b').withContent(
        data: RawJson.encode('merged'),
        dataVersion: 1,
        snapshotText: 'merged',
        newRev: 'merged-rev',
      );
      c.commitMerged(c.page.replaceNode(merged).insertNode(_box('copy', 'c', h: 300)));
      double measured(String id) {
        c.requestBounds(id, const Bounds(0, 0, 760, 80));
        return _rec(c, id).bounds.height;
      }

      expect(measured('a'), 80);
      expect(measured('b'), 80);
      expect(measured('copy'), 80);
      expect(measured('d'), 300, reason: 'its content did not change');
    });

    test('a take-in that changed the content allows one shrink; geometry only resets to grow-only', () {
      final c = _make(_page([_box('a', 'a', h: 200)])).c;
      final theirs = c.page.replaceNode(
        _rec(c, 'a').withContent(
          data: RawJson.encode('new'),
          dataVersion: 1,
          snapshotText: 'new',
          newRev: 'new-rev',
        ),
      );
      c.applyExternal(theirs);
      c.requestBounds('a', const Bounds(0, 0, 760, 120)); // corrects an estimate
      expect(_rec(c, 'a').bounds.height, 120);

      c.editBox('a', 'again');
      final geometry = c.page.replaceNode(_rec(c, 'a').withBounds(const Bounds(0, 0, 760, 150)));
      c.applyExternal(geometry); // geometry only: grow-only again
      c.requestBounds('a', const Bounds(0, 0, 760, 90));
      expect(_rec(c, 'a').bounds.height, 150);
    });

    test('two devices in rounds end at the larger height and the last round writes nothing', () {
      // Device A edits the note; device B has the page open and takes it in.
      final start = _page([_box('a', 'a', h: 200)]);
      final a = _make(start);
      final b = _make(start);
      a.c.editBox('a', 'edit');
      a.c.requestBounds('a', const Bounds(0, 0, 760, 130)); // A measures: shrinks
      b.c.applyExternal(a.c.page);
      b.c.requestBounds('a', const Bounds(0, 0, 760, 140)); // B measures a bit taller
      expect(_rec(b.c, 'a').bounds.height, 140);
      a.c.applyExternal(b.c.page); // geometry only: grow-only on A
      a.c.requestBounds('a', const Bounds(0, 0, 760, 130));
      expect(_rec(a.c, 'a').bounds.height, 140);
      final writes = a.saved.length + b.saved.length;
      b.c.applyExternal(a.c.page, save: false);
      b.c.requestBounds('a', const Bounds(0, 0, 760, 140));
      a.c.requestBounds('a', const Bounds(0, 0, 760, 130));
      expect(a.saved.length + b.saved.length, writes, reason: 'the last round writes nothing');
      expect(_rec(a.c, 'a').bounds.height, _rec(b.c, 'a').bounds.height);
    });
  });

  test('reflow() at open settles boxes a writer that does not reflow placed, and is a no-op after', () {
    var p = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0).withManaged(true))
        .insertNode(_box('a', 'a', h: 200))
        .insertNode(_box('b', 'b', y: 104)); // placed as if a were 80 high
    final t = _make(p);
    expect(t.saved, isEmpty);
    t.c.reflow();
    expect(_y(t.c, 'b'), 224);
    expect(t.saved, hasLength(1));
    t.c.reflow();
    expect(t.saved, hasLength(1));
    p = readPage(writePage(t.c.page));
    expect(identical(reflowManaged(p), p), isTrue);
  });
}

void rGroup() {
  group('who moves (B5)', () {
    test('a box of a file-disallowed type keeps its place when a box above grows', () {
      final c = _make(_page([_box('a', 'a', h: 80), _box('b', 'b', y: 104, h: 80, typeId: 'test.other'), _box('c', 'c', y: 208)])).c;
      c.fileDisallowedTypes = {'test.other'};
      final before = c.page.node('b')!.toRaw();
      c.requestBounds('a', const Bounds(0, 0, 760, 200));
      expect(c.page.node('b')!.toRaw(), before, reason: 'bytes unchanged');
      expect(_y(c, 'a'), 208, reason: 'a obstacle: a flows around b, not b out of its way');
      expect(_y(c, 'c'), 432);
    });

    test('a take-in whose header disallows a type does not move that type\'s box', () {
      final c = _make(_page([_box('a', 'a', h: 80), _box('b', 'b', y: 104, h: 80, typeId: 'test.other')])).c;
      var theirs = c.page.withMeta(c.page.meta.withBoxType('test.other', false));
      theirs = theirs.replaceNode(_rec(c, 'a').withBounds(const Bounds(0, 0, 760, 200)));
      final before = _rec(c, 'b').toRaw();
      c.applyExternal(theirs);
      expect(_rec(c, 'b').toRaw(), before, reason: 'held by the page\'s own header, though the notebook has not told the controller');
    });

    test('re-allowing a type reflows its box at once', () {
      final c = _make(_page([_box('a', 'a', h: 200), _box('b', 'b', y: 104, h: 80, typeId: 'test.other')])).c;
      c.fileDisallowedTypes = {'test.other'};
      c.applyExternal(c.page.replaceNode(_rec(c, 'b').withBounds(const Bounds(0, 104, 760, 80))));
      expect(_y(c, 'b'), 104, reason: 'held where the file has it');
      expect(_y(c, 'a'), 208, reason: 'a flows around the held b');
      c.fileDisallowedTypes = const {};
      expect(_y(c, 'a'), 0);
      expect(_y(c, 'b'), 224);
    });

    test('a layout step on a box whose type is now disallowed cannot be undone', () {
      final r = _make(_page([_box('a', 'a'), _box('b', 'b', y: 104)]));
      final c = r.c;
      expect(c.setPinned('b', true), isTrue);
      expect(c.canUndo, isTrue);
      c.fileDisallowedTypes = {'test.text'};
      expect(c.canUndo, isFalse);
      c.undo();
      expect(_rec(c, 'b').layout!.pinned, isTrue);
      c.fileDisallowedTypes = const {};
      expect(c.canUndo, isTrue);
    });
  });

  group('undo of a layout step mints a rev (4.2)', () {
    test('after another device edited the content, undo keeps that content and its lineage', () {
      final c = _make(_page([_box('a', 'a'), _box('b', 'b', y: 104)])).c;
      final r0 = _rec(c, 'b').rev;
      expect(c.setPinned('b', true), isTrue);
      final r1 = _rec(c, 'b').rev;
      final edited = _rec(c, 'b').withContent(
        data: RawJson.encode('edited elsewhere'),
        dataVersion: 1,
        snapshotText: 'edited elsewhere',
        newRev: 'r2',
      );
      c.applyExternal(c.page.replaceNode(edited));
      expect(_rec(c, 'b').rev, 'r2');
      c.undo();
      final after = _rec(c, 'b');
      expect(after.data, edited.data, reason: 'content survives the undo');
      expect(after.rev, isNot(anyOf(r0, r1, 'r2')));
      expect(after.baseRev, 'r2', reason: 'the lineage continues from the content revision');
      c.redo();
      expect(_rec(c, 'b').baseRev, after.rev);
      expect(_rec(c, 'b').data, edited.data);
    });
  });

  group('estimated height marker (4.2)', () {
    BoxRecord marked(String id, String order, {double y = 0, double h = 300, bool on = true}) {
      final b = _box(id, order, y: y, h: h);
      return on ? b.withRawLayout(b.layout!.withEstimated(true).toRaw()) : b;
    }

    test('a marked note shrinks at its first measurement, loses the marker under a fresh rev, and reloads the same', () {
      final c = _make(_page([marked('n', 'n', h: 300), _box('c', 'z', y: 324)])).c;
      final before = _rec(c, 'n');
      expect(before.layout!.estimated, isTrue);
      c.requestBounds('n', const Bounds(0, 0, 760, 100));
      final after = _rec(c, 'n');
      expect(after.bounds.height, 100);
      expect(after.layout!.estimated, isFalse);
      expect(after.rev, isNot(before.rev));
      expect(after.baseRev, before.rev);
      expect(_y(c, 'c'), 128, reason: 'the rest rises');
      final back = readPage(writePage(c.page));
      expect([for (final n in back.nodes) n.toRaw().text], [for (final n in c.page.nodes) n.toRaw().text]);
      // A later, smaller measurement is grow-only again.
      c.requestBounds('n', const Bounds(0, 0, 760, 50));
      expect(_rec(c, 'n').bounds.height, 100);
    });

    test('the same note without the marker does not shrink', () {
      final c = _make(_page([marked('n', 'n', on: false)])).c;
      c.requestBounds('n', const Bounds(0, 0, 760, 100));
      expect(_rec(c, 'n').bounds.height, 300);
    });

    test('a marked note that measures taller grows and loses the marker', () {
      final c = _make(_page([marked('n', 'n', h: 100)])).c;
      c.requestBounds('n', const Bounds(0, 0, 760, 250));
      expect(_rec(c, 'n').bounds.height, 250);
      expect(_rec(c, 'n').layout!.estimated, isFalse);
    });
  });

  group('sealed boxes', () {
    test('Pin, Unpin, Area and Return to layout are off on a sealed box', () {
      final b = _box('b', 'b', y: 104);
      final sealed = b.withSeal(BoxSeal(rev: b.rev, at: 5, by: 'steward'));
      final held = _box('h', 'h', y: 300, area: null).withSeal(BoxSeal(rev: 'r-h', at: 5, by: 'steward'));
      final c = _make(_page([_box('a', 'a'), sealed, held])).c;
      expect(c.canLayout('b'), isFalse);
      expect(c.setPinned('b', true), isFalse);
      expect(c.setArea('b', LayoutArea.side), isFalse);
      expect(c.canReturnToLayout('h'), isFalse);
      expect(c.returnToLayout('h'), isFalse);
      expect(_rec(c, 'b').toRaw(), sealed.toRaw());
      expect(c.canLayout('a'), isTrue);
    });
  });

  group('review fixes', () {
    test('R-1: undo of Return to layout puts the held box back at its y', () {
      final c = _make(_page([_box('a', 'a', h: 80), _box('h', 'z', area: null, y: 500)])).c;
      // `h` has no layout (held): bring it back, then undo.
      expect(_rec(c, 'h').rawLayout, isNull);
      expect(c.returnToLayout('h'), isTrue);
      expect(_y(c, 'h'), isNot(500));
      c.undo();
      expect(_rec(c, 'h').rawLayout, isNull);
      expect(_y(c, 'h'), 500);
      expect(_rec(c, 'h').bounds.x, 0);
      c.redo();
      expect(_rec(c, 'h').layout, isNotNull);
    });

    test('R-1: undo of Unpin that moved the box puts it back where it was pinned', () {
      final c = _make(_page([_box('a', 'a', h: 80), _box('b', 'b', y: 104, h: 80)])).c;
      c.setPinned('b', true);
      // Move it away by hand while pinned? Pinned boxes keep y; unpin lets the reflow place it.
      c.beginGesture('a');
      c.endGesture('a');
      c.editBox('a', 'x');
      c.requestBounds('a', const Bounds(0, 0, 760, 20));
      final y = _y(c, 'b');
      c.setPinned('b', false);
      expect(_y(c, 'b'), isNot(y));
      c.undo();
      expect(_rec(c, 'b').layout!.pinned, isTrue);
      expect(_y(c, 'b'), y);
    });

    test('an inserted box (a writer\'s estimate) may shrink at its first measurement', () {
      final c = _make(_page([_box('a', 'a', h: 80)])).c;
      c.insertBox(_box('n', 'n', y: 104, h: 300));
      c.requestBounds('n', const Bounds(0, 0, 760, 100));
      expect(_rec(c, 'n').bounds.height, 100);
    });

    test('a gesture whose box is gone still runs the reflow that waited', () {
      final c = _make(_page([_box('a', 'a'), _box('b', 'b'), _box('c', 'c')])).c;
      c.beginGesture('c');
      c.requestBounds('a', const Bounds(0, 0, 760, 200));
      expect(_y(c, 'b'), 104);
      c.delete('c');
      c.endGesture('c');
      expect(_y(c, 'b'), 224);
    });

    test('R-2: restoring automatic height may shrink at its first measurement', () {
      final c = _make(_page([_box('a', 'a', h: 400)])).c;
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(0, 0, 760, 400), setsHeight: true);
      c.endGesture('a');
      expect(_rec(c, 'a').fixedHeight, isTrue);
      c.setAutoHeight('a');
      c.requestBounds('a', const Bounds(0, 0, 760, 100));
      expect(_rec(c, 'a').bounds.height, 100);
    });
  });
}
