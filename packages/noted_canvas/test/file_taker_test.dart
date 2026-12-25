// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// File takers (Box API 0.33): which box is asked, what it is asked and given,
// and what happens when the page or the box changes while the files are read.

import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'context_menu_world.dart';

const _pasteStopped = 'The paste stopped; nothing was added to another page.';

/// Takes `.png` files and records what it is asked and given.
class _Taker implements FileTaker {
  @override
  int maxFileBytes = 10;
  @override
  int maxBatchBytes = 100;
  final List<String> asked = [];
  final List<FileBatch> batches = [];

  @override
  bool takesFile(String name) {
    asked.add(name);
    return name.endsWith('.png');
  }

  @override
  void takeFiles(FileBatch batch) => batches.add(batch);

  List<String> get names => [for (final f in batches.single.files) f.name];
}

/// Throws at one of its members.
class _Broken extends _Taker {
  _Broken(this.at);
  final String at;

  Never _throw() => throw StateError('secret.png');
  @override
  bool takesFile(String name) => at == 'takesFile' ? _throw() : super.takesFile(name);
  @override
  int get maxFileBytes => at == 'maxFileBytes' ? _throw() : super.maxFileBytes;
  @override
  int get maxBatchBytes => at == 'maxBatchBytes' ? _throw() : super.maxBatchBytes;
  @override
  void takeFiles(FileBatch batch) => at == 'takeFiles' ? _throw() : super.takeFiles(batch);
}

/// A taker that leaves [maxBatchBytes] as it is.
class _Default with FileTaker {
  @override
  bool takesFile(String name) => true;
  @override
  int get maxFileBytes => 1;
  @override
  void takeFiles(FileBatch batch) {}
}

/// A file on offer that records whether its size was asked and it was read.
class _Offer implements OfferedFile {
  _Offer(this.name, {this.size = 1, this.grownTo, this.lengthGate, this.readGate, this.fails = false, this.error, this.lengthError});

  @override
  final String name;
  final int size;
  final int? grownTo;
  final Completer<void>? lengthGate;
  final Completer<void>? readGate;
  final bool fails;
  final Object? error;
  final Object? lengthError;
  int lengths = 0;
  int reads = 0;

  @override
  Future<int> Function() get length => () async {
    lengths++;
    await lengthGate?.future;
    if (lengthError case final e?) throw e;
    return size;
  };

  @override
  Future<Uint8List> Function() get read => () async {
    reads++;
    await readGate?.future;
    if (fails) throw const FileSystemException('gone');
    if (error case final e?) throw e;
    return Uint8List(grownTo ?? size);
  };
}

IncomingFile _file(String name, [int size = 1]) => IncomingFile(name, Uint8List(size));

/// Box c, sealed.
BoxRecord _sealed() => readNode(
  RawJson.trusted(
    '{"id":"c","type":"text","x":200,"y":200,"width":300,"height":200,"text":"charlie","noted":{"type":"test.text","v":1,'
    '"rev":"s1","data":"charlie","label":"snapshot","seal":{"box":"c","rev":"s1","at":1000,"by":"steward"}}}',
  ),
  fallbackId: 'c',
) as BoxRecord;

