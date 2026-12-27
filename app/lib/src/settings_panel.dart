// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_box_ai/noted_box_ai.dart' show AiActivityRow, AiCodeDialog, AiCodeRow;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'ai/ai_access_service.dart';
import 'device_storage.dart';
import 'notebook.dart';
import 'page_location.dart';
import 'steward_settings_section.dart';

/// Opens the settings panel of page [pageId] (the "Page settings" button in
/// the page header): Background, Images and files, AI access and the box
/// types allowed. Each setting shows what the page inherits and from where,
/// and offers an exemption of its own.
Future<void> showPageSettings(BuildContext context, Notebook notebook, String pageId) =>
    showDialog<void>(
      context: context,
      builder: (context) => SettingsPanel.page(notebook: notebook, pageId: pageId),
    );

/// Opens the settings panel of the binder in folder [binderPath] (the
/// "Binder settings" button on the binder). A binder sets values; it has no
/// exemptions.
Future<void> showBinderSettings(BuildContext context, Notebook notebook, String binderPath) {
  // The steward's settings: a steward box is migrated, then read (the
  // Steward section shows "Reading…" meanwhile).
  unawaited(
    notebook.prepareStewardSettings(binderPath).catchError((Object e) {
      debugPrint('Reading the steward of $binderPath failed: $e');
      return null;
    }),
  );
  return showDialog<void>(
    context: context,
    builder: (context) => SettingsPanel.binder(notebook: notebook, binderPath: binderPath),
  );
}

/// The days a new code lasts, 0 for never.
const List<int> settingsExpiryDays = [0, 1, 7, 30];

/// What the panel calls a box type.
String boxTypeName(String typeId) => switch (typeId) {
  'noted.note' => 'Note boxes',
  'noted.drawing' => 'Drawing boxes',
  'noted.image' => 'Image boxes',
  'noted.file' => 'File boxes',
  'noted.code' => 'Code blocks',
  'noted.textfile' => 'Text files',
  aiBoxTypeId => 'AI boxes',
  'noted.flow' => 'Flow boxes',
  'noted.sheet' => 'Sheet',
  'noted.plan' => 'Floor plans',
  'noted.map' => 'Maps',
  'noted.model' => '3D models',
  'noted.collection' => 'Collections',
  'noted.visual' => 'Charts',
  'noted.slicer' => 'Chart filters',
  'noted.photos' => 'Photo comparisons',
  'noted.encrypted' => 'Encrypted boxes',
  stewardBoxTypeId => 'Steward boxes',
  stewardInboxTypeId => 'Steward inbox boxes',
  _ => typeId,
};

/// What the list of box types says about one beside its name, or null.
String? boxTypeNote(String typeId) => switch (typeId) {
  // What its snapshot holds (sheet_snapshot.dart).
  'noted.sheet' => 'Search finds only the first 60 rows and 20 columns of a sheet.',
  // A cut list says so in the snapshot (plan_snapshot.dart).
  'noted.plan' => 'Search finds the names and labels of a floor plan, of a very large one only the first.',
  // What its snapshot leaves out (map_snapshot.dart).
  'noted.map' => 'Search doesn\'t find the feature names or field values of a map.',
  // Its snapshot names the first parts only (model_snapshot.dart).
  'noted.model' => 'Search finds only the first 50 part names of a model.',
  // Its snapshot stops at a size (collection_snapshot.dart).
  'noted.collection' => 'Search finds only the first part of a large collection.',
  // Its snapshot has no more (visual_snapshot.dart).
  'noted.visual' => 'Search finds the title of a chart, the name of its source and its first 20 rows.',
  // Its snapshot's words (slicer_data.dart).
  'noted.slicer' => 'Search finds a chart filter by "chart filter", its title, its field and what is picked.',
  // So does this one (photos_snapshot.dart).
  'noted.photos' => 'Search finds the captions, dates, labels and names of a photo comparison, of a very large one only the first.',
  _ => null,
};

