// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// CSV and flow-file import as a flow box: the header decides the offer, the
// mapping through csvSheet, and the round trips with the exports.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/convert.dart';
import 'package:noted/src/import/csv_to_flow.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/shell_world.dart';

Future<R> _inline<R>(R Function() work) async => work();

/// What CSV carries of [d], item by item, in id order.
List<Map<String, Object?>> _csvModel(FlowData d) => [
  for (final i in [...d.items]..sort((a, b) => a.id.compareTo(b.id)))
    {
      'id': i.id,
      'title': i.title,
      'status': d.statusesById[i.status]?.label ?? i.status,
      'owner': i.owner,
      'start': i.start,
      'end': i.end,
      'progress': i.progress,
      'group': d.groupsById[i.group]?.name,
      'parent': i.parent,
      'depends_on': {
        for (final l in d.links)
          if (l.shownKind == FlowLinkKind.depends && l.to == i.id) l.from,
      },
    },
];

FlowData _imported(CsvFlow made) => (decodeFlowFile(made.file!.bytes) as FlowFileOk).data;

void main() {
  group('mapping', () {
    test('a 2,000-row CSV export imports to an equal model for the CSV columns', () {
      final statuses = FlowData.defaultStatuses();
      final items = <FlowItem>[
        for (var i = 0; i < 2000; i++)
          FlowItem({
            'id': 'i$i',
            'title': i % 7 == 0 ? '=SUM(A$i)' : 'Task $i, "quoted"\nline two',
            'status': statuses[i % 4].id,
            'order': 'a',
            if (i % 3 == 0) 'owner': '@owner$i',
            if (i % 2 == 0) 'start': formatFlowDate(20000 + i),
            if (i % 4 == 0) 'end': formatFlowDate(20003 + i),
            if (i % 5 == 0) 'progress': i % 101,
            if (i % 6 == 0) 'group': 'g${i % 3}',
            if (i > 0 && i % 9 == 0) 'parent': 'i${i - 1}',
          }),
      ];
      final d = FlowData(
        top: const {'view': 'timeline', 'zoom': 'week'},
        statuses: statuses,
        groups: [for (var g = 0; g < 3; g++) FlowGroup({'id': 'g$g', 'name': 'Lane $g', 'order': 'a$g'.replaceAll('0', 'z')})],
        items: items,
        links: [
          for (var i = 1; i < 2000; i += 10) FlowLink({'id': 'l$i', 'from': 'i${i - 1}', 'to': 'i$i', 'kind': 'depends'}),
        ],
      );
      final made = csvToFlowFile('plan.csv', Uint8List.fromList(utf8.encode(flowToCsv(d))), ImportLimits.desktop);
      expect(made.error, isNull);
      final back = _imported(made);
      expect(back.items, hasLength(2000));
      expect(_csvModel(back), _csvModel(d));
      expect(made.notice, isNull);
    });

    test('a title starting with an apostrophe and formula cells round-trip both ways', () {
      final d = FlowData(
        top: const {'view': 'timeline'},
        statuses: FlowData.defaultStatuses(),
        items: [
          FlowItem(const {'id': 'a', 'title': "'Twas the night", 'status': 'todo', 'order': 'a', 'start': '2026-12-01'}),
          FlowItem(const {'id': 'b', 'title': '=HYPERLINK("x")', 'status': 'todo', 'order': 'b', 'owner': '+1 555'}),
          FlowItem(const {'id': 'c', 'title': '-minus', 'status': 'todo', 'order': 'c', 'owner': '@at'}),
        ],
      );
      final csv = flowToCsv(d);
      expect(csv, contains("''Twas the night"));
      expect(csv, contains('"\'=HYPERLINK(""x"")"'));
      final back = _imported(csvToFlowFile('x.csv', Uint8List.fromList(utf8.encode(csv)), ImportLimits.desktop));
      expect(_csvModel(back), _csvModel(d));

      // Written by hand: a legitimate leading apostrophe is not stripped.
      final hand = _imported(
        csvToFlowFile('h.csv', Uint8List.fromList(utf8.encode("name,start\r\n'Twas,2026-12-01\r\n'=1,\r\n")), ImportLimits.desktop),
      );
      expect(hand.items.map((i) => i.title), ["'Twas", '=1']);
    });

    test('a TSV, the header check, and a CSV without the columns', () {
      final tsv = Uint8List.fromList(utf8.encode('Title\tEnd\tStatus\nShip\t2026-12-20\tWaiting\n'));
      expect(csvFitsFlow('p.tsv', tsv, ImportLimits.desktop), isTrue);
      final made = csvToFlowFile('p.tsv', tsv, ImportLimits.desktop);
      expect(made.file!.name, 'p.noted-flow.json');
      final d = _imported(made);
      expect(d.items.single.end, '2026-12-20');
      expect(made.notice, contains('new statuses: Waiting'));
      final plain = Uint8List.fromList(utf8.encode('a,b\n1,2\n'));
      expect(csvFitsFlow('t.csv', plain, ImportLimits.desktop), isFalse);
      expect(csvToFlowFile('t.csv', plain, ImportLimits.desktop).error, isNotNull);
    });

    test('a semicolon CSV, and characters that are not UTF-8', () {
      const text = 'name;start;owner\nCafé, bar;2026-12-01;Ann\n';
      final bytes = Uint8List.fromList(utf8.encode(text));
      expect(csvFitsFlow('p.csv', bytes, ImportLimits.desktop), isTrue);
      final made = csvToFlowFile('p.csv', bytes, ImportLimits.desktop);
      expect(_imported(made).items.single.title, 'Café, bar');
      expect(_imported(made).items.single.start, '2026-12-01');
      expect(made.notice, '"p.csv": columns split at semicolons.');
      final old = csvToFlowFile('p.csv', latin1.encode(text.replaceAll(';', '\t')), ImportLimits.desktop);
      expect(_imported(old).items.single.title, 'Café, bar');
      expect(_imported(old).items.single.start, '2026-12-01');
      expect(old.notice, contains('"p.csv" isn\'t UTF-8: read as Western European. Check the accents.'));
    });

    test('semicolons in the text of a comma CSV stay text', () {
      final bytes = utf8.encode('name,start,tags (a; b)\nShip,2026-12-01,1; 2\n');
      expect(csvFitsFlow('p.csv', bytes, ImportLimits.desktop), isTrue);
      final made = csvToFlowFile('p.csv', bytes, ImportLimits.desktop);
      expect(_imported(made).items.single.title, 'Ship');
      expect(made.notice, contains('"p.csv": columns split at commas.'));
    });

    test('rows past 2,000 are cut and named in the notice', () {
      final text = StringBuffer('name,start\n');
      for (var i = 0; i < 2010; i++) {
        text.write('T$i,\n');
      }
      final made = csvToFlowFile('big.csv', Uint8List.fromList(utf8.encode(text.toString())), ImportLimits.desktop);
      expect(_imported(made).items, hasLength(2000));
      expect(made.notice, contains('rows past 2000'));
    });
  });

  group('import flow', () {
    late List<String> notices;
    late StreamSubscription<String> sub;

    setUp(() {
      notices = [];
      importRunner = _inline;
      importCapabilities = const ImportCapabilities();
    });

    tearDown(() {
      importRunner = runInIsolate;
      importCapabilities = const ImportCapabilities();
      importLimits = () => ImportLimits.desktop;
    });

    Future<ShellWorld> open(WidgetTester t) async {
      final w = await ShellWorld.open(t, size: const Size(1440, 900));
      sub = w.nb.attachmentNotices.listen(notices.add);
      addTearDown(sub.cancel);
      return w;
    }

    Future<void> until(WidgetTester t, bool Function() done) async {
      final going = inRealTime();
      while (!done() && going()) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      expect(done(), isTrue, reason: 'waited too long');
    }

    bool Function() drop(WidgetTester t, List<File> files) {
      final target = t.widget<DropTarget>(find.byType(DropTarget));
      final at = t.getCenter(find.byKey(PageCanvas.overlayKey));
      target.onDragDone!(
        DropDoneDetails(files: [for (final f in files) DropItemFile(f.path)], localPosition: at, globalPosition: at),
      );
      return () => importsRunning.value == 0;
    }

    Future<File> write(ShellWorld w, String name, List<int> bytes) async {
      final f = File('${w.dir.path}/$name');
      await f.writeAsBytes(bytes);
      return f;
    }

    bool dialogOpen() => find.byKey(const ValueKey('import-dialog')).evaluate().length == 1;

    Future<void> choose(WidgetTester t, String choice, {bool all = false}) async {
      await until(t, dialogOpen);
      await t.tap(find.byKey(ValueKey('import-choice-$choice')));
      await t.pump();
      if (all) {
        await t.tap(find.byKey(const ValueKey('import-use-all')));
        await t.pump();
      }
      await t.tap(find.byKey(const ValueKey('import-ok')));
      await t.pump();
    }

    List<BoxRecord> boxes(ShellWorld w) => w.nb.current!.page.nodes.whereType<BoxRecord>().toList();

    testWidgets('a CSV with name and start columns is offered As a flow and makes one flow box', (t) async {
      final w = await open(t);
      final f = await t.runAsync(() => write(w, 'plan.csv', utf8.encode('Name,Start,End,Status\nDesign,2026-12-01,2026-12-05,Done\nBuild,2026-12-08,,Waiting\n')));
      final done = drop(t, [f!]);
      await choose(t, 'asFlow');
      await until(t, done);
      final b = boxes(w);
      expect(b.map((x) => x.typeId), ['noted.flow']);
      final data = FlowData.fromJson(b.single.data!.decode());
      expect(data.items.map((i) => i.title), ['Design', 'Build']);
      expect(data.items.first.status, 'done');
      expect(notices.single, contains('new statuses: Waiting'));
      await w.close(t);
    });

    testWidgets('a CSV without the columns is not offered As a flow', (t) async {
      final w = await open(t);
      final f = await t.runAsync(() => write(w, 't.csv', utf8.encode('a,b\n1,2\n')));
      final done = drop(t, [f!]);
      await until(t, dialogOpen);
      expect(find.byKey(const ValueKey('import-choice-asFlow')), findsNothing);
      await t.tap(find.byKey(const ValueKey('import-cancel')));
      await until(t, done);
      expect(boxes(w), isEmpty);
      await w.close(t);
    });

    testWidgets('a sticky As a flow meeting a CSV without the columns asks again for it', (t) async {
      final w = await open(t);
      final a = await t.runAsync(() => write(w, 'a.csv', utf8.encode('title,end\nX,2026-12-01\n')));
      final b = await t.runAsync(() => write(w, 'b.csv', utf8.encode('a,b\n1,2\n')));
      final c = await t.runAsync(() => write(w, 'c.csv', utf8.encode('title,start\nY,2026-12-02\n')));
      final done = drop(t, [a!, b!, c!]);
      await choose(t, 'asFlow', all: true);
      await until(t, () => find.text('b.csv').evaluate().isNotEmpty && dialogOpen());
      expect(find.byKey(const ValueKey('import-choice-asFlow')), findsNothing);
      await choose(t, 'asTable');
      await until(t, done);
      expect(boxes(w).map((x) => x.typeId), ['noted.flow', 'noted.note', 'noted.flow']);
      await w.close(t);
    });

    testWidgets('a flow file asks As a flow; a newer v is refused with a notice', (t) async {
      final w = await open(t);
      final good = FlowData.empty().withRecords(FlowKind.item, [
        FlowItem(const {'id': 'keep-me', 'title': 'Kept', 'status': 'todo', 'order': 'a', 'x-unknown': true}),
      ]);
      final f = await t.runAsync(() => write(w, 'Plan.noted-flow.json', encodeFlowFile(good)));
      final newer = await t.runAsync(
        () => write(w, 'New.noted-flow.json', utf8.encode(jsonEncode({'format': 'noted-flow', 'v': 2, 'data': good.toJson()}))),
      );
      final done = drop(t, [f!, newer!]);
      await choose(t, 'asFlow', all: true);
      await until(t, done);
      final b = boxes(w);
      expect(b.map((x) => x.typeId), ['noted.flow']);
      // The file names the layout and direction in effect (docs/file-format.md).
      expect(jsonEncode(FlowData.fromJson(b.single.data!.decode()).toJson()), jsonEncode(good.withTop({'direction': 'auto'}).toJson()));
      expect(notices.single, '"New.noted-flow.json" was made by a newer version of Noted.');
      await w.close(t);
    });
  });
}
