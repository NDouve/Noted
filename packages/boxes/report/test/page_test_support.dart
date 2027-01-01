// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// [SheetCodec], counting what it decodes.
final class CountingSheetCodec extends BoxCodec<SheetData> {
  int decodes = 0;
  static const SheetCodec _codec = SheetCodec();

  @override
  String get typeId => _codec.typeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  SheetData create() => _codec.create();
  @override
  SheetData decode(Object? json, int storedVersion) {
    decodes++;
    return _codec.decode(json, storedVersion);
  }

  @override
  Object? encode(SheetData data) => _codec.encode(data);
  @override
  String snapshotText(SheetData data) => _codec.snapshotText(data);
  @override
  AiExposure aiExposure(SheetData data) => const AiHidden();
}

final class _Module<D> extends BoxModule<D> {
  const _Module(this.codec);

  @override
  final BoxCodec<D> codec;
  @override
  Widget buildEditor(BuildContext context, BoxContext<D> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<D> box) => const SizedBox();
}

/// Files in memory.
final class MemoryFiles extends ChangeNotifier implements AttachmentStore {
  final Map<String, Uint8List> folder = {};
  final List<String> notices = [];
  int reads = 0;

  /// Holds the answer to every read until it completes.
  Completer<void>? gate;

  void arrive(String name, Uint8List bytes) {
    folder[name] = bytes;
    notifyListeners();
  }

  /// Something else in the folder changed.
  void stir() => notifyListeners();

  @override
  Future<Uint8List?> read(String fileName) async {
    reads++;
    final bytes = folder[fileName];
    await gate?.future;
    return bytes;
  }

  @override
  bool exists(String fileName) => folder.containsKey(fileName);
  @override
  Listenable get changes => this;
  @override
  void notify(String message) => notices.add(message);
  @override
  AttachmentStorage get storage => AttachmentStorage.folder;
  @override
  Directory get cacheDirectory => throw UnsupportedError('No cache.');
  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) =>
      throw UnsupportedError('No put.');
  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}
  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => const [];
}

/// The attachment form of a file with [content], in the folder or embedded.
Map<String, Object?> fileJson(String content, {String name = 'data.csv', bool isEmbedded = false}) {
  final bytes = utf8.encode(content), hash = contentHash(bytes);
  return {
    'name': name,
    'size': bytes.length,
    'hash': hash,
    if (isEmbedded) 'data': base64Encode(bytes) else 'file': attachmentFileName(hash, 'csv'),
  };
}

/// The data of a Sheet box with one sheet, `id-Main`.
Map<String, Object?> sheetBox(List<List<Object?>> rows, {List<Object?> styles = const []}) => {
  'v': 1,
  if (styles.isNotEmpty) 'styles': styles,
  'sheets': [
    {'id': 'id-Main', 'name': 'Main', 'header': true, 'rows': rows},
  ],
};

Object formula(String source) => {'f': source};

const Map<String, Object?> mainSheet = {'kind': 'sheet', 'box': 's', 'sheet': 'id-Main', 'header': true};

/// A column chart of `Amount` by `Region`.
Map<String, Object?> sumJson({
  Map<String, Object?> source = mainSheet,
  Map<String, Object?> chart = const {},
  String title = '',
  String amount = 'number',
}) => {
  'v': 1,
  if (title.isNotEmpty) 'title': title,
  'source': source,
  'fields': [
    {'id': 'r', 'name': 'Region', 'type': 'text'},
    {'id': 'a', 'name': 'Amount', 'type': amount},
  ],
  'chart': {
    'kind': 'column',
    'dimension': 'r',
    'measures': [
      {'id': 'm', 'field': 'a', 'aggregation': 'sum'},
    ],
    ...chart,
  },
};

/// A Slicer on `Region`.
Map<String, Object?> regionSlicer(
  Map<String, Object?> pick, {
  Map<String, Object?> source = mainSheet,
  String field = 'Region',
  String title = '',
  String type = 'text',
}) => {
  'v': 1,
  if (title.isNotEmpty) 'title': title,
  'source': source,
  'field': {'name': field, 'type': type},
  'pick': pick,
};

Map<String, Object?> values(List<Object?> values) => {'mode': 'values', 'values': values};

/// The stored text of a visual that shows rows.
const String shownRows = 'Column chart\nSource: Box\n\nRegion\tSum of Amount\nNorth\t99';

BoxRecord boxOf(
  String id,
  String type,
  Object? data, {
  String text = '',
  String rev = 'r1',
  String? baseRev,
  bool isEncrypted = false,
}) => readNode(
  RawJson.trusted(
    jsonEncode({
      'id': id,
      'type': 'text',
      'x': 0,
      'y': 0,
      'width': 200,
      'height': 100,
      'text': text,
      'noted': {'type': type, 'v': 1, 'rev': rev, 'baseRev': ?baseRev, 'data': data, if (isEncrypted) 'encrypted': true},
    }),
  ),
  fallbackId: id,
) as BoxRecord;

BoxRecord sheet(List<List<Object?>> rows, {String id = 's', String rev = 'r1'}) =>
    boxOf(id, SheetCodec.id, sheetBox(rows), text: 'cells', rev: rev);

