// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The "Getting started" sample binder and the first-start offer of it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/getting_started.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/notebook_search.dart';
import 'package:noted/src/search_panel.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/getting_started_sample.dart';
import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';

final String _sep = Platform.pathSeparator;

/// Everything of one device, in a scratch folder.
class _Device {
  _Device(this.root);

  final Directory root;

  File get settingsFile => File('${root.path}${_sep}settings.json');
  File get bindersFile => File('${root.path}${_sep}binders.json');
  Directory get pages => Directory('${root.path}${_sep}pages');
  Directory get binders => Directory('${root.path}${_sep}binders');
  Directory get temp => Directory('${root.path}${_sep}temp');

  /// The settings as `main` reads them.
  AppSettings settings() =>
      AppSettings(settingsFile, profileMarker: bindersFile, profileData: pages, profileBinders: binders);

  Notebook notebook(AppSettings settings, {BinderStore Function(Directory)? stores}) => Notebook(
    PageStore(pages),
    buildModules(),
    saveDelay: Duration.zero,
    settings: settings,
    bindersFile: bindersFile,
    cacheDirectory: Directory('${root.path}${_sep}cache'),
    folderCheckInterval: Duration.zero,
    binderStoreFactory: stores ?? BinderStore.new,
  );
}

class _BadBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      key == gettingStartedAsset ? ByteData.sublistView(Uint8List.fromList(List.filled(64, 7))) : rootBundle.load(key);
}

// Runs [onRead] before each read of a binder file.
class _SwapStore extends BinderStore {
  _SwapStore(super.directory, this.onRead);

  final void Function(File file) onRead;

  @override
  Future<BinderRead> read() {
    onRead(file);
    return super.read();
  }
}

// The folder at [path] is there but can't be listed (tests may run as root,
// whom no permission stops).
base class _Unlisted extends IOOverrides {
  _Unlisted(this.path);

  final String path;

  @override
  Directory createDirectory(String path) => path == this.path ? _UnlistedFolder(path) : super.createDirectory(path);
}

class _UnlistedFolder implements Directory {
  _UnlistedFolder(this.path);

  @override
  final String path;

  @override
  Directory get absolute => this;

