// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// GENERATED CODE - DO NOT EDIT.
// Source: docs/design/tokens.json
// Regenerate: dart run app/scripts/generate_tokens.dart

// ignore_for_file: public_member_api_docs

import 'package:flutter/painting.dart';

/// Every color token in one theme.
class DesignColors {
  const DesignColors({
    required this.bgApp,
    required this.bgSidebar,
    required this.bgCanvas,
    required this.surface,
    required this.surfaceHover,
    required this.surfacePanel,
    required this.border,
    required this.borderBox,
    required this.outlineControl,
    required this.overlayScrim,
    required this.brandBlueStart,
    required this.brandBlueEnd,
    required this.menuShadowColor,
    required this.text,
    required this.textMuted,
    required this.textDisabled,
    required this.accent,
    required this.accentSoft,
    required this.onAccent,
    required this.conflict,
    required this.onConflict,
    required this.conflictSoft,
    required this.error,
    required this.success,
    required this.inkDefault,
    required this.inkBlue,
    required this.inkOrange,
    required this.inkGreen,
    required this.inkPurple,
    required this.binderGreen,
    required this.binderOrange,
    required this.binderBlue,
    required this.binderPurple,
    required this.binderTeal,
    required this.paperLine,
    required this.paperLineStrong,
    required this.paperDot,
    required this.paperMargin,
  });

  static const DesignColors light = DesignColors(
    bgApp: Color(0xFFE0E7E7),
    bgSidebar: Color(0xFFE9EEEC),
    bgCanvas: Color(0xFFD8E2E1),
    surface: Color(0xFFFBFDFB),
    surfaceHover: Color(0xFFDFE9E6),
    surfacePanel: Color(0xFFE5ECEA),
    border: Color(0xFFBFCFCA),
    borderBox: Color(0xFFCCD9D5),
    outlineControl: Color(0xFF637C77),
    overlayScrim: Color(0x29000000),
    brandBlueStart: Color(0xFF2F86C8),
    brandBlueEnd: Color(0xFF0D4A78),
    menuShadowColor: Color(0x1F101828),
    text: Color(0xFF17312F),
    textMuted: Color(0xFF435C58),
    textDisabled: Color(0xFF8A9996),
    accent: Color(0xFF116A60),
    accentSoft: Color(0xFFD5EAE5),
    onAccent: Color(0xFFFFFFFF),
    conflict: Color(0xFF915214),
    onConflict: Color(0xFFFFFFFF),
    conflictSoft: Color(0xFFF9E6CC),
    error: Color(0xFFA52C31),
    success: Color(0xFF276E49),
    inkDefault: Color(0xFF202124),
    inkBlue: Color(0xFF1F5FD6),
    inkOrange: Color(0xFFC2410C),
    inkGreen: Color(0xFF2E8B57),
    inkPurple: Color(0xFF7C3AED),
    binderGreen: Color(0xFF2E8B57),
    binderOrange: Color(0xFFC2410C),
    binderBlue: Color(0xFF2563EB),
    binderPurple: Color(0xFF7C3AED),
    binderTeal: Color(0xFF0F766E),
    paperLine: Color(0xFFBFCFCA),
    paperLineStrong: Color(0xFFA9BDB7),
    paperDot: Color(0xFFC4CFCE),
    paperMargin: Color(0xFFDCA8A8),
  );

  static const DesignColors dark = DesignColors(
    bgApp: Color(0xFF141C23),
    bgSidebar: Color(0xFF202B33),
    bgCanvas: Color(0xFF172128),
    surface: Color(0xFF27343D),
    surfaceHover: Color(0xFF344550),
    surfacePanel: Color(0xFF202C35),
    border: Color(0xFF485862),
    borderBox: Color(0xFF414F59),
    outlineControl: Color(0xFF95A7B1),
    overlayScrim: Color(0x29000000),
    brandBlueStart: Color(0xFF2F86C8),
    brandBlueEnd: Color(0xFF0D4A78),
    menuShadowColor: Color(0x80000000),
    text: Color(0xFFF1F5F4),
    textMuted: Color(0xFFBAC8CE),
    textDisabled: Color(0xFF74838C),
    accent: Color(0xFF7CD3C6),
    accentSoft: Color(0xFF274744),
    onAccent: Color(0xFF102B28),
    conflict: Color(0xFFFFD08A),
    onConflict: Color(0xFF1B1F24),
    conflictSoft: Color(0xFF4A3A22),
    error: Color(0xFFFF9B96),
    success: Color(0xFF8FD5AA),
    inkDefault: Color(0xFFF2F3F5),
    inkBlue: Color(0xFF1F5FD6),
    inkOrange: Color(0xFFC2410C),
    inkGreen: Color(0xFF2E8B57),
    inkPurple: Color(0xFF7C3AED),
    binderGreen: Color(0xFF5CC28C),
    binderOrange: Color(0xFFF08A5D),
    binderBlue: Color(0xFF7AA7FF),
    binderPurple: Color(0xFFB79CFF),
    binderTeal: Color(0xFF3CC8B4),
    paperLine: Color(0xFF242F36),
    paperLineStrong: Color(0xFF313C43),
    paperDot: Color(0xFF2D373E),
    paperMargin: Color(0xFF593437),
  );

