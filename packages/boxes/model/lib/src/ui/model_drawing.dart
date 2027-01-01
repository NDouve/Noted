// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../model_model.dart';
import 'model_control.dart';
import 'model_controls.dart';
import 'model_loader.dart';
import 'model_measure_painter.dart';
import 'model_navigation.dart';
import 'model_words_ui.dart';
import 'on_screen.dart';

const Key modelSurfaceKey = ValueKey('model-surface');
const Key modelFrameKey = ValueKey('model-frame');
const Key modelPictureKey = ValueKey('model-picture');
const Key modelStatusKey = ValueKey('model-status');
const Key modelProgressKey = ValueKey('model-progress');

/// The drawing of a box and the line under it: the model when it is loaded,
/// else the saved picture, with what there is to say over it.
class ModelDrawing extends StatelessWidget {
  const ModelDrawing({
    super.key,
    required this.control,
    required this.navigation,
    required this.surfaceFocus,
    required this.showsFocus,
    required this.isLive,
    required this.onScreen,
    required this.onVisibility,
    required this.onOpen,
    required this.onTogglePanel,
    required this.isPanelOpen,
  });

  final ModelControl control;
  final ModelNavigation navigation;
  final FocusNode surfaceFocus;
  final bool showsFocus;

  /// Selected or in Focus view.
  final bool isLive;
  final bool onScreen;
  final ValueChanged<bool>? onVisibility;
  final VoidCallback? onOpen;
  final VoidCallback? onTogglePanel;
  final bool isPanelOpen;

