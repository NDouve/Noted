// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/src/model/map_wkt.dart';

import 'map_reference.dart';

void main() {
  /// The nodes written plainly again.
  String plain(WktValue value) => switch (value) {
    WktText(:final text) => '"$text"',
    WktNumber(:final value) => '$value',
    WktWord(:final word) => word,
    WktNode(:final keyword, :final values) => '$keyword[${values.map(plain).join(',')}]',
  };
  String read(String text) => parseWkt(text).map(plain).join(' ');
  Matcher refuses(String part) => throwsA(isA<WktException>().having((e) => e.reason, 'reason', contains(part)));

  test('reads both spellings', () {
    expect(read('UNIT["Meter",1.0]'), 'UNIT["Meter",1.0]');
    expect(read('unit ( "Meter" ,\r\n\t-1.5E-3 ) '), 'UNIT["Meter",-0.0015]');
    expect(read('\uFEFFAXIS["Easting",East]'), 'AXIS["Easting",EAST]');
    expect(read('A["say ""x"", [y]"]'), 'A["say "x", [y]"]');
    expect(read('A["é_1",B[+2,C(.5)]]'), 'A["é_1",B[2.0,C[0.5]]]');
  });

  test('reads what follows the first node', () => expect(read('A["x"],B["y"]'), 'A["x"] B["y"]'));

  for (final text in [
    '', ' ', 'A', '"A"', '1', '[1]', 'A[', 'A[]', 'A["x"', 'A["x"]]', 'A["x")', 'A("x"]', 'A["x",]', 'A[,"x"]', //
    'A["x" "y"]',
    'A["x"]B["y"]',
    'A["x"] y',
    'A["x"],',
    'A["x',
    'A["x""]',
    "A['x']",
    'A[1.2.3]',
    'A[--1]',
    'A[+]',
    'A[0x10]',
    'A[1.#INF]', 'A[1e999]', 'A[-1e999]', 'A\u0000[1]',
  ]) {
    test('refuses ${text.isEmpty ? 'nothing' : text}', () => expect(() => parseWkt(text), refuses('damaged')));
  }

  test('a number is short', () {
    expect(read('A[${'1' * 64}]'), isNotEmpty);
    expect(() => parseWkt('A[${'1' * 65}]'), refuses('damaged'));
  });

  test('goes 16 deep', () {
    String nested(int depth) => '${'A[' * depth}1${']' * depth}';
    expect(read(nested(16)), nested(16).replaceFirst('1', '1.0'));
    expect(() => parseWkt(nested(17)), refuses('16 deep'));
  });

  test('takes 64 KiB, and no more', () {
    String padded(int length) => 'A["${'x' * (length - 5)}"]';
    expect(parseWkt(padded(maxWktLength)), hasLength(1));
    expect(() => parseWkt(padded(maxWktLength + 1)), refuses('64 KiB'));
  });

  test('hostile text of full length is refused at once', () {
    final watch = Stopwatch()..start();
    for (final part in ['[', '(', ']', 'A[', '"', '""', 'A["",', ' ', ',', '-', '1', 'A']) {
      final text = part * (maxWktLength ~/ part.length);
      expect(() => parseWkt(text), throwsA(isA<WktException>()), reason: part);
      expect(() => parseWkt('A[$text'.substring(0, maxWktLength)), throwsA(isA<WktException>()), reason: 'A[$part');
    }
    // Far above what reading once takes, far below what reading again from
    // every character would.
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('every cut of a real text is refused', () {
    final text = wktOf('EPSG:2272');
    for (var end = 0; end < text.length; end++) {
      expect(() => parseWkt(text.substring(0, end)), throwsA(isA<WktException>()), reason: '$end');
    }
  });
}
