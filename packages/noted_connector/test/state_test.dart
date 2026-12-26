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
    const one = {'permission': 'readAndFile', 'folder': 'b1/One'};
    expect(kept, {
      'owner': 'owner',
      'salt': 'salt',
      'registration': 'registration',
      'storage': 'local',
      'revision': 12,
      'names': {'b1': 'One', 'b2': 'Two'},
      'defaults': {'b1': one},
      'bindings': {
        'b2': {'salt': 'bs', 'hash': 'bh', 'fallback': 'readOnly'},
      },
      'callbacks': ['https://app.example.com/back'],
      'connections': [
        {
          'id': 'c1', 'label': 'Work', 'clientHost': 'claude.ai', ...same, ...more, 'revision': 9, 'codeUsed': true, //
          'grants': {'b1': one}, 'refresh': 'r3', 'previousRefresh': 'r2', 'spentRefresh': ['r1'],
          'access': {'a1': 100, 'a2': 150, 'a3': 160},
        },
        {
          'id': 'c2', 'label': 'AI', 'clientHost': null, ...same, ...more, 'revision': 12, 'codeUsed': false, //
          'grants': {'b1': one, 'b2': {'permission': 'read', 'folder': 'b2/Two'}}, 'refresh': null, 'previousRefresh': null, 'spentRefresh': <String>[],
          'access': <String, int>{},
        },
      ],
    });
    expect(ConnectorState.after(null, 13, 'snapshot', kept).toJson(), kept);
    // A store from before names were kept.
    final older = {...kept}..remove('names');
    expect(ConnectorState.after(null, 13, 'snapshot', older).toJson(), older);
  });

  group('a change ends what is under way for the connections it is about, and no other:', () {
    const both = {'c1', 'c2'}, none = <String>{};
    Map<String, Object?> connect(String id) => {
      'id': id, 'label': 'AI', 'clientName': 'Claude', 'clientHost': null, 'clientHash': 'client', 'redirectHost': 'claude.ai', //
      'resource': 'https://noted.example.com/mcp', 'scope': 'noted', 'created': 5,
      'code': {'hash': 'code', 'challenge': 'challenge', 'redirectUri': 'https://claude.ai/api/mcp/auth_callback', 'expires': 9},
    };
    // c1 has b1 and c2 has b1 and b2, all given in One and Two; the last change is 10.
    ConnectorState before() {
      ConnectorState? s;
      for (final (i, (event, data)) in <(String, Map<String, Object?>)>[
        ('init', {'owner': 'owner', 'salt': 'salt', 'registration': 'registration'}),
        ('storage', {'kind': 'onedrive'}),
        ('account', {'account': 'a', 'drive': 'd', 'personal': true}),
        ('folder', {'item': 'i1', 'name': 'Noted/One'}),
        ('default', {'binder': 'b1', 'permission': 'readAndFile', 'folder': 'b1/i1', 'name': 'One'}),
        ('connect', connect('c1')),
        ('connect', connect('c2')),
        ('grant', {'connection': 'c2', 'binder': 'b2', 'permission': 'read', 'folder': 'b2/i2', 'name': 'Two'}),
        ('exchange', {'connection': 'c1', 'refresh': 'r', 'access': 'a', 'expires': 100}),
        ('exchange', {'connection': 'c2', 'refresh': 'r', 'access': 'a', 'expires': 100}),
      ].indexed) {
        s = ConnectorState.after(s, i + 1, event, data);
      }
      return s!;
    }

    Map<String, Object?> set(String binder, String folder, {String? to}) => {'binder': binder, 'connection': ?to, 'permission': 'read', 'folder': '$binder/$folder'};
    for (final (what, event, data, changed) in <(String, String, Map<String, Object?>, Set<String>)>[
      ('a default in the same folder', 'default', set('b1', 'i1'), none),
      ('a default in another folder', 'default', set('b1', 'i3'), none),
      ('a default taken away', 'default', {'binder': 'b1'}, none),
      ('a grant', 'grant', set('b1', 'i1', to: 'c1'), {'c1'}),
      ('a grant in another folder', 'grant', set('b1', 'i3', to: 'c2'), {'c2'}),
      ('a grant taken away', 'grant', {'connection': 'c1', 'binder': 'b1'}, {'c1'}),
      ('a binder removed', 'remove', {'binder': 'b2'}, {'c2'}),
      ('a phrase', 'bind', {'binder': 'b2', 'salt': 's', 'hash': 'h', 'fallback': 'nothing'}, {'c2'}),
      ('no phrase', 'unbind', {'binder': 'b1'}, both),
      ('a chosen folder', 'folder', {'item': 'i4', 'name': 'Noted/Four'}, both),
      ('another name for a chosen folder', 'folder', {'item': 'i1', 'name': 'Noted/Uno'}, none),
      ('a folder unchosen', 'folder_removed', {'item': 'i1'}, both),
      ('signed out', 'signed_out', {}, both),
      ('the same account', 'account', {'account': 'a', 'drive': 'd', 'personal': true}, both),
      ('another account', 'account', {'account': 'b', 'drive': 'e', 'personal': true}, both),
      ('another storage', 'storage', {'kind': 'local'}, both),
      ('a name', 'label', {'connection': 'c1', 'label': 'Work'}, {'c1'}),
      ('its sign-in ended', 'end_tokens', {'connection': 'c2'}, {'c2'}),
      ('a new owner key', 'owner', {'owner': 'x'}, none),
      ('a callback', 'callback', {'uri': 'https://app.example.com/back'}, none),
      ('new tokens', 'refresh', {'connection': 'c1', 'refresh': 'r2', 'access': 'a2', 'now': 50, 'expires': 150}, none),
      ('a revoked one', 'revoke', {'connection': 'c1'}, none),
    ]) {
      test(what, () {
        final s = before(), after = ConnectorState.after(s, 11, event, data);
        expect({
          for (final c in after.connections.values)
            if (c.revision != s.connections[c.id]!.revision) c.id,
        }, changed);
        // Only what is about a connection's own permissions changes them.
        for (final c in after.connections.values) {
          final own = event == 'grant' && data['connection'] == c.id, all = event == 'remove' || what == 'another account' || what == 'another storage';
          if (!own && !all) expect(jsonEncode(c.toJson()['grants']), jsonEncode(s.connections[c.id]!.toJson()['grants']));
        }
      });
    }

    test('a permission without a folder of its binder is no change that can be', () {
      for (final folder in [null, 'i1', 'b2/i1', 'b1/', '/i1']) {
        for (final event in ['default', 'grant']) {
          final data = {'connection': 'c1', 'binder': 'b1', 'permission': 'read', 'folder': ?folder};
          expect(() => ConnectorState.after(before(), 11, event, data), throwsFormatException, reason: '$event $folder');
        }
      }
    });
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
    (Map<String, Object?>, Map<String, Object?>) allowed(ConnectorState s) => (s.defaults, s.connections['c1']!.grants);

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
      final (defaults, grants) = allowed(after(chosen));
      expect(defaults, isNotEmpty);
      expect(grants, isNotEmpty);

      final same = after([...chosen, ('signed_out', <String, Object?>{}), account('a')]);
      expect(same.oneDrive!.folders.keys, ['i1', 'i2']);
      expect(same.connections['c1']!.grants, isNotEmpty);

      final another = after([...chosen, account('b')]);
      expect(another.oneDrive!.folders, isEmpty);
      expect((another.defaults.length, another.connections['c1']!.grants.length), (0, 0));
    });

    test('another name for a chosen folder changes the name and no number', () {
      final s = after(chosen), renamed = after([...chosen, ('folder', {'item': 'i1', 'name': 'Noted/Uno'})]);
      expect([renamed.oneDrive!.folders, renamed.revision], [{'i1': 'Noted/Uno', 'i2': 'Noted/Two'}, s.revision]);
    });

    group('the name of a folder that isn\'t chosen any more', () {
      // b1 is allowed in it to new connections and to c1.
      final removed = [...chosen, ('folder_removed', {'item': 'i1', 'folder': 'One'})];
      Object? kept(List<(String, Map<String, Object?>)> more) =>
          (after([...removed, ...more]).toJson()['oneDrive']! as Map<String, Object?>)['removedFolders'];
      const none = <String, Object?>{};
      const name = {'One': 'Noted/One'};
      const noDefault = ('default', {'binder': 'b1', 'permission': null}), noGrant = ('grant', {'connection': 'c1', 'binder': 'b1', 'permission': null});
      for (final (what, more, expected) in <(String, List<(String, Map<String, Object?>)>, Object?)>[
        ('nothing else', [], name),
        ('signed out, and the same account again', [('signed_out', none), account('a')], name),
        ('another folder chosen and removed', [('folder', {'item': 'i4', 'name': 'Four'}), ('folder_removed', {'item': 'i4', 'folder': 'Four'})], name),
        ('no default any more', [noDefault], name),
        ('the connection revoked', [('revoke', {'connection': 'c1'})], name),
        ('neither', [noDefault, ('revoke', {'connection': 'c1'})], null),
        ('both taken away', [noDefault, noGrant], null),
        ('both given in another folder', [('default', {'binder': 'b1', 'permission': 'read', 'folder': 'b1/Two'}), ('grant', {'connection': 'c1', 'binder': 'b1', 'permission': 'read', 'folder': 'b1/Two'})], null),
        ('the binder removed from all', [('remove', {'binder': 'b1'})], null),
        ('another account', [account('b')], null),
        ('another storage', [('storage', {'kind': 'local'})], null),
      ]) {
        test('is ${expected == null ? 'dropped' : 'kept'}: $what', () => expect(kept(more), expected));
      }

      test('is in a snapshot, which opens without it too, and not with a name that is none', () {
        final json = jsonDecode(jsonEncode(after(removed).toJson())) as Map<String, Object?>, drive = json['oneDrive']! as Map<String, Object?>;
        expect(ConnectorState.after(null, 9, 'snapshot', json).toJson(), json);
        final older = {...json, 'oneDrive': {...drive}..remove('removedFolders')};
        expect(ConnectorState.after(null, 9, 'snapshot', older).toJson(), older);
        final wrong = {...json, 'oneDrive': {...drive, 'removedFolders': {'One': 1}}};
        expect(() => ConnectorState.after(null, 9, 'snapshot', wrong), throwsFormatException);
      });

      test('isn\'t known from a row of an older version', () {
        expect((after([...chosen, ('folder_removed', {'item': 'i1'})]).toJson()['oneDrive']! as Map<String, Object?>).containsKey('removedFolders'), isFalse);
      });
    });

    test('another kind of storage takes away what was allowed; choosing the same one again doesn\'t', () {
      expect(after([...chosen, ('storage', {'kind': 'onedrive'})]).connections['c1']!.grants, isNotEmpty);
      final other = after([...chosen, ('storage', {'kind': 'local'})]);
      expect((other.defaults.length, other.connections['c1']!.grants.length), (0, 0));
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
        expect([s.names, s.defaults, s.bindings, s.connections['c1']!.grants], everyElement(isEmpty));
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
