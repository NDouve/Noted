// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart'
    show
        Command,
        ContextMenuStyle,
        NotedMenuDivider,
        NotedMenuHeading,
        NotedMenuItem,
        NotedMetrics,
        ToolbarStyle;

import 'about_dialog.dart';
import 'app_commands.dart';
import 'app_settings.dart';
import 'connect_ai_dialog.dart';
import 'device_storage.dart' show isMobilePlatform;
import 'microsoft_account.dart';
import 'notebook.dart';
import 'problem_report_dialog.dart';
import 'update/app_update.dart';
import 'update/update_ui.dart';

/// The gear at the bottom of the sidebar: a menu to choose the theme, the
/// toolbar and the default folders for new pages and binders.
class SettingsMenu extends StatelessWidget {
  const SettingsMenu({super.key, required this.settings, this.notebook, this.microsoft, this.update});

  /// The app's own updating; its switch shows in a copy that can update.
  final AppUpdate? update;

  static const String _updatesId = 'check-updates';

  static const String _aboutId = 'about-noted';
  static const String _accountsId = 'accounts';
  static const String _connectAiId = 'connect-ai';
  static const String _reportId = 'report-problem';

  final AppSettings settings;

  /// The Microsoft account, in a build that has a client id; null hides every
  /// trace of Microsoft sign-in. Reached through Accounts.
  final MicrosoftAccount? microsoft;

  /// Needed for the default folders; without it only the theme is offered.
  final Notebook? notebook;

  @override
  Widget build(BuildContext context) {
    final nb = notebook;
    final canPick = nb != null && nb.pickFolder != null;
    return ListenableBuilder(
      listenable: Listenable.merge([settings, ?nb, ?update]),
      builder: (context, _) => Align(
        alignment: Alignment.centerLeft,
        child: PopupMenuButton<String>(
          key: const ValueKey('settings-menu'),
          tooltip: 'Settings',
          icon: const Icon(Icons.settings_rounded),
          onSelected: (id) {
            if (id == _aboutId) {
              unawaited(showAboutNoted(context));
              return;
            }
            if (id == _updatesId) {
              final messenger = ScaffoldMessenger.maybeOf(context);
              try {
                settings.checkForUpdates = !settings.checkForUpdates;
              } on SettingsSaveException catch (e) {
                messenger?.hideCurrentSnackBar();
                messenger?.showSnackBar(SnackBar(content: Text(e.message), showCloseIcon: true));
              }
              return;
            }
            if (id == _reportId && nb != null) {
              unawaited(
                showProblemReport(context, notebook: nb, settings: settings, microsoftSignIn: microsoft != null),
              );
              return;
            }
            if (id == _accountsId && microsoft != null) {
              unawaited(showAccounts(context, microsoft!));
              return;
            }
            if (id == _connectAiId && nb != null) {
              unawaited(showConnectAi(context, nb));
              return;
            }
            final theme = themeCommands(settings);
            final toolbar = toolbarCommands(settings);
            final contextMenu = contextMenuCommands(settings);
            final units = newBoxUnitsCommands(settings);
            if (theme[id] != null) {
              theme.invoke(id);
            } else if (contextMenu[id] != null) {
              contextMenu.invoke(id);
            } else if (toolbar[id] != null) {
              toolbar.invoke(id);
            } else if (units[id] != null) {
              units.invoke(id);
            } else if (nb != null) {
              _guard(context, () => folderSettingsCommands(nb).invoke(id));
            }
          },
          itemBuilder: (context) {
            final theme = themeCommands(settings);
            final toolbar = toolbarCommands(settings);
            final contextMenu = contextMenuCommands(settings);
            final units = newBoxUnitsCommands(settings);
            Widget check(Command c) => SizedBox(
              width: NotedMetrics.of(context).icon,
              child: (c.checked ?? false)
                  ? Icon(
                      Icons.check_rounded,
                      size: NotedMetrics.of(context).icon,
                    )
                  : null,
            );
            return [
              const NotedMenuHeading('Theme'),
              for (final s in ThemeSetting.values)
                NotedMenuItem<String>(
                  key: ValueKey('theme-${s.value}'),
                  value: AppCommands.themeId(s),
                  label: theme[AppCommands.themeId(s)]!.label,
                  leading: check(theme[AppCommands.themeId(s)]!),
                ),
              const NotedMenuHeading('Toolbar'),
              for (final s in ToolbarStyle.values)
                NotedMenuItem<String>(
                  key: ValueKey('toolbar-${s.value}'),
                  value: AppCommands.toolbarId(s),
                  label: toolbar[AppCommands.toolbarId(s)]!.label,
                  leading: check(toolbar[AppCommands.toolbarId(s)]!),
                ),
              // One checkable item; the choice is saved (0168 follow-up).
              NotedMenuItem<String>(
                key: const ValueKey('context-menu-radial'),
                value: AppCommands.contextMenuId(
                  settings.contextMenu == ContextMenuStyle.radial
                      ? ContextMenuStyle.list
                      : ContextMenuStyle.radial,
                ),
                label: 'Radial context menu',
                leading: check(contextMenu[AppCommands.contextMenuId(ContextMenuStyle.radial)]!),
              ),
              const NotedMenuHeading('Units for new plans'),
              for (final s in UnitSystem.values)
                NotedMenuItem<String>(
                  key: ValueKey('new-box-units-${s.value}'),
                  value: AppCommands.newBoxUnitsId(s),
                  label: units[AppCommands.newBoxUnitsId(s)]!.label,
                  leading: check(units[AppCommands.newBoxUnitsId(s)]!),
                ),
              if (canPick) ...[
                const NotedMenuHeading('Default page folder'),
                NotedMenuItem<String>(
                  key: const ValueKey('settings-default-page-folder'),
                  value: AppCommands.defaultPageFolder,
                  label: nb.newPageFolderPath,
                  icon: Icons.folder_open_rounded,
                ),
                const NotedMenuHeading('Default binder folder'),
                NotedMenuItem<String>(
                  key: const ValueKey('settings-default-binder-folder'),
                  value: AppCommands.defaultBinderFolder,
                  label: nb.defaultBinderFolderPath,
                  icon: Icons.folder_open_rounded,
                ),
              ],
              if (update?.canUpdate ?? false)
                checkForUpdatesEntry(value: _updatesId, on: settings.checkForUpdates),
              const NotedMenuDivider(),
              if (nb?.aiAccess != null)
                const NotedMenuItem<String>(
                  key: ValueKey('settings-connect-ai'),
                  value: _connectAiId,
                  label: 'Connect an AI',
                  icon: Icons.hub_outlined,
                ),
              if (microsoft != null)
                const NotedMenuItem<String>(
                  key: ValueKey('settings-accounts'),
                  value: _accountsId,
                  label: 'Accounts',
                  icon: Icons.account_circle_outlined,
                ),
              // A desktop window has these in its Help menu too.
              if (isMobilePlatform && nb != null)
                const NotedMenuItem<String>(
                  key: ValueKey('settings-report-problem'),
                  value: _reportId,
                  label: 'Report a problem…',
                  icon: Icons.bug_report_outlined,
                ),
              const NotedMenuItem<String>(
                key: ValueKey('settings-about'),
                value: _aboutId,
                label: 'About Noted',
                icon: Icons.info_outline_rounded,
              ),
            ];
          },
        ),
      ),
    );
  }

  /// Runs [action], showing a [NotebookException] in a SnackBar.
  Future<void> _guard(BuildContext context, Future<Object?> Function() action) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await action();
    } on NotebookException catch (e) {
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(SnackBar(content: Text(e.message), showCloseIcon: true));
    }
  }
}
