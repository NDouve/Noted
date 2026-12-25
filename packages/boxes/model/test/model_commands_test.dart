// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_data_support.dart';

void main() {
  final data = decoded(full());

  group('a new box from a file', () {
    NewModelFile file({
      ModelFormat format = ModelFormat.stl,
      ModelFileUnit unit = ModelFileUnit.cm,
      Map<String, Object?>? ref,
    }) => NewModelFile(
      file: ref ?? fileRef(),
      format: format,
      unit: unit,
      summary: ModelSummary(
        bounds: (min: point(0, 0, 0), max: point(45, 60, 18)),
        triangles: 12,
        parts: const [(key: '0', name: 'Lid', triangles: 12)],
      ),
    );

    test('has the file, its unit, the units to show, the summary and the picture', () {
      final outcome = ModelCommands.create(file(), units: ModelUnits.inch, picture: picture());
      final made = changed(ModelData.empty(ModelUnits.inch), outcome).data;
      expect(made.json, {
        'units': 'in',
        'file': fileRef(),
        'format': 'stl',
        'fileUnit': 'cm',
        'summary': {
          'min': [0, 0, 0],
          'max': [45, 60, 18],
          'triangles': 12,
          'skipped': 0,
          'partCount': 1,
          'parts': [
            {'key': '0', 'name': 'Lid', 'triangles': 12},
          ],
          'notes': <Object?>[],
        },
        'picture': picture().toJson(),
      });
      expect(made.look, ModelLook(fileHash: 'aa', view: null, hidden: const []));
    });

    test('may have no picture', () {
      final outcome = ModelCommands.create(file(format: ModelFormat.threeMf), units: ModelUnits.mm);
      expect((outcome as ModelChanged).data.json['format'], '3mf');
      expect(outcome.data.json.containsKey('picture'), isFalse);
    });

    test('is refused over another file, usable or not, and for no reference', () {
      expectRefused(data, ModelRefusalReason.hasFile, (c) => c.addFile(file()));
      expectRefused(decoded({'file': 5}), ModelRefusalReason.hasFile, (c) => c.addFile(file()));
      expect(after(decoded({'title': 'a', 'file': null}), (c) => c.addFile(file())).title, 'a');
      for (final ref in [
        <String, Object?>{},
        {'hash': 'aa'},
        {'hash': 'aa', 'file': ''},
        {'file': 'a.stl'},
      ]) {
        expectRefused(codec.create(), ModelRefusalReason.invalidFile, (c) => c.addFile(file(ref: ref)));
      }
    });
  });

  test('a title is one line of up to 200 characters, and an empty one goes', () {
    expect(after(data, (c) => c.setTitle('  Lid ')).title, 'Lid');
    expect(after(data, (c) => c.setTitle(' ')).json.containsKey('title'), isFalse);
    expect(after(data, (c) => c.setTitle('x' * 200)).title, hasLength(200));
    for (final bad in ['x' * 201, 'a\nb', 'a\u0000']) {
      expectRefused(data, ModelRefusalReason.invalidTitle, (c) => c.setTitle(bad));
    }
    expectUnchanged(data, (c) => c.setTitle('Case'));
    expectUnchanged(codec.create(), (c) => c.setTitle(''));
    expectUnchanged(decoded({'title': ''}), (c) => c.setTitle(''));
  });

  test('units', () {
    expect(after(data, (c) => c.setUnits(ModelUnits.inch)).units, ModelUnits.inch);
    expectUnchanged(data, (c) => c.setUnits(ModelUnits.mm));
    expectUnchanged(decoded(<String, Object?>{}), (c) => c.setUnits(ModelUnits.mm));
  });

  test('the file\'s unit is the user\'s for an STL only, and nothing else changes', () {
    final now = after(data, (c) => c.setFileUnit(ModelFileUnit.inch));
    expect(now.json, {...data.json, 'fileUnit': 'in'});
    expectUnchanged(data, (c) => c.setFileUnit(ModelFileUnit.mm));
    for (final format in ['3mf', 'step', null]) {
      expectRefused(
        decoded(full(more: {'format': format})),
        ModelRefusalReason.unitFromFile,
        (c) => c.setFileUnit(ModelFileUnit.inch),
      );
    }
  });

  test('background', () {
    expect(after(data, (c) => c.setBackground(ModelBackground.dark)).background, ModelBackground.dark);
    expect(after(data, (c) => c.setBackground(null)).json.containsKey('background'), isFalse);
    expectUnchanged(data, (c) => c.setBackground(ModelBackground.light));
  });

  group('the picture', () {
    final edits = <String, ModelOutcome Function(ModelCommands c, ModelPicture? picture)>{
      'keep view': (c, picture) => c.keepView(view(), picture: picture),
      'forget view': (c, picture) => c.forgetView(picture: picture),
      'hide': (c, picture) => c.setHidden(['0.0'], hidden: true, picture: picture),
      'show': (c, picture) => c.setHidden(['0.2'], hidden: false, picture: picture),
    };
    edits.forEach((name, run) {
      test('is the new one after an edit it shows, or none, in the same step: $name', () {
        expect(after(data, (c) => run(c, picture(5))).pictureBytes, png(mark: 5));
        expect(after(data, (c) => run(c, null)).json.containsKey('picture'), isFalse);
        // Again, nothing it shows changes: it stays, or is replaced.
        final now = after(data, (c) => run(c, picture(5)));
        expectUnchanged(now, (c) => run(c, null));
        expectUnchanged(now, (c) => run(c, picture(5)));
        expect(after(now, (c) => run(c, picture(6))).pictureBytes, png(mark: 6));
        // A box without one gets one with its next edit that makes one.
        final bare = after(data, (c) => run(c, null));
        expect(after(bare, (c) => run(c, picture(6))).pictureBytes, png(mark: 6));
      });
    });

    test('stays after an edit it doesn\'t show', () {
      for (final run in <Run>[
        (c) => c.setTitle('x'),
        (c) => c.setUnits(ModelUnits.inch),
        (c) => c.setFileUnit(ModelFileUnit.inch),
        (c) => c.setBackground(null),
        (c) => c.addMeasurement(point(0, 0, 0), point(1, 1, 1)),
        (c) => c.removeMeasurement('m1'),
        (c) => c.setLink(''),
      ]) {
        expect(after(data, run).pictureBytes, png());
      }
    });
  });

  test('a view is kept exactly, and forgotten whole', () {
    final kept = ModelView.tryOf(
      turn: const ModelTurn.stored(0.6, 0, 0, 0.8),
      center: point(0.1 + 0.2, 1 / 3, -1e-9),
      span: 1e7 / 3,
    )!;
    expect(reread(after(data, (c) => c.keepView(kept))).view, kept);
    expect(after(data, (c) => c.forgetView()).json.containsKey('view'), isFalse);
  });

  test('a view without a shape leaves none of the one before, and unknown keys stay', () {
    final one = decoded({
      'view': {...view().toJson(), 'aspect': 2.5, 'later': true},
    });
    final written = after(one, (c) => c.keepView(view(9))).json['view']! as Map;
    expect((written.containsKey('aspect'), written['later']), (false, true));
  });

  test('hide and show change only the parts named, in any order', () {
    expect(after(data, (c) => c.setHidden(['0.1', '0.2', '0.0'], hidden: true)).json['hidden'], [
      '0.2',
      7,
      'gone',
      '0.1',
      '0.0',
    ]);
    expect(after(data, (c) => c.setHidden(['0.2', 'x'], hidden: false)).json['hidden'], [7, 'gone']);
    final one = decoded({
      'hidden': ['a', 'b', 'a'],
    });
    expect(after(one, (c) => c.setHidden(['a'], hidden: false)).hidden, {'b'});
    expect(after(one, (c) => c.setHidden(one.hidden, hidden: false)).json, isEmpty);
    expectUnchanged(one, (c) => c.setHidden(['a'], hidden: true));
    expectUnchanged(one, (c) => c.setHidden(['x'], hidden: false));
    expectUnchanged(one, (c) => c.setHidden(const [], hidden: true));
  });

  test('a measurement keeps its points exactly and gets an id of its own', () {
    final taken = decoded({
      'measurements': [
        measurement('new1'),
        {'id': 'new2'},
      ],
    });
    final outcome = edit(taken).addMeasurement(point(0.1 + 0.2, 1e-17, 3), point(1 / 3, 0, -7));
    final change = changed(taken, outcome);
    expect(change.created, 'new3');
    final added = reread(change.data).measurements.last;
    expect((added.id, added.a, added.b), ('new3', point(0.1 + 0.2, 1e-17, 3), point(1 / 3, 0, -7)));
    expect(after(change.data, (c) => c.removeMeasurement('new3')), taken);
    for (final bad in [point(double.nan, 0, 0), point(0, double.infinity, 0)]) {
      expectRefused(data, ModelRefusalReason.invalidPoint, (c) => c.addMeasurement(bad, point(0, 0, 0)));
      expectRefused(data, ModelRefusalReason.invalidPoint, (c) => c.addMeasurement(point(0, 0, 0), bad));
    }
  });

  test('a link is a web address or a page, or refused with what to type', () {
    expect(after(data, (c) => c.setLink(' $pageLink ')).link!.pageId, pageId);
    expect(after(data, (c) => c.setLink('http://example.com')).link!.href, 'http://example.com');
    expect(after(data, (c) => c.setLink(' ')).json.containsKey('link'), isFalse);
    expectUnchanged(data, (c) => c.setLink('https://example.com/case'));
    expectUnchanged(codec.create(), (c) => c.setLink(''));
    expectUnchanged(decoded({'link': ''}), (c) => c.setLink(''));
    for (final bad in ['example.com', 'javascript:x', 'noted:box/$pageId', '$pageLink?x']) {
      final refused = expectRefused(data, ModelRefusalReason.invalidLink, (c) => c.setLink(bad));
      expect(refused.message, 'Type an address that starts with http:// or https://, or pick a page.');
    }
  });

  group('storing the file another way', () {
    test('keeps its other keys, by its hash', () {
      final embedded = after(data, (c) => c.storeFiles({'aa': (file: null, data: 'QUJD')}));
      expect(embedded.file, {'name': 'Case.stl', 'size': 100, 'hash': 'aa', 'later': 1, 'data': 'QUJD'});
      expect(after(embedded, (c) => c.storeFiles({'aa': (file: 'aa.stl', data: null)})).file!['file'], 'aa.stl');
      expect(embedded.pictureBytes, png());
      expect(embedded.isPictureCurrentFor(data.look), isTrue);
    });

    test('changes nothing for another hash or without a file', () {
      expectUnchanged(data, (c) => c.storeFiles({'bb': (file: 'bb.stl', data: null)}));
      expectUnchanged(codec.create(), (c) => c.storeFiles({'aa': (file: 'aa.stl', data: null)}));
      expectRefused(data, ModelRefusalReason.invalidFile, (c) => c.storeFiles({'aa': (file: null, data: null)}));
    });
  });
}
