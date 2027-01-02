// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'app_settings.dart';
import 'binder_zip/binder_zip_flow.dart' show binderZipSupported;
import 'notebook.dart';
import 'notebook_search.dart';

/// Ids of the app's commands (Box API 0.4 command registry).
abstract final class AppCommands {
  // Pages (the "Pages" header, and a page row's menu).
  static const String newPage = 'app.page.new';
  static const String newPageFromTemplate = 'app.page.newFromTemplate';
  static const String newSubpage = 'app.page.newSubpage';
  static const String newSubpageFromTemplate = 'app.page.newSubpageFromTemplate';
  static const String saveAsTemplate = 'app.page.saveAsTemplate';
  static const String rename = 'app.page.rename';
  static const String moveUp = 'app.page.moveUp';
  static const String moveDown = 'app.page.moveDown';
  static const String indent = 'app.page.indent';
  static const String outdent = 'app.page.outdent';
  static const String delete = 'app.page.delete';
  static const String moveToFolder = 'app.page.moveToFolder';
  static const String pageSettings = 'app.page.settings';
  static const String pageAssignToSteward = 'app.page.assignToSteward';

  // Binders (the "Pages" header, and a binder header's menu).
  static const String newBinder = 'app.binder.new';
  static const String newBinderInFolder = 'app.binder.newInFolder';
  static const String openBinder = 'app.binder.open';
  static const String newBinderFromTemplate = 'app.binder.newFromTemplate';
  static const String binderNewPage = 'app.binder.newPage';
  static const String binderNewPageFromTemplate =
      'app.binder.newPageFromTemplate';
  static const String binderCover = 'app.binder.cover';
  static const String binderSaveAsTemplate = 'app.binder.saveAsTemplate';
  static const String binderRemove = 'app.binder.remove';
  static const String binderSettings = 'app.binder.settings';
  static const String binderAssignToSteward = 'app.binder.assignToSteward';
  static const String binderSaveZip = 'app.binder.saveZip';
  static const String openBinderZip = 'app.binder.openZip';


  // Theme.
  // Default folders (the settings menu).
  static const String defaultPageFolder = 'app.settings.defaultPageFolder';
  static const String defaultBinderFolder = 'app.settings.defaultBinderFolder';

  // Import (Insert, More).
  static const String import = 'app.import';

  // Search.
  static const String search = 'app.search';

  static const String themeLight = 'app.theme.light';
  static const String themeDark = 'app.theme.dark';

  static String themeId(ThemeSetting s) => 'app.theme.${s.value}';

  // Toolbar (the settings menu).
  static String toolbarId(ToolbarStyle s) => 'app.toolbar.${s.value}';

  // Context menu (the settings menu and View).
  static String contextMenuId(ContextMenuStyle s) => 'app.contextMenu.${s.name}';
  static String newBoxUnitsId(UnitSystem s) => 'app.newBoxUnits.${s.name}';

  // The menu bar and the contextual panel.
  static const String viewPanel = 'app.view.panel';
  static const String helpShortcuts = 'app.help.shortcuts';
  static const String helpAbout = 'app.help.about';
  static const String helpAccounts = 'app.help.accounts';
  static const String helpReportProblem = 'app.help.reportProblem';
  static const String helpGettingStarted = 'app.help.gettingStarted';
  static const String helpGettingStartedCopy = 'app.help.gettingStartedCopy';
  static const String helpCheckUpdates = 'app.help.checkForUpdates';
  static const String helpOldCopies = 'app.help.oldCopies';

}

/// What the page tree can do that needs the screen (dialogs, asking for a
/// folder, snack bars). The sidebar implements it; the commands call it.
abstract interface class PageTreeActions {
  Future<void> newStandalonePage();
  Future<void> newPageFromTemplate();
  Future<void> newBinder();
  Future<void> newBinderInFolder();
  Future<void> openBinder();
  Future<void> newBinderFromTemplate();
  Future<void> newSubpage(PageMeta page);
  Future<void> newSubpageFromTemplate(PageMeta page);
  Future<void> saveAsTemplate(PageMeta page);
  Future<void> rename(PageMeta page);
  Future<void> indent(PageMeta page);

  /// Runs a move of a page, showing a [NotebookException] it throws on screen
  /// instead of leaving it uncaught; false then.
  Future<bool> guardMove(Future<bool> Function() move);
  Future<void> delete(PageMeta page);
  Future<void> moveToFolder(PageMeta page);
  Future<void> pageSettings(PageMeta page);

