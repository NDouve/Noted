// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core_read.dart' show newProjectSalt;
import 'package:noted_mcp/noted_mcp.dart';

import 'data_folder.dart';
import 'journal.dart';
import 'request_writer.dart' show RequestReceipt, RequestReceipts;
import 'state.dart';
import 'storage.dart';
import 'tokens.dart';

/// The connector's state with the journal it is kept in.
final class ConnectorStore {
  ConnectorStore._(this._journal, this._state);

  final Journal _journal;
  ConnectorState _state;

  /// Makes the store of a new data folder. Returns the owner key, which is kept
  /// nowhere.
  static String create(StoreFiles files) {
    final key = newToken();
    Journal.create(files, 'init', {'owner': hashOf(key), 'salt': newProjectSalt(), 'registration': newToken()});
    return key;
  }

  /// Reads the store, and compacts it.
  static ConnectorStore open(StoreFiles files) {
    ConnectorState? state;
    final (journal, rows) = Journal.open(files, (rows) => state = _stateOf(rows));
    if (rows.length > 1) journal.compact(state!.toJson());
    return ConnectorStore._(journal, state!);
  }

  /// Throws [StoreUnavailable] when [open] would refuse the files [read] gives, null
  /// for one that is missing.
  static void check(List<int>? Function(String name) read) => Journal.check(read, _stateOf);

  static ConnectorState? _stateOf(List<JournalRow> rows) {
    try {
      ConnectorState? state;
      for (final r in rows) {
        state = ConnectorState.after(state, r.seq, r.event, r.data);
      }
      return state;
    } on FormatException {
      throw const StoreUnavailable('The store holds a change this version doesn\'t know. Nothing was changed.');
    }
  }

  /// The state now. Throws [StoreUnavailable] once a change couldn't be
  /// written: what is on the disk is then not known, and nothing is served.
  ConnectorState get state => _journal.isBroken ? throw const StoreUnavailable('The store can\'t be written.') : _state;

  /// Records a change, then makes it: one uninterrupted step.
  void change(String event, Map<String, Object?> data) {
    final next = ConnectorState.after(state, _journal.sequence + 1, event, data);
    _journal.append(event, data);
    _state = next;
  }

  /// Gives the store a new owner key and returns it. Grants and connections
  /// stay.
  String replaceOwner() {
    final key = newToken();
    change('owner', {'owner': hashOf(key)});
    return key;
  }
}

/// The store as the remote tools see it: the grants of one connection, and
/// nothing of keys, tokens or other connections.
final class ConnectionGrants implements GrantStore {
  ConnectionGrants(this._store, this._storage, {this._refusals = _none});

  static int _none() => 0;

  final ConnectorStore _store;

  // The kind of storage the server runs with. What was allowed in another one isn't
  // allowed in this one.
  final String _storage;

  // [ConnectorStorage.refusals]: a refusal ends what is under way, as a change of the
  // grants does.
  final int Function() _refusals;

  @override
  Future<GrantSnapshot?> read(String connectionId) async {
    final s = _store.state;
    final c = s.connections[connectionId];
    if (c == null) return null;
    if ((s.storage ?? _storage) != _storage) return GrantSnapshot(Connection(c.id, c.label), _revision(c.revision), s.salt, const []);
    return GrantSnapshot(Connection(c.id, c.label), _revision(c.revision), s.salt, [
      for (final g in c.grants.entries) Grant(g.key, g.value.folderId, g.value.permission, s.bindings[g.key]),
    ]);
  }

  String _revision(int ofGrants) => '$ofGrants.${_refusals()}';

  /// The revision of the connection's grants now, or null when it is gone: for
  /// the check that shares one uninterrupted step with what depends on it.
  String? revisionOf(String connectionId) => switch (_store.state.connections[connectionId]) {
    final c? => _revision(c.revision),
    null => null,
  };
}

/// The store as the OneDrive storage sees it.
final class StoredOneDrive implements OneDriveChoices {
  const StoredOneDrive(this._store);

  final ConnectorStore _store;

  // Nothing while the owner's storage is another one.
  @override
  OneDriveChoice? get now => _store.state.storage == 'onedrive' ? _store.state.oneDrive : null;

  @override
  void signedIn(OneDriveAccount account) =>
      _store.change('account', {'account': account.account, 'drive': account.drive, 'personal': account.isPersonal});

  // The change that chooses a folder, which every version of the store knows.
  @override
  void renamed(String item, String name) => _store.change('folder', {'item': item, 'name': name});
}

/// The store as a filing sees it: the receipts, and nothing else.
final class StoredReceipts implements InboxReceipts {
  const StoredReceipts(this._store);

  final ConnectorStore _store;

  @override
  InboxReceipt? of(String connectionId, String entryId) => _store.state.filings[connectionId]?[entryId];

  @override
  Iterable<InboxReceipt> others(String connectionId, String entryId) => [
    for (final c in _store.state.filings.entries)
      for (final r in c.value.entries)
        if (c.key != connectionId || r.key != entryId) r.value,
  ];

  @override
  void keep(String connectionId, String entryId, InboxReceipt receipt) {
    // Revoked: a receipt is for this connection's next call, which there won't be.
    if (receipt.progress != InboxProgress.pending && !_store.state.connections.containsKey(connectionId)) return;
    _store.change('filing', ConnectorState.receiptJson(connectionId, entryId, receipt));
  }
}

/// The store as a change request sees it: the receipts, and nothing else.
final class StoredRequests implements RequestReceipts {
  const StoredRequests(this._store, {required this._now});

  final ConnectorStore _store;
  final DateTime Function() _now;

  @override
  RequestReceipt? of(String connectionId, String requestId) => _store.state.asked[connectionId]?[requestId];

  @override
  void keep(String connectionId, String requestId, RequestReceipt receipt) {
    // Revoked: there is no next call, and its grant no longer stands.
    if (!_store.state.connections.containsKey(connectionId)) return;
    _store.change('asked', {...ConnectorState.requestJson(connectionId, requestId, receipt), 'now': _now().millisecondsSinceEpoch});
  }
}
