// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// A toolbar layout: an ordered list of groups, each an ordered list of
/// command ids. Groups are separated by a divider. It is plain data (strings
/// and lists), so it can be stored as JSON and later edited by the user.
/// A command id that no registered command has (a module that is off, a
/// removed command) is skipped when the toolbar is drawn.
typedef ToolbarLayout = List<List<String>>;

/// Reads a layout from decoded JSON (a list of lists of strings), or returns
/// null if [json] isn't one.
ToolbarLayout? toolbarLayoutFromJson(Object? json) {
  if (json is! List) return null;
  final groups = <List<String>>[];
  for (final g in json) {
    if (g is! List || g.any((id) => id is! String)) return null;
    groups.add(g.cast<String>().toList());
  }
  return groups;
}

/// The built-in toolbars, chosen per device in the settings.
enum ToolbarStyle {
  tabs('tabs', 'Tabs'),
  contextual('contextual', 'Contextual');

  const ToolbarStyle(this.value, this.label);

  /// How the choice is written in `settings.json`.
  final String value;
  final String label;

  /// The built-in layout for this style.
  ToolbarArrangement get layout => switch (this) {
    ToolbarStyle.tabs => tabbedToolbarLayout,
    ToolbarStyle.contextual => contextualToolbarLayout,
  };

  static ToolbarStyle? parse(Object? value) {
    for (final s in values) {
      if (s.value == value) return s;
    }
    return null;
  }
}

/// A whole toolbar: which commands it shows, where, and when. Plain data
/// made of [ToolbarLayout]s, ids and labels, written to and read from JSON
/// with [toJson] and [ToolbarArrangement.fromJson].
sealed class ToolbarArrangement {
  const ToolbarArrangement();

  Map<String, Object?> toJson();

  /// Reads an arrangement written by [toJson], or returns null if [json]
  /// isn't one.
  static ToolbarArrangement? fromJson(Object? json) {
    if (json is! Map) return null;
    final leading = toolbarLayoutFromJson(json['leading']);
    final trailing = toolbarLayoutFromJson(json['trailing']);
    if (leading == null || trailing == null) return null;
    switch (json['kind']) {
      case 'tabs':
        final tabs = json['tabs'];
        if (tabs is! List) return null;
        final out = <ToolbarTab>[];
        for (final t in tabs) {
          if (t is! Map) return null;
          final (id, label, enabled) = (t['id'], t['label'], t['whileEnabled'] ?? false);
          final groups = toolbarLayoutFromJson(t['groups']);
          if (id is! String || label is! String || groups == null || enabled is! bool) return null;
          out.add(ToolbarTab(id: id, label: label, groups: groups, whileEnabled: enabled));
        }
        return TabbedToolbarLayout(
          leading: leading,
          tabs: out,
          trailing: trailing,
        );
      case 'contextual':
        final sections = json['sections'];
        if (sections is! List) return null;
        final out = <ContextualSection>[];
        for (final s in sections) {
          if (s is! Map) return null;
          final (id, checked, enabled) =
              (s['id'], s['whileChecked'], s['whileEnabled'] ?? false);
          final groups = toolbarLayoutFromJson(s['groups']);
          if (id is! String ||
              groups == null ||
              (checked != null && checked is! String) ||
              enabled is! bool) {
            return null;
          }
          out.add(
            ContextualSection(
              id: id,
              groups: groups,
              whileChecked: checked as String?,
              whileEnabled: enabled,
            ),
          );
        }
        return ContextualToolbarLayout(
          leading: leading,
          sections: out,
          trailing: trailing,
        );
    }
    return null;
  }
}

/// One tab of a [TabbedToolbarLayout]: its label and its commands.
final class ToolbarTab {
  const ToolbarTab({
    required this.id,
    required this.label,
    required this.groups,
    this.whileEnabled = false,
  });

  /// Stable: tests and a saved layout refer to the tab by it.
  final String id;
  final String label;
  final ToolbarLayout groups;

  /// Shown only while any of the tab's own commands is enabled (the caret or
  /// selection is in a box they act on), and chosen when it appears.
  final bool whileEnabled;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'groups': groups,
    if (whileEnabled) 'whileEnabled': true,
  };
}

