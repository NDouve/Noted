// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io' show FileSystemException, Platform;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show imageExtensions, imageSize, unreadablePictureNotice;
import 'package:noted_box_model/model_model.dart' show ModelFileUnit;
import 'package:noted_box_model/noted_box_model.dart' show ModelImportRefused, ModelModule;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart'
    show AttachmentStorage, FlowFileRefused, decodeFlowFile, embedLimitBytes, normalizedExtension;

import '../device_storage.dart' show isMobilePlatform;
import 'collection_import.dart';
import 'convert.dart';
import 'csv_delimiter.dart';
import 'csv_to_flow.dart';
import 'folder_store.dart';
import 'import_dialog.dart';
import 'import_format.dart';
import 'import_images.dart';
import 'import_limits.dart';
import 'import_source.dart';
import 'sheet_box_import.dart';
import 'sheet_report_dialog.dart';

export 'import_source.dart';

/// What this device can render as images: PDF pages where a platform
/// renderer exists (Windows, macOS, iOS, Android; not Linux), a sheet as an
/// image everywhere. Tests change it.
ImportCapabilities importCapabilities = ImportCapabilities(
  pdfPages: !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isIOS || Platform.isAndroid),
  sheetImages: true,
);

/// The limits of this device; tests change it.
@visibleForTesting
ImportLimits Function() importLimits = () => isMobilePlatform ? ImportLimits.mobile : ImportLimits.desktop;

/// How many imports are running now.
@visibleForTesting
final ValueNotifier<int> importsRunning = ValueNotifier<int>(0);

/// Where conversions run; tests change it.
@visibleForTesting
ImportRunner importRunner = runInIsolate;

/// Asks the user for files to import (the Import command); tests change it.
@visibleForTesting
Future<List<ImportSource>> Function() importPicker = pickImportSources;

/// The open dialog, with the formats an import takes.
Future<List<ImportSource>> pickImportSources() async {
  final files = await openFiles(
    acceptedTypeGroups: [
      XTypeGroup(
        label: 'Documents and images',
        extensions: importPickerExtensions,
        uniformTypeIdentifiers: const [
          'public.plain-text',
          'net.daringfireball.markdown',
          'public.comma-separated-values-text',
          'public.tab-separated-values-text',
          'public.json',
          'com.adobe.pdf',
          'org.openxmlformats.wordprocessingml.document',
          'org.openxmlformats.spreadsheetml.sheet',
          'org.openxmlformats.presentationml.presentation',
          'public.image',
          // STL and 3MF, both declared in the iOS Info.plist.
          'public.standard-tesselated-geometry-format',
          'io.github.ndouve.noted.3mf',
        ],
      ),
    ],
  );
  return [for (final f in files) ImportSource.fromFile(f)];
}

/// Imports [sources] into the page [target] was captured for: asks how for
/// each file that has a choice, converts, and adds the boxes through [canvas].
/// The target is checked after each dialog, after each conversion and before
/// each file and box; if it no longer holds, nothing more is stored or added
/// and the user is told once. What a sheet box or a collection doesn't have
/// of its file is listed in a dialog once every file is done.
Future<void> runImport(
  BuildContext context,
  PageCanvasState canvas,
  ImportTarget target,
  List<ImportSource> sources,
) async {
  final reports = <SheetImportReport>[];
  importsRunning.value++;
  try {
    await _runImport(context, canvas, target, sources, reports);
  } finally {
    importsRunning.value--;
  }
  // A later file may have stopped the import; the boxes made have their report.
  if (reports.isNotEmpty && context.mounted) await showSheetReportDialog(context, reports);
}

