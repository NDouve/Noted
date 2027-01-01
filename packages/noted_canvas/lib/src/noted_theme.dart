// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import 'design_tokens.g.dart';
import 'noted_colors.dart';

/// The spacing, radius, size and shadow design tokens. Register it in
/// `ThemeData.extensions`; [NotedMetrics.of] falls back to the light set when
/// a theme has none.
@immutable
class NotedMetrics extends ThemeExtension<NotedMetrics> {
  const NotedMetrics({
    this.space1 = DesignMetrics.space1,
    this.space2 = DesignMetrics.space2,
    this.space3 = DesignMetrics.space3,
    this.space4 = DesignMetrics.space4,
    this.space6 = DesignMetrics.space6,
    this.space8 = DesignMetrics.space8,
    this.radiusSm = DesignMetrics.radiusSm,
    this.radiusMd = DesignMetrics.radiusMd,
    this.radiusLg = DesignMetrics.radiusLg,
    this.radiusFull = DesignMetrics.radiusFull,
    this.toolbarHeight = DesignMetrics.toolbarHeight,
    this.control = DesignMetrics.control,
    this.touchTarget = DesignMetrics.touchTarget,
    this.row = DesignMetrics.row,
    this.icon = DesignMetrics.icon,
    this.handle = DesignMetrics.handle,
    this.focusRing = DesignMetrics.focusRing,
    this.paperPitch = DesignMetrics.paperPitch,
    this.sidebarWidth = DesignMetrics.sidebarWidth,
    this.titleBarHeight = DesignMetrics.titleBarHeight,
    this.menuBarHeight = DesignMetrics.menuBarHeight,
    this.detailsWidth = DesignMetrics.detailsWidth,
    this.detailsHeaderHeight = DesignMetrics.detailsHeaderHeight,
    this.detailsBreakpoint = DesignMetrics.detailsBreakpoint,
    this.contextRingRadius = DesignMetrics.contextRingRadius,
    this.sidebarWidthMin = DesignMetrics.sidebarWidthMin,
    this.sidebarWidthMax = DesignMetrics.sidebarWidthMax,
    this.statusHeight = DesignMetrics.statusHeight,
    this.narrowLayoutBelow = defaultNarrowLayoutWidth,
    this.shadowSelected = DesignShadows.shadowSelectedLight,
    this.shadowPopover = DesignShadows.shadowPopoverLight,
    this.shadowBox = DesignShadows.shadowBoxLight,
    this.touch = false,
  });

  /// The metrics for [brightness] (only the shadows differ).
  factory NotedMetrics.forBrightness(
    Brightness brightness, {
    bool touch = false,
    double narrowLayoutBelow = defaultNarrowLayoutWidth,
  }) => brightness == Brightness.dark
      ? NotedMetrics(
          shadowSelected: DesignShadows.shadowSelectedDark,
          shadowPopover: DesignShadows.shadowPopoverDark,
          shadowBox: DesignShadows.shadowBoxDark,
          touch: touch,
          narrowLayoutBelow: narrowLayoutBelow,
        )
      : NotedMetrics(touch: touch, narrowLayoutBelow: narrowLayoutBelow);

