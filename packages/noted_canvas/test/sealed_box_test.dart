// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Sealed boxes and box labels on the canvas (task 6): the controller's
// guarded writers refuse a sealed box with no change and no undo step, while
// geometry, delete and Undo stay; the box renders read-only with its label;
// attachment conversion skips it; Keep the other version is refused.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.note';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  bool isEmpty(String data) => data.trim().isEmpty;
  @override
  AiExposure aiExposure(String data) => AiText(data);
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(String data) => null;
  @override
  String? withBoxSettings(String data, Object? settings) => '$data+settings';
}

class _Module extends BoxModule<String> {
  const _Module();
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) =>
      TextField(key: ValueKey('editor-${box.boxId}'), controller: TextEditingController(text: box.data), onChanged: box.commit);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data, key: ValueKey('view-${box.boxId}'));
  @override
  Future<String?> convertAttachments(String data, AttachmentStorage to, AttachmentStore store, List<String> overLimit) async =>
      'converted';
}

class _SetText implements BoxEdit {
  const _SetText(this.before);
  final String before;
  @override
  (Object?, BoxEdit) apply(Object? data) => (before, _SetText(data! as String));
}

class _NoStore implements AttachmentStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

const _id = 'a000000000000001';
const _seal = '{"box":"$_id","rev":"s1","at":1000,"by":"steward"}';

BoxRecord _read(String noted, {String text = 'sealed text'}) => readNode(
  RawJson.trusted('{"id":"$_id","type":"text","x":50,"y":50,"width":200,"height":60,"text":"$text","noted":{$noted}}'),
  fallbackId: _id,
) as BoxRecord;

BoxRecord _sealed({String rev = 's1', String extra = ''}) =>
    _read('"type":"test.note","v":1,"rev":"$rev","data":"sealed text","label":"snapshot","seal":$_seal$extra');

BoxRecord _plain() => _read('"type":"test.note","v":1,"rev":"p1","data":"plain text"', text: 'plain text');

