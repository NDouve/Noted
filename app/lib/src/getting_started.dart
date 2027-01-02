// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The "Getting started" sample binder (desktop only): an asset the app opens
// as File › Open binder from .zip… would, and the first-start offer of it.
// The asset is made by test/support/getting_started_sample.dart.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'app_settings.dart';
import 'attachment_copy.dart' show createFolderCoordinated, removeFolderCoordinated;
import 'binder_zip/binder_open.dart';
import 'binder_zip/binder_zip_flow.dart' show binderZipSupported;
import 'binder_zip/zip_check.dart';
import 'binder_zip/zip_extract.dart' show createNewFile;
import 'device_storage.dart';
import 'export/export_roots.dart';
import 'notebook.dart';

/// The sample binder's id, the same in every copy of the asset.
const String gettingStartedBinderId = '6e6f746564000000';

const String gettingStartedAsset = 'assets/samples/getting-started.zip';

// The folder the asset holds the binder in.
const String _folderName = 'Getting started';

/// Where the asset is unpacked from. Tests replace it.
@visibleForTesting
Directory Function() gettingStartedTempRoot = () => Directory.systemTemp;

// The notebooks an open is running for: a second call meanwhile does nothing.
final Set<Notebook> _opening = {};

// Answers the first-start offer, if it waits for one; says so if that couldn't
// be saved.
void _answerOffer(ScaffoldMessengerState? messenger, AppSettings? settings) {
  if (settings == null || settings.answerGettingStartedOffer()) return;
  messenger?..hideCurrentSnackBar()..showSnackBar(
    const SnackBar(content: Text("Noted couldn't save your answer. Try again."), showCloseIcon: true),
  );
}

/// Shows the "Getting started" binder: its cover if it is listed; else the
/// folder of an earlier copy in the default binder folder, added back as it is;
/// else a new one opened from the app's own `.zip` into that folder. A failure
/// is said in a snack bar. Nothing is made while the binder file in the folder
/// of the sample's name can't be read. Asking for it answers the first-start offer.
Future<void> openGettingStarted(BuildContext context, Notebook notebook) async {
  if (!binderZipSupported) return;
  // Taken before the first await: the caller's widget may be gone after it.
  final messenger = ScaffoldMessenger.maybeOf(context);
  _answerOffer(messenger, notebook.settings);
  if (!_opening.add(notebook)) return;
  final bundle = DefaultAssetBundle.of(context);
  String? message;
  try {
    notebook.binderZipRefuseWhileHeld();
    final listed = notebook.binders
        .where((b) => b.available && b.binder?.id == gettingStartedBinderId)
        .firstOrNull;
    if (listed != null) {
      notebook.showCover(listed.path);
      return;
    }
    // Listed but unavailable: left to the zip flow, which says so.
    final earlier = notebook.listedBinderTitle(gettingStartedBinderId) == null
        ? await _inFolder(() => _earlierCopy(notebook.defaultBinderFolderPath))
        : null;
    message = earlier == null ? (await _open(notebook, bundle)).message : await _addBack(notebook, earlier);
  } on BinderZipException catch (e) {
    message = e.message;
  } on NotebookException catch (e) {
    message = e.message;
  } on Object catch (e) {
    debugPrint('Opening the sample binder failed: $e');
    message = zipRefused("it can't be read").message;
  } finally {
    _opening.remove(notebook);
  }
  if (messenger != null && messenger.mounted) {
    messenger.showSnackBar(SnackBar(content: Text(message), showCloseIcon: true));
  }
}

// Runs a step on the default binder folder: its failure is the folder's, not the
// `.zip`'s.
Future<T> _inFolder<T>(Future<T> Function() step) async {
  try {
    return await step();
  } on FileSystemException catch (e) {
    debugPrint('Using the default binder folder failed: $e');
    throw const NotebookException("The default binder folder can't be used. Choose another one in Settings.");
  }
}