/// What a box of this type is called in the list of boxes under a point
/// ("Note"), or null for a type this build has no name for.
String? boxTypeSingularName(String typeId) => switch (typeId) {
  'noted.note' => 'Note',
  'noted.drawing' => 'Drawing',
  'noted.image' => 'Image',
  'noted.file' => 'File',
  'noted.code' => 'Code block',
  'noted.textfile' => 'Text file',
  aiBoxTypeId => 'AI box',
  'noted.flow' => 'Flow box',
  'noted.sheet' => 'Sheet',
  'noted.plan' => 'Floor plan',
  'noted.map' => 'Map',
  'noted.model' => '3D model',
  'noted.collection' => 'Collection',
  'noted.visual' => 'Chart',
  'noted.slicer' => 'Chart filter',
  'noted.photos' => 'Photo comparison',
  'noted.encrypted' => 'Encrypted box',
  _ => null,
};

/// What the panel says after converting a page's attachments [to] one way:
/// how many changed, the files kept in the folder for their size, and the
/// boxes left as they were because they changed while it ran.
String conversionNotice(AttachmentConversion r, AttachmentStorage to) {
  final n = r.changed;
  final again = switch (to) {
    AttachmentStorage.embedded => 'Embed attachments',
    AttachmentStorage.folder => 'Move attachments to folder',
  };
  final s = r.skipped.length;
  final parts = [
    // Nothing changed and something failed: the failure is the news.
    if (n > 0 || r.failed == 0)
    switch (to) {
      AttachmentStorage.embedded => 'Embedded $n ${n == 1 ? 'attachment' : 'attachments'}',
      AttachmentStorage.folder => 'Moved $n ${n == 1 ? 'attachment' : 'attachments'} to the folder',
    },
    if (r.overLimit.isNotEmpty) 'Kept in the folder (over 5 MB): ${r.overLimit.join(', ')}',
    if (r.failed > 0)
      switch (to) {
        AttachmentStorage.embedded =>
          '${r.failed == 1 ? '1 attachment' : '${r.failed} attachments'} could not be embedded and '
              '${r.failed == 1 ? 'stays' : 'stay'} in the folder. Try Embed attachments again later',
        AttachmentStorage.folder =>
          '${r.failed == 1 ? '1 attachment' : '${r.failed} attachments'} could not be moved to the folder and '
              '${r.failed == 1 ? 'stays' : 'stay'} in the page. Try Move attachments to folder again later',
      },
    if (s > 0)
      '${s == 1 ? '1 box' : '$s boxes'} changed while this ran and ${s == 1 ? 'was' : 'were'} '
          'left as ${s == 1 ? 'it was' : 'they were'}; press $again again',
  ];
  // A full stop between parts, and at the end, only where the part before
  // doesn't end in one already (a file name may).
  final text = StringBuffer();
  for (final (i, p) in parts.indexed) {
    if (i > 0) text.write(parts[i - 1].endsWith('.') ? ' ' : '. ');
    text.write(p);
  }
  return parts.last.endsWith('.') ? '$text' : '$text.';
}

String _expiryLabel(int days) => switch (days) {
  0 => 'None',
  1 => '1 day',
  _ => '$days days',
};

/// The settings of one page or one binder, as a dialog.
class SettingsPanel extends StatefulWidget {
  const SettingsPanel.page({super.key, required this.notebook, required String this.pageId})
    : binderPath = null;

  const SettingsPanel.binder({super.key, required this.notebook, required String this.binderPath})
    : pageId = null;

  final Notebook notebook;
  final String? pageId;
  final String? binderPath;

  bool get isPage => pageId != null;

