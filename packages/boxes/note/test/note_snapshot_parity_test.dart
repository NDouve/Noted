// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_core/noted_core.dart';

// The MCP server writes a steward's note box with the core's snapshot; it
// must be the note codec's, so both write paths give the same `text` (0239).

Map<String, Object?> _p(String text, {Map<String, Object?>? attrs, String? value}) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      if (text.isNotEmpty) {'insert': text, 'attributes': ?attrs},
    ],
    'formulaValue': ?value,
  },
};

Map<String, Object?> _cell(int row, int col, String text) => {
  'type': 'table/cell',
  'data': {'rowPosition': row, 'colPosition': col},
  'children': [_p(text)],
};

void main() {
  const codec = NoteCodec();
  final cases = <Map<String, Object?>>[
    {'document': {'type': 'page', 'children': [_p('one'), _p(''), _p('two')]}},
    {
      'document': {
        'type': 'page',
        'children': [
          {'type': 'heading', 'data': {'level': 1, 'delta': [{'insert': 'Title'}]}},
          {'type': 'math_equation', 'data': {'formula': 'x^2'}},
          _p('￼', attrs: {'formula': 'y'}),
          {
            'type': 'table',
            'data': {'rowsLen': 2, 'colsLen': 2},
            'children': [_cell(0, 0, 'a'), _cell(1, 0, 'c'), _cell(0, 1, 'b'), _cell(1, 1, 'd')],
          },
          _p('=A1', value: '3'),
          {
            'type': 'bulleted_list',
            'data': {'delta': [{'insert': 'item'}]},
            'children': [_p('nested')],
          },
        ],
      },
    },
    stewardNewNoteData('# Plan\n\n- one\n- two\n\nText', code: '00000000000000a1'),
  ];

  for (final (i, c) in cases.indexed) {
    test('case $i: the core snapshot is the codec\'s', () {
      expect(noteSnapshotText(c), codec.snapshotText(codec.decode(c, 1)));
    });
  }
}
