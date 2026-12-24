// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The size of a file before it is read: an attachment's, and that of a file
// the user picked.

import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/attachment_platform.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessAbi, debugResetDataless;

import 'support/io_trace.dart';

/// The operations on files, by name.
class _Ops extends IoTrace {
  final List<String> ops = [];

  @override
  int begin(String op, String path, {String? to}) {
    ops.add(op);
    return super.begin(op, path, to: to);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_offered');
    addTearDown(() => root.deleteSync(recursive: true));
  });

  group('SizedAttachmentStore.length', () {
    final bytes = Uint8List.fromList(List.generate(300, (i) => i % 251));
    final name = '${contentHash(bytes)}.kml';
    late PageAttachments store;

    File inPage(String n) => File('${root.path}/pages/p.assets/$n');
    File inRecovery(String n) => File('${root.path}/rec/p.assets/$n');

    setUp(() {
      inPage('x').parent.createSync(recursive: true);
      inRecovery('x').parent.createSync(recursive: true);
      store = PageAttachments(
        pageFolder: Directory('${root.path}/pages'),
        pageId: 'p',
        storage: () => AttachmentStorage.folder,
        cacheDirectory: Directory('${root.path}/cache'),
        recoveryDirectory: Directory('${root.path}/rec'),
        watch: false,
      );
      addTearDown(() {
        debugDatalessAbi = null;
        debugResetDataless();
        store.dispose();
      });
    });

    test('of a file in the page\'s folder, without reading it', () async {
      inPage(name).writeAsBytesSync(bytes);
      final trace = _Ops();
      await IOOverrides.runWithIOOverrides(() async {
        expect(await store.length(name), 300);
        expect(trace.ops, isEmpty);
        // The trace does see a read.
        expect(await store.read(name), bytes);
        expect(trace.ops, ['read']);
      }, TracingIoOverrides(trace));
    });

    test('of a file only in the recovery folder', () async {
      inRecovery(name).writeAsBytesSync(bytes);
      expect(await store.length(name), 300);
    });

    test('is that of the page folder\'s file when both have one, as read gives it', () async {
      inPage(name).writeAsBytesSync(bytes.sublist(0, 10));
      inRecovery(name).writeAsBytesSync(bytes);
      expect(await store.length(name), 10);
      expect((await store.read(name))!.length, 10);
    });

    test('passes over a folder under the name', () async {
      Directory(inPage(name).path).createSync();
      expect(await store.length(name), isNull);
      inRecovery(name).writeAsBytesSync(bytes);
      expect(await store.length(name), 300);
    });

    test('is null for a missing file', () async {
      expect(await store.length(name), isNull);
    });

    test('is null for a name that is no attachment name, also of a file that is there', () async {
      File('${root.path}/pages/secret.canvas').writeAsBytesSync(bytes);
      inPage('notes.txt').writeAsBytesSync(bytes);
      for (final bad in ['../secret.canvas', '${root.path}/pages/secret.canvas', 'notes.txt', '', '..']) {
        expect(await store.length(bad), isNull, reason: bad);
      }
    });

    test('is null while the file is not downloaded, as read is', () async {
      inPage(name).writeAsBytesSync(bytes);
      debugDatalessAbi = Abi.macosX64; // every existing file fails closed off Apple
      debugResetDataless();
      expect(await store.length(name), isNull);
      expect(await store.read(name), isNull);
    });
  });

  group('pickOfferedFiles', () {
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    late List<String>? answer;
    late Map<Object?, Object?> asked;

    setUp(() {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'openFile');
        asked = call.arguments as Map<Object?, Object?>;
        return answer;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    test('gives names and sizes, and reads only when asked', () async {
      final f = File('${root.path}/site.kml')..writeAsBytesSync([1, 2, 3]);
      answer = [f.path];
      final trace = _Ops();
      await IOOverrides.runWithIOOverrides(() async {
        final got = (await pickOfferedFiles(extensions: ['kml'])).single;
        expect((got.name, got.length), ('site.kml', 3));
        expect(trace.ops, isEmpty);
        expect(await got.read(), [1, 2, 3]);
        expect(trace.ops, ['read']);
      }, TracingIoOverrides(trace));
      expect(asked['multiple'], isTrue);
    });

    test('is empty when the user cancels', () async {
      answer = null;
      expect(await pickOfferedFiles(extensions: ['kml']), isEmpty);
    });

    test('filters by extension where that is exact, and offers all files elsewhere', () async {
      answer = const [];
      Future<Object?> extensionsOn(String platform) async {
        await pickOfferedFiles(extensions: ['kml', 'shp'], platform: platform);
        final groups = asked['acceptedTypeGroups']! as List<Object?>;
        return groups.isEmpty ? null : (groups.single! as Map<Object?, Object?>)['extensions'];
      }

      expect(await extensionsOn('windows'), ['kml', 'shp']);
      expect(await extensionsOn('linux'), ['kml', 'shp', 'KML', 'SHP']);
      for (final p in ['macos', 'ios', 'android']) {
        expect(await extensionsOn(p), isNull, reason: p);
      }
    });

    test('fails for a file whose size can\'t be read', () async {
      answer = ['${root.path}/gone.kml'];
      await expectLater(pickOfferedFiles(extensions: ['kml']), throwsA(isA<FileSystemException>()));
    });
  });
}