  @override
  State<SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<SettingsPanel> {
  Notebook get nb => widget.notebook;
  AiAccessService? get ai => nb.aiAccess;
  String? get _pid => widget.pageId;
  // The binder's folder, also after it was renamed while this is open.
  String? get _path {
    final key = _binderKey;
    if (key == null) return null;
    for (final b in nb.binders) {
      if (nb.binderKeyOf(b.path) == key) return b.path;
    }
    return widget.binderPath;
  }

  late final String? _binderKey = widget.binderPath == null ? null : nb.binderKeyOf(widget.binderPath!);

  // Why the last change could not be made, and a note about the last
  // conversion of attachments.
  String? _error;
  String? _notice;

  BinderSection? get _section {
    for (final b in nb.binders) {
      if (b.path == _path) return b;
    }
    return null;
  }

  bool get _readOnly {
    final id = _pid;
    if (id != null) return nb.isReadOnlyPage(id);
    final s = _section;
    return s == null || !s.available || nb.isPullOnlyLocation(s.path);
  }

  // The location whose pull-only message applies.
  String? get _pullLoc {
    final id = _pid;
    return id != null ? nb.folderOfPage(id) : _path;
  }

  // Why it is read-only, when it is a pull-only location.
  bool get _pullOnly {
    final id = _pid;
    if (id != null) return nb.isPullOnlyPage(id);
    final p = _path;
    return p != null && nb.isPullOnlyLocation(p);
  }

  Future<void> _run(Future<void> Function() change) async {
    try {
      await change();
      if (mounted && _error != null) setState(() => _error = null);
    } on NotebookException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on AiAccessException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isPage ? 'Page settings' : 'Binder settings';
    return AlertDialog(
      key: const ValueKey('settings-panel'),
      title: Text(title),
      content: SizedBox(
        width: 560,
        child: ListenableBuilder(
          listenable: Listenable.merge([nb, ?ai]),
          builder: (context, _) => ScrollCue(cueKey: const ValueKey('settings-scroll-cue'), child: _body(context)),
        ),
      ),
      actions: [
        FilledButton(
          key: const ValueKey('settings-close'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    if (widget.isPage && nb.pageTitleOf(_pid!) == null || !widget.isPage && _section == null) {
      return Text('This is no longer available.', style: text.bodySmall);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_readOnly) ...[
          Text(
            _pullOnly ? _pullLoc == null ? Notebook.pullOnlyMessage : nb.pullOnlyMessageFor(_pullLoc!) : 'Read-only: changes are off until this is available again.',
            key: const ValueKey('settings-read-only'),
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          SizedBox(height: m.space3),
        ],
        if (_error != null) ...[
          Semantics(container: true, liveRegion: true, child: Text(
            _error!,
            key: const ValueKey('settings-error'),
            style: text.bodySmall?.copyWith(color: scheme.error),
          )),
          SizedBox(height: m.space3),
        ],
        if (widget.isPage) ...[
          _location(context),
          _divider(m),
          _background(context),
          _divider(m),
          _layoutMode(context),
          _divider(m),
        ],
        if (!widget.isPage) ...[
          _folder(context),
          _divider(m),
        ],
        _imagesAndFiles(context),
        _divider(m),
        _aiAccess(context),
        _divider(m),
        // The steward (curator stage 1): set up here, its inbox included.
        if (!widget.isPage) ...[
          StewardSettingsSection(
            key: ValueKey('steward-section-$_binderKey'),
            notebook: nb,
            binderPath: _path!,
            readOnly: _readOnly,
            run: _run,
          ),
          _divider(m),
        ],
        _boxTypes(context),
      ],
    );
  }

  Widget _divider(NotedMetrics m) => Padding(
    padding: EdgeInsets.symmetric(vertical: m.space4),
    child: const Divider(height: 1),
  );

  // Pieces ---------------------------------------------------------------------

  Widget _heading(BuildContext context, String title) =>
      Text(title, style: Theme.of(context).textTheme.titleSmall);

  Widget _muted(BuildContext context, String text, {Key? key}) => Text(
    text,
    key: key,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );

  Widget _chips(BuildContext context, List<Widget> chips) =>
      Wrap(spacing: NotedMetrics.of(context).space2, runSpacing: NotedMetrics.of(context).space1, children: chips);

  Widget _chip(
    String key,
    String label, {
    required bool selected,
    required VoidCallback? onTap,
    String? tooltip,
  }) {
    final chip = ChoiceChip(
      key: ValueKey(key),
      label: Text(label, softWrap: true, maxLines: 4, overflow: TextOverflow.visible),
      selected: selected,
      onSelected: onTap == null ? null : (_) => onTap(),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip, child: chip);
  }

  String _sourceName(ConfigSource s) => switch (s.kind) {
    ConfigSourceKind.own => 'this page',
    ConfigSourceKind.page => 'the parent page "${nb.pageTitleOf(s.pageId!) ?? 'Untitled page'}"',
    ConfigSourceKind.binder => 'the binder',
    ConfigSourceKind.appDefault => 'the app default',
  };

  // "Same as binder (Privileged)": the choice to follow what is inherited.
  String _inheritLabel(ConfigSource s, String value) => switch (s.kind) {
    ConfigSourceKind.page => 'Same as parent ($value)',
    ConfigSourceKind.binder => 'Same as binder ($value)',
    ConfigSourceKind.appDefault || ConfigSourceKind.own => 'App default ($value)',
  };

  // "Privileged (keep even if the binder changes)": an own choice equal to
  // what is inherited, so it is not mistaken for "Same as ...".
  String _pinLabel(ConfigSource s, String value) => switch (s.kind) {
    ConfigSourceKind.page => '$value (keep even if the parent changes)',
    ConfigSourceKind.binder => '$value (keep even if the binder changes)',
    ConfigSourceKind.appDefault || ConfigSourceKind.own => '$value (keep even if the app default changes)',
  };

  // Location -------------------------------------------------------------------

  Widget _location(BuildContext context) {
    final m = NotedMetrics.of(context);
    final id = _pid!;
    final folder = pageFolderPath(nb, id);
    final binder = nb.binderOfPage(id);
    String? binderTitle;
    if (binder != null) {
      for (final b in nb.binders) {
        if (b.path == binder) binderTitle = (b.binder?.title.trim().isEmpty ?? true) ? b.path : b.title;
      }
    }
    // A subpage is stored beside its parent page.
    final parentId = nb.treeOfPage(id).parentIdOf(id);
    final parentTitle = parentId == null ? null : nb.pageTitleOf(parentId);
    final canPick = nb.pickFolder != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(context, 'Location'),
        SizedBox(height: m.space1),
        if (binderTitle != null) ...[
          _muted(
            context,
            'In the binder "$binderTitle". Its page files are in this folder:',
            key: const ValueKey('settings-location-binder'),
          ),
          SizedBox(height: m.space1),
        ] else if (parentId != null)
          _muted(
            context,
            'Same as its parent page'
            '${parentTitle == null || parentTitle.isEmpty ? '' : ' "$parentTitle"'}. The file is in this folder:',
            key: const ValueKey('settings-location-parent'),
          )
        else
          _muted(context, 'This page\'s file is in this folder:'),
        SizedBox(height: m.space1),
        SelectableText(
          folder ?? 'Not found on this device',
          key: const ValueKey('settings-location-path'),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        // Copies of this binder beside it (found by its id): not used.
        if (binder != null)
          for (final other in nb.binderAlsoIn(binder)) ...[
            SizedBox(height: m.space1),
            _muted(
              context,
              'Also in $other (not used)',
              key: ValueKey('settings-location-also-$other'),
            ),
            if (!isMobilePlatform)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('settings-location-also-show-$other'),
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('Show other copy'),
                  onPressed: () => _showFolder(other),
                ),
              ),
          ],
        SizedBox(height: m.space2),
        Wrap(
          spacing: m.space2,
          children: [
            if (!isMobilePlatform)
              OutlinedButton.icon(
                key: const ValueKey('settings-location-show'),
                icon: const Icon(Icons.folder_open_rounded),
                label: Text(showFolderLabel()),
                onPressed: folder == null ? null : () => _showFolder(folder),
              ),
            if (canPick)
              OutlinedButton.icon(
                key: const ValueKey('settings-location-move'),
                icon: const Icon(Icons.drive_file_move_rounded),
                label: const Text('Move to folder…'),
                onPressed: _readOnly ? null : _moveToFolder,
              ),
          ],
        ),
      ],
    );
  }

  // The binder's folder, and the command that names it after the title (0280).
  Widget _folder(BuildContext context) {
    final m = NotedMetrics.of(context);
    final path = _path!;
    final why = nb.binderFolderRenameReason(path);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(context, 'Location'),
        SizedBox(height: m.space1),
        _muted(context, "This binder's pages are in this folder:"),
        SizedBox(height: m.space1),
        SelectableText(
          path,
          key: const ValueKey('settings-binder-folder'),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        SizedBox(height: m.space2),
        OutlinedButton.icon(
          key: const ValueKey('settings-rename-folder'),
          icon: const Icon(Icons.drive_file_rename_outline_rounded),
          label: const Text('Rename folder to match title'),
          onPressed: (why != null && !why.passes) || _renaming ? null : _renameFolder,
        ),
        // Said at the top of the panel already in a pull-only location.
        if (why != null && !_pullOnly) ...[
          SizedBox(height: m.space1),
          _muted(context, why.text, key: const ValueKey('settings-rename-folder-reason')),
        ],
      ],
    );
  }

