// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Imports the private template catalog through the app's own code paths.
//
// Skipped unless NOTED_CATALOG_DIR names a checkout of the catalog (the folder
// that holds `templates/`). For each `*.notedtemplate` it parses the file,
// makes a page and a subpage (page templates) or a binder (binder templates)
// the way "New ... from template" does, decodes every box under the app's
// registry, reloads the pages in a second notebook and saves them through the
// app, and checks that nothing personal or linked survives. Results go to
// NOTED_CATALOG_RESULTS (default: beside the scratch folder; a path inside the
// repository's work tree is refused).
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

final String? _catalogDir = Platform.environment['NOTED_CATALOG_DIR'];

// A noted: link: the scheme followed by something that isn't a space, so prose
// such as "Noted: next steps" is not one. Tested on decoded strings, so
// "noted:page\/x" in the file is caught too.
final RegExp _notedLink = RegExp(r'noted:\S', caseSensitive: false);

String _normalised(String path) => Directory(path).absolute.uri.normalizePath().toFilePath();

/// What the catalog file says about itself: `extensions.catalog.id` and
/// `.version`, or the file name when it can't be read.
({String id, String version}) _identify(Uint8List bytes, String path) {
  try {
    final text = utf8.decode(bytes);
    final j = jsonDecode(text.startsWith('﻿') ? text.substring(1) : text);
    final c = ((j as Map)['extensions'] as Map)['catalog'] as Map;
    return (id: '${c['id']}', version: '${c['version']}');
  } on Object {
    return (id: path.split(RegExp(r'[\\/]')).last, version: '?');
  }
}

