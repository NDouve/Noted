// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_core/noted_core.dart';

import 'box_module.dart';
import 'canvas_controller.dart';
import 'canvas_tool.dart';
import 'command_host.dart';
import 'commands.dart';

/// Ids of the canvas's own commands.
abstract final class CanvasCommands {
  static const String select = 'canvas.select';
  static const String undo = 'canvas.undo';
  static const String redo = 'canvas.redo';
  static const String delete = 'canvas.delete';
  static const String escape = 'canvas.escape';
  static const String zoomIn = 'canvas.zoomIn';
  static const String zoomOut = 'canvas.zoomOut';
  static const String zoomReset = 'canvas.zoomReset';
  static const String fitAll = 'canvas.fitAll';
  static const String pageBackground = 'canvas.pageBackground';
  static const String find = 'canvas.find';
  static const String paste = 'canvas.paste';
  static const String findNext = 'canvas.findNext';
  static const String findPrevious = 'canvas.findPrevious';
  static const String bringToFront = 'canvas.bringToFront';
  static const String bringForward = 'canvas.bringForward';
  static const String sendBackward = 'canvas.sendBackward';
  static const String sendToBack = 'canvas.sendToBack';

  /// The managed layout's box commands (the box menu, on a managed page): pin
  /// or unpin the selected box, move it to an area, return a held box to the
  /// layout.
  static const String layoutPin = 'canvas.layout.pin';
  static const String layoutUnpin = 'canvas.layout.unpin';
  static const String layoutFull = 'canvas.layout.full';
  static const String layoutMain = 'canvas.layout.main';
  static const String layoutSide = 'canvas.layout.side';
  static const String layoutReturn = 'canvas.layout.return';

  /// The area command for [a].
  static String layoutAreaOf(LayoutArea a) => switch (a) {
    LayoutArea.full => layoutFull,
    LayoutArea.main => layoutMain,
    LayoutArea.side => layoutSide,
  };

  /// Adds an empty note in the middle of the view and opens it, as a click on
  /// empty canvas does at the point clicked.
  static const String insertNote = 'canvas.insertNote';

  /// Shows the selected box over the whole canvas area, or leaves Focus view.
  static const String focusView = 'canvas.focusView';

  /// Export the selected box (the File menu). Registered only while the host
  /// gives the canvas an export handler.
  static const String exportBox = 'canvas.exportBox';

  /// The command that chooses [b]: `canvas.pageBackground.dots`.
  static String pageBackgroundOf(PageBackground b) => 'canvas.pageBackground.${b.name}';

  /// The selected box's label (a menu of [labelOf] choices).
  static const String label = 'canvas.label';

  /// The command that labels the selected box [l] (null: no label):
  /// `canvas.label.digest`, `canvas.label.none`.
  static String labelOf(BoxLabel? l) => 'canvas.label.${l?.name ?? 'none'}';
}

/// The user-facing name of label choice [l], as in `Label: DIGEST`.
String boxLabelChoice(BoxLabel? l) => l?.display ?? 'None';

/// What the canvas's commands act on: the open page canvas.
abstract interface class CanvasCommandTarget implements CommandHost {
  /// The page can't be changed (a read-only page or controller).
  bool get isReadOnly;

  /// The current zoom (1 is 100%).
  double get scale;

  void zoomBy(double factor);
  void zoomTo(double scale);
  void fitAll();

  /// Find on page: the find bar is showing.
  bool get isFindOpen;

  /// Opens the find bar (or focuses it if it is open).
  void openFind();

  /// Closes the find bar and clears the highlights.
  void closeFind();

  /// Steps to the next (1) or previous (-1) match.
  void stepFind(int delta);

  /// Moves keyboard focus from a box's editor to the canvas.
  void focusCanvas();

  /// Pastes the files (an image) on the clipboard as boxes at the pointer,
  /// or in the middle of the view. False if there were none.
  Future<bool> pasteFiles();

  /// The host's export of the selected box, or null where there is none
  /// (the command isn't registered then).
  Future<void> Function()? get exportBoxHandler;
}

const double _zoomStep = 1.25;

/// Whether Focus view shows a box at the size of the canvas area, where the
/// view can't move: zoom, Fit all and panning are off.
bool focusViewFills(CanvasController c) {
  final id = c.focusViewId;
  final box = id == null ? null : c.page.node(id);
  return box is BoxRecord && c.modules.moduleFor(box.typeId)?.focusLayout == FocusLayout.fill;
}

