// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_plan/src/model/json_value.dart' show debugJsonEncoded;

import 'plan_test_support.dart';

const PlanPoint _origin = PlanPoint(0, 0);

/// Four by three meters of walls, and [image].
PlanData _traced([Map<String, Object?>? image]) => planOf(
  walls: rectangle(0, 0, 4, 3),
  symbols: [symbol('y', 'bed', 'furniture', 1, 1)],
  more: {'image': image ?? tracing()},
);

Map<String, Object?> _fileOf([Map<String, Object?> more = const {}]) =>
    tracing(file: more)['file']! as Map<String, Object?>;

Map<String, Object?> _imageOf(PlanData data) => data.json['image']! as Map<String, Object?>;

/// Each edit of the image that a lock bars.
final Map<String, PlanOutcome Function(PlanCommands c)> _barred = {
  'replace': (c) => c.replaceImage(_fileOf(), width: 10, height: 10),
  'move': (c) => c.changeImage(at: _origin),
  'turn': (c) => c.changeImage(angle: 10),
  'scale': (c) => c.scaleImage(_origin, const PlanPoint(1, 0), 2),
};

void main() {
  group('reading', () {
    test('takes the defaults for what is absent, and what is there', () {
      final plain = _traced().image!;
      expect((plain.width, plain.height, plain.at, plain.metersPerPixel), (400, 300, const PlanPoint(0, 3), 0.01));
      expect((plain.angle, plain.opacity, plain.isLocked, plain.isVisible), (0, 0.35, false, true));
      expect(plain.file['name'], 'scan.png');
      final set = _traced(tracing(more: {'angle': 90, 'opacity': 0.5, 'locked': true, 'visible': false})).image!;
      expect((set.angle, set.opacity, set.isLocked, set.isVisible), (90, 0.5, true, false));
      expect(_traced(tracing(more: {'angle': -90})).image!.angle, 270);
    });

    test('has the corners right and down of its place, turned counter-clockwise about it', () {
      void corners(num angle, List<(num, num)> expected) {
        final image = _traced(tracing(more: {'angle': angle})).image!;
        for (final (i, (x, y)) in expected.indexed) {
          expectPoint(image.corners[i], x, y);
        }
      }

      corners(0, [(0, 3), (4, 3), (4, 0), (0, 0)]);
      corners(90, [(0, 3), (0, 7), (3, 7), (3, 3)]);
      corners(180, [(0, 3), (-4, 3), (-4, 6), (0, 6)]);
      // Too large to have an angle beside it.
      final far = _traced(tracing(more: {'angle': 1e300})).image!;
      expect((far.corners[1] - far.at).dot(far.corners[3] - far.at), near(0));
      expect(far.corners[3].distanceTo(far.at), near(3));
    });

    test('keeps one that can\'t be used, as one problem, and only removes it', () {
      final whole = tracing();
      final bad = <String, Object?>{
        'nothing': <String, Object?>{},
        'no file': {...whole}..remove('file'),
        for (final (key, values) in [
          ('file', ['x.png', 5, <Object?>[]]),
          ('width', [0, -4, 400.5, '400', 100000001, 9223372036854775807]),
          ('height', [0, 4611686018427387904, null]),
          (
            'at',
            [
              null,
              'x',
              [0],
              [0, 'y'],
              [0, 0, 0],
            ],
          ),
          ('metersPerPixel', [0, -1, '1', null]),
          ('angle', ['x', null]),
          ('opacity', [-0.1, 1.1, '1']),
          ('locked', [1, 'true', null]),
          ('visible', [0, null]),
        ])
          for (final value in values) '$key $value': {...whole, key: value},
        // The product is 0 in 64 bits.
        'huge sides': {...whole, 'width': 4611686018427387904, 'height': 4},
        'pixels': {...whole, 'width': 10001, 'height': 10000},
        for (final (key, value) in [('name', 5), ('hash', null), ('size', '9')])
          'file $key': tracing(file: {key: value}),
      };
      bad.forEach((name, image) {
        final data = _traced(image! as Map<String, Object?>), bytes = encoded(data);
        expect((data.image, data.hasImage), (null, true), reason: name);
        expect(problemsOf(data), ['unreadableImage'], reason: name);
        expect(data.analysis.repairCount, 1, reason: name);
        expect(data.analysis.problems.single.ids, isEmpty, reason: name);
        for (final edits in [
          ..._barred.values,
          (PlanCommands c) => c.showImage(visible: false),
          (PlanCommands c) => c.setScale(_origin, const PlanPoint(4, 0), 8),
        ]) {
          expectRefused(data, PlanRefusalReason.unreadableImage, edits);
        }
        // The drawing is edited beside it.
        expect(encoded(data), bytes);
        final moved = changed(data, edit(data).move(['y'], 1, 0)).data;
        expect(jsonEncode(moved.json['image']), jsonEncode(data.json['image']));
        expect(changed(data, edit(data).removeImage()).data.hasImage, isFalse);
      });
      expect(_traced({...whole, 'width': 10000, 'height': 10000}).image, isNotNull, reason: 'at the most pixels');
      expect(() => decoded({'v': 1, 'image': 'x.png'}), throwsFormatException);
    });

    test('a deep one is no plan, and a huge one is read', () {
      Object? deep = 1;
      for (var i = 0; i < 200; i++) {
        deep = {'x': deep};
      }
      expect(
        () => planOf(
          more: {
            'image': tracing(more: {'later': deep}),
          },
        ),
        throwsFormatException,
      );
      final wide = _traced(tracing(more: {for (var i = 0; i < 50000; i++) 'k$i': i}));
      expect(wide.image, isNotNull);
      expect(encoded(reread(wide)), encoded(wide));
    });

    test('one too far or too small shows as it is, and can be brought back', () {
      final far = _traced(
        tracing(
          more: {
            'at': [99999, 0],
          },
        ),
      );
      expect(far.image, isNotNull);
      expect(problemsOf(far), ['imageOutOfBounds']);
      expect(changed(far, edit(far).changeImage(at: _origin)).data.analysis.problems, isEmpty);
      final small = _traced(tracing(more: {'metersPerPixel': 0.00001}));
      expect(small.image, isNotNull);
      expect(problemsOf(small), ['imageTooSmall']);
      expect(
        changed(small, edit(small).scaleImage(_origin, const PlanPoint(0.004, 0), 4)).data.analysis.problems,
        isEmpty,
      );
      final endless = _traced(tracing(more: {'metersPerPixel': 1e308}));
      expect(problemsOf(endless), ['imageOutOfBounds']);
    });
  });

  group('the file', () {
    test('is named whenever it is a string, whatever the rest is', () {
      final name = '$noHash.png';
      List<String> files(Object? image) => codec.folderFiles(planOf(more: {'image': image}));
      expect(files(tracing()), [name]);
      expect(files(tracing(more: {'width': 'x'})), [name]);
      expect(
        files({
          'file': {'file': name},
        }),
        [name],
      );
      expect(files(tracing(file: {'data': 'AAAA'})), [name]);
      expect(files(tracing(file: {'file': 5})), isEmpty);
      expect(files({'file': 'x.png'}), isEmpty);
      expect(codec.folderFiles(PlanData.empty()), isEmpty);
    });

    test('is kept another way with nothing else changed, whatever is locked', () {
      final data = _traced(tracing(file: {'later': 1}, more: {'locked': true, 'later': 2}));
      final embedded = data.withImageFile(data: 'AAAA');
      expect(_imageOf(embedded), {
        ..._imageOf(data),
        'file': {
          ..._fileOf({'later': 1}),
          'data': 'AAAA',
        }..remove('file'),
      });
      expect(codec.folderFiles(embedded), isEmpty);
      expect(encoded(PlanData.read(embedded.json).withImageFile(file: '$noHash.png')).length, encoded(data).length);
      expect(embedded.withImageFile(file: '$noHash.png'), data);
    });

    test('has bytes that count for nothing and are written by no edit', () {
      final bytes = 'A' * (4 * 1024 * 1024);
      final data = _traced(tracing(file: {'data': bytes}));
      expect(data.encodedBytes, lessThan(2000));
      debugJsonEncoded = 0;
      final moved = edit(data).move(['y'], 1, 0) as PlanChanged;
      final turned = edit(moved.data).changeImage(angle: 9) as PlanChanged;
      expect(debugJsonEncoded, inInclusiveRange(1, 5000));
      expect(turned.data.image!.file['data'], same(data.image!.file['data']));
      expect(
        (edit(turned.data).showImage(visible: false) as PlanChanged).data.image!.file['data'],
        same(data.image!.file['data']),
      );
      // Only a text there is a file.
      final odd = _traced(tracing(file: {'data': List.filled(1000, 1000)}));
      expect(odd.encodedBytes, greaterThan(4000));
    });

    test('that makes the rest too large is refused', () {
      final data = planOf(walls: rectangle(0, 0, 4, 3));
      expectRefused(
        data,
        PlanRefusalReason.tooLarge,
        (c) => c.placeImage(
          _fileOf({'name': 'x' * PlanLimits.encodedBytes}),
          width: 4,
          height: 3,
          at: _origin,
          metersPerPixel: 1,
        ),
      );
    });
  });

  group('an edit', () {
    test('places one, and no second one', () {
      final data = planOf(walls: rectangle(0, 0, 4, 3));
      PlanOutcome place(PlanCommands c, {PlanPoint at = const PlanPoint(1, 2), double pixel = 0.0123456789}) =>
          c.placeImage(_fileOf(), width: 400, height: 300, at: at, metersPerPixel: pixel);
      final after = changed(data, place(edit(data))).data;
      expect(_imageOf(after), {
        'file': _fileOf(),
        'width': 400,
        'height': 300,
        'at': [1, 2],
        'metersPerPixel': 0.0123456789,
      });
      expectRefused(after, PlanRefusalReason.imageThere, place);
      expectRefused(_traced(<String, Object?>{}), PlanRefusalReason.imageThere, place);
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => place(c, at: const PlanPoint(99999, 0)));
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => place(c, at: const PlanPoint(double.nan, 0)));
      expectRefused(data, PlanRefusalReason.imageTooSmall, (c) => place(c, pixel: 0.00002));
      expectRefused(data, PlanRefusalReason.imageTooSmall, (c) => place(c, pixel: 0));
      expectRefused(data, PlanRefusalReason.unwritable, (c) => place(c, pixel: double.infinity));
    });

    test('replaces it as wide in meters, and it shows', () {
      final data = _traced(tracing(more: {'angle': 30, 'opacity': 0.6, 'visible': false, 'later': 7}));
      final file = _fileOf({'name': 'other.png'});
      final after = changed(data, edit(data).replaceImage(file, width: 800, height: 100)).data;
      expect(_imageOf(after), {
        'file': file,
        'width': 800,
        'height': 100,
        'at': [0, 3],
        'metersPerPixel': 0.005,
        'angle': 30,
        'opacity': 0.6,
        'later': 7,
      });
    });

    test('removes a locked one', () {
      final data = _traced(tracing(more: {'locked': true}));
      expect(
        changed(data, edit(data).removeImage()).data,
        planOf(walls: rectangle(0, 0, 4, 3), symbols: [symbol('y', 'bed', 'furniture', 1, 1)]),
      );
      expectRefused(PlanData.empty(), PlanRefusalReason.noImage, (c) => c.removeImage());
      expectRefused(PlanData.empty(), PlanRefusalReason.noImage, (c) => c.changeImage(angle: 1));
    });

    test('moves, turns and shows it, with no default written', () {
      final data = _traced();
      final set = changed(data, edit(data).changeImage(at: const PlanPoint(1, 1), angle: -90)).data;
      expect(_imageOf(set), {
        ..._imageOf(data),
        'at': [1, 1],
        'angle': 270,
      });
      final shown = changed(set, edit(set).showImage(opacity: 0.8, visible: false, locked: true)).data;
      expect(_imageOf(shown), {..._imageOf(set), 'opacity': 0.8, 'visible': false, 'locked': true});
      final back = changed(shown, edit(shown).showImage(opacity: 0.35, visible: true, locked: false)).data;
      final whole = changed(back, edit(back).changeImage(at: const PlanPoint(0, 3), angle: 360)).data;
      expect(encoded(whole), encoded(data));
      for (final same in <PlanOutcome Function(PlanCommands)>[
        (c) => c.changeImage(at: const PlanPoint(0, 3), angle: 0),
        (c) => c.showImage(opacity: 0.35, visible: true, locked: false),
      ]) {
        expect(same(edit(data)), isA<PlanUnchanged>());
        final said = _traced(tracing(more: {'angle': 0, 'opacity': 0.35, 'visible': true, 'locked': false}));
        expect(same(edit(said)), isA<PlanUnchanged>(), reason: 'a default that was written stays');
      }
      for (final opacity in [0.0, 0.09, 1.01, double.nan]) {
        expectRefused(data, PlanRefusalReason.invalidOpacity, (c) => c.showImage(opacity: opacity));
      }
      expectRefused(data, PlanRefusalReason.invalidAngle, (c) => c.changeImage(angle: double.nan));
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.changeImage(at: const PlanPoint(99997, 0)));
      // Its place stays in bounds, and another corner doesn't.
      final edge = _traced(
        tracing(
          more: {
            'at': [99995, 0],
          },
        ),
      );
      expectRefused(
        edge,
        PlanRefusalReason.outOfBounds,
        (c) => c.scaleImage(const PlanPoint(99995, 0), const PlanPoint(99996, 0), 2),
      );
    });

    test('is refused while it is locked, but for how it shows', () {
      final data = _traced(tracing(more: {'locked': true}));
      _barred.forEach((name, run) => expectRefused(data, PlanRefusalReason.imageLocked, run));
      expect(changed(data, edit(data).showImage(visible: false)).data.image!.isVisible, isFalse);
      expect(changed(data, edit(data).showImage(opacity: 0.2)).data.image!.opacity, 0.2);
      expect(changed(data, edit(data).showImage(locked: false)).data.image!.isLocked, isFalse);
    });

    test('of a plan too large to check hides, locks and removes it', () {
      final data = planOf(
        walls: [for (var i = 0; i <= PlanLimits.walls; i++) wall('w$i', 0, i, 1, i)],
        more: {'image': tracing()},
      );
      expect(data.analysis.isChecked, isFalse);
      expect((edit(data).showImage(visible: false) as PlanChanged).data.image!.isVisible, isFalse);
      expect((edit(data).showImage(locked: true) as PlanChanged).data.image!.isLocked, isTrue);
      expect((edit(data).removeImage() as PlanChanged).data.hasImage, isFalse);
      expectRefused(data, PlanRefusalReason.tooManyWalls, (c) => c.changeImage(angle: 1));
    });

    test('scales it alone about the first point, and locks it', () {
      final data = _traced(tracing(more: {'angle': 20}));
      const first = PlanPoint(1, 1), second = PlanPoint(3, 1);
      final after = changed(data, edit(data).scaleImage(first, second, 5)).data;
      expect(_imageOf(after), {
        ..._imageOf(data),
        'at': [-1.5, 6],
        'metersPerPixel': 0.025,
        'locked': true,
      });
      expect(after.scaled, isFalse);
      expect({...after.json}..remove('image'), {...data.json}..remove('image'));
      expectRefused(data, PlanRefusalReason.samePoint, (c) => c.scaleImage(first, first, 5));
      expectRefused(data, PlanRefusalReason.invalidLength, (c) => c.scaleImage(first, second, 0));
      expectRefused(data, PlanRefusalReason.imageTooSmall, (c) => c.scaleImage(first, second, 0.001));
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.scaleImage(first, second, 1e6));
    });

    test('that scales the plan takes it along, whatever is locked, and is refused when it can\'t', () {
      final data = _traced(tracing(more: {'locked': true}));
      final after = changed(data, edit(data).setScale(_origin, const PlanPoint(4, 0), 8)).data;
      expect(
        (after.image!.at, after.image!.metersPerPixel, after.image!.isLocked),
        (const PlanPoint(0, 6), 0.02, true),
      );
      final loose = changed(_traced(), edit(_traced()).setScale(_origin, const PlanPoint(4, 0), 8)).data;
      expect(loose.image!.isLocked, isTrue);
      PlanData alone(Map<String, Object?> more) => planOf(more: {'image': tracing(more: more)});
      final wide = alone({
        'at': [0, 0],
        'metersPerPixel': 200,
      });
      expectRefused(wide, PlanRefusalReason.outOfBounds, (c) => c.setScale(_origin, const PlanPoint(1, 0), 2));
      final small = alone({
        'at': [0, 0],
        'metersPerPixel': 0.0001,
      });
      expectRefused(small, PlanRefusalReason.imageTooSmall, (c) => c.setScale(_origin, const PlanPoint(1, 0), 0.01));
    });

    test('takes one out that can\'t be saved, in the step that can\'t be undone', () {
      final data = codec.decode({
        'v': 1,
        'walls': rectangle(0, 0, 4, 3),
        'image': tracing(more: {'metersPerPixel': double.infinity}),
      }, 1);
      expect((data.isWritable, data.hasUnwritableField, data.unwritableCount), (false, false, 0));
      expect(
        (edit(data).removeImage() as PlanRefused).message,
        'The tracing image in this plan can\'t be saved. Remove it first.',
      );
      final change = edit(data).removeUnwritable() as PlanChanged;
      expect((change.data.hasImage, change.data.walls.length, change.undo), (false, 4, null));
      expect(change.note, 'The tracing image that couldn\'t be saved was removed. This can\'t be undone.');
      // One that is used otherwise goes too: nothing of it can be written.
      final later = codec.decode({
        'v': 1,
        'image': tracing(more: {'later': double.nan}),
      }, 1);
      expect(later.image, isNotNull);
      expect((edit(later).removeUnwritable() as PlanChanged).data.hasImage, isFalse);
      expect(() => codec.encode(later), throwsA(isA<JsonUnsupportedObjectError>()));
    });
  });
}
