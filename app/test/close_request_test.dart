// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/window_channel.dart';

import 'support/shell_world.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  final asked = <AppExitType>[];

  @override
  Future<AppExitResponse> exitApplication(AppExitType exitType, [int exitCode = 0]) async {
    asked.add(exitType);
    return AppExitResponse.cancel;
  }
}

/// The runner hands every WM_CLOSE to Dart (WindowChannel.takeClose), which
/// asks for an exit the app can cancel: `onExitRequested` then saves first.
void main() {
  final binding = _Binding();
  const channel = MethodChannel('noted/window');

  testWidgets('a close handed over by the runner is an exit request the app answers', (t) async {
    final calls = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final window = WindowChannel(channel: channel);
    addTearDown(window.dispose);
    final w = await ShellWorld.open(t, window: window);
    expect(calls.where((c) => c == 'takeClose'), hasLength(1));
    expect(binding.asked, isEmpty);

    final data = const StandardMethodCodec().encodeMethodCall(const MethodCall('closeRequested'));
    await t.binding.defaultBinaryMessenger.handlePlatformMessage('noted/window', data, (_) {});
    await t.pump();
    expect(binding.asked, [AppExitType.cancelable]);
    await w.close(t);
  });

  testWidgets('without the custom frame the close is still the app\'s to answer', (t) async {
    final calls = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final window = appWindow = WindowChannel(channel: channel);
    addTearDown(() {
      appWindow = null;
      window.dispose();
    });
    // startCustomFrame answered null: the runner couldn't.
    final w = await ShellWorld.open(t);
    expect(calls, contains('takeClose'));
    await w.close(t);
  });

  testWidgets('a second exit request while the first still saves is refused', (t) async {
    final w = await ShellWorld.open(t);
    final ended = <(int, AppExitResponse)>[];
    unawaited(binding.handleRequestAppExit().then((r) => ended.add((1, r))));
    unawaited(binding.handleRequestAppExit().then((r) => ended.add((2, r))));
    for (var i = 0; i < 100 && ended.length < 2; i++) {
      await w.settle(t);
    }
    expect(ended, [(2, AppExitResponse.cancel), (1, AppExitResponse.exit)]);
    await w.close(t);
  });

  test('the Windows runner hands WM_CLOSE over before the engine sees it', () {
    final source = File(
      'windows/runner/flutter_window.cpp',
    ).readAsStringSync().replaceAll(RegExp(r'//[^\r\n]*'), '');
    expect(
      source,
      matches(RegExp(r'method == "takeClose"\) \{\s*dart_takes_close_ = true;')),
      reason: 'takeClose turns the handover on',
    );
    final start = source.indexOf('FlutterWindow::MessageHandler(');
    expect(start, isNonNegative);
    final handler = source.substring(start);
    final close = handler.indexOf(
      RegExp(
        r'if \(message == WM_CLOSE && dart_takes_close_ && window_channel_\) \{\s*'
        r'window_channel_->InvokeMethod\("closeRequested", nullptr\);\s*return 0;\s*\}',
      ),
    );
    final engine = handler.indexOf('HandleTopLevelWindowProc(');
    expect(close, isNonNegative, reason: 'the WM_CLOSE branch is missing');
    expect(engine, isNonNegative);
    expect(close, lessThan(engine), reason: 'the engine would take WM_CLOSE first');
  });
}
