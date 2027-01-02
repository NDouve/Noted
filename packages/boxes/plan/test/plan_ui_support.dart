// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_box_plan/src/ui/plan_viewport.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_image_support.dart';
import 'plan_pages.dart';

export 'package:noted_box_plan/src/ui/plan_box_view.dart';
export 'plan_pages.dart';

const Key outsideKey = ValueKey('outside');

/// A page with one Plan box, and a text field beside the canvas.
final class PlanWorld {
  /// The details are closed unless [details], so the drawing has the window.
  /// Without [picks] the app gives the module no page picker.
  PlanWorld(
    this.t,
    PlanData data, {
    Size size = newPlanBoxSize,
    bool sealed = false,
    bool details = false,
    bool picks = true,
    String pageId = 'p',
    this.toolbar = ToolbarStyle.contextual,
    this.store,
    BoxCodec<PlanData>? codec,
  }) {
    module = PlanModule(codec: codec, pickPage: picks ? (_, _) => pages.choose() : null);
    if (!details) module.details.isOpen = false;
    var box = commitBox(createBox(module.codec, Bounds(40, 40, size.width, size.height)), module.codec, data);
    if (sealed) box = box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward'));
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: pageId, title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module, isDefault: true),
    );
    addTearDown(c.dispose);
  }

  final WidgetTester t;
  final ToolbarStyle toolbar;

  /// Of the page's files; null for a page that keeps none.
  final AttachmentStore? store;
  final PlanPages pages = PlanPages();
  late final PlanModule module;
  late final CanvasController c;
  late final String id;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();

  Future<void> pump({
    Size window = const Size(1000, 700),
    Brightness brightness = Brightness.light,
    bool field = true,
    bool touch = false,
    double textScale = 1,
    List<Widget> notices = const [],
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notedThemeData(brightness, touch: touch),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Column(
            children: [
              if (field) const SizedBox(height: 40, child: TextField(key: outsideKey)),
              Expanded(
                child: ListenableBuilder(
                  listenable: c,
                  builder: (_, _) => PageCanvas(
                    key: canvas,
                    controller: c,
                    toolbar: toolbar.layout,
                    disallowedTypes: c.disallowedTypes,
                    notices: notices,
                    attachments: store,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await settle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await t.pump();
    }
  }

  Future<void> enter() async {
    expect(c.enterFocusView(id), isTrue);
    await settle();
  }

  Finder get surface => find.byKey(planSurfaceKey);
  PlanBoxViewState get state => t.state(find.byType(PlanBoxView));
  PlanViewport get viewport => state.frame!.viewport;
  BoxRecord? get record => c.page.node(id) as BoxRecord?;
  String get status => t.widget<Text>(find.byKey(planStatusKey)).textSpan!.toPlainText();
  ActivePlan get plan => state.plan!;

  /// What the page holds.
  PlanData get saved => module.codec.decode(record!.data!.decode(), 1);
  bool get hasFocus => state.surfaceFocus.hasPrimaryFocus;

  Offset get middle => t.getCenter(surface);

  /// The place in the window of a point of the plan.
  Offset place(PlanPoint point) => t.getTopLeft(surface) + viewport.toScreen(point);

  /// The point of the plan under a place in the window.
  PlanPoint under(Offset global) => viewport.toPlan(global - t.getTopLeft(surface));

  Future<void> key(LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await settle();
  }

  Future<void> click(Offset at, {int buttons = kPrimaryButton}) async {
    await t.tapAt(at, kind: PointerDeviceKind.mouse, buttons: buttons);
    await t.pump(const Duration(milliseconds: 400));
    await settle();
  }

  /// Turns the wheel over [at].
  Future<void> wheel(Offset at, double by, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    await t.sendEventToBinding(PointerScrollEvent(position: at, scrollDelta: Offset(0, by), kind: kind));
    await settle();
  }

  /// Gives the page [data] for the box, as sync does.
  void outside(PlanData data) => c.applyExternal(
    c.page.replaceNode(commitBox(record!, module.codec, data, device: 'other', at: 1900000000000)),
    save: false,
  );
}

/// What assistive technology is told from now on.
List<String> announced(WidgetTester t) {
  final said = <String>[], messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (message) async {
    if (message case {'type': 'announce', 'data': {'message': final String text}}) said.add(text);
    return null;
  });
  addTearDown(() => messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, null));
  return said;
}

/// Shows [data] in the module's view without a page, as a preview does.
Future<PlanBoxViewState> pumpView(WidgetTester t, PlanData data, {Size size = const Size(480, 360)}) async {
  await _pumpAlone(t, data, size, offscreen: false, textScale: 1);
  return t.state(find.byType(PlanBoxView));
}

/// Around the picture that [pumpPicture] shows.
const Key pictureBoundaryKey = ValueKey('picture-boundary');

/// Shows the picture of [data] in a box of [size], as the host does to export
/// it; [module] can hold the picture of its tracing image.
Future<void> pumpPicture(
  WidgetTester t,
  PlanData data, {
  Size size = newPlanBoxSize,
  double textScale = 1,
  PlanModule? module,
}) async {
  t.view.physicalSize = const Size(6000, 6000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await _pumpAlone(t, data, size, offscreen: true, textScale: textScale, module: module);
}

Future<void> _pumpAlone(
  WidgetTester t,
  PlanData data,
  Size size, {
  required bool offscreen,
  required double textScale,
  PlanModule? module,
}) async {
  final shown = module ?? PlanModule();
  await t.pumpWidget(
    MaterialApp(
      theme: offscreen ? notedPaperThemeData() : notedThemeData(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Center(
        child: SizedBox.fromSize(
          size: size,
          child: RepaintBoundary(
            key: pictureBoundaryKey,
            child: Material(
              child: Builder(
                builder: (context) => shown.hostBuild(
                  context,
                  BoxBinding(
                    boxId: 'b',
                    data: data,
                    bounds: Offset.zero & size,
                    readOnly: true,
                    autoHeight: false,
                    autofocus: false,
                    commit: (_) {},
                    requestBounds: (_) {},
                    offscreen: offscreen,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Keeps the lines and the texts that are painted on it.
final class PaintedCanvas implements Canvas {
  final List<({Offset a, Offset b, double width})> lines = [];
  final List<Rect> texts = [];

  double get longest => lines.fold(0, (most, line) => math.max(most, (line.b - line.a).distance));

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final arguments = invocation.positionalArguments;
    if (invocation.memberName == #drawRawPoints && arguments[0] == ui.PointMode.lines) {
      final points = arguments[1] as Float32List, width = (arguments[2] as Paint).strokeWidth;
      for (var i = 0; i + 3 < points.length; i += 4) {
        lines.add((a: Offset(points[i], points[i + 1]), b: Offset(points[i + 2], points[i + 3]), width: width));
      }
    }
    if (invocation.memberName == #drawParagraph) {
      final paragraph = arguments[0] as ui.Paragraph, at = arguments[1] as Offset;
      texts.add(at & Size(paragraph.longestLine, paragraph.height));
    }
    return null;
  }
}

/// Has the texts of a test file in the app's font, for all that is measured or
/// looked at.
Future<void> loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

/// The colors of the two outer pixels in the middle of the left side of
/// [button], as they are painted.
Future<List<Color>> leftSideOf(WidgetTester t, Finder button) async {
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  final material = find.descendant(of: button, matching: find.byType(Material));
  final box = t.renderObject<RenderBox>(material.evaluate().isEmpty ? button : material.first);
  RenderObject boundary = box;
  while (!boundary.isRepaintBoundary) {
    boundary = boundary.parent!;
  }
  final at = box.localToGlobal(Offset(0, box.size.height / 2), ancestor: boundary);
  // ignore: invalid_use_of_protected_member
  final image = (boundary.layer! as OffsetLayer).toImageSync(at & const Size(4, 1));
  final colors = [
    for (final x in [0, 1]) (await t.runAsync(() => colorAt(image, x, 0)))!,
  ];
  image.dispose();
  return colors;
}
