// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A Collection box in the real notebook: what this version doesn't know in it
// survives saves, moves, templates and duplicates; two devices' edits are both
// kept, and so is a value that is being typed when the other device deletes.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/page_save.dart';
import 'support/shell_world.dart';

const _codec = CollectionCodec();

/// A collection with a key this version doesn't know at every level.
final Map<String, Object?> _stored = {
  'later': {
    'k': [1, null],
  },
  'v': 1,
  'fields': [
    {'id': 'name', 'name': 'Name', 'type': 'text', 'hint': 'x'},
    {
      'id': 'kind',
      'name': 'Kind',
      'type': 'choice',
      'options': [
        {'id': 'saw', 'name': 'Saw', 'color': 'red'},
      ],
    },
    {'id': 'stars', 'name': 'Stars', 'type': 'rating', 'most': 5},
  ],
  'records': [
    {
      'pinned': true,
      'id': 'r1',
      'made': '2026-01-01T00:00:00Z',
      'values': {
        'name': 'Jigsaw',
        'kind': 'saw',
        'stars': {'of': 4},
        'gone': [1],
      },
    },
    {
      'id': 'r2',
      'made': '2026-01-02T00:00:00Z',
      'values': {
        'name': {'odd': true},
      },
    },
  ],
  'views': [
    {
      'id': 'v',
      'name': 'Table',
      'kind': 'table',
      'fields': [
        {'id': 'name', 'width': 200, 'frozen': true},
      ],
      'sort': [
        {'field': 'kind', 'by': 'length'},
      ],
      'filter': {
        'match': 'all',
        'rules': [
          {'field': 'name', 'op': 'sounds', 'value': 'x', 'case': 1},
        ],
        'deep': 1,
      },
      'density': 'compact',
    },
    {'id': 'w', 'name': 'Calendar', 'kind': 'calendar', 'day': 1},
  ],
};

/// A box with [json] as it is stored, as another device's comes in.
BoxRecord _box(Object? json, {int version = 1}) => BoxRecord.create(
  id: newId(),
  typeId: CollectionCodec.id,
  dataVersion: version,
  bounds: const Bounds(40, 40, 700, 360),
  data: RawJson.encode(json),
  snapshotText: 'Name\nJigsaw',
  rev: 'r1',
);

