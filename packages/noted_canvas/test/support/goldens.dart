// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Golden comparison for every package's tests. A package's
/// `flutter_test_config.dart` calls [runWithTolerantGoldens]; other packages
/// import this file by relative path.
///
/// Anti-aliasing differs between machines, so a picture may differ a little.
/// A share of the whole picture alone lets a lost word or mark through on a
/// large one, so differences are also counted where they are.
///
/// Not seen: a shift of 1 px, and a change of a character or two in small text
/// ("4.40" to "4.46", a lost full stop, a 5 px mark, a 40×1 line). Test exact
/// words, values and positions with finders.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// A channel may differ by this much everywhere.
const int goldenNoise = 2;

/// The share of a picture's pixels that may differ at all, and the number that
/// may in any case, for small pictures.
const double goldenShare = 0.005;
const int goldenShareFloor = 64;

/// How many "lost" pixels any square of [goldenWindow] pixels, and any
/// connected group, may hold. A pixel is lost when its colour is not within
/// the colours of its 3×3 neighbourhood in the other picture: an edge
/// rasterised differently stays within them, something missing, added or
/// recoloured does not. Measured between two Linux machines: 22 in a square,
/// 32 in a group. A lost 8 px mark holds about 50.
const int goldenWindow = 16;
const int goldenPerWindow = 30;
const int goldenGroup = 40;

/// What differs between two pictures of one size.
final class GoldenDifference {
  const GoldenDifference({
    required this.pixels,
    required this.differing,
    required this.window,
    required this.group,
    required this.at,
  });

  /// Pixels in the picture.
  final int pixels;

  /// Pixels that differ by more than [goldenNoise].
  final int differing;

  /// The most lost pixels in one square, and in one connected group; groups
  /// are not counted (0) when a square is already over its limit.
  final int window;
  final int group;

  /// Where the worst square or group is; null when no pixel is lost.
  final Offset? at;

  bool get passes => failure == null;

  /// Which limit the difference is over, or null.
  String? get failure {
    final where = at == null ? '' : ' near (${at!.dx.round()}, ${at!.dy.round()})';
    if (window > goldenPerWindow) {
      return '$window pixels differ in one $goldenWindow px square$where (limit $goldenPerWindow)';
    }
    if (group > goldenGroup) return '$group connected pixels differ$where (limit $goldenGroup)';
    final limit = (pixels * goldenShare).floor();
    final most = limit > goldenShareFloor ? limit : goldenShareFloor;
    if (differing > most) return '$differing pixels differ (limit $most)';
    return null;
  }

  @override
  String toString() => '$differing of $pixels pixels, $window in a square, $group in a group';
}

