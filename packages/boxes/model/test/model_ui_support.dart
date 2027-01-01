// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the tests of the box's widgets share: a page with one Model box, a
// folder in memory and a renderer that does as it is told.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/render/model_work.dart';
import 'package:noted_box_model/src/render/inline_model_worker.dart';
import 'package:noted_box_model/src/render/model_queue.dart';
import 'package:noted_box_model/src/render/model_renderer.dart';
import 'package:noted_box_model/src/ui/model_box_view.dart';
import 'package:noted_box_model/src/ui/model_control.dart';
import 'package:noted_box_model/src/ui/model_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_files.dart';

export 'package:noted_box_model/src/render/model_renderer.dart';
export 'package:noted_box_model/src/ui/model_box_view.dart';
export 'package:noted_box_model/src/ui/model_drawing.dart';
export 'package:noted_box_model/src/ui/model_panel.dart';

export 'model_files.dart';

/// A page's folder in memory that tells lengths.
class ModelFolder extends ChangeNotifier implements SizedAttachmentStore {
  ModelFolder({this.storage = AttachmentStorage.folder});

  @override
  AttachmentStorage storage;

  final Map<String, Uint8List> files = {};
  final List<String> notices = [];
  final List<String> asked = [];

  @override
  Listenable get changes => this;

  @override
  Future<int?> length(String fileName) async {
    asked.add('length $fileName');
    return files[fileName]?.length;
  }

  @override
  Future<Uint8List?> read(String fileName) async {
    asked.add('read $fileName');
    return files[fileName];
  }

  /// Puts [bytes] in the folder unless [isThere] is false, and gives the
  /// reference to them.
  Map<String, Object?> add(String name, Uint8List bytes, {bool isThere = true}) {
    final hash = contentHash(bytes), file = '$hash.${name.split('.').last}';
    if (isThere) files[file] = bytes;
    return {'name': name, 'size': bytes.length, 'hash': hash, 'file': file};
  }

  void arrive(String file, Uint8List bytes) {
    files[file] = bytes;
    notifyListeners();
  }

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    final hash = contentHash(bytes), name = attachmentFileName(hash, extension);
    files[name] = bytes;
    return StoredAttachment(hash: hash, fileName: name);
  }

  @override
  bool exists(String fileName) => files.containsKey(fileName);

  @override
  void notify(String message) => notices.add(message);

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => const [];

  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}

  @override
  Directory get cacheDirectory => throw UnimplementedError();
}

/// The rack of the tests, in binary STL: 450 x 600 x 180.
Uint8List rackStl() => binaryStl([for (final (_, solid) in rack) ...solid]);

/// The same as two parts, in text.
Uint8List partsStl() => bytesOf(textStl([('Base', box(40, 30, 10)), ('Lid', box(20, 30, 5, 10, 0, 10))]));

/// A picture that can be told from any other.
Uint8List testPng([int shade = 40]) => encodeShades(Uint8List(48 * 36)..fillRange(0, 48 * 36, shade), 48, 36);

ModelPicture testPicture([int shade = 40]) => ModelPicture.tryOf(testPng(shade))!;

/// The data of a box with [bytes] as its file in [folder].
ModelData modelData(
  ModelFolder folder,
  Uint8List bytes, {
  String name = 'rack.stl',
  bool isThere = true,
  Map<String, Object?> more = const {},
}) {
  ModelSummary summary;
  try {
    summary = ModelSummary.of(
      readModel(bytes, name.endsWith('3mf') ? ModelFormat.threeMf : ModelFormat.stl, ModelLimits.desktop),
    );
  } on Object {
    summary = ModelSummary();
  }
  return ModelData.read({
    'units': 'mm',
    'file': folder.add(name, bytes, isThere: isThere),
    'format': name.endsWith('3mf') ? '3mf' : 'stl',
    'fileUnit': 'mm',
    'summary': summary.toJson(),
    'picture': testPicture().toJson(),
    ...more,
  });
}

/// A worker whose jobs the test can hold back, and that counts them.
class FakeWorker implements ModelWorker {
  FakeWorker(this.all);

  final FakeRenderers all;
  final List<ModelDrawRequest> drawn = [];
  final List<ModelPictureRequest> pictured = [];
  final List<ModelPickRequest> picked = [];
  final List<ModelDrawRequest> imaged = [];

  /// Images that wait.
  final List<Completer<ModelFrame?>> images = [];
  bool isStopped = false;
  Uint8List? bytes;

  /// Draws that wait, oldest first.
  final List<Completer<ModelFrame?>> held = [];
  final List<Completer<ModelPicture>> pictures = [];
  Completer<ModelDescription>? reading;

  static const ModelBounds bounds = ModelBounds((x: 0, y: 0, z: 0), (x: 40, y: 30, z: 15));