/// Whether [tool] may be used now: any tool on the canvas, and in Focus view
/// only the tools of the module of the box shown.
bool toolAllowedNow(CanvasController c, CanvasTool tool) {
  final id = c.focusViewId;
  if (id == null) return true;
  final box = c.page.node(id);
  final module = box is BoxRecord ? c.modules.moduleFor(box.typeId) : null;
  return module != null && module.tools.any((t) => identical(t, tool));
}

bool get _isMacOS => defaultTargetPlatform == TargetPlatform.macOS;


SingleActivator _key(LogicalKeyboardKey k, {bool ctrl = false, bool shift = false}) =>
    SingleActivator(k, control: ctrl, shift: shift);

/// The canvas's commands for [t]: select, undo, redo, delete, escape, the
/// zoom commands and Fit all, plus one command for each tool of the
/// modules that are on (same id, label, icon and shortcut as the tool,
/// checked while it is the active tool).
///
/// They read [t] when they run, so they stay right as the page changes; the
/// state they show is refreshed from the page controller and the tool
/// selection.
List<Command> buildCanvasCommands(CanvasCommandTarget t) {
  final c = t.controller;
  final tools = t.tools;
  final both = Listenable.merge([c, tools]);
  // The editor's own steps come before the page's, as for Ctrl+Z in it.
  final editor = c.editorHistory;
  final history = Listenable.merge([c, editor]);
  return [
    Command(
      id: CanvasCommands.select,
      label: 'Select and type',
      icon: Icons.text_fields_rounded,
      shortcut: _key(LogicalKeyboardKey.keyV),
      checked: () => tools.active == null,
      listenable: tools,
      invoke: () => tools.select(null),
    ),
    for (final tool in c.modules.tools)
      Command(
        id: tool.id,
        label: tool.label,
        icon: tool.icon,
        shortcut: tool.shortcut == null ? null : _key(tool.shortcut!),
        enabled: () => toolAllowedNow(c, tool),
        checked: () => identical(tools.active, tool),
        listenable: both,
        invoke: () => tools.select(tool),
      ),
    Command(
      id: CanvasCommands.undo,
      label: 'Undo',
      icon: Icons.undo_rounded,
      shortcut: _key(LogicalKeyboardKey.keyZ, ctrl: true),
      alternateShortcuts: [
        if (_isMacOS) const SingleActivator(LogicalKeyboardKey.keyZ, meta: true),
      ],
      // An open editing session or draft is committed by undo(), so it counts.
      enabled: () => !t.isReadOnly && (editor.canUndo || c.canUndo || c.hasOpenEditorCommits),
      listenable: history,
      invoke: () => editor.canUndo ? editor.undo() : c.undo(),
    ),
    Command(
      id: CanvasCommands.redo,
      label: 'Redo',
      icon: Icons.redo_rounded,
      shortcut: _key(LogicalKeyboardKey.keyY, ctrl: true),
      alternateShortcuts: [
        _key(LogicalKeyboardKey.keyZ, ctrl: true, shift: true),
        // Cmd+Shift+Z and Cmd+Y, on macOS only: elsewhere the Windows key
        // must not redo.
        if (_isMacOS) ...const [
          SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true),
          SingleActivator(LogicalKeyboardKey.keyY, meta: true),
        ],
      ],
      // Off while an editor holds a session: its step would clear the redo
      // history. Undo (or leaving the editor) ends it.
      enabled: () => !t.isReadOnly && (editor.canRedo || (c.canRedo && !c.hasOpenEditorCommits)),
      listenable: history,
      invoke: () => editor.canRedo ? editor.redo() : c.redo(),
    ),
    Command(
      id: CanvasCommands.delete,
      label: 'Delete selected box',
      icon: Icons.delete_outline_rounded,
      shortcut: _key(LogicalKeyboardKey.delete),
      alternateShortcuts: [_key(LogicalKeyboardKey.backspace)],
      enabled: () {
        final sel = c.selectedId;
        return !t.isReadOnly && c.multiSelection.length < 2 && sel != null && c.canDelete(sel);
      },
      listenable: c,
      invoke: () {
        final id = c.selectedId;
        if (id != null) c.delete(id);
      },
    ),
    Command(
      id: CanvasCommands.escape,
      label: 'Deselect',
      icon: Icons.deselect_rounded,
      shortcut: _key(LogicalKeyboardKey.escape),
      whileEditing: true,
      // On a read-only page only to leave Focus view.
      whileReadOnly: true,
      enabled: () => !t.isReadOnly || c.focusViewId != null,
      listenable: both,
      invoke: () {
        // In an editor: back to the canvas and the Select tool. Otherwise the first Escape
        // leaves the tool, the next clears the selection.
        if (t.isFindOpen) {
          // The find bar closes first, then the highlights are gone.
          t.closeFind();
        } else if (c.focusViewId != null) {
          // The editor keeps its caret; the next Escape leaves it.
          c.leaveFocusView();
        } else if (c.editingId != null) {
          t.focusCanvas();
          tools.select(null);
        } else if (tools.active != null) {
          tools.select(null);
        } else if (c.multiSelection.isNotEmpty) {
          // The set goes first; the next Escape clears a single selection.
          c.clearMulti();
        } else {
          c.select(null);
        }
      },
    ),
    Command(
      id: CanvasCommands.zoomIn,
      label: 'Zoom in',
      icon: Icons.zoom_in_rounded,
      shortcut: _key(LogicalKeyboardKey.equal, ctrl: true),
      alternateShortcuts: [
        _key(LogicalKeyboardKey.equal, ctrl: true, shift: true),
        _key(LogicalKeyboardKey.numpadAdd, ctrl: true),
      ],
      whileEditing: true,
      whileReadOnly: true,
      enabled: () => !focusViewFills(c),
      listenable: c,
      invoke: () => t.zoomBy(_zoomStep),
    ),
    Command(
      id: CanvasCommands.zoomOut,
      label: 'Zoom out',
      icon: Icons.zoom_out_rounded,
      shortcut: _key(LogicalKeyboardKey.minus, ctrl: true),
      alternateShortcuts: [_key(LogicalKeyboardKey.numpadSubtract, ctrl: true)],
      whileEditing: true,
      whileReadOnly: true,
      enabled: () => !focusViewFills(c),
      listenable: c,
      invoke: () => t.zoomBy(1 / _zoomStep),
    ),
    Command(
      id: CanvasCommands.zoomReset,
      label: 'Zoom to 100%',
      icon: Icons.search_rounded,
      shortcut: _key(LogicalKeyboardKey.digit0, ctrl: true),
      alternateShortcuts: [_key(LogicalKeyboardKey.numpad0, ctrl: true)],
      whileEditing: true,
      whileReadOnly: true,
      text: () {
        final pct = t.scale * 100;
        final tenth = pct.toStringAsFixed(1);
        return pct < 1 && tenth != '1.0' ? '$tenth%' : '${pct.round()}%';
      },
      readout: true,
      enabled: () => !focusViewFills(c),
      listenable: c,
      invoke: () => t.zoomTo(1),
    ),
    Command(
      id: CanvasCommands.fitAll,
      label: 'Fit all',
      icon: Icons.fit_screen_rounded,
      showLabel: true,
      whileReadOnly: true,
      enabled: () => !focusViewFills(c),
      listenable: c,
      invoke: t.fitAll,
    ),
    // One selected box over the whole canvas area, and back.
    Command(
      id: CanvasCommands.focusView,
      label: 'Focus view',
      icon: Icons.fullscreen_rounded,
      shortcut: _key(LogicalKeyboardKey.f11),
      alternateShortcuts: [
        if (_isMacOS) const SingleActivator(LogicalKeyboardKey.enter, meta: true, shift: true),
      ],
      whileEditing: true,
      whileReadOnly: true,
      enabled: () {
        final sel = c.selectedId;
        return c.focusViewId != null || (c.multiSelection.length < 2 && sel != null && c.canFocusView(sel));
      },
      checked: () => c.focusViewId != null,
      listenable: c,
      invoke: () {
        if (c.focusViewId != null) return c.leaveFocusView();
        final sel = c.selectedId;
        if (sel != null) c.enterFocusView(sel);
      },
    ),
    // Find on page. These work in a note editor too (appflowy has no Ctrl+F
    // of its own in this build), and on a read-only page.
    // Paste an image (or another file) from the clipboard as a box. In a
    // box's editor the editor pastes; a note pastes an image beside itself.
    Command(
      id: CanvasCommands.paste,
      label: 'Paste',
      icon: Icons.content_paste_rounded,
      shortcut: _key(LogicalKeyboardKey.keyV, ctrl: true),
      alternateShortcuts: const [SingleActivator(LogicalKeyboardKey.keyV, meta: true)],
      enabled: () => !t.isReadOnly && t.attachments != null,
      listenable: c,
      invoke: t.pasteFiles,
    ),
    Command(
      id: CanvasCommands.find,
      label: 'Find on page',
      icon: Icons.find_in_page_rounded,
      shortcut: _key(LogicalKeyboardKey.keyF, ctrl: true),
      alternateShortcuts: [
        SingleActivator(LogicalKeyboardKey.keyF, meta: true),
      ],
      whileEditing: true,
      whileReadOnly: true,
      invoke: t.openFind,
    ),
    Command(
      id: CanvasCommands.findNext,
      label: 'Find next',
      icon: Icons.keyboard_arrow_down_rounded,
      shortcut: _key(LogicalKeyboardKey.f3),
      alternateShortcuts: [_key(LogicalKeyboardKey.keyG, ctrl: true)],
      whileEditing: true,
      whileReadOnly: true,
      invoke: () => t.isFindOpen ? t.stepFind(1) : t.openFind(),
    ),
    Command(
      id: CanvasCommands.findPrevious,
      label: 'Find previous',
      icon: Icons.keyboard_arrow_up_rounded,
      shortcut: _key(LogicalKeyboardKey.f3, shift: true),
      alternateShortcuts: [
        _key(LogicalKeyboardKey.keyG, ctrl: true, shift: true),
      ],
      whileEditing: true,
      whileReadOnly: true,
      invoke: () => t.isFindOpen ? t.stepFind(-1) : t.openFind(),
    ),
    // Layering (0024): each acts on the selected box only. Keys are canvas
    // only (not whileEditing); a note's editor has no bracket shortcut.
    for (final (id, label, icon, move, key, shift) in _layering)
      Command(
        id: id,
        label: label,
        icon: icon,
        shortcut: _key(key, ctrl: true, shift: shift),
        alternateShortcuts: [SingleActivator(key, meta: true, shift: shift)],
        enabled: () {
          final sel = c.selectedId;
          return !t.isReadOnly && c.multiSelection.length < 2 && sel != null && c.canRestack(sel, move);
        },
        listenable: c,
        invoke: () {
          final sel = c.selectedId;
          if (sel != null) c.restack(sel, move);
        },
      ),
    // The managed layout (box menu only, on a managed page): each is one undo
    // step on the selected box.
    ..._layoutCommands(c, t),
    // Export works on a read-only page too; it needs exactly one box.
    if (t.exportBoxHandler case final export?)
      Command(
        id: CanvasCommands.exportBox,
        label: 'Export…',
        icon: Icons.ios_share_rounded,
        whileReadOnly: true,
        enabled: () => c.selectedId != null && c.multiSelection.length < 2,
        listenable: c,
        invoke: export,
      ),
    // The selected box's label (none, DIGEST, SOURCE, SNAPSHOT): an undo
    // step, on any unsealed box; off on a sealed one.
    Command(
      id: CanvasCommands.label,
      label: 'Label',
      icon: Icons.label_outline_rounded,
      enabled: () => !t.isReadOnly && _labelTarget(c) != null,
      listenable: c,
      menu: [for (final l in boxLabelChoices) CanvasCommands.labelOf(l)],
      invoke: () {},
    ),
    for (final l in boxLabelChoices)
      Command(
        id: CanvasCommands.labelOf(l),
        label: 'Label: ${boxLabelChoice(l)}',
        icon: l == null ? Icons.label_off_outlined : Icons.label_outline_rounded,
        enabled: () => !t.isReadOnly && _labelTarget(c) != null,
        checked: () {
          final n = c.selectedId == null ? null : c.page.node(c.selectedId!);
          return n is BoxRecord && n.label == l;
        },
        listenable: c,
        invoke: () {
          final id = _labelTarget(c);
          if (id != null) c.setLabel(id, l);
        },
      ),
    Command(
      id: CanvasCommands.pageBackground,
      label: 'Page background',
      icon: pageBackgroundIcon(c.page.meta.background),
      iconBuilder: (_, _) => Icon(pageBackgroundIcon(c.page.meta.background)),
      enabled: () => !t.isReadOnly,
      listenable: c,
      menu: [
        for (final b in PageBackground.values) CanvasCommands.pageBackgroundOf(b),
      ],
      invoke: () {},
    ),
    for (final b in PageBackground.values)
      Command(
        id: CanvasCommands.pageBackgroundOf(b),
        label: 'Page background: ${pageBackgroundLabel(b)}',
        icon: pageBackgroundIcon(b),
        enabled: () => !t.isReadOnly,
        checked: () => c.page.meta.background == b,
        listenable: c,
        invoke: () => c.setBackground(b),
      ),
  ];
}