/// Compares two RGBA pictures of [width] by [height] pixels.
GoldenDifference diffGoldenPixels(Uint8List golden, Uint8List actual, int width, int height) {
  assert(golden.length == width * height * 4 && actual.length == golden.length);
  // Whether the pixel at [i] of [a] is outside [b]'s 3×3 neighbourhood.
  bool outside(Uint8List a, Uint8List b, int x, int y, int i) {
    for (var c = 0; c < 4; c++) {
      var low = 255, high = 0;
      for (var v = y > 0 ? y - 1 : y; v <= y + 1 && v < height; v++) {
        for (var u = x > 0 ? x - 1 : x; u <= x + 1 && u < width; u++) {
          final value = b[(v * width + u) * 4 + c];
          if (value < low) low = value;
          if (value > high) high = value;
        }
      }
      final value = a[i * 4 + c];
      if (value < low - goldenNoise || value > high + goldenNoise) return true;
    }
    return false;
  }

  var differing = 0;
  final lost = <int>[];
  // 1 where a pixel is lost and not yet in a group.
  final mask = Uint8List(width * height);
  for (var y = 0, i = 0; y < height; y++) {
    for (var x = 0; x < width; x++, i++) {
      var differs = false;
      for (var c = i * 4; c < i * 4 + 4; c++) {
        if ((golden[c] - actual[c]).abs() > goldenNoise) differs = true;
      }
      if (!differs) continue;
      differing++;
      if (outside(golden, actual, x, y, i) || outside(actual, golden, x, y, i)) {
        lost.add(i);
        mask[i] = 1;
      }
    }
  }

  var window = 0, group = 0;
  Offset? windowAt, groupAt;
  if (lost.isNotEmpty) {
    // sums[(y + 1) * row + x + 1] is the number of lost pixels above and left
    // of (x, y), that pixel included.
    final row = width + 1;
    final sums = Int32List(row * (height + 1));
    for (var y = 0; y < height; y++) {
      var line = 0;
      for (var x = 0; x < width; x++) {
        line += mask[y * width + x];
        sums[(y + 1) * row + x + 1] = sums[y * row + x + 1] + line;
      }
    }
    for (final i in lost) {
      // A fullest square can be moved right until a lost pixel is on its left
      // edge: its column, and a row at most a square above it.
      final left = i % width, x1 = left + goldenWindow < width ? left + goldenWindow : width;
      for (var dy = 0; dy < goldenWindow; dy++) {
        final top = i ~/ width - dy;
        if (top < 0) break;
        final y1 = top + goldenWindow < height ? top + goldenWindow : height;
        final n = sums[y1 * row + x1] - sums[top * row + x1] - sums[y1 * row + left] + sums[top * row + left];
        if (n > window) {
          window = n;
          windowAt = Offset(left.toDouble(), top.toDouble());
        }
      }
    }
    // A square over its limit is what is reported, so groups are not needed.
    for (final first in window > goldenPerWindow ? const <int>[] : lost) {
      if (mask[first] == 0) continue;
      mask[first] = 0;
      final open = [first];
      var n = 0;
      while (open.isNotEmpty) {
        final i = open.removeLast();
        n++;
        final x = i % width;
        for (final dy in [-width, 0, width]) {
          for (var dx = x > 0 ? -1 : 0; dx <= (x < width - 1 ? 1 : 0); dx++) {
            final next = i + dy + dx;
            if (next >= 0 && next < mask.length && mask[next] == 1) {
              mask[next] = 0;
              open.add(next);
            }
          }
        }
      }
      if (n > group) {
        group = n;
        groupAt = Offset((first % width).toDouble(), (first ~/ width).toDouble());
      }
    }
  }
  return GoldenDifference(
    pixels: width * height,
    differing: differing,
    window: window,
    group: group,
    at: window > goldenPerWindow ? windowAt : groupAt,
  );
}

Future<(Uint8List, int, int)> _rgba(List<int> png) async {
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
  final image = (await codec.getNextFrame()).image;
  final data = (await image.toByteData())!;
  final result = (data.buffer.asUint8List(), image.width, image.height);
  image.dispose();
  codec.dispose();
  return result;
}

/// A [LocalFileComparator] that applies [diffGoldenPixels]' limits.
final class TolerantGoldenComparator extends LocalFileComparator {
  TolerantGoldenComparator(super.testFile, {this.maxShare});

  /// The share of the pixels that may differ at all, [goldenNoise] included;
  /// null for no such limit.
  final double? maxShare;

  /// What differs, or null when the sizes do.
  Future<GoldenDifference?> measure(Uint8List imageBytes, Uri golden) async {
    final (expected, width, height) = await _rgba(await getGoldenBytes(golden));
    final (actual, w, h) = await _rgba(imageBytes);
    if (w != width || h != height) return null;
    return diffGoldenPixels(expected, actual, width, height);
  }

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(imageBytes, await getGoldenBytes(golden));
    try {
      if (result.passed) return true;
      final difference = await measure(imageBytes, golden);
      final max = maxShare;
      final overShare = max != null && result.diffPercent > max;
      if (difference != null && difference.passes && !overShare) {
        debugPrint('Golden $golden differs within the limits: $difference.');
        return true;
      }
      final output = await generateFailureOutput(result, golden, basedir);
      String percent(double share) => '${(share * 100).toStringAsFixed(3)} %';
      final why = [
        ?difference?.failure,
        if (overShare) '${percent(result.diffPercent)} of the pixels differ at all (limit ${percent(max)})',
      ];
      throw FlutterError(why.isEmpty ? output : '$output\n${why.join('; ')}.');
    } finally {
      result.dispose();
    }
  }
}

