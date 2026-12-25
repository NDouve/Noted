// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/model/json_value.dart' show debugLongCompared;
import 'package:noted_core/noted_core.dart';

import 'model_data_support.dart';

void main() {
  test('the codec', () {
    final data = codec.create();
    expect(encoded(data), '{"units":"mm"}');
    expect(codec.isEmpty(data), isFalse);
    expect((codec.typeId, codec.dataVersion, codec.sizing), ('noted.model', 1, BoxSizing.fixed));
    expect(codec.permissions, {const BoxPermission('attachments')});
  });

  test('what is absent is the default, and a box without a file is read', () {
    final data = decoded(<String, Object?>{});
    expect((data.file, data.fileHash, data.fileName, data.format, data.fileUnit), (null, null, '', null, null));
    expect((data.title, data.units, data.background, data.view), ('', ModelUnits.mm, null, null));
    expect((data.picture, data.pictureBytes, data.link, data.linkText), (null, null, null, ''));
    expect(data.hidden.isEmpty && data.measurements.isEmpty && data.problems.isEmpty, isTrue);
    expect((data.summary.bounds, data.summary.partCount), (null, 0));
  });

  test('every value of a full box', () {
    final data = decoded(full());
    expect((data.title, data.units, data.background), ('Case', ModelUnits.mm, ModelBackground.light));
    expect((data.fileHash, data.fileName, data.format), ('aa', 'Case.stl', ModelFormat.stl));
    expect(data.fileUnit, ModelFileUnit.mm);
    expect(data.hidden, {'0.2', 'gone'});
    expect(data.view!.center, point(225.123456789012, 300, 90));
    expect([for (final m in data.measurements) (m.id, m.distance)], [('m1', 450.0), ('m2', 450.0)]);
    expect(data.link!.href, 'https://example.com/case');
    expect(data.summary.size, point(450, 600, 180));
    expect(data.summary.notes, ['support', 'later']);
    expect((data.picture!.width, data.picture!.height), (48, 36));
  });

  test('a full box round trips to the byte, unknown keys at every level in place', () {
    expect(encoded(decoded(full())), jsonEncode(full()));
  });

  /// Every edit there is, each with the top-level keys it may change.
  final edits = <String, (Set<String>, Run)>{
    'title': ({'title'}, (c) => c.setTitle('x')),
    'units': ({'units'}, (c) => c.setUnits(ModelUnits.inch)),
    'file unit': ({'fileUnit'}, (c) => c.setFileUnit(ModelFileUnit.foot)),
    'keep view': ({'view', 'picture'}, (c) => c.keepView(view(), picture: picture(1))),
    'forget view': ({'view', 'picture'}, (c) => c.forgetView(picture: picture(1))),
    'hide': ({'hidden', 'picture'}, (c) => c.setHidden(['0.0'], hidden: true, picture: picture(1))),
    'show': ({'hidden', 'picture'}, (c) => c.setHidden(['0.2'], hidden: false, picture: picture(1))),
    'background': ({'background'}, (c) => c.setBackground(ModelBackground.dark)),
    'add a measurement': ({'measurements'}, (c) => c.addMeasurement(point(0, 0, 0), point(1, 2, 3))),
    'remove a measurement': ({'measurements'}, (c) => c.removeMeasurement('m1')),
    'remove an entry': ({'measurements'}, (c) => c.removeEntry(1)),
    'link': ({'link'}, (c) => c.setLink(pageLink)),
    'store the file': ({'file'}, (c) => c.storeFiles({'aa': (file: null, data: 'QUJD')})),
  };
  for (final MapEntry(key: name, value: (keys, run)) in edits.entries) {
    test('an edit leaves every other key and its unknown ones, and is undone: $name', () {
      final before = decoded(full()), data = after(before, run);
      expect(data.json.keys.toList(), before.json.keys.where(data.json.containsKey).toList(), reason: 'the order');
      for (final key in before.json.keys.toSet().difference(keys)) {
        expect(jsonEncode(data.json[key]), jsonEncode(before.json[key]), reason: key);
      }
      for (final key in keys.intersection({'view', 'file', 'picture'})) {
        if (data.json[key] case final Map<String, Object?> object) {
          final unknown = key == 'view' ? 'tilt' : 'later';
          expect(object[unknown], 1, reason: '$key keeps its unknown key');
        }
      }
      if (keys.contains('hidden')) expect(data.json['hidden'], contains(7));
      if (name == 'remove a measurement') expect(data.json['measurements'], [5, measurement('m2')]);
      if (name == 'add a measurement') {
        expect((data.json['measurements']! as List).take(3), full()['measurements']);
      }
    });
  }

  group('what this version can\'t read is absent, and stays until it is set:', () {
    /// [key] stored as each of [values]: the box shows [expected], another
    /// edit leaves it, and each of [sets] writes over it.
    void check(
      String key,
      List<Object?> values,
      Object? Function(ModelData data) shown,
      Object? expected,
      Map<Run, Object?> sets,
    ) {
      test(key, () {
        for (final value in values) {
          final json = full(more: {key: value}), data = decoded(json);
          expect(shown(data), expected, reason: '$value');
          expect(encoded(data), jsonEncode(json));
          expect(codec.snapshotText(data), isNotEmpty);
          final other = after(data, (c) => c.addMeasurement(point(0, 0, 0), point(1, 1, 1)));
          expect(jsonEncode(other.json[key]), jsonEncode(value));
          sets.forEach((set, written) {
            final now = after(data, set);
            expect(now.json[key], written, reason: '$value');
            expect(now.json.containsKey(key), written != null);
          });
        }
      });
    }

    check('title', [5, null], (data) => data.title, '', {(c) => c.setTitle('Lid'): 'Lid', (c) => c.setTitle(''): null});
    check(
      'units',
      ['furlong', 5, null],
      (data) => data.units,
      ModelUnits.mm,
      {(c) => c.setUnits(ModelUnits.inch): 'in', (c) => c.setUnits(ModelUnits.mm): 'mm'},
    );
    check(
      'background',
      ['pink', 5, null],
      (data) => data.background,
      null,
      {(c) => c.setBackground(ModelBackground.dark): 'dark', (c) => c.setBackground(null): null},
    );
    check(
      'view',
      ['x', <Object?>[], null, <String, Object?>{}],
      (data) => data.view,
      null,
      {(c) => c.keepView(view()): view().toJson(), (c) => c.forgetView(): null},
    );
    check(
      'picture',
      [5, null, 'x', <String, Object?>{}],
      (data) => data.picture,
      null,
      {(c) => c.forgetView(): null, (c) => c.forgetView(picture: picture(3)): picture(3).toJson()},
    );
    check('fileUnit', ['yard', 5, null], (data) => data.fileUnit, null, {(c) => c.setFileUnit(ModelFileUnit.mm): 'mm'});
    check('format', ['step', 5, null], (data) => data.format, null, const {});
    check('summary', [5, null, 'x'], (data) => data.summary.triangles, 0, const {});
    check(
      'link',
      [5, null],
      (data) => data.link,
      null,
      {(c) => c.setLink(pageLink): pageLink, (c) => c.setLink(''): null},
    );
    check(
      'link',
      ['javascript:x', 'noted:box/$pageId'],
      (data) => data.link,
      null,
      {(c) => c.setLink(' https://example.com '): 'https://example.com', (c) => c.setLink(' '): null},
    );
    check(
      'file',
      [
        null,
        5,
        <String, Object?>{},
        {...fileRef()}..remove('hash'),
        {...fileRef()}..remove('file'),
        {...fileRef(), 'file': ''},
      ],
      (data) => (data.file, data.fileHash),
      (null, null),
      const {},
    );
  });

  group('a measurement this version can\'t use', () {
    final bad = <(String, Object?, ModelUnusableReason)>[
      ('null', null, ModelUnusableReason.notAnObject),
      ('a number', 7, ModelUnusableReason.notAnObject),
      ('no id', {...measurement('x')}..remove('id'), ModelUnusableReason.noId),
      ('an empty id', measurement(''), ModelUnusableReason.noId),
      ('a number for an id', {...measurement('x'), 'id': 5}, ModelUnusableReason.noId),
      ('a repeated id', measurement('first'), ModelUnusableReason.repeatedId),
      ('no point', {...measurement('x')}..remove('a'), ModelUnusableReason.badValue),
      ('a flat point', measurement('x', [1, 2]), ModelUnusableReason.badValue),
      ('a text', measurement('x', [1, 2, '3']), ModelUnusableReason.badValue),
    ];
    for (final (name, json, reason) in bad) {
      test('is kept in its place, isn\'t shown and can be removed: $name', () {
        final data = decoded(
          full(
            more: {
              'measurements': [measurement('first'), json, measurement('last')],
            },
          ),
        );
        expect([for (final m in data.measurements) m.id], ['first', 'last']);
        expect(data.problems, [(index: 1, reason: reason)]);
        final other = after(data, (c) => c.addMeasurement(point(0, 0, 0), point(1, 1, 1)));
        expect(jsonEncode((other.json['measurements']! as List)[1]), jsonEncode(json));
        final gone = after(data, (c) => c.removeEntry(1));
        expect(gone.json['measurements'], [measurement('first'), measurement('last')]);
        expect(gone.problems, isEmpty);
      });
    }

    test('that repeats an id keeps the first from going before it', () {
      final data = decoded(
        full(
          more: {
            'measurements': [
              measurement('a'),
              measurement('a', [1, 1, 1]),
            ],
          },
        ),
      );
      expectRefused(data, ModelRefusalReason.repeatedId, (c) => c.removeMeasurement('a'));
      final repaired = after(data, (c) => c.removeEntry(1));
      expect(after(repaired, (c) => c.removeMeasurement('a')).json.containsKey('measurements'), isFalse);
    });

    test('isn\'t found by its id, and a usable one isn\'t removed as one', () {
      final data = decoded(
        full(
          more: {
            'measurements': [
              {'id': 'broken'},
              measurement('m'),
            ],
          },
        ),
      );
      expectRefused(data, ModelRefusalReason.unusableEntry, (c) => c.removeMeasurement('broken'));
      expectRefused(data, ModelRefusalReason.notFound, (c) => c.removeMeasurement('gone'));
      for (final index in [1, 2, -1, null]) {
        expectRefused(data, ModelRefusalReason.notFound, (c) => c.removeEntry(index));
      }
    });

    test('measurements that aren\'t a list are one problem, kept until removed', () {
      for (final value in <Object?>[
        5,
        null,
        {'a': 1},
      ]) {
        final data = decoded(full(more: {'measurements': value}));
        expect(data.problems, [(index: null, reason: ModelUnusableReason.notAList)]);
        expectRefused(data, ModelRefusalReason.unusableList, (c) => c.addMeasurement(point(0, 0, 0), point(1, 1, 1)));
        expect(jsonEncode(after(data, (c) => c.setTitle('x')).json['measurements']), jsonEncode(value));
        final gone = after(data, (c) => c.removeEntry(null));
        expect((gone.json.containsKey('measurements'), gone.problems.length), (false, 0));
      }
    });
  });

  test('hidden parts that aren\'t a list are a problem, kept until removed', () {
    for (final value in <Object?>[
      5,
      null,
      'x',
      {'a': 1},
    ]) {
      final json = full(more: {'hidden': value}), data = decoded(json);
      const problem = (index: null, reason: ModelUnusableReason.hiddenNotAList);
      expect((data.hidden.length, data.problems.first, data.problems.length), (0, problem, 2));
      expect(encoded(data), jsonEncode(json));
      for (final hidden in [true, false]) {
        final refused = expectRefused(
          data,
          ModelRefusalReason.unusableHidden,
          (c) => c.setHidden(['a'], hidden: hidden, picture: picture(1)),
        );
        expect(refused.message, 'The list of hidden parts needs repair. Delete it first.');
      }
      expect(jsonEncode(after(data, (c) => c.setTitle('x')).json['hidden']), jsonEncode(value));
      final gone = after(data, (c) => c.removeProblem(problem, picture: picture(1)));
      expect((gone.json.containsKey('hidden'), gone.problems.length), (false, 1));
      expect(gone.pictureBytes, png(mark: 1));
      expect(after(data, (c) => c.removeHidden()).json.containsKey('picture'), isFalse);
      expect(after(gone, (c) => c.setHidden(['a'], hidden: true)).hidden, {'a'});
      // The other problem is still removed by its own place.
      expect(after(gone, (c) => c.removeProblem(gone.problems.single)).problems, isEmpty);
    }
    expectRefused(decoded(full()), ModelRefusalReason.notFound, (c) => c.removeHidden());
  });

  test('a box is saved with the picture as its snapshot, and without it when the data has none', () {
    BoxRecord saved(ModelData data) => commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, data);
    expect(createBox(codec, const Bounds(0, 0, 100, 50)).rawPicture, isNull);
    final data = decoded(full()), box = saved(data);
    expect(box.noted['picture']?.decode(), base64Encode(png()));
    expect(decodeBoxPicture(box.rawPicture), png());
    final bare = after(data, (c) => c.forgetView());
    expect(commitBox(box, codec, bare).noted['picture'], isNull);
    expect(saved(decoded(full(more: {'picture': 5}))).noted['picture'], isNull);
  });

  test('folderFiles has the file, also one nested deeper or of an entry that can\'t be used', () {
    expect(codec.folderFiles(decoded(full())), ['aa.stl']);
    expect(codec.folderFiles(decoded(full(more: {'file': embeddedRef('QUJD')}))), isEmpty);
    expect(
      codec.folderFiles(
        decoded({
          'file': {
            'file': 'a.stl',
            'extra': [
              {'file': 'b.stl'},
              {'file': 'a.stl'},
              {'file': ''},
              {'file': 5},
            ],
          },
        }),
      ),
      ['a.stl', 'b.stl'],
    );
    expect(codec.folderFiles(codec.create()), isEmpty);
  });

  group('decode', () {
    test('refuses only what isn\'t an object', () {
      for (final bad in <Object?>[null, 5, 'x', <Object?>[], true]) {
        expect(() => codec.decode(bad, 1), throwsFormatException);
      }
    });

    test('refuses what is nested too deep, and an edit never makes that', () {
      Object? nested(int depth) => depth == 0 ? 1 : [nested(depth - 1)];
      expect(() => codec.decode({'later': nested(100)}, 1), throwsFormatException);
      final deep = {...fileRef(), 'later': nested(98)};
      NewModelFile file(Map<String, Object?> ref) =>
          NewModelFile(file: ref, format: ModelFormat.stl, unit: ModelFileUnit.mm, summary: ModelSummary());
      expect(after(codec.create(), (c) => c.addFile(file(deep))).file, isNotNull);
      expectRefused(
        codec.create(),
        ModelRefusalReason.invalidFile,
        (c) => c.addFile(file({...deep, 'later': nested(99)})),
      );
    });

    test('of any type anywhere keeps its bytes', () {
      const values = <Object?>[
        null,
        true,
        -1,
        1e300,
        'x',
        <Object?>[],
        <String, Object?>{},
        [null],
      ];
      final root = jsonDecode(jsonEncode(full())) as Map<String, Object?>;
      var kept = 0;
      void inside(Object? node) {
        final children = switch (node) {
          final Map<String, Object?> map => {...map},
          final List<Object?> list => list.asMap(),
          _ => const <Object, Object?>{},
        };
        for (final MapEntry(:key, value: child) in {...children}.entries) {
          void put(Object? value) =>
              node is List<Object?> ? node[key as int] = value : (node! as Map<String, Object?>)[key as String] = value;
          for (final value in values) {
            put(value);
            final text = jsonEncode(root), data = codec.decode(jsonDecode(text), 1);
            expect(encoded(data), text);
            expect(data.totalBytes, utf8.encode(text).length);
            codec.snapshotText(data);
            codec.folderFiles(data);
            (data.look, data.picture, data.link, data.problems, data.overCap);
            kept++;
          }
          put(child);
          inside(child);
        }
      }

      inside(root);
      expect(jsonEncode(root), jsonEncode(full()));
      expect(kept, greaterThan(500));
    });
  });

  group('a number JSON can\'t write', () {
    ModelData stored(String text) => codec.decode(jsonDecode(text), 1);

    test('keeps the box from being saved or edited until its entry is removed', () {
      final good = jsonEncode(measurement('m')), repeat = jsonEncode(measurement('u'));
      final data = stored(
        '{"measurements":[{"id":"u","a":[0,0,0],"b":[1,1,1],"x":1e999},$good,'
        '{"id":"b","a":[1e999,0,0],"b":[0,0,0]},$repeat]}',
      );
      expect([for (final m in data.measurements) m.id], ['u', 'm']);
      expect((data.unwritableCount, data.isWritable), (2, false));
      expect(() => codec.encode(data), throwsA(isA<JsonUnsupportedObjectError>()));
      expect(codec.snapshotText(data), contains('Measurements: 2'));
      final refused = edit(data).removeMeasurement('m') as ModelRefused;
      expect(refused.reason, ModelRefusalReason.unwritable);
      expect(refused.message, '2 measurements in this model can\'t be saved. Remove them first.');

      final change = edit(data).removeUnwritable() as ModelChanged;
      expect(change.undo, isNull);
      expect(change.note, '2 measurements in this model that couldn\'t be saved were removed. This can\'t be undone.');
      // The entry that repeated the id is usable now.
      expect(encoded(change.data), '{"measurements":[$good,$repeat]}');
      expect(change.data.problems, isEmpty);
      expect(edit(change.data).removeUnwritable(), isA<ModelUnchanged>());
    });

    test('outside the measurements can\'t be removed', () {
      for (final text in ['{"later":[1e999]}', '{"view":{"span":1e999}}', '{"measurements":1e999}']) {
        final data = stored(text);
        expect(() => codec.encode(data), throwsA(isA<JsonUnsupportedObjectError>()));
        for (final outcome in [edit(data).removeUnwritable(), edit(data).setTitle('x')]) {
          expect((outcome as ModelRefused).message, contains('outside its measurements'));
        }
      }
    });

    test('in a new file is refused', () {
      final file = NewModelFile(
        file: {...fileRef(), 'size': double.infinity},
        format: ModelFormat.stl,
        unit: ModelFileUnit.mm,
        summary: ModelSummary(),
      );
      expectRefused(codec.create(), ModelRefusalReason.unwritable, (c) => c.addFile(file));
    });
  });

  test('two boxes are equal by value, an embedded file compared last', () {
    ModelData withData(String data, [String title = 'a']) => decoded({'file': embeddedRef(data), 'title': title});
    final big = 'A' * 1000000, data = withData(big);
    debugLongCompared = 0;
    expect(data == withData(big, 'b'), isFalse);
    expect(debugLongCompared, 0);
    expect(data == withData('${big.substring(1)}B'), isFalse);
    expect(data == withData(big), isTrue);
    expect(debugLongCompared, 2000000);
    expect(data.hashCode, withData(big).hashCode);
    final json = full();
    expect(decoded(json), decoded({for (final key in json.keys.toList().reversed) key: json[key]}));
  });

  test('a swap changes nothing in a box that holds something else', () {
    final data = decoded(full()), other = decoded(full(more: {'title': 'Other'}));
    final change = edit(data).setTitle('x') as ModelChanged;
    final (same, swap) = change.undo!.applyTo(other);
    expect(same, other);
    expect(swap.applyTo(other).$1, other);
  });

  test('two different edits of one model are a conflict', () {
    final base = decoded(full());
    final mine = after(base, (c) => c.setTitle('Mine')), theirs = after(base, (c) => c.setUnits(ModelUnits.inch));
    expect(codec.merge(base, mine, theirs), isA<Conflicted<ModelData>>());
  });
}
