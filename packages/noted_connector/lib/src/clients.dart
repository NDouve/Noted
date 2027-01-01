// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'tokens.dart';

/// A client that asks to connect: what it says of itself, and who says so.
final class ClientInfo {
  const ClientInfo({required this.id, required this.name, required this.host, required this.redirectUris});

  final String id;

  /// The name it gives itself, made safe to show ([cleanName]).
  final String name;

  /// The host whose metadata document this is; null for a client that
  /// registered itself, which nothing vouches for.
  final String? host;
  final List<String> redirectUris;
}

/// The callback of Claude's apps.
const String claudeCallback = 'https://claude.ai/api/mcp/auth_callback';

/// Where a consent may be sent to.
enum RedirectKind { claude, thisComputer, ownerAllowed }

final RegExp _loopback = RegExp(r'^http://(localhost|127\.0\.0\.1)(?::([1-9][0-9]{0,4}))?/callback$');
final RegExp _host = RegExp(r'^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$');

/// The kind of [uri], or null when a consent is never sent there: exactly
/// Claude's callback, `/callback` on this computer with any port (Claude Code), or
/// one of [allowed] by the owner, compared as text.
RedirectKind? redirectKind(String uri, List<String> allowed) {
  if (uri == claudeCallback) return RedirectKind.claude;
  if (allowed.contains(uri)) return RedirectKind.ownerAllowed;
  final m = _loopback.firstMatch(uri);
  if (m == null || int.parse(m.group(2) ?? '80') > 65535) return null;
  return RedirectKind.thisComputer;
}

/// Whether [uri] is one of [registered]. Only the port of a callback on this
/// computer may differ (RFC 8252, 7.3).
bool isRegisteredRedirect(String uri, List<String> registered) {
  if (registered.contains(uri)) return true;
  String? withoutPort(String u) => _loopback.firstMatch(u)?.group(1);
  final host = withoutPort(uri);
  return host != null && registered.any((r) => withoutPort(r) == host);
}

/// Why [uri] can't be a callback the owner allows, or null: an exact `https`
/// address, with a plain host name and no user, fragment or odd character.
String? callbackProblem(String uri) {
  const problem = 'A callback address starts with https:// and has a plain host name, no user name and no fragment.';
  final u = httpsAddress(uri);
  return u == null || u.path.isEmpty ? problem : null;
}

/// [text] as an https address written exactly as it is used, or null.
Uri? httpsAddress(String text) {
  if (text.length > 2000 || !RegExp(r'^[\x21-\x7e]+$').hasMatch(text) || text.contains(RegExp(r'["<>\\^`{|}#;,]'))) return null;
  final u = Uri.tryParse(text);
  if (u == null || u.scheme != 'https' || u.userInfo.isNotEmpty || !_host.hasMatch(u.host) || '$u' != text) return null;
  return u;
}

/// A client's or connection's name as it may be shown and written: one line,
/// without control characters, characters that change the direction of text or can't be seen,
/// at most 60 characters, the last of them an ellipsis when it was cut.
String cleanName(String name) {
  final kept = StringBuffer();
  for (final r in name.runes) {
    final hidden =
        r < 0x20 ||
        (r >= 0x7f && r <= 0x9f) ||
        r == 0xad ||
        r == 0x61c ||
        r == 0x180e ||
        (r >= 0x200b && r <= 0x200f) ||
        (r >= 0x2028 && r <= 0x202e) ||
        (r >= 0x2060 && r <= 0x206f) ||
        (r >= 0xd800 && r <= 0xdfff) ||
        r == 0xfeff ||
        (r >= 0xfff0 && r <= 0xfffb) ||
        (r >= 0xe0000 && r <= 0xe0fff);
    kept.write(hidden ? ' ' : String.fromCharCode(r));
  }
  final line = '$kept'.replaceAll(RegExp(r'\s+'), ' ').trim();
  return line.runes.length <= 60 ? line : '${String.fromCharCodes(line.runes.take(59)).trim()}\u2026';
}

/// Dynamic client registration that stores nothing: the id given out is the
/// checked metadata itself and a MAC of it under the store's key, so it works
/// after any restart and a stranger who registers fills nothing.
final class Registrations {
  Registrations(this._key);

  final String Function() _key;

  static const String _start = 'noted.';

  /// The id of a client with [redirectUris], each a [redirectKind], or null
  /// when one isn't or there are none or too many.
  ClientInfo? register(String name, List<String> redirectUris, List<String> allowed) {
    if (redirectUris.isEmpty || redirectUris.length > 8 || redirectUris.any((u) => redirectKind(u, allowed) == null)) return null;
    final clean = cleanName(name);
    final body = base64Url.encode(utf8.encode(jsonEncode({'name': clean, 'redirects': redirectUris}))).replaceAll('=', '');
    return ClientInfo(id: '$_start$body.${macOf(_key(), body)}', name: clean, host: null, redirectUris: redirectUris);
  }

  /// The client [id] was given to, or null when it wasn't given out here.
  ClientInfo? clientOf(String id) {
    final parts = id.split('.');
    if (parts.length != 3 || !id.startsWith(_start) || !sameText(parts[2], macOf(_key(), parts[1]))) return null;
    final json = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map<String, Object?>;
    return ClientInfo(
      id: id,
      name: json['name']! as String,
      host: null,
      redirectUris: [for (final u in json['redirects']! as List<Object?>) u! as String],
    );
  }
}
