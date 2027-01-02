// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The BoxFrame guidelines (docs/design/components/BoxFrame), state by state,
// in both themes: values are read back from the widget tree and compared with
// the design tokens.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec(this.typeId);
  @override
  final String typeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  const _Module(this.id);
  final String id;
  @override
  BoxCodec<String> get codec => _Codec(id);
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) =>
      Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) =>
      Text(box.data);
}

/// Like the drawing box: no idle frame.
class _Frameless extends _Module {
  const _Frameless() : super('test.ink');

  @override
  BoxFrameStyle get frameStyle => BoxFrameStyle.framelessUntilSelected;
}

/// The colours on the screen.
Future<Color Function(Offset)> _pixelsOf(WidgetTester t) async {
  final view = t.binding.renderViews.single;
  final layer = view.debugLayer! as OffsetLayer;
  final size = view.size;
  final data = (await t.runAsync(() async {
    final image = await layer.toImage(Offset.zero & size);
    final bytes = await image.toByteData();
    image.dispose();
    return bytes!;
  }))!;
  return (Offset at) {
    final i = (at.dy.floor() * size.width.toInt() + at.dx.floor()) * 4;
    return Color.fromARGB(data.getUint8(i + 3), data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2));
  };
}

BoxRecord _box(String id, String type, {Bounds? at}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: at ?? const Bounds(100, 100, 200, 80),
  data: RawJson.encode('text'),
  snapshotText: 'text',
  rev: 'r-$id',
);

