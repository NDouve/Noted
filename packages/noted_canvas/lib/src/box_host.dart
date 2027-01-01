// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show TargetPlatform, ValueListenable, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ContainerLayer, Layer, RenderObject, RenderOffstage;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:noted_core/noted_core.dart';

import 'attachment_store.dart';
import 'box_module.dart';
import 'canvas_controller.dart';
import 'geometry.dart';
import 'issue_tap_target.dart';
import 'noted_colors.dart';
import 'noted_theme.dart';
import 'page_find.dart';

/// Width of the resize strip on each edge, centred on the edge.
const double boxHandleSize = 10;

/// Height of the drag grip above a box.
const double boxGripHeight = 14;

/// How the canvas shows a box while Focus view is on (`normal` while it is
/// off).
enum BoxPresentation {
  normal,

  /// Another box is in Focus view: offstage, with no focus and no pointer, its
  /// state kept.
  hidden,

  /// This box is in Focus view: no grip, handles or border.
  focused,
}

enum _Edge { left, right, bottom, bottomLeft, bottomRight }

/// An [Offstage] that forgets what its child painted and its semantics when it
/// hides it. Nothing updates either while it is offstage, so they would keep an
/// encrypted box's editor and its text after the box locked.
class _HiddenBox extends Offstage {
  const _HiddenBox({required super.offstage, required super.child});

  @override
  RenderOffstage createRenderObject(BuildContext context) => _RenderHiddenBox(offstage: offstage);
}

class _RenderHiddenBox extends RenderOffstage {
  _RenderHiddenBox({super.offstage});

  // Its own layer, so that every layer below is found from it.
  @override
  bool get isRepaintBoundary => true;

  @override
  set offstage(bool value) {
    final hides = value && !offstage;
    super.offstage = value;
    if (!hides) return;
    child?.clearSemantics();
    if (layer case final ContainerLayer painted) _empty(painted);
    child?.visitChildren(_repaintLater);
    child?.markNeedsPaint();
  }

  static void _empty(ContainerLayer layer) {
    Layer? child = layer.firstChild;
    while (child != null) {
      final next = child.nextSibling;
      if (child is ContainerLayer) _empty(child);
      child = next;
    }
    layer.removeAllChildren();
  }

  // An emptied layer is drawn again when the box is shown.
  static void _repaintLater(RenderObject child) {
    child.markNeedsPaint();
    child.visitChildren(_repaintLater);
  }
}

/// One node on the canvas: its frame, drag grip and resize handles around
/// either its module's widget or, for a box this device can't run, its
/// read-only snapshot (0035).
class BoxHost extends StatefulWidget {
  const BoxHost({
    super.key,
    required this.node,
    required this.controller,
    required this.childOrigin,
    required this.scaleOf,
    required this.onGripTap,
    this.onKeyboardOpen,
    this.openers,
    this.readOnly = false,
    this.find,
    this.attachments,
    this.insertFilesBeside,
    this.disallowedTypes = const {},
    this.onIssueTap,
    this.multiTouch,
    this.inkedBy,
    this.typeName,
    this.toolActive,
    this.presentation = BoxPresentation.normal,
    this.fillSize,
  });

  final BoxPresentation presentation;

  /// The size a focused box is laid out at, instead of its own; null keeps its
  /// own size.
  final Size? fillSize;

  /// The user-facing name of a box type, for the grip's accessible name.
  final String? Function(String typeId)? typeName;

  /// Whether a canvas tool is picked: the multi-selection key does nothing then.
  final bool Function()? toolActive;

  /// True for a pointer that takes no click on a box here: a pen going to a
  /// tool (over Select), or a resting hand. The box then takes no click from it.
  final bool Function(PointerEvent e)? inkedBy;

  /// True while a two-finger gesture is on the canvas: a box being moved or
  /// resized stops where it is, and none starts.
  final ValueListenable<bool>? multiTouch;

  final CanvasNode node;

  /// Opens the issue dialog for just this box. The warning chip on a box with
  /// an issue (a conflict, or a landed marker) calls it; null shows no chip.
  final void Function(String boxId)? onIssueTap;

  /// Box types this page doesn't allow: their boxes show the saved snapshot
  /// read-only, like a switched-off module (0035).
  final Set<String> disallowedTypes;
  final CanvasController controller;

  /// Show every box with its module's read-only view and without grip,
  /// handles or conflict badge.
  final bool readOnly;

  /// Find on page: the boxes with a match are framed, and the module is told
  /// what is being looked for (Box API 0.6).
  final PageFind? find;

  /// World position of the canvas child's top-left corner.
  final Offset childOrigin;

  /// Current zoom, read when it is needed (to turn pointer movement into
  /// page distance), so that zooming does not rebuild every box.
  final ValueGetter<double> scaleOf;

  /// Called when the grip is clicked, so the canvas can take focus.
  final VoidCallback onGripTap;

  /// Called when Enter on the strip opened the box, so the canvas can show it.
  final VoidCallback? onKeyboardOpen;

  /// Where the box puts what Enter on its strip does, by id, while it is built.
  final Map<String, VoidCallback>? openers;