Future<void> _runImport(
  BuildContext context,
  PageCanvasState canvas,
  ImportTarget target,
  List<ImportSource> sources,
  List<SheetImportReport> reports,
) async {
  if (sources.isEmpty) return;
  final store = target.store;
  final caps = importCapabilities;
  final limits = importLimits();
  final off = target.disallowed;
  final switchedOff = {
    for (final t in [
      ImportChoice.asImage.typeId,
      ImportChoice.asFile.typeId,
      ImportChoice.asText.typeId,
      ImportChoice.asFlow.typeId,
      ImportChoice.asSheet.typeId,
      ImportChoice.asCollection.typeId,
      ImportChoice.asModel.typeId,
    ])
      if (canvas.controller.modules.moduleFor(t) == null) t,
  };

  // The choice for each file that asks; the others take the usual path. A
  // CSV is read first: "As a flow" is offered only when its header fits, and
  // "As a sheet" and "As a collection" ask for the delimiter when more than one
  // fits.
  final formats = [for (final s in sources) ImportFormat.of(s.name)];
  final early = <int, Uint8List>{};
  final fits = <int, bool>{};
  final delimiters = <int, List<CsvDelimiter>>{};
  for (var i = 0; i < sources.length; i++) {
    if (formats[i] != ImportFormat.csv) continue;
    final bytes = await _readWithin(sources[i], limits);
    if (bytes == null) continue;
    early[i] = bytes;
    fits[i] = csvFitsFlow(sources[i].name, bytes, limits);
    delimiters[i] = csvDelimiters(sources[i].name, bytes);
  }
  final models = canvas.controller.modules.moduleFor(ImportChoice.asModel.typeId);
  final choice = <int, ImportChoice>{};
  final delimiter = <int, CsvDelimiter>{};
  final sticky = <ImportFormat, ImportChoice>{};
  final unit = <int, ModelFileUnit>{};
  ModelFileUnit? stickyUnit;
  for (var i = 0; i < sources.length; i++) {
    final f = formats[i];
    final flowHeader = fits[i] ?? false;
    if (f == null || !importAsks(f, caps, off, switchedOff, flowHeader, true, true)) continue;
    // A model file's length, and an STL's header, are looked at before the
    // dialog; the rest isn't read until the user has chosen.
    String? modelProblem;
    final isStl = f == ImportFormat.model && sources[i].name.toLowerCase().endsWith('.stl');
    if (f == ImportFormat.model && models is ModelModule) {
      try {
        final length = await sources[i].length();
        final head = isStl ? await sources[i].start?.call(84) : null;
        modelProblem = models.importRefusal(sources[i].name, length, head);
      } on FileSystemException catch (e) {
        debugPrint('Reading ${sources[i].name} failed: $e');
        modelProblem = 'The file can’t be read.';
      }
    }
    final fitting = delimiters[i] ?? const <CsvDelimiter>[];
    final decided = sticky[f];
    // A sticky "As a flow" meeting a CSV without the columns asks again, and so
    // do "As a sheet" and "As a collection" when more than one delimiter fits.
    final asksAgain = (f == ImportFormat.csv &&
            ((decided == ImportChoice.asFlow && !flowHeader) ||
                ((decided == ImportChoice.asSheet || decided == ImportChoice.asCollection) && fitting.length > 1))) ||
        (decided == ImportChoice.asModel && (modelProblem != null || (isStl && stickyUnit == null)));
    if (decided != null && !asksAgain) {
      choice[i] = decided;
      if (decided == ImportChoice.asModel && isStl) unit[i] = stickyUnit!;
      continue;
    }
    if (!context.mounted) return;
    final more = [for (var j = i + 1; j < sources.length; j++) if (formats[j] == f) j].length;
    final d = await showImportDialog(
      context,
      fileName: sources[i].name,
      options: importOptions(
        f,
        caps,
        disallowed: off,
        switchedOff: switchedOff,
        flowHeader: flowHeader,
        sheetBox: true,
        collectionBox: true,
        modelProblem: modelProblem,
      ),
      more: more,
      delimiters: fitting,
      asksUnit: isStl && modelProblem == null,
      // One answer for all the models, unless the user wants each asked.
      allByDefault: f == ImportFormat.model && modelProblem == null,
    );
    if (d == null) return;
    if (!target.holds) {
      store.notify(importStoppedNotice);
      return;
    }
    choice[i] = d.choice;
    if (d.delimiter case final chosen?) delimiter[i] = chosen;
    if (d.unit case final chosen?) unit[i] = chosen;
    if (d.useForAll) {
      sticky[f] = d.choice;
      stickyUnit = d.unit ?? stickyUnit;
    }
  }

  final notices = <String>[];
  String stopText() => [...notices, importStoppedNotice].join(' ');
  for (var i = 0; i < sources.length; i++) {
    if (!target.holds) {
      store.notify(stopText());
      return;
    }
    if (!context.mounted) return;
    final s = sources[i];
    final bool stopped;
    switch (choice[i]) {
      case null:
        stopped = await _importFile(canvas, target, s, null, notices, stopText);
      case ImportChoice.asFile:
        stopped = await _importFile(canvas, target, s, ImportChoice.asFile.typeId, notices, stopText);
      case ImportChoice.asText || ImportChoice.asTable:
        stopped = await _importNotes(canvas, target, s, formats[i]!, limits, notices, stopText);
      case ImportChoice.pagesAsImages:
        stopped = await _importImages(context, canvas, target, s, formats[i]!, choice[i]!, limits, notices, stopText);
      case ImportChoice.asImage when formats[i] == ImportFormat.sheet || formats[i] == ImportFormat.csv:
        stopped = await _importImages(context, canvas, target, s, formats[i]!, choice[i]!, limits, notices, stopText);
      case ImportChoice.asFlow when formats[i] == ImportFormat.flow:
        stopped = await _importFlowFile(canvas, target, s, limits, notices, stopText);
      case ImportChoice.asFlow:
        stopped = await _importCsvFlow(canvas, target, s, early[i], limits, notices, stopText);
      case ImportChoice.asModel:
        stopped = await _importModel(context, canvas, target, s, models! as ModelModule, unit[i], notices, stopText);
      case ImportChoice.asSheet || ImportChoice.asCollection:
        stopped = await _importTable(
          canvas, target, s, formats[i]!, choice[i]!, early[i], delimiter[i], limits, notices, reports, stopText, //
        );
      case ImportChoice.asImage || ImportChoice.slidesAsImages:
        // Word pages and slides as images stay off: no layout engine (design §4).
        throw StateError('${choice[i]} is not available for ${formats[i]}');
    }
    if (stopped) return;
  }
  // Also when the page changed after the last file: nothing was stopped then.
  if (notices.isNotEmpty) store.notify(notices.join(' '));
}

