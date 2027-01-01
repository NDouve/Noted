// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../sheet_model.dart';
import 'sheet_module.dart';

/// What a command does to the active Sheet box.
enum SheetTool {
  cut('Cut cells', Icons.content_cut_rounded),
  copyCells('Copy cells', Icons.content_copy_rounded),
  paste('Paste cells', Icons.content_paste_rounded),
  bold('Bold cells', Icons.format_bold_rounded, checks: true),
  alignLeft('Align cells left', Icons.format_align_left_rounded, checks: true),
  alignCenter('Align cells center', Icons.format_align_center_rounded, checks: true),
  alignRight('Align cells right', Icons.format_align_right_rounded, checks: true),
  formatGeneral('General', Icons.abc_rounded, checks: true),
  formatNumber('Number', Icons.numbers_rounded, checks: true),
  formatPercent('Percent', Icons.percent_rounded, checks: true),
  formatDollar(r'Currency ($)', Icons.attach_money_rounded, checks: true),
  formatEuro('Currency (€)', Icons.euro_rounded, checks: true),
  formatPound('Currency (£)', Icons.currency_pound_rounded, checks: true),
  formatYen('Currency (¥)', Icons.currency_yen_rounded, checks: true),
  formatDate('Date', Icons.calendar_today_rounded, checks: true),
  formatDatetime('Date and time', Icons.schedule_rounded, checks: true),
  moreDecimals('More decimals', Icons.exposure_plus_1_rounded),
  fewerDecimals('Fewer decimals', Icons.exposure_minus_1_rounded),
  headerRow('Header row', Icons.table_rows_rounded, checks: true),
  insertRows('Insert rows above', Icons.add_box_outlined, text: 'Insert rows'),
  insertColumns('Insert columns left', Icons.add_box_outlined, text: 'Insert columns'),
  deleteRows('Delete rows', Icons.indeterminate_check_box_outlined, text: 'Delete rows'),
  deleteColumns('Delete columns', Icons.indeterminate_check_box_outlined, text: 'Delete columns'),
  fillDown('Fill down', Icons.vertical_align_bottom_rounded),
  fillRight('Fill right', Icons.keyboard_tab_rounded),
  sortAscending('Sort ascending', Icons.arrow_upward_rounded),
  sortDescending('Sort descending', Icons.arrow_downward_rounded),
  addSheet('Add sheet', Icons.post_add_rounded),
  renameSheet('Rename sheet', Icons.drive_file_rename_outline_rounded),
  moveSheetLeft('Move sheet left', Icons.chevron_left_rounded),
  moveSheetRight('Move sheet right', Icons.chevron_right_rounded),
  deleteSheet('Delete sheet', Icons.delete_sweep_outlined),
  recalculate('Recalculate', Icons.calculate_outlined);

  const SheetTool(this.label, this.icon, {this.checks = false, this.text});

  final String label;
  final IconData icon;

  /// Whether it has an "on" state.
  final bool checks;

  /// What a toolbar shows instead of the icon.
  final String? text;

  /// The command's id.
  String get id => 'noted.sheet.$name';

  /// The formats of the Format menu.
  static const List<SheetTool> formats = [
    formatGeneral,
    formatNumber,
    formatPercent,
    formatDollar,
    formatEuro,
    formatPound,
    formatYen,
    formatDate,
    formatDatetime,
  ];

  /// The format it sets; null for the general one and for other tools.
  SheetNumberFormat? get format => switch (this) {
    formatNumber => const SheetNumberFormat(SheetFormatKind.number, decimals: 2, grouping: true),
    formatPercent => const SheetNumberFormat(SheetFormatKind.percent),
    formatDollar => _money(r'$'),
    formatEuro => _money('€'),
    formatPound => _money('£'),
    formatYen => _money('¥'),
    formatDate => const SheetNumberFormat(SheetFormatKind.date),
    formatDatetime => const SheetNumberFormat(SheetFormatKind.datetime),
    _ => null,
  };

  static SheetNumberFormat _money(String symbol) =>
      SheetNumberFormat(SheetFormatKind.currency, decimals: 2, grouping: true, currency: symbol);

  /// The Ctrl key (Cmd on macOS) that runs it.
  LogicalKeyboardKey? get _key => switch (this) {
    cut => LogicalKeyboardKey.keyX,
    copyCells => LogicalKeyboardKey.keyC,
    paste => LogicalKeyboardKey.keyV,
    bold => LogicalKeyboardKey.keyB,
    fillDown => LogicalKeyboardKey.keyD,
    fillRight => LogicalKeyboardKey.keyR,
    _ => null,
  };
}