  /// The page's images and files, handed to the module (Box API 0.7).
  final AttachmentStore? attachments;

  /// Creates boxes for files beside the box [boxId] (Box API 0.7).
  final void Function(String boxId, List<IncomingFile> files)? insertFilesBeside;

  @override
  State<BoxHost> createState() => _BoxHostState();
}

class _BoxHostState extends State<BoxHost> {
  bool _hover = false;
  bool _autofocus = false;
  bool _focusWhenReady = false;

  // Decoded data, cached by the identity of the raw data it came from. After
  // a commit the module's own object is cached, so it gets it back unchanged.
  RawJson? _decodedFrom;
  bool _decodedOff = false;
  BoxResolution? _resolution;

  // The record the module last got from a build or committed: what its next
  // commit is based on.
  BoxRecord? _shown;

  // The copy placed beside a replaced box since the module's last build (see
  // [_placeBeside]).
  BoxRecord? _placed;

  Offset? _gestureStart;
  Bounds? _gestureBounds;

  @override
  void initState() {
    super.initState();
    _autofocus = widget.controller.takeAutofocus(widget.node.id);
    widget.openers?[widget.node.id] = _openAsked;
    widget.multiTouch?.addListener(_multiTouchChanged);
    widget.controller.editorFocusHeld.addListener(_holdChanged);
  }

