// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/visual/setup_controls.dart';
import 'package:noted_box_report/src/visual/visual_box_view.dart';
import 'package:noted_box_report/src/visual/visual_setup.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'page_test_support.dart';

export 'package:noted_box_report/src/visual/setup_controls.dart' show setupKey;
export 'package:noted_box_report/src/visual/source_picker.dart' show chooseFileKey, sheetOfferKey;
export 'package:noted_box_report/src/visual/visual_body.dart' show visualStatusKey, visualTitleKey;
export 'package:noted_box_report/src/visual/visual_box_view.dart' show visualSetupButtonKey;
export 'package:noted_box_report/src/visual/visual_setup.dart' show visualSetupKey;

export 'page_test_support.dart';

/// The Slicer's data side, so that a page can have some.
final class _SlicerStub extends BoxModule<SlicerData> {
  const _SlicerStub();

  @override
  final BoxCodec<SlicerData> codec = const SlicerCodec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<SlicerData> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<SlicerData> box) => const SizedBox();
}

/// The files of a page: what the user picks, and what was kept.
final class PageFiles extends ChangeNotifier implements PageFolderAttachmentStore {
  List<IncomingFile> picks = [];
  final Map<String, Uint8List> folder = {};
  final List<String> notices = [];

  /// Thrown by [put].
  Exception? trouble;

  void picksText(String name, String text) => picks = [IncomingFile(name, utf8.encode(text))];

  @override
  AttachmentStorage storage = AttachmentStorage.folder;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    if (trouble case final trouble?) throw trouble;
    final hash = contentHash(bytes), name = attachmentFileName(hash, extension);
    if ((storage ?? this.storage) == AttachmentStorage.embedded) {
      return StoredAttachment(hash: hash, fileName: name, embedded: bytes);
    }
    folder[name] = bytes;
    return StoredAttachment(hash: hash, fileName: name);
  }

  @override
  Future<StoredAttachment> putInPageFolder(Uint8List bytes, {required String extension, AttachmentStorage? storage}) =>
      put(bytes, extension: extension, storage: storage);

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) async => switch (folder[fileName]) {
    final bytes? when bytes.length >= size => VerifiedAttachment(AttachmentState.ok, bytes: bytes),
    _ => const VerifiedAttachment(AttachmentState.syncing),
  };

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) async =>
      VerifiedAttachment((await readVerified(fileName, size: size)).state);

  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) => verify(fileName, size: size);

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => picks;
  @override
  Future<Uint8List?> read(String fileName) async => folder[fileName];
  @override
  bool exists(String fileName) => folder.containsKey(fileName);
  @override
  Listenable get changes => this;
  @override
  void notify(String message) => notices.add(message);
  @override
  Directory get cacheDirectory => throw UnsupportedError('No cache.');
  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}
}

/// The place of a new Visual, `v`, on the pages here.
const Bounds visualPlace = Bounds(40, 40, 480, 360);

BoxRecord placed(BoxRecord box, [Bounds at = visualPlace]) => box.withBounds(at);

/// A Sheet, out of the way.
BoxRecord sheetAt(List<List<Object?>> rows, {String id = 's', double y = 440}) =>
    placed(sheet(rows, id: id), Bounds(40, y, 480, 200));

