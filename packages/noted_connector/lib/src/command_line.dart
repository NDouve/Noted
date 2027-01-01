// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:noted_mcp/noted_mcp.dart' show aiRunningLockFileName;

import 'clients.dart';
import 'connector.dart';
import 'data_folder.dart';
import 'journal.dart' show StoreUnavailable;
import 'local_storage.dart';
import 'microsoft.dart' show MicrosoftAddresses;
import 'onedrive.dart';
import 'outgoing.dart' show Dial;
import 'storage.dart';
import 'store.dart';

/// How to start the connector.
const String usage = '''
noted_connector --data-dir DIR --binder-root DIR --public-origin ORIGIN [--change-requests=NOTEDDATA|no-noted-here] [--listen ADDRESS] [--port PORT]
    Serves the binders in the folder to the AIs the owner allows. ORIGIN is the
    https:// address a proxy or tunnel gives it. It listens on 127.0.0.1:8787
    unless told otherwise.
    With --change-requests an AI you allow it to can ask for changes to AI boxes,
    which wait in the binder's folder until Noted applies them (no Noted does yet).
    NOTEDDATA is the data folder of the Noted on this computer; nothing is sent
    while it runs. no-noted-here says that no Noted runs on this computer.
noted_connector --data-dir DIR --storage onedrive --public-origin ORIGIN [--onedrive-filing [--onedrive-filing-account MARK]] [--listen ADDRESS] [--port PORT]
    The same with binders on OneDrive. NOTED_MS_CLIENT_ID is the id of your app
    registration at Microsoft. With --onedrive-filing an AI you allow it to can add
    entries to a binder's Inbox.md on a personal OneDrive; without it nothing on
    OneDrive is changed. With --onedrive-filing-account it files only while the
    server uses the account this mark stands for.
noted_connector init --data-dir DIR
    Makes the data folder and prints the owner key, once.
noted_connector replace-owner --data-dir DIR
    Prints a new owner key, once. The old one stops working; connections stay.
noted_connector health [--port PORT]
    Ends with 0 when a server on this computer answers.
''';

