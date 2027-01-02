// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every Try step of the guide, done on the `.zip` the app ships: the binder is
// opened from the first-start offer, the step's action is done as a user would
// do it, and what it says happens is looked for on the saved page or the
// screen. A step that no longer works fails here.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_commands.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/binder_zip/binder_zip_flow.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/export/export_flow.dart' show exportSavePicker;
import 'package:noted/src/getting_started.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/zip_reader.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/notebook_search.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/sheet.dart';

import 'support/getting_started_boxes.dart' show pictureBytes;
import 'support/getting_started_sample.dart';
import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/typing.dart';

final String _sep = Platform.pathSeparator;

// The menu rows and page menus are only read for their command ids.
class _NoActions implements PageTreeActions {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _World {
  late final Directory root;
  late final Notebook nb;
  late final AppSettings settings;
  late final EncryptedAccessService access;
  late final BinderSection binder;

  // Outside the profile's folder, which Noted refuses to save into.
  late final Directory saveTo;

  String get zipSaved => '${saveTo.path}${_sep}saved.zip';

  String get textExported => '${saveTo.path}${_sep}saved.txt';

  File pageFile(String id) => File('${binder.path}$_sep$id${PageStore.extension}');

  NotedPage page(String id) => readPage(pageFile(id).readAsStringSync());

