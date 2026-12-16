// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_auth/noted_auth.dart';

void main() {
  test('the authorize URL asks for the account picker and nothing organization-wide', () {
    final url = const AuthConfig(clientId: 'c').authorizeUrl(
      redirectUri: 'http://localhost:1/',
      codeChallenge: 'x',
      state: 's',
    );
    expect(url.queryParameters['prompt'], 'select_account');
    expect(url.toString(), isNot(contains('admin_consent')));
    expect(url.path, isNot(contains('adminconsent')));
    expect(AuthConfig.promptParameters, {'prompt': 'select_account'});
  });
}
