// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'attachment_platform.dart';

/// This install's id: 32 lowercase hex characters in the file `install-id` of
/// the cache folder (never in a binder or page, so never synced). A text file
/// box names it as the owner of its draft (R-8).
///
/// Until [load] has run, [value] is null (nobody owns a draft). Call [load]
/// once the app owns its data (the recovery lock is held, so this process is
/// the file's only writer), before the first page loads.
final class InstallId {
  /// [directory] is the cache folder (default: [defaultCacheDirectory]);
  /// [environment] and [windows] are seams for tests.
  InstallId({this.directory, Map<String, String>? environment, bool? windows, this.random})
    : _environment = environment ?? Platform.environment,
      _windows = windows ?? Platform.isWindows;

  final Directory? directory;
  final Map<String, String> _environment;
  final bool _windows;
  final Random? random;
  String? _value;

  /// The id, or null before [load] has run.
  String? get value => _value;

  /// The file's name in the cache folder.
  static const String fileName = 'install-id';

  static final RegExp _valid = RegExp(r'^[0-9a-f]{32}$');

  /// Reads the id, or makes it (written to `install-id.tmp`, flushed, renamed
  /// over `install-id`). An unreadable file or one that isn't 32 hex is
  /// replaced the same way. If it can't be written, the id lives for this run
  /// only. On Windows without `LOCALAPPDATA` there is no local folder (the
  /// fallback would be the roaming one), so the id is in memory only.
  String load() {
    if (_value != null) return _value!;
    final dir = _folder();
    if (dir != null) {
      final file = File('${dir.path}${Platform.pathSeparator}$fileName');
      try {
        final text = file.readAsStringSync().trim();
        if (_valid.hasMatch(text)) return _value = text;
      } on Object {
        // Missing or unreadable: made below.
      }
      final fresh = _make();
      try {
        dir.createSync(recursive: true);
        final tmp = File('${file.path}.tmp');
        final out = tmp.openSync(mode: FileMode.write);
        try {
          out.writeStringSync(fresh);
          out.flushSync();
        } finally {
          out.closeSync();
        }
        tmp.renameSync(file.path);
      } on Object catch (e) {
        debugPrint('The install id was not saved: $e');
      }
      return _value = fresh;
    }
    return _value = _make();
  }

  Directory? _folder() {
    if (_windows) {
      final local = _environment['LOCALAPPDATA'];
      if (local == null || local.isEmpty) return null;
    }
    return directory ?? defaultCacheDirectory();
  }

  String _make() {
    final r = random ?? Random.secure();
    return [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }
}
