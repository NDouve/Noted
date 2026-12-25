// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'visual_ui_support.dart';

final Uint8List _picture = Uint8List.fromList([1, 2, 3]);

VisualData _decode(Object? json) => const VisualCodec().decode(jsonDecode(jsonEncode(json)), 1);

void main() {
  /// The page of [boxes], and what an export of `v` gets from it.
  (VisualWorld, VisualData, ExportContext) page(
    WidgetTester t,
    List<BoxRecord> boxes, {
    Future<Uint8List?> Function()? draw,
  }) {
    final w = VisualWorld(t, boxes);
    return (
      w,
      w.c.boxes['v']!.data! as VisualData,
      ExportContext(size: const Size(480, 360), page: w.c.boxes, viewRenderer: draw ?? () async => _picture),
    );
  }

  /// [export] under the test's clock, which reading needs.
  Future<(ExportedFile?, Object?)> ended(WidgetTester t, Future<ExportedFile?> export) async {
    (ExportedFile?, Object?)? end;
    unawaited(export.then<void>((file) => end = (file, null), onError: (Object e) => end = (null, e)));
    for (var i = 0; i < 50 && end == null; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    return end!;
  }

  testWidgets('a picture is drawn from the finished result, which is let go of after it', (t) async {
    late VisualWorld w;
    late VisualData data;
    late ExportContext context;
    int? held;
    (w, data, context) = page(
      t,
      [placed(visual('v', sumJson())), sheetAt(regions)],
      draw: () async {
        held = w.module.heldResults;
        return _picture;
      },
    );
    final (file, error) = await ended(t, w.module.export(data, ExportFormat.png, context));
    expect(error, isNull);
    expect((file!.bytes, file.notice, held), (_picture, null, 1));
    expect(w.module.heldResults, 0);
    // Also when the drawing fails, or gives nothing.
    final broken = ExportContext(
      size: context.size,
      page: context.page,
      viewRenderer: () async => throw StateError('no'),
    );
    expect((await ended(t, w.module.export(data, ExportFormat.png, broken))).$2, isStateError);
    expect(w.module.heldResults, 0);
    final none = ExportContext(size: context.size, page: context.page);
    expect(await ended(t, w.module.export(data, ExportFormat.png, none)), (null, null));
  });

  testWidgets('CSV holds what the chart shows, with the slicers named in the notice', (t) async {
    final (w, data, context) = page(t, [
      placed(visual('v', sumJson())),
      sheetAt([
        ...regions,
        ['North', 'many'],
      ]),
      slicer('f', regionSlicer(values(['North']), title: 'Region')),
    ]);
    final file = (await ended(t, w.module.export(data, ExportFormat.csv, context))).$1!;
    final text = utf8.decode(file.bytes);
    expect(text, contains('North'));
    expect(text, contains('4'));
    expect(text, isNot(contains('South')));
    expect(file.notice, allOf(contains('Region'), endsWith('1 value in “Amount” couldn\'t be used.')));
    expect(w.module.exportFormats(data), [ExportFormat.png, ExportFormat.csv]);
    expect(await w.module.export(data, ExportFormat.svg, context), isNull);
  });

  for (final (name, format) in [('PNG', ExportFormat.png), ('CSV', ExportFormat.csv)]) {
    testWidgets('$name without a chart is refused with the sentence of its box', (t) async {
      final (w, data, context) = page(t, [placed(visual('v', sumJson(), text: shownRows))]);
      expect(
        (await ended(t, w.module.export(data, format, context))).$2,
        isA<ExportRefused>().having((e) => '$e', 'text', contains('The Sheet isn\'t on this page any more.')),
      );
      expect(w.module.heldResults, 0);
    });
  }

  testWidgets('a kind that isn\'t drawn yet is refused, as a picture and as CSV', (t) async {
    final (w, data, context) = page(t, [
      placed(visual('v', sumJson(chart: {'kind': 'matrix', 'series': 'r'}))),
      sheetAt(regions),
    ]);
    for (final format in [ExportFormat.png, ExportFormat.csv]) {
      expect(
        (await ended(t, w.module.export(data, format, context))).$2,
        isA<ExportRefused>().having((e) => '$e', 'text', contains('This kind of chart can\'t be drawn yet.')),
      );
    }
  });

  test('a kept file goes from the folder into the page and back, and nothing else changes', () async {
    final files = PageFiles(), module = VisualModule();
    final json = {
      ...sumJson(source: {'kind': 'file', 'format': 'csv', 'header': true, 'file': fileJson('Region,Amount\nN,1\n')}),
      'later': 1,
    };
    final data = _decode(json);
    files.folder[data.file!.file['file']! as String] = bytesOf('Region,Amount\nN,1\n');
    final embedded = (await module.convertAttachments(data, AttachmentStorage.embedded, files, []))!;
    expect(embedded.file!.file['data'], isNotNull);
    expect(embedded.file!.file.containsKey('file'), isFalse);
    expect(embedded.json['later'], 1);
    final back = await module.convertAttachments(embedded, AttachmentStorage.folder, files, []);
    expect(back, data);
    expect(await module.convertAttachments(_decode(sumJson()), AttachmentStorage.embedded, files, []), isNull);
  });

  test('a template keeps a chart at a size that holds one', () {
    final module = VisualModule(), data = VisualData.empty();
    expect(module.templateSize(data, const Size(100, 90)), const Size(320, 240));
    expect(module.templateSize(data, const Size(900, 90)), const Size(900, 240));
    expect(module.templateSize(data, const Size(480, 360)), isNull);
  });

  test('a dropped file stays with the box types that took it', () {
    expect(VisualModule().fileAffinity(IncomingFile('a.csv', bytesOf('a,b'))), 0);
  });

  testWidgets('Insert adds one of 480 by 360 and selects it; a read-only page has it off', (t) async {
    final w = VisualWorld(t, [sheetAt(regions)]);
    await w.pump();
    w.canvas.currentState!.commands[VisualCommandIds.insert]!.run();
    await w.settle();
    final box = w.c.page.nodes.whereType<BoxRecord>().last;
    expect((box.typeId, box.bounds.width, box.bounds.height), (VisualCodec.id, 480, 360));
    expect(w.c.selectedId, box.id);
    await t.pumpWidget(const SizedBox());
    final fixed = VisualWorld(t, [sheetAt(regions)], isReadOnly: true);
    await fixed.pump();
    expect(fixed.canvas.currentState!.commands[VisualCommandIds.insert]!.enabled, isFalse);
  });
}
