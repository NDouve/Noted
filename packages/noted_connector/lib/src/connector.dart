// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_mcp/noted_mcp.dart';

import 'access_log.dart';
import 'authority.dart';
import 'change_requests.dart';
import 'client_metadata.dart';
import 'consent.dart';
import 'data_folder.dart';
import 'derivations.dart';
import 'local_storage.dart';
import 'mcp_endpoint.dart';
import 'owner_sessions.dart';
import 'server.dart';
import 'setup.dart';
import 'storage.dart';
import 'store.dart';
import 'web.dart' show maxBodyTime;

/// The whole server over one open data folder. What only the owner or a client's
/// sign-in may touch stays in [Authority] and [OwnerSessions]: the tools get the
/// grants, the folders, the inboxes and the log, and nothing else.
final class Connector {
  Connector._(this.authority, this.sessions, this.requests, this._files, this._storage, this._derivations, this._endpoint, this._server);

  static Future<Connector> start({
    required StoreFiles files,
    required ConnectorStore store,
    required ConnectorStorage storage,
    required String origin,
    required void Function(String text) problem,
    ClientMetadata? metadata,
    DeriveProjectKey? derive,
    DateTime Function() clock = DateTime.now,
    String address = '127.0.0.1',
    int port = 0,
    Duration bodyTime = maxBodyTime,
    ChangeSwitch? changes,
  }) async {
    if (storage is LocalStorage) storage.notedData = changes?.notedData;
    final authority = Authority(store, metadata ?? ClientMetadata(), clock, origin: origin);
    final sessions = OwnerSessions(store, clock);
    final grants = ConnectionGrants(store, storage.kind, refusals: () => storage.refusals);
    final derivations = derive == null ? Derivations() : Derivations(derive);
    final log = AccessLog(files, clock, requests: changes == null ? const {} : ChangeRequests.names);
    final requests = changes == null
        ? null
        : ChangeRequests(
            changes,
            store: store,
            grants: grants,
            storage: storage,
            derivations: derivations,
            log: log,
            clock: clock,
            isStopping: () => files.isStopping,
          );
    bool mayFile(InboxRequest r) => !files.isStopping && grants.revisionOf(r.connectionId) == r.revision;
    final tools = RemoteTools(
      grants,
      storage,
      storage.inbox(mayFile),
      log,
      deriveFor: derivations.derive,
      clock: clock,
    );
    final endpoint = McpEndpoint(
      authority,
      grants,
      derivations,
      tools.call,
      log.refused,
      canFile: () => storage.canFile,
      requests: requests,
    );
    // What was allowed in another storage's binders isn't in this one's.
    Future<FoundBinders> discover() async => switch (store.state.storage) {
      final kind? when kind != storage.kind => const FoundBinders([], settled: false, note: 'The settings are for another storage. Choose this one on the setup page first.'),
      _ => storage.discover(),
    };
    final setup = SetupPages(store, sessions, storage, derivations, changes: changes);
    final server = await ConnectorServer.start(
      store: store,
      authority: authority,
      consent: ConsentPages(store, authority, sessions, discover, canFile: () => storage.canFile, changes: changes),
      mcp: endpoint.handle,
      setup: (show: setup.show, answer: setup.answer),
      problem: problem,
      address: address,
      port: port,
      bodyTime: bodyTime,
    );
    return Connector._(authority, sessions, requests, files, storage, derivations, endpoint, server);
  }

  final Authority authority;
  final OwnerSessions sessions;

  /// Null without `--change-requests`.
  final ChangeRequests? requests;
  final StoreFiles _files;
  final ConnectorStorage _storage;
  final Derivations _derivations;
  final McpEndpoint _endpoint;
  final ConnectorServer _server;

  int get port => _server.port;

  /// How many project phrases wait to be worked out.
  int get waitingPhrases => _derivations.waiting;

  /// Stops the server. From the first line on nothing is written or filed: a
  /// change that runs is refused, not half made, since every write is one
  /// synchronous step. Then it waits for the requests that run, which have lost
  /// their clients, at most for [grace]. One that still runs after that (a disk
  /// that doesn't answer) can only read binders: every way to the data folder is
  /// closed to it, before its lock is released and after.
  Future<void> close({Duration grace = const Duration(seconds: 5)}) async {
    _files.stopWriting();
    _derivations.close();
    _endpoint.close();
    final stored = _storage.close();
    await _server.close(grace: grace);
    await stored;
  }
}
