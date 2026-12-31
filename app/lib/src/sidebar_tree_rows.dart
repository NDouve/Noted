// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The rows of the redesigned page tree (the sidebar redesign spec, 2026-12-08):
// the binder header band with its spine, the page and divider rows with their
// branch guides, and the group labels. The tree itself, with its keyboard
// traversal, is in page_tree_view.dart.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'sidebar_geometry.dart';
import 'sidebar_palette.dart';

/// Height of a page or divider row (a minimum; it grows with the text scale).
const double sidebarRowHeight = 26;

/// Height of a binder header band (a minimum).
const double sidebarBinderHeight = 30;

/// The width of a disclosure target and of the trailing menu slot.
const double sidebarSlot = 24;

const double _kRowLeft = 14;
const double _kRowRight = 8;
const double _kSpineX = 8;
const double _kSpineWidth = 2;
const double _kMenuIcon = 14;

/// A branch guide through a row: a 1 px line at [x], over the whole row
/// height, or from its top to its center for the last child of the branch.
class SidebarGuide {
  const SidebarGuide(this.x, {this.toCenter = false});

  final double x;
  final bool toCenter;

  @override
  bool operator ==(Object other) =>
      other is SidebarGuide && other.x == x && other.toCenter == toCenter;

  @override
  int get hashCode => Object.hash(x, toCenter);
}

/// Paints a binder spine and branch guides over the full height of its box,
/// whatever height the row has at this text scale.
class SidebarBranchPainter extends CustomPainter {
  const SidebarBranchPainter({
    this.spine,
    required this.guideColor,
    this.guides = const [],
  });

  final Color? spine;
  final Color guideColor;
  final List<SidebarGuide> guides;

  @override
  void paint(Canvas canvas, Size size) {
    final guidePaint = Paint()..color = guideColor;
    for (final g in guides) {
      canvas.drawRect(
        Rect.fromLTWH(
          g.x - 0.5,
          0,
          1,
          g.toCenter ? size.height / 2 : size.height,
        ),
        guidePaint,
      );
    }
    if (spine != null) {
      canvas.drawRect(
        Rect.fromLTWH(_kSpineX, 0, _kSpineWidth, size.height),
        Paint()..color = spine!,
      );
    }
  }

  @override
  bool shouldRepaint(SidebarBranchPainter old) =>
      old.spine != spine ||
      old.guideColor != guideColor ||
      !_sameGuides(old.guides, guides);

