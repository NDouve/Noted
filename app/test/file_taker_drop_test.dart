// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Files dropped on the window or chosen with Import reach a box's file taker
// (Box API 0.33) before the import: in Focus view, and on the page for a drop.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/shell_world.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// What the takers of the fake boxes were given, with the box's id.
List<(String, FileBatch)> _given = [];

const int _limit = 100;

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.taker';
  @override
  int get dataVersion => 1;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  bool isEmpty(String data) => data.isEmpty;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

/// A box whose widget takes `.png` files of up to [_limit] bytes.
class _Module extends BoxModule<String> {
  const _Module();
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => _TakerBox(box.boxId);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => _TakerBox(box.boxId);
}

class _TakerBox extends StatefulWidget {
  const _TakerBox(this.id);
  final String id;
  @override
  State<_TakerBox> createState() => _TakerBoxState();
}

class _TakerBoxState extends State<_TakerBox> implements FileTaker {
  CanvasController? _canvas;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _canvas = context.findAncestorStateOfType<PageCanvasState>()!.controller..addFileTaker(widget.id, this);
  }

  @override
  void dispose() {
    _canvas?.removeFileTaker(widget.id, this);
    super.dispose();
  }

  @override
  bool takesFile(String name) => name.endsWith('.png');
  @override
  int get maxFileBytes => _limit;
  @override
  void takeFiles(FileBatch batch) => _given.add((widget.id, batch));

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

/// A dropped file that counts its reads and can wait before one.
class _Dropped extends DropItemFile {
  _Dropped(super.path, {this.gate});
  final Completer<void>? gate;
  int reads = 0;

  @override
  Future<Uint8List> readAsBytes() async {
    reads++;
    await gate?.future;
    return super.readAsBytes();
  }
}

