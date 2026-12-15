// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Imports the private template catalog through the app's own code paths.
//
// Skipped unless NOTED_CATALOG_DIR names a checkout of the catalog (the folder
// that holds `templates/`). For each `*.notedtemplate` it parses the file,
// makes a page and a subpage (page templates) or a binder (binder templates)
// the way "New ... from template" does, decodes every box under the app's
// registry, reloads and saves the pages, and checks that nothing personal or
// linked survives. Results go to NOTED_CATALOG_RESULTS (default: beside the
// scratch folder, never in the repository).
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

final String? _catalogDir = Platform.environment['NOTED_CATALOG_DIR'];
final RegExp _notedLink = RegExp(r'noted:[a-z]+/', caseSensitive: false);

/// What the catalog file says about itself: `extensions.catalog.id` and
/// `.version`, or the file name when it can't be read.
({String id, String version}) _identify(String text, String path) {
  try {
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

/// What is wrong with one instantiated page, as plain sentences.
List<String> _pageProblems(String where, String text, CodecRegistry codecs) {
  final out = <String>[];
  final NotedPage page;
  try {
    page = readPage(text);
  } on Object catch (e) {
    return ['$where: unreadable: $e'];
  }
  if (_notedLink.hasMatch(text)) out.add('$where: has a noted: link');
  for (final n in page.nodes) {
    if (n is! BoxRecord) {
      out.add('$where: node ${n.id} is not a Noted box');
      continue;
    }
    final r = codecs.resolve(n);
    if (r is UnsupportedBox) out.add('$where: box ${n.id} (${n.typeId}) is unsupported: ${r.reason.name}');
    if (n.noted.containsKey('seal') || n.isSealed) out.add('$where: box ${n.id} has a seal');
    Object? data;
    try {
      data = n.data?.decode();
    } on Object {
      data = null;
    }
    if (data is Map && data['settings'] is Map) {
      final s = data['settings'] as Map;
      if (s['owner'] != null) out.add('$where: box ${n.id} has an owner');
      final access = s['access'];
      if (access is Map) {
        if (access['codes'] is List && (access['codes'] as List).isNotEmpty) out.add('$where: box ${n.id} has codes');
        if (access['revoked'] is List && (access['revoked'] as List).isNotEmpty) {
          out.add('$where: box ${n.id} has revoked codes');
        }
      }
      final steward = s['steward'];
      if (steward is Map && steward.isNotEmpty) out.add('$where: box ${n.id} has steward levels');
    }
  }
  return out;
}

/// The page files in [dir] (`*.canvas`), by page id.
Map<String, File> _pageFiles(Directory dir) => {
  for (final f in dir.listSync())
    if (f is File && f.path.endsWith('.canvas')) f.uri.pathSegments.last.replaceAll('.canvas', ''): f,
};

/// Reloads each saved page, saves it twice more, and says where the bytes move.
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
  final dir = _catalogDir;
  if (dir == null || dir.isEmpty) {
    test('catalog import', () {}, skip: 'Set NOTED_CATALOG_DIR to a checkout of the template catalog to run it.');
    return;
  }
  final files = _templateFiles(dir);
  final results = <Map<String, Object?>>[];
  late Directory scratch;

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('noted_catalog');
  });

  tearDownAll(() {
    final path =
        Platform.environment['NOTED_CATALOG_RESULTS'] ??
        '${scratch.parent.path}${Platform.pathSeparator}catalog-results.json';
    results.sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
    File(path).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(results)}\n');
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
    final text = file.readAsStringSync();
    final who = _identify(text, file.path);
    final label = file.path.substring(dir.length + 1).replaceAll('\\', '/');
    test('${who.id} ${who.version} ($label)', () async {
      final problems = <String>[];
      Directory? root;
      Notebook? nb;
      try {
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
        if (t.kind == TemplateKind.page) {
          final first = await nb.createPageFromTemplate(t);
          final sub = await nb.createPageFromTemplate(t, parentId: first);
          await nb.flush();
          final files = _pageFiles(pages);
          for (final id in [first, sub]) {
            final f = files[id];
            if (f == null) {
              problems.add('page ${id == first ? 'page' : 'subpage'}: no file was saved');
              continue;
            }
            problems.addAll(_pageProblems(id == first ? 'page' : 'subpage', f.readAsStringSync(), modules.codecs));
          }
          problems.addAll(_stability('page', files));
        } else {
          final target = await Directory('${root.path}/Binder').create();
          final section = await nb.createBinderFromTemplate(t, target.path, openCover: false);
          await nb.flush();
          if (section.binder?.owner.isNotEmpty ?? false) problems.add('binder: has an owner');
          final files = _pageFiles(target);
          if (files.length != t.pages.length) {
            problems.add('binder: ${files.length} page files for ${t.pages.length} template pages');
          }
          for (final e in files.entries) {
            problems.addAll(_pageProblems('binder page ${e.key}', e.value.readAsStringSync(), modules.codecs));
          }
          problems.addAll(_stability('binder', files));
        }
      } on Object catch (e) {
        if (problems.isEmpty) problems.add('instantiate: $e');
      } finally {
        if (nb != null) {
          await nb.flush();
          nb.dispose();
        }
        if (root != null) await deleteTestFolder(root);
        results.add({
          'id': who.id,
          'version': who.version,
          'file': label,
          'pass': problems.isEmpty,
          'reason': problems.isEmpty ? '' : problems.join('; '),
        });
      }
      if (problems.isNotEmpty) fail(problems.join('\n'));
    });
  }
}
