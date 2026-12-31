// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The hook the installer tests on GitHub's runner drive an update with. It
// exists only in a build made with
// `--dart-define=NOTED_UPDATE_TEST=<public key>|<http://127.0.0.1:port>`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import '../app_settings.dart';
import 'app_update.dart';
import 'update_document.dart';
import 'update_feed.dart';
import 'update_file.dart';
import 'update_run.dart';
import 'update_windows.dart';

const String updateTestDefine = String.fromEnvironment('NOTED_UPDATE_TEST');

/// The key and the address the define names; null when it isn't that.
({SimplePublicKey key, Uri base})? parseUpdateTest(String define) {
  final parts = define.split('|');
  if (parts.length != 2) return null;
  final key = parseUpdateKey(parts[0]);
  final base = Uri.tryParse(parts[1]);
  if (key == null || base == null || base.scheme != 'http' || base.host != '127.0.0.1') return null;
  return (key: key, base: base);
}

/// The test build's updater: the define's key and address, loopback accepted,
/// R from `NOTED_UPDATE_TEST_DIR`, a check after one second. A define that
/// isn't one gives a copy without a key.
AppUpdate createHookedUpdate({
  required UpdateDocument document,
  required AppSettings settings,
  required Future<void> Function() close,
}) {
  final test = parseUpdateTest(updateTestDefine);
  final folder = Platform.environment['NOTED_UPDATE_TEST_DIR'];
  final system = WindowsUpdateSystem(updateFolder: folder == null || folder.isEmpty ? null : folder);
  final update = AppUpdate(
    document: document,
    settings: settings,
    system: system,
    feed: UpdateFeed(keys: [?test?.key], api: test?.base, loopback: test != null),
    close: close,
    times: const UpdateTimes(firstCheck: Duration(seconds: 1)),
  );
  final r = system.updateDirectory;
  if (r != null) UpdateTestHook(update, r).start();
  return update;
}

/// Writes `R\test-state.json` at each change and clicks the button when the
/// file `R\click` appears.
class UpdateTestHook {
  UpdateTestHook(this.update, this.folder, {this.poll = const Duration(milliseconds: 250)});

  final AppUpdate update;
  final String folder;
  final Duration poll;

  Timer? _timer;
  String _written = '';

  void start() {
    try {
      Directory(folder).createSync(recursive: true);
      writeWhole(joinPath(folder, 'noted-update-test-hook'), '');
    } on FileSystemException {
      // The test then sees no state.
    }
    update.addListener(report);
    update.document.changes.addListener(report);
    _timer = Timer.periodic(poll, (_) => _tick());
  }

  void dispose() {
    _timer?.cancel();
    update.removeListener(report);
    update.document.changes.removeListener(report);
  }

  void _tick() {
    final click = joinPath(folder, 'click');
    if (update.offered != null && !update.working && File(click).existsSync()) {
      removeIfThere(click);
      unawaited(update.update());
    }
    report();
  }

  void report() {
    final installed = update.installed;
    final state = jsonEncode({
      'state': update.state.name,
      'message': update.message,
      'version': installed == null ? '' : '${installed.name}-build${installed.build}',
      'page': update.document.pageId ?? '',
      'started': update.started,
      'pid': update.system.processId,
    });
    if (state == _written) return;
    try {
      writeWhole(joinPath(folder, 'test-state.json'), state);
      _written = state;
    } on FileSystemException {
      // Being read: the next tick writes it.
    }
  }
}
