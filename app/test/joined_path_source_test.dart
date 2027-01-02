// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Source test: a path is not put together by hand. New code uses `joinPath`
// in [_helper], the one place allowed to join. That file does not exist yet:
// whoever needs it first creates it there.
//
// It reads lib/ and bin/ of the app and of every package; tests and
// integration_test are not read. What it flags, once per string or expression:
//
//   * a separator variable or `Platform.pathSeparator` in a string
//     ('$dir$sep$name', '${x.path}${Platform.pathSeparator}name'),
//     in a `+` chain, or in `.join(...)`;
//   * `.path` or a name that says it is a folder (dir, root, folder, path,
//     home, tmp, temp, *Dir, *Root, *Folder, *Path, env['HOME'] and such),
//     followed by '/' or '\': '${x.path}/name', '$dir/name', x.path + '/name'.
//
// Left out: a string holding '://' (URLs), `.path` of a uri or url, raw
// strings, and a string given to startsWith, endsWith, contains, indexOf,
// lastIndexOf, split, replaceAll or replaceFirst (a test of a path, not a new
// one).
//
// Known gaps (it reads the text, not the types): a folder under another name
// or from a call ('$base/x', '$real/x', '${_at(n)}/x'), a separator held under a name it wasn't given from
// `Platform.pathSeparator` in that file (other than sep, _sep), a join written
// over two adjacent strings or with a StringBuffer, `[...].join('/')` (nearly
// all of those join zip entry names, remote paths and keys), '$r/$name' and the count itself (a
// join added in a file while another is removed passes).
//
// Measured on the code as it was added: one flagged place is no path on this
// disk (a relative name in a remote tree, noted_sync's remote_tree.dart).
//
// Today's places are counted per file in [_baseline]: more fails, and fewer
// fails too, so lower the number (or remove the file).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/source_scan.dart';

const _helper = 'packages/noted_core/lib/src/storage/join_path.dart';

final _dirName = RegExp(
  r'^(_?(root|dir|folder|path|home|tmp|temp)|\w*(Dir|Root|Folder|Path))$',
);

/// `a.b!.c`: group 1 is what it is read from, group 2 the last name.
final _chain = RegExp(r'^(?:(.*?)[!?]*\.)?(\w+)[!?]*$');

final _testOfPath = RegExp(
  r'\.(startsWith|endsWith|contains|indexOf|lastIndexOf|split|replaceAll|replaceFirst)\($',
);

/// `env['HOME']`, `environment['APPDATA']` and such.
final _envFolder = RegExp(
  r"""^\w*[eE]nv\w*\[['"](HOME|APPDATA|LOCALAPPDATA|TEMP|TMP|XDG_\w+)['"]\][!]?$""",
);

/// Whether [expression] is a folder's path: `x.path` (not of a URI), a name
/// that says it is a folder or a folder variable of the environment.
bool _isFolder(String expression) {
  if (_envFolder.hasMatch(expression.trim())) return true;
  final m = _chain.firstMatch(expression.trim());
  if (m == null) return false;
  final from = m[1] ?? '', name = m[2]!;
  if (name == 'path' && from.isNotEmpty) {
    return !RegExp(r'(uri|url)[!?]*$', caseSensitive: false).hasMatch(from);
  }
  return _dirName.hasMatch(name);
}

/// The interpolations of a string's [body]: the expression and where it ends.
Iterable<(String, int)> _interpolations(String body) sync* {
  final name = RegExp(r'[A-Za-z_]\w*');
  for (var i = 0; i < body.length; i++) {
    if (body[i] == r'\') {
      i++;
    } else if (body.startsWith(r'${', i)) {
      var depth = 1, j = i + 2;
      for (; j < body.length && depth > 0; j++) {
        if (body[j] == '{') depth++;
        if (body[j] == '}') depth--;
      }
      yield (body.substring(i + 2, depth == 0 ? j - 1 : j), j);
      i = j - 1;
    } else if (body[i] == r'$') {
      final m = name.matchAsPrefix(body, i + 1);
      if (m != null) yield (m[0]!, m.end);
    }
  }
}

