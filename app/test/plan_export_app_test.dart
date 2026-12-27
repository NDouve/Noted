// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Export of a floor plan in the real window: the host's picture of it, and the
// files it makes from that.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

Map<String, Object?> _wall(String id, List<num> a, List<num> b) => {'id': id, 'a': a, 'b': b};

final Map<String, Object?> _plan = {
  'v': 1,
  'units': 'metric',
  'scaled': true,
  'layers': {
    'electrical': {'visible': false},
  },
  'walls': [
    _wall('s', [0, 0], [4, 0]),
    _wall('e', [4, 0], [4, 3]),
    _wall('n', [4, 3], [0, 3]),
    _wall('w', [0, 3], [0, 0]),
  ],
  'symbols': [
    {
      'id': 'lamp',
      'kind': 'light',
      'layer': 'electrical',
      'at': [2, 1],
      'size': [0.5, 0.5],
      'angle': 0,
      'mirrored': false,
    },
  ],
};

void main() {
  late Directory out;
  late List<String> notices;
  var format = ExportFormat.png;
  var offered = const <ExportFormat>[];

  setUp(() {
    out = Directory.systemTemp.createTempSync('noted_plan_export');
    notices = [];
    final picker = exportFormatPicker, save = exportSavePicker;
    exportFormatPicker = (context, label, formats) async {
      offered = formats;
      return format;
    };
    exportSavePicker = (name, format) async => '${out.path}${Platform.pathSeparator}${notices.length} $name';
    addTearDown(() {
      exportFormatPicker = picker;
      exportSavePicker = save;
      out.deleteSync(recursive: true);
    });
  });

  Future<(ShellWorld, String)> open(WidgetTester t, Object? data) async {
    final w = await ShellWorld.open(t);
    final sub = w.nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    const codec = PlanCodec();
    final box = commitBox(createBox(codec, const Bounds(100, 100, 480, 360)), codec, codec.decode(data, 1));
    w.nb.current!.insertBox(box);
    w.nb.current!.select(box.id);
    await w.settle(t);
    return (w, box.id);
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 300 && !done(); i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    if (!done()) fail('waited too long');
  }

  /// The file and what was said of it.
  Future<(Uint8List, String)> export(WidgetTester t, ShellWorld w, ExportFormat as) async {
    format = as;
    final said = notices.length;
    final command = w.canvas(t).commands[CanvasCommands.exportBox]!;
    expect(command.enabled, isTrue);
    command.run();
    await until(t, () => notices.length > said);
    final files = out.listSync().whereType<File>().where((f) => f.uri.pathSegments.last.startsWith('$said '));
    return (files.single.readAsBytesSync(), notices.last);
  }

  Future<ExportRgba> pixels(WidgetTester t, Uint8List bytes) async =>
      (await t.runAsync(() => decodeToRgba(bytes, 'x')))!;

  testWidgets('a plan is exported as PNG, JPEG and PDF, with a notice of its hidden layer', (t) async {
    final (w, _) = await open(t, _plan);
    final (png, saidPng) = await export(t, w, ExportFormat.png);
    expect(saidPng, 'Exported 0 Alpha - Floor plan.png. Hidden layer left out: electrical.');
    expect(offered, [ExportFormat.png, ExportFormat.jpeg, ExportFormat.pdf]);
    final picture = await pixels(t, png);
    expect((picture.width, picture.height), (960, 720));
    expect(picture.rgba.sublist(0, 4), [255, 255, 255, 255]);

    final (jpeg, saidJpeg) = await export(t, w, ExportFormat.jpeg);
    expect(saidJpeg, 'Exported 1 Alpha - Floor plan.jpg. Hidden layer left out: electrical.');
    final same = await pixels(t, jpeg);
    expect((same.width, same.height), (960, 720));
    // The same drawing: dark where the PNG is, but for the edges.
    var dark = 0, missed = 0;
    for (var i = 0; i < picture.rgba.length; i += 4) {
      if (picture.rgba[i] > 60) continue;
      dark++;
      if (same.rgba[i] > 150) missed++;
    }
    expect(dark, greaterThan(5000));
    expect(missed, lessThan(dark / 100));

    final (pdf, saidPdf) = await export(t, w, ExportFormat.pdf);
    expect(saidPdf, 'Exported 2 Alpha - Floor plan.pdf. Hidden layer left out: electrical.');
    final text = String.fromCharCodes(pdf);
    expect(text, startsWith('%PDF-1.4'));
    expect(text, contains('/MediaBox [0 0 360 270]'));
    expect(text, allOf(contains('/Width 960'), contains('/Height 720')));
    await w.close(t);
  });

  testWidgets('a plan in Focus view with a draft open gives the same file, and stays as it is', (t) async {
    final (w, id) = await open(t, _plan);
    final (before, _) = await export(t, w, ExportFormat.png);
    w.settings.theme = ThemeSetting.dark;
    expect(w.nb.current!.enterFocusView(id), isTrue);
    await w.settle(t);
    final PlanBoxViewState view = t.state(find.byType(PlanBoxView));
    final plan = view.plan!
      ..zoomIn()
      ..select(['s'])
      ..setTool(PlanTool.wall);
    Offset at(PlanPoint point) => t.getTopLeft(find.byKey(planSurfaceKey)) + view.frame!.viewport.toScreen(point);
    final press = await t.startGesture(at(const PlanPoint(1, 1)), kind: PointerDeviceKind.mouse);
    await press.moveTo(at(const PlanPoint(3, 2)));
    await w.settle(t);
    expect(plan.input.isBusy, isTrue);

    final canvas = w.nb.current!, page = canvas.page, shown = view.frame, canUndo = canvas.canUndo;
    final (during, said) = await export(t, w, ExportFormat.png);
    expect(said, endsWith('Hidden layer left out: electrical.'));
    expect(during, before);
    expect(canvas.page, same(page));
    expect((canvas.canUndo, canvas.focusViewId), (canUndo, id));
    // What is seen, not the frame itself: a colour change may still be on its way.
    expect(view.frame!.scene, same(shown!.scene));
    expect(view.frame!.viewport, shown.viewport);
    expect(view.frame!.marks, shown.marks);
    expect(plan.input.isBusy, isTrue);

    // The draft still becomes a wall, which is in the next file.
    await press.up();
    await w.settle(t);
    expect(plan.data.walls, hasLength(5));
    final (after, _) = await export(t, w, ExportFormat.png);
    expect(after, isNot(before));
    expect(t.takeException(), isNull);
    await w.close(t);
  });

  testWidgets('a plan whose data can\'t be read says so, and no file is made', (t) async {
    final (w, id) = await open(t, _plan);
    final box = w.nb.current!.page.node(id)! as BoxRecord;
    final broken = BoxRecord.create(
      id: 'broken',
      typeId: PlanCodec.id,
      dataVersion: 1,
      bounds: box.bounds,
      data: RawJson.encode({'v': 1, 'walls': 'none'}),
      snapshotText: 'Floor plan',
      rev: 'r1',
    );
    w.nb.current!
      ..insertBox(broken)
      ..select('broken');
    await w.settle(t);
    w.canvas(t).commands[CanvasCommands.exportBox]!.run();
    await until(t, () => notices.isNotEmpty);
    expect(notices, ["This box can't be read. Nothing was exported."]);
    expect(out.listSync(), isEmpty);
    await w.close(t);
  });
}
