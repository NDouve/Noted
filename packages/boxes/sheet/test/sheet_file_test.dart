// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'model_test_support.dart';

/// Why a file is refused; null when it is read.
String? refused(Object? json, {SheetLimits limits = const SheetLimits()}) =>
    refusedText(jsonEncode(json), limits: limits);

String? refusedText(String text, {SheetLimits limits = const SheetLimits()}) =>
    switch (decodeSheetFile(utf8.encode(text), limits: limits)) {
      SheetFileOk() => null,
      SheetFileRefused(:final reason) => reason,
    };

void main() {
  Map<String, Object?> file(Object? data, {Object? version = 1}) => {
    'format': 'noted-sheet',
    'v': version,
    'data': data,
  };
  final small = {
    'v': 1,
    'sheets': [
      sheetJson([
        ['abcd', 2],
        ['x'],
      ]),
    ],
  };

  test('a box comes back equal, ids and unknown keys included', () {
    for (var seed = 0; seed < 50; seed++) {
      final data = RandomCells(Random(seed)).data();
      final read = decodeSheetFile(encodeSheetFile(data));
      expect((read as SheetFileOk).data, data);
    }
    expect(isSheetFileName('a.NOTED-sheet.json'), isTrue);
    expect(isSheetFileName('a.json'), isFalse);
  });

  test('what is no sheet file is refused', () {
    const notOne = 'is not a sheet file';
    for (final text in ['', '{', 'null', '[]', '{}', '1', '{"format":"noted-flow","v":1}', '\u0000']) {
      expect(refusedText(text), notOne, reason: text);
    }
    expect(decodeSheetFile([0xff, 0xfe, 0x00]), isA<SheetFileRefused>());
    for (final version in [null, '1', 0, -1, 1.5]) {
      expect(refused(file(small, version: version)), notOne, reason: '$version');
    }
    expect(refused(file(small, version: 2)), 'was made by a newer version of Noted');
  });

  test('data that can\'t be read is refused, and never throws', () {
    for (final data in [
      null,
      [],
      {
        'v': 2,
        'sheets': [sheetJson([])],
      },
      {'v': 1, 'sheets': <Object?>[]},
      {
        'v': 1,
        'sheets': [
          sheetJson([maxRows + 1]),
        ],
      },
      {
        'v': 1,
        'sheets': [
          sheetJson([
            [
              {'gap': 1e300},
            ],
          ]),
        ],
      },
      {
        'v': 1,
        'sheets': [
          sheetJson([
            [<Object?>[]],
          ]),
        ],
      },
    ]) {
      expect(refused(file(data)), 'holds a sheet that can\'t be read', reason: '$data');
    }
    final deep = '${'[' * 200000}${']' * 200000}';
    expect(refusedText('{"format":"noted-sheet","v":1,"data":$deep}'), 'holds a sheet that can\'t be read');
    expect(refusedText('{"format":"noted-sheet","v":1,"data":{"v":1,"x":$deep}}'), 'holds a sheet that can\'t be read');
    expect(refusedText('{"format":"noted-sheet","v":1,"data":{"v":1e999}}'), 'holds a sheet that can\'t be read');
  });

  test('random damage never throws anything else', () {
    final random = Random(9);
    final good = encodeSheetFile(RandomCells(Random(2)).data());
    for (var i = 0; i < 500; i++) {
      final bytes = [...good];
      for (var n = 0; n <= random.nextInt(4); n++) {
        bytes[random.nextInt(bytes.length)] = random.nextInt(256);
      }
      decodeSheetFile(random.nextBool() ? bytes : bytes.sublist(0, random.nextInt(bytes.length)));
    }
  });

  test('every cap, at it and over it', () {
    final bytes = utf8.encode(jsonEncode(small)).length;
    for (final (at, over) in const [
      (SheetLimits(cells: 3), SheetLimits(cells: 2)),
      (SheetLimits(sheets: 1), SheetLimits(sheets: 0)),
      (SheetLimits(textLength: 4), SheetLimits(textLength: 3)),
    ]) {
      expect(refused(file(small), limits: at), isNull);
      expect(refused(file(small), limits: over), startsWith('is over a limit. '));
    }
    expect(refused(file(small), limits: SheetLimits(encodedBytes: bytes)), isNull);
    expect(refused(file(small), limits: SheetLimits(encodedBytes: bytes - 1)), startsWith('is over a limit. '));
    final styled = {
      'v': 1,
      'styles': [
        {'b': true},
        {'a': 'left'},
      ],
      'sheets': [
        sheetJson([
          [
            {'v': 1, 's': 0},
            {'v': 1, 's': 1},
          ],
        ]),
      ],
    };
    expect(refused(file(styled), limits: const SheetLimits(styles: 2)), isNull);
    expect(refused(file(styled), limits: const SheetLimits(styles: 1)), startsWith('is over a limit. '));
    final long = {
      'v': 1,
      'sheets': [
        sheetJson([
          [
            {'f': '=${'1' * 8192}'},
          ],
        ]),
      ],
    };
    expect(refused(file(long)), contains('A formula holds 8,192 characters.'));
  });

  test('a file that is too large is refused before it is read', () {
    final text = '{"format":"noted-sheet"${' ' * (3 * 1024 * 1024)}';
    expect(refusedText(text), 'is over a limit. A Sheet box holds 2 MB of data.');
  });
}
