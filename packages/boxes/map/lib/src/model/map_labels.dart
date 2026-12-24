// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'map_camera.dart';
import 'map_features.dart';
import 'map_limits.dart' show wellFormed;
import 'map_scene.dart';
import 'map_text.dart' show cutText;

/// The most labels of one picture.
const int mapMostLabels = 300;

/// The most texts that are tried: where most don't fit, the rest aren't.
const int mapLabelTries = 1500;

/// The most empty values that are read on the way. They cost little, and are
/// counted apart, so that features without a value don't take the labels from
/// those with one.
const int mapLabelEmptyTries = 20000;

/// The most characters of a label.
const int mapLabelLength = 40;

const int _measureCost = 200;

/// An area narrower and lower than this on the view gets no label.
const double _leastArea = 12;

/// A label and the middle of where it goes, in logical pixels of the view.
typedef MapLabel = ({String text, double x, double y, double width, double height});

/// Places the labels of the features in view, the topmost layer's first, none
/// over another, in as many steps as it takes.
final class MapLabelJob {
  MapLabelJob(this.camera, this.layers, this.measure, {this.marginX = 0, this.marginY = 0}) {
    _work = _walk().iterator;
  }

  final MapCamera camera;
  final List<MapSceneLayer> layers;
  final ({double width, double height}) Function(String text) measure;
  final double marginX;
  final double marginY;

  final List<MapLabel> placed = [];

  /// Values read from the layers, for the tests that count work.
  int decoded = 0;

  /// Whether a feature in view went without a label for want of room.
  bool get isLeftOut => _leftOut;
  bool _leftOut = false;
  int _empty = 0;

  late final Iterator<int> _work;
  bool _done = false;

  bool step(int budget) {
    var spent = 0;
    while (!_done && spent < budget) {
      if (!_work.moveNext()) {
        _done = true;
      } else {
        spent += _work.current;
      }
    }
    return _done;
  }

  Iterable<int> _walk() sync* {
    if (camera.isEmpty) return;
    final scale = camera.scale;
    final halfW = camera.width / 2 + marginX, halfH = camera.height / 2 + marginY;
    for (final layer in layers.reversed) {
      final field = layer.labelField, prepared = layer.prepared;
      if (field < 0) continue;
      final found = prepared.index.query(
        camera.centerX - halfW / scale,
        camera.centerY - halfH / scale,
        camera.centerX + halfW / scale,
        camera.centerY + halfH / scale,
      );
      final boxes = prepared.boxes, level = prepared.levelFor(camera.zoom), world = prepared.world;
      for (final f in found) {
        if (placed.length >= mapMostLabels || decoded - _empty >= mapLabelTries || _empty >= mapLabelEmptyTries) {
          _leftOut = true;
          return;
        }
        // Looking for room takes longer the more there are.
        yield 1 + placed.length ~/ 32;
        final kind = prepared.features.kindOf(f);
        double x, y;
        if (kind == MapFeatureKind.polygon) {
          final width = (boxes[4 * f + 2] - boxes[4 * f]) * scale,
              height = (boxes[4 * f + 3] - boxes[4 * f + 1]) * scale;
          if (math.max(width, height) < _leastArea) continue;
          x = (boxes[4 * f] + boxes[4 * f + 2]) / 2;
          y = (boxes[4 * f + 1] + boxes[4 * f + 3]) / 2;
        } else {
          final part = level.featureParts[f];
          if (part >= level.featureParts[f + 1]) continue;
          final start = level.partStarts[part];
          final v = level.vertexAt(
            kind == MapFeatureKind.line ? start + (level.partStarts[part + 1] - start) ~/ 2 : start,
          );
          x = world[2 * v];
          y = world[2 * v + 1];
        }
        final at = camera.screenOfWorld(x, y);
        final middle = kind == MapFeatureKind.point ? (x: at.x, y: at.y + 14) : at;
        if (at.x < -marginX || at.x > camera.width + marginX) continue;
        if (at.y < -marginY || at.y > camera.height + marginY) continue;
        // Under one already: its text isn't even read.
        if (_isTaken(middle.x, middle.y, 0, 0)) {
          _leftOut = true;
          continue;
        }
        decoded++;
        final text = mapLabelText(prepared.features.values.valueOf(f, field));
        if (text.isEmpty) {
          _empty++;
          yield 4;
          continue;
        }
        final size = measure(text);
        // Measuring a text costs as much as drawing many vertices.
        yield _measureCost;
        if (_isTaken(middle.x, middle.y, size.width, size.height)) {
          _leftOut = true;
          continue;
        }
        placed.add((text: text, x: middle.x, y: middle.y, width: size.width, height: size.height));
      }
    }
  }

  bool _isTaken(double x, double y, double width, double height) => placed.any(
    (other) => (other.x - x).abs() * 2 <= other.width + width && (other.y - y).abs() * 2 <= other.height + height,
  );
}

final RegExp _breaks = RegExp('[\\s\u0000-\u001F\u007F-\u009F\u2028-\u202E\u2066-\u2069]+');

/// [value] as a label: one line, cut to [mapLabelLength].
String mapLabelText(String value) {
  final text = cutText(wellFormed(cutText(value, 4 * mapLabelLength)).replaceAll(_breaks, ' ').trim(), mapLabelLength);
  return value.length > text.length && text.length >= mapLabelLength - 1 ? '$text…' : text;
}