  bool _renaming = false;

  Future<void> _renameFolder() async {
    setState(() => _renaming = true);
    await _run(() => nb.renameBinderFolderToTitle(_path!));
    if (mounted) setState(() => _renaming = false);
  }

  Future<void> _showFolder(String folder) async {
    final ok = await showFolderInFileManager(folder);
    if (mounted) {
      setState(
        () => _error = ok ? null : "Couldn't open $folder. It may be on another device or not available now.",
      );
    }
  }

  Future<void> _moveToFolder() => _run(() async {
    final path = await nb.pickFolder?.call();
    if (path == null) return;
    await nb.moveToFolder(_pid!, path);
  });

  // Background -----------------------------------------------------------------

  Widget _background(BuildContext context) {
    final id = _pid!;
    // A page that isn't open can be changed too: the notebook loads it,
    // changes its header and saves it (0074).
    final current = nb.backgroundOf(id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(context, 'Background'),
        SizedBox(height: NotedMetrics.of(context).space1),
        _muted(context, 'Drawn behind this page only; it is not inherited.'),
        SizedBox(height: NotedMetrics.of(context).space2),
        _chips(context, [
          for (final b in PageBackground.values)
            _chip(
              'settings-bg-${b.name}',
              pageBackgroundLabel(b),
              selected: current == b,
              onTap: _readOnly ? null : () => _run(() => nb.setBackground(id, b)),
            ),
        ]),
      ],
    );
  }

  // Layout ---------------------------------------------------------------------

  Widget _layoutMode(BuildContext context) {
    final id = _pid!;
    final managed = nb.managedLayoutOf(id) ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(context, 'Layout'),
        SizedBox(height: NotedMetrics.of(context).space1),
        _muted(
          context,
          'Managed lays boxes out on a 12-column grid: new notes go in the flow, a growing note pushes the ones below it down, and a pinned or dragged box stays where it is.',
        ),
        SizedBox(height: NotedMetrics.of(context).space2),
        _chips(context, [
          _chip(
            'settings-layout-freeform',
            'Freeform',
            selected: !managed,
            onTap: _readOnly ? null : () => _run(() => nb.setManagedLayout(id, false)),
          ),
          _chip(
            'settings-layout-managed',
            'Managed',
            selected: managed,
            onTap: _readOnly ? null : () => _run(() => nb.setManagedLayout(id, true)),
          ),
        ]),
      ],
    );
  }

  // Images and files -------------------------------------------------------------

  Widget _imagesAndFiles(BuildContext context) {
    final m = NotedMetrics.of(context);
    final id = _pid;
    final Widget choices;
    final String now;
    if (id != null) {
      final own = nb.ownAttachmentStorage(id);
      final (value, source) = nb.inheritedAttachmentStorageFor(id);
      final effective = nb.attachmentStorageFor(id);
      now = own == null
          ? '${effective.label}, from ${_sourceName(source)}'
          : '${effective.label}, set on this page';
      choices = _chips(context, [
        _chip(
          'settings-att-inherit',
          _inheritLabel(source, value.label),
          selected: own == null,
          onTap: _readOnly ? null : () => _run(() => nb.setAttachmentStorage(id, null)),
        ),
        for (final s in AttachmentStorage.values)
          _chip(
            'settings-att-${s.value}',
            s.label,
            selected: own == s,
            onTap: _readOnly ? null : () => _run(() => nb.setAttachmentStorage(id, s)),
          ),
      ]);
    } else {
      final value = _section?.binder?.attachmentStorage ?? AttachmentStorage.folder;
      now = value.label;
      choices = _chips(context, [
        for (final s in AttachmentStorage.values)
          _chip(
            'settings-att-${s.value}',
            s.label,
            selected: value == s,
            onTap: _readOnly ? null : () => _run(() => nb.setBinderAttachmentStorage(_path!, s)),
          ),
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(context, 'Images and files'),
        SizedBox(height: m.space1),
        _muted(context, 'Where images and files are stored: $now.', key: const ValueKey('settings-att-now')),
        SizedBox(height: m.space2),
        choices,
        if (id != null) ...[
          SizedBox(height: m.space2),
          Wrap(
            spacing: m.space2,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('settings-att-embed'),
                icon: const Icon(Icons.move_down_rounded),
                label: const Text('Embed attachments'),
                onPressed: _readOnly ? null : () => _convert(AttachmentStorage.embedded),
              ),
              OutlinedButton.icon(
                key: const ValueKey('settings-att-to-folder'),
                icon: const Icon(Icons.drive_folder_upload_rounded),
                label: const Text('Move attachments to folder'),
                onPressed: _readOnly ? null : () => _convert(AttachmentStorage.folder),
              ),
            ],
          ),
          if (_notice != null) ...[
            SizedBox(height: m.space1),
            _muted(context, _notice!, key: const ValueKey('settings-att-notice')),
          ],
        ],
      ],
    );
  }

  Future<void> _convert(AttachmentStorage to) => _run(() async {
    final r = await nb.convertAttachments(_pid!, to);
    if (mounted) setState(() => _notice = conversionNotice(r, to));
  });

  // AI access ----------------------------------------------------------------------

  Widget _aiAccess(BuildContext context) {
    final m = NotedMetrics.of(context);
    final id = _pid;
    final List<Widget> chips;
    final String now;
    final AiAccess effective;
    if (id != null) {
      final own = nb.ownAiAccess(id);
      final inherited = nb.inheritedAiAccessFor(id);
      final eff = nb.shownAiAccessFor(id);
      effective = eff.value;
      now = '${eff.value.label}, ${eff.source == ConfigSource.own ? 'set on this page' : 'from ${_sourceName(eff.source)}'}';
      chips = [
        _chip(
          'settings-ai-inherit',
          _inheritLabel(inherited.source, inherited.value.label),
          selected: own == null,
          onTap: _readOnly ? null : () => _run(() => nb.setAiAccess(id, null)),
        ),
        // The value equal to the inherited one is a pin: it stays when the
        // parent, binder or default changes, so it is labelled as that.
        for (final s in nb.allowedOwnAiAccessFor(id))
          _chip(
            'settings-ai-${s.value}',
            s == inherited.value ? _pinLabel(inherited.source, s.label) : s.label,
            selected: own == s,
            onTap: _readOnly ? null : () => _run(() => nb.setAiAccess(id, s)),
          ),
      ];
    } else {
      final own = nb.binderAiAccess(_path!);
      effective = own ?? defaultAiAccess;
      now = own == null ? '${defaultAiAccess.label}, the app default' : '${own.label}, set on this binder';
      chips = [
        _chip(
          'settings-ai-inherit',
          'App default (${defaultAiAccess.label})',
          selected: own == null,
          onTap: _readOnly ? null : () => _run(() => nb.setBinderAiAccess(_path!, null)),
        ),
        for (final s in AiAccess.values)
          _chip(
            'settings-ai-${s.value}',
            s == defaultAiAccess ? _pinLabel(ConfigSource.appDefault, s.label) : s.label,
            selected: own == s,
            onTap: _readOnly ? null : () => _run(() => nb.setBinderAiAccess(_path!, s)),
          ),
      ];
    }
    final service = ai;
    final target = _codeTarget();
    final hasCodes = service != null && target != null && service.codesFor(target.kind!, target.id).isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(context, 'AI access'),
        SizedBox(height: m.space1),
        _muted(
          context,
          'Open: any AI using Noted can read it. Privileged: only a chat with a code can. '
          'Guarded: no AI can. An AI writes only in its own AI box.',
        ),
        SizedBox(height: m.space1),
        _muted(context, 'Now: $now.', key: const ValueKey('settings-ai-now')),
        SizedBox(height: m.space2),
        _chips(context, chips),
        if (service != null && target != null && (effective == AiAccess.privileged || hasCodes)) ...[
          SizedBox(height: m.space4),
          _CodesSection(
            key: ValueKey('settings-codes-${target.id}'),
            service: service,
            target: target,
            subject: widget.isPage ? 'this page' : 'this binder',
            run: _run,
          ),
        ],
      ],
    );
  }

  AiCodeTarget? _codeTarget() {
    final id = _pid;
    if (id != null) return AiCodeTarget.page(id);
    final b = _section?.binder;
    return b == null ? null : AiCodeTarget.binder(b.id);
  }

  // Box types allowed --------------------------------------------------------------

  Widget _boxTypes(BuildContext context) {
    final m = NotedMetrics.of(context);
    final types = nb.switchableBoxTypes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(context, 'Box types allowed'),
        SizedBox(height: m.space1),
        _muted(
          context,
          widget.isPage
              ? 'A box type that is not allowed shows its boxes read-only and can not be added here. '
                    'Nothing is deleted. A page can only tighten what its parent and binder allow.'
              : 'A box type that is not allowed shows its boxes read-only on this binder’s pages. '
                    'Nothing is deleted. A page can tighten this further.',
        ),
        SizedBox(height: m.space2),
        if (types.isEmpty) _muted(context, 'No box types can be switched here.'),
        for (final t in types) ...[
          _typeRow(context, t),
          if (boxTypeNote(t) case final note?)
            Padding(
              padding: EdgeInsets.only(bottom: m.space2),
              child: _muted(context, note, key: ValueKey('settings-type-$t-note')),
            ),
        ],
      ],
    );
  }

  Widget _typeRow(BuildContext context, String t) {
    final m = NotedMetrics.of(context);
    final id = _pid;
    final Widget choices;
    if (id != null) {
      final inherited = nb.inheritedBoxTypeFor(id, t);
      final own = nb.ownBoxType(id, t);
      if (!inherited.allowed) {
        choices = _muted(
          context,
          'Not allowed (set by ${_sourceName(inherited.source!)})',
          key: ValueKey('settings-type-$t-inherited'),
        );
      } else {
        choices = _chips(context, [
          _chip(
            'settings-type-$t-allowed',
            'Allowed',
            selected: own != false,
            onTap: _readOnly ? null : () => _run(() => nb.setBoxType(id, t, null)),
          ),
          _chip(
            'settings-type-$t-off',
            'Not allowed here',
            selected: own == false,
            onTap: _readOnly ? null : () => _run(() => nb.setBoxType(id, t, false)),
          ),
        ]);
      }
    } else {
      final own = nb.binderBoxType(_path!, t);
      choices = _chips(context, [
        _chip(
          'settings-type-$t-allowed',
          'Allowed',
          selected: own != false,
          onTap: _readOnly ? null : () => _run(() => nb.setBinderBoxType(_path!, t, null)),
        ),
        _chip(
          'settings-type-$t-off',
          'Not allowed here',
          selected: own == false,
          onTap: _readOnly ? null : () => _run(() => nb.setBinderBoxType(_path!, t, false)),
        ),
      ]);
    }
    return Padding(
      padding: EdgeInsets.only(bottom: m.space2),
      // Beside the name when there is room for the chips; under it on a narrow
      // panel, where chips squeezed next to the name would clip their labels.
      child: LayoutBuilder(
        builder: (context, c) => c.maxWidth < 360
            ? Column(
                key: ValueKey('settings-type-$t'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(boxTypeName(t)),
                  SizedBox(height: m.space1),
                  choices,
                ],
              )
            : Row(
                key: ValueKey('settings-type-$t'),
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(width: 130, child: Text(boxTypeName(t))),
                  Expanded(child: choices),
                ],
              ),
      ),
    );
  }
}