/// The lines (1-based) of [source] where a path is put together by hand, one
/// entry per place.
List<int> findJoinedPaths(String source) {
  final (code, literals) = lexDart(source);
  final names = {
    'sep',
    '_sep',
    for (final m in RegExp(
      r'(\w+)\s*(?:=|=>)\s*Platform\.pathSeparator\s*[;,]',
    ).allMatches(code))
      m[1]!,
  };
  final separator =
      '(?:Platform\\.pathSeparator|(?<![\\w.])(?:${names.join('|')})(?![\\w(]))';
  final isSeparator = RegExp('^\\s*$separator\\s*\$');
  final found = <(int, int)>[];

  for (final l in literals) {
    if (l.raw ||
        l.body.contains('://') ||
        _testOfPath.hasMatch(code.substring(0, l.start).trimRight())) {
      continue;
    }
    final joined = _interpolations(l.body).any((i) {
      final (expression, end) = i;
      if (isSeparator.hasMatch(expression)) return true;
      final after = l.body.substring(end);
      return (after.startsWith('/') || after.startsWith(r'\\')) &&
          _isFolder(expression);
    });
    if (joined) found.add((l.start, l.end));
  }

  void expression(Match m) {
    if (found.every((f) => m.end <= f.$1 || m.start >= f.$2)) {
      found.add((m.start, m.end));
    }
  }

  // x.path + sep, x.path + '/name', dir + '/name'.
  for (final m in RegExp(r'([A-Za-z_][\w.!?]*)\s*\+\s*').allMatches(code)) {
    if (!_isFolder(m[1]!)) continue;
    final next = literals.where((l) => l.start == m.end).firstOrNull;
    final slash =
        next != null &&
        (next.body.startsWith('/') || next.body.startsWith(r'\\'));
    if (slash || RegExp(separator).matchAsPrefix(code, m.end) != null) {
      expression(m);
    }
  }
  RegExp('\\+\\s*$separator\\s*\\+').allMatches(code).forEach(expression);
  RegExp('\\.join\\(\\s*$separator\\s*\\)')
      .allMatches(code)
      .forEach(expression);

  return [
    for (final f in found)
      '\n'.allMatches(source.substring(0, f.$1)).length + 1,
  ]..sort();
}

/// Places from before this test, per file: to become `joinPath`.
const Map<String, int> _baseline = {
  'app/lib/main.dart': 5,
  'app/lib/src/ai/ai_access_service.dart': 1,
  'app/lib/src/ai/ai_running_lock.dart': 1,
  'app/lib/src/ai/local_server.dart': 3,
  'app/lib/src/app_settings.dart': 3,
  'app/lib/src/attachment_copy.dart': 8,
  'app/lib/src/attachment_platform.dart': 5,
  'app/lib/src/binder_names.dart': 1,
  'app/lib/src/binder_zip/binder_open.dart': 4,
  'app/lib/src/binder_zip/binder_share.dart': 5,
  'app/lib/src/binder_zip/zip_extract.dart': 1,
  'app/lib/src/device_storage.dart': 10,
  'app/lib/src/export/export_roots.dart': 2,
  'app/lib/src/export/export_targets.dart': 1,
  'app/lib/src/export/export_write.dart': 5,
  'app/lib/src/getting_started.dart': 2,
  'app/lib/src/icloud_folders.dart': 11,
  'app/lib/src/install_id.dart': 1,
  'app/lib/src/kept_edits_hold.dart': 1,
  'app/lib/src/link_log.dart': 3,
  'app/lib/src/notebook.dart': 62,
  'app/lib/src/notebook_folders.dart': 6,
  'app/lib/src/notebook_inbox.dart': 1,
  'app/lib/src/notebook_steward.dart': 2,
  'app/lib/src/notebook_tracker.dart': 1,
  'app/lib/src/notebook_unfinished.dart': 2,
  'app/lib/src/open_files.dart': 1,
  'app/lib/src/page_attachments.dart': 5,
  'app/lib/src/recovery_lock.dart': 1,
  'app/lib/src/recovery_store.dart': 7,
  'app/lib/src/steward_history.dart': 2,
  'app/lib/src/storage_check.dart': 1,
  'app/lib/src/update/update_run.dart': 1,
  'app/lib/src/webdav_sync.dart': 1,
  'app/lib/src/working_copies.dart': 13,
  'packages/boxes/attachments/lib/src/image_module.dart': 1,
  'packages/noted_connector/lib/src/data_folder.dart': 13,
  'packages/noted_connector/lib/src/local_storage.dart': 1,
  'packages/noted_core/lib/src/ai/ai_alias.dart': 2,
  'packages/noted_core/lib/src/ai/ai_alias_store.dart': 4,
  'packages/noted_core/lib/src/ai/local_grant_store.dart': 1,
  'packages/noted_core/lib/src/binder/binder_store.dart': 2,
  'packages/noted_core/lib/src/storage/coordination.dart': 2,
  'packages/noted_core/lib/src/storage/dataless.dart': 1,
  'packages/noted_core/lib/src/storage/folder_walk.dart': 1,
  'packages/noted_core/lib/src/storage/page_store.dart': 5,
  'packages/noted_core/lib/src/storage/replace_if_unchanged.dart': 4,
  'packages/noted_core/lib/src/template/template.dart': 2,
  'packages/noted_mcp/lib/src/alias_reader.dart': 2,
  'packages/noted_mcp/lib/src/closed_access.dart': 9,
  'packages/noted_mcp/lib/src/closed_newer.dart': 1,
  'packages/noted_mcp/lib/src/closed_writer.dart': 8,
  'packages/noted_mcp/lib/src/library.dart': 7,
  'packages/noted_mcp/lib/src/link_client.dart': 1,
  'packages/noted_mcp/lib/src/local_filing.dart': 4,
  'packages/noted_mcp/lib/src/local_grant_reader.dart': 2,
  'packages/noted_mcp/lib/src/running_probe.dart': 1,
  'packages/noted_sync/lib/src/journal.dart': 4,
  'packages/noted_sync/lib/src/pull_engine.dart': 9,
  'packages/noted_sync/lib/src/remote_tree.dart': 1,
  'packages/noted_sync/lib/src/retire.dart': 3,
  'packages/noted_sync/lib/src/types.dart': 1,
};