  /// Assigns every orphaned box of [page] to its binder's steward (the box
  /// owners no steward resolves to), and says what it did.
  Future<void> assignOrphansOnPage(PageMeta page);
  Future<void> binderNewPage(BinderSection binder);
  Future<void> binderNewPageFromTemplate(BinderSection binder);
  Future<void> binderSaveAsTemplate(BinderSection binder);
  Future<void> binderRemove(BinderSection binder);
  Future<void> binderSettings(BinderSection binder);

  /// The same for every page of [binder].
  Future<void> assignOrphansInBinder(BinderSection binder);
  Future<void> binderSaveZip(BinderSection binder);
  Future<void> openBinderZip();
}

/// New page's keys, also used by the home when no page tree is on screen.
const SingleActivator newPageShortcut = SingleActivator(LogicalKeyboardKey.keyN, control: true);
const List<SingleActivator> newPageAlternateShortcuts = [
  SingleActivator(LogicalKeyboardKey.keyN, meta: true),
];

/// The commands of the "Pages" header: new page (Ctrl+N), new binder, new
/// binder in another folder and open binder (when this device can pick a
/// folder), and the same from a template.
CommandRegistry pagesHeaderCommands(Notebook nb, PageTreeActions a) {
  final canPickFolder = nb.pickFolder != null;
  return CommandRegistry()..registerAll([
    Command(
      id: AppCommands.newPage,
      label: 'New page',
      icon: Icons.add_rounded,
      // Works anywhere in the window, also in a note editor (the editor has
      // no Ctrl+N of its own) and on a read-only page.
      shortcut: newPageShortcut,
      alternateShortcuts: newPageAlternateShortcuts,
      whileEditing: true,
      whileReadOnly: true,
      invoke: a.newStandalonePage,
    ),
    Command(
      id: AppCommands.newPageFromTemplate,
      label: 'New page from template…',
      icon: Icons.note_add_rounded,
      invoke: a.newPageFromTemplate,
    ),
    Command(
      id: AppCommands.newBinder,
      label: 'New binder',
      icon: Icons.create_new_folder_rounded,
      invoke: a.newBinder,
    ),
    Command(
      id: AppCommands.newBinderInFolder,
      label: 'New binder in another folder…',
      icon: Icons.create_new_folder_rounded,
      enabled: () => canPickFolder,
      invoke: a.newBinderInFolder,
    ),
    Command(
      id: AppCommands.openBinder,
      label: 'Open binder…',
      icon: Icons.folder_open_rounded,
      enabled: () => canPickFolder,
      invoke: a.openBinder,
    ),
    Command(
      id: AppCommands.newBinderFromTemplate,
      label: 'New binder from template…',
      icon: Icons.create_new_folder_rounded,
      invoke: a.newBinderFromTemplate,
    ),
  ]);
}

