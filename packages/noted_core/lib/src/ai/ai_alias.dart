// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'ai_code_format.dart';

/// Code aliases (0272): a code saved on this computer under a name, so an AI
/// passes the name and never the code. This file is the read side, pure Dart
/// with no file access: the file's name and format, the name rules, and the
/// parse. The MCP server (invariant 4) reads the store through this and never
/// writes it; the writer is `ai_alias_store.dart`, which the server doesn't
/// import.

/// The store's file name, in the alias folder (never in a synced folder).
const String aiAliasFileName = 'aliases.json';

/// The `format` this build reads and writes.
const int aiAliasFormat = 1;

/// The longest alias name.
const int aiAliasMaxLength = 64;

/// What a user or an AI is told when a name isn't one.
const String aiAliasNameRule =
    'A name is 1 to $aiAliasMaxLength letters, digits, spaces, "-", "_" or ".", and does not start with "noted_".';

/// The prefix no alias name may start with: a name is never mistaken for a code.
const String _codePrefix = 'noted_';

final RegExp _namePattern = RegExp(r'^[\p{L}\p{Nd} _.\-]+$', unicode: true);

/// [raw] as an alias name (trimmed), or null when it isn't one: 1 to 64
/// characters of letters, digits, space, `-`, `_` and `.`, not starting with
/// `noted_`.
String? cleanAiAliasName(String raw) {
  final n = raw.trim();
  if (n.isEmpty || n.length > aiAliasMaxLength) return null;
  if (n.startsWith(_codePrefix) || !_namePattern.hasMatch(n)) return null;
  return n;
}

/// The store folder's path for the platform [os] (`Platform.operatingSystem`)
/// and its environment [env], or null when the platform gives none (a
/// Windows without LOCALAPPDATA, a Unix without HOME). Never the data folder,
/// never a synced folder.
///
/// Windows `%LOCALAPPDATA%\Noted\mcp`; macOS `~/Library/Application
/// Support/Noted/mcp`; Linux `${XDG_DATA_HOME:-~/.local/share}/noted/mcp`.
String? aiAliasDirectoryPath(Map<String, String> env, String os) {
  String? ok(String? v) => v == null || v.isEmpty ? null : v;
  switch (os) {
    case 'windows':
      final base = ok(env['LOCALAPPDATA']);
      return base == null ? null : '$base\\Noted\\mcp';
    case 'macos':
      final home = ok(env['HOME']);
      return home == null
          ? null
          : '$home/Library/Application Support/Noted/mcp';
    default:
      final xdg = ok(env['XDG_DATA_HOME']);
      if (xdg != null) return '$xdg/noted/mcp';
      final home = ok(env['HOME']);
      return home == null ? null : '$home/.local/share/noted/mcp';
  }
}

/// One saved alias: the [name] and the [code] it holds.
final class AiAlias {
  const AiAlias(this.name, this.code, this.created);

  final String name;
  final String code;

  /// The time it was saved, as the file wrote it (UTC text).
  final String created;

  /// The id of [code], read from the code, or null when it isn't well formed.
  String? get codeId => parseAiToken(code)?.id;
}

/// Why a store file gives no aliases.
enum AiAliasProblem {
  /// Not JSON, or not the shape of the format.
  unreadable,

  /// A `format` above [aiAliasFormat]: nothing resolves, and nothing may
  /// overwrite it.
  newer,
}

/// What a read of the store found: [aliases], or the [problem] (then there are
/// none). [raw] is the whole JSON object, so a writer keeps the keys it
/// doesn't know.
final class AiAliasFile {
  const AiAliasFile._(this.aliases, this.problem, this.raw);

  /// The aliases of a missing file: none.
  static const AiAliasFile empty = AiAliasFile._([], null, null);

  final List<AiAlias> aliases;
  final AiAliasProblem? problem;

  /// The parsed object, with its unknown keys, or null for a missing file or a
  /// problem.
  final Map<String, Object?>? raw;

  bool get usable => problem == null;

  /// Whether the file has an entry under [name] of any kind, including one this
  /// build can't read. Such an entry is kept, and the name isn't free.
  bool has(String name) {
    final map = raw?['aliases'];
    return map is Map && map.containsKey(name);
  }

  /// The alias named [name] (exactly), or null.
  AiAlias? named(String name) {
    for (final a in aliases) {
      if (a.name == name) return a;
    }
    return null;
  }

  /// The names that hold the code with id [codeId].
  List<String> namesOf(String codeId) => [
    for (final a in aliases)
      if (a.codeId == codeId) a.name,
  ];

  /// Parses the file's [text] (a leading byte order mark is ignored).
  static AiAliasFile parse(String text) {
    const bad = AiAliasFile._([], AiAliasProblem.unreadable, null);
    try {
      final json = jsonDecode(text.startsWith('﻿') ? text.substring(1) : text);
      if (json is! Map<String, Object?>) return bad;
      final format = json['format'];
      if (format is! int) return bad;
      if (format > aiAliasFormat) {
        return const AiAliasFile._([], AiAliasProblem.newer, null);
      }
      if (format < 1) return bad;
      final map = json['aliases'];
      if (map is! Map<String, Object?>) return bad;
      final out = <AiAlias>[];
      for (final e in map.entries) {
        final v = e.value;
        // An entry that isn't one is kept in the file (raw) but resolves to nothing.
        if (v is! Map ||
            v['code'] is! String ||
            cleanAiAliasName(e.key) != e.key) {
          continue;
        }
        final created = v['created'];
        out.add(
          AiAlias(
            e.key,
            v['code']! as String,
            created is String ? created : '',
          ),
        );
      }
      return AiAliasFile._(out, null, json);
    } on FormatException {
      return bad;
    }
  }
}