// The folder in [parent] that holds the sample binder, or null. Reads only; a
// folder whose binder file can't be read is not one. Hidden folders are an
// open's staging. Throws if several hold it, or if none is found and the binder
// file in the folder of the sample's name is there but can't be read: it may be
// the sample.
Future<String?> _earlierCopy(String parent) async {
  final dir = Directory(parent);
  if (!await dir.exists()) return null;
  final folders = [
    await for (final e in dir.list(followLinks: false))
      if (e is Directory && !e.uri.pathSegments.lastWhere((s) => s.isNotEmpty).startsWith('.')) e.path,
  ]..sort();
  final copies = <String>[];
  for (final path in folders) {
    final read = await BinderStore(Directory(path)).read();
    if (read is BinderFound && read.binder.id == gettingStartedBinderId) copies.add(path);
  }
  // An id in two folders adds neither (0140).
  if (copies.length > 1) {
    throw const NotebookException('There are several copies of $_folderName. Use Open binder… to choose one.');
  }
  if (copies.isNotEmpty) return copies.single;
  final own = await BinderStore(Directory('$parent${Platform.pathSeparator}$_folderName')).read();
  if (own is BinderUnreadable) {
    throw const NotebookException("$_folderName can't be opened yet: its file isn't downloaded or can't be read.");
  }
  return null;
}

// Adds [path] back as Open binder… does: nothing of it is replaced, and the
// user's edits and AI access stay. Refused if the folder no longer holds the
// sample.
Future<String> _addBack(Notebook notebook, String path) async {
  final section =
      (await notebook.addBinderChecked(path, create: false, expectId: gettingStartedBinderId)).section;
  if (!section.available) throw NotebookException(section.reason ?? "The binder in $path couldn't be opened.");
  notebook.showCover(section.path);
  return 'Opened "${section.title}".';
}

Future<BinderZipOpened> _open(Notebook notebook, AssetBundle bundle) async {
  final parent = notebook.defaultBinderFolderPath;
  final refused = notebook.binderZipParentRefusal(parent);
  if (refused != null) throw NotebookException(refused);
  // Made as New binder makes it: the built-in folder only.
  if (notebook.settings?.defaultBinderFolder == null || parent == notebook.builtinBinderFolderPath) {
    await _inFolder(() => createFolderCoordinated(Directory(parent)));
  } else if (!await Directory(parent).exists()) {
    throw const NotebookException('The default binder folder was not found. Choose another one in Settings.');
  }
  final data = await bundle.load(gettingStartedAsset);
  final temp = await gettingStartedTempRoot().createTemp('noted-sample-');
  final zip = '${temp.path}${Platform.pathSeparator}getting-started.zip';
  ContentIdentity? written;
  try {
    createNewFile(zip, data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), (id) => written = id);
    return await BinderZipOpen(
      notebook,
      zipPath: zip,
      parent: parent,
      roots: () => exportRefusedRoots(notebook, settings: notebook.settings),
    ).run();
  } finally {
    try {
      final identity = written;
      if (identity != null) await deleteFileIfMatches(zip, identity: identity);
      await removeFolderCoordinated(temp);
    } on Object catch (e) {
      debugPrint('Removing the sample\'s temporary file failed: $e');
    }
  }
}

/// The first-start offer of the sample: a quiet band over the page until it is
/// answered. Nothing where the answer is in, or there are no binder `.zip`s.
class GettingStartedOffer extends StatelessWidget {
  const GettingStartedOffer({super.key, required this.notebook, required this.settings});

  final Notebook notebook;
  final AppSettings settings;

  static const String text =
      'Noted has had little testing by others, so keep a backup of your notes. '
      'If something goes wrong, choose Help, Report a problem. '
      'Open a sample binder? You can remove it later.';

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        if (!binderZipSupported || isMobilePlatform || !settings.gettingStartedOfferPending) {
          return const SizedBox.shrink();
        }
        final m = NotedMetrics.of(context);
        final scheme = Theme.of(context).colorScheme;
        final side = isNarrowLayout(context) ? m.space3 : m.space8;
        return ColoredBox(
          color: scheme.surfaceContainerLowest,
          child: Padding(
            padding: EdgeInsets.fromLTRB(side, m.space2, side, m.space2),
            child: DecoratedBox(
              key: const ValueKey('getting-started-offer'),
              decoration: BoxDecoration(
                color: scheme.surface,
                border: Border.all(color: scheme.outline),
                borderRadius: m.borderLg,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: m.space3, vertical: m.space2),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: m.space3,
                  runSpacing: m.space2,
                  children: [
                    Text(text, style: NotedTypography.of(context).body.copyWith(color: scheme.onSurface)),
                    Wrap(
                      spacing: m.space2,
                      runSpacing: m.space2,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('getting-started-open'),
                          onPressed: () => unawaited(openGettingStarted(context, notebook)),
                          child: const Text('Open the sample'),
                        ),
                        TextButton(
                          key: const ValueKey('getting-started-decline'),
                          onPressed: () => _answerOffer(ScaffoldMessenger.maybeOf(context), settings),
                          child: const Text('No thanks'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