List<Command> _layoutCommands(CanvasController c, CanvasCommandTarget t) {
  bool one() => !t.isReadOnly && c.multiSelection.length < 2 && c.selectedId != null;
  BoxRecord? sel() {
    final id = c.selectedId;
    final n = id == null ? null : c.page.node(id);
    return n is BoxRecord && c.canLayout(n.id) ? n : null;
  }

  return [
    Command(
      id: CanvasCommands.layoutPin,
      label: 'Pin',
      icon: Icons.push_pin_outlined,
      enabled: () => one() && (sel()?.layout?.pinned == false),
      listenable: c,
      invoke: () => c.setPinned(c.selectedId!, true),
    ),
    Command(
      id: CanvasCommands.layoutUnpin,
      label: 'Unpin',
      icon: Icons.push_pin_rounded,
      enabled: () => one() && (sel()?.layout?.pinned == true),
      listenable: c,
      invoke: () => c.setPinned(c.selectedId!, false),
    ),
    for (final (area, label) in [
      (LayoutArea.full, 'Area: Full width'),
      (LayoutArea.main, 'Area: Main'),
      (LayoutArea.side, 'Area: Side'),
    ])
      Command(
        id: CanvasCommands.layoutAreaOf(area),
        label: label,
        icon: Icons.view_column_outlined,
        enabled: () => one() && sel()?.layout != null,
        checked: () => sel()?.layout?.area == area,
        listenable: c,
        invoke: () => c.setArea(c.selectedId!, area),
      ),
    Command(
      id: CanvasCommands.layoutReturn,
      label: 'Return to layout',
      icon: Icons.keyboard_return_rounded,
      enabled: () => one() && c.canReturnToLayout(c.selectedId!),
      listenable: c,
      invoke: () => c.returnToLayout(c.selectedId!),
    ),
  ];
}

