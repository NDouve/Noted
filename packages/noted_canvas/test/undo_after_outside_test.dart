// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  const _Module();
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) =>
      Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) =>
      Text(box.data);
}

/// Sets the box's text; its inverse sets it back.
class _SetText implements BoxEdit {
  const _SetText(this.to);
  final String to;
  @override
  (Object?, BoxEdit) apply(Object? data) => (to, _SetText(data! as String));
}

BoxRecord _box(String id, String text, {Bounds? at, String? rev}) =>
    BoxRecord.create(
      id: id,
      typeId: 'test.text',
      dataVersion: 1,
      bounds: at ?? const Bounds(100, 100, 200, 60),
      data: RawJson.encode(text),
      snapshotText: text,
      rev: rev ?? 'r-$id-$text',
    );

void main() {
  late ModuleRegistry modules;
  late List<bool> refused;

  setUp(() {
    modules = ModuleRegistry()
      ..register(const _Module(), alwaysOn: true, isDefault: true);
    refused = [];
  });

  final base = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));

  CanvasController controllerOf(List<BoxRecord> boxes) {
    var p = base;
    for (final b in boxes) {
      p = p.insertNode(b);
    }
    return CanvasController(p, modules)..onHistoryRefused = refused.add;
  }

  String textOf(CanvasController c, String id) =>
      ((c.page.node(id)! as BoxRecord).data!.decode()! as String);

  NotedPage movedOutside(NotedPage p, String id, Bounds b) =>
      p.replaceNode((p.node(id)! as BoxRecord).withBounds(b));

  NotedPage editedOutside(NotedPage p, String id, String text) =>
      p.replaceNode(commitBox(p.node(id)! as BoxRecord, const _Codec(), text));

  group('gesture', () {
    test('an outside move during the drag refuses the undo of the drag', () {
      final c = controllerOf([_box('a', 'x')]);
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(150, 100, 200, 60));
      c.applyExternal(
        movedOutside(c.page, 'a', const Bounds(400, 400, 200, 60)),
      );
      c.endGesture('a');
      expect(c.canUndo, isTrue);
      final before = c.page;
      c.undo();
      expect(refused, [false]);
      expect(identical(c.page, before), isTrue);
    });

    test(
      'an outside change to something else during the drag leaves undo working',
      () {
        final c = controllerOf([_box('a', 'x'), _box('b', 'y')]);
        c.beginGesture('a');
        c.updateGesture('a', const Bounds(150, 100, 200, 60));
        c.applyExternal(editedOutside(c.page, 'b', 'other'));
        c.endGesture('a');
        c.undo();
        expect(refused, isEmpty);
        expect(c.page.node('a')!.bounds!.x, 100);
      },
    );

    test('a drag with no outside change undoes', () {
      final c = controllerOf([_box('a', 'x')]);
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(150, 100, 200, 60));
      c.endGesture('a');
      c.undo();
      expect(c.page.node('a')!.bounds!.x, 100);
      expect(refused, isEmpty);
    });

    test('an outside move after the gesture ended also refuses', () {
      final c = controllerOf([_box('a', 'x')]);
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(150, 100, 200, 60));
      c.endGesture('a');
      c.applyExternal(
        movedOutside(c.page, 'a', const Bounds(400, 400, 200, 60)),
      );
      c.undo();
      expect(refused, [false]);
      expect(c.page.node('a')!.bounds!.x, 400);
    });
  });

  group('tool session', () {
    // What the eraser does: it captures the box on the first touch, edits as
    // it goes and records at the end of the drag.
    void startSession(CanvasController c) {
      c.beginToolMark();
      c.beginToolSession();
    }

    test('recordChange after an outside edit of the same box is refused', () {
      final c = controllerOf([_box('a', 'x')]);
      startSession(c);
      c.editBox('a', 'erased');
      c.applyExternal(editedOutside(c.page, 'a', 'theirs'));
      c.recordChange(const PageChange.content('a', _SetText('x')));
      c.endToolSession();
      c.undo();
      expect(refused, [false]);
      expect(textOf(c, 'a'), 'theirs');
    });

    test('recordChange with no outside change undoes', () {
      final c = controllerOf([_box('a', 'x')]);
      startSession(c);
      c.editBox('a', 'erased');
      c.recordChange(const PageChange.content('a', _SetText('x')));
      c.endToolSession();
      c.undo();
      expect(textOf(c, 'a'), 'x');
    });

    test('an emptied box deleted after a merge into it is not put back', () {
      final first = _box('a', 'x');
      final c = controllerOf([first]);
      startSession(c);
      c.editBox('a', 'erased');
      c.applyExternal(editedOutside(c.page, 'a', 'merged strokes'));
      c.delete('a', undoTo: first);
      c.endToolSession();
      expect(c.page.node('a'), isNull);
      c.undo();
      expect(refused, [false]);
      expect(c.page.node('a'), isNull);
    });

    test('an emptied box with no outside change is put back whole', () {
      final first = _box('a', 'x');
      final c = controllerOf([first]);
      startSession(c);
      c.editBox('a', 'erased');
      c.delete('a', undoTo: first);
      c.endToolSession();
      c.undo();
      expect(textOf(c, 'a'), 'x');
    });

    test('the mark closes with the session, and a start that makes none', () {
      final c = controllerOf([_box('a', 'x')]);
      startSession(c);
      c.endToolSession();
      // A later outside change doesn't reach a record made without a session.
      c.applyExternal(editedOutside(c.page, 'a', 'theirs'));
      c.recordChange(const PageChange.content('a', _SetText('x')));
      c.undo();
      expect(refused, isEmpty);

      c.beginToolMark();
      c.abandonToolMark(); // Tool.start returned null
      c.applyExternal(editedOutside(c.page, 'a', 'theirs again'));
      c.recordChange(const PageChange.content('a', _SetText('x')));
      c.undo();
      expect(refused, isEmpty);
    });

    test('a mark left by readOnly = true is closed', () {
      final c = controllerOf([_box('a', 'x')]);
      startSession(c);
      c.readOnly = true;
      c.readOnly = false;
      c.applyExternal(editedOutside(c.page, 'a', 'theirs'));
      c.recordChange(const PageChange.content('a', _SetText('x')));
      c.undo();
      expect(refused, isEmpty);
      expect(textOf(c, 'a'), 'x');
    });
  });

  group('pen', () {
    test(
      'a stroke after a union merge into its box undoes (in a tool session)',
      () {
        final c = controllerOf([_box('a', 'x')]);
        c.beginToolMark();
        c.beginToolSession();
        c.applyExternal(editedOutside(c.page, 'a', 'x+theirs'));
        // The pen diffs from the current data at the end of the stroke: never
        // stale, so editBox gets no `since`.
        c.editBox('a', 'x+theirs+mine', undo: const _SetText('x+theirs'));
        c.endToolSession();
        c.undo();
        expect(refused, isEmpty);
        expect(textOf(c, 'a'), 'x+theirs');
      },
    );
  });

  group('after a refusal', () {
    test('listeners are told, and nothing is saved', () {
      final saved = <NotedPage>[];
      final c = CanvasController(
        base.insertNode(_box('a', 'x')),
        modules,
        onChanged: saved.add,
      )..onHistoryRefused = refused.add;
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(150, 100, 200, 60));
      c.endGesture('a');
      c.applyExternal(
        movedOutside(c.page, 'a', const Bounds(400, 400, 200, 60)),
      );
      saved.clear();
      expect(c.canUndo, isTrue);
      var told = 0;
      var undoWasOn = true;
      c.addListener(() {
        told++;
        undoWasOn = c.canUndo;
      });
      c.undo();
      expect(refused, [false]);
      expect(told, 1);
      expect(undoWasOn, isFalse, reason: 'the stack is empty now');
      expect(saved, isEmpty);
    });
  });

  group('keep both', () {
    test('an outside edit of the original refuses the whole step; the next press undoes the one below', () {
      final mine = _box('a', 'mine');
      final theirs = _box('a', 'theirs');
      final conflicted = mine.withConflict(
        BoxConflict.other(node: theirs.toRaw(), at: 1),
      );
      final c = controllerOf([conflicted, _box('z', 'zed')]);
      c.insertBox(_box('below', 'step below'));
      c.resolveKeepBoth('a');
      final copy = c.page.nodes
          .where((n) => n.id != 'a' && n.id != 'z' && n.id != 'below')
          .single;
      c.applyExternal(editedOutside(c.page, 'a', 'edited elsewhere'));
      c.undo();
      expect(refused, [false]);
      expect(
        c.page.node(copy.id),
        isNotNull,
        reason: 'the copy is the other version',
      );
      expect(textOf(c, 'a'), 'edited elsewhere');
      c.undo();
      expect(refused, [false], reason: 'the second press is not refused');
      expect(c.page.node('below'), isNull);
      expect(c.page.node(copy.id), isNotNull);
    });
  });

  group('callback and routes', () {
    test('redo refused reports redo true', () {
      final c = controllerOf([_box('a', 'x')]);
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(150, 100, 200, 60));
      c.endGesture('a');
      c.undo();
      c.applyExternal(
        movedOutside(c.page, 'a', const Bounds(400, 400, 200, 60)),
      );
      c.redo();
      expect(refused, [true]);
      expect(c.page.node('a')!.bounds!.x, 400);
    });

    test(
      'applyExternalMeta: a background set elsewhere refuses the undo of ours',
      () {
        final c = controllerOf([_box('a', 'x')]);
        c.setBackground(PageBackground.dots);
        c.applyExternalMeta(c.page.meta.withBackground(PageBackground.graph));
        expect(c.page.meta.background, PageBackground.graph);
        c.undo();
        expect(refused, [false]);
        expect(c.page.meta.background, PageBackground.graph);
      },
    );

    test('updateMeta (an own edit) does not refuse', () {
      final c = controllerOf([_box('a', 'x')]);
      c.setBackground(PageBackground.dots);
      c.updateMeta(c.page.meta.withBackground(PageBackground.graph));
      c.undo();
      expect(refused, isEmpty);
      expect(c.page.meta.background, PageBackground.plain);
    });

    test('an unrelated outside change leaves undo working', () {
      final c = controllerOf([_box('a', 'x'), _box('b', 'y')]);
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(150, 100, 200, 60));
      c.endGesture('a');
      c.applyExternal(editedOutside(c.page, 'b', 'other'));
      c.undo();
      expect(refused, isEmpty);
      expect(c.page.node('a')!.bounds!.x, 100);
    });

    test('an own unrecorded change (commit) does not refuse the undo', () {
      final mine = _box('a', 'mine');
      final conflicted = mine.withConflict(
        BoxConflict.other(node: _box('a', 'theirs').toRaw(), at: 1),
      );
      final c = controllerOf([conflicted]);
      c.resolveKeepTheirs('a');
      c.commit('a', 'typed after');
      c.undo();
      expect(refused, isEmpty);
      expect(textOf(c, 'a'), 'mine');
    });

    test('a blocked top step stays and shows no notice', () {
      final c = controllerOf([_box('a', 'x')]);
      c.editBox('a', 'y', undo: const _SetText('x'));
      c.applyExternal(editedOutside(c.page, 'a', 'theirs'));
      c.disallowedTypes = {'test.text'};
      c.undo();
      expect(refused, isEmpty);
      expect(c.canUndo, isFalse);
      c.disallowedTypes = const {};
      expect(c.canUndo, isTrue);
    });

    test('a read-only controller never calls the notice', () {
      final c = controllerOf([_box('a', 'x')]);
      c.readOnly = true;
      c.undo();
      expect(refused, isEmpty);
    });
  });

  group('Redo after a commit without a step', () {
    CanvasController undone() {
      final c = controllerOf([_box('a', 'old|day'), _box('b', 'y')]);
      c.editBox('a', 'edited|day', undo: const _SetText('old|day'));
      c.undo();
      expect(textOf(c, 'a'), 'old|day');
      expect(c.canRedo, isTrue);
      return c;
    }

    test('an edit ends it, and no later commit brings it back', () {
      final c = undone();
      c.commit('a', 'typed|day');
      expect(c.canRedo, isFalse);
      c.commit('a', 'typed|day'); // nothing changed
      c.recordEditOver('a', isEdit: false);
      expect(c.canRedo, isFalse);
      c.redo();
      expect(textOf(c, 'a'), 'typed|day');
      c.commit('a', 'typed|week');
      c.recordEditOver('a', isEdit: false);
      expect(c.canRedo, isFalse);
    });

    test('a commit that was no edit keeps it, also when told twice', () {
      final c = undone();
      c.commit('a', 'old|week');
      c.recordEditOver('a', isEdit: false);
      c.recordEditOver('a', isEdit: false);
      expect(c.canRedo, isTrue);
    });

    test('another view goes into the whole versions that a redo puts back, one after another', () {
      Object? week(Object? data) => (data! as String).replaceAll('|day', '|week');
      final c = controllerOf([_box('a', 'one|day'), _box('b', 'y')]);
      c.replaceBoxData({'a': 'two|day', 'b': 'z'});
      c.replaceBoxData({'a': 'three|day'});
      c
        ..undo()
        ..undo();
      expect((textOf(c, 'a'), textOf(c, 'b')), ('one|day', 'y'));
      c.commit('a', 'one|week');
      c.committedView('a', show: week);
      c.redo();
      expect((textOf(c, 'a'), textOf(c, 'b')), ('two|week', 'z'));
      c.redo();
      expect(textOf(c, 'a'), 'three|week');
      expect(refused, isEmpty);
    });
  });
}