  /// Window chrome: the title bar and menu bar, and behind the sidebar and toolbar.
  final Color bgApp;

  /// Sidebar (page tree) background.
  final Color bgSidebar;

  /// The page canvas. Page backgrounds (plain, dots, graph, ruled) draw on this.
  final Color bgCanvas;

  /// Boxes, toolbar, menus, dialogs.
  final Color surface;

  /// Hover fill for rows, menu items and ghost buttons.
  final Color surfaceHover;

  /// Ground of the Details panel.
  final Color surfacePanel;

  /// Hairlines: toolbar and sidebar edges, table cells, control outlines.
  final Color border;

  /// Quiet outline for the find bar, panels and dialogs. Quieter than border so content leads.
  final Color borderBox;

  /// Boundary of a control that identifies it: the search field, the Details toggle, panel actions, radial slots. 3:1 on surface, bg-app and bg-canvas.
  final Color outlineControl;

  /// Scrim over the canvas behind the Details overlay (16% black).
  final Color overlayScrim;

  /// Start of the brand gradient (the N mark). Decorative: no contrast role.
  final Color brandBlueStart;

  /// End of the brand gradient (the N mark). Decorative: no contrast role.
  final Color brandBlueEnd;

  /// Colour of the popover shadow (x0 y4 blur16), for menus drawn outside the Material shadow.
  final Color menuShadowColor;

  /// Primary text on surface, bg-canvas and bg-app.
  final Color text;

  /// Secondary text, breadcrumbs, grid letters/numbers, group labels. Passes 4.5:1 on every background here.
  final Color textMuted;

  /// Inactive controls and unavailable pages only (WCAG exempts inactive UI). Never for readable content.
  final Color textDisabled;

  /// Selection, the active tool, the active page, focus rings, links. The only brand hue in the chrome.
  final Color accent;

  /// Fill behind the active tool, active page row and selected cells. accent text on it passes 4.5:1.
  final Color accentSoft;

  /// Text and icons on a solid accent fill (primary button).
  final Color onAccent;

  /// Sync conflicts only: box frame, badge, sidebar dot. Never decorative.
  final Color conflict;

  /// Text on a solid conflict fill (the Conflict badge).
  final Color onConflict;

  /// Read-only and recovery banners; conflict view header.
  final Color conflictSoft;

  /// Formula errors (#DIV/0!, #REF!), failed saves, destructive actions.
  final Color error;

  /// Something finished well: the bar of a done flow item.
  final Color success;

  /// Display colour of default ink (stored as #FF202124). Flips with the theme; picked ink colours never do.
  final Color inkDefault;

  /// Ink swatch. Fixed in both themes.
  final Color inkBlue;

  /// Ink swatch. Fixed in both themes.
  final Color inkOrange;

  /// Ink swatch. Fixed in both themes.
  final Color inkGreen;

  /// Ink swatch. Fixed in both themes.
  final Color inkPurple;

  /// Binder colour chip and stripe. Stored value is the light one; dark shows the lifted shade.
  final Color binderGreen;

  /// Binder colour chip and stripe.
  final Color binderOrange;

  /// Binder colour chip and stripe.
  final Color binderBlue;

  /// Binder colour chip and stripe.
  final Color binderPurple;

  /// Binder colour chip and stripe.
  final Color binderTeal;

  /// Graph and ruled page-background lines, and a floor plan's grid on the canvas. Decoration: stays below text contrast on purpose.
  final Color paperLine;

  /// Unused: nothing draws it.
  final Color paperLineStrong;

  /// Dot-grid page background.
  final Color paperDot;

  /// The left margin rule on the ruled page background.
  final Color paperMargin;
}

/// The shadow tokens, per theme.
abstract final class DesignShadows {
  /// Ring outside a selected box (with an accent border), with shadow-box under it.
  static const List<BoxShadow> shadowSelectedLight = [
    BoxShadow(color: Color(0xFFA9D3CA), offset: Offset(0, 0), blurRadius: 0, spreadRadius: 3),
  ];
  /// Ring outside a selected box (with an accent border), with shadow-box under it.
  static const List<BoxShadow> shadowSelectedDark = [
    BoxShadow(color: Color(0xFF274744), offset: Offset(0, 0), blurRadius: 0, spreadRadius: 3),
  ];
  /// The quiet shadow that lifts a framed box off the canvas. Drawings and pictures have none.
  static const List<BoxShadow> shadowBoxLight = [
    BoxShadow(color: Color.fromRGBO(36, 42, 52, 0.08), offset: Offset(0, 3), blurRadius: 6, spreadRadius: 0),
  ];
  /// The quiet shadow that lifts a framed box off the canvas. Drawings and pictures have none.
  static const List<BoxShadow> shadowBoxDark = [
    BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.30), offset: Offset(0, 3), blurRadius: 6, spreadRadius: 0),
  ];
  /// Menus, the / menu, tooltips, dialogs. The strong drop shadow, for what floats.
  static const List<BoxShadow> shadowPopoverLight = [
    BoxShadow(color: Color.fromRGBO(16, 24, 40, 0.12), offset: Offset(0, 4), blurRadius: 16, spreadRadius: 0),
  ];
  /// Menus, the / menu, tooltips, dialogs. The strong drop shadow, for what floats.
  static const List<BoxShadow> shadowPopoverDark = [
    BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.5), offset: Offset(0, 4), blurRadius: 16, spreadRadius: 0),
  ];
}

