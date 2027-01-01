// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, idWriter, token, writeStore;
import 'fixture.dart';

// Invariant 2: a box saved with a data version the server doesn't support is
// never parsed. Support is exactly the versions of boxDataVersions, checked
// before every decode; the closed write refuses before it parses.

const _gatePage = 'f0000000000000a1';
const _bigSecret = 'FUTURE-SECRET-5521';

void main() {
  late Directory root;
  late Directory data;
  late List<String> decoded; // the data text of every decode

  Object? counting(RawJson r) {
    decoded.add(r.text);
    return r.decode();
  }

  const at = Bounds(0, 0, 100, 40);

  BoxRecord boxV(String id, String type, Object? d, int v) => BoxRecord.create(
    id: id,
    typeId: type,
    dataVersion: v,
    bounds: at,
    data: RawJson.encode(d),
    snapshotText: '',
    rev: 'r',
  );

  Map<String, Object?> imageData(String alt) => {
    'image': {'name': 'cat.png', 'size': 3, 'hash': 'h', 'file': 'h.png'},
    'width': 1,
    'height': 1,
    'alt': alt,
  };

  Map<String, Object?> fileData(String name) => {
    'file': {'name': name, 'size': 9, 'hash': 'f'},
  };

  /// Replaces `"v":1` inside the node of box [id] in [text] with [replacement].
  String patchV(String text, String id, String replacement) {
    final nodes = JsonSpanReader.objectEntrySpans(text).firstWhere((e) => e.$1 == 'nodes');
    final array = text.substring(nodes.$2, nodes.$3);
    for (final (s, e) in JsonSpanReader.arrayItemSpans(array)) {
      final item = array.substring(s, e);
      if (item.contains('"id":"$id"')) {
        expect(item, contains('"v":1'));
        return text.replaceRange(nodes.$2 + s, nodes.$2 + e, item.replaceFirst('"v":1', '"v":$replacement'));
      }
    }
    fail('box $id not in the file');
  }

  String pagePath() => '${data.path}/pages/$_gatePage.canvas';

  void writeGatePage(List<CanvasNode> nodes, {Map<String, String> patches = const {}}) {
    var text = writePage(page(_gatePage, 'Gate page', ai: 'open', nodes: nodes));
    for (final e in patches.entries) {
      text = patchV(text, e.key, e.value);
    }
    File(pagePath()).writeAsStringSync(text);
  }

  /// Boxes of every unsupported kind: [type], data holding the secret.
  List<CanvasNode> unsupportedBoxes() => [
    boxV('u2', 'noted.note', simpleNote('zebra $_bigSecret'), 2),
    boxV('n0', 'noted.note', simpleNote('zebra $_bigSecret'), 0),
    boxV('a2', aiBoxTypeId, aiBoxData('zebra $_bigSecret'), 2),
    boxV('a0', aiBoxTypeId, aiBoxData('zebra $_bigSecret'), 0),
    boxV('i2', 'noted.image', imageData(_bigSecret), 2),
    boxV('f2', 'noted.file', fileData(_bigSecret), 2),
    boxV('d2', 'noted.drawing', {'strokes': _bigSecret}, 2),
  ];

  const unsupportedIds = ['u2', 'n0', 'a2', 'a0', 'i2', 'f2', 'd2'];
  // Malformed `v`: the node is not a box at all (a foreign node).
  const foreignIds = ['nS', 'nF'];

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_gate');
    data = writeFixture(root);
    decoded = [];
  });
  tearDown(() => root.deleteSync(recursive: true));

  group('reads', () {
    late NotedLibrary library;
    late NotedTools tools;

    setUp(() async {
      writeGatePage(
        [
          boxV('ok', 'noted.note', simpleNote('zebra supported text'), 1),
          boxV('okAi', aiBoxTypeId, aiBoxData('zebra supported ai'), 1),
          boxV('okImg', 'noted.image', imageData('supported alt'), 1),
          boxV('okFile', 'noted.file', fileData('supported.pdf'), 1),
          ...unsupportedBoxes(),
          boxV('nS', 'noted.note', simpleNote('zebra $_bigSecret'), 1),
          boxV('nF', 'noted.note', simpleNote('zebra $_bigSecret'), 1),
        ],
        patches: {'nS': '"1"', 'nF': '1.5'},
      );
      library = await NotedLibrary.load(data);
      tools = NotedTools(library, decode: counting);
    });

    void expectPlaceholder(String text, String id) {
      expect(text, contains('**unsupported** · box `$id`'), reason: id);
      expect(text, contains('[unsupported box]'));
    }

    test('read_page shows every unsupported box as the placeholder and decodes none', () {
      final out = tools.readPage(_gatePage).text;
      for (final id in [...unsupportedIds, ...foreignIds]) {
        expectPlaceholder(out, id);
      }
      expect(out, contains('supported text'));
      expect(out, contains('supported ai'));
      expect(out, contains('[image: supported alt]'));
      expect(out, contains('[file: supported.pdf]'));
      expect(out, isNot(contains(_bigSecret)));
      expect(decoded.where((t) => t.contains(_bigSecret)), isEmpty);
      expect(decoded, isNotEmpty, reason: 'the v1 boxes are decoded as before');
    });

    test('read_box, with and without a page id, and a box code read', () {
      for (final id in [...unsupportedIds, ...foreignIds]) {
        for (final out in [tools.readBox(id), tools.readBox(id, pageId: _gatePage)]) {
          expect(out.isError, isFalse);
          expectPlaceholder(out.text, id);
          expect(out.text, isNot(contains(_bigSecret)));
        }
      }
      final ai = tools.readGrantedBox(AiLinkBoxGrant(page: _gatePage, box: 'a2'));
      expectPlaceholder(ai.text, 'a2');
      expect(tools.readBox('okAi').text, contains('supported ai'));
      expect(decoded.where((t) => t.contains(_bigSecret)), isEmpty);
    });

    test('search never looks at the data of an unsupported box', () {
      expect(tools.search(_bigSecret).text, isNot(contains(_gatePage)));
      expect(tools.search('FUTURE').text, isNot(contains(_gatePage)));
      expect(tools.search('supported').text, contains(_gatePage));
      expect(decoded.where((t) => t.contains(_bigSecret)), isEmpty);
    });
  });

  group('conflict versions', () {
    Future<NotedTools> conflicted(BoxRecord mine, BoxRecord theirs) async {
      writeGatePage([mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'PC-B'))]);
      return NotedTools(await NotedLibrary.load(data), decode: counting);
    }

    test('a v1 box with a v2 other version, and a v2 box with a v1 one: nothing, no decode', () async {
      final v1 = boxV('cn', 'noted.note', simpleNote('mine'), 1);
      final v2 = boxV('cn', 'noted.note', simpleNote('theirs $_bigSecret'), 2);
      final t1 = await conflicted(v1, v2);
      expect(t1.conflictVersions(_gatePage, 'cn'), isNull);
      final t2 = await conflicted(v2, v1);
      expect(t2.conflictVersions(_gatePage, 'cn'), isNull);
      expect(decoded, isEmpty);
    });

    test('the same box with two v1 versions still shows both', () async {
      final t = await conflicted(boxV('cn', 'noted.note', simpleNote('mine'), 1), boxV('cn', 'noted.note', simpleNote('theirs'), 1));
      final v = t.conflictVersions(_gatePage, 'cn')!;
      expect(v.mine, 'mine');
      expect(v.theirs, 'theirs');
    });
  });

  group('closed write', () {
    NotedToolbox toolbox({bool refuses = false, Future<void> Function(int attempt)? beforeRead}) => NotedToolbox(
      data,
      session: 's',
      app: 'Test App 1.2',
      greetingTimeout: const Duration(milliseconds: 500),
      responseTimeout: const Duration(seconds: 5),
      boxDecode: counting,
      beforeClosedRead: beforeRead,
      // A refusal at the pre-check comes before the hold, the re-check and the replace.
      beforeClosedHold: refuses ? (_) async => fail('the hold was taken') : null,
      beforeClosedRecheck: refuses ? (_) async => fail('the re-check ran') : null,
      beforeClosedReplace: refuses ? (_) async => fail('the page was replaced') : null,
    );

    void allow(String box) => writeStore(
      data,
      [codeOf(idWriter, AiCodeTarget.box(box, page: _gatePage), role: 'writer')],
      {
        box: {'closedWrites': true, 'writerPermission': 'append'},
      },
    );

    Set<String> files() => {
      for (final f in Directory(data.path).parent.listSync(recursive: true))
        if (!f.path.endsWith(aiMcpLogFileName)) f.path, // the access log is the server's own
    };

    test('an AI box at v2, v0 or a malformed v is refused: no decode, bytes identical, no new file', () async {
      writeGatePage(
        [
          boxV('a2', aiBoxTypeId, aiBoxData('zebra $_bigSecret'), 2),
          boxV('a0', aiBoxTypeId, aiBoxData('zebra $_bigSecret'), 0),
          boxV('aS', aiBoxTypeId, aiBoxData('zebra $_bigSecret'), 1),
          boxV('aF', aiBoxTypeId, aiBoxData('zebra $_bigSecret'), 1),
        ],
        patches: {'aS': '"1"', 'aF': '1.5'},
      );
      for (final id in ['a2', 'a0', 'aS', 'aF']) {
        allow(id);
        final before = File(pagePath()).readAsBytesSync();
        final filesBefore = files();
        final out = await toolbox(refuses: true).writeBox(boxId: id, code: token(idWriter), mode: 'append', content: 'more');
        expect(out.isError, isTrue, reason: id);
        // A malformed v is a foreign node: no such box. A v2 or v0 box is refused as not writable.
        final foreign = id == 'aS' || id == 'aF';
        expect(
          out.text,
          startsWith(foreign ? 'No such box' : 'This box does not take writes from an AI right now'),
          reason: id,
        );
        expect(File(pagePath()).readAsBytesSync(), before, reason: id);
        expect(files(), filesBefore, reason: 'no aside or conflict copy: $id');
      }
      expect(decoded, isEmpty);
    });

    test('a v1 box that becomes v2 after the pre-check is refused by _spliced: no decode, replacement bytes kept', () async {
      writeGatePage([boxV('aSwap', aiBoxTypeId, aiBoxData('okapi ok'), 1)]);
      allow('aSwap');
      var swapped = false;
      late List<int> replacement;
      final out = await toolbox(
        beforeRead: (_) async {
          // After the library load (the early check passed on v1), before the bytes are read.
          if (swapped) return;
          swapped = true;
          writeGatePage([boxV('aSwap', aiBoxTypeId, aiBoxData('zebra $_bigSecret'), 2)]);
          replacement = File(pagePath()).readAsBytesSync();
        },
      ).writeBox(boxId: 'aSwap', code: token(idWriter), mode: 'append', content: 'more');
      expect(swapped, isTrue);
      expect(out.isError, isTrue);
      expect(out.text, startsWith('This box does not take writes from an AI right now'));
      // The v1 box is read before the swap, for settings that already hold an
      // older build's code; the v2 data it became is never decoded.
      expect(decoded.where((d) => d.contains(_bigSecret)), isEmpty);
      expect(File(pagePath()).readAsBytesSync(), replacement);
    });

    test('a v1 AI box beside a v2 note is written; every byte outside the box is as it was', () async {
      writeGatePage([
        boxV('u2', 'noted.note', simpleNote('zebra $_bigSecret'), 2),
        boxV('aOk', aiBoxTypeId, aiBoxData('okapi ok'), 1),
      ]);
      allow('aOk');
      final before = File(pagePath()).readAsStringSync();
      final out = await toolbox().writeBox(boxId: 'aOk', code: token(idWriter), mode: 'append', content: 'more');
      expect(out.isError, isFalse, reason: out.text);
      final after = File(pagePath()).readAsStringSync();
      expect(after, isNot(before));
      String outside(String text, String id) {
        final nodes = JsonSpanReader.objectEntrySpans(text).firstWhere((e) => e.$1 == 'nodes');
        final array = text.substring(nodes.$2, nodes.$3);
        for (final (s, e) in JsonSpanReader.arrayItemSpans(array)) {
          if (array.substring(s, e).contains('"id":"$id"')) return text.replaceRange(nodes.$2 + s, nodes.$2 + e, '');
        }
        fail('box $id not in the file');
      }

      expect(outside(after, 'aOk'), outside(before, 'aOk'));
      expect(decoded.where((t) => t.contains(_bigSecret)), isEmpty);
    });
  });

  group('drift guard', () {
    // Each module's codec, found by its type id; the scan reads the sources
    // the server can't import.
    final codecFiles = [
      for (final f in Directory('../boxes').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && f.path.replaceAll('\\', '/').contains('/lib/')) f.path,
    ];
    // Box types with a codec that the server deliberately doesn't render.
    // The photo comparison shows as [unsupported box] over MCP.
    const unrendered = {'noted.template.sticky-label', 'noted.photos'};
    // Box types the server shows whose module isn't in this tree yet: the Map
    // box, on lane/map. The test below fails once it is.
    const modulesNotHereYet = {'noted.map'};

    /// type id -> data version, for every codec class in [codecFiles].
    Map<String, int> moduleVersions() {
      final out = <String, int>{};
      final classRe = RegExp(r'final class \w+ extends BoxCodec<');
      for (final path in codecFiles) {
        final src = File(path).readAsStringSync().replaceAll('\r\n', '\n');
        final starts = [for (final m in classRe.allMatches(src)) m.start, src.length];
        for (var i = 0; i < starts.length - 1; i++) {
          final body = src.substring(starts[i], starts[i + 1]);
          final id =
              RegExp(r"static const String id = '([\w.]+)'").firstMatch(body)?.group(1) ??
              (RegExp(r'String get typeId => aiBoxTypeId').hasMatch(body) ? aiBoxTypeId : null);
          final v = RegExp(r'int get dataVersion => (\d+);').firstMatch(body)?.group(1);
          if (id != null && v != null) out[id] = int.parse(v);
        }
      }
      return out;
    }

    test('a box type of modulesNotHereYet has no module here', () {
      expect(
        moduleVersions().keys.toSet().intersection(modulesNotHereYet),
        isEmpty,
        reason: 'the module is here now: delete its type from modulesNotHereYet, so its version is compared',
      );
    });

    test('the read table\'s highest version is each module\'s dataVersion', () {
      final modules = moduleVersions();
      for (final e in boxDataVersions.entries) {
        final v = modules[e.key];
        expect(v, isNotNull, reason: 'no codec found for ${e.key}');
        final top = e.value.reduce((a, b) => a > b ? a : b);
        expect(top, v, reason: '${e.key}: update the MCP renderer for v$v, then add $v');
      }
      for (final e in boxReadOnlyVersions.entries) {
        if (modulesNotHereYet.contains(e.key)) continue;
        final v = modules[e.key];
        expect(v, isNotNull, reason: 'no codec found for ${e.key}');
        expect(e.value.reduce((a, b) => a > b ? a : b), v, reason: '${e.key}: update the MCP reader for v$v, then add $v');
      }
      expect(
        modules.keys.toSet().difference(unrendered),
        {...boxDataVersions.keys, ...boxReadOnlyVersions.keys}.difference(modulesNotHereYet),
        reason: 'a box module the server neither lists nor deliberately leaves unrendered',
      );
    });

    test('new behaviour: the code block, text file box, plan, map and sheet are rendered, and the two tables are disjoint', () {
      expect(unrendered, isNot(contains('noted.code')));
      expect(unrendered, isNot(contains('noted.textfile')));
      expect(unrendered, isNot(contains('noted.plan')));
      expect(unrendered, isNot(contains('noted.sheet')));
      expect(boxReadOnlyVersions.keys.toSet(), {'noted.code', 'noted.textfile', 'noted.plan', 'noted.map', 'noted.sheet'});
      expect(boxDataVersions.keys.toSet().intersection(boxReadOnlyVersions.keys.toSet()), isEmpty);
      for (final e in boxReadOnlyVersions.entries) {
        expect(e.value, {1}, reason: e.key);
      }
    });

    test('new behaviour: the read-only table is used only by boxType, and the write gates use isSupportedBox', () {
      final files = {
        for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart'))
            f.uri.pathSegments.last: f.readAsStringSync().replaceAll('\r\n', '\n').replaceAll(RegExp(r'(?<!:)//[^\n]*'), ''),
      };
      for (final e in files.entries) {
        for (final name in ['isReadableBox', 'boxReadOnlyVersions', 'boxReadOnlyNames']) {
          if (e.key != 'tools.dart') expect(e.value, isNot(contains(name)), reason: '$name in ${e.key}');
        }
      }
      final tools = files['tools.dart']!;
      // Definitions, plus the one call in boxType (and its use of the names).
      expect(RegExp(r'isReadableBox\(').allMatches(tools).length, 2, reason: 'definition and boxType');
      final boxType = tools.substring(tools.indexOf('String boxType('), tools.indexOf('String boxText('));
      expect(boxType, contains('isReadableBox(n, off)'));
      // The write, revision and merge gates keep the write table.
      final closed = files['closed_access.dart']!;
      final writable = closed.substring(closed.indexOf('AiLinkError? _writableRefusal('));
      expect(writable.substring(0, writable.indexOf('\n  }\n')), contains('isSupportedBox('));
      final revision = tools.substring(tools.indexOf('String? contentRevision('));
      expect(revision.substring(0, revision.indexOf('\n  }\n')), contains('isSupportedBox('));
      final conflict = tools.substring(tools.indexOf('conflictVersions(String pageId'));
      expect(conflict.substring(0, conflict.indexOf('return (mine: mine')), contains('isSupportedBox('));
      // Neither write file renders a box.
      for (final f in ['closed_access.dart', 'toolbox.dart']) {
        expect(files[f], isNot(contains('boxType(')), reason: f);
        expect(files[f], isNot(contains('boxText(')), reason: f);
      }
    });

    test('supported is exactly {1} today', () {
      for (final e in boxDataVersions.entries) {
        expect(e.value, {1}, reason: e.key);
      }
    });

    test('the write version is one the server can read', () {
      expect(boxDataVersions[aiBoxTypeId], contains(aiWriteVersion));
    });

    test('box data is decoded only by the gated helper in noted_mcp/lib', () {
      // Comments are cut first (a `//` not after a colon), so a call split over
      // lines or after a comment is judged as code.
      final sources = {
        for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart')) f.uri.pathSegments.last: f.readAsStringSync().replaceAll(RegExp(r'(?<!:)//[^\n]*'), ''),
      };
      int count(String src, RegExp re) => re.allMatches(src).length;
      final methodDecode = RegExp(r'\.\s*decode\s*\(\s*\)');
      final injected = RegExp(r'(?<![\w.])decode\s*\(');
      final jsonDecodeCall = RegExp(r'\bjsonDecode\s*\(');
      final dataText = RegExp(r'\bdata\s*[?!]?\s*\.\s*text\b');
      for (final e in sources.entries) {
        // RawJson.decode(): only the helper.
        expect(count(e.value, methodDecode), e.key == 'tools.dart' ? 1 : 0, reason: '.decode() in ${e.key}');
        // The injected function: one call in _decodeSafe (tools) and one in _boxJson (closed_access: AI box writes, the settings lookup and the steward).
        expect(
          count(e.value, injected),
          const {'tools.dart', 'closed_access.dart'}.contains(e.key) ? 1 : 0,
          reason: 'decode( in ${e.key}',
        );
        // jsonDecode: only the two envelope readers of library.dart (the allowlist).
        expect(count(e.value, jsonDecodeCall), e.key == 'library.dart' ? 2 : 0, reason: 'jsonDecode in ${e.key}');
        expect(count(e.value, dataText), 0, reason: 'data.text in ${e.key}');
      }
      // The two injected calls sit in the gated methods.
      for (final (file, method) in [('tools.dart', 'Object? _decodeSafe('), ('closed_access.dart', 'Map<String, Object?>? _boxJson(')]) {
        final src = sources[file]!;
        final at = src.indexOf(method);
        expect(at, isNonNegative, reason: method);
        expect(injected.firstMatch(src)!.start, greaterThan(at), reason: '$method holds the call');
      }
    });
  });
}
