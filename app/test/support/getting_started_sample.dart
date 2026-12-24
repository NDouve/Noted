// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The generator of the "Getting started" sample binder, the file at
// `assets/samples/getting-started.zip`. To write it again after a change,
// run in `app/`:
//
//   NOTED_WRITE_SAMPLE=1 flutter test test/getting_started_asset_test.dart
//
// Ids, dates and content are fixed, so the same source gives the same files.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted/src/getting_started.dart';
import 'package:noted/src/import/zip_reader.dart' show zipCrc32;
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_core/noted_core.dart';

import 'crafted_zip.dart';

const String _top = 'Getting started';

const String startPageId = '6e6f746564000001';
const String drawPageId = '6e6f746564000002';
const String findPageId = '6e6f746564000003';
const String subPageId = '6e6f746564000004';

/// The key table on "Find and organise".
const List<List<String>> sampleKeys = [
  ['Key', 'Does'],
  ['Ctrl+F', 'Find on this page'],
  ['Ctrl+Shift+F', 'Search all pages'],
  ['F3', 'Next match'],
  ['Ctrl+N', 'New page'],
];

/// The sample's files: the path inside the zip, and the bytes.
Map<String, List<int>> gettingStartedSample() {
  final binder = Binder.create(
    id: gettingStartedBinderId,
    title: _top,
    description: 'A short sample of what Noted does.',
    color: binderPalette[2],
    created: DateTime.utc(2026),
  ).withAiAccess(AiAccess.guarded);
  final picture = _picture();
  final hash = contentHash(picture);
  final pictureName = attachmentFileName(hash, 'png');

  final pages = [
    _page(startPageId, 'Start here', 0, [
      _note('b000000000000101', const Bounds(40, 24, 600, 157), [
        notePlainParagraph('A page is a canvas. Everything on it is a box: a note, a drawing, a picture.'),
        _bullet('Click an empty spot and type to make a note.'),
        _bullet('Move a box: point at it, then drag the grip above it.'),
        _bullet('Resize a box: drag its left, right or bottom edge.'),
        _bullet('Undo with Ctrl+Z. On a Mac, use Cmd where this binder says Ctrl.'),
      ]),
      _note('b000000000000102', const Bounds(40, 216, 600, 152), [
        noteHeading(3, [const NoteRun('In this binder')]),
        _bulletLink('Draw and add pictures', drawPageId),
        _bulletLink('Find and organise', findPageId),
        _bulletLink('Subpages', subPageId),
        notePlainParagraph('To follow a link, hold Ctrl and click it.'),
      ]),
    ]),
    _page(drawPageId, 'Draw and add pictures', 1, [
      _note('b000000000000201', const Bounds(40, 24, 600, 134), [
        _bullet('Draw: press the Pen button in the toolbar (on the Draw tab, if it has tabs).'),
        _bullet('Or press Esc to leave a note, then P for the pen or E for the eraser. Esc puts the tool away.'),
        _bullet(
          'Add a picture: press Esc, then Image in the toolbar (on the Insert tab, if it has tabs). '
          'Or drag a picture file onto the page.',
        ),
      ]),
      _drawing('b000000000000202', const Bounds(40, 184, 320, 220)),
      _record(
        'b000000000000203',
        const ImageCodec(),
        ImageData(
          ref: AttachmentRef(name: 'hills.png', size: picture.length, hash: hash, file: pictureName),
          width: _pictureWidth,
          height: _pictureHeight,
          alt: 'Two hills and a sun',
        ),
        const Bounds(400, 184, 240, 160),
      ),
    ]),
    _page(findPageId, 'Find and organise', 2, [
      _note('b000000000000301', const Bounds(40, 24, 600, 148), [
        _bullet('Search all pages: the search field above the page list. Keys for finding are below.'),
        _bullet('Subpage: in a page\'s Page options menu, choose New subpage.'),
        _bullet('Binder: a set of pages in its own folder. Make one with File, New binder.'),
        _bullet(
          'Done with this sample? In its Binder options menu, choose Remove from sidebar. '
          'Its folder stays on disk until you delete it.',
        ),
      ]),
      _note('b000000000000302', const Bounds(40, 208, 600, 285), [
        notePlainParagraph(
          'A note can hold a table: while typing in a note, press Table in the toolbar '
          '(on the Insert tab, if it has tabs).',
        ),
        _table(sampleKeys),
      ]),
    ]),
    _page(subPageId, 'Subpages', 0, parentId: findPageId, [
      _note('b000000000000401', const Bounds(40, 24, 600, 83), [
        notePlainParagraph(
          'This is a subpage of Find and organise. A page with subpages is called a divider. '
          'It is still an ordinary page.',
        ),
        _linkParagraph('Back to ', 'Start here', startPageId),
      ]),
    ]),
  ];

  return {
    '$_top/$binderFileName': utf8.encode(binder.write()),
    for (final p in pages) '$_top/${p.id}.canvas': utf8.encode(writePage(p)),
    '$_top/$drawPageId.assets/$pictureName': picture,
  };
}

