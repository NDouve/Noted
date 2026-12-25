// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A chart's own saved text, written by two devices, and the page merges.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_model.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_core/noted_core.dart';

import 'page_test_support.dart';

CodecRegistry _codecs() => CodecRegistry()
  ..register(const SheetCodec())
  ..register(const VisualCodec())
  ..register(const SlicerCodec());

/// The page on which the chart has saved its rows, then what [a] and [b] each
/// do to their own copy of it.
Future<(NotedPage, NotedPage, NotedPage)> _twoDevices(
  WidgetTester tester,
  void Function(ReportRig) a,
  void Function(ReportRig) b,
) async {
  final boxes = [
    sheet(regions),
    visual('v', sumJson(), text: shownRows),
    slicer('f', regionSlicer({'mode': 'all'})),
  ];
  Future<NotedPage> device(void Function(ReportRig)? change, NotedPage? from) async {
    final rig = ReportRig(tester, boxes);
    if (from != null) rig.takeIn(from);
    rig.watch('v');
    await rig.wait();
    change?.call(rig);
    await rig.wait(1000);
    final page = rig.controller.page;
    rig.dispose();
    return page;
  }

  final first = ReportRig(tester, boxes)..watch('v');
  await first.wait();
  first.editSheet([...regions, ['East', 7]]);
  await first.wait(1000);
  final base = first.controller.page;
  first.dispose();
  return (base, await device(a, base), await device(b, base));
}

String _text(NotedPage page) => (page.node('v')! as BoxRecord).snapshotText;

void main() {
  void editA(ReportRig rig) => rig.editSheet([...regions, ['East', 100]]);
  void editB(ReportRig rig) =>
      rig.edit<SlicerData>('f', (d) => SlicerCommands.pickValues(d, ['North', 'East']));

  testWidgets('a folder conflict copy: a chart nobody touched is not flagged', (tester) async {
    final (_, a, b) = await _twoDevices(tester, editA, editB);
    final va = a.node('v')! as BoxRecord, vb = b.node('v')! as BoxRecord;
    expect(va.data, vb.data, reason: 'neither user edited the chart');
    final merged = mergeConflictCopy(a, b, _codecs(), copyTime: 9, topOfChain: true);
    expect(merged.conflictedIds, isEmpty);
  });

  testWidgets('a three-way merge keeps the rows of the chart', (tester) async {
    final (base, a, b) = await _twoDevices(tester, editA, editB);
    expect(_text(a), contains('North'));
    expect(_text(b), contains('North'));
    final merged = mergePage(base, a, b, _codecs(), theirsTime: 9);
    expect(merged.conflictedIds, isEmpty);
    expect(_text(merged.page), contains('North'));
  });

  test('only a chart\'s text is derived: the Sheet and the filter keep the conflict', () {
    for (final box in [sheet(regions), slicer('f', regionSlicer({'mode': 'all'}))]) {
      BoxRecord wrote(String text, String rev) =>
          box.withContent(data: box.data!, dataVersion: box.dataVersion, snapshotText: text, newRev: rev);
      NotedPage page(BoxRecord b) =>
          NotedPage.fromParts(RawObject.parse('{}'), PageMeta.create(id: 'p', title: 'T', order: 0), [b]);
      final merged = mergeConflictCopy(
        page(wrote('on A', 'rA')),
        page(wrote('on B', 'rB')),
        _codecs(),
        copyTime: 9,
        topOfChain: true,
      );
      expect(merged.conflictedIds, {box.id}, reason: box.typeId);
    }
  });
}
