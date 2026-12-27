// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';

// A box type whose module converts attachments can hold the last copy of a
// file, so its codec answers BoxCodec.attachments and embedAttachment (Box API
// 0.37): without them the host would let that copy go.
void main() {
  test('every type that converts attachments lists them and embeds them again', () {
    final modules = _classes(RegExp(r'\bextends BoxModule<'));
    final codecs = _classes(RegExp(r'\bextends BoxCodec<'));
    final converting = <String>{};
    for (final m in buildModules().enabled) {
      final module = modules['${m.runtimeType}'];
      expect(module, isNotNull, reason: 'the source of ${m.runtimeType} was not found');
      if (!RegExp(r'\bconvertAttachments\(').hasMatch(module!)) continue;
      converting.add(m.codec.typeId);
      final codec = codecs['${m.codec.runtimeType}'];
      expect(codec, isNotNull, reason: 'the source of ${m.codec.runtimeType} was not found');
      for (final member in ['attachments', 'embedAttachment']) {
        expect(RegExp('@override\\s+[^;{}]*\\b$member\\(').hasMatch(codec!), isTrue, reason: '${m.codec.runtimeType} does not answer $member');
      }
    }
    expect(converting, containsAll(['noted.image', 'noted.file', 'noted.textfile', 'noted.plan', 'noted.map', 'noted.model', 'noted.photos', 'noted.visual']));
  });
}

/// The classes of the box packages and the app whose declaration matches
/// [kind], by name, each with its source.
Map<String, String> _classes(RegExp kind) {
  final found = <String, String>{};
  final start = RegExp(r'^(?:(?:abstract|final|base|sealed) )*class (\w+)', multiLine: true);
  for (final root in ['../packages/boxes', 'lib']) {
    for (final f in Directory(root).listSync(recursive: true).whereType<File>()) {
      final path = f.path.replaceAll('\\', '/');
      if (!path.endsWith('.dart') || !(root == 'lib' || path.contains('/lib/'))) continue;
      final text = f.readAsStringSync();
      final at = [...start.allMatches(text)];
      for (final (i, m) in at.indexed) {
        final body = text.substring(m.start, i + 1 < at.length ? at[i + 1].start : text.length);
        if (kind.hasMatch(body.split('{').first)) found[m[1]!] = body;
      }
    }
  }
  return found;
}