void main() {
  test('a module is framed unless it says otherwise (Box API 0.5)', () {
    expect(const _Module('test.note').frameStyle, BoxFrameStyle.framed);
    expect(const _Frameless().frameStyle, BoxFrameStyle.framelessUntilSelected);
  });

  for (final brightness in Brightness.values) {
    group('in ${brightness.name} mode', () {
      final theme = notedThemeData(brightness);
      final scheme = theme.colorScheme;
      final colors = NotedColors.forBrightness(brightness);
      final metrics = NotedMetrics.forBrightness(brightness);
      final type = NotedTypography.withColor(scheme.onSurface);
      final shadowBox = brightness == Brightness.dark
          ? DesignShadows.shadowBoxDark
          : DesignShadows.shadowBoxLight;

      late ModuleRegistry modules;

      setUp(() {
        modules = ModuleRegistry()
          ..register(const _Module('test.text'), alwaysOn: true, isDefault: true)
          ..register(const _Frameless(), alwaysOn: true);
      });

      Future<CanvasController> pump(
        WidgetTester t,
        BoxRecord box, {
        bool select = false,
        bool readOnly = false,
      }) async {
        t.view.physicalSize = const Size(1200, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final c = CanvasController(
          NotedPage.create(
            PageMeta.create(id: 'p', title: '', order: 0),
          ).insertNode(box),
          modules,
        );
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: PageCanvas(controller: c, readOnly: readOnly),
            ),
          ),
        );
        await t.pump();
        if (select) {
          c.select(box.id);
          await t.pump();
        }
        return c;
      }

      BoxDecoration decorationOf(WidgetTester t, String key) =>
          t.widget<DecoratedBox>(find.byKey(ValueKey(key))).decoration
              as BoxDecoration;

      Border borderOf(WidgetTester t, String key) =>
          decorationOf(t, key).border! as Border;

      BoxRecord conflictedBox(String id) => _box(id, 'test.text').withConflict(
        BoxConflict.other(node: _box(id, 'test.text').toRaw(), at: 5),
      );

      BoxRecord landedBox(String id) => _box(id, 'test.text').withLanded(BoxLanded(at: 5, device: 'Laptop'));

      Finder ofBox(String id, String key) => find.descendant(
        of: find.byWidgetPredicate((w) => w is BoxHost && w.node.id == id),
        matching: find.byKey(ValueKey(key)),
      );

      List<BoxShadow>? shadowOf(WidgetTester t, String id) =>
          (t.widget<DecoratedBox>(ofBox(id, 'box-frame-fill')).decoration as BoxDecoration).boxShadow;

      testWidgets('selecting a box and typing in it keep its shadow, under the ring', (t) async {
        final c = await pump(t, _box('a', 'test.text'));
        expect(shadowOf(t, 'a'), shadowBox);
        final lifted = [...shadowBox, ...metrics.shadowSelected];
        c.select('a');
        await t.pump();
        expect(shadowOf(t, 'a'), lifted, reason: 'selected');
        c.select(null);
        c.setEditing('a', true);
        await t.pump();
        expect(shadowOf(t, 'a'), lifted, reason: 'editing');
      });

      testWidgets("the ring is its token's colour all round, not darkened by the shadow", (t) async {
        final c = await pump(t, _box('a', 'test.text'), select: true);
        expect(c.selectedId, 'a');
        final frame = t.getRect(ofBox('a', 'box-frame-fill'));
        final pixels = await _pixelsOf(t);
        // 2px outside each edge: in the 3px ring, clear of the handles.
        for (final (side, at) in [
          ('left', Offset(frame.left - 2, frame.top + 20)),
          ('right', Offset(frame.right + 1, frame.top + 20)),
          ('bottom', Offset(frame.left + 40, frame.bottom + 1)),
        ]) {
          expect(pixels(at), metrics.shadowSelected.single.color, reason: side);
        }
      });

      testWidgets('each box of a multi-selection has the ring over its shadow', (t) async {
        final c = await pump(t, _box('a', 'test.text'));
        c.insertBox(_box('b', 'test.text', at: const Bounds(400, 100, 200, 80)));
        await t.pump();
        c.select('a');
        expect(c.toggleMulti('b'), isTrue);
        await t.pump();
        expect(c.multiSelection, ['a', 'b']);
        for (final id in c.multiSelection) {
          expect(shadowOf(t, id), [...shadowBox, ...metrics.shadowSelected], reason: id);
        }
      });

      for (final (name, box, key, width) in [
        ('a conflicted', conflictedBox('a'), 'conflict-frame', 2.0),
        ('a landed', landedBox('a'), 'landed-frame', 3.0),
      ]) {
        testWidgets('$name box keeps its shadow and its border, idle and selected', (t) async {
          final c = await pump(t, box);
          expect(shadowOf(t, 'a'), shadowBox);
          expect(borderOf(t, key).top.width, width);
          c.select('a');
          await t.pump();
          expect(shadowOf(t, 'a'), [...shadowBox, ...metrics.shadowSelected]);
          expect(borderOf(t, key).top.width, width);
        });
      }

      testWidgets('a frameless box has no shadow, idle or selected', (t) async {
        Iterable<BoxShadow> shadows() => [
          for (final d in t.widgetList<DecoratedBox>(
            find.descendant(of: find.byType(BoxHost), matching: find.byType(DecoratedBox)),
          ))
            ...?(d.decoration as BoxDecoration).boxShadow,
        ];
        final c = await pump(t, _box('a', 'test.ink'));
        expect(shadows(), isEmpty);
        c.select('a');
        await t.pump();
        expect(shadows(), isEmpty);
      });

      testWidgets('Focus view shows the box without a shadow', (t) async {
        final c = await pump(t, _box('a', 'test.text'), select: true);
        expect(c.enterFocusView('a'), isTrue);
        await t.pump();
        expect(shadowOf(t, 'a'), isNull);
      });

      testWidgets('a selected box under another keeps its ring and shadow', (t) async {
        final c = await pump(t, _box('a', 'test.text'));
        c.insertBox(_box('b', 'test.text', at: const Bounds(150, 120, 200, 80)));
        await t.pump();
        c.select('a');
        await t.pump();
        expect(shadowOf(t, 'a'), [...shadowBox, ...metrics.shadowSelected]);
        expect(shadowOf(t, 'b'), shadowBox);
        expect((t.widget<DecoratedBox>(ofBox('a', 'box-frame-border')).decoration as BoxDecoration).border!.top.width, 2);
      });

      testWidgets('idle, selected, conflicted and landed boxes are told apart', (t) async {
        final seen = <String, (double, Color, bool)>{};
        for (final (name, box, key, select) in [
          ('idle', _box('a', 'test.text'), 'box-frame-border', false),
          ('selected', _box('a', 'test.text'), 'box-frame-border', true),
          ('conflicted', conflictedBox('a'), 'conflict-frame', false),
          ('conflicted and selected', conflictedBox('a'), 'conflict-frame', true),
          ('landed', landedBox('a'), 'landed-frame', false),
        ]) {
          await t.pumpWidget(const SizedBox());
          await pump(t, box, select: select);
          final side = borderOf(t, key).top;
          final ring = shadowOf(t, 'a')!.contains(metrics.shadowSelected.single);
          seen[name] = (side.width, side.color, ring);
        }
        expect(seen.values.toSet(), hasLength(seen.length), reason: '$seen');
      });

      // VIS-02.
      for (final scale in [1.0, 1.5, 2.0]) {
        for (final (name, box) in [('Conflict', conflictedBox('a')), ('Landed', landedBox('a'))]) {
          testWidgets('the ! $name chip holds its text at $scale', (t) async {
            t.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
            await pump(t, box);
            final chip = find.byKey(const ValueKey('issue-chip'));
            final text = t.renderObject<RenderParagraph>(
              find.descendant(of: find.text('! $name'), matching: find.byType(RichText)),
            );
            final need = text.getMaxIntrinsicHeight(double.infinity);
            expect(need, moreOrLessEquals(type.small.fontSize! * scale, epsilon: 0.5));
            expect(t.getSize(chip).height, greaterThanOrEqualTo(need));
            expect(text.size.height, greaterThanOrEqualTo(need - 0.5));
            // Centred on the frame's top edge, and no higher than the grip strip.
            final rect = t.getRect(chip);
            final frame = t.getRect(find.byKey(const ValueKey('box-frame-fill')));
            expect(rect.center.dy, frame.top);
            expect(rect.top, greaterThanOrEqualTo(frame.top - boxGripHeight));
            if (scale == 1) expect(rect.height, 20);
            expect(t.takeException(), isNull);
          });
        }
      }

      // VIS-02.
      for (final scale in [1.0, 1.5, 2.0]) {
        testWidgets('the label tag holds its text at $scale, on the line of the chip', (t) async {
          t.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          await pump(t, conflictedBox('a').withLabel(BoxLabel.digest));
          final tag = find.byKey(const ValueKey('box-label-a'));
          final text = t.renderObject<RenderParagraph>(
            find.descendant(of: tag, matching: find.byType(RichText)),
          );
          final need = text.getMaxIntrinsicHeight(double.infinity);
          expect(need, moreOrLessEquals(type.small.fontSize! * scale, epsilon: 0.5));
          expect(text.size.height, greaterThanOrEqualTo(need - 0.5));
          final rect = t.getRect(tag);
          final chip = t.getRect(find.byKey(const ValueKey('issue-chip')));
          expect(rect.height, chip.height);
          expect(rect.center.dy, chip.center.dy);
          if (scale == 1) expect(rect.height, 20);
          expect(t.takeException(), isNull);
        });
      }

      List<String> handles() => [
        'left',
        'right',
        'bottom',
        'bottomLeft',
        'bottomRight',
      ];

      testWidgets('idle: surface fill, 1px border-box, radius-lg, shadow-box', (
        t,
      ) async {
        await pump(t, _box('a', 'test.text'));
        final fill = decorationOf(t, 'box-frame-fill');
        expect(fill.color, scheme.surface);
        expect(fill.borderRadius, BorderRadius.circular(metrics.radiusLg));
        expect(fill.boxShadow, shadowBox);
        final border = decorationOf(t, 'box-frame-border');
        final side = (border.border! as Border).top;
        expect(side.color, scheme.outlineVariant);
        expect(
          side.color,
          brightness == Brightness.dark
              ? DesignColors.dark.borderBox
              : DesignColors.light.borderBox,
        );
        expect(side.width, 1);
        expect(border.borderRadius, BorderRadius.circular(metrics.radiusLg));
        // No handles while idle.
        for (final h in handles()) {
          expect(find.byKey(ValueKey('box-handle-$h')), findsNothing);
        }
        expect(find.byKey(const ValueKey('issue-chip')), findsNothing);
      });

      testWidgets('selected: 2px accent border, 3px halo, 8px handles', (
        t,
      ) async {
        await pump(t, _box('a', 'test.text'), select: true);
        final side = borderOf(t, 'box-frame-border').top;
        expect(side.color, scheme.primary);
        expect(side.width, 2);
        expect(
          decorationOf(t, 'box-frame-fill').boxShadow,
          [...shadowBox, ...metrics.shadowSelected],
        );
        expect(metrics.shadowSelected.single.spreadRadius, 3);
        for (final h in handles()) {
          final key = find.byKey(ValueKey('box-handle-$h'));
          expect(key, findsOneWidget, reason: h);
          expect(t.getSize(key), Size.square(metrics.handle));
          final d = decorationOf(t, 'box-handle-$h');
          expect(d.color, scheme.surface);
          expect((d.border! as Border).top.color, scheme.primary);
          expect((d.border! as Border).top.width, 1);
        }
        // On the left, right and bottom edges and the bottom corners.
        final frame = t.getRect(find.byKey(const ValueKey('box-frame-border')));
        expect(
          t.getCenter(find.byKey(const ValueKey('box-handle-left'))),
          Offset(frame.left, frame.center.dy),
        );
        expect(
          t.getCenter(find.byKey(const ValueKey('box-handle-right'))),
          Offset(frame.right, frame.center.dy),
        );
        expect(
          t.getCenter(find.byKey(const ValueKey('box-handle-bottom'))),
          Offset(frame.center.dx, frame.bottom),
        );
        expect(
          t.getCenter(find.byKey(const ValueKey('box-handle-bottomLeft'))),
          frame.bottomLeft,
        );
        expect(
          t.getCenter(find.byKey(const ValueKey('box-handle-bottomRight'))),
          frame.bottomRight,
        );
      });

      testWidgets('the larger invisible drag areas stay', (t) async {
        await pump(t, _box('a', 'test.text'), select: true);
        final handle = t.getRect(
          find.byKey(const ValueKey('box-handle-bottomRight')),
        );
        // A drag area of boxHandleSize is hit at the corner.
        final hits = find.byType(GestureDetector).evaluate().where((e) {
          final r = t.getRect(find.byWidget(e.widget));
          return r.size == const Size(boxHandleSize, boxHandleSize) &&
              r.contains(handle.center);
        });
        expect(hits, isNotEmpty);
      });

      testWidgets('drawing box: no fill and no frame while idle', (t) async {
        await pump(t, _box('a', 'test.ink'));
        expect(find.byKey(const ValueKey('box-frame-fill')), findsNothing);
        expect(find.byKey(const ValueKey('box-frame-border')), findsNothing);
        expect(find.byKey(const ValueKey('box-frame-dashed')), findsNothing);
      });

      testWidgets('drawing box: dashed accent outline and handles selected', (
        t,
      ) async {
        await pump(t, _box('a', 'test.ink'), select: true);
        expect(find.byKey(const ValueKey('box-frame-fill')), findsNothing);
        expect(find.byKey(const ValueKey('box-frame-border')), findsNothing);
        final paint = t.widget<CustomPaint>(
          find.byKey(const ValueKey('box-frame-dashed')),
        );
        final painter = paint.painter! as DashedOutlinePainter;
        expect(painter.color, scheme.primary);
        expect(painter.radius, metrics.radiusLg);
        expect(painter.strokeWidth, 2);
        expect(painter.dash, 6);
        expect(painter.gap, 4);
        for (final h in handles()) {
          expect(find.byKey(ValueKey('box-handle-$h')), findsOneWidget);
        }
      });

      testWidgets('conflict: 2px conflict border and a red Conflict chip', (
        t,
      ) async {
        final box = _box('a', 'test.text').withConflict(
          BoxConflict.other(node: _box('a', 'test.text').toRaw(), at: 5),
        );
        await pump(t, box);
        final border = decorationOf(t, 'conflict-frame');
        expect((border.border! as Border).top.color, colors.conflict);
        expect((border.border! as Border).top.width, 2);
        final badge = decorationOf(t, 'issue-chip');
        expect(badge.color, scheme.error);
        expect(badge.borderRadius, metrics.borderFull);
        final text = t.widget<Text>(find.text('! Conflict'));
        expect(text.style!.color, scheme.onError);
        expect(text.style!.fontSize, type.small.fontSize);
        expect(text.style!.fontWeight, FontWeight.w600);
        // The badge overlaps the top edge of the frame, at the right.
        final frame = t.getRect(find.byKey(const ValueKey('conflict-frame')));
        final b = t.getRect(find.byKey(const ValueKey('issue-chip')));
        expect(b.top, lessThan(frame.top));
        expect(b.bottom, greaterThan(frame.top));
        expect(b.center.dx, greaterThan(frame.center.dx));
      });

      testWidgets('read-only banner: conflict-soft, small text, why', (
        t,
      ) async {
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: ReadOnlyBanner(reason: 'The binder file was damaged.'),
            ),
          ),
        );
        final banner = t.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(ReadOnlyBanner),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        expect((banner.decoration as BoxDecoration).color, colors.conflictSoft);
        final why = t.widget<Text>(find.text('The binder file was damaged.'));
        expect(why.style!.fontSize, type.small.fontSize);
        expect(find.text(ReadOnlyBanner.paused), findsOneWidget);
        // Readable: text on conflict-soft passes AA.
        expect(
          contrastRatio(scheme.onSurface, colors.conflictSoft),
          greaterThanOrEqualTo(4.5),
        );
      });

      testWidgets('read-only banner: the reason takes the width, no overflow at 360', (
        t,
      ) async {
        const reason =
            'This folder now holds another binder, so this page is read-only. Your unsaved changes are kept and are saved in this folder if you choose Use this binder.';
        Future<Size> reasonSize(double width) async {
          t.view.physicalSize = Size(width, 600);
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          await t.pumpWidget(
            MaterialApp(
              theme: theme,
              home: const Scaffold(body: ReadOnlyBanner(reason: reason)),
            ),
          );
          return t.getSize(find.text(reason));
        }

        final wide = await reasonSize(1200);
        expect(wide.width, greaterThan(600), reason: 'not squeezed to half the banner');
        expect(t.takeException(), isNull);
        await reasonSize(360);
        expect(t.takeException(), isNull, reason: 'no overflow at phone width');
        expect(find.text(ReadOnlyBanner.paused), findsOneWidget);
      });
    });
  }
}