/// Runs the command line [arguments]. Standard output gets the owner key from
/// `init` and `replace-owner` and from nothing else. The server runs until [stop].
///
/// [isLockHeld] says whether a second process is refused the lock of a data folder. It
/// has no default: the program's own is [isLockHeldByProgram].
/// [addresses] and [dial] are Microsoft's and how it is reached, for a test.
Future<int> runConnector(
  List<String> arguments, {
  required StringSink out,
  required StringSink err,
  Future<void>? stop,
  Map<String, String>? environment,
  required Future<bool> Function(String dataPath) isLockHeld,
  MicrosoftAddresses? addresses,
  Dial? dial,
}) async {
  try {
    final first = arguments.firstOrNull;
    final command = first == null || first.startsWith('--') ? null : first;
    final rest = arguments.skip(command == null ? 0 : 1).toList();
    // The one option without a value.
    final isFilingOn = command == null && rest.remove(OneDriveStorage.filingOption);
    const requests = '--change-requests=';
    final options = _options([
      for (final a in rest)
        if (a.startsWith(requests)) ...['--change-requests', a.substring(requests.length)] else a,
    ]);
    switch (command) {
      case final String owner when owner == 'init' || owner == 'replace-owner':
        final path = options.remove('data-dir');
        if (path == null || path.isEmpty || options.isNotEmpty) throw const _Usage();
        return _ownerCommand(owner, path, out, err);
      case 'health':
        final port = int.tryParse(options.remove('port') ?? '8787') ?? 0;
        if (port < 1 || port > 65535 || options.isNotEmpty) throw const _Usage();
        return await _isAnswering(port) ? 0 : 1;
      case _lockCommand:
        final path = options.remove('data-dir');
        if (path == null || options.isNotEmpty) throw const _Usage();
        return DataFolder.isLockRefused(path) ? 0 : 1;
      case null:
        return await _serve(options, isFilingOn, err, stop, environment ?? Platform.environment, isLockHeld, addresses, dial);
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


// Asked by a server of the program it is itself, never by a person.
const String _lockCommand = 'is-lock-refused';

/// Whether a second noted_connector is refused the lock of [dataPath]. On macOS and
/// Linux it starts the program it runs in once more, so only noted_connector may use
/// it: another one, a test's for example, may never end with these arguments.
Future<bool> isLockHeldByProgram(String dataPath) async {
  if (Platform.isWindows) return DataFolder.isLockRefused(dataPath);
  final program = Platform.resolvedExecutable, name = program.split('/').last;
  final ProcessResult result;
  try {
    result = await Process.run(program, [
      // Run from its source, the program is dart's.
      if (name == 'dart') Platform.script.toFilePath(),
      _lockCommand, '--data-dir', dataPath, //
    ]);
  } on ProcessException {
    throw const DataFolderProblem('Can\'t start a second noted_connector to check the lock of the data folder.');
  }
  return result.exitCode == 0;
}

// Any answer shows that it runs; a server that can't serve says so with a 5xx.
Future<bool> _isAnswering(int port) async {
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 3);
  try {
    final answer = await (await client.getUrl(Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/'))).close().timeout(const Duration(seconds: 3));
    return answer.statusCode < 500;
  } on Exception {
    return false;
  } finally {
    client.close(force: true);
  }
}

Future<int> _serve(
  Map<String, String> options,
  bool isFilingOn,
  StringSink err,
  Future<void>? stop,
  Map<String, String> environment,
  Future<bool> Function(String dataPath) isLockHeld,
  MicrosoftAddresses? addresses,
  Dial? dial,
) async {
  final data = options.remove('data-dir') ?? '', root = options.remove('binder-root');
  final kind = options.remove('storage');
  final filingFor = options.remove(OneDriveStorage.filingAccountOption.substring(2));
  final changes = options.remove('change-requests');
  final origin = _originOf(options.remove('public-origin') ?? '');
  final address = InternetAddress.tryParse(options.remove('listen') ?? '127.0.0.1');
  final port = int.tryParse(options.remove('port') ?? '8787') ?? -1;
  final isOneStorage = root == null ? kind == 'onedrive' : root.isNotEmpty && kind == null;
  if (filingFor != null && !(isFilingOn && RegExp(r'^[0-9a-f]{64}$').hasMatch(filingFor))) throw const _Usage();
  if (data.isEmpty || !isOneStorage || isFilingOn && root != null || origin == null || address == null || port < 0 || port > 65535 || options.isNotEmpty) {
    throw const _Usage();
  }
  if (root != null && !Directory(root).existsSync()) {
    err.writeln('There is no binder folder there.');
    return 1;
  }
  if (changes != null && (changes.isEmpty || root == null)) {
    if (changes.isEmpty) throw const _Usage();
    err.writeln('Change requests are only for binder folders on this computer\'s disk, not for OneDrive.');
    return 1;
  }
  if (changes == noNotedHere && _hasNoted(environment)) {
    err.writeln('Noted\'s data folder is on this computer. Name it with --change-requests, so that nothing is sent while Noted runs.');
    return 1;
  }
  final binders = root == null ? null : Directory(root).resolveSymbolicLinksSync();
  final folder = DataFolder.open(data, binders: binders, checkStore: ConnectorStore.check);
  final signals = stop == null ? _Signals() : null;
  Connector? connector;
  ConnectorStorage? storage;
  var filing = 'off';
  try {
    if (!await isLockHeld(folder.path)) {
      throw const DataFolderProblem('The disk of the data folder doesn\'t keep a second noted_connector out. Put the folder on a disk of this computer.');
    }
    final files = StoreFiles(folder);
    final store = ConnectorStore.open(files);
    if (binders != null) {
      storage = LocalStorage(binders);
    } else {
      final id = (environment['NOTED_MS_CLIENT_ID'] ?? '').trim();
      final drive = OneDriveStorage(
        files: files,
        choices: StoredOneDrive(store),
        receipts: StoredReceipts(store),
        isFilingOn: isFilingOn,
        filingFor: filingFor,
        clientId: id.isEmpty ? null : id,
        addresses: addresses,
        dial: dial,
      );
      storage = drive;
      await drive.start();
      if (isFilingOn) filing = drive.canFile ? 'on' : 'on, but not for the account that is chosen';
    }
    connector = await Connector.start(
      files: files,
      store: store,
      storage: storage,
      origin: origin,
      problem: (text) => err.writeln(text),
      changes: changes == null ? null : ChangeSwitch(binderRoot: binders!, notedData: changes == noNotedHere ? null : Directory(changes).absolute),
      address: address.address,
      port: port,
    );
    err
      ..writeln('Data folder: ${folder.path}')
      ..writeln(binders == null ? 'Binders: on OneDrive, filing to inboxes $filing' : 'Binder folder: $binders')
      ..write(
        changes == null ? '' : 'Change requests: ${changes == noNotedHere ? 'on, with no Noted on this computer' : 'on, never while Noted runs'}\n',
      )
      ..writeln('Listening on ${address.address} port ${connector.port}. Set up at $origin/setup');
    await (stop ?? signals!.first);
    return 0;
  } finally {
    try {
      await (connector?.close() ?? storage?.close());
    } finally {
      folder.close();
      signals?.cancel();
    }
  }
}

/// The value of `--change-requests` that says no Noted runs on this computer.
const String noNotedHere = 'no-noted-here';

// Whether Noted's usual data folder here has the lock file Noted leaves.
bool _hasNoted(Map<String, String> environment) {
  final sep = Platform.pathSeparator;
  final folder = Platform.isWindows && environment['APPDATA'] != null
      ? '${environment['APPDATA']}${sep}Noted'
      : '${environment['HOME'] ?? '.'}$sep.noted';
  return FileSystemEntity.typeSync('$folder$sep$aiRunningLockFileName', followLinks: false) != FileSystemEntityType.notFound;
}

// An https origin: nothing after the host and port, and no user.
String? _originOf(String text) {
  final u = httpsAddress(text);
  if (u == null || u.hasQuery || (u.path.isNotEmpty && u.path != '/')) return null;
  return u.origin;
}

// Someone stops the program. While one is watched the process doesn't end.
final class _Signals {
  _Signals() {
    for (final signal in [ProcessSignal.sigint, if (!Platform.isWindows) ProcessSignal.sigterm]) {
      _watched.add(
        signal.watch().listen((_) {
          if (!_done.isCompleted) _done.complete();
        }),
      );
    }
  }

  final Completer<void> _done = Completer();
  final List<StreamSubscription<ProcessSignal>> _watched = [];

  Future<void> get first => _done.future;

  void cancel() {
    for (final w in _watched) {
      unawaited(w.cancel());
    }
  }
}

int _ownerCommand(String command, String path, StringSink out, StringSink err) {
  final folder = DataFolder.open(path, create: command == 'init', checkStore: ConnectorStore.check);
  try {
    final files = StoreFiles(folder);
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
