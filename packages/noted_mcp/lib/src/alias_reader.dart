// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/model/ids.dart' show newId, randomBytesBase64Url;

/// Reads the alias store (0272) and nothing more: the server never writes,
/// locks or creates `aliases.json` (invariant 4). Each lookup reads the file
/// afresh, so a save or a revoke in the app is seen on the next call; a
/// sharing error (the app is replacing the file) is tried again for up to a
/// second.
///
/// [dir] is null when no folder was given (a test, or a platform with none):
/// then nothing resolves.
final class AliasReader {
  const AliasReader(this.dir, {this.retryFor = const Duration(seconds: 1)});

  final Directory? dir;
  final Duration retryFor;

  /// The code saved under [name], or null: unknown, malformed, a store that is
  /// missing, unreadable or of a newer format. The caller never says which.
  Future<String?> resolve(String name) async {
    final clean = cleanAiAliasName(name);
    if (clean == null) return null;
    return _codeIn(await _read(), clean);
  }

  /// As [resolve], read in one step for the moment right before a change; null
  /// also for a store in use.
  String? codeNow(String name) {
    final d = dir, clean = cleanAiAliasName(name);
    if (d == null || clean == null) return null;
    try {
      final bytes = File('${d.path}${Platform.pathSeparator}$aiAliasFileName').readAsBytesSync();
      final parsed = AiAliasFile.parse(utf8.decode(bytes, allowMalformed: true));
      return parsed.usable ? _codeIn(parsed, clean) : null;
    } on FileSystemException {
      return null;
    }
  }

  static String? _codeIn(AiAliasFile? store, String name) {
    final code = store?.named(name)?.code;
    return code != null && parseAiToken(code) != null ? code : null;
  }

  /// Every saved name with a code that is well formed.
  Future<List<AiAlias>> saved() async => [
    for (final a in (await _read())?.aliases ?? const <AiAlias>[])
      if (a.codeId != null) a,
  ];

  Future<AiAliasFile?> _read() async {
    final d = dir;
    if (d == null) return null;
    final file = File('${d.path}${Platform.pathSeparator}$aiAliasFileName');
    final deadline = DateTime.now().add(retryFor);
    while (true) {
      try {
        final parsed = AiAliasFile.parse(
          utf8.decode(await file.readAsBytes(), allowMalformed: true),
        );
        return parsed.usable ? parsed : null;
      } on FileSystemException {
        if (!await file.exists() || DateTime.now().isAfter(deadline)) {
          return null;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  }
}

/// A fresh, random, well-formed code that was never issued. It stands in for
/// an alias that doesn't resolve, so the call goes on as one with a revoked
/// code and nothing tells the two apart.
String neverIssuedCode() => 'noted_${newId()}_${randomBytesBase64Url(32)}';

/// Where the app keeps the alias store on this computer (see
/// [aiAliasDirectoryPath]), or null when the platform gives no folder. Only the
/// executable's entry uses this; a test passes a scratch folder.
Directory? defaultAliasDirectory() {
  final path = aiAliasDirectoryPath(
    Platform.environment,
    Platform.operatingSystem,
  );
  return path == null ? null : Directory(path);
}
