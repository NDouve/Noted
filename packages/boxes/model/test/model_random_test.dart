// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_data_support.dart';

/// Random edits, some of them on what can't be used or isn't there.
final class RandomEdits {
  RandomEdits(int seed) : random = Random(seed);

  final Random random;
  int _ids = 0;

  T pick<T>(List<T> from) => from[random.nextInt(from.length)];

  ModelData start() => switch (random.nextInt(5)) {
    0 => codec.create(),
    // Close to a cap, and over one.
    1 => decoded(
      full(
        more: {
          'measurements': [for (var i = 0; i < 197 + random.nextInt(8); i++) measurement('s$i')],
        },
      ),
    ),
    2 => decoded(full(more: {'format': '3mf', 'units': 5, 'view': 'x', 'picture': 5, 'hidden': 'x'})),
    3 => decoded(full(more: {'measurements': 5, 'link': 'x', 'file': embeddedRef('QUJD')})),
    _ => decoded(
      full(
        more: {
          'measurements': [measurement('m1'), 5, measurement('m1'), measurement('m2')],
        },
      ),
    ),
  };

  ModelPicture? newPicture() => random.nextInt(3) == 0 ? null : picture(1 + _ids++ % 255);

  double number() => pick([0, 1, -2.5, 1 / 3, 1e9, double.nan]);

  /// A random edit and its name.
  (String, ModelOutcome) next(ModelData data) {
    final commands = ModelCommands(data, newId: () => 'id${_ids++}');
    final keys = [for (var i = 0; i <= random.nextInt(3); i++) '0.${random.nextInt(4)}'];
    switch (random.nextInt(13)) {
      case 0:
        return ('title', commands.setTitle(pick(['', 'Lid', 'a\nb', 'x' * 201, '漢字 ${random.nextInt(9)}'])));
      case 1:
        return ('units', commands.setUnits(pick(ModelUnits.values)));
      case 2:
        return ('file unit', commands.setFileUnit(pick(ModelFileUnit.values)));
      case 3:
        return ('keep view', commands.keepView(view(random.nextInt(3) / 3), picture: newPicture()));
      case 4:
        return ('forget view', commands.forgetView(picture: newPicture()));
      case 5:
        return ('hide', commands.setHidden(keys, hidden: true, picture: newPicture()));
      case 6:
        return ('show', commands.setHidden(keys, hidden: false, picture: newPicture()));
      case 7:
        return ('background', commands.setBackground(pick([null, ...ModelBackground.values])));
      case 8:
        return ('measure', commands.addMeasurement(point(number(), number(), number()), point(number(), 0, 0)));
      case 9:
        final id = pick([...data.measurements.map((measurement) => measurement.id), 'gone']);
        return ('remove a measurement', commands.removeMeasurement(id));
      case 10:
        if (data.problems.isNotEmpty && random.nextBool()) {
          return ('remove a problem', commands.removeProblem(pick(data.problems), picture: newPicture()));
        }
        return ('remove an entry', commands.removeEntry(pick([null, 0, 1, 2])));
      case 11:
        return ('link', commands.setLink(pick(['', pageLink, 'https://example.com', 'x', 'noted:box/$pageId'])));
      default:
        if (data.json['file'] == null) {
          final file = NewModelFile(
            file: fileRef(),
            format: pick(ModelFormat.values),
            unit: pick(ModelFileUnit.values),
            summary: ModelSummary(triangles: 1),
          );
          return ('add the file', commands.addFile(file, picture: newPicture()));
        }
        return (
          'store the file',
          commands.storeFiles({
            'aa': pick([(file: null, data: 'QUJD'), (file: 'aa.stl', data: null)]),
          }),
        );
    }
  }
}

void main() {
  test('random edits: valid or refused, never with a stale picture, and undone and redone to the byte', () {
    final accepted = <String, int>{}, refusals = <ModelRefusalReason>{};
    for (var seed = 0; seed < 80; seed++) {
      final edits = RandomEdits(seed);
      var data = edits.start();
      final history = <(String, String, ModelChanged)>[];
      for (var step = 0; step < 60; step++) {
        final bytes = encoded(data), over = data.overCap;
        final (name, outcome) = edits.next(data);
        final reason = 'seed $seed, step $step: $name';
        expect(encoded(data), bytes, reason: reason);
        if (outcome is ModelRefused) refusals.add(outcome.reason);
        if (outcome is! ModelChanged) continue;
        accepted.update(name, (count) => count + 1, ifAbsent: () => 1);
        try {
          checkChange(data, outcome);
        } on TestFailure catch (failure) {
          fail('$reason: ${failure.message}');
        }
        if (over == null) {
          expect(outcome.data.overCap, isNull, reason: reason);
        } else if (name != 'store the file' || outcome.data.file!.containsKey('data')) {
          // A move to the folder is always taken.
          expect(outcome.data.totalBytes, lessThan(data.totalBytes), reason: reason);
        }
        final hasOldPicture =
            data.json['picture'] != null &&
            jsonEncode(outcome.data.json['picture']) == jsonEncode(data.json['picture']);
        // Each picture given is another one.
        if (hasOldPicture) expect(outcome.data.isPictureCurrentFor(data.look), isTrue, reason: reason);
        history.add((bytes, encoded(outcome.data), outcome));
        // Now and then the box is read again, as the host does.
        data = edits.random.nextInt(3) == 0 ? reread(outcome.data) : outcome.data;
      }
      final redos = <(String, ModelSwap)>[];
      for (final (bytes, changedBytes, change) in history.reversed) {
        final (undone, redo) = change.undo!.applyTo(data);
        expect(encoded(undone), bytes, reason: 'seed $seed, undone from the last edit on');
        redos.add((changedBytes, redo));
        data = undone;
      }
      for (final (bytes, redo) in redos.reversed) {
        data = redo.applyTo(data).$1;
        expect(encoded(data), bytes, reason: 'seed $seed, redone');
      }
    }
    // The run did reach what it is for.
    expect(accepted.values.fold<int>(0, (sum, count) => sum + count), greaterThan(1600), reason: '$accepted');
    expect(accepted, hasLength(15), reason: '$accepted');
    expect(refusals, hasLength(greaterThanOrEqualTo(8)), reason: '$refusals');
  });
}