/// A row of tabs above the commands of the chosen tab. [leading] (left of
/// the tabs) and [trailing] (at the right end) are always visible.
final class TabbedToolbarLayout extends ToolbarArrangement {
  const TabbedToolbarLayout({
    this.leading = const [],
    required this.tabs,
    this.trailing = const [],
  });

  final ToolbarLayout leading;
  final List<ToolbarTab> tabs;
  final ToolbarLayout trailing;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'tabs',
    'leading': leading,
    'tabs': [for (final t in tabs) t.toJson()],
    'trailing': trailing,
  };
}

/// One middle section of a [ContextualToolbarLayout] and when it shows.
///
/// The first section whose condition holds is shown; a section with no
/// condition always holds, so it belongs last.
final class ContextualSection {
  const ContextualSection({
    required this.id,
    required this.groups,
    this.whileChecked,
    this.whileEnabled = false,
  });

  final String id;
  final ToolbarLayout groups;

  /// Shown while the command with this id is checked (the pen is the active
  /// tool).
  final String? whileChecked;

  /// Shown while any of the section's own commands is enabled (the text
  /// commands are enabled only while the caret is in a note).
  final bool whileEnabled;

  bool get unconditional => whileChecked == null && !whileEnabled;

  Map<String, Object?> toJson() => {
    'id': id,
    'groups': groups,
    'whileChecked': ?whileChecked,
    if (whileEnabled) 'whileEnabled': true,
  };
}

/// One bar: [leading] at the left and [trailing] at the right are always
/// visible; between them a shaded section swaps with the context (see
/// [ContextualSection]).
final class ContextualToolbarLayout extends ToolbarArrangement {
  const ContextualToolbarLayout({
    required this.leading,
    required this.sections,
    required this.trailing,
  });

  final ToolbarLayout leading;
  final List<ContextualSection> sections;
  final ToolbarLayout trailing;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'contextual',
    'leading': leading,
    'sections': [for (final s in sections) s.toJson()],
    'trailing': trailing,
  };
}

// The built-in layouts. Ids of commands that don't exist yet (image, AI
// box, highlighter...) have disabled placeholders (toolbar_placeholders.dart).

const List<String> _undoRedo = ['canvas.undo', 'canvas.redo'];
const List<String> _tools = [
  'canvas.select',
  'noted.drawing.pen',
  'noted.drawing.eraser',
];
const List<String> _inkColors = [
  'noted.drawing.color.0',
  'noted.drawing.color.1',
  'noted.drawing.color.2',
  'noted.drawing.color.3',
  'noted.drawing.color.4',
];
const List<String> _inkWidths = [
  'noted.drawing.width.2',
  'noted.drawing.width.4',
  'noted.drawing.width.8',
];
const ToolbarLayout _textTools = [
  [
    'noted.note.style.paragraph',
    'noted.note.style.heading1',
    'noted.note.style.heading2',
    'noted.note.style.heading3',
  ],
  [
    'noted.note.bold',
    'noted.note.italic',
    'noted.note.underline',
    'noted.note.strikethrough',
    'noted.note.highlight',
    'noted.note.textColor',
  ],
  [
    'noted.note.bulletedList',
    'noted.note.numberedList',
    'noted.note.checkList',
    'noted.note.outdent',
    'noted.note.indent',
  ],
  ['noted.note.link', 'noted.note.clearFormatting'],
];
const ToolbarLayout _insertTools = [
  [
    'noted.note.insertTable',
    'noted.note.insertEquation',
    'noted.note.link',
    'noted.note.insertDateTime',
  ],
  [
    'noted.image.insert',
    'noted.file.insert',
    'noted.code.insert',
    'noted.textfile.insert',
    'noted.textfile.new',
    'app.import',
    'noted.ai.insert',
    'noted.flow.insert',
    // Acts on the focused flow box.
    'noted.flow.makeTracker',
    'noted.sheet.insert',
    'noted.plan.insert',
    'noted.map.insert',
    'noted.model.insert',
    'noted.visual.insert',
    // Acts on the selected chart.
    'noted.visual.setup',
    'noted.slicer.insert',
    // Acts on the chart filter that is worked in.
    'noted.slicer.clear',
    'noted.collection.insert',
    'noted.photos.insert',
    'noted.ai.insertDecisionLog',
    'noted.steward.insert',
    'noted.encrypted.insert',
    // Device-level encrypted-box actions (0009): lock every box now, and drop
    // the remembered passphrases. No settings menu holds module commands.
    'noted.encrypted.lockAll',
    'noted.encrypted.forget',
    // Act on the selected note or flow box, or an AI box the steward made: "Steward: Read / Write /
    // Organize" (0244; Write is not offered on an AI box).
    'noted.steward.level.read',
    'noted.steward.level.write',
    'noted.steward.level.organize',
    // Rollover (task 8): the mode of the selected note or AI box and its size limit.
    'noted.steward.rollover.off',
    'noted.steward.rollover.size',
    'noted.steward.rollover.steward',
    'noted.steward.rollover.limit.64',
    'noted.steward.rollover.limit.256',
    'noted.steward.rollover.limit.1024',
    // On a box no steward owns now (its code was revoked): the steward takes it.
    'noted.steward.assign',
  ],
];

