// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_data_support.dart';

void main() {
  group('a view', () {
    Map<String, Object?> json({
      Object? turn = const [0, 0, 0.6, 0.8],
      Object? center = const [1, 2.5, -3],
      Object? span = 712.5,
    }) => {'turn': turn, 'center': center, 'span': span};

    test('reads what it writes, to the last digit', () {
      final kept = ModelView.tryOf(
        turn: const ModelTurn.stored(0.6, 0, 0, 0.8),
        center: point(0.1 + 0.2, 1e-17, -4),
        span: 1 / 3,
      )!;
      expect(ModelView.tryRead(jsonDecode(jsonEncode(kept.toJson()))), kept);
      expect(ModelView.tryRead(json()), view());
    });

    test('keeps the shape it was kept from, and shows all of it in any other', () {
      final wide = ModelView.tryOf(turn: ModelTurn.top, center: point(1, 2, 3), span: 100, aspect: 1 / 3)!;
      expect(ModelView.tryRead(jsonDecode(jsonEncode(wide.toJson()))), wide);
      expect(wide.toJson()['aspect'], 1 / 3);
      final read = ModelView.tryRead({...json(), 'aspect': 2})!;
      expect(read.aspect, 2);
      // 1425 by 712.5 was seen.
      expect(read.spanIn(200, 100), closeTo(712.5, 1e-9));
      expect(read.spanIn(100, 100), closeTo(1425, 1e-9));
      expect(read.spanIn(100, 200), closeTo(1425, 1e-9));
      expect(read.spanIn(400, 100), closeTo(712.5, 1e-9));
    });

    test('without a shape that can be used is as its span says', () {
      for (final bad in <Object?>[null, 'wide', 0, -2, 100.5, 0.0099, double.nan, double.infinity]) {
        final read = ModelView.tryRead({...json(), 'aspect': ?bad})!;
        expect(read.aspect, isNull, reason: '$bad');
        expect(read.spanIn(100, 300), 712.5, reason: '$bad');
        expect(read.toJson().containsKey('aspect'), isFalse, reason: '$bad');
      }
      expect(ModelView.tryRead({...json(), 'aspect': 100})!.aspect, 100);
      expect(ModelView.tryRead({...json(), 'aspect': 0.01})!.aspect, 0.01);
    });

    test('is absent when a number of it is no view', () {
      for (final bad in <Object?>[
        null,
        5,
        <String, Object?>{},
        json(turn: [0, 0, 0, 0]),
        json(turn: [0, 0, 0.6, 0.9]),
        json(turn: [0, 0, 1]),
        json(turn: [0, 0, double.nan, 1]),
        json(center: [1, 2]),
        json(center: [1, 2, double.infinity]),
        json(center: null),
        json(span: 0),
        json(span: -1),
        json(span: double.infinity),
        json(span: '1'),
      ]) {
        expect(ModelView.tryRead(bad), isNull, reason: '$bad');
      }
      // Another program may have rounded it.
      expect(ModelView.tryRead(json(turn: [0.7071, 0, 0, 0.7071])), isNotNull);
    });
  });

  group('a picture', () {
    test('is a PNG of at most 64 KiB and 1,024 pixels each way', () {
      final made = ModelPicture.tryOf(png(width: 1024, height: 1, length: 64 * 1024))!;
      expect((made.width, made.height, made.bytes.length), (1024, 1, 65536));
      expect(ModelPicture.tryOf(png(length: 64 * 1024 + 1)), isNull);
      for (final (width, height) in [(1025, 1), (1, 1025), (0, 1), (1, 0)]) {
        expect(
          ModelPicture.tryOf(png(width: width, height: height)),
          isNull,
          reason: '$width x $height',
        );
      }
      expect(ModelPicture.tryOf(png()..[1] = 0x51), isNull, reason: 'no signature');
      expect(ModelPicture.tryOf(png()..[12] = 0), isNull, reason: 'no header');
      expect(ModelPicture.tryOf(Uint8List(0)), isNull);
      expect(ModelPicture.tryOf(Uint8List.sublistView(png(), 0, 20)), isNull);
    });

    test('is its own copy of the bytes', () {
      final bytes = png(), made = ModelPicture.tryOf(bytes)!;
      bytes[50] = 9;
      expect(made.bytes[50], 0);
      expect(() => made.bytes[50] = 9, throwsUnsupportedError);
    });

    test('is read from the data as `pictureBytes`, checked', () {
      expect(decoded(full()).pictureBytes, png());
      ModelData having(Object? picture) => decoded(full(more: {'picture': picture}));
      for (final bad in <Object?>[
        null,
        5,
        <String, Object?>{},
        {'png': 5},
        {'png': '%%%'},
        {'png': 'QUJD'},
        {'png': base64Encode(png(length: 64 * 1024 + 1))},
      ]) {
        expect(having(bad).pictureBytes, isNull);
        expect(encoded(having(bad)), jsonEncode(full(more: {'picture': bad})), reason: 'kept');
      }
    });

    test('has its size known without decoding it', () {
      expect(ModelPicture.base64Size(base64Encode(Uint8List(65536))), 65536);
      expect(ModelPicture.base64Size(base64Encode(Uint8List(65537))), 65537);
      expect(ModelPicture.base64Size(base64Encode(Uint8List(65538))), 65538);
      expect(ModelPicture.base64Size(''), 0);
    });
  });

  test('a look is the file, the view and the hidden parts, in any order', () {
    ModelLook look({String? hash = 'aa', ModelView? of, List<String> hidden = const ['a', 'b']}) =>
        ModelLook(fileHash: hash, view: of, hidden: hidden);
    expect(look(), look(hidden: ['b', 'a', 'b']));
    expect(look().hashCode, look(hidden: ['b', 'a']).hashCode);
    expect(look(of: view()), look(of: view()));
    for (final other in [
      look(hash: 'bb'),
      look(hash: null),
      look(of: view()),
      look(hidden: ['a']),
      look(hidden: ['a', 'c']),
      look(hidden: ['a', 'b', 'c']),
    ]) {
      expect(look() == other, isFalse);
    }
    expect(look(of: view()) == look(of: view(2)), isFalse);
  });

  test('a picture is current until the file, the view or the hidden parts change', () {
    final data = decoded(full()), made = data.look;
    for (final run in <Run>[
      (c) => c.setTitle('x'),
      (c) => c.setFileUnit(ModelFileUnit.cm),
      (c) => c.setBackground(ModelBackground.dark),
      (c) => c.addMeasurement(point(0, 0, 0), point(1, 1, 1)),
    ]) {
      expect(after(data, run).isPictureCurrentFor(made), isTrue);
    }
    for (final run in <Run>[
      (c) => c.keepView(view()),
      (c) => c.forgetView(),
      (c) => c.setHidden(['0.0'], hidden: true),
      (c) => c.setHidden(['0.2'], hidden: false),
    ]) {
      expect(after(data, run).isPictureCurrentFor(made), isFalse);
    }
    expect(decoded(full(more: {'file': fileRef('bb')})).isPictureCurrentFor(made), isFalse);
  });

  group('a link', () {
    test('is a web address or a page', () {
      for (final web in ['https://example.com', 'HTTP://example.com/a?b#c', 'http://[::1]:8080/x', 'https://例え.jp/ü']) {
        final link = ModelLink.tryParse(' $web ')!;
        expect((link.href, link.pageId), (web, null));
      }
      final page = ModelLink.tryParse(' NOTED:page/$pageId')!;
      expect((page.href, page.pageId), (pageLink, pageId));
    });

    test('is nothing else', () {
      for (final bad in [
        '',
        'example.com',
        'ftp://example.com',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'mailto:a@example.com',
        'http:',
        'http://',
        'https:///path',
        'https:example.com',
        'https://exa mple.com',
        'https://example.com/a\nb',
        'https://example.com\\@other.com',
        'https://example.com/\u202egnp',
        'https://example.com/\u0000',
        'noted:box/$pageId',
        'noted:page/0123',
        'noted:page/0123456789ABCDEF',
        '$pageLink/..',
        'noted:$pageId',
      ]) {
        expect(ModelLink.tryParse(bad), isNull, reason: bad);
      }
      final long = 'https://example.com/'.padRight(2000, 'x');
      expect(ModelLink.tryParse(long)?.href, long);
      expect(ModelLink.tryParse('${long}x'), isNull);
    });
  });

  group('a summary', () {
    ModelMesh mesh(List<double> positions, List<int> corners, {List<ModelPart> parts = const []}) => ModelMesh(
      format: ModelFormat.stl,
      unit: null,
      positions: Float64List.fromList(positions),
      corners: Uint32List.fromList(corners),
      parts: parts,
      skipped: 4,
      notes: const [ModelNote.trailing],
    );

    test('of a mesh has the bounds of the corners in use, exactly', () {
      final summary = ModelSummary.of(
        mesh(
          [-1e9, 0, 0, 1000000.1, 2, 3, 1000450.1, 602, 3, 1000000.1, 602, 183.3, 0, 0, 1e9],
          [1, 2, 3],
          parts: const [ModelPart(key: '0', name: 'Lid', firstTriangle: 0, triangles: 1)],
        ),
      );
      expect(summary.bounds, (min: point(1000000.1, 2, 3), max: point(1000450.1, 602, 183.3)));
      expect((summary.triangles, summary.skipped, summary.partCount), (1, 4, 1));
      expect(summary.toJson(), {
        'min': [1000000.1, 2, 3],
        'max': [1000450.1, 602, 183.3],
        'triangles': 1,
        'skipped': 4,
        'partCount': 1,
        'parts': [
          {'key': '0', 'name': 'Lid', 'triangles': 1},
        ],
        'notes': ['trailing'],
      });
      expect(ModelUnits.mm.size(summary.size!, ModelFileUnit.mm), '450 x 600 x 180.3 mm');
      expect(ModelSummary.of(mesh([], [])).bounds, isNull);
    });

    test('keeps 200 parts of 100 characters on one line, and the count of all', () {
      final summary = ModelSummary(
        parts: [for (var i = 0; i < 201; i++) (key: '$i', name: 'a\nb\u202e${'x' * 200}', triangles: i)],
      );
      final json = summary.toJson(), parts = json['parts']! as List<Object?>;
      expect((parts.length, json['partCount']), (200, 201));
      expect((parts.first! as Map)['name'], 'a b${'x' * 96}');
      final read = ModelSummary.read(json);
      expect((read.parts.length, read.partCount), (200, 201));
    });

    test('leaves out what can\'t be read of it', () {
      final summary = ModelSummary.read({
        'min': [0, 0, 1],
        'max': [1, 1, 0],
        'triangles': -1,
        'skipped': 1.5,
        'partCount': 0,
        'parts': [
          5,
          {'name': 'no key'},
          {'key': 'a', 'name': 5, 'triangles': 'x'},
        ],
        'notes': [1, 'later'],
      });
      expect((summary.bounds, summary.triangles, summary.skipped, summary.partCount), (null, 0, 0, 1));
      expect(summary.parts, [(key: 'a', name: '', triangles: 0)]);
      expect(summary.notes, ['later']);
      for (final bad in <Object?>[null, 5, <Object?>[]]) {
        expect(ModelSummary.read(bad).partCount, 0);
      }
      expect(
        ModelSummary.read({
          'parts': List.filled(300, {'key': 'a'}),
        }).parts,
        hasLength(200),
      );
    });
  });
}
