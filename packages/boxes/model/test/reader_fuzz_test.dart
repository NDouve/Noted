// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Random damage to small files: a reader gives a whole mesh or its own refusal,
// nothing else, and its work and memory stay within the size of the file.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;

import 'model_files.dart';

const int seed = 20261225;
const int rounds = 3000;

/// [bytes] with one to four bytes changed, often to a value at an edge, or cut.
Uint8List damage(Uint8List bytes, Random random) {
  if (random.nextInt(8) == 0) return Uint8List.fromList(Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length)));
  final copy = Uint8List.fromList(bytes);
  for (var i = random.nextInt(4); i >= 0; i--) {
    copy[random.nextInt(copy.length)] = switch (random.nextInt(6)) {
      0 => 0,
      1 => 0xFF,
      2 => 0x7F,
      3 => 0x80,
      _ => random.nextInt(256),
    };
  }
  return copy;
}

final RegExp _word = RegExp('[A-Za-z0-9_.:+-]+');

const List<String> _strange = ['-1', '0', '1e308', 'NaN', '4294967295', '99999999999999999999', '', 'xmlns', 'solid'];

/// [text] with one to three words exchanged, repeated, left out or replaced.
String swapWords(String text, Random random) {
  var out = text;
  for (var i = random.nextInt(3); i >= 0; i--) {
    final words = _word.allMatches(out).toList();
    if (words.isEmpty) return out;
    final a = words[random.nextInt(words.length)], b = words[random.nextInt(words.length)];
    out = switch (random.nextInt(4)) {
      0 when a.end <= b.start =>
        out.substring(0, a.start) + b[0]! + out.substring(a.end, b.start) + a[0]! + out.substring(b.end),
      1 => out.replaceRange(a.start, a.end, ''),
      2 => out.replaceRange(a.start, a.end, _strange[random.nextInt(_strange.length)]),
      _ => out.replaceRange(a.start, a.end, b[0]!),
    };
  }
  return out;
}

/// Reads damaged copies. Some must be refused and some must be read, or the
/// rounds show nothing. [make] gives a file, and the length of what is in it.
void fuzz(String name, ModelFormat format, (Uint8List, int) Function(Random) make) {
  test(name, () {
    final random = Random(seed);
    var refused = 0, whole = 0;
    for (var round = 0; round < rounds; round++) {
      final (bytes, length) = make(random);
      final meter = ModelReadMeter();
      try {
        final mesh = readModel(bytes, format, ModelLimits.desktop, meter: meter);
        whole++;
        expectWhole(mesh);
        // What is made of a mesh holds for any that a reader gives.
        final corners = snapCornersOf(mesh, sharpEdgesOf(mesh));
        final camera = ModelCamera.fit(boundsOf(mesh)!, width: 100, height: 100);
        pickPoint(mesh, camera, 50, 50);
        snapToCorner(mesh, corners, camera, 50, 50, radius: 24);
      } on ImportException catch (e) {
        refused++;
        expect(e.reason, isNot(endsWith('.')));
      } on Object catch (e, stack) {
        fail('seed $seed, round $round: $e\n$stack');
      }
      // The components of these files repeat a mesh a few times at most.
      expect(meter.steps, lessThan(4 * length + 100), reason: 'round $round');
      expect(meter.taken, lessThan(16 * length + 1000), reason: 'round $round');
    }
    expect(refused, greaterThan(rounds ~/ 20));
    expect(whole, greaterThan(rounds ~/ 200));
  });
}

void main() {
  final solids = [('Cube', box(10, 20, 30)), ('Prism', prism(3, 4, 5))];

  final binary = binaryStl([for (final (_, solid) in solids) ...solid]);
  fuzz('binary STL', ModelFormat.stl, (random) => (damage(binary, random), binary.length));

  final text = textStl(solids);
  fuzz('text STL, bytes', ModelFormat.stl, (random) => (damage(bytesOf(text), random), text.length));
  fuzz('text STL, words', ModelFormat.stl, (random) => (bytesOf(swapWords(text, random)), text.length));

  final model = modelXml(
    attributes: 'unit="millimeter" requiredextensions="p"',
    resources:
        objectXml(1, meshXml(prism(3, 4, 5)), name: 'Prism') +
        objectXml(
          2,
          components([component(1), component(1, transform: moveBy(5, 0, 0)), component(4, path: '/a.model')]),
        ),
    build: item(2, transform: '0 1 0 -1 0 0 0 0 1 5 5 5') + item(1),
  );
  final more = {
    'a.model': modelXml(resources: objectXml(4, meshXml(prism(1, 1, 1)))),
    'Metadata/model_settings.config': bambuSettings(2, 'Two', [(1, 'One', 'normal_part'), (4, 'x', 'modifier_part')]),
  };
  final length = model.length + [for (final part in more.values) part.length].reduce((a, b) => a + b);
  // Damage inside an entry almost always fails its checksum, so it is done
  // before the zip is made.
  fuzz('3MF, bytes of its parts', ModelFormat.threeMf, (random) {
    final entries = [('3D/3dmodel.model', model), for (final MapEntry(:key, :value) in more.entries) (key, value)];
    final hit = random.nextInt(entries.length);
    return (
      buildZip([
        for (final (i, (name, text)) in entries.indexed)
          (name, i == hit ? damage(bytesOf(text), random) : bytesOf(text)),
      ], deflate: false),
      length,
    );
  });
  fuzz('3MF, words', ModelFormat.threeMf, (random) => (threeMf(swapWords(model, random), more: more), length));
  fuzz('3MF, words of its relationships', ModelFormat.threeMf, (random) {
    final rels = swapWords(relationships('/3D/3dmodel.model'), random);
    return (threeMf(model, more: more, rels: rels), length);
  });
  final prusa = prusaSettings(1, 'Prism', [(0, 3, 'a', 'ModelPart'), (4, 5, 'b', 'ParameterModifier')]);
  fuzz('3MF, words of PrusaSlicer’s settings', ModelFormat.threeMf, (random) {
    final settings = {...more, 'Metadata/Slic3r_PE_model.config': swapWords(prusa, random)};
    // Settings alone never refuse a file, so now and then its model is hit.
    final text = random.nextInt(4) == 0 ? swapWords(model, random) : model;
    return (threeMf(text, more: settings), length);
  });
  final miniz = minizZip([
    ('3D/3dmodel.model', bytesOf(model)),
    for (final MapEntry(:key, :value) in more.entries) (key, bytesOf(value)),
  ], zip64: true);
  fuzz('3MF, bytes of a zip64’s records', ModelFormat.threeMf, (random) {
    // The central directory and what follows: the last 500 bytes or so.
    final from = miniz.length - 500;
    final tail = damage(Uint8List.sublistView(miniz, from), random);
    return (Uint8List.fromList([...miniz.sublist(0, from), ...tail]), length);
  });
  final whole = threeMf(model, more: more, deflate: false);
  fuzz('3MF, bytes of the zip', ModelFormat.threeMf, (random) => (damage(whole, random), whole.length));
}
