// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A file that is missing or damaged, in a folder that checks its files and
// keeps copies.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/ui/model_loader.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_ui_support.dart';

const _syncing = 'Still syncing';
const _tooLarge = 'Too large for this device';
const _inPlace = 'The file is damaged. It was left where it is.';
const _aside = 'The file is damaged. A copy is kept in the page\'s folder.';

/// A folder that checks as the app's does: a damaged file is moved aside, and a
/// good kept copy is put back where the file is missing.
class _Checking extends ModelFolder implements VerifyingAttachmentStore, SetAsideAttachmentStore {
  /// Copies kept beside the files, by the name of the file.
  final Map<String, Uint8List> kept = {};
  final List<String> aside = [];

  /// A damaged file can't be moved, and is left.
  bool isHeld = false;

  /// What every check waits for, after it has looked at the file.
  Completer<void>? gate;

  int get checks => asked.where((ask) => ask.startsWith('check')).length;

  Future<VerifiedAttachment> _check(String file, int size) async {
    asked.add('check $file');
    if (files[file] == null && kept[file] != null) arrive(file, kept.remove(file)!);
    final bytes = files[file], hash = bytes == null ? '' : contentHash(bytes);
    final VerifiedAttachment found;
    if (bytes == null || bytes.length < size) {
      found = const VerifiedAttachment(AttachmentState.syncing);
    } else if (file.startsWith(hash)) {
      found = VerifiedAttachment(AttachmentState.ok, bytes: bytes);
    } else if (isHeld) {
      found = const VerifiedAttachment(AttachmentState.damaged);
    } else {
      final name = '$file.damaged-${hash.substring(0, 12)}';
      aside.add(name);
      files.remove(file);
      notifyListeners();
      found = VerifiedAttachment(AttachmentState.damaged, keptAs: name, leftAt: name);
    }
    await gate?.future;
    return found;
  }

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) => _check(fileName, size);

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) => _check(fileName, size);

  @override
  Future<String?> damagedCopy(String fileName) async => aside.where((name) => name.startsWith(fileName)).firstOrNull;

  void changed() => notifyListeners();
}

/// [bytes] at the same length, with another content for each [which].
Uint8List _spoilt(Uint8List bytes, [int which = 1]) => Uint8List.fromList(bytes)..[90] ^= which;

String _fileOf(ModelData data) => data.file!['file']! as String;

ModelLimits _smallStl(int bytes) => ModelLimits(
  stlBytes: bytes,
  threeMfBytes: 1 << 27,
  partBytes: 1 << 27,
  unpackedBytes: 1 << 28,
  triangles: 2000000,
  vertices: 3000000,
  heldBytes: 1 << 28,
  allHeldBytes: 1 << 29,
);