/// The codes of a page or binder (Privileged access): the list with each
/// code's approval, Connect a chat, and the activity.
class _CodesSection extends StatelessWidget {
  const _CodesSection({
    super.key,
    required this.service,
    required this.target,
    required this.subject,
    required this.run,
  });

  final AiAccessService service;
  final AiCodeTarget target;
  final String subject;
  final Future<void> Function(Future<void> Function()) run;

  Future<void> _revoke(BuildContext context, AiCode c) async {
    final label = c.label.isEmpty ? 'this connection' : c.label;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Revoke $label?'),
        content: Text('This chat can no longer read $subject.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          OutlinedButton(
            key: const ValueKey('settings-revoke-confirm'),
            style: notedDestructiveButtonStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (ok ?? false) await run(() => service.revoke(c.id));
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    // Lighter than the section headings (titleSmall): smaller, muted.
    final sub = text.labelMedium?.copyWith(color: scheme.onSurfaceVariant);
    final kind = target.kind!;
    final now = DateTime.now();
    final codes = service.codesFor(kind, target.id);
    final activity = service.activityFor(kind, target.id).reversed.take(30).toList();
    final problem = service.problem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Codes', key: const ValueKey('settings-codes-heading'), style: sub),
            TextButton.icon(
              key: const ValueKey('settings-connect'),
              icon: Icon(Icons.add_link_rounded, size: m.icon, color: scheme.onSurfaceVariant),
              label: const Text('Connect a chat (Reader)'),
              onPressed: problem != null
                  ? null
                  : () => showDialog<void>(
                      context: context,
                      builder: (context) => _ConnectDialog(service: service, target: target),
                    ),
            ),
          ],
        ),
        if (problem != null)
          Text(problem, key: const ValueKey('settings-codes-problem'), style: text.bodySmall?.copyWith(color: scheme.error)),
        if (codes.isEmpty)
          Text(
            'No chats have a code for $subject yet.',
            key: const ValueKey('settings-no-codes'),
            style: muted,
          )
        else
          for (final c in codes)
            Padding(
              padding: EdgeInsets.only(top: m.space2),
              child: AiCodeRow(
                code: c,
                now: now,
                keyPrefix: 'settings',
                approvalWhenExpired: true,
                onRevoke: () => _revoke(context, c),
                aliases: service.aliasNames(c.id),
                onRemoveAlias: (name) => run(() async {
                  final why = await service.removeAlias(name, c.id);
                  if (why != null) throw AiAccessException(why);
                }),
              ),
            ),
        SizedBox(height: m.space2),
        Text('Activity', key: const ValueKey('settings-activity-heading'), style: sub),
        SizedBox(height: m.space1),
        if (activity.isEmpty)
          Text('Nothing yet.', key: const ValueKey('settings-no-activity'), style: muted)
        else
          for (var i = 0; i < activity.length; i++)
            AiActivityRow(index: i, entry: activity[i], keyPrefix: 'settings'),
      ],
    );
  }
}

