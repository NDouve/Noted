// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';

import 'photos_test_support.dart';

void main() {
  test('the whole text', () {
    final data = boxOf(
      photos: [
        photo(
          'b',
          date: '2026-06-01',
          more: {...scaleOf(1), 'caption': 'After'},
          marks: [line('l2', 12, track: 't')],
        ),
        photo(
          'a',
          date: '2026-05-01T10:30:00',
          more: {...scaleOf(1), 'dateFrom': 'photo', 'caption': 'Before\nthe work'},
          marks: [
            line('l1', 10, track: 't'),
            mark(
              'p1',
              'pin',
              [
                [5, 5],
              ],
              {'label': 'Damp', 'number': 4},
            ),
            mark('p2', 'pin', [
              [5, 5],
            ]),
            mark('x', 'text', [
              [5, 5],
            ]),
          ],
        ),
        photo(
          'c',
          marks: [
            mark('o', 'outline', [
              [0, 0],
              [3, 4],
            ]),
          ],
        ),
        null,
      ],
      tracks: [track('t', 'Crack by the door'), track('u', 'Gap')],
    );
    expect(photosSnapshot(data), '''
Photo comparison
3 photos, 2026-05-01 to 2026-06-01, 1 without a date
- 2026-05-01 10:30 (from the photo): Before the work
  Marks: 2 pins, 1 line, 1 text
  - line, 10.00 cm
  - pin 4: Damp
  - text: Text
- 2026-06-01 (typed): After
  Marks: 1 line
  - line, 12.00 cm
- No date
  Marks: 1 outline
  - outline, 5.0 (No scale)
Followed marks:
- Crack by the door: 2026-05-01 10:30, Before the work, 10.00 cm, the first
- Crack by the door: 2026-06-01, After, 12.00 cm, change +2.00 cm
- Gap: —
Lengths are right only on the surface the scale was set on.
1 item can't be shown''');
  });

  test('without a scale the sentence isn\'t there, and an empty box is short', () {
    expect(photosSnapshot(boxOf()), 'Photo comparison\n0 photos');
    expect(photosSnapshot(boxOf(photos: [photo('p')])), isNot(contains('surface')));
  });

  test('no file name, id or place', () {
    final data = boxOf(
      photos: [
        photo(
          'photoid',
          file: {'name': 'secret.jpg', 'hash': 'secrethash'},
          marks: [
            mark(
              'markid',
              'line',
              [
                [123.45, 1],
                [234.56, 1],
              ],
              {'track': 'trackid'},
            ),
          ],
        ),
      ],
      tracks: [track('trackid')],
    );
    final text = photosSnapshot(data);
    for (final hidden in ['secret', 'photoid', 'markid', 'trackid', '123.45', '234.56', '400']) {
      expect(text, isNot(contains(hidden)));
    }
  });

  test('control characters can\'t add a line', () {
    final data = boxOf(
      photos: [
        photo(
          'p',
          more: {'caption': 'a\u2028b\u0007c\r\nd'},
          marks: [
            mark(
              't',
              'text',
              [
                [1, 1],
              ],
              {'label': 'x\n- y'},
            ),
          ],
        ),
      ],
      tracks: [track('t1', 'one\ntwo')],
    );
    final text = photosSnapshot(data);
    expect(text, contains('- No date: a b c  d\n'));
    expect(text, contains('- text: x - y\n'));
    expect(text, contains('- one two: —'));
    expect(text.replaceAll('\n', ''), isNot(matches('[\u0000-\u001f\u2028]')));
  });

  test('a text can\'t turn the direction of what follows it', () {
    const turns = '\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069', kept = '\u200e\u200f\u061c';
    expect(oneLine('a${turns}b${kept}c', 100), 'ab${kept}c');
    const text = '\u202e=SUM(A1)$turns';
    final data = boxOf(
      photos: [
        photo(
          'p',
          more: {'caption': text},
          marks: [
            mark(
              'l',
              'line',
              [
                [1, 1],
                [9, 1],
              ],
              {'label': text, 'track': 't'},
            ),
          ],
        ),
      ],
      tracks: [track('t', text)],
    );
    for (final shown in [photosSnapshot(data), photosCsv(data), data.nameOf(data.photos.single)]) {
      expect(shown, contains('=SUM(A1)'));
      expect(shown, isNot(matches('[$turns]')));
    }
    // What a direction hid is still guarded.
    expect(photosCsv(data), contains('\'=SUM(A1),No date,,\'=SUM(A1),'));
    expect(newPhoto('\u202egpj').name, 'gpj.jpg');
  });

  test('16 KB at most with every list full, and every cut list says how many more', () {
    final data = boxOf(
      photos: [
        for (var i = 0; i < 210; i++)
          photo(
            'p$i',
            date: '2026-01-01',
            more: {...scaleOf(1), 'caption': '\u20ac' * 600},
            marks: [
              for (var j = 0; j < 12; j++)
                mark(
                  'm$i-$j',
                  'line',
                  [
                    [1, 1],
                    [9, 1],
                  ],
                  {'label': '\u20ac' * 200, 'track': 't$j'},
                ),
            ],
          ),
        null,
      ],
      tracks: [for (var j = 0; j < 110; j++) track('t$j', '\u20ac' * 100)],
    );
    final text = photosSnapshot(data), lines = text.split('\n');
    expect(utf8.encode(text).length, lessThanOrEqualTo(photosSnapshotBytes));
    expect(utf8.encode(text).length, greaterThan(10000));
    final shown = lines.where((line) => line.startsWith('- 2026')).length;
    expect(lines, contains('… and ${200 - shown} more'));
    expect(lines.where((line) => line.startsWith('  … and ')), hasLength(shown));
    final rows = lines.where((line) => line.contains(': 2026-01-01')).length;
    expect(lines.last, '1 item can\'t be shown');
    expect(lines, contains('… and ${'${rowsIn(data) - rows}'.replaceFirst('2', '2,')} more'));
    expect(text, contains('more aren\'t shown'));
  });
}

int rowsIn(PhotosData data) =>
    trackTable(data).fold(0, (sum, entry) => sum + (entry.rows.isEmpty ? 1 : entry.rows.length));