  /// The theme's, or the token set for its brightness.
  static NotedMetrics of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<NotedMetrics>() ??
        NotedMetrics.forBrightness(theme.brightness);
  }

  // Spacing (4px base).
  final double space1;
  final double space2;
  final double space3;
  final double space4;
  final double space6;
  final double space8;

  // Radius.
  final double radiusSm;
  final double radiusMd;
  final double radiusLg;
  final double radiusFull;

  // Size.
  final double toolbarHeight;
  final double control;
  final double touchTarget;
  final double row;
  final double icon;
  final double handle;
  final double focusRing;
  final double paperPitch;
  final double sidebarWidth;
  final double titleBarHeight;
  final double menuBarHeight;
  final double detailsWidth;
  final double detailsHeaderHeight;
  final double detailsBreakpoint;
  final double contextRingRadius;
  final double sidebarWidthMin;
  final double sidebarWidthMax;
  final double statusHeight;

  /// Windows narrower than this (logical px) use the small-screen layout (the
  /// sidebar is a drawer). The host sets it: 720 on desktop, 1000 on a phone or
  /// tablet (0178).
  final double narrowLayoutBelow;

  /// Ring outside a selected box (with an accent border).
  final List<BoxShadow> shadowSelected;

  /// The strong drop shadow, for what floats: menus, dialogs, tooltips.
  final List<BoxShadow> shadowPopover;

  /// The quiet shadow that lifts a framed box off the canvas.
  final List<BoxShadow> shadowBox;

  /// The last input was touch: [controlSize] is `touch-target` and
  /// [rowSize] is 40.
  final bool touch;

  /// Height of a control (button, toolbar button): `control`, or
  /// `touch-target` on touch.
  double get controlSize => touch ? touchTarget : control;

  /// Height of a sidebar row or menu item: `row`, or 40 on touch (the Menu
  /// and SidebarRow guidelines).
  double get rowSize => touch ? touchRow : row;

  /// The row height on touch devices (not a token of its own).
  static const double touchRow = 40;

  /// `BorderRadius.circular` of [radiusSm], [radiusMd], [radiusLg], [radiusFull].
  BorderRadius get borderSm => BorderRadius.circular(radiusSm);
  BorderRadius get borderMd => BorderRadius.circular(radiusMd);
  BorderRadius get borderLg => BorderRadius.circular(radiusLg);
  BorderRadius get borderFull => BorderRadius.circular(radiusFull);

  @override
  NotedMetrics copyWith({
    double? space1,
    double? space2,
    double? space3,
    double? space4,
    double? space6,
    double? space8,
    double? radiusSm,
    double? radiusMd,
    double? radiusLg,
    double? radiusFull,
    double? toolbarHeight,
    double? control,
    double? touchTarget,
    double? row,
    double? icon,
    double? handle,
    double? focusRing,
    double? paperPitch,
    double? sidebarWidth,
    double? titleBarHeight,
    double? menuBarHeight,
    double? detailsWidth,
    double? detailsHeaderHeight,
    double? detailsBreakpoint,
    double? contextRingRadius,
    double? sidebarWidthMin,
    double? sidebarWidthMax,
    double? statusHeight,
    double? narrowLayoutBelow,
    List<BoxShadow>? shadowSelected,
    List<BoxShadow>? shadowPopover,
    List<BoxShadow>? shadowBox,
    bool? touch,
  }) => NotedMetrics(
    touch: touch ?? this.touch,
    space1: space1 ?? this.space1,
    space2: space2 ?? this.space2,
    space3: space3 ?? this.space3,
    space4: space4 ?? this.space4,
    space6: space6 ?? this.space6,
    space8: space8 ?? this.space8,
    radiusSm: radiusSm ?? this.radiusSm,
    radiusMd: radiusMd ?? this.radiusMd,
    radiusLg: radiusLg ?? this.radiusLg,
    radiusFull: radiusFull ?? this.radiusFull,
    toolbarHeight: toolbarHeight ?? this.toolbarHeight,
    control: control ?? this.control,
    touchTarget: touchTarget ?? this.touchTarget,
    row: row ?? this.row,
    icon: icon ?? this.icon,
    handle: handle ?? this.handle,
    focusRing: focusRing ?? this.focusRing,
    paperPitch: paperPitch ?? this.paperPitch,
    sidebarWidth: sidebarWidth ?? this.sidebarWidth,
    titleBarHeight: titleBarHeight ?? this.titleBarHeight,
    menuBarHeight: menuBarHeight ?? this.menuBarHeight,
    detailsWidth: detailsWidth ?? this.detailsWidth,
    detailsHeaderHeight: detailsHeaderHeight ?? this.detailsHeaderHeight,
    detailsBreakpoint: detailsBreakpoint ?? this.detailsBreakpoint,
    contextRingRadius: contextRingRadius ?? this.contextRingRadius,
    sidebarWidthMin: sidebarWidthMin ?? this.sidebarWidthMin,
    sidebarWidthMax: sidebarWidthMax ?? this.sidebarWidthMax,
    statusHeight: statusHeight ?? this.statusHeight,
    narrowLayoutBelow: narrowLayoutBelow ?? this.narrowLayoutBelow,
    shadowSelected: shadowSelected ?? this.shadowSelected,
    shadowPopover: shadowPopover ?? this.shadowPopover,
    shadowBox: shadowBox ?? this.shadowBox,
  );

  @override
  NotedMetrics lerp(NotedMetrics? other, double t) {
    if (other == null) return this;
    double l(double a, double b) => lerpDouble(a, b, t)!;
    return NotedMetrics(
      touch: t < 0.5 ? touch : other.touch,
      space1: l(space1, other.space1),
      space2: l(space2, other.space2),
      space3: l(space3, other.space3),
      space4: l(space4, other.space4),
      space6: l(space6, other.space6),
      space8: l(space8, other.space8),
      radiusSm: l(radiusSm, other.radiusSm),
      radiusMd: l(radiusMd, other.radiusMd),
      radiusLg: l(radiusLg, other.radiusLg),
      radiusFull: l(radiusFull, other.radiusFull),
      toolbarHeight: l(toolbarHeight, other.toolbarHeight),
      control: l(control, other.control),
      touchTarget: l(touchTarget, other.touchTarget),
      row: l(row, other.row),
      icon: l(icon, other.icon),
      handle: l(handle, other.handle),
      focusRing: l(focusRing, other.focusRing),
      paperPitch: l(paperPitch, other.paperPitch),
      sidebarWidth: l(sidebarWidth, other.sidebarWidth),
      titleBarHeight: l(titleBarHeight, other.titleBarHeight),
      menuBarHeight: l(menuBarHeight, other.menuBarHeight),
      detailsWidth: l(detailsWidth, other.detailsWidth),
      detailsHeaderHeight: l(detailsHeaderHeight, other.detailsHeaderHeight),
      detailsBreakpoint: l(detailsBreakpoint, other.detailsBreakpoint),
      contextRingRadius: l(contextRingRadius, other.contextRingRadius),
      sidebarWidthMin: l(sidebarWidthMin, other.sidebarWidthMin),
      sidebarWidthMax: l(sidebarWidthMax, other.sidebarWidthMax),
      statusHeight: l(statusHeight, other.statusHeight),
      narrowLayoutBelow: t < 0.5 ? narrowLayoutBelow : other.narrowLayoutBelow,
      shadowSelected: BoxShadow.lerpList(
        shadowSelected,
        other.shadowSelected,
        t,
      )!,
      shadowPopover: BoxShadow.lerpList(shadowPopover, other.shadowPopover, t)!,
      shadowBox: BoxShadow.lerpList(shadowBox, other.shadowBox, t)!,
    );
  }
}

