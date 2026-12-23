// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

Map<String, Object?> para(String text) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      {'insert': text},
    ],
  },
};

Map<String, Object?> emptyPara() => {
  'type': 'paragraph',
  'data': {'delta': <Object?>[]},
};

Map<String, Object?> ai(String text) => markAiWritten(para(text));

Map<String, Object?> box(List<Object?> children, {String? owner}) => {
  'document': {'type': 'page', 'children': children},
  'owner': ?owner,
  'extra': {'keep': true},
};

AiWrite w(AiWriteMode mode, String md) => AiWrite(connectionId: 'c', content: md, mode: mode);

List<Object?> kids(Map<String, Object?> b) => ((b['document']! as Map)['children']! as List).cast<Object?>();

String text(Object? block) => aiBlockText(block! as Map);

void main() {
  test('append adds marked blocks after the existing ones and drops the blank first line', () {
    final out = applyAiWrite(box([para('mine'), emptyPara()], owner: 'c1'), w(AiWriteMode.append, 'one\n\ntwo'));
    expect(kids(out).map(text), ['mine', 'one', 'two']);
    expect(isAiWritten(kids(out)[0]! as Map), isFalse);
    expect(isAiWritten(kids(out)[1]! as Map), isTrue);
    expect(isAiWritten(kids(out)[2]! as Map), isTrue);
    expect(out['owner'], 'c1');
    expect(out['extra'], {'keep': true});
  });

  test('replace discards everything, user blocks included', () {
    final out = applyAiWrite(box([para('mine'), ai('theirs')]), w(AiWriteMode.replace, 'new'));
    expect(kids(out).map(text), ['new']);
    expect(isAiWritten(kids(out).single! as Map), isTrue);
  });

  test('replace with empty content leaves one empty paragraph', () {
    final out = applyAiWrite(box([para('mine'), ai('theirs')]), w(AiWriteMode.replace, ''));
    expect(kids(out), [emptyPara()]);
  });

  test('replaceAiText removes every run of AI blocks and puts the new ones where the first run was', () {
    final mine1 = para('user 1');
    final mine2 = para('user 2');
    final mine3 = para('user 3');
    final out = applyAiWrite(
      box([mine1, ai('a1'), ai('a2'), mine2, ai('a3'), mine3]),
      w(AiWriteMode.replaceAiText, 'new 1\n\nnew 2'),
    );
    expect(kids(out).map(text), ['user 1', 'new 1', 'new 2', 'user 2', 'user 3']);
    expect(kids(out).map((b) => isAiWritten(b! as Map)), [false, true, true, false, false]);
    // User blocks are the same content, byte for byte.
    expect(jsonEncode(kids(out)[0]), jsonEncode(mine1));
    expect(jsonEncode(kids(out)[3]), jsonEncode(mine2));
    expect(jsonEncode(kids(out)[4]), jsonEncode(mine3));
  });

  test('repeating the same replaceAiText write is idempotent, dividers included', () {
    final write = w(AiWriteMode.replaceAiText, 'one\n\n---\n\ntwo\n\n---');
    final first = applyAiWrite(box([para('mine')]), write);
    expect(kids(first).map((b) => (b! as Map)['type']), ['paragraph', 'paragraph', 'divider', 'paragraph', 'divider']);
    final second = applyAiWrite(first, write);
    final third = applyAiWrite(second, write);
    expect(jsonEncode(second), jsonEncode(first));
    expect(jsonEncode(third), jsonEncode(first));
    // A divider the AI wrote is gone when the AI text is replaced with nothing.
    final cleared = applyAiWrite(first, w(AiWriteMode.replaceAiText, ''));
    expect(kids(cleared).map(text), ['mine']);
  });

  test('replaceAiText with no AI block appends, like append', () {
    final out = applyAiWrite(box([para('mine'), emptyPara()]), w(AiWriteMode.replaceAiText, 'x'));
    expect(kids(out).map(text), ['mine', 'x']);
    expect(isAiWritten(kids(out)[1]! as Map), isTrue);
  });

  // Area 2 R-2: a last paragraph is dropped only when it is known to be empty.
  final op = {'insert': 'recover me'};
  for (final (what, last) in <(String, Map<String, Object?>)>[
    ('a delta that is an object', {'type': 'paragraph', 'data': {'delta': op}}),
    ('a delta that is text', {'type': 'paragraph', 'data': {'delta': 'recover me'}}),
    ('data that is not an object', {'type': 'paragraph', 'data': [op]}),
    ('no data', {'type': 'paragraph', 'text': 'recover me'}),
    ('no delta', {'type': 'paragraph', 'data': {'text': 'recover me'}}),
    ('an embed', {'type': 'paragraph', 'data': {'delta': [{'insert': {'image': 'recover me'}}]}}),
    ('an operation with no insert', {'type': 'paragraph', 'data': {'delta': [{'text': 'recover me'}]}}),
    ('an operation that is not an object', {'type': 'paragraph', 'data': {'delta': ['recover me']}}),
    ('children', {...emptyPara(), 'children': [para('recover me')]}),
    ('children that is not a list', {...emptyPara(), 'children': para('recover me')}),
    // R-3 of 2026-12-23: an empty insert may still hold content.
    for (final (name, op) in <(String, Map<String, Object?>)>[
      ('a formula', {'insert': '', 'attributes': {'formula': 'recover me'}}),
      ('a link', {'insert': '', 'attributes': {'href': 'recover me'}}),
      ('a formula beside formatting', {'insert': '', 'attributes': {'bold': true, 'formula': 'recover me'}}),
      ('an attribute this version does not know', {'insert': '', 'attributes': {'x.new': 'recover me'}}),
      ('attributes that are not an object', {'insert': '', 'attributes': ['recover me']}),
      ('a field this version does not know', {'insert': '', 'x.new': 'recover me'}),
    ])
      ('an empty insert with $name', {'type': 'paragraph', 'data': {'delta': [op]}}),
    ('a formula after an empty insert', {'type': 'paragraph', 'data': {'delta': [{'insert': ''}, {'insert': '', 'attributes': {'formula': 'recover me'}}]}}),
  ]) {
    test('a last paragraph with $what stays through append and replaceAiText, as it was', () {
      for (final mode in [AiWriteMode.append, AiWriteMode.replaceAiText]) {
        final out = applyAiWrite(box([para('mine'), last]), w(mode, 'x'));
        expect(kids(out).length, 3, reason: mode.name);
        expect(jsonEncode(kids(out)[1]), jsonEncode(last), reason: mode.name);
        expect(text(kids(out)[2]), 'x', reason: mode.name);
      }
    });
  }

  test('an empty last paragraph is still dropped, whichever way it is written', () {
    for (final last in [
      emptyPara(),
      para(''),
      {...emptyPara(), 'children': <Object?>[]},
      // Formatting of no text is nothing.
      for (final attributes in <Object?>[
        null,
        <String, Object?>{},
        {'bold': true, 'italic': true, 'underline': true, 'strikethrough': true, 'code': true},
        {'font_color': '0xff000000', 'bg_color': '0xff000000', 'find_bg_color': '0xff000000', 'font_family': 'Inter', 'font_size': 12},
      ])
        {'type': 'paragraph', 'data': {'delta': [{'insert': '', 'attributes': attributes}]}},
    ]) {
      for (final mode in [AiWriteMode.append, AiWriteMode.replaceAiText]) {
        expect(kids(applyAiWrite(box([para('mine'), last]), w(mode, 'x'))).map(text), ['mine', 'x']);
      }
    }
  });

  test('replaceAiText with empty content removes the AI text and keeps the rest', () {
    final out = applyAiWrite(box([ai('a'), para('mine'), ai('b')]), w(AiWriteMode.replaceAiText, ''));
    expect(kids(out).map(text), ['mine']);
    final onlyAi = applyAiWrite(box([ai('a')]), w(AiWriteMode.replaceAiText, ''));
    expect(kids(onlyAi), [emptyPara()]);
  });

  test('a block the user edited is no longer AI text and stays through replaceAiText', () {
    final edited = ai('written');
    ((edited['data']! as Map)['delta']! as List)[0] = {'insert': 'written, then edited'};
    final out = applyAiWrite(box([edited, ai('b')]), w(AiWriteMode.replaceAiText, 'n'));
    expect(kids(out).map(text), ['written, then edited', 'n']);
    expect(identical(kids(out)[0], edited), isTrue);
  });

  test('the input is not changed, and a box without a document gets one', () {
    final input = box([para('mine')]);
    final before = jsonEncode(input);
    applyAiWrite(input, w(AiWriteMode.append, 'x'));
    expect(jsonEncode(input), before);
    final out = applyAiWrite({'owner': 'c'}, w(AiWriteMode.append, 'x'));
    expect(kids(out).map(text), ['x']);
    expect(out['owner'], 'c');
  });

  test('children that is not a list is refused for append and replace-AI-text, the record kept', () {
    final damaged = {
      'document': {'type': 'page', 'children': para('recover me')},
      'owner': 'c1',
    };
    final before = jsonEncode(damaged);
    for (final mode in [AiWriteMode.append, AiWriteMode.replaceAiText]) {
      expect(() => applyAiWrite(damaged, w(mode, 'x')), throwsFormatException);
      expect(aiWriteRefusal(damaged, w(mode, 'x')), isNotNull);
    }
    expect(jsonEncode(damaged), before);
    // Replace is asked to replace everything; a missing children is still empty.
    expect(aiWriteRefusal(damaged, w(AiWriteMode.replace, 'x')), isNull);
    expect(aiWriteRefusal({'document': {'type': 'page'}}, w(AiWriteMode.append, 'x')), isNull);
    // List elements that aren't node objects are carried over, not dropped.
    final odd = box([para('a'), 'stray', 3]);
    expect(kids(applyAiWrite(odd, w(AiWriteMode.append, 'x'))).take(3), [odd['document'] is Map ? kids(odd)[0] : null, 'stray', 3]);
  });

  test('a document that is not an object is refused for append and replace-AI-text, not rebuilt (R-3)', () {
    final damaged = {
      'document': [para('recover me')],
    };
    final before = jsonEncode(damaged);
    for (final mode in [AiWriteMode.append, AiWriteMode.replaceAiText]) {
      expect(aiWriteRefusal(damaged, w(mode, 'x')), isNotNull);
      expect(() => applyAiWrite(damaged, w(mode, 'x')), throwsFormatException);
    }
    expect(jsonEncode(damaged), before);
    expect(aiWriteRefusal(damaged, w(AiWriteMode.replace, 'x')), isNull);
    expect(aiWriteRefusal({'document': null}, w(AiWriteMode.append, 'x')), isNull);
    expect(aiWriteRefusal(<String, Object?>{}, w(AiWriteMode.append, 'x')), isNull);
  });

  test('written markdown uses the importer: images and unsafe links are gone', () {
    final out = applyAiWrite(box([]), w(AiWriteMode.append, '![i](http://x/y.png)\n\n[a](file:///x)'));
    expect(jsonEncode(out), isNot(contains('image')));
    expect(jsonEncode(out), isNot(contains('file:')));
  });
}
