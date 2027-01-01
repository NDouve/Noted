// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_box_photos/src/ui/photo_pane.dart';
import 'package:noted_box_photos/src/ui/photo_viewport.dart';
import 'package:noted_box_photos/src/ui/photos_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

export 'package:noted_box_photos/noted_box_photos.dart';
export 'package:noted_box_photos/src/ui/photos_box_view.dart';

const Key outsideKey = ValueKey('outside');

/// The files of a page, in memory.
final class MemoryStore extends ChangeNotifier implements PageFolderAttachmentStore {
  @override
  AttachmentStorage storage = AttachmentStorage.folder;

  final Map<String, Uint8List> folder = {};
  final List<String> notices = [];

  /// What the next `pick`s give.
  List<IncomingFile> toPick = const [];
  int picks = 0;

  /// Holds each `put` until completed.
  Completer<void>? putGate;
  int puts = 0;

  @override
  Directory get cacheDirectory => throw StateError('The box writes nothing to the display cache.');

  @override
  Listenable get changes => this;

  /// Keeps [bytes], and gives the JSON of a photo's file.
  Map<String, Object?> keep(Uint8List bytes, {String name = 'photo.png'}) {
    final file = attachmentFileName(contentHash(bytes), 'png');
    folder[file] = bytes;
    return {'name': name, 'size': bytes.length, 'hash': contentHash(bytes), 'file': file};
  }

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    puts++;
    await putGate?.future;
    final hash = contentHash(bytes), name = attachmentFileName(hash, extension);
    folder[name] = bytes;
    notifyListeners();
    return StoredAttachment(hash: hash, fileName: name);
  }

  @override
  Future<StoredAttachment> putInPageFolder(Uint8List bytes, {required String extension, AttachmentStorage? storage}) =>
      put(bytes, extension: extension, storage: storage);

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) async {
    final bytes = folder[fileName];
    if (bytes == null || bytes.length < size) return const VerifiedAttachment(AttachmentState.syncing);
    return contentHash(bytes) == fileName.split('.').first
        ? VerifiedAttachment(AttachmentState.ok, bytes: bytes)
        : const VerifiedAttachment(AttachmentState.damaged);
  }

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) async =>
      VerifiedAttachment((await readVerified(fileName, size: size)).state);

  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) =>
      verify(fileName, size: size);

  @override
  Future<Uint8List?> read(String fileName) async => folder[fileName];

  @override
  bool exists(String fileName) => folder.containsKey(fileName);

  @override
  void notify(String message) => notices.add(message);

  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async {
    picks++;
    return toPick;
  }
}

/// A PNG file whose pixels are [color].
Uint8List pngOf(int width, int height, ui.Color Function(int x, int y) color) {
  final rows = BytesBuilder();
  for (var y = 0; y < height; y++) {
    rows.addByte(0);
    for (var x = 0; x < width; x++) {
      final value = color(x, y).toARGB32();
      rows
        ..addByte(value >> 16 & 0xFF)
        ..addByte(value >> 8 & 0xFF)
        ..addByte(value & 0xFF);
    }
  }
  List<int> number(int value) => (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
  final file = BytesBuilder()..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String name, List<int> data) {
    final body = [...ascii.encode(name), ...data];
    file
      ..add(number(data.length))
      ..add(body)
      ..add(number(_crc(body)));
  }

  chunk('IHDR', [...number(width), ...number(height), 8, 2, 0, 0, 0]);
  chunk('IDAT', zlib.encode(rows.takeBytes()));
  chunk('IEND', const []);
  return file.takeBytes();
}