/// The Import command: the target is taken first, then the open dialog.
Future<void> runImportCommand(BuildContext context, PageCanvasState canvas) async {
  if (!canvas.mounted) return;
  final target = canvas.captureImportTarget(null);
  if (target == null) return;
  final sources = await importPicker();
  if (sources.isEmpty || !context.mounted) return;
  if (!target.holds) {
    target.store.notify(importStoppedNotice);
    return;
  }
  await offerAndImport(context, canvas, target, sources);
}

/// Offers [sources] to the file taker of the box [target] is for, if it has
/// one, and imports the files it leaves. Without a taker it is [runImport].
Future<void> offerAndImport(
  BuildContext context,
  PageCanvasState canvas,
  ImportTarget target,
  List<ImportSource> sources,
) async {
  if (target.hasTaker) {
    // A box that reads the files itself runs its own import, in its own dialog.
    final counted = target.takerReadsFiles ? 0 : 1;
    importsRunning.value += counted;
    try {
      sources = await canvas.offerFiles(target, sources);
    } finally {
      importsRunning.value -= counted;
    }
    if (sources.isEmpty || !context.mounted) return;
  }
  await runImport(context, canvas, target, sources);
}

const Duration _readingTick = Duration(milliseconds: 100);
// The first after half a second, then before the last is gone.
const int _ticksBeforeNotice = 5;
const int _ticksPerNotice = 35;

/// Reads one model and adds its box. One that can't be read as a model is
/// offered as a file, with the reason. True if the import stopped.
Future<bool> _importModel(
  BuildContext context,
  PageCanvasState canvas,
  ImportTarget target,
  ImportSource s,
  ModelModule models,
  ModelFileUnit? unit,
  List<String> notices,
  String Function() stopText,
) async {
  bool stop() {
    target.store.notify(stopText());
    return true;
  }

  final IncomingFile file;
  // Reading a model can take long: the notice bar says so after a moment, and a
  // page that is left ends it at once.
  final left = Completer<void>();
  var ticks = 0;
  final watch = Timer.periodic(_readingTick, (_) {
    if (!target.holds) {
      if (!left.isCompleted) left.complete();
    } else if (++ticks % _ticksPerNotice == _ticksBeforeNotice) {
      target.store.notify('Reading "${s.name}"…');
    }
  });
  try {
    // The length again, before any byte.
    final refusal = models.importRefusal(s.name, await s.length());
    if (refusal != null) throw ModelImportRefused(refusal);
    final bytes = await s.read();
    if (!target.holds) return stop();
    file = await models.prepareImport(s.name, bytes, unit, left: left.future);
  } on FileSystemException catch (e) {
    debugPrint('Reading ${s.name} failed: $e');
    notices.add('"${s.name}" could not be read.');
    return false;
  } on ModelImportRefused catch (e) {
    if (!context.mounted || !target.holds) return stop();
    watch.cancel();
    final instead = await showImportDialog(
      context,
      fileName: s.name,
      options: importOptions(
        ImportFormat.model,
        importCapabilities,
        disallowed: target.disallowed,
        switchedOff: {
          if (canvas.controller.modules.moduleFor(ImportChoice.asFile.typeId) == null) ImportChoice.asFile.typeId,
        },
        modelProblem: e.message,
      ),
    );
    if (instead == null) return false;
    if (!target.holds) return stop();
    return _importFile(canvas, target, s, ImportChoice.asFile.typeId, notices, stopText);
  } finally {
    watch.cancel();
  }
  if (!target.holds) return stop();
  final r = await canvas.insertImportInto(target, [file], module: ImportChoice.asModel.typeId, stopNotice: stopText());
  if (r.stopped) return true;
  _noteFailures(r, s.name, notices);
  return false;
}

