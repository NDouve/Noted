// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_box_photos/src/model/json_value.dart' show debugWork;

import 'photos_test_support.dart';

const _reasons = PhotosRefusalReason.values;

List<Object?> pins(int count, [String prefix = 'm']) => [
  for (var i = 0; i < count; i++)
    mark('$prefix$i', 'pin', [
      [1, 1],
    ]),
];

Map<String, Object?> outline(String id, int points) => mark(id, 'outline', [
  for (var i = 0; i < points; i++) [i % 400, i ~/ 400],
]);

PhotosOutcome addPin(PhotosCommands edit, String photo) => edit.addMark(photo, MarkKind.pin, [at(1, 1)]);

/// Photos whose data without them is [bytes] long.
PhotosData sized(int bytes) {
  PhotosData box(int length) => boxOf(photos: [photo('p')], more: {'x': 'a' * length});
  return box(bytes - box(0).encodedBytes!);
}

void main() {
  test('the caps of the design', () {
    expect(
      [
        PhotosLimits.photos, PhotosLimits.marksOnPhoto, PhotosLimits.marks, PhotosLimits.outlinePoints, //
        PhotosLimits.points, PhotosLimits.tracks, PhotosLimits.captionLength, PhotosLimits.labelLength,
        PhotosLimits.nameLength, PhotosLimits.encodedBytes, PhotosLimits.embeddedBytes, PhotosLimits.fileBytes,
        PhotosLimits.pixels,
      ],
      [200, 200, 2000, 1000, 30000, 100, 500, 200, 100, 1 << 20, 5 << 20, 50 << 20, 100000000],
    );
  });

  test('every refusal has a message that ends as a sentence', () {
    for (final reason in _reasons) {
      expect(photosRefusalMessage(reason), matches(RegExp(r'^[A-Z].*\.$')), reason: '$reason');
    }
  });

  test('photos: at the cap, over it, and smaller from over it', () {
    PhotosData box(int count) => boxOf(photos: [for (var i = 0; i < count; i++) photo('p$i')]);
    final at = edit(box(199)).addPhotos([newPhoto('a'), newPhoto('b')]);
    expect((at.outcome as PhotosChanged).data.photoCount, 200);
    expect(at.leftOut.single.reason, PhotosRefusalReason.tooManyPhotos);
    refused(box(200), PhotosRefusalReason.tooManyPhotos, (edit) => edit.addPhotos([newPhoto('a')]).outcome);
    final over = box(203);
    expect((over.photos.length, over.shown.photos.length, over.shown.morePhotos), (203, 200, 3));
    expect(PhotosShown.moreText(over.shown.morePhotos), '… 3 more aren\'t shown');
    changed(over, (edit) => edit.setCaption('p0', 'x'));
    expect(changed(over, (edit) => edit.deletePhoto('p0')).data.shown.morePhotos, 2);
  });

  test('marks on a photo', () {
    PhotosData box(int count) => boxOf(photos: [photo('p', marks: pins(count))]);
    changed(box(199), (edit) => addPin(edit, 'p'));
    refused(box(200), PhotosRefusalReason.tooManyMarksOnPhoto, (edit) => addPin(edit, 'p'));
    final over = box(205);
    expect((over.shown.marksOf(over.photos.single).length, over.shown.moreMarks), (200, 5));
    changed(over, (edit) => edit.deleteMarks(['m0']));
    changed(over, (edit) => edit.moveMarks(['m0'], 1, 1));
  });

  test('marks in the box', () {
    PhotosData box(int last) => boxOf(
      photos: [
        for (var i = 0; i < 10; i++) photo('p$i', marks: pins(i == 9 ? last : 200, 'm$i-')),
        photo('empty'),
      ],
    );
    changed(box(199), (edit) => addPin(edit, 'empty'));
    refused(box(200), PhotosRefusalReason.tooManyMarks, (edit) => addPin(edit, 'empty'));
    final over = boxOf(photos: [for (var i = 0; i < 11; i++) photo('p$i', marks: pins(200, 'm$i-'))]);
    expect((over.markCount, over.shown.moreMarks), (2200, 200));
    refused(over, PhotosRefusalReason.tooManyMarksOnPhoto, (edit) => addPin(edit, 'p0'));
    changed(over, (edit) => edit.deleteMarks(['m0-0', 'm3-7']));
  });

  test('points of an outline', () {
    final data = boxOf(photos: [photo('p')]);
    List<PhotoPoint> points(int count) => [for (var i = 0; i < count; i++) at(i % 400, i ~/ 400)];
    changed(data, (edit) => edit.addMark('p', MarkKind.outline, points(1000)));
    refused(
      data,
      PhotosRefusalReason.tooManyOutlinePoints,
      (edit) => edit.addMark('p', MarkKind.outline, points(1001)),
    );
    final over = boxOf(
      photos: [
        photo('p', marks: [outline('o', 1001), line('l', 5)]),
      ],
    );
    expect(over.shown.marksOf(over.photos.single).map((mark) => mark.id), ['l']);
    expect(over.shown.moreMarks, 1);
    changed(over, (edit) => edit.moveMarks(['o'], 0, 1));
    changed(over, (edit) => edit.deleteMarks(['o']));
  });

  test('points in the box', () {
    PhotosData box(int last) => boxOf(
      photos: [
        photo('p', marks: [for (var i = 0; i < 29; i++) outline('o$i', 1000), outline('o', last)]),
      ],
    );
    changed(box(999), (edit) => addPin(edit, 'p'));
    refused(box(1000), PhotosRefusalReason.tooManyPoints, (edit) => addPin(edit, 'p'));
    final over = boxOf(
      photos: [
        photo('p', marks: [for (var i = 0; i < 31; i++) outline('o$i', 1000)]),
      ],
    );
    expect(over.shown.moreMarks, 1);
    changed(over, (edit) => edit.deleteMarks(['o0']));
  });

  test('followed marks', () {
    PhotosData box(int count) => boxOf(
      photos: [
        photo('p', marks: [line('l', 5)]),
      ],
      tracks: [for (var i = 0; i < count; i++) track('t$i')],
    );
    changed(box(99), (edit) => edit.addTrack('x'));
    refused(box(100), PhotosRefusalReason.tooManyTracks, (edit) => edit.addTrack('x'));
    refused(box(100), PhotosRefusalReason.tooManyTracks, (edit) => edit.followNew('l', 'x'));
    final over = box(102);
    expect((over.shown.tracks.length, over.shown.moreTracks, trackTable(over).length), (100, 2, 100));
    changed(over, (edit) => edit.deleteTrack('t0'));
  });

  test('texts: at the cap, over it, and shorter from over it', () {
    final data = boxOf(
      photos: [
        photo('p', marks: [line('l', 5)]),
      ],
      tracks: [track('t')],
    );
    final long = boxOf(
      photos: [
        photo(
          'p',
          more: {'caption': 'a' * 600},
          marks: [
            mark(
              'l',
              'line',
              [
                [1, 1],
                [2, 2],
              ],
              {'label': 'a' * 600},
            ),
          ],
        ),
      ],
      tracks: [track('t', 'a' * 600)],
    );
    for (final (most, reason, set) in <(int, PhotosRefusalReason, PhotosOutcome Function(PhotosCommands, String))>[
      (500, PhotosRefusalReason.invalidCaption, (edit, text) => edit.setCaption('p', text)),
      (200, PhotosRefusalReason.invalidLabel, (edit, text) => edit.setLabel('l', text)),
      (100, PhotosRefusalReason.invalidName, (edit, text) => edit.renameTrack('t', text)),
    ]) {
      changed(data, (edit) => set(edit, 'b' * most));
      refused(data, reason, (edit) => set(edit, 'b' * (most + 1)));
      refused(data, reason, (edit) => set(edit, 'two\nlines'));
      changed(long, (edit) => set(edit, 'b' * 599));
      refused(long, reason, (edit) => set(edit, 'b' * 601));
    }
  });

  test('1 MB of data, embedded photos left out', () {
    const most = PhotosLimits.encodedBytes;
    // `,"caption":"x"` is 14 bytes.
    changed(sized(most - 14), (edit) => edit.setCaption('p', 'x'));
    refused(sized(most - 13), PhotosRefusalReason.tooLarge, (edit) => edit.setCaption('p', 'x'));
    final over = sized(most + 1000);
    refused(over, PhotosRefusalReason.tooLarge, (edit) => edit.setCaption('p', 'x'));
    changed(over, (edit) => edit.deletePhoto('p'));
    // What is embedded doesn't count.
    final embedded = boxOf(
      photos: [
        photo('p', file: {'data': 'A' * (2 << 20)}),
      ],
    );
    expect(embedded.encodedBytes, lessThan(1000));
    changed(embedded, (edit) => edit.setCaption('p', 'x'));
  });

  test('a photo that just fits in 1 MB is added, one byte more is not', () {
    final item = edit(boxOf(photos: [photo('p')])).addPhotos([newPhoto('a')]);
    final size = (item.outcome as PhotosChanged).data.encodedBytes! - boxOf(photos: [photo('p')]).encodedBytes!;
    const most = PhotosLimits.encodedBytes;
    final fits = changed(sized(most - size), (edit) => edit.addPhotos([newPhoto('a')]).outcome);
    expect(fits.data.encodedBytes, most);
    refused(sized(most - size + 1), PhotosRefusalReason.tooLarge, (edit) => edit.addPhotos([newPhoto('a')]).outcome);
    // In a batch the ones that fit go in.
    final some = edit(sized(most - size)).addPhotos([newPhoto('a'), newPhoto('b')]);
    expect((some.outcome as PhotosChanged).created, ['new1']);
    expect(some.leftOut.single.reason, PhotosRefusalReason.tooLarge);
    // The first photo brings its list.
    PhotosData empty(int bytes) => boxOf(
      more: {
        'x': 'a' * (bytes - boxOf(more: {'x': ''}).encodedBytes!),
      },
    );
    final first = size - 1 + ',"photos":[]'.length;
    changed(empty(most - first), (edit) => edit.addPhotos([newPhoto('a')]).outcome);
    refused(empty(most - first + 1), PhotosRefusalReason.tooLarge, (edit) => edit.addPhotos([newPhoto('a')]).outcome);
  });

  test('5 MB of embedded photos together: the rest are named, and fit from the folder', () {
    NewPhoto embedded(String name, int bytes) {
      final data = '${'A' * (bytes ~/ 3 * 4)}${['', 'AA==', 'AAA='][bytes % 3]}';
      return newPhoto(name, file: {'file': null, 'data': data});
    }

    const most = PhotosLimits.embeddedBytes;
    final data = (edit(boxOf()).addPhotos([embedded('a', most - 100)]).outcome as PhotosChanged).data;
    expect(data.embeddedBytes, most - 100);
    PhotosAdded add(List<NewPhoto> batch) => PhotosCommands(data).addPhotos(batch);
    expect(add([embedded('b', 100)]).leftOut, isEmpty);
    final result = add([embedded('b', 60), embedded('c', 41), newPhoto('d'), embedded('e', 40)]);
    expect(result.leftOut.map((left) => (left.photo.name, left.reason)), [('c.jpg', PhotosRefusalReason.embedTotal)]);
    expect(result.added.map((photo) => photo.name), ['b.jpg', 'd.jpg', 'e.jpg']);
    expect(add([embedded('b', 60), newPhoto('c'), newPhoto('d'), embedded('e', 40)]).leftOut, isEmpty);
  });

  test('one file: 50 MB and 100 megapixels', () {
    PhotosRefusalReason? of(NewPhoto photo) =>
        edit(boxOf()).addPhotos([photo]).leftOut.map((left) => left.reason).firstOrNull;
    expect(of(newPhoto('a', file: {'size': PhotosLimits.fileBytes})), isNull);
    expect(of(newPhoto('a', file: {'size': PhotosLimits.fileBytes + 1})), PhotosRefusalReason.fileTooLarge);
    expect(of(newPhoto('a', width: 10000, height: 10000)), isNull);
    expect(of(newPhoto('a', width: 10000, height: 10001)), PhotosRefusalReason.tooManyPixels);
    expect(of(newPhoto('a', width: 1 << 40, height: 1 << 40)), PhotosRefusalReason.tooManyPixels);
  });

  test('reading and showing stored data far over the caps is linear', () {
    int workOf(int photos) {
      final json = boxOf(
        photos: [
          for (var i = 0; i < photos; i++)
            photo(
              'p$i',
              date: '2026-01-01',
              marks: [for (var j = 0; j < 20; j++) line('m$i-$j', 5, track: 't')],
            ),
          null,
        ],
        tracks: [for (var i = 0; i < photos; i++) track('t$i')],
      ).json;
      debugWork = 0;
      final data = PhotosData.read(json);
      trackTable(data);
      photosSnapshot(data);
      expect(data.encodedBytes, isNotNull);
      return debugWork;
    }

    final one = workOf(500), four = workOf(2000);
    expect(one, greaterThan(500 * 20));
    expect(four, lessThan(one * 4.3));
  });

  test('an edit of a full box reads and measures only what it changed', () {
    final data = boxOf(
      photos: [
        for (var i = 0; i < 30; i++) photo('p$i', marks: [outline('o$i', 1000)]),
      ],
    );
    expect(data.pointCount, 30000);
    expect(data.encodedBytes, isNotNull);
    debugWork = 0;
    final after = (edit(data).moveMarks(['o7'], 1, 1) as PhotosChanged).data;
    expect(after.encodedBytes, isNotNull);
    // Its 1,000 points, their bytes, and a pass over the items.
    expect(debugWork, lessThan(12000));
    debugWork = 0;
    edit(data).setCaption('p3', 'x');
    expect(debugWork, lessThan(500));
  });
}
