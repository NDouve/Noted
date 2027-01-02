// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart' show AiAccessException;
import 'package:noted/src/steward_settings_section.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_world.dart';
import 'support/settle_saves.dart';

// The steward's code list in Binder settings, with a real notebook (0272): a
// saved name is listed and removable, and Replace offers the old name again.

void main() {
  late AliasWorld w;

  tearDown(() async {
    // The notebook is settled by AliasWorld.close, outside the fake clock.
  });

  Future<void> settle(WidgetTester t) async {
    await settleIdle(t, [w.nb], turns: 20, step: const Duration(milliseconds: 50));
  }

  Future<void> untilShown(WidgetTester t, String key) =>
      pumpUntil(t, () => find.byKey(ValueKey(key)).evaluate().isNotEmpty, key);

  Future<String> pumpSection(
    WidgetTester t, {
    required List<String> names,
    Future<void> Function(Future<void> Function())? run,
  }) async {
    late String token;
    await t.runAsync(() async {
      w = await AliasWorld.boot();
      token = await w.stewardCode('S');
      for (final n in names) {
        expect(w.service.aliases!.save(n, token), AiAliasSave.saved);
      }
      w.service.changed();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StewardSettingsSection(
              notebook: w.nb,
              binderPath: w.binderPath,
              readOnly: false,
              run: run ?? (f) => f(),
            ),
          ),
        ),
      ),
    );
    await settle(t);
    return token;
  }

  testWidgets(
    'a name saved for the steward code is listed, and Remove drops only that name',
    (t) async {
      final token = await pumpSection(t, names: ['First', 'Second']);
      final id = parseAiToken(token)!.id;
      addTearDown(() async {
        await t.pumpWidget(
          const SizedBox(),
        ); // the section stops its own work first
        // The close runs in the test's zone and is pumped, since work the section
        // started may wait on the test clock.
        var closed = false;
        final closing = w.close().whenComplete(() => closed = true);
        for (var i = 0; i < 400 && !closed; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await t.pump(const Duration(milliseconds: 25));
        }
        await closing;
      });
      await untilShown(t, 'steward-alias-$id-Second');
      expect(find.byKey(ValueKey('steward-alias-$id-First')), findsOneWidget);
      expect(find.byKey(ValueKey('steward-alias-$id-Second')), findsOneWidget);
      await t.tap(find.byKey(ValueKey('steward-alias-remove-$id-First')));
      await settle(t);
      expect(find.text('Remove the name "First"? The AI can no longer use it; the code still works.'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('steward-alias-remove-cancel')));
      await settle(t);
      expect(w.aliasNames(), {'First', 'Second'}, reason: 'Cancel removes nothing');
      await t.tap(find.byKey(ValueKey('steward-alias-remove-$id-First')));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('steward-alias-remove-confirm')));
      await pumpUntil(t, () => w.aliasNames().length == 1, 'the name to be removed');
      await settle(t);
      expect(w.aliasNames(), {'Second'});
      expect(find.byKey(ValueKey('steward-alias-$id-First')), findsNothing);
    },
  );

  testWidgets('a Remove that cannot be done shows why, and the name stays', (t) async {
    final errors = <String>[];
    final token = await pumpSection(
      t,
      names: ['First'],
      run: (f) async {
        try {
          await f();
        } on AiAccessException catch (e) {
          errors.add(e.message);
        }
      },
    );
    final id = parseAiToken(token)!.id;
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      var closed = false;
      final closing = w.close().whenComplete(() => closed = true);
      for (var i = 0; i < 400 && !closed; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump(const Duration(milliseconds: 25));
      }
      await closing;
    });
    await t.tap(find.byKey(ValueKey('steward-alias-remove-$id-First')));
    await settle(t);
    // A store a newer Noted wrote: this one can't change it.
    await t.runAsync(() async {
      File('${w.aliasDir.path}/$aiAliasFileName').writeAsStringSync('{"format":99,"aliases":{}}');
    });
    await t.tap(find.byKey(const ValueKey('steward-alias-remove-confirm')));
    await pumpUntil(t, () => errors.isNotEmpty, 'the refusal');
    await settle(t);
    expect(errors, hasLength(1), reason: 'the reason reached the user');
    expect(errors.single, isNotEmpty);
  });

  testWidgets('Remove sits in the action column at the right edge, on its own line, however narrow', (t) async {
    await t.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final token = await pumpSection(t, names: ['Chat']);
    final id = parseAiToken(token)!.id;
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      var closed = false;
      final closing = w.close().whenComplete(() => closed = true);
      for (var i = 0; i < 400 && !closed; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump(const Duration(milliseconds: 25));
      }
      await closing;
    });
    final revoke = t.getRect(find.byKey(ValueKey('steward-revoke-$id')));
    final remove = t.getRect(find.byKey(ValueKey('steward-alias-remove-$id-Chat')));
    final text = t.getRect(find.byKey(ValueKey('steward-alias-$id-Chat')));
    expect(remove.right, closeTo(revoke.right, 1), reason: 'the same right edge as Revoke');
    expect(remove.top, greaterThanOrEqualTo(revoke.bottom - 1), reason: 'under the actions, not squeezed beside the text');
    expect(text.right, lessThanOrEqualTo(remove.left + 1), reason: 'the text never runs under it');
  });

  testWidgets(
    'Replace fills in the old name in "Save for a local AI as…" and says which others went',
    timeout: const Timeout(Duration(seconds: 60)),
    (t) async {
      final token = await pumpSection(t, names: ['First', 'Second']);
      final id = parseAiToken(token)!.id;
      addTearDown(() async {
        await t.pumpWidget(
          const SizedBox(),
        ); // the section stops its own work first
        // The close runs in the test's zone and is pumped, since work the section
        // started may wait on the test clock.
        var closed = false;
        final closing = w.close().whenComplete(() => closed = true);
        for (var i = 0; i < 400 && !closed; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await t.pump(const Duration(milliseconds: 25));
        }
        await closing;
      });
      await t.tap(find.byKey(ValueKey('steward-replace-$id')));
      await settle(t);
      await t.enterText(find.byKey(const ValueKey('steward-code-label')), 'B');
      await t.pump();
      await t.tap(find.byKey(const ValueKey('steward-code-create')));
      for (
        var i = 0;
        i < 200 &&
            find.byKey(const ValueKey('steward-code-alias')).evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump(const Duration(milliseconds: 50));
      }
      final field = t.widget<TextField>(
        find.byKey(const ValueKey('steward-code-alias')),
      );
      expect(
        field.controller!.text,
        'First',
        reason: 'the name the replaced code had',
      );
      expect(
        find.byKey(const ValueKey('steward-code-removed')),
        findsOneWidget,
      );
      expect(find.textContaining('"Second"'), findsOneWidget);
      expect(
        w.aliasNames(),
        isEmpty,
        reason: 'the old code is retired, so its names went',
      );
      await t.tap(find.byKey(const ValueKey('steward-code-done')));
      await settle(t);
    },
  );
}
