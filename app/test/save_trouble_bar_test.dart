// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show ByteData, FontLoader, LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted/src/save_trouble_bar.dart';
import 'package:noted/src/sidebar_row.dart';
import 'package:noted_core/noted_core.dart' show Bounds;

import 'support/trouble_world.dart';

// A notebook with a bar and nothing else.
class _Troubled extends ChangeNotifier implements Notebook {
  _Troubled(this.trouble);
  @override
  TroubleState trouble;
  final List<Completer<void>> retries = [];

  @override
  Future<void> retrySave() {
    retries.add(Completer<void>());
    return retries.last.future;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const String _place = 'Quarterly planning and field research notes 2026';

void main() {
  late TroubleWorld w;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });

  tearDown(() => w.dispose());

  Widget host(Widget child) => MaterialApp(
    theme: buildNotedTheme(Brightness.light, touch: false),
    home: Scaffold(body: child),
  );

  testWidgets(
    'a failing save shows the bar with Retry, Save a copy and Discard changes',
    (tester) async {
      late Notebook nb;
      await tester.runAsync(() async {
        nb = w.make(pick: () async => null);
        await w.editedPage(nb);
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
      });
      await tester.pumpWidget(
        host(
          ListenableBuilder(
            listenable: nb,
            builder: (_, _) => SaveTroubleBar(notebook: nb),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('save-trouble-bar')), findsOneWidget);
      expect(
        find.textContaining("Couldn't save this page: Access is denied"),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('save-trouble-retry')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('save-trouble-discard')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('save-trouble-text')), findsNothing);
      // Retry with the failure gone clears the bar.
      await tester.runAsync(() async {
        w.storeFor(w.pages).failWith = null;
        await nb.retrySave();
      });
      await tester.pump();
      expect(find.byKey(const ValueKey('save-trouble-bar')), findsNothing);
    },
  );