/// The commands that add a box, for the menu bar (the toolbar takes no keyboard
/// focus, 0097): a note, which the toolbar has no button for, then the
/// toolbar's own.
const List<String> insertBoxTools = [
  'canvas.insertNote',
  'noted.image.insert',
  'noted.file.insert',
  'noted.code.insert',
  'noted.textfile.insert',
  'noted.textfile.new',
  'app.import',
  'noted.ai.insert',
  'noted.flow.insert',
  'noted.sheet.insert',
  'noted.plan.insert',
  'noted.map.insert',
  'noted.model.insert',
  'noted.visual.insert',
  'noted.slicer.insert',
  'noted.collection.insert',
  'noted.photos.insert',
  'noted.photos.insert',
  'noted.ai.insertDecisionLog',
  'noted.encrypted.insert',
];

/// The commands that act on the active Sheet box: in the toolbar while there is
/// one, and in its context menu.
const ToolbarLayout sheetTools = [
  ['noted.sheet.cut', 'noted.sheet.copyCells', 'noted.sheet.paste'],
  [
    'noted.sheet.bold',
    'noted.sheet.alignLeft',
    'noted.sheet.alignCenter',
    'noted.sheet.alignRight',
    'noted.sheet.format',
    'noted.sheet.moreDecimals',
    'noted.sheet.fewerDecimals',
  ],
  [
    'noted.sheet.headerRow',
    'noted.sheet.insertRows',
    'noted.sheet.insertColumns',
    'noted.sheet.deleteRows',
    'noted.sheet.deleteColumns',
  ],
  ['noted.sheet.fillDown', 'noted.sheet.fillRight', 'noted.sheet.sortAscending', 'noted.sheet.sortDescending'],
  [
    'noted.sheet.addSheet',
    'noted.sheet.renameSheet',
    'noted.sheet.moveSheetLeft',
    'noted.sheet.moveSheetRight',
    'noted.sheet.deleteSheet',
  ],
  ['noted.sheet.recalculate'],
];

/// The commands that act on the selected items of the Plan box that is edited.
const ToolbarLayout planItemTools = [
  [
    'noted.plan.editText',
    'noted.plan.duplicate',
    'noted.plan.rotateLeft',
    'noted.plan.rotateRight',
    'noted.plan.mirrorAcross',
    'noted.plan.mirrorDown',
    'noted.plan.flipHinge',
    'noted.plan.flipSwing',
    'noted.plan.assignRoom',
    'noted.plan.delete',
    'noted.plan.openLink',
    'noted.plan.changePage',
  ],
  ['noted.plan.selectAll', 'noted.plan.selectSeveral', 'noted.plan.details'],
];

/// The commands of the Plan box that is edited in Focus view: in the toolbar
/// while there is one. Its context menu has [planItemTools] only.
const ToolbarLayout planTools = [
  [
    'noted.plan.select',
    'noted.plan.wall',
    'noted.plan.door',
    'noted.plan.window',
    'noted.plan.room',
    'noted.plan.measure',
    'noted.plan.pin',
    'noted.plan.pan',
    'noted.plan.zoom',
  ],
  // A dropdown: its symbols are between dividers in the More menu.
  ['noted.plan.symbol'],
  ...planItemTools,
  ['noted.plan.snapping', 'noted.plan.layers', 'noted.plan.units', 'noted.plan.image'],
  ['noted.plan.zoomOut', 'noted.plan.zoomIn', 'noted.plan.fit'],
];

