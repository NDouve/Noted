// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
