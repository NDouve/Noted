// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';

import 'photos_test_support.dart';

final class RandomEdits {
  RandomEdits(int seed) : random = Random(seed);

  final Random random;
  int _ids = 0;

  /// The last move of whole marks.
  (double, double) by = (0, 0);

  T pick<T>(List<T> from) => from[random.nextInt(from.length)];

  /// Mostly inside a photo of 400 by 300.
  PhotoPoint point() => at(random.nextDouble() * 410, random.nextInt(4) * 90);

  String text() => pick(['', 'Gap', 'a\nb', '\u20ac' * 90, 'x' * 150, 'y' * 501]);

  PhotosData start() => random.nextBool()
      ? codec.create()
      : boxOf(
          unit: pick(['cm', 'in', 'furlong']),
          photos: [
            photo(
              'a',
              date: '2026-05-01',
              more: {...frame, 'later': 1},
              marks: [
                line('am', 9, track: 't'),
                5,
              ],
            ),
            photo(
              'b',
              more: moved(3, 4),
              marks: [
                line('am', 9),
                line('bm', 9, track: 'gone'),
              ],
            ),
            photo('a'),
            photo(
              'out',
              marks: [
                mark('far', 'pin', [
                  [1e307, 1.23456],
                ]),
                mark('near', 'line', [
                  [500, 10],
                  [-20.12345, 290],
                ]),
                mark('deep', 'outline', [
                  [5, -1e307],
                  [6, 1e15],
                  [7, 7],
                ]),
                mark('right', 'pin', [
                  [500, 10],
                ]),
              ],
            ),
            {'id': 'half'},
            photo('c', date: 'soon', more: {'align': 1, 'scale': 2}),
          ],
          tracks: [track('t'), track('t', 'Twin'), null],
        );

  /// A random edit and its name.
  (String, PhotosOutcome) next(PhotosData data) {
    final edit = PhotosCommands(data, newId: () => 'id${_ids++}');
    final photos = [for (final photo in data.photos) photo.id, 'gone', 'half'];
    final marks = [
      for (final photo in data.photos)
        for (final mark in photo.marks) mark.id,
      'gone',
    ];
    final tracks = [for (final track in data.tracks) track.id, 'gone'];
    List<String> some() => [for (var i = 0; i <= random.nextInt(3); i++) pick(marks)];
    return switch (random.nextInt(22)) {
      <= 1 => (
        'add photos',
        edit.addPhotos([
          for (var i = 0; i <= random.nextInt(3); i++)
            newPhoto(
              'n${random.nextInt(12)}',
              date: random.nextBool() ? PhotoDate.of(2026, 1 + random.nextInt(12), 1) : null,
              file: random.nextInt(4) == 0 ? {'file': null, 'data': 'A' * 4 * random.nextInt(50)} : const {},
            ),
        ]).outcome,
      ),
      2 => ('date', edit.setDate(pick(photos), PhotoDate.of(2026, 1 + random.nextInt(14), 3))),
      3 => ('caption', edit.setCaption(pick(photos), text())),
      4 => ('scale', edit.setScale(pick(photos), point(), point(), random.nextDouble() * 3 - 0.3)),
      5 => ('clear scale', edit.clearScale(pick(photos))),
      6 || 7 => (
        'line up',
        edit.lineUp(pick(photos), pick(photos), [
          for (var i = 0; i < 2 + random.nextInt(2); i++) (at: point(), to: point()),
        ]),
      ),
      8 => ('reset', edit.resetAlign(pick(photos))),
      9 when random.nextInt(3) == 0 => ('delete photo', edit.deletePhoto(pick(photos))),
      <= 12 => () {
        final kind = pick(MarkKind.values);
        return (
          'add mark',
          edit.addMark(
            pick(photos),
            kind,
            [for (var i = 0; i < kind.points + (kind == MarkKind.outline ? random.nextInt(5) : 0); i++) point()],
            color: pick(MarkColor.values),
            label: text(),
            closed: random.nextBool(),
          ),
        );
      }(),
      13 => () {
        by = (pick([0, random.nextInt(200) - 100.0]), pick([0, random.nextDouble() * 9]));
        return ('move', edit.moveMarks(some(), by.$1, by.$2));
      }(),
      14 => ('move point', edit.movePoint(pick(marks), random.nextInt(3), point())),
      15 => ('label', edit.setLabel(pick(marks), text())),
      16 => ('color', edit.setColor(some(), pick(MarkColor.values))),
      17 => ('number', edit.setNumber(pick(marks), random.nextInt(10100))),
      18 => (
        'follow',
        random.nextBool() ? edit.followNew(pick(marks), text()) : edit.follow(pick(marks), pick(tracks)),
      ),
      19 => ('unfollow', random.nextBool() ? edit.unfollow(pick(marks)) : edit.deleteMarks(some())),
      20 => ('track', random.nextBool() ? edit.renameTrack(pick(tracks), text()) : edit.deleteTrack(pick(tracks))),
      _ when data.unusable.isNotEmpty && random.nextBool() => ('repair', edit.deleteUnusable(pick(data.unusable))),
      _ => ('unit', edit.setUnit(pick(PhotosUnit.values))),
    };
  }
}