/// The commands of the Map box that is edited in Focus view: in the toolbar
/// while there is one.
const ToolbarLayout mapTools = [
  ['noted.map.select', 'noted.map.pin', 'noted.map.distance', 'noted.map.area'],
  ['noted.map.addLayer', 'noted.map.layers', 'noted.map.features', 'noted.map.imagery'],
  ['noted.map.zoomOut', 'noted.map.zoomIn', 'noted.map.fit', 'noted.map.zoomToSelection'],
  ['noted.map.showOnPage', 'noted.map.fitOnPage', 'noted.map.units', 'noted.map.panel'],
];

/// The commands of the Model box that is in Focus view: in the toolbar while
/// there is one.
const ToolbarLayout modelTools = [
  ['noted.model.zoomOut', 'noted.model.zoomIn', 'noted.model.fit', 'noted.model.views'],
  ['noted.model.keepView', 'noted.model.fitOnPage', 'noted.model.showAll', 'noted.model.measure'],
  ['noted.model.addFile', 'noted.model.units', 'noted.model.panel'],
];

/// The command that acts on the selected Visual box, for its context menu.
const ToolbarLayout visualTools = [
  ['noted.visual.setup'],
];

/// The command that acts on the Slicer box that is worked in, for its context
/// menu.
const ToolbarLayout slicerTools = [
  ['noted.slicer.clear'],
];

/// The commands that act on the active Collection box: in the toolbar while
/// there is one, and in its context menu. The others of its commands are in the
/// menus of the box: a field's in its heading's, a view's in its tab's, and all
/// in the one of a narrow box.
const ToolbarLayout collectionTools = [
  ['noted.collection.cut', 'noted.collection.copyCells', 'noted.collection.paste', 'noted.collection.clearCells'],
  [
    'noted.collection.addRecord',
    'noted.collection.duplicateRecords',
    'noted.collection.deleteRecords',
    'noted.collection.moveRecordUp',
    'noted.collection.moveRecordDown',
  ],
  // A link has no other way to it with the keyboard.
  ['noted.collection.openRecord', 'noted.collection.openLink'],
  [
    'noted.collection.search',
    'noted.collection.filter',
    'noted.collection.sort',
    'noted.collection.group',
    'noted.collection.fields',
  ],
  ['noted.collection.addField', 'noted.collection.fieldSettings'],
];

/// The commands of the selected marks of a Photo comparison box, for its context
/// menu and the toolbar.
const ToolbarLayout photosMarkTools = [
  ['noted.photos.color'],
  ['noted.photos.editLabel', 'noted.photos.follow', 'noted.photos.unfollow', 'noted.photos.delete'],
  ['noted.photos.selectAll', 'noted.photos.selectSeveral', 'noted.photos.details'],
];

/// The commands of the Photo comparison box that is edited in Focus view: in the
/// toolbar while there is one. Its context menu has [photosMarkTools] only.
const ToolbarLayout photosTools = [
  [
    'noted.photos.select',
    'noted.photos.pin',
    'noted.photos.arrow',
    'noted.photos.line',
    'noted.photos.outline',
    'noted.photos.text',
    'noted.photos.setScale',
    'noted.photos.pan',
  ],
  [
    'noted.photos.single',
    'noted.photos.sideBySide',
    'noted.photos.slider',
    'noted.photos.overlay',
    'noted.photos.swap',
    'noted.photos.otherSide',
  ],
  ['noted.photos.lineUp', 'noted.photos.resetLineUp'],
  ...photosMarkTools,
  ['noted.photos.addPhotos', 'noted.photos.previousPhoto', 'noted.photos.nextPhoto', 'noted.photos.deletePhoto'],
  ['noted.photos.unit'],
  ['noted.photos.zoomOut', 'noted.photos.zoomIn', 'noted.photos.fit'],
];

/// The commands that act on the box being worked in, for its context menu. A
/// box gets those of its own type (their ids start with the type's), while any
/// of them is on.
const ToolbarLayout boxTools = [
  ...sheetTools,
  ...planItemTools,
  ...visualTools,
  ...slicerTools,
  ...collectionTools,
  ...photosMarkTools,
];

