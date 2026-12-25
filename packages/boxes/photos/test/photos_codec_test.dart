// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';

/// The layout of the design, with an unknown key at each level.
Map<String, Object?> full() => {
  'v': 1,
  'later': [1.5, null],
  'unit': 'in',
  'photos': [
    {
      'id': 'p1',
      'new': true,
      'file': {'name': 'a.jpg', 'size': 1, 'hash': 'h1', 'file': 'h1.jpg', 'extra': 'x'},
      'width': 4032,
      'height': 3024,
      'date': '2026-05-01T10:30:00',
      'dateFrom': 'photo',
      'caption': 'North wall',
      'scale': {
        'a': [10, 20],
        'b': [400, 20],
        'meters': 0.3,
        'by': 'tape',
      },
      'align': {
        'points': [
          {
            'at': [1, 2],
            'to': [3, 4],
            'sure': false,
          },
          {
            'at': [101, 2],
            'to': [103, 4],
          },
        ],
        'how': 1,
      },
      'marks': [
        {
          'id': 'm1',
          'kind': 'line',
          'points': [
            [1, 2],
            [4, 6],
          ],
          'color': 'blue',
          'label': 'Gap',
          'track': 't1',
          'width': 3,
        },
      ],
    },
  ],
  'tracks': [
    {'id': 't1', 'name': 'Crack', 'goal': 0},
  ],
};