/// The spacing, radius and size tokens, in logical pixels.
abstract final class DesignMetrics {
  /// Gap between toolbar buttons; icon-to-label.
  static const double space1 = 4;
  /// Row padding, gap between related controls.
  static const double space2 = 8;
  /// Sidebar padding; toolbar group separators.
  static const double space3 = 12;
  /// Box padding (horizontal); toolbar side padding.
  static const double space4 = 16;
  /// Gap between sidebar groups; dialog padding.
  static const double space6 = 24;
  /// Page header inset from the canvas edge.
  static const double space8 = 32;
  /// Table cell selection, swatches in a square set, small chips.
  static const double radiusSm = 4;
  /// Buttons, toolbar buttons, sidebar rows, menu items.
  static const double radiusMd = 6;
  /// Boxes on the canvas, menus, dialogs, inputs.
  static const double radiusLg = 8;
  /// Badges, ink swatches, the conflict dot.
  static const double radiusFull = 999;
  /// Top toolbar height (36px buttons + 8px padding).
  static const double toolbarHeight = 52;
  /// Toolbar and icon buttons on desktop.
  static const double control = 36;
  /// Minimum control size on touch devices (iPad, Pixel, Surface in tablet mode).
  static const double touchTarget = 44;
  /// Sidebar row and menu item height on desktop (40px on touch).
  static const double row = 32;
  /// Icon size inside a 36px control.
  static const double icon = 18;
  /// Resize handle squares on a selected box.
  static const double handle = 8;
  /// Width of a keyboard focus ring, and of the gap inside a ring that goes around a filled mark.
  static const double focusRing = 2;
  /// Default spacing of dot, graph and ruled page backgrounds at 100% zoom.
  static const double paperPitch = 20;
  /// Default sidebar width, at every desktop width.
  static const double sidebarWidth = 264;
  /// Narrowest sidebar; a stored width below it is clamped to it.
  static const double sidebarWidthMin = 240;
  /// Widest sidebar; a stored width above it is clamped to it.
  static const double sidebarWidthMax = 320;
  /// Custom title bar (Windows).
  static const double titleBarHeight = 40;
  /// Menu bar, including its bottom rule.
  static const double menuBarHeight = 36;
  /// Details panel, docked or overlaid.
  static const double detailsWidth = 288;
  /// Details panel header.
  static const double detailsHeaderHeight = 48;
  /// Window width from which Details docks; below it Details overlays (from 720px).
  static const double detailsBreakpoint = 1120;
  /// Radius to the slot centres of the radial context menu.
  static const double contextRingRadius = 118;
  /// Status strip under the canvas.
  static const double statusHeight = 34;
}

/// The font family and the type styles (without color).
abstract final class DesignType {
  static const String fontFamily = 'Inter';
  static const List<String> fontFamilyFallback = ['Segoe UI'];
  /// Page title above the canvas.
  static const TextStyle pageTitle = TextStyle(
    fontSize: 26,
    height: 32 / 26,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.52,
  );
  /// Heading 1 inside a box; dialog titles.
  static const TextStyle boxTitle = TextStyle(
    fontSize: 16,
    height: 22 / 16,
    fontWeight: FontWeight.w600,
  );
  /// Note text, menus, sidebar rows, buttons.
  static const TextStyle body = TextStyle(
    fontSize: 14,
    height: 22 / 14,
    fontWeight: FontWeight.w400,
  );
  /// Active sidebar row, table header cells.
  static const TextStyle bodyStrong = TextStyle(
    fontSize: 14,
    height: 22 / 14,
    fontWeight: FontWeight.w600,
  );
  /// Breadcrumbs, timestamps, device labels, tooltips.
  static const TextStyle small = TextStyle(
    fontSize: 12,
    height: 16 / 12,
    fontWeight: FontWeight.w400,
  );
  /// Sidebar group headers (uppercase).
  static const TextStyle label = TextStyle(
    fontSize: 12,
    height: 16 / 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.72,
  );
  /// Table cells and the zoom readout; use tabular figures.
  static const TextStyle numeric = TextStyle(
    fontSize: 13,
    height: 18 / 13,
    fontWeight: FontWeight.w400,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}