  ModelDescription get description => ModelDescription(
    format: ModelFormat.stl,
    fileUnit: null,
    bounds: bounds,
    parts: const [
      ModelPartDescription(
        key: '0',
        name: 'Base',
        triangles: 12,
        bounds: ModelBounds((x: 0, y: 0, z: 0), (x: 40, y: 30, z: 10)),
      ),
      ModelPartDescription(
        key: '1',
        name: 'Lid',
        triangles: 12,
        bounds: ModelBounds((x: 10, y: 0, z: 10), (x: 30, y: 30, z: 15)),
      ),
    ],
    triangles: 24,
    skipped: all.skipped,
    notes: all.notes,
    heldBytes: all.heldBytes,
  );

  @override
  Future<ModelDescription> read(Uint8List bytes, ModelFormat format, ModelLimits limits) {
    this.bytes = bytes;
    if (all.refusal case final refusal?) return Future.error(refusal);
    if (all.holdsReading) return (reading = Completer()).future;
    return Future.value(description);
  }

  ModelFrame frameFor(ModelDrawRequest request) => ModelFrame(
    width: 2,
    height: 2,
    rgba: Uint8List.fromList([
      for (var i = 0; i < 4; i++) ...[120, 120, 120, 255],
    ]),
    camera: request.camera,
    moving: request.moving,
    isComplete: all.isComplete,
  );

  @override
  Future<ModelFrame?> draw(ModelDrawRequest request) {
    drawn.add(request);
    if (all.failsDrawing) return Future.error(const ModelStopped(hasFailed: true));
    if (!all.holdsDrawing) return Future.value(frameFor(request));
    final frame = Completer<ModelFrame?>();
    held.add(frame);
    return frame.future;
  }

  ModelFrame imageFor(ModelDrawRequest request) {
    final camera = request.camera;
    final (width, height) = framePixels(camera, request.pixelRatio, moving: false, isFullSize: true);
    return ModelFrame(
      width: width,
      height: height,
      rgba: Uint8List(4 * width * height),
      camera: camera,
      moving: false,
      isComplete: all.isComplete,
    );
  }

  @override
  Future<ModelFrame?> image(ModelDrawRequest request) {
    imaged.add(request);
    if (!all.holdsImages) return Future.value(imageFor(request));
    final image = Completer<ModelFrame?>();
    images.add(image);
    return image.future;
  }

  @override
  void dropView() {
    if (drawn.last.moving) return;
    for (final frame in held) {
      if (!frame.isCompleted) frame.complete();
    }
  }

  @override
  Future<ModelHit?> pick(ModelPickRequest request) {
    picked.add(request);
    if (!all.holdsPicking) return Future.value(all.hit);
    final pick = Completer<ModelHit?>();
    all.picks.add(pick);
    return pick.future;
  }

  @override
  Future<ModelPicture?> picture(ModelPictureRequest request) {
    pictured.add(request);
    if (all.isTooDense) return Future.value();
    if (all.failsPicture) return Future.error(UnsupportedError('no picture'));
    if (!all.holdsPictures) return Future.value(testPicture(100 + pictured.length));
    final picture = Completer<ModelPicture>();
    pictures.add(picture);
    return picture.future;
  }

  @override
  Future<void> stop() {
    isStopped = true;
    return Future.value();
  }
}

/// Makes the fake renderers, and says what they do.
class FakeRenderers {
  final List<FakeWorker> made = [];
  bool holdsReading = false;
  bool holdsPicking = false;
  final List<Completer<ModelHit?>> picks = [];
  bool holdsDrawing = false;
  bool holdsPictures = false;
  bool holdsImages = false;
  bool failsDrawing = false;
  bool failsPicture = false;
  bool isTooDense = false;
  bool isComplete = true;
  int heldBytes = 1000;
  int skipped = 0;
  List<String> notes = const [];
  Exception? refusal;
  ModelHit? hit;

  ModelRenderer call() {
    final worker = FakeWorker(this);
    made.add(worker);
    return QueuedModelRenderer(worker);
  }

  FakeWorker get last => made.last;
  int get draws => made.fold(0, (sum, worker) => sum + worker.drawn.length);
  int get live => made.where((worker) => !worker.isStopped).length;

  /// Answers the picture asked for last that waits.
  void finishPicture([int shade = 90]) => made
      .expand((worker) => worker.pictures)
      .lastWhere((picture) => !picture.isCompleted)
      .complete(testPicture(shade));
}

/// The real renderer on this thread.
ModelRenderer inlineRenderer() => QueuedModelRenderer(InlineModelWorker());

/// A page with a Model box.
class ModelWorld {
  ModelWorld(
    this.t, {
    ModelData? data,
    ModelFolder? folder,
    FakeRenderers? fake,
    bool isReal = false,
    ModelLimits? limits,
    this.pick,
    PickModelPage? pickPage,
    OpenModelLink? openLink,
    this.isBrowser = false,
    this.toolbar = ToolbarStyle.tabs,
    Size size = const Size(480, 360),
    this.store,
    String pageId = 'p',
    int boxes = 1,
    String? deviceName,
  }) : folder = folder ?? ModelFolder(),
       fake = fake ?? FakeRenderers() {
    module = ModelModule(
      renderer: isReal ? inlineRenderer : this.fake.call,
      limits: limits ?? ModelLimits.desktop,
      pickFile: pick,
      pickPage: pickPage,
      openLink: openLink,
      isBrowser: isBrowser,
    );
    var page = NotedPage.create(PageMeta.create(id: pageId, title: '', order: 0));
    for (var i = 0; i < boxes; i++) {
      final box = commitBox(
        createBox(module.codec, Bounds(40 + i * (size.width + 20), 40, size.width, size.height)),
        module.codec,
        data ?? ModelData.empty(),
      );
      ids.add(box.id);
      page = page.insertNode(box);
    }
    c = CanvasController(page, ModuleRegistry()..register(module, isDefault: true), deviceName: deviceName);
    addTearDown(c.dispose);
  }

