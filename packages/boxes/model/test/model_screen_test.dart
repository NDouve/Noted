// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What screenshots of the box asked for: the view kept from the page, turning
// that crops nothing, words that fit, and controls that stay where they are.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/ui/model_controls.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'model_ui_support.dart';

final Finder _keep = find.descendant(of: find.byType(ModelDrawing), matching: find.text('Keep this view'));

Future<ModelWorld> _selected(WidgetTester t, {Map<String, Object?> more = const {}, bool readOnly = false}) async {
  final folder = ModelFolder();
  final w = ModelWorld(
    t,
    folder: folder,
    data: modelData(folder, partsStl(), more: more),
  );
  w.c.readOnly = readOnly;
  await w.pump(window: const Size(1100, 1500));
  await w.select();
  return w;
}

ModelCamera _camera(ModelWorld w) => w.control.viewport.camera!;

/// Every corner of the model is inside the view.
void _whole(ModelWorld w) {
  final camera = _camera(w);
  final ModelBounds(:min, :max) = FakeWorker.bounds;
  for (final x in [min.x, max.x]) {
    for (final y in [min.y, max.y]) {
      for (final z in [min.z, max.z]) {
        final at = camera.toScreen((x: x, y: y, z: z));
        expect(at.x, inInclusiveRange(-0.01, camera.width + 0.01));
        expect(at.y, inInclusiveRange(-0.01, camera.height + 0.01));
      }
    }
  }
}