/// The named type styles of the design tokens, in the theme's text color,
/// with the Inter family and its fallbacks. `label` is not uppercased here:
/// the widget uppercases the text. `numeric` has tabular figures.
@immutable
class NotedTypography extends ThemeExtension<NotedTypography> {
  const NotedTypography({
    required this.pageTitle,
    required this.boxTitle,
    required this.body,
    required this.bodyStrong,
    required this.small,
    required this.label,
    required this.numeric,
  });

  /// The styles in [color].
  factory NotedTypography.withColor(Color color) {
    TextStyle s(TextStyle base) => base.copyWith(
      color: color,
      fontFamily: DesignType.fontFamily,
      fontFamilyFallback: DesignType.fontFamilyFallback,
    );
    return NotedTypography(
      pageTitle: s(DesignType.pageTitle),
      boxTitle: s(DesignType.boxTitle),
      body: s(DesignType.body),
      bodyStrong: s(DesignType.bodyStrong),
      small: s(DesignType.small),
      label: s(DesignType.label),
      numeric: s(DesignType.numeric),
    );
  }

  /// The theme's, or the styles for its text color.
  static NotedTypography of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<NotedTypography>() ??
        NotedTypography.withColor(theme.colorScheme.onSurface);
  }

  /// Page title above the canvas.
  final TextStyle pageTitle;

  /// Heading 1 inside a box; dialog titles.
  final TextStyle boxTitle;

  /// Note text, menus, sidebar rows, buttons.
  final TextStyle body;

  /// Active sidebar row, table header cells.
  final TextStyle bodyStrong;

  /// Breadcrumbs, timestamps, device labels, tooltips.
  final TextStyle small;

  /// Sidebar group headers (the widget uppercases the text).
  final TextStyle label;

  /// Table cells and the zoom readout (tabular figures).
  final TextStyle numeric;

  @override
  NotedTypography copyWith({
    TextStyle? pageTitle,
    TextStyle? boxTitle,
    TextStyle? body,
    TextStyle? bodyStrong,
    TextStyle? small,
    TextStyle? label,
    TextStyle? numeric,
  }) => NotedTypography(
    pageTitle: pageTitle ?? this.pageTitle,
    boxTitle: boxTitle ?? this.boxTitle,
    body: body ?? this.body,
    bodyStrong: bodyStrong ?? this.bodyStrong,
    small: small ?? this.small,
    label: label ?? this.label,
    numeric: numeric ?? this.numeric,
  );

  @override
  NotedTypography lerp(NotedTypography? other, double t) {
    if (other == null) return this;
    TextStyle l(TextStyle a, TextStyle b) => TextStyle.lerp(a, b, t)!;
    return NotedTypography(
      pageTitle: l(pageTitle, other.pageTitle),
      boxTitle: l(boxTitle, other.boxTitle),
      body: l(body, other.body),
      bodyStrong: l(bodyStrong, other.bodyStrong),
      small: l(small, other.small),
      label: l(label, other.label),
      numeric: l(numeric, other.numeric),
    );
  }
}

