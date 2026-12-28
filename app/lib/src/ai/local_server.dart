// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:noted_core/noted_core.dart' show notedServerVersion;

/// Where this computer's copy of the AI server stands.
enum LocalServerState {
  /// The installed copy is this Noted's own server.
  ready,

  /// There is no installed copy.
  missing,

  /// There is one, and it isn't shown to be this Noted's.
  unconfirmed,
}

/// The installed AI server; [path] only when it is [LocalServerState.ready].
typedef LocalServer = ({LocalServerState state, String? path});

/// The AI server in [folder], where `register-mcp.ps1` installs it (0133, 0293).
///
/// It is offered only when it is the very file packaged beside this app, whose
/// `noted_mcp.version` is [notedServerVersion]: an older copy would let an AI app
/// past the grants this Noted writes. Nothing is ever started. [app] is the
/// app's own executable.
Future<LocalServer> findLocalServer(Directory? folder, {String? app}) async {
  if (folder == null) return (state: LocalServerState.missing, path: null);
  final name = Platform.isWindows ? 'noted_mcp.exe' : 'noted_mcp';
  final sep = Platform.pathSeparator;
  final installed = '${folder.path}$sep$name';
  final own = File(app ?? Platform.resolvedExecutable).parent.path;
  final (packaged, version) = ('$own$sep$name', '$own${sep}noted_mcp.version');
  final state = await Isolate.run(() => _check(installed, packaged, version));
  return (state: state, path: state == LocalServerState.ready ? installed : null);
}

LocalServerState _check(String installed, String packaged, String version) {
  bool isFile(String path) => FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file;
  try {
    if (FileSystemEntity.typeSync(installed, followLinks: false) == FileSystemEntityType.notFound) {
      return LocalServerState.missing;
    }
    final (a, b, v) = (File(installed), File(packaged), File(version));
    final same =
        isFile(installed) &&
        isFile(packaged) &&
        isFile(version) &&
        v.readAsStringSync().trim() == notedServerVersion &&
        a.lengthSync() == b.lengthSync() &&
        listEquals(a.readAsBytesSync(), b.readAsBytesSync());
    return same ? LocalServerState.ready : LocalServerState.unconfirmed;
  } on Object {
    return LocalServerState.unconfirmed;
  }
}
