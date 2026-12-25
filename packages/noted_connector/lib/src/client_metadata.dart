// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'clients.dart';

/// The addresses of a host name.
typedef LookUp = Future<List<InternetAddress>> Function(String host);

/// A TLS connection to [address] whose certificate is checked for [host].
typedef Dial = Future<Socket> Function(InternetAddress address, int port, String host);

/// Whether [address] is a public one: not of this computer, a local network, a
/// special range, or an IPv6 form that carries an IPv4 address.
bool isPublicAddress(InternetAddress address) {
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    final v = b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
    bool within(int base, int bits) => v >> (32 - bits) == base >> (32 - bits);
    return !(within(0x00000000, 8) || // this network
        within(0x0a000000, 8) ||
        within(0x64400000, 10) || // carrier NAT
        within(0x7f000000, 8) ||
        within(0xa9fe0000, 16) || // link-local, cloud metadata
        within(0xac100000, 12) ||
        within(0xc0000000, 24) ||
        within(0xc0000200, 24) ||
        within(0xc0586300, 24) ||
        within(0xc0a80000, 16) ||
        within(0xc6120000, 15) ||
        within(0xc6336400, 24) ||
        within(0xcb007100, 24) ||
        b[0] >= 224); // multicast, reserved, broadcast
  }
  if (address.type != InternetAddressType.IPv6) return false;
  // Global unicast only (2000::/3): this leaves out ::1, fc00::/7, fe80::/10,
  // mapped and compatible IPv4 and 64:ff9b::/96. Inside it the special ranges.
  if (b[0] & 0xe0 != 0x20) return false;
  if (b[0] == 0x20 && b[1] == 0x01 && (b[2] < 2 || b[2] == 0x0d && b[3] == 0xb8)) return false; // 2001::/23, 2001:db8::/32
  if (b[0] == 0x20 && b[1] == 0x02) return false; // 6to4
  return !(b[0] == 0x3f && b[1] == 0xff && b[2] < 0x10); // 3fff::/20
}

/// The production [Dial].
Future<Socket> dialTls(InternetAddress address, int port, String host, {SecurityContext? context}) async {
  final socket = await Socket.connect(address, port);
  try {
    return await SecureSocket.secure(socket, host: host, context: context);
  } on Object {
    socket.destroy();
    rethrow;
  }
}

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
        final socket = _dialInTurn(addresses, uri.host, since);
        return ConnectionTask.fromSocket(socket, () => unawaited(socket.then((s) => s.destroy(), onError: (_) {})));
      };
    try {
      return await _read(client, uri, clientId).timeout(timeLimit);
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // The first of [addresses], all checked, that answers. Each gets its share of
  // the time left, so one that never answers doesn't use up the others'.
  Future<Socket> _dialInTurn(List<InternetAddress> addresses, String host, Stopwatch since) async {
    for (final (i, address) in addresses.indexed) {
      final left = timeLimit - since.elapsed;
      if (left <= Duration.zero) break;
      final dialled = _dial(address, 443, host);
      try {
        return await dialled.timeout(left ~/ (addresses.length - i));
      } on Object {
        unawaited(dialled.then((s) => s.destroy(), onError: (_) {}));
      }
    }
    throw const SocketException('No address answered.');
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
