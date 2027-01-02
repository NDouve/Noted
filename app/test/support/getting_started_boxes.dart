// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The boxes of the guide's pages, each written through its type's codec, and
// the files they hold. Every id, time and byte is fixed.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted/src/import/zip_reader.dart' show zipCrc32;
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_core/noted_core.dart';

/// A box of [data], written through its type's codec.
BoxRecord record<T>(String id, BoxCodec<T> codec, T data, Bounds bounds, {String? device, int? at}) =>
    BoxRecord.create(
      id: id,
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: bounds,
      data: RawJson.encode(codec.encode(data)),
      snapshotText: codec.snapshotText(data),
      rev: 'a${id.substring(1)}',
      device: device,
      at: at,
    );

Map<String, Object?> _document(List<Map<String, Object?>> blocks) => {
  'document': <String, Object?>{'type': 'page', 'children': blocks},
};

BoxRecord note(String id, Bounds bounds, List<Map<String, Object?>> blocks, {String? device, int? at}) => record(
  id,
  const NoteCodec(),
  const NoteCodec().decode(_document(blocks), 1),
  bounds,
  device: device,
  at: at,
);

/// [shown] with [other] recorded as the version of another computer, as a
/// merge leaves a note both sides changed.
BoxRecord conflicted(BoxRecord shown, BoxRecord other, {required String device, required int at}) =>
    shown.withConflict(BoxConflict.other(node: other.toRaw(), device: device, at: at));

Map<String, Object?> line(String text) => notePlainParagraph(text);

Map<String, Object?> bullet(String text) => noteBulletedItem([NoteRun(text)]);

Map<String, Object?> todo(String text, {bool done = false}) => {
  'type': 'todo_list',
  'data': {
    'checked': done,
    'delta': [
      {'insert': text},
    ],
  },
};

Map<String, Object?> equation(String formula) => {
  'type': 'math_equation',
  'data': {'formula': formula},
};

/// A paragraph with a link to the page [pageId] between [before] and [after].
Map<String, Object?> linkLine(String before, String text, String pageId, [String after = '']) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      if (before.isNotEmpty) {'insert': before},
      {
        'insert': text,
        'attributes': <String, Object?>{'href': notedPageLink(pageId)},
      },
      if (after.isNotEmpty) {'insert': after},
    ],
  },
};

// A table as the note editor keeps it: it measures the rows when it opens one,
// and a table stored with other heights would be saved again on first view.
Map<String, Object?> table(List<List<String>> rows) {
  const rowHeight = 33.0;
  final table = noteTable(rows);
  for (final cell in table['children']! as List<Map<String, Object?>>) {
    (cell['data']! as Map<String, Object?>)['height'] = rowHeight;
  }
  (table['data']! as Map<String, Object?>)['colsHeight'] = rows.length * (rowHeight + 2) + 2;
  return table;
}

// A few strokes: a house with a tree, and a line under them.
BoxRecord drawing(String id, Bounds bounds) {
  final blue = PenSettings.colors[1];
  final orange = PenSettings.colors[2];
  final green = PenSettings.colors[3];
  var n = 0;
  Stroke stroke(List<(double, double)> corners, {int? color}) {
    final points = <double>[];
    // Points every few pixels along each side, as a pen gives them.
    for (var i = 0; i + 1 < corners.length; i++) {
      final (ax, ay) = corners[i];
      final (bx, by) = corners[i + 1];
      final steps = math.max(1, (math.max((bx - ax).abs(), (by - ay).abs()) / 6).round());
      for (var k = i == 0 ? 0 : 1; k <= steps; k++) {
        final t = k / steps;
        points.addAll([ax + (bx - ax) * t, ay + (by - ay) * t, 0.5, points.length * 2.0]);
      }
    }
    n++;
    return Stroke(
      id: 'c00000000000000$n',
      t0: n * 1000,
      color: color ?? defaultInkValue,
      size: 4,
      points: Float64List.fromList(points),
    );
  }

  return record(
    id,
    const DrawingCodec(),
    DrawingData(
      strokes: [
        stroke([(40, 90), (40, 180), (170, 182), (168, 90), (40, 90)]),
        stroke([(28, 98), (104, 34), (182, 96)], color: orange),
        stroke([(88, 181), (89, 134), (120, 133), (121, 181)], color: blue),
        stroke([(244, 182), (244, 122)]),
        stroke([
          (244, 124),
          (212, 112),
          (214, 84),
          (232, 76),
          (240, 56),
          (268, 62),
          (272, 80),
          (290, 96),
          (280, 118),
          (244, 124),
        ], color: green),
        stroke([(18, 196), (120, 193), (220, 197), (302, 192)]),
      ],
    ),
    bounds,
  );
}

/// A reference to [bytes] kept as a file in the page's assets folder.
AttachmentRef folderRef(String name, Uint8List bytes) {
  final hash = contentHash(bytes);
  final extension = name.substring(name.lastIndexOf('.') + 1);
  return AttachmentRef(name: name, size: bytes.length, hash: hash, file: attachmentFileName(hash, extension));
}

