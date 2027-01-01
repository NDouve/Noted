// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';

import 'canvas_commands.dart';
import 'commands.dart';
import 'design_tokens.g.dart';
import 'noted_menu.dart';
import 'noted_theme.dart';
import 'toolbar_layout.dart';
import 'toolbar_overflow.dart';

/// The commands [layout] names, group by group, in the layout's order.
///
/// A group's ids that no command in [registry] has are skipped, and a group
/// left empty is dropped. On a [readOnly] page only the commands that work
/// there are kept.
List<List<Command>> resolveToolbarLayout(
  CommandRegistry registry,
  ToolbarLayout layout, {
  bool readOnly = false,
}) {
  final groups = <List<Command>>[];
  for (final ids in layout) {
    final group = <Command>[];
    for (final id in ids) {
      final c = registry[id];
      if (c == null || (readOnly && !c.whileReadOnly)) continue;
      group.add(c);
    }
    if (group.isNotEmpty) groups.add(group);
  }
  return groups;
}

/// The toolbar along the top of a canvas, laid out by [layout] (one of the
/// built-in [ToolbarStyle]s) and built only from [registry]. Commands the
/// layout names that the registry doesn't have are skipped.
///
/// - [TabbedToolbarLayout]: a row of tabs, with the layout's leading
///   commands left of them and its trailing commands at the right end, above
///   a bar with the chosen tab's commands. A tab with nothing to show (all
///   its commands are left out on a read-only page) is hidden, and one that
///   shows [ToolbarTab.whileEnabled] is chosen when it appears.
/// - [ContextualToolbarLayout]: one bar; the leading commands at the left,
///   the trailing ones at the right, and between them a shaded section, the
///   first of the layout's sections whose condition holds.
///
/// Each button shows the command's state (checked, disabled), has a tooltip
/// with the label and shortcut, and invokes the command. The toolbar never
/// takes keyboard focus, so pressing a button leaves the editor you were
/// typing in focused (the note commands need that).
///
/// The bar's trailing commands sit at the far right and shrink to fit. The
/// commands before them show as many as fit and the rest go, in order and by
/// group, into a trailing More menu; on touch input they wrap instead.
class CommandToolbar extends StatefulWidget {
  const CommandToolbar({
    super.key,
    required this.registry,
    this.layout = contextualToolbarLayout,
    this.readOnly = false,
    this.activeTool,
    this.target,
    this.menuOpen,
  });

  final CommandRegistry registry;
  final ToolbarArrangement layout;
  final bool readOnly;

  /// The id of the active canvas tool, or null for Select and type. While the
  /// commands shown don't include it (another tab is chosen), a button at the
  /// right end names it and puts it away.
  final String? activeTool;

  /// What the commands act on now, for a menu that stays open
  /// ([ToolbarOverflowRow.target]).
  final Object? Function()? target;

  /// Says whether a menu of the toolbar is open ([ToolbarOverflowRow.menuOpen]).
  final ValueNotifier<bool>? menuOpen;

  /// The height of one bar: the whole [ContextualToolbarLayout] toolbar, or
  /// the command bar under a [TabbedToolbarLayout]'s tabs.
  static const double height = DesignMetrics.toolbarHeight;

  /// The height of the row of tabs, on desktop.
  static const double tabRowHeight =
      DesignMetrics.control + DesignMetrics.space1;

  /// The toolbar's height for [layout] on desktop.
  static double heightFor(ToolbarArrangement layout) => switch (layout) {
    TabbedToolbarLayout() => tabRowHeight + height,
    ContextualToolbarLayout() => height,
  };

  /// The key of the tab with [id] in the row of tabs.
  static Key tabKey(String id) => ValueKey('toolbar-tab-$id');

  /// The key of the shaded middle section with [id] of a contextual
  /// toolbar.
  static Key sectionKey(String id) => ValueKey('toolbar-section-$id');

  /// The key of the button that shows [activeTool].
  static const Key activeToolKey = ValueKey('toolbar-active-tool');

  @override
  State<CommandToolbar> createState() => _CommandToolbarState();
}

class _CommandToolbarState extends State<CommandToolbar> {
  /// The chosen tab of a tabbed layout (null: the first shown).
  String? _tab;

  /// The tab that shows for the box being worked in, if any, and whether the
  /// user chose another one while it did.
  String? _boxTab;
  bool _leftBoxTab = false;

  /// The contextual section being shown, and the one kept while the More
  /// menu is open (so the menu's commands don't change under the pointer).
  String? _shownSection;
  String? _pinned;

