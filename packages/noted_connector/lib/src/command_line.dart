// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'clients.dart';
import 'connector.dart';
import 'data_folder.dart';
import 'journal.dart';
import 'local_storage.dart';
import 'store.dart';

/// How to start the connector.
const String usage = '''
noted_connector --data-dir DIR --binder-root DIR --public-origin ORIGIN [--listen ADDRESS] [--port PORT]
    Serves the binders in the folder to the AIs the owner allows. ORIGIN is the
    https:// address a proxy or tunnel gives it. It listens on 127.0.0.1:8787
    unless told otherwise.
noted_connector init --data-dir DIR
    Makes the data folder and prints the owner key, once.
noted_connector replace-owner --data-dir DIR
    Prints a new owner key, once. The old one stops working; connections stay.
''';

/// Runs the command line [arguments]. Standard output gets the owner key from
/// `init` and `replace-owner` and from nothing else. The server runs until [stop].
Future<int> runConnector(List<String> arguments, {required StringSink out, required StringSink err, Future<void>? stop}) async {
  try {
    final first = arguments.firstOrNull;
    final command = first == null || first.startsWith('--') ? null : first;
    final options = _options(arguments.skip(command == null ? 0 : 1).toList());
    switch (command) {
      case final String owner when owner == 'init' || owner == 'replace-owner':
        final path = options.remove('data-dir');
        if (path == null || path.isEmpty || options.isNotEmpty) throw const _Usage();
        return _ownerCommand(owner, path, out, err);
      case null:
        return await _serve(options, err, stop ?? _signalled());
      default:
        throw const _Usage();
    }
  } on _Usage {
    err.write(usage);
    return 64;
  } on DataFolderProblem catch (e) {
    err.writeln(e.message);
  } on StoreUnavailable catch (e) {
    err.writeln(e.message);
  } on SocketException catch (e) {
    err.writeln('Can\'t listen there: ${e.osError?.message ?? e.message}');
  } on FileSystemException catch (e) {
    err.writeln('A file can\'t be used: ${e.osError?.message ?? e.message}');
  }
  return 1;
}

Future<int> _serve(Map<String, String> options, StringSink err, Future<void> stop) async {
  final data = options.remove('data-dir') ?? '', root = options.remove('binder-root') ?? '';
  final origin = _originOf(options.remove('public-origin') ?? '');
  final address = InternetAddress.tryParse(options.remove('listen') ?? '127.0.0.1');
  final port = int.tryParse(options.remove('port') ?? '8787') ?? -1;
  if (data.isEmpty || root.isEmpty || origin == null || address == null || port < 0 || port > 65535 || options.isNotEmpty) {
    throw const _Usage();
  }
  final folder = DataFolder.open(data);
  try {
    final files = StoreFiles(folder);
    if (!Journal.isThere(files)) {
      err.writeln('There is no store in this folder. Run "noted_connector init" first.');
      return 1;
    }
    if (!Directory(root).existsSync()) {
      err.writeln('There is no binder folder there.');
      return 1;
    }
    final binders = Directory(root).resolveSymbolicLinksSync();
    if (_within(folder.path, binders)) {
      err.writeln('The data folder is in the binder folder, which may be synced. Keep it somewhere else.');
      return 1;
    }
    final connector = await Connector.start(
      files: files,
      store: ConnectorStore.open(files),
      storage: LocalStorage(binders),
      origin: origin,
      problem: (text) => err.writeln(text),
      address: address.address,
      port: port,
    );
    err
      ..writeln('Data folder: ${folder.path}')
      ..writeln('Binder folder: $binders')
      ..writeln('Listening on ${address.address} port ${connector.port}. Set up at $origin/setup');
    await stop;
    await connector.close();
    return 0;
  } finally {
    folder.close();
  }
}

// An https origin: nothing after the host and port, and no user.
String? _originOf(String text) {
  final u = httpsAddress(text);
  if (u == null || u.hasQuery || (u.path.isNotEmpty && u.path != '/')) return null;
  return u.origin;
}

bool _within(String path, String folder) {
  String plain(String p) => Platform.isWindows ? p.toLowerCase().replaceAll(r'\', '/') : p;
  return '${plain(path)}/'.startsWith('${plain(folder)}/');
}

// Until someone stops the program.
Future<void> _signalled() {
  final done = Completer<void>();
  for (final signal in [ProcessSignal.sigint, if (!Platform.isWindows) ProcessSignal.sigterm]) {
    signal.watch().first.then((_) {
      if (!done.isCompleted) done.complete();
    });
  }
  return done.future;
}

int _ownerCommand(String command, String path, StringSink out, StringSink err) {
  final folder = DataFolder.open(path, create: command == 'init');
  try {
    final files = StoreFiles(folder);
    final there = Journal.isThere(files);
    if (command == 'init' && there) {
      err.writeln('There is a store in this folder already. "noted_connector replace-owner" gives it a new owner key.');
      return 1;
    }
    if (command == 'replace-owner' && !there) {
      err.writeln('There is no store in this folder. Run "noted_connector init" first.');
      return 1;
    }
    err.writeln('Data folder: ${folder.path}');
    final key = command == 'init' ? ConnectorStore.create(files) : ConnectorStore.open(files).replaceOwner();
    err.writeln('The owner key, shown only now. Keep it in a password manager:');
    out.writeln(key);
    return 0;
  } finally {
    folder.close();
  }
}

Map<String, String> _options(List<String> arguments) {
  final out = <String, String>{};
  for (var i = 0; i < arguments.length; i += 2) {
    final name = arguments[i];
    if (!name.startsWith('--') || i + 1 >= arguments.length || out.containsKey(name.substring(2))) throw const _Usage();
    out[name.substring(2)] = arguments[i + 1];
  }
  return out;
}

final class _Usage implements Exception {
  const _Usage();
}