void main() {
  late _Checking folder;
  late Uint8List bytes;
  setUp(() {
    folder = _Checking();
    bytes = rackStl();
  });

  Future<ModelWorld> open(WidgetTester t, ModelData data, {ModelLimits? limits}) async {
    final w = ModelWorld(t, folder: folder, data: data, limits: limits);
    await w.pump();
    await w.select();
    return w;
  }

  void shows(ModelWorld w, String words) {
    expect(find.text(words), findsOneWidget);
    expect(w.control.hasModel, isFalse);
  }

  group('a file that isn\'t there', () {
    for (final (what, isShort) in [('missing', false), ('not whole', true)]) {
      testWidgets('is asked of the store that checks: $what', (t) async {
        final data = modelData(folder, bytes, isThere: false), file = _fileOf(data);
        if (isShort) folder.files[file] = bytes.sublist(0, 100);
        final w = await open(t, data);
        shows(w, _syncing);
        expect(folder.checks, 1);
        expect(folder.notices, isEmpty);
      });
    }

    testWidgets('comes back from the copy the store kept', (t) async {
      final data = modelData(folder, bytes, isThere: false);
      folder.kept[_fileOf(data)] = bytes;
      final w = await open(t, data);
      expect(w.control.hasModel, isTrue);
      expect(find.text(_syncing), findsNothing);
      expect(folder.notices, isEmpty);
    });

    testWidgets('and is over the cap by the box\'s size is too large, and isn\'t asked for', (t) async {
      final data = modelData(folder, bytes, isThere: false);
      folder.kept[_fileOf(data)] = bytes;
      final w = await open(t, data, limits: _smallStl(bytes.length - 1));
      shows(w, _tooLarge);
      expect(folder.checks, 0);
      expect(folder.kept, isNotEmpty, reason: 'nothing was put back');
    });

    testWidgets('was set aside before this view: damaged, said without a notice', (t) async {
      final data = modelData(folder, bytes, isThere: false), file = _fileOf(data);
      folder.aside.add('$file.damaged-0123456789ab');
      final w = await open(t, data);
      shows(w, _aside);
      expect(folder.notices, isEmpty);
    });

    testWidgets('named by another hash isn\'t asked for', (t) async {
      final data = modelData(folder, bytes, isThere: false);
      final other = '${contentHash(_spoilt(bytes))}.stl';
      folder.kept[other] = _spoilt(bytes);
      final w = await open(t, ModelData.read({...data.json, 'file': {...data.file!, 'file': other}}));
      expect(w.control.hasModel, isFalse);
      expect(folder.checks, 0);
    });

    testWidgets('and arrives while the store checks loads', (t) async {
      final data = modelData(folder, bytes, isThere: false), gate = folder.gate = Completer<void>();
      final w = await open(t, data);
      folder.gate = null;
      folder.arrive(_fileOf(data), bytes);
      gate.complete();
      await w.settle();
      expect(w.control.hasModel, isTrue);
    });
  });

  group('a damaged file', () {
    Future<(ModelWorld, String)> damaged(WidgetTester t, {bool isHeld = false}) async {
      final data = modelData(folder, bytes), file = _fileOf(data);
      folder
        ..isHeld = isHeld
        ..files[file] = _spoilt(bytes);
      final w = await open(t, data);
      shows(w, isHeld ? _inPlace : _aside);
      await w.settle();
      folder.notices.clear();
      folder.asked.clear();
      return (w, file);
    }

    for (final isHeld in [true, false]) {
      testWidgets('repaired at the same length loads: ${isHeld ? 'left in place' : 'moved aside'}', (t) async {
        final (w, file) = await damaged(t, isHeld: isHeld);
        folder.arrive(file, bytes);
        await w.settle();
        expect(w.control.hasModel, isTrue);
        expect(folder.notices, isEmpty);
      });
    }

    for (final isHeld in [true, false]) {
      final how = isHeld ? 'left in place' : 'moved aside';
      testWidgets('repaired while it is first read loads: $how', (t) async {
        final data = modelData(folder, bytes), file = _fileOf(data), gate = folder.gate = Completer<void>();
        folder
          ..isHeld = isHeld
          ..files[file] = _spoilt(bytes);
        final w = await open(t, data);
        expect(folder.checks, 1);
        folder.gate = null;
        folder.arrive(file, bytes);
        gate.complete();
        await w.settle();
        expect(w.control.hasModel, isTrue);
        expect(folder.checks, 3, reason: 'the first reading, one more check, and the reading');
        expect(folder.notices, hasLength(1));
      });

      testWidgets('that stays damaged though the folder changes while it is first read is checked once more: $how', (
        t,
      ) async {
        final data = modelData(folder, bytes), gate = folder.gate = Completer<void>();
        folder
          ..isHeld = isHeld
          ..files[_fileOf(data)] = _spoilt(bytes);
        final w = await open(t, data);
        folder.gate = null;
        folder
          ..changed()
          ..changed();
        gate.complete();
        await w.settle();
        await w.settle();
        shows(w, isHeld ? _inPlace : _aside);
        expect(folder.checks, 2);
        expect(folder.notices, hasLength(1));
      });
    }

    testWidgets('left in place with nothing changed is checked once', (t) async {
      final data = modelData(folder, bytes);
      folder
        ..isHeld = true
        ..files[_fileOf(data)] = _spoilt(bytes);
      final w = await open(t, data);
      await w.settle();
      shows(w, _inPlace);
      expect(folder.checks, 1);
    });

    testWidgets('moved aside loads when its kept copy is finished', (t) async {
      final (w, file) = await damaged(t);
      folder.kept[file] = bytes;
      folder.changed();
      await w.settle();
      expect(w.control.hasModel, isTrue);
    });

    testWidgets('is checked again once for all the changes during a check, and says damaged meanwhile', (t) async {
      final (w, file) = await damaged(t, isHeld: true);
      final gate = folder.gate = Completer<void>();
      folder.changed();
      await w.settle();
      shows(w, _inPlace);
      folder
        ..changed()
        ..changed()
        ..changed();
      await w.settle();
      expect(folder.checks, 1, reason: 'one at a time');
      shows(w, _inPlace);
      // The running check looked before this.
      folder.arrive(file, bytes);
      folder.gate = null;
      gate.complete();
      await w.settle();
      expect(w.control.hasModel, isTrue);
      expect(folder.checks, 3, reason: 'one more check, and the reading');
    });

    testWidgets('that stays damaged is said once however often the folder changes', (t) async {
      final (w, _) = await damaged(t);
      for (var i = 0; i < 3; i++) {
        folder.changed();
        await w.settle();
      }
      expect(folder.checks, 3);
      expect(folder.notices, isEmpty);
      shows(w, _aside);
    });

    testWidgets('left in place is said once however often the folder changes', (t) async {
      final (w, _) = await damaged(t, isHeld: true);
      for (var i = 0; i < 3; i++) {
        folder.changed();
        await w.settle();
      }
      expect(folder.checks, 3);
      expect(folder.notices, isEmpty);
      shows(w, _inPlace);
    });

    testWidgets('that is damaged in another way is said once, with the new copy\'s name', (t) async {
      final (w, file) = await damaged(t);
      folder.arrive(file, _spoilt(bytes, 2));
      await w.settle();
      folder.changed();
      await w.settle();
      expect(folder.aside, hasLength(2));
      expect(folder.notices.single, contains(folder.aside.last));
      shows(w, _aside);
      await w.enter();
      expect(find.textContaining(folder.aside.last), findsOneWidget);
      // Remembered too, for the next time the box is opened.
      await w.leave();
      await w.deselect();
      await w.select();
      shows(w, _aside);
      await w.enter();
      expect(find.textContaining(folder.aside.last), findsOneWidget);
      expect(folder.notices, hasLength(1));
    });

    testWidgets('of a box that is let go of drops its check', (t) async {
      final (w, file) = await damaged(t, isHeld: true);
      final gate = folder.gate = Completer<void>();
      folder.changed();
      await w.settle();
      await w.deselect();
      folder
        ..gate = null
        ..files[file] = bytes;
      gate.complete();
      final asked = folder.asked.length;
      await w.settle();
      expect(folder.asked, hasLength(asked), reason: 'nothing is read for a box that wants nothing');
      expect(w.control.loader.state, ModelLoad.idle);
    });

    testWidgets('of a box that got another file drops its check', (t) async {
      final (w, _) = await damaged(t, isHeld: true);
      final gate = folder.gate = Completer<void>();
      folder.changed();
      await w.settle();
      folder.gate = null;
      await w.outsideData(modelData(folder, partsStl()));
      await w.settle();
      expect(w.control.hasModel, isTrue);
      final asked = folder.asked.length;
      gate.complete();
      await w.settle();
      expect(w.control.hasModel, isTrue);
      expect(folder.asked, hasLength(asked));
    });

    testWidgets('named by another hash goes by its length', (t) async {
      final data = modelData(folder, bytes, isThere: false);
      final other = '${contentHash(_spoilt(bytes))}.stl';
      folder.files[other] = _spoilt(bytes);
      final w = await open(t, ModelData.read({...data.json, 'file': {...data.file!, 'file': other}}));
      shows(w, 'The file is damaged.');
      folder.notices.clear();
      folder.changed();
      await w.settle();
      expect(folder.checks, 0);
      expect(folder.notices, isEmpty);
    });

    testWidgets('too large for this device still goes by its length', (t) async {
      final data = modelData(folder, bytes);
      final w = await open(t, data, limits: _smallStl(bytes.length - 1));
      shows(w, _tooLarge);
      folder.changed();
      await w.settle();
      expect(folder.checks, 0);
      shows(w, _tooLarge);
    });
  });
}
