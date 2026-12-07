// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

/// Records notices; the flow module stores nothing.
class _NoticeStore implements AttachmentStore {
  final List<String> notices = [];

  @override
  void notify(String message) => notices.add(message);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('the flow module stores nothing');
}

void main() {
  final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
  const ctx = ExportContext(size: Size(900, 400));

  test('the formats: PNG, CSV, the flow file and text', () {
    final f = module.exportFormats(sampleFlow());
    expect(f.map((e) => e.id), ['png', 'csv', 'json', 'text']);
    expect(f[2].extension, 'noted-flow.json');
    expect(f[1].label, contains('lossy'));
  });

  test('CSV, JSON and text contents', () async {
    final d = sampleFlow();
    final csv = utf8.decode((await module.export(d, flowCsvExportFormat, ctx))!.bytes);
    expect(csv, flowToCsv(d));
    expect(csv, startsWith('id,name,status,owner,start,end,progress,group,parent,depends_on\r\n'));
    final json = (await module.export(d, flowJsonExportFormat, ctx))!.bytes;
    expect((decodeFlowFile(json) as FlowFileOk).data, d);
    final text = utf8.decode((await module.export(d, ExportFormat.text, ctx))!.bytes);
    expect(text, flowSnapshot(d));
  });

  test('a flow file exported and dropped back gives equal canonical bytes', () async {
    final d = sampleFlow();
    final json = (await module.export(d, flowJsonExportFormat, ctx))!.bytes;
    final file = IncomingFile('Plan - Flow.noted-flow.json', json);
    expect(module.fileAffinity(file), 2);
    expect(module.fileAffinity(IncomingFile('x.json', json)), 0);
    final made = await module.createFromFile(file, _NoticeStore());
    expect(made, isNotNull);
    expect(jsonEncode(made!.$1.toJson()), jsonEncode(d.toJson()));
    expect(made.$2, newFlowBoxSize);
  });

  test('a newer v is refused with a notice', () async {
    final store = _NoticeStore();
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({'format': 'noted-flow', 'v': 2, 'data': sampleFlow().toJson()})));
    final made = await module.createFromFile(IncomingFile('new.noted-flow.json', bytes), store);
    expect(made, isNull);
    expect(store.notices.single, contains('newer version'));
  });
}