/// A page in the real canvas, in the app's theme.
final class VisualWorld {
  VisualWorld(this.t, List<BoxRecord> boxes, {bool isReadOnly = false, this.files}) {
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final box in boxes) {
      page = page.insertNode(box);
    }
    c = CanvasController(
      page,
      ModuleRegistry()
        ..register(SheetModule(), isDefault: true)
        ..register(module)
        ..register(const _SlicerStub()),
      readOnly: isReadOnly,
    );
    addTearDown(c.dispose);
  }

  final WidgetTester t;
  final AttachmentStore? files;
  final VisualModule module = VisualModule();
  late final CanvasController c;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();

  Future<void> pump({
    Size window = const Size(1000, 700),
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
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => PageCanvas(
              key: canvas,
              controller: c,
              disallowedTypes: c.disallowedTypes,
              attachments: files,
              boxTypeName: (id) => switch (id) {
                'noted.sheet' => 'Sheet',
                'noted.visual' => 'Chart',
                _ => null,
              },
            ),
          ),
        ),
      ),
    );
    await settle();
  }

  /// Lets the readers read, answer and be shown.
  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> enter([String id = 'v']) async {
    module.showSetup(c, id);
    await settle();
  }

  BoxRecord? record([String id = 'v']) => c.page.node(id) as BoxRecord?;

  /// What the page holds.
  VisualData get saved => const VisualCodec().decode(record()!.data!.decode(), 1);
  String get snapshot => snapshotOf('v');
  String snapshotOf(String id) => record(id)!.snapshotText;

  /// The page as it is saved.
  String get text => writePage(c.page);

  Finder get box => find.byType(VisualBoxView);
  Finder get setup => find.byKey(visualSetupKey);
  Finder control(String name) => find.byKey(setupKey(name));

  /// Presses [what], once it is in view.
  Future<void> press(Finder what, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    if (find.descendant(of: setup, matching: what).evaluate().isNotEmpty) {
      await t.ensureVisible(what);
      await t.pump();
    }
    // A button is narrower than its line.
    final button = find.descendant(of: what, matching: find.byType(OutlinedButton));
    await t.tap(button.evaluate().length == 1 ? button : what, kind: kind);
    await t.pump(const Duration(milliseconds: 350));
    await settle();
  }

  /// Picks [choice] in the menu [name] of the setup.
  Future<void> choose(String name, String choice) async {
    await press(control(name));
    await t.pumpAndSettle();
    await t.tap(find.byWidgetPredicate((widget) => widget is NotedMenuItem && widget.label == choice));
    await t.pumpAndSettle();
    await settle();
  }

  /// The choices of the open or opened menu [name].
  Future<List<String>> choicesOf(String name) async {
    await press(control(name));
    await t.pumpAndSettle();
    final all = [
      for (final item in t.widgetList(find.byWidgetPredicate((widget) => widget is NotedMenuItem)))
        (item as NotedMenuItem).label,
    ];
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    return all;
  }

  Future<void> type(String name, String text) async {
    await press(control(name));
    await t.enterText(control(name), text);
    await t.pump();
  }

  Future<void> key(LogicalKeyboardKey key, {bool isControl = false, bool isShift = false}) async {
    if (isControl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (isShift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(key);
    if (isShift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (isControl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle();
  }

  /// The user edits the Sheet [id].
  Future<void> editSheet(List<List<Object?>> rows, {String id = 's'}) async {
    final next = const SheetCodec().decode(jsonDecode(jsonEncode(sheetBox(rows))), 1);
    c.editBox(id, next, undo: _Whole(c.boxes[id]!.data!));
    await settle();
  }

  /// Another device put [box] in the page.
  Future<void> takeIn(BoxRecord box) async {
    c.applyExternal(c.page.replaceNode(box), save: false);
    await settle();
  }

  /// Everything that is on the screen or read aloud.
  List<String> words() {
    final said = <String>[];
    void visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      said.addAll([data.label, data.value, data.hint, data.tooltip].where((text) => text.isNotEmpty));
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(t.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
    for (final text in t.widgetList<RichText>(find.byType(RichText))) {
      said.add(text.text.toPlainText());
    }
    return said;
  }
}

/// Puts a whole box back.
final class _Whole implements BoxEdit {
  const _Whole(this._data);

  final Object _data;

  @override
  (Object?, BoxEdit) apply(Object? data) => (_data, _Whole(data!));
}

/// Has the texts and icons of a test file in the app's fonts.
Future<void> loadUiFonts() async {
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
