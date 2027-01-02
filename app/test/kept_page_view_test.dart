// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Text kept in recovery can be read while its folder is away (0317): the line in
// the sidebar opens a picture of the page that writes nothing and closes when the
// folder is back.

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/kept_page_view.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/open_files.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/png_builder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/settle_saves.dart';
import 'support/trouble_world.dart';

BoxRecord noteBox(String id, String text, {Bounds at = const Bounds(40, 40, 320, 60), String? link}) {
  const codec = NoteCodec();
  final data = codec.decode({
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {
                'insert': text,
                if (link != null) 'attributes': {'href': link},
              },
            ],
          },
        },
      ],
    },
  }, 1);
  return BoxRecord.create(
    id: id,
    typeId: codec.typeId,
    dataVersion: codec.dataVersion,
    bounds: at,
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r-$id',
  );
}

BoxRecord boxOf<T>(BoxCodec<T> codec, String id, T data, Bounds at) => BoxRecord.create(
  id: id,
  typeId: codec.typeId,
  dataVersion: codec.dataVersion,
  bounds: at,
  data: RawJson.encode(codec.encode(data)),
  snapshotText: codec.snapshotText(data),
  rev: 'r-$id',
);

BoxRecord encryptedBox(String id) => boxOf(
  const EncryptedCodec(),
  id,
  EncryptedBoxData.create(
    scope: appScope,
    kdf: KdfParams.create(salt: List.filled(16, 1), memory: 47104, iterations: 1),
    kid: b64(List.filled(16, 1)),
    wrap: SealedField.create(nonce: List.filled(24, 1), cipherTextAndTag: List.filled(48, 1)),
  ),
  const Bounds(40, 200, 360, 120),
);