/// The commands for page [p]'s menu, with the enabled states the menu shows
/// (a first page can't move up or indent, a top-level page can't outdent).
CommandRegistry pageCommands(Notebook nb, PageMeta p, PageTreeActions a) {
  final tree = nb.treeOfPage(p.id);
  final siblings = tree.siblingsOf(p.id);
  final i = siblings.indexWhere((s) => s.id == p.id);
  return CommandRegistry()..registerAll([
    Command(
      id: AppCommands.newSubpage,
      label: 'New subpage',
      icon: Icons.subdirectory_arrow_right_rounded,
      invoke: () => a.newSubpage(p),
    ),
    Command(
      id: AppCommands.newSubpageFromTemplate,
      label: 'New subpage from template…',
      icon: Icons.note_add_rounded,
      invoke: () => a.newSubpageFromTemplate(p),
    ),
    Command(
      id: AppCommands.saveAsTemplate,
      label: 'Save as template…',
      icon: Icons.bookmark_add_rounded,
      invoke: () => a.saveAsTemplate(p),
    ),
    Command(
      id: AppCommands.rename,
      label: 'Rename',
      icon: Icons.edit_rounded,
      invoke: () => a.rename(p),
    ),
    Command(
      id: AppCommands.moveUp,
      label: 'Move up',
      icon: Icons.arrow_upward_rounded,
      enabled: () => i > 0,
      invoke: () => a.guardMove(() => nb.moveUp(p.id)),
    ),
    Command(
      id: AppCommands.moveDown,
      label: 'Move down',
      icon: Icons.arrow_downward_rounded,
      enabled: () => i >= 0 && i < siblings.length - 1,
      invoke: () => a.guardMove(() => nb.moveDown(p.id)),
    ),
    Command(
      id: AppCommands.indent,
      label: 'Indent',
      icon: Icons.format_indent_increase_rounded,
      enabled: () => i > 0,
      invoke: () => a.indent(p),
    ),
    Command(
      id: AppCommands.outdent,
      label: 'Outdent',
      icon: Icons.format_indent_decrease_rounded,
      enabled: () => tree.parentIdOf(p.id) != null,
      invoke: () => a.guardMove(() => nb.outdent(p.id)),
    ),
    Command(
      id: AppCommands.moveToFolder,
      label: 'Move to folder…',
      icon: Icons.drive_file_move_rounded,
      enabled: () => nb.pickFolder != null,
      invoke: () => a.moveToFolder(p),
    ),
    Command(
      id: AppCommands.pageSettings,
      label: 'Page settings…',
      icon: Icons.tune_rounded,
      invoke: () => a.pageSettings(p),
    ),
    if (nb.binderOfPage(p.id) case final binder? when nb.stewardCanAssign(binder) && !nb.isReadOnlyPage(p.id))
      Command(
        id: AppCommands.pageAssignToSteward,
        label: 'Assign its boxes to the steward',
        icon: Icons.assignment_ind_outlined,
        invoke: () => a.assignOrphansOnPage(p),
      ),
    Command(
      id: AppCommands.delete,
      label: 'Delete',
      icon: Icons.delete_outline_rounded,
      invoke: () => a.delete(p),
    ),
  ]);
}

/// The commands for binder [b]'s menu. A binder whose folder is away only
/// offers removing it from the sidebar.
CommandRegistry binderCommands(
  Notebook nb,
  BinderSection b,
  PageTreeActions a,
) {
  final registry = CommandRegistry();
  if (b.available) {
    registry.registerAll([
      Command(
        id: AppCommands.binderNewPage,
        label: 'New page',
        icon: Icons.add_rounded,
        invoke: () => a.binderNewPage(b),
      ),
      Command(
        id: AppCommands.binderNewPageFromTemplate,
        label: 'New page from template…',
        icon: Icons.note_add_rounded,
        invoke: () => a.binderNewPageFromTemplate(b),
      ),
      Command(
        id: AppCommands.binderCover,
        label: 'Open cover',
        icon: Icons.book_rounded,
        invoke: () => nb.showCover(b.path),
      ),
      Command(
        id: AppCommands.binderSettings,
        label: 'Binder settings…',
        icon: Icons.tune_rounded,
        invoke: () => a.binderSettings(b),
      ),
      if (nb.stewardCanAssign(b.path))
        Command(
          id: AppCommands.binderAssignToSteward,
          label: 'Assign its boxes to the steward',
          icon: Icons.assignment_ind_outlined,
          invoke: () => a.assignOrphansInBinder(b),
        ),
      Command(
        id: AppCommands.binderSaveAsTemplate,
        label: 'Save as template…',
        icon: Icons.bookmark_add_rounded,
        invoke: () => a.binderSaveAsTemplate(b),
      ),
      if (binderZipSupported)
        Command(
          id: AppCommands.binderSaveZip,
          label: 'Save as .zip…',
          icon: Icons.folder_zip_outlined,
          invoke: () => a.binderSaveZip(b),
        ),
    ]);
  }
  registry.register(
    Command(
      id: AppCommands.binderRemove,
      label: 'Remove from sidebar',
      icon: Icons.remove_circle_outline_rounded,
      invoke: () => a.binderRemove(b),
    ),
  );
  return registry;
}

/// File › Open binder from .zip… (desktop; the menu bar only).
Command openBinderZipCommand(Notebook nb, PageTreeActions a) => Command(
  id: AppCommands.openBinderZip,
  label: 'Open binder from .zip…',
  icon: Icons.folder_zip_outlined,
  enabled: () => nb.pickFolder != null,
  invoke: a.openBinderZip,
);

