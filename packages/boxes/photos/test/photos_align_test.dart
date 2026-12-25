// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';

import 'photos_test_support.dart';

/// Pairs that move by ([x], [y]).
List<PhotoPair> shift(num x, num y, {int count = 2}) => [
  for (final (px, py) in [(50, 50), (250, 50), (50, 200)].take(count)) (at: at(px, py), to: at(px + x, py + y)),
];

List<String> inFrame(PhotosData data) => [for (final photo in data.inFrame) photo.id];

PhotoPoint framed(PhotosData data, String id, num x, num y) => data.photo(id)!.align!.transform.apply(at(x, y));

void main() {
  test('a fit finds a known move, turn and scale, from 2 and from 3 pairs', () {
    final random = math.Random(1);
    for (var i = 0; i < 200; i++) {
      final scale = 0.05 + random.nextDouble() * 19, turn = (random.nextDouble() * 2 - 1) * math.pi;
      final x = random.nextDouble() * 1000 - 500, y = random.nextDouble() * 1000 - 500;
      PhotoPoint known(PhotoPoint p) => PhotoPoint(
        scale * (math.cos(turn) * p.x - math.sin(turn) * p.y) + x,
        scale * (math.sin(turn) * p.x + math.cos(turn) * p.y) + y,
      );
      for (final count in [2, 3]) {
        final made = PhotoTransform.fit([
          for (final point in [at(10, 20), at(300, 40), at(120, 280)].take(count)) (at: point, to: known(point)),
        ])!;
        expect(made.scale, closeTo(scale, 1e-9));
        expect(math.cos(made.turn - turn), closeTo(1, 1e-12));
        expectPoint(made.apply(at(333, 77)), known(at(333, 77)).x, known(at(333, 77)).y);
        expectPoint(made.inverse.apply(made.apply(at(5, 6))), 5, 6);
        expectPoint(made.then(made.inverse).apply(at(5, 6)), 5, 6);
        expectPoint(made.then(made).apply(at(5, 6)), known(known(at(5, 6))).x, known(known(at(5, 6))).y);
      }
    }
  });

  test('a fit never mirrors, and needs two different places', () {
    // Mirrored left to right: a turn is the best there is.
    final made = PhotoTransform.fit([
      (at: at(0, 0), to: at(100, 0)),
      (at: at(100, 0), to: at(0, 0)),
      (at: at(0, 50), to: at(100, 50)),
    ])!;
    final corner = made.apply(at(0, 0)), right = made.apply(at(1, 0)) - corner, down = made.apply(at(0, 1)) - corner;
    expect(right.x * down.y - right.y * down.x, greaterThan(0));
    expect(PhotoTransform.fit([(at: at(1, 1), to: at(0, 0)), (at: at(1, 1), to: at(5, 5))]), isNull);
    expect(PhotoTransform.fit([(at: at(1, 1), to: at(0, 0))]), isNull);
  });

  test('three noisy pairs: the least squares, and the error in pixels and as a length', () {
    // The third is 3 pixels off in the frame, at twice the size.
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo(
          'b',
          more: {
            ...scaleOf(1),
            ...alignOf([
              ([0, 0], [0, 0]),
              ([100, 0], [200, 0]),
              ([0, 100], [0, 203]),
            ]),
          },
        ),
      ],
    );
    final b = data.photo('b')!, align = b.align!;
    double off(PhotoTransform transform) => align.pairs.fold(0, (sum, pair) {
      final distance = transform.apply(pair.at).distanceTo(pair.to);
      return sum + distance * distance;
    });
    final best = off(align.transform);
    // No near transform has less left.
    for (final nudge in [at(0.01, 0), at(-0.01, 0), at(0, 0.01), at(0, -0.01)]) {
      for (final (from, to) in [(at(0, 0), nudge), (at(100, 0), at(100, 0) + nudge)]) {
        final other = PhotoTransform.fit([(at: from, to: to), (at: at(50, 90), to: at(50, 90))])!;
        expect(off(align.transform.then(other)), greaterThan(best));
      }
    }
    final worst = align.pairs.map((pair) => align.transform.apply(pair.at).distanceTo(pair.to)).reduce(math.max);
    expect(worst, greaterThan(0.5));
    expect(b.alignError!.pixels, closeTo(worst / align.transform.scale, 1e-9));
    expect(b.alignError!.meters, closeTo(b.alignError!.pixels * 0.01, 1e-12));
    expect(b.alignText(PhotosUnit.cm), matches(r'^Off by up to 0\.\d pixels \(0\.\d\d cm\) to the lined-up photos$'));
  });

  test('two pairs always fit, so there is no error to tell', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: moved(5, 5)),
        photo('c'),
      ],
    );
    expect(data.photo('b')!.alignError, isNull);
    expect(data.photo('b')!.alignText(PhotosUnit.cm), '2 points: the fit can\'t be checked');
    expect(data.photo('a')!.alignText(PhotosUnit.cm), 'The others are lined up with this photo.');
    expect(data.photo('c')!.alignText(PhotosUnit.cm), isNull);
  });

  test('the first line-up makes the first in shown order the frame, whichever is lined up', () {
    final data = boxOf(
      photos: [
        photo('late', date: '2026-06-01'),
        photo('early', date: '2026-05-01'),
      ],
    );
    final one = changed(data, (edit) => edit.lineUp('late', 'early', shift(10, 5)));
    expect(one.data.photo('early')!.json['align'], {'frame': true});
    expect(one.note, isNull);
    expect(inFrame(one.data), ['early', 'late']);
    expectPoint(framed(one.data, 'late', 0, 0), 10, 5);
    final other = changed(data, (edit) => edit.lineUp('early', 'late', shift(10, 5)));
    expect(other.data.photo('early')!.align!.isFrame, isTrue);
    expectPoint(framed(other.data, 'late', 10, 5), 0, 0);
    expect(other.note, 'The photo of 2026-06-01 was moved to line them up.');
  });

  test('lining up with a lined-up photo goes through it to the frame', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: moved(100, 20)),
        photo('c'),
      ],
    );
    final after = changed(data, (edit) => edit.lineUp('c', 'b', shift(10, 5, count: 3))).data;
    expectPoint(framed(after, 'c', 0, 0), 110, 25);
    expect(after.photo('b')!.json, same(data.photo('b')!.json));
    // The other way round it is still the new one that moves.
    final swapped = changed(data, (edit) => edit.lineUp('b', 'c', shift(10, 5)));
    expectPoint(framed(swapped.data, 'c', 10, 5), 100, 20);
    expect(swapped.data.photo('b')!.json, same(data.photo('b')!.json));
    expect(swapped.note, isNotNull);
  });

  test('two photos that aren\'t lined up are refused while others are, by name', () {
    final data = boxOf(
      photos: [
        photo('a', more: {...frame, 'caption': 'North wall'}),
        photo('b', more: moved(1, 1)),
        photo('c'),
        photo('d'),
      ],
    );
    expect(
      refused(data, PhotosRefusalReason.notInFrame, (edit) => edit.lineUp('c', 'd', shift(1, 1))),
      'Line one of these up with "North wall" first.',
    );
  });

  test('a lined-up photo is lined up again; the frame photo stays and the other moves', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: moved(1, 1)),
        photo('c', more: moved(2, 2)),
      ],
    );
    final again = changed(data, (edit) => edit.lineUp('b', 'c', shift(10, 0))).data;
    expectPoint(framed(again, 'b', 0, 0), 12, 2);
    final toFrame = changed(data, (edit) => edit.lineUp('b', 'a', shift(7, 0))).data;
    expectPoint(framed(toFrame, 'b', 0, 0), 7, 0);
    final partner = changed(data, (edit) => edit.lineUp('a', 'b', shift(7, 0)));
    expect(partner.data.photo('a')!.align!.isFrame, isTrue);
    expectPoint(framed(partner.data, 'b', 7, 0), 0, 0);
    expect(partner.note, isNotNull);
  });

  test('two frames from elsewhere: neither moves', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: frame),
      ],
    );
    refused(data, PhotosRefusalReason.twoFrames, (edit) => edit.lineUp('a', 'b', shift(1, 1)));
  });

  test('deleting or resetting the frame photo leaves the rest as they are', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: moved(1, 1)),
        photo('c', more: moved(2, 2)),
      ],
    );
    for (final run in <PhotosOutcome Function(PhotosCommands)>[
      (edit) => edit.deletePhoto('a'),
      (edit) => edit.resetAlign('a'),
    ]) {
      final after = changed(data, run).data;
      expect(inFrame(after), ['b', 'c']);
      expect(after.photo('b')!.json, same(data.photo('b')!.json));
      // A photo can still join them.
      final joined = after.photo('a') == null
          ? (edit(after).addPhotos([newPhoto('n')]).outcome as PhotosChanged).data
          : after;
      final id = joined.photos.firstWhere((photo) => photo.align == null).id;
      expectPoint(framed(changed(joined, (edit) => edit.lineUp(id, 'c', shift(5, 5))).data, id, 0, 0), 7, 7);
    }
  });

  test('a photo left alone in the frame leaves it in the same step', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: moved(1, 1)),
        photo('c'),
      ],
    );
    for (final run in <PhotosOutcome Function(PhotosCommands)>[
      (edit) => edit.deletePhoto('a'),
      (edit) => edit.deletePhoto('b'),
      (edit) => edit.resetAlign('a'),
      (edit) => edit.resetAlign('b'),
    ]) {
      final after = changed(data, run).data;
      expect(inFrame(after), isEmpty);
      expect(encoded(after), isNot(contains('align')));
      changed(after, (edit) => edit.lineUp('c', after.photos.first.id, shift(1, 1)));
    }
    unchanged(data, (edit) => edit.resetAlign('c'));
    // One that was alone before isn't touched by another photo's going.
    final alone = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b'),
      ],
    );
    expect(inFrame(changed(alone, (edit) => edit.deletePhoto('b')).data), ['a']);
  });

  test('refused: one photo, too few or many pairs, too near, outside, too large a scale, too far', () {
    final data = boxOf(photos: [photo('a'), photo('b')]);
    void no(PhotosRefusalReason reason, List<PhotoPair> pairs, [String other = 'b']) =>
        refused(data, reason, (edit) => edit.lineUp('a', other, pairs));
    no(PhotosRefusalReason.samePhoto, shift(1, 1), 'a');
    no(PhotosRefusalReason.notFound, shift(1, 1), 'z');
    no(PhotosRefusalReason.invalidPairs, shift(1, 1, count: 1));
    no(PhotosRefusalReason.invalidPairs, [...shift(1, 1, count: 3), (at: at(300, 200), to: at(300, 200))]);
    no(PhotosRefusalReason.outsidePhoto, [(at: at(0, 0), to: at(-1, 0)), (at: at(50, 0), to: at(50, 0))]);
    List<PhotoPair> apart(num onA, num onB) => [(at: at(0, 0), to: at(0, 0)), (at: at(onA, 0), to: at(onB, 0))];
    no(PhotosRefusalReason.pointsTooClose, apart(9.99, 100));
    no(PhotosRefusalReason.pointsTooClose, apart(100, 9.99));
    changed(data, (edit) => edit.lineUp('a', 'b', apart(10, 10)));
    changed(data, (edit) => edit.lineUp('a', 'b', apart(10, 200)));
    no(PhotosRefusalReason.scaleOutOfRange, apart(10, 200.1));
    changed(data, (edit) => edit.lineUp('a', 'b', apart(200, 10)));
    no(PhotosRefusalReason.scaleOutOfRange, apart(200.1, 10));
    // The third of three is checked too.
    no(PhotosRefusalReason.pointsTooClose, [...apart(100, 100), (at: at(100, 5), to: at(300, 200))]);
  });

  test('a place over 1,000,000 out in the frame is refused', () {
    PhotosData box(num x) => boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: moved(x, 0)),
        photo('c'),
      ],
    );
    changed(box(999700), (edit) => edit.lineUp('c', 'b', shift(0, 0)));
    refused(box(999800), PhotosRefusalReason.outsideFrame, (edit) => edit.lineUp('c', 'b', shift(0, 0)));
  });

  test('a line-up through one whose places a file has far outside is refused, not broken', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo(
          'b',
          more: alignOf([
            ([1e12, 0], [0, 0]),
            ([1e12 + 100, 0], [100, 0]),
          ]),
        ),
        photo('c'),
      ],
    );
    expect(data.photo('b')!.align, isNotNull);
    refused(data, PhotosRefusalReason.outsideFrame, (edit) => edit.lineUp('c', 'b', shift(1, 1)));
  });

  test('a length never comes from the line-up', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo('b', more: scaleOf(1), marks: [line('l', 50)]),
      ],
    );
    final after = changed(
      data,
      (edit) => edit.lineUp('b', 'a', [(at: at(0, 0), to: at(0, 0)), (at: at(20, 0), to: at(200, 0))]),
    ).data;
    expect(after.photo('b')!.lengthOf(after.mark('l')!).meters, closeTo(0.5, 1e-12));
  });
}