/// The color scheme of the design tokens [c] (README, "Mapping to Flutter").
///
/// Slots the README names: primary = accent, onPrimary = on-accent,
/// primaryContainer = accent-soft, onPrimaryContainer = accent, surface =
/// surface, onSurface = text, onSurfaceVariant = text-muted, outline = border,
/// outlineVariant = border-box, error = error, surfaceContainerLowest =
/// bg-canvas, surfaceContainerLow = bg-app.
///
/// Remaining slots, filled from the same tokens:
/// - secondary / tertiary = accent, onSecondary / onTertiary = on-accent,
///   secondaryContainer / tertiaryContainer = accent-soft, onSecondaryContainer
///   / onTertiaryContainer = accent (the active-row look, so selected menu
///   items and rows match);
/// - onError = on-accent; errorContainer = surface-hover, onErrorContainer =
///   error;
/// - surfaceDim = bg-app, surfaceBright = surface, surfaceContainer and
///   surfaceContainerHigh = surface (toolbar, menus, dialogs),
///   surfaceContainerHighest = surface-hover;
/// - inverseSurface = text, onInverseSurface = surface, inversePrimary =
///   accent (the snackbar's own action colour is set in [notedThemeData]: the
///   other theme's accent, for AA contrast on the inverted surface);
///   surfaceTint = transparent (no Material elevation tint);
/// - shadow and scrim = black.
ColorScheme notedColorScheme(Brightness brightness) {
  final c = brightness == Brightness.dark
      ? DesignColors.dark
      : DesignColors.light;
  return ColorScheme(
    brightness: brightness,
    primary: c.accent,
    onPrimary: c.onAccent,
    primaryContainer: c.accentSoft,
    onPrimaryContainer: c.accent,
    secondary: c.accent,
    onSecondary: c.onAccent,
    secondaryContainer: c.accentSoft,
    onSecondaryContainer: c.accent,
    tertiary: c.accent,
    onTertiary: c.onAccent,
    tertiaryContainer: c.accentSoft,
    onTertiaryContainer: c.accent,
    error: c.error,
    onError: c.onAccent,
    errorContainer: c.surfaceHover,
    onErrorContainer: c.error,
    surface: c.surface,
    onSurface: c.text,
    onSurfaceVariant: c.textMuted,
    outline: c.border,
    outlineVariant: c.borderBox,
    shadow: const Color(0xFF000000),
    scrim: const Color(0xFF000000),
    inverseSurface: c.text,
    onInverseSurface: c.surface,
    inversePrimary: c.accent,
    surfaceTint: const Color(0x00000000),
    surfaceDim: c.bgApp,
    surfaceBright: c.surface,
    surfaceContainerLowest: c.bgCanvas,
    surfaceContainerLow: c.bgApp,
    surfaceContainer: c.surface,
    surfaceContainerHigh: c.surface,
    surfaceContainerHighest: c.surfaceHover,
  );
}