  @override
  Future<bool> exists() async => true;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) =>
      Stream.error(const FileSystemException('Listing is denied'));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // The bundled font, so that text takes the room it takes in the app.
  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      inter.addFont(File('assets/fonts/Inter/Inter-$w.ttf').readAsBytes().then(ByteData.sublistView));
    }
    await inter.load();
  });

  late _Device device;

  setUp(() async {
    device = _Device(await Directory.systemTemp.createTemp('noted_sample_test'));
    device.pages.createSync();
    device.temp.createSync();
    gettingStartedTempRoot = () => device.temp;
  });

  tearDown(() async {
    gettingStartedTempRoot = () => Directory.systemTemp;
    if (device.root.existsSync()) await deleteTestFolder(device.root);
  });

  group('who is offered the sample', () {
    test('a new profile, and after a restart while unanswered', () {
      expect(device.settings().gettingStartedOfferPending, isTrue);
      expect(device.settings().gettingStartedOfferPending, isTrue, reason: 'after a restart');
    });

    test('an answer is remembered after a restart', () {
      device.settings().answerGettingStartedOffer();
      expect(device.settings().gettingStartedOfferPending, isFalse);
    });

    test('an answer that can\'t be saved isn\'t taken as given, and can be given again', () {
      final s = device.settings();
      var told = 0;
      s.addListener(() => told++);
      final blocker = Directory('${device.settingsFile.path}.tmp')..createSync();
      s.answerGettingStartedOffer();
      expect(s.gettingStartedOfferPending, isTrue);
      expect(told, 0);
      blocker.deleteSync();
      s.answerGettingStartedOffer();
      expect(s.gettingStartedOfferPending, isFalse);
      expect(device.settings().gettingStartedOfferPending, isFalse);
    });

    test('not an existing profile', () {
      device.bindersFile.writeAsStringSync('{}');
      expect(device.settings().gettingStartedOfferPending, isFalse);
    });

    test('not a folder with pages', () {
      File('${device.pages.path}$_sep$startPageId${PageStore.extension}').writeAsStringSync('x');
      expect(device.settings().gettingStartedOfferPending, isFalse);
    });

    test('not with a damaged settings file, which stays as it is', () {
      device.settingsFile.writeAsStringSync('{damaged');
      final s = device.settings();
      expect(s.gettingStartedOfferPending, isFalse);
      s.answerGettingStartedOffer();
      expect(device.settingsFile.readAsStringSync(), '{damaged');
    });
  });

  late Notebook nb;
  late AppSettings settings;

  Future<void> start(
    WidgetTester t, {
    Size size = const Size(1280, 800),
    AssetBundle? bundle,
    BinderStore Function(Directory)? stores,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      settings = device.settings();
      nb = device.notebook(settings, stores: stores);
      await nb.loadChecked();
    });
    final app = NotedApp(notebook: nb, settings: settings);
    await t.pumpWidget(bundle == null ? app : DefaultAssetBundle(bundle: bundle, child: app));
    await t.pump();
  }

  // Pumps, with real time for the IO between frames, until [done].
  Future<void> until(WidgetTester t, bool Function() done, String what) async {
    for (var i = 0; i < 400 && !done(); i++) {
      await t.pump(const Duration(milliseconds: 20));
      // no-fixed-wait: one step of the poll; the expect comes after the loop.
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    expect(done(), isTrue, reason: 'waiting for $what');
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(device.root);
    });
  }

  final offer = find.byKey(const ValueKey('getting-started-offer'));
  final openButton = find.byKey(const ValueKey('getting-started-open'));

  Future<BinderSection> openSample(WidgetTester t) async {
    await t.tap(openButton);
    // The notice comes last, after the temporary file is gone.
    await until(t, () => find.textContaining('Opened "Getting started"').evaluate().isNotEmpty, 'the notice');
    return nb.cover!;
  }

  Future<void> openAgain(WidgetTester t) async {
    var done = false;
    unawaited(openGettingStarted(t.element(find.byType(Scaffold).first), nb).then((_) => done = true));
    await until(t, () => done, 'the second open');
  }

  List<String> tempLeft() => [for (final e in device.temp.listSync(recursive: true)) e.path];

  testWidgets('a first start offers it; No thanks ends the offer for good', (t) async {
    await start(t);
    expect(offer, findsOneWidget);
    expect(find.text(GettingStartedOffer.text), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('getting-started-decline')));
    await t.pump();
    expect(offer, findsNothing);
    expect(device.settings().gettingStartedOfferPending, isFalse);
    expect(nb.binders, isEmpty);
    await close(t);
  });

  const notSaved = "Noted couldn't save your answer. Try again.";

  testWidgets('No thanks that can\'t be saved says so, and the offer stays to be answered again', (t) async {
    await start(t);
    final blocker = Directory('${device.settingsFile.path}.tmp')..createSync();
    await t.tap(find.byKey(const ValueKey('getting-started-decline')));
    await t.pump();
    expect(find.text(notSaved), findsOneWidget);
    expect(offer, findsOneWidget);
    blocker.deleteSync();
    await t.tap(find.byKey(const ValueKey('getting-started-decline')));
    await t.pump();
    expect(offer, findsNothing);
    expect(device.settings().gettingStartedOfferPending, isFalse);
    await close(t);
  });

  for (final help in [false, true]) {
    testWidgets('the sample opened from ${help ? 'Help' : 'the offer'} says so when the answer can\'t be saved', (t) async {
      await start(t);
      Directory('${device.settingsFile.path}.tmp').createSync();
      if (help) {
        await t.tap(find.byKey(const ValueKey('menu-top-Help')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('menu-app.help.gettingStarted')));
      } else {
        await t.tap(openButton);
      }
      await until(t, () => find.text(notSaved).evaluate().isNotEmpty, notSaved);
      expect(offer, findsOneWidget);
      await until(t, () => find.textContaining('Opened "Getting started"').evaluate().isNotEmpty, 'the notice');
      expect(find.text(notSaved), findsNothing, reason: 'said once');
      expect(nb.binders, hasLength(1));
      await close(t);
    });
  }

  testWidgets('the offer takes no focus, covers no canvas and fits a narrow window at 200% text', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await start(t, size: const Size(480, 800));
    expect(t.takeException(), isNull);
    expect(offer, findsOneWidget);
    final focus = FocusManager.instance.primaryFocus?.context;
    expect(focus == null ? null : find.descendant(of: offer, matching: find.byWidget(focus.widget)).evaluate(), anyOf(isNull, isEmpty));
    final viewport = t.getRect(find.byType(InteractiveViewer));
    expect(t.getRect(offer).overlaps(viewport), isFalse);
    expect(t.getRect(offer).right, lessThanOrEqualTo(480));
    await close(t);
  });

  testWidgets('not shown on a phone or tablet, which has no binder .zip', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await start(t);
      expect(settings.gettingStartedOfferPending, isTrue);
      expect(offer, findsNothing);
      await close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Open the sample adds the binder: its pages, boxes, links and words', (t) async {
    await start(t);
    final own = nb.currentId!;
    await t.runAsync(nb.flush);
    final ownFile = File('${device.pages.path}$_sep$own${PageStore.extension}');
    final ownText = ownFile.readAsStringSync();

    final binder = await openSample(t);
    expect(offer, findsNothing);
    expect(device.settings().gettingStartedOfferPending, isFalse);
    expect(binder.title, 'Getting started');
    expect(binder.binder!.aiAccess, AiAccess.guarded);
    expect(binder.path, startsWith(device.binders.path));
    expect(tempLeft(), isEmpty);

    final ids = [for (final p in guidePages) p.id];
    final types = <String>{};
    final links = <String>[];
    for (final id in ids) {
      unawaited(nb.open(id));
      await until(t, () => nb.currentId == id && nb.cover == null, 'page $id');
      await settle(t);
      expect(nb.readOnlyReason, isNull);
      expect(nb.binderOfPage(id), binder.path);
      final boxes = nb.current!.page.nodes.cast<BoxRecord>();
      expect(boxes, isNotEmpty);
      for (final b in boxes) {
        types.add(b.typeId);
        expect(nb.modules.enabled.map((m) => m.codec.typeId), contains(b.typeId));
        links.addAll(RegExp(r'noted:(?:page|box)/[0-9a-f]+').allMatches(b.data!.text).map((m) => m[0]!));
      }
      expect(find.byWidgetPredicate((w) => '${w.runtimeType}' == 'UnsupportedBoxView'), findsNothing);
      if (id == drawPageId) expect(find.byType(DrawingView), findsOneWidget);
      if (id == picturePageId) {
        final picture = find.descendant(of: find.byType(PageCanvas), matching: find.byType(RawImage));
        await until(t, () => picture.evaluate().isNotEmpty, 'the picture');
      }
    }
    expect(types, {
      for (final type in ['note', 'drawing', 'image', 'file', 'code', 'textfile', 'sheet', 'flow', 'plan', 'ai'])
        'noted.$type',
    });
    expect(links, hasLength(6));
    for (final href in links) {
      expect(ids, contains(parseNotedLink(href)!.id), reason: href);
    }
    // Looking at the pages rewrote none of them.
    await t.runAsync(nb.flush);
    final made = gettingStartedSample();
    for (final id in ids) {
      expect(
        File('${binder.path}$_sep$id${PageStore.extension}').readAsStringSync(),
        utf8.decode(made['Getting started/$id${PageStore.extension}']!),
        reason: id,
      );
    }

    // Ctrl and a click follows a link, as the page says.
    unawaited(nb.open(aroundPageId));
    await until(t, () => nb.currentId == aroundPageId, 'Finding your way');
    await settle(t);
    final link = find.descendant(
      of: find.byType(PageCanvas),
      matching: find.text('Search', findRichText: true),
    );
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tapAt(t.getTopLeft(link.last) + const Offset(20, 10));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await until(t, () => nb.currentId == findPageId, 'the linked page');

    final search = NotebookSearch(nb);
    unawaited(search.setText('eraser'));
    await until(t, () => search.results.isNotEmpty && !search.busy, 'search results');
    expect({for (final r in search.results) r.pageId}, {drawPageId});
    search.dispose();

    expect(ownFile.readAsStringSync(), ownText, reason: "the user's own page");
    await close(t);
  });

  Future<void> show(WidgetTester t, String id) async {
    unawaited(nb.open(id));
    await until(t, () => nb.currentId == id && nb.cover == null, 'page $id');
    await settle(t);
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key, {bool ctrl = false, bool shift = false}) async {
    final held = [if (ctrl) LogicalKeyboardKey.controlLeft, if (shift) LogicalKeyboardKey.shiftLeft];
    for (final k in held) {
      await t.sendKeyDownEvent(k);
    }
    await t.sendKeyEvent(key);
    for (final k in held.reversed) {
      await t.sendKeyUpEvent(k);
    }
    await settle(t);
  }

  Finder button(String id) => find.byKey(ValueKey(id));

  // Whether the toolbar shows the tool [id] as the one in use.
  bool inUse(WidgetTester t, String id) => t
      .widgetList<IconButton>(find.descendant(of: button(id), matching: find.byType(IconButton), matchRoot: true))
      .single
      .isSelected!;

  // Puts the caret in the note that starts with [text].
  Future<void> typeIn(WidgetTester t, String text) async {
    final line = find.descendant(of: find.byType(PageCanvas), matching: find.textContaining(text, findRichText: true));
    await t.tapAt(t.getTopLeft(line.first) + const Offset(20, 10));
    await settle(t);
  }

  for (final style in ToolbarStyle.values) {
    testWidgets('the steps on the sample\'s pages work in the ${style.label} toolbar', (t) async {
      await start(t);
      await openSample(t);
      settings.toolbar = style;
      await settle(t);
      // A tab is pressed only where the toolbar has tabs.
      Future<void> tab(String id) async {
        if (style != ToolbarStyle.tabs) return;
        await t.tap(button('toolbar-tab-$id'));
        await settle(t);
      }

      await show(t, drawPageId);
      await tab('draw');
      await t.tap(button('noted.drawing.pen'));
      await settle(t);
      expect(inUse(t, 'noted.drawing.pen'), isTrue);
      await press(t, LogicalKeyboardKey.escape);
      expect(inUse(t, 'noted.drawing.pen'), isFalse);

      // From a note: Esc twice (a letter at a selected box picks no tool), then
      // P or E; Esc puts the tool away.
      await typeIn(t, 'Draw with the Pen');
      await press(t, LogicalKeyboardKey.escape);
      await press(t, LogicalKeyboardKey.escape);
      await press(t, LogicalKeyboardKey.keyP);
      expect(inUse(t, 'noted.drawing.pen'), isTrue);
      await press(t, LogicalKeyboardKey.keyE);
      expect(inUse(t, 'noted.drawing.eraser'), isTrue);
      await press(t, LogicalKeyboardKey.escape);
      expect(inUse(t, 'noted.drawing.eraser'), isFalse);

      // From a note: Esc, then Image.
      await typeIn(t, 'Draw with the Pen');
      await press(t, LogicalKeyboardKey.escape);
      await tab('insert');
      expect(button('noted.image.insert').hitTestable(), findsOneWidget);

      // While typing in a note: Table.
      await show(t, findPageId);
      await typeIn(t, 'Search all pages with');
      await tab('insert');
      expect(button('noted.note.insertTable').hitTestable(), findsOneWidget);
      int tables() => find.byWidgetPredicate((w) => '${w.runtimeType}' == 'TableBlockComponentWidget').evaluate().length;
      final before = tables();
      await t.tap(button('noted.note.insertTable'));
      await until(t, () => tables() == before + 1, 'the new table');
      await close(t);
    });
  }

  testWidgets('the keys in the sample\'s table do what it says', (t) async {
    await start(t);
    await openSample(t);
    await show(t, findPageId);
    final rows = {for (final r in sampleKeys.skip(1)) r[0]: r[1]};
    expect(rows.keys, ['Ctrl+F', 'Ctrl+Shift+F', 'Ctrl+N']);

    await press(t, LogicalKeyboardKey.keyF, ctrl: true);
    final findBar = find.byType(FindBar);
    expect(findBar, findsOneWidget);
    await press(t, LogicalKeyboardKey.escape);

    await press(t, LogicalKeyboardKey.keyF, ctrl: true, shift: true);
    final focused = FocusManager.instance.primaryFocus!.context!;
    expect(focused.findAncestorWidgetOfExactType<SearchField>(), isNotNull, reason: '${focused.widget}');

    final was = nb.currentId;
    await press(t, LogicalKeyboardKey.keyN, ctrl: true);
    await until(t, () => nb.currentId != was, 'the new page');
    await close(t);
  });

  Future<void> chooseInHelp(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('menu-top-Help')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-app.help.gettingStarted')));
    await until(t, () => find.textContaining('Opened "Getting started"').evaluate().isNotEmpty, 'the notice');
  }

  testWidgets('Help > Getting started opens the sample after the offer was declined', (t) async {
    device.settings().answerGettingStartedOffer();
    await start(t);
    expect(offer, findsNothing);
    await chooseInHelp(t);
    expect(nb.cover?.title, 'Getting started');
    expect(nb.binders, hasLength(1));
    await close(t);
  });

  testWidgets('Help > Getting started answers a waiting offer', (t) async {
    await start(t);
    expect(offer, findsOneWidget);
    await chooseInHelp(t);
    expect(offer, findsNothing);
    expect(device.settings().gettingStartedOfferPending, isFalse);
    await close(t);
  });

  testWidgets('opening it twice shows the same binder', (t) async {
    await start(t);
    final first = await openSample(t);
    unawaited(nb.open(startPageId));
    await until(t, () => nb.cover == null, 'a page');
    await openAgain(t);
    expect(nb.cover?.path, first.path);
    expect(nb.binders, hasLength(1));
    expect(find.textContaining('already'), findsNothing);
    await close(t);
  });

  testWidgets('a second call while one is opening does nothing', (t) async {
    await start(t);
    final context = t.element(find.byType(Scaffold).first);
    var done = 0;
    unawaited(openGettingStarted(context, nb).then((_) => done++));
    unawaited(openGettingStarted(context, nb).then((_) => done++));
    await until(t, () => done == 2, 'both calls');
    await settle(t);
    expect(nb.binders, hasLength(1));
    expect(device.binders.listSync(), hasLength(1));
    expect(find.textContaining('already'), findsNothing);
    await close(t);
  });

  Future<void> removeSample(WidgetTester t, BinderSection sample) async {
    var removed = false;
    unawaited(nb.removeBinder(sample.path).then((_) => removed = true));
    await until(t, () => removed, 'the removal');
    expect(nb.binders, isEmpty);
    await settle(t);
  }

  // Every file under [dir] with its bytes.
  Map<String, List<int>> contents(String dir) => {
    for (final f in Directory(dir).listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync(),
  };

  List<String> binderFolders() => [
    for (final e in device.binders.listSync()) e.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
  ]..sort();

  testWidgets('removed and opened again: the same folder, with the user\'s edits', (t) async {
    await start(t);
    final first = await openSample(t);
    unawaited(nb.open(startPageId));
    await until(t, () => nb.currentId == startPageId, 'Start here');
    var renamed = false;
    unawaited(nb.rename(startPageId, 'My own title').then((_) => nb.flush()).then((_) => renamed = true));
    await until(t, () => renamed, 'the edit');
    await removeSample(t, first);
    final before = contents(first.path);

    await openAgain(t);
    expect(binderFolders(), ['Getting started']);
    expect(nb.cover?.path, first.path);
    final page = '${first.path}$_sep$startPageId${PageStore.extension}';
    expect(File(page).readAsStringSync(), contains('My own title'));
    expect(contents(first.path)[page], before[page]);
    expect(nb.treeOfPage(startPageId)[startPageId]?.title, 'My own title');
    await close(t);
  });

  testWidgets('a folder the user renamed is still found', (t) async {
    await start(t);
    final first = await openSample(t);
    await removeSample(t, first);
    final moved = '${device.binders.path}${_sep}Mine';
    await t.runAsync(() => Directory(first.path).rename(moved));

    await openAgain(t);
    expect(binderFolders(), ['Mine']);
    expect(nb.cover?.binder?.id, gettingStartedBinderId);
    await close(t);
  });

  // Asks for the sample and waits for [notice].
  Future<void> openSaying(WidgetTester t, String notice) async {
    await openAgain(t);
    await until(t, () => find.text(notice).evaluate().isNotEmpty, notice);
  }

  testWidgets('with two copies there, neither is added and the notice says how to choose', (t) async {
    await start(t);
    final first = await openSample(t);
    await removeSample(t, first);
    final second = Directory('${device.binders.path}${_sep}Mine')..createSync();
    for (final f in Directory(first.path).listSync().whereType<File>()) {
      f.copySync('${second.path}$_sep${f.uri.pathSegments.last}');
    }
    final before = contents(device.binders.path);

    await openSaying(t, 'There are several copies of Getting started. Use Open binder… to choose one.');
    expect(nb.binders, isEmpty);
    expect(binderFolders(), ['Getting started', 'Mine']);
    expect(contents(device.binders.path), before);
    await close(t);
  });

  testWidgets('a folder that changed after it was found is refused and left as it is', (t) async {
    File? swap; // the binder file to replace, once the notebook reads it
    const other = 'cccccccccccccccc';
    var text = '';
    await start(t, stores: (d) => _SwapStore(d, (file) {
      if (swap?.path != file.path) return;
      swap = null;
      text = file.readAsStringSync().replaceAll(gettingStartedBinderId, other);
      file.writeAsStringSync(text);
    }));
    final first = await openSample(t);
    await removeSample(t, first);
    swap = File('${first.path}$_sep$binderFileName');

    await openSaying(t, "The binder in that folder has changed or can't be read now. Try again.");
    expect(swap, isNull, reason: 'the folder changed');
    expect(nb.binders, isEmpty);
    expect(File('${first.path}$_sep$binderFileName').readAsStringSync(), text);
    expect(binderFolders(), ['Getting started']);
    await close(t);
  });

  for (final (what, name, text, notice) in [
    ('is damaged', binderFileName, '{damaged', "Getting started can't be opened yet: its file isn't downloaded or can't be read."),
    ('is not downloaded', stubNameOf(binderFileName), 'stub', "Getting started can't be opened yet: its file isn't downloaded or can't be read."),
  ]) {
    testWidgets('nothing is made while the binder file of the sample\'s folder $what', (t) async {
      final folder = Directory('${device.binders.path}${_sep}Getting started')..createSync(recursive: true);
      File('${folder.path}$_sep$name').writeAsStringSync(text);
      final before = contents(folder.path);
      await start(t);

      await openSaying(t, notice);
      expect(binderFolders(), ['Getting started']);
      expect(contents(folder.path), before);
      expect(nb.binders, isEmpty);
      expect(tempLeft(), isEmpty);
      await close(t);
    });
  }

  testWidgets('a folder of the sample\'s name with no binder file is left alone; a new one goes beside it', (t) async {
    final folder = Directory('${device.binders.path}${_sep}Getting started')..createSync(recursive: true);
    File('${folder.path}${_sep}mine.txt').writeAsStringSync('mine');
    final before = contents(folder.path);
    await start(t);

    await openAgain(t);
    expect(binderFolders(), ['Getting started', 'Getting started (2)']);
    expect(nb.cover?.path, endsWith('Getting started (2)'));
    expect(contents(folder.path), before);
    await close(t);
  });

  const unusable = "The default binder folder can't be used. Choose another one in Settings.";

  testWidgets('a file where the default binder folder belongs is said to be the folder\'s problem', (t) async {
    device.binders.parent.createSync(recursive: true);
    File(device.binders.path).writeAsStringSync('mine');
    await start(t);

    await openSaying(t, unusable);
    expect(File(device.binders.path).readAsStringSync(), 'mine');
    expect(nb.binders, isEmpty);
    await close(t);
  });

  testWidgets('a default binder folder that can\'t be listed is said to be the folder\'s problem', (t) async {
    await start(t);
    await IOOverrides.runWithIOOverrides(() => openSaying(t, unusable), _Unlisted(nb.defaultBinderFolderPath));
    expect(nb.binders, isEmpty);
    await close(t);
  });

  testWidgets('a chosen default binder folder that is missing is said, and not made', (t) async {
    await start(t);
    final gone = '${device.root.path}${_sep}gone';
    settings.defaultBinderFolder = gone;

    await openSaying(t, 'The default binder folder was not found. Choose another one in Settings.');
    expect(Directory(gone).existsSync(), isFalse);
    expect(nb.binders, isEmpty);
    await close(t);
  });

  testWidgets('a hidden staging folder left by an open is not added', (t) async {
    final staging = Directory('${device.binders.path}$_sep.Getting started.noted-open-x')..createSync(recursive: true);
    final made = gettingStartedSample();
    File('${staging.path}$_sep$binderFileName').writeAsBytesSync(made['Getting started/$binderFileName']!);
    await start(t);
    await openAgain(t);
    expect(nb.cover?.path, endsWith('${_sep}Getting started'));
    await close(t);
  });

  Future<void> again(WidgetTester t) async {
    var done = false;
    unawaited(startGettingStartedAgain(t.element(find.byType(Scaffold).first), nb).then((_) => done = true));
    await until(t, () => done, 'the new copy');
  }

  BinderSection binderTitled(String title) => nb.binders.singleWhere((b) => b.title == title);

  // The copy in [folder] is the shipped sample but for its title and ids.
  void expectOwnCopy(String folder, String title) {
    final made = gettingStartedSample();
    final id = Binder.parse(File('$folder$_sep$binderFileName').readAsStringSync()).id;
    final prefix = id.substring(0, 12);
    expect(prefix, isNot('6e6f74656400'));
    final own = {
      for (final f in Directory(folder).listSync(recursive: true).whereType<File>())
        f.path.substring(folder.length + 1).replaceAll(_sep, '/'): f,
    };
    expect(own.keys.where((path) => path.contains('6e6f74656400')), isEmpty, reason: 'file and folder names');
    final aPage = own.entries.firstWhere((e) => e.key.endsWith(PageStore.extension)).value;
    final boxPrefix = readPage(aPage.readAsStringSync()).nodes.first.id.substring(0, 12);
    expect(boxPrefix, isNot('b00000000000'), reason: 'box ids of its own');
    String shipped(String text) => text.replaceAll(prefix, '6e6f74656400').replaceAll(boxPrefix, 'b00000000000');
    final files = {
      for (final MapEntry(key: path, value: f) in own.entries) shipped('Getting started/$path'): f.readAsBytesSync(),
    };
    expect(files.keys.toSet(), made.keys.toSet());
    for (final MapEntry(key: name, value: bytes) in files.entries) {
      if (name.endsWith(binderFileName)) {
        expect(shipped(utf8.decode(bytes)), utf8.decode(made[name]!).replaceFirst('"Getting started"', '"$title"'));
      } else if (name.endsWith(PageStore.extension)) {
        // No id of the shipped sample is left, so none of its pages is linked to.
        expect(utf8.decode(bytes), isNot(contains('6e6f74656400')), reason: name);
        expect(utf8.decode(bytes), isNot(contains('b00000000000')), reason: name);
        expect(shipped(utf8.decode(bytes)), utf8.decode(made[name]!), reason: name);
      } else {
        expect(bytes, made[name], reason: name);
      }
    }
  }

  testWidgets('Help > Getting started: new copy leaves the changed copy as it is and opens a fresh one', (t) async {
    await start(t);
    final first = await openSample(t);
    unawaited(nb.open(startPageId));
    await until(t, () => nb.currentId == startPageId, 'Start here');
    var renamed = false;
    unawaited(nb.rename(startPageId, 'My own title').then((_) => nb.flush()).then((_) => renamed = true));
    await until(t, () => renamed, 'the edit');
    final before = contents(first.path);

    await t.tap(find.byKey(const ValueKey('menu-top-Help')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-app.help.gettingStartedCopy')));
    await until(t, () => find.textContaining('Opened "Getting started 2"').evaluate().isNotEmpty, 'the notice');

    final copy = binderTitled('Getting started 2');
    expect(nb.cover?.path, copy.path);
    expect(copy.binder!.aiAccess, AiAccess.guarded);
    expect(binderFolders(), ['Getting started', 'Getting started 2']);
    expect(nb.binders, hasLength(2));
    expect(contents(first.path), before);
    expectOwnCopy(copy.path, 'Getting started 2');
    expect(tempLeft(), isEmpty);

    // Every link of the fresh copy opens a page of the fresh copy.
    final links = [
      for (final f in Directory(copy.path).listSync().whereType<File>())
        if (f.path.endsWith(PageStore.extension))
          for (final m in RegExp(r'noted:(?:page|box)/[0-9a-f]+').allMatches(f.readAsStringSync()))
            parseNotedLink(m[0]!)!.id,
    ];
    expect(links, isNotEmpty);
    for (final id in links.toSet()) {
      expect(nb.binderOfPage(id), copy.path, reason: id);
    }

    await again(t);
    expect(binderFolders(), ['Getting started', 'Getting started 2', 'Getting started 3']);
    final ids = {for (final b in nb.binders) b.binder!.id};
    expect(ids, hasLength(3));

    // "Getting started" is still the first.
    await openAgain(t);
    expect(nb.cover?.path, first.path);
    expect(nb.binders, hasLength(3));
    await close(t);
  });

  for (final how in ['removed from the sidebar', 'renamed', 'not there']) {
    testWidgets('a new copy is made when the first is $how', (t) async {
      await start(t);
      Map<String, List<int>> before = {};
      var folder = '';
      if (how != 'not there') {
        final first = await openSample(t);
        folder = first.path;
        if (how == 'renamed') {
          var done = false;
          unawaited(nb.updateBinder(first.path, title: 'Mine').then((_) => nb.flush()).then((_) => done = true));
          await until(t, () => done && !Directory(first.path).existsSync(), 'the new title');
          await settle(t);
          folder = nb.binders.single.path;
        } else {
          await removeSample(t, first);
        }
        before = contents(folder);
      }

      await again(t);
      expect(nb.cover?.title, 'Getting started 2');
      expectOwnCopy(nb.cover!.path, 'Getting started 2');
      if (folder.isNotEmpty) expect(contents(folder), before);
      expect(nb.binders, hasLength(how == 'renamed' ? 2 : 1));

      await openAgain(t);
      expect(nb.cover?.binder?.id, gettingStartedBinderId);
      await close(t);
    });
  }

  testWidgets('a new copy takes the first number no listed binder and no folder has', (t) async {
    final folder = Directory('${device.binders.path}${_sep}GETTING STARTED 2')..createSync(recursive: true);
    File('${folder.path}${_sep}mine.txt').writeAsStringSync('mine');
    await start(t);
    await openAgain(t);
    // Listed under this title, in a folder of another name.
    var done = false;
    unawaited(nb.updateBinder(nb.cover!.path, title: 'Getting started 3').then((_) => nb.flush()).then((_) => done = true));
    await until(t, () => done, 'the title');
    expect(nb.binders.single.path, isNot(endsWith('Getting started 3')));

    await again(t);
    expect(nb.cover?.title, 'Getting started 4');
    expect(nb.cover?.path, endsWith('${_sep}Getting started 4'));
    expect(contents(folder.path).values.single, utf8.encode('mine'));
    await close(t);
  });

  testWidgets('two calls for a new copy at once make one', (t) async {
    await start(t);
    final context = t.element(find.byType(Scaffold).first);
    var done = 0;
    unawaited(startGettingStartedAgain(context, nb).then((_) => done++));
    unawaited(startGettingStartedAgain(context, nb).then((_) => done++));
    await until(t, () => done == 2, 'both calls');
    await settle(t);
    expect(nb.binders, hasLength(1));
    expect(device.binders.listSync(), hasLength(1));
    await close(t);
  });

  testWidgets('a new copy answers a waiting offer', (t) async {
    await start(t);
    await t.tap(find.byKey(const ValueKey('menu-top-Help')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-app.help.gettingStartedCopy')));
    await until(t, () => find.textContaining('Opened "Getting started 2"').evaluate().isNotEmpty, 'the notice');
    expect(offer, findsNothing);
    expect(device.settings().gettingStartedOfferPending, isFalse);
    await close(t);
  });

  Future<void> againSaying(WidgetTester t, String notice) async {
    await again(t);
    await until(t, () => find.text(notice).evaluate().isNotEmpty, notice);
    expect(nb.binders, isEmpty);
    expect(tempLeft(), isEmpty);
  }

  testWidgets('a new copy says when the default binder folder can\'t be used', (t) async {
    device.binders.parent.createSync(recursive: true);
    File(device.binders.path).writeAsStringSync('mine');
    await start(t);
    await againSaying(t, unusable);
    expect(File(device.binders.path).readAsStringSync(), 'mine');
    await close(t);
  });

  testWidgets('a new copy says when the default binder folder can\'t be listed', (t) async {
    await start(t);
    await IOOverrides.runWithIOOverrides(() => againSaying(t, unusable), _Unlisted(nb.defaultBinderFolderPath));
    await close(t);
  });

  testWidgets('a new copy is not made in a chosen default binder folder that is missing', (t) async {
    await start(t);
    final gone = '${device.root.path}${_sep}gone';
    settings.defaultBinderFolder = gone;
    await againSaying(t, 'The default binder folder was not found. Choose another one in Settings.');
    expect(Directory(gone).existsSync(), isFalse);
    await close(t);
  });

  testWidgets('a new copy of a damaged asset says why and leaves no temporary file', (t) async {
    await start(t, bundle: _BadBundle());
    await againSaying(t, "This .zip can't be opened as a binder: it can't be read.");
    await close(t);
  });

  testWidgets('a failed open says why and leaves no temporary file', (t) async {
    await start(t, bundle: _BadBundle());
    await t.tap(openButton);
    final said = find.textContaining("This .zip can't be opened as a binder");
    await until(t, () => said.evaluate().isNotEmpty, 'the notice');
    expect(nb.binders, isEmpty);
    expect(tempLeft(), isEmpty);
    await close(t);
  });
}