/// The settings commands that change a default folder: each opens the folder
/// picker and stores the folder. A [NotebookException] (a folder that holds a
/// binder, or is missing) is thrown to the caller.
CommandRegistry folderSettingsCommands(Notebook nb) => CommandRegistry()
  ..registerAll([
    Command(
      id: AppCommands.defaultPageFolder,
      label: 'Default page folder',
      icon: Icons.folder_open_rounded,
      enabled: () => nb.pickFolder != null,
      invoke: () async {
        final path = await nb.pickFolder?.call();
        if (path != null) await nb.setDefaultPageFolder(path);
      },
    ),
    Command(
      id: AppCommands.defaultBinderFolder,
      label: 'Default binder folder',
      icon: Icons.folder_open_rounded,
      enabled: () => nb.pickFolder != null,
      invoke: () async {
        final path = await nb.pickFolder?.call();
        if (path != null) await nb.setDefaultBinderFolder(path);
      },
    ),
  ]);

/// The "Search all pages" command (Ctrl+Shift+F, or the toolbar's Search
/// button): it puts the caret in the sidebar's search field. It works in a
/// note editor and on a read-only page. The registry that gets it owns and
/// disposes it, so every registry needs its own.
Command searchCommand(NotebookSearch search) => Command(
  id: AppCommands.search,
  label: 'Search all pages',
  icon: Icons.manage_search_rounded,
  shortcut: const SingleActivator(LogicalKeyboardKey.keyF, control: true, shift: true),
  alternateShortcuts: const [
    SingleActivator(LogicalKeyboardKey.keyF, meta: true, shift: true),
  ],
  whileEditing: true,
  whileReadOnly: true,
  invoke: search.requestFocus,
);

/// The toolbar commands: Tabs, Contextual. The one in use is checked.
CommandRegistry toolbarCommands(AppSettings settings) => CommandRegistry()
  ..registerAll([
    for (final s in ToolbarStyle.values)
      Command(
        id: AppCommands.toolbarId(s),
        label: s.label,
        icon: switch (s) {
          ToolbarStyle.tabs => Icons.tab_rounded,
          ToolbarStyle.contextual => Icons.view_stream_rounded,
        },
        checked: () => settings.toolbar == s,
        listenable: settings,
        invoke: () => settings.toolbar = s,
      ),
  ]);

/// The theme commands: Follow system, Light, Dark. The one in use is
/// checked.
CommandRegistry themeCommands(AppSettings settings) => CommandRegistry()
  ..registerAll([
    for (final s in ThemeSetting.values)
      Command(
        id: AppCommands.themeId(s),
        label: s.label,
        icon: switch (s) {
          ThemeSetting.system => Icons.brightness_auto_rounded,
          ThemeSetting.light => Icons.light_mode_rounded,
          ThemeSetting.dark => Icons.dark_mode_rounded,
        },
        checked: () => settings.theme == s,
        listenable: settings,
        invoke: () => settings.theme = s,
      ),
  ]);

/// The context menu commands: List, Radial. The one in use is checked. Radial
/// is saved in `settings.json` (see [AppSettings.contextMenu]).
CommandRegistry contextMenuCommands(AppSettings settings) => CommandRegistry()
  ..registerAll([
    for (final s in ContextMenuStyle.values)
      Command(
        id: AppCommands.contextMenuId(s),
        label: switch (s) {
          ContextMenuStyle.list => 'List',
          ContextMenuStyle.radial => 'Radial',
        },
        icon: switch (s) {
          ContextMenuStyle.list => Icons.menu_rounded,
          ContextMenuStyle.radial => Icons.radio_button_unchecked_rounded,
        },
        checked: () => settings.contextMenu == s,
        listenable: settings,
        invoke: () => settings.contextMenu = s,
      ),
  ]);

/// The units a new box that measures starts with (the Plan box's now): Metric,
/// Imperial. The one in use is checked.
CommandRegistry newBoxUnitsCommands(AppSettings settings) => CommandRegistry()
  ..registerAll([
    for (final s in UnitSystem.values)
      Command(
        id: AppCommands.newBoxUnitsId(s),
        label: s.label,
        icon: Icons.straighten_rounded,
        checked: () => settings.newBoxUnits == s,
        listenable: settings,
        invoke: () => settings.newBoxUnits = s,
      ),
  ]);

/// The Import command (Insert, and the More menu): takes documents and
/// images through the open dialog and asks how each is added. Works where a
/// page can take files. The registry that gets it owns and disposes it.
Command importCommand(Notebook nb, Future<void> Function() run) => Command(
  id: AppCommands.import,
  label: 'Import…',
  icon: Icons.file_open_rounded,
  text: () => 'Import',
  enabled: () => nb.attachments != null && nb.readOnlyReason == null && !(nb.current?.readOnly ?? true),
  listenable: nb,
  invoke: run,
);
