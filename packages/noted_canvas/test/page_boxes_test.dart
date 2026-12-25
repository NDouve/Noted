// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// PageBoxes (Box API 0.32): what a module reads of the other boxes of its page,
// when each box is decoded, and when a reader is told.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const _type = 'test.data';
const _hidden = 'test.encrypted';
const _offType = 'test.off';

/// A box's content, an object of its own for each decode.
class _Data {
  _Data(this.text);
  final String text;
}

class _Codec extends BoxCodec<_Data> {
  _Codec(this.typeId);

  @override
  final String typeId;

  /// The text of everything decoded.
  final List<String> decoded = [];

  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  _Data create() => _Data('');
  @override
  _Data decode(Object? json, int storedVersion) {
    decoded.add('$json');
    return _Data(json! as String);
  }

  @override
  Object? encode(_Data data) => data.text;
  @override
  String snapshotText(_Data data) => data.text;
  @override
  bool isEmpty(_Data data) => data.text.isEmpty;
  @override
  AiExposure aiExposure(_Data data) => const AiHidden();
}

class _Module extends BoxModule<_Data> {
  _Module(String typeId) : codec = _Codec(typeId);

  @override
  final _Codec codec;

  @override
  Widget buildEditor(BuildContext context, BoxContext<_Data> box) => Text(box.data.text);
  @override
  Widget buildView(BuildContext context, BoxContext<_Data> box) => Text(box.data.text);
}

class _Set implements BoxEdit {
  const _Set(this.text);
  final String text;
  @override
  (Object?, BoxEdit) apply(Object? data) => (_Data(text), _Set((data! as _Data).text));
}

BoxRecord _box(String id, Object? data, {String type = _type, int version = 1, String rev = 'r1', String more = ''}) =>
    readNode(
          RawJson.trusted(
            '{"id":"$id","type":"text","x":50,"y":50,"width":200,"height":60,"text":"words of $id","noted":'
            '{"type":"$type","v":$version,"rev":"$rev","data":${RawJson.encode(data).text}$more}}',
          ),
          fallbackId: id,
        )
        as BoxRecord;

NotedPage _page(List<BoxRecord> boxes, {PageMeta? meta}) {
  var page = NotedPage.create(meta ?? PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final box in boxes) {
    page = page.insertNode(box);
  }
  return page;
}

