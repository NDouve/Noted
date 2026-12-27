// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A part whose file calls it by a path keeps only the path's last segment.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/model/model_words.dart' show shownPartName;

import 'model_files.dart';

final List<(String, String)> _cases = [
  (r'C:\Users\someone\part.stl', 'part.stl'),
  ('c:/work/things/part.stl', 'part.stl'),
  ('/home/someone/cad/part.stl', 'part.stl'),
  ('/part.stl', 'part.stl'),
  (r'\\server\share\jobs\part.stl', 'part.stl'),
  ('file:///home/someone/part.stl', 'part.stl'),
  ('FILE:C:/Users/someone/part.stl', 'part.stl'),
  (r'~/cad/part.stl', 'part.stl'),
  (r'..\someone\part.stl', 'part.stl'),
  ('exported from C:\\Users\\someone\\part.stl', 'part.stl'),
  ('mesh of /home/someone/part.stl', 'part.stl'),
  (r'C:\Users\John Smith\my part.stl', 'my part.stl'),
  (r'Users\x\part.stl', 'part.stl'),
  for (final ending in ['3MF', 'step', 'stp', 'f3d', 'scad', 'obj', 'amf', 'iges', 'igs', 'SLDPRT', 'FCStd'])
    ('someone/things/part.$ending', 'part.$ending'),
  ('2024/projects/part.stl', 'part.stl'),
  ('12/projects/part.stl', 'part.stl'),
  // An inch mark makes no measure of a folder's name.
  ('1/4"/projects/part.stl', 'part.stl'),
  ('12 in/projects/part.stl', 'part.stl'),
  ('drawings in/3/part.stl', 'part.stl'),
  ('in/3/part.stl', 'part.stl'),
  (r'C:\1\4"\part.stl', 'part.stl'),
  ('/1/4in/part.stl', 'part.stl'),
  // A folder has nothing to show.
  ('C:\\Users\\someone\\', ''),
  // A drive, a server or a home folder after anything but a letter.
  (r'[C:\Users\bob\part.stl]', 'part.stl]'),
  (r'model:C:\Users\bob\part', 'part'),
  (r'1C:\Users\bob\part', 'part'),
  (r'<\\server\share\part>', 'part>'),
  ('(see:/Users/bob/part)', 'part)'),
  ('<//home/bob/part>', 'part>'),
  // No paths.
  ('M3: 8/10', 'M3: 8/10'),
  ('1/4 inch spacer.stl', '1/4 inch spacer.stl'),
  ('M3/M4 adapter.stl', 'M3/M4 adapter.stl'),
  ('1/4 x 1/2 spacer.stl', '1/4 x 1/2 spacer.stl'),
  ('M3/M4/M5 plate.stl', 'M3/M4/M5 plate.stl'),
  ('1/4"/3/8" reducer.stl', '1/4"/3/8" reducer.stl'),
  ('1/2"/3/4"/1" manifold.stl', '1/2"/3/4"/1" manifold.stl'),
  ('1/4" x 1/2"/3" spacer.stl', '1/4" x 1/2"/3" spacer.stl'),
  ('1/2in/3/4in adapter.stl', '1/2in/3/4in adapter.stl'),
  ('1-1/4 in/1/2 IN tee.stl', '1-1/4 in/1/2 IN tee.stl'),
  ('left/right.stl', 'left/right.stl'),
  ('1/4 inch', '1/4 inch'),
  ('A/B plate', 'A/B plate'),
  ('left / right', 'left / right'),
  ('profile: 20/20', 'profile: 20/20'),
  ('rev. 2/3', 'rev. 2/3'),
  ('Part 1', 'Part 1'),
  ('A/B part.stl holder', 'A/B part.stl holder'),
  ('lid.stl', 'lid.stl'),
];

/// [name] as an attribute of XML holds it.
String _inXml(String name) => name.replaceAll('"', '&quot;');

/// A part whose name leaves nothing is numbered.
String _part(String shown) => shown.isEmpty ? 'Part 1' : shown;

void main() {
  const limits = ModelLimits.desktop;

  test('a text STL\'s solid', () {
    for (final (name, shown) in _cases) {
      final mesh = readStl(bytesOf(textStl([(name, box(1, 1, 1))])), limits);
      expect(namesOf(mesh), [_part(shown)], reason: name);
    }
  });

  test('a path longer than a name may be still gives its last segment', () {
    final long = '/home/${'folder/' * 100}part.stl';
    expect(namesOf(readStl(bytesOf(textStl([(long, box(1, 1, 1))])), limits)), ['part.stl']);
  });

  // Timed, as the pattern's steps can't be counted: 40,000 took a minute when
  // each separator was gone on from to the end.
  test('a name of a great many folders is gone through once', () {
    final clock = Stopwatch()..start();
    for (final name in ['a/' * 40000, r'a\' * 40000, '/' * 40000, r'\\a' * 20000, '1/' * 40000, '1"/' * 40000, '1${' ' * 40000}/1/a', '.stl' * 20000]) {
      shownPartName(name);
      shownPartName('$name ');
      shownPartName('$name part');
      shownPartName('$name.stl');
    }
    expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
  });

  test('a 3MF object\'s name', () {
    for (final (name, shown) in _cases) {
      final mesh = readThreeMf(plainThreeMf([(_inXml(name), box(1, 1, 1))]), limits);
      expect(namesOf(mesh), [_part(shown)], reason: name);
    }
  });

  test('a name in a slicer\'s settings, of an object and of a volume', () {
    final model = modelXml(resources: objectXml(1, meshXml(box(1, 1, 1))), build: item(1));
    for (final (name, shown) in _cases.where((c) => c.$2.isNotEmpty)) {
      final bambu = threeMf(model, more: {'Metadata/model_settings.config': bambuSettings(1, _inXml(name), [])});
      expect(namesOf(readThreeMf(bambu, limits)), [shown], reason: 'object $name');
      final prusa = threeMf(
        model,
        more: {
          'Metadata/Slic3r_PE_model.config': prusaSettings(1, 'whole', [(0, 11, _inXml(name), 'ModelPart')]),
        },
      );
      expect(namesOf(readThreeMf(prusa, limits)).single, endsWith(shown), reason: 'volume $name');
      expect(namesOf(readThreeMf(prusa, limits)).single, isNot(contains('someone')), reason: 'volume $name');
    }
  });
}