void main() {
  /// The data's text of the Collection box on the page in [file].
  String dataIn(File file) => readPage(
    file.readAsStringSync(),
  ).nodes.whereType<BoxRecord>().singleWhere((box) => box.typeId == CollectionCodec.id).data!.text;

  group('keys this version doesn\'t know', () {
    late Directory root, pages, extra;
    late Notebook nb;
    late String id;
    late BoxRecord box;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_collection_page');
      pages = await Directory('${root.path}/pages').create();
      extra = await Directory('${root.path}/Elsewhere').create();
      nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        recoveryDirectory: Directory('${root.path}/rec'),
      );
      await nb.load();
      id = nb.currentId!;
      box = _box(_stored);
      nb.current!.applyExternal(nb.current!.page.insertNode(box), save: true);
      await nb.flush();
    });

    tearDown(() async {
      Notebook.forceCopyMoveForTest = false;
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(root);
    });

    File fileIn(Directory folder, String page) => File('${folder.path}/$page.canvas');

    test('survive a save of the page, and an edit of a record', () async {
      expect(dataIn(fileIn(pages, id)), jsonEncode(_stored));
      await nb.rename(id, 'Renamed');
      await nb.flush();
      expect(dataIn(fileIn(pages, id)), jsonEncode(_stored));

      final data = _codec.decode(jsonDecode(dataIn(fileIn(pages, id))), 1);
      final edited = CollectionCommands(data).setCell('r1', 'name', const TextCell('Drill')) as CollectionChanged;
      nb.current!.commit(box.id, edited.data);
      await nb.flush();
      final now = jsonDecode(dataIn(fileIn(pages, id))) as Map<String, Object?>;
      final record = (now['records']! as List<Object?>).first! as Map<String, Object?>;
      expect(record.remove('changed'), isNotNull);
      expect((record['values']! as Map<String, Object?>)['name'], 'Drill');
      (record['values']! as Map<String, Object?>)['name'] = 'Jigsaw';
      expect(now, _stored);
    });

    for (final isCopy in [false, true]) {
      test('survive a move of the page by ${isCopy ? 'a copy' : 'a rename'}', () async {
        Notebook.forceCopyMoveForTest = isCopy;
        final move = nb.moveToFolder(id, extra.path);
        // A copy leaves the original, and says so.
        await (isCopy
            ? expectLater(
                move,
                throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('was copied'))),
              )
            : move);
        await nb.flush();
        expect(dataIn(fileIn(extra, id)), jsonEncode(_stored));
        await nb.rename(id, 'Moved');
        await nb.flush();
        expect(dataIn(fileIn(extra, id)), jsonEncode(_stored));
      });
    }

    test('survive a template and the page made from it', () async {
      final template = await nb.savePageAsTemplate(id, name: 'Tools');
      final made = await nb.createPageFromTemplate(template);
      await nb.flush();
      expect(made, isNot(id));
      expect(dataIn(fileIn(pages, made)), jsonEncode(_stored));
    });

    test('are in a duplicate of the record that has them', () async {
      final data = _codec.decode(jsonDecode(dataIn(fileIn(pages, id))), 1);
      final twice = CollectionCommands(data).duplicateRecords({'r1'}) as CollectionChanged;
      nb.current!.commit(box.id, twice.data);
      await nb.flush();
      final records =
          (jsonDecode(dataIn(fileIn(pages, id))) as Map<String, Object?>)['records']! as List<Object?>;
      expect(records, hasLength(3));
      Map<String, Object?> content(Object? record) => {...record! as Map<String, Object?>}
        ..remove('id')
        ..remove('made')
        ..remove('changed');
      expect(content(records[1]), content(records[0]));
      expect(content(records[1])['pinned'], isTrue);
    });
  });

  testWidgets('a box of a newer data version is read-only, and the same after the page is changed and saved', (
    t,
  ) async {
    final w = await ShellWorld.open(t);
    final newer = {
      ..._stored,
      'v': 2,
      'records': {'not': 'a list'},
    };
    final box = _box(newer, version: 2);
    w.nb.current!.insertBox(box);
    await w.settle(t);
    expect(find.byKey(const ValueKey('collection-count')), findsNothing, reason: 'its snapshot shows');
    expect(find.textContaining('Jigsaw'), findsWidgets);
    final origin = w.canvasOrigin(t);
    await t.tapAt(origin + w.canvas(t).view!.toScreen(const Offset(100, 100)));
    await w.settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    await w.settle(t);
    for (final tool in CollectionTool.values) {
      expect(w.canvas(t).commands[tool.id]!.enabled, isFalse, reason: tool.name);
    }
    await w.addNote(t, 'n1', 'A change of the page', at: const Bounds(40, 500, 300, 40));
    await w.run(t, w.nb.flush);
    final file = File('${w.dir.path}/pages/${w.first}.canvas');
    expect(readPage(file.readAsStringSync()).node('n1'), isNotNull);
    expect(dataIn(file), jsonEncode(newer));
    expect((readPage(file.readAsStringSync()).node(box.id)! as BoxRecord).toRaw().text, box.toRaw().text);
    await w.close(t);
  });

  group('another device', () {
    final plain = _codec.decode({
      'v': 1,
      'fields': [
        {'id': 'name', 'name': 'Name', 'type': 'text'},
      ],
      'records': [
        for (final id in ['r1', 'r2'])
          {
            'id': id,
            'made': '2026-01-01T00:00:00Z',
            'values': {'name': 'Tool $id'},
          },
      ],
      'views': [
        {'id': 'f', 'name': 'Form', 'kind': 'form'},
      ],
    }, 1);

    late ShellWorld w;
    late PageStore other;
    late BoxRecord box;

    /// The app with the box in a form, saved, and another device's store of the
    /// same folder.
    Future<void> open(WidgetTester t) async {
      w = await ShellWorld.open(t);
      box = _box(_codec.encode(plain));
      w.nb.current!.insertBox(box);
      await w.run(t, w.nb.flush);
      await w.settle(t);
      other = PageStore(Directory('${w.dir.path}/pages'));
      await t.runAsync(other.scan);
    }

    Future<NotedPage> onDisk(WidgetTester t) async => (await t.runAsync(() => other.load(w.first)))!;

    /// The other device saves [change] of the page, and it arrives here.
    Future<void> arrives(WidgetTester t, NotedPage Function(NotedPage page) change) async {
      final page = await onDisk(t);
      await t.runAsync(() => other.save(change(page)));
      await w.run(t, () => w.nb.checkFile(other.pathFor(w.first)));
      await w.settle(t);
    }

    /// Begins a value in the form and leaves it half typed.
    Future<void> typeHalf(WidgetTester t, String text) async {
      await t.tap(find.byKey(const ValueKey('collection-form-name')), kind: PointerDeviceKind.mouse);
      await w.settle(t);
      await t.enterText(find.byKey(const ValueKey('collection-cell-editor')), text);
      await t.pump();
    }

    CollectionData dataOf(BoxRecord box) => _codec.decode(box.data!.decode(), 1);
    List<String> names(BoxRecord box) => [
      for (final record in dataOf(box).records) cellOf(dataOf(box).fields.first, record).text,
    ];

    testWidgets('and this one edit the box: a conflict has both versions', (t) async {
      await open(t);
      final theirs = (CollectionCommands(plain).setCell('r1', 'name', const TextCell('Theirs')) as CollectionChanged).data;
      final mine = (CollectionCommands(plain).setCell('r2', 'name', const TextCell('Mine')) as CollectionChanged).data;
      final page = await onDisk(t);
      final theirBox = commitBox(page.node(box.id)! as BoxRecord, _codec, theirs, device: 'other');
      await t.runAsync(() => other.save(page.replaceNode(theirBox)));
      w.nb.current!.commit(box.id, mine);
      await w.run(t, () => w.nb.checkFile(other.pathFor(w.first)));
      await w.run(t, w.nb.flush);
      final saved = (await onDisk(t)).node(box.id)! as BoxRecord;
      expect(names(saved), ['Tool r1', 'Mine']);
      expect(saved.conflicts, hasLength(1));
      expect(saved.conflicts.single.node, theirBox.toRaw());
      expect(names(theirBox), ['Theirs', 'Tool r2']);
      await w.close(t);
    });

    testWidgets('deletes the record while a field of its form is typed: the text goes to a new record', (t) async {
      await open(t);
      await typeHalf(t, 'half ty');
      await arrives(
        t,
        (page) => page.replaceNode(
          commitBox(
            page.node(box.id)! as BoxRecord,
            _codec,
            (CollectionCommands(plain).deleteRecords({'r1'}) as CollectionChanged).data,
            device: 'other',
          ),
        ),
      );
      expect(t.widget<TextField>(find.byKey(const ValueKey('collection-cell-editor'))).controller!.text, 'half ty');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await w.settle(t);
      await w.run(t, w.nb.flush);
      final saved = (await onDisk(t)).node(box.id)! as BoxRecord;
      expect(names(saved), unorderedEquals(['Tool r2', 'half ty']));
      await w.close(t);
    });

    testWidgets('deletes the box while a field of its form is typed: the box stays, with the text', (t) async {
      await open(t);
      await typeHalf(t, 'half ty');
      await arrives(t, (page) => page.removeNode(box.id));
      await w.run(t, w.nb.flush);
      final here = w.nb.current!.page.node(box.id);
      expect(here, isA<BoxRecord>());
      expect(names(here! as BoxRecord), ['half ty', 'Tool r2']);
      expect(names((await onDisk(t)).node(box.id)! as BoxRecord), ['half ty', 'Tool r2']);
      await w.close(t);
    });
  });
}