/// The label choices, in menu order: none, DIGEST, SOURCE, SNAPSHOT.
const List<BoxLabel?> boxLabelChoices = [null, BoxLabel.digest, BoxLabel.source, BoxLabel.snapshot];

// The box the label commands act on: the one selected box, when it can take a
// label (not sealed) and its type is allowed on the page (a disallowed box is
// selected for Delete only, 0166).
String? _labelTarget(CanvasController c) {
  final id = c.selectedId;
  return id != null && c.multiSelection.length < 2 && labelCommandsOn(c, id) ? id : null;
}

/// Whether the label commands act on box [id]: [CanvasController.canSetLabel]
/// and a type the page allows.
bool labelCommandsOn(CanvasController c, String id) {
  final n = c.page.node(id);
  return n is BoxRecord && !c.disallowedTypes.contains(n.typeId) && c.canSetLabel(id);
}

/// The layering commands: id, label, icon, move and the key (with Shift for
/// the two that go all the way). Shift+] is `bracketRight` with shift, as the
/// zoom shortcut Ctrl+Shift+= is.
const List<(String, String, IconData, StackMove, LogicalKeyboardKey, bool)> _layering = [
  (CanvasCommands.bringToFront, 'Bring to front', Icons.flip_to_front_rounded, StackMove.front, LogicalKeyboardKey.bracketRight, true),
  (CanvasCommands.bringForward, 'Bring forward', Icons.arrow_upward_rounded, StackMove.forward, LogicalKeyboardKey.bracketRight, false),
  (CanvasCommands.sendBackward, 'Send backward', Icons.arrow_downward_rounded, StackMove.backward, LogicalKeyboardKey.bracketLeft, false),
  (CanvasCommands.sendToBack, 'Send to back', Icons.flip_to_back_rounded, StackMove.back, LogicalKeyboardKey.bracketLeft, true),
];

/// Whether [keyboard] holds the modifier that picks a box among overlapping
/// boxes on a click: Alt (Option on macOS), without Ctrl or Meta (those open
/// a link, 0099). One place, for a later customization task to replace.
bool pickModifierHeld(HardwareKeyboard keyboard) =>
    keyboard.isAltPressed && !keyboard.isControlPressed && !keyboard.isMetaPressed;

/// The user-facing name of [b], as in `Page background: Dots`.
String pageBackgroundLabel(PageBackground b) => switch (b) {
  PageBackground.plain => 'Plain',
  PageBackground.dots => 'Dots',
  PageBackground.graph => 'Graph',
  PageBackground.ruled => 'Ruled',
};

/// The icon for [b], shown on the toolbar's page background button.
IconData pageBackgroundIcon(PageBackground b) => switch (b) {
  PageBackground.plain => Icons.crop_square_rounded,
  PageBackground.dots => Icons.blur_on_rounded,
  PageBackground.graph => Icons.grid_on_rounded,
  PageBackground.ruled => Icons.view_headline_rounded,
};
