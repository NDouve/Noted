// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/microsoft_sign_in_flow.dart';
import 'package:noted_auth/noted_auth.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the sheet sign-in asks for the account picker through promptValues, not additionalParameters', () async {
    const channel = MethodChannel('crossingthestreams.io/flutter_appauth');
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      seen = call;
      return <String, Object?>{'authorizationCode': 'C', 'codeVerifier': 'V'};
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    final grant = await appAuthSignIn(const AuthConfig(clientId: 'cid'));

    expect(grant.code, 'C');
    expect(seen?.method, 'authorize');
    final args = Map<String, Object?>.from(seen!.arguments as Map);
    expect(args['promptValues'], ['select_account']);
    // AppAuth-Android throws on `prompt` here.
    final extra = args['additionalParameters'] as Map?;
    expect(extra?.containsKey('prompt') ?? false, isFalse);
  });
}