void main() {
  late World w;
  late _Taker taker;

  /// Boxes a, b and c on each other, c on top; [on] has the taker.
  Future<void> setUp(WidgetTester t, {String on = 'c', List<CanvasNode>? nodes, bool readOnly = false}) async {
    w = World(t);
    await w.pump(withStore: true, nodes: nodes, readOnly: readOnly);
    taker = _Taker();
    w.c.addFileTaker(on, taker);
  }

  Future<void> focus(WidgetTester t, String id) async {
    expect(w.c.enterFocusView(id), isTrue);
    await t.pump();
    await t.pump();
  }

  /// The types of the boxes made for files, in order.
  List<String> made() => [
    for (final b in w.c.page.nodes.whereType<BoxRecord>())
      if (b.typeId == 'test.file' || b.typeId == 'test.image') b.typeId,
  ];

  void clipboard(Future<List<IncomingFile>> Function() read) {
    FileClipboard.read = read;
    addTearDown(() => FileClipboard.read = () async => const []);
  }

  group('which box', () {
    testWidgets('Focus view: insertFiles, paste and drop reach the box shown, not the one on top', (t) async {
      await setUp(t, on: 'a');
      final top = _Taker();
      w.c.addFileTaker('c', top);
      await focus(t, 'a');
      await w.state.insertFiles([_file('1.png')]);
      clipboard(() async => [_file('2.png')]);
      expect(await w.state.pasteFiles(), isTrue);
      await w.state.dropFiles([_file('3.png')], t.getCenter(find.byKey(PageCanvas.overlayKey)));
      final target = w.state.captureImportTarget(null)!;
      expect(target.hasTaker, isTrue);
      expect(await w.state.offerFiles(target, [_Offer('4.png')]), isEmpty);
      expect([for (final b in taker.batches) b.files.single.name], ['1.png', '2.png', '3.png', '4.png']);
      expect(top.asked, isEmpty);
      expect(made(), isEmpty);
    });

    testWidgets('a box with a taker that is not the one in Focus view gets nothing', (t) async {
      await setUp(t);
      final onC = w.at(overlapPoint); // where the page's view shows c
      await focus(t, 'a');
      await w.state.dropFiles([_file('1.png')], onC);
      expect(taker.asked, isEmpty);
      expect(made(), ['test.image']);
    });

    testWidgets('the page: a drop reaches the topmost box under the point', (t) async {
      await setUp(t);
      await w.state.dropFiles([_file('1.png')], w.at(overlapPoint));
      final target = w.state.captureImportTarget(overlapPoint)!;
      expect(await w.state.offerFiles(target, [_Offer('2.png')]), isEmpty);
      expect([for (final b in taker.batches) b.files.single.name], ['1.png', '2.png']);
      expect(made(), isEmpty);
    });

    testWidgets('the page: a covered box is not asked, nor one beside the point', (t) async {
      await setUp(t, on: 'a');
      await w.state.dropFiles([_file('1.png')], w.at(overlapPoint));
      expect(w.state.captureImportTarget(overlapPoint)!.hasTaker, isFalse);
      await w.state.dropFiles([_file('2.png')], w.at(const Offset(700, 600)));
      expect(taker.asked, isEmpty);
      expect(made(), ['test.image', 'test.image']);
    });

    testWidgets('the page: insert, paste and Import ask no taker, though the point is on its box', (t) async {
      await setUp(t);
      w.c.select('c');
      await w.state.insertFiles([_file('1.png')], at: const Offset(450, 350));
      clipboard(() async => [_file('2.png')]);
      await w.state.pasteFilesAt(const Offset(450, 350));
      expect(w.state.captureImportTarget(null)!.hasTaker, isFalse);
      expect(taker.asked, isEmpty);
      expect(made(), ['test.image', 'test.image']);
    });

    testWidgets('files a box puts beside itself ask no taker', (t) async {
      await setUp(t);
      await focus(t, 'c');
      t.widget<BoxHost>(find.byKey(const ValueKey('c'))).insertFilesBeside!('c', [_file('1.png')]);
      await t.pump();
      expect(taker.asked, isEmpty);
      expect(made(), ['test.image']);
    });

    testWidgets('a read-only page takes nothing', (t) async {
      await setUp(t, readOnly: true);
      await w.state.dropFiles([_file('1.png')], w.at(overlapPoint));
      expect(w.state.captureImportTarget(overlapPoint), isNull);
      expect(taker.asked, isEmpty);
    });

    Future<void> goesOn(WidgetTester t) async {
      await w.state.dropFiles([_file('1.png')], w.at(overlapPoint));
      expect(w.state.captureImportTarget(overlapPoint)!.hasTaker, isFalse);
      expect(taker.asked, isEmpty);
      expect(made(), ['test.image']);
      expect(w.store!.notices, isEmpty);
    }

    testWidgets('a sealed box is not asked', (t) async {
      await setUp(t, nodes: [...threeBoxes().take(2), _sealed()]);
      expect((w.c.page.node('c')! as BoxRecord).isSealed, isTrue);
      await goesOn(t);
    });

    testWidgets('a box whose module is switched off is not asked', (t) async {
      await setUp(t);
      w.modules.setEnabled('test.text', false);
      await goesOn(t);
    });

    testWidgets('a box whose type the canvas or the controller disallows is not asked', (t) async {
      await setUp(t);
      await w.rebuild(disallowed: {'test.text'});
      w.c.disallowedTypes = const {};
      await goesOn(t);
      w.disallowed = const {};
      await w.rebuild();
      w.c.disallowedTypes = {'test.text'};
      expect(w.state.captureImportTarget(overlapPoint)!.hasTaker, isFalse);
    });

    testWidgets('a box saved at a newer data version is not asked', (t) async {
      final newer = BoxRecord.create(
        id: 'c',
        typeId: 'test.text',
        dataVersion: 2,
        bounds: bc,
        data: RawJson.encode('new'),
        snapshotText: 'new',
        rev: 'r-c',
      );
      await setUp(t, nodes: [...threeBoxes().take(2), newer]);
      await goesOn(t);
    });
  });

  group('registering', () {
    testWidgets('removal is by identity: a late removal leaves the successor', (t) async {
      await setUp(t);
      final next = _Taker();
      w.c.addFileTaker('c', next);
      w.c.removeFileTaker('c', taker);
      await w.state.dropFiles([_file('1.png')], w.at(overlapPoint));
      expect(taker.asked, isEmpty);
      expect(next.names, ['1.png']);
      w.c.removeFileTaker('c', next);
      await w.state.dropFiles([_file('2.png')], w.at(overlapPoint));
      expect(next.batches, hasLength(1));
      expect(made(), ['test.image']);
    });

    testWidgets('with no taker offerFiles gives the files back unread', (t) async {
      await setUp(t);
      w.c.removeFileTaker('c', taker);
      final f = _Offer('1.png');
      final files = [f];
      final target = w.state.captureImportTarget(overlapPoint)!;
      expect(target.hasTaker, isFalse);
      expect(await w.state.offerFiles(target, files), same(files));
      expect(f.lengths + f.reads, 0);
    });
  });

  group('what it is given', () {
    testWidgets('a mixed batch: names first, one batch in order, the declined go on unread', (t) async {
      await setUp(t);
      final a = _Offer('a.png');
      final pdf = _Offer('b.pdf');
      final c = _Offer('c.png', size: 10);
      final target = w.state.captureImportTarget(overlapPoint)!;
      final done = w.state.offerFiles(target, [a, pdf, c]);
      expect(taker.asked, ['a.png', 'b.pdf', 'c.png']);
      expect(a.reads + pdf.reads + c.reads, 0, reason: 'every name is asked for before a byte is read');
      expect(await done, [pdf]);
      expect(taker.names, ['a.png', 'c.png']);
      expect(pdf.lengths + pdf.reads, 0);
    });

    testWidgets('files in memory: one batch, and the declined become boxes', (t) async {
      await setUp(t);
      await w.state.dropFiles([_file('a.png'), _file('b.txt'), _file('c.png', 11), _file('d.png')], w.at(overlapPoint));
      expect(taker.names, ['a.png', 'd.png']);
      expect(taker.batches.single.tooLarge, [(name: 'c.png', bytes: 11)]);
      expect(made(), ['test.file']);
    });

    testWidgets('a file over the limit is never read and is named with its size', (t) async {
      await setUp(t);
      final big = _Offer('big.png', size: 11);
      expect(await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [big]), isEmpty);
      expect(big.reads, 0);
      expect(taker.batches.single.files, isEmpty);
      expect(taker.batches.single.tooLarge, [(name: 'big.png', bytes: 11)]);
    });

    testWidgets('a file that grew over the limit before it was read is not handed over', (t) async {
      await setUp(t);
      await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [_Offer('g.png', size: 5, grownTo: 12)]);
      expect(taker.batches.single.files, isEmpty);
      expect(taker.batches.single.tooLarge, [(name: 'g.png', bytes: 12)]);
    });

    testWidgets('a file that cannot be read is named and the others go in', (t) async {
      await setUp(t);
      await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [_Offer('x.png', fails: true), _Offer('y.png')]);
      expect(taker.names, ['y.png']);
      expect(taker.batches.single.unreadable, ['x.png']);
    });

    testWidgets('a taker that declines everything gets no batch', (t) async {
      await setUp(t);
      await w.state.dropFiles([_file('b.txt')], w.at(overlapPoint));
      final f = _Offer('c.txt');
      expect(await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [f]), [f]);
      expect(taker.batches, isEmpty);
      expect(made(), ['test.file']);
    });
  });

  group('the total', () {
    testWidgets('the first file past it and every later one are not read, and are named', (t) async {
      await setUp(t);
      taker.maxBatchBytes = 12;
      final files = [
        _Offer('a.png', size: 10),
        _Offer('huge.png', size: 11),
        _Offer('b.png', size: 3),
        _Offer('c.png', size: 2),
      ];
      await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, files);
      expect([for (final f in files) f.reads], [1, 0, 0, 0]);
      expect(taker.names, ['a.png']);
      expect(taker.batches.single.tooLarge, [(name: 'huge.png', bytes: 11)]);
      expect(taker.batches.single.overTotal, [(name: 'b.png', bytes: 3), (name: 'c.png', bytes: 2)]);
    });

    testWidgets('files that fill it exactly go in, and one that failed takes no room', (t) async {
      await setUp(t);
      taker.maxBatchBytes = 12;
      await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [
        _Offer('x.png', size: 10, fails: true),
        _Offer('a.png', size: 10),
        _Offer('b.png', size: 2),
      ]);
      expect(taker.names, ['a.png', 'b.png']);
      expect(taker.batches.single.overTotal, isEmpty);
    });

    testWidgets('files in memory are held to it at handover', (t) async {
      await setUp(t);
      taker.maxBatchBytes = 12;
      await focus(t, 'c');
      clipboard(() async => [_file('a.png', 10), _file('b.png', 3), _file('c.png', 2)]);
      expect(await w.state.pasteFiles(), isTrue);
      expect(taker.names, ['a.png']);
      expect(taker.batches.single.overTotal, [(name: 'b.png', bytes: 3), (name: 'c.png', bytes: 2)]);
      expect(made(), isEmpty);
    });

    test('is 500 MB unless the taker says otherwise', () {
      expect(_Default().maxBatchBytes, 500 * 1024 * 1024);
    });
  });

  group('something throws', () {
    late List<String> logged;

    /// Runs [body] with what is logged in [logged].
    Future<void> logging(Future<void> Function() body) async {
      logged = [];
      final before = debugPrint;
      debugPrint = (m, {wrapWidth}) => logged.add(m ?? '');
      try {
        await body();
      } finally {
        debugPrint = before;
      }
      expect(logged, isNotEmpty);
      expect(logged.join(), isNot(contains('.png')), reason: 'no file name in the log');
    }

    for (final at in ['takesFile', 'maxFileBytes', 'maxBatchBytes']) {
      testWidgets('$at: the files are declined and go on', (t) async {
        await setUp(t);
        final broken = _Broken(at);
        w.c.addFileTaker('c', broken);
        final files = [_Offer('a.png'), _Offer('b.pdf')];
        await logging(() async {
          expect(await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, files), files);
          await w.state.dropFiles([_file('a.png'), _file('b.txt')], w.at(overlapPoint));
        });
        expect(broken.batches, isEmpty);
        expect(made(), ['test.image', 'test.file']);
        expect(w.store!.notices, isEmpty);
      });
    }

    testWidgets('takeFiles: the user is told once and the declined files go on', (t) async {
      await setUp(t);
      w.c.addFileTaker('c', _Broken('takeFiles'));
      final pdf = _Offer('b.pdf');
      await logging(() async {
        expect(await w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [_Offer('a.png'), pdf]), [pdf]);
      });
      expect(w.store!.notices, ['The files could not be added to the box.']);
      w.store!.notices.clear();
      await logging(() => w.state.dropFiles([_file('a.png'), _file('b.txt')], w.at(overlapPoint)));
      expect(w.store!.notices, ['The files could not be added to the box.']);
      expect(made(), ['test.file']);
    });

    testWidgets('length or read, with any error: the file is unreadable and the others go in', (t) async {
      await setUp(t);
      await logging(
        () => w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [
          _Offer('x.png', lengthError: StateError('x.png')),
          _Offer('y.png', error: ArgumentError('y.png')),
          _Offer('z.png', error: const FileSystemException('gone', 'z.png')),
          _Offer('a.png'),
        ]),
      );
      expect(taker.batches.single.unreadable, ['x.png', 'y.png', 'z.png']);
      expect(taker.names, ['a.png']);
    });
  });

  group('a change while the files are read', () {
    late CanvasController other;
    late _Taker othersTaker;

    // What changes; each leaves the taker or its box unusable.
    final changes = <String, Future<void> Function(WidgetTester t)>{
      'another page': (t) async {
        other = CanvasController(tpage(threeBoxes(), id: 'q'), w.modules)..addFileTaker('c', othersTaker);
        addTearDown(other.dispose);
        await w.rebuild(controller: other);
      },
      'another store': (t) async {
        final before = w.store!;
        w.store = TStore();
        await w.rebuild();
        w.store = before;
      },
      'a page turned read-only': (t) => w.rebuild(readOnly: true),
      'the box deleted': (t) async => w.c.applyExternal(tpage(threeBoxes().take(2).toList())),
      'the box sealed': (t) async => w.c.applyExternal(tpage([...threeBoxes().take(2), _sealed()])),
      'its type disallowed': (t) => w.rebuild(disallowed: {'test.text'}),
      'its module switched off': (t) async => w.modules.setEnabled('test.text', false),
      'its taker gone': (t) async => w.c.removeFileTaker('c', taker),
      'another taker in its place': (t) async => w.c.addFileTaker('c', othersTaker),
    };

    for (final MapEntry(key: name, value: change) in changes.entries) {
      testWidgets('$name, while the size is asked: nothing is read or handed over, told once', (t) async {
        await setUp(t);
        othersTaker = _Taker();
        final gate = Completer<void>();
        final first = _Offer('a.png', lengthGate: gate);
        final second = _Offer('b.png');
        final done = w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [first, second, _Offer('c.pdf')]);
        await t.pump();
        await change(t);
        gate.complete();
        expect(await done, isEmpty);
        expect(first.reads, 0);
        expect(second.lengths, 0);
        expect(taker.batches, isEmpty);
        expect(othersTaker.asked, isEmpty);
        expect(w.store!.notices, [importStoppedNotice]);
      });

      testWidgets('$name, while the last file is read: nothing is handed over, told once', (t) async {
        await setUp(t);
        othersTaker = _Taker();
        final gate = Completer<void>();
        final done = w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [
          _Offer('a.png'),
          _Offer('b.png', readGate: gate),
        ]);
        await t.pump();
        await change(t);
        gate.complete();
        expect(await done, isEmpty);
        expect(taker.batches, isEmpty);
        expect(othersTaker.asked, isEmpty);
        expect(w.store!.notices, [importStoppedNotice]);
      });

      testWidgets('$name, during the clipboard read: nothing is handed over or added, told once', (t) async {
        await setUp(t);
        othersTaker = _Taker();
        await focus(t, 'c');
        final read = Completer<List<IncomingFile>>();
        clipboard(() => read.future);
        final done = w.state.pasteFiles();
        await t.pump();
        await change(t);
        read.complete([_file('a.png'), _file('b.txt')]);
        expect(await done, isFalse);
        expect(taker.asked, isEmpty);
        expect(othersTaker.asked, isEmpty);
        expect(made(), isEmpty);
        expect(w.store!.notices, [_pasteStopped]);
      });
    }

    testWidgets('a read that fails because the page went is the stop, not an unreadable file', (t) async {
      await setUp(t);
      final gate = Completer<void>();
      final done = w.state.offerFiles(w.state.captureImportTarget(overlapPoint)!, [
        _Offer('a.png', readGate: gate, fails: true),
      ]);
      await t.pump();
      await w.rebuild(readOnly: true);
      gate.complete();
      expect(await done, isEmpty);
      expect(taker.batches, isEmpty);
      expect(w.store!.notices, [importStoppedNotice]);
    });

    testWidgets('the box gone before the files are offered (the open dialog): no name is asked', (t) async {
      await setUp(t);
      await focus(t, 'c');
      final target = w.state.captureImportTarget(null)!;
      w.c.applyExternal(tpage(threeBoxes().take(2).toList()));
      final f = _Offer('a.png');
      expect(await w.state.offerFiles(target, [f]), isEmpty);
      expect(taker.asked, isEmpty);
      expect(f.lengths, 0);
      expect(w.store!.notices, [importStoppedNotice]);
    });

    testWidgets('an empty clipboard after the box went says nothing', (t) async {
      await setUp(t);
      await focus(t, 'c');
      final read = Completer<List<IncomingFile>>();
      clipboard(() => read.future);
      final done = w.state.pasteFiles();
      w.c.removeFileTaker('c', taker);
      read.complete(const []);
      expect(await done, isFalse);
      expect(w.store!.notices, isEmpty);
    });

    testWidgets('leaving Focus view keeps the target: the box still gets its files', (t) async {
      await setUp(t);
      await focus(t, 'c');
      final gate = Completer<void>();
      final done = w.state.offerFiles(w.state.captureImportTarget(null)!, [_Offer('a.png', readGate: gate)]);
      await t.pump();
      w.c.leaveFocusView();
      await t.pump();
      gate.complete();
      expect(await done, isEmpty);
      expect(taker.names, ['a.png']);
      expect(w.store!.notices, isEmpty);
    });
  });
}
