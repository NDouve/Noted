// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Which tiles count as on the screen, and when listeners are told.

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/src/ui/imagery_address.dart';
import 'package:noted_box_map/src/ui/imagery_status.dart';
import 'package:noted_box_map/src/ui/imagery_tiles.dart' show ImageryView;

void main() {
  const size = Size(256, 256);
  ImageryView view(double longitude, {double latitude = 0, double zoom = 10}) =>
      ImageryView.of(longitude: longitude, latitude: latitude, zoom: zoom, size: size)!;

  test('only a tile that reaches the view counts, round the world too', () {
    final status = ImageryStatus();
    addTearDown(status.dispose);
    // North west of the middle of the world, and the last column of its row.
    status.add(TileAddress.at(10, 511, 511)!).arrived();
    status.add(TileAddress.at(10, 511, 1023)!).arrived();
    expect(status.phaseOf(view(0), size), ImageryPhase.shown);
    expect(status.phaseOf(view(-180), size), ImageryPhase.shown);
    expect(status.phaseOf(view(10), size), ImageryPhase.none);
    expect(status.phaseOf(view(0, latitude: 10), size), ImageryPhase.none);
  });

  test('listeners are told once when the phase changes, not for each tile', () async {
    final status = ImageryStatus();
    addTearDown(status.dispose);
    var told = 0;
    status.addListener(() => told++);
    expect(status.read(view(0), size), ImageryPhase.none);
    final marks = [for (final column in [511, 512]) status.add(TileAddress.at(10, 511, column)!)];
    await null;
    expect(told, 1);
    marks.first.failed(isAbsent: false);
    await null;
    expect(told, 1, reason: 'still loading');
    marks.last.failed(isAbsent: false);
    await null;
    expect(told, 2);
    for (final mark in marks) {
      mark.gone();
    }
    await null;
    expect(told, 3);
  });
}
