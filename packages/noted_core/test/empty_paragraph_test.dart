// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The one check of a blank last paragraph, through every write that drops it:
// the steward's append and the AI box's append and replace-AI-text (steward
// 2026-12-23, R-9).

Map<String, Object?> _p(
  Object? delta, {
  Map<String, Object?> data = const {},
  Map<String, Object?> more = const {},
}) => {
  'type': 'paragraph',
  'data': {'delta': delta, ...data},
  ...more,
};

Map<String, Object?> _op([Object? attributes]) => {
  'insert': '',
  'attributes': ?attributes,
};

Map<String, Object?> _over(Object? child) => _p(
  <Object?>[],
  more: {
    'children': [child],
  },
);

final _first = _p([
  {'insert': 'first'},
]);

/// What each write leaves before the text it adds, [last] being the note's
/// last block.
Map<String, List<Object?>> _left(Object? last) {
  final data = <String, Object?>{
    'document': {
      'type': 'page',
      'children': [_first, last],
    },
  };
  List<Object?> before(Map<String, Object?> out) {
    final children = ((out['document']! as Map)['children']! as List)
        .cast<Object?>();
    expect(aiBlockText(children.last! as Map), 'two');
    return children.sublist(0, children.length - 1);
  }

  return {
    'the steward': before(
      applyStewardNoteWrite(
        data,
        const StewardWrite(
          content: 'two',
          mode: StewardWriteMode.append,
          code: '00000000000000a1',
        ),
      ),
    ),
    for (final mode in [AiWriteMode.append, AiWriteMode.replaceAiText])
      'an AI box, ${mode.name}': before(
        applyAiWrite(
          data,
          AiWrite(connectionId: 'c', content: 'two', mode: mode),
        ),
      ),
  };
}

void main() {
  final content = <String, Object?>{
    'a formula on an empty insert': _p([
      _op({'formula': 'x+1'}),
    ]),
    'a link on an empty insert': _p([
      _op({'href': 'https://example.com'}),
    ]),
    'a formula beside formatting': _p([
      _op({'bold': true, 'formula': 'x+1'}),
    ]),
    'a formula after an empty insert': _p([
      _op(),
      _op({'formula': 'x+1'}),
    ]),
    'an attribute this version does not know': _p([
      _op({'x.new': 1}),
    ]),
    'attributes that are not an object': _p([
      _op(['bold']),
    ]),
    'an operation field this version does not know': _p([
      {'insert': '', 'x.new': 1},
    ]),
    'an operation that is not an object': _p(['']),
    'an operation without an insert': _p([
      {'retain': 1},
    ]),
    'an embed': _p([
      {
        'insert': {'formula': 'x+1'},
      },
    ]),
    'whitespace': _p([
      {'insert': ' '},
    ]),
    'no data': {'type': 'paragraph'},
    'no delta': {'type': 'paragraph', 'data': <String, Object?>{}},
    'a delta that is not a list': _p('text'),
    'a data field this version does not know': _p(
      <Object?>[],
      data: {'formulaValue': '42'},
    ),
    'a block field this version does not know': _p(
      <Object?>[],
      more: {'x.new': 1},
    ),
    'children that is not a list': _p(<Object?>[], more: {'children': 'text'}),
    'a child that is not a block': _over(42),
    'another block type': {
      'type': 'heading',
      'data': {'delta': <Object?>[], 'level': 1},
    },
    'a block that is not an object': 'text',
  };
  for (final MapEntry(key: name, value: last) in content.entries) {
    test(
      '$name is content: it stays through every append, at the top and three levels down',
      () {
        for (final block in [last, _over(_over(_over(last)))]) {
          for (final MapEntry(key: write, value: left) in _left(
            block,
          ).entries) {
            expect(left, [_first, block], reason: write);
          }
        }
      },
    );
  }

  test('a paragraph that holds nothing goes, its empty subtree too, and only the last one', () {
    final empty = <String, Object?>{
      'no operation': _p(<Object?>[]),
      'an empty insert': _p([_op()]),
      'formatting of nothing': _p([
        _op({
          'bold': true,
          'italic': true,
          'underline': true,
          'strikethrough': true,
          'code': true,
        }),
        _op({
          'font_color': '0xff000000',
          'bg_color': '0xff000000',
          'find_bg_color': '0xff000000',
          'font_family': 'Inter',
          'font_size': 12,
        }),
      ]),
      'a formatted paragraph': _p(
        <Object?>[],
        data: {
          'align': 'center',
          'bgColor': '0xff000000',
          'textDirection': 'rtl',
        },
      ),
      'an AI mark': markAiWritten(_p(<Object?>[])),
      'no children': _p(<Object?>[], more: {'children': <Object?>[]}),
      'an empty tree': _over(_over(_p([_op()]))),
    };
    for (final MapEntry(key: name, value: last) in empty.entries) {
      for (final MapEntry(key: write, value: left) in _left(last).entries) {
        expect(left, [_first], reason: '$name, $write');
      }
    }
  });

  test('a subtree nested very deep is read without running out of stack', () {
    Object? deep(Object? leaf) {
      for (var i = 0; i < 100000; i++) {
        leaf = _over(leaf);
      }
      return leaf;
    }

    expect(isEmptyParagraph(deep(_p(<Object?>[]))), isTrue);
    expect(isEmptyParagraph(deep(content.values.first)), isFalse);
  });
}
