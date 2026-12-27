// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';

import 'photos_test_support.dart';

void main() {
  test('each unit: its decimals and its size', () {
    String of(PhotosUnit unit) => unit.length(1.23456789);
    expect(PhotosUnit.values.map(of), ['1234.6 mm', '123.46 cm', '1.235 m', '48.61 in', '4.050 ft']);
    expect(PhotosUnit.values.map((unit) => unit.id), ['mm', 'cm', 'm', 'in', 'ft']);
    for (final unit in PhotosUnit.values) {
      expect(PhotosUnit.tryParse(unit.id), unit);
      expect(unit.number(unit.meters), '1.${'0' * unit.decimals}');
    }
    expect(PhotosUnit.tryParse('inch'), isNull);
  });

  test('halves round away from zero', () {
    expect(PhotosUnit.m.number(1.0005), '1.001');
    expect(PhotosUnit.m.number(-1.0005), '-1.001');
    expect(PhotosUnit.cm.number(0.01005), '1.01');
    expect(PhotosUnit.m.number(-0.0001), '0.000');
    expect(PhotosUnit.m.number(double.infinity), '?');
  });

  test('a change has its sign, and none when it shows as zero', () {
    expect(PhotosUnit.cm.change(0.012), '+1.20 cm');
    expect(PhotosUnit.cm.change(-0.003), '-0.30 cm');
    expect(PhotosUnit.cm.change(0), '0.00 cm');
    expect(PhotosUnit.cm.change(0.00001), '0.00 cm');
    expect(PhotosUnit.cm.change(-0.00001), '0.00 cm');
  });

  test('a typed length: without a unit it is in the box\'s', () {
    expect(PhotosUnit.cm.parse('30'), closeTo(0.3, 1e-12));
    expect(PhotosUnit.mm.parse('30'), closeTo(0.03, 1e-12));
    expect(PhotosUnit.m.parse(' 2.5 '), 2.5);
    expect(PhotosUnit.inch.parse('1 1/2'), closeTo(0.0381, 1e-12));
    expect(PhotosUnit.ft.parse('2'), closeTo(0.6096, 1e-12));
    for (final unit in PhotosUnit.values) {
      expect(unit.parse('30 cm'), closeTo(0.3, 1e-12));
      expect(unit.parse('1\' 6"'), closeTo(0.4572, 1e-12));
      for (final bad in ['', '0', '-1', '1,5', 'x', '1 m 3 ft', '1/0', '9' * 61]) {
        expect(unit.parse(bad), isNull, reason: '$unit: $bad');
      }
    }
  });

  test('meters per pixel come from the two points and their length', () {
    final scale = boxOf(
      photos: [
        photo(
          'p',
          more: {
            'scale': {
              'a': [10, 20],
              'b': [40, 60],
              'meters': 0.25,
            },
          },
        ),
      ],
    ).photos.single.scale!;
    expect(scale.metersPerPixel, 0.005);
    expect((scale.a, scale.b, scale.meters), (at(10, 20), at(40, 60), 0.25));
  });

  test('a line is as long as its distance, an outline as its path, closed with the last side', () {
    final corners = [
      [0, 0],
      [30, 0],
      [30, 40],
    ];
    final data = boxOf(
      photos: [
        photo(
          'p',
          more: scaleOf(0.5),
          marks: [
            mark('line', 'line', [
              [0, 0],
              [30, 40],
            ]),
            mark('open', 'outline', corners),
            mark('closed', 'outline', corners, {'closed': true}),
            mark('arrow', 'arrow', [
              [0, 0],
              [30, 40],
            ]),
          ],
        ),
        photo('q', marks: [line('unscaled', 12.34)]),
      ],
    );
    PhotoLength of(String id) => data.photoOfMark(id)!.lengthOf(data.mark(id)!);
    expect([of('line').pixels, of('open').pixels, of('closed').pixels, of('arrow').pixels], [50, 70, 120, 0]);
    expect(of('line').meters, closeTo(0.25, 1e-12));
    expect((of('closed').text(PhotosUnit.cm), of('closed').number(PhotosUnit.cm)), ('60.00 cm', '60.00'));
    // Without a scale it is in photo pixels, without a unit.
    expect((of('unscaled').isScaled, of('unscaled').meters), (false, null));
    expect((of('unscaled').text(PhotosUnit.cm), of('unscaled').text(PhotosUnit.ft)), ('12.3', '12.3'));
    expect(noScaleText, 'No scale');
  });

  test('setting, changing and clearing the scale changes no mark', () {
    var data = boxOf(
      photos: [
        photo('p', marks: [line('l', 50)]),
      ],
    );
    final marks = data.photos.single.json['marks'];
    for (final (run, text) in <(PhotosOutcome Function(PhotosCommands), String)>[
      ((edit) => edit.setScale('p', at(0, 0), at(100, 0), 1), '50.00 cm'),
      ((edit) => edit.setScale('p', at(0, 0), at(200, 0), 1), '25.00 cm'),
      ((edit) => edit.setUnit(PhotosUnit.m), '0.250 m'),
      ((edit) => edit.clearScale('p'), '50.0'),
    ]) {
      data = changed(data, run).data;
      expect(data.photos.single.json['marks'], same(marks));
      expect(data.photos.single.lengthOf(data.mark('l')!).text(data.unit), text);
    }
    unchanged(data, (edit) => edit.clearScale('p'));
  });

  test('a scale needs 2 pixels and a length above 0, up to 100 km', () {
    final data = boxOf(photos: [photo('p')]);
    PhotosOutcome set(PhotosCommands edit, double pixels, double meters) =>
        edit.setScale('p', at(0, 0), at(pixels, 0), meters);
    changed(data, (edit) => set(edit, 2, 1));
    refused(data, PhotosRefusalReason.scaleTooShort, (edit) => set(edit, 1.99, 1));
    refused(data, PhotosRefusalReason.scaleTooShort, (edit) => set(edit, 0, 1));
    changed(data, (edit) => set(edit, 5, 100000));
    for (final meters in [0.0, -1.0, 100000.01, double.nan, double.infinity, double.minPositive]) {
      refused(data, PhotosRefusalReason.invalidLength, (edit) => set(edit, 5, meters));
    }
    refused(data, PhotosRefusalReason.outsidePhoto, (edit) => set(edit, 401, 1));
  });
}
