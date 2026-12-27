// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';

import 'photos_test_support.dart';

PhotosData get box => boxOf(
  photos: [
    photo(
      'p',
      date: '2026-05-01',
      marks: [
        mark(
          'pin',
          'pin',
          [
            [10, 10],
          ],
          {'number': 7},
        ),
        line('l', 50, track: 't'),
        mark('o', 'outline', [
          [100, 100],
          [150, 100],
          [150, 150],
        ]),
        mark('x', 'text', [
          [200, 200],
        ]),
      ],
    ),
    photo('q', marks: [line('l2', 20)]),
  ],
  tracks: [track('t')],
);

void main() {
  group('adding photos', () {
    test('a batch is one step, with each photo\'s own date', () {
      final result = edit(box)
          .addPhotos([newPhoto('a', date: PhotoDate.of(2026, 5, 2, hour: 3)), newPhoto('b', width: 1, height: 2)]);
      final change = result.outcome as PhotosChanged;
      checkChange(box, change);
      expect((change.created.join(','), result.leftOut.length), ('new1,new2', 0));
      expect(change.data.photo('new1')!.json, {
        'id': 'new1',
        'file': {'name': 'a.jpg', 'size': 10, 'hash': 'hash-a', 'file': 'hash-a.jpg'},
        'width': 400,
        'height': 300,
        'date': '2026-05-02T03:00:00',
        'dateFrom': 'photo',
      });
      expect(change.data.photo('new2')!.date, isNull);
      expect(change.data.photos.map((photo) => photo.id), ['p', 'q', 'new1', 'new2']);
    });

    test('a photo that is here, twice in the batch, or can\'t be read is left out and named', () {
      final result = edit(box).addPhotos([
        newPhoto('p'),
        newPhoto('a'),
        newPhoto('a'),
        newPhoto('b', width: 0),
        newPhoto('c', file: {'hash': null}),
        newPhoto('d', file: {'size': double.infinity}),
      ]);
      expect(result.added.map((photo) => photo.name), ['a.jpg']);
      expect(result.leftOut.map((left) => (left.photo.name, left.reason)), const [
        ('p.jpg', PhotosRefusalReason.duplicate),
        ('a.jpg', PhotosRefusalReason.duplicate),
        ('b.jpg', PhotosRefusalReason.invalidPhoto),
        ('c.jpg', PhotosRefusalReason.invalidPhoto),
        ('d.jpg', PhotosRefusalReason.invalidPhoto),
      ]);
      expect(result.leftOut.first.message, 'The photo is here already.');
      refused(box, PhotosRefusalReason.duplicate, (edit) => edit.addPhotos([newPhoto('p')]).outcome);
      expect(edit(box).addPhotos(const []).outcome, isA<PhotosUnchanged>());
    });

    test('a photo that can\'t be shown counts as here too', () {
      final data = boxOf(
        photos: [
          {...photo('a'), 'width': 0},
        ],
      );
      refused(data, PhotosRefusalReason.duplicate, (edit) => edit.addPhotos([newPhoto('a')]).outcome);
    });

    test('it goes onto the data of that moment, so edits made meanwhile stay', () {
      final batch = [newPhoto('a'), newPhoto('b')];
      var now = changed(box, (edit) => edit.setCaption('q', 'Typed meanwhile')).data;
      now = (PhotosCommands(now, newId: () => 'synced').addPhotos([newPhoto('b')]).outcome as PhotosChanged).data;
      now = changed(now, (edit) => edit.addMark('synced', MarkKind.pin, [at(1, 1)])).data;
      final result = PhotosCommands(now, newId: counter()).addPhotos(batch), after = result.outcome as PhotosChanged;
      expect(result.leftOut.single.photo, same(batch.last));
      expect(after.data.photo('q')!.caption, 'Typed meanwhile');
      expect(after.data.photo('synced')!.marks, hasLength(1));
      expect(after.data.photos.map((photo) => photo.id), ['p', 'q', 'synced', 'new2']);
      expect(after.undo!.applyTo(after.data).$1, now);
    });
  });

  test('a date by hand is no longer the photo\'s own; the same one stays it', () {
    final own = boxOf(
      photos: [
        photo('p', date: '2026-05-01T10:00:00', more: {'dateFrom': 'photo'}),
      ],
    );
    unchanged(own, (edit) => edit.setDate('p', PhotoDate.of(2026, 5, 1, hour: 10)));
    final typed = changed(own, (edit) => edit.setDate('p', PhotoDate.of(2026, 5, 1))).data;
    expect((typed.photos.single.date!.json, typed.photos.single.isDateFromPhoto), ('2026-05-01', false));
    expect(typed.photos.single.json.containsKey('dateFrom'), isFalse);
    final none = changed(own, (edit) => edit.setDate('p', null)).data;
    expect(none.photos.single.json.keys, ['id', 'file', 'width', 'height']);
    unchanged(none, (edit) => edit.setDate('p', null));
  });

  test('a caption', () {
    final data = changed(box, (edit) => edit.setCaption('p', '  North wall ')).data;
    expect(data.photo('p')!.caption, 'North wall');
    unchanged(data, (edit) => edit.setCaption('p', 'North wall'));
    expect(changed(data, (edit) => edit.setCaption('p', ' ')).data.photo('p')!.json.containsKey('caption'), isFalse);
  });

  test('a photo goes with its marks, says how many, and keeps the name they followed', () {
    final change = changed(box, (edit) => edit.deletePhoto('p'));
    expect(change.note, 'The photo\'s 4 marks were deleted with it.');
    expect((change.data.photos.single.id, change.data.markCount, change.data.tracks.length), ('q', 1, 1));
    expect(changed(box, (edit) => edit.deletePhoto('q')).note, 'The photo\'s 1 mark was deleted with it.');
    final last = boxOf(photos: [photo('a')]);
    final none = changed(last, (edit) => edit.deletePhoto('a'));
    expect((none.note, encoded(none.data)), (null, '{"v":1,"unit":"cm"}'));
  });

  group('adding a mark:', () {
    Map<String, Object?> made(PhotosOutcome Function(PhotosCommands edit) run) {
      final change = changed(box, run);
      expect(change.created, ['new1']);
      return change.data.mark('new1')!.json;
    }

    test('each kind, as it is written', () {
      expect(made((edit) => edit.addMark('p', MarkKind.pin, [at(1.234, 5.678)])), {
        'id': 'new1',
        'kind': 'pin',
        'points': [
          [1.23, 5.68],
        ],
        'number': 8, //
      });
      expect(made((edit) => edit.addMark('q', MarkKind.pin, [at(1, 1)], number: 9999))['number'], 9999);
      expect(made((edit) => edit.addMark('q', MarkKind.pin, [at(1, 1)]))['number'], 1);
      expect(made((edit) => edit.addMark('p', MarkKind.arrow, [at(0, 0), at(400, 300)], label: ' Here ')), {
        'id': 'new1',
        'kind': 'arrow',
        'points': [
          [0, 0],
          [400, 300],
        ],
        'label': 'Here', //
      });
      expect(
        made((edit) => edit.addMark('p', MarkKind.outline, [at(0, 0), at(9, 0), at(9, 9)], closed: true)),
        {
          'id': 'new1',
          'kind': 'outline',
          'points': [
            [0, 0],
            [9, 0],
            [9, 9],
          ],
          'closed': true,
        }, //
      );
      expect(
        made((edit) => edit.addMark('p', MarkKind.text, [at(0, 0)], label: 'T', color: MarkColor.white)),
        {
          'id': 'new1',
          'kind': 'text',
          'points': [
            [0, 0],
          ],
          'color': 'white',
          'label': 'T',
        }, //
      );
    });

    test('its refusals', () {
      void no(PhotosRefusalReason reason, PhotosOutcome Function(PhotosCommands edit) run) => refused(box, reason, run);
      no(PhotosRefusalReason.notFound, (edit) => edit.addMark('z', MarkKind.pin, [at(1, 1)]));
      no(PhotosRefusalReason.invalidPoints, (edit) => edit.addMark('p', MarkKind.line, [at(1, 1)]));
      no(PhotosRefusalReason.invalidPoints, (edit) => edit.addMark('p', MarkKind.pin, [at(1, 1), at(2, 2)]));
      no(PhotosRefusalReason.noLength, (edit) => edit.addMark('p', MarkKind.line, [at(1, 1), at(1.001, 1)]));
      no(PhotosRefusalReason.emptyText, (edit) => edit.addMark('p', MarkKind.text, [at(1, 1)], label: ' '));
      no(PhotosRefusalReason.invalidNumber, (edit) => edit.addMark('p', MarkKind.pin, [at(1, 1)], number: 0));
      no(PhotosRefusalReason.invalidNumber, (edit) => edit.addMark('p', MarkKind.pin, [at(1, 1)], number: 10000));
      no(PhotosRefusalReason.notAPin, (edit) => edit.addMark('p', MarkKind.text, [at(1, 1)], label: 'x', number: 1));
      for (final outside in [at(-0.01, 0), at(400.01, 0), at(0, 300.01), at(double.nan, 0), at(0, double.infinity)]) {
        no(PhotosRefusalReason.outsidePhoto, (edit) => edit.addMark('p', MarkKind.pin, [outside]));
      }
      expect(box.photo('p')!.nearest(at(-5, 500)), at(0, 300));
    });
  });

  test('marks move together, no farther than the edge', () {
    List<PhotoPoint> points(PhotosData data, String id) => data.mark(id)!.points;
    var data = changed(box, (edit) => edit.moveMarks(['pin', 'l'], 5, -3)).data;
    expect((points(data, 'pin').single, points(data, 'l').first), (at(15, 7), at(15, 7)));
    data = changed(box, (edit) => edit.moveMarks(['pin', 'x'], -1000, 1000)).data;
    expect((points(data, 'pin').single, points(data, 'x').single), (at(0, 110), at(190, 300)));
    unchanged(data, (edit) => edit.moveMarks(['pin'], -5, 0));
    unchanged(box, (edit) => edit.moveMarks(['pin'], 0, 0.001));
    unchanged(box, (edit) => edit.moveMarks(const [], 5, 5));
    refused(box, PhotosRefusalReason.outsidePhoto, (edit) => edit.moveMarks(['pin'], double.nan, 0));
    refused(box, PhotosRefusalReason.notFound, (edit) => edit.moveMarks(['pin', 'z'], 1, 1));
  });

  group('points a file has outside the photo', () {
    PhotosData holding(List<num> point) => boxOf(
      photos: [
        photo(
          'p',
          marks: [
            mark('m', 'pin', [point]),
            mark('o', 'outline', [
              [5, 5],
              point,
            ]),
          ],
        ),
      ],
    );
    List<Object?> stored(PhotosData data, [String id = 'm']) => data.mark(id)!.json['points']! as List<Object?>;
    List<Object?> move(PhotosData data, double dx, double dy) =>
        stored(changed(data, (edit) => edit.moveMarks(['m'], dx, dy)).data);

    test('a move leaves the other axis as it is, whatever is on it', () {
      for (final other in <num>[1e307, -1e307, 1e15, 500, -20, 12.345678]) {
        expect(move(holding([other, 10]), 0, 1), [
          [other, 11],
        ]);
        expect(move(holding([10, other]), 1, 0), [
          [11, other],
        ]);
      }
    });

    test('a move goes inwards, never further out', () {
      expect(move(holding([500, 10]), -30, 0), [
        [470, 10],
      ]);
      expect(move(holding([-20, 10]), 1, 0), [
        [-19, 10],
      ]);
      expect(move(holding([500, 10]), -900, 0), [
        [0, 10],
      ]);
      expect(move(holding([-20, 10]), 900, 0), [
        [400, 10],
      ]);
      expect(move(holding([500, 10]), 5, 1), [
        [500, 11],
      ]);
      for (final (x, dx) in [(500, 5.0), (-20, -5.0), (1e307, 5.0), (1e307, -5.0), (-1e307, 5.0)]) {
        unchanged(holding([x, 10]), (edit) => edit.moveMarks(['m'], dx, 0));
      }
      // On both sides: neither way.
      final wide = boxOf(
        photos: [
          photo(
            'p',
            marks: [
              mark('w', 'line', [
                [-20, 5],
                [500, 5],
              ]),
            ],
          ),
        ],
      );
      unchanged(wide, (edit) => edit.moveMarks(['w'], 5, 0));
      unchanged(wide, (edit) => edit.moveMarks(['w'], -5, 0));
      expect(stored(changed(wide, (edit) => edit.moveMarks(['w'], 5, 1)).data, 'w'), [
        [-20, 6],
        [500, 6],
      ]);
    });

    test('one point moves the same way, and leaves the others', () {
      for (final x in <num>[1e307, 500, 400.006]) {
        final data = holding([x, 10]);
        PhotosChanged to(double toX, double y) => changed(data, (edit) => edit.movePoint('m', 0, PhotoPoint(toX, y)));
        expect(stored(to(x.toDouble(), 11).data), [
          [x, 11],
        ]);
        expect(stored(to(7.891, 10).data), [
          [7.89, 10],
        ]);
        refused(data, PhotosRefusalReason.outsidePhoto, (edit) => edit.movePoint('m', 0, PhotoPoint(x * 1.001, 10)));
        refused(data, PhotosRefusalReason.outsidePhoto, (edit) => edit.movePoint('m', 0, at(-1, 10)));
        expect(stored(changed(data, (edit) => edit.movePoint('o', 0, at(6, 6))).data, 'o'), [
          [6, 6],
          [x, 10],
        ]);
      }
      expect(stored(changed(holding([500, 10]), (edit) => edit.movePoint('m', 0, at(450, 10))).data), [
        [450, 10],
      ]);
      // Rounding doesn't push it out either.
      unchanged(holding([400.006, 10]), (edit) => edit.movePoint('m', 0, at(400.0055, 10)));
    });

    test('a scale keeps a point that isn\'t moved', () {
      final data = boxOf(
        photos: [
          photo(
            'p',
            more: {
              'scale': {
                'a': [-20.12345, 1],
                'b': [500, 1],
                'meters': 1,
              },
            },
          ),
        ],
      );
      final longer = changed(data, (edit) => edit.setScale('p', at(-20.12345, 1), at(500, 1), 2)).data;
      expect(longer.photos.single.json['scale'], {
        'a': [-20.12345, 1],
        'b': [500, 1],
        'meters': 2,
      });
      changed(data, (edit) => edit.setScale('p', at(-20.12345, 1), at(450, 2), 1));
      refused(data, PhotosRefusalReason.outsidePhoto, (edit) => edit.setScale('p', at(-21, 1), at(500, 1), 1));
      refused(data, PhotosRefusalReason.outsidePhoto, (edit) => edit.setScale('p', at(500, 1), at(-20, 1), 1));
    });
  });

  test('one point moves', () {
    final data = changed(box, (edit) => edit.movePoint('o', 1, at(160.006, 90))).data;
    expect(data.mark('o')!.points, [at(100, 100), at(160.01, 90), at(150, 150)]);
    unchanged(box, (edit) => edit.movePoint('o', 1, at(150, 100)));
    refused(box, PhotosRefusalReason.outsidePhoto, (edit) => edit.movePoint('o', 1, at(-1, 0)));
    refused(box, PhotosRefusalReason.noLength, (edit) => edit.movePoint('l', 1, at(10, 10)));
    refused(box, PhotosRefusalReason.notFound, (edit) => edit.movePoint('o', 3, at(0, 0)));
  });

  test('label, color and number', () {
    final label = changed(box, (edit) => edit.setLabel('l', 'Gap')).data;
    expect(label.mark('l')!.label, 'Gap');
    expect(changed(label, (edit) => edit.setLabel('l', '')).data.mark('l')!.json.containsKey('label'), isFalse);
    refused(box, PhotosRefusalReason.emptyText, (edit) => edit.setLabel('x', ''));

    final color = changed(box, (edit) => edit.setColor(['l', 'x'], MarkColor.green)).data;
    expect(
      (color.mark('l')!.color, color.mark('x')!.color, color.mark('o')!.color), //
      (MarkColor.green, MarkColor.green, MarkColor.red),
    );
    expect(changed(color, (edit) => edit.setColor(['l'], MarkColor.red)).data.mark('l')!.json, box.mark('l')!.json);
    unchanged(box, (edit) => edit.setColor(['l'], MarkColor.red));

    expect(changed(box, (edit) => edit.setNumber('pin', 3)).data.mark('pin')!.number, 3);
    refused(box, PhotosRefusalReason.invalidNumber, (edit) => edit.setNumber('pin', 0));
    refused(box, PhotosRefusalReason.invalidNumber, (edit) => edit.setNumber('pin', 10000));
    refused(box, PhotosRefusalReason.notAPin, (edit) => edit.setNumber('l', 3));
  });

  test('marks on several photos are deleted in one step', () {
    final data = changed(box, (edit) => edit.deleteMarks(['pin', 'x', 'l2', 'pin'])).data;
    expect(data.photo('p')!.marks.map((mark) => mark.id), ['l', 'o']);
    expect(data.photo('q')!.json.containsKey('marks'), isFalse);
    refused(box, PhotosRefusalReason.notFound, (edit) => edit.deleteMarks(['pin', 'z']));
  });

  test('following', () {
    final data = changed(box, (edit) => edit.follow('l2', 't')).data;
    expect(data.trackOf(data.mark('l2')!)!.id, 't');
    unchanged(data, (edit) => edit.follow('l2', 't'));
    refused(box, PhotosRefusalReason.alreadyFollowed, (edit) => edit.follow('o', 't'));
    refused(box, PhotosRefusalReason.notMeasured, (edit) => edit.follow('pin', 't'));
    refused(box, PhotosRefusalReason.notMeasured, (edit) => edit.followNew('x', 'New'));
    refused(box, PhotosRefusalReason.notFound, (edit) => edit.follow('l2', 'z'));

    final made = changed(box, (edit) => edit.followNew('o', ' Stain '));
    expect((made.created.single, made.data.trackOf(made.data.mark('o')!)!.name), ('new1', 'Stain'));
    refused(box, PhotosRefusalReason.invalidName, (edit) => edit.followNew('o', ' '));

    final off = changed(box, (edit) => edit.unfollow('l')).data;
    expect((off.mark('l')!.trackId, off.tracks.length), (null, 1));
    unchanged(off, (edit) => edit.unfollow('l'));
  });

  test('names: added, renamed, deleted with a note', () {
    final data = changed(box, (edit) => edit.addTrack('Stain')).data;
    expect(data.tracks.map((track) => track.name), ['Crack', 'Stain']);
    final renamed = changed(data, (edit) => edit.renameTrack('t', 'Gap')).data;
    expect(renamed.tracks.map((track) => track.name), ['Gap', 'Stain']);
    refused(data, PhotosRefusalReason.invalidName, (edit) => edit.renameTrack('t', ''));
    refused(data, PhotosRefusalReason.invalidName, (edit) => edit.addTrack(''));
    final gone = changed(data, (edit) => edit.deleteTrack('t'));
    expect((gone.note, gone.data.mark('l')!.json.containsKey('track')), ('1 mark isn\'t followed any more.', false));
    expect(gone.data.photo('p')!.marks, hasLength(4));
    refused(box, PhotosRefusalReason.notFound, (edit) => edit.deleteTrack('z'));
  });

  test('the unit', () {
    expect(changed(box, (edit) => edit.setUnit(PhotosUnit.ft)).data.json['unit'], 'ft');
    unchanged(box, (edit) => edit.setUnit(PhotosUnit.cm));
  });

  test('a new id is none that is there, one that can\'t be used too', () {
    final data = boxOf(
      photos: [
        photo('p'),
        {'id': 'new1'},
      ],
      tracks: [track('new2')],
    );
    expect(changed(data, (edit) => edit.addMark('p', MarkKind.pin, [at(1, 1)])).created, ['new3']);
  });

  test('undo over other data changes nothing', () {
    final change = changed(box, (edit) => edit.setCaption('p', 'x'));
    final other = changed(box, (edit) => edit.setCaption('p', 'y')).data;
    final (kept, redo) = change.undo!.applyTo(other);
    expect(kept, same(other));
    expect(redo.applyTo(other).$1, other);
    expect(change.undo!.apply(change.data).$1, box);
  });

  group('a number that can\'t be saved', () {
    PhotosData broken(Map<String, Object?> json) =>
        codec.decode(jsonDecode(jsonEncode(json).replaceAll('"BAD"', '1e999')), 1);

    test('blocks saving and every edit but its removal', () {
      final data = broken({
        'v': 1,
        'photos': [
          photo('p', more: {'later': 'BAD'}),
        ],
      });
      expect((data.isWritable, data.encodedBytes), (false, null));
      expect(() => codec.encode(data), throwsA(isA<JsonUnsupportedObjectError>()));
      for (final run in <PhotosOutcome Function(PhotosCommands)>[
        (edit) => edit.setCaption('p', 'x'),
        (edit) => edit.deletePhoto('p'),
        (edit) => edit.addPhotos([newPhoto('a')]).outcome,
        (edit) => edit.setUnit(PhotosUnit.m),
      ]) {
        expect((run(edit(data)) as PhotosRefused).reason, PhotosRefusalReason.unwritable);
      }
      expect(edit(data).addPhotos([newPhoto('a')]).leftOut.single.reason, PhotosRefusalReason.unwritable);
      unchanged(box, (edit) => edit.removeUnwritable());
    });

    test('the removal takes the least there is, in a step that can\'t be undone', () {
      final data = broken({
        'v': 1,
        'later': ['BAD'],
        'photos': [
          photo(
            'a',
            more: {...frame, 'caption': 'Stays'},
            marks: [
              mark(
                'm1',
                'line',
                [
                  [0, 0],
                  [1, 1],
                ],
                {'x': 'BAD'},
              ),
              line('m2', 5),
            ],
          ),
          photo(
            'b',
            more: {
              'align': {...moved(1, 1)['align']! as Map<String, Object?>, 'x': 'BAD'},
            },
          ),
          {...photo('c'), 'width': 'BAD'},
          'BAD',
        ],
        'tracks': [
          track('t'),
          {...track('u'), 'x': 'BAD'},
        ],
      });
      final change = edit(data).removeUnwritable() as PhotosChanged;
      expect(change.undo, isNull);
      expect(change.note, '2 photos and 4 other items that couldn\'t be saved were removed. This can\'t be undone.');
      expect(
        encoded(change.data),
        encoded(
          boxOf(
            photos: [
              // Alone in the frame after the other's align went.
              photo('a', more: {'caption': 'Stays'}, marks: [line('m2', 5)]),
              photo('b'),
            ],
            tracks: [track('t')],
          ),
        ).replaceFirst('"unit":"cm",', ''),
      );
      changed(change.data, (edit) => edit.setCaption('a', 'x'));
    });

    test('one item', () {
      final data = broken({
        'v': 1,
        'tracks': [
          track('t'),
          {...track('u'), 'x': 'BAD'},
        ],
      });
      final change = edit(data).removeUnwritable() as PhotosChanged;
      expect(change.note, '1 item that couldn\'t be saved was removed. This can\'t be undone.');
      expect(change.data.tracks.single.id, 't');
    });
  });
}