void main() {
  late ModuleRegistry modules;
  setUp(() {
    modules = ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true);
  });

  NotedPage pageWith(List<CanvasNode> nodes) {
    var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
    for (final n in nodes) {
      p = p.insertNode(n);
    }
    return p;
  }

  CanvasController controller(List<CanvasNode> nodes) => CanvasController(pageWith(nodes), modules);

  group('guarded writers', () {
    test('commit, editBox, replaceBoxData and commitBoxSettings refuse a sealed box: no change, no undo step', () {
      final c = controller([_sealed()]);
      final before = writePage(c.page);
      Object? r(Object? Function() f) {
        try {
          return f();
        } on Object catch (e) {
          return e;
        }
      }

      expect(r(() => c.commit(_id, 'x')), isNull);
      expect(r(() => c.editBox(_id, 'x', undo: const _SetText('sealed text'))), isNull);
      expect(r(() => c.replaceBoxData({_id: 'x'})), 0);
      expect(r(() => c.putBoxRecord(_read('"type":"test.note","v":1,"rev":"s2","data":"x"'))), isFalse);
      expect(r(() => c.putRepairedBoxes([_read('"type":"test.note","v":1,"rev":"s2","data":"x"')])), isFalse);
      expect(r(() => c.commitBoxSettings(_id, {'v': 1})), isNull);
      expect(writePage(c.page), before);
      expect(c.canUndo, isFalse);
      c.dispose();
    });

    for (final key in ['encrypted', 'cipher']) {
      for (final onMine in [true, false]) {
        test('merged content is refused after the ${onMine ? 'box' : 'other version'} gained the mark $key', () {
          BoxRecord version(String rev, String data, {bool marked = false}) =>
              _read('${marked ? '"$key":true,' : ''}"type":"test.note","v":1,"rev":"$rev","data":"$data"');
          BoxRecord conflicted({bool marked = false}) =>
              version('s1', 'mine', marked: marked && onMine)
                  .withConflict(BoxConflict.other(node: version('o1', 'other', marked: marked && !onMine).toRaw(), at: 1));
          final open = conflicted();
          final c = controller([open]);
          final source = MergeSource.ofConflicted(open);
          expect(c.sourceUnchanged(_id, source: source), isTrue);
          c.applyExternal(pageWith([conflicted(marked: true)]), save: false);
          expect(c.sourceUnchanged(_id, source: source), isFalse);
          final before = writePage(c.page);
          expect(c.resolveWithData(_id, 'merged', source: source), isFalse);
          expect(writePage(c.page), before);
          c.dispose();
        });
      }
    }

    test('repaired boxes are shown at once, are no undo step and leave the steps valid', () {
      final c = controller([_read('"type":"test.note","v":1,"rev":"r1","data":"first"')]);
      expect(c.editBox(_id, 'second', undo: const _SetText('first')), isNotNull);
      final now = c.page.node(_id)! as BoxRecord;
      var told = 0;
      c.addListener(() => told++);
      final repaired = commitBox(now, const _Codec(), 'second');
      expect(c.putRepairedBoxes([repaired]), isTrue);
      expect(told, 1);
      expect((c.page.node(_id)! as BoxRecord).rev, repaired.rev);
      c.undo();
      expect((c.page.node(_id)! as BoxRecord).data, RawJson.encode('first'));
      expect(c.canUndo, isFalse, reason: 'the repair is no step of its own');
      c.redo();
      expect((c.page.node(_id)! as BoxRecord).data, RawJson.encode('second'));
      // A conversion's step expects the box's content as it left it.
      expect(c.replaceBoxData({_id: 'moved'}), 1);
      c.putRepairedBoxes([commitBox(c.page.node(_id)! as BoxRecord, const _Codec(), 'embedded again')]);
      c.undo();
      expect((c.page.node(_id)! as BoxRecord).data, RawJson.encode('second'));
      c.readOnly = true;
      expect(c.putRepairedBoxes([repaired]), isFalse);
      c.dispose();
    });

    for (final sealed in [true, false]) {
      test('settings taken back from a deleted ${sealed ? 'sealed box: it comes back as sealed' : 'box: it comes back without them'}', () {
        final c = controller([sealed ? _sealed() : _plain()]);
        final before = c.page.node(_id)!.toRaw().text;
        c.delete(_id);
        c.changeRemovedBoxSettings(_id, (_) => null);
        c.undo();
        final back = c.page.node(_id)! as BoxRecord;
        expect(back.data!.decode(), sealed ? 'sealed text' : 'plain text+settings');
        if (sealed) expect(back.toRaw().text, before);
        expect(c.canUndo, isFalse);
        expect(c.canRedo, isTrue);
      });
    }

    test('settings taken back from a deleted box of a type the page disallows: it is not decoded, and comes back as it was', () {
      final c = controller([_plain()]);
      final before = c.page.node(_id)!.toRaw().text;
      c.delete(_id);
      c.disallowedTypes = {'test.note'};
      c.changeRemovedBoxSettings(_id, (_) => fail('the settings were read'));
      c.undo();
      expect(c.page.node(_id)!.toRaw().text, before);
    });

    test('merged content is refused, also at acceptance after a synced change sealed the box', () {
      final other = _read('"type":"test.note","v":1,"rev":"o1","data":"other"').toRaw();
      final open = _read('"type":"test.note","v":1,"rev":"s1","data":"sealed text"')
          .withConflict(BoxConflict.other(node: other, at: 1));
      final c = controller([open]);
      final source = MergeSource.ofConflicted(open);
      expect(c.canResolveWith(_id, source: source), isTrue);
      // A synced change seals the same record (same content and rev).
      final sealedNow = _read('"type":"test.note","v":1,"rev":"s1","data":"sealed text","seal":$_seal')
          .withConflict(BoxConflict.other(node: other, at: 1));
      c.applyExternal(pageWith([sealedNow]), save: false);
      expect(c.canResolveWith(_id, source: source), isFalse);
      final before = writePage(c.page);
      expect(c.resolveWithData(_id, 'merged', source: source), isFalse);
      expect(writePage(c.page), before);
      c.dispose();
    });

    test('Keep the other version changes nothing on a sealed box', () {
      final other = _read('"type":"test.note","v":1,"rev":"o1","data":"other"').toRaw();
      final c = controller([_sealed().withConflict(BoxConflict.other(node: other, at: 1))]);
      final before = writePage(c.page);
      c.resolveKeepTheirs(_id);
      expect(writePage(c.page), before);
      expect(c.canUndo, isFalse);
      c.dispose();
    });

    test('Keep this version keeps the sealed rev and bytes; its Undo restores them', () {
      final other = _read('"type":"test.note","v":1,"rev":"o1","data":"other"').toRaw();
      final conflicted = _sealed().withConflict(BoxConflict.other(node: other, at: 1));
      final c = controller([conflicted]);
      c.resolveKeepMine(_id);
      final kept = c.page.node(_id)! as BoxRecord;
      expect(kept.rev, 's1');
      expect(kept.toRaw().text, _sealed().toRaw().text);
      c.undo();
      expect(c.page.node(_id)!.toRaw().text, conflicted.toRaw().text);
      c.dispose();
    });
  });

  group('allowed on a sealed box', () {
    test('move and resize, with undo', () {
      final c = controller([_sealed()]);
      c.beginGesture(_id);
      c.updateGesture(_id, const Bounds(80, 90, 240, 70), setsHeight: true);
      c.endGesture(_id);
      final moved = c.page.node(_id)! as BoxRecord;
      expect(moved.bounds, const Bounds(80, 90, 240, 70));
      expect(moved.isSealed, isTrue);
      expect(moved.rev, 's1');
      c.undo();
      expect(c.page.node(_id)!.toRaw().text, _sealed().toRaw().text);
      c.dispose();
    });

    test('delete, and Undo restores the seal bytes', () {
      final c = controller([_sealed()]);
      expect(c.canDelete(_id), isTrue);
      c.delete(_id);
      expect(c.page.node(_id), isNull);
      c.undo();
      expect(c.page.node(_id)!.toRaw().text, _sealed().toRaw().text);
      c.dispose();
    });
  });

  group('label', () {
    test('setLabel is one undo step on an unsealed box and refused on a sealed one', () {
      final c = controller([_plain()]);
      expect(c.setLabel(_id, BoxLabel.digest), isTrue);
      expect((c.page.node(_id)! as BoxRecord).label, BoxLabel.digest);
      expect((c.page.node(_id)! as BoxRecord).rev, 'p1', reason: 'header only');
      c.undo();
      expect(c.page.node(_id)!.toRaw().text, _plain().toRaw().text);
      c.redo();
      expect((c.page.node(_id)! as BoxRecord).label, BoxLabel.digest);
      c.dispose();

      final s = controller([_sealed()]);
      expect(s.canSetLabel(_id), isFalse);
      expect(s.setLabel(_id, null), isFalse);
      expect(s.canUndo, isFalse);
      s.dispose();
    });

    test('a disallowed box can be labelled; its data is untouched', () {
      final c = controller([_plain()]);
      c.disallowedTypes = const {'test.note'};
      expect(c.setLabel(_id, BoxLabel.source), isTrue);
      expect((c.page.node(_id)! as BoxRecord).data!.text, '"plain text"');
      c.dispose();
    });
  });

  // What a passphrase change asks of the controller (0009).
  group('a commit that ends the content history of its box', () {
    BoxRecord other(String id, {String data = 'other'}) => BoxRecord.create(
      id: id,
      typeId: 'test.note',
      dataVersion: 1,
      bounds: const Bounds(400, 50, 200, 60),
      data: RawJson.encode(data),
      snapshotText: data,
      rev: 'o1',
    );
    Object? data(CanvasController c, String id) => (c.page.node(id)! as BoxRecord).data!.decode();
    double? x(CanvasController c) => c.page.node(_id)?.bounds?.x;
    void move(CanvasController c) => c
      ..beginGesture(_id)
      ..updateGesture(_id, const Bounds(70, 50, 200, 60), setsHeight: false)
      ..endGesture(_id);

    for (final undone in [false, true]) {
      test('its data steps go${undone ? ', undone ones too' : ''}; its move and the other box\'s part of one step stay', () {
        final c = controller([_plain(), other('b')]);
        move(c);
        c.replaceBoxData({_id: 'replaced', 'b': 'replaced'});
        if (undone) {
          c.undo();
          c.undo();
        }
        expect(c.commit(_id, 'wrapped', endContentHistory: true), isNotNull);
        expect((c.takeEndedContentHistory(_id), c.takeEndedContentHistory(_id)), (true, false), reason: 'told once');
        final step = undone ? c.redo : c.undo;
        step();
        step();
        expect((c.canUndo, c.canRedo), (undone, !undone));
        expect((data(c, _id), data(c, 'b')), ('wrapped', undone ? 'replaced' : 'other'));
        expect(x(c), undone ? 70 : 50);
        c.dispose();
      });
    }

    for (final both in [false, true]) {
      test('the step of ${both ? 'Place both' : 'a kept version'} goes whole, and what was placed stays', () {
        final c = controller([
          _plain().withConflict(
            BoxConflict.other(node: _read('"type":"test.note","v":1,"rev":"o1","data":"theirs"', text: 'theirs').toRaw(), at: 1),
          ),
        ]);
        both ? c.resolveKeepBoth(_id) : c.resolveKeepTheirs(_id);
        expect(c.canUndo, isTrue);
        c.commit(_id, 'wrapped', endContentHistory: true);
        expect((c.takeEndedContentHistory(_id), c.canUndo, c.canRedo), (true, false, false));
        expect(c.page.nodes, hasLength(both ? 2 : 1));
        expect(data(c, _id), 'wrapped');
        // Later steps are ordinary ones.
        c.replaceBoxData({_id: 'later'});
        c.undo();
        expect(data(c, _id), 'wrapped');
        c.dispose();
      });
    }

    test('Redo that typing ended, and that "it was no edit" would give back, goes with the rest', () {
      for (final ended in [false, true]) {
        final c = controller([_plain()]);
        c.replaceBoxData({_id: 'replaced'});
        c.undo();
        c.commit(_id, 'typed');
        expect(c.canRedo, isFalse);
        if (ended) c.commit(_id, 'wrapped', endContentHistory: true);
        c.committedView(_id);
        expect(c.canRedo, !ended);
        c.dispose();
      }
    });

    test('its deletion is still undone and redone, with the data it had', () {
      final c = controller([_plain()]);
      c.replaceBoxData({_id: 'replaced'});
      c.commit(_id, 'wrapped', endContentHistory: true);
      c.delete(_id);
      c.undo();
      expect((data(c, _id), c.canUndo), ('wrapped', false));
      c.commit(_id, 'again', endContentHistory: true);
      expect(c.takeEndedContentHistory(_id), isFalse, reason: 'nothing was lost');
      c.redo();
      expect(c.page.node(_id), isNull);
      c.undo();
      expect((data(c, _id), c.canUndo), ('again', false));
      c.dispose();
    });

    test('refused, on a read-only page, a sealed box or a disallowed type: every step stays', () {
      for (final why in ['read-only', 'sealed', 'disallowed']) {
        final c = controller([why == 'sealed' ? _sealed() : _plain(), other('b')]);
        move(c);
        if (why != 'sealed') c.replaceBoxData({_id: 'replaced'});
        final before = writePage(c.page);
        if (why == 'read-only') c.readOnly = true;
        if (why == 'disallowed') c.disallowedTypes = {'test.note'};
        expect(c.commit(_id, 'wrapped', endContentHistory: true), isNull);
        expect(c.takeEndedContentHistory(_id), isFalse);
        c
          ..readOnly = false
          ..disallowedTypes = const {};
        expect(writePage(c.page), before);
        if (why != 'sealed') {
          c.undo();
          expect(data(c, _id), 'plain text', reason: why);
        }
        c.undo();
        expect((x(c), c.canUndo), (50, false), reason: why);
        c.dispose();
      }
    });
  });

  test('attachment conversion skips a sealed box', () async {
    final c = controller([_sealed()]);
    final before = writePage(c.page);
    final r = await convertPageAttachments(c, _NoStore(), AttachmentStorage.embedded);
    expect(r.changed, 0);
    expect(writePage(c.page), before);
    c.dispose();
  });

  group('on screen', () {
    Future<void> pump(WidgetTester t, CanvasController c) async {
      t.view.physicalSize = const Size(1000, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
      await t.pump();
    }

    testWidgets('a sealed box renders read-only with its label, and keeps its grip', (t) async {
      final c = controller([_sealed()]);
      await pump(t, c);
      expect(find.byKey(const ValueKey('view-$_id')), findsOneWidget);
      expect(find.byKey(const ValueKey('editor-$_id')), findsNothing);
      expect(find.text('SNAPSHOT'), findsOneWidget);
      expect(find.byKey(const ValueKey('box-chrome-$_id')), findsOneWidget, reason: 'selection and move stay');
      c.dispose();
    });

    testWidgets('an older build\'s edit shows "changed after sealing" and stays read-only', (t) async {
      final c = controller([_sealed(rev: 's2', extra: ',"baseRev":"s1"')]);
      await pump(t, c);
      expect(find.text('SNAPSHOT · changed after sealing'), findsOneWidget);
      expect(find.byKey(const ValueKey('editor-$_id')), findsNothing);
      c.dispose();
    });

    testWidgets('a labelled box shows its label and stays editable', (t) async {
      final c = controller([_plain().withLabel(BoxLabel.digest)]);
      await pump(t, c);
      expect(find.text('DIGEST'), findsOneWidget);
      expect(find.byKey(const ValueKey('editor-$_id')), findsOneWidget);
      c.dispose();
    });

    testWidgets('the label commands label the selected box, and are off on a sealed one', (t) async {
      final c = controller([_plain()]);
      final key = GlobalKey<PageCanvasState>();
      t.view.physicalSize = const Size(1000, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(key: key, controller: c))));
      c.select(_id);
      await t.pump();
      expect(await key.currentState!.commands.invoke(CanvasCommands.labelOf(BoxLabel.source)), isTrue);
      expect((c.page.node(_id)! as BoxRecord).label, BoxLabel.source);
      expect(key.currentState!.commands[CanvasCommands.labelOf(BoxLabel.source)]!.checked, isTrue);
      c.dispose();

      final s = controller([_sealed()]);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(key: GlobalKey<PageCanvasState>(), controller: s))));
      s.select(_id);
      await t.pump();
      final st = t.state<PageCanvasState>(find.byType(PageCanvas));
      expect(st.commands[CanvasCommands.labelOf(null)]!.enabled, isFalse);
      s.dispose();
    });

    testWidgets('the issues dialog refuses Keep the other version on a sealed box and says why', (t) async {
      final other = _read('"type":"test.note","v":1,"rev":"o1","data":"other"').toRaw();
      final c = controller([_sealed().withConflict(BoxConflict.other(node: other, at: 1))]);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => showPageIssues(context, c), child: const Text('open')),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      final button = t.widget<OutlinedButton>(find.byKey(const ValueKey('conflict-keep-theirs')));
      expect(button.onPressed, isNull);
      expect(find.text('Place both to keep the other version.'), findsOneWidget);
      c.dispose();
    });
  });
}