  static bool _sameGuides(List<SidebarGuide> a, List<SidebarGuide> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

// The height of a disclosure or menu slot: the line height, so a row stays at
// its own height (a touch target on touch).
double _slotHeight(BuildContext context) {
  final m = NotedMetrics.of(context);
  return m.touch ? m.touchTarget : 18;
}

double _minHeight(BuildContext context, double base) {
  final touch = NotedMetrics.of(context).touch;
  final scaled = MediaQuery.textScalerOf(context).scale(18) + 8;
  final floor = touch ? NotedMetrics.of(context).touchTarget : base;
  return scaled > floor ? scaled : floor;
}

TextStyle _labelStyle(BuildContext context, Color color, FontWeight weight) =>
    NotedTypography.of(context).body.copyWith(
      fontSize: 13,
      height: 18 / 13,
      fontWeight: weight,
      color: color,
    );

/// The `⋯` of a row: a 14 px neutral ellipsis in a 24 px slot (a touch target
/// on touch). The slot is reserved when [visible] is false, so the title never
/// moves; the button keeps its place and can still be pressed. It is not a
/// focus stop of its own (the tree is one; Shift+F10 opens the row's menu).
class SidebarEllipsisMenu<T> extends StatelessWidget {
  const SidebarEllipsisMenu({
    super.key,
    required this.tooltip,
    required this.itemBuilder,
    required this.onSelected,
    required this.visible,
    required this.color,
    this.focusable = false,
  });

  /// Whether the button is a focus stop of its own (a header's is; a row's
  /// is not).
  final bool focusable;
  final String tooltip;
  final PopupMenuItemBuilder<T> itemBuilder;
  final PopupMenuItemSelected<T> onSelected;
  final bool visible;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final touch = NotedMetrics.of(context).touch;
    final size = touch ? NotedMetrics.of(context).touchTarget : sidebarSlot;
    return ExcludeFocus(
      excluding: !focusable,
      child: Opacity(
        opacity: visible ? 1 : 0,
        child: TooltipAnchor(
          child: PopupMenuButton<T>(
            tooltip: tooltip,
            padding: EdgeInsets.zero,
            onSelected: onSelected,
            itemBuilder: itemBuilder,
            child: SizedBox(
              width: size,
              height: _slotHeight(context),
              child: Icon(
                Icons.more_horiz_rounded,
                size: _kMenuIcon,
                color: color,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The disclosure chevron: 14 px in a 24 px target; right when collapsed.
class _Disclosure extends StatelessWidget {
  const _Disclosure({
    required this.collapsed,
    required this.color,
    required this.onPressed,
  });

  final bool collapsed;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return NotedTooltip(
      message: collapsed ? 'Expand' : 'Collapse',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: SizedBox(
          width: sidebarSlot,
          height: _slotHeight(context),
          child: Icon(
            collapsed ? Icons.chevron_right_rounded : Icons.expand_more_rounded,
            size: 14,
            color: color,
          ),
        ),
      ),
    );
  }
}

/// The title of a row: one line, ellipsized, never shrunk. A tooltip carries
/// the full title when it is clipped, or [path] (the ancestors and the title)
/// for a row drawn at a capped depth.
class _RowLabel extends StatelessWidget {
  const _RowLabel({
    required this.title,
    required this.style,
    this.path,
    this.hovered = false,
  });

  final String title;
  final TextStyle style;
  final String? path;

  /// Whether the pointer is on the row: only then is the title measured for
  /// clipping, as only then can a tooltip show.
  final bool hovered;

  @override
  Widget build(BuildContext context) {
    if (!hovered && path == null) {
      return ExcludeSemantics(
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: title, style: style),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: box.maxWidth);
        final clipped = painter.didExceedMaxLines;
        painter.dispose();
        final text = ExcludeSemantics(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        );
        final message = path ?? (clipped ? title : null);
        // The row's node is the title's: a node of its own would take the tooltip
        // from it.
        return message == null ? text : NotedTooltip(message: message, ownNode: false, child: text);
      },
    );
  }
}

Widget _focusRingBox({
  required Color? fill,
  required Color? ring,
  required double radius,
}) => DecoratedBox(
  decoration: BoxDecoration(
    color: fill,
    borderRadius: BorderRadius.circular(radius),
  ),
  position: DecorationPosition.background,
  child: DecoratedBox(
    decoration: BoxDecoration(
      border: ring == null ? null : Border.all(color: ring, width: 2),
      borderRadius: BorderRadius.circular(radius),
    ),
    child: const SizedBox.expand(),
  ),
);

/// One page or divider row of the tree: no idle fill, 13/18 in the stored
/// case, a disclosure slot (blank for a leaf), the title, a 24 px menu slot.
class SidebarPageRow extends StatefulWidget {
  const SidebarPageRow({
    super.key,
    required this.title,
    required this.palette,
    required this.roles,
    required this.actualDepth,
    required this.visualDepth,
    this.level,
    this.path,
    this.selected = false,
    this.focused = false,
    this.highlight = false,
    this.disabled = false,
    this.unavailable,
    this.conflict = false,
    this.conflictKey,
    this.hasChildren = false,
    this.collapsed = false,
    this.containsCurrent = false,
    this.markKey,
    this.guides = const [],
    this.spine,
    this.menuBuilder,
    this.onTap,
    this.onDoubleTap,
    this.onToggle,
  });

  final String title;
  final SidebarPalette palette;

  /// The roles of the binder the page is in (the accent's for a standalone page).
  final SidebarRoles roles;

  /// The true depth in the tree (0 for a top-level page) and the depth it is
  /// drawn at.
  final int actualDepth;
  final int visualDepth;

  /// The level announced to assistive technology (from 1); the true one.
  final int? level;

  /// The ancestors and the title, for a row drawn at a capped depth.
  final String? path;
  final bool selected;

  /// The keyboard target of the tree (not the open page).
  final bool focused;

  /// A page is being dragged onto this row.
  final bool highlight;
  final bool disabled;

  /// Why the page can't be opened, said by a screen reader; null when it can.
  final String? unavailable;
  final bool conflict;
  final Key? conflictKey;

  /// A divider: it has a disclosure.
  final bool hasChildren;
  final bool collapsed;

  /// Collapsed, and the open page is in it.
  final bool containsCurrent;
  final Key? markKey;
  final List<SidebarGuide> guides;

  /// The binder spine segment (null outside a binder).
  final Color? spine;

  /// The row's menu button, told whether the slot's glyph shows.
  final Widget Function(bool visible)? menuBuilder;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onToggle;

  @override
  State<SidebarPageRow> createState() => _SidebarPageRowState();
}

class _SidebarPageRowState extends State<SidebarPageRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final p = w.palette;
    final m = NotedMetrics.of(context);
    final colors = NotedColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final fill = w.highlight
        ? scheme.primaryContainer
        : w.selected
        ? w.roles.current
        : _hover && !w.disabled
        ? p.hover
        : null;
    final ink = w.disabled ? colors.textDisabled : p.ink;
    final style = _labelStyle(
      context,
      ink,
      w.selected ? FontWeight.w600 : FontWeight.w400,
    );
    final menuVisible = m.touch || _hover || w.focused || w.selected;
    final slot = m.touch ? m.touchTarget : sidebarSlot;
    final row = CustomPaint(
      painter: SidebarBranchPainter(
        spine: w.spine,
        guideColor: p.guide,
        guides: w.guides,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: _minHeight(context, sidebarRowHeight),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              left: _kRowLeft,
              right: _kRowRight,
              child: _focusRingBox(
                fill: fill,
                ring: w.focused ? p.focusRing : null,
                radius: 4,
              ),
            ),
            if (w.selected)
              Positioned(
                left: _kRowLeft + (w.focused ? 3 : 0),
                top: 5,
                bottom: 5,
                width: 2,
                child: ColoredBox(
                  key: const ValueKey('sidebar-current-mark'),
                  color: w.roles.accent,
                ),
              ),
            Padding(
              padding: EdgeInsets.only(
                left: sidebarDisclosureX(w.visualDepth) - sidebarSlot / 2,
                right: _kRowRight + 2,
                top: 4,
                bottom: 4,
              ),
              child: Row(
                children: [
                  if (w.hasChildren)
                    _Disclosure(
                      collapsed: w.collapsed,
                      color: p.muted,
                      onPressed: w.onToggle ?? () {},
                    )
                  else
                    const SizedBox(width: sidebarSlot),
                  Expanded(
                    child: _RowLabel(
                      title: w.title,
                      style: style,
                      path: w.path,
                      hovered: _hover,
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (w.conflict)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Semantics(
                        label: 'Has a conflict',
                        child: Container(
                          key: w.conflictKey,
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: colors.conflict,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  if (w.containsCurrent)
                    Container(
                      key: w.markKey,
                      width: 2,
                      height: 12,
                      margin: const EdgeInsets.only(right: 4),
                      color: w.roles.accent,
                    ),
                  SizedBox(
                    width: slot,
                    child: w.menuBuilder == null
                        ? null
                        : w.menuBuilder!(menuVisible),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return Semantics(
      container: true,
      label: w.title,
      hint: w.level == null ? null : 'Level ${w.level}',
      value: [
        if (w.unavailable != null) 'Page not available. ${w.unavailable}',
        if (w.containsCurrent) 'contains current page',
      ].join(' '),
      selected: w.selected,
      focused: w.focused,
      expanded: w.hasChildren ? !w.collapsed : null,
      child: MouseRegion(
        cursor: w.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: w.onTap,
          onDoubleTap: w.onDoubleTap,
          child: row,
        ),
      ),
    );
  }
}

/// A binder's header: a tinted band across the row, joined to the 2 px spine
/// that the binder's rows continue. It has a disclosure, the binder icon in
/// the accent, the title in 13/18 bold, an optional [badge] slot (the
/// steward's inbox count) and the menu, shown at rest.
class SidebarBinderHeader extends StatefulWidget {
  const SidebarBinderHeader({
    super.key,
    required this.title,
    required this.palette,
    required this.roles,
    this.iconKey,
    this.focused = false,
    this.highlight = false,
    this.shown = false,
    this.hasChildren = true,
    this.collapsed = false,
    this.containsCurrent = false,
    this.markKey,
    this.badge,
    this.menu,
    this.onTap,
    this.onToggle,
  });

  final String title;
  final SidebarPalette palette;
  final SidebarRoles roles;
  final Key? iconKey;
  final bool focused;

  /// A page is being dragged onto the header.
  final bool highlight;

  /// The binder's cover is open: the band shows its hover color.
  final bool shown;

  /// False for a binder with no pages: the disclosure slot stays blank.
  final bool hasChildren;
  final bool collapsed;
  final bool containsCurrent;
  final Key? markKey;

  /// Shown before the menu; for the steward's inbox count.
  final Widget? badge;

  /// The binder's menu button, with its glyph showing.
  final Widget Function(bool visible)? menu;
  final VoidCallback? onTap;
  final VoidCallback? onToggle;

  @override
  State<SidebarBinderHeader> createState() => _SidebarBinderHeaderState();
}

class _SidebarBinderHeaderState extends State<SidebarBinderHeader> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final p = w.palette;
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final fill = w.highlight
        ? scheme.primaryContainer
        : (_hover || w.shown)
        ? w.roles.bandHover
        : w.roles.band;
    final style = _labelStyle(context, p.ink, FontWeight.w700);
    final slot = m.touch ? m.touchTarget : sidebarSlot;
    final header = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: _minHeight(context, sidebarBinderHeight),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            left: _kSpineX,
            right: _kRowRight,
            child: _focusRingBox(fill: fill, ring: null, radius: 4),
          ),
          Positioned.fill(
            child: CustomPaint(
              painter: SidebarBranchPainter(
                spine: w.roles.spine,
                guideColor: p.guide,
              ),
            ),
          ),
          // The ring is over the spine, so it stays whole.
          if (w.focused)
            Positioned.fill(
              left: _kSpineX,
              right: _kRowRight,
              child: _focusRingBox(fill: null, ring: p.focusRing, radius: 4),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(9, 4, _kRowRight + 4, 4),
            child: Row(
              children: [
                if (w.hasChildren)
                  _Disclosure(
                    collapsed: w.collapsed,
                    color: p.muted,
                    onPressed: w.onToggle ?? () {},
                  )
                else
                  const SizedBox(width: sidebarSlot),
                const SizedBox(width: 1),
                Icon(
                  Icons.book_outlined,
                  key: w.iconKey,
                  size: 14,
                  color: w.roles.accent,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _RowLabel(
                    title: w.title,
                    style: style,
                    hovered: _hover,
                  ),
                ),
                const SizedBox(width: 4),
                ?w.badge,
                if (w.containsCurrent)
                  Container(
                    key: w.markKey,
                    width: 2,
                    height: 12,
                    margin: const EdgeInsets.only(right: 4),
                    color: w.roles.accent,
                  ),
                SizedBox(
                  width: slot,
                  child: w.menu == null ? null : w.menu!(true),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Semantics(
      container: true,
      label: w.title,
      hint: 'Binder, level 1',
      focused: w.focused,
      value: w.containsCurrent ? 'contains current page' : null,
      expanded: w.hasChildren ? !w.collapsed : null,
      child: MouseRegion(
        cursor: w.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: w.onTap,
          child: header,
        ),
      ),
    );
  }
}

/// The "PAGES" and "BINDERS" labels: 11/16 bold uppercase, tracked +0.7, from
/// x16. [trailing] is the action strip of the Pages label.
class SidebarGroupLabel extends StatelessWidget {
  const SidebarGroupLabel({
    super.key,
    required this.title,
    required this.palette,
    required this.height,
    this.fill,
    this.trailing,
  });

  final String title;
  final SidebarPalette palette;

  /// 24 for Pages, 22 for Binders.
  final double height;
  final Color? fill;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final style = NotedTypography.of(context).label.copyWith(
      fontSize: 11,
      height: 16 / 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.7,
      color: palette.muted,
    );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: DecoratedBox(
        decoration: BoxDecoration(color: fill),
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 8),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title.toUpperCase(),
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}

/// The 1 px rule between the Pages and Binders groups, inset 8 on both sides,
/// with 8 before it and 7 after.
class SidebarGroupRule extends StatelessWidget {
  const SidebarGroupRule({super.key, required this.palette});

  final SidebarPalette palette;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 7),
    child: SizedBox(height: 1, child: ColoredBox(color: palette.separator)),
  );
}
