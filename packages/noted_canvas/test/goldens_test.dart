// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The pictures are compared with ones taken in the same run, so no golden
// files are kept and any platform runs these.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';

import 'support/goldens.dart';

Future<void> _loadFont() async {
  final font = File('../../app/assets/fonts/Inter/Inter-Regular.ttf').readAsBytesSync();
  await (FontLoader('Inter')..addFont(Future.value(ByteData.sublistView(font)))).load();
}

const _ink = Color(0xFF1B1B1F);
const _paper = Color(0xFFFFFFFF);
const _chip = Color(0xFFF3F3F7);

/// A wide page: rows of small text, a word, a pin, a small chip and a rule.
Widget _page({bool word = true, bool pin = true, bool rule = true, Color chip = _chip, Offset nudge = Offset.zero}) {
  // [nudge] moves only the units, one glyph each: what differs between two
  // machines is a few glyphs rasterised aside, not whole lines.
  const style = TextStyle(fontFamily: 'Inter', fontSize: 11, color: _ink);
  Widget at(double x, double y, Widget child) => Positioned(left: x, top: y, child: child);
  return Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: _paper,
      child: Stack(
        children: [
          for (var i = 0; i < 12; i++)
            at(40, 40 + 40.0 * i, Text('Row $i: living room, minimum width 4.40', style: style)),
          for (var i = 0; i < 12; i++) at(400 + nudge.dx, 40 + 40.0 * i + nudge.dy, const Text('m', style: style)),
          if (word) at(700, 100, const Text('Unsaved', key: ValueKey('word'), style: style)),
          if (pin)
            at(
              900,
              300,
              Container(
                key: const ValueKey('pin'),
                width: 8,
                height: 8,
                decoration: const BoxDecoration(color: Color(0xFFD32F2F), shape: BoxShape.circle),
              ),
            ),
          at(700, 500, Container(key: const ValueKey('chip'), width: 16, height: 12, color: chip)),
          if (rule) at(600, 600, Container(width: 200, height: 1, color: const Color(0xFFC7C7CF))),
        ],
      ),
    ),
  );
}

Future<void> _show(WidgetTester t, Widget page) async {
  t.view.physicalSize = const Size(1200, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(page);
}

/// Goldens for this test go to a scratch folder.
TolerantGoldenComparator _scratch() {
  final before = goldenFileComparator;
  final folder = Directory.systemTemp.createTempSync('noted_goldens');
  final comparator = TolerantGoldenComparator(Uri.file('${folder.path}/a_test.dart'));
  goldenFileComparator = comparator;
  addTearDown(() {
    goldenFileComparator = before;
    folder.deleteSync(recursive: true);
  });
  return comparator;
}

Future<Uint8List> _png(WidgetTester t, {Rect? rect, Finder? of, double padding = 0, double pixelRatio = 1}) async {
  final image = await captureGoldenRegion(t, rect: rect, of: of, padding: padding, pixelRatio: pixelRatio);
  final data = await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.png));
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Writes what is on screen as [name].
Future<void> _keep(WidgetTester t, TolerantGoldenComparator c, String name, {Rect? rect, Finder? of}) async {
  final png = await _png(t, rect: rect, of: of);
  await t.runAsync(() => c.update(Uri.parse(name), png));
}

Matcher _failsWith(String part) => throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains(part)));

/// A picture of [width] by [height] white pixels, with [black] ones.
Uint8List _pixels(int width, int height, [Iterable<(int, int)> black = const []]) {
  final data = Uint8List(width * height * 4)..fillRange(0, width * height * 4, 255);
  for (final (x, y) in black) {
    data.fillRange((y * width + x) * 4, (y * width + x) * 4 + 3, 0);
  }
  return data;
}