  testWidgets(
    'when recovery fails too the warning stays, names the cause, and expands to the advice',
    (tester) async {
      late Notebook nb;
      await tester.runAsync(() async {
        nb = w.make(pick: () async => null);
        await w.editedPage(nb);
        // The recovery folder is a file: nothing can be written there.
        w.rec.parent.createSync(recursive: true);
        File(w.rec.path).writeAsStringSync('in the way');
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
        await Future<void>.delayed(
          const Duration(milliseconds: 300),
        ); // the cause check
      });
      await tester.pumpWidget(
        host(
          ListenableBuilder(
            listenable: nb,
            builder: (_, _) => SaveTroubleBar(notebook: nb),
          ),
        ),
      );
      expect(
        find.textContaining("Noted can't save anything on this computer"),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('save-trouble-cause')), findsOneWidget);
      expect(find.byKey(const ValueKey('save-trouble-advice')), findsNothing);
      expect(find.byKey(const ValueKey('save-trouble-copy')), findsOneWidget);
      expect(find.byKey(const ValueKey('save-trouble-text')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('save-trouble-expand')));
      await tester.pump();
      expect(find.byKey(const ValueKey('save-trouble-advice')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('save-trouble-expand')));
      await tester.pump();
      expect(find.byKey(const ValueKey('save-trouble-advice')), findsNothing);
      expect(
        find.byKey(const ValueKey('save-trouble-bar')),
        findsOneWidget,
        reason: 'collapsing keeps the warning',
      );
    },
  );

  testWidgets(
    'the question "Your changes will be lost" has Cancel as the default and the filled button',
    (tester) async {
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: key, home: const SizedBox()),
      );
      final answer = showTroubleQuestion(
        key,
        UserQuestion.leaveAndLose,
        'Notes',
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Your changes will be lost'), findsOneWidget);
      final cancel = tester.widget<FilledButton>(
        find.byKey(const ValueKey('trouble-question-cancel')),
      );
      expect(cancel.autofocus, isTrue);
      await tester.tap(find.byKey(const ValueKey('trouble-question-cancel')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(await answer, isFalse);
    },
  );

  testWidgets(
    'the question names Save a copy elsewhere for a page, and not for a title or a background that waits',
    (tester) async {
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: key, home: const SizedBox()),
      );
      for (final (q, named) in [
        (UserQuestion.leaveAndLose, findsOneWidget),
        (UserQuestion.leaveAndLoseSettings, findsNothing),
      ]) {
        final answer = showTroubleQuestion(key, q, 'Notes (background)');
        await tester.pumpAndSettle();
        expect(find.textContaining('"Notes (background)"'), findsOneWidget);
        expect(find.textContaining('Save a copy elsewhere'), named);
        await tester.tap(find.byKey(const ValueKey('trouble-question-cancel')));
        await tester.pumpAndSettle();
        expect(await answer, isFalse);
      }
    },
  );

  group('Discard changes', () {
    late Notebook nb;
    late String id;
    final question = find.byKey(const ValueKey('trouble-question-discardChanges'));
    final bar = find.byKey(const ValueKey('save-trouble-bar'));

    // The open page has one box that could not be saved, and its Discard
    // changes was pressed.
    Future<void> press(WidgetTester t) async {
      await t.runAsync(() async {
        nb = w.make(pick: () async => null);
        id = await w.editedPage(nb);
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
      });
      final key = GlobalKey<NavigatorState>();
      nb.questioner = (q, title) => showTroubleQuestion(key, q, title);
      await t.pumpWidget(
        MaterialApp(
          navigatorKey: key,
          home: Scaffold(
            body: ListenableBuilder(listenable: nb, builder: (_, _) => SaveTroubleBar(notebook: nb)),
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('save-trouble-discard')));
      await t.pumpAndSettle();
    }

    testWidgets('asks before it throws the text away; Enter and Escape are Cancel', (t) async {
      await press(t);
      for (final no in [LogicalKeyboardKey.enter, LogicalKeyboardKey.escape]) {
        expect(question, findsOneWidget);
        expect(find.textContaining('will be lost'), findsOneWidget);
        await t.sendKeyEvent(no);
        await t.pumpAndSettle();
        expect(question, findsNothing);
        expect(bar, findsOneWidget);
        expect(boxCount(nb.current!.page), 1);
        expect(w.recFiles(), hasLength(1));
        await t.tap(find.byKey(const ValueKey('save-trouble-discard')));
        await t.pumpAndSettle();
      }
    });

    testWidgets('discards once the user says so', (t) async {
      await press(t);
      final before = nb.current;
      await t.tap(find.byKey(const ValueKey('trouble-question-yes')));
      // Frames for the dialog, real time for the files, until the page opened again.
      for (var i = 0; i < 400 && (nb.current == null || identical(nb.current, before)); i++) {
        await t.pump(const Duration(milliseconds: 10));
        // no-fixed-wait: one turn of a loop that ends on its condition.
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      }
      await t.pumpAndSettle();
      expect(bar, findsNothing);
      expect(boxCount(nb.current!.page), 0);
      expect(w.recFiles(), isEmpty);
    });

    testWidgets('discards nothing when another page opened while it asked', (t) async {
      await press(t);
      await t.runAsync(() async {
        await nb.createPage();
        nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
        await nb.flush();
      });
      final other = nb.current;
      expect(nb.trouble.isTrouble, isTrue);
      await t.tap(find.byKey(const ValueKey('trouble-question-yes')));
      await t.pumpAndSettle();
      expect(identical(nb.current, other), isTrue);
      expect(boxCount(nb.current!.page), 1);
      expect(nb.current!.readOnly, isFalse);
      expect(w.recFiles(), hasLength(2));
      expect(nb.currentId, isNot(id));
    });
  });

  testWidgets('the kept-changes notice lasts about 30 seconds and has Show', (
    tester,
  ) async {
    var shown = false;
    final bar = keptNoticeBar(
      const KeptNotice(pageId: 'p', title: 'T', reason: 'it is locked'),
      () => shown = true,
    );
    expect(bar.duration, const Duration(seconds: 30));
    expect(bar.action!.label, 'Show');
    bar.action!.onPressed();
    expect(shown, isTrue);
  });

  testWidgets('the kept notice of a held folder uses the banner\'s promise', (tester) async {
    Future<String> textOf(KeptNotice n) async {
      await tester.pumpWidget(host(keptNoticeBar(n, () {}).content));
      return tester.widget<Text>(find.byType(Text)).data!;
    }

    expect(
      await textOf(
        const KeptNotice(
          pageId: 'p',
          title: 'T',
          reason: 'its folder now holds another binder',
          promise: 'Your changes are kept and are saved in this folder if you choose Use this binder.',
        ),
      ),
      'Couldn\'t save "T" (its folder now holds another binder). '
      'Your changes are kept and are saved in this folder if you choose Use this binder.',
    );
    expect(
      await textOf(const KeptNotice(pageId: 'p', title: 'T', reason: 'it is locked')),
      'Couldn\'t save "T" (it is locked). Your changes are kept in local recovery and will be saved when it works again.',
    );
  });

  const failing = TroubleState(TroubleKind.failing, pageId: 'p', title: 'T', reason: "the drive isn't responding", kept: true);

  testWidgets('the bar says of edits that are not kept that they are in this window only, and nothing when it does not know', (tester) async {
    for (final (kept, says) in [(false, ' Your latest changes are in this window only: keep Noted open. Noted keeps trying to save them.'), (null, '')]) {
      final nb = _Troubled(TroubleState(TroubleKind.failing, pageId: 'p', title: 'T', reason: "the drive isn't responding", kept: kept));
      await tester.pumpWidget(host(SaveTroubleBar(notebook: nb)));
      expect(find.text("Couldn't save this page: the drive isn't responding.$says"), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      nb.dispose();
    }
  });

  testWidgets('the bar says that the changes are kept, and Retry that it is trying and what came of it', (tester) async {
    final nb = _Troubled(failing);
    await tester.pumpWidget(host(ListenableBuilder(listenable: nb, builder: (_, _) => SaveTroubleBar(notebook: nb))));
    expect(
      find.text("Couldn't save this page: the drive isn't responding. Your changes are kept on this device, and Noted keeps trying to save them."),
      findsOneWidget,
    );
    final retry = find.byKey(const ValueKey('save-trouble-retry'));
    String label() => tester.widget<Text>(find.descendant(of: retry, matching: find.byType(Text))).data!;
    expect(label(), 'Retry');
    await tester.tap(retry);
    await tester.pump(const Duration(minutes: 1));
    expect(label(), 'Trying…', reason: 'for as long as the drive takes');
    await tester.tap(retry);
    expect(nb.retries, hasLength(1), reason: 'one at a time');
    nb.retries.single.complete();
    await tester.pumpAndSettle();
    expect(label(), 'Retry');
    expect(find.text('Still not saved. Noted keeps trying.'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(retry)).removeCurrentSnackBar();
    await tester.pump();
    // One that works says nothing: the bar goes.
    await tester.tap(retry);
    nb.trouble = TroubleState.saved;
    nb.retries.last.complete();
    nb.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('save-trouble-bar')), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    await tester.pumpWidget(const SizedBox());
    nb.dispose();
  });

  // The app's own font: the one that tests use is much wider.
  Future<void> loadInter() async {
    final font = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter/Inter-$w.ttf').readAsBytesSync())));
    }
    await font.load();
  }

  group('text twice as large on', () {
    for (final (name, size) in [('a phone', const Size(390, 844)), ('a small phone', const Size(360, 640)), ('a phone on its side', const Size(844, 390))]) {
      Future<void> show(WidgetTester tester, Widget body, {GlobalKey<NavigatorState>? navigator}) async {
        await tester.runAsync(loadInter);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigator,
            theme: buildNotedTheme(Brightness.light, touch: true),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(body: body),
          ),
        );
      }

      // The last line of [text] can be brought on screen, inside what scrolls it.
      Future<void> expectAllReadable(WidgetTester tester, Finder text) async {
        final view = find.ancestor(of: text, matching: find.byType(Scrollable)).first;
        await tester.drag(view, const Offset(0, -5000));
        await tester.pumpAndSettle();
        final end = tester.getRect(text).bottom;
        expect(end, lessThanOrEqualTo(tester.getRect(view).bottom + 0.5));
        expect(end, lessThanOrEqualTo(size.height));
        expect(tester.takeException(), isNull);
      }

      testWidgets('$name: the buttons of the preview are in sight below its text', (tester) async {
        final nb = _Troubled(
          const TroubleState(
            TroubleKind.preview,
            pageId: 'p',
            title: 'T',
            reason: "the edits wait for $_place (laptop copy), which isn't available. A copy of this page is in $_place",
            apart: true,
            canDiscardKept: true,
          ),
        );
        await show(tester, Column(children: [SaveTroubleBar(notebook: nb), const Expanded(child: SizedBox())]));
        expect(tester.takeException(), isNull);
        final bar = tester.getRect(find.byKey(const ValueKey('save-trouble-bar')));
        expect(bar.height, lessThanOrEqualTo(size.height * 2 / 5 + 0.5));
        expect(find.byKey(const ValueKey('save-trouble-retry')).hitTestable(), findsOneWidget, reason: 'with nothing scrolled');
        final keys = ['retry', 'copy', 'text', 'discard-kept'];
        for (final k in keys) {
          final button = find.byKey(ValueKey('save-trouble-$k'));
          if (size.height > 800) expect(button.hitTestable(), findsOneWidget, reason: k);
          await tester.ensureVisible(button);
          await tester.pumpAndSettle();
          expect(button.hitTestable(), findsOneWidget, reason: k);
        }
        final text = find.textContaining('Changes kept in local recovery');
        expect(text.hitTestable(at: Alignment.topLeft), findsOneWidget);
        await expectAllReadable(tester, text);
        await tester.pumpWidget(const SizedBox());
        nb.dispose();
      });

      testWidgets('$name: all of the Discard question can be read', (tester) async {
        final key = GlobalKey<NavigatorState>();
        await show(tester, const SizedBox(), navigator: key);
        final answer = showTroubleQuestion(key, UserQuestion.discardWaiting, '"Its other title" in $_place (laptop copy)');
        await tester.pumpAndSettle();
        await expectAllReadable(tester, find.textContaining('The changes are for the page'));
        final yes = find.byKey(const ValueKey('trouble-question-yes'));
        expect(yes.hitTestable(), findsOneWidget);
        await tester.tap(yes);
        await tester.pumpAndSettle();
        expect(await answer, isTrue);
      });

      testWidgets('$name: all of the notice about a page that was left can be read', (tester) async {
        var shown = false;
        await show(tester, const SizedBox());
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).showSnackBar(
          keptNoticeBar(const KeptNotice(pageId: 'p', title: 'Field notes', reason: "the drive isn't responding"), () => shown = true, largeText: true),
        );
        await tester.pumpAndSettle();
        final text = find.textContaining('Field notes');
        expect(tester.getRect(find.byType(SnackBar)).top, greaterThanOrEqualTo(0));
        expect(text.hitTestable(at: Alignment.topLeft), findsOneWidget, reason: 'its start is in sight');
        await expectAllReadable(tester, text);
        await tester.tap(find.text('Show').hitTestable());
        expect(shown, isTrue);
        await tester.pumpAndSettle();
      });
    }

    testWidgets('a phone: the row of kept edits says all of its reason', (tester) async {
      const reason = "Recovery is waiting: the edits wait for $_place (laptop copy), which isn't available. A copy of this page is in $_place.";
      await tester.runAsync(loadInter);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildNotedTheme(Brightness.light, touch: true),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(width: 264, child: SidebarRow(title: 'Its other title', status: reason, wholeStatus: true)),
            ),
          ),
        ),
      );
      final line = tester.renderObject<RenderParagraph>(find.descendant(of: find.text(reason), matching: find.byType(RichText)));
      expect(line.didExceedMaxLines, isFalse);
      expect(line.size.height, greaterThan(10 * 32), reason: 'set-up: more than ten lines');
    });
  });

  testWidgets('"Noted is already open." has Quit', (tester) async {
    await tester.pumpWidget(const AlreadyOpenApp());
    expect(find.text('Noted is already open.'), findsOneWidget);
    expect(find.byKey(const ValueKey('already-open-quit')), findsOneWidget);
  });
}