  List<List<Command>> _resolve(ToolbarLayout groups) => resolveToolbarLayout(
    widget.registry,
    groups,
    readOnly: widget.readOnly,
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.registry,
      builder: (context, _) => Material(
        color: scheme.surface,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: scheme.outline)),
          ),
          child: SizedBox(
            width: double.infinity,
            child: ExcludeFocus(
              child: LayoutBuilder(
                builder: (context, c) {
                  final compact = c.maxWidth < compactToolbarWidth;
                  return switch (widget.layout) {
                    final TabbedToolbarLayout l => _tabbed(context, l, compact),
                    final ContextualToolbarLayout l => _contextual(context, l, compact),
                  };
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(List<Command> group) {
    final m = NotedMetrics.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, c) in group.indexed) ...[
          if (i > 0) SizedBox(width: m.space1),
          ToolbarEntry(
            key: ValueKey(c.id),
            command: c,
            registry: widget.registry,
            target: widget.target,
            menuOpen: widget.menuOpen,
          ),
        ],
      ],
    );
  }

  List<Widget> _groups(List<List<Command>> groups) => [
    for (final (i, g) in groups.indexed) ...[
      if (i > 0) const ToolbarSeparator(),
      _row(g),
    ],
  ];

  /// The button for the active tool while [shown] doesn't include it: the
  /// tool's icon (and label, unless [compact]), checked. Pressing it goes back
  /// to Select and type.
  List<Widget> _activeTool(Iterable<List<Command>> shown, {required bool compact}) {
    final id = widget.activeTool;
    final tool = id == null ? null : widget.registry[id];
    if (tool == null || shown.any((g) => g.contains(tool))) return const [];
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    return [
      Tooltip(
        message: '${tool.label} is on. Click to go back to Select and type (Esc)',
        child: TextButton.icon(
          key: CommandToolbar.activeToolKey,
          onPressed: () => widget.registry.invoke(CanvasCommands.select),
          style: TextButton.styleFrom(
            minimumSize: Size(m.controlSize, m.controlSize),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            textStyle: NotedTypography.of(context).body,
            backgroundColor: scheme.primaryContainer,
            foregroundColor: scheme.primary,
          ),
          icon: compact ? null : Icon(tool.icon, size: m.icon),
          label: compact ? Icon(tool.icon, size: m.icon) : Text(tool.label),
        ),
      ),
    ];
  }

  /// The units of [groups] for a row that can overflow into More: each
  /// command with its spacing, a separator before the first of a later group.
  /// [strip] wraps the units from index [stripFrom] up to [stripTo] (the shaded
  /// section); the separator before the strip's first unit stays outside it.
  List<ToolbarUnit> _units(
    List<List<Command>> groups, {
    int stripFrom = 0,
    int stripTo = 0,
    Widget Function(int index, Widget unit)? strip,
  }) {
    final m = NotedMetrics.of(context);
    var n = -1;
    return [
      for (final (gi, g) in groups.indexed)
        for (final (i, c) in g.indexed)
          ToolbarUnit(
            command: c,
            group: gi,
            widget: () {
              n++;
              final index = n;
              final inStrip =
                  strip != null && index >= stripFrom && index < stripTo;
              final entry = ToolbarEntry(
                key: ValueKey(c.id),
                command: c,
                registry: widget.registry,
                target: widget.target,
                menuOpen: widget.menuOpen,
              );
              final core = i > 0
                  ? Padding(
                      padding: EdgeInsets.only(left: m.space1),
                      child: entry,
                    )
                  : entry;
              final separated = i == 0 && gi > 0;
              if (inStrip && separated && index == stripFrom) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [const ToolbarSeparator(), strip(index, core)],
                );
              }
              final unit = separated
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [const ToolbarSeparator(), core],
                    )
                  : core;
              return inStrip ? strip(index, unit) : unit;
            }(),
          ),
    ];
  }

  /// One bar: [leading] fixed at the left, [middle] after it, [trailing] at
  /// the far right; the fixed ends shrink to fit a narrow bar. The middle
  /// shows as many commands as fit, [wrapMiddle] drawing something around
  /// them, and puts the rest in a More menu. On touch input [leading] and
  /// [middle] wrap together instead.
  Widget _bar({
    List<Widget> leading = const [],
    List<ToolbarUnit> middle = const [],
    Widget Function(Widget child)? wrapMiddle,
    List<Widget> trailing = const [],
  }) {
    final m = NotedMetrics.of(context);
    final wrapOnTouch = m.touch && !isNarrowLayout(context);
    final endShare = isNarrowLayout(context) ? 0.3 : 0.4;
    return LayoutBuilder(
      builder: (context, c) {
        // Each fixed end may take at most 40% of the bar (30% on a narrow
        // window, so the More button keeps room); the rest is for the middle.
        Widget fit(List<Widget> children, Alignment alignment) =>
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: c.maxWidth * endShare),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: alignment,
                child: Row(mainAxisSize: MainAxisSize.min, children: children),
              ),
            );
        final end = trailing.isEmpty
            ? const SizedBox.shrink()
            : fit(trailing, Alignment.centerRight);
        final start = [
          if (leading.isNotEmpty) fit(leading, Alignment.centerLeft),
          if (leading.isNotEmpty && middle.isNotEmpty) SizedBox(width: m.space2),
        ];
        final wrapped = <Widget>[
          if (middle.isNotEmpty)
            (wrapMiddle ?? (w) => w)(
              wrapOnTouch
                  ? Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [for (final u in middle) u.widget],
                    )
                  : ToolbarOverflowRow(
                      units: middle,
                      registry: widget.registry,
                      target: widget.target,
                      menuOpen: widget.menuOpen,
                      onOpened: () => _pinned = _shownSection,
                      onClosed: () {
                        _pinned = null;
                        if (mounted) setState(() {});
                      },
                    ),
            ),
        ];
        final touchMiddle = [...leading, ...wrapped];
        return wrapOnTouch
            ? ConstrainedBox(
                constraints: BoxConstraints(minHeight: m.toolbarHeight),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: m.space4,
                    vertical: m.space1,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          runSpacing: m.space1,
                          children: touchMiddle,
                        ),
                      ),
                      end,
                    ],
                  ),
                ),
              )
            : SizedBox(
                height: m.toolbarHeight,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: m.space4),
                  child: Row(
                    children: [
                      ...start,
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: wrapped.isEmpty
                              ? const SizedBox.shrink()
                              : wrapped.first,
                        ),
                      ),
                      end,
                    ],
                  ),
                ),
              );
      },
    );
  }

  Widget _contextual(BuildContext context, ContextualToolbarLayout l, bool compact) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    ContextualSection? shown;
    var groups = <List<Command>>[];
    for (final s in l.sections) {
      final g = _resolve(s.groups);
      // While the More menu is open the section it was opened from stays.
      final holds = _pinned != null
          ? s.id == _pinned
          : s.unconditional ||
                (s.whileChecked != null &&
                    (widget.registry[s.whileChecked!]?.checked ?? false)) ||
                (s.whileEnabled &&
                    g.any((group) => group.any((c) => c.enabled)));
      if (holds && g.isNotEmpty) {
        shown = s;
        groups = g;
        break;
      }
    }
    _shownSection = shown?.id;
    // On a phone-width window the two ends would take 60% of the bar and be
    // scaled down to unreadable size; there everything is one row that
    // overflows into More, in the order leading, section, trailing.
    if (compact) {
      final lead = _resolve(l.leading);
      final trail = _resolve(l.trailing);
      // The section's units keep its shading, joined into one strip.
      final from = lead.fold<int>(0, (n, g) => n + g.length);
      final to = from + groups.fold<int>(0, (n, g) => n + g.length);
      final units = _units(
        [...lead, ...groups, ...trail],
        stripFrom: from,
        stripTo: to,
        strip: (i, unit) => Container(
          key: i == from ? CommandToolbar.sectionKey(shown!.id) : null,
          padding: EdgeInsets.fromLTRB(
            i == from ? m.space1 : 0,
            m.space1 / 2,
            i == to - 1 ? m.space1 : 0,
            m.space1 / 2,
          ),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.horizontal(
              left: i == from ? m.borderMd.topLeft : Radius.zero,
              right: i == to - 1 ? m.borderMd.topRight : Radius.zero,
            ),
          ),
          child: unit,
        ),
      );
      return _bar(middle: units);
    }
    return _bar(
      leading: _groups(_resolve(l.leading)),
      middle: _units(groups),
      wrapMiddle: (child) => Container(
        key: CommandToolbar.sectionKey(shown!.id),
        padding: EdgeInsets.symmetric(
          horizontal: m.space1,
          vertical: m.space1 / 2,
        ),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: m.borderMd,
        ),
        child: child,
      ),
      trailing: [
        ..._activeTool([..._resolve(l.leading), ...groups, ..._resolve(l.trailing)], compact: false),
        ..._groups(_resolve(l.trailing)),
      ],
    );
  }

  Widget _tabbed(BuildContext context, TabbedToolbarLayout l, bool compact) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final tabs = [
      for (final t in l.tabs)
        if (_resolve(t.groups) case final g
            when g.isNotEmpty && (!t.whileEnabled || g.any((group) => group.any((c) => c.enabled))))
          t,
    ];
    final boxTab = tabs.where((t) => t.whileEnabled).firstOrNull;
    if (boxTab?.id != _boxTab) {
      _boxTab = boxTab?.id;
      _leftBoxTab = false;
    }
    final current = boxTab != null && !_leftBoxTab
        ? boxTab
        : tabs.where((t) => t.id == _tab).firstOrNull ?? tabs.firstOrNull;
    // On a phone-width window the tabs get the whole row; Undo, Redo and
    // Search join the commands of the bar below, which overflows into More.
    final leading = compact ? <Widget>[] : _groups(_resolve(l.leading));
    Widget tab(ToolbarTab t) {
      final selected = t.id == current?.id;
      return Semantics(
        selected: selected,
        child: TextButton(
          key: CommandToolbar.tabKey(t.id),
          onPressed: () => setState(() {
            _leftBoxTab = !t.whileEnabled;
            if (!t.whileEnabled) _tab = t.id;
          }),
          style: TextButton.styleFrom(
            minimumSize: Size(m.controlSize, m.controlSize),
            padding: EdgeInsets.symmetric(horizontal: compact ? m.space2 : m.space3),
            foregroundColor: selected ? scheme.primary : scheme.onSurface,
            textStyle: selected ? type.bodyStrong : type.body,
            shape: RoundedRectangleBorder(borderRadius: m.borderMd),
          ),
          child: DecoratedBox(
            // The chosen tab is underlined in accent.
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: selected ? scheme.primary : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(t.label),
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          // Exactly this tall on desktop (Windows pads buttons to 48px
          // otherwise); on touch it grows with its controls.
          constraints: m.touch
              ? BoxConstraints(minHeight: m.controlSize + m.space1)
              : BoxConstraints.tightFor(height: m.controlSize + m.space1),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: m.space4),
            child: Row(
              children: [
                ...leading,
                if (leading.isNotEmpty) const ToolbarSeparator(),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (i, t) in tabs.indexed) ...[
                          if (i > 0) SizedBox(width: m.space1),
                          tab(t),
                        ],
                      ],
                    ),
                  ),
                ),
                ..._activeTool(current == null ? const [] : _resolve(current.groups), compact: compact),
                if (!compact) ..._groups(_resolve(l.trailing)),
              ],
            ),
          ),
        ),
        _bar(
          middle: current == null
              ? const []
              : _units([
                  if (compact) ..._resolve(l.leading),
                  ..._resolve(current.groups),
                  if (compact) ..._resolve(l.trailing),
                ]),
        ),
      ],
    );
  }
}