/// The `TextTheme` of the design tokens in [color]: page-title = headlineSmall,
/// box-title = titleMedium, body-strong = titleSmall, body = bodyLarge,
/// bodyMedium and labelLarge, small = bodySmall and labelMedium, label =
/// labelSmall. Other slots keep Material's defaults (in the Inter family).
TextTheme notedTextTheme(Color color) {
  final t = NotedTypography.withColor(color);
  return TextTheme(
    headlineSmall: t.pageTitle,
    titleMedium: t.boxTitle,
    titleSmall: t.bodyStrong,
    bodyLarge: t.body,
    bodyMedium: t.body,
    bodySmall: t.small,
    labelLarge: t.body,
    labelMedium: t.small,
    labelSmall: t.label,
  );
}

/// The 2px accent outline of a button that has the keyboard, over its fill.
Widget _focusOutline(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) => DecoratedBox(
  position: DecorationPosition.foreground,
  decoration: BoxDecoration(
    borderRadius: NotedMetrics.of(context).borderMd,
    border: states.contains(WidgetState.focused)
        ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2)
        : null,
  ),
  child: child,
);

/// The app theme in [brightness], built from the design tokens: the
/// [ColorScheme] of [notedColorScheme], the [TextTheme] of [notedTextTheme]
/// (Inter, falling back to Segoe UI), the [NotedColors], [NotedMetrics] and
/// [NotedTypography] extensions, and the component themes: buttons (Button),
/// popup menus (Menu), dialogs, icon buttons, tooltips and dividers.
///
/// With [touch] the controls are `touch-target` high and rows 40px (see
/// `InputModeNotifier`).
ThemeData notedThemeData(
  Brightness brightness, {
  bool touch = false,
  double narrowLayoutBelow = defaultNarrowLayoutWidth,
}) => _themeData(
  notedColorScheme(brightness),
  touch: touch,
  narrowLayoutBelow: narrowLayoutBelow,
);

/// The theme of a picture that leaves the app (an export): the light theme
/// with its main grounds white, as on paper. The secondary fills that show
/// structure (`surfaceContainerLow`, `surfaceContainerHighest`, the soft fills)
/// keep their light colours.
ThemeData notedPaperThemeData({double narrowLayoutBelow = defaultNarrowLayoutWidth}) {
  const white = Color(0xFFFFFFFF);
  return _themeData(
    notedColorScheme(Brightness.light).copyWith(
      surface: white,
      surfaceBright: white,
      surfaceContainer: white,
      surfaceContainerHigh: white,
      surfaceContainerLowest: white,
    ),
    narrowLayoutBelow: narrowLayoutBelow,
  );
}