/// [format] with [by] more decimals, for a cell that shows [shown]. Null for a
/// date, and past the fewest and the most there can be.
SheetNumberFormat? withMoreDecimals(SheetNumberFormat? format, int by, String Function() shown) {
  final kind = format?.kind;
  if (kind == SheetFormatKind.date || kind == SheetFormatKind.datetime) return null;
  final now = format?.decimals ?? RegExp(r'\.(\d+)').firstMatch(shown())?[1]!.length ?? 0;
  final next = math.min(now, SheetNumberFormat.maxDecimals) + by;
  if (next < 0 || next > SheetNumberFormat.maxDecimals) return null;
  return SheetNumberFormat(
    kind ?? SheetFormatKind.number,
    decimals: next,
    grouping: format?.grouping ?? false,
    currency: format?.currency,
  );
}

/// The module's command ids that aren't a [SheetTool].
abstract final class SheetCommandIds {
  /// Adds a Sheet box.
  static const String insert = 'noted.sheet.insert';

  /// The Format menu.
  static const String format = 'noted.sheet.format';
}

/// The Sheet box the tools act on: the one that is worked in.
abstract interface class SheetToolTarget {
  /// The page it is on, or null for a box hosted alone.
  CanvasController? get canvas;

  bool canRun(SheetTool tool);

  /// Whether [tool] is on for the active cell or sheet.
  bool isOn(SheetTool tool);

  void run(SheetTool tool);
}

/// Which Sheet box is active, if any. It notifies when that, or what the tools
/// show for it, may have changed.
final class ActiveSheet extends ChangeNotifier {
  SheetToolTarget? _target;

  SheetToolTarget? get target => _target;

  void enter(SheetToolTarget target) {
    _target = target;
    notifyListeners();
  }

  /// [target] is no longer active; nothing if another box is.
  void leave(SheetToolTarget target) {
    if (!identical(_target, target)) return;
    _target = null;
    notifyListeners();
  }

  /// The selection, the data or the sheet of [target] changed.
  void changed(SheetToolTarget target) {
    if (identical(_target, target)) notifyListeners();
  }
}

/// The module's commands (Box API 0.4).
List<Command> sheetCommands(SheetModule module, CommandHost host) {
  final canvas = host.controller;
  final active = module.active;
  SheetToolTarget? target() {
    final target = active.target;
    return !canvas.readOnly && identical(target?.canvas, canvas) ? target : null;
  }

  final listenable = Listenable.merge([canvas, active]);
  final mac = defaultTargetPlatform == TargetPlatform.macOS;
  Command tool(SheetTool tool) {
    final key = tool._key;
    // The clipboard keys belong to a text field while one has the focus; the
    // grid takes them itself.
    final clipboard = tool == SheetTool.cut || tool == SheetTool.copyCells || tool == SheetTool.paste;
    return Command(
      id: tool.id,
      label: tool.label,
      icon: tool.icon,
      text: tool.text == null ? null : () => tool.text!,
      shortcut: key == null ? null : SingleActivator(key, control: true),
      alternateShortcuts: [if (key != null && mac) SingleActivator(key, meta: true)],
      whileEditing: !clipboard,
      enabled: () => target()?.canRun(tool) ?? false,
      checked: tool.checks ? () => target()?.isOn(tool) ?? false : null,
      listenable: listenable,
      invoke: () => target()?.run(tool),
    );
  }

  return [
    Command(
      id: SheetCommandIds.insert,
      label: 'Sheet',
      icon: Icons.grid_on_rounded,
      text: () => 'Sheet',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertSheetBox(canvas, host.viewCentre),
    ),
    for (final each in SheetTool.values) tool(each),
    Command(
      id: SheetCommandIds.format,
      label: 'Cell format',
      icon: Icons.numbers_rounded,
      menu: [for (final format in SheetTool.formats) format.id],
      whileEditing: true,
      enabled: () => target()?.canRun(SheetTool.formatGeneral) ?? false,
      listenable: listenable,
      invoke: () {},
    ),
  ];
}

/// Adds an empty Sheet box in the middle of the view, or else below the
/// selected box or the page's content, and selects it.
void insertSheetBox(CanvasController c, Offset? centre) {
  if (c.readOnly) return;
  const size = newSheetBoxSize;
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
  final box = createBox(const SheetCodec(), Bounds(x, y, size.width, size.height), device: c.deviceName);
  c.insertBox(box, autofocus: true);
}

/// Whether [event] is macOS's Focus view key (Cmd+Shift+Enter), which the
/// canvas takes: Enter must not end a draft or a name with it.
bool leavesToFocusView(KeyEvent event) {
  final keys = HardwareKeyboard.instance;
  return defaultTargetPlatform == TargetPlatform.macOS &&
      event.logicalKey == LogicalKeyboardKey.enter &&
      keys.isMetaPressed &&
      keys.isShiftPressed &&
      !keys.isControlPressed &&
      !keys.isAltPressed;
}
