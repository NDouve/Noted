// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/src/model/decimal_number.dart';

import 'model_files.dart';

double? _bytes(String text) => parseDecimal(bytesOf('x${text}y'), 1, text.length + 1);

void main() {
  test('decimal numbers give the nearest double, from bytes and from text', () {
    for (final (text, value) in [
      ('0', 0.0),
      ('-12', -12.0),
      ('+1.5', 1.5),
      ('5.', 5.0),
      ('.5', 0.5),
      ('00012.50', 12.5),
      ('1e3', 1000.0),
      ('1.25E-2', 0.0125),
      ('-1.000000e+00', -1.0),
      ('1e-400', 0.0),
      ('0e999999999', 0.0),
      ('123456789012345678901234567890', 123456789012345678901234567890.0),
      ('0.1000000000000000055511151231257827', 0.1),
      ('9007199254740993', 9007199254740992.0),
    ]) {
      expect(_bytes(text), value, reason: text);
      expect(parseDecimalText(text), value, reason: text);
    }
    expect(_bytes('-0')!.isNegative, isTrue);
    expect(parseDecimalText(' 1.5\n'), 1.5);
  });

  test('any number a program writes is read as Dart reads it', () {
    final random = Random(1);
    for (var i = 0; i < 20000; i++) {
      final value = (random.nextDouble() - 0.5) * pow(10, random.nextInt(60) - 30);
      final text = switch (i % 4) {
        0 => '$value',
        1 => value.toStringAsExponential(random.nextInt(18)),
        2 => value.toStringAsPrecision(1 + random.nextInt(20)),
        _ => value.toStringAsFixed(random.nextInt(18)),
      };
      expect(_bytes(text), double.parse(text), reason: text);
    }
  });

  test('anything else isn’t a number', () {
    for (final text in [
      ...['', '.', '-', '+', 'e5', '1e', '1e+', '1.2.3', '--1', '1-', '1,5', '1 2', '1_000', '1f'],
      ...['nan', 'NaN', '-nan', 'inf', 'Infinity', '-Infinity', '0x10', '0X1p3', '1e400', '\u00A01', '\u0661'],
    ]) {
      expect(_bytes(text), isNull, reason: text);
      expect(parseDecimalText(text), isNull, reason: text);
    }
    // However long, it isn't turned into a number to find out.
    expect((_bytes('0' * 400), _bytes('0' * 401)), (0, null));
    expect((parseDecimalText('0' * 400), parseDecimalText('0' * 401)), (0, null));
  });

  test('whole numbers are digits only, up to a highest', () {
    expect(
      [
        for (final text in ['0', '12', ' 7 ', '007', '2147483647']) parseWhole(text, 0x7FFFFFFF),
      ],
      [
        ...[0, 12, 7, 7, 2147483647],
      ],
    );
    for (final text in [null, '', '-1', '+1', '1.0', '0x1', '1e2', '2147483648', '99999999999999999999999']) {
      expect(parseWhole(text, 0x7FFFFFFF), isNull, reason: text);
    }
  });
}
