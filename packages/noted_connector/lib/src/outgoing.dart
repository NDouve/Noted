// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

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

/// The first of [addresses] that answers, by [dial]. Each gets its share of the
/// time [left], so one that never answers doesn't use up the others'.
Future<Socket> dialInTurn(List<InternetAddress> addresses, int port, String host, Dial dial, Duration Function() left) async {
  for (final (i, address) in addresses.indexed) {
    final time = left();
    if (time <= Duration.zero) break;
    final dialled = dial(address, port, host);
    try {
      return await dialled.timeout(time ~/ (addresses.length - i));
    } on Object {
      unawaited(dialled.then((s) => s.destroy(), onError: (_) {}));
    }
  }
  throw const SocketException('No address answered.');
}

/// [socket] as a connection of an `HttpClient`, which it may give up.
ConnectionTask<Socket> connectionOf(Future<Socket> socket) =>
    ConnectionTask.fromSocket(socket, () => unawaited(socket.then((s) => s.destroy(), onError: (_) {})));
