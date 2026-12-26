// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/journal.dart';
import 'package:noted_connector/src/tokens.dart';

/// Store files that fail as a disk does.
final class FaultyFiles extends StoreFiles {
  FaultyFiles(super.folder);

  /// Called before each operation, named as in `append state.v1.jsonl`; true
  /// fails it.
  bool Function(String operation)? failAt;

  /// How many bytes of a failed write reach the file.
  int written = 0;

  /// Every operation done.
  final List<String> done = [];

  bool _fails(String operation) {
    final fails = failAt?.call(operation) ?? false;
    if (!fails) done.add(operation);
    return fails;
  }

  static const FileSystemException _full = FileSystemException('No space left', null, OSError('No space left on device', 28));

  @override
  void append(String name, List<int> bytes) {
    if (_fails('append $name')) {
      if (written > 0) super.append(name, bytes.sublist(0, written));
      throw _full;
    }
    super.append(name, bytes);
  }

  @override
  void create(String name, List<int> bytes) {
    if (_fails('create $name')) throw _full;
    super.create(name, bytes);
  }

  @override
  void replace(String from, String to) {
    if (_fails('replace $to')) throw _full;
    super.replace(from, to);
  }
}

/// Every file of [folder] by name, as text. The lock is listed too, without its
/// text: Windows lets nobody read it while it is held.
Map<String, String> filesOf(String folder) => {
  for (final f in Directory(folder).listSync().whereType<File>())
    f.path.split(RegExp(r'[\\/]')).last: f.path.endsWith(DataFolder.lockName) ? 'the lock' : f.readAsStringSync(),
};

/// Writes the store in [folder] as a version with another format wrote it, its hashes
/// and heads true: each row has [version], [at] only the row of that number.
void writeAsVersion(String folder, int version, {int? at}) {
  final rows = <String>[], heads = <String>[];
  var prev = '';
  for (final line in const LineSplitter().convert(File('$folder/${Journal.stateName}').readAsStringSync())) {
    final row = jsonDecode(line) as Map<String, Object?>..remove('hash');
    if (rows.isEmpty) prev = row['prev']! as String;
    if (at == null || at == row['seq']) row['v'] = version;
    final body = jsonEncode({...row, 'prev': prev});
    prev = hashOf(body);
    rows.add('${body.substring(0, body.length - 1)},"hash":"$prev"}\n');
    heads.add('${jsonEncode({'seq': row['seq'], 'hash': prev})}\n');
  }
  File('$folder/${Journal.stateName}').writeAsStringSync(rows.join());
  File('$folder/${Journal.headsName}').writeAsStringSync(heads.join());
}