  final WidgetTester t;
  final ModelFolder folder;
  final FakeRenderers fake;
  final PickModelFile? pick;
  final bool isBrowser;
  final ToolbarStyle toolbar;
  final AttachmentStore? store;
  late final ModelModule module;
  late final CanvasController c;
  final List<String> ids = [];
  String get id => ids.first;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();
  final ValueNotifier<bool> frozen = ValueNotifier(false);

  Future<void> pump({
    Size window = const Size(1100, 800),
    Brightness brightness = Brightness.light,
    bool touch = false,
    double textScale = 1,
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notedThemeData(brightness, touch: touch),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale), disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([c, frozen]),
            builder: (_, _) => PageCanvas(
              key: canvas,
              readOnly: frozen.value,
              controller: c,
              toolbar: toolbar.layout,
              disallowedTypes: c.disallowedTypes,
              attachments: store ?? folder,
            ),
          ),
        ),
      ),
    );
    await settle();
  }

  /// Lets files be read, models loaded and frames decoded.
  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 25));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
    }
    await t.pump();
  }

  Future<void> select([String? box]) async {
    c.select(box ?? id);
    await settle();
  }

  Future<void> deselect() async {
    c.select(null);
    await settle();
  }

  Future<void> enter() async {
    expect(c.enterFocusView(id), isTrue);
    await settle();
  }

  Future<void> leave() async {
    c.leaveFocusView();
    await settle();
  }

  ModelBoxViewState state([int index = 0]) =>
      t.stateList<ModelBoxViewState>(find.byType(ModelBoxView)).elementAt(index);
  ModelControl get control => state().control;
  Finder get surface => find.byKey(modelSurfaceKey);
  Offset get middle => t.getCenter(surface);
  BoxRecord get record => c.page.node(id)! as BoxRecord;
  ModelData get saved => module.codec.decode(record.data!.decode(), 1);
  String get status => [
    for (final text in t.widgetList<Text>(find.descendant(of: find.byKey(modelStatusKey), matching: find.byType(Text))))
      text.data!,
  ].join();

  Future<void> tap(Finder finder) async {
    await t.ensureVisible(finder);
    await t.pump();
    await t.tap(finder);
    await t.pump(const Duration(milliseconds: 400));
    await settle();
  }

  /// A press that travels [by] in two steps.
  Future<void> drag(
    Offset by, {
    Offset? from,
    int buttons = kPrimaryButton,
    PointerDeviceKind kind = PointerDeviceKind.mouse,
  }) async {
    final gesture = await t.startGesture(from ?? middle, buttons: buttons, kind: kind);
    await gesture.moveBy(by / 2);
    await t.pump();
    await gesture.moveBy(by / 2);
    await gesture.up();
    await t.pump(const Duration(milliseconds: 400));
    await settle();
  }

  /// Gives the page what [change] makes of the box, as sync does.
  Future<void> outside(ModelOutcome Function(ModelCommands commands) change, {bool isUndo = false}) =>
      outsideData((change(ModelCommands(saved)) as ModelChanged).data, isUndo: isUndo);

  /// Gives the box [data] as another device saved it; its undo names no device.
  Future<void> outsideData(ModelData data, {bool isUndo = false}) async {
    final device = isUndo ? null : 'other', at = isUndo ? null : 1900000000000;
    c.applyExternal(
      c.page.replaceNode(commitBox(record, module.codec, data, device: device, at: at)),
      save: false,
    );
    await settle();
  }

  /// Answers every picture that is asked for, until nothing waits; with
  /// [isLate] those that nothing waits for any more.
  Future<void> finishAll({bool isLate = false}) async {
    for (var i = 0; i < 10 && (control.edits!.isWaiting || (isLate && i == 0)); i++) {
      for (final picture in fake.made.expand((worker) => worker.pictures).toList()) {
        if (!picture.isCompleted) picture.complete(testPicture(90));
      }
      await settle();
    }
    expect(control.edits!.isWaiting, isFalse);
  }

  Future<void> key(LogicalKeyboardKey key, {String? character}) async {
    await t.sendKeyEvent(key, character: character);
    await settle();
  }
}

/// A file the user picks.
OfferedFile offered(String name, Uint8List bytes, {int? length, List<String>? read}) => OfferedFile(
  name,
  length: length ?? bytes.length,
  read: () async {
    read?.add(name);
    return bytes;
  },
);

/// The app's fonts, for what is looked at.
Future<void> loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}
