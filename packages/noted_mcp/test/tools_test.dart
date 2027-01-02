// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

import 'package:noted_core/src/storage/dataless.dart' show debugDatalessAbi, debugResetDataless;
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';

void main() {
  late Directory root;
  late NotedLibrary library;
  late NotedTools tools; // no code

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('noted_mcp');
    library = await NotedLibrary.load(writeFixture(root));
    tools = NotedTools(library);
  });
  tearDownAll(() => root.deleteSync(recursive: true));

  List<Map<String, Object?>> listed(NotedTools t) =>
      (jsonDecode(t.listPages().text)['pages'] as List).cast<Map<String, Object?>>();

  group('AI access, inherited and tightened', () {
    test('each page gets its own, its parent\'s, its binder\'s or Guarded; looser choices are ignored', () {
      AiAccess ai(String id) => library.page(id)!.access;
      expect(ai(Ids.public), AiAccess.open, reason: 'own, top-level');
      expect(ai(Ids.publicChild), AiAccess.open, reason: 'inherited');
      expect(ai(Ids.hidden), AiAccess.guarded, reason: 'own Guarded tightens Open');
      expect(ai(Ids.hiddenChild), AiAccess.guarded, reason: 'inherited Guarded');
      expect(ai(Ids.looser), AiAccess.guarded, reason: 'Open under Guarded is ignored');
      expect(ai(Ids.plain), AiAccess.guarded, reason: 'the app default');
      expect(ai(Ids.plainChild), AiAccess.guarded, reason: 'Open under the default is ignored');
      expect(ai(Ids.priv), AiAccess.privileged, reason: 'a top-level standalone page may choose any value');
      expect(ai(Ids.privChild), AiAccess.privileged);
      expect(ai(Ids.privLoose), AiAccess.privileged, reason: 'Open under Privileged is ignored');
      expect(ai(Ids.privTight), AiAccess.guarded);
      expect(ai(Ids.unknown), AiAccess.guarded, reason: 'an unknown value is Guarded');
      expect(ai(Ids.legacyPage), AiAccess.open, reason: 'legacy page');
      expect(ai(Ids.legacyBox), AiAccess.guarded, reason: 'legacy box');
      expect(ai(Ids.legacyOff), AiAccess.guarded, reason: 'legacy off');
      expect(ai(Ids.binderPage), AiAccess.open, reason: 'from the binder');
      expect(ai(Ids.binderPriv), AiAccess.privileged, reason: 'own Privileged tightens the Open binder');
      expect(ai(Ids.binderGuarded), AiAccess.guarded);
      expect(ai(Ids.privBinderPage), AiAccess.privileged, reason: 'from a Privileged binder');
      expect(ai(Ids.guardedBinderPage), AiAccess.guarded, reason: 'a binder with nothing set: the default');
    });

    test('the server agrees with the core\'s effective-access helper on a chain', () {
      final chain = [library.page(Ids.looser)!.page.meta, library.page(Ids.hidden)!.page.meta, library.page(Ids.public)!.page.meta];
      expect(effectiveAiAccess(chain).value, library.page(Ids.looser)!.access);
    });

    test('a locked binder\'s pages are kept but marked, and never visible', () {
      expect(library.page(Ids.locked)!.locked, isTrue);
      expect(tools.visible.map((p) => p.id), isNot(contains(Ids.locked)));
    });
  });

  group('broken chains and duplicate ids', () {
    Future<NotedLibrary> fresh(void Function(Directory data, Directory root) change) async {
      final r = Directory.systemTemp.createTempSync('noted_mcp_chain');
      addTearDown(() => r.deleteSync(recursive: true));
      final d = writeFixture(r);
      change(d, r);
      return NotedLibrary.load(d);
    }

    test('a page whose Guarded parent file is deleted or corrupt is not the top: its looser value is ignored', () async {
      final deleted = await fresh((d, _) => File('${d.path}/pages/${Ids.hidden}.canvas').deleteSync());
      expect(deleted.page(Ids.looser)!.access, AiAccess.guarded);
      expect(NotedTools(deleted).readPage(Ids.looser).isError, isTrue);
      final corrupt = await fresh((d, _) => File('${d.path}/pages/${Ids.hidden}.canvas').writeAsStringSync('{ not json'));
      expect(corrupt.page(Ids.looser)!.access, AiAccess.guarded);
      expect(NotedTools(corrupt).search('kestrel').text, isNot(contains(Ids.looser)));
      // A parent that is still there, and Open, still lets a page tighten but nothing else.
      expect(library.page(Ids.publicChild)!.access, AiAccess.open);
    });

    test('a page whose parent is missing and that says nothing is Guarded; one that tightens keeps it', () async {
      final lib = await fresh((d, _) => File('${d.path}/pages/${Ids.priv}.canvas').deleteSync());
      expect(lib.page(Ids.privLoose)!.access, AiAccess.guarded);
      expect(lib.page(Ids.privChild)!.access, AiAccess.guarded);
    });

    test('a page id in two standalone folders appears once, with the stricter access', () async {
      final lib = await fresh((d, r) {
        final other = Directory('${r.path}/Other')..createSync();
        final copy = page(Ids.public, 'Public plans', ai: 'guarded', nodes: [box('n99', 'noted.note', simpleNote('zebra copy'), const Bounds(0, 0, 100, 40))]);
        File('${other.path}/${Ids.public}.canvas').writeAsStringSync(writePage(copy));
        File('${d.path}/binders.json').writeAsStringSync(
          jsonEncode({
            'format': 1,
            'standaloneFolders': [other.path],
            'binders': <String>[],
          }),
        );
      });
      expect(lib.pages.where((p) => p.id == Ids.public), hasLength(1));
      expect(lib.page(Ids.public)!.access, AiAccess.guarded);
      expect(NotedTools(lib).readPage(Ids.public).isError, isTrue);
    });
  });

  group('list_pages', () {
    test('lists only Open pages, with id, title, parent, access and place', () {
      final pages = {for (final p in listed(tools)) p['id']: p};
      expect(pages.keys.toSet(), openIds);
      expect(pages[Ids.public], {'id': Ids.public, 'title': 'Public plans', 'parent': null, 'access': 'open', 'location': 'Pages'});
      expect(pages[Ids.publicChild]!['parent'], Ids.public);
      expect(pages[Ids.binderPage]!['location'], 'Trips');
    });

    test('a page under a hidden page shows its nearest visible ancestor as parent', () {
      final granted = NotedTools(library, granted: {Ids.privChild});
      // privChild's parent (priv) isn't granted: no parent shown.
      final pages = {for (final p in listed(granted)) p['id']: p};
      expect(pages[Ids.privChild]!['parent'], isNull);
      final both = NotedTools(library, granted: {Ids.priv, Ids.privChild});
      expect({for (final p in listed(both)) p['id']: p}[Ids.privChild]!['parent'], Ids.priv);
    });

    test('a grant adds its Privileged pages, never a Guarded or locked one', () {
      final t = NotedTools(library, granted: {...privilegedIds, ...guardedIds});
      final ids = listed(t).map((p) => p['id']).toSet();
      expect(ids, {...openIds, ...privilegedIds});
    });
  });

  group('read_page', () {
    test('title, then every box in reading order with its type', () {
      final out = tools.readPage(Ids.public);
      expect(out.isError, isFalse);
      final text = out.text;
      expect(text, startsWith('# Public plans\n'));
      final order = ['box `note`', 'box `img`', 'box `drw`', 'box `file`', 'box `enc`', 'box `odd`'];
      final at = [for (final o in order) text.indexOf(o)];
      expect(at, everyElement(greaterThan(0)));
      expect(at, orderedEquals([...at]..sort()), reason: 'top to bottom, then left to right');
      expect(text, contains('**note** · box `note`'));
      // A supported box's meta line ends with its content revision (task 7).
      final bare = text.replaceAll(RegExp(r' · revision: [0-9a-f]{16}'), '');
      expect(bare, contains('**image** · box `img`\n\n[image: A cat on a map] (1 × 1 px)'));
      expect(bare, contains('**drawing** · box `drw`\n\n[drawing]'));
      expect(bare, contains('**file** · box `file`\n\n[file: Itinerary.pdf] (9 B)'));
      expect(text, contains(RegExp(r'\*\*image\*\* · box `img` · revision: [0-9a-f]{16}\n')));
    });

    test('encrypted and unsupported boxes are placeholders, never their data', () {
      final text = tools.readPage(Ids.public).text;
      expect(text, contains('**encrypted** · box `enc`\n\n[encrypted box]'));
      expect(text, contains('**unsupported** · box `odd`\n\n[unsupported box]'));
      expect(text, isNot(contains(secret)), reason: 'not from data, snapshots, drawings or embedded files');
    });

    test('a note comes out as markdown: headings, styles, lists, links, equations, tables', () {
      expect(tools.readBox('note').text.replaceFirst(RegExp(r' · revision: [0-9a-f]{16}'), ''), '''
**note** · box `note`

## Trip plan

Pack the **zebra** tent and _maps_.

- Tickets
  - Train
1. Book
2. Pay
- [x] Passport

See hidden notes, [the child](noted:page/${Ids.publicChild}) and [the web](https://example.com).

\$\$
E = mc^2
\$\$

| Item | Cost |
| --- | --- |
| Tent | 120 |
| Total | 120 |''');
    });

    test('every box of a readable page is readable, AI boxes with their markers', () {
      final text = tools.readPage(Ids.aiOpen).text;
      expect(text, contains('**ai** · box `aiA`'));
      expect(text, contains('**ai** · box `aiB`'));
      expect(text, contains('okapi from A'));
      expect(text, contains('okapi from B'));
      expect(text, contains('<ai-written>'));
      expect(text, isNot(contains('your box')));
      expect(text, isNot(contains('9999999999999999')), reason: 'the owner field is not output');
    });

    test('hidden pages are not found, exactly like pages that don\'t exist', () {
      for (final id in [...guardedIds, ...privilegedIds]) {
        final out = tools.readPage(id);
        expect(out.isError, isTrue, reason: id);
        expect(out.text, noSuchPage(id), reason: id);
      }
      expect(tools.readPage('ffffffffffffffff').text, noSuchPage('ffffffffffffffff'));
    });

    test('a grant opens the Privileged pages it names and nothing else', () {
      final t = NotedTools(library, granted: {Ids.priv});
      expect(t.readPage(Ids.priv).text, contains('giraffe privileged text'));
      expect(t.readPage(Ids.privChild).isError, isTrue, reason: 'not in the grant');
      expect(t.readPage(Ids.hidden).text, noSuchPage(Ids.hidden));
      final wide = NotedTools(library, granted: {Ids.priv, Ids.hidden, Ids.locked});
      expect(wide.readPage(Ids.hidden).isError, isTrue, reason: 'Guarded even when named');
      expect(wide.readPage(Ids.locked).isError, isTrue, reason: 'locked binder even when named');
    });

    test('a link to a page the AI can\'t read keeps only its text', () {
      final text = tools.readBox('note').text;
      expect(text, contains('See hidden notes,'));
      expect(text, isNot(contains(Ids.hidden)));
    });
  });

  group('read_box', () {
    test('one box by id as read_page shows it; enforcement is the same', () {
      expect(
        tools.readBox('img').text.replaceFirst(RegExp(r' · revision: [0-9a-f]{16}'), ''),
        '**image** · box `img`\n\n[image: A cat on a map] (1 × 1 px)',
      );
      expect(tools.readBox('enc').text, '**encrypted** · box `enc`\n\n[encrypted box]');
      expect(tools.readBox('nope').isError, isTrue);
      expect(tools.readBox('n8').text, noSuchBox('n8'), reason: 'a Privileged page without a grant');
      expect(tools.readBox('n3').text, noSuchBox('n3'));
      expect(tools.readBox('n10').text, contains('zebra binder'));
      expect(NotedTools(library, granted: {Ids.priv}).readBox('n8').text, contains('giraffe'));
      // Box ids are per page: page_id narrows the read.
      expect(tools.readBox('n2', pageId: Ids.publicChild).text, contains('zebra socks'));
      expect(tools.readBox('n2', pageId: Ids.public).text, noSuchBox('n2'));
      expect(tools.readBox('n2', pageId: Ids.hidden).text, noSuchBox('n2'));
    });
  });

  group('image and file boxes say what they hold', () {
    const id = 'f7e0000000000001';
    const at = Bounds(0, 0, 100, 40);

    Map<String, Object?> image(Object? width, Object? height, {Object? alt}) => {
      'image': {'name': 'k.png', 'size': 3, 'hash': 'h', 'file': 'h.png'},
      'width': ?width,
      'height': ?height,
      'alt': ?alt,
    };
    Map<String, Object?> file(Object? size, {String name = 'plan.pdf'}) => {
      'file': {'name': name, 'size': ?size, 'hash': 'h', 'file': 'h.pdf'},
    };

    Future<NotedTools> holding(Map<String, (String, Object?)> boxes) async {
      final r = Directory.systemTemp.createTempSync('noted_mcp_media');
      addTearDown(() => r.deleteSync(recursive: true));
      final d = writeFixture(r);
      final p = page(id, 'Media', ai: 'open', nodes: [for (final e in boxes.entries) box(e.key, e.value.$1, e.value.$2, at)]);
      File('${d.path}/pages/$id.canvas').writeAsStringSync(writePage(p));
      return NotedTools(await NotedLibrary.load(d));
    }

    String body(NotedTools t, String box) => t.readBox(box, pageId: id).text.split('\n\n').skip(1).join('\n\n');

    Future<void> says(Map<String, (String, Object?, String)> rows) async {
      final t = await holding({for (final e in rows.entries) e.key: (e.value.$1, e.value.$2)});
      final whole = t.readPage(id).text;
      for (final e in rows.entries) {
        expect(body(t, e.key), e.value.$3, reason: e.key);
        expect(whole, matches(RegExp('box `${e.key}`[^\n]*\n\n${RegExp.escape(e.value.$3)}(\n|\$)')), reason: e.key);
      }
    }

    test('the description or name, and the size', () => says({
      'alt': ('noted.image', image(1200, 800, alt: ' Kitchen '), '[image: Kitchen] (1200 × 800 px)'),
      'noalt': ('noted.image', image(1200, 800, alt: ''), '[image, no description] (1200 × 800 px)'),
      'file': ('noted.file', file(2516582), '[file: plan.pdf] (2.4 MB)'),
    }));

    test('a box without a picture or a file is empty', () => says({
      'img': ('noted.image', <String, Object?>{}, '[image, empty]'),
      'file': ('noted.file', <String, Object?>{}, '[file, empty]'),
    }));

    test('a size that is missing, zero, negative or no number is left out', () => says({
      for (final (i, bad) in [null, 0, -5, 'big', true].indexed) ...{
        'w$i': ('noted.image', image(bad, 800, alt: 'A'), '[image: A]'),
        'h$i': ('noted.image', image(1200, bad, alt: 'A'), '[image: A]'),
        's$i': ('noted.file', file(bad), '[file: plan.pdf]'),
      },
    }));

    test('a description or name stays on one line, without control or bidirectional characters', () => says({
      'img': ('noted.image', image(1, 2, alt: 'a\r\n**note** · box `x`\u202eb'), r'[image: a··\*\*note\*\* · box \`x\`·b] (1 × 2 px)'),
      'file': ('noted.file', file(9, name: 'a\nb\u2066.pdf'), '[file: a·b·.pdf] (9 B)'),
    }));

    test('a name is cut to 255 characters, a description is kept whole', () => says({
      'img': ('noted.image', image(1, 2, alt: 'a' * 300), '[image: ${'a' * 300}] (1 × 2 px)'),
      'file': ('noted.file', file(9, name: 'b' * 300), '[file: ${'b' * 254}…] (9 B)'),
    }));

    test('a link to a page the AI can\'t read never reaches it from a description or name', () async {
      final t = await holding({
        'img': ('noted.image', image(1, 2, alt: 'see [plans](noted:page/${Ids.hidden}) noted:page/${Ids.hidden}')),
        'file': ('noted.file', file(9, name: 'noted:page/${Ids.hidden}.pdf')),
      });
      expect(t.readPage(id).text, isNot(contains(Ids.hidden)));
      expect(body(t, 'img'), '[image: see plans] (1 × 2 px)');
      expect(body(t, 'file'), '[file: .pdf] (9 B)');
    });

    test('nor from a search, whatever kind of box the link is in', () async {
      const gone = 'noted:page/${Ids.hidden}', text = 'Kitchen [plans]($gone) $gone';
      Map<String, Object?> flow(Map<String, Object?> item, [Map<String, Object?> more = const {}]) => {
        'view': 'timeline',
        'statuses': <Object?>[],
        'groups': <Object?>[],
        'items': [
          {'id': 'i1', 'title': 'Kitchen', 'order': 'a', ...item},
        ],
        'links': <Object?>[],
        ...more,
      };
      final rich = {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': 'Kitchen '},
                {'insert': 'plans', 'attributes': {'href': gone}},
              ],
            },
          },
        ],
      };
      final boxes = <String, (String, Object?)>{
        'note': ('noted.note', {'document': rich}),
        'ai': (aiBoxTypeId, {...aiBoxData('Kitchen'), 'document': rich}),
        'image': ('noted.image', image(1, 2, alt: text)),
        'file': ('noted.file', file(9, name: '$text.pdf')),
        'notes': ('noted.flow', flow({'notes': text})),
        'exit': ('noted.flow', flow({'kind': 'phase', 'exit': text}, {'tracker': {'v': flowTrackerVersion}})),
        'brief': ('noted.flow', flow({'brief': {'goal': text}}, {'tracker': {'v': flowTrackerVersion}})),
        'code': ('noted.code', {'language': 'plain', 'text': text}),
        'text': ('noted.textfile', {
          'file': {'name': '$text.txt', 'size': text.length, 'hash': 'h', 'file': 'h.txt'},
          'preview': text,
        }),
        'sheet': ('noted.sheet', {
          'v': 1,
          'sheets': [
            {
              'id': 's',
              'name': 'Costs',
              'rows': [
                [text],
              ],
            },
          ],
        }),
      };
      for (final MapEntry(:key, :value) in boxes.entries) {
        final t = await holding({key: value});
        expect(t.readBox(key, pageId: id).text, allOf(contains('Kitchen'), isNot(contains(Ids.hidden))), reason: key);
        final found = t.search('Kitchen').text;
        expect(found, allOf(contains('box $key'), isNot(contains(Ids.hidden))), reason: key);
        expect(t.search(Ids.hidden).text, isNot(contains('box $key')), reason: key);
      }
      final r = Directory.systemTemp.createTempSync('noted_mcp_media');
      addTearDown(() => r.deleteSync(recursive: true));
      final d = writeFixture(r);
      File('${d.path}/pages/$id.canvas').writeAsStringSync(
        writePage(page(id, 'Media', ai: 'open', nodes: [
          for (final type in ['plan', 'map']) box(type, 'noted.$type', {'v': 1}, at, snapshot: text),
        ])),
      );
      final t = NotedTools(await NotedLibrary.load(d));
      expect(t.search('Kitchen').text, allOf(contains('box plan'), contains('box map'), isNot(contains(Ids.hidden))));
      expect(t.search(Ids.hidden).text, isNot(contains('box ')));
    });

    test('search finds no more of a name than a read shows', () async {
      final t = await holding({'file': ('noted.file', file(9, name: '${'b ' * 200}okapi.pdf'))});
      expect(t.readBox('file', pageId: id).text, isNot(contains('okapi')));
      expect(t.search('okapi').text, isNot(contains('box file')));
      final img = await holding({'img': ('noted.image', image(1, 2, alt: 'a [b] `okapi`'))});
      expect(img.search('okapi').text, contains('box img: [image: a [b] `okapi`]'));
    });

    test('search matches and shows the old text, not the new words', () async {
      final t = await holding({
        'img': ('noted.image', image(1200, 800)),
        'kit': ('noted.image', image(1200, 800, alt: 'Kitchen')),
        'none': ('noted.image', <String, Object?>{}),
        'file': ('noted.file', file(2516582)),
        'nofile': ('noted.file', <String, Object?>{}),
      });
      for (final q in ['description', 'px', '1200', 'empty', 'MB']) {
        expect(t.search(q).text, isNot(contains(id)), reason: q);
      }
      expect(t.search('Kitchen').text, contains('box kit: [image: Kitchen]"'));
      expect(t.search('plan.pdf').text, contains('box file: [file: plan.pdf]"'));
    });
  });

  group('search', () {
    List<Map<String, Object?>> results(NotedTools t, String q) =>
        (jsonDecode(t.search(q).text)['results'] as List).cast<Map<String, Object?>>();

    test('finds text and titles on Open pages only', () {
      final ids = results(tools, 'zebra').map((r) => r['id']).toSet();
      expect(ids, {Ids.public, Ids.publicChild, Ids.legacyPage, Ids.binderPage});
      expect(results(tools, 'giraffe'), isEmpty, reason: 'a Privileged page without a grant');
      expect(results(tools, 'kestrel'), isEmpty);
      expect(results(tools, 'diary'), isEmpty, reason: 'Guarded titles are not searched');
      expect(results(tools, 'vault'), isEmpty, reason: 'locked binders are invisible');
    });

    test('a grant adds the Privileged pages it names', () {
      final t = NotedTools(library, granted: {Ids.priv, Ids.privBinderPage});
      expect(results(t, 'giraffe').map((r) => r['id']), [Ids.priv]);
      expect(results(t, 'taxes').map((r) => r['id']), [Ids.privBinderPage]);
    });

    test('placeholders are searched, never the data behind them; encrypted boxes not at all', () {
      expect(results(tools, secret), isEmpty);
      expect(results(tools, 'unsupported').map((r) => r['id']), [Ids.public]);
      expect(results(tools, 'encrypted'), isEmpty);
    });

    test('a blank query is an error', () {
      expect(tools.search('  ').isError, isTrue);
    });

    group('takes at most 32 words and phrases and 1,000 characters:', () {
      late int decoded;
      late NotedTools counted;
      setUp(() {
        decoded = 0;
        counted = NotedTools(
          library,
          decode: (raw) {
            decoded++;
            return raw.decode();
          },
        );
      });

      String words(int n) => [for (var i = 0; i < n; i++) 'okapi$i'].join(' ');
      final phrases = [for (var i = 0; i < 32; i++) '"red okapi$i"'].join(' ');

      for (final (name, query) in [
        ('32 words', words(32)),
        ('32 phrases', phrases),
        ('a word given 40 times', 'zebra ' * 40),
        ('32 words, each again in quotes', '${words(32)} ${[for (var i = 0; i < 32; i++) '"Okapi$i"'].join(' ')}'),
        ('1,000 characters', 'zebra'.padRight(1000)),
      ]) {
        test('$name are searched for', () {
          final out = counted.search(query);
          expect(out.isError, isFalse);
          expect((jsonDecode(out.text) as Map<String, Object?>)['query'], query);
          expect(decoded, greaterThan(0));
        });
      }

      for (final (name, query) in [
        ('33 words', words(33)),
        ('32 words and another in quotes', '${words(32)} "zebra"'),
        ('32 phrases and a word', '$phrases okapi'),
        ('1,001 characters', 'zebra'.padRight(1001)),
        ('1,001 spaces', ' ' * 1001),
      ]) {
        test('$name are refused with the limit, without the query and before a page is searched', () {
          expect(counted.search(query), (text: 'A search takes at most 32 words and phrases, and 1,000 characters.', isError: true));
          expect(decoded, 0);
        });
      }

      test('the tool says so', () {
        expect(NotedMcpServer.searchTool.description, contains(NotedTools.searchLimitText));
      });

      test('a query is parsed in one place, and a search uses that', () {
        final parses = [
          for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
            for (final _ in 'SearchQuery.parse('.allMatches(f.readAsStringSync())) f.uri.pathSegments.last,
        ];
        expect(parses, ['tools.dart']);
        final (parsed, refusal) = NotedTools.parseSearch('zebra');
        expect(refusal, isNull);
        expect(counted.searchParsed('nothingatall', parsed!).text, contains(Ids.public));
      });
    });
  });

  // A box sealed by the encrypted box module's format (design N10). The
  // server holds no key: whatever it outputs can't hold the plaintext, and
  // must hold neither the ciphertext nor anything searchable.
  group('a sealed encrypted box on an Open page', () {
    late Directory sealedRoot;
    late NotedTools sealedTools;
    late Map<String, Object?> fixture;
    const pageId = 'a0000000000000ef';

    setUpAll(() async {
      fixture = (jsonDecode(File('test/fixtures/encrypted_box.json').readAsStringSync()) as Map).cast<String, Object?>();
      sealedRoot = Directory.systemTemp.createTempSync('noted_mcp_sealed');
      final data = writeFixture(sealedRoot);
      final sealed = box('sealed', 'noted.encrypted', fixture['data'], const Bounds(40, 40, 360, 120), snapshot: 'Encrypted box');
      File('${data.path}/pages/$pageId.canvas').writeAsStringSync(
        writePage(page(pageId, 'Sealed page', ai: 'open', nodes: [sealed, box('beside', 'noted.note', simpleNote('zebra beside'), const Bounds(40, 300, 200, 40))])),
      );
      sealedTools = NotedTools(await NotedLibrary.load(data));
    });
    tearDownAll(() => sealedRoot.deleteSync(recursive: true));

    test('read_page, read_box and search show a placeholder and nothing of the box', () {
      final body = ((fixture['data']! as Map)['body']! as Map)['c']! as String;
      final wrap = ((fixture['data']! as Map)['wrap']! as Map)['c']! as String;
      final marker = fixture['marker']! as String;
      List<Object?> results(String q) => jsonDecode(sealedTools.search(q).text)['results'] as List;
      // A search output repeats its query, so only its results are checked.
      final outputs = <String>[
        sealedTools.readPage(pageId).text,
        sealedTools.readBox('sealed').text,
        for (final q in [marker, 'encrypted', body.substring(10, 30), wrap.substring(10, 30), 'zebra'])
          jsonEncode(results(q)),
      ];
      expect(sealedTools.readBox('sealed').text, '**encrypted** · box `sealed`\n\n[encrypted box]');
      for (final o in outputs) {
        expect(o, isNot(contains(marker)));
        expect(o, isNot(contains(body.substring(10, 30))));
        expect(o, isNot(contains(wrap.substring(10, 30))));
      }
      expect(results('encrypted'), isEmpty);
      expect(results(body.substring(10, 30)), isEmpty);
      final zebra = results('zebra').cast<Map<String, Object?>>().where((r) => r['id'] == pageId).single;
      expect((zebra['matches']! as List).single, contains('beside'));
    });
  });

  test('hidden pages are absent from every output', () {
    final outputs = <String>[
      tools.listPages().text,
      for (final q in ['zebra', 'hidden', 'diary', 'child', 'binder', 'secret', 'plain', 'okapi', 'vault', 'legacy'])
        tools.search(q).text,
      for (final p in tools.visible) tools.readPage(p.id).text,
      for (final p in tools.visible)
        for (final n in p.page.nodes) tools.readBox(n.id).text,
    ];
    for (final text in outputs) {
      for (final id in [...guardedIds, ...privilegedIds]) {
        expect(text, isNot(contains(id)), reason: 'id $id in:\n$text');
      }
      for (final title in guardedTitles) {
        expect(text, isNot(contains(title)), reason: 'title "$title" in:\n$text');
      }
      expect(text, isNot(contains(secret)));
    }
  });

  test('a library without settings or binders reads the default pages folder only', () async {
    final empty = Directory.systemTemp.createTempSync('noted_mcp_empty');
    addTearDown(() => empty.deleteSync(recursive: true));
    final lib = await NotedLibrary.load(empty);
    expect(lib.pages, isEmpty);
    expect(empty.listSync(), isEmpty, reason: 'reading never creates anything');
  });

  group('files that are not downloaded', () {
    late Directory dataDir;
    String pagesPath(String name) => '${dataDir.path}/pages/$name';

    setUp(() {
      dataDir = writeFixture(Directory.systemTemp.createTempSync('noted_mcp_stub')..createSync());
      addTearDown(() => dataDir.parent.deleteSync(recursive: true));
    });

    test('a stub counts for its name\'s ids, so the page is ambiguous', () async {
      File(pagesPath('.${Ids.public}-LAPTOP.canvas.icloud')).writeAsStringSync('');
      final lib = await NotedLibrary.load(dataDir);
      expect(lib.ambiguous, contains(Ids.public));
      expect(lib.allAmbiguous, isFalse);
      // The stub is not a page: the page itself is still read.
      expect(lib.pages.map((p) => p.id), contains(Ids.public));
    });

    test('a stub whose name carries no id may be any page', () async {
      File(pagesPath('.notes.canvas.icloud')).writeAsStringSync('');
      expect((await NotedLibrary.load(dataDir)).allAmbiguous, isTrue);
    });

    test('a stub beside its file is the file: nothing extra counts', () async {
      File(pagesPath('.${Ids.public}.canvas.icloud')).writeAsStringSync('');
      final lib = await NotedLibrary.load(dataDir);
      expect(lib.ambiguous, isNot(contains(Ids.public)));
      expect(lib.allAmbiguous, isFalse);
    });

    test('a page whose stub stands alone is not given out and counts for its id', () async {
      File(pagesPath('${Ids.public}.canvas')).renameSync(pagesPath('.${Ids.public}.canvas.icloud'));
      File(pagesPath('${Ids.public}-DESK.canvas')).writeAsStringSync('not a page');
      final lib = await NotedLibrary.load(dataDir);
      expect(lib.pages.map((p) => p.id), isNot(contains(Ids.public)));
      expect(lib.ambiguous, contains(Ids.public));
    });

    test('with the check failing closed, no page file is read and the library is ambiguous', () async {
      debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
      debugResetDataless();
      addTearDown(() {
        debugDatalessAbi = null;
        debugResetDataless();
      });
      final lib = await NotedLibrary.load(dataDir);
      expect(lib.pages, isEmpty);
    }, skip: Platform.isMacOS ? 'a real lstat exists: nothing fails closed' : null);

    test('the re-check of a recorded source never reads a file that is not downloaded', () async {
      final file = File(pagesPath('${Ids.public}.canvas'));
      final identity = await LockIdentity.of(dataDir);
      expect(await NotedLibrary.readSource(identity, file.path), isNotNull);
      debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
      debugResetDataless();
      addTearDown(() {
        debugDatalessAbi = null;
        debugResetDataless();
      });
      // Every existing file counts as not downloaded: nothing is read.
      expect(await NotedLibrary.readSource(identity, file.path), isNull);
      // A file that does not exist stays null too, as readBytes says.
      expect(await NotedLibrary.readSource(identity, pagesPath('nope.canvas')), isNull);
    }, skip: Platform.isMacOS ? 'a real lstat exists: nothing fails closed' : null);
  });
}