/// [files] as the zip the app ships.
Uint8List gettingStartedZip(Map<String, List<int>> files) =>
    craftZip([for (final e in files.entries) CraftedEntry(e.key, e.value)]);

NotedPage _page(String id, String title, int order, List<BoxRecord> boxes, {String? parentId}) {
  var page = NotedPage.create(PageMeta.create(id: id, title: title, order: order, parentId: parentId));
  for (final b in boxes) {
    page = page.insertNode(b);
  }
  return page;
}

// A box of [data], written through its type's codec.
BoxRecord _record<T>(String id, BoxCodec<T> codec, T data, Bounds bounds) => BoxRecord.create(
  id: id,
  typeId: codec.typeId,
  dataVersion: codec.dataVersion,
  bounds: bounds,
  data: RawJson.encode(codec.encode(data)),
  snapshotText: codec.snapshotText(data),
  rev: 'a${id.substring(1)}',
);

BoxRecord _note(String id, Bounds bounds, List<Map<String, Object?>> blocks) => _record(
  id,
  const NoteCodec(),
  const NoteCodec().decode(<String, Object?>{
    'document': <String, Object?>{'type': 'page', 'children': blocks},
  }, 1),
  bounds,
);

// A table as the note editor keeps it: it measures the rows when it opens one,
// and a table stored with other heights would be saved again on first view.
Map<String, Object?> _table(List<List<String>> rows) {
  const rowHeight = 33.0;
  final table = noteTable(rows);
  for (final cell in table['children']! as List<Map<String, Object?>>) {
    (cell['data']! as Map<String, Object?>)['height'] = rowHeight;
  }
  (table['data']! as Map<String, Object?>)['colsHeight'] = rows.length * (rowHeight + 2) + 2;
  return table;
}

Map<String, Object?> _bullet(String text) => noteBulletedItem([NoteRun(text)]);

Map<String, Object?> _link(String text, String pageId) => {
  'insert': text,
  'attributes': <String, Object?>{'href': notedPageLink(pageId)},
};

Map<String, Object?> _bulletLink(String text, String pageId) => {
  'type': 'bulleted_list',
  'data': {
    'delta': [_link(text, pageId)],
  },
};

Map<String, Object?> _linkParagraph(String before, String text, String pageId) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      {'insert': before},
      _link(text, pageId),
    ],
  },
};

// A few strokes: a house with a tree, and a line under them.
BoxRecord _drawing(String id, Bounds bounds) {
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

  return _record(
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

const int _pictureWidth = 240;
const int _pictureHeight = 160;

// The picture: sky, a sun and two hills, as an indexed-colour PNG. Its data is
// stored uncompressed, so no compressor's version changes the bytes.
Uint8List _picture() {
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
  for (var y = 0; y < _pictureHeight; y++) {
    raw.addByte(0); // no filter
    raw.add([for (var x = 0; x < _pictureWidth; x++) pixel(x, y)]);
  }

  final out = BytesBuilder()..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String type, List<int> data) {
    final body = [...ascii.encode(type), ...data];
    out
      ..add(_u32(data.length))
      ..add(body)
      ..add(_u32(zipCrc32(body)));
  }

  chunk('IHDR', [..._u32(_pictureWidth), ..._u32(_pictureHeight), 8, 3, 0, 0, 0]);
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
