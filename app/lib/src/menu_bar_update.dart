// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'menu_bar.dart';

/// The Help menu, and the Update button.
extension on AppMenuBarState {
  List<_Entry> _help() => [
    if (binderZipSupported) _appItem(AppCommands.helpGettingStarted),
    if (binderZipSupported) _appItem(AppCommands.helpGettingStartedCopy),
    _appItem(AppCommands.helpShortcuts),
    if (widget.microsoft != null) _appItem(AppCommands.helpAccounts),
    _appItem(AppCommands.helpReportProblem),
    if (widget.update != null) _appItem(AppCommands.helpCheckUpdates),
    if (widget.update?.oldCopies.available ?? false) _appItem(AppCommands.helpOldCopies),
    _appItem(AppCommands.helpAbout),
  ];

  // The Update button, left of Details, only while a newer version is known. It
  // takes no focus by itself.
  Widget _updateButton(BuildContext context, AppUpdate update, UpdateBarFit fit) {
    if (updateButtonLabel(update) == null) return const SizedBox.shrink();
    final colors = NotedColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    // Working, it can't be clicked but is still to be read.
    final words = WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? scheme.onSurfaceVariant : scheme.onSurface,
    );
    return Padding(
      padding: EdgeInsets.only(right: fit.gap),
      child: _FocusRing(
        builder: (node) => TextButton(
          key: const ValueKey('update-button'),
          focusNode: node,
          onPressed: update.working
              ? null
              : () {
                  // From the keyboard: the focus goes back to where it was.
                  if (_holding) _exit(restoreFocus: true);
                  unawaited(update.update());
                },
          style: _itemStyle(context, bar: true).copyWith(
            padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: fit.pad)),
            foregroundColor: words,
            iconColor: words,
            side: WidgetStatePropertyAll(BorderSide(color: colors.outlineControl)),
          ),
          child: updateButtonContent(context, update, fit),
        ),
      ),
    );
  }

  // The bar's right end with an updater: the button gets what Details leaves.
  Widget _updateEnd(BuildContext context, AppUpdate update, bool details) => ListenableBuilder(
    listenable: update,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final fit = updateBarFit(context, update, constraints.maxWidth, details: details);
        return Row(
          children: [
            Expanded(
              child: Align(alignment: Alignment.centerRight, child: _updateButton(context, update, fit)),
            ),
            if (details) _detailsToggle(context, end: fit.end),
          ],
        );
      },
    ),
  );
}