/// The 1 × 24px `border` rule between toolbar groups, with `space-2` on each
/// side.
class ToolbarSeparator extends StatelessWidget {
  const ToolbarSeparator({super.key});

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: m.space2),
      child: SizedBox(
        width: 1,
        height: m.space6,
        child: ColoredBox(color: Theme.of(context).colorScheme.outline),
      ),
    );
  }
}

/// An ink color swatch for a command's icon builder: a 28px disc in the ink
/// color, with a 2px `accent` ring when [selected]. The toolbar shows a
/// command whose icon is a swatch without a button fill.
class ToolbarSwatch extends StatelessWidget {
  const ToolbarSwatch({super.key, required this.color, required this.selected});

  /// Disc diameter.
  static const double size = 28;

  /// Width of the selection ring.
  static const double ringWidth = 2;

  final Color color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = NotedMetrics.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: selected
            ? Border.all(color: scheme.primary, width: ringWidth)
            : null,
      ),
      // A gap of surface between the ring and the disc.
      child: Container(
        width: selected ? size - 2 * (ringWidth + m.space1 / 2) : size,
        height: selected ? size - 2 * (ringWidth + m.space1 / 2) : size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
  }
}

/// One command as a toolbar button: an icon button, a ghost text button, an
/// ink swatch, the zoom readout or a dropdown, according to the command.
class ToolbarEntry extends StatelessWidget {
  const ToolbarEntry({super.key, required this.command, this.registry, this.target, this.menuOpen});