Uint8List bytesOf(String content) => utf8.encode(content);

BoxRecord visual(String id, Object? data, {String text = ''}) => boxOf(id, VisualCodec.id, data, text: text);

BoxRecord slicer(String id, Object? data, {String text = ''}) => boxOf(id, SlicerCodec.id, data, text: text);

const List<List<Object?>> regions = [
  ['Region', 'Amount'],
  ['North', 1],
  ['South', 2],
  ['North', 3],
];

/// Puts a whole Sheet back.
final class _SheetEdit implements BoxEdit {
  const _SheetEdit(this._data);

  final Object _data;

  @override
  (Object?, BoxEdit) apply(Object? data) => (_data, _SheetEdit(data!));
}

/// A page in a real canvas controller, and what reads it.
final class ReportRig {
  ReportRig(this.tester, List<BoxRecord> boxes, {bool isReadOnly = false}) {
    modules = ModuleRegistry()
      ..register(_Module<SheetData>(sheets), isDefault: true)
      ..register(const _Module<VisualData>(VisualCodec()))
      ..register(const _Module<SlicerData>(SlicerCodec()));
    var page = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
    for (final box in boxes) {
      page = page.insertNode(box);
    }
    controller = CanvasController(page, modules, clock: () => 1, readOnly: isReadOnly);
    report = PageReport.of(controller.boxes);
  }

  final WidgetTester tester;
  final CountingSheetCodec sheets = CountingSheetCodec();
  final MemoryFiles files = MemoryFiles();
  late final ModuleRegistry modules;
  late final CanvasController controller;
  late final PageReport report;
  final List<ChangeNotifier> _readers = [];

  /// Lets [ms] pass without a frame.
  Future<void> wait([int ms = 100]) => tester.binding.delayed(Duration(milliseconds: ms));

  VisualData visualData(String id) => controller.boxes[id]!.data! as VisualData;
  SlicerData slicerData(String id) => controller.boxes[id]!.data! as SlicerData;
  String snapshot(String id) => (controller.page.node(id)! as BoxRecord).snapshotText;

  VisualReader read(String id) {
    final reader = VisualReader(report);
    _readers.add(reader);
    return reader..show(visualData(id), attachments: files);
  }

  SlicerReader readSlicer(String id) {
    final reader = SlicerReader(
      report,
      isConflicted: (id) => controller.conflictedBoxes.any((box) => box.id == id),
    );
    _readers.add(reader);
    return reader..show(slicerData(id), attachments: files);
  }

  /// A Visual on the screen, as its box will be: it shows what the page has, and
  /// keeps its snapshot.
  VisualReader watch(String id, {bool isSealed = false}) {
    final keeper = SnapshotKeeper(report, id), reader = read(id);
    void settle() {
      if (controller.boxes[id]?.data == null) return;
      reader.show(visualData(id), attachments: files);
      keeper.settleVisual(
        visualData(id),
        reader.settled,
        stored: snapshot(id),
        isReadOnly: controller.readOnly,
        isSealed: isSealed,
        commit: (data) {
          commits.add(id);
          controller.commit(id, data);
        },
      );
    }

    reader.addListener(settle);
    controller.boxes.changes.addListener(settle);
    settle();
    return reader;
  }

  /// The boxes whose snapshot was written, one entry each time.
  final List<String> commits = [];

  /// The user edits the Sheet.
  void editSheet(List<List<Object?>> rows, {String id = 's'}) {
    final next = const SheetCodec().decode(jsonDecode(jsonEncode(sheetBox(rows))), 1);
    controller.editBox(id, next, undo: _SheetEdit(controller.boxes[id]!.data!));
  }

  /// The user edits a Visual or a Slicer.
  void edit<D extends ReportData>(String id, D Function(D data) change) {
    final step = ReportChange.of(controller.boxes[id]!.data! as D, change(controller.boxes[id]!.data! as D))!;
    controller.editBox(id, step.data, undo: step.undo);
  }

  /// The page as another device saved it.
  void takeIn(NotedPage page) => controller.applyExternal(page);

  /// Another device put [box] in the page.
  void replace(BoxRecord box) => takeIn(controller.page.replaceNode(box));

  void remove(String id) => takeIn(controller.page.removeNode(id));

  void dispose() {
    for (final reader in _readers) {
      reader.dispose();
    }
    controller.dispose();
    files.dispose();
  }
}

/// Runs [body] with a page of [boxes], under a clock that only `wait` moves.
void reportTest(
  String name,
  List<BoxRecord> boxes,
  Future<void> Function(ReportRig rig) body, {
  bool isReadOnly = false,
}) => testWidgets(name, (tester) async {
  final rig = ReportRig(tester, boxes, isReadOnly: isReadOnly);
  try {
    await body(rig);
  } finally {
    rig.dispose();
  }
});

/// The rows of a chart that is ready.
List<List<Object?>> rowsOf(VisualState? state) => switch (state) {
  VisualReady(:final result) => result.rows,
  _ => throw TestFailure('No chart: $state (${state?.text})'),
};
