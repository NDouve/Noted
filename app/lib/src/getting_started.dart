// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The "Getting started" sample binder (desktop only): an asset the app opens
// as File › Open binder from .zip… would, and the first-start offer of it.
// A fresh copy beside the first is the same asset with ids and a title of its
// own. The asset is made by test/support/getting_started_sample.dart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'import/import_limits.dart';
import 'import/zip_reader.dart';
import 'notebook.dart';

/// The sample binder's id, the same in every copy of the asset.
const String gettingStartedBinderId = '6e6f746564000000';

const String gettingStartedAsset = 'assets/samples/getting-started.zip';

// The folder the asset holds the binder in, and its title.
const String _folderName = 'Getting started';

// The start of the binder id and of every page id in the asset, and of nothing
// else in it.
const String _idPrefix = '6e6f74656400';

// The same for the box ids: new ones keep a copied box link in its own copy.
const String _boxPrefix = 'b00000000000';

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
Future<void> openGettingStarted(BuildContext context, Notebook notebook) =>
    _asked(context, notebook, (bundle) async {
      final listed = notebook.binders
          .where((b) => b.available && b.binder?.id == gettingStartedBinderId)
          .firstOrNull;
      if (listed != null) {
        notebook.showCover(listed.path);
        return null;
      }
      // Listed but unavailable: left to the zip flow, which says so.
      final earlier = notebook.listedBinderTitle(gettingStartedBinderId) == null
          ? await _inFolder(() => _earlierCopy(notebook.defaultBinderFolderPath))
          : null;
      return earlier == null ? (await _open(notebook, bundle)).message : await _addBack(notebook, earlier);
    });

/// Opens a fresh copy of the "Getting started" binder beside whatever is there,
/// as "Getting started 2", then 3, and so on, with ids of its own. Nothing else
/// is changed. Failures and the first-start offer as [openGettingStarted].
Future<void> startGettingStartedAgain(BuildContext context, Notebook notebook) =>
    _asked(context, notebook, (bundle) async => (await _open(notebook, bundle, again: true)).message);

// Runs [open] and says what it returns, or why it failed. Nothing while another
// is running for [notebook].
Future<void> _asked(
  BuildContext context,
  Notebook notebook,
  Future<String?> Function(AssetBundle bundle) open,
) async {
  if (!binderZipSupported) return;
  // Taken before the first await: the caller's widget may be gone after it.
  final messenger = ScaffoldMessenger.maybeOf(context);
  _answerOffer(messenger, notebook.settings);
  if (!_opening.add(notebook)) return;
  final bundle = DefaultAssetBundle.of(context);
  String? message;
  try {
    notebook.binderZipRefuseWhileHeld();
    message = await open(bundle);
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
  if (message != null && messenger != null && messenger.mounted) {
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

// The first "Getting started N", from 2, that no listed binder has as its title
// and nothing in [parent] has as its name.
Future<String> _freeTitle(Notebook notebook, String parent) async {
  final taken = {
    for (final b in notebook.binders) b.title.toLowerCase(),
    await for (final e in Directory(parent).list(followLinks: false))
      e.uri.pathSegments.lastWhere((s) => s.isNotEmpty).toLowerCase(),
  };
  var n = 2;
  while (taken.contains('$_folderName $n'.toLowerCase())) {
    n++;
  }
  return '$_folderName $n';
}

// The files of [asset] as a binder titled [title] with ids of its own: by their
// path in a `.zip`. Only the binder file and the pages are rewritten, and in
// them only the ids of binder, pages and boxes (and the title).
Map<String, Uint8List> _ownCopy(Uint8List asset, String title) {
  final zip = ZipReader(asset, ImportLimits.desktop);
  final prefix = newId().substring(0, _idPrefix.length);
  final boxPrefix = newId().substring(0, _boxPrefix.length);
  String own(String text) => text.replaceAll(_idPrefix, prefix).replaceAll(_boxPrefix, boxPrefix);
  return {
    for (final name in zip.names)
      '$title/${own(name.substring(name.indexOf('/') + 1))}': switch (name.split('/').last) {
        binderFileName => utf8.encode(Binder.parse(own(utf8.decode(zip.read(name)!))).withTitle(title).write()),
        final n when n.endsWith(PageStore.extension) => utf8.encode(own(utf8.decode(zip.read(name)!))),
        _ => zip.read(name)!,
      },
  };
}

// [files] as a `.zip`: stored, names in UTF-8.
Uint8List _zip(Map<String, Uint8List> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  Uint8List record(int length, int signature, void Function(ByteData) fill) {
    final d = ByteData(length)..setUint32(0, signature, Endian.little);
    fill(d);
    return d.buffer.asUint8List();
  }

  for (final MapEntry(key: path, value: bytes) in files.entries) {
    final name = utf8.encode(path);
    // What both records of an entry say: version 2.0, UTF-8, stored, 1 January
    // 1980, the CRC, both sizes and the name's length.
    void common(ByteData d, int at) => d
      ..setUint16(at, 20, Endian.little)
      ..setUint16(at + 2, 0x800, Endian.little)
      ..setUint16(at + 8, 0x21, Endian.little)
      ..setUint32(at + 10, zipCrc32(bytes), Endian.little)
      ..setUint32(at + 14, bytes.length, Endian.little)
      ..setUint32(at + 18, bytes.length, Endian.little)
      ..setUint16(at + 22, name.length, Endian.little);
    final offset = out.length;
    central
      ..add(record(46, 0x02014b50, (d) {
        d.setUint16(4, 20, Endian.little);
        common(d, 6);
        d.setUint32(42, offset, Endian.little);
      }))
      ..add(name);
    out
      ..add(record(30, 0x04034b50, (d) => common(d, 4)))
      ..add(name)
      ..add(bytes);
  }
  final start = out.length;
  final size = central.length;
  out
    ..add(central.takeBytes())
    ..add(record(22, 0x06054b50, (d) => d
      ..setUint16(8, files.length, Endian.little)
      ..setUint16(10, files.length, Endian.little)
      ..setUint32(12, size, Endian.little)
      ..setUint32(16, start, Endian.little)));
  return out.takeBytes();
}

Future<BinderZipOpened> _open(Notebook notebook, AssetBundle bundle, {bool again = false}) async {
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
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  final title = again ? await _inFolder(() => _freeTitle(notebook, parent)) : null;
  final temp = await gettingStartedTempRoot().createTemp('noted-sample-');
  final zip = '${temp.path}${Platform.pathSeparator}getting-started.zip';
  ContentIdentity? written;
  try {
    createNewFile(zip, title == null ? bytes : _zip(_ownCopy(bytes, title)), (id) => written = id);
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