  final Command command;

  /// Where a dropdown's commands ([Command.menu]) are looked up.
  final CommandRegistry? registry;

  /// What an entry of the dropdown acts on ([ToolbarOverflowRow.target]).
  final Object? Function()? target;
  final ValueNotifier<bool>? menuOpen;

  @override
  Widget build(BuildContext context) {
    final c = command;
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final checked = c.checked ?? false;
    final onPressed = c.enabled ? c.run : null;
    if (c.menu.isNotEmpty) {
      return _MenuButton(command: c, registry: registry, target: target, menuOpen: menuOpen);
    }
    final text = c.text?.call();

    if (c.readout) {
      return Tooltip(
        message: c.tooltip,
        child: Semantics(
          label: c.tooltip,
          child: OutlinedButton(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              minimumSize: Size(56, m.controlSize),
              padding: EdgeInsets.symmetric(horizontal: m.space3),
              textStyle: type.numeric,
            ),
            child: Text(text ?? c.label),
          ),
        ),
      );
    }
    if (text != null || c.showLabel) {
      // Checked (the paragraph style at the caret) is shown as on a checked
      // icon button, but not given a toggled semantics flag: with that flag
      // changing as the caret moved, the Windows app exited without an error
      // during the integration suite (3 of 4 runs; 0 of 3 without it).
      return Tooltip(
        message: c.tooltip,
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            minimumSize: Size(m.controlSize, m.controlSize),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            textStyle: type.body,
            backgroundColor: checked ? scheme.primaryContainer : null,
            foregroundColor: checked ? scheme.primary : null,
          ),
          child: Text(text ?? c.label),
        ),
      );
    }

    final custom = c.iconBuilder?.call(context, checked);
    if (custom is ToolbarSwatch) {
      return Tooltip(
        message: c.tooltip,
        child: Semantics(
          button: true,
          selected: checked,
          enabled: c.enabled,
          label: c.label,
          child: InkResponse(
            onTap: onPressed,
            radius: m.controlSize / 2,
            highlightShape: BoxShape.circle,
            child: SizedBox(
              width: m.controlSize,
              height: m.controlSize,
              child: Center(child: custom),
            ),
          ),
        ),
      );
    }
    return Semantics(
      toggled: c.checked,
      child: IconButton(
        tooltip: c.tooltip,
        isSelected: checked,
        iconSize: m.icon,
        style: checked
            ? IconButton.styleFrom(
                backgroundColor: scheme.primaryContainer,
                foregroundColor: scheme.primary,
              )
            : null,
        icon: custom ?? Icon(c.icon),
        onPressed: onPressed,
      ),
    );
  }
}

