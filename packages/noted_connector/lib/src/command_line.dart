// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'data_folder.dart';
import 'journal.dart';
import 'store.dart';

/// How to start the connector.
const String usage = '''
noted_connector init --data-dir DIR
    Makes the data folder and prints the owner key, once.
noted_connector replace-owner --data-dir DIR
    Prints a new owner key, once. The old one stops working; connections stay.
''';

/// Runs the command line [arguments]. Standard output gets the owner key from
/// `init` and `replace-owner` and from nothing else.
Future<int> runConnector(List<String> arguments, {required StringSink out, required StringSink err}) async {
  try {
    final command = arguments.firstOrNull;
    final options = _options(arguments.skip(command == null || command.startsWith('--') ? 0 : 1).toList());
    switch (command) {
      case 'init' || 'replace-owner':
        final path = options.remove('data-dir');
        if (path == null || path.isEmpty || options.isNotEmpty) throw const _Usage();
        return _ownerCommand(command!, path, out, err);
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
  } on FileSystemException catch (e) {
    err.writeln('A file can\'t be used: ${e.osError?.message ?? e.message}');
  }
  return 1;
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