/// [notedThemeData] over [scheme], which gives the grounds.
ThemeData _themeData(
  ColorScheme scheme, {
  bool touch = false,
  required double narrowLayoutBelow,
}) {
  final brightness = scheme.brightness;
  final colors = NotedColors.forBrightness(brightness);
  final dark = brightness == Brightness.dark;
  final tokens = dark ? DesignColors.dark : DesignColors.light;
  final metrics = NotedMetrics.forBrightness(
    brightness,
    touch: touch,
    narrowLayoutBelow: narrowLayoutBelow,
  );
  final type = NotedTypography.withColor(tokens.text);
  ButtonStyle button({
    required Color foreground,
    Color? background,
    Color? border,
    required Color hover,
    Color? disabledBackground,
  }) => ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(0, metrics.controlSize)),
    maximumSize: const WidgetStatePropertyAll(Size.infinite),
    // Button padding: 0 × 14 (Button guidelines).
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: metrics.borderMd),
    ),
    textStyle: WidgetStatePropertyAll(type.bodyStrong),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.standard,
    elevation: const WidgetStatePropertyAll(0),
    shadowColor: const WidgetStatePropertyAll(Color(0x00000000)),
    surfaceTintColor: const WidgetStatePropertyAll(Color(0x00000000)),
    foregroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? colors.textDisabled : foreground,
    ),
    iconColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? colors.textDisabled : foreground,
    ),
    backgroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? disabledBackground : background,
    ),
    overlayColor: WidgetStateProperty.resolveWith((s) {
      if (s.contains(WidgetState.disabled)) return null;
      if (s.contains(WidgetState.hovered) ||
          s.contains(WidgetState.focused) ||
          s.contains(WidgetState.pressed)) {
        return hover;
      }
      return null;
    }),
    // Focus: a 2px accent outline (Flutter has no outline offset, so it
    // replaces the border). The overlay is painted over the border, so the
    // outline is painted once more, over both.
    side: WidgetStateProperty.resolveWith((s) {
      if (s.contains(WidgetState.focused)) {
        return BorderSide(color: tokens.accent, width: 2);
      }
      return border == null ? BorderSide.none : BorderSide(color: border);
    }),
    backgroundBuilder: _focusOutline,
  );

  final menuShape = RoundedRectangleBorder(
    borderRadius: metrics.borderLg,
    side: BorderSide(color: tokens.border),
  );
  final popoverShadow = metrics.shadowPopover.first.color;
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: DesignType.fontFamily,
    fontFamilyFallback: DesignType.fontFamilyFallback,
    textTheme: notedTextTheme(tokens.text),
    scaffoldBackgroundColor: scheme.surfaceContainerLowest,
    canvasColor: scheme.surface,
    dividerColor: tokens.border,
    hoverColor: tokens.surfaceHover,
    disabledColor: tokens.textDisabled,
    dividerTheme: DividerThemeData(color: tokens.border, thickness: 1, space: 1),
    // Primary: one per dialog.
    filledButtonTheme: FilledButtonThemeData(
      style: button(
        foreground: tokens.onAccent,
        background: tokens.accent,
        hover: tokens.onAccent.withValues(alpha: 0.12),
        disabledBackground: tokens.surfaceHover,
      ),
    ),
    // Secondary.
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: button(
        foreground: tokens.text,
        background: scheme.surface,
        border: tokens.border,
        hover: tokens.surfaceHover,
        disabledBackground: scheme.surface,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: button(
        foreground: tokens.text,
        background: scheme.surface,
        border: tokens.border,
        hover: tokens.surfaceHover,
        disabledBackground: scheme.surface,
      ),
    ),
    // Ghost.
    textButtonTheme: TextButtonThemeData(
      style: button(foreground: tokens.text, hover: tokens.surfaceHover),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(
          Size.square(metrics.controlSize),
        ),
        maximumSize: WidgetStatePropertyAll(Size.square(metrics.controlSize)),
        fixedSize: WidgetStatePropertyAll(Size.square(metrics.controlSize)),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        iconSize: WidgetStatePropertyAll(metrics.icon),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: metrics.borderMd),
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? colors.textDisabled
              : tokens.text,
        ),
        overlayColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.hovered) ||
                  s.contains(WidgetState.focused) ||
                  s.contains(WidgetState.pressed)
              ? tokens.surfaceHover
              : null,
        ),
        backgroundBuilder: _focusOutline,
      ),
    ),
    // Menu: `NotedMenuItem` draws the items; this is the container.
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surface,
      surfaceTintColor: const Color(0x00000000),
      shadowColor: popoverShadow,
      elevation: 8,
      shape: menuShape,
      menuPadding: EdgeInsets.all(metrics.space1),
      textStyle: type.body,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: const Color(0x00000000),
      shadowColor: popoverShadow,
      elevation: 8,
      shape: menuShape,
      titleTextStyle: type.boxTitle,
      contentTextStyle: type.body,
      actionsPadding: EdgeInsets.fromLTRB(
        metrics.space6,
        0,
        metrics.space6,
        metrics.space4,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: tokens.text,
        borderRadius: metrics.borderMd,
        boxShadow: metrics.shadowPopover,
      ),
      textStyle: type.small.copyWith(color: scheme.surface),
      padding: EdgeInsets.symmetric(
        horizontal: metrics.space2,
        vertical: metrics.space1,
      ),
      waitDuration: const Duration(milliseconds: 500),
    ),
    // Snackbar (README, "Mapping to Flutter"): background = inverseSurface =
    // text, close icon = surface, action = the other theme's accent. The stock
    // inversePrimary is this theme's own accent, which fails AA on the
    // inverted surface.
    snackBarTheme: SnackBarThemeData(
      actionTextColor: (dark ? DesignColors.light : DesignColors.dark).accent,
      closeIconColor: scheme.surface,
    ),
    extensions: [colors, metrics, type],
  );
}