void main() {
  late List<String> notices;

  setUp(() {
    notices = [];
    _given = [];
    importCapabilities = const ImportCapabilities();
  });

  tearDown(() => importPicker = pickImportSources);

  /// The window with the fake box `t` at [at], by default under the middle of
  /// the canvas, where [drop] drops.
  Future<ShellWorld> open(WidgetTester t, {bool under = true}) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900));
    final sub = w.nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    w.nb.modules.register(const _Module());
    final p = w.canvas(t).pageAtGlobal(t.getCenter(find.byKey(PageCanvas.overlayKey)))!;
    w.nb.current!.insertBox(
      BoxRecord.create(
        id: 't',
        typeId: 'test.taker',
        dataVersion: 1,
        bounds: under ? Bounds(p.dx - 100, p.dy - 100, 200, 200) : const Bounds(20, 20, 60, 40),
        data: RawJson.encode('t'),
        snapshotText: 't',
        rev: 'r-t',
      ),
    );
    await t.pump();
    return w;
  }

  Future<void> focus(WidgetTester t, ShellWorld w) async {
    expect(w.nb.current!.enterFocusView('t'), isTrue);
    await t.pump();
    await t.pump();
  }

  /// Pumps frames and real time until [done].
  Future<void> until(WidgetTester t, bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 10) * realIoScale);
    while (!done()) {
      if (DateTime.now().isAfter(end)) fail('waited too long');
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => realIoPause(10));
    }
  }

  Future<_Dropped> write(WidgetTester t, ShellWorld w, String name, List<int> bytes, {Completer<void>? gate}) async {
    final path = '${w.dir.path}/$name';
    await t.runAsync(() => File(path).writeAsBytes(bytes));
    return _Dropped(path, gate: gate);
  }

  /// Drops [files] in the middle of the canvas through the window's handler.
  void drop(WidgetTester t, List<_Dropped> files) {
    final at = t.getCenter(find.byKey(PageCanvas.overlayKey));
    t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
      DropDoneDetails(files: files, localPosition: at, globalPosition: at),
    );
  }

  Future<void> imported(WidgetTester t) => until(t, () => importsRunning.value == 0);

  /// The types of the boxes on the open page but the fake one.
  List<String> made(ShellWorld w) => [
    for (final b in w.nb.current!.page.nodes.whereType<BoxRecord>())
      if (b.id != 't') b.typeId,
  ];

  List<String> names(FileBatch b) => [for (final f in b.files) f.name];

  testWidgets('a drop in Focus view goes to the box shown, with its bytes', (t) async {
    final w = await open(t, under: false);
    await focus(t, w);
    drop(t, [await write(t, w, 'a.png', _png)]);
    await imported(t);
    expect(_given.single.$1, 't');
    expect(names(_given.single.$2), ['a.png']);
    expect(_given.single.$2.files.single.bytes, _png);
    expect(made(w), isEmpty);
    expect(notices, isEmpty);
    await w.close(t);
  });

  testWidgets('a drop on the page goes to the box under it; beside it, an image box is made', (t) async {
    final w = await open(t);
    drop(t, [await write(t, w, 'a.png', _png)]);
    await imported(t);
    expect(names(_given.single.$2), ['a.png']);
    expect(made(w), isEmpty);
    w.nb.current!.applyExternal(
      w.nb.current!.page.replaceNode(
        (w.nb.current!.page.node('t')! as BoxRecord).withBounds(const Bounds(20, 20, 60, 40)),
      ),
    );
    await t.pump();
    drop(t, [await write(t, w, 'b.png', _png)]);
    await imported(t);
    expect(_given, hasLength(1));
    expect(made(w), ['noted.image']);
    await w.close(t);
  });

  testWidgets('a mixed drop: one batch for the box, the rest imported as usual', (t) async {
    final w = await open(t);
    drop(t, [
      await write(t, w, 'a.png', _png),
      await write(t, w, 'p.pdf', [1, 2, 3]),
      await write(t, w, 'b.png', _png),
    ]);
    await imported(t);
    expect(_given, hasLength(1));
    expect(names(_given.single.$2), ['a.png', 'b.png']);
    expect(made(w), ['noted.file']);
    await w.close(t);
  });

  testWidgets('a file over the limit is never read, and the box is told its size', (t) async {
    final w = await open(t);
    final big = await write(t, w, 'big.png', List.filled(_limit + 1, 0));
    final small = await write(t, w, 'a.png', _png);
    drop(t, [big, small]);
    await imported(t);
    expect(big.reads, 0);
    expect(small.reads, 1);
    expect(names(_given.single.$2), ['a.png']);
    expect(_given.single.$2.tooLarge, [(name: 'big.png', bytes: _limit + 1)]);
    expect(made(w), isEmpty);
    await w.close(t);
  });

  testWidgets('another page opened while a file is read: no batch, no box on either page, told once', (t) async {
    final w = await open(t);
    final a = w.nb.current!;
    final gate = Completer<void>();
    final png = await write(t, w, 'a.png', _png, gate: gate);
    drop(t, [png, await write(t, w, 'p.pdf', [1, 2, 3])]);
    await until(t, () => png.reads == 1);
    await w.openPage(t, w.second);
    gate.complete();
    await imported(t);
    await t.pump();
    expect(_given, isEmpty);
    expect([for (final n in a.page.nodes) n.id], ['t']);
    expect(made(w), isEmpty);
    expect(notices, [importStoppedNotice]);
    await w.close(t);
  });

  testWidgets('Import: the box in Focus view gets its files, the rest is imported', (t) async {
    final w = await open(t);
    await focus(t, w);
    importPicker = () async => [
      ImportSource('a.png', length: () async => _png.length, read: () async => _png),
      ImportSource('p.pdf', length: () async => 3, read: () async => Uint8List.fromList([1, 2, 3])),
    ];
    await t.runAsync(() async => w.canvas(t).commands.invoke('app.import'));
    await until(t, () => made(w).isNotEmpty);
    expect(names(_given.single.$2), ['a.png']);
    expect(made(w), ['noted.file']);
    await w.close(t);
  });

  testWidgets('Import: the box gone while the dialog is open: nothing is read, told once', (t) async {
    final w = await open(t);
    await focus(t, w);
    final picked = Completer<List<ImportSource>>();
    importPicker = () => picked.future;
    var read = false;
    final run = w.canvas(t).commands.invoke('app.import');
    await t.pump();
    w.nb.current!.leaveFocusView();
    w.nb.current!.delete('t');
    await t.pump();
    picked.complete([
      ImportSource('a.png', length: () async => _png.length, read: () async {
        read = true;
        return _png;
      }),
    ]);
    await t.runAsync(() async => run);
    await t.pump();
    expect(read, isFalse);
    expect(_given, isEmpty);
    expect(made(w), isEmpty);
    expect(notices, [importStoppedNotice]);
    await w.close(t);
  });

  testWidgets('Import on the page asks no box', (t) async {
    final w = await open(t);
    importPicker = () async => [ImportSource('a.png', length: () async => _png.length, read: () async => _png)];
    await t.runAsync(() async => w.canvas(t).commands.invoke('app.import'));
    await until(t, () => made(w).isNotEmpty);
    expect(_given, isEmpty);
    expect(made(w), ['noted.image']);
    await w.close(t);
  });

  testWidgets('no taker: a drop on a box makes the boxes it always made', (t) async {
    final w = await open(t);
    final c = w.nb.current!;
    c.removeFileTaker('t', c.fileTakerOf('t')!);
    drop(t, [await write(t, w, 'a.png', _png), await write(t, w, 'p.pdf', [1, 2, 3])]);
    expect(importsRunning.value, 1, reason: 'the import starts at once');
    await imported(t);
    expect(_given, isEmpty);
    expect(made(w), ['noted.image', 'noted.file']);
    await w.close(t);
  });
}