  Set<String> pageIds() => {
    for (final f in Directory(binder.path).listSync().whereType<File>())
      if (f.path.endsWith(PageStore.extension)) f.uri.pathSegments.last.split('.').first,
  };
}

Finder _box(String id) => find.byWidgetPredicate((w) => w is BoxHost && w.node.id == id);

Finder _button(String key) => find.byKey(ValueKey(key));

// Where the point (0, 0) of the open page is on screen.
Offset _origin(WidgetTester t, _World w) {
  final box = w.nb.current!.page.nodes.whereType<BoxRecord>().first;
  return t.getTopLeft(_box(box.id)) - Offset(box.bounds.x, box.bounds.y);
}

Finder _lineIn(Finder scope, String text) =>
    find.descendant(of: scope, matching: find.textContaining(text, findRichText: true)).first;

Future<void> _tapLine(WidgetTester t, Finder scope, String text) async {
  final line = _lineIn(scope, text);
  await t.tapAt(t.getTopLeft(line) + const Offset(12, 10));
  await pumpFrames(t);
}

Future<void> _key(WidgetTester t, LogicalKeyboardKey key, {String? character}) async {
  await t.sendKeyEvent(key, character: character);
  await pumpFrames(t, 3);
}

Future<void> _press(WidgetTester t, Finder button, String what) async {
  await pumpUntil(t, () => button.hitTestable().evaluate().isNotEmpty, what);
  await t.tap(button.hitTestable().first);
  await pumpFrames(t);
}

// What a control says: its first text, or, on a button that shows only an icon,
// the message of its tooltip without a shortcut.
String _label(WidgetTester t, Finder control) {
  final texts = find.descendant(of: control, matching: find.byType(Text), matchRoot: true);
  if (texts.evaluate().isNotEmpty) return t.widget<Text>(texts.first).data!;
  for (final f in [
    find.descendant(of: control, matching: find.byType(Tooltip), matchRoot: true),
    find.ancestor(of: control, matching: find.byType(Tooltip)),
  ]) {
    for (final tip in t.widgetList<Tooltip>(f)) {
      final message = (tip.message ?? '').replaceFirst(RegExp(r' \([^)]*\)$'), '');
      if (message.isNotEmpty) return message;
    }
  }
  throw StateError('$control says nothing');
}

// Presses [button], whose label the Try [line] must hold.
Future<void> _named(WidgetTester t, Finder button, String what, String line) async {
  await pumpUntil(t, () => button.hitTestable().evaluate().isNotEmpty, what);
  // As whole words: "Pencil" does not name the Pen.
  final label = RegExp.escape(_label(t, button.hitTestable().first));
  expect(line, matches(RegExp('(?<![A-Za-z])$label(?![A-Za-z])')), reason: 'the line names what is pressed ($what)');
  await _press(t, button, what);
}

Future<void> _act(WidgetTester t, _World w, TryAction action, String line) async {
  switch (action) {
    case RunCommand(:final id, :final menu?, :final submenu):
      await _named(t, _button('menu-top-$menu'), 'the $menu menu', line);
      if (submenu != null) await _named(t, _button('menu-sub-$submenu'), 'the $submenu submenu', line);
      await _named(t, _button('menu-$id'), id, line);
    case RunCommand(:final id):
      if (w.settings.toolbar == ToolbarStyle.tabs && id != AppCommands.search) {
        final tab = tabbedToolbarLayout.tabs.firstWhere((tab) => tab.groups.any((g) => g.contains(id)));
        // A line that names a tab names the right one.
        if (RegExp(r'(\w+) tab\b').firstMatch(line) case final named?) expect(named[1], tab.label, reason: line);
        await _press(t, _button('toolbar-tab-${tab.id}'), 'the ${tab.label} tab');
      }
      await _named(t, _button(id), 'the toolbar button $id', line);
    case Press(:final key):
      await _named(t, _button(key), key, line);
    case FollowLink(:final text):
      expect(line, contains(text.split(': ').last), reason: 'the line names the link');
      // The link is in the page's second box; the Try line above it holds the
      // same words and no link.
      final guide = guidePages.firstWhere((p) => p.id == w.nb.currentId);
      final found = _lineIn(_box(guide.exampleId), text);
      final paragraph = t.renderObject<RenderBox>(found);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.tapAt(paragraph.localToGlobal(_linkPoint(t, found, text)));
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await pumpFrames(t);
    case DragGrip(:final boxId, :final dx, :final dy):
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(t.getCenter(_box(boxId)));
      await pumpFrames(t, 3);
      final grip = _button('box-grip');
      await pumpUntil(t, () => grip.evaluate().isNotEmpty, 'the grip');
      await mouse.moveTo(t.getCenter(grip));
      await mouse.down(t.getCenter(grip));
      for (var i = 1; i <= 4; i++) {
        await mouse.moveBy(Offset(dx / 4, dy / 4));
        await t.pump();
      }
      await mouse.up();
      await mouse.removePointer();
      await pumpFrames(t);
    case DrawCircle(:final x, :final y, :final radius):
      final origin = _origin(t, w);
      Offset at(int i) => origin + Offset(x, y) + Offset.fromDirection(i * math.pi / 8, radius);
      final pen = await t.startGesture(at(0), kind: PointerDeviceKind.mouse);
      for (var i = 1; i <= 16; i++) {
        await pen.moveTo(at(i));
        await t.pump();
      }
      await pen.up();
      await pumpFrames(t);
    case TypeText(:final text, :final at, :final enter):
      var typed = text;
      switch (at) {
        case AtCaret():
          break;
        case AtSpot(:final x, :final y):
          await t.tapAt(_origin(t, w) + Offset(x, y));
          await pumpFrames(t);
        case InField(:final key):
          await pumpUntil(t, () => _button(key).evaluate().isNotEmpty, key);
          await t.enterText(_button(key), text);
          await t.pump();
          return;
        case AtCell(:final boxId, :final column, :final row):
          final grid = find.descendant(of: _box(boxId), matching: _button('sheet-grid'));
          // Columns of the default width, after the row numbers.
          await t.tapAt(t.getTopLeft(grid) + Offset(40 + column * 100 + 50, 24.0 * (row + 1) + 12));
          await pumpFrames(t);
          // The first key opens the cell.
          await _key(t, LogicalKeyboardKey.digit5, character: typed.substring(0, 1));
          typed = typed.substring(1);
      }
      await pumpUntil(t, () => t.testTextInput.hasAnyClients, 'something that takes text');
      await typeText(t, typed);
      if (enter) await _key(t, LogicalKeyboardKey.enter);
  }
}

// A point on the link [text] of the paragraph [line].
Offset _linkPoint(WidgetTester t, Finder line, String text) {
  final rich = t.widget(line);
  final span = rich is RichText ? rich.text : (rich as Text).textSpan!;
  final plain = span.toPlainText();
  final at = plain.indexOf(text);
  // The last word of [text]: the link.
  final link = at + text.lastIndexOf(' ') + 2;
  final painter = TextPainter(text: span, textDirection: TextDirection.ltr)
    ..layout(maxWidth: t.getSize(line).width);
  final box = painter.getBoxesForSelection(TextSelection(baseOffset: link, extentOffset: link + 1)).first;
  painter.dispose();
  return box.toRect().center;
}

List<BoxRecord> _boxes(NotedPage page) => page.nodes.whereType<BoxRecord>().toList();

BoxRecord _boxOf(NotedPage page, String id) => page.node(id)! as BoxRecord;

int _blocks(NotedPage page, String id, String type) =>
    RegExp('"type":"$type"').allMatches(_boxOf(page, id).data!.text).length;

int _strokes(NotedPage page) => _boxes(page)
    .where((b) => b.typeId == 'noted.drawing')
    .fold(0, (n, b) => n + RegExp('"t0"').allMatches(b.data!.text).length);

// Whether what [step] says happened has, given the [before] of the page it is
// on and the pages there were.
bool _happened(WidgetTester t, _World w, GuidePage guide, Expected expect, NotedPage before, Set<String> pages) {
  NotedPage now() => w.page(guide.id);
  Iterable<String> made() => w.pageIds().difference(pages);
  switch (expect) {
    case PageOpened(:final pageId):
      return w.nb.currentId == pageId && w.nb.cover == null;
    case BoxAdded(:final typeId, :final holding):
      int count(NotedPage p) => _boxes(p).where((b) => b.typeId == typeId && b.data!.text.contains(holding)).length;
      return count(now()) == count(before) + 1;
    case BoxMovedRight(:final boxId):
      return _boxOf(now(), boxId).bounds.x > _boxOf(before, boxId).bounds.x;
    case BlockAdded(:final boxId, :final type):
      return _blocks(now(), boxId, type) == _blocks(before, boxId, type) + 1;
    case StrokeAdded():
      return _strokes(now()) == _strokes(before) + 1;
    case CellTyped(:final boxId, :final column, :final row, :final value, :final totalRow, :final total):
      final data = decodeSheet(_boxOf(now(), boxId).data!.decode());
      final calculation = SheetCalculation(data, clock: () => DateTime.utc(2026));
      while (calculation.step(1 << 20) == CalculationStatus.running) {}
      return data.cell(CellAddress(0, row, column))?.content == NumberValue(value.toDouble()) &&
          calculation.result!.valueAt(0, totalRow, column) == NumberValue(total.toDouble());
    case FlowShows(:final boxId, :final view, :final titles):
      return _boxOf(now(), boxId).data!.text.contains('"view":"$view"') &&
          titles.every(
            (s) => find.descendant(of: _box(boxId), matching: find.textContaining(s, findRichText: true)).evaluate().isNotEmpty,
          );
    case InFocusView(:final boxId):
      return t.state<PageCanvasState>(find.byType(PageCanvas)).controller.focusViewId == boxId;
    case SearchLists(:final pageId):
      return _button('search-page-$pageId').evaluate().isNotEmpty;
    case BoxExported(:final holding):
      final file = File(w.textExported);
      return file.existsSync() && file.readAsStringSync().contains(holding);
    case SubpageAdded(:final parentId):
      return made().where((id) => w.nb.treeOfPage(id).parentIdOf(id) == parentId).length == 1;
    case NewPageWith(:final typeId):
      final id = w.nb.currentId;
      return id != null &&
          !pages.contains(id) &&
          w.nb.current!.page.nodes.whereType<BoxRecord>().any((b) => b.typeId == typeId);
    case ZipSaved():
      final file = File(w.zipSaved);
      if (!file.existsSync()) return false;
      final zip = ZipReader(file.readAsBytesSync(), ImportLimits.desktop);
      return zip.names.any((n) => n.endsWith('${guide.id}${PageStore.extension}'));
    case ConflictSettled(:final boxId, :final text):
      final box = _boxOf(now(), boxId);
      return !box.hasRecordedConflicts && box.data!.text.contains(text);
  }
}

// A first start in a scratch folder, then the sample from the offer.
Future<_World> _open(WidgetTester t, ToolbarStyle style) async {
  t.view.physicalSize = const Size(1280, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final w = _World();
  await t.runAsync(() async {
    w.root = await Directory.systemTemp.createTemp('noted_guide_try');
    w.saveTo = await Directory.systemTemp.createTemp('noted_guide_saved');
    final pages = Directory('${w.root.path}${_sep}pages')..createSync();
    final temp = Directory('${w.root.path}${_sep}temp')..createSync();
    gettingStartedTempRoot = () => temp;
    final binders = Directory('${w.root.path}${_sep}binders');
    final bindersFile = File('${w.root.path}${_sep}binders.json');
    w.settings = AppSettings(
      File('${w.root.path}${_sep}settings.json'),
      profileMarker: bindersFile,
      profileData: pages,
      profileBinders: binders,
    );
    w.access = EncryptedAccessService(
      currentPageId: () => w.nb.currentId,
      binderIdOfPage: (_) => gettingStartedBinderId,
      binderTitle: (_) => null,
      searchScope: () => w.nb.searchScope(),
      disallowedBoxTypes: (id) => w.nb.disallowedBoxTypesFor(id),
      setCaptureExcluded: (_) async {},
      clipboard: SecureClipboard(platform: ClipboardPlatform.linux),
      platform: TargetPlatform.linux,
      web: false,
    );
    w.nb = Notebook(
      PageStore(pages),
      buildModules(encryptedAccess: w.access),
      saveDelay: Duration.zero,
      settings: w.settings,
      bindersFile: bindersFile,
      cacheDirectory: Directory('${w.root.path}${_sep}cache'),
      folderCheckInterval: Duration.zero,
      pickFolder: () async => w.root.path,
      attachmentPicker: ({required bool imagesOnly}) async => [
        IncomingFile(
          imagesOnly ? 'mine.png' : 'mine.bin',
          imagesOnly
              ? Uint8List.fromList(pictureBytes())
              : Uint8List.fromList([1, 2, 3]),
        ),
      ],
    );
    await w.nb.loadChecked();
  });
  appEncryptedAccess = w.access;
  addTearDown(() => appEncryptedAccess = null);
  binderZipSavePicker = (_) async => w.zipSaved;
  exportSavePicker = (_, _) async => w.textExported;
  await t.pumpWidget(NotedApp(notebook: w.nb, settings: w.settings));
  await t.pump();
  await t.tap(_button('getting-started-open'));
  await pumpUntil(t, () => find.textContaining('Opened "Getting started"').evaluate().isNotEmpty, 'the notice');
  w.binder = w.nb.cover!;
  w.settings.toolbar = style;
  await pumpFrames(t);
  return w;
}

Future<void> _close(WidgetTester t, _World w) async {
  await t.pumpWidget(const SizedBox());
  w.access.dispose();
  await settleSaves(t, w.nb);
  await t.runAsync(() async {
    w.nb.dispose();
    await deleteTestFolder(w.root);
    await deleteTestFolder(w.saveTo);
  });
}

// The command ids the app's registries hold, on the open page and its binder.
Set<String> _registry(WidgetTester t, _World w) {
  final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
  final page = w.nb.treeOfPage(w.nb.currentId!)[w.nb.currentId!]!;
  final actions = _NoActions();
  final registries = [
    pagesHeaderCommands(w.nb, actions),
    pageCommands(w.nb, page, actions),
    binderCommands(w.nb, w.binder, actions),
  ];
  final ids = {
    for (final r in [canvas.commands, ...registries]) ...r.commands.map((c) => c.id),
    searchCommand(NotebookSearch(w.nb)).id,
  };
  for (final r in registries) {
    r.dispose();
  }
  return ids;
}

void main() {
  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      inter.addFont(File('assets/fonts/Inter/Inter-$w.ttf').readAsBytes().then(ByteData.sublistView));
    }
    await inter.load();
  });

  tearDown(() {
    gettingStartedTempRoot = () => Directory.systemTemp;
  });

  test('every page has a Try step or says why it only explains', () {
    for (final p in guidePages) {
      expect((p.step == null) != (p.explainingOnly == null), isTrue, reason: p.title);
      expect(p.explainingOnly, anyOf(isNull, isNotEmpty), reason: p.title);
      expect(p.sentences.length, inInclusiveRange(2, 3), reason: p.title);
      expect(p.boxes.length, greaterThanOrEqualTo(2), reason: '${p.title}: an example');
    }
    expect({for (final p in guidePages) p.id}, hasLength(guidePages.length));
  });

  // The shipped pages, not the generator's: the line a reader sees is the one
  // in the data that the steps below do.
  test('each shipped page shows the Try line of its step, and no other', () {
    final zip = ZipReader(File(gettingStartedAsset).readAsBytesSync(), ImportLimits.desktop);
    final shipped = zip.names.where((n) => n.endsWith(PageStore.extension)).toList();
    expect(shipped, hasLength(guidePages.length));
    for (final p in guidePages) {
      final page = readPage(decodePageBytes(zip.read('Getting started/${p.id}${PageStore.extension}')!));
      final tries = [
        for (final box in _boxes(page))
          for (final line in box.snapshotText.split('\n'))
            if (line.replaceAll('*', '').startsWith('Try:')) line.replaceAll('*', ''),
      ];
      expect(tries, [if (p.step case final step?) 'Try: ${step.line}'], reason: p.title);
    }
  });

  testWidgets('every command a step names is in the registry', (t) async {
    final w = await _open(t, ToolbarStyle.tabs);
    unawaited(w.nb.open(startPageId));
    await pumpUntil(t, () => w.nb.currentId == startPageId && w.nb.cover == null, 'Start here');
    await pumpFrames(t);
    final known = _registry(t, w);
    final named = [
      for (final p in guidePages)
        for (final a in p.step?.actions ?? const <TryAction>[])
          if (a is RunCommand) (p.title, a.id),
    ];
    expect(named, isNotEmpty);
    for (final (title, id) in named) {
      expect(known, contains(id), reason: title);
    }
    expect(known, isNot(contains('noted.note.noSuchCommand')));
    await _close(t, w);
  });

  for (final style in ToolbarStyle.values) {
    for (final guide in guidePages) {
      final step = guide.step;
      if (step == null) continue;
      // The layouts differ only in where a toolbar button is.
      if (style != ToolbarStyle.tabs && !step.actions.any((a) => a is RunCommand && a.menu == null)) continue;
      testWidgets('${guide.title}: the Try step works, ${style.label} toolbar', (t) async {
        final w = await _open(t, style);
        unawaited(w.nb.open(guide.id));
        await pumpUntil(t, () => w.nb.currentId == guide.id && w.nb.cover == null, guide.title);
        await pumpFrames(t);
        await settleSaves(t, w.nb);
        final before = w.page(guide.id);
        final pages = w.pageIds();
        switch (step.start) {
          case FromNothing():
            break;
          case FromTyping(:final boxId, :final line):
            await _tapLine(t, _box(boxId), line);
          case FromClosedWindow(:final key):
            await pumpUntil(t, () => _button(key).evaluate().isNotEmpty, key);
            expect(guide.sentences.join(' '), contains(_label(t, _button(key))), reason: 'the page says how');
            await _press(t, _button(key), key);
            expect(_button(key), findsNothing);
        }
        bool done() => _happened(t, w, guide, step.expect, before, pages);
        // Not so before the action.
        expect(done(), isFalse, reason: 'before the step');
        for (final action in step.actions) {
          await _act(t, w, action, step.line);
        }
        // What is saved is read from the file, what is shown from the screen.
        await pumpUntil(t, () {
          try {
            return done();
          } on FileSystemException {
            return false;
          }
        }, 'what "${step.line}" says');
        expect(t.takeException(), isNull);
        await _close(t, w);
      });
    }
  }
}
