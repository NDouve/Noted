// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_mcp/noted_mcp.dart';

import 'access_log.dart';
import 'authority.dart';
import 'client_metadata.dart';
import 'consent.dart';
import 'data_folder.dart';
import 'derivations.dart';
import 'mcp_endpoint.dart';
import 'owner_sessions.dart';
import 'server.dart';
import 'setup.dart';
import 'storage.dart';
import 'store.dart';

/// The whole server over one open data folder. What only the owner or a client's
/// sign-in may touch stays in [Authority] and [OwnerSessions]: the tools get the
/// grants, the folders, the inboxes and the log, and nothing else.
final class Connector {
  Connector._(this.authority, this.sessions, this._derivations, this._endpoint, this._server);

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
  }) async {
    final authority = Authority(store, metadata ?? ClientMetadata(), clock, origin: origin);
    final sessions = OwnerSessions(store, clock);
    final grants = ConnectionGrants(store);
    final derivations = derive == null ? Derivations() : Derivations(derive);
    final log = AccessLog(files, storage);
    final tools = RemoteTools(
      grants,
      log.folders,
      storage.inbox((request) => grants.revisionOf(request.connectionId) == request.revision),
      log.sink,
      deriveFor: derivations.derive,
      clock: clock,
    );
    final endpoint = McpEndpoint(
      authority,
      grants,
      derivations,
      (connection, tool, arguments) => log.during(() => tools.call(connection, tool, arguments)),
    );
    final setup = SetupPages(store, sessions, storage, derivations);
    final server = await ConnectorServer.start(
      store: store,
      authority: authority,
      consent: ConsentPages(store, authority, sessions, () async => {for (final b in await storage.discover()) b.binderId: b.name}),
      mcp: endpoint.handle,
      setup: (show: setup.show, answer: setup.answer),
      problem: problem,
      address: address,
      port: port,
    );
    return Connector._(authority, sessions, derivations, endpoint, server);
  }

  final Authority authority;
  final OwnerSessions sessions;
  final Derivations _derivations;
  final McpEndpoint _endpoint;
  final ConnectorServer _server;

  int get port => _server.port;

  /// How many project phrases wait to be worked out.
  int get waitingPhrases => _derivations.waiting;

  /// Stops the server; calls that run lose their client.
  Future<void> close() async {
    _endpoint.close();
    await _server.close();
  }
}
