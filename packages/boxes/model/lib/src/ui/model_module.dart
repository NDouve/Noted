// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show base64Encode;
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show AttachmentRef, convertAttachment;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../model_model.dart';
import '../model/model_budget.dart';
import '../render/create_model_renderer.dart';
import 'model_box_view.dart';
import 'model_export.dart';
import 'model_import.dart';
import 'model_control.dart';
import 'model_tools.dart';
import 'model_viewport.dart';

/// The size of a new Model box, in page units.
const Size newModelBoxSize = Size(480, 360);

/// Asks the user for one model file; null when none is picked.
typedef PickModelFile = Future<OfferedFile?> Function();

/// Asks the user for one of [host]'s pages; null when none is picked.
typedef PickModelPage = Future<LinkablePage?> Function(BuildContext context, NotedLinkHost host);

/// Opens a link with the checks of a note's: the question before a program's
/// own, and the notices for a page that is gone or away.
typedef OpenModelLink = Future<void> Function(String url, {BuildContext? context});

/// The caps on files for [platform] (design section 4).
ModelLimits modelLimitsFor(TargetPlatform platform) => switch (platform) {
  TargetPlatform.android || TargetPlatform.iOS => ModelLimits.phone,
  _ => ModelLimits.desktop,
};

/// Whether the panel is open in Focus view, for the session.
final class ModelPanelState extends ChangeNotifier {
  bool isOpen = true;

  void toggle() {
    isOpen = !isOpen;
    notifyListeners();
  }
}

/// The box in Focus view, if one is. It tells of what that one tells, too.
final class ModelActive extends ChangeNotifier {
  ModelControl? _value;
  ModelControl? get value => _value;

  void enter(ModelControl control) {
    if (identical(_value, control)) return;
    _value?.removeListener(notifyListeners);
    _value = control..addListener(notifyListeners);
    notifyListeners();
  }

  void leave(ModelControl control) {
    if (!identical(_value, control)) return;
    control.removeListener(notifyListeners);
    _value = null;
    notifyListeners();
  }
}

/// The Model box module (`noted.model`): a viewer for STL and 3MF files.
final class ModelModule extends BoxModule<ModelData> {
  ModelModule({
    this.pickFile,
    this.pickPage,
    this.openLink,
    this.newUnits,
    ModelLimits? limits,
    this.renderer = createModelRenderer,
    @visibleForTesting this.isBrowser = kIsWeb,
  }) : limits = limits ?? modelLimitsFor(defaultTargetPlatform);

  /// Asks the user for a file. Without it none can be added.
  final PickModelFile? pickFile;

  /// Asks for a page to link. Without it only an address can be typed.
  final PickModelPage? pickPage;

  /// Opens the box's link. Without it none is opened.
  final OpenModelLink? openLink;

  /// The units a new box starts with.
  final ModelUnits Function()? newUnits;

  final ModelLimits limits;

  /// Makes the renderer of one model.
  final ModelRendererMaker renderer;

  final bool isBrowser;

  /// The memory of all loaded models.
  late final ModelBudget budget = ModelBudget(limits.allHeldBytes);

  @override
  final BoxCodec<ModelData> codec = const ModelCodec();

  /// The box that is in Focus view, for the toolbar.
  final ModelActive active = ModelActive();

  final ModelPanelState panel = ModelPanelState();

  /// New boxes that ask for their file when they are first shown.
  final Set<String> wantsFile = {};

  // Where the user left each file in Focus view, by box id and content hash. For
  // this session only.
  final Map<(String, String), ModelPlace> _places = {};

  ModelPlace? placeOf(String boxId, String? fileHash) => _places[(boxId, fileHash)];

  void keepPlace(String boxId, String? fileHash, ModelPlace? place) {
    if (fileHash == null) return;
    if (place == null) {
      _places.remove((boxId, fileHash));
    } else {
      _places[(boxId, fileHash)] = place;
    }
  }

  /// The boxes on a screen now.
  final Set<ModelControl> live = Set.identity();

  final _Told _liveChanges = _Told();

  /// Tells when one of [live] goes, or gets another file.
  Listenable get liveChanges => _liveChanges;

