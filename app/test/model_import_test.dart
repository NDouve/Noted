// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An .stl or .3mf file dropped or imported onto a page: offered as a 3D model,
// with the unit of an STL asked in the same dialog, through the real window.

import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_commands.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/boxes/model/test/model_files.dart';
import 'support/shell_world.dart';

const _codec = ModelCodec();

/// The rack as a 3MF whose parts are in another part of the package.
Uint8List _productionThreeMf() => threeMf(
  modelXml(
    attributes: 'unit="millimeter" requiredextensions="p"',
    resources: objectXml(8, components([component(1, path: '/3D/Objects/rack.model')])),
    build: item(8),
  ),
  more: {
    '3D/Objects/rack.model': modelXml(resources: objectXml(1, meshXml([for (final (_, solid) in rack) ...solid]))),
  },
);

List<ModelData> _models(ShellWorld w) => [
  for (final box in w.nb.current!.page.nodes.whereType<BoxRecord>())
    if (box.typeId == ModelCodec.id) _codec.decode(box.data!.decode(), 1),
];

List<String> _types(ShellWorld w) => [for (final box in w.nb.current!.page.nodes.whereType<BoxRecord>()) box.typeId];

Future<void> _until(WidgetTester t, bool Function() done, String what, {String Function()? state}) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await t.pump(const Duration(milliseconds: 50));
    // no-fixed-wait: a bounded poll of the condition.
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  if (!done()) fail('waited too long for $what${state == null ? '' : '; ${state()}'}');
}

Future<ShellWorld> _open(WidgetTester t) =>
    ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => []);

/// Drops [files], by name, on the middle of the page.
Future<void> _drop(WidgetTester t, ShellWorld w, Map<String, List<int>> files) async {
  final paths = [
    for (final MapEntry(key: name, value: bytes) in files.entries)
      (File('${w.dir.path}/$name')..writeAsBytesSync(bytes)).path,
  ];
  final at = t.getCenter(find.byKey(PageCanvas.overlayKey));
  t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
    DropDoneDetails(files: [for (final p in paths) DropItemFile(p)], localPosition: at, globalPosition: at),
  );
  await w.settle(t);
}

final _dialog = find.byKey(const ValueKey('import-dialog'));

Future<void> _asked(WidgetTester t, String fileName) => _until(
  t,
  () => find.descendant(of: _dialog, matching: find.text(fileName)).evaluate().isNotEmpty,
  'the question about $fileName',
);

Future<void> _press(WidgetTester t, ShellWorld w, String key) async {
  await t.tap(find.byKey(ValueKey(key)));
  await w.settle(t);
}

bool _isChosen(WidgetTester t, ImportChoiceName choice) =>
    t.widget<ListTile>(find.byKey(ValueKey('import-choice-$choice'))).selected;

typedef ImportChoiceName = String;

Future<void> _done(WidgetTester t, ShellWorld w) async {
  await _until(t, () => importsRunning.value == 0, 'the import');
  await w.settle(t);
}

