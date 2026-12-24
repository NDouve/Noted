// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The list of copies edited in another app, when the page changes around it.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';

/// A store whose check of a stored file waits for [gates] by file name.
class _SlowStore extends WorkingCopyFakeStore {
  final Map<String, Completer<void>> gates = {};
  int verifies = 0;

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) async {
    verifies++;
    await gates[fileName]?.future;
    return super.verify(fileName, size: size);
  }
}

void main() {
  late CanvasController c;
  late _SlowStore s;

  Uint8List bytes(String text) => Uint8List.fromList(utf8.encode(text));
  final pdf = bytes('%PDF-1.7 fake');
  final edit = bytes('edited in another app');
  final wrong = Uint8List.fromList([for (final b in edit) b ^ 1]);
  final file = '${contentHash(pdf)}.pdf';
  final editFile = '${contentHash(edit)}.pdf';
  final label = find.byKey(const ValueKey('edited-copies'));
  const onPage = 'This edit is already on the page.';

  AttachmentRef inFolder(Uint8List of, String file) =>
      AttachmentRef(name: 'Plan.pdf', size: of.length, hash: contentHash(of), file: file);
  AttachmentRef embedded(Uint8List of, {Uint8List? holding}) =>
      AttachmentRef(name: 'Plan.pdf', size: of.length, hash: contentHash(of), bytes: holding ?? of);

  BoxRecord fileBox(String id, AttachmentRef ref, {double y = 40}) => BoxRecord.create(
    id: id,
    typeId: FileCodec.id,
    dataVersion: const FileCodec().dataVersion,
    bounds: Bounds(40, y, 280, 64),
    data: RawJson.encode(const FileCodec().encode(FileData(ref: ref))),
    snapshotText: '[file: Plan.pdf]',
    rev: 'r',
  ).withFixedHeight(true);

  List<BoxRecord> boxes() => c.page.nodes.whereType<BoxRecord>().toList();

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump();
  }

  // The page with box b, whose file (or [ref]) was saved in another app.
  Future<void> show(WidgetTester t, {AttachmentRef? ref, List<BoxRecord> more = const []}) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final n in [fileBox('b', ref ?? inFolder(pdf, file)), ...more]) {
      page = page.insertNode(n);
    }
    c = CanvasController(
      page,
      ModuleRegistry()..register(const FileModule(), isDefault: true),
      onChanged: (_) {},
    );
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        home: Scaffold(body: PageCanvas(controller: c, attachments: s)),
      ),
    );
    await settle(t);
  }

  Future<void> openList(WidgetTester t) async {
    await t.tap(label);
    // Past the wait in which it could be a double click.
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
  }

  Future<void> chooseImport(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('import-copy-copy-1')));
    await t.pumpAndSettle();
  }

  // Sync brings box c with [ref].
  void arrive(AttachmentRef ref) => c.applyExternal(c.page.insertNode(fileBox('c', ref, y: 200)), save: false);

  setUp(() => s = _SlowStore()..folder[file] = pdf);

  group('a box with the edit arrives (run-diff-2 R-2)', () {
    for (final kept in ['embedded', 'in the folder']) {
      AttachmentRef arriving() {
        if (kept == 'embedded') return embedded(edit);
        s.folder[editFile] = edit;
        return inFolder(edit, editFile);
      }

      testWidgets('$kept, while the list is open: nothing is read or added, and the user is told', (t) async {
        await show(t);
        await openList(t);
        arrive(arriving());
        await t.pumpAndSettle();
        await chooseImport(t);
        expect([for (final b in boxes()) b.id], ['b', 'c']);
        expect(s.notices, [onPage]);
        expect(s.snapshots, 0);
        expect(label, findsNothing);
      });

      testWidgets('$kept, while the copy is read: nothing is stored or added, and the user is told', (t) async {
        await show(t);
        s.duringSnapshot = () => arrive(arriving());
        s.duringPut = () => fail('the edit was stored again');
        await openList(t);
        await chooseImport(t);
        expect([for (final b in boxes()) b.id], ['b', 'c']);
        expect(s.notices, [onPage]);
      });

      testWidgets('$kept, while the copy is stored: nothing is added, and the user is told', (t) async {
        await show(t);
        s.duringPut = () => arrive(arriving());
        await openList(t);
        await chooseImport(t);
        expect([for (final b in boxes()) b.id], ['b', 'c']);
        expect(s.notices, [onPage]);
      });
    }

    testWidgets('and is not verified yet: it is verified before anything is added', (t) async {
      await show(t);
      await openList(t);
      s.folder[editFile] = edit;
      final gate = s.gates[editFile] = Completer<void>();
      arrive(inFolder(edit, editFile));
      await t.pumpAndSettle();
      await chooseImport(t);
      expect(boxes(), hasLength(2));
      expect(s.notices, isEmpty, reason: 'still being checked');
      gate.complete();
      await t.pumpAndSettle();
      expect(boxes(), hasLength(2));
      expect(s.notices, [onPage]);
    });

    testWidgets('and is gone again: the edit is imported', (t) async {
      await show(t);
      await openList(t);
      arrive(embedded(edit));
      await t.pumpAndSettle();
      c.applyExternal(c.page.removeNode('c'), save: false);
      await t.pumpAndSettle();
      await chooseImport(t);
      expect(boxes(), hasLength(2));
      expect(boxes().last.id, isNot('c'));
      expect(s.notices, isEmpty);
    });

    testWidgets('but its embedded data is damaged: the edit is imported', (t) async {
      await show(t);
      await openList(t);
      arrive(embedded(edit, holding: wrong));
      await t.pumpAndSettle();
      await chooseImport(t);
      expect(boxes(), hasLength(3));
      expect(s.notices, isEmpty);
    });

    testWidgets('but its file is damaged since, and nobody said so: the edit is imported', (t) async {
      await show(t);
      await openList(t);
      final other = '${contentHash(edit)}.txt';
      s.folder[other] = edit;
      arrive(inFolder(edit, other));
      await t.pumpAndSettle();
      expect(label, findsNothing, reason: 'it was whole');
      s.folder[other] = wrong;
      await chooseImport(t);
      expect(boxes(), hasLength(3));
      expect(s.notices.single, contains('is damaged'));
    });
  });

  testWidgets('a check that never ends does not hold up the import: the box is not known to have the edit', (t) async {
    await show(t);
    await openList(t);
    final other = '${contentHash(edit)}.txt';
    s.folder[other] = edit;
    final gate = s.gates[other] = Completer<void>();
    arrive(inFolder(edit, other));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('import-copy-copy-1')));
    // A bounded wait each before the copy is read, stored and added.
    for (var i = 0; i < 3; i++) {
      await t.pumpAndSettle();
      expect(boxes(), hasLength(2));
      await t.pump(const Duration(seconds: 5));
    }
    await t.pumpAndSettle();
    expect(boxes(), hasLength(3));
    expect(s.notices, isEmpty);
    gate.complete();
    await t.pumpAndSettle();
  });

  group('the original can\'t be opened (run-diff-2 R-3)', () {
    final damaged = embedded(pdf, holding: wrong);
    final originals = {
      'its embedded data is damaged': damaged,
      'its stored name is not one': inFolder(pdf, '../x.pdf'),
      'its stored name is another file\'s': inFolder(pdf, editFile),
      'its file is gone': inFolder(pdf, '${contentHash(pdf)}.txt'),
    };

    for (final MapEntry(key: why, value: ref) in originals.entries) {
      testWidgets('$why: its edits are listed and imported, and it stays as it is', (t) async {
        await show(t, ref: ref);
        final before = boxes().single.toRaw().text;
        expect(label, findsOneWidget);
        expect(t.takeException(), isNull);
        await openList(t);
        await chooseImport(t);
        expect(boxes(), hasLength(2));
        expect(boxes().first.toRaw().text, before);
        expect(s.folder[editFile], edit);
        expect(label, findsNothing);
        expect(s.openedCopies, isEmpty);
      });
    }

    testWidgets('its embedded data is damaged: it opens nothing, and the user is told', (t) async {
      await show(t, ref: damaged);
      expect(label, findsOneWidget);
      final name = find.byKey(const ValueKey('file-box-name'));
      await t.tap(name);
      await t.pump(const Duration(milliseconds: 100));
      await t.tap(name);
      await t.pumpAndSettle();
      expect(s.openedCopies, isEmpty);
      expect(s.opened, isEmpty);
      expect(s.notices.single, contains('is damaged'));
    });

    testWidgets('its data is damaged while the box is shown: its edits stay listed', (t) async {
      await show(t, ref: embedded(pdf));
      expect(label, findsOneWidget);
      c.applyExternal(c.page.replaceNode(fileBox('b', damaged)), save: false);
      await t.pumpAndSettle();
      expect(label, findsOneWidget);
    });

    testWidgets('its hash is not one: no copies are looked for', (t) async {
      await show(t, ref: AttachmentRef(name: 'Plan.pdf', size: 3, hash: '../x', file: file));
      expect(label, findsNothing);
      expect(s.looks, 0);
    });
  });

  for (final edits in [true, false]) {
    testWidgets('"File not found" ${edits ? 'with' : 'without'} edits keeps the side padding of a file box', (t) async {
      final long = '${'Quarterly plan ' * 12}end.pdf';
      final ref = AttachmentRef(name: long, size: 3, hash: contentHash(edits ? pdf : wrong), file: '../x.pdf');
      await show(t, ref: ref);
      expect(label, edits ? findsOneWidget : findsNothing);
      final text = find.byKey(const ValueKey('file-box-not-found'));
      final box = t.getRect(find.byTooltip('File not found: $long'));
      final side = NotedMetrics.of(t.element(text)).space3;
      expect(box.width, greaterThan(200), reason: 'the whole box, not the text');
      expect(t.getRect(text).left - box.left, greaterThanOrEqualTo(side));
      expect(box.right - t.getRect(text).right, greaterThanOrEqualTo(side));
    });
  }
}
