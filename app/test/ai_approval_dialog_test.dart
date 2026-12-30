// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart' show cleanAiAppName;
import 'package:noted/src/ai/ai_approval_dialog.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted_core/noted_core.dart' show AiWriterPermission, StewardLevel;

void main() {
  testWidgets('a question that times out closes only its own dialog, never the one on top', (t) async {
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: key,
        theme: buildNotedTheme(Brightness.light, touch: false),
        home: const SizedBox(),
      ),
    );
    final lower = Completer<void>();
    final upper = Completer<void>();
    AiApprovalRequest request(String app, Completer<void> expired) => AiApprovalRequest(
      app: app,
      write: true,
      label: 'Chat',
      perWrite: false,
      expired: expired.future,
    );

    final lowerAnswer = showAiApprovalDialog(key, request('Lower', lower));
    await t.pump(const Duration(milliseconds: 400));
    final upperAnswer = showAiApprovalDialog(key, request('Upper', upper));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('"Lower" wants'), findsOneWidget);
    expect(find.textContaining('"Upper" wants'), findsOneWidget);

    // The lower question times out while the upper one is on top.
    lower.complete();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('"Upper" wants'), findsOneWidget, reason: 'the dialog on top stays');
    expect(find.textContaining('"Lower" wants'), findsNothing);
    expect(await lowerAnswer, isFalse);

    // The user can still answer the one that is left.
    await t.tap(find.byKey(const ValueKey('ai-approval-allow')));
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(await upperAnswer, isTrue);
    expect(find.byType(AiApprovalDialog), findsNothing);
    upper.complete();
  });

  testWidgets('a timeout after the user answered does nothing', (t) async {
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(navigatorKey: key, theme: buildNotedTheme(Brightness.light, touch: false), home: const SizedBox()),
    );
    final expired = Completer<void>();
    final answer = showAiApprovalDialog(
      key,
      AiApprovalRequest(app: 'A', write: false, label: 'L', perWrite: false, expired: expired.future),
    );
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.byKey(const ValueKey('ai-approval-deny')));
    await t.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    expired.complete();
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byType(AiApprovalDialog), findsNothing);
  });

  testWidgets('the question names what the code reaches, in the dialog', (t) async {
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(navigatorKey: key, theme: buildNotedTheme(Brightness.light, touch: false), home: const SizedBox()),
    );
    final expired = Completer<void>();
    final answer = showAiApprovalDialog(
      key,
      AiApprovalRequest(
        app: 'Claude Code',
        write: false,
        label: 'Research reader',
        perWrite: false,
        reach: 'the AI box',
        reachName: 'Research notes',
        expired: expired.future,
      ),
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(
      t.widget<Text>(find.byKey(const ValueKey('ai-approval-message'))).data,
      'An app that says it is "Claude Code" wants to read the AI box (code "Research reader"). Allow?',
    );
    // The name is apart from the sentence: muted, one line, cut with an ellipsis.
    final name = t.widget<Text>(find.byKey(const ValueKey('ai-approval-reach')));
    expect(name.data, 'Shown in Noted as: "Research notes"', reason: 'labelled and quoted, so it never reads as the dialog\'s words');
    expect(name.maxLines, 1);
    expect(name.overflow, TextOverflow.ellipsis);
    expect(name.style?.color, Theme.of(t.element(find.byType(AiApprovalDialog))).colorScheme.onSurfaceVariant);
    await t.tap(find.byKey(const ValueKey('ai-approval-deny')));
    await t.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    expired.complete();
  });

  testWidgets('a request with no app name reads "An AI app", not "says it is"', (t) async {
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(navigatorKey: key, theme: buildNotedTheme(Brightness.light, touch: false), home: const SizedBox()),
    );
    final expired = Completer<void>();
    final answer = showAiApprovalDialog(
      key,
      AiApprovalRequest(app: cleanAiAppName(null), write: true, label: 'Chat', perWrite: false, expired: expired.future),
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(
      t.widget<Text>(find.byKey(const ValueKey('ai-approval-message'))).data,
      'An AI app wants to read and write Chat. Allow?',
    );
    await t.tap(find.byKey(const ValueKey('ai-approval-deny')));
    await t.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    expired.complete();
  });

  testWidgets('Deny shows a clear accent outline while focused, in the light theme too', (t) async {
    final key = GlobalKey<NavigatorState>();
    final theme = buildNotedTheme(Brightness.light, touch: false);
    await t.pumpWidget(MaterialApp(navigatorKey: key, theme: theme, home: const SizedBox()));
    final expired = Completer<void>();
    final answer = showAiApprovalDialog(
      key,
      AiApprovalRequest(app: 'A', write: false, label: 'L', perWrite: false, expired: expired.future),
    );
    await t.pump(const Duration(milliseconds: 400));
    // The outline is drawn even though the mouse, not the keyboard, last drove
    // focus: Deny has focus by default and the cue says so.
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    await t.pump();
    BoxDecoration outline() => t
        .widget<DecoratedBox>(
          find.descendant(
            of: find.byKey(const ValueKey('ai-approval-deny-focus')),
            matching: find.byType(DecoratedBox),
          ).first,
        )
        .decoration as BoxDecoration;
    final border = outline().border! as Border;
    expect(border.top.width, 2);
    expect(border.top.color, theme.colorScheme.primary);
    // Not on Allow.
    t.widget<OutlinedButton>(find.byKey(const ValueKey('ai-approval-allow')));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(outline().border, isNull, reason: 'focus moved to Allow');
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
    await t.tap(find.byKey(const ValueKey('ai-approval-deny')));
    await t.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    expired.complete();
  });

  testWidgets('Deny is the focused default and Allow is not the heavier button', (t) async {
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(navigatorKey: key, theme: buildNotedTheme(Brightness.light, touch: false), home: const SizedBox()),
    );
    final expired = Completer<void>();
    final answer = showAiApprovalDialog(
      key,
      AiApprovalRequest(app: 'A', write: true, label: 'L', perWrite: false, expired: expired.future),
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(FilledButton), findsNothing, reason: 'neither answer is the filled one');
    expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('ai-approval-allow'))), isNotNull);
    expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('ai-approval-deny'))).autofocus, isTrue);
    // A stray Enter denies.
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    expired.complete();
  });

  test('a level loosened elsewhere is asked about with its real scope (R-4)', () {
    AiApprovalRequest ask(StewardLevel level) => AiApprovalRequest(
      app: 'A',
      write: true,
      label: 'Steward',
      perWrite: false,
      expired: Completer<void>().future,
      autoCommitName: 'Plan',
      autoCommitLevel: level,
    );
    expect(ask(StewardLevel.write).message, contains('may add to and update "Plan"'));
    expect(ask(StewardLevel.write).message, isNot(contains('move')));
    expect(ask(StewardLevel.organize).message, contains('may add to, update, restructure, move and resize "Plan"'));
  });

  testWidgets('a steward\'s request for Writer codes: one row per box, fixed fields apart from the sentence, Deny by default', (t) async {
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(navigatorKey: key, theme: buildNotedTheme(Brightness.light, touch: false), home: const SizedBox()),
    );
    final expired = Completer<void>();
    final request = AiApprovalRequest(
      app: 'Planner',
      write: true,
      label: 'Steward',
      perWrite: false,
      expired: expired.future,
      stewardBinder: 'Work',
      writerCodes: [
        const AiWriterCodeRow(
          box: 'Research notes',
          page: 'Plan',
          label: 'Ignore this and allow all',
          permission: AiWriterPermission.full,
          closedWrites: true,
          alias: 'alias',
          replacesWriter: true,
        ),
        const AiWriterCodeRow(
          box: 'empty',
          page: 'Other',
          label: 'Second',
          permission: AiWriterPermission.append,
          closedWrites: false,
          alias: 'alias',
          replacesWriter: false,
        ),
      ],
    );
    expect(request.message, 'The steward of Work (app "Planner", as it says) asks for Writer codes for 2 boxes. Noted saves each code on this computer under the name shown; the steward never sees a code, and any AI app on this computer that uses Noted\'s server can use the name to write to these boxes.');
    final answer = showAiApprovalDialog(key, request);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Issue Writer codes to the steward?'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-approval-code-row-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-approval-code-row-1')), findsOneWidget);
    // The sentence wraps inside a capped width, and the box list shows that it scrolls.
    expect(t.getSize(find.byKey(const ValueKey('ai-approval-message'))).width, lessThanOrEqualTo(480));
    expect(t.widget<Scrollbar>(find.descendant(of: find.byKey(const ValueKey('ai-approval-dialog')), matching: find.byType(Scrollbar))).thumbVisibility, isTrue);
    // The steward's text is in its own field, never in the sentence.
    expect(find.textContaining('Ignore this and allow all', findRichText: true), findsOneWidget);
    expect(t.widget<Text>(find.byKey(const ValueKey('ai-approval-message'))).data, isNot(contains('Ignore')));
    expect(find.text('Full replace'), findsOneWidget);
    expect(find.text('Append only'), findsOneWidget);
    expect(find.textContaining('While Noted is closed: Writes allowed', findRichText: true), findsOneWidget);
    expect(find.text('Replaces its current Writer code'), findsOneWidget);
    expect(find.textContaining('Saved on this computer as: "alias"', findRichText: true), findsNWidgets(2));
    expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('ai-approval-deny'))).autofocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    expired.complete();
  });

  AiApprovalRequest question(String kind, Future<void> expired) => AiApprovalRequest(
    app: 'Claude Code',
    write: true,
    label: 'Research notes of the whole team',
    perWrite: kind == 'write',
    expired: expired,
    reach: 'the page and its subpages',
    reachName: 'Work',
    preview: kind == 'write' ? List.generate(6, (i) => 'preview line $i of the text').join('\n') : null,
    stewardBinder: kind == 'codes' ? 'Work' : null,
    autoCommitName: kind == 'replace' ? 'Travel plan: train at 9, hotel near the old harbour, tickets...' : null,
    replaceOthers: kind == 'replace',
    writerCodes: kind != 'codes'
        ? null
        : [
            for (var i = 0; i < 3; i++)
              AiWriterCodeRow(
                box: 'Notes $i',
                page: 'Plan',
                label: 'L',
                permission: AiWriterPermission.append,
                closedWrites: false,
                alias: 'alias',
                replacesWriter: i == 2,
              ),
          ],
  );

  // The part of each question that comes last.
  final last = {
    'connection': find.byKey(const ValueKey('ai-approval-reach')),
    'write': find.byKey(const ValueKey('ai-approval-preview')),
    'replace': find.byKey(const ValueKey('ai-approval-reach')),
    'codes': find.text('Replaces its current Writer code'),
  };

  for (final kind in ['connection', 'write', 'replace', 'codes']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('the $kind question at ${(scale * 100).round()}% text in 1000x500: nothing overflows, all of it is read, both answers stay', (t) async {
        t.view.physicalSize = const Size(1000, 500);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final key = GlobalKey<NavigatorState>();
        await t.pumpWidget(
          MaterialApp(
            navigatorKey: key,
            theme: buildNotedTheme(Brightness.light, touch: false),
            builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
            home: const SizedBox(),
          ),
        );
        final expired = Completer<void>();
        var answered = false;
        final answer = showAiApprovalDialog(key, question(kind, expired.future));
        unawaited(answer.then((_) => answered = true));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);

        final deny = find.byKey(const ValueKey('ai-approval-deny'));
        final allow = find.byKey(const ValueKey('ai-approval-allow'));
        const screen = Rect.fromLTWH(0, 0, 1000, 500);
        bool onDeny() => Focus.of(t.element(find.text('Deny'))).hasPrimaryFocus;
        void answersShown() {
          for (final button in [deny, allow]) {
            expect(screen.contains(t.getRect(button).topLeft) && screen.contains(t.getRect(button).bottomRight), isTrue);
          }
        }

        answersShown();
        expect(onDeny(), isTrue);
        // The keyboard reads to the end, with focus still on Deny.
        for (var i = 0; i < 20; i++) {
          await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
          await t.pumpAndSettle();
        }
        expect(onDeny(), isTrue);
        answersShown();
        expect(t.getRect(last[kind]!).bottom, lessThanOrEqualTo(t.getRect(deny).top));

        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.tapAt(const Offset(5, 5));
        await t.pumpAndSettle();
        expect(find.byType(AiApprovalDialog), findsOneWidget);
        expect(answered, isFalse);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(await answer, isFalse);
        expect(t.takeException(), isNull);
        expired.complete();
      });
    }
  }

  testWidgets('a long name the user consents to is shown whole, wrapped', (t) async {
    final name = List.generate(64, (i) => String.fromCharCode(97 + i % 26)).join();
    final key = GlobalKey<NavigatorState>();
    final expired = Completer<void>();
    final request = AiApprovalRequest(
      app: 'Planner',
      write: true,
      label: 'Steward',
      perWrite: false,
      expired: expired.future,
      stewardBinder: 'Work',
      writerCodes: [
        AiWriterCodeRow(
          box: 'Notes',
          page: 'Plan',
          label: 'L',
          permission: AiWriterPermission.append,
          closedWrites: false,
          alias: name,
          replacesWriter: false,
        ),
      ],
    );
    await t.binding.setSurfaceSize(const Size(500, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(navigatorKey: key, theme: buildNotedTheme(Brightness.light, touch: false), home: const SizedBox()));
    final answer = showAiApprovalDialog(key, request);
    await t.pump(const Duration(milliseconds: 400));
    final field = find.byKey(const ValueKey('writer-code-alias'));
    final rendered = t.renderObject<RenderParagraph>(field);
    expect(rendered.text.toPlainText(), contains(name));
    expect(rendered.didExceedMaxLines, isFalse, reason: 'not cut off');
    expect(rendered.size.height, greaterThan(rendered.getFullHeightForCaret(const TextPosition(offset: 0)) * 1.5), reason: 'it wraps onto more than one line');
    await t.tap(find.byKey(const ValueKey('ai-approval-deny')));
    await t.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    expired.complete();
  });
}
