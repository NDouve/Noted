// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Makes update keys, and signs and checks the file that names an update
// (app/lib/src/update/update_file.dart). release.yml and update-keys.ps1 run
// it. A private key is only ever read from stdin and written to stdout, and
// not to a terminal; it is never an argument, a file or part of a message.
//
//   keygen                                   two lines on stdout: private key, public key
//   public                                   private key on stdin, its public key on stdout
//   sign  <setup> <version-buildN> <commit> <folder>   private key on stdin
//   check <setup> <folder> <public key>...   the app's own check, against those keys
//
// Compile it (dart compile exe) and run the program: dart run's own messages
// would mix with the keys.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:noted/src/update/update_file.dart';

Never _stop(String why) {
  stderr.writeln('update_sign: $why');
  exit(1);
}

Future<String> _sha256(File file) async {
  final sink = Sha256().newHashSink();
  await for (final part in file.openRead()) {
    sink.add(part);
  }
  sink.close();
  return [for (final b in (await sink.hash()).bytes) b.toRadixString(16).padLeft(2, '0')].join();
}

/// The key pair of the private key on stdin. No message repeats its text.
Future<SimpleKeyPair> _privateKey() async {
  final List<int> seed;
  try {
    seed = base64.decode((stdin.readLineSync() ?? '').trim());
  } on FormatException {
    _stop('the private key on stdin is not base64');
  }
  if (seed.length != 32) _stop('the private key on stdin is not 32 bytes');
  return Ed25519().newKeyPairFromSeed(seed);
}

Future<void> main(List<String> args) async {
  switch (args) {
    case ['keygen']:
      if (stdout.hasTerminal) _stop('the private key is not shown: send stdout to the program that keeps it');
      final pair = await Ed25519().newKeyPair();
      stdout.writeln(base64.encode(await pair.extractPrivateKeyBytes()));
      stdout.writeln(base64.encode((await pair.extractPublicKey()).bytes));
    case ['public']:
      final pair = await _privateKey();
      stdout.writeln(base64.encode((await pair.extractPublicKey()).bytes));
    case ['sign', final setupPath, final name, final commit, final folder]:
      final version = UpdateVersion.fromTag('v$name') ?? _stop('the version is not like 0.1.0-build1');
      final setup = File(setupPath);
      if (setup.uri.pathSegments.last != version.setupName) _stop('the setup is not named ${version.setupName}');
      final key = await _privateKey();
      final file = encodeUpdateFile(
        version: version,
        commit: commit,
        made: DateTime.now(),
        size: setup.lengthSync(),
        sha256: await _sha256(setup),
      );
      final signature = await Ed25519().sign(updateSignedBytes(file), keyPair: key);
      File('$folder/$updateFileName').writeAsBytesSync(file);
      File('$folder/$updateSignatureName').writeAsStringSync('${base64.encode(signature.bytes)}\n');
      stdout.writeln('Signed $updateFileName for $version.');
    case ['check', final setupPath, final folder, ...final keys] when keys.isNotEmpty:
      final setup = File(setupPath);
      final tag = 'v${setup.uri.pathSegments.last.replaceFirst('Noted-setup-', '').replaceFirst('.exe', '')}';
      try {
        final update = await checkUpdate(
          file: File('$folder/$updateFileName').readAsBytesSync(),
          signature: File('$folder/$updateSignatureName').readAsBytesSync(),
          tag: tag,
          installed: const UpdateVersion('0.0.0', 0),
          keys: updateKeys(keys),
        );
        if (setup.lengthSync() != update.size) _stop('the setup has another size');
        if (await _sha256(setup) != update.sha256) _stop('the setup has another SHA-256');
        stdout.writeln('The app accepts ${update.setupName}, commit ${update.commit}.');
      } on UpdateRefused catch (e) {
        _stop('the app refuses it: ${e.why.name}');
      }
    default:
      _stop('say keygen, public, sign or check');
  }
}