  @override
  void didUpdateWidget(BoxHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.editorFocusHeld.removeListener(_holdChanged);
      widget.controller.editorFocusHeld.addListener(_holdChanged);
    }
    if (oldWidget.multiTouch != widget.multiTouch) {
      oldWidget.multiTouch?.removeListener(_multiTouchChanged);
      widget.multiTouch?.addListener(_multiTouchChanged);
    }
  }

  @override
  void dispose() {
    if (widget.openers?[widget.node.id] == _openAsked) widget.openers?.remove(widget.node.id);
    widget.multiTouch?.removeListener(_multiTouchChanged);
    widget.controller.editorFocusHeld.removeListener(_holdChanged);
    _contentFocus.dispose();
    _chromeFocus.dispose();
    super.dispose();
  }

  // The box content's focus, read again when a hold on the editor focus ends.
  bool _chromeFocused = false;

  final FocusNode _chromeFocus =FocusNode(debugLabel: 'BoxHost chrome');

  final FocusNode _contentFocus = FocusNode(
    debugLabel: 'BoxHost content',
    canRequestFocus: false,
    skipTraversal: true,
  );

  // The host's hold on the editor focus ended: report the focus the editor
  // really has now, which was not reported while it was held.
  void _holdChanged() {
    final c = widget.controller;
    if (c.editorFocusHeld.value || !mounted) return;
    final id = widget.node.id;
    if (!_contentFocus.hasFocus && c.editingId == id) c.setEditing(id, false);
  }

  bool get _multiTouchOn => widget.multiTouch?.value ?? false;

  void _multiTouchChanged() {
    if (_multiTouchOn) _end();
  }

  BoxResolution _resolve(BoxRecord box) {
    final raw = box.data;
    // A type the page disallows is never decoded: it shows from its snapshot
    // and can be selected for Delete only (0111, 0166).
    final off = widget.disallowedTypes.contains(box.typeId);
    if (_resolution == null || !identical(raw, _decodedFrom) || off != _decodedOff) {
      _resolution = off
          ? const UnsupportedBox(UnsupportedReason.disabled)
          : widget.controller.modules.codecs.resolve(box);
      _decodedFrom = raw;
      _decodedOff = off;
    }
    return _resolution!;
  }

  @override
  Widget build(BuildContext context) {
    // The page's current node, not the one this widget was built with: a
    // content commit doesn't rebuild the canvas, so a rebuild for another
    // reason (hover, a menu opening) must not hand the module older data.
    final node = widget.controller.page.node(widget.node.id) ?? widget.node;
    final b = node.bounds;
    if (b == null) {
      return const Positioned(left: 0, top: 0, child: SizedBox.shrink());
    }

    final c = widget.controller;
    BoxModule<Object?>? module;
    LiveBox? live;
    if (node is BoxRecord) {
      final r = _resolve(node);
      if (r is LiveBox && !widget.disallowedTypes.contains(node.typeId)) {
        live = r;
        _shown = node;
        _placed = null;
        module = c.modules.moduleFor(node.typeId);
      }
    }
    final readOnly = widget.readOnly || c.readOnly;
    // A sealed box renders read-only (its module's view), but unlike a
    // read-only page it keeps the issue tap, selection, move, resize and
    // delete: only its record can't change.
    final sealed = node is BoxRecord && node.isSealed;
    final editable = module != null && live != null && !readOnly;
    final hidden = widget.presentation == BoxPresentation.hidden;
    final focused = widget.presentation == BoxPresentation.focused;
    final fill = focused ? widget.fillSize : null;
    final conflicted = node is BoxRecord && node.isConflicted;
    final landed = node is BoxRecord && node.landed != null;
    final labelText = _labelText(node);
    // Filling the area, the tags sit in a band above the content instead of on
    // the box's top edge, which is the area's.
    final chipShown = (conflicted || landed) && !readOnly && widget.onIssueTap != null;
    final band = fill != null && (chipShown || labelText != null) ? _fillBand : 0.0;
    final w = fill?.width ?? b.width;
    final h = fill == null ? b.height : math.max(1.0, fill.height - band);
    final tagTop = fill == null ? boxGripHeight - _badgeHeight / 2 : boxGripHeight + (_fillBand - _badgeHeight) / 2;
    final liveBox = live;
    // A box of a type the page disallows (not a switched-off module's box) can
    // be selected, for Delete only (0166): no grip, no handles, no editor.
    // A module that is also switched off app-wide has no codec: delete would
    // do nothing, so it isn't selectable.
    final deletable =
        node is BoxRecord &&
        widget.disallowedTypes.contains(node.typeId) &&
        c.modules.codecs.codecFor(node.typeId) != null &&
        !readOnly;
    final selected = c.selectedId == node.id;
    final editing = c.editingId == node.id;
    const m = boxHandleSize / 2;

    Widget content;
    if (module != null && liveBox != null) {
      content = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        focusNode: _contentFocus,
        onFocusChange: (focused) {
          // While the host holds the editor focus (a menu has it for a
          // moment), losing it is not the end of editing.
          if (!focused && c.editorFocusHeld.value) return;
          // A box Focus view hides doesn't become the one being edited.
          if (focused && _hiddenByFocusView) return;
          if (focused) _autofocus = _focusWhenReady = false;
          c.setEditing(node.id, focused);
        },
        child: module.hostBuild(
          context,
          BoxBinding(
            boxId: node.id,
            data: liveBox.data,
            bounds: Rect.fromLTWH(b.x, b.y, w, h),
            readOnly: readOnly || sealed,
            focusView: focused,
            hidden: hidden,
            autoHeight: fill == null && c.isAutoHeight(node as BoxRecord),
            autofocus: _autofocus || (_focusWhenReady && selected && !hidden),
            commit: (data) => _commit(node.id, liveBox.codec, data),
            // A box that fills the area keeps its bounds in the page.
            requestBounds: fill != null ? (_) {} : (r) => _requestBounds(node.id, r),
            find: widget.find?.boxFind,
            attachments: widget.attachments,
            insertFilesBeside: widget.insertFilesBeside == null
                ? null
                : (files) => widget.insertFilesBeside!(node.id, files),
          ),
        ),
      );
      if (editable) {
        content = Listener(
          onPointerDown: _contentDown,
          onPointerUp: (e) => _contentUp(e, node.id),
          child: content,
        );
      }
    } else {
      content = UnsupportedBoxView(
        text: switch (node) {
          BoxRecord() => node.snapshotText,
          ForeignNode() => node.text ?? '',
        },
        // Never for an encrypted box, whatever its header holds (invariant 3).
        picture: node is BoxRecord && !isEncryptedBox(node) ? node.rawPicture : null,
        label: node is BoxRecord
            ? (widget.disallowedTypes.contains(node.typeId)
                  ? 'Not allowed on this page'
                  : 'Editable on other devices')
            : 'Not a Noted box (${(node as ForeignNode).nodeType ?? 'unknown'})',
      );
      if (deletable) {
        content = Listener(
          onPointerDown: _contentDown,
          onPointerUp: (e) => _contentUp(e, node.id),
          child: content,
        );
      }
    }

    final scheme = Theme.of(context).colorScheme;
    final noted = NotedColors.of(context);
    final metrics = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final frameless = module?.frameStyle == BoxFrameStyle.framelessUntilSelected;
    final member = c.multiSelection.contains(node.id);
    final lit = !focused && (selected || editing || member);
    final showGrip = editable && (_hover || selected || editing);
    final top = boxGripHeight + band;

    return Positioned(
      left: b.x - widget.childOrigin.dx - m,
      top: b.y - widget.childOrigin.dy - boxGripHeight,
      width: w + 2 * m,
      height: h + top + m,
      // Always in the tree, so a change of presentation keeps every element
      // (the editor's state is the one it had).
      child: _HiddenBox(
        offstage: hidden,
        child: ExcludeFocus(
        excluding: hidden,
        child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // The frame's fill, and the selection ring (shadow-selected).
            // A frameless box (drawing) has neither.
            if (!frameless)
              Positioned(
                left: m,
                top: boxGripHeight,
                width: w,
                height: h + band,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('box-frame-fill'),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: fill == null ? metrics.borderLg : null,
                      boxShadow: lit ? metrics.shadowSelected : null,
                    ),
                  ),
                ),
              ),
            Positioned(
              left: m,
              top: top,
              width: w,
              height: h,
              child: ClipRRect(
                borderRadius: frameless || fill != null
                    ? BorderRadius.zero
                    : BorderRadius.circular(metrics.radiusLg - 1),
                child: content,
              ),
            ),
            // The border: 1px border-box idle, 2px accent selected, 2px
            // conflict. A frameless box shows a dashed accent outline only
            // while selected.
            if (conflicted)
              Positioned(
                left: m,
                top: boxGripHeight,
                width: w,
                height: h + band,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('conflict-frame'),
                    decoration: BoxDecoration(
                      borderRadius: metrics.borderLg,
                      border: Border.fromBorderSide(
                        BorderSide(color: noted.conflict, width: 2),
                      ),
                    ),
                  ),
                ),
              )
            else if (frameless && lit)
              Positioned(
                left: m,
                top: boxGripHeight,
                width: w,
                height: h + band,
                child: IgnorePointer(
                  child: CustomPaint(
                    key: const ValueKey('box-frame-dashed'),
                    painter: DashedOutlinePainter(
                      color: scheme.primary,
                      radius: metrics.radiusLg,
                      strokeWidth: 2,
                      dash: 6,
                      gap: 4,
                    ),
                  ),
                ),
              )
            else if (!frameless && !focused)
              Positioned(
                left: m,
                top: boxGripHeight,
                width: w,
                height: h + band,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('box-frame-border'),
                    decoration: BoxDecoration(
                      borderRadius: metrics.borderLg,
                      border: Border.all(
                        color: lit ? scheme.primary : scheme.outlineVariant,
                        width: lit ? 2 : 1,
                      ),
                    ),
                  ),
                ),
              ),
            // A box that landed on another: a red outline until it is placed.
            if (landed)
              Positioned(
                left: m,
                top: boxGripHeight,
                width: w,
                height: h + band,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('landed-frame'),
                    decoration: BoxDecoration(
                      borderRadius: metrics.borderLg,
                      border: Border.fromBorderSide(
                        BorderSide(color: scheme.error, width: 3),
                      ),
                    ),
                  ),
                ),
              ),
            // Find on page: a frame around every box with a match, stronger
            // on the one that holds the current match.
            if (widget.find != null)
              Positioned(
                left: m,
                top: boxGripHeight,
                width: w,
                height: h + band,
                child: IgnorePointer(
                  child: ListenableBuilder(
                    listenable: widget.find!,
                    builder: (context, _) {
                      final f = widget.find!;
                      if (!f.isOpen || !f.matchedBoxIds.contains(node.id)) {
                        return const SizedBox.shrink();
                      }
                      final current = f.currentMatch?.boxId == node.id;
                      return DecoratedBox(
                        key: ValueKey(
                          current ? 'find-frame-current' : 'find-frame-match',
                        ),
                        decoration: BoxDecoration(
                          borderRadius: metrics.borderLg,
                          border: Border.all(
                            color: current
                                ? scheme.tertiary
                                : scheme.tertiary.withValues(alpha: 0.55),
                            width: current ? 3 : 1.5,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            if (editable && !focused) ...[
              Positioned(
                left: m,
                top: 0,
                width: w,
                height: boxGripHeight,
                // The chrome is keyboard reachable: Ctrl+Shift+Space (Cmd+Shift
                // on macOS) adds the box to the multi-selection or removes it,
                // Enter opens it.
                child: Focus(
                  focusNode: _chromeFocus,
                  onKeyEvent: (_, e) => _chromeKey(e),
                  onFocusChange: (f) => setState(() => _chromeFocused = f),
                  child: Semantics(
                  label: node is BoxRecord
                      ? (widget.typeName?.call(node.typeId) ?? 'Box')
                      : 'Box',
                  hint: defaultTargetPlatform == TargetPlatform.macOS
                      ? 'Enter opens it, Command Shift Space adds it to the selection'
                      : 'Enter opens it, Control Shift Space adds it to the selection',
                  selected: member,
                  child: MouseRegion(
                  key: ValueKey('box-chrome-${node.id}'),
                  cursor: SystemMouseCursors.move,
                  child: DecoratedBox(
                  key: _chromeFocused ? const ValueKey('box-chrome-focus') : null,
                  decoration: _chromeFocused
                      ? BoxDecoration(
                          border: Border.all(color: scheme.primary, width: 2),
                          borderRadius: metrics.borderSm,
                        )
                      : const BoxDecoration(),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    dragStartBehavior: DragStartBehavior.down,
                    onTap: () {
                      widget.onGripTap();
                      c.select(node.id);
                    },
                    onPanStart: (d) => _begin(d.globalPosition),
                    onPanUpdate: (d) => _update(d.globalPosition, null),
                    onPanEnd: (_) => _end(),
                    onPanCancel: _end,
                    child: showGrip
                        ? Center(
                            child: DecoratedBox(
                              key: const ValueKey('box-grip'),
                              decoration: BoxDecoration(
                                color: lit
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                                borderRadius: metrics.borderFull,
                              ),
                              child: SizedBox(
                                width: metrics.space6,
                                height: metrics.space1,
                              ),
                            ),
                          )
                        : const SizedBox.expand(),
                  ),
                  ),
                ),
                ),
                ),
              ),
              if (!member) _handle(_Edge.left, b),
              if (!member) _handle(_Edge.right, b),
              if (!member) _handle(_Edge.bottom, b),
              if (!member) _handle(_Edge.bottomLeft, b),
              if (!member) _handle(_Edge.bottomRight, b),
              if (selected || editing) ..._handleSquares(b, scheme, metrics),
            ],
            // The box label: a small neutral tag on the top edge, left. It
            // takes no pointer, so the grip under it still moves the box.
            if (labelText case final text?)
              Positioned(
                left: m + metrics.space2,
                top: tagTop,
                height: _badgeHeight,
                child: IgnorePointer(
                  child: Semantics(
                    label: sealed ? '$text, sealed, can only be read' : 'Label $text',
                    child: ExcludeSemantics(
                      child: DecoratedBox(
                        key: ValueKey('box-label-${node.id}'),
                        decoration: BoxDecoration(
                          color: scheme.surface,
                          borderRadius: metrics.borderSm,
                          border: Border.all(color: scheme.outlineVariant),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: metrics.space1),
                          child: Center(
                            widthFactor: 1,
                            child: Text(
                              text,
                              style: type.small.copyWith(
                                height: 1,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // The warning in the box's place: a small red chip on its top
            // edge. It opens that box's issue only.
            if (chipShown)
              Positioned(
                // Filling the area, it leaves the corner to the page's issues
                // icon.
                right: m + metrics.space2 + (fill == null ? 0 : _fillBand),
                // Centered on the top edge of the frame.
                top: tagTop,
                height: _badgeHeight,
                child: IssueTapTarget(
                  key: ValueKey('issue-chip-${node.id}'),
                  label: conflicted
                      ? 'Conflict in this box. Open it.'
                      : 'This box landed on another box. Open it.',
                  onTap: () => widget.onIssueTap!(node.id),
                  child: DecoratedBox(
                        key: const ValueKey('issue-chip'),
                        decoration: BoxDecoration(
                          color: scheme.error,
                          borderRadius: metrics.borderFull,
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: metrics.space2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Text, not an icon-font glyph (which went
                              // missing in a release build).
                              Text(
                                conflicted ? '! Conflict' : '! Landed',
                                style: type.small.copyWith(
                                  height: 1,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onError,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                ),
              ),
          ],
        ),
      ),
      ),
      ),
    );
  }

  static const double _badgeHeight = 20;

  // Room for the page's issues icon, which sits in the same corner.
  static const double _fillBand = 48;

  // The text of [node]'s label tag, or null for none: the label (a value this
  // build doesn't know shows none); a sealed box without one shows SNAPSHOT,
  // and one an older build wrote to after sealing says so.
  static String? _labelText(CanvasNode node) {
    if (node is! BoxRecord) return null;
    final shown = node.label ?? (node.isSealed ? BoxLabel.snapshot : null);
    if (shown == null) return null;
    return node.changedAfterSealing ? '${shown.display} · changed after sealing' : shown.display;
  }

  /// The visible resize handles: `handle` (8px) squares, `surface` fill and a
  /// 1px `accent` border, on the left, right and bottom edges and the bottom
  /// corners. They sit on the frame; the drag areas stay the larger invisible
  /// ones of [_handle].
  List<Widget> _handleSquares(Bounds b, ColorScheme scheme, NotedMetrics m) {
    final s = m.handle;
    final left = boxHandleSize / 2;
    final top = boxGripHeight;
    final spots = <String, Offset>{
      'left': Offset(left, top + b.height / 2),
      'right': Offset(left + b.width, top + b.height / 2),
      'bottom': Offset(left + b.width / 2, top + b.height),
      'bottomLeft': Offset(left, top + b.height),
      'bottomRight': Offset(left + b.width, top + b.height),
    };
    return [
      for (final e in spots.entries)
        Positioned(
          left: e.value.dx - s / 2,
          top: e.value.dy - s / 2,
          width: s,
          height: s,
          child: IgnorePointer(
            child: DecoratedBox(
              key: ValueKey('box-handle-${e.key}'),
              decoration: BoxDecoration(
                color: scheme.surface,
                border: Border.all(color: scheme.primary),
              ),
            ),
          ),
        ),
    ];
  }

  Widget _handle(_Edge edge, Bounds b) {
    const s = boxHandleSize;
    final w = b.width + s;
    final h = b.height + s / 2;
    final top = boxGripHeight;
    final (Rect r, MouseCursor cursor) = switch (edge) {
      _Edge.left => (
        Rect.fromLTWH(0, top, s, b.height),
        SystemMouseCursors.resizeLeftRight,
      ),
      _Edge.right => (
        Rect.fromLTWH(w - s, top, s, b.height),
        SystemMouseCursors.resizeLeftRight,
      ),
      _Edge.bottom => (
        Rect.fromLTWH(s, top + h - s, w - 2 * s, s),
        SystemMouseCursors.resizeUpDown,
      ),
      _Edge.bottomLeft => (
        Rect.fromLTWH(0, top + h - s, s, s),
        SystemMouseCursors.resizeDownLeft,
      ),
      _Edge.bottomRight => (
        Rect.fromLTWH(w - s, top + h - s, s, s),
        SystemMouseCursors.resizeDownRight,
      ),
    };
    return Positioned.fromRect(
      rect: r,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          // Double-clicking the bottom edge returns the box to growing with
          // its content.
          onDoubleTap: edge == _Edge.left || edge == _Edge.right
              ? null
              : () => widget.controller.setAutoHeight(widget.node.id),
          onPanStart: (d) => _begin(d.globalPosition),
          onPanUpdate: (d) => _update(d.globalPosition, edge),
          onPanEnd: (_) => _end(),
          onPanCancel: _end,
        ),
      ),
    );
  }

  // The grip: Enter, and Ctrl+Shift+Space (Cmd+Shift+Space on macOS).
  KeyEventResult _chromeKey(KeyEvent e) {
    final k = HardwareKeyboard.instance;
    if (e is KeyDownEvent &&
        (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !k.isShiftPressed &&
        !k.isControlPressed &&
        !k.isAltPressed &&
        !k.isMetaPressed) {
      // A click with a tool in hand opens no box either.
      if (widget.toolActive?.call() ?? false) return KeyEventResult.ignored;
      _open();
      return KeyEventResult.handled;
    }
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    if (e is! KeyDownEvent ||
        e.logicalKey != LogicalKeyboardKey.space ||
        !k.isShiftPressed ||
        k.isAltPressed ||
        (mac ? !k.isMetaPressed || k.isControlPressed : !k.isControlPressed || k.isMetaPressed)) {
      return KeyEventResult.ignored;
    }
    if (widget.toolActive?.call() ?? false) return KeyEventResult.ignored;
    return widget.controller.toggleMulti(widget.node.id)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  // Opens the box from the keyboard: its editor takes the focus. A box with
  // nothing to type in (a file, a locked encrypted box) is only selected, as
  // a click on it does.
  void _open() {
    final editor = _editorNode();
    if (editor == null) {
      widget.onGripTap();
      widget.controller.select(widget.node.id);
    } else {
      editor.requestFocus();
    }
    widget.onKeyboardOpen?.call();
  }

  // An editor that has the focus already keeps it, and its caret.
  // Content still loading (a text file) has no editor yet: it takes the focus
  // when it comes, if the box is still the selected one.
  void _openAsked() {
    if (_contentFocus.hasFocus) return;
    if (_editorNode() == null) setState(() => _focusWhenReady = true);
    _open();
  }

  // The outermost node in the content that takes the focus and is no button:
  // Enter never presses a button the box shows (Unlock, Lock), nor leaves the
  // focus on one, where the key still held would.
  FocusNode? _editorNode() {
    var level = _contentFocus.children.toList();
    while (level.isNotEmpty) {
      for (final n in level) {
        final at = n.context;
        if (at == null || !n.canRequestFocus || n is FocusScopeNode) continue;
        if (Actions.maybeFind<ActivateIntent>(at) == null) return n;
      }
      level = [for (final n in level) ...n.children];
    }
    return null;
  }

  void _begin(Offset global) {
    final b = widget.node.bounds;
    // A member of the multi-selection isn't moved.
    if (b == null || _multiTouchOn || widget.controller.multiSelection.contains(widget.node.id)) {
      return;
    }
    _gestureStart = global;
    _gestureBounds = b;
    widget.controller.beginGesture(widget.node.id);
  }

  void _update(Offset global, _Edge? edge) {
    final start = _gestureStart;
    final sb = _gestureBounds;
    if (start == null || sb == null) return;
    final d = (global - start) / widget.scaleOf();
    final Bounds next;
    var setsHeight = false;
    if (edge == null) {
      next = Bounds(sb.x + d.dx, sb.y + d.dy, sb.width, sb.height);
    } else {
      var x = sb.x;
      var w = sb.width;
      var h = sb.height;
      if (edge == _Edge.left || edge == _Edge.bottomLeft) {
        final dx = math.min(d.dx, sb.width - minBoxWidth);
        x += dx;
        w -= dx;
      }
      if (edge == _Edge.right || edge == _Edge.bottomRight) {
        w = math.max(minBoxWidth, sb.width + d.dx);
      }
      if (edge == _Edge.bottom ||
          edge == _Edge.bottomLeft ||
          edge == _Edge.bottomRight) {
        h = math.max(minBoxHeight, sb.height + d.dy);
        setsHeight = h != sb.height;
      }
      // A box whose module keeps an aspect ratio (an image) keeps it unless
      // Shift is held: the edge dragged sets the size, the other side
      // follows; a corner follows the larger change.
      final (ratio, extra) = _aspectRatio() ?? (null, 0.0);
      if (ratio != null && ratio > 0 && !HardwareKeyboard.instance.isShiftPressed) {
        final widthLeads = switch (edge) {
          _Edge.left || _Edge.right => true,
          _Edge.bottom => false,
          _ => (w - sb.width).abs() / sb.width >= (h - sb.height).abs() / sb.height,
        };
        if (widthLeads) {
          h = math.max(minBoxHeight, w / ratio + extra);
        } else {
          final right = x + w;
          w = math.max(minBoxWidth, (h - extra) * ratio);
          if (edge == _Edge.bottomLeft) x = right - w;
        }
        setsHeight = h != sb.height;
      }
      next = Bounds(x, sb.y, w, h);
    }
    widget.controller.updateGesture(
      widget.node.id,
      next,
      setsHeight: setsHeight,
    );
  }

  // A click on a box's content that doesn't give the content the focus (an
  // image, a file, a drawing) selects the box, as a click on its grip does,
  // so Delete and Backspace remove it. Content that takes the focus (a note
  // opening its editor, a text field) is left alone: that is checked two
  // frames later, once such content has had time to take the focus.
  Offset? _downAt;
  Duration? _downTime;

  void _contentDown(PointerDownEvent e) {
    // Not in a box that is being edited (a click on a note's table handle
    // or menu keeps the note as it is).
    if (e.buttons != kPrimaryButton ||
        widget.controller.editingId == widget.node.id ||
        (widget.inkedBy?.call(e) ?? false)) {
      _downAt = null;
      return;
    }
    _downAt = e.position;
    _downTime = e.timeStamp;
  }

  // Asked of the controller: Focus view may have started since the last build.
  bool get _hiddenByFocusView {
    final shown = widget.controller.focusViewId;
    return shown != null && shown != widget.node.id;
  }

  void _contentUp(PointerUpEvent e, String id) {
    final at = _downAt;
    final time = _downTime;
    _downAt = null;
    if (at == null || time == null || (widget.inkedBy?.call(e) ?? false)) return;
    if ((e.position - at).distance > kTouchSlop || e.timeStamp - time > kLongPressTimeout) return;
    void check() {
      final c = widget.controller;
      if (!mounted || c.readOnly || c.editingId == id) return;
      // Focus view hid the box in the meantime.
      if (_hiddenByFocusView) return;
      // A menu or dialog the click opened has the focus.
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
      if (c.page.node(id) == null) return;
      widget.onGripTap();
      c.select(id);
    }

    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      binding.addPostFrameCallback((_) => check());
      binding.scheduleFrame();
    });
    binding.scheduleFrame();
  }

  // The ratio the box keeps while resizing and the height below the part
  // that keeps it (Box API 0.7, 0.8), or null.
  (double?, double)? _aspectRatio() {
    final node = widget.controller.page.node(widget.node.id);
    if (node is! BoxRecord) return null;
    final r = _resolve(node);
    if (r is! LiveBox) return null;
    final module = widget.controller.modules.moduleFor(node.typeId);
    if (module == null) return null;
    return (module.hostAspectRatio(r.data), module.hostAspectRatioExtraHeight(r.data));
  }

  void _end() {
    if (_gestureStart == null) return;
    _gestureStart = null;
    _gestureBounds = null;
    widget.controller.endGesture(widget.node.id);
  }

  void _commit(String id, BoxCodec<Object?> codec, Object? data) {
    final c = widget.controller;
    final base = _shown;
    final now = c.page.node(id);
    if (base != null && now is BoxRecord && _replaced(base, now) && !c.readOnly && !c.disallowedTypes.contains(base.typeId)) {
      return _commitOver(c, base, codec, data);
    }
    final next = c.commit(id, data);
    if (next == null) return;
    _took(next, codec, data);
  }

  // The module's own object is cached, so the next build hands it back.
  void _took(BoxRecord record, BoxCodec<Object?> codec, Object? data) {
    _shown = record;
    _decodedFrom = record.data;
    _resolution = LiveBox(codec, data);
  }

  // Whether the page's box holds other content than the module was given or
  // last committed ([sameBoxContent], 0203), or was sealed since.
  static bool _replaced(BoxRecord shown, BoxRecord now) =>
      !identical(now, shown) && (!sameBoxContent(now, shown) || (now.isSealed && !shown.isSealed));

  // The box was replaced (a sync, an AI write) and the module hasn't been
  // rebuilt with it, so its [data] doesn't know the replacement. It is merged
  // as another device's change is: both changes, or this one with the
  // replacement recorded as a conflict (0051).
  void _commitOver(CanvasController c, BoxRecord base, BoxCodec<Object?> codec, Object? data) {
    // A sealed box is shown read-only and never written.
    if (base.isSealed) return;
    // Stamped as the controller stamps an edit.
    final now = DateTime.now().millisecondsSinceEpoch;
    final mine = commitBox(base, codec, data, device: c.deviceName, at: c.deviceName == null ? null : now);
    final page = c.page;
    final theirs = page.node(base.id)! as BoxRecord;
    final from = page.replaceNode(base);
    final edited = page.replaceNode(mine);
    final merged = mergePage(
      from,
      edited,
      page,
      c.modules.codecs,
      theirsTime: theirs.editedAt ?? now,
      markLanded: false,
    ).page;
    _shown = mine;
    if (mergeLosesRecord(base: from, mine: edited, theirs: page, merged: merged) != null) {
      // The box holds a recorded version this build can't read, which the
      // merge would drop (invariant 2): it stays as it is, with this version
      // beside it as Place both puts it.
      return _placeBeside(c, theirs, mine, codec, now);
    }
    c.commitMerged(merged);
    // This version stayed: the module goes on with it. Otherwise the next
    // build hands it the merged one.
    final after = c.page.node(base.id);
    if (after is BoxRecord && !_replaced(mine, after)) _took(after, codec, data);
  }

  // Puts [mine] beside [theirs]. The copy placed for the module's last commit
  // is replaced (this one holds that edit too), but only as it was placed: one
  // the user changed since stays, and another is placed.
  void _placeBeside(CanvasController c, BoxRecord theirs, BoxRecord mine, BoxCodec<Object?> codec, int now) {
    var page = c.page;
    final last = _placed;
    final again = last != null && identical(page.node(last.id), last);
    if (again) page = page.removeNode(last.id);
    final other = BoxConflict.other(node: mine.withoutConflicts().toRaw(), at: now);
    page = placeBoth(
      page.replaceNode(theirs.withoutConflicts().withConflict(other)),
      theirs.id,
      codec: codec,
    ).replaceNode(theirs);
    final at = page.indexOf(theirs.id) + 1;
    var copy = page.nodes[at] as BoxRecord;
    if (again) {
      page = page.removeNode(copy.id);
      copy = copy.withId(last.id);
      page = page.insertNode(copy, at);
    }
    c.commitMerged(page);
    final placed = c.page.node(copy.id);
    _placed = placed is BoxRecord ? placed : null;
  }

  void _requestBounds(String id, Rect r) {
    void apply() {
      if (mounted) widget.controller.requestBounds(id, r.bounds);
    }

    // Never change the model in the middle of build, layout or paint.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => apply());
    } else {
      apply();
    }
  }
}

/// Paints a dashed outline (1px by default) with rounded corners around its
/// box: the selection outline of a frameless (drawing) box.
class DashedOutlinePainter extends CustomPainter {
  const DashedOutlinePainter({
    required this.color,
    required this.radius,
    this.dash = 4,
    this.gap = 3,
    this.strokeWidth = 1,
  });

  final Color color;
  final double radius;
  final double dash;
  final double gap;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(radius),
        ).deflate(strokeWidth / 2),
      );
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + dash), paint);
        d += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(DashedOutlinePainter old) =>
      old.color != color ||
      old.radius != radius ||
      old.dash != dash ||
      old.gap != gap ||
      old.strokeWidth != strokeWidth;
}

/// A box shown from its saved snapshot because this device can't run it.
class UnsupportedBoxView extends StatefulWidget {
  const UnsupportedBoxView({
    super.key,
    required this.text,
    required this.label,
    this.picture,
  });

  final String text;
  final String label;

  /// The box's picture snapshot as stored ([BoxRecord.rawPicture]), shown instead
  /// of [text], which then describes it. [text] shows when there is none or it
  /// can't be shown.
  final RawJson? picture;

  @override
  State<UnsupportedBoxView> createState() => _UnsupportedBoxViewState();
}

// [png], a picture snapshot, decoded no larger than [area] (in screen pixels)
// needs: its longer side in steps of 64, and never more than it has. A picture
// of 1 KB can hold a megapixel, and a page many such boxes.
ImageProvider _sized(Uint8List png, Size area) {
  final image = MemoryImage(png);
  // The IHDR's sides, checked by decodeBoxPicture.
  final d = ByteData.sublistView(png);
  final width = d.getUint32(16), height = d.getUint32(20);
  final longer = math.max(width, height);
  final drawn = longer * math.min(area.width / width, area.height / height);
  if (drawn >= longer) return image;
  final side = math.max(1, (drawn / 64).ceil()) * 64;
  return side >= longer ? image : ResizeImage(image, width: side, height: side, policy: ResizeImagePolicy.fit);
}

/// The canvas zoom rounded up to a power of two, for a box's content that is
/// prepared at the size it is drawn at. Only what asks for it is built again,
/// and only when the step changes, so zooming still rebuilds no box.
class CanvasZoomStep extends InheritedWidget {
  CanvasZoomStep({super.key, required double scale, required super.child})
    : step = scale > 0 && scale.isFinite ? math.pow(2, (math.log(scale) / math.ln2).ceil()).toDouble() : 1;

  final double step;

  /// The step around [context], or 1 outside a canvas.
  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CanvasZoomStep>()?.step ?? 1;

  @override
  bool updateShouldNotify(CanvasZoomStep old) => old.step != step;
}

class _UnsupportedBoxViewState extends State<UnsupportedBoxView> {
  // Decoded once for each stored picture, not on every build: moving the box
  // keeps the stored value.
  late Uint8List? _png = decodeBoxPicture(widget.picture);

  @override
  void didUpdateWidget(UnsupportedBoxView old) {
    super.didUpdateWidget(old);
    if (widget.picture != old.picture) _png = decodeBoxPicture(widget.picture);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final metrics = NotedMetrics.of(context);
    final png = _png;
    final text = Text(
      widget.text,
      overflow: TextOverflow.fade,
      style: theme.textTheme.bodyMedium,
    );
    return DecoratedBox(
      // The frame (fill and border) comes from the host.
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      ),
      child: Padding(
        padding: EdgeInsets.all(metrics.space2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.label,
              style: theme.textTheme.labelSmall?.copyWith(
                fontStyle: FontStyle.italic,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: metrics.space1),
            Expanded(
              child: png == null
                  ? text
                  : LayoutBuilder(
                      builder: (context, constraints) => SizedBox.expand(
                        child: Image(
                          image: _sized(
                            png,
                            constraints.biggest * MediaQuery.devicePixelRatioOf(context) * CanvasZoomStep.of(context),
                          ),
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.medium,
                          gaplessPlayback: true,
                          semanticLabel: widget.text,
                          errorBuilder: (_, _, _) => text,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
