// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The tracing image of a floor plan in the real window: the page's files, its
// reload, its export, and a page made from a template.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_box_plan/src/ui/plan_image_loader.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

BoxRecord _boxOf(Notebook nb) => nb.current!.page.nodes.whereType<BoxRecord>().single;
PlanData _planOf(Notebook nb) => const PlanCodec().decode(_boxOf(nb).data!.decode(), 1);
PlanBoxViewState _view(WidgetTester t) => t.state(find.byType(PlanBoxView));

/// 40 by 30 pixels of red.
Future<Uint8List> _png() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xFFFF0000), ui.BlendMode.src);
  final image = await recorder.endRecording().toImage(40, 30);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

void main() {
  late Uint8List png;
  late String file;

  /// Until [done], with frames and real time for files.
  Future<void> until(WidgetTester t, bool Function() done) async {
    final going = inRealTime();
    while (!done() && going()) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    if (!done()) fail('waited too long');
    await t.pump();
  }

  Future<void> shown(WidgetTester t) => until(t, () => _view(t).image.state == PlanImageState.shown);

  File stored(ShellWorld w, String page) => File('${w.dir.path}/pages/$page.assets/$file');

  Future<void> run(WidgetTester t, ShellWorld w, String id) async {
    final command = w.canvas(t).commands[id]!;
    expect(command.enabled, isTrue, reason: id);
    command.run();
    await w.settle(t);
  }

  /// A plan with an image that was added in Focus view.
  Future<ShellWorld> open(WidgetTester t) async {
    png = (await t.runAsync(_png))!;
    file = attachmentFileName(contentHash(png), 'png');
    final w = await ShellWorld.open(t, picker: ({required imagesOnly}) async => [IncomingFile('Attic scan.png', png)]);
    w.canvas(t).commands[PlanCommandIds.insert]!.run();
    await w.settle(t);
    expect(w.nb.current!.enterFocusView(_boxOf(w.nb).id), isTrue);
    await w.settle(t);
    _view(t).plan!.addWall(const PlanPoint(0, 0), const PlanPoint(4, 0));
    await w.settle(t);
    await run(t, w, PlanCommandIds.addImage);
    await until(t, () => _planOf(w.nb).hasImage);
    await shown(t);
    return w;
  }

  testWidgets('a button of the image shows that it has the keyboard, in the app\'s theme', (t) async {
    // As with a keyboard; a test begins as on a touch screen.
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    final w = await open(t);
    final plan = _view(t).plan!;
    plan
      ..showsDetails = true
      ..showDetailsTab(PlanDetailsTab.plan);
    await w.settle(t);
    final button = find.widgetWithText(OutlinedButton, 'Move image');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    Future<ui.Color> side() async {
      final box = t.renderObject<RenderBox>(find.descendant(of: button, matching: find.byType(Material)));
      RenderObject boundary = box;
      while (!boundary.isRepaintBoundary) {
        boundary = boundary.parent!;
      }
      final at = box.localToGlobal(Offset(1, box.size.height / 2), ancestor: boundary);
      // ignore: invalid_use_of_protected_member
      final image = (boundary.layer! as OffsetLayer).toImageSync(at & const Size(1, 1));
      final data = await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawStraightRgba));
      image.dispose();
      return ui.Color.fromARGB(data!.getUint8(3), data.getUint8(0), data.getUint8(1), data.getUint8(2));
    }

    final accent = Theme.of(t.element(button)).colorScheme.primary;
    expect(await side(), isNot(accent));
    Focus.of(t.element(find.text('Move image'))).requestFocus();
    await t.pumpAndSettle();
    expect(await side(), accent);
    await w.close(t);
  });

  testWidgets('an image is added, removed and brought back, saved, and read again', (t) async {
    final w = await open(t);
    expect(stored(w, w.first).readAsBytesSync(), png);
    expect(_planOf(w.nb).image!.file, {
      'name': 'Attic scan.png',
      'size': png.length,
      'hash': contentHash(png),
      'file': file,
    });
    final text = _boxOf(w.nb).data!.text;
    await run(t, w, PlanCommandIds.removeImage);
    expect((_planOf(w.nb).hasImage, _view(t).image.picture), (false, null));
    await settleSaves(t, w.nb);
    // What an undo needs is still there.
    expect(stored(w, w.first).existsSync(), isTrue);
    _view(t).plan!.undo();
    await shown(t);
    expect(_boxOf(w.nb).data!.text, text);
    _view(t).plan!.redo();
    await w.settle(t);
    expect((_planOf(w.nb).hasImage, _view(t).image.picture), (false, null));
    _view(t).plan!.undo();
    await shown(t);
    await settleSaves(t, w.nb);

    // From the disk, by another notebook and by this window.
    late Notebook again;
    await t.runAsync(() async {
      again = Notebook(PageStore(Directory('${w.dir.path}/pages')), buildModules(), saveDelay: Duration.zero);
      await again.load();
      await again.open(w.first);
    });
    expect(_boxOf(again).data!.text, text);
    expect(_boxOf(again).snapshotText, allOf(contains('Tracing image'), isNot(contains('Attic'))));
    again.dispose();
    await w.openPage(t, w.second);
    expect(find.byType(PlanBoxView), findsNothing);
    await w.openPage(t, w.first);
    await shown(t);
    expect((_view(t).image.picture!.width, _view(t).image.picture!.height), (40, 30));
    expect(t.takeException(), isNull);
    await w.close(t);
  });

  testWidgets('the page\'s files are embedded with it, and moved back to the folder', (t) async {
    final w = await open(t);
    await run(t, w, PlanCommandIds.lockImage);
    final before = _planOf(w.nb).json;
    late AttachmentConversion done;
    await w.run(t, () async => done = await w.nb.convertAttachments(w.first, AttachmentStorage.embedded));
    expect(done.changed, 1);
    expect(done.overLimit, isEmpty);
    final embedded = _planOf(w.nb);
    expect((embedded.image!.file['file'], embedded.image!.isLocked), (null, true));
    expect(embedded.image!.file['data'], isA<String>());
    await until(t, () => !_view(t).image.isBusy);
    await shown(t);

    await w.run(t, () async => done = await w.nb.convertAttachments(w.first, AttachmentStorage.folder));
    expect(done.changed, 1);
    expect(_planOf(w.nb).json, before);
    expect(stored(w, w.first).readAsBytesSync(), png);
    await shown(t);
    await w.close(t);
  });

  testWidgets('the exported file has the image in it, or says that it isn\'t there', (t) async {
    final w = await open(t);
    final out = Directory.systemTemp.createTempSync('noted_plan_export');
    final notices = <String>[];
    final sub = w.nb.attachmentNotices.listen(notices.add);
    final picker = exportFormatPicker, save = exportSavePicker;
    exportFormatPicker = (context, label, formats) async => ExportFormat.png;
    exportSavePicker = (name, format) async => '${out.path}/${notices.length}.png';
    addTearDown(() {
      sub.cancel();
      exportFormatPicker = picker;
      exportSavePicker = save;
      out.deleteSync(recursive: true);
    });
    Future<int> reds() async {
      final said = notices.length;
      w.canvas(t).commands[CanvasCommands.exportBox]!.run();
      await until(t, () => notices.length > said);
      final bytes = File('${out.path}/$said.png').readAsBytesSync();
      final picture = (await t.runAsync(() => decodeToRgba(bytes, 'x')))!;
      var count = 0;
      for (var i = 0; i < picture.rgba.length; i += 4) {
        // 35 % of red on white.
        if (picture.rgba[i] > 250 && (picture.rgba[i + 1] - 166).abs() < 4) count++;
      }
      return count / (picture.width * picture.height) > 0.2 ? 1 : count;
    }

    w.nb.current!.leaveFocusView(_boxOf(w.nb).id);
    await w.settle(t);
    w.nb.current!.select(_boxOf(w.nb).id);
    await w.settle(t);
    expect(await reds(), 1);
    expect(notices.last, isNot(contains('image')));
    // The copy in the cache doesn't stand for the file.
    expect(Directory('${w.dir.path}/app/cache').listSync(recursive: true).whereType<File>(), isNotEmpty);
    stored(w, w.first).deleteSync();
    expect(await reds(), 0);
    expect(notices.last, endsWith('The tracing image isn\'t there.'));
    // What the watcher tells, which the test's world doesn't have.
    await w.run(t, () => w.nb.filesChanged([stored(w, w.first).path]));
    await until(t, () => _view(t).image.state == PlanImageState.missing);
    await w.close(t);
  });

  testWidgets('a page made from a template has the image, with its own file', (t) async {
    final w = await open(t);
    final text = _planOf(w.nb).image!.json;
    await settleSaves(t, w.nb);
    final template = (await t.runAsync(() => w.nb.savePageAsTemplate(w.first, name: 'Flat')))!;
    late String page;
    await w.run(t, () async => page = await w.nb.createPageFromTemplate(template));
    await w.settle(t);
    if (w.nb.currentId != page) await w.openPage(t, page);
    expect(page, isNot(w.first));
    expect(stored(w, page).readAsBytesSync(), png);
    expect(_planOf(w.nb).image!.json, text);
    await shown(t);
    await w.close(t);
  });
}