/// Adds one file as it is, with the module chosen by file (or [module]).
/// True if the import stopped.
Future<bool> _importFile(
  PageCanvasState canvas,
  ImportTarget target,
  ImportSource s,
  String? module,
  List<String> notices,
  String Function() stopText,
) async {
  final Uint8List bytes;
  try {
    bytes = await s.read();
  } on FileSystemException catch (e) {
    debugPrint('Reading ${s.name} failed: $e');
    notices.add('"${s.name}" could not be read.');
    return false;
  }
  final r = await canvas.insertImportInto(target, [IncomingFile(s.name, bytes)], module: module, stopNotice: stopText());
  if (r.stopped) return true;
  // The box's own notice of a picture is replaced by the ones of the import.
  final picture = imageExtensions.contains(normalizedExtension(s.name)) && module == null;
  if (r.failed.isNotEmpty && picture && await imageSize(bytes) == null) {
    notices.add(unreadablePictureNotice(s.name, bytes));
    return false;
  }
  _noteFailures(r, s.name, notices);
  return false;
}

void _noteFailures(ImportInsert r, String name, List<String> notices) {
  if (r.refused) notices.add('"$name" can’t be added: not allowed on this page.');
  for (final n in r.unwritable) {
    notices.add('"$n" could not be added: the page\'s folder could not be written.');
  }
  if (r.failed.isNotEmpty) notices.add('"$name" could not be added.');
}

/// Renders a PDF's pages or draws a sheet as images, all of them first, then
/// adds one image box each, stacked down from the point. If together they are
/// over the embed limit and the page embeds, they go to the folder (0098's
/// notice). True if the import stopped.
Future<bool> _importImages(
  BuildContext context,
  PageCanvasState canvas,
  ImportTarget target,
  ImportSource s,
  ImportFormat format,
  ImportChoice choice,
  ImportLimits limits,
  List<String> notices,
  String Function() stopText,
) async {
  final rendered = choice == ImportChoice.pagesAsImages
      ? await renderPdfPages(context, target, s, limits, notices, stopText)
      : await renderSheetImages(target, s, format, limits, notices, stopText, run: importRunner);
  if (rendered.stopped) return true;
  if (rendered.files.isEmpty) return false;
  final total = rendered.files.fold<int>(0, (n, f) => n + f.bytes.length);
  final store = target.store;
  final forced = store.storage == AttachmentStorage.embedded && total > embedLimitBytes;
  final r = await canvas.insertImportInto(
    target,
    rendered.files,
    module: ImportChoice.asImage.typeId,
    stopNotice: stopText(),
    storeVia: forced ? forceFolderStorage(store) : null,
  );
  if (r.stopped) return true;
  _noteFailures(r, s.name, notices);
  return false;
}

/// Converts one file to note boxes and adds them. True if the import stopped.
Future<bool> _importNotes(
  PageCanvasState canvas,
  ImportTarget target,
  ImportSource s,
  ImportFormat format,
  ImportLimits limits,
  List<String> notices,
  String Function() stopText,
) async {
  final Uint8List bytes;
  try {
    // The size is checked before the file is read.
    if (await s.length() > limits.sourceBytes) {
      notices.add('"${s.name}" is too large to import.');
      return false;
    }
    bytes = await s.read();
  } on FileSystemException catch (e) {
    debugPrint('Reading ${s.name} failed: $e');
    notices.add('"${s.name}" could not be read.');
    return false;
  }
  if (!target.holds) {
    target.store.notify(stopText());
    return true;
  }
  final converted = await convertToNotes(format, s.name, bytes, limits, run: importRunner);
  if (!target.holds) {
    target.store.notify(stopText());
    return true;
  }
  if (converted.error != null) {
    notices.add('"${s.name}" ${converted.error}.');
    return false;
  }
  notices.addAll(converted.notices);
  final files = [
    for (var i = 0; i < converted.boxes.length; i++) noteImportFile(s.name, converted.boxes[i], i, converted.boxes.length),
  ];
  final r = await canvas.insertImportInto(target, files, module: ImportChoice.asText.typeId, stopNotice: stopText());
  if (r.stopped) return true;
  if (r.failed.isNotEmpty || r.unwritable.isNotEmpty) {
    notices.add('"${s.name}" could not be imported.');
  }
  return false;
}