void main() {
  for (final storage in [AttachmentStorage.folder, AttachmentStorage.embedded]) {
    testWidgets('dropped STL and 3MF files are offered as models and kept once, ${storage.name}', (t) async {
      final w = await _open(t);
      final page = w.nb.currentId!;
      await w.run(t, () => w.nb.setAttachmentStorage(page, storage));
      final stl = binaryStl([for (final (_, solid) in rack) ...solid]), mf = plainThreeMf(rack);
      await _drop(t, w, {'Case.STL': stl, 'Case.3Mf': mf});
      await _asked(t, 'Case.STL');
      expect(_isChosen(t, 'asModel'), isTrue);
      expect(find.byKey(const ValueKey('import-choice-asFile')), findsOneWidget);
      expect(t.widget<ChoiceChip>(find.byKey(const ValueKey('import-unit-mm'))).selected, isTrue);
      expect(w.nb.current!.page.nodes, isEmpty, reason: 'nothing before the choice');
      await _press(t, w, 'import-ok');
      await _done(t, w);
      expect(_dialog, findsNothing, reason: 'one answer for both');
      expect(_types(w), [ModelCodec.id, ModelCodec.id]);
      final models = _models(w);
      expect(
        [for (final m in models) (m.fileName, m.fileUnit, m.units)],
        [('Case.STL', ModelFileUnit.mm, ModelUnits.mm), ('Case.3Mf', ModelFileUnit.mm, ModelUnits.mm)],
      );
      expect(w.nb.current!.page.nodes.whereType<BoxRecord>().every((b) => b.picture != null), isTrue);
      for (final (model, bytes) in [(models[0], stl), (models[1], mf)]) {
        final ref = model.file!;
        if (storage == AttachmentStorage.folder) {
          expect(File('${w.dir.path}/pages/$page.assets/${ref['file']}').readAsBytesSync(), bytes);
        } else {
          expect(base64Decode(ref['data']! as String), bytes);
        }
      }
      final assets = Directory('${w.dir.path}/pages/$page.assets');
      expect(assets.existsSync() ? assets.listSync().length : 0, storage == AttachmentStorage.folder ? 2 : 0);
      // Each file is a step of its own.
      w.nb.current!.undo();
      expect(_types(w), [ModelCodec.id]);
      w.nb.current!.undo();
      expect(_types(w), isEmpty);
      await w.close(t);
    });
  }

  for (final (name, bytes) in [
    ('rack.stl', binaryStl([for (final (_, solid) in rack) ...solid])),
    ('rack.3mf', plainThreeMf(rack)),
    ('rack-production.3mf', _productionThreeMf()),
  ]) {
    testWidgets('the 450 x 600 x 180 mm rack is that size in the panel, from a drop of $name', (t) async {
      final w = await _open(t);
      await _drop(t, w, {name: bytes});
      await _asked(t, name);
      await _press(t, w, 'import-ok');
      await _done(t, w);
      expect(w.nb.current!.enterFocusView(w.nb.current!.page.nodes.single.id), isTrue);
      await w.settle(t);
      await _until(t, () => find.text('Width 450 mm').evaluate().isNotEmpty, 'the panel');
      expect(find.text('Depth 600 mm'), findsOneWidget);
      expect(find.text('Height 180 mm'), findsOneWidget);
      await w.close(t);
    });
  }

  testWidgets('one unit answers for several STLs, or each is asked when not', (t) async {
    final w = await _open(t);
    final a = binaryStl(box(10, 10, 10)), b = binaryStl(box(20, 20, 20));
    await _drop(t, w, {'a.stl': a, 'b.stl': b});
    await _asked(t, 'a.stl');
    await _press(t, w, 'import-unit-inch');
    await _press(t, w, 'import-ok');
    await _done(t, w);
    expect([for (final m in _models(w)) m.fileUnit], [ModelFileUnit.inch, ModelFileUnit.inch]);

    await _drop(t, w, {'c.stl': a, 'd.stl': b});
    await _asked(t, 'c.stl');
    await _press(t, w, 'import-use-all');
    await _press(t, w, 'import-unit-cm');
    await _press(t, w, 'import-ok');
    await _asked(t, 'd.stl');
    expect(t.widget<ChoiceChip>(find.byKey(const ValueKey('import-unit-mm'))).selected, isTrue);
    await _press(t, w, 'import-ok');
    await _done(t, w);
    expect([for (final m in _models(w).skip(2)) m.fileUnit], [ModelFileUnit.cm, ModelFileUnit.mm]);
    await w.close(t);
  });

  testWidgets('a 3MF is asked no unit, and an STL after it still is', (t) async {
    final w = await _open(t);
    await _drop(t, w, {'a.3mf': plainThreeMf(rack), 'b.stl': binaryStl(box(10, 10, 10))});
    await _asked(t, 'a.3mf');
    expect(find.byKey(const ValueKey('import-unit-mm')), findsNothing);
    await _press(t, w, 'import-ok');
    await _asked(t, 'b.stl');
    expect(find.byKey(const ValueKey('import-unit-mm')), findsOneWidget);
    await _press(t, w, 'import-ok');
    await _done(t, w);
    expect(_types(w), [ModelCodec.id, ModelCodec.id]);
    await w.close(t);
  });

  testWidgets('Import offers a picked file the same way, and Cancel adds nothing', (t) async {
    final picker = importPicker;
    addTearDown(() => importPicker = picker);
    final w = await _open(t);
    final bytes = binaryStl(box(10, 10, 10));
    importPicker = () async => [ImportSource('part.stl', length: () async => bytes.length, read: () async => bytes)];
    w.canvas(t).commands[AppCommands.import]!.run();
    await _asked(t, 'part.stl');
    await _press(t, w, 'import-cancel');
    await _done(t, w);
    expect(_types(w), isEmpty);
    w.canvas(t).commands[AppCommands.import]!.run();
    await _asked(t, 'part.stl');
    await _press(t, w, 'import-choice-asFile');
    expect(find.byKey(const ValueKey('import-unit-mm')), findsNothing);
    await _press(t, w, 'import-ok');
    await _done(t, w);
    expect(_types(w), ['noted.file']);
    await w.close(t);
  });

  testWidgets('where 3D models are not allowed only a file is offered: it is added as one', (t) async {
    final w = await _open(t);
    await w.run(t, () => w.nb.setBoxType(w.nb.currentId!, ModelCodec.id, false));
    await w.settle(t);
    await _drop(t, w, {'a.stl': binaryStl(box(10, 10, 10))});
    await _done(t, w);
    expect(_dialog, findsNothing);
    expect(_types(w), ['noted.file']);
    await w.close(t);
  });

  testWidgets('with 3D models switched off a file is added as a file', (t) async {
    final w = await ShellWorld.open(
      t,
      size: const Size(1440, 900),
      picker: ({required imagesOnly}) async => [],
      modules: (settings) => buildModules()..setEnabled(ModelCodec.id, false),
    );
    await _drop(t, w, {'a.3mf': plainThreeMf(rack)});
    await _done(t, w);
    expect(_dialog, findsNothing);
    expect(_types(w), ['noted.file']);
    await w.close(t);
  });

  testWidgets('a file that cannot be read as a model says why and offers a file box', (t) async {
    final w = await _open(t);
    final bytes = utf8.encode('solid x\nfacet normal 0 0 0\nendsolid x\n');
    await _drop(t, w, {'bad.stl': bytes});
    await _asked(t, 'bad.stl');
    await _press(t, w, 'import-ok');
    await _until(t, () => find.textContaining('bad.stl ').evaluate().isNotEmpty, 'the reason');
    expect(_isChosen(t, 'asFile'), isTrue);
    expect(w.nb.current!.page.nodes, isEmpty, reason: 'nothing before the choice');
    await _press(t, w, 'import-cancel');
    await _done(t, w);
    expect(_types(w), isEmpty);

    await _drop(t, w, {'bad.stl': bytes});
    await _asked(t, 'bad.stl');
    await _press(t, w, 'import-ok');
    await _until(t, () => find.textContaining('bad.stl ').evaluate().isNotEmpty, 'the reason');
    await _press(t, w, 'import-ok');
    await _done(t, w);
    expect(_types(w), ['noted.file']);
    await w.close(t);
  });

  testWidgets('the Import dialog asks for STL and 3MF under types iOS is told of', (t) async {
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var asked = '';
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked = '${call.arguments}';
      return <String>[];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pickImportSources();
    final plist = File('ios/Runner/Info.plist').readAsStringSync().replaceAll(RegExp(r'\s+'), '');
    final declarations = plist
        .split('<key>UTImportedTypeDeclarations</key>')[1]
        .split('<dict><key>UTTypeIdentifier</key>');
    for (final (extension, identifier) in [
      ('stl', 'public.standard-tesselated-geometry-format'),
      ('3mf', 'io.github.ndouve.noted.3mf'),
    ]) {
      expect(asked, contains(identifier));
      expect(asked, contains(extension), reason: 'for the systems that go by it');
      final declared = declarations.singleWhere((d) => d.startsWith('<string>$identifier</string>'));
      expect(declared, contains('<key>UTTypeConformsTo</key><array><string>public.data</string></array>'));
      expect(declared, contains('<key>public.filename-extension</key><array><string>$extension</string></array>'));
    }
  });

  testWidgets('a file whose length cannot be read says so, and no byte is read', (t) async {
    final picker = importPicker;
    addTearDown(() => importPicker = picker);
    final w = await _open(t);
    var reads = 0;
    importPicker = () async => [
      ImportSource(
        'gone.stl',
        length: () async => throw const FileSystemException('gone'),
        read: () async {
          reads++;
          return Uint8List(0);
        },
      ),
    ];
    w.canvas(t).commands[AppCommands.import]!.run();
    await _asked(t, 'gone.stl');
    expect(find.text('The file can’t be read.'), findsOneWidget);
    expect(_isChosen(t, 'asFile'), isTrue);
    expect(find.byKey(const ValueKey('import-unit-mm')), findsNothing);
    await _press(t, w, 'import-cancel');
    await _done(t, w);
    expect(reads, 0);
    expect(_types(w), isEmpty);
    await w.close(t);
  });

  testWidgets('a file over the cap says so before a byte of it is read', (t) async {
    final picker = importPicker;
    addTearDown(() => importPicker = picker);
    final w = await _open(t);
    var reads = 0;
    importPicker = () async => [
      ImportSource(
        'huge.stl',
        length: () async => ModelLimits.desktop.stlBytes + 1,
        read: () async {
          reads++;
          return Uint8List(0);
        },
      ),
    ];
    w.canvas(t).commands[AppCommands.import]!.run();
    await _asked(t, 'huge.stl');
    expect(find.textContaining('huge.stl is 257 MB.'), findsOneWidget);
    expect(_isChosen(t, 'asFile'), isTrue);
    expect(find.byKey(const ValueKey('import-unit-mm')), findsNothing);
    expect(reads, 0);
    await _press(t, w, 'import-cancel');
    await _done(t, w);
    expect(reads, 0);
    expect(_types(w), isEmpty);
    await w.close(t);
  });
  testWidgets('a broken STL is not asked its unit', (t) async {
    final picker = importPicker;
    addTearDown(() => importPicker = picker);
    final w = await _open(t);
    final file = File('${w.dir.path}/broken.stl')..writeAsStringSync('this is not a model\n');
    importPicker = () async => [ImportSource.fromFile(DropItemFile(file.path))];
    w.canvas(t).commands[AppCommands.import]!.run();
    await _asked(t, 'broken.stl');
    expect(find.text('broken.stl isn’t an STL file.'), findsOneWidget);
    expect(_isChosen(t, 'asFile'), isTrue);
    expect(find.byKey(const ValueKey('import-unit-mm')), findsNothing);
    await _press(t, w, 'import-cancel');
    await _done(t, w);
    await w.close(t);
  });

  for (final storage in AttachmentStorage.values) {
    testWidgets('a damaged file says so each time its page opens, and loads when it is good: ${storage.name}', (t) async {
      final w = await _open(t);
      await w.run(t, () => w.nb.setAttachmentStorage(w.first, storage));
      final bytes = binaryStl(box(10, 10, 10));
      await _drop(t, w, {'a.stl': bytes});
      await _asked(t, 'a.stl');
      await _press(t, w, 'import-ok');
      await _done(t, w);
      await w.settle(t);
      final box1 = w.nb.current!.page.nodes.whereType<BoxRecord>().single.id;
      await w.run(t, () => w.nb.open(w.second));

      // Damaged where it is kept, at the same length.
      final bad = Uint8List.fromList(bytes)..[90] ^= 1;
      final pages = Directory('${w.dir.path}/pages').listSync(recursive: true).whereType<File>().toList();
      final File kept;
      final List<int> good;
      if (storage == AttachmentStorage.folder) {
        kept = pages.singleWhere((f) => f.path.endsWith('.stl'));
        good = bytes;
        kept.writeAsBytesSync(bad);
      } else {
        expect(pages.where((f) => f.path.endsWith('.stl')), isEmpty);
        kept = pages.singleWhere((f) => f.path.endsWith('.canvas') && f.readAsStringSync().contains(base64Encode(bytes)));
        good = kept.readAsBytesSync();
        kept.writeAsStringSync(kept.readAsStringSync().replaceAll(base64Encode(bytes), base64Encode(bad)));
      }

      Future<void> openAndSelect() async {
        await w.run(t, () => w.nb.open(w.first));
        await w.settle(t);
        w.canvas(t).controller.select(box1);
        await w.settle(t);
      }

      // The box's words, not the notice bar's.
      final damaged = find.text(
        storage == AttachmentStorage.folder
            ? 'The file is damaged. A copy is kept in the page\'s folder.'
            : 'The file is damaged. The page still holds it unchanged.',
      );
      // What a wait that ran out had before it: which file the page and the disk have.
      String state() {
        String which(String text) => text.contains(base64Encode(bad))
            ? 'the damaged file'
            : text.contains(base64Encode(bytes))
            ? 'the good file'
            : 'neither file';
        return 'open: ${w.nb.currentId == w.first ? 'the page' : 'another page'}, '
            'selected: ${w.canvas(t).controller.selectedId == box1 ? 'the box' : w.canvas(t).controller.selectedId}, '
            'in the page: ${which(writePage(w.nb.current!.page))}, '
            'on disk: ${kept.existsSync() ? (storage == AttachmentStorage.folder ? kept.lengthSync() : which(kept.readAsStringSync())) : 'no file'}, '
            'in flight: ${w.nb.inFlightForTest ?? 'nothing'}, '
            'words: ${[for (final e in find.byType(Text).evaluate()) ?(e.widget as Text).data].join(' | ')}';
      }

      await openAndSelect();
      await _until(t, () => damaged.evaluate().isNotEmpty, 'damaged, the first time', state: state);
      for (var again = 0; again < 2; again++) {
        await w.run(t, () => w.nb.open(w.second));
        await openAndSelect();
        await _until(t, () => damaged.evaluate().isNotEmpty, 'damaged, opened again', state: state);
        expect(find.text('Still syncing'), findsNothing);
      }

      await w.run(t, () => w.nb.open(w.second));
      kept.writeAsBytesSync(good);
      await openAndSelect();
      await w.settle(t);
      expect(damaged, findsNothing);
      expect(find.text('Still syncing'), findsNothing);
      await w.close(t);
    });
  }

  testWidgets('a long reading says so, and a page that is left ends it at once', (t) async {
    final w = await _open(t);
    // Far past the picture's most work: one large triangle over and over.
    final dense = binaryStl([for (var i = 0; i < 150000; i++) ...[0, 0, 0, 100, 0, 0, 0, 75, 10]]);
    await _drop(t, w, {'dense.stl': dense});
    await _asked(t, 'dense.stl');
    await _press(t, w, 'import-ok');
    await _until(t, () => find.text('Reading "dense.stl"…').evaluate().isNotEmpty, 'the notice');
    expect(importsRunning.value, 1);
    await w.run(t, () => w.nb.open(w.second));
    // Sooner than the picture could be given up over its work.
    final since = Stopwatch()..start();
    await _until(t, () => importsRunning.value == 0, 'the import');
    expect(since.elapsed, lessThan(const Duration(milliseconds: 1500)));
    await w.close(t);
  });
}
