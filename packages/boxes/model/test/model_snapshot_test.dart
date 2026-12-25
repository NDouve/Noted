// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_core/noted_core.dart';

import 'model_data_support.dart';

void main() {
  test('a full box as text', () {
    expect(
      codec.snapshotText(decoded(full())),
      'Model: Case\n'
      'Format: STL\n'
      'Size: 450 x 600 x 180 mm (width x depth x height)\n'
      'Triangles: 81,234\n'
      'Parts: 3\n'
      '- Lid\n'
      '- Body\n'
      '- Clip (hidden)\n'
      'Measurements: 2\n'
      '- 450 mm\n'
      '- 450 mm\n'
      'Link: https://example.com/case\n'
      'Entries that need repair: 1',
    );
  });

  test('an AI gets the same text', () {
    final data = decoded(full());
    expect(codec.aiExposure(data), isA<AiText>().having((text) => text.text, 'text', codec.snapshotText(data)));
  });

  test('lengths are in the box\'s units, from the file\'s', () {
    final text = codec.snapshotText(decoded(full(more: {'units': 'in', 'fileUnit': 'cm', 'format': '3mf'})));
    expect(text, contains('Format: 3MF\nSize: 177.165 x 236.22 x 70.866 in (width x depth x height)\n'));
    expect(text, contains('- 177.165 in\n'));
    final unknown = codec.snapshotText(decoded(full(more: {'fileUnit': 'yard'})));
    expect(unknown, isNot(contains('Size')));
    expect(unknown, contains('- length not known\n'));
  });

  test('without a title it has the file\'s name, and without a file it says so', () {
    expect(codec.snapshotText(decoded(full(more: {'title': ''}))), startsWith('Model: Case.stl\nFormat'));
    expect(codec.snapshotText(codec.create()), 'Model\nNo file');
  });

  test('a link never shows the page', () {
    for (final link in [
      pageLink,
      ' $pageLink ',
      'NOTED:page/$pageId',
      'noted:box/$pageId',
      '$pageLink/more',
      'x $pageLink',
      'https://example.com/?$pageLink',
      'https://example.com/?noted%3Apage/$pageId',
      'no\u202eted:page/$pageId',
    ]) {
      final text = codec.snapshotText(decoded(full(more: {'link': link})));
      expect(text, isNot(contains(pageId)), reason: link);
      expect(text, contains(link.trim().toLowerCase() == pageLink ? 'Linked to a page\n' : 'Link: not shown\n'));
    }
    expect(codec.snapshotText(decoded(full(more: {'link': 'javascript:x\ny'}))), contains('Link: javascript:x y\n'));
  });

  test('a link never shows its user or password, and stays as it is saved', () {
    for (final (link, shown) in [
      ('https://user:secret@example.com/x?a=b@c#d@e', 'https://example.com/x?a=b@c#d@e'),
      ('HTTP://secret@example.com', 'HTTP://example.com'),
      ('https://a:secret@secret@example.com', 'not shown'),
      ('https://example.com/a@b', 'https://example.com/a@b'),
      ('ftp://user:secret@example.com', 'not shown'),
      ('https://user:secret@exa mple.com', 'not shown'),
      (r'https:\\user:secret@example.com', 'not shown'),
      ('https://user:secret/1@example.com', 'not shown'),
      ('https://user:secret%40exa mple.com', 'not shown'),
    ]) {
      final data = decoded(full(more: {'link': link}));
      final text = codec.snapshotText(data);
      expect(text, contains('\nLink: $shown\n'));
      expect(text, isNot(contains('secret')));
      expect((codec.aiExposure(data) as AiText).text, text);
      expect((codec.encode(data)! as Map)['link'], link);
      if (data.link case final opened?) expect((opened.href, opened.label), (link, shown));
    }
  });

  test('has no hash, stored name, id or unknown key', () {
    final data = decoded({
      ...full(),
      'later': 'secret',
      'file': fileRef('beef'),
      'measurements': [measurement('m-id')],
    });
    final text = codec.snapshotText(data);
    for (final secret in ['secret', 'beef', 'm-id', '0.1', 'gone', 'iVBOR']) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('up to 50 part names, then how many more', () {
    ModelData parts(int count) => decoded({
      'hidden': ['49', '50'],
      'summary': {
        'partCount': count,
        'parts': [
          for (var i = 0; i < count && i < 200; i++) {'key': '$i', 'name': 'P$i'},
        ],
      },
    });
    expect(codec.snapshotText(parts(50)), endsWith('- P49 (hidden)'));
    final text = codec.snapshotText(parts(1234));
    expect(text, contains('Parts: 1,234\n'));
    expect(text, endsWith('- P49 (hidden)\nand 1,184 more'));
  });

  test('a stored text with line ends, half characters or marks can\'t add a line', () {
    final data = codec.decode({
      'title': 'A\nParts:\u0000\u2028B\u202e',
      'summary': {
        'parts': [
          {'key': 'a', 'name': '\ud800a\r\nLink: x'},
          {'key': 'b', 'name': '\n'},
        ],
      },
    }, 1);
    expect(
      codec.snapshotText(data),
      'Model: A Parts:  B\nNo file\nParts: 2\n- \ufffda  Link: x\n- Part without a name',
    );
  });

  test('is at most 16 KiB in UTF-8, and still has every section', () {
    final long = '漢' * 5000;
    for (final link in ['https://x.jp/${'漢' * 1900}', long, pageLink]) {
      for (final (parts, measurements) in [(200, 3000), (200, 0), (0, 3000), (3, 3)]) {
        final data = decoded({
          'title': long,
          'file': {...fileRef(), 'name': long},
          'format': '3mf',
          'fileUnit': 'm',
          'link': link,
          'summary': {
            'min': [-1e13, -1e13, -1e13],
            'max': [1.2345678, 1.2345678, 1.2345678],
            'triangles': 9007199254740991,
            'partCount': parts == 200 ? 9007199254740991 : parts,
            'parts': [
              for (var i = 0; i < parts; i++) {'key': '$i', 'name': long},
            ],
          },
          'hidden': [for (var i = 0; i < parts; i++) '$i'],
          'measurements': [
            5,
            for (var i = 0; i < measurements; i++) measurement('$i', [-12345678901.23, 0, 0]),
          ],
        });
        final text = codec.snapshotText(data), bytes = utf8.encode(text).length;
        expect(bytes, lessThanOrEqualTo(16 * 1024));
        if (parts == 200 && measurements == 3000) expect(bytes, greaterThan(15 * 1024), reason: 'and uses it');
        final lines = const LineSplitter().convert(text);
        expect(lines.last, 'Entries that need repair: 1');
        expect(lines[lines.length - 2], startsWith('Link'));
        for (final (title, whole) in [
          ('Parts: ', parts == 200 ? 9007199254740991 : parts),
          ('Measurements: ', measurements),
        ]) {
          final at = lines.indexWhere((line) => line.startsWith(title));
          expect(at >= 0, whole > 0);
          if (whole == 0) continue;
          final items = lines.skip(at + 1).takeWhile((line) => line.startsWith('- ')).length;
          final more = RegExp(r'^and ([\d,]+) more$').firstMatch(lines[at + 1 + items]);
          expect(items, greaterThan(0));
          expect(items + (more == null ? 0 : int.parse(more[1]!.replaceAll(',', ''))), whole, reason: title);
        }
      }
    }
  });
}
