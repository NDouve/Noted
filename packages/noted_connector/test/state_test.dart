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

  group('OneDrive', () {
    const init = ('init', {'owner': 'owner', 'salt': 'salt', 'registration': 'registration'});
    const connect = (
      'connect',
      {
        'id': 'c1', 'label': 'AI', 'clientName': 'Claude', 'clientHost': 'claude.ai', 'clientHash': 'client', 'redirectHost': 'claude.ai', //
        'resource': 'https://noted.example.com/mcp', 'scope': 'noted', 'created': 5,
        'code': {'hash': 'code', 'challenge': 'challenge', 'redirectUri': 'https://claude.ai/api/mcp/auth_callback', 'expires': 9},
      },
    );
    const allow = ('default', {'binder': 'b1', 'permission': 'read', 'folder': 'b1/One', 'name': 'One'});
    (String, Map<String, Object?>) account(String id) => ('account', {'account': id, 'drive': 'drive-$id', 'personal': true});
    ConnectorState after(List<(String, Map<String, Object?>)> events) {
      ConnectorState? state;
      var seq = 0;
      for (final (event, data) in events) {
        state = ConnectorState.after(state, ++seq, event, data);
      }
      return state!;
    }

    // What the setup page and a connection can still reach.
    (Map<String, String>, Map<String, Object?>) allowed(ConnectorState s) => (s.folders, s.connections['c1']!.grants);

    final chosen = [
      init, ('storage', {'kind': 'onedrive'}), account('a'),
      ('folder', {'item': 'i1', 'name': 'Noted/One'}), ('folder', {'item': 'i2', 'name': 'Noted/Two'}), allow, connect, //
    ];

    test('the account and the chosen folders are kept in a snapshot, and one of before them still opens', () {
      final s = after([...chosen, ('folder_removed', {'item': 'i2'}), ('signed_out', <String, Object?>{})]);
      final json = jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>;
      expect(json['oneDrive'], {
        'account': 'a', 'drive': 'drive-a', 'personal': true, 'signedIn': false, //
        'folders': {'i1': 'Noted/One'},
      });
      expect(ConnectorState.after(null, 9, 'snapshot', json).toJson(), json);
      expect(after([init]).toJson().containsKey('oneDrive'), isFalse);
    });

    test('accountSwitch: another account starts with no folder and nothing allowed; the same one goes on', () {
      final (folders, grants) = allowed(after(chosen));
      expect(folders, isNotEmpty);
      expect(grants, isNotEmpty);

      final same = after([...chosen, ('signed_out', <String, Object?>{}), account('a')]);
      expect(same.oneDrive!.folders.keys, ['i1', 'i2']);
      expect(same.connections['c1']!.grants, isNotEmpty);

      final another = after([...chosen, account('b')]);
      expect(another.oneDrive!.folders, isEmpty);
      expect((another.folders.length, another.defaults.length, another.connections['c1']!.grants.length), (0, 0, 0));
    });

    test('another kind of storage takes away what was allowed; choosing the same one again doesn\'t', () {
      expect(after([...chosen, ('storage', {'kind': 'onedrive'})]).connections['c1']!.grants, isNotEmpty);
      final other = after([...chosen, ('storage', {'kind': 'local'})]);
      expect((other.folders.length, other.defaults.length, other.connections['c1']!.grants.length), (0, 0, 0));
    });

    (String, Map<String, Object?>) filing(String entry, String progress, {String connection = 'c1', String? text}) => (
      'filing',
      {
        'connection': connection, 'entry': entry, 'binder': 'b1', 'folder': 'i1', 'content': 'hash', 'version': 'v1', //
        'progress': progress, 'text': ?text,
      },
    );
    const text = 'QnV5IG1pbGsK'; // Buy milk

    for (final (what, change) in [
      ('another account', account('b')),
      ('another storage', ('storage', {'kind': 'local'})),
    ]) {
      test('$what has no name, project phrase or fallback of the binders before it; the receipts stay', () {
        final before = after([
          ...chosen, ('bind', {'binder': 'b1', 'name': 'One', 'salt': 's', 'hash': 'h', 'fallback': 'nothing'}), //
          filing('e1', 'pending', text: text), filing('e2', 'landed'),
        ]);
        expect([before.names, before.bindings], everyElement(contains('b1')));
        final s = ConnectorState.after(before, 99, change.$1, change.$2);
        expect([s.folders, s.names, s.defaults, s.bindings, s.connections['c1']!.grants], everyElement(isEmpty));
        // Each is of one folder of one account, and keeps an entry from landing twice
        // when that comes back.
        expect(s.filings['c1']!.keys, ['e1', 'e2']);
        // Nothing else says anything of that binder. The folders chosen on OneDrive
        // are the account's, and go with it.
        final json = (jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>)
          ..remove('filings')
          ..remove('oneDrive');
        expect(jsonEncode(json), allOf(isNot(contains('b1')), isNot(contains('One'))));
      });
    }

    test('the receipts are kept in a snapshot, with a text only while the entry may still land', () {
      final s = after([...chosen, filing('e1', 'pending', text: text), filing('e2', 'pending', text: text), filing('e2', 'landed')]);
      final json = jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>;
      expect(json['filings'], [filing('e1', 'pending', text: text).$2, filing('e2', 'landed').$2]);
      final again = ConnectorState.after(null, 9, 'snapshot', json);
      expect(again.toJson(), json);
      expect(utf8.decode(again.filings['c1']!['e1']!.entry), 'Buy milk\n');
      expect(after(chosen).toJson().containsKey('filings'), isFalse);
    });

    test('a revoked connection takes its receipts with it, texts included', () {
      final s = after([...chosen, filing('e1', 'pending', text: text), ('revoke', {'connection': 'c1'})]);
      expect(jsonEncode(s.toJson()), allOf(isNot(contains(text)), isNot(contains('filings'))));
    });

    test('a receipt for no connection, without its text or with another progress is no state', () {
      for (final bad in [filing('e1', 'landed', connection: 'c2'), filing('e1', 'pending'), filing('e1', 'done')]) {
        expect(() => after([...chosen, bad]), throwsA(anything), reason: '$bad');
      }
    });

    test('a folder without an account is no state', () {
      for (final event in [('folder', {'item': 'i', 'name': 'n'}), ('folder_removed', {'item': 'i'}), ('signed_out', <String, Object?>{})]) {
        expect(() => after([init, event]), throwsFormatException, reason: event.$1);
      }
    });
  });
}
