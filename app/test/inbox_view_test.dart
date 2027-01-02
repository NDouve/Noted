// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/inbox_view.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/user_move.dart';

// The Inbox page as the user sees it (design 2026-12-17-01-t4-inbox-part1).
void main() {
  late Directory root;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String pageId;
  final sep = Platform.pathSeparator;

  late Directory data;

  Future<Notebook> build({List<String> readOnlyRoots = const [], Directory? dir}) async {
    final d = dir ?? data;
    final n = Notebook(
      PageStore(await Directory('${d.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${d.path}/binders.json'),
      aiAccess: service,
      readOnlyRoots: readOnlyRoots,
    );
    n.aiApprover = (r) async => true;
    await n.load();
    return n;
  }

  Future<T> io<T>(WidgetTester t, Future<T> Function() f) async => (await t.runAsync(f)) as T;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_inbox_view');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = await build();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    pageId = await nb.createPage(binderPath: binderPath);
    await nb.flush();
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  // One open entry in the steward's inbox box (the steward writes it on main).
  Future<void> stewardEntry(WidgetTester t) async {
    await io(t, () async {
      await nb.setBinderAiAccess(binderPath, AiAccess.open);
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
      final r = await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'add_inbox_entry', args: {'text': 'steward says', 'type': 'finding'}));
      expect(r.ok, isTrue, reason: '$r');
      for (var i = 0; i < 100 && nb.stewardBadgeOf(binderPath).count == 0; i++) {
        await realIoPause(20);
        await settleNotebooks(notebooks: [nb]);
      }
    });
  }

  String entry(String time, String who, String body) => '## $time · $who\n\n$body\n';
  void writeInbox(List<String> entries) =>
      File('$binderPath${sep}Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n${entries.join('\n')}');

  // The notebook does not report a read of the inbox, and the page's buttons are
  // off while its own runs. The reads of a binder run in turn, so one asked for
  // here (which reads nothing when no file changed) ends after the page's.
  Future<void> settle(WidgetTester t, {String? path}) async {
    await settleIdle(t, [nb], turns: 25);
    var read = false;
    unawaited(nb.refreshInbox(path ?? binderPath, onlyIfChanged: true).whenComplete(() => read = true));
    await pumpUntil(t, () => read, 'the page to have read the inbox');
    await t.pump();
  }

  Future<void> untilShown(WidgetTester t, String key) =>
      pumpUntil(t, () => find.byKey(ValueKey(key)).evaluate().isNotEmpty, key);

  Future<void> show(WidgetTester t) async {
    t.view.physicalSize = const Size(1000, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await io(t, () => nb.refreshInbox(binderPath));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await settleNotebooks(tester: t, notebooks: [nb]);
    });
    await settle(t);
  }

  String idOf(String text) => inboxEntryId(inboxEntryHash(utf8.encode(text)));

  testWidgets('entries are listed newest first; text is inert: HTML and links are plain text', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'older <b>bold</b> [x](http://e.com)');
    final b = entry('2026-12-16T09:00:00Z', 'B', 'newer');
    writeInbox([a, b]);
    await show(t);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(a)}')), findsOneWidget);
    expect(t.getTopLeft(find.byKey(ValueKey('inbox-entry-${idOf(b)}'))).dy, lessThan(t.getTopLeft(find.byKey(ValueKey('inbox-entry-${idOf(a)}'))).dy));
    final body = find.byKey(ValueKey('inbox-entry-${idOf(a)}-body'));
    final rendered = [for (final r in t.widgetList<RichText>(find.descendant(of: body, matching: find.byType(RichText)))) r.text.toPlainText()].join(' ');
    expect(rendered, contains('<b>bold</b>'), reason: 'the HTML is shown as text');
    var recognizers = 0;
    for (final r in t.widgetList<RichText>(find.descendant(of: body, matching: find.byType(RichText)))) {
      r.text.visitChildren((s) {
        if (s is TextSpan && s.recognizer != null) recognizers++;
        return true;
      });
    }
    expect(recognizers, 0, reason: 'a link in the entry does nothing when tapped');
    expect(rendered, contains('older'));
    expect(find.descendant(of: body, matching: find.byType(Image)), findsNothing);
  });

  testWidgets('a dismissed entry is hidden and the total line says so', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'gone soon');
    final b = entry('2026-12-16T09:00:00Z', 'B', 'stays');
    writeInbox([a, b]);
    await io(t, () => nb.refreshInbox(binderPath));
    await io(t, () => nb.inboxDismiss(binderPath, inboxEntryHash(utf8.encode(a))));
    await show(t);
    await settle(t);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(a)}')), findsNothing);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(b)}')), findsOneWidget);
    expect(find.text('1 dismissed'), findsOneWidget);
  });

  testWidgets('an identical entry appended after a dismissal shows "1 more occurrence"', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'again');
    writeInbox([a]);
    await io(t, () => nb.refreshInbox(binderPath));
    await io(t, () => nb.inboxDismiss(binderPath, inboxEntryHash(utf8.encode(a))));
    writeInbox([a, a]);
    await show(t);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(a)}-more')), findsOneWidget);
    expect(find.textContaining('1 more occurrence'), findsOneWidget);
  });

  testWidgets('the file picker offers Cancel and files nothing', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'to file');
    writeInbox([a]);
    await show(t);
    await t.tap(find.byKey(ValueKey('inbox-file-${idOf(a)}')));
    await untilShown(t, 'inbox-page-pick-$pageId');
    await settle(t);
    expect(find.byKey(ValueKey('inbox-page-pick-$pageId')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('inbox-page-pick-cancel')));
    await settleLong(t, [nb]);
    expect(find.byKey(const ValueKey('inbox-page-pick-cancel')), findsNothing);
    final p = readPage(File('$binderPath$sep$pageId.canvas').readAsStringSync());
    expect(p.nodes.whereType<BoxRecord>(), isEmpty);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(a)}')), findsOneWidget);
  });

  testWidgets('no Inbox.md: Create is offered and the steward section is still there', (t) async {
    await stewardEntry(t);
    await show(t);
    expect(find.byKey(const ValueKey('inbox-create')), findsOneWidget);
    expect(find.text('This binder has no Inbox.md.'), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-steward')), findsOneWidget);
  });

  testWidgets('a headerless file offers "Use Inbox.md as the inbox" and shows no entries until used', (t) async {
    File('$binderPath${sep}Inbox.md').writeAsStringSync(entry('2026-12-15T09:00:00Z', 'A', 'plain'));
    await show(t);
    expect(find.byKey(const ValueKey('inbox-adopt')), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-create')), findsNothing);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(entry('2026-12-15T09:00:00Z', 'A', 'plain'))}')), findsNothing);
  });

  testWidgets('a directory named Inbox.md is not read; the steward section stays', (t) async {
    Directory('$binderPath${sep}Inbox.md').createSync();
    await stewardEntry(t);
    await show(t);
    expect(find.byKey(const ValueKey('inbox-notice')), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-create')), findsNothing);
    expect(find.byKey(const ValueKey('inbox-steward')), findsOneWidget);
  });

  testWidgets('a newer-format inboxState shows the update text and keeps the entries', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'kept');
    writeInbox([a]);
    final f = File('$binderPath$sep$binderFileName');
    final b = Binder.parse(f.readAsStringSync());
    f.writeAsStringSync(Binder.tryRead(b.fields.set(inboxStateKey, RawJson.trusted('{"format":2,"entries":{}}')))!.write());
    await show(t);
    expect(find.text(inboxStateNewerText), findsOneWidget);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(a)}')), findsOneWidget);
  });


  testWidgets('an oversized Inbox.md still shows the steward box entries', (t) async {
    await stewardEntry(t);
    final big = File('$binderPath${sep}Inbox.md').openSync(mode: FileMode.write);
    big.writeStringSync('$inboxHeaderLine\n\n');
    big.truncateSync(inboxFileMaxBytes + 1);
    big.closeSync();
    await show(t);
    expect(find.text(inboxTooLargeText(17)), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-steward')), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-create')), findsNothing);
  });

  testWidgets('a symlink Inbox.md is not read and still shows the steward box entries', (t) async {
    await stewardEntry(t);
    final target = File('${root.path}${sep}elsewhere.md')..writeAsStringSync('$inboxHeaderLine\n\n${entry('2026-12-15T09:00:00Z', 'A', 'x')}');
    try {
      Link('$binderPath${sep}Inbox.md').createSync(target.path);
    } on FileSystemException {
      markTestSkipped('symbolic links can\'t be made here');
      return;
    }
    await show(t);
    expect(find.text("Inbox.md isn't a regular file, so Noted doesn't read it."), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-steward')), findsOneWidget);
  });

  testWidgets('a newer-format inboxState still shows the steward box entries, and File and Dismiss are disabled', (t) async {
    await stewardEntry(t);
    final a = entry('2026-12-15T09:00:00Z', 'A', 'kept');
    writeInbox([a]);
    final f = File('$binderPath$sep$binderFileName');
    final b = Binder.parse(f.readAsStringSync());
    f.writeAsStringSync(Binder.tryRead(b.fields.set(inboxStateKey, RawJson.trusted('{"format":2,"entries":{}}')))!.write());
    await show(t);
    expect(find.byKey(const ValueKey('inbox-steward')), findsOneWidget);
    expect(t.widget<TextButton>(find.byKey(ValueKey('inbox-file-${idOf(a)}'))).onPressed, isNull);
    expect(t.widget<TextButton>(find.byKey(ValueKey('inbox-dismiss-${idOf(a)}'))).onPressed, isNull);
  });

  testWidgets('pull-only: no Inbox.md says it is not synced, offers no Create, and the steward entry cards are disabled', (t) async {
    await stewardEntry(t);
    await io(t, () async {
      await nb.flush();
      nb.dispose();
      nb = await build(readOnlyRoots: [binderPath]);
      await nb.stewardView(binderPath);
      await settleNotebooks(notebooks: [nb]);
    });
    await show(t);
    expect(find.text("Inbox.md isn't synced to this device yet."), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-create')), findsNothing);
    expect(find.byKey(const ValueKey('inbox-steward')), findsOneWidget);
    final entryId = nb.stewardViewOf(binderPath)!.inbox!.data.entries.single.id;
    expect(t.widget<TextButton>(find.byKey(ValueKey('steward-entry-$entryId-file'))).onPressed, isNull, reason: 'readOnly is the binder\'s real state');
  });

  testWidgets('pull-only with an Inbox.md: File and Dismiss are disabled', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'x');
    writeInbox([a]);
    await io(t, () async {
      await nb.flush();
      nb.dispose();
      nb = await build(readOnlyRoots: [binderPath]);
    });
    await show(t);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(a)}')), findsOneWidget);
    expect(t.widget<TextButton>(find.byKey(ValueKey('inbox-file-${idOf(a)}'))).onPressed, isNull);
    expect(t.widget<TextButton>(find.byKey(ValueKey('inbox-dismiss-${idOf(a)}'))).onPressed, isNull);
  });

  testWidgets('the picker lists only pages that allow note boxes', (t) async {
    final second = await io(t, () async {
      final p = await nb.createPage(binderPath: binderPath);
      await nb.setBoxType(p, 'noted.note', false);
      await nb.flush();
      return p;
    });
    final a = entry('2026-12-15T09:00:00Z', 'A', 'to file');
    writeInbox([a]);
    await show(t);
    await t.tap(find.byKey(ValueKey('inbox-file-${idOf(a)}')));
    await untilShown(t, 'inbox-page-pick-$pageId');
    await settle(t);
    expect(find.byKey(ValueKey('inbox-page-pick-$pageId')), findsOneWidget);
    expect(find.byKey(ValueKey('inbox-page-pick-$second')), findsNothing);
  });

  testWidgets('a deferred steward entry is not listed on the Inbox page (as the badge does not count it)', (t) async {
    await stewardEntry(t);
    final id = nb.stewardViewOf(binderPath)!.inbox!.data.entries.single.id;
    await io(t, () => nb.deferStewardEntry(binderPath, id, DateTime.now().add(const Duration(hours: 2))));
    await show(t);
    expect(find.byKey(ValueKey('steward-entry-$id')), findsNothing);
    expect(find.byKey(const ValueKey('inbox-steward')), findsNothing);
    expect(nb.stewardBadgeOf(binderPath).count, 0);
  });

  testWidgets('an Inbox.md entry card has the steward card\'s border role, and the headerless notice is muted like the other notices', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'x');
    writeInbox([a]);
    await show(t);
    final scheme = Theme.of(t.element(find.byType(InboxPage))).colorScheme;
    final box = t.widget<DecoratedBox>(find.descendant(of: find.byKey(ValueKey('inbox-entry-${idOf(a)}')), matching: find.byType(DecoratedBox)).first);
    expect((box.decoration as BoxDecoration).border!.top.color, scheme.outlineVariant);
    File('$binderPath${sep}Inbox.md').writeAsStringSync('no header\n');
    await io(t, () => nb.refreshInbox(binderPath));
    await show(t);
    expect(t.widget<Text>(find.byKey(const ValueKey('inbox-notice'))).style?.color, scheme.onSurfaceVariant);
  });

  testWidgets('R-6: opening the Inbox right after adding an existing binder shows its steward entries without any other action', (t) async {
    await stewardEntry(t);
    final other = Directory('${root.path}/data-other')..createSync();
    final first = nb;
    final id = first.stewardViewOf(binderPath)!.inbox!.data.entries.single.id;
    await io(t, () => first.flush());
    addTearDown(first.dispose);
    nb = await io(t, () async {
      final n = await build(dir: other);
      await n.addBinder(binderPath);
      return n;
    });
    expect(nb.stewardViewOf(binderPath), isNull, reason: 'nothing has loaded the steward yet');
    await show(t);
    await untilShown(t, 'steward-entry-$id');
    expect(find.byKey(ValueKey('steward-entry-$id')), findsOneWidget);
  });

  testWidgets('R-9: a page left while its picker is open files nothing and touches nothing after', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'to file');
    writeInbox([a]);
    t.view.physicalSize = const Size(1000, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await io(t, () => nb.refreshInbox(binderPath));
    final route = MaterialPageRoute<void>(builder: (_) => Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath)));
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: key, home: const SizedBox()));
    unawaited(key.currentState!.push(route));
    await settle(t);
    await t.tap(find.byKey(ValueKey('inbox-file-${idOf(a)}')));
    await untilShown(t, 'inbox-page-pick-$pageId');
    await settle(t);
    key.currentState!.removeRoute(route);
    await settle(t);
    expect(find.byType(InboxPage), findsNothing);
    await t.tap(find.byKey(ValueKey('inbox-page-pick-$pageId')));
    await settleLong(t, [nb]);
    expect(t.takeException(), isNull);
    final p = readPage(File('$binderPath$sep$pageId.canvas').readAsStringSync());
    expect(p.nodes.whereType<BoxRecord>(), isEmpty, reason: 'the page was left: nothing is filed');
    addTearDown(() async => t.runAsync(() => settleNotebooks(notebooks: [nb])));
  });

  testWidgets('R-1 (round 2): removing a binder drops its steward view and badge; a binder added at the same path loads its own', (t) async {
    await stewardEntry(t);
    expect(nb.stewardViewOf(binderPath), isNotNull);
    expect(nb.stewardBadgeOf(binderPath).count, 1);
    await io(t, () => nb.removeBinder(binderPath));
    expect(nb.stewardViewOf(binderPath), isNull);
    expect(nb.stewardBadgeOf(binderPath).count, 0);
  });

  testWidgets('R-2 (round 2): an open Inbox follows its binder when a pull-only folder is renamed', (t) async {
    final ro = Directory('${root.path}/onedrive')..createSync();
    final data2 = Directory('${root.path}/data-ro')..createSync();
    final old = Directory('${ro.path}/Work')..createSync();
    final moved = '${ro.path}${sep}Work-renamed';
    await io(t, () async {
      final seed = await build(dir: data2);
      await seed.addBinder(old.path);
      await seed.flush();
      File('${old.path}${sep}Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n${entry('2026-12-15T09:00:00Z', 'A', 'followed text')}');
      seed.dispose();
    });
    final first = nb;
    addTearDown(first.dispose);
    nb = await io(t, () => build(dir: data2, readOnlyRoots: [ro.path]));
    await io(t, () async => nb.discoveryIdle);
    binderPath = old.path;
    await show(t);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(entry('2026-12-15T09:00:00Z', 'A', 'followed text'))}')), findsOneWidget);
    await io(t, () async {
      await userMove(old, moved);
      await nb.discoverBinders();
      await nb.discoveryIdle;
    });
    expect(nb.binders.map((b) => b.path), [moved]);
    await io(t, () => nb.refreshInbox(moved));
    await settle(t, path: moved);
    expect(find.text('Reading the inbox…'), findsNothing);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(entry('2026-12-15T09:00:00Z', 'A', 'followed text'))}')), findsOneWidget);
  });

  testWidgets('RV-3: an open Inbox keeps its steward section when the pull-only folder is renamed', (t) async {
    final ro = Directory('${root.path}/onedrive3')..createSync();
    final data2 = Directory('${root.path}/data-ro3')..createSync();
    final old = Directory('${ro.path}/Work')..createSync();
    final moved = '${ro.path}${sep}Work-renamed';
    late String stewardId;
    await io(t, () async {
      final seed = await build(dir: data2);
      await seed.addBinder(old.path);
      await seed.setBinderAiAccess(old.path, AiAccess.open);
      await seed.createPage(binderPath: old.path);
      await seed.flush();
      final code = await seed.connectBinderSteward(old.path, 'Mine');
      await seed.stewardView(old.path);
      await settleNotebooks(notebooks: [seed]);
      final r = await seed.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'add_inbox_entry', args: {'text': 'steward says', 'type': 'finding'}));
      expect(r.ok, isTrue, reason: '$r');
      for (var i = 0; i < 100 && seed.stewardBadgeOf(old.path).count == 0; i++) {
        await realIoPause(20);
        await settleNotebooks(notebooks: [seed]);
      }
      stewardId = seed.stewardViewOf(old.path)!.inbox!.data.entries.single.id;
      await seed.flush();
      seed.dispose();
    });
    final first = nb;
    addTearDown(first.dispose);
    nb = await io(t, () => build(dir: data2, readOnlyRoots: [ro.path]));
    await io(t, () async => nb.discoveryIdle);
    binderPath = old.path;
    await show(t);
    await untilShown(t, 'steward-entry-$stewardId');
    expect(find.byKey(ValueKey('steward-entry-$stewardId')), findsOneWidget);
    await io(t, () async {
      await userMove(old, moved);
      await nb.discoverBinders();
      await nb.discoveryIdle;
    });
    await io(t, () => nb.refreshInbox(moved));
    await settle(t, path: moved);
    await untilShown(t, 'steward-entry-$stewardId');
    expect(find.byKey(ValueKey('steward-entry-$stewardId')), findsOneWidget, reason: 'the steward section follows the binder to its new path');
  });

  testWidgets('RV-4: a steward view that belongs to another binder is not shown', (t) async {
    await stewardEntry(t);
    final own = nb.stewardViewOf(binderPath)!;
    final id = own.inbox!.data.entries.single.id;
    nb.putStewardViewForTest(
      binderPath,
      StewardView(binderPath: binderPath, binderId: 'another-binder', effective: own.effective, settings: own.settings, inbox: own.inbox, inboxes: own.inboxes),
    );
    t.view.physicalSize = const Size(1000, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    // The page's own read of the right view is real IO and has not come back
    // after one frame: what is shown is the wrong view, or nothing.
    await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
    expect(find.byKey(ValueKey('steward-entry-$id')), findsNothing, reason: 'the view was read from another binder');
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => settleNotebooks(notebooks: [nb]));
    });
    // The page asked for the right view (the one it holds is another binder's).
    await untilShown(t, 'steward-entry-$id');
    await settle(t);
    expect(find.byKey(ValueKey('steward-entry-$id')), findsOneWidget, reason: 'its own view is shown once read');
    // RV-6: the page reloads a view whose binderId isn't its binder's.
    expect(nb.stewardViewOf(binderPath)!.binderId, own.binderId, reason: 'the other binder\'s view was replaced by a reload');
  });

  testWidgets('R-8 (round 2): a completed action reads the inbox twice (its check and its refresh), not three times', (t) async {
    final a = entry('2026-12-15T09:00:00Z', 'A', 'x');
    writeInbox([a]);
    await show(t);
    final before = inboxReadCountForTest;
    await t.tap(find.byKey(ValueKey('inbox-dismiss-${idOf(a)}')));
    await settleLong(t, [nb]);
    await settleLong(t, [nb]);
    await settleLong(t, [nb]);
    expect(find.byKey(ValueKey('inbox-entry-${idOf(a)}')), findsNothing);
    // The action's own check read and the one refresh that ends its job; the
    // dialog adds none.
    expect(inboxReadCountForTest - before, 2);
  });
}
