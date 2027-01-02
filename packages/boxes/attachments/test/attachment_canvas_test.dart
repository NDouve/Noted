// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io' show FileSystemException;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';

BoxRecord _box(BoxCodec<Object?> codec, String id, Object? data, Bounds at) =>
    BoxRecord.create(
      id: id,
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: at,
      data: RawJson.encode(codec.encode(data)),
      snapshotText: codec.snapshotText(data),
      rev: 'r',
    ).withFixedHeight(true);

/// A store whose folder reads run [onRead] first (to edit the page while a
/// conversion is waiting on a file).
class _HookStore extends FakeStore {
  void Function()? onRead;
  int reads = 0;

  @override
  Future<Uint8List?> read(String fileName) async {
    reads++;
    await Future<void>.value();
    onRead?.call();
    return super.read(fileName);
  }
}

/// The image codec, counting its decodes.
class _CountingImageCodec extends BoxCodec<ImageData?> {
  int decodes = 0;
  static const _image = ImageCodec();

  @override
  String get typeId => _image.typeId;
  @override
  int get dataVersion => _image.dataVersion;
  @override
  BoxApiVersion get apiVersion => _image.apiVersion;
  @override
  BoxSizing get sizing => _image.sizing;
  @override
  ImageData? create() => _image.create();
  @override
  ImageData? decode(Object? json, int storedVersion) {
    decodes++;
    return _image.decode(json, storedVersion);
  }

  @override
  Object? encode(ImageData? data) => _image.encode(data);
  @override
  String snapshotText(ImageData? data) => _image.snapshotText(data);
  @override
  AiExposure aiExposure(ImageData? data) => _image.aiExposure(data);
  /// How many times [folderFiles] was asked.
  int folderFilesCalls = 0;
  @override
  List<String> folderFiles(ImageData? data) {
    folderFilesCalls++;
    return _image.folderFiles(data);
  }
  @override
  MergeResult<ImageData?> merge(ImageData? base, ImageData? mine, ImageData? theirs) =>
      _image.merge(base, mine, theirs);
  @override
  Set<BoxPermission> get permissions => _image.permissions;
}

/// The image module with a [_CountingImageCodec].
class _CountingImageModule extends BoxModule<ImageData?> {
  _CountingImageModule();
  static const _image = ImageModule();

  @override
  final _CountingImageCodec codec = _CountingImageCodec();
  @override
  BoxFrameStyle get frameStyle => _image.frameStyle;
  @override
  double? aspectRatio(ImageData? data) => _image.aspectRatio(data);
  @override
  double aspectRatioExtraHeight(ImageData? data) => _image.aspectRatioExtraHeight(data);
  @override
  Widget buildEditor(BuildContext context, BoxContext<ImageData?> box) => _image.buildEditor(context, box);
  @override
  Widget buildView(BuildContext context, BoxContext<ImageData?> box) => _image.buildView(context, box);
  @override
  Future<ImageData?> convertAttachments(ImageData? data, AttachmentStorage to, AttachmentStore store, List<String> overLimit) =>
      _image.convertAttachments(data, to, store, overLimit);
  @override
  int fileAffinity(IncomingFile file) => _image.fileAffinity(file);
  @override
  Future<(ImageData?, Size)?> createFromFile(IncomingFile file, AttachmentStore store) => _image.createFromFile(file, store);
}

/// The file codec, counting its decodes.
class _CountingFileCodec extends BoxCodec<FileData?> {
  int decodes = 0;
  static const _file = FileCodec();

  @override
  String get typeId => _file.typeId;
  @override
  int get dataVersion => _file.dataVersion;
  @override
  BoxApiVersion get apiVersion => _file.apiVersion;
  @override
  BoxSizing get sizing => _file.sizing;
  @override
  FileData? create() => _file.create();
  @override
  FileData? decode(Object? json, int storedVersion) {
    decodes++;
    return _file.decode(json, storedVersion);
  }

  @override
  Object? encode(FileData? data) => _file.encode(data);
  @override
  String snapshotText(FileData? data) => _file.snapshotText(data);
  @override
  AiExposure aiExposure(FileData? data) => _file.aiExposure(data);
  @override
  List<String> folderFiles(FileData? data) => _file.folderFiles(data);
  @override
  MergeResult<FileData?> merge(FileData? base, FileData? mine, FileData? theirs) => _file.merge(base, mine, theirs);
  @override
  Set<BoxPermission> get permissions => _file.permissions;
}

/// The file module with a [_CountingFileCodec].
class _CountingFileModule extends BoxModule<FileData?> {
  static const _file = FileModule();

  @override
  final _CountingFileCodec codec = _CountingFileCodec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<FileData?> box) => _file.buildEditor(context, box);
  @override
  Widget buildView(BuildContext context, BoxContext<FileData?> box) => _file.buildView(context, box);
}

/// A controller that takes no new box, and doesn't say so.
class _RefusingController extends CanvasController {
  _RefusingController(super.page, super.modules);

  @override
  void insertBox(BoxRecord box, {bool autofocus = false}) {}
}

/// A store that answers a page-folder store of the file [answerFor]'s key
/// with its value: another file's name and hash.
class _OtherNameStore extends PageFolderFakeStore {
  _OtherNameStore() : super(storage: AttachmentStorage.embedded);

  Map<String, String> answerFor = {};

  @override
  Future<StoredAttachment> putInPageFolder(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    final s = await super.putInPageFolder(bytes, extension: extension, storage: storage);
    final other = answerFor[s.fileName];
    return other == null ? s : StoredAttachment(hash: other.split('.').first, fileName: other);
  }
}

/// An image box outside a page canvas whose data can't be read once [gone]
/// (the host removed it).
class _GoneBox implements BoxContext<ImageData?> {
  _GoneBox(this._data, this.onCommit);

  final ImageData _data;
  final void Function(ImageData? data) onCommit;
  bool gone = false;

  @override
  String get boxId => 'img';
  @override
  ImageData? get data {
    if (gone) throw StateError('the box was removed');
    return _data;
  }

  @override
  Rect get bounds => const Rect.fromLTWH(0, 0, 120, 148);
  @override
  bool get readOnly => false;
  @override
  bool get autoHeight => false;
  @override
  bool get autofocus => false;
  @override
  void commit(ImageData? data) => onCommit(data);
  @override
  ValueListenable<BoxFind?> get find => ValueNotifier<BoxFind?>(null);
  @override
  void requestBounds(Rect bounds) {}
  @override
  AttachmentStore? get attachments => null;
  @override
  void insertFilesBeside(List<IncomingFile> files) {}
  @override
  bool get offscreen => false;
}