void main() {
  test('the codec: id, version, sizing, permission, exposure, merge', () {
    expect(codec.typeId, 'noted.photos');
    expect(codec.dataVersion, 1);
    expect(codec.sizing, BoxSizing.fixed);
    expect(codec.permissions, {const BoxPermission('attachments')});
    final data = decoded(full());
    expect((codec.aiExposure(data) as AiText).text, codec.snapshotText(data));
    expect(codec.isEmpty(codec.create()), isFalse);
    final base = boxOf(photos: [photo('p')]);
    final mine = changed(base, (edit) => edit.setCaption('p', 'Mine')).data;
    final theirs = changed(base, (edit) => edit.setCaption('p', 'Theirs')).data;
    expect(codec.merge(base, mine, theirs), isA<Conflicted<PhotosData>>());
  });

  test('a new box has cm, or the unit it is asked for each time', () {
    expect(encoded(codec.create()), '{"v":1,"unit":"cm"}');
    var unit = PhotosUnit.inch;
    final asking = PhotosCodec(newUnit: () => unit);
    expect(asking.create().unit, PhotosUnit.inch);
    unit = PhotosUnit.mm;
    expect(encoded(asking.create()), '{"v":1,"unit":"mm"}');
  });

  test('the whole layout is read', () {
    final data = decoded(full()), photo = data.photos.single, mark = photo.marks.single;
    expect(data.unusable, isEmpty);
    expect(data.unit, PhotosUnit.inch);
    expect((photo.width, photo.height, photo.caption, photo.hash), (4032, 3024, 'North wall', 'h1'));
    expect((photo.date!.json, photo.isDateFromPhoto), ('2026-05-01T10:30:00', true));
    expect(photo.scale!.metersPerPixel, closeTo(0.3 / 390, 1e-15));
    expectPoint(photo.align!.transform.apply(at(0, 0)), 2, 2);
    expect((mark.kind, mark.color, mark.label, mark.pixels), (MarkKind.line, MarkColor.blue, 'Gap', 5.0));
    expect(data.trackOf(mark)!.name, 'Crack');
    expect(data.photoOfMark('m1')!.id, 'p1');
  });

  test('defaults: what is absent', () {
    final data = decoded({
      'v': 1,
      'photos': [
        photo(
          'p',
          marks: [
            mark('o', 'outline', [
              [0, 0],
              [1, 1],
            ]),
          ],
        ),
      ],
    });
    final only = data.photos.single;
    expect(data.unit, PhotosUnit.cm);
    expect((only.date, only.caption, only.scale, only.align, only.isEmbedded), (null, '', null, null, false));
    expect((only.marks.single.color, only.marks.single.isClosed, only.marks.single.label), (MarkColor.red, false, ''));
  });

  test('unknown keys at every level stay, and the bytes too', () {
    final source = full(), bytes = jsonEncode(source);
    expect(encoded(decoded(source)), bytes);
    // An edit of each part keeps the unknown keys beside what it sets.
    final data = [
      (PhotosCommands edit) => edit.setUnit(PhotosUnit.cm),
      (PhotosCommands edit) => edit.setCaption('p1', 'Other'),
      (PhotosCommands edit) => edit.setScale('p1', at(0, 0), at(10, 0), 1),
      (PhotosCommands edit) => edit.setLabel('m1', 'Other'),
      (PhotosCommands edit) => edit.renameTrack('t1', 'Other'),
    ].fold(decoded(source), (data, run) => changed(data, run).data);
    final json = data.json, photo = data.photos.single;
    expect(json['later'], [1.5, null]);
    expect(photo.json['new'], true);
    expect(photo.file['extra'], 'x');
    expect((photo.json['scale']! as Map)['by'], 'tape');
    expect((photo.json['align']! as Map)['how'], 1);
    expect(photo.marks.single.json['width'], 3);
    expect(data.tracks.single.json['goal'], 0);
    expect(json.keys, source.keys, reason: 'keys keep their order');
  });

  test('a line-up keeps the unknown keys of the align it replaces', () {
    final data = boxOf(
      photos: [
        photo('a', more: frame),
        photo(
          'b',
          more: {
            'align': {...moved(1, 1)['align']! as Map<String, Object?>, 'how': 1},
          },
        ),
      ],
    );
    final after = changed(
      data,
      (edit) => edit.lineUp('b', 'a', [(at: at(0, 0), to: at(5, 5)), (at: at(50, 0), to: at(55, 5))]),
    ).data;
    expect((after.photo('b')!.json['align']! as Map)['how'], 1);
  });

  test('a conversion changes only file and data', () {
    final data = decoded(full());
    final embedded = data.withPhotoFile('p1', data: base64Encode([1, 2, 3, 4]));
    expect(embedded.photos.single.file, {
      'name': 'a.jpg', 'size': 1, 'hash': 'h1', 'extra': 'x', 'data': 'AQIDBA==', //
    });
    expect((embedded.embeddedBytes, embedded.folderFiles.length), (4, 0));
    final back = embedded.withPhotoFile('p1', file: 'h1.jpg');
    expect(back.photos.single.file, data.photos.single.file);
    expect(back, data);
  });

  group('decode refuses', () {
    final cases = <String, Object?>{
      'null': null,
      'a list': const <Object?>[],
      'a text': 'x',
      'no version': {'unit': 'cm'},
      'another version': {'v': 2},
      'photos that are no list': {'v': 1, 'photos': <String, Object?>{}},
      'photos that are null': {'v': 1, 'photos': null},
      'tracks that are no list': {'v': 1, 'tracks': 1},
    };
    cases.forEach((name, json) {
      test(name, () => expect(() => codec.decode(json, 1), throwsFormatException));
    });

    test('nesting over 100', () {
      Object? nested(int depth) => depth == 0 ? 1 : [nested(depth - 1)];
      expect(codec.decode({'v': 1, 'x': nested(99)}, 1).json['x'], isNotNull);
      expect(() => codec.decode({'v': 1, 'x': nested(100)}, 1), throwsFormatException);
    });
  });

  test('an unknown unit is kept and read as cm until one is set', () {
    final data = boxOf(unit: 'furlong');
    expect(data.unit, PhotosUnit.cm);
    expect(encoded(data), contains('furlong'));
    expect(changed(data, (edit) => edit.setUnit(PhotosUnit.cm)).data.json['unit'], 'cm');
  });

  group('kept in its place, can\'t be edited, can be deleted:', () {
    Map<String, Object?> bad(Map<String, Object?> json, String key, Object? value) => {...json, key: value};
    final pin = mark('m', 'pin', [
      [1, 1],
    ]);
    final good = photo('p');
    final photos = <String, Object?>{
      'null': null,
      'a number': 5,
      'no id': {...good}..remove('id'),
      'an id that is a number': bad(good, 'id', 1),
      'a repeated id': photo('before'),
      'no file': {...good}..remove('file'),
      'a file without a hash': bad(good, 'file', {'name': 'a', 'size': 1}),
      'a file with a size below 0': bad(good, 'file', {'name': 'a', 'size': -1, 'hash': 'h'}),
      'no width': {...good}..remove('width'),
      'a width of 0': bad(good, 'width', 0),
      'a height that is a text': bad(good, 'height', '3'),
      'a caption that is a number': bad(good, 'caption', 1),
      'marks that are no list': bad(good, 'marks', 1),
      'marks that are null': bad(good, 'marks', null),
    };
    photos.forEach((name, json) {
      test('a photo: $name', () {
        final data = boxOf(photos: [photo('before'), json, photo('after')]);
        final item = data.unusable.single;
        expect((item.place.photo, item.place.mark, item.place.track), (1, null, null));
        expect(jsonEncode(item.json), jsonEncode(json));
        expect(data.photos.map((photo) => photo.id), ['before', 'after']);
        final edited = changed(data, (edit) => edit.setCaption('after', 'x')).data;
        expect(jsonEncode((edited.json['photos']! as List)[1]), jsonEncode(json));
        final deleted = changed(data, (edit) => edit.deleteUnusable(item)).data;
        expect(encoded(deleted), encoded(boxOf(photos: [photo('before'), photo('after')])));
        if (data.hasId('p')) refused(data, PhotosRefusalReason.unusableItem, (edit) => edit.setCaption('p', 'x'));
      });
    });

    final marks = <String, Object?>{
      'null': null,
      'no id': {...pin}..remove('id'),
      'a repeated id': line('before', 9),
      'the id of its photo': bad(pin, 'id', 'p'),
      'an unknown kind': bad(pin, 'kind', 'star'),
      'an unknown color': bad(pin, 'color', 'pink'),
      'a color that is null': bad(pin, 'color', null),
      'no points': {...pin}..remove('points'),
      'a point too many': bad(pin, 'points', [
        [1, 1],
        [2, 2],
      ]),
      'a point with one number': bad(pin, 'points', [
        [1],
      ]),
      'a point with a text': bad(pin, 'points', [
        ['1', 1],
      ]),
      'a line with one point': mark('m', 'line', [
        [1, 1],
      ]),
      'an arrow with three': mark('m', 'arrow', [
        [1, 1],
        [2, 2],
        [3, 3],
      ]),
      'an outline with one': mark('m', 'outline', [
        [1, 1],
      ]),
      'a pin without a number': {...pin}..remove('number'),
      'a pin numbered 0': bad(pin, 'number', 0),
      'a pin numbered 10000': bad(pin, 'number', 10000),
      'a pin numbered 1.5': bad(pin, 'number', 1.5),
      'a text without a text': bad(
        mark('m', 'text', [
          [1, 1],
        ]),
        'label',
        ' ',
      ),
      'a label that is a number': bad(pin, 'label', 1),
      'closed that is a text': bad(pin, 'closed', 'yes'),
      'a track that is a number': bad(pin, 'track', 1),
    };
    marks.forEach((name, json) {
      test('a mark: $name', () {
        final data = boxOf(
          photos: [
            photo('p', marks: [line('before', 5), json, line('after', 5)]),
          ],
        );
        final item = data.unusable.single;
        expect((item.place.photo, item.place.mark, item.place.track), (0, 1, null));
        expect(data.photos.single.marks.map((mark) => mark.id), ['before', 'after']);
        final edited = changed(data, (edit) => edit.setLabel('after', 'x')).data;
        expect(jsonEncode((edited.photos.single.json['marks']! as List)[1]), jsonEncode(json));
        expect(changed(data, (edit) => edit.deleteUnusable(item)).data.unusable, isEmpty);
        if (data.hasId('m')) refused(data, PhotosRefusalReason.unusableItem, (edit) => edit.deleteMarks(['m']));
      });
    });

    for (final (name, json) in <(String, Object?)>[
      ('no name', {'id': 't'}),
      ('a name that is a number', {'id': 't', 'name': 1}),
      ('a repeated id', track('before')),
      ('a list', const <Object?>[]),
    ]) {
      test('a track: $name', () {
        final data = boxOf(tracks: [track('before'), json, track('after')]);
        final item = data.unusable.single;
        expect((item.place.photo, item.place.mark, item.place.track), (null, null, 1));
        expect(changed(data, (edit) => edit.deleteUnusable(item)).data.tracks, hasLength(2));
      });
    }

    test('a number too large to read makes a mark unusable', () {
      final text = encoded(
        boxOf(
          photos: [
            photo('p', marks: [line('m', 5)]),
          ],
        ),
      ).replaceFirst('[15,10]', '[1e999,10]');
      final data = codec.decode(jsonDecode(text), 1);
      expect((data.photos.single.marks.length, data.unusable.length, data.isWritable), (0, 1, false));
    });
  });

  test('an item is deleted only when it is still at its place', () {
    final data = boxOf(photos: [1, photo('p'), 2]);
    final [first, last] = data.unusable;
    final after = changed(data, (edit) => edit.deleteUnusable(first)).data;
    refused(after, PhotosRefusalReason.notFound, (edit) => edit.deleteUnusable(last));
    refused(after, PhotosRefusalReason.notFound, (edit) => edit.deleteUnusable(first));
  });

  test('an item with a repeated id doesn\'t come to life when the first is deleted', () {
    final data = boxOf(
      photos: [
        photo('p', marks: [line('m', 5), line('m', 6)]),
        photo('p'),
      ],
      tracks: [track('t'), track('t', 'Twin')],
    );
    expect(data.unusable.map((item) => item.isRepeated), [true, true, true]);
    refused(data, PhotosRefusalReason.repeatedId, (edit) => edit.deletePhoto('p'));
    refused(data, PhotosRefusalReason.repeatedId, (edit) => edit.deleteMarks(['m']));
    refused(data, PhotosRefusalReason.repeatedId, (edit) => edit.deleteTrack('t'));
    final twin = data.unusable.last;
    final after = changed(data, (edit) => edit.deleteUnusable(twin)).data;
    expect(after.tracks.single.name, 'Crack');
    changed(after, (edit) => edit.deleteTrack('t'));
  });

  group('a bad part reads as absent, stays, and is replaced:', () {
    final scales = <String, Object?>{
      'no meters': {
        'a': [0, 0],
        'b': [9, 0],
      },
      'points under 2 pixels apart': {
        'a': [0, 0],
        'b': [1.99, 0],
        'meters': 1,
      },
      'a length of 0': {
        'a': [0, 0],
        'b': [9, 0],
        'meters': 0,
        'by': 'eye',
      },
      'a length over 100 km': {
        'a': [0, 0],
        'b': [9, 0],
        'meters': 100001,
      },
      'a list': <Object?>[],
    };
    scales.forEach((name, scale) {
      test('a scale: $name', () {
        final data = boxOf(
          photos: [
            photo('p', more: {'scale': scale}),
          ],
        );
        expect((data.unusable.length, data.photos.single.scale), (0, null));
        expect(jsonEncode(data.photos.single.json['scale']), jsonEncode(scale));
        final set = changed(data, (edit) => edit.setScale('p', at(0, 0), at(10, 0), 1)).data;
        expect(set.photos.single.json['scale'], {
          'a': [0, 0],
          'b': [10, 0],
          'meters': 1,
        });
      });
    });

    final aligns = <String, Object?>{
      'one pair': alignOf([
        ([0, 0], [1, 1]),
      ])['align'],
      'four pairs': alignOf([
        for (var i = 0; i < 4; i++) ([i * 50, 0], [i * 50, 0]),
      ])['align'],
      'points under 10 pixels apart': alignOf([
        ([0, 0], [0, 0]),
        ([9.99, 0], [9.99, 0]),
      ])['align'],
      'a scale over 20': alignOf([
        ([0, 0], [0, 0]),
        ([10, 0], [201, 0]),
      ])['align'],
      'a scale under 0.05': alignOf([
        ([0, 0], [0, 0]),
        ([100, 0], [4.9, 0]),
      ])['align'],
      'a point too far': moved(1000001, 0)['align'],
      'a pair without its place': {
        'points': [
          {
            'at': [0, 0],
          },
          {
            'at': [50, 0],
            'to': [50, 0],
          },
        ],
      },
      'frame that is false': {'frame': false},
      'a text': 'x',
    };
    aligns.forEach((name, align) {
      test('an align: $name', () {
        final data = boxOf(
          photos: [
            photo('p', more: {'align': align}),
            photo('q', more: frame),
          ],
        );
        expect((data.unusable.length, data.photo('p')!.align), (0, null));
        expect(jsonEncode(data.photo('p')!.json['align']), jsonEncode(align));
        final after = changed(
          data,
          (edit) => edit.lineUp('p', 'q', [(at: at(0, 0), to: at(5, 5)), (at: at(50, 0), to: at(55, 5))]),
        ).data;
        expect(after.photo('p')!.json['align'], {
          'points': [
            {
              'at': [0, 0],
              'to': [5, 5],
            },
            {
              'at': [50, 0],
              'to': [55, 5],
            },
          ],
        });
      });
    });

    test('a date', () {
      for (final date in <Object?>['2026-02-29', '2026-5-1', '1799-12-31', '2026-05-01T24:00:00', '', 20260501, null]) {
        final data = boxOf(
          photos: [
            photo('p', more: {'date': date, 'dateFrom': 'photo'}),
          ],
        );
        expect((data.unusable.length, data.photos.single.date, data.photos.single.isDateFromPhoto), (0, null, false));
        expect(jsonEncode(data.photos.single.json['date']), jsonEncode(date));
        final after = changed(data, (edit) => edit.setDate('p', PhotoDate.of(2026, 5, 1))).data;
        expect(after.photos.single.json['date'], '2026-05-01');
      }
    });
  });

  test('a mark that names no track follows nothing', () {
    final data = boxOf(
      photos: [
        photo('p', marks: [line('m', 5, track: 'gone')]),
      ],
      tracks: [track('t')],
    );
    expect(data.trackOf(data.mark('m')!), isNull);
    expect(trackTable(data).single.rows, isEmpty);
    changed(data, (edit) => edit.follow('m', 't'));
  });

  test('folder files: each named one, once, of photos that can\'t be used too', () {
    final data = boxOf(
      photos: [
        photo('a'),
        {...photo('b'), 'width': 'wide'},
        photo('c', file: {'file': 'hash-a.jpg'}),
        photo('d', file: {'file': 7}),
        photo('e', file: {'file': ''}),
        photo('f', file: {'data': 'AQ=='}),
        null,
      ],
    );
    expect(codec.folderFiles(data), ['hash-a.jpg', 'hash-b.jpg', 'hash-f.jpg']);
  });

  test('shown order: by date, a day before its times, then the order of adding, undated last', () {
    final data = boxOf(
      photos: [
        photo('none'),
        photo('noon', date: '2026-05-01T12:00:00'),
        photo('bad', date: 'soon'),
        photo('later', date: '2026-05-02'),
        photo('day', date: '2026-05-01'),
        photo('morning', date: '2026-05-01T08:00:00'),
        photo('day2', date: '2026-05-01'),
        photo('old', date: '1890-01-01'),
      ],
    );
    expect(data.ordered.map((photo) => photo.id), ['old', 'day', 'day2', 'morning', 'noon', 'later', 'none', 'bad']);
    expect(data.shown.photos.map((photo) => photo.id), data.ordered.map((photo) => photo.id));
  });

  test('equal data is equal, and what is read can\'t be changed', () {
    final data = decoded(full());
    expect(data, decoded(full()));
    expect(data.hashCode, decoded(full()).hashCode);
    expect(() => data.json['v'] = 2, throwsUnsupportedError);
    expect(() => data.photos.single.file['name'] = '', throwsUnsupportedError);
    expect(() => data.photos.single.marks.single.points.clear(), throwsUnsupportedError);
  });
}
