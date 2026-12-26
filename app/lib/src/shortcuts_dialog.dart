// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// The commands that have a shortcut in [registries], as `(label, keys)` in
/// the order found and once per command id. A registry may be null (no page
/// is open).
List<(String, String)> shortcutRows(Iterable<CommandRegistry?> registries) {
  final seen = <String>{};
  final rows = <(String, String)>[];
  for (final r in registries) {
    if (r == null) continue;
    for (final c in r.commands) {
      final keys = menuShortcutFor(c);
      if (keys == null || !seen.add(c.id)) continue;
      rows.add((c.label, keys));
    }
  }
  return rows;
}

/// The keys that belong to no command, as `(label, keys)`: how the keyboard
/// reaches the menus and the boxes. The menu bar takes no keys on macOS (0167).
List<(String, String)> get reachingKeys {
  final mac = defaultTargetPlatform == TargetPlatform.macOS;
  return [
    if (!mac) ...const [('Menu bar', 'F10'), ('Open a menu', 'Alt+F, E, V or H')],
    const ('Context menu', 'Shift+F10'),
    const ('Next box or button', 'Tab'),
    const ('Open the focused box', 'Enter'),
    ('Add the focused box to the selection', '${mac ? 'Cmd' : 'Ctrl'}+Shift+Space'),
  ];
}

/// Help > Keyboard shortcuts: a read-only list of the shortcuts of the commands
/// in [app], [reachingKeys], and those of the open page's commands ([page]).
Future<void> showShortcutsDialog(BuildContext context, Iterable<CommandRegistry?> app, CommandRegistry? page) {
  final own = shortcutRows(app);
  final rows = [...own, ...reachingKeys, ...shortcutRows([...app, page]).skip(own.length)];
  return showDialog<void>(
    context: context,
    builder: (context) {
      final m = NotedMetrics.of(context);
      final type = NotedTypography.of(context);
      final scheme = Theme.of(context).colorScheme;
      return AlertDialog(
        title: const Text('Keyboard shortcuts'),
        content: SizedBox(
          width: 420,
          child: _KeyScrolled(
            children: [
              for (final (label, keys) in rows)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: m.space1),
                  // The keys go under a label they don't fit beside.
                  child: SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: m.space4,
                      children: [
                        Text(label, style: type.body),
                        Text(keys, style: type.small.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
        ],
      );
    },
  );
}

// A list that has the focus when it opens and moves with the arrows, Page Up and
// Down, Home and End. Its scrollbar always shows: there may be more below.
class _KeyScrolled extends StatefulWidget {
  const _KeyScrolled({required this.children});

  final List<Widget> children;

  @override
  State<_KeyScrolled> createState() => _KeyScrolledState();
}

class _KeyScrolledState extends State<_KeyScrolled> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_scroll.hasClients) return KeyEventResult.ignored;
    final at = _scroll.position;
    const line = 40.0;
    final page = math.max(line, at.viewportDimension - line);
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => at.pixels + line,
      LogicalKeyboardKey.arrowUp => at.pixels - line,
      LogicalKeyboardKey.pageDown => at.pixels + page,
      LogicalKeyboardKey.pageUp => at.pixels - page,
      LogicalKeyboardKey.home => at.minScrollExtent,
      LogicalKeyboardKey.end => at.maxScrollExtent,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    at.jumpTo(to.clamp(at.minScrollExtent, at.maxScrollExtent));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    onKeyEvent: _onKey,
    child: Scrollbar(
      controller: _scroll,
      thumbVisibility: true,
      child: SingleChildScrollView(
        key: const ValueKey('shortcuts-list'),
        controller: _scroll,
        padding: EdgeInsets.only(right: NotedMetrics.of(context).space4),
        child: Column(mainAxisSize: MainAxisSize.min, children: widget.children),
      ),
    ),
  );
}