void main() {
  late CanvasController c;
  late FakeStore store;
  // The pages the controller asked to save since the last pump.
  var saves = 0;
  final pdf = Uint8List.fromList(utf8.encode('%PDF-1.7 fake'));

  Future<void> pump(
    WidgetTester t, {
    List<CanvasNode> nodes = const [],
    String? device,
    BoxModule<ImageData?> image = const ImageModule(),
    BoxModule<FileData?> file = const FileModule(),
    CanvasController Function(NotedPage page, ModuleRegistry modules)? controller,
    ValueNotifier<Set<String>>? disallowed,
    Brightness brightness = Brightness.light,
    bool readOnly = false,
    ValueNotifier<bool>? shown,
  }) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(image)
      ..register(file, isDefault: true);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final n in nodes) {
      page = page.insertNode(n);
    }
    saves = 0;
    c = controller?.call(page, modules) ??
        CanvasController(page, modules, deviceName: device, onChanged: (_) => saves++);
    final off = disallowed ?? ValueNotifier(const {});
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(brightness),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([off, shown]),
            builder: (context, _) => shown?.value ?? true
                ? PageCanvas(controller: c, attachments: store, readOnly: readOnly, disallowedTypes: off.value)
                : const SizedBox(),
          ),
        ),
      ),
    );
    await t.pump();
  }

  setUp(() => store = PageFolderFakeStore());
  tearDown(() => FileClipboard.read = () async => const []);

  PageCanvasState canvas(WidgetTester t) =>
      t.state<PageCanvasState>(find.byType(PageCanvas));

  List<BoxRecord> boxes() => c.page.nodes.whereType<BoxRecord>().toList();

  Object? data(BoxRecord b) => (c.modules.codecs.resolve(b) as LiveBox).data;

  // "Move attachments to folder" with the in-memory last check of the files.
  Future<AttachmentConversion?> toFolder(WidgetTester t, PageFolderFakeStore s) =>
      t.runAsync(() => convertPageAttachments(c, s, AttachmentStorage.folder, failedDestinations: s.failedDestinations));

  // Lets real file reads and image decoding run, then rebuilds, until [what]
  // shows [count] times.
  Future<void> settleUntil(WidgetTester t, Finder what, int count) async {
    final clock = Stopwatch()..start();
    while (what.evaluate().length != count && clock.elapsed < const Duration(seconds: 30)) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
    }
    expect(what, findsNWidgets(count));
  }

  testWidgets(
    'an image file becomes an image box at the point, kept in the folder',
    (t) async {
      await pump(t);
      await t.runAsync(
        () => canvas(t).insertFiles([
          IncomingFile('red.png', redPng),
        ], at: const Offset(100, 80)),
      );
      await t.pump();
      final b = boxes().single;
      expect(b.typeId, ImageCodec.id);
      expect(b.bounds.x, 100);
      expect(b.bounds.y, 80);
      final d = data(b)! as ImageData;
      expect((d.width, d.height), (4, 4));
      expect(d.ref.file, '${contentHash(redPng)}.png');
      expect(store.folder.keys, [d.ref.file]);
      expect(b.snapshotText, '[image: ]');
      expect(c.selectedId, b.id);
      // One undo removes it.
      c.undo();
      expect(boxes(), isEmpty);
    },
  );

  testWidgets('embedded mode keeps the bytes in the box', (t) async {
    store.storage = AttachmentStorage.embedded;
    await pump(t);
    await t.runAsync(
      () => canvas(t).insertFiles([IncomingFile('red.png', redPng)]),
    );
    await t.pump();
    final d = data(boxes().single)! as ImageData;
    expect(d.ref.isEmbedded, isTrue);
    expect(store.folder, isEmpty);
  });

  testWidgets(
    'any other file becomes a file box with its name and size; double-click opens it',
    (t) async {
      await pump(t);
      await t.runAsync(
        () => canvas(t).insertFiles([
          IncomingFile('Plan.pdf', pdf),
        ], at: const Offset(40, 40)),
      );
      await t.pump();
      final b = boxes().single;
      expect(b.typeId, FileCodec.id);
      expect(b.snapshotText, '[file: Plan.pdf]');
      expect(find.text('Plan.pdf'), findsOneWidget);
      expect(find.text(formatByteSize(pdf.length)), findsOneWidget);
      final box = find.byKey(const ValueKey('file-box'));
      await t.tap(box);
      await t.pump(const Duration(milliseconds: 50));
      await t.tap(box);
      await t.pump(const Duration(milliseconds: 400));
      expect(store.opened.single.$1, 'Plan.pdf');
      expect(store.opened.single.$2, '${contentHash(pdf)}.pdf');
    },
  );

  testWidgets(
    'several files are stacked; an image that doesn\'t decode is skipped',
    (t) async {
      await pump(t);
      await t.runAsync(
        () => canvas(t).insertFiles([
          IncomingFile('a.pdf', pdf),
          IncomingFile('broken.png', Uint8List.fromList([1, 2, 3])),
          IncomingFile('b.txt', pdf),
        ], at: Offset.zero),
      );
      await t.pump();
      final ys = boxes().map((b) => b.bounds.y).toList();
      expect(ys, hasLength(2));
      expect(ys[1], greaterThan(ys[0]));
    },
  );

  testWidgets('dropping files creates boxes where they were dropped', (
    t,
  ) async {
    await pump(t);
    final global = t.getCenter(find.byType(PageCanvas)) + const Offset(100, 50);
    final expected = canvas(t).pageAtGlobal(global)!;
    await t.runAsync(
      () => canvas(t).dropFiles([IncomingFile('drop.pdf', pdf)], global),
    );
    await t.pump();
    final b = boxes().single;
    expect(b.bounds.x, closeTo(expected.dx, 0.01));
    expect(b.bounds.y, closeTo(expected.dy, 0.01));
  });

  testWidgets('Ctrl+V on the canvas pastes the clipboard\'s image as a box', (
    t,
  ) async {
    FileClipboard.read = () async => [IncomingFile('Pasted image.png', redPng)];
    await pump(t);
    await t.runAsync(() async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyV);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await t.pump();
    expect(boxes().single.typeId, ImageCodec.id);
  });

  testWidgets('Insert → Image and Insert → File pick files', (t) async {
    await pump(t);
    store.toPick = [IncomingFile('red.png', redPng)];
    await t.runAsync(() => canvas(t).commands.invoke(ImageCommands.insert));
    await t.pump();
    store.toPick = [IncomingFile('x.pdf', pdf)];
    await t.runAsync(() => canvas(t).commands.invoke(FileCommands.insert));
    await t.pump();
    expect(boxes().map((b) => b.typeId), [ImageCodec.id, FileCodec.id]);
  });

  testWidgets(
    'a missing file shows "Still syncing" and fills in when it arrives',
    (t) async {
      final hash = contentHash(redPng);
      final image = _box(
        const ImageCodec(),
        'img',
        ImageData(
          ref: AttachmentRef(
            name: 'red.png',
            size: redPng.length,
            hash: hash,
            file: '$hash.png',
          ),
          width: 4,
          height: 4,
        ),
        const Bounds(40, 40, 120, 120),
      );
      final file = _box(
        const FileCodec(),
        'file',
        FileData(
          ref: AttachmentRef(
            name: 'Plan.pdf',
            size: pdf.length,
            hash: contentHash(pdf),
            file: '${contentHash(pdf)}.pdf',
          ),
        ),
        const Bounds(300, 40, 280, 64),
      );
      await pump(t, nodes: [image, file]);
      await settleUntil(t, find.byKey(const ValueKey('still-syncing')), 2);
      expect(find.byKey(const ValueKey('image-box-picture')), findsNothing);

      // Real time: the box reads the file, caches its display copy and decodes it.
      await t.runAsync(() async {
        store.arrive('$hash.png', redPng);
        store.arrive('${contentHash(pdf)}.pdf', pdf);
      });
      await settleUntil(t, find.byKey(const ValueKey('image-box-picture')), 1);
      await settleUntil(t, find.byKey(const ValueKey('still-syncing')), 0);
      expect(find.byKey(const ValueKey('image-box-picture')), findsOneWidget);
      expect(find.text(formatByteSize(pdf.length)), findsOneWidget);
      // The display copy was cached outside the page folder.
      expect(displayCopyFile(store.cacheDirectory, hash).existsSync(), isTrue);
    },
  );

  testWidgets('resizing an image keeps its aspect ratio; Shift frees it', (
    t,
  ) async {
    final hash = contentHash(redPng);
    final image = _box(
      const ImageCodec(),
      'img',
      ImageData(
        ref: AttachmentRef(name: 'red.png', size: 1, hash: hash, bytes: redPng),
        width: 8,
        height: 4,
      ),
      const Bounds(100, 100, 200, 100 + imageCaptionHeight),
    );
    await pump(t, nodes: [image]);
    Future<void> dragRight(double dx) async {
      final b = c.page.node('img')!.bounds!;
      final start =
          canvas(t).view!.toScreen(Offset(b.x + b.width, b.y + b.height / 2)) +
          t.getTopLeft(find.byType(PageCanvas)) +
          const Offset(0, CommandToolbar.height);
      final g = await t.startGesture(start);
      await g.moveBy(Offset(dx / 2, 0));
      await g.moveBy(Offset(dx / 2, 0));
      await g.up();
      await t.pump();
    }

    final scale = canvas(t).view!.scale;
    await dragRight(100 * scale);
    var b = c.page.node('img')!.bounds!;
    expect(b.width, closeTo(300, 1));
    // The picture keeps 2:1; the caption strip below keeps its height.
    expect(b.height, closeTo(150 + imageCaptionHeight, 1));

    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await dragRight(100 * scale);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    b = c.page.node('img')!.bounds!;
    expect(b.width, closeTo(400, 1));
    expect(b.height, closeTo(150 + imageCaptionHeight, 1));
  });

  testWidgets('a click on an image or a file box selects it', (t) async {
    final hash = contentHash(redPng);
    await pump(
      t,
      nodes: [
        _box(
          const ImageCodec(),
          'img',
          ImageData(
            ref: AttachmentRef(
              name: 'red.png',
              size: 1,
              hash: hash,
              bytes: redPng,
            ),
            width: 4,
            height: 4,
          ),
          const Bounds(40, 40, 120, 120),
        ),
        _box(
          const FileCodec(),
          'file',
          FileData(
            ref: AttachmentRef(name: 'a.pdf', size: 1, hash: 'h', bytes: pdf),
          ),
          const Bounds(300, 40, 280, 64),
        ),
      ],
    );
    Future<void> frames() async {
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    expect(c.selectedId, isNull);
    await t.tap(find.byKey(const ValueKey('image-box')));
    await frames();
    expect(c.selectedId, 'img');
    expect(c.editingId, isNull, reason: 'selected, not edited');
    await t.tap(find.byKey(const ValueKey('file-box')));
    await frames();
    expect(c.selectedId, 'file');
    expect(store.opened, isEmpty, reason: 'one click selects; two open');

    // Backspace removes the selected file box; Delete the image; undo
    // brings each back.
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await t.pump();
    expect(c.page.node('file'), isNull);
    await t.tap(find.byKey(const ValueKey('image-box')));
    await frames();
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.pump();
    expect(boxes(), isEmpty);
    c.undo();
    c.undo();
    await t.pump();
    expect(boxes().map((b) => b.id).toSet(), {'img', 'file'});
  });

  testWidgets('typing in the alt text doesn\'t delete the box', (t) async {
    final hash = contentHash(redPng);
    await pump(
      t,
      nodes: [
        _box(
          const ImageCodec(),
          'img',
          ImageData(
            ref: AttachmentRef(name: 'red.png', size: 1, hash: hash, bytes: redPng),
            width: 4,
            height: 4,
            alt: 'Red',
          ),
          const Bounds(40, 40, 120, 148),
        ),
      ],
    );
    await t.tap(find.byKey(const ValueKey('image-alt-text')));
    await t.pump();
    expect(c.editingId, 'img');
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await t.pump();
    expect(c.page.node('img'), isNotNull);
  });

  testWidgets('each keystroke in the alt text is in the page at once, and Redo waits for the typing to end, in Focus view too', (t) async {
    await pump(
      t,
      nodes: [
        _box(
          const ImageCodec(),
          'img',
          ImageData(
            ref: AttachmentRef(name: 'red.png', size: 1, hash: contentHash(redPng), bytes: redPng),
            width: 4,
            height: 4,
            alt: 'Red',
          ),
          const Bounds(40, 40, 120, 148),
        ),
      ],
    );
    String alt() => ((c.modules.codecs.resolve(c.page.node('img')! as BoxRecord) as LiveBox).data! as ImageData).alt;
    final field = find.byKey(const ValueKey('image-alt-text'));
    for (final focusView in [false, true]) {
      if (focusView) {
        expect(c.enterFocusView('img'), isTrue);
        await t.pump();
        await t.pump();
        expect(canvas(t).view!.scale, greaterThan(1), reason: 'the picture is fitted to the area');
      }
      await t.tap(field);
      await t.pump();
      for (final text in ['Red s', 'Red sq$focusView']) {
        await t.enterText(field, text);
        expect(alt(), text, reason: 'no frame and no blur is needed');
      }
      expect(c.hasOpenEditorCommits, isTrue, reason: 'the typing is one undo step, recorded when it ends');
    }
    expect(c.focusViewId, 'img');
  });

  testWidgets('the alt text sits below the picture, never over it', (t) async {
    final hash = contentHash(redPng);
    await pump(
      t,
      nodes: [
        _box(
          const ImageCodec(),
          'img',
          ImageData(
            ref: AttachmentRef(name: 'red.png', size: 1, hash: hash, bytes: redPng),
            width: 4,
            height: 4,
            alt: 'A red square',
          ),
          const Bounds(40, 40, 120, 148),
        ),
      ],
    );
    final picture = t.getRect(find.byKey(const ValueKey('image-box')));
    final caption = t.getRect(find.byKey(const ValueKey('image-caption')));
    expect(caption.top, closeTo(picture.bottom, 0.01));
    expect(picture.overlaps(caption), isFalse);
    final scale = canvas(t).view!.scale;
    expect(caption.height, closeTo(imageCaptionHeight * scale, 0.01));
    expect(find.text('A red square'), findsOneWidget);
    // A new box makes room for it.
    expect(newImageBoxSize(400, 200), const Size(400, 200 + imageCaptionHeight));
    expect(newImageBoxSize(1000, 500).width, newImageMaxSide);
  });

  testWidgets('converting a page\'s attachments is one undo step, both ways', (
    t,
  ) async {
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([
        IncomingFile('red.png', redPng),
        IncomingFile('Plan.pdf', pdf),
      ], at: Offset.zero);
    });
    await t.pump();
    final before = c.page;
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.changed, 2);
    expect(r.overLimit, isEmpty);
    for (final b in boxes()) {
      final ref = switch (data(b)) {
        final ImageData d => d.ref,
        final FileData d => d.ref,
        _ => null,
      };
      expect(ref!.isEmbedded, isTrue, reason: b.typeId);
    }
    c.undo();
    expect(
      writePage(c.page),
      writePage(before),
      reason: 'one undo restores both',
    );

    c.redo();
    store.folder.clear();
    final back = await toFolder(t, store as PageFolderFakeStore);
    expect(back!.changed, 2);
    expect(store.folder, hasLength(2));
  });

  testWidgets('a file that cannot be stored makes no box on paste or drop, and the others still go in', (t) async {
    final s = PageFolderFakeStore()..failWhen = (b) => b.length == pdf.length;
    store = s;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([
        IncomingFile('Plan.pdf', pdf),
        IncomingFile('red.png', redPng),
      ], at: Offset.zero);
    });
    await t.pump();
    expect(boxes().map((b) => b.typeId), [ImageCodec.id]);
    expect(s.notices, ['"Plan.pdf" could not be added: the page\x27s folder could not be written.']);
  });

  testWidgets('a damaged picture is named and makes no box, and the others still go in', (t) async {
    final cut = Uint8List.sublistView(redPng, 0, 40);
    await pump(t);
    store.toPick = [IncomingFile('cut.png', cut), IncomingFile('red.png', redPng)];
    await t.runAsync(() => canvas(t).commands.invoke(ImageCommands.insert));
    await t.runAsync(() => canvas(t).insertFiles([IncomingFile('words.jpg', utf8.encode('not a picture'))]));
    await t.pump();
    expect(boxes().map((b) => b.typeId), [ImageCodec.id]);
    expect(store.notices, [
      '"cut.png" could not be added: the picture is damaged.',
      '"words.jpg" could not be added: it is not a picture Noted can read.',
    ]);
  });

  testWidgets('one box that cannot be moved to the folder is left embedded and the other still converts', (t) async {
    final s = PageFolderFakeStore(storage: AttachmentStorage.embedded);
    store = s;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([
        IncomingFile('Plan.pdf', pdf),
        IncomingFile('red.png', redPng),
      ], at: Offset.zero);
    });
    await t.pump();
    s.failWhen = (b) => b.length == pdf.length;
    final r = await toFolder(t, s);
    await t.pump();
    expect(r!.changed, 1);
    expect(r.failed, 1);
    final refs = [
      for (final b in boxes())
        switch (data(b)) {
          final ImageData d => d.ref,
          final FileData d => d.ref,
          _ => null,
        },
    ];
    expect(refs.where((e) => e!.isEmbedded), hasLength(1));
    expect(refs.where((e) => !e!.isEmbedded), hasLength(1));
  });

  // Area-data-integrity 2026-12-20 R-1: a folder file that sync removes or
  // replaces after it was verified, while another box's file is stored.
  group('the folder files are checked again before the embedded copies go (R-1)', () {
    late PageFolderFakeStore s;
    final pdfName = attachmentFileName(contentHash(pdf), 'pdf');
    final pngName = attachmentFileName(contentHash(redPng), 'png');
    // As long as the PDF, other bytes.
    final other = Uint8List.fromList(List<int>.filled(pdf.length, 0x41));

    // Embedded boxes for [files], in that order.
    Future<void> embedded(WidgetTester t, List<IncomingFile> files, {PageFolderFakeStore? using}) async {
      s = using ?? PageFolderFakeStore(storage: AttachmentStorage.embedded);
      store = s;
      await pump(t);
      await t.runAsync(() => canvas(t).insertFiles(files, at: Offset.zero));
      await t.pump();
    }

    AttachmentRef refOf(BoxRecord b) => switch (data(b)) {
      final ImageData d => d.ref,
      final FileData d => d.ref,
      _ => throw StateError('not an attachment box'),
    };

    // No box names a folder file that isn't there holding its bytes.
    void noLostCopy() {
      for (final b in boxes()) {
        // A record this build can't read is checked byte for byte instead.
        if (c.modules.codecs.resolve(b) is! LiveBox) continue;
        final ref = refOf(b);
        if (ref.isEmbedded) continue;
        final f = s.folder[ref.file];
        expect(f != null && contentHash(f) == ref.hash, isTrue, reason: '"${ref.name}" lost its only copy');
      }
    }

    testWidgets('a file removed after it was verified is stored again; boxes sharing it all convert, as one undo step', (t) async {
      await embedded(t, [IncomingFile('Plan.pdf', pdf), IncomingFile('Copy.pdf', pdf), IncomingFile('red.png', redPng)]);
      final before = writePage(c.page);
      var removed = false;
      s.afterPutInPageFolder = (name) async {
        // Sync removes the verified PDF while the PNG is stored.
        if (name == pngName && !removed) {
          removed = true;
          s.folder.remove(pdfName);
        }
      };
      final r = await toFolder(t, s);
      await t.pump();
      expect(removed, isTrue);
      noLostCopy();
      expect(r!.changed, 3);
      expect(r.failed, 0);
      expect(r.skipped, isEmpty);
      expect(s.folder[pdfName], pdf);
      expect(boxes().where((b) => refOf(b).isEmbedded), isEmpty);
      c.undo();
      expect(writePage(c.page), before, reason: 'one undo restores every box');
    });

    testWidgets('a file replaced after it was verified, and still when stored again, keeps its boxes embedded and untouched; the others convert', (t) async {
      await embedded(t, [IncomingFile('Plan.pdf', pdf), IncomingFile('Copy.pdf', pdf), IncomingFile('red.png', redPng)]);
      final pdfRecords = {
        for (final b in boxes())
          if (b.typeId == FileCodec.id) b.id: b.toRaw().text,
      };
      s.afterPutInPageFolder = (name) async {
        // Sync replaces the verified PDF with other bytes of the same length.
        if (name == pngName) s.folder[pdfName] = other;
      };
      final r = await toFolder(t, s);
      await t.pump();
      noLostCopy();
      expect(r!.changed, 1);
      expect(r.failed, 2, reason: 'each box once');
      expect(r.skipped, isEmpty);
      for (final e in pdfRecords.entries) {
        expect((c.page.node(e.key)! as BoxRecord).toRaw().text, e.value);
      }
      expect(s.folder[pdfName], other, reason: 'the foreign bytes are never replaced');
    });

    testWidgets('a file replaced just before the last check keeps its box embedded (failed final verification)', (t) async {
      await embedded(t, [IncomingFile('Plan.pdf', pdf), IncomingFile('red.png', redPng)]);
      s.beforeCheck = () {
        // The first check (after the boxes were converted) passes; sync
        // replaces the PDF before the second, the last before the commit.
        if (s.checks == 2) s.folder[pdfName] = other;
      };
      final r = await toFolder(t, s);
      await t.pump();
      expect(s.checks, 2);
      noLostCopy();
      expect(r!.changed, 1);
      expect(r.failed, 1);
      final pdfBox = boxes().firstWhere((b) => b.typeId == FileCodec.id);
      expect(refOf(pdfBox).bytes, pdf);
    });

    testWidgets('without a check of the files, no box is moved to the folder', (t) async {
      await embedded(t, [IncomingFile('Plan.pdf', pdf), IncomingFile('red.png', redPng)]);
      final before = writePage(c.page);
      final r = await t.runAsync(() => convertPageAttachments(c, s, AttachmentStorage.folder));
      await t.pump();
      expect(r!.changed, 0);
      expect(r.failed, 2);
      expect(writePage(c.page), before);
    });

    testWidgets('a store that answers with another file\'s name leaves the box embedded', (t) async {
      final odd = _OtherNameStore()..answerFor = {pdfName: pngName};
      await embedded(t, [IncomingFile('red.png', redPng), IncomingFile('Plan.pdf', pdf)], using: odd);
      final r = await toFolder(t, s);
      await t.pump();
      noLostCopy();
      expect(r!.changed, 1);
      expect(r.failed, 1);
      final pdfBox = boxes().firstWhere((b) => b.typeId == FileCodec.id);
      expect(refOf(pdfBox).bytes, pdf);
    });

    // While the removed PNG is stored again, its box ...
    for (final action in [
      'is deleted',
      'is edited',
      'keeps changing',
      'is disallowed',
      'is saved by a newer Noted',
      'is converted by another conversion first',
    ]) {
      testWidgets('a removed file stored again while its box $action: exact counts, no lost copy', (t) async {
        await embedded(t, [IncomingFile('red.png', redPng), IncomingFile('Plan.pdf', pdf)]);
        final img = boxes().firstWhere((b) => b.typeId == ImageCodec.id).id;
        var removed = false, acted = false;
        String? imgRecord;
        Future<AttachmentConversion?>? second;
        void act() {
          final b = c.page.node(img)! as BoxRecord;
          switch (action) {
            case 'is deleted':
              c.delete(img);
            case 'is edited' || 'keeps changing':
              c.editBox(img, (data(b)! as ImageData).copyWith(alt: 'newer caption ${b.rev}'));
            case 'is disallowed':
              c.disallowedTypes = {ImageCodec.id};
            case 'is saved by a newer Noted':
              c.applyExternal(
                c.page.replaceNode(
                  b.withContent(data: b.data!, dataVersion: b.dataVersion + 1, snapshotText: b.snapshotText, newRev: b.rev ?? 'r'),
                ),
              );
            default:
              second = convertPageAttachments(c, s, AttachmentStorage.folder, failedDestinations: s.failedDestinations);
          }
          imgRecord = (c.page.node(img) as BoxRecord?)?.toRaw().text;
        }

        s.afterPutInPageFolder = (name) async {
          if (!removed && name == pdfName) {
            removed = true;
            s.folder.remove(pngName);
          } else if (removed && name == pngName && (!acted || action == 'keeps changing')) {
            acted = true;
            act();
          }
        };
        final r = await toFolder(t, s);
        final r2 = second == null ? null : await t.runAsync(() => second!);
        // (No frame for a disallowed type: this canvas isn't told of it.)
        if (action != 'is disallowed') await t.pump();
        expect(acted, isTrue, reason: 'the PNG was stored again');
        noLostCopy();
        final pdfBox = boxes().firstWhere((b) => b.typeId == FileCodec.id);
        expect(refOf(pdfBox).isEmbedded, isFalse);
        expect(r!.failed, 0);
        final image = c.page.node(img) as BoxRecord?;
        switch (action) {
          case 'is deleted':
            expect(image, isNull);
            expect(r.changed, 1);
            expect(r.skipped, isEmpty);
          case 'is edited':
            expect(r.changed, 2);
            expect(r.skipped, isEmpty);
            expect((data(image!)! as ImageData).alt, startsWith('newer caption'));
            expect(refOf(image).isEmbedded, isFalse);
            c.undo();
            expect(refOf(c.page.node(img)! as BoxRecord).isEmbedded, isTrue, reason: 'one undo');
            expect(refOf(boxes().firstWhere((b) => b.typeId == FileCodec.id)).isEmbedded, isTrue, reason: 'one undo');
          case 'keeps changing':
            expect(r.changed, 1);
            expect(r.skipped, [img]);
            expect(refOf(image!).isEmbedded, isTrue);
          case 'is disallowed' || 'is saved by a newer Noted':
            expect(r.changed, 1);
            expect(r.skipped, isEmpty);
            expect(image!.toRaw().text, imgRecord, reason: 'left byte for byte');
          default:
            expect(r.changed + r2!.changed, 2, reason: 'each box converted once');
            expect(r2.failed, 0);
            expect(refOf(image!).isEmbedded, isFalse);
        }
      });
    }

    // Discovery R-3: a type disallowed while its box's store awaits.
    for (final fails in [false, true]) {
      testWidgets('images disallowed while the PNG is stored${fails ? ' and its store fails' : ''}: the image box is not asked again, not counted, left byte for byte', (t) async {
        final counting = _CountingImageModule();
        s = PageFolderFakeStore(storage: AttachmentStorage.embedded);
        store = s;
        await pump(t, image: counting);
        await t.runAsync(() => canvas(t).insertFiles([IncomingFile('red.png', redPng), IncomingFile('Plan.pdf', pdf)], at: Offset.zero));
        await t.pump();
        final img = boxes().firstWhere((b) => b.typeId == ImageCodec.id).id;
        final imgRecord = (c.page.node(img)! as BoxRecord).toRaw().text;
        int? callsAtDisallow;
        s.afterPutInPageFolder = (name) async {
          if (name != pngName || callsAtDisallow != null) return;
          c.disallowedTypes = {ImageCodec.id};
          callsAtDisallow = counting.codec.folderFilesCalls;
          if (fails) throw Exception('injected');
        };
        final r = await toFolder(t, s);
        expect(callsAtDisallow, isNotNull, reason: 'the PNG was stored');
        expect(counting.codec.folderFilesCalls, callsAtDisallow, reason: 'a disallowed box is not inspected');
        expect(r!.failed, 0, reason: 'a disallowed box is excluded from the counts (0222)');
        expect(r.changed, 1);
        expect(r.skipped, isEmpty);
        expect((c.page.node(img)! as BoxRecord).toRaw().text, imgRecord);
        expect(refOf(boxes().firstWhere((b) => b.typeId == FileCodec.id)).isEmbedded, isFalse);
      });
    }
  });

  testWidgets('a box edited during conversion is converted again, not '
      'overwritten with the old capture', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([IncomingFile('red.png', redPng)], at: Offset.zero);
    });
    await t.pump();
    final id = boxes().single.id;
    var reads = 0;
    gated.onRead = () {
      // A sync update lands while the first read is outstanding.
      if (reads++ != 0) return;
      final d = data(boxes().single) as ImageData;
      c.editBox(id, d.copyWith(alt: 'newer caption'));
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.changed, 1);
    expect(r.skipped, isEmpty);
    final d = data(boxes().single) as ImageData;
    expect(d.alt, 'newer caption');
    expect(d.ref.isEmbedded, isTrue);
    c.undo();
    final back = data(boxes().single) as ImageData;
    expect(back.alt, 'newer caption', reason: 'undo keeps the newer edit');
    expect(back.ref.isEmbedded, isFalse, reason: 'one undo reverts the conversion');
  });

  // The box as a newer Noted would have saved it: same id, revision and raw
  // data, but a data version this build's codec doesn't read.
  BoxRecord newerVersion(BoxRecord b) => b.withContent(
    data: b.data!,
    dataVersion: b.dataVersion + 1,
    snapshotText: b.snapshotText,
    newRev: b.rev ?? 'r',
  );

  testWidgets('a box replaced by a newer data version during conversion is '
      'left byte for byte', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([IncomingFile('red.png', redPng)], at: Offset.zero);
    });
    await t.pump();
    final id = boxes().single.id;
    late BoxRecord newer;
    var reads = 0;
    gated.onRead = () {
      if (reads++ != 0) return;
      newer = newerVersion(boxes().single);
      c.applyExternal(c.page.replaceNode(newer));
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.changed, 0);
    final now = c.page.node(id) as BoxRecord;
    expect(now.dataVersion, newer.dataVersion);
    expect(now.toRaw().text, newer.toRaw().text);
  });

  // A box with no revision, as a hand-edited page can have.
  BoxRecord noRev(BoxRecord b) {
    final p = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    final text = writePage(p.insertNode(b)).replaceAll(RegExp(r'"rev":\s*"r",?'), '');
    return readPage(text).nodes.whereType<BoxRecord>().single;
  }

  BoxRecord folderImage(String id, {String alt = ''}) {
    final hash = contentHash(redPng);
    final file = attachmentFileName(hash, 'png');
    store.folder[file] = redPng;
    return noRev(
      _box(
        const ImageCodec(),
        id,
        ImageData(
          ref: AttachmentRef(name: 'red.png', size: redPng.length, hash: hash, file: file),
          width: 4,
          height: 4,
          alt: alt,
        ),
        const Bounds(40, 40, 120, 148),
      ),
    );
  }

  testWidgets('a box replaced by another type with the same revision and raw '
      'data during conversion is left byte for byte', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([IncomingFile('red.png', redPng)], at: Offset.zero);
    });
    await t.pump();
    final id = boxes().single.id;
    late BoxRecord other;
    var reads = 0;
    gated.onRead = () {
      if (reads++ != 0) return;
      final b = boxes().single;
      final p = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
      final text = writePage(p.insertNode(b)).replaceAll(
        '"${const ImageCodec().typeId}"',
        '"${const FileCodec().typeId}"',
      );
      other = readPage(text).nodes.whereType<BoxRecord>().single;
      expect(other.typeId, isNot(b.typeId));
      c.applyExternal(c.page.replaceNode(other));
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.changed, 0);
    expect((c.page.node(id) as BoxRecord).toRaw().text, other.toRaw().text);
  });

  testWidgets('a box whose snapshot alone changed during conversion is '
      'converted again', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([IncomingFile('red.png', redPng)], at: Offset.zero);
    });
    await t.pump();
    var first = true;
    gated.onRead = () {
      if (!first) return;
      first = false;
      final b = boxes().single;
      c.applyExternal(
        c.page.replaceNode(
          b.withContent(
            data: b.data!,
            dataVersion: b.dataVersion,
            snapshotText: 'other snapshot',
            newRev: b.rev ?? 'r',
          ),
        ),
      );
    };
    gated.reads = 0;
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.skipped, isEmpty);
    expect(r.changed, 1);
    expect((data(boxes().single) as ImageData).ref.isEmbedded, isTrue);
    expect(gated.reads, 2, reason: 'the changed snapshot made the box convert again');
  });

  testWidgets('replaceBoxData refuses a record whose data version is newer '
      'than its codec\'s', (t) async {
    await pump(t, nodes: [folderImage('img')]);
    final newer = newerVersion(boxes().single);
    c.applyExternal(c.page.replaceNode(newer));
    final n = c.replaceBoxData({
      'img': ImageData(
        ref: AttachmentRef(name: 'x.png', size: 1, hash: 'h', file: 'x'),
        width: 1,
        height: 1,
      ),
    });
    expect(n, 0);
    expect((c.page.node('img') as BoxRecord).toRaw().text, newer.toRaw().text);
  });

  testWidgets('a box without a revision converts', (t) async {
    await pump(t, nodes: [folderImage('img')]);
    expect(boxes().single.rev, isNull);
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    expect(r!.changed, 1);
    expect(r.skipped, isEmpty);
    expect((data(boxes().single) as ImageData).ref.isEmbedded, isTrue);
  });

  testWidgets('a box without a revision, edited during the read, is converted '
      'again', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t, nodes: [folderImage('img')]);
    var reads = 0;
    gated.onRead = () {
      if (reads++ != 0) return;
      // A sync update: the same box, still without a revision.
      c.applyExternal(c.page.replaceNode(folderImage('img', alt: 'newer caption')));
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    expect(r!.skipped, isEmpty);
    final d = data(boxes().single) as ImageData;
    expect(d.alt, 'newer caption');
    expect(d.ref.isEmbedded, isTrue);
  });

  testWidgets('a box deleted during the read is dropped, not reported', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([
        IncomingFile('red.png', redPng),
        IncomingFile('Plan.pdf', pdf),
      ], at: Offset.zero);
    });
    await t.pump();
    final img = boxes().firstWhere((b) => b.typeId == const ImageCodec().typeId);
    gated.onRead = () => c.delete(img.id);
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    expect(r!.skipped, isEmpty);
    expect(r.changed, 1);
    expect(boxes(), hasLength(1));
  });

  testWidgets('over-limit files of a deleted box are not reported', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(
      () => canvas(t).insertFiles([
        IncomingFile('huge.zip', Uint8List(embedLimitBytes + 1)),
        IncomingFile('small.pdf', pdf),
      ], at: Offset.zero),
    );
    await t.pump();
    final huge = boxes().firstWhere((b) => (data(b) as FileData).ref.name == 'huge.zip');
    gated.onRead = () {
      if (c.page.node(huge.id) != null) c.delete(huge.id);
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    expect(r!.overLimit, isEmpty);
    expect(r.changed, 1);
  });

  testWidgets('a box whose conversion returned nothing, replaced during the '
      'read, is converted again and the notice skips the old file', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(
      () => canvas(t).insertFiles([
        IncomingFile('huge.zip', Uint8List(embedLimitBytes + 1)),
        IncomingFile('small.pdf', pdf),
      ], at: Offset.zero),
    );
    await t.pump();
    final huge = boxes().firstWhere((b) => (data(b) as FileData).ref.name == 'huge.zip');
    final small = boxes().firstWhere((b) => (data(b) as FileData).ref.name == 'small.pdf');
    final smallRef = (data(small) as FileData).ref;
    gated.onRead = () {
      final d = data(c.page.node(huge.id)! as BoxRecord) as FileData;
      if (d.ref.name == 'huge.zip') c.editBox(huge.id, d.copyWith(ref: smallRef));
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.skipped, isEmpty);
    expect(r.overLimit, isEmpty, reason: 'the box no longer has the huge file');
    expect(r.changed, 2);
    for (final b in boxes()) {
      expect((data(b) as FileData).ref.isEmbedded, isTrue);
    }
  });

  testWidgets('a box whose conversion returned nothing and keeps changing is '
      'skipped, and the notice does not name its file', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(
      () => canvas(t).insertFiles([
        IncomingFile('huge.zip', Uint8List(embedLimitBytes + 1)),
        IncomingFile('small.pdf', pdf),
      ], at: Offset.zero),
    );
    await t.pump();
    final huge = boxes().firstWhere((b) => (data(b) as FileData).ref.name == 'huge.zip');
    // The box records a size under the limit (a hand-edited page), so the
    // file is read and found too big; a recorded size over the limit is
    // skipped without reading it.
    final hd = data(c.page.node(huge.id)! as BoxRecord) as FileData;
    c.editBox(huge.id, hd.copyWith(ref: AttachmentRef(name: hd.ref.name, size: 10, hash: hd.ref.hash, file: hd.ref.file)));
    var n = 0;
    gated.onRead = () {
      // Still over the limit, but a different edit every time.
      final d = data(c.page.node(huge.id)! as BoxRecord) as FileData;
      c.editBox(
        huge.id,
        d.copyWith(ref: AttachmentRef(
          name: 'huge-${n++}.zip',
          size: d.ref.size,
          hash: d.ref.hash,
          file: d.ref.file,
        )),
      );
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.skipped, [huge.id]);
    expect(r.overLimit, isEmpty);
    expect(r.changed, 1, reason: 'the small file still converts');
  });

  testWidgets('a box converted once whose retry returns nothing is not '
      'committed with the old data', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(
      () => canvas(t).insertFiles([
        IncomingFile('small.pdf', pdf),
        IncomingFile('huge.zip', Uint8List(embedLimitBytes + 1)),
      ], at: Offset.zero),
    );
    await t.pump();
    final small = boxes().firstWhere((b) => (data(b) as FileData).ref.name == 'small.pdf');
    final huge = boxes().firstWhere((b) => (data(b) as FileData).ref.name == 'huge.zip');
    final hugeRef = (data(huge) as FileData).ref;
    var reads = 0;
    gated.onRead = () {
      // While the small file is read, its box is pointed at an oversized one.
      if (reads++ != 0) return;
      c.editBox(
        small.id,
        FileData(
          ref: AttachmentRef(
            name: 'other.zip',
            size: hugeRef.size,
            hash: hugeRef.hash,
            file: hugeRef.file,
          ),
        ),
      );
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.skipped, isEmpty);
    expect(r.changed, 0, reason: 'the old capture is not committed');
    expect(r.overLimit, containsAll(['other.zip', 'huge.zip']));
    final d = data(c.page.node(small.id)! as BoxRecord) as FileData;
    expect(d.ref.name, 'other.zip');
    expect(d.ref.isEmbedded, isFalse);
  });

  testWidgets('a box that keeps changing is skipped and reported', (t) async {
    final gated = _HookStore();
    store = gated;
    await pump(t);
    await t.runAsync(() async {
      await canvas(t).insertFiles([
        IncomingFile('red.png', redPng),
        IncomingFile('Plan.pdf', pdf),
      ], at: Offset.zero);
    });
    await t.pump();
    final img = boxes().firstWhere((b) => b.typeId == const ImageCodec().typeId);
    var n = 0;
    gated.onRead = () {
      final d = data(c.page.node(img.id)! as BoxRecord) as ImageData;
      c.editBox(img.id, d.copyWith(alt: 'edit ${n++}'));
    };
    final r = await t.runAsync(
      () => convertPageAttachments(c, store, AttachmentStorage.embedded),
    );
    await t.pump();
    expect(r!.skipped, [img.id]);
    expect(r.changed, 1, reason: 'the file box still converts');
    final d = data(c.page.node(img.id)! as BoxRecord) as ImageData;
    expect(d.alt, startsWith('edit '));
    expect(d.ref.isEmbedded, isFalse);
  });

  testWidgets(
    'embedding reports files over the limit and leaves them in the folder',
    (t) async {
      await pump(t);
      final big = Uint8List(embedLimitBytes + 1);
      await t.runAsync(
        () => canvas(t).insertFiles([
          IncomingFile('huge.zip', big),
          IncomingFile('small.pdf', pdf),
        ], at: Offset.zero),
      );
      await t.pump();
      final r = await t.runAsync(
        () => convertPageAttachments(c, store, AttachmentStorage.embedded),
      );
      expect(r!.changed, 1);
      expect(r.overLimit, ['huge.zip']);
    },
  );

  group('alt text and a change merged while it has the focus (storage R-3)', () {
    final alt = find.byKey(const ValueKey('image-alt-text'));
    final blue = Uint8List.fromList([...redPng, 0]);

    BoxRecord image(String text, {String? rev = 'r-1', Uint8List? bytes, String? snapshot}) {
      final b = bytes ?? redPng;
      final record = BoxRecord.create(
        id: 'img',
        typeId: ImageCodec.id,
        dataVersion: const ImageCodec().dataVersion,
        bounds: const Bounds(40, 40, 120, 148),
        data: RawJson.encode(
          const ImageCodec().encode(
            ImageData(
              ref: AttachmentRef(name: 'red.png', size: b.length, hash: contentHash(b), bytes: b),
              width: 4,
              height: 4,
              alt: text,
            ),
          ),
        ),
        snapshotText: snapshot ?? '[image: $text]',
        rev: rev ?? 'r',
      ).withFixedHeight(true);
      return rev == null ? noRev(record) : record;
    }

    BoxRecord now() => c.page.node('img')! as BoxRecord;
    ImageData shown(BoxRecord b) => data(b)! as ImageData;
    String field(WidgetTester t) => t.widget<TextField>(alt).controller!.text;

    Future<void> focusAlt(WidgetTester t, {String? rev = 'r-1', String? device}) async {
      await pump(t, nodes: [image('A', rev: rev)], device: device);
      await t.tap(alt);
      await t.pump();
      expect(field(t), 'A');
    }

    for (final rev in ['r-1', null]) {
      testWidgets('Enter on unchanged text after a merged change writes nothing${rev == null ? ' (no revision)' : ''}', (t) async {
        await focusAlt(t, rev: rev);
        final theirs = image('B', rev: rev == null ? null : 'r-2');
        c.applyExternal(c.page.replaceNode(theirs), save: false);
        await t.pump();
        saves = 0;
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pump();
        expect(shown(now()).alt, 'B');
        expect(now().rev, theirs.rev);
        expect(saves, 0);
        expect(field(t), 'B');
      });
    }

    testWidgets('typing after the rebuild edits the version shown', (t) async {
      await focusAlt(t);
      c.applyExternal(c.page.replaceNode(image('B', rev: 'r-2')), save: false);
      await t.pump();
      expect(field(t), 'B');
      t.testTextInput.enterText('B2');
      await t.pump();
      expect(shown(now()).alt, 'B2');
      expect(now().isConflicted, isFalse);
    });

    testWidgets('typing before the rebuild merges: both versions stay', (t) async {
      await focusAlt(t);
      c.applyExternal(c.page.replaceNode(image('B', rev: 'r-2')), save: false);
      saves = 0;
      t.testTextInput.enterText('A2');
      await t.pump();
      final box = now();
      expect(box.isConflicted, isTrue);
      final other = readNode(box.conflicts.single.node!, fallbackId: 'img') as BoxRecord;
      expect({shown(box).alt, shown(other).alt}, {'A2', 'B'});
      expect(saves, 1);
      expect(field(t), shown(box).alt);
    });

    for (final keys in [1, 3]) {
      testWidgets('$keys keys before the rebuild: Ctrl+Z in the field gives the change back, Ctrl+Shift+Z the first key', (t) async {
        Future<void> press({bool redo = false}) async {
          await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          if (redo) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
          if (redo) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await t.pump(const Duration(seconds: 1));
        }

        await focusAlt(t);
        await t.pump(const Duration(seconds: 1)); // the field's own history has the text shown
        final theirs = image('B', rev: 'r-2');
        c.applyExternal(c.page.replaceNode(theirs), save: false);
        for (var i = 1; i <= keys; i++) {
          t.testTextInput.enterText('A${'123'.substring(0, i)}');
        }
        await t.pump(const Duration(seconds: 1));
        for (var i = 0; i < 2 && shown(now()).alt != 'B'; i++) {
          expect(now().conflicts.single.node, theirs.toRaw());
          await press();
        }
        expect((shown(now()).alt, now().isConflicted, field(t)), ('B', false, 'B'));
        await press(redo: true);
        expect((shown(now()).alt, now().conflicts.single.node, field(t)), ('A1', theirs.toRaw(), 'A1'));
      });
    }

    testWidgets('typing on in the frame of a merged change records nothing of its own', (t) async {
      await focusAlt(t);
      c.applyExternal(c.page.replaceNode(image('B', rev: 'r-2')), save: false);
      t.testTextInput.enterText('A2');
      t.testTextInput.enterText('A23');
      await t.pump();
      final kept = [for (final k in now().conflicts) shown(readNode(k.node!, fallbackId: 'img') as BoxRecord).alt];
      expect((shown(now()).alt, kept.join()), ('A23', 'B'));
    });

    testWidgets('typing, a change back to the text before it, and typing on, in one frame: both are kept', (t) async {
      await focusAlt(t);
      t.testTextInput.enterText('A2');
      c.applyExternal(c.page.replaceNode(image('A', rev: 'r-2')), save: false);
      t.testTextInput.enterText('A23');
      await t.pump();
      final kept = [for (final k in now().conflicts) shown(readNode(k.node!, fallbackId: 'img') as BoxRecord).alt];
      expect((shown(now()).alt, kept.join()), ('A23', 'A'));
    });

    testWidgets('the same edit on both sides before the rebuild merges cleanly', (t) async {
      await focusAlt(t);
      c.applyExternal(c.page.replaceNode(image('C', rev: 'r-2')), save: false);
      t.testTextInput.enterText('C');
      await t.pump();
      expect(now().isConflicted, isFalse);
      expect(shown(now()).alt, 'C');
    });

    testWidgets('a changed picture: Enter keeps it; typing before the rebuild keeps both', (t) async {
      await focusAlt(t);
      c.applyExternal(c.page.replaceNode(image('A', rev: 'r-2', bytes: blue)), save: false);
      await t.pump();
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(shown(now()).ref.hash, contentHash(blue));
      expect(now().rev, 'r-2');
      // Enter ended editing: back into the field.
      await t.tap(alt);
      await t.pump();
      c.applyExternal(c.page.replaceNode(image('A', rev: 'r-3', bytes: redPng)), save: false);
      t.testTextInput.enterText('A2');
      await t.pump();
      final box = now();
      final other = readNode(box.conflicts.single.node!, fallbackId: 'img') as BoxRecord;
      expect({shown(box).ref.hash, shown(other).ref.hash}, {contentHash(blue), contentHash(redPng)});
    });

    testWidgets('typing in the frame that deletes the box: it is back with it, flagged', (t) async {
      await focusAlt(t);
      c.applyExternal(c.page.removeNode('img'), save: false);
      saves = 0;
      t.testTextInput.enterText('A2');
      t.testTextInput.enterText('A23');
      await t.pump();
      expect((shown(now()).alt, now().conflicts.single.deleted, field(t)), ('A23', true, 'A23'));
      expect(saves, greaterThan(0));
      // The delete ended editing, as in any box: back into the field.
      await t.tap(alt);
      await t.pump();
      t.testTextInput.enterText('A234');
      await t.pump();
      expect(shown(now()).alt, 'A234');
    });

    testWidgets('a box deleted with nothing typed since stays deleted', (t) async {
      await focusAlt(t);
      c.applyExternal(c.page.removeNode('img'), save: false);
      saves = 0;
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect((c.page.node('img'), saves), (null, 0));
    });

    testWidgets('typing in the frame that brings a newer data version: that is recorded as it is', (t) async {
      await focusAlt(t);
      final theirs = BoxRecord.create(
        id: 'img',
        typeId: ImageCodec.id,
        dataVersion: 9,
        bounds: const Bounds(40, 40, 120, 148),
        data: RawJson.parse('{"later":1}'),
        snapshotText: 'later',
        rev: 'r-9',
      );
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      saves = 0;
      t.testTextInput.enterText('A2');
      t.testTextInput.enterText('A23');
      await t.pump();
      expect((shown(now()).alt, field(t)), ('A23', 'A23'));
      expect(now().conflicts.single.node, theirs.toRaw());
      expect(saves, greaterThan(0));
    });

    testWidgets('Escape and blur keep the committed edit and write nothing more', (t) async {
      await focusAlt(t);
      t.testTextInput.enterText('A2');
      await t.pump();
      expect(shown(now()).alt, 'A2');
      final written = now();
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(shown(now()).alt, 'A2');
      await t.tapAt(const Offset(900, 600));
      await t.pump();
      // The content stays as written (a deselect may still settle the size).
      expect(now().rev, written.rev);
      expect(now().data!.text, written.data!.text);
    });

    testWidgets('undo while focused: the model changes back and the field follows it (discovery D-4)', (t) async {
      await focusAlt(t);
      t.testTextInput.enterText('A2');
      await t.pump();
      // An undoable replacement of the caption while the field has the focus.
      expect(c.replaceBoxData({'img': shown(now()).copyWith(alt: 'X')}), 1);
      await t.pump();
      expect(field(t), 'X');
      c.undo();
      expect(shown(now()).alt, 'A2');
      await t.pump();
      expect(field(t), 'A2');
    });

    // A box record as text with an entry this build can't read in its
    // recorded conflicts.
    BoxRecord withUnreadable(BoxRecord b) {
      final text = b.toRaw().text;
      final rev = '"rev":${RawJson.encode(b.rev).text}';
      expect(text, contains(rev));
      return readNode(RawJson.trusted(text.replaceFirst(rev, '$rev,"conflicts":[{"future":1}]')), fallbackId: 'img')
          as BoxRecord;
    }

    testWidgets('the same edit as a change with an unreadable entry keeps that change as received (discovery D-2)', (t) async {
      await focusAlt(t, device: 'PC');
      final theirs = withUnreadable(image('B', rev: 'r-2'));
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      saves = 0;
      t.testTextInput.enterText('B');
      await t.pump();
      expect(now().toRaw().text, theirs.toRaw().text);
      expect(saves, 0);
      expect(field(t), 'B');
    });

    testWidgets('a different edit with an unreadable entry: nothing written, the field shows the box (discovery D-2)', (t) async {
      await focusAlt(t, device: 'PC');
      final theirs = withUnreadable(image('B', rev: 'r-2'));
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      saves = 0;
      t.testTextInput.enterText('A2');
      expect(field(t), 'B');
      await t.pump();
      expect(now().toRaw().text, theirs.toRaw().text);
      expect(saves, 0);
    });

    testWidgets('a merge the page reader could not read back: nothing written, the field shows the box', (t) async {
      await focusAlt(t, device: 'PC');
      final b = image('B', rev: 'r-2');
      final nested = '${'[' * 505}1${']' * 505}';
      final theirs = b.withContent(
        data: RawJson.trusted(b.data!.text.replaceFirst('{', '{"x":$nested,')),
        dataVersion: b.dataVersion,
        snapshotText: b.snapshotText,
        newRev: 'r-3',
      );
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      expect(pageReadProblem(c.page), isNull);
      saves = 0;
      t.testTextInput.enterText('A2');
      expect(field(t), 'B');
      await t.pump();
      expect(now().toRaw().text, theirs.toRaw().text);
      expect(saves, 0);
    });

    testWidgets('the same edit before the rebuild mints nothing (discovery D-3)', (t) async {
      await focusAlt(t, device: 'PC');
      final theirs = image('C', rev: 'r-2');
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      saves = 0;
      t.testTextInput.enterText('C');
      await t.pump();
      expect(now().toRaw().text, theirs.toRaw().text);
      expect(saves, 0);
    });

    testWidgets('an edit after the same edit, both before the rebuild, is no conflict', (t) async {
      await focusAlt(t, device: 'PC');
      c.applyExternal(c.page.replaceNode(image('AB', rev: 'r-2')), save: false);
      saves = 0;
      t.testTextInput.enterText('AB');
      t.testTextInput.enterText('ABC');
      void edited(String alt) {
        expect(shown(now()).alt, alt);
        expect(now().isConflicted, isFalse);
        expect(now().device, 'PC');
        expect(field(t), alt);
      }

      edited('ABC');
      expect(now().baseRev, 'r-2');
      expect(saves, 1);
      await t.pump();
      edited('ABC');
      t.testTextInput.enterText('ABCD');
      await t.pump();
      edited('ABCD');
    });

    testWidgets('an edit after a merged edit, both before the rebuild, adds no other version', (t) async {
      await focusAlt(t, device: 'PC');
      final theirs = image('B', rev: 'r-2');
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      t.testTextInput.enterText('A2');
      t.testTextInput.enterText('A23');
      await t.pump();
      expect(shown(now()).alt, 'A23');
      expect(now().conflicts.single.node, theirs.toRaw());
      expect(field(t), 'A23');
    });

    for (final device in ['PC', null]) {
      testWidgets('a different edit before the rebuild is stamped by the device policy (${device ?? 'no device name'}, discovery D-3)', (t) async {
        await focusAlt(t, device: device);
        c.applyExternal(c.page.replaceNode(image('B', rev: 'r-2')), save: false);
        t.testTextInput.enterText('A2');
        await t.pump();
        final box = now();
        expect(box.isConflicted, isTrue);
        expect(shown(box).alt, 'A2');
        expect(box.device, device);
        expect(box.editedAt == null, device == null);
      });
    }

    for (final rev in ['r-1', null]) {
      testWidgets(
        'the same caption from an outside edit that kept the revision: its text stays as a conflict '
        '(${rev == null ? 'no revision' : 'same revision'}, verification VR-1)',
        (t) async {
          await focusAlt(t, rev: rev);
          const external = 'written outside Noted';
          final theirs = image('AB', rev: rev, snapshot: external);
          c.applyExternal(c.page.replaceNode(theirs), save: false);
          saves = 0;
          t.testTextInput.enterText('AB');
          await t.pump();
          t.testTextInput.enterText('ABC');
          await t.pump();
          final box = now();
          expect(box.isConflicted, isTrue);
          final other = readNode(box.conflicts.single.node!, fallbackId: 'img') as BoxRecord;
          expect(other.snapshotText, external);
          expect(shown(box).alt, 'ABC');
          expect(saves, greaterThan(0));
        },
      );
    }

    testWidgets('a page that disallows images before the rebuild: no decode, the field shows the box (verification VR-2)', (t) async {
      final counting = _CountingImageModule();
      await pump(t, nodes: [image('A')], image: counting);
      await t.tap(alt);
      await t.pump();
      expect(field(t), 'A');
      final before = now().toRaw().text;
      c.disallowedTypes = {ImageCodec.id};
      counting.codec.decodes = 0;
      saves = 0;
      t.testTextInput.enterText('A2');
      expect(counting.codec.decodes, 0);
      expect(field(t), 'A');
      // The owner rebuilds the canvas with the page's disallowed types.
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: PageCanvas(controller: c, attachments: store, disallowedTypes: const {ImageCodec.id}),
          ),
        ),
      );
      expect(now().toRaw().text, before);
      expect(saves, 0);
    });

    testWidgets('typing in the frame that seals the box: it stays as certified, with the text recorded once', (t) async {
      await focusAlt(t);
      final b = image('A');
      c.applyExternal(c.page.replaceNode(b.withSeal(BoxSeal(rev: b.rev!, at: 5, by: 'steward'))), save: false);
      saves = 0;
      t.testTextInput.enterText('A2');
      t.testTextInput.enterText('A23');
      await t.pump();
      expect((now().isCertifiedSeal, shown(now()).alt), (true, 'A'));
      final typed = readNode(now().conflicts.single.node!, fallbackId: 'img') as BoxRecord;
      expect(shown(typed).alt, 'A23');
      expect(saves, greaterThan(0));
      // The box is read-only now, and shows what was certified.
      expect(alt, findsNothing);
      expect(find.text('A'), findsOneWidget);
    });

    testWidgets('outside a page canvas: a refused write leaves the field showing the box (V-4)', (t) async {
      final first = shown(image('A'));
      var data = first;
      var accept = false;
      final commits = <Object?>[];
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SizedBox(
                width: 120,
                height: 148,
                child: const ImageModule().hostBuild(
                  context,
                  BoxBinding(
                    boxId: 'img',
                    data: data,
                    bounds: const Rect.fromLTWH(0, 0, 120, 148),
                    readOnly: false,
                    autoHeight: false,
                    autofocus: false,
                    commit: (d) {
                      commits.add(d);
                      if (accept) setState(() => data = d! as ImageData);
                    },
                    requestBounds: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(alt);
      await t.pump();
      t.testTextInput.enterText('A2');
      await t.pump();
      expect(commits, hasLength(1));
      expect(data.alt, 'A');
      expect(field(t), 'A');
      // A host that takes the write: the field and the box move on together.
      accept = true;
      t.testTextInput.enterText('A3');
      await t.pump();
      expect(data.alt, 'A3');
      expect(field(t), 'A3');
      t.testTextInput.enterText('A34');
      await t.pump();
      expect(data.alt, 'A34');
      expect(field(t), 'A34');
    });

    testWidgets('outside a page canvas: a box the host removes before the next frame is not read again (run-diff R-6)', (t) async {
      late _GoneBox box;
      var showing = true;
      late StateSetter rebuild;
      box = _GoneBox(
        ImageData(
          ref: AttachmentRef(name: 'red.png', size: redPng.length, hash: contentHash(redPng), bytes: redPng),
          width: 4,
          height: 4,
          alt: 'A',
        ),
        (_) {
          // The host takes the write by removing the box.
          box.gone = true;
          rebuild(() => showing = false);
        },
      );
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return showing
                    ? SizedBox(width: 120, height: 148, child: const ImageModule().buildEditor(context, box))
                    : const SizedBox();
              },
            ),
          ),
        ),
      );
      await t.tap(alt);
      await t.pump();
      t.testTextInput.enterText('A2');
      await t.pump();
      expect(t.takeException(), isNull);
      expect(alt, findsNothing);
    });
  });

  // Another app saved to a working copy: the box says so, and only an explicit
  // import brings the edit in.
  group('edited copies', () {
    late WorkingCopyFakeStore s;
    final edit = Uint8List.fromList(utf8.encode('edited in another app'));
    final edit2 = Uint8List.fromList(utf8.encode('edited again'));
    final label = find.byKey(const ValueKey('edited-copies'));
    final file = '${contentHash(pdf)}.pdf';

    BoxRecord fileBox(String id, {Bounds at = const Bounds(40, 40, 280, 64), AttachmentRef? ref}) => _box(
      const FileCodec(),
      id,
      FileData(
        ref: ref ?? AttachmentRef(name: 'Plan.pdf', size: pdf.length, hash: contentHash(pdf), file: file),
      ),
      at,
    );

    setUp(() {
      store = s = WorkingCopyFakeStore()..folder[file] = pdf;
    });

    Future<void> settle(WidgetTester t) async {
      await t.pump();
      await t.pump();
    }

    // Past the wait in which a tap on the box could be a double click.
    Future<void> tapLine(WidgetTester t, Finder button) async {
      await t.tap(button);
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
    }

    Future<void> import(WidgetTester t, String copyId) async {
      await tapLine(t, label);
      await t.tap(find.byKey(ValueKey('import-copy-$copyId')));
      await t.pumpAndSettle();
      await t.runAsync(() => Future<void>.value());
      await t.pumpAndSettle();
    }

    // The same page, built anew.
    Future<void> showAgain(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(body: PageCanvas(controller: c, attachments: s)),
        ),
      );
    }

    List<FileData> files() => [for (final b in boxes()) data(b)! as FileData];

    // What the box says about its copies, whatever fits on the line.
    Finder says(String text) => find.descendant(of: label, matching: find.byTooltip(text));

    Future<void> comeBack(WidgetTester t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(t);
    }

    final editFile = '${contentHash(edit)}.pdf';
    final wrong = Uint8List.fromList([for (final b in edit) b ^ 1]);

    // The edit was imported: its box is beside the original.
    Future<void> showImported(WidgetTester t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      await import(t, 'copy-1');
      expect(boxes(), hasLength(2));
      expect(label, findsNothing);
      s.notices.clear();
    }

    testWidgets('an imported copy is shown again once the file of its box is gone, and not when it is back', (t) async {
      await showImported(t);
      s.lose(editFile);
      await settle(t);
      expect(says('1 edited copy, not imported'), findsOneWidget);
      s.arrive(editFile, edit);
      await settle(t);
      expect(label, findsNothing);
    });

    testWidgets('an imported copy is shown again when the file of its box is damaged, told once', (t) async {
      await showImported(t);
      s.lose(editFile, now: wrong);
      await settle(t);
      expect(label, findsOneWidget);
      s.lose(editFile, now: wrong);
      await settle(t);
      expect(s.notices.where((n) => n.contains('is damaged')), hasLength(1));
    });

    testWidgets('damage nobody reported is found on coming back to the window', (t) async {
      await showImported(t);
      s.folder[editFile] = wrong;
      await comeBack(t);
      expect(label, findsOneWidget);
    });

    testWidgets('a file that is still arriving doesn\'t count as the import', (t) async {
      await showImported(t);
      s.lose(editFile, now: Uint8List.sublistView(edit, 0, 5));
      await settle(t);
      expect(label, findsOneWidget);
    });

    testWidgets('a box whose embedded bytes are damaged doesn\'t count as the import; a whole one does', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      AttachmentRef embedded(Uint8List bytes) =>
          AttachmentRef(name: 'Plan.pdf', size: edit.length, hash: contentHash(edit), bytes: bytes);
      const at = Bounds(40, 200, 280, 64);
      await pump(t, nodes: [fileBox('b'), fileBox('c', at: at, ref: embedded(wrong))]);
      await settle(t);
      expect(label, findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await pump(t, nodes: [fileBox('b'), fileBox('c', at: at, ref: embedded(edit))]);
      await settle(t);
      expect(label, findsNothing);
    });

    // The box the list was opened from is another one, by the revision it had
    // or by a new one: importing stops at every wait.
    final other = Uint8List.fromList(utf8.encode('%PDF-1.7 other'));
    BoxRecord changed(String what) {
      final now = c.page.node('b')! as BoxRecord;
      final ref = AttachmentRef(
        name: 'Plan.pdf',
        size: other.length,
        hash: contentHash(other),
        file: '${contentHash(other)}.pdf',
      );
      return BoxRecord.create(
        id: 'b',
        typeId: what == 'type' ? ImageCodec.id : now.typeId,
        dataVersion: what == 'version' ? 99 : now.dataVersion,
        bounds: now.bounds,
        data: what == 'attachment'
            ? RawJson.encode(const FileCodec().encode(FileData(ref: ref)))
            : RawJson.trusted(now.data!.text), // read from the file anew
        snapshotText: now.snapshotText,
        rev: what == 'revision' ? 'r2' : now.rev!,
      ).withFixedHeight(true);
    }

    for (final what in ['attachment', 'type', 'version', 'revision']) {
      for (final wait in ['the list is open', 'the copy is read', 'the copy is stored']) {
        testWidgets('another $what on the box while $wait: nothing is added, and the user is told', (t) async {
          s
            ..folder['${contentHash(other)}.pdf'] = other
            ..plantEdit('b', contentHash(pdf), 'copy-1', edit);
          await pump(t, nodes: [fileBox('b')]);
          await settle(t);
          void change() => c.applyExternal(c.page.replaceNode(changed(what)), save: false);
          if (wait == 'the copy is read') s.duringSnapshot = change;
          if (wait == 'the copy is stored') s.duringPut = change;
          await tapLine(t, label);
          if (wait == 'the list is open') {
            change();
            await t.pumpAndSettle();
          }
          await t.tap(find.byKey(const ValueKey('import-copy-copy-1')));
          await t.pumpAndSettle();
          expect(boxes(), hasLength(1));
          expect(s.notices, contains(contains('was kept')));
          expect(s.folder.containsKey(editFile), wait == 'the copy is stored');
          expect(s.snapshots, wait == 'the list is open' ? 0 : 1);
          expect(s.copyBytes, contains('copy-1'));
        });
      }
    }

    testWidgets('the page closed under the open list: importing adds and stores nothing, and the user is told', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      final shown = ValueNotifier(true);
      await pump(t, nodes: [fileBox('b')], shown: shown);
      await settle(t);
      await tapLine(t, label);
      shown.value = false;
      await t.pumpAndSettle();
      expect(find.byType(PageCanvas), findsNothing);
      await t.tap(find.byKey(const ValueKey('import-copy-copy-1')));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(s.notices.single, contains('was kept'));
      expect(boxes(), hasLength(1));
      expect(s.folder.keys, [file]);
      expect(s.copyBytes, contains('copy-1'));
    });

    for (final wait in ['read', 'stored']) {
      testWidgets('file boxes switched off for the page while the copy is $wait: nothing is added, and the user is told', (t) async {
        s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
        final off = ValueNotifier<Set<String>>(const {});
        await pump(t, nodes: [fileBox('b')], disallowed: off);
        await settle(t);
        void switchOff() => c.disallowedTypes = off.value = const {FileCodec.id};
        wait == 'read' ? s.duringSnapshot = switchOff : s.duringPut = switchOff;
        final selected = c.selectedId;
        await import(t, 'copy-1');
        expect(boxes(), hasLength(1));
        expect(s.folder.containsKey(editFile), wait == 'stored', reason: 'checked before the edit is stored too');
        expect(s.notices.single, contains('was kept'));
        expect(c.selectedId, selected);
      });
    }

    testWidgets('a box the page didn\'t take is not selected or called imported', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b')], controller: _RefusingController.new);
      await settle(t);
      final selected = c.selectedId;
      await import(t, 'copy-1');
      expect(boxes(), hasLength(1));
      expect(s.notices.single, contains('was kept'));
      expect(c.selectedId, selected);
      expect(label, findsOneWidget);
    });

    testWidgets('dragging a box reads no attachment, however many boxes show copies', (t) async {
      s
        ..plantEdit('b', contentHash(pdf), 'copy-1', edit)
        ..plantEdit('c', contentHash(pdf), 'copy-2', edit2);
      final module = _CountingFileModule();
      await pump(
        t,
        file: module,
        nodes: [
          fileBox('b'),
          fileBox('c', at: const Bounds(40, 200, 280, 64)),
          fileBox(
            'd',
            at: const Bounds(40, 360, 280, 64),
            ref: AttachmentRef(name: 'Big.pdf', size: other.length, hash: contentHash(other), bytes: other),
          ),
        ],
      );
      await settle(t);
      expect(label, findsNWidgets(2));
      c.beginGesture('d');
      await t.pump();
      final before = module.codec.decodes;
      for (var i = 1; i <= 5; i++) {
        c.updateGesture('d', Bounds(40.0 + 10 * i, 360, 280, 64));
        await t.pump();
      }
      expect(module.codec.decodes, before);
      c.endGesture('d');
      await settle(t);
      expect(label, findsNWidgets(2));
    });

    for (final (width, shown) in [(700.0, '2 edited copies, not imported'), (280.0, '2 not imported')]) {
      testWidgets('a box $width wide says "$shown", and all of it as its tooltip and to a screen reader', (t) async {
        final semantics = t.ensureSemantics();
        s
          ..plantEdit('b', contentHash(pdf), 'copy-1', edit)
          ..plantEdit('b', contentHash(pdf), 'copy-2', edit2);
        await pump(t, nodes: [fileBox('b', at: Bounds(40, 40, width, 64))]);
        await settle(t);
        expect(find.descendant(of: label, matching: find.text(shown)), findsOneWidget);
        expect(says('2 edited copies, not imported'), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('2 edited copies, not imported')), findsOneWidget);
        expect(t.takeException(), isNull);
        semantics.dispose();
      });
    }

    // Only the plain size gives way to large text; what the user acts on stays.
    for (final scale in [1.5, 2.0]) {
      testWidgets('with text at $scale a box of the usual height keeps the copies line, and its button works', (t) async {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
        await pump(t, nodes: [fileBox('b')]);
        await settle(t);
        expect(t.takeException(), isNull);
        final box = t.getRect(find.byKey(const ValueKey('file-box')));
        for (final line in [find.byKey(const ValueKey('file-box-name')), label]) {
          expect(box.contains(t.getRect(line).topLeft) && t.getRect(line).bottom <= box.bottom, isTrue);
        }
        await tapLine(t, label);
        expect(find.byKey(const ValueKey('import-copy-copy-1')), findsOneWidget);
        expect(t.takeException(), isNull);
      });

      testWidgets('with text at $scale a box of the usual height still says its file is missing', (t) async {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        s.lose(file);
        await pump(t, nodes: [fileBox('b')]);
        await settle(t);
        expect(find.byKey(const ValueKey('still-syncing')), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('the copies line takes the place of the size without moving the name, under its left edge', (t) async {
      final name = find.byKey(const ValueKey('file-box-name'));
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      final before = t.getRect(name);
      final size = t.getRect(find.byKey(const ValueKey('file-box-size')));
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await comeBack(t);
      final text = t.getRect(find.descendant(of: label, matching: find.byType(Text)));
      expect(t.getRect(name), before);
      expect((text.left, text.top, text.height), (size.left, size.top, size.height));
    });

    testWidgets('the list has no internal ids, and tells copies saved in the same minute apart by the second', (t) async {
      s
        ..plantEdit('b', contentHash(pdf), 'copy-1', edit, modified: DateTime(2026, 12, 21, 9, 30, 5))
        ..plantEdit('b', contentHash(pdf), 'copy-2', edit2, modified: DateTime(2026, 12, 21, 9, 30, 41))
        ..plantEdit('b', contentHash(pdf), 'copy-3', other, modified: DateTime(2026, 12, 21, 9, 31, 7));
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      await tapLine(t, label);
      expect(find.textContaining('copy-'), findsNothing);
      Finder at(String id, String time) =>
          find.descendant(of: find.byKey(ValueKey('edited-copy-$id')), matching: find.textContaining(time));
      expect(at('copy-1', ' 9:30:05 AM'), findsOneWidget);
      expect(at('copy-2', ' 9:30:41 AM'), findsOneWidget);
      expect(at('copy-3', ' 9:31 AM'), findsOneWidget);
    });

    testWidgets('a name that is cut off has all of it as its tooltip', (t) async {
      final long = '${'Quarterly plan ' * 12}end.pdf';
      s
        ..plantEdit('b', contentHash(pdf), 'copy-1', edit, name: long)
        ..plantEdit('b', contentHash(pdf), 'copy-2', edit2, name: 'P.pdf');
      await pump(
        t,
        nodes: [
          fileBox('b', ref: AttachmentRef(name: long, size: pdf.length, hash: contentHash(pdf), file: file)),
          fileBox(
            'c',
            at: const Bounds(40, 200, 280, 64),
            ref: AttachmentRef(name: long, size: pdf.length, hash: contentHash(pdf), file: '../x.pdf'),
          ),
        ],
      );
      await settle(t);
      expect(find.byTooltip('File not found: $long'), findsOneWidget);
      await tapLine(t, label);
      Finder row(String id, Finder what) => find.descendant(of: find.byKey(ValueKey('edited-copy-$id')), matching: what);
      expect(row('copy-1', find.byTooltip(long)), findsOneWidget);
      expect(row('copy-2', find.byTooltip('P.pdf')), findsNothing, reason: 'all of it is there to read');
      expect(
        find.ancestor(of: find.textContaining('was saved in another app'), matching: find.byTooltip(long)),
        findsOneWidget,
      );
    });

    for (final brightness in Brightness.values) {
      testWidgets('the box names its copies and the list tells them apart, ${brightness.name}', (t) async {
        s
          ..plantEdit('b', contentHash(pdf), 'copy-1', edit)
          ..plantEdit('b', contentHash(pdf), 'copy-2', edit2);
        await pump(t, nodes: [fileBox('b'), fileBox('c', at: const Bounds(40, 200, 280, 64))], brightness: brightness);
        await settle(t);
        expect(says('2 edited copies, not imported'), findsOneWidget, reason: 'only on the box the copies are from');
        final box = t.getRect(find.byKey(const ValueKey('file-box')).first);
        expect(box.contains(t.getRect(label).topLeft) && box.contains(t.getRect(label).bottomRight - const Offset(1, 1)), isTrue);
        await tapLine(t, label);
        for (final (id, bytes) in [('copy-1', edit), ('copy-2', edit2)]) {
          final row = find.byKey(ValueKey('edited-copy-$id'));

          expect(find.descendant(of: row, matching: find.textContaining('2026')), findsOneWidget);
          expect(find.descendant(of: row, matching: find.textContaining(formatByteSize(bytes.length))), findsOneWidget);
          expect(find.descendant(of: row, matching: find.text('Import as new version')), findsOneWidget);
        }
        expect(t.takeException(), isNull);
        await t.tap(find.byKey(const ValueKey('edited-copies-close')));
        await t.pumpAndSettle();
        expect(boxes(), hasLength(2), reason: 'closing the list imports nothing');
        expect(s.snapshots, 0);
      });
    }

    testWidgets('importing adds a file box beside the original as one undo step; undo and redo follow', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      final original = fileBox('b');
      await pump(t, nodes: [original, fileBox('c', at: const Bounds(344, 40, 280, 64))]);
      await settle(t);
      await import(t, 'copy-1');
      expect(boxes(), hasLength(3));
      expect(c.page.node('b')!.toRaw().text, original.toRaw().text, reason: 'the original is untouched');
      final added = boxes().last;
      final ref = (data(added)! as FileData).ref;
      expect(ref.hash, contentHash(edit));
      expect(ref.name, 'Plan.pdf');
      expect(s.folder[ref.file], edit);
      expect(s.folder[file], pdf);
      expect((added.bounds.width, added.bounds.height), (280, 64));
      expect((added.bounds.x, added.bounds.y), (344, 128), reason: 'beside the original, below the box there');
      expect(c.selectedId, added.id);
      expect(s.copyBytes, contains('copy-1'), reason: 'the working copy stays');
      expect(label, findsNothing, reason: 'its bytes are on the page now');

      c.undo();
      await settle(t);
      expect(boxes(), hasLength(2));
      expect(label, findsOneWidget);
      c.redo();
      await settle(t);
      expect(boxes(), hasLength(3));
      expect(label, findsNothing);
    });

    testWidgets('an edit of an embedded file is imported embedded', (t) async {
      s.storage = AttachmentStorage.embedded;
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b', ref: AttachmentRef(name: 'Plan.pdf', size: pdf.length, hash: contentHash(pdf), bytes: pdf))]);
      await settle(t);
      await import(t, 'copy-1');
      expect([for (final f in files()) f.ref.bytes], [pdf, edit]);
    });

    testWidgets('the original deleted or changed while the copy is read: nothing is added, and the user is told', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      s.duringSnapshot = () => c.delete('b');
      await import(t, 'copy-1');
      expect(boxes(), isEmpty);
      expect(s.folder.keys, [file], reason: 'the edit was not stored either');
      expect(s.notices.single, contains('was kept'));
    });

    testWidgets('a copy that changed after it was listed is not imported', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      s.copyBytes['copy-1'] = edit2;
      await import(t, 'copy-1');
      expect(boxes(), hasLength(1));
      expect(s.notices.single, contains('was not imported'));
      expect(s.snapshots, 1, reason: 'read once');
    });

    testWidgets('a store that can\'t keep the edit adds no box', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      s.failPut = true;
      await import(t, 'copy-1');
      expect(boxes(), hasLength(1));
      expect(s.notices.single, contains('It was kept'));
      expect(label, findsOneWidget);
    });

    testWidgets('a picture for an export has no copies line and looks at none', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      final data = FileData(
        ref: AttachmentRef(name: 'Plan.pdf', size: pdf.length, hash: contentHash(pdf), file: file),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => const FileModule().hostBuild(
                context,
                BoxBinding(
                  boxId: 'b',
                  data: data,
                  bounds: const Rect.fromLTWH(0, 0, 280, 64),
                  readOnly: true,
                  autoHeight: false,
                  autofocus: false,
                  commit: (_) => fail('an offscreen view never commits'),
                  requestBounds: (_) {},
                  attachments: s,
                  offscreen: true,
                ),
              ),
            ),
          ),
        ),
      );
      await settle(t);
      expect(find.byKey(const ValueKey('file-box-size')), findsOneWidget);
      expect(label, findsNothing);
      expect(s.looks, 0);
    });

    testWidgets('a read-only page lists the copies without an import', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b')], readOnly: true);
      await settle(t);
      await tapLine(t, label);
      expect(find.byKey(const ValueKey('edited-copy-copy-1')), findsOneWidget);
      expect(find.text('Import as new version'), findsNothing);
    });

    testWidgets('a renamed file keeps its copies, listed and imported under the name each was opened with', (t) async {
      s
        ..plantEdit('b', contentHash(pdf), 'copy-1', edit, name: 'Draft.pdf')
        ..plantEdit('b', contentHash(pdf), 'copy-2', edit2, name: 'Plan.pdf');
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      final f = files().single;
      c.commit('b', f.copyWith(ref: AttachmentRef(name: 'Final.pdf', size: f.ref.size, hash: f.ref.hash, file: f.ref.file)));
      final looks = s.looks;
      c.select('b');
      await t.pump();
      expect(find.text('Final.pdf'), findsOneWidget);
      expect(says('2 edited copies, not imported'), findsOneWidget);
      expect(s.looks, looks, reason: 'the same copies: the line never goes away for a new look');
      await settle(t);
      await tapLine(t, label);
      for (final (id, name) in [('copy-1', 'Draft.pdf'), ('copy-2', 'Plan.pdf')]) {
        expect(
          find.descendant(of: find.byKey(ValueKey('edited-copy-$id')), matching: find.text(name)),
          findsOneWidget,
        );
      }
      await t.tap(find.byKey(const ValueKey('edited-copies-close')));
      await t.pumpAndSettle();
      await import(t, 'copy-1');
      expect([for (final f in files()) f.ref.name], ['Final.pdf', 'Draft.pdf']);
    });

    testWidgets('delete and undo, moving to embedded, and switching the type off keep the copies', (t) async {
      s.plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      c.delete('b');
      await settle(t);
      expect(label, findsNothing);
      c.undo();
      await settle(t);
      expect(label, findsOneWidget);

      await t.runAsync(() => convertPageAttachments(c, s, AttachmentStorage.embedded));
      await settle(t);
      expect(files().single.ref.isEmbedded, isTrue);
      expect(label, findsOneWidget);

      c.modules.setEnabled(FileCodec.id, false);
      await showAgain(t);
      await settle(t);
      expect(label, findsNothing);
      c.modules.setEnabled(FileCodec.id, true);
      await showAgain(t);
      await settle(t);
      expect(label, findsOneWidget);
      expect(s.copyBytes['copy-1'], edit);
    });

    testWidgets('a copy that can\'t be judged says so and Retry looks again; a deleted one is missing', (t) async {
      s.failLook = const FileSystemException('locked');
      await pump(t, nodes: [fileBox('b')]);
      await settle(t);
      expect(find.text('Checking copy…'), findsOneWidget);
      s
        ..failLook = null
        ..plantEdit('b', contentHash(pdf), 'copy-1', edit);
      await tapLine(t, find.byKey(const ValueKey('copy-retry')));
      expect(says('1 edited copy, not imported'), findsOneWidget);
      s.found[('b', contentHash(pdf))] = [const CopyEdit(id: 'copy-1', state: CopyState.missing)];
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(t);
      expect(find.text('Copy missing'), findsOneWidget, reason: 'coming back to the window looks again');
    });
  });
}
