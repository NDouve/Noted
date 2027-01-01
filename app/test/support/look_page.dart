// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page with one box of every type the build has, one no module knows, and one
// in conflict: what the pictures of the look are taken of.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_core/noted_core.dart';

import 'png_builder.dart';

Map<String, Object?> _paragraph(String text) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      {'insert': text},
    ],
  },
};

Map<String, Object?> _document(List<Map<String, Object?>> children) => {
  'document': {'type': 'page', 'children': children},
};

Map<String, Object?> _table(List<List<String>> rows) => {
  'type': 'table',
  'data': {
    'colsLen': rows.first.length,
    'rowsLen': rows.length,
    'colDefaultWidth': 90.0,
    'rowDefaultHeight': 34.0,
    'colMinimumWidth': 40.0,
  },
  'children': [
    for (var c = 0; c < rows.first.length; c++)
      for (var r = 0; r < rows.length; r++)
        {
          'type': 'table/cell',
          'data': {'colPosition': c, 'rowPosition': r},
          'children': [_paragraph(rows[r][c])],
        },
  ],
};

final Map<String, Object?> _note = _document([
  {
    'type': 'heading',
    'data': {
      'level': 1,
      'delta': [
        {'insert': 'Build a small workspace'},
      ],
    },
  },
  _paragraph('Reuse the existing foundation. Prioritize natural light.'),
  for (final (text, done) in [('Confirm site measurements', true), ('Compare window sizes', false)])
    {
      'type': 'todo_list',
      'data': {
        'checked': done,
        'delta': [
          {'insert': text},
        ],
      },
    },
  _table([
    ['Desk', '2', '=B1*3'],
    ['Lamp', '4', '=1/0'],
  ]),
]);

Map<String, Object?> _drawing() {
  Stroke stroke(String id, int color, double y) => Stroke(
    id: id,
    color: color,
    size: 4,
    points: Float64List.fromList([
      for (var i = 0; i < 12; i++) ...[12.0 + i * 18, y + (i.isEven ? 0 : 9), 0.5, i * 10.0],
    ]),
  );
  return const DrawingCodec().encode(
        DrawingData(
          strokes: [
            for (final (i, color) in PenSettings.colors.indexed) stroke('s$i', color, 14.0 + i * 24),
          ],
        ),
      )!
      as Map<String, Object?>;
}

Map<String, Object?> _attachment(String name, String type, Uint8List bytes) => {
  'name': name,
  'type': type,
  'size': bytes.length,
  'hash': contentHash(bytes),
  'data': base64.encode(bytes),
};

/// An encrypted box in the shape it is stored in. It opens with no passphrase:
/// the bytes are zeros.
Map<String, Object?> _sealed() {
  String zeros(int n) => base64Url.encode(Uint8List(n)).replaceAll('=', '');
  final field = {'alg': 'xchacha20poly1305', 'n': zeros(24), 'c': zeros(48)};
  return {
    'scope': 'app',
    'kdf': {'alg': 'argon2id', 'v': 19, 'm': 65536, 't': 3, 'p': 1, 'salt': zeros(16)},
    'kid': zeros(16),
    'wrap': field,
    'body': field,
  };
}