enum _Stage { details, code }

/// Connect a chat (Reader) to a page or binder: a label and an optional
/// expiry, then the code, shown once with Copy.
class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({required this.service, required this.target});

  final AiAccessService service;
  final AiCodeTarget target;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  final TextEditingController _label = TextEditingController();
  _Stage _stage = _Stage.details;
  int _days = 0;
  bool _busy = false;
  String? _error;

  // The code, only while it is on screen; Noted keeps just its hash.
  String? _code;
  String _codeLabel = '';

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final label = _label.text.trim();
    if (label.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final code = await widget.service.issue(
        widget.target,
        role: AiCodeRole.reader,
        label: label,
        expires: _days == 0 ? null : DateTime.now().add(Duration(days: _days)),
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _code = code;
        _codeLabel = label;
        _stage = _Stage.code;
      });
    } on AiAccessException catch (e) {
      // Nothing was issued, so there is no code to show.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // The code is shown once: a click outside or Escape must not close it.
    return PopScope(
      canPop: _stage != _Stage.code && !_busy,
      child: _stage == _Stage.details
          ? AlertDialog(
              title: const Text('Connect a chat'),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'A Reader can read everything this code covers. It can not write.',
                        style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      SizedBox(height: m.space3),
                      TextField(
                        key: const ValueKey('settings-code-label'),
                        controller: _label,
                        autofocus: true,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                          labelText: 'Label',
                          hintText: 'Feedback – work chat',
                        ),
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _create(),
                      ),
                      SizedBox(height: m.space4),
                      Text('Expires', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      SizedBox(height: m.space1),
                      Wrap(
                        spacing: m.space2,
                        children: [
                          for (final d in settingsExpiryDays)
                            ChoiceChip(
                              key: ValueKey('settings-code-expiry-$d'),
                              label: Text(_expiryLabel(d)),
                              selected: _days == d,
                              onSelected: (_) => setState(() => _days = d),
                            ),
                        ],
                      ),
                      if (_error != null) ...[
                        SizedBox(height: m.space2),
                        Semantics(container: true, liveRegion: true, child: Text(
                          _error!,
                          key: const ValueKey('settings-code-error'),
                          style: TextStyle(color: scheme.error),
                        )),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  key: const ValueKey('settings-code-create'),
                  onPressed: _label.text.trim().isEmpty || _busy ? null : _create,
                  child: const Text('Create code'),
                ),
              ],
            )
          : AiCodeDialog(
              label: _codeLabel,
              code: _code ?? '',
              keyPrefix: 'settings-code',
              offer: widget.service.aliasOffer(_code ?? ''),
              copyKey: 'settings-code-copy',
              onDone: () {
                // Drop the code with the dialog.
                _code = null;
                Navigator.pop(context);
              },
            ),
    );
  }
}
