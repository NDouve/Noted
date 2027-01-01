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

/// The two devices merged: as a folder copy and three-way, in both orders.
List<NotedPage> _merges(NotedPage base, NotedPage a, NotedPage b) => [
  for (final (x, y) in [(a, b), (b, a)]) ...[
    mergeConflictCopy(x, y, _codecs(), copyTime: 9, topOfChain: true).page,
    mergePage(base, x, y, _codecs(), theirsTime: 9).page,
  ],
];

/// [page] after a device has shown its chart, and how often that wrote it.
Future<(NotedPage, int)> _shown(WidgetTester tester, NotedPage page, {bool isSheetAllowed = true}) async {
  final rig = ReportRig(tester, const []);
  if (!isSheetAllowed) rig.controller.fileDisallowedTypes = {SheetCodec.id};
  rig.takeIn(page);
  rig.watch('v');
  await rig.wait(1000);
  final result = (rig.controller.page, rig.commits.length);
  rig.dispose();
  return result;
}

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

  testWidgets('another Sheet changed on the other device: the chart keeps its rows, in their revision', (tester) async {
    final (base, a, b) = await _twoDevices(
      tester,
      editA,
      (rig) => rig.takeIn(rig.controller.page.insertNode(sheet(regions, id: 't'))),
    );
    expect(_text(a), contains('100'));
    for (final merged in _merges(base, a, b)) {
      expect(merged.node('t'), isNotNull);
      expect(merged.node('v')!.toRaw(), a.node('v')!.toRaw());
    }
  });

  testWidgets('the Sheet encrypted on one device: none of its values stay', (tester) async {
    void encrypt(ReportRig rig) {
      final plain = rig.controller.page.node('s')! as BoxRecord;
      rig.replace(boxOf('s', SheetCodec.id, 'secret', isEncrypted: true, rev: 'enc', baseRev: plain.rev));
    }

    final (base, a, b) = await _twoDevices(tester, editB, encrypt);
    expect(_text(a), contains('North'));
    for (final merged in _merges(base, a, b)) {
      expect(isEncryptedBox(merged.node('s')! as BoxRecord), isTrue);
      expect(_text(merged), isNot(anyOf(contains('North'), contains('East'), contains('Main'))));
    }
  });

  testWidgets('two devices that each settled the merged page: no conflict and no further write', (tester) async {
    final (base, a, b) = await _twoDevices(tester, editA, editB);
    final merges = _merges(base, a, b);
    final (one, _) = await _shown(tester, merges.first);
    final (two, _) = await _shown(tester, merges.last);
    for (final (x, y) in [(one, two), (two, one), (merges.first, two), (two, merges.first)]) {
      final merge = mergeConflictCopy(x, y, _codecs(), copyTime: 9, topOfChain: true);
      expect(merge.conflictedIds, isEmpty);
      final (shown, _) = await _shown(tester, merge.page);
      expect(_text(shown), contains('East\t100'));
      expect((await _shown(tester, shown)).$2, 0);
    }
    final settled = mergeConflictCopy(one, two, _codecs(), copyTime: 9, topOfChain: true).page;
    expect((await _shown(tester, settled)).$2, 0);
  });

  testWidgets('one device shows rows and the other none: the writes end', (tester) async {
    final (base, a, b) = await _twoDevices(tester, editA, editB);
    for (final first in [true, false]) {
      var page = _merges(base, a, b).first;
      final commits = <int>[];
      for (var i = 0; i < 6; i++) {
        final (next, count) = await _shown(tester, page, isSheetAllowed: i.isEven == first);
        page = next;
        commits.add(count);
      }
      expect(commits.first, 1);
      expect(commits.skip(2), everyElement(0));
      expect(_text(page), 'Column chart');
    }
  });

  testWidgets('the checks of the merged page hold', (tester) async {
    final (_, a, b) = await _twoDevices(tester, editA, editB);
    for (final (x, y) in [(a, b), (b, a)]) {
      final merged = mergeConflictCopy(x, y, _codecs(), copyTime: 9, topOfChain: true).page;
      expect(verifyConflictCopyMerge(merged, x, y, topOfChain: true, codecs: _codecs()), isNull);
      expect(consumedCopyHeld(merged, y, topOfChain: true, codecs: _codecs()), isNull);
    }
  });

  testWidgets('a merge of a Sheet edit and a filter edit keeps no stale value, and a device that shows it puts the rows right', (tester) async {
    final (base, a, b) = await _twoDevices(tester, editA, editB);
    expect(_text(a), allOf(contains('South'), contains('100')));
    expect(_text(b), allOf(contains('East\t7'), isNot(contains('South'))));
    for (final merged in _merges(base, a, b)) {
      expect(_text(merged), allOf(contains('Column chart'), isNot(contains('South')), isNot(contains('7'))));
      final (shown, commits) = await _shown(tester, merged);
      expect(_text(shown), allOf(contains('East\t100'), isNot(contains('South'))));
      expect(commits, 1);
    }
  });

  // Its text stays: under another revision a second merge of the copy would add
  // the chart again.
  testWidgets('a chart that took a new id keeps a stale text until an input changes', (tester) async {
    final (_, a, b) = await _twoDevices(tester, editA, editB);
    final foreign = ForeignNode.read(
      const RawJson.trusted('{"id":"v","type":"group","x":0,"y":0,"width":1,"height":1}'),
      fallbackId: 'v',
    );
    final original = a.replaceNode(foreign);
    final merged = mergeConflictCopy(original, b, _codecs(), copyTime: 9, topOfChain: true).page;
    final chart = merged.nodes.whereType<BoxRecord>().singleWhere((n) => n.typeId == VisualCodec.id);
    final copied = b.node('v')! as BoxRecord;
    expect(chart.id, isNot('v'));
    expect((chart.snapshotText, chart.rev), (copied.snapshotText, copied.rev));
    expect(chart.snapshotText, contains('East\t7'), reason: 'the merged Sheet has 100');
    final again = mergeConflictCopy(merged, b, _codecs(), copyTime: 10, topOfChain: true).page;
    expect(again.nodes.map((n) => n.toRaw()), merged.nodes.map((n) => n.toRaw()));

    for (final (change, text) in <(void Function(ReportRig), String)>[
      ((rig) => rig.editSheet([...regions, ['East', 50]]), 'East\t50\nNorth\t4'),
      ((rig) => rig.edit<SlicerData>('f', (d) => SlicerCommands.pickValues(d, ['East'])), 'East\t100'),
    ]) {
      final rig = ReportRig(tester, const [])..takeIn(again);
      rig.watch(chart.id);
      await rig.wait(1000);
      expect(rig.commits, isEmpty, reason: 'opening the page writes nothing');
      change(rig);
      await rig.wait(1000);
      expect(rig.snapshot(chart.id), 'Column chart\nSource: Main\n\nRegion\tSum of Amount\n$text');
      expect(rig.commits, [chart.id]);
      rig.dispose();
    }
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
