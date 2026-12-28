// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError, folderIdentity;

// The identity of a chosen binder's folder: volume and folder, by the path.
void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('noted_folder_id'));
  tearDown(() {
    debugFileIdError = null;
    root.deleteSync(recursive: true);
  });

  Directory make(String name) => Directory('${root.path}${Platform.pathSeparator}$name')..createSync();

  test('a folder keeps its identity when its files and its name change', () {
    final a = make('Älg notes');
    final id = folderIdentity(a.path);
    expect(id, matches(RegExp(r'^[0-9a-f]{16}(-[0-9a-f]{16}){1,2}$')));
    File('${a.path}/x.canvas').writeAsStringSync('x');
    expect(folderIdentity(a.path), id);
    expect(folderIdentity(a.renameSync('${root.path}${Platform.pathSeparator}b').path), id);
  });

  test('another folder put at the same path has another identity', () {
    final a = make('a');
    final id = folderIdentity(a.path);
    // The first one stays on the volume, so its id can't be given again.
    a.renameSync('${root.path}${Platform.pathSeparator}old');
    expect(folderIdentity(make('a').path), allOf(isNotNull, isNot(id)));
  });

  test('nothing for a missing path, a file, a link, or a volume without file ids', () {
    expect(folderIdentity('${root.path}/none'), isNull);
    expect(folderIdentity((File('${root.path}/f')..writeAsStringSync('x')).path), isNull);
    final a = make('a');
    try {
      final link = Link('${root.path}${Platform.pathSeparator}link')..createSync(a.path);
      expect(folderIdentity(link.path), isNull);
    } on FileSystemException {
      // This account may not make links.
    }
    debugFileIdError = 87;
    expect(folderIdentity(a.path), isNull);
  });
}