int _crc(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = crc.isOdd ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

/// A page with one Photo comparison box, and a text field beside the canvas.
final class PhotosWorld {
  /// The details are closed unless [details], so the photo has the window.
  PhotosWorld(
    this.t,
    PhotosData data, {
    Size size = newPhotosBoxSize,
    bool sealed = false,
    bool details = false,
    PhotosUnit Function()? newUnit,
    ValueListenable<bool>? pencilOnly,
    this.toolbar = ToolbarStyle.contextual,
    this.store,
    PhotosModule? module,
  }) {
    this.module = module ??= PhotosModule(newUnit: newUnit, pencilOnly: pencilOnly);
    if (!details) module.details.isOpen = false;
    var box = commitBox(createBox(module.codec, Bounds(40, 40, size.width, size.height)), module.codec, data);
    if (sealed) box = box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward'));
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module, isDefault: true),
    );
    addTearDown(c.dispose);
  }

  /// The page of [last], opened again in the same app.
  PhotosWorld.again(PhotosWorld last)
    : t = last.t,
      toolbar = last.toolbar,
      store = last.store,
      module = last.module,
      id = last.id {
    c = CanvasController(last.c.page, ModuleRegistry()..register(module, isDefault: true));
    addTearDown(c.dispose);
  }

  final WidgetTester t;
  final ToolbarStyle toolbar;

  /// Of the page's files; null for a page that keeps none.
  final MemoryStore? store;
  late final PhotosModule module;
  late final CanvasController c;
  late final String id;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();

  Future<void> pump({
    Size window = const Size(1000, 700),
    Brightness brightness = Brightness.light,
    bool field = true,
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
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Column(
            children: [
              if (field) const SizedBox(height: 40, child: TextField(key: outsideKey)),
              Expanded(
                child: ListenableBuilder(
                  listenable: c,
                  builder: (_, _) => PageCanvas(
                    key: canvas,
                    controller: c,
                    toolbar: toolbar.layout,
                    disallowedTypes: c.disallowedTypes,
                    attachments: store,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await settle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await t.pump();
    }
  }

  /// Waits for files that are read and pictures that are decoded.
  Future<void> load() async {
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await t.state<PhotosBoxViewState>(find.byType(PhotosBoxView)).pictures.settled();
      });
      await t.pump();
    }
  }

  Future<void> enter() async {
    expect(c.enterFocusView(id), isTrue);
    await settle();
  }

  Finder get surface => find.byKey(photosSurfaceKey);
  PhotosBoxViewState get state => t.state(find.byType(PhotosBoxView));
  PhotoPane get pane => state.pane!;
  PhotoViewport get viewport => pane.viewport;
  BoxRecord? get record => c.page.node(id) as BoxRecord?;
  ActivePhotos get active => state.active!;
  PhotosMachine get input => active.input;

  /// The line under the photo.
  String get line =>
      t.widget<Text>(find.descendant(of: find.byKey(photosLineKey), matching: find.byType(Text)).first).data!;

  /// What the page holds.
  PhotosData get saved => module.codec.decode(record!.data!.decode(), 1);
  bool get hasFocus => state.surfaceFocus.hasPrimaryFocus;
  Offset get middle => t.getCenter(surface);

  /// The place in the window of a point of the photo.
  Offset place(num x, num y) =>
      t.getTopLeft(surface) + (state.areas.isEmpty ? Offset.zero : state.areas[active.sight.side]!.topLeft) +
      pane.toScreen(PhotoPoint(x.toDouble(), y.toDouble()));

  /// The same of the photo on [side] of a comparison.
  Offset placeOn(PhotoSide side, num x, num y) =>
      t.getTopLeft(surface) +
      (state.areas[side]?.topLeft ?? Offset.zero) +
      active.paneOf(side)!.toScreen(PhotoPoint(x.toDouble(), y.toDouble()));

  Future<void> mode(CompareMode mode) async {
    active.setMode(mode);
    await settle();
  }

  Future<void> tool(PhotosTool tool) async {
    active.setTool(tool);
    await settle();
  }

  Future<void> key(LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await settle();
  }

  Future<void> click(
    Offset at, {
    int buttons = kPrimaryButton,
    PointerDeviceKind kind = PointerDeviceKind.mouse,
  }) async {
    await t.tapAt(at, kind: kind, buttons: buttons);
    await t.pump(const Duration(milliseconds: 400));
    await settle();
  }

  /// Presses at the first of [path], moves along it and lets go.
  Future<void> drag(List<Offset> path, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    final press = await t.startGesture(path.first, kind: kind);
    for (final at in path.skip(1)) {
      await press.moveTo(at);
    }
    await press.up();
    await settle();
  }

  Future<void> wheel(Offset at, double by, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    await t.sendEventToBinding(PointerScrollEvent(position: at, scrollDelta: Offset(0, by), kind: kind));
    await settle();
  }

  /// Gives the page [data] for the box, as sync does.
  void outside(PhotosData data) => c.applyExternal(
    c.page.replaceNode(commitBox(record!, module.codec, data, device: 'other', at: 1900000000000)),
    save: false,
  );
}

/// Shows the picture of [data] in a box of [size], the box `b` of [module], as the
/// host does to export it.
Future<void> pumpPicture(
  WidgetTester t,
  PhotosData data, {
  required PhotosModule module,
  Size size = newPhotosBoxSize,
}) async {
  t.view.physicalSize = const Size(6000, 6000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: notedThemeData(Brightness.light),
      home: Center(
        child: SizedBox.fromSize(
          size: size,
          child: Builder(
            builder: (context) => module.hostBuild(
              context,
              BoxBinding(
                boxId: 'b',
                data: data,
                bounds: Offset.zero & size,
                readOnly: true,
                autoHeight: false,
                autofocus: false,
                commit: (_) {},
                requestBounds: (_) {},
                offscreen: true,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// What assistive technology is told from now on.
List<String> announced(WidgetTester t) {
  final said = <String>[], messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (message) async {
    if (message case {'type': 'announce', 'data': {'message': final String text}}) said.add(text);
    return null;
  });
  addTearDown(() => messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, null));
  return said;
}

/// Has the texts of a test file in the app's font, for all that is measured or
/// looked at.
Future<void> loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}