void main() {
  setUpAll(_loadFont);

  group('the limits', () {
    final white = _pixels(400, 300);

    test('lost pixels in one square, though apart', () {
      // 36 dots, none touching another, inside one 16 px square.
      final dots = [
        for (var x = 0; x < 6; x++)
          for (var y = 0; y < 6; y++) (100 + 2 * x, 50 + 2 * y),
      ];
      final d = diffGoldenPixels(white, _pixels(400, 300, dots), 400, 300);
      expect((d.window, d.group, d.differing), (36, 0, 36));
      expect(d.failure, contains('36 pixels differ in one 16 px square near (100, 50)'));
    });

    test('a connected line', () {
      final line = [for (var x = 0; x < 60; x++) (x + 20, 40)];
      final d = diffGoldenPixels(white, _pixels(400, 300, line), 400, 300);
      expect((d.window, d.group), (16, 60));
      expect(d.failure, contains('60 connected pixels differ'));
    });

    // 360,000 groups: a search that is quadratic in them takes minutes.
    test('many separate lost pixels', () async {
      final dots = [
        for (var x = 0; x < 2400; x += 4)
          for (var y = 0; y < 2400; y += 4) (x, y),
      ];
      final d = diffGoldenPixels(_pixels(2400, 2400), _pixels(2400, 2400, dots), 2400, 2400);
      // Lets a timeout that ran out during the search fail the test.
      await Future<void>.delayed(Duration.zero);
      expect((d.window, d.group, d.differing), (16, 1, 360000));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('the share of the picture, with lost pixels spread thin', () {
      final spread = [
        for (var x = 0; x < 400; x += 20)
          for (var y = 0; y < 300; y += 20) (x, y),
      ];
      final d = diffGoldenPixels(white, _pixels(400, 300, spread), 400, 300);
      expect((d.window, d.group, d.differing), (1, 1, 300));
      // 0.5 % of 400×300 is 600.
      expect(d.passes, isTrue);
      final small = diffGoldenPixels(
        _pixels(100, 100),
        _pixels(100, 100, spread.where((p) => p.$1 < 100 && p.$2 < 100)),
        100,
        100,
      );
      expect(small.passes, isTrue);
      final many = [
        for (var x = 0; x < 400; x += 16)
          for (var y = 0; y < 300; y += 4) (x, y),
      ];
      expect(diffGoldenPixels(white, _pixels(400, 300, many), 400, 300).failure, '1875 pixels differ (limit 600)');
    });

    // Decision 0282: at most 0.5 % of the picture may differ, however little.
    test('a channel off by the noise everywhere', () {
      final off = Uint8List.fromList([for (final v in white) v - 2]);
      final d = diffGoldenPixels(white, off, 400, 300);
      expect((d.window, d.group, d.differing), (0, 0, 120000));
      expect(d.failure, '120000 pixels differ (limit 600)');
      final shade = Uint8List.fromList([for (final v in white) v - 3]);
      expect(diffGoldenPixels(white, shade, 400, 300).passes, isFalse);
    });

    test('the share holds on a small picture too, as Flutter counts it', () {
      final golden = _pixels(100, 100);
      for (final (count, passes) in [(50, true), (51, false)]) {
        // One channel of one pixel off by one, apart from each other.
        final actual = Uint8List.fromList(golden);
        for (var i = 0; i < count; i++) {
          actual[i * 101 * 4] = 254;
        }
        final d = diffGoldenPixels(golden, actual, 100, 100);
        expect((d.differing, d.passes), (count, passes));
      }
    });
  });

  // The limit of 0282, through the comparator every package's goldens use.
  testWidgets('a faint change of the whole picture fails', (t) async {
    final comparator = _scratch();
    await _show(t, const ColoredBox(color: Color(0xFFF0F0F0)));
    await _keep(t, comparator, 'flat.png');
    await t.pumpWidget(const ColoredBox(color: Color(0xFFEEEEEE)));
    final png = await _png(t);
    final passed = await t.runAsync(() => comparator.compare(png, Uri.parse('flat.png')));
    expect(passed, isNot(isTrue));
    expect('${t.takeException()}', contains('pixels differ (limit'));
  });

  // Each of these changes far fewer than 0.5 % of a 1200×800 picture.
  for (final (name, changed) in [
    ('the 11 px word', _page(word: false)),
    ('the 8 px pin', _page(pin: false)),
    ('the chip one shade darker', _page(chip: const Color(0xFFECECF0))),
    ('the 1 px rule', _page(rule: false)),
  ]) {
    testWidgets('a wide picture catches $name', (t) async {
      final comparator = _scratch();
      await _show(t, _page());
      await _keep(t, comparator, 'page.png');
      await expectGoldenCatches(t, 'page.png', without: name, pump: () => t.pumpWidget(changed));

      final png = await _png(t);
      final (difference, share) = (await t.runAsync(() async {
        final golden = Uri.parse('page.png');
        final old = await GoldenFileComparator.compareLists(
          png,
          await File.fromUri(comparator.basedir.resolveUri(golden)).readAsBytes(),
        );
        final share = old.diffPercent;
        old.dispose();
        return (await comparator.measure(png, golden), share);
      }))!;
      expect(difference!.passes, isFalse);
      expect(share, lessThan(goldenShare));
      await expectLater(
        t.runAsync(() => comparator.compare(png, Uri.parse('page.png'))).then((_) => t.takeException()),
        completion(isA<FlutterError>().having((e) => e.message, 'message', contains(difference.failure!))),
      );
    });
  }

  testWidgets('glyphs rasterised a fraction of a pixel aside pass', (t) async {
    final comparator = _scratch();
    await _show(t, _page());
    await _keep(t, comparator, 'page.png');
    for (final nudge in const [Offset(0.25, 0), Offset(0.5, 0), Offset(0, 0.5)]) {
      await t.pumpWidget(_page(nudge: nudge));
      final png = await _png(t);
      final difference = (await t.runAsync(() => comparator.measure(png, Uri.parse('page.png'))))!;
      expect(difference.differing, greaterThan(0), reason: 'no noise at $nudge');
      expect(difference.passes, isTrue, reason: '$nudge: $difference, ${difference.failure}');
    }
  });

  testWidgets('a region has its own size, at its own pixel ratio', (t) async {
    await _show(t, _page());
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(2400, 1600);
    await t.pump();
    for (final (ratio, width, height) in [(1.0, 24, 20), (3.0, 72, 60)]) {
      final image = await captureGoldenRegion(t, of: find.byKey(const ValueKey('chip')), padding: 4, pixelRatio: ratio);
      expect((image.width, image.height), (width, height));
      final data = (await t.runAsync(image.toByteData))!;
      Color pixel(int x, int y) {
        final i = (y * image.width + x) * 4;
        return Color.fromARGB(data.getUint8(i + 3), data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2));
      }

      // The padding is paper and the middle is the chip.
      expect(pixel(1, 1), _paper);
      expect(pixel(width ~/ 2, height ~/ 2), _chip);
      image.dispose();
    }
  });

  testWidgets('a region golden sees only the region', (t) async {
    final comparator = _scratch();
    await _show(t, _page());
    final chip = find.byKey(const ValueKey('chip'));
    await _keep(t, comparator, 'chip.png', of: chip);
    await expectGoldenRegion(t, 'chip.png', of: chip);
    await t.pumpWidget(_page(word: false, pin: false, rule: false));
    await expectGoldenRegion(t, 'chip.png', of: chip);
    await t.pumpWidget(_page(chip: _ink));
    final png = await _png(t, of: chip);
    expect((await t.runAsync(() => comparator.measure(png, Uri.parse('chip.png'))))!.passes, isFalse);
  });

  testWidgets('an empty region and one outside the picture are refused', (t) async {
    await _show(t, _page());
    for (final rect in [Rect.zero, const Rect.fromLTWH(10, 10, 0, 20)]) {
      await expectLater(captureGoldenRegion(t, rect: rect), _failsWith('is empty'));
    }
    for (final rect in [const Rect.fromLTWH(1190, 10, 20, 20), const Rect.fromLTWH(-30, 10, 20, 20)]) {
      await expectLater(captureGoldenRegion(t, rect: rect), _failsWith('outside the picture'));
    }
    // Padding stops at the picture's edge.
    final image = await captureGoldenRegion(t, rect: const Rect.fromLTWH(0, 0, 10, 10), padding: 5);
    expect((image.width, image.height), (15, 15));
    image.dispose();
  });

  testWidgets('a golden that holds nothing of a change is told', (t) async {
    final comparator = _scratch();
    await _show(t, _page());
    final chip = find.byKey(const ValueKey('chip'));
    await _keep(t, comparator, 'chip.png', of: chip);
    await expectLater(
      expectGoldenCatches(t, 'chip.png', of: chip, without: 'the pin', pump: () => t.pumpWidget(_page(pin: false))),
      _failsWith('still matches without the pin'),
    );
    // The chip is now black, so there is nothing to prove.
    await t.pumpWidget(_page(chip: _ink));
    await expectLater(
      expectGoldenCatches(t, 'chip.png', of: chip, without: 'the chip', pump: () async {}),
      _failsWith('does not match before the change'),
    );
    await expectLater(
      expectGoldenCatches(t, 'chip.png', without: 'the chip', pump: () async {}),
      _failsWith('another size'),
    );
    await expectLater(
      expectGoldenCatches(t, 'none.png', without: 'the chip', pump: () async {}),
      _failsWith('none.png does not exist'),
    );
  });
}