/// The destructive button style (Button guidelines): `error` text on a
/// secondary button. Use it on an `OutlinedButton` that confirms a deletion.
ButtonStyle notedDestructiveButtonStyle(BuildContext context) {
  final error = Theme.of(context).colorScheme.error;
  return OutlinedButton.styleFrom(foregroundColor: error, iconColor: error);
}

/// The default of [NotedMetrics.narrowLayoutBelow]: windows narrower than this
/// (logical px) use the small-screen layout, the sidebar a drawer and the
/// toolbar's end share narrow. Phones (up to about 930 px wide in landscape)
/// and an iPad in portrait or split view fall below it; an iPad in landscape
/// (1080 px and more) keeps the desktop layout. The app passes 720 on desktop.
const double defaultNarrowLayoutWidth = 1000;

/// The old name of [defaultNarrowLayoutWidth], kept so modules built against it
/// still compile. It is no longer what [isNarrowLayout] compares against.
@Deprecated('Use NotedMetrics.narrowLayoutBelow')
const double narrowLayoutWidth = defaultNarrowLayoutWidth;

/// Whether the window is narrower than the theme's
/// [NotedMetrics.narrowLayoutBelow].
bool isNarrowLayout(BuildContext context) =>
    MediaQuery.sizeOf(context).width < NotedMetrics.of(context).narrowLayoutBelow;

/// A toolbar narrower than this (logical px) is compact. The two ends of the
/// Contextual bar need about 400 px at full size, and on a narrower bar they
/// would be scaled down until unreadable. So Tabs gives the tabs the whole
/// row (Undo, Redo and Search join the command bar below) and Contextual is
/// one row that overflows into More, with its section still shaded. The bar's
/// own width decides, not the window's.
const double compactToolbarWidth = 800;