/// One entry per box: id, type, bounds, data.
List<(String, String, Bounds, Object?)> _boxes() => [
  ('note', 'noted.note', const Bounds(30, 40, 330, 250), _note),
  ('drawing', 'noted.drawing', const Bounds(390, 40, 240, 130), _drawing()),
  (
    'image',
    'noted.image',
    const Bounds(660, 40, 200, 130),
    {'image': _attachment('site.png', 'image/png', buildPng(200, 130)), 'width': 200, 'height': 130, 'alt': 'Site'},
  ),
  (
    'file',
    'noted.file',
    const Bounds(890, 40, 240, 60),
    {'file': _attachment('offer.pdf', 'application/pdf', utf8.encode('%PDF-1.4'))},
  ),
  (
    'code',
    'noted.code',
    const Bounds(390, 200, 330, 110),
    {'language': 'dart', 'text': "final area = 3.5 * 4.2;\n// square metres\nprint('area: \$area');"},
  ),
  (
    'textfile',
    'noted.textfile',
    const Bounds(750, 200, 380, 150),
    {
      'file': _attachment('notes.txt', 'text/plain', utf8.encode('Order the glass first.\nThen the frame.\n')),
      'preview': 'Order the glass first.\nThen the frame.\n',
    },
  ),
  (
    'flow',
    'noted.flow',
    const Bounds(30, 330, 560, 250),
    {
      'view': 'timeline',
      'zoom': 'day',
      'statuses': [
        for (final (id, name) in [('todo', 'To do'), ('doing', 'Doing'), ('blocked', 'Blocked'), ('done', 'Done')])
          {'id': id, 'label': name},
      ],
      'groups': [
        {'id': 'g', 'name': 'Build', 'order': 'a'},
      ],
      'items': [
        for (final (id, title, status, start, end) in [
          ('a', 'Survey', 'done', '2026-12-01', '2026-12-03'),
          ('b', 'Design', 'doing', '2026-12-04', '2026-12-08'),
          ('c', 'Permit', 'blocked', '2026-12-07', '2026-12-10'),
          ('d', 'Build', 'todo', '2026-12-10', '2026-12-13'),
        ])
          {'id': id, 'title': title, 'status': status, 'start': start, 'end': end, 'group': 'g', 'order': id},
      ],
      'links': [
        {'id': 'l', 'from': 'a', 'to': 'b', 'kind': 'depends'},
      ],
    },
  ),
  (
    'sheet',
    'noted.sheet',
    const Bounds(620, 380, 510, 200),
    {
      'v': 1,
      'sheets': [
        {
          'id': 'costs',
          'name': 'Costs',
          'header': true,
          'rows': [
            ['Item', 'Count', 'Price', 'Total'],
            ['Glass', 2, 340, {'f': '=B2*C2'}],
            ['Frame', 1, 910, {'f': '=B3*C3'}],
            ['Sum', null, null, {'f': '=SUM(D2:D3)'}],
          ],
        },
      ],
    },
  ),
  (
    'plan',
    'noted.plan',
    const Bounds(30, 620, 400, 270),
    {
      'v': 1,
      'units': 'metric',
      'scaled': true,
      'walls': [
        for (final (id, ax, ay, bx, by) in [
          ('s', 0, 0, 6, 0),
          ('e', 6, 0, 6, 4),
          ('n', 6, 4, 0, 4),
          ('w', 0, 4, 0, 0),
          ('m1', 4, 0, 4, 4),
        ])
          {
            'id': id,
            'a': [ax, ay],
            'b': [bx, by],
          },
      ],
      'openings': [
        {'id': 'd', 'kind': 'door', 'wall': 's', 'offset': 1, 'width': 0.9, 'hinge': 'a', 'swing': 'left'},
        {'id': 'o', 'kind': 'window', 'wall': 'n', 'offset': 2.5, 'width': 1.6},
      ],
      'rooms': [
        {
          'id': 'r',
          'name': 'Studio',
          'face': ['s', 'm1', 'n', 'w'],
          'at': [2, 2],
        },
      ],
    },
  ),
  (
    'ai',
    'noted.ai',
    const Bounds(460, 620, 320, 130),
    _document([_paragraph('Check insulation clearance and ventilation before finalizing the wall.')]),
  ),
  ('encrypted', 'noted.encrypted', const Bounds(810, 620, 320, 130), _sealed()),
  ('unknown', 'test.other', const Bounds(460, 780, 320, 110), const {'x': 1}),
];

BoxRecord _record(String id, String type, Bounds bounds, Object? data, {String? snapshot}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: bounds,
  data: RawJson.encode(data),
  snapshotText: snapshot ?? 'The saved text of a $type box.',
  rev: 'r-$id',
);

/// The page, with [id] and [title].
NotedPage lookPage({String id = 'look', String title = 'Project overview', PageBackground background = PageBackground.dots}) {
  var page = NotedPage.create(PageMeta.create(id: id, title: title, order: 0).withBackground(background));
  for (final (box, type, bounds, data) in _boxes()) {
    page = page.insertNode(_record(box, type, bounds, data));
  }
  const at = Bounds(810, 780, 320, 110);
  final theirs = _record('conflict', 'noted.note', at, _document([_paragraph('Theirs: two windows.')]));
  final mine = _record('conflict', 'noted.note', at, _document([_paragraph('Mine: three windows.')]));
  return page.insertNode(mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 1000)));
}