/// The body of a `flutter_test_config.dart`'s `testExecutable`, with
/// [TolerantGoldenComparator.maxShare].
Future<void> runWithTolerantGoldens(FutureOr<void> Function() testMain, {double? maxShare}) async {
  final base = goldenFileComparator as LocalFileComparator;
  goldenFileComparator = TolerantGoldenComparator(Uri.parse('${base.basedir}flutter_test_config.dart'), maxShare: maxShare);
  await testMain();
}

/// The logical rectangle of the view that [rect] or [of]'s bounds name, with
/// [padding] around it; the whole view when both are null.
Rect _region(WidgetTester t, Rect? rect, Finder? of, double padding) {
  assert(rect == null || of == null, 'Give rect or of, not both.');
  final picture = Offset.zero & (t.view.physicalSize / t.view.devicePixelRatio);
  final named = rect ?? (of == null ? picture : t.getRect(of));
  if (named.isEmpty) fail('The golden region $named is empty.');
  if (named.intersect(picture) != named) fail('The golden region $named is outside the picture $picture.');
  final padded = named.inflate(padding).intersect(picture);
  return Rect.fromLTRB(
    padded.left.floorToDouble(),
    padded.top.floorToDouble(),
    padded.right.ceilToDouble(),
    padded.bottom.ceilToDouble(),
  );
}

Future<ui.Image> _capture(WidgetTester t, Rect region, double pixelRatio) async {
  final view = t.binding.renderViews.firstWhere((v) => v.flutterView == t.view);
  // The view's layer paints in physical pixels.
  final dpr = t.view.devicePixelRatio;
  final layer = view.debugLayer! as OffsetLayer;
  final bounds = Rect.fromLTRB(region.left * dpr, region.top * dpr, region.right * dpr, region.bottom * dpr);
  return (await t.runAsync(() => layer.toImage(bounds, pixelRatio: pixelRatio / dpr)))!;
}

/// The part of the screen that [rect] or [of] names, at [pixelRatio] image
/// pixels to a logical one, whatever the view's own ratio.
Future<ui.Image> captureGoldenRegion(
  WidgetTester t, {
  Rect? rect,
  Finder? of,
  double padding = 0,
  double pixelRatio = 1,
}) async => _capture(t, _region(t, rect, of, padding), pixelRatio);

/// Expects the golden [golden] to show what is now at [rect] or [of] (see
/// [captureGoldenRegion]).
Future<void> expectGoldenRegion(
  WidgetTester t,
  String golden, {
  Rect? rect,
  Finder? of,
  double padding = 0,
  double pixelRatio = 1,
}) async {
  final image = await captureGoldenRegion(t, rect: rect, of: of, padding: padding, pixelRatio: pixelRatio);
  try {
    await expectLater(image, matchesGoldenFile(golden));
  } finally {
    image.dispose();
  }
}

/// Proves that [golden] holds something: the screen as it is must match it,
/// and after [pump] shows it [without] that thing it must not. The region is
/// taken before [pump], so [of] may name what [pump] removes. Never writes the
/// golden. Goldens are made on Linux (0282): skip a test that calls this
/// wherever its goldens are skipped.
Future<void> expectGoldenCatches(
  WidgetTester t,
  String golden, {
  required String without,
  required Future<void> Function() pump,
  Rect? rect,
  Finder? of,
  double padding = 0,
  double pixelRatio = 1,
}) async {
  final comparator = goldenFileComparator as TolerantGoldenComparator;
  final uri = comparator.getTestUri(Uri.parse(golden), null);
  final region = _region(t, rect, of, padding);
  if (!File.fromUri(comparator.basedir.resolveUri(uri)).existsSync()) fail('$golden does not exist.');

  Future<GoldenDifference> measure() async {
    final image = await _capture(t, region, pixelRatio);
    final difference = await t.runAsync(() async {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      return comparator.measure(png.buffer.asUint8List(), uri);
    });
    image.dispose();
    if (difference == null) fail('$golden has another size than the region $region.');
    return difference;
  }

  final before = await measure();
  if (!before.passes) fail('$golden does not match before the change: ${before.failure}.');
  await pump();
  final after = await measure();
  if (after.passes) fail('$golden still matches without $without: $after.');
}
