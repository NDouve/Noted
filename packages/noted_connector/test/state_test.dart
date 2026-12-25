// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/state.dart';

void main() {
  test('a snapshot holds everything the changes made, and gives the same state', () {
    const code = {'hash': 'code', 'challenge': 'challenge', 'redirectUri': 'https://claude.ai/api/mcp/auth_callback', 'expires': 9};
    Map<String, Object?> asked(String id, String? host) => {
      'id': id, 'label': 'AI', 'clientName': 'Claude', 'clientHost': host, 'clientHash': 'client', 'redirectHost': 'claude.ai', //
      'resource': 'https://noted.example.com/mcp', 'scope': 'noted offline_access', 'created': 5, 'code': code,
    };
    ConnectorState? state;
    var seq = 0;
    for (final (event, data) in <(String, Map<String, Object?>)>[
      ('init', {'owner': 'owner', 'salt': 'salt', 'registration': 'registration'}),
      ('storage', {'kind': 'local'}),
      ('default', {'binder': 'b1', 'permission': 'readAndFile', 'folder': 'b1/One', 'name': 'One'}),
      ('callback', {'uri': 'https://app.example.com/back'}),
      ('connect', asked('c1', 'claude.ai')),
      ('exchange', {'connection': 'c1', 'refresh': 'r1', 'access': 'a1', 'expires': 100}),
      ('refresh', {'connection': 'c1', 'refresh': 'r2', 'access': 'a2', 'now': 50, 'expires': 150}),
      ('refresh', {'connection': 'c1', 'refresh': 'r3', 'access': 'a3', 'now': 60, 'expires': 160}),
      ('label', {'connection': 'c1', 'label': 'Work'}),
      ('connect', asked('c2', null)),
      ('grant', {'connection': 'c2', 'binder': 'b2', 'permission': 'read', 'folder': 'b2/Two', 'name': 'Two'}),
      ('bind', {'binder': 'b2', 'salt': 'bs', 'hash': 'bh', 'fallback': 'readOnly'}),
    ]) {
      state = ConnectorState.after(state, ++seq, event, data);
    }
    final kept = jsonDecode(jsonEncode(state!.toJson())) as Map<String, Object?>;
    final same = {'clientName': 'Claude', 'clientHash': 'client', 'redirectHost': 'claude.ai', 'resource': 'https://noted.example.com/mcp'};
    final more = {'scope': 'noted offline_access', 'created': 5, 'code': code};
    expect(kept, {
      'owner': 'owner',
      'salt': 'salt',
      'registration': 'registration',
      'storage': 'local',
      'revision': 12,
      'folders': {'b1': 'b1/One', 'b2': 'b2/Two'},
      'names': {'b1': 'One', 'b2': 'Two'},
      'defaults': {'b1': 'readAndFile'},
      'bindings': {
        'b2': {'salt': 'bs', 'hash': 'bh', 'fallback': 'readOnly'},
      },
      'callbacks': ['https://app.example.com/back'],
      'connections': [
        {
          'id': 'c1', 'label': 'Work', 'clientHost': 'claude.ai', ...same, ...more, 'revision': 9, 'codeUsed': true, //
          'grants': {'b1': 'readAndFile'}, 'refresh': 'r3', 'previousRefresh': 'r2', 'spentRefresh': ['r1'],
          'access': {'a1': 100, 'a2': 150, 'a3': 160},
        },
        {
          'id': 'c2', 'label': 'AI', 'clientHost': null, ...same, ...more, 'revision': 12, 'codeUsed': false, //
          'grants': {'b1': 'readAndFile', 'b2': 'read'}, 'refresh': null, 'previousRefresh': null, 'spentRefresh': <String>[],
          'access': <String, int>{},
        },
      ],
    });
    expect(ConnectorState.after(null, 13, 'snapshot', kept).toJson(), kept);
    // A store from before names were kept.
    final older = {...kept}..remove('names');
    expect(ConnectorState.after(null, 13, 'snapshot', older).toJson(), older);
  });
}
