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

  // 0245: the export dialog lists the columns the CSV carries.
  test('the CSV label names every column the CSV carries', () {
    final listed = RegExp(r'Columns: ([^.]*)\.').firstMatch(flowCsvExportFormat.label)?.group(1)?.split(', ');
    expect(listed?.map((c) => c.toLowerCase().replaceAll(' ', '_')), flowCsvColumns);
    expect(flowCsvExportFormat.label, contains('No notes, colours, shapes or layout'));
  });

  test('CSV, JSON and text contents', () async {
    final d = sampleFlow();
    final csv = utf8.decode((await module.export(d, flowCsvExportFormat, ctx))!.bytes);
    expect(csv, flowToCsv(d));
    expect(csv, startsWith('id,name,status,owner,start,end,progress,group,parent,depends_on\r\n'));
    final json = (await module.export(d, flowJsonExportFormat, ctx))!.bytes;
    // The file always names the layout mode and direction.
    expect((decodeFlowFile(json) as FlowFileOk).data, d.withTop({'layout': 'manual', 'direction': 'auto'}));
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
    expect(jsonEncode(made!.$1.toJson()), jsonEncode(d.withTop({'layout': 'manual', 'direction': 'auto'}).toJson()));
    expect(made.$2, newFlowBoxSize);
  });

  test('a newer v is refused with a notice', () async {
    final store = _NoticeStore();
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({'format': 'noted-flow', 'v': 2, 'data': sampleFlow().toJson()})));
    final made = await module.createFromFile(IncomingFile('new.noted-flow.json', bytes), store);
    expect(made, isNull);
    expect(store.notices.single, contains('newer version'));
  });

  group('steward settings never travel in a flow file', () {
    FlowData owned() {
      final made = stewardNewFlowData([
        {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
      ], code: 'CODE1');
      return (made as FlowOpsApplied).data;
    }

    void expectNoGrant(FlowData d) {
      final s = BoxSettings.read(d.top[flowSettingsKey]);
      expect(s?.ownerCode, isNull);
      expect(s?.stewardAccess, isEmpty);
      expect(s?.stewardLevel('CODE1'), StewardLevel.read);
      expect(jsonEncode(d.toJson()), isNot(contains('CODE1')));
    }

    test('the export carries no owner and no steward levels', () async {
      final d = owned();
      expect(BoxSettings.read(d.top[flowSettingsKey])!.ownerCode, 'CODE1', reason: 'the source is owned');
      final json = (await module.export(d, flowJsonExportFormat, ctx))!.bytes;
      expect(utf8.decode(json), isNot(contains('CODE1')));
      expect(decodeFlowFile(json), isA<FlowFileOk>());
    });

    test('an import of a file that carries them (a file from an older build) strips them', () async {
      final d = owned();
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode({'format': 'noted-flow', 'v': 1, 'data': d.toJson()})));
      final made = await module.createFromFile(IncomingFile('a.noted-flow.json', bytes), _NoticeStore());
      expectNoGrant(made!.$1);
    });
  });
}
