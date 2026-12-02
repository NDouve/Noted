// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The preservation oracles of the test support are tri-state: only content that
// was read and found is preserved. Unreadable, truncated and wrong-generation
// content is never proof of preservation.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'support/fake_cloud_folder_channel.dart';
import 'support/preservation.dart';

/// A file whose reads throw "this process is gone" unless the zone is exempt,
/// as the reload harness's IO override does for a killed life.
base class _Real extends IOOverrides {}

T _real<T>(T Function() body) => IOOverrides.runWithIOOverrides(body, _Real());

class _GoneFile implements File {
  _GoneFile(this.path);

  @override
  final String path;

  @override
  Uri get uri => Uri.file(path);

  @override
  Directory get parent => Directory(path).parent;

  @override
  Uint8List readAsBytesSync() {
    if (Zone.current[#exempt] != true) throw FileSystemException('this process is gone', path);
    return _real(() => File(path).readAsBytesSync());
  }

  @override
  bool existsSync() => _real(() => File(path).existsSync());

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}

void main() {
  late Directory dir;
  final bytes = utf8.encode('the version bytes, long enough to cut');

  setUp(() => dir = Directory.systemTemp.createTempSync('noted_preservation'));
  tearDown(() => dir.deleteSync(recursive: true));

  String page() => '${dir.path}${Platform.pathSeparator}p.canvas';
  File temp(String hex) => File('${dir.path}${Platform.pathSeparator}.p.canvas.noted-version-$hex.tmp');

  group('fileHoldsBytes', () {
    test('the same bytes are preserved', () {
      final f = File('${dir.path}/a')..writeAsBytesSync(bytes);
      expect(fileHoldsBytes(f, bytes).state, Preservation.preserved);
    });

    test('a truncated file is unknown and says so', () {
      final f = File('${dir.path}/a')..writeAsBytesSync(bytes.sublist(0, 10));
      final h = fileHoldsBytes(f, bytes);
      expect(h.state, Preservation.unknown);
      expect(h.why, contains('truncated'));
    });

    test('other bytes (another generation) are not preserved', () {
      final f = File('${dir.path}/a')..writeAsBytesSync(utf8.encode('another generation, the same sort of text'));
      final h = fileHoldsBytes(f, bytes);
      expect(h.state, Preservation.notPreserved);
      expect(h.why, contains('another generation'));
    });

    test('longer bytes are not preserved', () {
      final f = File('${dir.path}/a')..writeAsBytesSync([...bytes, 1]);
      expect(fileHoldsBytes(f, bytes).state, Preservation.notPreserved);
    });

    test('a file that is gone is not preserved', () {
      expect(fileHoldsBytes(File('${dir.path}/none'), bytes).state, Preservation.notPreserved);
    });

    test('an unreadable file is unknown', () {
      // A directory where the file should be: it exists, and can not be read.
      final f = Directory('${dir.path}/a')..createSync();
      final h = fileHoldsBytes(File(f.path), bytes, attempts: 1, wait: Duration.zero);
      expect(h.state, Preservation.unknown);
      expect(h.why, contains('could not be read'));
    });
  });

  group('the version temp oracle of the fake channel', () {
    final channel = FakeCloudFolderChannel();

    test('a temp holding the bytes is preserved', () {
      temp('0011').writeAsBytesSync(bytes);
      expect(channel.tempHolds(page(), bytes).state, Preservation.preserved);
    });

    test('one preserved temp is enough beside an unreadable one', () {
      Directory(temp('0001').path).createSync(); // unreadable
      temp('0002').writeAsBytesSync(bytes);
      expect(channel.tempHolds(page(), bytes, attempts: 1).state, Preservation.preserved);
    });

    test('an unreadable temp is unknown, not a holder', () {
      Directory(temp('0001').path).createSync();
      final h = channel.tempHolds(page(), bytes, attempts: 1);
      expect(h.state, Preservation.unknown);
      expect(h.isPreserved, isFalse);
    });

    test('a truncated temp is unknown', () {
      temp('0001').writeAsBytesSync(bytes.sublist(0, 5));
      expect(channel.tempHolds(page(), bytes).state, Preservation.unknown);
    });

    test('a temp of another generation is not preserved', () {
      temp('0001').writeAsBytesSync(utf8.encode('the bytes of the next version, not this'));
      expect(channel.tempHolds(page(), bytes).state, Preservation.notPreserved);
    });

    test('a folder that can not be listed is unknown, not a holder', () {
      final h = channel.tempHolds('${dir.path}/missing-folder/p.canvas', bytes);
      expect(h.state, Preservation.unknown);
      expect(h.why, contains('could not be listed'));
    });

    test('no temp is not preserved', () {
      File('${dir.path}/other.tmp').writeAsBytesSync(bytes);
      expect(channel.tempHolds(page(), bytes).state, Preservation.notPreserved);
    });

    test('a temp of another file is not a holder', () {
      File('${dir.path}/.q.canvas.noted-version-0001.tmp').writeAsBytesSync(bytes);
      expect(channel.tempHolds(page(), bytes).state, Preservation.notPreserved);
    });

    test('the platform read of a present temp is preserved while the app zone is gated', () {
      temp('0011').writeAsBytesSync(bytes);
      // A zone where every file read of the app throws, as after a kill.
      final h = IOOverrides.runZoned(() => channel.tempHoldsAsPlatform(page(), bytes), createFile: (path) => _GoneFile(path));
      expect(h.state, Preservation.preserved);
      // Without the exemption the same read is unknown (the gate is real).
      final gated = IOOverrides.runZoned(() => channel.tempHolds(page(), bytes, attempts: 1), createFile: (path) => _GoneFile(path));
      expect(gated.state, Preservation.unknown);
    });

    test('a temp unreadable for the platform itself is still unknown', () {
      Directory(temp('0001').path).createSync();
      final h = channel.tempHoldsAsPlatform(page(), bytes, attempts: 1);
      expect(h.state, Preservation.unknown);
    });

    test('a resolve with an unknown temp is a violation naming why', () async {
      final c = FakeCloudFolderChannel()..tempHeldAtResolve = true;
      final path = page();
      File(path).writeAsBytesSync(utf8.encode('current'));
      final id = c.addVersion(path, bytes);
      Directory(temp('0001').path).createSync();
      await c.invoke('resolveVersion', {'path': path, 'id': id});
      expect(c.resolveViolations, hasLength(1));
      expect(c.resolveViolations.single, contains('unknown'));
    });
  });

  group('markerIn', () {
    test('a marker in a readable text is preserved', () {
      expect(markerIn('m1-0001', {'a': 'xx m1-0001 yy'}).state, Preservation.preserved);
    });

    test('a marker in no file is not preserved', () {
      expect(markerIn('m1-0001', {'a': 'nothing'}).state, Preservation.notPreserved);
    });

    test('a marker cut by a truncation is not preserved', () {
      expect(markerIn('m1-0001', {'a': 'xx m1-00'}).state, Preservation.notPreserved);
    });

    test('a marker not found while a file could not be read is unknown', () {
      final h = markerIn('m1-0001', {'a': 'nothing'}, unreadable: {'b': 'sharing violation'});
      expect(h.state, Preservation.unknown);
      expect(h.why, contains('b (sharing violation)'));
    });

    test('a marker found is preserved even when another file could not be read', () {
      expect(markerIn('m1-0001', {'a': 'm1-0001'}, unreadable: {'b': 'x'}).state, Preservation.preserved);
    });
  });

  group('fileHoldsMarker', () {
    test('holds, lacks and unreadable', () {
      final f = File('${dir.path}/a')..writeAsStringSync('xx m2-0003 yy');
      expect(fileHoldsMarker(f, 'm2-0003').state, Preservation.preserved);
      expect(fileHoldsMarker(f, 'm2-0004').state, Preservation.notPreserved);
      expect(fileHoldsMarker(File('${dir.path}/none'), 'm2-0003').state, Preservation.notPreserved);
      final d = Directory('${dir.path}/d')..createSync();
      expect(fileHoldsMarker(File(d.path), 'm2-0003').state, Preservation.unknown);
    });
  });

  group('recoveryEntryIsFor (the recovery entries kept for a folder)', () {
    String norm(String p) => p.replaceAll(r'\', '/').toLowerCase();
    File entry(String text) => File('${dir.path}/e.entry')..writeAsStringSync(text);

    test('an entry of the folder is for it, one of another folder is not', () {
      expect(recoveryEntryIsFor(entry(r'{"folder":"C:\\A"}'), 'c:/a', norm), isTrue);
      expect(recoveryEntryIsFor(entry('{"folder":"/b"}'), 'c:/a', norm), isFalse);
    });

    test('an entry that is gone is skipped', () {
      expect(recoveryEntryIsFor(File('${dir.path}/none.entry'), 'c:/a', norm), isFalse);
    });

    test('an unreadable entry fails as unknown', () {
      final d = Directory('${dir.path}/e.entry')..createSync();
      expect(
        () => recoveryEntryIsFor(File(d.path), 'c:/a', norm),
        throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('could not be read'))),
      );
    });

    test('a truncated entry fails as unknown, it does not drop out', () {
      expect(
        () => recoveryEntryIsFor(entry('{"folder":"c:/a", "pa'), 'c:/a', norm),
        throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('does not parse'))),
      );
    });

    test('an entry with no string folder fails as unknown', () {
      expect(() => recoveryEntryIsFor(entry('{"folder":3}'), 'c:/a', norm), throwsA(isA<TestFailure>()));
      expect(() => recoveryEntryIsFor(entry('[1]'), 'c:/a', norm), throwsA(isA<TestFailure>()));
    });
  });

  group('Held', () {
    test('only preserved passes expectPreserved; unknown fails and says why', () {
      const Held.preserved('ok').expectPreserved('x');
      expect(
        () => const Held.unknown('b could not be read').expectPreserved('the bytes'),
        throwsA(isA<TestFailure>().having((e) => e.message, 'message', allOf(contains('unknown'), contains('b could not be read')))),
      );
      expect(() => const Held.notPreserved('gone').expectPreserved('the bytes'), throwsA(isA<TestFailure>()));
    });

    test('best prefers preserved, then unknown, then not preserved', () {
      expect(Held.best([const Held.notPreserved('a'), const Held.unknown('b')]).state, Preservation.unknown);
      expect(Held.best([const Held.unknown('b'), const Held.preserved('c')]).state, Preservation.preserved);
      expect(Held.best(const []).state, Preservation.notPreserved);
    });
  });
}