void main() {
  setUpAll(loadFonts);

  testWidgets('Focus view starts from the view as turned on the page', (t) async {
    final w = await _selected(t);
    await w.drag(const Offset(70, 30));
    final turned = _camera(w).turn;
    await w.enter();
    expect(_camera(w).turn, turned);
    await w.leave();
    await w.deselect();
    await w.select();
    expect(_camera(w).turn, ModelTurn.corner, reason: 'the page shows its own view');
  });

  testWidgets('a turned view is let go of with the selection', (t) async {
    final w = await _selected(t);
    await w.drag(const Offset(70, 30));
    await w.deselect();
    await w.select();
    expect(_camera(w).turn, ModelTurn.corner);
    expect(_keep, findsNothing);
  });

  testWidgets('the selected box offers Keep this view once it is turned, and keeps it', (t) async {
    final w = await _selected(t);
    expect(_keep, findsNothing);
    await w.drag(const Offset(70, 30));
    final turned = _camera(w).turn;
    await w.tap(_keep);
    expect(w.saved.view!.turn, turned);
    expect(_keep, findsNothing);
    await w.drag(const Offset(-40, 0));
    expect(_keep, findsOneWidget);
  });

  testWidgets('a page that is read-only offers no Keep this view', (t) async {
    final w = await _selected(t, readOnly: true);
    await w.drag(const Offset(70, 30));
    expect(_keep, findsNothing);
  });

  testWidgets('turning widens the view so nothing leaves it, and never narrows it', (t) async {
    final w = await _selected(t);
    await w.enter();
    await w.key(LogicalKeyboardKey.digit1, character: '1');
    _whole(w);
    var span = _camera(w).span;
    for (var i = 0; i < 12; i++) {
      await w.key(LogicalKeyboardKey.arrowRight);
      _whole(w);
      expect(_camera(w).span, greaterThanOrEqualTo(span - 1e-9));
      span = _camera(w).span;
    }
    await w.key(LogicalKeyboardKey.digit1, character: '1');
    expect(_camera(w).span, lessThan(span), reason: 'a side fits again');
  });

  testWidgets('a zoomed view is turned as it is', (t) async {
    final w = await _selected(t);
    await w.enter();
    await w.key(LogicalKeyboardKey.equal, character: '+');
    await w.key(LogicalKeyboardKey.equal, character: '+');
    final zoomed = _camera(w);
    for (var i = 0; i < 4; i++) {
      await w.key(LogicalKeyboardKey.arrowRight);
    }
    expect((_camera(w).span, _camera(w).center), (zoomed.span, zoomed.center));
  });

  testWidgets('a damaged file that was set aside stays damaged, not syncing', (t) async {
    final folder = ModelFolder(), bytes = rackStl();
    final data = modelData(folder, bytes);
    final name = data.file!['file']! as String;
    folder.files[name] = Uint8List.fromList(bytes)..[90] ^= 1;
    final w = ModelWorld(t, folder: folder, data: data);
    await w.pump();
    await w.select();
    expect(find.text('The file is damaged.'), findsOneWidget);
    folder.files.remove(name);
    await w.deselect();
    await w.select();
    expect(find.text('The file is damaged.'), findsOneWidget);
    expect(find.text('Still syncing'), findsNothing);
    folder.arrive(name, bytes);
    await w.settle();
    expect(find.byKey(modelFrameKey), findsOneWidget);
  });

  testWidgets('a long title gives way to the size, at 200 % text too', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(
      t,
      folder: folder,
      data: modelData(folder, rackStl(), more: {'title': 'The case of the rack in the hall by the stairs ' * 3}),
    );
    for (final scale in [1.0, 2.0]) {
      await w.pump(window: const Size(900, 700), textScale: scale);
      final size = t.renderObject<RenderParagraph>(find.textContaining(' · 450 x 600 x 180 mm'));
      expect(size.size.width, greaterThanOrEqualTo(size.getMaxIntrinsicWidth(double.infinity) - 0.5), reason: '$scale');
      final box = t.getRect(find.byType(ModelBoxView)), words = t.getRect(find.textContaining(' · 450 x 600'));
      expect(words.right, lessThanOrEqualTo(box.right), reason: '$scale');
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('a part\'s name has a tooltip with all of it', (t) async {
    final w = await _selected(t);
    await w.enter();
    expect(find.byTooltip('Base'), findsOneWidget);
    expect(find.byTooltip('Lid'), findsOneWidget);
  });

  testWidgets('the view buttons are framed; Kept and Fit on the page are off when there is nothing to do', (t) async {
    final w = await _selected(t);
    await w.enter();
    bool isOn(String words) => t.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, words)).onPressed != null;
    expect((isOn('Keep this view'), isOn('Fit on the page')), (true, false));
    await w.key(LogicalKeyboardKey.digit5, character: '5');
    await w.tap(find.text('Keep this view'));
    expect((isOn('Kept'), isOn('Fit on the page')), (false, true));
    await w.key(LogicalKeyboardKey.arrowLeft);
    expect(isOn('Keep this view'), isTrue);
    await w.tap(find.text('Fit on the page'));
    expect(isOn('Fit on the page'), isFalse);
  });

  testWidgets('hiding a part moves no button', (t) async {
    final w = await _selected(t);
    await w.enter();
    final at = t.getTopLeft(find.byTooltip('Hide Base'));
    bool showAll() => t.widget<TextButton>(find.widgetWithText(TextButton, 'Show all')).onPressed != null;
    expect(showAll(), isFalse);
    await w.tap(find.byTooltip('Hide Lid'));
    expect(t.getTopLeft(find.byTooltip('Hide Base')), at);
    expect(showAll(), isTrue);
  });

  testWidgets('a box without a picture says its name and size and how to see it', (t) async {
    final folder = ModelFolder();
    final data = modelData(folder, rackStl()).change({'picture': null});
    final w = ModelWorld(t, folder: folder, data: data);
    await w.pump();
    expect(find.text('rack.stl\n450 x 600 x 180 mm\nSelect to show the model'), findsOneWidget);
    await w.select();
    expect(find.textContaining('Select to show'), findsNothing);
  });

  testWidgets('it is called 3D model: its command, and a box without a name', (t) async {
    final w = ModelWorld(t, data: ModelData.empty());
    await w.pump();
    expect(w.canvas.currentState!.commands[ModelCommandIds.insert]!.label, '3D model');
    expect(find.bySemanticsLabel(RegExp(r'^3D model($|\n|,)')), findsWidgets);
  });

  group('a box of', () {
    const long = 'server-rack-shelf-bracket-v3.stl';

    Future<ModelWorld> sized(WidgetTester t, Size size, {bool isEmpty = false, double textScale = 1}) async {
      final folder = ModelFolder();
      final w = ModelWorld(
        t,
        folder: folder,
        size: size,
        data: isEmpty ? null : modelData(folder, rackStl(), name: long),
        pick: () async => null,
      );
      await w.pump(textScale: textScale);
      return w;
    }

    for (final (size, hasName) in [(const Size(320, 240), true), (const Size(160, 120), false)]) {
      testWidgets('${size.width} says its size, ${hasName ? 'after its name' : 'without the dot of a name left out'}', (
        t,
      ) async {
        final w = await sized(t, size);
        expect(w.status, hasName ? '$long · 450 x 600 x 180 mm' : '450 x 600 x 180 mm');
      });
    }

    testWidgets('240, turned: the size stays without the dot', (t) async {
      final w = await sized(t, const Size(240, 180));
      await w.select();
      await w.drag(const Offset(40, 20));
      expect(w.status, '450 x 600 x 180 mm');
    });

    testWidgets('a short name keeps its dot', (t) async {
      final folder = ModelFolder();
      final data = modelData(folder, rackStl()).change({'title': 'A'});
      final w = ModelWorld(t, folder: folder, size: const Size(220, 160), data: data);
      await w.pump();
      expect(w.status, 'A · 450 x 600 x 180 mm');
    });

    for (final (size, textScale, isShown) in [
      (const Size(320, 240), 1.0, true),
      (const Size(240, 180), 1.0, true),
      (const Size(160, 120), 1.0, false),
      (const Size(240, 240), 2.0, false),
    ]) {
      testWidgets('${size.width}, turned, text $textScale: Keep this view is ${isShown ? 'readable' : 'left out'}', (
        t,
      ) async {
        final w = await sized(t, size, textScale: textScale);
        await w.select();
        await w.drag(const Offset(40, 20));
        expect(w.control.viewport.place, isNotNull);
        expect(_keep, isShown ? findsOneWidget : findsNothing);
        if (isShown) {
          final text = t.renderObject<RenderBox>(_keep);
          expect(t.getRect(_keep).height / text.size.height, greaterThan(0.9), reason: 'not scaled down');
        }
      });
    }

    testWidgets('160 x 120 without a file shows its whole card', (t) async {
      final w = await sized(t, const Size(160, 120), isEmpty: true);
      void isWhole() {
        final card = t.getRect(find.byType(ModelCard)), room = t.getRect(w.surface);
        expect(card.top, greaterThanOrEqualTo(room.top));
        expect(card.bottom, lessThanOrEqualTo(room.bottom));
      }

      isWhole();
      await w.select();
      expect(find.text('Add file'), findsOneWidget);
      isWhole();
    });
  });

  for (final brightness in Brightness.values) {
    testWidgets('a choice of the panel has the focus ring: ${brightness.name}', (t) async {
      final folder = ModelFolder();
      final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
      await w.pump(window: const Size(1100, 1500), brightness: brightness);
      await w.enter();
      final chip = find.widgetWithText(ChoiceChip, 'mm');
      BorderSide side() {
        final material = find.descendant(of: chip, matching: find.byType(Material)).first;
        return (t.widget<Material>(material).shape! as OutlinedBorder).side;
      }

      final plain = side();
      Focus.of(t.element(find.text('mm'))).requestFocus();
      await w.settle();
      final accent = (brightness == Brightness.dark ? DesignColors.dark : DesignColors.light).accent;
      expect(side(), BorderSide(color: accent, width: 2));
      FocusManager.instance.primaryFocus!.unfocus();
      await w.settle();
      expect(side(), plain);
    });
  }

  testWidgets('a button is called what its command is', (t) async {
    final w = await _selected(t);
    final commands = w.canvas.currentState!.commands;
    expect(find.byTooltip(commands[CanvasCommands.focusView]!.label), findsOneWidget);
    await w.enter();
    final drawing = find.byType(ModelDrawing);
    final fit = find.descendant(of: drawing, matching: find.byTooltip(commands[ModelCommandIds.fit]!.label));
    expect(fit, findsOneWidget);
  });
}
