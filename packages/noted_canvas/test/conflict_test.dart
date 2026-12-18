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
  bool isEmpty(String data) => data.trim().isEmpty;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  const _Module();
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

BoxRecord _box(String id, String text, {Bounds? at}) => BoxRecord.create(
  id: id,
  typeId: 'test.text',
  dataVersion: 1,
  bounds: at ?? const Bounds(100, 100, 200, 60),
  data: RawJson.encode(text),
  snapshotText: text,
  rev: 'r-$id-$text',
);

void main() {
  late ModuleRegistry modules;
  late List<NotedPage> saved;

  setUp(() {
    modules = ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true);
    saved = [];
  });

  final mine = _box('a', 'mine');
  final theirs = _box('a', 'theirs');
  final conflicted = mine.withConflict(
    BoxConflict.other(node: theirs.toRaw(), at: DateTime(2026, 10, 25, 9, 5).millisecondsSinceEpoch),
  );
  final deletedFlag = mine.withConflict(BoxConflict.deleted(at: 5));

  CanvasController controllerOf(BoxRecord b) => CanvasController(
    NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(b),
    modules,
    onChanged: saved.add,
  );

  group('empty box removal', () {
    test('a conflicted box left empty keeps its box and its other version', () {
      final c = controllerOf(
        _box('a', '').withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5)),
      );
      c.setEditing('a', true);
      c.setEditing('a', false);
      final n = c.page.node('a');
      expect(n, isA<BoxRecord>());
      expect((n! as BoxRecord).isConflicted, isTrue);
      expect(c.page.nodes, hasLength(1));
    });

    test('a box whose recorded conflict entry is unreadable (a newer format) is kept too', () {
      final text = _box('a', '').toRaw().text.replaceFirst(
        '"noted":{',
        '"noted":{"conflicts":[{"future":true}],',
      );
      final box = BoxRecord.tryRead(RawObject.parse(text), RawJson.trusted(text))!;
      expect(box.isConflicted, isFalse);
      final c = controllerOf(box);
      c.setEditing('a', true);
      c.setEditing('a', false);
      expect(c.page.node('a'), isNotNull);
    });

    test('an empty box with no conflict is still removed', () {
      final c = controllerOf(_box('a', ''));
      c.setEditing('a', true);
      c.setEditing('a', false);
      expect(c.page.nodes, isEmpty);
    });
  });

  group('resolutions', () {
    test('keep mine, and undo', () {
      final c = controllerOf(conflicted);
      c.resolveKeepMine('a');
      final n = c.page.node('a')! as BoxRecord;
      expect(n.isConflicted, isFalse);
      expect(n.toRaw(), mine.toRaw());
      c.undo();
      expect((c.page.node('a')! as BoxRecord).isConflicted, isTrue);
      c.redo();
      expect((c.page.node('a')! as BoxRecord).isConflicted, isFalse);
    });

    test('keep theirs replaces the box; undo brings mine back', () {
      final c = controllerOf(conflicted);
      c.resolveKeepTheirs('a');
      final n = c.page.node('a')! as BoxRecord;
      expect(n.snapshotText, 'theirs');
      expect(n.isConflicted, isFalse);
      expect(c.page.nodes, hasLength(1));
      c.undo();
      final back = c.page.node('a')! as BoxRecord;
      expect(back.snapshotText, 'mine');
      expect(back.isConflicted, isTrue);
    });

    test('keep both adds the other version to the right with a new id', () {
      final c = controllerOf(conflicted);
      c.resolveKeepBoth('a');
      expect(c.page.nodes, hasLength(2));
      final a = c.page.node('a')! as BoxRecord;
      final other = c.page.nodes.last as BoxRecord;
      expect(a.isConflicted, isFalse);
      expect(a.snapshotText, 'mine');
      expect(other.id, isNot('a'));
      expect(other.snapshotText, 'theirs');
      expect(other.isConflicted, isFalse);
      expect(other.bounds.x, greaterThanOrEqualTo(a.bounds.x + a.bounds.width));
      expect(other.bounds.y, a.bounds.y);
      // One undo step takes both changes back.
      c.undo();
      expect(c.page.nodes, hasLength(1));
      expect((c.page.node('a')! as BoxRecord).isConflicted, isTrue);
      c.redo();
      expect(c.page.nodes, hasLength(2));
      expect(c.conflictedBoxes, isEmpty);
    });

    // Design t3-held-version, rule 3: the page's in-memory carriers and madeHere.
    test('keep both writes carriers as it creates the box; it survives edits, delete and Undo; made-here boxes are apart', () {
      final c = controllerOf(conflicted);
      c.resolveKeepBoth('a');
      final other = c.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != 'a');
      final recorded = conflicted.conflicts.first.node!;
      expect(c.carriers[other.id], {recorded}, reason: 'written by the command itself, before the page is saved');
      expect(c.madeHere, isNot(contains(other.id)), reason: 'not a box made by anything but Place both');
      c.delete(other.id);
      c.undo();
      expect(c.page.node(other.id), isNotNull);
      expect(c.carriers[other.id], {recorded}, reason: 'it survives delete and Undo');
      // Another box this session made (a new box) is in madeHere and has no carriers.
      final made = c.createBoxAt(const Bounds(500, 500, 100, 50));
      expect(c.madeHere, contains(made.id));
      expect(c.carriers.containsKey(made.id), isFalse);
      // A box that arrives from disk is not one this session made.
      final arriving = _box('z', 'from disk', at: const Bounds(900, 900, 100, 50));
      c.applyExternal(c.page.insertNode(arriving), save: false);
      expect(c.madeHere, isNot(contains('z')));
    });

    // Keep this version settles a record: no box carries it for the re-check any more.
    test('keep this version drops the settled record from the carriers', () {
      final c = controllerOf(conflicted);
      c.carriers['x'] = {conflicted.conflicts.first.node!};
      c.resolveKeepMine('a');
      expect(c.carriers['x'], isEmpty);
    });

    test('deleted on the other side: keep or delete, both undoable', () {
      final c = controllerOf(deletedFlag);
      expect(c.hasConflicts, isTrue);
      c.resolveKeepMine('a');
      expect(c.page.nodes, hasLength(1));
      expect(c.hasConflicts, isFalse);
      c.undo();
      c.resolveDelete('a');
      expect(c.page.nodes, isEmpty);
      c.undo();
      expect((c.page.node('a')! as BoxRecord).isConflicted, isTrue);
    });
  });

  test('applyExternal swaps the page and saves only when asked', () {
    final c = controllerOf(mine);
    final next = c.page.replaceNode(theirs);
    c.applyExternal(next, save: false);
    expect(saved, isEmpty);
    expect((c.page.node('a')! as BoxRecord).snapshotText, 'theirs');
    c.applyExternal(c.page.removeNode('a'));
    expect(saved, hasLength(1));
  });
}