/// The layering commands (the selected box), for the Draw tab (OneNote keeps
/// Arrange there) and the Contextual bar.
const List<String> _layeringTools = [
  'canvas.bringToFront',
  'canvas.bringForward',
  'canvas.sendBackward',
  'canvas.sendToBack',
];

/// Tabs (OneNote-style): Home, Insert, Draw and View, Sheet while a Sheet box
/// is active, Plan, Map, Model or Photos while such a box is edited, and
/// Collection while a Collection box is active, with Undo and Redo left of the
/// tabs and Search all pages at the right, always visible.
const TabbedToolbarLayout tabbedToolbarLayout = TabbedToolbarLayout(
  leading: [_undoRedo],
  tabs: [
    ToolbarTab(id: 'home', label: 'Home', groups: _textTools),
    ToolbarTab(id: 'insert', label: 'Insert', groups: _insertTools),
    ToolbarTab(
      id: 'draw',
      label: 'Draw',
      groups: [
        [..._tools, 'noted.drawing.highlighter', 'noted.drawing.lasso'],
        _layeringTools,
        _inkColors,
        _inkWidths,
      ],
    ),
    ToolbarTab(
      id: 'view',
      label: 'View',
      groups: [
        ['canvas.zoomOut', 'canvas.zoomReset', 'canvas.zoomIn', 'canvas.fitAll'],
        ['canvas.pageBackground', 'canvas.find'],
      ],
    ),
    ToolbarTab(id: 'sheet', label: 'Sheet', whileEnabled: true, groups: sheetTools),
    ToolbarTab(id: 'plan', label: 'Plan', whileEnabled: true, groups: planTools),
    ToolbarTab(id: 'map', label: 'Map', whileEnabled: true, groups: mapTools),
    ToolbarTab(id: 'model', label: '3D model', whileEnabled: true, groups: modelTools),
    ToolbarTab(id: 'collection', label: 'Collection', whileEnabled: true, groups: collectionTools),
    ToolbarTab(id: 'photos', label: 'Photos', whileEnabled: true, groups: photosTools),
  ],
  trailing: [
    ['app.search'],
  ],
);

/// Contextual: one bar. Tools and Undo/Redo at the left; at the right
/// Search, Fit all, the zoom level and the page background; between them
/// the pen's colors and widths while the pen is active, the text tools
/// while the caret is in a note, the sheet tools while a Sheet box is active,
/// the plan, map or photo tools while such a box is edited, the collection
/// tools while a Collection box is active, and the insert tools otherwise.
const ContextualToolbarLayout contextualToolbarLayout = ContextualToolbarLayout(
  leading: [_tools, _undoRedo],
  sections: [
    ContextualSection(
      id: 'pen',
      whileChecked: 'noted.drawing.pen',
      groups: [_inkColors, _inkWidths],
    ),
    ContextualSection(
      id: 'text',
      whileEnabled: true,
      // The most used of Home's text tools, so the bar fits a canvas about
      // 1100 px wide without scrolling. Table and equation insert at the
      // caret, so they come along.
      groups: [
        [
          'noted.note.bold',
          'noted.note.italic',
          'noted.note.underline',
          'noted.note.strikethrough',
          'noted.note.highlight',
        ],
        [
          'noted.note.bulletedList',
          'noted.note.numberedList',
          'noted.note.checkList',
          'noted.note.outdent',
          'noted.note.indent',
          'noted.note.clearFormatting',
        ],
        ['noted.note.link', 'noted.note.insertTable', 'noted.note.insertEquation'],
      ],
    ),
    ContextualSection(id: 'sheet', whileEnabled: true, groups: sheetTools),
    ContextualSection(id: 'plan', whileEnabled: true, groups: planTools),
    ContextualSection(id: 'map', whileEnabled: true, groups: mapTools),
    ContextualSection(id: 'model', whileEnabled: true, groups: modelTools),
    ContextualSection(id: 'collection', whileEnabled: true, groups: collectionTools),
    ContextualSection(id: 'photos', whileEnabled: true, groups: photosTools),
    ContextualSection(id: 'insert', groups: [..._insertTools, _layeringTools]),
  ],
  trailing: [
    ['app.search', 'canvas.fitAll', 'canvas.zoomReset', 'canvas.pageBackground'],
  ],
);