void main() {
  test('random edits: refused without a change, or undone and redone to the byte', () {
    final accepted = <String, int>{}, refusals = <PhotosRefusalReason>{};
    for (var seed = 0; seed < 150; seed++) {
      final edits = RandomEdits(seed);
      var data = edits.start();
      final history = <(String, PhotosChanged)>[];
      for (var step = 0; step < 50; step++) {
        final bytes = encoded(data), unusable = data.unusable.length;
        final (name, outcome) = edits.next(data);
        final reason = 'seed $seed, step $step: $name';
        expect(encoded(data), bytes, reason: reason);
        if (outcome is PhotosRefused) refusals.add(outcome.reason);
        if (outcome is! PhotosChanged) continue;
        accepted.update(name, (count) => count + 1, ifAbsent: () => 1);
        try {
          checkChange(data, outcome);
        } on TestFailure catch (failure) {
          fail('$reason: ${failure.message}');
        }
        final after = outcome.data;
        // No edit makes an item unusable, or brings one to life.
        if (name != 'delete photo' && name != 'repair') expect(after.unusable, hasLength(unusable), reason: reason);
        // Nothing an edit wrote is outside its photo, or farther outside than
        // it was; and a move leaves an axis it isn't along.
        for (final photo in after.photos) {
          for (final mark in photo.marks) {
            final old = data.mark(mark.id)?.points;
            for (final (index, point) in mark.points.indexed) {
              final was = old?[index] ?? at(0, 0);
              expect(point.x, inInclusiveRange(min(0, was.x), max(photo.width, was.x)), reason: reason);
              expect(point.y, inInclusiveRange(min(0, was.y), max(photo.height, was.y)), reason: reason);
              if (name == 'move' && edits.by.$1 == 0) expect(point.x, was.x, reason: reason);
              if (name == 'move' && edits.by.$2 == 0) expect(point.y, was.y, reason: reason);
            }
          }
        }
        // A frame is never one photo alone, but where it was so.
        if (data.inFrame.length != 1) expect(after.inFrame, hasLength(isNot(1)), reason: reason);
        history.add((bytes, outcome));
        data = edits.random.nextInt(3) == 0 ? reread(after) : after;
      }
      final last = encoded(data), redo = <PhotosSwap>[];
      for (final (bytes, change) in history.reversed) {
        final (undone, again) = change.undo!.applyTo(data);
        expect(encoded(undone), bytes, reason: 'seed $seed, undone from the last edit on');
        redo.add(again);
        data = undone;
      }
      for (final step in redo.reversed) {
        data = step.applyTo(data).$1;
      }
      expect(encoded(data), last, reason: 'seed $seed, redone');
    }
    // The run did reach what it is for.
    expect(accepted.values.fold(0, (sum, count) => sum + count), greaterThan(2000), reason: '$accepted');
    expect(accepted, hasLength(19), reason: '$accepted');
    expect(refusals, hasLength(greaterThanOrEqualTo(16)), reason: '$refusals');
  });
}
