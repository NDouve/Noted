// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';

import 'photos_test_support.dart';

/// Each row as photo, length, change and whether it is the first.
List<String> rowsOf(PhotosData data, [int track = 0]) => [
  for (final row in trackTable(data)[track].rows)
    '${row.photo.id} ${row.length.text(data.unit)} ${row.change == null ? '—' : data.unit.change(row.change!)}'
        '${row.isFirst ? ' first' : ''}',
];

Map<String, Object?> followed(String id, num length, {String? date, num? meters = 1}) => photo(
  id,
  date: date,
  more: meters == null ? const {} : scaleOf(meters),
  marks: [line('m-$id', length, track: 't')],
);

void main() {
  test('a row per photo with the mark, by date, with the change since the first', () {
    final data = boxOf(
      photos: [
        followed('c', 30, date: '2026-07-01'),
        followed('a', 10, date: '2026-05-01'),
        photo('without', date: '2026-04-01'),
        followed('b', 25, date: '2026-06-01', meters: 2),
      ],
      tracks: [track('t')],
    );
    expect(rowsOf(data), ['a 10.00 cm 0.00 cm first', 'b 50.00 cm +40.00 cm', 'c 30.00 cm +20.00 cm']);
  });

  test('a change needs both lengths scaled', () {
    final data = boxOf(
      photos: [
        followed('a', 10, date: '2026-05-01'),
        followed('b', 25, date: '2026-06-01', meters: null),
        followed('c', 5, date: '2026-07-01'),
      ],
      tracks: [track('t')],
    );
    expect(rowsOf(data), ['a 10.00 cm 0.00 cm first', 'b 25.0 —', 'c 5.00 cm -5.00 cm']);
    // The first stays the first without a scale.
    final unscaled = changed(data, (edit) => edit.clearScale('a')).data;
    expect(rowsOf(unscaled), ['a 10.0 — first', 'b 25.0 —', 'c 5.00 cm —']);
  });

  test('an undated photo is last, has no change, and is never the first', () {
    final data = boxOf(
      photos: [
        followed('u', 40),
        followed('a', 10, date: '2026-05-01'),
      ],
      tracks: [track('t')],
    );
    expect(rowsOf(data), ['a 10.00 cm 0.00 cm first', 'u 40.00 cm —']);
    final none = boxOf(photos: [followed('u', 40), followed('v', 50)], tracks: [track('t')]);
    expect(rowsOf(none), ['u 40.00 cm —', 'v 50.00 cm —']);
  });

  test('two marks of one name on a photo: the first counts', () {
    final data = boxOf(
      photos: [
        photo(
          'a',
          date: '2026-05-01',
          marks: [
            line('one', 5, track: 't'),
            line('two', 6, track: 't'),
          ],
        ),
      ],
      tracks: [track('t')],
    );
    expect(rowsOf(data), ['a 5.0 — first']);
    expect(data.photos.single.markOf(data.tracks.single)!.id, 'one');
  });

  test('a name stays without rows after its last mark is deleted, until it is deleted', () {
    final data = boxOf(photos: [followed('a', 10)], tracks: [track('t'), track('other')]);
    final after = changed(data, (edit) => edit.deleteMarks(['m-a'])).data;
    expect(trackTable(after).map((entry) => (entry.track.id, entry.rows.length)), [('t', 0), ('other', 0)]);
    expect(trackTable(changed(after, (edit) => edit.deleteTrack('t')).data).single.track.id, 'other');
  });

  test('a pin with a track in the file follows nothing', () {
    final data = boxOf(
      photos: [
        photo(
          'a',
          marks: [
            mark(
              'm',
              'pin',
              [
                [1, 1],
              ],
              {'track': 't'},
            ),
          ],
        ),
      ],
      tracks: [track('t')],
    );
    expect(data.trackOf(data.mark('m')!), isNull);
    expect(trackTable(data).single.rows, isEmpty);
  });

  test('CSV: columns, quoting, formulas, no scale, no date, no file name', () {
    final data = boxOf(
      photos: [
        photo(
          'a',
          date: '2026-05-01T10:30:00',
          more: {...scaleOf(1), 'dateFrom': 'photo', 'caption': 'Left, "low"'},
          marks: [line('m1', 10, track: 't')],
        ),
        photo(
          'b',
          date: '2026-06-01',
          more: {...scaleOf(1), 'caption': '\n=SUM(A1)'},
          marks: [line('m2', 8, track: 't')],
        ),
        photo(
          'c',
          more: {'caption': 'a;b'},
          marks: [line('m3', 12, track: 't')],
        ),
      ],
      tracks: [track('t', '+Crack'), track('u', 'Empty')],
    );
    expect(
      photosCsv(data),
      '\ufeffMark,Date,Date from,Caption,Length,Unit,Change\r\n'
      '\'+Crack,2026-05-01 10:30:00,photo,"Left, ""low""",10.00,cm,0.00\r\n'
      '\'+Crack,2026-06-01,typed,\'=SUM(A1),8.00,cm,-2.00\r\n'
      '\'+Crack,No date,,"a;b",12.0,No scale,\r\n'
      'Empty,,,,,,\r\n',
    );
    expect(photosCsv(data), isNot(contains('.jpg')));
  });
}
