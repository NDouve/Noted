// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_ai/noted_box_ai.dart';

// The code dialog's "Save for a local AI as..." (0272).

const _code = 'noted_0123456789abcdef_madeUpKeyForTheTestOnly';

void main() {
  late List<(String, AiAliasHolder?)> saves;
  late AiAliasHolder? holder;
  late AiAliasOutcome outcome;
  var done = 0;

  AiAliasOffer offer() => AiAliasOffer(
    check: (name) async => holder,
    save: (name, seen) async {
      saves.add((name, seen));
      return outcome;
    },
  );

  Future<void> show(
    WidgetTester tester, {
    AiAliasOffer? o,
    String? prefill,
    List<String> alsoRemoved = const [],
  }) async {
    saves = [];
    holder = null;
    outcome = const AiAliasOutcome.saved();
    done = 0;
    await tester.pumpWidget(const SizedBox()); // a fresh dialog state
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiCodeDialog(
            label: 'Box',
            code: _code,
            keyPrefix: 'd',
            copyKey: 'd-copy',
            onDone: () => done++,
            offer: o,
            prefill: prefill,
            alsoRemoved: alsoRemoved,
          ),
        ),
      ),
    );
  }

  testWidgets('without an offer there is no alias field', (tester) async {
    await show(tester);
    expect(find.byKey(const ValueKey('d-alias')), findsNothing);
    expect(find.text(_code), findsOneWidget);
  });

  testWidgets('a name is saved, then the code is hidden behind Show', (
    tester,
  ) async {
    await show(tester, o: offer());
    await tester.enterText(find.byKey(const ValueKey('d-alias')), '  Chat A ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('d-alias-save')));
    await tester.pumpAndSettle();
    expect(saves, [('Chat A', null)]);
    expect(find.byKey(const ValueKey('d-alias-saved')), findsOneWidget);
    expect(find.text(_code), findsNothing, reason: 'hidden once saved');
    expect(find.byKey(const ValueKey('d-hidden')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('d-show')));
    await tester.pump();
    expect(find.text(_code), findsOneWidget);
  });

  testWidgets('once saved the dialog says it once: Saved as, no second sentence, and the note stays true', (tester) async {
    await show(tester, o: offer());
    expect(find.textContaining('Copy it now'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Chat A');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('d-alias-save')));
    await tester.pumpAndSettle();
    expect(find.text('Saved as "Chat A"'), findsOneWidget);
    expect(find.text('Hidden.'), findsOneWidget);
    expect(find.textContaining('It is saved on this computer as'), findsNothing);
    expect(find.textContaining('Copy it now'), findsNothing, reason: 'the code is shown until the dialog closes, not once');
    expect(find.textContaining('Shown here until you close this dialog'), findsOneWidget);
  });

  testWidgets('Show and Hide are the same width, so the row does not re-wrap', (tester) async {
    await show(tester, o: offer());
    await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Chat A');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('d-alias-save')));
    await tester.pumpAndSettle();
    final shown = tester.getSize(find.byKey(const ValueKey('d-show'))).width;
    await tester.tap(find.byKey(const ValueKey('d-show')));
    await tester.pump();
    expect(find.text('Hide'), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('d-show'))).width, shown);
    expect(shown, 88, reason: 'the minimum width, not the width of the word');
  });

  testWidgets('with large text the Show button grows to its word instead of clipping it', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1600, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await show(tester, o: offer());
    await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Chat A');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('d-alias-save')));
    await tester.pumpAndSettle();
    final button = tester.getSize(find.byKey(const ValueKey('d-show'))).width;
    final word = tester.getSize(find.text('Show')).width;
    expect(button, greaterThanOrEqualTo(word), reason: 'the word fits inside its button');
    expect(button, greaterThan(88));
  });

  testWidgets('a prefilled name says whose it was, and the hint goes when the name is changed', (tester) async {
    await show(tester, o: offer(), prefill: 'Chat A');
    expect(find.text('Name of the replaced code'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Chat B');
    await tester.pump();
    expect(find.text('Name of the replaced code'), findsNothing);
    await show(tester, o: offer());
    expect(find.text('Name of the replaced code'), findsNothing);
  });

  testWidgets('the replaced code\'s alias is prefilled and still needs Save', (
    tester,
  ) async {
    await show(tester, o: offer(), prefill: 'Chat A');
    expect(
      (tester.widget(
        find.byKey(const ValueKey('d-alias')),
      ) as TextField).controller!.text,
      'Chat A',
    );
    expect(saves, isEmpty);
  });

  testWidgets('a bad name shows the rule and saves nothing', (tester) async {
    await show(tester, o: offer());
    await tester.enterText(find.byKey(const ValueKey('d-alias')), 'noted_x');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('d-alias-save')));
    await tester.pump();
    expect(find.byKey(const ValueKey('d-alias-error')), findsOneWidget);
    expect(saves, isEmpty);
  });

  testWidgets(
    'a name held by a live code asks Replace? with Cancel the default; Cancel saves nothing',
    (tester) async {
      await show(tester, o: offer());
      holder = const AiAliasHolder(codeId: 'x', revoked: false);
      await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Mine');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('d-alias-save')));
      await tester.pumpAndSettle();
      expect(find.text('Replace?'), findsOneWidget);
      expect(
        (tester.widget(
          find.byKey(const ValueKey('d-replace-cancel')),
        ) as TextButton).autofocus,
        isTrue,
      );
      await tester.tap(find.byKey(const ValueKey('d-replace-cancel')));
      await tester.pumpAndSettle();
      expect(saves, isEmpty);
      expect(find.text(_code), findsOneWidget);
    },
  );

  testWidgets(
    'Replace saves with what was seen; a name of a revoked code is taken without asking',
    (tester) async {
      await show(tester, o: offer());
      holder = const AiAliasHolder(codeId: 'x', revoked: false);
      await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Mine');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('d-alias-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('d-replace-confirm')));
      await tester.pumpAndSettle();
      expect(saves.single.$2?.codeId, 'x');

      await show(tester, o: offer());
      holder = const AiAliasHolder(codeId: 'y', revoked: true);
      await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Old');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('d-alias-save')));
      await tester.pumpAndSettle();
      expect(find.text('Replace?'), findsNothing);
      expect(saves.single.$2?.revoked, isTrue);
    },
  );

  testWidgets('an offer that cannot be made shows why, in place of the name field', (tester) async {
    await show(tester, o: const AiAliasOffer.unavailable('No names here.'));
    expect(find.byKey(const ValueKey('d-no-alias')), findsOneWidget);
    expect(find.text('No names here.'), findsOneWidget);
    expect(find.byKey(const ValueKey('d-alias')), findsNothing);
  });

  testWidgets('a notice on the offer is shown beside the name field', (tester) async {
    await show(tester, o: AiAliasOffer(check: (_) async => null, save: (_, _) async => const AiAliasOutcome.saved(), notice: 'Not where the server looks.'));
    expect(find.text('Not where the server looks.'), findsOneWidget);
    expect(find.byKey(const ValueKey('d-alias')), findsOneWidget);
    await show(tester, o: offer());
    expect(find.byKey(const ValueKey('d-alias-notice')), findsNothing);
  });

  testWidgets('the other names of the replaced code are listed as removed', (tester) async {
    await show(tester, o: offer(), prefill: 'First', alsoRemoved: const ['Second', 'Third']);
    expect(find.byKey(const ValueKey('d-removed')), findsOneWidget);
    expect(find.textContaining('"Second", "Third"'), findsOneWidget);
    await show(tester, o: offer());
    expect(find.byKey(const ValueKey('d-removed')), findsNothing);
  });

  testWidgets('a failed save shows the message and keeps the code visible', (
    tester,
  ) async {
    await show(tester, o: offer());
    outcome = const AiAliasOutcome.failed('The store is busy.');
    await tester.enterText(find.byKey(const ValueKey('d-alias')), 'Mine');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('d-alias-save')));
    await tester.pumpAndSettle();
    expect(find.text('The store is busy.'), findsOneWidget);
    expect(find.text(_code), findsOneWidget);
  });
}