void main() {
  test('the scanner finds the joins', () {
    const joins = [
      r"""final f = '${x.path}${Platform.pathSeparator}name';""",
      r"""final f = '${x.path}/name';""",
      r"""final f = '${x.absolute.parent.path}\\name';""",
      r"""final f = '$dir/name';""",
      r"""final f = '$_root/$key';""",
      r"""final f = '${widget.binderFolder}/name';""",
      r"""final f = '$home/.noted';""",
      r"""final f = '${env['HOME']}/.config';""",
      r"""final f = '$base$sep$name';""",
      r"""final f = '$a${_sep}b';""",
      r"""final sl = Platform.pathSeparator; final f = '$a$sl$b';""",
      r'final f = x.path + Platform.pathSeparator + name;',
      r'final f = x.path + sep + name;',
      r"""final f = x.path + '/name';""",
      r"""final f = x.path + '\\name';""",
      r"""final f = dir + '/name';""",
      r'final f = a + _sep + b;',
      r'final f = [a, b].join(Platform.pathSeparator);',
      r"""final f = '${list.map((e) => e['k']).first}${Platform.pathSeparator}x';""",
    ];
    for (final s in joins) {
      expect(findJoinedPaths(s), [1], reason: s);
    }
    expect(
      findJoinedPaths(
        "final a = 1;\nfinal f = '\$dir/a';\n// '\$dir/b'\nfinal g = '\$dir/c';\n",
      ),
      [2, 4],
    );
  });

  test('the scanner passes what is not a hand-made path', () {
    const others = [
      // URLs and addresses.
      r"""final u = 'https://$host/$path';""",
      r"""final u = 'noted://page/$id';""",
      r"""final u = '$uriPath://x';""",
      r"""final u = '${uri.path}/children';""",
      r"""final u = '${baseUrl.path}/dav';""",
      r"""final u = 'http://127.0.0.1:$port/mcp';""",
      // Zip entry names and other '/' names that are not on disk.
      r"""final e = '$binderId/pages/$id.canvas';""",
      r"""final e = '$prefix/$name';""",
      // Text for people.
      r"""final t = '$done/$total pages';""",
      r"""final t = 'Saved in $folder.';""",
      r"""final t = 'the path is ${x.path}';""",
      // Tests of a path, and the separator alone.
      r"""if (p.startsWith('$root$sep')) return;""",
      r"""if (p.endsWith('${d.path}/x')) return;""",
      r'final n = x.path.split(Platform.pathSeparator).last;',
      r'final s = Platform.pathSeparator;',
      r"""final r = RegExp(r'$dir/x');""",
      r"""// '${x.path}/name'""",
      r'final f = joinPath(dir.path, name);',
      r'final n = count + sepWidth;',
    ];
    for (final s in others) {
      expect(findJoinedPaths(s), isEmpty, reason: s);
    }
  });

  test('no file joins a path by hand beyond the counted places', () {
    final root = Directory.current.parent;
    final counts = <String, int>{};
    final lines = <String, List<int>>{};
    final walked = <String>[];
    for (final package in repositoryPackages(root)) {
      for (final top in ['lib', 'bin']) {
        final dir = Directory('${package.path}/$top');
        if (!dir.existsSync()) continue;
        for (final f in dir.listSync(recursive: true).whereType<File>()) {
          final name = f.path
              .replaceAll(r'\', '/')
              .substring(root.path.replaceAll(r'\', '/').length + 1);
          if (!name.endsWith('.dart') ||
              name.endsWith('.g.dart') ||
              name == _helper) {
            continue;
          }
          walked.add(name);
          final hits = findJoinedPaths(f.readAsStringSync());
          if (hits.isEmpty) continue;
          counts[name] = hits.length;
          lines[name] = hits;
        }
      }
    }
    for (final top in [
      'app/lib/',
      'packages/noted_core/lib/',
      'packages/boxes/',
      'packages/noted_mcp/bin/',
    ]) {
      expect(walked.any((n) => n.startsWith(top)), isTrue, reason: top);
    }
    final wrong = [
      for (final name in {...counts.keys, ..._baseline.keys}.toList()..sort())
        if ((counts[name] ?? 0) > (_baseline[name] ?? 0))
          '$name: ${counts[name]} hand-made paths, ${_baseline[name] ?? 0} counted (lines ${lines[name]!.join(', ')}): use joinPath in $_helper (create it there first if it is not there yet)'
        else if (!counts.containsKey(name))
          '$name: no hand-made path left: remove it from _baseline'
        else if (counts[name]! < _baseline[name]!)
          '$name: ${counts[name]} hand-made paths, ${_baseline[name]} counted: lower it',
    ];
    expect(wrong, isEmpty, reason: wrong.join('\n'));
  });
}
