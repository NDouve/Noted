// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted_core/noted_core.dart';

/// An alias name no other call of this test run used: a request for Writer
/// codes names one per box (0272).
String testAlias() => 'Box ${_next++}';
int _next = 1;

/// The alias folder a test's service uses, always beside its data folder: a test
/// never reaches the user's real store.
Directory aliasFolderOf(Directory data) => Directory('${data.path}/aliases');

/// The entries of a request_writer_code answer, each with the code its alias
/// holds under `code`: what a chat given the alias would send. A refused entry,
/// or one whose alias isn't saved, stays as it is (no `code`).
List<Map<String, Object?>> withCodes(
  AiAccessService service,
  Iterable<Map<String, Object?>> entries,
) {
  final file = service.aliases!.read();
  return [
    for (final e in entries)
      {
        ...e,
        if (e['alias'] is String && file.named(e['alias']! as String) != null)
          'code': file.named(e['alias']! as String)!.code,
      },
  ];
}

/// A store that checks fine and then cannot save (the name was taken meanwhile,
/// or the folder went away); [onSave] runs first, so a test can break something
/// else at that moment.
class FailingSaveAliasStore extends AiAliasStore {
  FailingSaveAliasStore(super.dir, {this.onSave});

  final void Function()? onSave;

  @override
  AiAliasSave save(String name, String code, {String? replacesCodeId}) {
    onSave?.call();
    return AiAliasSave.busy;
  }
}

/// A store whose single-try read fails while [held] is set, as when another
/// program holds the file (a sharing violation).
class HeldReadAliasStore extends AiAliasStore {
  HeldReadAliasStore(super.dir);

  bool held = false;

  @override
  AiAliasFile readOnce() {
    if (held) throw const FileSystemException('held by another program');
    return super.readOnce();
  }
}