const int pictureWidth = 240;
const int pictureHeight = 160;

// The picture: sky, a sun and two hills, as an indexed-colour PNG. Its data is
// stored uncompressed, so no compressor's version changes the bytes.
Uint8List pictureBytes() {
  const palette = [
    [0xCF, 0xE3, 0xF5], // sky
    [0xF2, 0xB1, 0x34], // sun
    [0x8F, 0xBC, 0x8F], // far hill
    [0x4E, 0x8A, 0x5B], // near hill
  ];
  int pixel(int x, int y) {
    // Hills are the tops of circles far below the picture.
    bool inside(int cx, int cy, int r) => (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r;
    if (inside(180, 262, 160)) return 3;
    if (inside(58, 250, 165)) return 2;
    if (inside(178, 46, 22)) return 1;
    return 0;
  }

  final raw = BytesBuilder();
  for (var y = 0; y < pictureHeight; y++) {
    raw.addByte(0); // no filter
    raw.add([for (var x = 0; x < pictureWidth; x++) pixel(x, y)]);
  }

  final out = BytesBuilder()..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String type, List<int> data) {
    final body = [...ascii.encode(type), ...data];
    out
      ..add(_u32(data.length))
      ..add(body)
      ..add(_u32(zipCrc32(body)));
  }

  chunk('IHDR', [..._u32(pictureWidth), ..._u32(pictureHeight), 8, 3, 0, 0, 0]);
  chunk('PLTE', [for (final c in palette) ...c]);
  chunk('IDAT', _zlibStored(raw.takeBytes()));
  chunk('IEND', const []);
  return out.takeBytes();
}

List<int> _u32(int v) => [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

// A zlib stream of stored (uncompressed) deflate blocks.
List<int> _zlibStored(List<int> data) {
  final out = <int>[0x78, 0x01];
  for (var at = 0; at < data.length; at += 0xFFFF) {
    final n = math.min(0xFFFF, data.length - at);
    out
      ..add(at + n == data.length ? 1 : 0)
      ..addAll([n & 0xFF, n >> 8, ~n & 0xFF, (~n >> 8) & 0xFF])
      ..addAll(data.getRange(at, at + n));
  }
  var a = 1, b = 0;
  for (final byte in data) {
    a = (a + byte) % 65521;
    b = (b + a) % 65521;
  }
  return out..addAll(_u32((b << 16) | a));
}

/// A one-page PDF that lists what to pack, written out by hand.
Uint8List pdfBytes() {
  const content = 'BT /F1 18 Tf 72 760 Td (Packing list: tent, stove, map) Tj ET';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R '
        '/Resources << /Font << /F1 5 0 R >> >> >>',
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final table = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    out.write('${'$o'.padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$table\n%%EOF\n');
  return ascii.encode(out.toString());
}

BoxRecord image(String id, Bounds bounds, AttachmentRef ref, String alt) => record(
  id,
  const ImageCodec(),
  ImageData(ref: ref, width: pictureWidth, height: pictureHeight, alt: alt),
  bounds,
);

BoxRecord file(String id, Bounds bounds, AttachmentRef ref) =>
    record(id, const FileCodec(), FileData(ref: ref), bounds);

BoxRecord textFile(String id, Bounds bounds, AttachmentRef ref, String text) =>
    record(id, const TextFileCodec(), TextFileData(file: ref, preview: textFilePreview(text)), bounds);

BoxRecord code(String id, Bounds bounds, String language, String text) =>
    record(id, const CodeCodec(), CodeData(language: language, text: text), bounds);

BoxRecord sheet(String id, Bounds bounds, List<List<Object>> rows) => record(
  id,
  const SheetCodec(),
  const SheetCodec().decode({
    'v': 1,
    'sheets': [
      {'id': 'd000000000000001', 'name': 'Sheet 1', 'header': true, 'rows': rows},
    ],
  }, 1),
  bounds,
);

BoxRecord flow(String id, Bounds bounds, Map<String, Object?> data) =>
    record(id, const FlowCodec(), const FlowCodec().decode(data, 1), bounds);

BoxRecord plan(String id, Bounds bounds, Map<String, Object?> data) =>
    record(id, const PlanCodec(), const PlanCodec().decode(data, 1), bounds);

BoxRecord aiBox(String id, Bounds bounds, List<Map<String, Object?>> blocks) =>
    record(id, const AiCodec(), AiBoxData(_document(blocks)), bounds);

/// [box] under the revision of another computer's write.
BoxRecord otherVersion(BoxRecord box) => BoxRecord.create(
  id: box.id,
  typeId: box.typeId,
  dataVersion: box.dataVersion,
  bounds: box.bounds,
  data: box.data!,
  snapshotText: box.snapshotText,
  rev: 'e${box.id.substring(1)}',
  device: box.device,
  at: box.editedAt,
);
