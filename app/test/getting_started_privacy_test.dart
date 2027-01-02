// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Nothing of a person or a computer is in the shipped sample binder.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/getting_started.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/zip_reader.dart';

// The labels and the time the sample is made with.
const Set<String> _devices = {'Laptop', 'Desktop'};
final int _time = DateTime.utc(2026).millisecondsSinceEpoch;

// The ids the sample is made with: binder and pages, then those counted from a
// letter: boxes, revisions, strokes.
final RegExp _fixedId = RegExp(r'^(6e6f74656400|[a-e]0{11})[0-9a-f]{4}$');

// This computer's name, its user and home folder, from the environment. A name
// shorter than 4 letters is not looked for: it would hit ordinary words. Nor is
// one that is a device label of the sample: it stands there for every computer.
List<(String, Pattern)> _mine() {
  final env = Platform.environment;
  final names = {
    'machine name': [Platform.localHostname, env['COMPUTERNAME'], env['HOSTNAME']],
    'user name': [env['USER'], env['USERNAME'], env['LOGNAME']],
  };
  return [
    for (final e in names.entries)
      for (final n in {...e.value.nonNulls})
        if (n.length >= 4 && !_devices.any((d) => d.toLowerCase() == n.toLowerCase()))
          (e.key, RegExp('(?<![A-Za-z0-9])${RegExp.escape(n)}(?![A-Za-z0-9])', caseSensitive: false)),
    // With `/` for every separator, as the text is read below.
    for (final h in {env['HOME'], env['USERPROFILE']}.nonNulls)
      if (h.length >= 4) ('home folder', h.replaceAll(r'\', '/')),
  ];
}

// What no file of the sample may hold.
final List<(String, Pattern)> _never = [
  ('a path of Linux or macOS', RegExp(r'(?<![A-Za-z0-9])/(home|Users|root|tmp|var|etc|opt|usr|mnt|media|srv|private|Volumes)/')),
  ('a path of Windows', RegExp(r'(?<![A-Za-z])[A-Za-z]:/(?!/)')),
  ('a network path', RegExp(r'(?<![A-Za-z0-9:/])//[A-Za-z0-9_.$-]+/')),
  ('a file address', 'file:/'),
  ('an e-mail address', RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}')),
  ('an AI code', RegExp(r'noted_[0-9a-f]{16}')),
  ('a code record', RegExp(r'"(codes|codeHash|role|approved|revoked)"')),
];

void main() {
  test('nothing of a person or a computer is in the shipped sample', () {
    final bytes = File(gettingStartedAsset).readAsBytesSync();
    final zip = ZipReader(bytes, ImportLimits.desktop);
    final found = <String>[];
    final files = <String, Uint8List>{for (final e in zip.entries) e.name: zip.read(e.name)!};
    // An attached file is named after its own hash.
    final hashes = {for (final name in files.keys) name.split('/').last.split('.').first};

    void look(String where, List<int> data) {
      // Every byte as one letter: names in the text files are ASCII or UTF-8.
      for (final text in {latin1.decode(data), utf8.decode(data, allowMalformed: true)}) {
        // One `/` for a separator, escaped or not. A PDF's `/Root` is a key.
        final plain = text.replaceAll(RegExp(r'\\+'), '/').replaceAll('/Root ', '');
        for (final (what, pattern) in [..._mine(), ..._never]) {
          final m = pattern.allMatches(plain).firstOrNull;
          if (m != null) found.add('$where: $what: ${m[0]}');
        }
        // Read before the backslashes are collapsed; twice as many in JSON.
        if (RegExp(r'(?<![\\A-Za-z0-9])(?:\\\\){1,2}[A-Za-z0-9_.$-]{2,}\\').firstMatch(text) case final m?) {
          found.add('$where: a network path: ${m[0]}');
        }
        // A hash is only an attached file's own, and an id only a fixed one.
        for (final m in RegExp(r'(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])').allMatches(text)) {
          if (!hashes.contains(m[0])) found.add('$where: a hash of nothing here: ${m[0]}');
        }
        for (final m in RegExp(r'(?<![0-9a-f])[0-9a-f]{16}(?![0-9a-f])').allMatches(text)) {
          if (!_fixedId.hasMatch(m[0]!)) found.add('$where: an id that is not fixed: ${m[0]}');
        }
      }
    }

    // The .zip itself too: names, comments and whatever is not compressed.
    look('the .zip', bytes);
    for (final MapEntry(key: name, value: data) in files.entries) {
      look('the name $name', utf8.encode(name));
      look(name, data);
      if (!name.endsWith('.canvas') && !name.endsWith('.json')) continue;
      // Every device label, time and id, wherever it is.
      void walk(Object? value, String key) {
        if (value is Map) {
          for (final e in value.entries) {
            walk(e.value, e.key as String);
          }
        } else if (value is List) {
          for (final v in value) {
            walk(v, key);
          }
        } else if (key == 'device' && !_devices.contains(value)) {
          found.add('$name: a device label: $value');
        } else if (value is int && (key == 'created' || value > 100000000) && value != _time) {
          found.add('$name: a time that is not the fixed one: $key $value');
        } else if (const {'pageId', 'parentId', 'binderId'}.contains(key) && value != null && !_fixedId.hasMatch('$value')) {
          found.add('$name: an id that is not fixed: $key $value');
        }
      }

      walk(jsonDecode(utf8.decode(data)), '');
    }
    expect(found.toSet(), isEmpty, reason: found.toSet().join('\n'));
  });
}
