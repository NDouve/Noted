// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_data_support.dart';

void main() {
  const most = ModelDataLimits.encodedBytes;
  List<Object?> measurements(int count) => [for (var i = 0; i < count; i++) measurement('m$i')];
  List<String> keys(int count) => [for (var i = 0; i < count; i++) '0.$i'];
  ModelOutcome add(ModelCommands c) => c.addMeasurement(point(0, 0, 0), point(1, 1, 1));

  /// A box of exactly [bytes] bytes.
  ModelData sized(int bytes) {
    ModelData filled(int length) => decoded(full(more: {'filler': 'x' * length}));
    return filled(bytes - filled(0).encodedBytes);
  }

  test('the numbers', () {
    expect((ModelDataLimits.titleLength, ModelDataLimits.measurements, ModelDataLimits.hidden), (200, 200, 5000));
    expect((ModelDataLimits.linkLength, ModelDataLimits.pictureBytes, most), (2000, 65536, 1048576));
    expect((ModelDataLimits.summaryParts, ModelDataLimits.partNameLength), (200, 100));
  });

  test('200 measurements, ones that can\'t be used too', () {
    expect(after(decoded({'measurements': measurements(199)}), add).measurements, hasLength(200));
    final refused = expectRefused(
      decoded({
        'measurements': [...measurements(199), 5],
      }),
      ModelRefusalReason.tooManyMeasurements,
      add,
    );
    expect((refused.isOverCap, refused.message), (false, 'A model holds 200 measurements.'));
  });

  test('5,000 hidden parts', () {
    expect(after(codec.create(), (c) => c.setHidden(keys(5000), hidden: true)).hidden, hasLength(5000));
    final refused = expectRefused(
      decoded({'hidden': keys(5000)}),
      ModelRefusalReason.tooManyHidden,
      (c) => c.setHidden(['x'], hidden: true),
    );
    expect(refused.message, 'A model holds 5,000 hidden parts.');
  });

  test('5,000 hidden parts, also when the old picture goes with the edit', () {
    // The box is over its size and gets smaller, but not by this.
    final data = decoded({
      'hidden': keys(5000),
      'picture': {'png': base64Encode(png(length: 60000))},
      'later': 'x' * most,
    });
    expect(data.overCap, ModelRefusalReason.tooLarge);
    final refused = expectRefused(data, ModelRefusalReason.tooManyHidden, (c) => c.setHidden(['x'], hidden: true));
    expect(refused.isOverCap, isFalse);
  });

  test('a link of 2,000 characters', () {
    final link = 'https://example.com/'.padRight(2000, 'x');
    expect(after(codec.create(), (c) => c.setLink(link)).linkText, hasLength(2000));
    final refused = expectRefused(codec.create(), ModelRefusalReason.linkTooLong, (c) => c.setLink('${link}x'));
    expect(refused.message, 'A link holds 2,000 characters.');
  });

  test('1 MiB of data, to the byte', () {
    final data = sized(most - 1);
    expect(after(data, (c) => c.setTitle('Cases')).encodedBytes, most);
    final refused = expectRefused(data, ModelRefusalReason.tooLarge, (c) => c.setTitle('Cases!'));
    expect((refused.isOverCap, refused.message), (false, 'A model holds 1 MB of data besides its file.'));
    expectRefused(data, ModelRefusalReason.tooLarge, add);
  });

  test('an embedded file doesn\'t count', () {
    final big = 'A' * (2 * most);
    for (final ref in [
      embeddedRef(big),
      {'data': big},
    ]) {
      final data = decoded({'file': ref});
      expect(data.encodedBytes, lessThan(200));
      expect(data.totalBytes, data.encodedBytes + big.length);
      expect(data.overCap, isNull);
      expect(after(data, add).measurements, hasLength(1));
    }
  });

  test('a move to the folder may take the data over 1 MiB, and nothing else then', () {
    ModelData filled(int length) => decoded({'file': embeddedRef('A' * 5000), 'later': 'x' * length});
    final data = filled(most - filled(0).encodedBytes);
    expect((data.encodedBytes, data.overCap), (most, null));
    final moved = after(data, (c) => c.storeFiles({'aa': (file: '${'f' * 64}.stl', data: null)}));
    expect(moved.overCap, ModelRefusalReason.tooLarge);
    expectRefused(moved, ModelRefusalReason.tooLarge, (c) => c.storeFiles({'aa': (file: null, data: 'A' * 5000)}));
    expectRefused(moved, ModelRefusalReason.tooLarge, add);
  });

  group('a stored box over a cap', () {
    final boxes = <ModelRefusalReason, (Map<String, Object?>, Run)>{
      ModelRefusalReason.titleTooLong: ({'title': 'x' * 201}, (c) => c.setTitle('x')),
      ModelRefusalReason.tooManyMeasurements: ({'measurements': measurements(205)}, (c) => c.removeMeasurement('m0')),
      ModelRefusalReason.tooManyHidden: ({'hidden': keys(5005)}, (c) => c.setHidden(['0.0'], hidden: false)),
      ModelRefusalReason.linkTooLong: (
        {'link': 'https://example.com/'.padRight(2001, 'x')},
        (c) => c.setLink('http://example.com'),
      ),
      ModelRefusalReason.pictureTooLarge: (
        {
          'picture': {'png': base64Encode(png(length: 65537))},
        },
        (c) => c.keepView(view(), picture: picture()),
      ),
      ModelRefusalReason.tooLarge: ({'later': 'x' * most}, (c) => c.setTitle('')),
    };
    boxes.forEach((cap, box) {
      test('shows, is kept, and takes only edits that make it smaller: ${cap.name}', () {
        final json = full(more: box.$1), data = decoded(json);
        expect(data.overCap, cap);
        expect(encoded(data), jsonEncode(json));
        expect(codec.snapshotText(data), contains('Size: 450 x 600 x 180 mm'));
        for (final run in <Run>[
          add,
          (c) => c.setUnits(ModelUnits.inch),
          (c) => c.setFileUnit(ModelFileUnit.foot),
          (c) => c.setHidden(['x'], hidden: true, picture: ModelPicture.tryOf(png(length: 65536))),
        ]) {
          final refused = run(edit(data));
          // The last one changes the large picture for a smaller one.
          if (refused is ModelChanged) {
            expect((cap, refused.data.totalBytes < data.totalBytes), (ModelRefusalReason.pictureTooLarge, true));
            continue;
          }
          expect(refused, isA<ModelRefused>().having((r) => (r.reason, r.isOverCap), 'reason', (cap, true)));
          expect(
            (refused as ModelRefused).message,
            allOf(startsWith('This model is over a limit. '), endsWith(' Delete something first.')),
          );
        }
        expect(after(data, box.$2).totalBytes, lessThan(data.totalBytes));
      });
    });

    test('doesn\'t grow in what is over, also when the rest gets smaller', () {
      // The old picture goes with the edit.
      final large = {'png': base64Encode(png(length: 60000))};
      final data = decoded(full(more: {'hidden': keys(5001), 'picture': large}));
      final refused = expectRefused(data, ModelRefusalReason.tooManyHidden, (c) => c.setHidden(['x'], hidden: true));
      expect(refused.isOverCap, isTrue);
    });

    test('shows 200 measurements and hides every hidden part', () {
      final data = decoded({'measurements': measurements(205), 'hidden': keys(5005)});
      expect((data.measurements.length, data.shownMeasurements.length, data.hidden.length), (205, 200, 5005));
    });
  });
}
