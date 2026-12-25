// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../collection_model.dart';
import 'collection_module.dart';

/// What a command does to the active Collection box.
enum CollectionTool {
  cut('Cut cells', Icons.content_cut_rounded),
  copyCells('Copy cells', Icons.content_copy_rounded),
  paste('Paste cells', Icons.content_paste_rounded),
  clearCells('Clear cells', Icons.backspace_outlined),
  addRecord('Add record', Icons.playlist_add_rounded, text: 'Add record'),
  duplicateRecords('Duplicate records', Icons.control_point_duplicate_rounded),
  deleteRecords('Delete records', Icons.playlist_remove_rounded),
  openRecord('Open record', Icons.open_in_full_rounded),
  moveRecordUp('Move records up', Icons.arrow_upward_rounded),
  moveRecordDown('Move records down', Icons.arrow_downward_rounded),
  addField('Add field', Icons.add_box_outlined, text: 'Add field'),
  renameField('Rename field', Icons.drive_file_rename_outline_rounded),
  fieldSettings('Field settings', Icons.tune_rounded),
  deleteField('Delete field', Icons.delete_outline_rounded),
  moveFieldLeft('Move field left', Icons.keyboard_arrow_left_rounded),
  moveFieldRight('Move field right', Icons.keyboard_arrow_right_rounded),
  hideField('Hide field', Icons.visibility_off_outlined),
  sortAscending('Sort ascending', Icons.north_rounded, checks: true),
  sortDescending('Sort descending', Icons.south_rounded, checks: true),
  clearSort('Clear sort', Icons.filter_list_off_rounded),
  openLink('Open link', Icons.open_in_new_rounded),
  search('Search records', Icons.search_rounded),
  filter('Filter', Icons.filter_alt_outlined, checks: true),
  sort('Sort', Icons.swap_vert_rounded, checks: true),
  group('Group cards', Icons.dashboard_customize_outlined, checks: true),
  fields('Fields', Icons.view_column_outlined, checks: true),
  addView('Add table view', Icons.post_add_rounded),
  addCardsView('Add cards view', Icons.grid_view_rounded),
  addFormView('Add form view', Icons.dvr_rounded),
  renameView('Rename view', Icons.edit_note_rounded),
  moveViewLeft('Move view left', Icons.chevron_left_rounded),
  moveViewRight('Move view right', Icons.chevron_right_rounded),
  deleteView('Delete view', Icons.delete_sweep_outlined);

  const CollectionTool(this.label, this.icon, {this.checks = false, this.text});

  final String label;
  final IconData icon;

  /// Whether it has an "on" state.
  final bool checks;

  /// What a toolbar shows instead of the icon.
  final String? text;

  /// The command's id.
  String get id => 'noted.collection.$name';

  /// The clipboard's keys and Undo belong to a text field while one has the
  /// focus; the table takes them itself.
  bool get isClipboard => this == cut || this == copyCells || this == paste;

  SingleActivator? get _shortcut => switch (this) {
    cut => const SingleActivator(LogicalKeyboardKey.keyX, control: true),
    copyCells => const SingleActivator(LogicalKeyboardKey.keyC, control: true),
    paste => const SingleActivator(LogicalKeyboardKey.keyV, control: true),
    addRecord => const SingleActivator(LogicalKeyboardKey.keyN, control: true, shift: true),
    openRecord => const SingleActivator(LogicalKeyboardKey.enter, control: true),
    moveRecordUp => const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true),
    moveRecordDown => const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true),
    // Ctrl+F finds on the page, and Ctrl+Shift+F in all pages.
    search => const SingleActivator(LogicalKeyboardKey.keyL, control: true, shift: true),
    _ => null,
  };

  /// [_shortcut] with Cmd for Ctrl; null without Ctrl.
  SingleActivator? get _appleShortcut => switch (_shortcut) {
    final key? when key.control => SingleActivator(key.trigger, meta: true, shift: key.shift),
    _ => null,
  };

  /// The tool's keys as a tooltip says them here: `Ctrl+Enter`, or `Cmd+Enter`
  /// on macOS and iOS.
  String? get keys => switch ((isApple ? _appleShortcut : null) ?? _shortcut) {
    final key? => menuShortcutLabel(key),
    null => null,
  };

  /// The label, with the keys.
  String get tooltip => switch (keys) {
    final keys? => '$label ($keys)',
    null => label,
  };
}

