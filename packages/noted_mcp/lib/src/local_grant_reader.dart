// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:noted_core/noted_core_read.dart';

/// Reads the grants file of the AI apps on this computer and nothing more: the
/// server never writes, locks or creates it (invariant 4). Each call reads it
/// afresh, so what the app has published counts from the next one. A sharing
/// error (the app is replacing the file) is tried again for up to a second.
///
/// [dir] is the folder of the saved names, or null when there is none: then
/// nothing is granted.
final class LocalGrantReader {
  const LocalGrantReader(this.dir, {this.retryFor = const Duration(seconds: 1)});

  final Directory? dir;
  final Duration retryFor;

  /// The revision of the grants now, read in one step for the moment right
  /// before a change; null as [read] gives, and for a file in use.
  String? revisionNow() {
    final d = dir;
    if (d == null) return null;
    try {
      final bytes = File('${d.path}${Platform.pathSeparator}$localGrantsFileName').readAsBytesSync();
      return LocalGrantsFile.parse(utf8.decode(bytes)).grants?.revision;
    } on Object {
      return null;
    }
  }

  /// The grants, or null for a file that is missing, can't be read or isn't
  /// exactly the format. The caller never says which.
  Future<LocalGrants?> read() async {
    final d = dir;
    if (d == null) return null;
    final file = File('${d.path}${Platform.pathSeparator}$localGrantsFileName');
    final deadline = DateTime.now().add(retryFor);
    while (true) {
      try {
        return LocalGrantsFile.parse(utf8.decode(await file.readAsBytes())).grants;
      } on FormatException {
        return null;
      } on FileSystemException {
        if (!await file.exists() || DateTime.now().isAfter(deadline)) return null;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  }
}
