// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'clients.dart';
import 'outgoing.dart';

/// Reads client metadata documents (CIMD): the only address this server contacts
/// is the one a client gives as its id, and only when every address of its host
/// is public. The checked address is the one connected to, so a second answer of
/// the name service changes nothing.
final class ClientMetadata {
  ClientMetadata({LookUp? lookUp, Dial? dial, this.timeLimit = const Duration(seconds: 5)})
    : _lookUp = lookUp ?? InternetAddress.lookup,
      _dial = dial ?? dialTls;

  final LookUp _lookUp;
  final Dial _dial;
  final Duration timeLimit;

  static const int maxBytes = 64 * 1024;

  /// [clientId] as an address a metadata document can be at, or null: `https`
  /// on its usual port, a host name (not an address), a path, nothing hidden.
  static Uri? addressOf(String clientId) {
    final u = httpsAddress(clientId);
    if (u == null || u.port != 443 || u.path.length < 2 || !u.host.contains('.')) return null;
    if (InternetAddress.tryParse(u.host) != null || RegExp(r'^[0-9.]+$').hasMatch(u.host)) return null;
    return u;
  }

  /// The client whose document is at [clientId], read now, or null for any
  /// reason: nothing tells a caller what is behind an address.
  Future<ClientInfo?> read(String clientId) async {
    final uri = addressOf(clientId);
    if (uri == null) return null;
    final since = Stopwatch()..start();
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..userAgent = null
      ..autoUncompress = false
      ..connectionFactory = (target, proxyHost, proxyPort) async {
        final addresses = await _lookUp(uri.host);
        if (target.host != uri.host || proxyHost != null || addresses.isEmpty || !addresses.every(isPublicAddress)) {
          throw const SocketException('Not a public address.');
        }
        return connectionOf(dialInTurn(addresses, 443, uri.host, _dial, () => timeLimit - since.elapsed));
      };
    try {
      return await _read(client, uri, clientId).timeout(timeLimit);
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<ClientInfo?> _read(HttpClient client, Uri uri, String clientId) async {
    final request = await client.getUrl(uri);
    request
      ..followRedirects = false
      ..headers.set(HttpHeaders.acceptHeader, 'application/json')
      ..headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final response = await request.close();
    if (response.statusCode != 200) return null;
    final bytes = BytesBuilder(copy: false);
    await for (final part in response) {
      bytes.add(part);
      if (bytes.length > maxBytes) return null;
    }
    final json = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (json is! Map<String, Object?> || json['client_id'] != clientId) return null;
    final method = json['token_endpoint_auth_method'] ?? 'none';
    final redirects = json['redirect_uris'], name = json['client_name'] ?? '';
    if (method != 'none' || name is! String || redirects is! List<Object?> || redirects.isEmpty) return null;
    if (redirects.length > 50 || redirects.any((r) => r is! String)) return null;
    final clean = cleanName(name);
    return ClientInfo(id: clientId, name: clean.isEmpty ? uri.host : clean, host: uri.host, redirectUris: redirects.cast<String>());
  }
}