/// Whether Cmd does here what Ctrl does elsewhere.
bool get isApple => defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;

/// The module's command ids that aren't a [CollectionTool].
abstract final class CollectionCommandIds {
  /// Adds a Collection box.
  static const String insert = 'noted.collection.insert';
}

/// The Collection box the tools act on: the one that is worked in.
abstract interface class CollectionToolTarget {
  /// The page it is on, or null for a box hosted alone.
  CanvasController? get canvas;

  bool canRun(CollectionTool tool);

  /// Whether [tool] is on, for the active field or the shown view.
  bool isOn(CollectionTool tool);

  /// Why [tool] can't run now, when that isn't plain; else null.
  String? reasonAgainst(CollectionTool tool);

  void run(CollectionTool tool);
}

/// Which Collection box is active, if any. It notifies when that, or what the
/// tools show for it, may have changed.
final class ActiveCollection extends ChangeNotifier {
  CollectionToolTarget? _target;

  CollectionToolTarget? get target => _target;

  void enter(CollectionToolTarget target) {
    _target = target;
    notifyListeners();
  }

  /// [target] is no longer active; nothing if another box is.
  void leave(CollectionToolTarget target) {
    if (!identical(_target, target)) return;
    _target = null;
    notifyListeners();
  }

  /// The selection, the data or the view of [target] changed.
  void changed(CollectionToolTarget target) {
    if (identical(_target, target)) notifyListeners();
  }
}

/// A tool's command, whose tooltip says why it is off.
final class _ToolCommand extends Command {
  _ToolCommand({
    required this.hint,
    required super.id,
    required super.label,
    required super.icon,
    required super.invoke,
    required this.reason,
    super.text,
    super.shortcut,
    super.alternateShortcuts,
    super.whileEditing,
    super.enabled,
    super.checked,
    super.listenable,
  });

  final String? Function() reason;

  /// The tooltip while it can run.
  final String hint;

  @override
  String get tooltip => switch (reason()) {
    null => hint,
    final reason => '$label. $reason',
  };
}

/// The module's commands (Box API 0.4).
List<Command> collectionCommands(CollectionModule module, CommandHost host) {
  final canvas = host.controller;
  final active = module.active;
  CollectionToolTarget? target() {
    final target = active.target;
    return !canvas.readOnly && identical(target?.canvas, canvas) ? target : null;
  }

  final listenable = Listenable.merge([canvas, active]);
  return [
    Command(
      id: CollectionCommandIds.insert,
      label: 'Collection',
      icon: Icons.view_list_rounded,
      text: () => 'Collection',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertCollectionBox(canvas, host.viewCentre),
    ),
    for (final tool in CollectionTool.values)
      _ToolCommand(
        id: tool.id,
        label: tool.label,
        icon: tool.icon,
        text: tool.text == null ? null : () => tool.text!,
        shortcut: tool._shortcut,
        alternateShortcuts: [if (isApple) ?tool._appleShortcut],
        hint: tool.tooltip,
        whileEditing: !tool.isClipboard,
        enabled: () => target()?.canRun(tool) ?? false,
        checked: tool.checks ? () => target()?.isOn(tool) ?? false : null,
        reason: () => target()?.reasonAgainst(tool),
        listenable: listenable,
        invoke: () => target()?.run(tool),
      ),
  ];
}

/// Adds an empty Collection box in the middle of the view, or else below the
/// selected box or the page's content, and selects it.
void insertCollectionBox(CanvasController c, Offset? centre) {
  if (c.readOnly) return;
  const size = newCollectionBoxSize;
  var x = 40.0, y = 40.0;
  if (centre != null) {
    x = centre.dx - size.width / 2;
    y = centre.dy - size.height / 2;
  } else {
    const gap = 16.0;
    final selected = c.selectedId == null ? null : c.page.node(c.selectedId!)?.bounds;
    final all = c.page.nodes.map((node) => node.bounds).nonNulls.toList();
    final beside = selected ?? (all.isEmpty ? null : all.reduce((a, b) => a.union(b)));
    if (beside != null) {
      x = beside.x;
      y = beside.bottom + gap;
    }
  }
  final box = createBox(const CollectionCodec(), Bounds(x, y, size.width, size.height), device: c.deviceName);
  c.insertBox(box, autofocus: true);
}
