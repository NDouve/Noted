// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:noted_auth/noted_auth.dart' show AuthSession;
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/journal.dart';
import 'package:noted_connector/src/microsoft.dart' show FileTokenStore;
import 'package:noted_connector/src/onedrive.dart' show OneDriveStorage;
import 'package:noted_connector/src/storage.dart' show OneDriveAccount;
import 'package:noted_connector/src/store.dart';
import 'package:noted_core/noted_core.dart' show contentHash;

// What deploy/noted needs of a data folder beside the connector's own commands.

const String storeUsage = '''
store account DIR
    Prints a mark of the OneDrive account the connector uses. It only reads, also
    while the connector runs. Ends with 0 when a sign-in to it is kept, with 4 when
    that has ended, and with 3 when there is no account.
store forget DIR
    For a data folder that comes from a backup: ends every connection, clears what new
    ones get and the addresses apps may use, signs out of Microsoft, deletes the
    copies and ends the owner key.
    "noted_connector replace-owner" then gives a new one.
''';

Future<void> main(List<String> arguments) async {
  exitCode = runStore(arguments, out: stdout, err: stderr);
}

int runStore(List<String> arguments, {required StringSink out, required StringSink err}) {
  try {
    switch (arguments) {
      case ['account', final dir]:
        final account = readAccount(dir);
        if (account == null) return 3;
        out.writeln(OneDriveStorage.markOf(account));
        return hasSignIn(dir, account) ? 0 : 4;
      case ['forget', final dir]:
        forget(dir);
        return 0;
      default:
        err.write(storeUsage);
        return 64;
    }
  } on DataFolderProblem catch (e) {
    err.writeln(e.message);
  } on StoreUnavailable catch (e) {
    err.writeln(e.message);
  } on FileSystemException catch (e) {
    err.writeln('A file can\'t be used: ${e.osError?.message ?? e.message}');
  }
  return 1;
}

/// The OneDrive account the connector of the data folder [dir] is signed in to, or null.
///
/// Read from a copy of the store, which is deleted again: the connector may run, and
/// nothing in its folder is written, the lock included.
OneDriveAccount? readAccount(String dir) {
  final copy = Directory.systemTemp.createTempSync('noted');
  // The check below wants it for its owner only, and it isn't made so everywhere.
  if (!Platform.isWindows) Process.runSync('chmod', ['700', copy.path]);
  try {
    // The heads first: a change that comes in between is then a row without its head,
    // which the store takes. Both names are what is copied, never the sign-in's file.
    for (final name in [Journal.headsName, Journal.stateName]) {
      final file = File('$dir/$name');
      if (!file.existsSync()) throw const DataFolderProblem('There is no store in this folder.');
      // Keeps the rights, which are the owner's only.
      file.copySync('${copy.path}/$name');
    }
    final folder = DataFolder.open(copy.path, checkStore: ConnectorStore.check);
    try {
      final choice = StoredOneDrive(ConnectorStore.open(StoreFiles(folder))).now;
      return choice != null && choice.isSignedIn ? choice.account : null;
    } finally {
      folder.close();
    }
  } finally {
    copy.deleteSync(recursive: true);
  }
}

/// Whether the data folder [dir] keeps a sign-in Microsoft may still take for
/// [account]. The connector deletes it when Microsoft refuses it; a withdrawal it hasn't
/// met yet doesn't show here.
bool hasSignIn(String dir, OneDriveAccount account) {
  final file = File('$dir/${FileTokenStore.name}');
  final prefix = AuthSession.refreshKey('');
  if (!file.existsSync()) return false;
  try {
    return switch (jsonDecode(file.readAsStringSync())) {
      final Map<String, Object?> kept => kept.keys.any(
        (k) => k.startsWith(prefix) && contentHash(utf8.encode(k.substring(prefix.length))) == account.account,
      ),
      _ => false,
    };
  } on FormatException {
    // The connector takes it for none too.
    return false;
  }
}

/// Ends all access the store of [dir] gives. A stop in the middle leaves a store that
/// opens, and doing it again does the rest.
void forget(String dir) {
  final folder = DataFolder.open(dir, checkStore: ConnectorStore.check);
  try {
    final store = ConnectorStore.open(StoreFiles(folder));
    for (final id in store.state.connections.keys.toList()) {
      store.change('revoke', {'connection': id});
    }
    for (final binder in store.state.defaults.keys.toList()) {
      store.change('default', {'binder': binder, 'permission': null});
    }
    for (final uri in store.state.callbacks.toList()) {
      store.change('callback_removed', {'uri': uri});
    }
    if (store.state.oneDrive?.isSignedIn ?? false) store.change('signed_out', {});
    // Known to nobody.
    store.replaceOwner();
    for (final name in [FileTokenStore.name, '${FileTokenStore.name}.new']) {
      final file = folder.file(name);
      if (file.existsSync()) file.deleteSync();
    }
    final copies = Directory('${folder.path}/${DataFolder.cacheName}');
    if (copies.existsSync()) copies.deleteSync(recursive: true);
  } finally {
    folder.close();
  }
}
