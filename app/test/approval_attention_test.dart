// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/approval_attention.dart';
import 'package:noted/src/window_channel.dart';

void main() {
  late List<bool> calls;
  late ApprovalAttention attention;

  setUp(() {
    calls = [];
    attention = ApprovalAttention(flash: calls.add);
  });

  test('a question shown flashes; answered stops it', () {
    attention.started();
    expect(calls, [true]);
    attention.ended(missed: false);
    expect(calls, [true, false]);
    expect(attention.count, 0);
    expect(attention.missed, isFalse);
  });

  test('timed out: no stop, missed is set, and the flash is renewed', () {
    attention.started();
    attention.ended(missed: true);
    expect(calls, [true, true]);
    expect(attention.missed, isTrue);
  });

  test('resumed clears missed and stops the flash when nothing waits', () {
    attention.started();
    attention.ended(missed: true);
    attention.onLifecycle(AppLifecycleState.resumed);
    expect(attention.missed, isFalse);
    expect(calls.last, isFalse);
  });

  test('inactive or hidden while a question waits or missed is set flashes again', () {
    attention.onLifecycle(AppLifecycleState.inactive);
    expect(calls, isEmpty);
    attention.started();
    attention.onLifecycle(AppLifecycleState.inactive);
    attention.onLifecycle(AppLifecycleState.hidden);
    expect(calls, [true, true, true]);
    attention.ended(missed: true);
    calls.clear();
    attention.onLifecycle(AppLifecycleState.inactive);
    expect(calls, [true]);
  });

  // Regression guard (R-1): this passes without the macOS change; it pins the
  // Dart side that the native fix relies on.
  test('resumed then inactive while a question is pending sends the flash again', () {
    attention.started();
    attention.onLifecycle(AppLifecycleState.inactive);
    attention.onLifecycle(AppLifecycleState.resumed);
    expect(calls.last, isTrue, reason: 'a question is still pending: resumed does not stop the flash');
    calls.clear();
    attention.onLifecycle(AppLifecycleState.inactive);
    expect(calls, [true], reason: 'sent again so the native side can re-request');
    attention.onLifecycle(AppLifecycleState.hidden);
    expect(calls, [true, true]);
  });

  test('a miss while the app is in front sets no missed flag', () {
    attention.onLifecycle(AppLifecycleState.resumed);
    attention.started();
    attention.ended(missed: true);
    expect(attention.missed, isFalse);
    expect(calls.last, isFalse);
  });

  test('two queued: the first answered, the flash stays on', () {
    attention.started();
    attention.started();
    expect(calls, [true]);
    attention.ended(missed: false);
    expect(calls, [true]);
    attention.ended(missed: false);
    expect(calls, [true, false]);
  });

  test('a withdrawn question stops the flash like an answered one', () {
    attention.started();
    attention.ended(missed: false);
    expect(calls, [true, false]);
  });

  test('a miss keeps the flash while an earlier miss is not yet seen', () {
    attention.started();
    attention.ended(missed: true);
    attention.started();
    attention.ended(missed: false);
    expect(calls.last, isTrue, reason: 'missed is still set');
    expect(attention.missed, isTrue);
  });

  test('flashWindow sends {on} and swallows a missing runner', () async {
    final seen = <MethodCall>[];
    const channel = MethodChannel('test/flash');
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      seen.add(c);
      return null;
    });
    await flashWindow(true, channel: channel);
    expect(seen.single.method, 'flash');
    expect(seen.single.arguments, {'on': true});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await flashWindow(false, channel: channel);
  });
}
