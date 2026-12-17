// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart' show contentHash;

import 'device_storage.dart';

// The per-install id that keys this install's `pending` records in the binder
// inbox state (design 2026-12-16-01-t4-binder-inbox, revision 8 and 9). It is
// 16 random hex digits in a file of its own, `device-id`, in a folder that is
// never roamed or backed up, so a restored backup, a device transfer or a
// copied profile doesn't clone it. It is never the host name (not unique, and a
// name in a synced file can name its owner).

/// The name of the id file.
const String deviceIdFileName = 'device-id';

/// This install's id: a random 16 hex digits.
String newDeviceId([Random? random]) {
  final r = random ?? Random.secure();
  return [for (var i = 0; i < 8; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
}

final RegExp _idShape = RegExp(r'^[0-9a-f]{16}$');

/// The id at [file], made and written when there is none.
///
/// On desktop [fingerprint] (the SHA-256 of the host name plus the data folder's
/// path, [deviceFingerprint]) is stored beside the id; if it differs at startup
/// the file came from another machine or folder, and a new id is made.
///
/// A file that can't be read, parsed or written gives an id that lives only in
/// this session ([persisted] false) and the file is never written over: this
/// install's records then wait as another device's, never lost.
({String id, bool persisted}) loadDeviceId(File file, {String? fingerprint, Random? random}) {
  try {
    if (file.existsSync()) {
      final json = jsonDecode(file.readAsStringSync());
      if (json is! Map || json['id'] is! String || !_idShape.hasMatch(json['id']! as String)) {
        return (id: newDeviceId(random), persisted: false);
      }
      final stored = json['fingerprint'];
      if (fingerprint == null || stored == fingerprint) return (id: json['id']! as String, persisted: true);
      // Another machine or folder than the one that made it: a new id.
    }
    final id = newDeviceId(random);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode({'format': 1, 'id': id, 'fingerprint': ?fingerprint}));
    return (id: id, persisted: true);
  } on Object {
    return (id: newDeviceId(random), persisted: false);
  }
}

/// The SHA-256 of [hostName] and [dataFolder] (desktop's check that the id file
/// still belongs to this machine and folder).
String deviceFingerprint(String? hostName, String dataFolder) => contentHash(utf8.encode('${hostName ?? ''}\u0000$dataFolder'));

/// Where this install's id file is: not roaming and not backed up.
/// - Windows: `%LOCALAPPDATA%\Noted`;
/// - Android: the app's `no_backup` folder (beside the cache folder);
/// - iOS and macOS: in Caches;
/// - Linux: the app data folder ([dataFolder], beside `binders.json`).
/// Null where there is no such folder (the web build): the session id is then
/// in memory.
File? defaultDeviceIdFile({required Directory dataFolder}) {
  if (kIsWeb) return null;
  final sep = Platform.pathSeparator;
  if (isMobilePlatform) {
    final cache = deviceCacheDirectory();
    if (cache == null) return null;
    if (defaultTargetPlatform == TargetPlatform.android) {
      // `<data>/cache/Noted` → `<data>/no_backup`. A cache folder of another
      // shape gives no file: the id is then in memory, never in a folder that
      // may be backed up.
      if (cache.parent.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull != 'cache') return null;
      return File('${cache.parent.parent.path}${sep}no_backup$sep$deviceIdFileName');
    }
    return File('${cache.path}$sep$deviceIdFileName');
  }
  if (Platform.isWindows) {
    final local = Platform.environment['LOCALAPPDATA'];
    if (local != null && local.isNotEmpty) return File('$local${sep}Noted$sep$deviceIdFileName');
    return null;
  }
  if (Platform.isMacOS) {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) return File('$home${sep}Library${sep}Caches${sep}Noted$sep$deviceIdFileName');
    return null;
  }
  return File('${dataFolder.path}$sep$deviceIdFileName');
}

/// This install's id as the app reads it: [loadDeviceId] on [file] (else on
/// [defaultDeviceIdFile]), with the desktop fingerprint; an in-memory id when
/// there is no file, or when [inMemory] says so (a test factory with no profile).
String startupDeviceId({required Directory dataFolder, String? hostName, File? file, bool inMemory = false}) {
  if (inMemory) return newDeviceId();
  final target = file ?? defaultDeviceIdFile(dataFolder: dataFolder);
  if (target == null) return newDeviceId();
  final desktop = !isMobilePlatform;
  return loadDeviceId(target, fingerprint: desktop ? deviceFingerprint(hostName, dataFolder.absolute.path) : null).id;
}
