// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';
import 'package:noted_box_collection/src/model/collection_data.dart' show ShortIds;
import 'package:noted_box_collection/src/model/value_reader.dart';

import 'model_test_support.dart';

void main() {
  final data = box({});
  CollectionCell? read(String type, String text, {bool typed = false, bool make = false}) =>
      ValueReader(data.field(type)!, typed: typed, makeChoices: make ? ShortIds(data) : null).read(text);

  test('numbers: a sign, a point, well-formed groups or the unit', () {
    const fits = {
      '0': 0,
      '12': 12,
      '-5': -5,
      '+45': 45,
      '1.50': 1.5,
      '.5': 0.5,
      '5.': 5,
      '1,250': 1250,
      '1,234,567.5': 1234567.5, //
      '12 W': 12, '12W': 12, ' 12 ': 12, '-0': 0, '0.001': 0.001, '123456789012345': 123456789012345,
    };
    fits.forEach((text, number) => expect(read('number', text)?.json, number, reason: text));
    for (final text in [
      '007',
      '00',
      '1,25',
      '12,50',
      '1,2500',
      '1e5',
      '12 V',
      'W',
      '-',
      '.',
      '1 250',
      r'$5',
      '0x10',
      '1234567890123456', //
      '1/2', 'about 12', 'NaN', 'Infinity', ' ',
    ]) {
      expect(read('number', text), isNull, reason: text);
    }
    expect(read('number', '007', typed: true)?.json, 7, reason: 'typed numbers may have leading zeros');
    expect(read('number', '1234567890123456', typed: true), isNull);
  });

  test('imported numbers: plain digits, a minus and a point only', () {
    for (final (text, number) in [('12', 12), ('-5', -5), ('12.50', 12.5), ('0', 0), ('0.5', 0.5)]) {
      expect(readImportedNumber(text), number, reason: text);
    }
    for (final text in ['+4512345678', '1,250', '007', '.5', '5.', '-0', ' 12', '12 W', '1234567890123456']) {
      expect(readImportedNumber(text), isNull, reason: text);
    }
  });

  test('dates: three forms, never one that can be two dates', () {
    for (final text in ['2026-12-24', '24 Dec 2026', 'Dec 24, 2026', '24 december 2026', ' 2026-12-24 ']) {
      expect(read('date', text)?.json, '2026-12-24', reason: text);
    }
    expect(read('date', '1 May 2026')?.json, '2026-05-01');
    for (final text in [
      '1/2/26',
      '12/24/2026',
      '24.12.2026',
      '2026-02-30',
      '30 Feb 2026',
      '24 Dez 2026',
      '24 Dec 26',
      '2026-1-2',
      '20261224',
    ]) {
      expect(read('date', text), isNull, reason: text);
    }
  });

  test('checkboxes, web addresses and pages', () {
    for (final (text, flag) in [
      ('yes', true),
      ('TRUE', true),
      ('No', false),
      ('false', false),
      ('1', null),
      ('on', null),
    ]) {
      expect(read('checkbox', text)?.json, flag, reason: text);
    }
    for (final text in [
      'http://a',
      'https://example.com/x?y',
      'example.com',
      'www.example.co.uk/path',
      'müller.de',
      'example.com:8080/a',
    ]) {
      expect(read('url', text)?.json, text, reason: text);
      expect(webAddress(text)!.scheme, startsWith('http'));
    }
    for (final text in [
      'example',
      '3.14',
      'a b.com',
      'ftp://example.com',
      'javascript:alert(1)',
      'a@b.com',
      'https://',
      'e.g.',
      'file:///x.y',
      'noted:page/$pageA',
    ]) {
      expect(read('url', text), isNull, reason: text);
    }
    expect(webAddress('example.com').toString(), 'https://example.com');
    expect(read('page', 'noted:page/$pageA')?.json, {'page': pageA, 'title': ''});
    expect(read('page', 'noted:box/$pageA'), isNull);
    expect(read('page', 'Home'), isNull);
    final titled = ValueReader(data.field('page')!, pageTitle: (id) => id == pageA ? 'Home' : null);
    expect(titled.read('noted:page/$pageA')?.text, 'Home');
  });

  test('choices are found without case, and made only when asked', () {
    expect(read('choice', ' saw ')?.json, 'saw');
    expect(read('choice', 'Plane'), isNull);
    expect(read('choices', 'drill; SAW;; drill')?.json, ['drill', 'saw']);
    expect(read('choices', 'Saw; Plane'), isNull);
    expect(read('choices', ' ; '), isNull);
    expect(read('choice', 'Plane', make: true)?.text, 'Plane');
    for (final bad in ['a;b', 'a\nb', 'x' * 101]) {
      expect(read('choice', bad, make: true), isNull, reason: bad);
    }
  });

  test('choices are made up to the cap, all of a value or none', () {
    final reader = ValueReader(
      data.field('choices')!,
      makeChoices: ShortIds(data),
      limits: const CollectionLimits(choices: 5),
    );
    expect(reader.read('Plane')!.text, 'Plane');
    expect(reader.read('A; B'), isNull);
    expect(reader.made.map((choice) => choice.name), ['Plane']);
    expect(reader.read('PLANE; A')!.text, 'Plane; A');
    expect(reader.read('B'), isNull);
    expect(reader.merged, {'PLANE'});
    expect(reader.fieldNow.choices.map((choice) => choice.name), ['Saw', 'Drill', 'Lamp', 'Plane', 'A']);
  });

  test('a number is shown in plain digits that read back as it', () {
    final shown = <num, String>{
      0: '0',
      -0.0: '0',
      12.0: '12',
      1.5: '1.5',
      1e-7: '0.0000001',
      -2.5e-9: '-0.0000000025',
      1e21: '1000000000000000000000', //
      1.5e21: '1500000000000000000000', 1.25e22: '12500000000000000000000', 123456789012345: '123456789012345',
    };
    shown.forEach((number, text) {
      expect(plainDecimal(number), text);
      expect(num.parse(text), number);
    });
  });

  test('a free name counts from 2, without case and within the length', () {
    expect(freeName('Name', ['Other']), 'Name');
    expect(freeName('Name', ['name', 'NAME 2']), 'Name 3');
    expect(freeName('x' * 100, ['x' * 100]), '${'x' * 98} 2');
  });
}