  void addLive(ModelControl control) => live.add(control);

  void removeLive(ModelControl control) {
    live.remove(control);
    fileChanged();
  }

  // Not while the tree is built or taken down.
  void fileChanged() => scheduleMicrotask(_liveChanges.tell);

  final ModelExportSettings exports = ModelExportSettings();

  @override
  List<ExportFormat> exportFormats(ModelData data) => modelExportFormats(data);

  @override
  Future<ExportedFile?> export(ModelData data, ExportFormat format, ExportContext context) =>
      exportModel(this, data, format, context);

  @override
  List<Command> commands(CommandHost host) => modelCommands(this, host);

  @override
  FocusLayout get focusLayout => FocusLayout.fill;

  @override
  Widget buildEditor(BuildContext context, BoxContext<ModelData> box) => _view(context, box);

  @override
  Widget buildFocusEditor(BuildContext context, BoxContext<ModelData> box) => _view(context, box, editing: true);

  @override
  Widget buildView(BuildContext context, BoxContext<ModelData> box) => _view(context, box);

  // A canvas wraps a box it can edit differently from one it can't, and shows
  // one in Focus view differently. With a key the model, and what waits, come
  // through that.
  final Expando<Map<String, GlobalKey>> _viewKeys = Expando();

  Widget _view(BuildContext context, BoxContext<ModelData> box, {bool editing = false}) {
    final canvas = context.findAncestorStateOfType<PageCanvasState>();
    final key = canvas == null || box.offscreen
        ? null
        : (_viewKeys[canvas] ??= {})[box.boxId] ??= GlobalKey(debugLabel: 'Model box');
    return ListenableBuilder(
      key: key,
      listenable: panel,
      builder: (context, _) => ModelBoxView(module: this, box: box, editing: editing),
    );
  }

  // What an import read of a file, by the object it hands the page.
  final Expando<ModelImport> _imports = Expando();

  /// Why a file isn't to be read as a model here; null to try. With its first
  /// 84 bytes as [head], what an STL's header tells is looked at too.
  String? importRefusal(String name, int length, [Uint8List? head]) => modelImportRefusal(this, name, length, head);

  /// Reads a file for [createFromFile], which takes only what this gives: the
  /// page isn't changed until both have. [unit] is the user's answer for an
  /// STL. When [left] completes, the reading is given up at once. Throws a
  /// [ModelImportRefused].
  Future<IncomingFile> prepareImport(String name, Uint8List bytes, ModelFileUnit? unit, {Future<void>? left}) async {
    final read = await readModelImport(this, name, bytes, unit, left: left);
    final file = IncomingFile(name, bytes);
    _imports[file] = read;
    return file;
  }

  @override
  Future<(ModelData, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async {
    final read = _imports[file];
    if (read == null) return null;
    final data = await keepModelImport(this, read, file, store);
    return data == null ? null : (data, newModelBoxSize);
  }

  /// A file over the limit for a page stays in the folder.
  @override
  Future<ModelData?> convertAttachments(
    ModelData data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async {
    // What can't be saved can't be written another way.
    final ref = data.isWritable ? AttachmentRef.fromJson(data.file) : null;
    if (ref == null) return null;
    final other = await convertAttachment(ref, to, store, overLimit);
    if (other == null) return null;
    final bytes = other.bytes;
    final outcome = ModelCommands(data)
        .storeFiles({ref.hash: (file: other.file, data: bytes == null ? null : base64Encode(bytes))});
    return outcome is ModelChanged ? outcome.data : null;
  }

  static const Size minTemplateSize = Size(240, 180);
  static const Size maxTemplateSize = Size(960, 720);

  /// The size the user gave it, within limits: the picture has its proportions.
  @override
  Size? templateSize(ModelData data, Size current) {
    if (data.picture == null || current.isEmpty) return null;
    final share = math.min(
      1.0,
      math.min(maxTemplateSize.width / current.width, maxTemplateSize.height / current.height),
    );
    final size = current * share;
    return Size(math.max(size.width, minTemplateSize.width), math.max(size.height, minTemplateSize.height));
  }
}

final class _Told extends ChangeNotifier {
  void tell() => notifyListeners();
}