/// The button of a command that offers a menu: it shows the command's icon and
/// opens a menu of the listed commands, the checked one marked. Commands the
/// registry doesn't have are left out.
class _MenuButton extends StatefulWidget {
  const _MenuButton({required this.command, required this.registry, required this.target, required this.menuOpen});

  final Command command;
  final CommandRegistry? registry;
  final Object? Function()? target;
  final ValueNotifier<bool>? menuOpen;

  @override
  State<_MenuButton> createState() => _MenuButtonState();
}

class _MenuButtonState extends State<_MenuButton> with ToolbarMenuState {
  @override
  ValueNotifier<bool>? get menuOpen => widget.menuOpen;

  /// The [ToolbarEntry.target] the menu was opened for.
  Object? _openedFor;

  @override
  Widget build(BuildContext context) {
    final c = widget.command;
    final r = widget.registry;
    final items = [
      if (r != null)
        for (final id in c.menu)
          if (r[id] != null) r[id]!,
    ];
    return PopupMenuButton<String>(
      tooltip: c.tooltip,
      enabled: c.enabled && items.isNotEmpty,
      // A command of an editor is on only while the editor has the focus.
      requestFocus: c.whileEditing ? false : null,
      iconSize: NotedMetrics.of(context).icon,
      icon: c.iconBuilder?.call(context, false) ?? Icon(c.icon),
      onOpened: () {
        _openedFor = widget.target?.call();
        sayOpen(true);
      },
      onCanceled: () => sayOpen(false),
      onSelected: (id) async {
        final registry = widget.registry;
        final isSame = widget.target?.call() == _openedFor;
        await runChosen(isSame && registry != null ? () => registry.invoke(id) : null);
      },
      itemBuilder: (_) => [
        for (final item in items)
          NotedMenuItem.forCommand(item, showCheck: true),
        if (c.whileEditing) const NotedMenuEscape(),
      ],
    );
  }
}