  /// The drawing's colors: the data's background, or the theme's.
  static DesignColors? _colorsOf(ModelBackground? background) => switch (background) {
    ModelBackground.light => DesignColors.light,
    ModelBackground.dark => DesignColors.dark,
    null => null,
  };

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), small = NotedTypography.of(context).small;
    final line = [
      metrics.controlSize,
      MediaQuery.textScalerOf(context).scale(small.fontSize!) * small.height! + 2 * metrics.space1,
    ].reduce((a, b) => a > b ? a : b);
    return LayoutBuilder(
      builder: (context, constraints) {
        // A box too small for both shows the model, or the words for none.
        final hasStatus = constraints.maxHeight >= (control.hasNoFile ? 4 : 3) * line && constraints.maxWidth >= 120;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _area(context)),
            if (hasStatus) SizedBox(height: line, child: _status(context, constraints.maxWidth)),
          ],
        );
      },
    );
  }

  Widget _area(BuildContext context) {
    final data = control.data, loader = control.loader, viewport = control.viewport;
    final theme = Theme.of(context).colorScheme, own = _colorsOf(data.background);
    final back = own?.surface ?? theme.surface;
    control.look = (back: back, ink: _inkOf(context, own));
    final size = modelSizeWords(data);
    final state = loader.state == ModelLoad.loading ? ModelText.loading : loader.message;
    Widget drawing = LayoutBuilder(
      builder: (context, constraints) => ListenableBuilder(
        listenable: viewport,
        builder: (context, _) {
          viewport.show(
            loader.renderer != null && loader.isReady ? loader.renderer : null,
            loader.description,
            data,
            constraints.biggest,
            MediaQuery.devicePixelRatioOf(context),
            visible: onScreen,
          );
          navigation
            ..canTurn = isLive && viewport.camera != null
            ..isFocus = control.isInFocusView;
          return _picture(context, back, control.look!.ink);
        },
      ),
    );
    if (onVisibility case final changed?) drawing = OnScreen(onChanged: changed, child: drawing);
    final turns = isLive && loader.isReady;
    drawing = Listener(
      key: modelSurfaceKey,
      behavior: HitTestBehavior.opaque,
      onPointerHover: navigation.hover,
      onPointerDown: (event) {
        if (control.isInFocusView) surfaceFocus.requestFocus();
        navigation.down(event);
      },
      onPointerMove: navigation.move,
      onPointerUp: navigation.up,
      onPointerCancel: navigation.up,
      onPointerSignal: navigation.signal,
      onPointerPanZoomStart: navigation.trackpadStart,
      onPointerPanZoomUpdate: navigation.trackpadUpdate,
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        // Claimed, so a drag turns the model and doesn't move the page.
        gestures: {
          if (turns)
            EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
              EagerGestureRecognizer.new,
              (_) {},
            ),
        },
        child: ListenableBuilder(
          listenable: control.measure,
          builder: (context, child) => MouseRegion(
            cursor: control.measure.isOn
                ? SystemMouseCursors.precise
                : turns
                ? SystemMouseCursors.grab
                : MouseCursor.defer,
            child: child,
          ),
          child: drawing,
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Semantics(
          container: true,
          explicitChildNodes: true,
          label: [
            modelName(data) == ModelText.name ? ModelText.name : '${ModelText.name}: ${modelName(data)}',
            ?size,
            ?state,
          ].join(', '),
          child: Focus(
            focusNode: surfaceFocus,
            onKeyEvent: (node, event) => control.isInFocusView
                ? modelKey(
                    viewport,
                    control.measure,
                    event,
                    undo: () => control.canvas?.undo(),
                    redo: () => control.canvas?.redo(),
                    onMeasure: control.canEdit && control.hasModel ? control.measure.toggle : null,
                  )
                : KeyEventResult.ignored,
            child: drawing,
          ),
        ),
        if (showsFocus)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: theme.primary, width: 2)),
            ),
          ),
        ..._over(context),
      ],
    );
  }

  ModelInk _inkOf(BuildContext context, DesignColors? own) {
    final theme = Theme.of(context).colorScheme;
    return (
      line: own?.accent ?? theme.primary,
      around: own?.surface ?? theme.surface,
      words: own?.text ?? theme.onSurface,
      text: NotedTypography.of(context).small.apply(fontSizeFactor: MediaQuery.textScalerOf(context).scale(1)),
    );
  }

  Widget _picture(BuildContext context, Color back, ModelInk ink) {
    final data = control.data, viewport = control.viewport;
    final Widget? shown;
    if (viewport.image case final image?) {
      final frame = CustomPaint(key: modelFrameKey, size: Size.infinite, painter: _FramePainter(image));
      final camera = viewport.shown;
      // Over the drawing while the box is selected or open; the saved picture
      // has none.
      shown = !isLive || camera == null
          ? frame
          : ListenableBuilder(
              listenable: control.measure,
              builder: (context, child) => CustomPaint(
                foregroundPainter: _MeasurePainter(
                  camera: camera,
                  data: data,
                  ink: ink,
                  first: control.measure.first,
                  hover: control.measure.hover,
                ),
                child: child,
              ),
              child: frame,
            );
    } else if (data.pictureBytes case final bytes?) {
      shown = Image.memory(
        bytes,
        key: modelPictureKey,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    } else {
      shown = null;
    }
    return ClipRect(
      child: ColoredBox(
        color: back,
        child: SizedBox.expand(child: shown),
      ),
    );
  }

  /// Words and buttons over the drawing, outside what a drag claims.
  List<Widget> _over(BuildContext context) {
    final data = control.data, loader = control.loader;
    final metrics = NotedMetrics.of(context);
    final busy = control.isAdding || loader.state == ModelLoad.loading;
    final addable = control.hasNoFile && control.canEdit && control.module.pickFile != null;
    // Without a picture there is nothing to see until the box is selected.
    final unseen =
        data.file != null && data.pictureBytes == null && !isLive && control.canvas != null && loader.message == null;
    final empty = data.file != null
        ? null
        : !control.hasNoFile
        ? ModelText.unavailable
        : !control.canEdit
        ? ModelText.emptyReadOnly
        : isLive
        ? ModelText.emptyHere
        : ModelText.empty;
    return [
      if (busy)
        Positioned(
          key: modelProgressKey,
          left: 0,
          right: 0,
          top: 0,
          child: LinearProgressIndicator(
            semanticsLabel: control.isAdding ? ModelText.adding : ModelText.loading,
            // Still where motion is off.
            value: MediaQuery.disableAnimationsOf(context) ? 0.5 : null,
          ),
        ),
      Positioned(
        left: 0,
        right: 0,
        top: metrics.space1,
        bottom: 0,
        child: Align(
          alignment: empty != null || unseen ? Alignment.center : Alignment.bottomCenter,
          child: SingleChildScrollView(
            primary: false,
            physics: control.isInFocusView ? null : const NeverScrollableScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (empty != null && !control.isAdding)
                  ModelCard(
                    text: empty,
                    action: addable && isLive
                        ? ModelTextButton(label: ModelText.addFile, onPressed: control.addFile)
                        : null,
                  ),
                if (unseen)
                  IgnorePointer(
                    child: ModelCard(text: [modelName(data), ?modelSizeWords(data), ModelText.selectToShow].join('\n')),
                  ),
                if (busy)
                  IgnorePointer(child: ModelCard(text: control.isAdding ? ModelText.adding : ModelText.loading)),
                if (!busy && loader.message != null)
                  ModelCard(
                    text: loader.message!,
                    action: loader.state == ModelLoad.stopped
                        ? ModelTextButton(label: ModelText.tryAgain, onPressed: loader.retry)
                        : null,
                  ),
                ListenableBuilder(
                  listenable: control.viewport,
                  builder: (context, _) => control.viewport.isIncomplete
                      ? const IgnorePointer(child: ModelCard(text: ModelText.incomplete))
                      : const SizedBox.shrink(),
                ),
                if (control.notice case final notice?) ModelCard(text: notice, onClose: control.closeNotice),
              ],
            ),
          ),
        ),
      ),
    ];
  }

  /// On the page, once the model is seen another way than the box keeps.
  Widget _keep(BuildContext context, double width) => ListenableBuilder(
    listenable: control.viewport,
    builder: (context, _) {
      final viewport = control.viewport;
      final data = control.data;
      final isKept = viewport.isKept(data, isTooDense: control.isTooDense(data));
      if (viewport.place == null && data.view == null || isKept) return const SizedBox.shrink();
      // Left out where it would be too small to read: the panel has it too.
      final words = _widthOf(
        context,
        ModelText.keepView,
        NotedTypography.of(context).small.copyWith(fontWeight: FontWeight.w600),
      );
      if (words + 2 * NotedMetrics.of(context).space2 > width / 2) return const SizedBox.shrink();
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width / 2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: ModelTextButton(label: ModelText.keepView, isOutlined: true, onPressed: control.keepView),
        ),
      );
    },
  );

  static double _widthOf(BuildContext context, String words, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: words, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  Widget _status(BuildContext context, double boxWidth) {
    final data = control.data, metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small.copyWith(color: colors.onSurfaceVariant);
    final named = data.file != null || data.title.isNotEmpty ? modelName(data) : null, size = modelSizeWords(data);
    final words = [?named, ?size].join(' · ');
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Padding(
        padding: EdgeInsets.only(left: metrics.space3, right: metrics.space1),
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                message: words,
                excludeFromSemantics: true,
                // The size keeps its room: the name is what is cut.
                child: LayoutBuilder(
                  key: modelStatusKey,
                  builder: (context, constraints) {
                    // A name without room for a few letters is left out, with its dot.
                    final room = size == null
                        ? double.infinity
                        : constraints.maxWidth - _widthOf(context, ' · $size', style);
                    final least = MediaQuery.textScalerOf(context).scale(style.fontSize!) * 2;
                    final shown = named == null || room < least && room < _widthOf(context, named, style) ? null : named;
                    return Row(
                      children: [
                        if (shown != null || size == null)
                          Flexible(
                            child: Text(shown ?? '', style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                        if (size != null)
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                            child: Text(
                              shown == null ? size : ' · $size',
                              style: style,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
            if (!control.isInFocusView && isLive && control.canEdit && control.hasModel) _keep(context, boxWidth),
            if (onOpen != null)
              ModelIconButton(label: ModelText.focusView, icon: Icons.open_in_full_rounded, onPressed: onOpen),
            if (control.isInFocusView) ...[
              ModelIconButton(
                label: ModelText.fit,
                icon: Icons.fit_screen_rounded,
                onPressed: control.hasModel ? control.viewport.fit : null,
              ),
              ModelIconButton(
                label: 'Panel',
                icon: Icons.view_sidebar_outlined,
                isOn: isPanelOpen,
                onPressed: onTogglePanel,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A frame stretched over the whole drawing.
class _FramePainter extends CustomPainter {
  const _FramePainter(this.image);

  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawImageRect(
    image,
    Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.medium,
  );

  @override
  bool shouldRepaint(_FramePainter old) => !identical(old.image, image);
}

final class _MeasurePainter extends CustomPainter {
  const _MeasurePainter({required this.camera, required this.data, required this.ink, this.first, this.hover});

  final ModelCamera camera;
  final ModelData data;
  final ModelInk ink;
  final ModelPoint? first;
  final ModelHit? hover;

  @override
  void paint(Canvas canvas, Size size) =>
      paintModelMeasurements(canvas, camera, data, ink, first: first, hover: hover);

  @override
  bool shouldRepaint(_MeasurePainter old) =>
      old.camera != camera || old.data != data || old.ink != ink || old.first != first || old.hover != hover;
}