/// The bytes of [s], or null when it is over the source limit or can't be
/// read (the import then goes on without them).
Future<Uint8List?> _readWithin(ImportSource s, ImportLimits limits) async {
  try {
    if (await s.length() > limits.sourceBytes) return null;
    return await s.read();
  } on FileSystemException catch (e) {
    debugPrint('Reading ${s.name} failed: $e');
    return null;
  }
}

/// Adds a flow box from a `.noted-flow.json` file. A newer `v`, invalid data
/// or a file over a limit is refused with a notice. True if the import
/// stopped.
Future<bool> _importFlowFile(
  PageCanvasState canvas,
  ImportTarget target,
  ImportSource s,
  ImportLimits limits,
  List<String> notices,
  String Function() stopText,
) async {
  final bytes = await _readWithin(s, limits);
  if (bytes == null) {
    notices.add('"${s.name}" could not be read.');
    return false;
  }
  if (decodeFlowFile(bytes) case FlowFileRefused(:final reason)) {
    notices.add('"${s.name}" $reason.');
    return false;
  }
  return _insertFlow(canvas, target, IncomingFile(s.name, bytes), s.name, notices, stopText);
}

/// Maps a CSV to a flow and adds its box. [early] holds the bytes read for
/// the header, if any. True if the import stopped.
Future<bool> _importCsvFlow(
  PageCanvasState canvas,
  ImportTarget target,
  ImportSource s,
  Uint8List? early,
  ImportLimits limits,
  List<String> notices,
  String Function() stopText,
) async {
  final bytes = early ?? await _readWithin(s, limits);
  if (bytes == null) {
    notices.add('"${s.name}" is too large to import or could not be read.');
    return false;
  }
  if (!target.holds) {
    target.store.notify(stopText());
    return true;
  }
  final name = s.name;
  final made = await importRunner(() => csvToFlowFile(name, bytes, limits));
  if (!target.holds) {
    target.store.notify(stopText());
    return true;
  }
  final file = made.file;
  if (file == null) {
    notices.add('"$name" ${made.error}.');
    return false;
  }
  if (made.notice != null) notices.add(made.notice!);
  return _insertFlow(canvas, target, file, name, notices, stopText);
}

/// Converts a CSV or an `.xlsx` to a sheet box, or a CSV to a collection, as
/// [choice] says, and adds it; what the box doesn't have goes in [reports]. [early] holds the bytes read before the dialog, if
/// any. True if the import stopped.
Future<bool> _importTable(
  PageCanvasState canvas,
  ImportTarget target,
  ImportSource s,
  ImportFormat format,
  ImportChoice choice,
  Uint8List? early,
  CsvDelimiter? delimiter,
  ImportLimits limits,
  List<String> notices,
  List<SheetImportReport> reports,
  String Function() stopText,
) async {
  final name = s.name;
  final bytes = early ?? await _readWithin(s, limits);
  if (bytes == null) {
    notices.add('"$name" is too large to import or could not be read.');
    return false;
  }
  if (!target.holds) {
    target.store.notify(stopText());
    return true;
  }
  final made = choice == ImportChoice.asCollection
      ? await convertToCollection(name, bytes, delimiter: delimiter, run: importRunner)
      : await convertToSheetBox(format, name, bytes, limits, delimiter: delimiter, run: importRunner);
  if (!target.holds) {
    target.store.notify(stopText());
    return true;
  }
  final file = made.file;
  if (file == null) {
    notices.add('"$name" ${made.error}.');
    return false;
  }
  final r = await canvas.insertImportInto(target, [file], module: choice.typeId, stopNotice: stopText());
  if (r.added > 0 && made.report.isNotEmpty) reports.add((fileName: name, lines: made.report));
  // Not asked which delimiter it is.
  if (r.added > 0 && format == ImportFormat.csv && delimiter == null) {
    if (delimiterNotice(name, bytes) case final split?) notices.add(split);
  }
  if (r.added > 0 && made.notice != null) notices.add(made.notice!);
  if (r.stopped) return true;
  _noteFailures(r, name, notices);
  return false;
}

Future<bool> _insertFlow(
  PageCanvasState canvas,
  ImportTarget target,
  IncomingFile file,
  String name,
  List<String> notices,
  String Function() stopText,
) async {
  final r = await canvas.insertImportInto(target, [file], module: ImportChoice.asFlow.typeId, stopNotice: stopText());
  if (r.stopped) return true;
  _noteFailures(r, name, notices);
  return false;
}