List<File> _templateFiles(String dir) {
  final root = Directory('$dir${Platform.pathSeparator}templates');
  if (!root.existsSync()) return const [];
  final files = [
    for (final f in root.listSync(recursive: true))
      if (f is File && f.path.endsWith('.notedtemplate')) f,
  ];
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

/// The work tree of the repository this test runs in, or null.
Directory? _repositoryRoot() {
  var d = Directory.current.absolute;
  while (true) {
    if (FileSystemEntity.typeSync('${d.path}${Platform.pathSeparator}.git') != FileSystemEntityType.notFound) return d;
    final up = d.parent;
    if (up.path == d.path) return null;
    d = up;
  }
}

/// [path] with links resolved as far as it exists, lower-cased, with a trailing
/// separator, so that two of them compare as prefixes.
String _resolved(String path) {
  FileSystemEntity d = FileSystemEntity.isDirectorySync(path) ? Directory(path).absolute : File(path).absolute;
  final rest = <String>[];
  while (!d.existsSync()) {
    rest.insert(0, d.uri.pathSegments.where((s) => s.isNotEmpty).last);
    final up = d.parent;
    if (up.path == d.path) break;
    d = up;
  }
  var base = d.existsSync() ? d.resolveSymbolicLinksSync() : d.path;
  for (final s in rest) {
    base = '$base${Platform.pathSeparator}$s';
  }
  base = Directory(base).absolute.uri.normalizePath().toFilePath().toLowerCase();
  return base.endsWith(Platform.pathSeparator) ? base : '$base${Platform.pathSeparator}';
}

/// The folders the results file must stay out of: this work tree and the parent
/// of the repository's common git dir (the main work tree, when this is a
/// linked one).
List<String> _protectedRoots() {
  final roots = <String>[];
  final repo = _repositoryRoot();
  if (repo != null) roots.add(_resolved(repo.path));
  try {
    final r = Process.runSync('git', ['rev-parse', '--git-common-dir']);
    final out = '${r.stdout}'.trim();
    if (r.exitCode == 0 && out.isNotEmpty) {
      final common = Directory(out).isAbsolute ? Directory(out) : Directory('${Directory.current.path}/$out');
      roots.add(_resolved(common.parent.path));
    }
  } on Object {
    // No git: the work tree check above stands.
  }
  return roots;
}

/// The commit [dir] is at, with "-dirty" when the checkout has changes, or
/// "unknown" when [dir] isn't the top of its own git checkout.
String _headCommit(String dir) {
  try {
    final top = Process.runSync('git', ['-C', dir, '--no-optional-locks', 'rev-parse', '--show-toplevel']);
    final topPath = '${top.stdout}'.trim();
    if (top.exitCode != 0 || topPath.isEmpty || _resolved(topPath) != _resolved(dir)) return 'unknown';
    final r = Process.runSync('git', ['-C', dir, 'rev-parse', 'HEAD']);
    final out = '${r.stdout}'.trim();
    if (r.exitCode != 0 || out.isEmpty) return 'unknown';
    final s = Process.runSync('git', ['-C', dir, '--no-optional-locks', 'status', '--porcelain']);
    if (s.exitCode != 0) return 'unknown';
    return '${s.stdout}'.trim().isEmpty ? out : '$out-dirty';
  } on Object {
    return 'unknown';
  }
}

void _strings(Object? j, void Function(String) each) {
  if (j is String) {
    each(j);
  } else if (j is List) {
    for (final e in j) {
      _strings(e, each);
    }
  } else if (j is Map) {
    for (final e in j.values) {
      _strings(e, each);
    }
  }
}

bool _hasLink(Object? json) {
  var found = false;
  _strings(json, (s) {
    if (_notedLink.hasMatch(s)) found = true;
  });
  return found;
}

bool _nonEmpty(Object? v) => v is List
    ? v.isNotEmpty
    : v is Map
    ? v.isNotEmpty
    : v != null;

String _canonical(Object? v) => jsonEncode(
  v is Map
      ? {for (final k in (v.keys.map((k) => '$k').toList()..sort())) k: _canonical(v[k])}
      : v is List
      ? [for (final e in v) _canonical(e)]
      : v,
);

/// The first key that appears twice in one object of the JSON [text] (jsonDecode
/// keeps the last of two), or null. A text that isn't valid JSON gives null.
String? _duplicateKey(String text) {
  var i = 0;
  String? found;
  void space() {
    while (i < text.length && ' \t\r\n'.contains(text[i])) {
      i++;
    }
  }

  String string() {
    final start = i++;
    while (text[i] != '"') {
      if (text[i] == r'\') i++;
      i++;
    }
    i++;
    return jsonDecode(text.substring(start, i)) as String;
  }

  void value() {
    space();
    final c = text[i];
    if (c == '{') {
      i++;
      final seen = <String>{};
      space();
      if (text[i] == '}') {
        i++;
        return;
      }
      while (true) {
        space();
        final k = string();
        if (!seen.add(k)) found ??= k;
        space();
        i++; // the colon
        value();
        space();
        if (text[i++] == '}') return;
      }
    } else if (c == '[') {
      i++;
      space();
      if (text[i] == ']') {
        i++;
        return;
      }
      while (true) {
        value();
        space();
        if (text[i++] == ']') return;
      }
    } else if (c == '"') {
      string();
    } else {
      while (i < text.length && !',]} \t\r\n'.contains(text[i])) {
        i++;
      }
    }
  }

  try {
    value();
  } on Object {
    return null;
  }
  return found;
}

/// What is wrong with one instantiated page, as plain sentences.
List<String> _pageProblems(String where, String text, CodecRegistry codecs) {
  final out = <String>[];
  final NotedPage page;
  try {
    if (_hasLink(jsonDecode(text))) out.add('$where: has a noted: link');
    page = readPage(text);
  } on Object catch (e) {
    return [...out, '$where: unreadable: $e'];
  }
  for (final n in page.nodes) {
    if (n is! BoxRecord) {
      out.add('$where: node ${n.id} is not a Noted box');
      continue;
    }
    final r = codecs.resolve(n);
    if (r is UnsupportedBox) {
      out.add('$where: box ${n.id} (${n.typeId}) is unsupported: ${r.reason.name}');
    }
    if (n.noted.containsKey('seal') || n.isSealed) out.add('$where: box ${n.id} has a seal');
    final dup = n.data == null ? null : _duplicateKey(n.data!.text);
    if (dup != null) out.add('$where: box ${n.id} has the key "$dup" twice in its data');
    Object? data;
    try {
      data = n.data?.decode();
    } on Object {
      data = null;
    }
    if (data is! Map) continue;
    final s = data['settings'];
    if (s is Map) {
      if (s['owner'] != null) out.add('$where: box ${n.id} has an owner');
      final access = s['access'];
      if (access is Map) {
        if (_nonEmpty(access['codes'])) out.add('$where: box ${n.id} has codes');
        if (_nonEmpty(access['revoked'])) out.add('$where: box ${n.id} has revoked codes');
      }
      if (_nonEmpty(s['steward'])) out.add('$where: box ${n.id} has steward levels');
    }
    if (n.typeId == aiBoxTypeId && data[aiOwnerKey] != null) out.add('$where: AI box ${n.id} has an owner');
    if (n.typeId == flowTypeId) {
      if (data[flowReviewKey] != null) out.add('$where: flow box ${n.id} has a review');
      final tracker = data[flowTrackerKey];
      if (tracker is Map && tracker.containsKey('applied')) out.add('$where: flow box ${n.id} has applied proposals');
    }
  }
  // What a copy would still strip (codes, owners, steward levels, tracker
  // history): none of it is left in the page.
  try {
    final copy = withoutCopiedSettings(page, codecs);
    if (!identical(copy, page)) {
      // A clean AI or note box is re-committed with a new revision; what must
      // not differ is its data.
      final a = page.nodes, b = copy.nodes;
      if (a.length != b.length) out.add('$where: a copy would drop nodes');
      for (var i = 0; i < a.length && i < b.length; i++) {
        final x = a[i], y = b[i];
        if (x is BoxRecord && y is BoxRecord && _canonical(x.data?.decode()) != _canonical(y.data?.decode())) {
          out.add('$where: box ${x.id} would lose settings, owner, codes or tracker history in a copy');
        }
      }
    }
  } on Object catch (e) {
    out.add('$where: the copy check failed: $e');
  }
  return out;
}

/// The saved binder file of [dir]: no owner, steward member, AI codes or link.
List<String> _binderFileProblems(Directory dir) {
  final f = File('${dir.path}${Platform.pathSeparator}$binderFileName');
  if (!f.existsSync()) return ['binder: no binder file was saved'];
  final Object? j;
  try {
    j = jsonDecode(utf8.decode(f.readAsBytesSync()));
  } on Object catch (e) {
    return ['binder: file unreadable: $e'];
  }
  final out = <String>[];
  if (j is! Map) return ['binder: file is not an object'];
  if ('${j['owner'] ?? ''}'.isNotEmpty) out.add('binder: file has an owner');
  if (j.containsKey(stewardMemberKey)) out.add('binder: file has a steward member');
  if (_nonEmpty(j[trackerProposalsKey])) out.add('binder: file has tracker proposals');
  var codes = false;
  void walk(Object? v) {
    if (v is Map) {
      for (final e in v.entries) {
        if (e.key == 'codes' && _nonEmpty(e.value)) codes = true;
        walk(e.value);
      }
    } else if (v is List) {
      v.forEach(walk);
    }
  }

  walk(j[aiAccessKey]);
  if (codes) out.add('binder: file has AI codes');
  if (_hasLink(j)) out.add('binder: file has a noted: link');
  return out;
}

/// The page files in [dir] (`*.canvas`), by page id.
Map<String, File> _pageFiles(Directory dir) => {
  for (final f in dir.listSync())
    if (f is File && f.path.endsWith('.canvas')) f.uri.pathSegments.last.replaceAll('.canvas', ''): f,
};

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Reloads each saved page and saves it again; the bytes must not move.
List<String> _stability(String where, Map<String, File> files) {
  final out = <String>[];
  for (final e in files.entries) {
    final first = e.value.readAsStringSync();
    final once = writePage(readPage(first));
    final twice = writePage(readPage(once));
    if (once != first) out.add('$where: page ${e.key} changes on its first save after a reload');
    if (twice != once) out.add('$where: page ${e.key} is not byte-stable on the second save');
  }
  return out;
}

void main() {
  final given = _catalogDir;
  if (given == null || given.isEmpty) {
    test('catalog import', () {}, skip: 'Set NOTED_CATALOG_DIR to a checkout of the template catalog to run it.');
    return;
  }
  final dir = _normalised(given);
  final files = _templateFiles(dir);
  final results = <Map<String, Object?>>[];
  late Directory scratch;
  String? resultsPath;

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('noted_catalog');
    final path =
        Platform.environment['NOTED_CATALOG_RESULTS'] ??
        '${scratch.parent.path}${Platform.pathSeparator}catalog-results.json';
    resultsPath = path;
    final target = _resolved(path);
    for (final root in _protectedRoots()) {
      if (target.startsWith(root)) {
        resultsPath = null;
        throw StateError('NOTED_CATALOG_RESULTS must not be inside the repository (work tree or common git dir parent): $path');
      }
    }
  });

  tearDownAll(() {
    results.sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
    final out = resultsPath;
    if (out != null) {
      final doc = {'catalog': dir.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).last,'commit': _headCommit(dir), 'results': results};
      File(out).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(doc)}\n');
    }
    try {
      scratch.deleteSync(recursive: true);
    } on Object {
      // The scratch folder is in the system temp folder.
    }
  });

  test('the catalog folder holds templates', () {
    expect(files, isNotEmpty, reason: '$dir has no templates/**/*.notedtemplate');
  });

  for (final file in files) {
    final label = file.absolute.uri.normalizePath().path.substring(Directory(dir).uri.path.length);
    var named = (id: file.uri.pathSegments.last, version: '?');
    try {
      named = _identify(file.readAsBytesSync(), file.path);
    } on Object {
      // Named by its file; the test reports why it can't be read.
    }
    test('${named.id} ${named.version} ($label)', () async {
      final problems = <String>[];
      var who = named;
      Directory? root;
      Notebook? nb;
      Notebook? again;
      try {
        final Uint8List bytes;
        final String text;
        try {
          bytes = file.readAsBytesSync();
          text = utf8.decode(bytes);
          who = _identify(bytes, file.path);
        } on Object catch (e) {
          problems.add('read: $e');
          throw StateError('unreadable');
        }
        NotedTemplate? parsed;
        try {
          parsed = NotedTemplate.parse(text);
        } on Object catch (e) {
          problems.add('parse: $e');
        }
        if (parsed == null) throw StateError('unparsed');
        final t = parsed;
        // Instantiating drops a seal; the file itself must not carry one.
        for (final p in t.kind == TemplateKind.page ? [t.page] : t.pages) {
          for (final n in p.nodes) {
            if (n is BoxRecord && n.noted.containsKey('seal')) problems.add('template: box ${n.id} has a seal');
            // Before anything decodes the data: jsonDecode keeps the last of two keys.
            final dup = n is BoxRecord && n.data != null ? _duplicateKey(n.data!.text) : null;
            if (dup != null) problems.add('template: box ${n.id} has the key "$dup" twice in its data');
          }
        }
        root = await scratch.createTemp('t');
        final pages = await Directory('${root.path}/pages').create();
        final modules = buildModules();
        nb = Notebook(
          PageStore(pages),
          modules,
          saveDelay: Duration.zero,
          bindersFile: File('${root.path}/app/binders.json'),
        );
        await nb.load();
        late Directory folder;
        if (t.kind == TemplateKind.page) {
          final first = await nb.createPageFromTemplate(t);
          final sub = await nb.createPageFromTemplate(t, parentId: first);
          await nb.flush();
          folder = pages;
          final saved = _pageFiles(pages);
          for (final id in [first, sub]) {
            final f = saved[id];
            final name = id == first ? 'page' : 'subpage';
            if (f == null) {
              problems.add('$name: no file was saved');
              continue;
            }
            problems.addAll(_pageProblems(name, f.readAsStringSync(), modules.codecs));
          }
        } else {
          folder = await Directory('${root.path}/Binder').create();
          final section = await nb.createBinderFromTemplate(t, folder.path, openCover: false);
          await nb.flush();
          if (section.binder?.owner.isNotEmpty ?? false) problems.add('binder: has an owner');
          final saved = _pageFiles(folder);
          if (saved.length != t.pages.length) {
            problems.add('binder: ${saved.length} page files for ${t.pages.length} template pages');
          }
          for (final e in saved.entries) {
            problems.addAll(_pageProblems('binder page ${e.key}', e.value.readAsStringSync(), modules.codecs));
          }
          problems.addAll(_binderFileProblems(folder));
        }
        final saved = _pageFiles(folder);
        problems.addAll(_stability(t.kind == TemplateKind.page ? 'page' : 'binder', saved));
        // The same folder in a second notebook: open each page and save it
        // through the app (a title change and back), and the bytes must not move.
        await nb.flush();
        nb.dispose();
        nb = null;
        final before = {for (final e in saved.entries) e.key: e.value.readAsBytesSync()};
        again = Notebook(
          PageStore(pages),
          buildModules(),
          saveDelay: Duration.zero,
          bindersFile: File('${root.path}/app2/binders.json'),
        );
        await again.load();
        if (t.kind == TemplateKind.binder) await again.addBinder(folder.path);
        for (final id in before.keys) {
          await again.open(id);
          final title = readPage(utf8.decode(before[id]!)).meta.title;
          await again.rename(id, '$title x');
          await again.flush();
          await again.rename(id, title);
          await again.flush();
          final after = saved[id]!.readAsBytesSync();
          if (!_same(after, before[id]!)) problems.add('app: page $id is not byte-stable after a save through the app');
        }
      } on Object catch (e) {
        if (problems.isEmpty) problems.add('instantiate: $e');
      }
      for (final n in [nb, again]) {
        if (n == null) continue;
        try {
          await n.flush();
        } on Object {
          // Reported above.
        }
        try {
          n.dispose();
        } on Object catch (e) {
          problems.add('cleanup: $e');
        }
      }
      if (root != null) {
        try {
          await deleteTestFolder(root);
        } on Object catch (e) {
          problems.add('cleanup: $e');
        }
      }
      results.add({
        'id': who.id,
        'version': who.version,
        'file': label,
        'pass': problems.isEmpty,
        'reason': problems.isEmpty ? '' : problems.join('; '),
      });
      if (problems.isNotEmpty) fail(problems.join('\n'));
    });
  }
}