void main() {
  // The app's own font: the test font's letters are twice as wide.
  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      inter.addFont(rootBundle.load('assets/fonts/Inter/Inter-$weight.ttf'));
    }
    await inter.load();
  });

  late TroubleWorld w;
  late Notebook nb;
  late List<String> pages;
  late RecoveryStore rec;
  // Not beside where it was: there the binder would follow its renamed folder.
  String away() => '${w.root.path}/elsewhere/away';

  // Puts [boxes] on one binder page each, takes the folder away, quits, does
  // [between] and starts again without the folder.
  Future<void> restartWithout(
    WidgetTester t,
    Map<String, List<BoxRecord>> boxes, {
    Future<void> Function()? between,
    bool standalone = false,
  }) => t.runAsync(() async {
    w = TroubleWorld();
    await w.init();
    final first = w.make();
    await first.load();
    if (standalone) {
      await first.addStandaloneFolder(w.other.path);
    } else {
      await first.addBinder(w.other.path);
    }
    pages = [];
    for (final title in boxes.keys) {
      final id = standalone
          ? await first.createPage(folderPath: w.other.path)
          : await first.createPage(binderPath: first.binders.single.path);
      await first.rename(id, title);
      pages.add(id);
    }
    await first.flush();
    final all = [for (final id in pages) readPage(w.pageFile(id, w.other).readAsStringSync())];
    w.crash(first);
    await Directory(away()).parent.create();
    await w.other.rename(away());
    // As a save that found no folder keeps them.
    rec = RecoveryStore(w.rec);
    for (final (i, page) in all.indexed) {
      var next = page;
      for (final b in boxes.values.elementAt(i)) {
        next = next.insertNode(b);
      }
      await rec.write(
        folder: w.other.path,
        page: next,
        baseText: writePage(page),
        time: DateTime.utc(2026, 10, 1, 12, i),
      );
    }
    await between?.call();
    nb = w.make();
    await nb.load();
    rec = nb.recoveryStoreForTest!;
  });

  Future<void> settle(WidgetTester t, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(20));
    }
  }

  Future<void> show(
    WidgetTester t, {
    Size size = const Size(1200, 800),
    Brightness brightness = Brightness.light,
    double scale = 1,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(
      MaterialApp(
        theme: buildNotedTheme(brightness, touch: false),
        localizationsDelegates: const [...noteLocalizationsDelegates, DefaultMaterialLocalizations.delegate],
        home: Home(notebook: nb),
      ),
    );
    await settle(t);
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(w.dispose);
  }

  final view = find.byType(KeptPageView);
  final line = find.textContaining('Changes to ');
  Finder inView(Finder f) => find.descendant(of: view, matching: f);
  String? noteText(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('kept-page-note'))).data;
  Finder shows(String text) => inView(find.textContaining(text, findRichText: true));

  Future<void> openLine(WidgetTester t) async {
    await t.tap(line);
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('kept-page-close')));
    await settle(t);
    expect(view, findsNothing);
  }

  // What the system clipboard got.
  List<String> clipboard(WidgetTester t) {
    final got = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') got.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    return got;
  }

  // The bytes and dates of everything under [d].
  Map<String, String> filesOf(Directory d) => {
    for (final f in d.listSync(recursive: true, followLinks: false))
      f.path: f is File
          ? '${f.statSync().modified.microsecondsSinceEpoch} ${contentHash(f.readAsBytesSync())}'
          : '${f.statSync().modified.microsecondsSinceEpoch}',
  };

  testWidgets('1 after a restart without the folder, the line opens the one page kept', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
    });
    await show(t);
    expect(view, findsNothing);
    await openLine(t);
    expect(view, findsOneWidget);
    expect(t.widget<Text>(find.byKey(const ValueKey('kept-page-title'))).data, 'Trip');
    expect(inView(find.text('This is what this device kept. It is saved when the folder is back.')), findsOneWidget);
    expect(shows('pack the tent'), findsWidgets);
    // Nothing that acts: no toolbar, and the page takes no change.
    expect(inView(find.byType(CommandToolbar)), findsNothing);
    expect(t.widget<PageCanvas>(inView(find.byType(PageCanvas))).controller.readOnly, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(view, findsNothing, reason: 'Escape closes it');
    await end(t);
  });

  testWidgets('2 with two pages kept a list of titles comes first', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
      'Food': [noteBox('n2', 'buy the rice')],
    });
    await show(t);
    await openLine(t);
    expect(view, findsNothing);
    final list = find.byKey(const ValueKey('kept-page-list'));
    expect(find.descendant(of: list, matching: find.text('Trip')), findsOneWidget);
    await t.tap(find.descendant(of: list, matching: find.text('Food')));
    await settle(t);
    expect(list, findsNothing);
    expect(shows('buy the rice'), findsWidgets);
    expect(shows('pack the tent'), findsNothing);
    await close(t);
    await end(t);
  });

  testWidgets('3 two entries of one page are shown as one', (t) async {
    await restartWithout(
      t,
      {
        'Trip': [noteBox('n1', 'pack the tent')],
      },
      between: () async {
        final e = (await rec.list()).entries.single;
        final base = readPage(e.baseText!);
        await rec.write(
          folder: e.folder,
          page: base.insertNode(noteBox('n2', 'buy the rice', at: const Bounds(40, 200, 320, 60))),
          baseText: e.baseText,
          time: e.time.add(const Duration(minutes: 5)),
          freshSlot: true,
        );
      },
    );
    expect(rec.indexEntries, hasLength(2));
    await show(t);
    expect(find.textContaining('Changes to 1 page kept'), findsOneWidget);
    await openLine(t);
    expect(shows('pack the tent'), findsWidgets);
    expect(shows('buy the rice'), findsWidgets);
    expect(find.byKey(const ValueKey('kept-page-versions')), findsNothing, reason: 'no box has two versions');
    await close(t);
    await end(t);
  });

  // The text of a note, from its first to its last letter.
  Future<void> dragOver(WidgetTester t, String text, PointerDeviceKind kind) async {
    final r = t.getRect(shows(text).first);
    final g = await t.startGesture(r.centerLeft + const Offset(1, 0), kind: kind);
    await t.pump(const Duration(milliseconds: 50));
    for (final x in [0.3, 0.6, 1.0]) {
      await g.moveTo(Offset(r.left + r.width * x - 1, r.center.dy));
      await t.pump(const Duration(milliseconds: 50));
    }
    await g.up();
    await settle(t, 3);
  }

  testWidgets('4 text is selected with the mouse and copied with the keyboard', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'tent'), noteBox('n2', 'rice', at: const Bounds(40, 200, 320, 60))],
    });
    await show(t);
    final got = clipboard(t);
    await openLine(t);
    await dragOver(t, 'tent', PointerDeviceKind.mouse);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t, 2);
    expect(got, ['tent']);
    await close(t);
    await end(t);
  });

  testWidgets('5 text is selected with a finger and copied with the button, or all of it', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent and the rope'), noteBox('n2', 'rice', at: const Bounds(40, 200, 320, 60))],
    });
    await show(t);
    final got = clipboard(t);
    await openLine(t);
    final copy = find.byKey(const ValueKey('kept-page-copy'));
    await t.tap(copy);
    await settle(t, 2);
    expect(got, ['Trip\npack the tent and the rope\nrice'], reason: 'nothing selected: the whole page');
    await dragOver(t, 'pack the tent and the rope', PointerDeviceKind.touch);
    await t.tap(copy, kind: PointerDeviceKind.touch);
    await settle(t, 2);
    expect(got.last, 'pack the tent and the rope');
    await close(t);
    await end(t);
  });

  testWidgets('6 an encrypted box shows its saved snapshot, with no way to unlock it', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent'), encryptedBox('e1')],
    });
    await show(t);
    final got = clipboard(t);
    await openLine(t);
    final box = readPage(rec.indexEntries.single.pageText).node('e1')! as BoxRecord;
    expect(shows('nlock'), findsNothing);
    final snapshot = inView(find.byType(UnsupportedBoxView));
    expect(t.widget<UnsupportedBoxView>(snapshot).text, box.snapshotText);
    expect(t.widget<UnsupportedBoxView>(snapshot).label, 'Encrypted');
    final canvas = t.state<PageCanvasState>(inView(find.byType(PageCanvas)));
    expect(canvas.commands[EncryptedCommands.insert]?.enabled ?? false, isFalse);
    expect(canvas.commands[EncryptedCommands.lockAll], isNull);
    expect(canvas.controller.modules.moduleFor(encryptedBoxTypeId), isNull);
    await t.tap(snapshot);
    await settle(t, 2);
    expect(find.byType(AlertDialog), findsNothing);
    await t.tap(find.byKey(const ValueKey('kept-page-copy')));
    await settle(t, 2);
    expect(got.single, contains(box.snapshotText));
    expect(got.single, isNot(contains('cipher')));
    await close(t);
    await end(t);
  });

  testWidgets('7 the AI, flow and map modules are not the app\'s own, and a type the page disallows shows its snapshot', (t) async {
    const codec = AiCodec();
    await restartWithout(t, {
      'Trip': [boxOf(codec, 'a1', codec.create(), const Bounds(40, 40, 360, 160)), noteBox('n1', 'tent', at: const Bounds(40, 260, 320, 60))],
      'Off': [boxOf(codec, 'a2', codec.create(), const Bounds(40, 40, 360, 160))],
    }, between: () async {
      final e = (await rec.list()).entries.firstWhere((e) => e.page.meta.title == 'Off');
      await rec.write(
        folder: e.folder,
        page: e.page.withMeta(e.page.meta.withBoxType(aiBoxTypeId, false)),
        baseText: e.baseText,
        time: e.time.add(const Duration(minutes: 5)),
      );
    });
    await show(t);
    for (final (title, off) in [('Trip', false), ('Off', true)]) {
      await openLine(t);
      await t.tap(find.descendant(of: find.byKey(const ValueKey('kept-page-list')), matching: find.text(title)));
      await settle(t);
      expect(inView(find.byKey(const ValueKey('ai-box-label'))), off ? findsNothing : findsOneWidget);
      expect(inView(find.byType(UnsupportedBoxView)), off ? findsOneWidget : findsNothing);
      expect(inView(find.byKey(const ValueKey('ai-box-connections'))), findsNothing);
      expect(inView(find.byKey(const ValueKey('ai-box-connect'))), findsNothing);
      if (!off) {
        final m = t.widget<PageCanvas>(inView(find.byType(PageCanvas))).controller.modules.moduleFor(aiBoxTypeId);
        expect((m! as AiModule).access, isA<NoAiBoxAccess>());
        expect(m, isNot(same(nb.modules.moduleFor(aiBoxTypeId))), reason: 'not the one with the connections');
        final modules = t.widget<PageCanvas>(inView(find.byType(PageCanvas))).controller.modules;
        for (final (id, what) in [(const FlowCodec().typeId, 'proposals')]) {
          expect(nb.modules.moduleFor(id), isNotNull);
          expect(modules.moduleFor(id), isNot(same(nb.modules.moduleFor(id))), reason: 'not the one with the $what');
        }
      }
      await close(t);
    }
    await end(t);
  });

  testWidgets('8 opening, scrolling, copying and closing write nothing and start nothing', (t) async {
    // Larger than an image box shows, so a copy to show would go in the cache.
    final png = buildPng(displayCopyMaxSide + 40, 20);
    final name = attachmentFileName(contentHash(png), 'png');
    const images = ImageCodec();
    await restartWithout(t, {
      'Trip': [
        noteBox('n1', 'pack the tent'),
        boxOf<ImageData?>(
          images,
          'i1',
          ImageData(
            ref: AttachmentRef(name: 'map.png', size: png.length, hash: contentHash(png), file: name),
            width: displayCopyMaxSide + 40,
            height: 20,
          ),
          const Bounds(40, 200, 400, 40),
        ),
        boxOf<ImageData?>(
          images,
          'i2',
          ImageData(
            ref: AttachmentRef(name: 'gone.png', size: 9, hash: '0' * 64, file: attachmentFileName('0' * 64, 'png')),
            width: 40,
            height: 20,
          ),
          const Bounds(40, 300, 400, 200),
        ),
        boxOf<ImageData?>(
          images,
          'i3',
          ImageData(
            ref: AttachmentRef(name: 'bad.png', size: 4, hash: '1' * 64, file: attachmentFileName('1' * 64, 'png')),
            width: 40,
            height: 20,
          ),
          const Bounds(500, 300, 400, 200),
        ),
      ],
    }, between: () async {
      final d = await Directory('${w.rec.path}/${assetsFolderName(pages.single)}').create(recursive: true);
      await File('${d.path}/$name').writeAsBytes(png);
      // Damaged: another page's canvas would set it aside.
      await File('${d.path}/${attachmentFileName('1' * 64, 'png')}').writeAsBytes([1, 2, 3, 4]);
    });
    await show(t);
    await t.runAsync(() => realIoUntil(() => nb.inFlightForTest == null, 'the notebook to be idle'));
    final before = filesOf(w.root);
    final revision = rec.revision;
    final (current, page, preview, trouble) = (nb.current, nb.current?.page, nb.currentId, nb.trouble.kind);
    var told = 0;
    void count() => told++;
    nb.addListener(count);
    final got = clipboard(t);
    String? running;
    void look() => running ??= nb.inFlightForTest;

    await openLine(t);
    look();
    expect(shows('pack the tent'), findsWidgets);
    for (var i = 0; i < 50 && inView(find.byType(Image)).evaluate().isEmpty; i++) {
      await settle(t, 1);
    }
    await settle(t, 6);
    expect(inView(find.byType(Image)), findsOneWidget, reason: 'the kept image is shown');
    expect(shows('Available when the folder is back'), findsWidgets, reason: 'the others say what they wait for');
    final canvas = t.getCenter(inView(find.byType(PageCanvas)));
    await t.sendEventToBinding(PointerScrollEvent(position: canvas, scrollDelta: const Offset(0, 80)));
    await settle(t, 2);
    look();
    await t.tap(find.byKey(const ValueKey('kept-page-copy')));
    await settle(t, 2);
    expect(got, hasLength(1));
    look();
    await close(t);
    look();

    nb.removeListener(count);
    expect(filesOf(w.root), before);
    expect(rec.revision, revision, reason: 'no recovery job');
    expect(running, isNull, reason: 'no job, replay or busy mark');
    expect(told, 0, reason: 'the notebook has nothing to tell');
    expect((nb.current, nb.current?.page, nb.currentId, nb.trouble.kind), (current, page, preview, trouble));
    await end(t);
  });

  testWidgets('9 the folder comes back: the page is on screen and its text lands once', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
    });
    await show(t);
    await openLine(t);
    expect(view, findsOneWidget);
    expect(nb.currentId, isNot(pages.single));
    await t.runAsync(() => Directory(away()).rename(w.other.path));
    await t.runAsync(() => nb.checkFolders());
    await settle(t, 12);
    expect(view, findsNothing);
    expect(nb.currentId, pages.single);
    expect(find.textContaining('pack the tent', findRichText: true), findsWidgets);
    final file = readPage(w.pageFile(pages.single, w.other).readAsStringSync());
    expect([for (final n in file.nodes.whereType<BoxRecord>()) n.snapshotText], ['pack the tent']);
    expect(w.recFiles(), isEmpty);
    await end(t);
  });

  testWidgets('10 it closes when the kept changes are discarded elsewhere, and nothing opens', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
    });
    await show(t);
    final open = nb.currentId;
    await openLine(t);
    expect(view, findsOneWidget);
    await t.runAsync(() => rec.delete(rec.indexEntries.single));
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    nb.notifyListeners();
    await settle(t);
    expect(view, findsNothing);
    expect(nb.currentId, open);
    await end(t);
  });

  testWidgets('11 it closes, and so does the list, when the binder leaves the sidebar', (t) async {
    for (final two in [false, true]) {
      await restartWithout(t, {
        'Trip': [noteBox('n1', 'pack the tent')],
        if (two) 'Food': [noteBox('n2', 'buy the rice')],
      });
      nb.questioner = (_, _) async => true;
      await show(t);
      await openLine(t);
      final shown = two ? find.byKey(const ValueKey('kept-page-list')) : view;
      expect(shown, findsOneWidget);
      await t.runAsync(() => nb.removeBinder(nb.binders.single.path));
      await settle(t);
      expect(shown, findsNothing);
      expect(w.recFiles(), hasLength(two ? 2 : 1));
      await end(t);
    }
  });

  testWidgets('12 a damaged entry is not offered', (t) async {
    await restartWithout(
      t,
      {
        'Trip': [noteBox('n1', 'pack the tent')],
        'Food': [noteBox('n2', 'buy the rice')],
      },
      between: () async {
        final e = (await rec.list()).entries.firstWhere((e) => e.page.meta.title == 'Food');
        final text = await e.file.readAsString();
        await e.file.writeAsString(text.substring(0, text.length ~/ 2));
      },
    );
    await show(t);
    expect(find.textContaining('Changes to 1 page kept'), findsOneWidget);
    await openLine(t);
    expect(shows('pack the tent'), findsWidgets, reason: 'the one page left opens at once');
    await close(t);
    await end(t);
  });

  testWidgets('13 a standalone folder that is away has the line too', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
    }, standalone: true);
    await show(t);
    expect(find.byKey(ValueKey('folder-kept-${nb.standaloneFolders.single.path}')), findsOneWidget);
    await openLine(t);
    expect(shows('pack the tent'), findsWidgets);
    await t.runAsync(() async {
      await Directory(away()).rename(w.other.path);
      await nb.checkFolders();
    });
    await settle(t, 12);
    expect(view, findsNothing);
    expect(nb.currentId, pages.single);
    await end(t);
  });

  testWidgets('14 a link to a page opens nothing under it, and says why', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'to the other page', link: notedPageLink('abcdef0123456789'))],
    });
    await show(t);
    final open = nb.currentId;
    final other = notedPageLink(nb.currentId!);
    await openLine(t);
    expect(notedLinkHost, isNotNull);
    // One click shows the address, and its Open link opens it (0267).
    await t.tap(shows('to the other page').first);
    await t.pump(kDoubleTapTimeout);
    await settle(t, 2);
    await t.tap(find.byKey(const ValueKey('link-open')));
    await settle(t, 2);
    expect(shows('Close this view to open links to pages.'), findsOneWidget);
    expect(await openNotedLink(other), isTrue);
    expect(nb.currentId, open);
    await close(t);
    expect(KeptPageView.refusesLinks(), isFalse);
    await end(t);
  });

  BoxRecord missingImage(String id, Bounds at) => boxOf<ImageData?>(
    const ImageCodec(),
    id,
    ImageData(
      ref: AttachmentRef(name: 'gone.png', size: 9, hash: '0' * 64, file: attachmentFileName('0' * 64, 'png')),
      width: 40,
      height: 20,
    ),
    at,
  );

  testWidgets('16 a held binder with its page on screen: the line opens the text, and the page takes its place again', (t) async {
    late String path;
    late String good;
    await t.runAsync(() async {
      w = TroubleWorld();
      await w.init();
      nb = w.make();
      await nb.load();
      path = (await nb.addBinder(w.other.path)).path;
      pages = [await nb.createPage(binderPath: path)];
      await nb.flush();
      nb.current!.insertBox(noteBox('n1', 'pack the tent'));
      nb.current!.insertBox(missingImage('i1', const Bounds(40, 200, 400, 120)));
      final file = File('${w.other.path}/noted-binder.json');
      good = await file.readAsString();
      await file.writeAsString('{broken');
      await nb.checkBinderFile(file.path);
      await nb.flush();
    });
    rec = nb.recoveryStoreForTest!;
    expect(nb.binders.single.hold, BinderHold.damaged);
    await show(t);
    await openLine(t);
    await settle(t);
    expect(view, findsOneWidget, reason: 'the page is listed, but its binder is held');
    expect(noteText(t), 'This is what this device kept. It is saved when the binder can be used again.');
    expect(shows('Still syncing'), findsOneWidget, reason: 'the folder is there: the image may still arrive');
    expect(shows('pack the tent'), findsWidgets);
    await t.runAsync(() async {
      final file = File('${w.other.path}/noted-binder.json');
      await file.writeAsString(good);
      await nb.checkBinderFile(file.path);
      await realIoUntil(() => rec.indexEntries.isEmpty, 'the kept text to land');
    });
    await settle(t, 12);
    expect(view, findsNothing);
    expect(nb.currentId, pages.single);
    expect(boxCount(readPage(w.pageFile(pages.single, w.other).readAsStringSync())), 2);
    await end(t);
  });

  // Files dropped on the middle of the window, as the platform side tells it.
  Future<void> dropFile(WidgetTester t) async {
    final f = File('${w.root.path}/dropped.png');
    await t.runAsync(() => f.writeAsBytes(buildPng(20, 20)));
    Future<void> send(String method, Object arguments) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'desktop_drop',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
      (_) {},
    );
    await send('entered', <double>[700, 500]);
    await send('performOperation', <String>[f.path]);
    await settle(t, 15);
  }

  testWidgets('17 a file dropped over the list or the kept page is not put on the page under it', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
      'Food': [noteBox('n2', 'buy the rice')],
    });
    await show(t);
    int boxes() => boxCount(nb.current!.page);
    final before = boxes();
    await openLine(t);
    final list = find.byKey(const ValueKey('kept-page-list'));
    expect(list, findsOneWidget);
    await dropFile(t);
    expect(boxes(), before, reason: 'over the list');
    await t.tap(find.descendant(of: list, matching: find.text('Trip')));
    await settle(t);
    expect(view, findsOneWidget);
    await dropFile(t);
    expect(boxes(), before, reason: 'over the kept page');
    await close(t);
    await dropFile(t);
    for (var i = 0; i < 100 && boxes() == before; i++) {
      await settle(t, 1);
    }
    expect(boxes(), before + 1, reason: 'the page takes drops again, and took none before');
    await end(t);
  });

  testWidgets('18 a missing image or file waits for the folder, and a kept file is not opened', (t) async {
    final bytes = [1, 2, 3, 4];
    final name = attachmentFileName(contentHash(bytes), 'txt');
    const files = FileCodec();
    await restartWithout(t, {
      'Trip': [
        missingImage('i1', const Bounds(40, 40, 400, 120)),
        boxOf<FileData?>(
          files,
          'f1',
          FileData(ref: AttachmentRef(name: 'gone.txt', size: 9, hash: '2' * 64, file: attachmentFileName('2' * 64, 'txt'))),
          const Bounds(40, 200, 400, 64),
        ),
        boxOf<FileData?>(
          files,
          'f2',
          FileData(ref: AttachmentRef(name: 'list.txt', size: 4, hash: contentHash(bytes), file: name)),
          const Bounds(40, 300, 400, 64),
        ),
      ],
    }, between: () async {
      final d = await Directory('${w.rec.path}/${assetsFolderName(pages.single)}').create(recursive: true);
      await File('${d.path}/$name').writeAsBytes(bytes);
    });
    await show(t);
    await openLine(t);
    expect(shows('Available when the folder is back'), findsNWidgets(2));
    expect(shows('syncing'), findsNothing);
    final before = filesOf(w.root);
    await t.tap(shows('list.txt'));
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(shows('list.txt'));
    // The file is checked first.
    final notice = shows('Files can be opened when the page is back.');
    for (var i = 0; i < 50 && notice.evaluate().isEmpty; i++) {
      await settle(t, 1);
    }
    expect(notice, findsOneWidget);
    expect(filesOf(w.root), before);
    await close(t);
    await end(t);
  });

  testWidgets('19 in a pull-only binder nothing says the text is saved later', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
    });
    await t.runAsync(() async {
      w.crash(nb);
      nb = Notebook(
        PageStore(w.pages),
        buildModules(),
        bindersFile: w.settings,
        recoveryDirectory: w.rec,
        folderCheckInterval: Duration.zero,
        readOnlyRoots: [w.other.path],
      );
      w.opened.add(nb);
      await nb.load();
    });
    await show(t);
    await openLine(t);
    expect(noteText(t), 'This is what this device kept.');
    await close(t);
    await end(t);
  });

  testWidgets('20 a title that is cut is a tooltip, in the list and over the page', (t) async {
    final long = List.filled(30, 'a very long title').join(' ');
    await restartWithout(t, {
      long: [noteBox('n1', 'pack the tent')],
      'Food': [noteBox('n2', 'buy the rice')],
    });
    await show(t);
    await openLine(t);
    final list = find.byKey(const ValueKey('kept-page-list'));
    expect(find.descendant(of: list, matching: find.byTooltip(long)), findsOneWidget);
    expect(find.descendant(of: list, matching: find.byTooltip('Food')), findsNothing, reason: 'it is all there');
    await t.tap(find.descendant(of: list, matching: find.text(long)));
    await settle(t);
    expect(inView(find.byTooltip(long)), findsOneWidget);
    await close(t);
    await end(t);
  });

  // A page file as another program hands it over, and the ids that were current
  // while it was opened.
  Future<List<String?>> openOutside(WidgetTester t, String path, {void Function(String)? notify}) async {
    final seen = <String?>[nb.currentId];
    void look() {
      if (nb.currentId != seen.last) seen.add(nb.currentId);
    }

    nb.addListener(look);
    final service = OpenFileService(nb)..notify = notify;
    var done = false;
    unawaited(service.open(path).whenComplete(() => done = true));
    for (var i = 0; i < 100 && !done; i++) {
      await settle(t, 1);
    }
    expect(done, isTrue);
    await settle(t, 8);
    nb.removeListener(look);
    return seen;
  }

  Future<File> outsidePage(WidgetTester t) async {
    final page = NotedPage.create(PageMeta.create(id: 'aaaabbbbccccdddd', title: 'From outside', order: 0));
    final d = Directory('${w.root.path}/extra');
    final f = File('${d.path}/${page.id}.canvas');
    await t.runAsync(() async {
      await d.create();
      await f.writeAsString(writePage(page));
    });
    return f;
  }

  testWidgets('21 a page file opened from outside is seen: the list or the view over it closes', (t) async {
    for (final overList in [true, false]) {
      await restartWithout(t, {
        'Trip': [noteBox('n1', 'pack the tent')],
        if (overList) 'Food': [noteBox('n2', 'buy the rice')],
      });
      await show(t);
      final before = nb.currentId;
      await openLine(t);
      final shown = overList ? find.byKey(const ValueKey('kept-page-list')) : view;
      expect(shown, findsOneWidget);
      final f = await outsidePage(t);
      expect(await openOutside(t, f.path), [before, 'aaaabbbbccccdddd']);
      expect(shown, findsNothing, reason: overList ? 'the list' : 'the view');
      expect(view, findsNothing);
      await end(t);
    }
  });

  testWidgets('22 a page of the folder that is back, opened from outside, is not followed by the kept one', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
      'Food': [noteBox('n2', 'buy the rice')],
    });
    await show(t);
    await openLine(t);
    await t.tap(find.descendant(of: find.byKey(const ValueKey('kept-page-list')), matching: find.text('Trip')));
    await settle(t);
    expect(view, findsOneWidget);
    // Just seen to be back: no frame has shown it yet.
    await t.runAsync(() async {
      await Directory(away()).rename(w.other.path);
      await nb.checkFolders();
    });
    expect(view, findsOneWidget);
    // The open takes a while (a save under way): the kept page must not open after it.
    final slow = Completer<void>();
    unawaited(
      KeptPageView.openFromOutside(() async {
        final opening = nb.open(pages.last);
        await slow.future;
        await opening;
      }),
    );
    await settle(t, 8);
    slow.complete();
    await settle(t, 8);
    expect(nb.currentId, pages.last);
    expect(view, findsNothing);
    await end(t);
  });

  testWidgets('23 a file from outside that can\'t be opened: the view stays and says so', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
    });
    await show(t);
    await openLine(t);
    final told = <String>[];
    final seen = await openOutside(t, '${w.root.path}/none.canvas', notify: told.add);
    expect(seen, hasLength(1));
    expect(view, findsOneWidget);
    expect(shows("Noted can't find the file none.canvas."), findsOneWidget);
    expect(told, isEmpty, reason: 'not under the view as well');
    // It follows its folder again.
    await t.runAsync(() async {
      await Directory(away()).rename(w.other.path);
      await nb.checkFolders();
    });
    await settle(t, 12);
    expect(view, findsNothing);
    expect(nb.currentId, pages.single);
    await end(t);
  });

  testWidgets('24 the page under it changing or going away leaves the view open', (t) async {
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
    });
    late String other;
    await t.runAsync(() async => other = await nb.createPage());
    await show(t);
    expect(nb.currentId, other);
    await openLine(t);
    nb.current!.insertBox(noteBox('own', 'mine'));
    await settle(t);
    expect(view, findsOneWidget, reason: 'changed');
    // Saved first: a last save over the leave limit is kept, and the delete asks about it.
    await t.runAsync(() async {
      await nb.flush();
      await nb.delete(other);
    });
    await settle(t, 8);
    expect(nb.currentId, isNot(other));
    expect(view, findsOneWidget, reason: 'deleted');
    await close(t);
    await end(t);
  });

  for (final brightness in Brightness.values) {
    for (final width in [390.0, 1200.0]) {
      testWidgets('15 ${brightness.name}, $width wide: the list and the page fit at twice the text size', (t) async {
        const long = 'A long title of a page that takes more than one line in a narrow window';
        await restartWithout(t, {
          long: [noteBox('n1', 'pack the tent')],
          'Food': [noteBox('n2', 'buy the rice')],
        });
        await show(t, size: Size(width, 800), brightness: brightness, scale: 2);
        if (width < 1000) {
          t.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
          await settle(t);
        }
        await t.ensureVisible(line);
        await openLine(t);
        final list = find.byKey(const ValueKey('kept-page-list'));
        expect(t.takeException(), isNull);
        await t.tap(find.descendant(of: list, matching: find.text(long)));
        await settle(t);
        expect(t.takeException(), isNull);
        for (final key in ['kept-page-title', 'kept-page-note', 'kept-page-copy', 'kept-page-close']) {
          final r = t.getRect(find.byKey(ValueKey(key)));
          expect(r.left >= 0 && r.right <= width, isTrue, reason: '$key $r');
        }
        await close(t);
        await end(t);
      });
    }
  }

  testWidgets('25 while the folder is away nothing is asked of it: a kept image shows, another says it waits', (t) async {
    final png = buildPng(40, 20);
    final name = attachmentFileName(contentHash(png), 'png');
    await restartWithout(t, {
      'Trip': [
        boxOf<ImageData?>(
          const ImageCodec(),
          'i1',
          ImageData(
            ref: AttachmentRef(name: 'map.png', size: png.length, hash: contentHash(png), file: name),
            width: 40,
            height: 20,
          ),
          const Bounds(40, 40, 400, 200),
        ),
        missingImage('i2', const Bounds(40, 300, 400, 120)),
      ],
    }, between: () async {
      final d = await Directory('${w.rec.path}/${assetsFolderName(pages.single)}').create(recursive: true);
      await File('${d.path}/$name').writeAsBytes(png);
    });
    await show(t);
    final io = IoLog();
    // For every zone: a frame and what it starts don't run in this one.
    final before = IOOverrides.current;
    await countingIo(io, () async => IOOverrides.global = IOOverrides.current);
    try {
      await openLine(t);
      for (var i = 0; i < 50 && inView(find.byType(Image)).evaluate().isEmpty; i++) {
        await settle(t, 1);
      }
      await settle(t);
      expect(inView(find.byType(Image)), findsOneWidget, reason: 'the kept image');
      expect(shows('Available when the folder is back'), findsOneWidget);
      expect(io.blockingIn('${w.rec.path}/${assetsFolderName(pages.single)}'), isNotEmpty, reason: 'the calls are seen');
      expect(io.blockingIn(w.other.path), isEmpty);
      expect(io.ops.where((o) => pathKey(o.path).startsWith(pathKey(w.other.path))), isEmpty);
      await close(t);
    } finally {
      IOOverrides.global = before;
    }
    await end(t);
  });

  // Another entry of the one page kept, [after] the first, in which [change] gave
  // the page its boxes.
  Future<void> keepAnother(Duration after, NotedPage Function(NotedPage base) change) async {
    final e = (await rec.list()).entries.first;
    await rec.write(
      folder: e.folder,
      page: change(readPage(e.baseText!)),
      baseText: e.baseText,
      time: e.time.add(after),
      freshSlot: true,
    );
  }

  // [box] with its content of another revision.
  BoxRecord revised(BoxRecord box, String rev, {String? text}) => BoxRecord.create(
    id: box.id,
    typeId: box.typeId,
    dataVersion: box.dataVersion,
    bounds: box.bounds,
    data: box.data!,
    snapshotText: text ?? box.snapshotText,
    rev: rev,
  );

  final versions = find.byKey(const ValueKey('kept-page-versions'));

  for (final (width, scale) in [(1200.0, 1.0), (390.0, 2.0)]) {
    testWidgets('26 $width wide: two entries change one note: the view says there is another version, and Copy text has both', (t) async {
      await restartWithout(
        t,
        {
          'Trip': [noteBox('n1', 'pack the tent'), noteBox('n2', 'rice', at: const Bounds(40, 200, 320, 60))],
        },
        between: () => keepAnother(
          const Duration(minutes: 5),
          (base) => base.insertNode(revised(noteBox('n1', 'pack the rope'), 'r-newer')),
        ),
      );
      expect(rec.indexEntries, hasLength(2));
      await show(t, size: Size(width, 800), scale: scale);
      if (width < 1000) {
        t.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
        await settle(t);
      }
      final got = clipboard(t);
      await t.ensureVisible(line);
      await openLine(t);
      expect(t.takeException(), isNull);
      expect(shows('pack the rope'), findsWidgets);
      expect(shows('pack the tent'), findsNothing);
      await t.tap(find.byKey(const ValueKey('kept-page-copy')));
      await settle(t, 2);
      expect(got, ['Trip\npack the rope\nAnother kept version:\npack the tent\nrice']);
      expect(t.widget<Text>(versions).data, 'Another version of a box is also kept. Copy text includes it.');
      await close(t);
      await end(t);
    });
  }

  testWidgets('27 of an encrypted box with another version only the saved snapshots are copied', (t) async {
    final sealed = encryptedBox('e1');
    await restartWithout(
      t,
      {
        // e2 was a note in the older entry.
        'Trip': [revised(sealed, 'r-older', text: 'Older snapshot'), noteBox('e2', 'the secret text', at: const Bounds(40, 400, 360, 120))],
      },
      between: () => keepAnother(
        const Duration(minutes: 5),
        (base) => base.insertNode(sealed).insertNode(revised(encryptedBox('e2'), 'r-newer')),
      ),
    );
    await show(t);
    final got = clipboard(t);
    await openLine(t);
    final page = t.widget<PageCanvas>(inView(find.byType(PageCanvas))).controller.page;
    for (final id in ['e1', 'e2']) {
      final box = page.node(id)! as BoxRecord;
      expect((box.typeId, box.isConflicted), (encryptedBoxTypeId, true), reason: id);
    }
    await t.tap(find.byKey(const ValueKey('kept-page-copy')));
    await settle(t, 2);
    final snapshot = sealed.snapshotText;
    expect(got, ['Trip\n$snapshot\nAnother kept version:\nOlder snapshot\n$snapshot']);
    expect(t.widget<Text>(versions).data, 'Other versions of boxes are also kept. Copy text includes their text.');
    expect(shows('the secret text'), findsNothing);
    await close(t);
    await end(t);
  });

  // [box] recording [versions], each with what it records itself.
  BoxRecord recording(BoxRecord box, List<BoxRecord> versions) =>
      box.withConflicts([for (final v in versions) BoxConflict.other(node: v.toRaw(), at: 1)]);

  // What Copy text gives of a page of [boxes] kept while its folder is away, and
  // what the view says of other versions.
  Future<(String, String?)> copiedOf(WidgetTester t, List<BoxRecord> boxes) async {
    await restartWithout(t, {'Trip': boxes});
    await show(t);
    final got = clipboard(t);
    await openLine(t);
    expect(t.takeException(), isNull);
    await t.tap(find.byKey(const ValueKey('kept-page-copy')));
    await settle(t, 2);
    final said = versions.evaluate().isEmpty ? null : t.widget<Text>(versions).data;
    await close(t);
    await end(t);
    return (got.single, said);
  }

  testWidgets('28 a version recorded inside another one is counted and copied too, each once', (t) async {
    final a = noteBox('n1', 'pack the tent');
    final b = revised(noteBox('n1', 'pack the rope'), 'r-b');
    final c = revised(noteBox('n1', 'pack the lamp'), 'r-c');
    final (one, said) = await copiedOf(t, [
      recording(a, [recording(b, [c])]),
    ]);
    expect(one, 'Trip\npack the tent\nAnother kept version:\npack the rope\nAnother kept version:\npack the lamp');
    expect(said, 'Other versions of a box are also kept. Copy text includes their text.');
    // The one shown is recorded again below, and the lamp twice.
    final (again, _) = await copiedOf(t, [
      recording(a, [recording(b, [a, c]), c]),
    ]);
    expect(again, one);
    // The one shown, recorded at the top, holds the only other one.
    final (own, ownSaid) = await copiedOf(t, [
      recording(a, [recording(a, [c])]),
    ]);
    expect(own, 'Trip\npack the tent\nAnother kept version:\npack the lamp');
    expect(ownSaid, 'Another version of a box is also kept. Copy text includes it.');
  });

  test('28b what is said of other versions: one or several, of one box or of several', () {
    String? said(List<BoxRecord> boxes) {
      var page = NotedPage.create(PageMeta.create(id: 'p1', title: 'Trip', order: 1));
      for (final b in boxes) {
        page = page.insertNode(b);
      }
      return keptVersionsNote(page);
    }

    BoxRecord box(String id, List<String> others) =>
        recording(noteBox(id, 'shown'), [for (final (i, o) in others.indexed) revised(noteBox(id, o), 'r$i')]);
    expect(said([box('n1', [])]), isNull);
    expect(said([box('n1', ['a']), box('n2', [])]), 'Another version of a box is also kept. Copy text includes it.');
    expect(said([box('n1', ['shown'])]), 'Another version of a box is also kept.');
    expect(said([box('n1', ['a', 'b']), box('n2', [])]), 'Other versions of a box are also kept. Copy text includes their text.');
    expect(said([box('n1', ['shown', 'shown'])]), 'Other versions of a box are also kept.');
    expect(said([box('n1', ['a']), box('n2', ['b'])]), 'Other versions of boxes are also kept. Copy text includes their text.');
    expect(said([box('n1', ['shown']), box('n2', ['shown'])]), 'Other versions of boxes are also kept.');
  });

  testWidgets('29 a plain version is not copied when the box, or a version above it, is encrypted', (t) async {
    BoxRecord sealed(String id, String rev, String text) => revised(encryptedBox(id), rev, text: text);
    BoxRecord plain(String id, String rev, String text) => revised(noteBox(id, text), rev);
    BoxRecord marked(BoxRecord box) {
      final raw = RawJson.trusted(box.toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,'));
      return BoxRecord.tryRead(RawObject.parse(raw.text), raw)!;
    }
    final (text, said) = await copiedOf(t, [
      // Encrypted now: nothing plain, at any depth.
      recording(encryptedBox('e1'), [
        recording(sealed('e1', 'r1', 'Older snapshot'), [plain('e1', 'r2', 'secret one')]),
        recording(plain('e1', 'r3', 'secret two'), [sealed('e1', 'r4', 'Oldest snapshot')]),
      ]),
      // Plain now: nothing below the encrypted version, also two levels down.
      recording(noteBox('n1', 'shown', at: const Bounds(40, 400, 320, 60)), [
        recording(plain('n1', 'r5', 'plain above'), [
          recording(sealed('n1', 'r6', 'Snapshot within'), [
            recording(plain('n1', 'r7', 'secret three'), [plain('n1', 'r8', 'secret four')]),
          ]),
        ]),
      ]),
      // By its header, whatever its type.
      recording(noteBox('n2', 'last', at: const Bounds(40, 600, 320, 60)), [
        recording(
          marked(plain('n2', 'r9', 'Marked')),
          [plain('n2', 'r10', 'secret five')],
        ),
      ]),
    ]);
    expect(text, isNot(contains('secret')));
    final snapshot = encryptedBox('e1').snapshotText;
    expect(
      text,
      'Trip\n$snapshot\n'
      'Another kept version:\nOlder snapshot\nAnother kept version:\nOldest snapshot\n'
      'shown\nAnother kept version:\nplain above\nAnother kept version:\nSnapshot within\n'
      'last\nAnother kept version:\nMarked',
    );
    expect(said, 'Other versions of boxes are also kept. Copy text includes their text.');
  });

  testWidgets('30 versions are read to the depth merging reads, and a record that cannot be read never stops the view', (t) async {
    BoxRecord chain(int from) {
      var box = revised(noteBox('n1', 'level $from;'), 'r$from');
      for (var i = from - 1; i >= 1; i--) {
        box = recording(revised(noteBox('n1', 'level $i;'), 'r$i'), [box]);
      }
      return box;
    }

    final odd = BoxRecord.create(
      id: 'n2',
      typeId: 'x.unknown',
      dataVersion: 7,
      bounds: const Bounds(40, 400, 320, 60),
      data: RawJson.encode('?'),
      snapshotText: 'of another type',
      rev: 'r-odd',
    );
    final plain = noteBox('n2', 'rice', at: const Bounds(40, 400, 320, 60));
    BoxConflict read(String raw) => BoxConflict.tryRead(RawJson.trusted(raw))!;
    final (text, _) = await copiedOf(t, [
      recording(noteBox('n1', 'top'), [chain(recordedVersionLevels + 1)]),
      plain.withConflicts([
        read('{"node":"not a box","at":1}'),
        read('{"node":{"id":"n2","noted":{"conflicts":7}},"at":1}'),
        read('{"node":{"id":"n2","noted":{"conflicts":[{"new":1}]}},"at":1}'),
        BoxConflict.other(node: recording(odd, [revised(noteBox('n2', 'below it'), 'r-below')]).toRaw(), at: 1),
      ]),
    ]);
    expect(text, contains('level $recordedVersionLevels;'));
    expect(text, isNot(contains('level ${recordedVersionLevels + 1};')));
    expect(text, endsWith('rice\nAnother kept version:\nof another type\nAnother kept version:\nbelow it'));
  });

  // Another binder, [by], had the folder before, and has changes kept to every page of it
  // with [more] on each. The listed binder has changes to the first one alone (with [both]:
  // to every one), or ([own] false) to none.
  Future<void> others({required bool own, bool both = false, String by = 'another-binder', List<BoxRecord> more = const []}) async {
    final id = Binder.parse(File('${away()}/$binderFileName').readAsStringSync()).id;
    for (final e in (await rec.list()).entries) {
      var page = readPage(e.baseText!).insertNode(noteBox('o-${e.pageId}', 'of the other binder', at: const Bounds(40, 300, 320, 60)));
      for (final b in more) {
        page = page.insertNode(b);
      }
      await rec.transaction(
        (tx) => tx.write(folder: e.folder, page: page, baseText: e.baseText, time: DateTime.utc(2026, 11), freshSlot: true, binder: by),
      );
      if (own && (both || e.pageId == pages.first)) {
        expect(await rec.transaction((tx) => tx.markBinder(e, id)), LandedMarkOutcome.published);
      } else {
        e.file.deleteSync();
      }
    }
  }

  final ownLine = find.textContaining(RegExp(r'^Changes to \d+ pages? kept'));
  final otherLine = find.textContaining(RegExp(r'^Changes to \d+ pages? of '));

  testWidgets('31 what is kept for another binder that had the folder is not counted or shown as the listed one\'s', (t) async {
    final line = ownLine;
    Future<void> openLine(WidgetTester t) async {
      await t.tap(line);
      await settle(t);
    }

    final boxes = {
      'Trip': [noteBox('n1', 'pack the tent')],
      'Food': [noteBox('n2', 'buy the rice')],
    };
    await restartWithout(t, boxes, between: () => others(own: true));
    final got = clipboard(t);
    await show(t);
    expect(rec.indexEntries, hasLength(3), reason: 'set-up');
    expect(t.widget<Text>(line).data, contains('1 page'));
    await openLine(t);
    expect(find.byKey(const ValueKey('kept-page-list')), findsNothing);
    expect(shows('pack the tent'), findsWidgets);
    expect(shows('of the other binder'), findsNothing);
    await t.tap(find.byKey(const ValueKey('kept-page-copy')));
    await settle(t);
    expect(got.single, allOf(contains('pack the tent'), isNot(contains('of the other binder'))));
    await close(t);
    expect(rec.indexEntries, hasLength(3), reason: 'the view changes nothing');
    await end(t);

    // Nothing of its own: nothing is offered as its own.
    await restartWithout(t, boxes, between: () => others(own: false));
    await show(t);
    expect(rec.indexEntries, hasLength(2), reason: 'set-up');
    expect(line, findsNothing);
    expect(nb.keptPagesIn(w.other.path), isEmpty);
    await end(t);
  });

  for (final width in [390.0, 1200.0]) {
    for (final title in [null, 'Old plans']) {
      testWidgets('32 $width wide: what is kept for ${title ?? 'an unknown binder'} that had the folder has a line and a view of its own', (t) async {
        final plans = Binder.create(title: title ?? 'x', color: binderPalette[1]);
        final name = title == null ? 'another binder' : '"$title"';
        await restartWithout(
          t,
          {
            'Trip': [noteBox('n1', 'pack the tent')],
          },
          between: () => others(own: true, by: plans.id, more: [encryptedBox('e1')]),
        );
        if (title != null) {
          // That binder is listed from another folder. Its changes stay, as the page has some of both.
          await t.runAsync(() async {
            final d = Directory('${w.root.path}/plans')..createSync();
            File('${d.path}/$binderFileName').writeAsStringSync(plans.write());
            await nb.addBinder(d.path);
          });
        }
        await show(t, size: Size(width, 800), scale: 2);
        final got = clipboard(t);
        final kept = filesOf(w.rec);
        Future<void> drawer() async {
          if (width > 1000) return;
          t.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
          await settle(t);
        }

        await drawer();
        expect(rec.indexEntries, hasLength(2), reason: 'set-up');
        expect(ownLine, findsOneWidget);
        expect(t.widget<Text>(otherLine).data, 'Changes to 1 page of $name are kept');
        await t.ensureVisible(otherLine);
        await settle(t, 1);
        expect(t.getRect(otherLine).right <= width, isTrue);
        await t.tap(otherLine);
        await settle(t);
        expect(t.takeException(), isNull);
        expect(noteText(t), 'This is what this device kept for $name.');
        final note = t.getRect(find.byKey(const ValueKey('kept-page-note')));
        expect(note.left >= 0 && note.right <= width, isTrue, reason: '$note');
        expect(shows('of the other binder'), findsWidgets);
        expect(shows('pack the tent'), findsNothing);
        expect(t.widget<UnsupportedBoxView>(inView(find.byType(UnsupportedBoxView))).label, 'Encrypted');
        await t.tap(find.byKey(const ValueKey('kept-page-copy')));
        await settle(t, 2);
        expect(got.single, allOf(contains('of the other binder'), isNot(contains('pack the tent'))));
        await close(t);
        expect(filesOf(w.rec), kept, reason: 'the view writes nothing');
        await end(t);
      });
    }
  }

  testWidgets('33 two pages of another binder: its list has them alone, and the folder coming back doesn\'t put the listed page in the place of its own', (t) async {
    // The listed binder's page has the image, in its folder.
    final png = buildPng(40, 20);
    final name = attachmentFileName(contentHash(png), 'png');
    final image = boxOf<ImageData?>(
      const ImageCodec(),
      'i1',
      ImageData(ref: AttachmentRef(name: 'map.png', size: png.length, hash: contentHash(png), file: name), width: 40, height: 20),
      const Bounds(40, 500, 400, 120),
    );
    await restartWithout(t, {
      'Trip': [noteBox('n1', 'pack the tent')],
      'Food': [noteBox('n2', 'buy the rice')],
    }, between: () async {
      await others(own: true, more: [image]);
      final d = await Directory('${away()}/${assetsFolderName(pages.first)}').create(recursive: true);
      await File('${d.path}/$name').writeAsBytes(png);
    });
    await show(t);
    expect(t.widget<Text>(ownLine).data, contains('1 page'));
    expect(t.widget<Text>(otherLine).data, 'Changes to 2 pages of another binder are kept');
    await t.tap(otherLine);
    await settle(t);
    final list = find.byKey(const ValueKey('kept-page-list'));
    expect(find.descendant(of: list, matching: find.byType(ListTile)), findsNWidgets(2));
    await t.tap(find.descendant(of: list, matching: find.text('Trip')));
    await settle(t);
    expect(shows('of the other binder'), findsWidgets);
    expect(shows('Not kept with these changes'), findsOneWidget);
    await t.runAsync(() => Directory(away()).rename(w.other.path));
    await t.runAsync(() => nb.checkFolders());
    await settle(t, 12);
    expect(view, findsOneWidget);
    expect(shows('of the other binder'), findsWidgets);
    expect(nb.currentId, isNot(pages.first));
    final file = w.pageFile(pages.first, w.other).readAsStringSync();
    expect(file, allOf(contains('pack the tent'), isNot(contains('of the other binder'))));
    expect(w.recFiles(), hasLength(2), reason: "the other binder's stay");
    await close(t);
    // With the folder there, its files are still not taken for the other binder's.
    unawaited(showKeptPages(t.element(find.byType(Scaffold).first), nb, nb.binders.single.path, of: 'another-binder'));
    await settle(t);
    await t.tap(find.descendant(of: list, matching: find.text('Trip')));
    await settle(t, 12);
    expect(shows('of the other binder'), findsWidgets);
    expect(inView(find.byType(Image)), findsNothing);
    expect(shows('Not kept with these changes'), findsOneWidget);
    await close(t);
    await end(t);
  });

  for (final title in [null, 'Old plans']) {
    testWidgets('34 the list and the view of ${title ?? 'an unknown binder'}: whose pages they are, and a click on a kept file promises no opening', (t) async {
      final bytes = [1, 2, 3, 4];
      final name = attachmentFileName(contentHash(bytes), 'txt');
      final plans = Binder.create(title: title ?? 'x', color: binderPalette[1]);
      final file = boxOf<FileData?>(
        const FileCodec(),
        'f1',
        FileData(ref: AttachmentRef(name: 'list.txt', size: 4, hash: contentHash(bytes), file: name)),
        const Bounds(40, 500, 400, 64),
      );
      await restartWithout(t, {
        'Trip': [noteBox('n1', 'pack the tent')],
        'Food': [noteBox('n2', 'buy the rice')],
      }, between: () async {
        await others(own: true, both: true, by: plans.id, more: [file]);
        final d = await Directory('${w.rec.path}/${assetsFolderName(pages.first)}').create(recursive: true);
        await File('${d.path}/$name').writeAsBytes(bytes);
      });
      if (title != null) {
        await t.runAsync(() async {
          final d = Directory('${w.root.path}/plans')..createSync();
          File('${d.path}/$binderFileName').writeAsStringSync(plans.write());
          await nb.addBinder(d.path);
        });
      }
      await show(t);
      await t.ensureVisible(otherLine);
      await settle(t, 1);
      await t.tap(otherLine);
      await settle(t);
      final list = find.byKey(const ValueKey('kept-page-list'));
      expect(find.descendant(of: list, matching: find.text('Changes kept for ${title == null ? 'another binder' : '"$title"'}')), findsOneWidget);
      await t.tap(find.descendant(of: list, matching: find.text('Trip')));
      await settle(t);
      final before = filesOf(w.root);
      await t.tap(shows('list.txt'));
      await t.pump(const Duration(milliseconds: 50));
      await t.tap(shows('list.txt'));
      // The file is checked first.
      final notice = shows('Files can');
      for (var i = 0; i < 50 && notice.evaluate().isEmpty; i++) {
        await settle(t, 1);
      }
      expect(shows("Files can't be opened in this view."), findsOneWidget);
      expect(filesOf(w.root), before);
      await close(t);
      await end(t);
    });
  }
}