void main() {
  late _Module module, hidden, off;
  late ModuleRegistry modules;

  setUp(() {
    module = _Module(_type);
    hidden = _Module(_hidden);
    off = _Module(_offType);
    modules = ModuleRegistry()
      ..register(module, isDefault: true)
      ..register(hidden)
      ..register(off, enabled: false);
  });

  CanvasController open(List<BoxRecord> boxes) {
    final c = CanvasController(_page(boxes), modules, clock: () => 1);
    addTearDown(() {
      if (!c.isDisposed) c.dispose();
    });
    return c;
  }

  List<String> decoded() => module.codec.decoded;

  /// What each notification of [c] saw.
  List<int> told(CanvasController c) {
    final seen = <int>[];
    c.boxes.changes.addListener(() => seen.add(c.boxes.localRevision));
    return seen;
  }

  Future<void> turn() => Future<void>.delayed(Duration.zero);

  group('states', () {
    test('live: the data, decoded only when asked for', () {
      final c = open([_box('a', 'one'), _box('b', 'two')]);
      final a = c.boxes['a']!;
      expect([for (final b in c.boxes.ofType(_type)) b.id], ['a', 'b']);
      expect((a.id, a.typeId), ('a', _type));
      expect(decoded(), isEmpty);
      expect(a.state, PageBoxState.live);
      expect(a.title, 'Box · words of a');
      expect((a.data! as _Data).text, 'one');
      expect(decoded(), ['one']);
      expect(c.boxes['nobody'], isNull);
    });

    test('an encrypted box is never decoded, and nothing of it shows', () async {
      const secret = 'RECOGNISABLE-BYTES';
      final byType = _box('a', secret, type: _hidden);
      final byHeader = _box('b', secret, more: ',"encrypted":true');
      final c = open([byType, byHeader]);
      // Encrypted is asked before the page's own choice.
      c.fileDisallowedTypes = {_type, _hidden};
      for (final box in [c.boxes['a']!, c.boxes['b']!]) {
        expect(box.state, PageBoxState.encrypted);
        expect(box.data, isNull);
        expect(box.title, 'Encrypted box');
        expect('${box.id} ${box.typeId} ${box.title} ${box.state} ${box.data} $box', isNot(contains(secret)));
      }
      c.fileDisallowedTypes = {};
      // A commit doesn't hand the module's object over either.
      c.commit('a', _Data(secret));
      await turn();
      expect(c.boxes['a']!.data, isNull);
      expect([...hidden.codec.decoded, ...decoded()], isEmpty);
    });

    test('a type the page or its binder disallows is notAllowed, one only this device does is off', () {
      final c = open([_box('a', 'one')]);
      final a = c.boxes['a']!;
      c.disallowedTypes = {_type};
      expect((a.state, a.data), (PageBoxState.off, null));
      c.fileDisallowedTypes = {_type};
      expect((a.state, a.data), (PageBoxState.notAllowed, null), reason: 'both apply');
      c.disallowedTypes = {};
      expect((a.state, a.data), (PageBoxState.notAllowed, null));
      expect(decoded(), isEmpty);
    });

    test("the page's own header counts before the notebook has set the types", () {
      final c = open([_box('a', 'one')]);
      c.applyExternalMeta(c.page.meta.withBoxType(_type, false));
      expect(c.boxes['a']!.state, PageBoxState.notAllowed);
      expect(c.boxes['a']!.data, isNull);
      expect(decoded(), isEmpty);
    });

    test('a switched-off module is off, and notAllowed when the page disallows it too', () {
      final c = open([_box('a', 'one', type: _offType)]);
      expect((c.boxes['a']!.state, c.boxes['a']!.data), (PageBoxState.off, null));
      c.fileDisallowedTypes = {_offType};
      expect(c.boxes['a']!.state, PageBoxState.notAllowed);
      expect(off.codec.decoded, isEmpty);
    });

    test('an unknown type, a newer version and bad data are unreadable; bad data is tried once', () {
      final c = open([_box('a', 'one', type: 'test.unknown'), _box('b', 'two', version: 2), _box('c', 3)]);
      for (final id in ['a', 'b', 'c', 'c']) {
        expect((c.boxes[id]!.state, c.boxes[id]!.data), (PageBoxState.unreadable, null), reason: id);
      }
      expect(decoded(), ['3']);
    });

    test('the title of a box that is not live is its type only', () {
      final c = open([
        _box('a', 'one', type: _hidden),
        _box('b', 'two'),
        _box('c', 'three', type: _offType),
        _box('d', 4, type: 'test.bad'),
        _box('e', 'five', type: 'test.unknown'),
      ]);
      modules.register(_Module('test.bad'));
      c.fileDisallowedTypes = {_type};
      c.boxes.typeName = (id) => id == 'test.unknown' ? null : 'Name of $id';
      expect({for (final n in c.page.nodes) c.boxes[n.id]!.state: c.boxes[n.id]!.title}, {
        PageBoxState.encrypted: 'Encrypted box',
        PageBoxState.notAllowed: 'Name of $_type',
        PageBoxState.off: 'Name of $_offType',
        PageBoxState.unreadable: 'Unsupported box',
      });
      expect((c.boxes['d']!.state, c.boxes['d']!.title), (PageBoxState.unreadable, 'Name of test.bad'));
    });

    test('a sealed and a conflicted box are live in their current version', () {
      const seal = ',"seal":{"box":"a","rev":"r1","at":1,"by":"steward"}';
      final other = _box('b', 'theirs', rev: 'r2').toRaw().text;
      final c = open([_box('a', 'sealed', more: seal), _box('b', 'mine', more: ',"conflicts":[{"node":$other}]')]);
      expect((c.page.node('a')! as BoxRecord).isSealed, isTrue);
      expect((c.page.node('b')! as BoxRecord).isConflicted, isTrue);
      expect((c.boxes['a']!.state, (c.boxes['a']!.data! as _Data).text), (PageBoxState.live, 'sealed'));
      expect((c.boxes['b']!.state, (c.boxes['b']!.data! as _Data).text), (PageBoxState.live, 'mine'));
      expect(decoded(), ['sealed', 'mine']);
    });

    test('a deleted box is gone, and read again after the undo', () {
      final c = open([_box('a', 'one')]);
      final a = c.boxes['a']!;
      expect(a.data, isNotNull);
      c.delete('a');
      expect((a.state, a.data, a.title), (PageBoxState.gone, null, ''));
      expect(c.boxes['a'], isNull);
      c.undo();
      expect(a.state, PageBoxState.live);
      expect(decoded(), ['one', 'one'], reason: 'the data was dropped with the box');
    });

    test('a box of another type under the same id is not the one asked for', () {
      final c = open([_box('a', 'one', type: _offType)]);
      final a = c.boxes['a']!;
      c.applyExternal(_page([_box('a', 'one')]));
      expect((a.state, a.data), (PageBoxState.gone, null));
    });
  });

  group('decodes', () {
    test('two readers cost one decode, and get the same object', () {
      final c = open([_box('a', 'one')]);
      final first = c.boxes['a']!, second = c.boxes.ofType(_type).single;
      expect(first.data, same(second.data));
      expect((first.state, second.state), (PageBoxState.live, PageBoxState.live));
      expect(decoded(), ['one']);
    });

    test('commit, editBox and replaceBoxData hand over the object', () {
      final c = open([_box('a', 'one')]);
      final a = c.boxes['a']!;
      expect(a.data, isNotNull);
      final edited = [_Data('two'), _Data('three'), _Data('four')];
      c.commit('a', edited[0]);
      expect(a.data, same(edited[0]));
      c.editBox('a', edited[1], bounds: const Bounds(0, 0, 90, 90));
      expect(a.data, same(edited[1]));
      c.replaceBoxData({'a': edited[2]});
      expect(a.data, same(edited[2]));
      expect(decoded(), ['one']);
    });

    test('a commit of a box nobody asked for keeps nothing', () {
      final c = open([_box('a', 'one')]);
      final boxes = c.boxes;
      final data = _Data('two');
      c.commit('a', data);
      expect(boxes['a']!.data, isNot(same(data)));
      expect(decoded(), ['two']);
    });

    test('undo, redo and a page from outside: one decode for each change', () {
      final c = open([_box('a', 'one'), _box('b', 'other')]);
      final a = c.boxes['a']!, b = c.boxes['b']!;
      expect((a.data! as _Data).text, 'one');
      final kept = b.data;
      String readTwice() {
        final first = a.data;
        expect(a.data, same(first));
        return (first! as _Data).text;
      }

      c.editBox('a', _Data('two'), undo: const _Set('one'));
      decoded().clear();
      c.undo();
      decoded().clear(); // the history decodes for itself
      expect(readTwice(), 'one');
      c.redo();
      decoded().clear();
      expect(readTwice(), 'two');
      expect(decoded(), ['two']);
      c.applyExternal(c.page.replaceNode(_box('a', 'three', rev: 'r9')));
      expect(readTwice(), 'three');
      expect(decoded(), ['two', 'three']);
      expect(b.data, same(kept), reason: 'an unchanged box is not decoded again');
    });

    test('a move, a resize and a new label decode nothing', () {
      final c = open([_box('a', 'one')]);
      final data = c.boxes['a']!.data;
      c
        ..beginGesture('a')
        ..updateGesture('a', const Bounds(1, 2, 300, 200))
        ..endGesture('a')
        ..setLabel('a', BoxLabel.values.first);
      expect(c.boxes['a']!.data, same(data));
      expect(decoded(), ['one']);
    });

    test('data is dropped when the type is disallowed, and decoded again when it is allowed', () {
      final c = open([_box('a', 'one')]);
      final a = c.boxes['a']!;
      for (final set in <void Function(Set<String>)>[
        (types) => c.disallowedTypes = types,
        (types) => c.fileDisallowedTypes = types,
      ]) {
        final before = a.data;
        set({_type});
        expect(a.data, isNull);
        set({});
        expect(a.data, isNotNull);
        expect(a.data, isNot(same(before)));
      }
      expect(decoded(), ['one', 'one', 'one']);
    });
  });

  group('changes', () {
    test('a content commit tells the readers, not the listeners of the controller', () async {
      final c = open([_box('a', 'one')]);
      final seen = told(c);
      var drawn = 0;
      c.addListener(() => drawn++);
      c.commit('a', _Data('two'));
      expect(seen, isEmpty, reason: 'never synchronously');
      await turn();
      expect((seen.length, drawn), (1, 0));
    });

    test('several changes in one go tell once', () async {
      final c = open([_box('a', 'one')]);
      final seen = told(c);
      c
        ..commit('a', _Data('two'))
        ..commit('a', _Data('three'))
        ..delete('a');
      await turn();
      expect(seen, hasLength(1));
    });

    test('undo, redo, a page from outside and a changed set of disallowed types tell; a selection does not', () async {
      final c = open([_box('a', 'one')]);
      final seen = told(c);
      Future<int> after(void Function() change) async {
        seen.clear();
        change();
        await turn();
        return seen.length;
      }

      expect(await after(() => c.editBox('a', _Data('two'), undo: const _Set('one'))), 1);
      expect(await after(c.undo), 1);
      expect(await after(c.redo), 1);
      expect(await after(() => c.applyExternal(_page([_box('a', 'three')]), save: false)), 1);
      expect(await after(() => c.disallowedTypes = {_type}), 1);
      expect(await after(() => c.fileDisallowedTypes = {_type}), 1);
      expect(await after(() => c.select('a')), 0);
      c.commit('a', _Data('x')); // refused
      expect(await after(() => c.select(null)), 0);
    });

    test('a commit is not told of twice when the canvas is redrawn later', () async {
      final c = open([_box('a', 'one')]);
      final seen = told(c);
      c.commit('a', _Data('two'));
      await turn();
      c.select('a');
      await turn();
      expect(seen, hasLength(1));
    });

    testWidgets('a commit made during a build is told after it, with no other frame', (t) async {
      final c = open([_box('a', 'one')]);
      final a = c.boxes['a']!;
      expect(a.data, isNotNull);
      var building = false, commit = false;
      final seen = <(bool, String)>[];
      c.boxes.changes.addListener(() => seen.add((building, (a.data! as _Data).text)));
      late StateSetter rebuild;
      await t.pumpWidget(
        StatefulBuilder(
          builder: (context, set) {
            rebuild = set;
            building = true;
            if (commit) c.commit('a', _Data('two'));
            expect(seen, isEmpty);
            building = false;
            return const SizedBox();
          },
        ),
      );
      commit = true;
      rebuild(() {});
      await t.pump();
      expect(seen, [(false, 'two')]);
      expect(t.binding.hasScheduledFrame, isFalse);
    });

    test('after dispose: nothing is told, given or decoded', () async {
      final c = open([_box('a', 'one')]);
      final boxes = c.boxes, a = c.boxes['a']!;
      expect(a.data, isNotNull);
      final seen = told(c);
      c
        ..commit('a', _Data('two'))
        ..dispose();
      await turn();
      expect(seen, isEmpty);
      expect((a.state, a.data), (PageBoxState.gone, null));
      expect(boxes['a'], isNull);
      expect(boxes.ofType(_type), isEmpty);
      expect(decoded(), ['one']);
      // A view that outlives its page for a frame.
      void listener() {}
      boxes.changes
        ..addListener(listener)
        ..removeListener(listener);
    });

    test('asked for only after dispose, it is empty', () {
      final c = open([_box('a', 'one')])..dispose();
      expect(c.boxes['a'], isNull);
    });
  });

  group('localRevision', () {
    /// Whether [change] raises it by the time [CanvasController.onChanged] or
    /// the next line reads it.
    bool raised(CanvasController c, void Function() change) {
      final before = c.boxes.localRevision;
      final page = c.page;
      change();
      expect(c.page, isNot(same(page)), reason: 'the page changed');
      return c.boxes.localRevision > before;
    }

    test('goes up for a commit, already when the change is told', () async {
      late CanvasController c;
      final saves = <int>[];
      c = CanvasController(_page([_box('a', 'one')]), modules, onChanged: (_) => saves.add(c.boxes.localRevision));
      addTearDown(c.dispose);
      final seen = told(c);
      final before = c.boxes.localRevision;
      expect(raised(c, () => c.commit('a', _Data('two'))), isTrue);
      expect(saves.single, greaterThan(before));
      await turn();
      expect(seen.single, greaterThan(before));
    });

    test('goes up for editBox, undo and redo', () {
      final c = open([_box('a', 'one')]);
      expect(raised(c, () => c.editBox('a', _Data('two'), undo: const _Set('one'))), isTrue);
      expect(raised(c, c.undo), isTrue);
      expect(raised(c, c.redo), isTrue);
    });

    test('goes up for replaceBoxData, an insert, a delete and a new label', () {
      final c = open([_box('a', 'one')]);
      expect(raised(c, () => c.replaceBoxData({'a': _Data('two')})), isTrue);
      expect(raised(c, () => c.insertBox(_box('b', 'new'))), isTrue);
      expect(raised(c, () => c.delete('b')), isTrue);
      expect(raised(c, () => c.setLabel('a', BoxLabel.values.first)), isTrue);
    });

    test('goes up while a box is moved', () {
      final c = open([_box('a', 'one')]);
      c.beginGesture('a');
      expect(raised(c, () => c.updateGesture('a', const Bounds(1, 2, 300, 200))), isTrue);
    });

    test('goes up for a conflict settled here, whichever way', () {
      final other = _box('a', 'theirs', rev: 'r2').toRaw().text;
      for (final (name, settle) in <(String, void Function(CanvasController))>[
        ('mine', (c) => c.resolveKeepMine('a')),
        ('theirs', (c) => c.resolveKeepTheirs('a')),
        ('both', (c) => c.resolveKeepBoth('a')),
      ]) {
        final c = open([_box('a', 'mine', more: ',"conflicts":[{"node":$other}]')]);
        expect(raised(c, () => settle(c)), isTrue, reason: name);
      }
    });

    test('goes up for a new order and a new header', () {
      final c = open([_box('a', 'one'), _box('b', 'two')]);
      expect(raised(c, () => c.restack('a', StackMove.front)), isTrue);
      expect(raised(c, () => c.updateMeta(c.page.meta.withTitle('New'))), isTrue);
    });

    test('stays for a page, a header or a box taken in from outside', () {
      final c = open([_box('a', 'one')]);
      expect(raised(c, () => c.applyExternal(_page([_box('a', 'two', rev: 'r2')]))), isFalse, reason: 'page');
      expect(raised(c, () => c.applyExternalMeta(c.page.meta.withTitle('New'))), isFalse, reason: 'header');
      expect(raised(c, () => c.putBoxRecord(_box('a', 'three', rev: 'r3'))), isFalse, reason: 'box');
    });

    test('a draft committed by a page from outside counts, the page itself does not', () {
      final c = open([_box('a', 'one'), _box('b', 'two')]);
      void draft() => c.commit('a', _Data('typed'));
      c.addEditorCommit(draft, boxId: 'a');
      final before = c.boxes.localRevision;
      c.applyExternal(_page([_box('b', 'two')]));
      expect(c.boxes['a']!.state, PageBoxState.live, reason: 'the draft kept the box');
      expect(c.boxes.localRevision, before + 1);
    });

    // An editor's own edit, merged into a box replaced under it (lane bugs-core).
    test('goes up for an edit merged into a replaced box, and it is told', () async {
      final c = open([_box('a', 'one')]);
      final seen = told(c);
      final before = c.boxes.localRevision;
      c.commitMerged(c.page.replaceNode(_box('a', 'merged', rev: 'r2')));
      expect(c.boxes.localRevision, before + 1);
      await turn();
      expect(seen.single, before + 1);
      expect((c.boxes['a']!.data! as _Data).text, 'merged');
    });

    test('stays for a measured height and for a reflow', () {
      final c = open([_box('a', 'one')]);
      expect(raised(c, () => c.requestBounds('a', const Bounds(50, 50, 200, 90))), isFalse, reason: 'height');

      BoxRecord laidOut(String id, double y, String order) => _box(id, id).withBounds(Bounds(0, y, LayoutArea.fromX(0).width, 60)).withRawLayout(
        BoxLayout(area: LayoutArea.fromX(0), order: order).toRaw(),
      );
      final managed = CanvasController(
        _page([
          laidOut('a', 900, 'a'),
          laidOut('b', 900, 'b'),
        ], meta: PageMeta.create(id: 'p', title: 'T', order: 0).withManaged(true)),
        modules,
      );
      addTearDown(managed.dispose);
      expect(raised(managed, managed.reflow), isFalse, reason: 'reflow');
    });

    test('stays for the measured height of a box whose height was estimated', () {
      final area = LayoutArea.fromX(0);
      final c = CanvasController(
        _page([
          _box('a', 'one').withBounds(Bounds(area.x, 50, area.width, 60)).withRawLayout(
            BoxLayout(area: area, order: 'a').withEstimated(true).toRaw(),
          ),
        ], meta: PageMeta.create(id: 'p', title: 'T', order: 0).withManaged(true)),
        modules,
      );
      addTearDown(c.dispose);
      expect((c.page.node('a')! as BoxRecord).layout!.estimated, isTrue);
      expect(raised(c, () => c.requestBounds('a', Bounds(area.x, 50, area.width, 40))), isFalse);
      expect((c.page.node('a')! as BoxRecord).layout!.estimated, isFalse);
    });
  });

  testWidgets('the canvas gives the title the name the pick list shows', (t) async {
    final c = open([_box('a', 'one')]);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PageCanvas(controller: c, boxTypeName: (id) => id == _type ? 'Data' : null)),
      ),
    );
    expect(c.boxes['a']!.title, 'Data · words of a');
    await t.pumpWidget(const SizedBox());
  });
}
