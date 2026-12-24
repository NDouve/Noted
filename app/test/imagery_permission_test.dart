// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The imagery permission in this device's settings file: what it keeps across
// restarts, and what a damaged file or a failed write leaves.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/imagery_permission.dart';

void main() {
  late Directory root;
  late File file;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_imagery');
    file = File('${root.path}/settings.json');
  });

  tearDown(() => root.delete(recursive: true));

  SettingsImageryPermission open() => SettingsImageryPermission(AppSettings(file));
  Map<String, Object?> saved() => jsonDecode(file.readAsStringSync()) as Map<String, Object?>;

  test('it holds after a restart, for that box only, and tells its listeners', () {
    final permission = open();
    var told = 0;
    void listener() => told++;
    permission.addListener(listener);
    expect(permission.isAllowed('a'), isFalse);
    permission.allow('a');
    expect((permission.isAllowed('a'), permission.isAllowed('b'), told), (true, false, 1));
    permission.allow('a');
    expect(told, 1);
    expect(saved()['imageryAllowed'], ['a']);
    expect((open().isAllowed('a'), open().isAllowed('b')), (true, false));
    permission.removeListener(listener);
    permission.allow('b');
    expect(told, 1);
  });

  test('past the most it keeps the oldest is forgotten', () {
    file.writeAsStringSync(
      jsonEncode({
        'format': 1,
        'imageryAllowed': [for (var i = 0; i < AppSettings.imageryAllowedMax; i++) 'box$i'],
      }),
    );
    final permission = open()..allow('new');
    final ids = saved()['imageryAllowed']! as List;
    expect((AppSettings.imageryAllowedMax, ids.length, ids.first, ids.last), (500, 500, 'box1', 'new'));
    expect((permission.isAllowed('box0'), permission.isAllowed('box1')), (false, true));
  });

  test('other fields of the file, a newer build\'s too, are kept', () {
    file.writeAsStringSync(jsonEncode({'format': 7, 'later': true, 'theme': 'dark'}));
    open().allow('a');
    expect(saved(), {'format': 7, 'later': true, 'theme': 'dark', 'imageryAllowed': ['a']});
  });

  test('a damaged file or list allows nothing, and the user\'s answer is then saved', () {
    for (final damaged in ['{', '[1]', '{"imageryAllowed":"a"}', '{"imageryAllowed":{"a":true}}']) {
      file.writeAsStringSync(damaged);
      final permission = open();
      expect(permission.isAllowed('a'), isFalse, reason: damaged);
      expect(file.readAsStringSync(), damaged, reason: 'left alone until the user answers');
      permission.allow('a');
      expect(open().isAllowed('a'), isTrue, reason: damaged);
    }
  });

  test('an answer that can\'t be saved holds until the app closes and no longer', () {
    // A folder where the new file would be written.
    final block = Directory('${file.path}.tmp')..createSync();
    final log = <String?>[];
    final print = debugPrint;
    debugPrint = (message, {wrapWidth}) => log.add(message);
    addTearDown(() => debugPrint = print);
    final settings = AppSettings(file);
    var told = 0;
    settings.addListener(() => told++);
    settings.allowImagery('secret-box');
    debugPrint = print;
    expect((settings.isImageryAllowed('secret-box'), told), (true, 1));
    expect(log.join(), allOf(contains('could not save settings'), isNot(contains('secret-box'))));
    expect(open().isAllowed('secret-box'), isFalse, reason: 'asked again after a restart');

    // A later save that works doesn't bring it along.
    block.deleteSync();
    settings
      ..sidebarWidth = 300
      ..allowImagery('b');
    expect(saved()['imageryAllowed'], ['b']);
    expect((open().isAllowed('secret-box'), open().isAllowed('b')), (false, true));
  });
}
