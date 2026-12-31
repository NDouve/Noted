// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The one place old-copies.ps1 is started: Windows PowerShell from the system
// folder, with no window, the system folder as its current folder. It is waited
// for up to a limit and never killed: it may be in the middle of a move.
import 'dart:async';
import 'dart:io';

/// Runs the script; a fake in tests.
abstract interface class OldCopiesScript {
  /// What the script wrote to stdout when it ended with exit 0 within [limit];
  /// null for anything else.
  Future<List<int>?> run(List<String> arguments, Duration limit);
}

/// `Process.start`, so that tests start nothing.
typedef ProcessStarter = Future<Process> Function(
  String program,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
});

// The answers are a few paths; more than this is not one.
const int _maxAnswer = 1 << 20;

class PowerShellScript implements OldCopiesScript {
  PowerShellScript({required this.systemDirectory, required this.programDirectory, this.start = Process.start});

  /// The system folder as Windows reports it, and the installed program's.
  final String? Function() systemDirectory;
  final String? Function() programDirectory;
  final ProcessStarter start;

  @override
  Future<List<int>?> run(List<String> arguments, Duration limit) async {
    final system = systemDirectory();
    final program = programDirectory();
    if (system == null || program == null) return null;
    try {
      // A normal start gives the child no window.
      final process = await start(
        '$system\\WindowsPowerShell\\v1.0\\powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          '$program\\old-copies.ps1',
          ...arguments,
        ],
        workingDirectory: system,
        // Only Windows' own modules, whatever Noted was started from: those of
        // PowerShell 7 don't load in Windows PowerShell.
        // In capitals, as Dart lists the inherited ones here: in another case the
        // script gets both, and .NET Framework then can't start a program from it.
        environment: {'PSMODULEPATH': '$system\\WindowsPowerShell\\v1.0\\Modules'},
      );
      final out = <int>[];
      var tooMuch = false;
      // Both pipes are read to their end even after the limit: a full pipe
      // would stop the script.
      final read = process.stdout.forEach((chunk) {
        tooMuch = tooMuch || out.length + chunk.length > _maxAnswer;
        if (!tooMuch) out.addAll(chunk);
      });
      process.stderr.drain<void>().ignore();
      process.stdin.close().ignore();
      final ended = () async {
        await read;
        return process.exitCode;
      }();
      ended.ignore();
      final code = await ended.timeout(limit);
      return code == 0 && !tooMuch ? out : null;
    } on Object {
      // Not started, not readable or too long.
      return null;
    }
  }
}
