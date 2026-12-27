// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A file another program holds for a moment right after it was published (a
// sync client or a scanner on Windows): the read that confirms it is tried
// again before the publication counts as in doubt.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// A file whose opening for a read fails while [fail] says so (Windows error 32).
class _Busy implements File {
  _Busy(this.real, this.fail);
  final File real;
  final bool Function() fail;

  void _check() {
    if (fail()) throw FileSystemException('busy', path, const OSError('sharing violation', 32));
  }

  @override
  String get path => real.path;
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    _check();
    return real.openSync(mode: mode);
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    _check();
    return real.open(mode: mode);
  }

  @override
  Future<Uint8List> readAsBytes() => real.readAsBytes();
  @override
  Uint8List readAsBytesSync() => real.readAsBytesSync();
  @override
  Future<int> length() => real.length();
  @override
  Future<File> rename(String n) => real.rename(n);
  @override
  Future<FileStat> stat() => real.stat();
  @override
  FileStat statSync() => real.statSync();
  @override
  bool existsSync() => real.existsSync();
  @override
  Directory get parent => real.parent;
  // What every Windows call of the storage code makes its path with.
  @override
  File get absolute => _Busy(real.absolute, fail);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

void main() {
  late Directory dir;
  late String target;
  // How many more reads of the target fail, and how many failed.
  var left = 0, failed = 0;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_busy');
    left = failed = 0;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  List<String> names() => [for (final f in dir.listSync()) f.path.split(RegExp(r'[\\/]')).last]..sort();

  // Another program's write, which nothing here holds.
  void put(String text) => Zone.root.run(() => File(target).writeAsStringSync(text));

  Future<T> held<T>(Future<T> Function() op) => IOOverrides.runZoned(
    op,
    createFile: (p) {
      final real = Zone.root.run(() => File(p));
      if (p != target) return real;
      return _Busy(real, () {
        if (left <= 0) return false;
        left--;
        failed++;
        return true;
      });
    },
  );

  for (final inTurns in [false, true]) {
    Future<ReplaceResult> replace(int times, {void Function()? atCheck}) {
      target = '${dir.path}/a.json';
      File(target).writeAsStringSync('old');
      final tmp = File('${dir.path}/a.tmp')..writeAsStringSync('new');
      return held(
        () => replaceIfUnchanged(
          tmp,
          target,
          inTurns ? null : utf8.encode('old'),
          identity: inTurns ? ContentIdentity.ofBytes(utf8.encode('old')) : null,
          readInTurns: inTurns,
          beforeFinalCheck: (_) async {
            left = times;
            atCheck?.call();
          },
        ),
      );
    }

    group(inTurns ? 'read in turns' : 'read at once', () {
      for (final times in [1, 4]) {
        test('held for $times read(s): replaced, nothing left', () async {
          final r = await replace(times);
          expect(r.outcome, ReplaceOutcome.replaced);
          expect(failed, times);
          expect(names(), ['a.json']);
        });
      }

      test('held for longer: in doubt after a bounded number of tries, the old version kept', () async {
        final r = await replace(1000);
        left = 0;
        expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
        expect(failed, 5);
        expect(File(r.keptPath!).readAsStringSync(), 'old');
        expect(File(target).readAsStringSync(), 'new');
      });

      test('a file that reads and differs is in doubt at once', () async {
        final r = await replace(0, atCheck: () => put('another'));
        expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
        expect(failed, 0);
        expect(File(r.keptPath!).readAsStringSync(), 'old');
      });

      test('replaced by another version while it was held: in doubt, both kept', () async {
        final r = await replace(2, atCheck: () => Timer(const Duration(milliseconds: 20), () => put('another')));
        expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
        expect(File(target).readAsStringSync(), 'another');
        expect(File(r.keptPath!).readAsStringSync(), 'old');
      });
    });
  }

  group('a binder change', () {
    late BinderStore store;
    late String older;
    final change = BinderDelta(binderId: 'aa11', kind: BinderDeltaKind.cover, apply: (b) => b.withTitle('Mine'));

    setUp(() async {
      // Spelled as the store does, or nothing is held on Windows.
      target = '${dir.path}${Platform.pathSeparator}$binderFileName';
      store = BinderStore(dir, retryDelay: Duration.zero);
      expect(await store.create(Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first)), BinderCreated.created);
      older = File(target).readAsStringSync();
    });

    for (final (what, times) in [('for a moment', 1), ('for longer', 1000)]) {
      test('held $what: saved, no copy left', () async {
        store.beforeFinalCheck = (_) async => left = times;
        final r = await held(() => store.update(change));
        expect((r as BinderUpdated).wrote, isTrue);
        expect(r.kept, isEmpty);
        expect(failed, greaterThan(0), reason: 'the file was held');
        expect(names(), [binderFileName]);
        expect(Binder.parse(File(target).readAsStringSync()).title, 'Mine');
      });
    }

    test('held for longer, then another version: in doubt, the older one kept', () async {
      store.beforeFinalCheck = (_) async {
        left = 1000;
        put(Binder.parse(older).withTitle('Theirs').write());
      };
      final r = await held(() => store.update(change));
      expect((r as BinderRefused).kind, BinderRefusal.unconfirmed);
      expect(failed, greaterThan(0), reason: 'the file was held');
      expect(File(r.kept.single).readAsStringSync(), older);
      expect(Binder.parse(File(target).readAsStringSync()).title, 'Theirs');
    });
  });
}
