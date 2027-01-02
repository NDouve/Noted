// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The pages of the guide, in the order of the page list, and the Try step of
// each. A page is its sentences, one live example and its Try line.
//
// Heights are the ones the editor measures: a page that stored others would be
// saved again on first view (getting_started_test.dart opens every page).

import 'dart:convert';

import 'package:noted_core/noted_core.dart';

import 'getting_started_boxes.dart';
import 'getting_started_steps.dart';

const String startPageId = '6e6f746564000001';
const String drawPageId = '6e6f746564000002';
const String findPageId = '6e6f746564000003';
const String subPageId = '6e6f746564000004';
const String notesPageId = '6e6f746564000005';
const String movePageId = '6e6f746564000006';
const String tablesPageId = '6e6f746564000007';
const String boxesPageId = '6e6f746564000008';
const String picturePageId = '6e6f746564000009';
const String filePageId = '6e6f74656400000a';
const String codePageId = '6e6f74656400000b';
const String textFilePageId = '6e6f74656400000c';
const String sheetPageId = '6e6f74656400000d';
const String flowPageId = '6e6f74656400000e';
const String planPageId = '6e6f74656400000f';
const String aroundPageId = '6e6f746564000010';
const String linksPageId = '6e6f746564000011';
const String templatesPageId = '6e6f746564000012';
const String encryptedPageId = '6e6f746564000013';
const String filesPageId = '6e6f746564000014';
const String syncPageId = '6e6f746564000015';
const String aiPageId = '6e6f746564000016';
const String exportPageId = '6e6f746564000017';

/// The key table on "Search".
const List<List<String>> sampleKeys = [
  ['Key', 'Does'],
  ['Ctrl+F', 'Find on this page'],
  ['Ctrl+Shift+F', 'Search all pages'],
  ['Ctrl+N', 'New page'],
];

/// The left edge of every box, and the room between two.
const double guideLeft = 40;
const double _top = 24;
const double _gap = 24;
const double _width = 600;

/// The time the recorded conflict was made.
final int conflictTime = DateTime.utc(2026).millisecondsSinceEpoch;

const String _meetAt10 = 'Meet at the north gate at 10:00.';
const String _meetAt11 = 'Meet at the north gate at 11:00.';

/// One page of the guide.
final class GuidePage {
  const GuidePage(
    this.id,
    this.title, {
    this.parentId,
    required this.sentences,
    required this.introHeight,
    required this.example,
    this.step,
    this.explainingOnly,
    this.assets = const {},
  });

  final String id;
  final String title;

  /// The divider it is under.
  final String? parentId;

  /// Two or three sentences.
  final List<String> sentences;

  /// The height of the note with the sentences and the Try line.
  final double introHeight;

  /// The live example's boxes, the first at [guideLeft] and `top`.
  final List<BoxRecord> Function(double top) example;

  /// The Try step; none on a page that is [explainingOnly].
  final TryStep? step;

  /// Why the page has no Try step, or null.
  final String? explainingOnly;

  /// The files its boxes hold, by their name in the page's assets folder.
  final Map<String, List<int>> assets;

  /// The id of the note with the sentences and the Try line.
  String get introId => 'b00000000000${id.substring(14)}00';

  /// The id of the example's first box.
  String get exampleId => 'b00000000000${id.substring(14)}01';

  List<BoxRecord> get boxes {
    final tryLine = step?.line;
    return [
      note(introId, Bounds(guideLeft, _top, _width, introHeight), [
        line(sentences.join(' ')),
        if (tryLine != null) noteParagraph([const NoteRun('Try: ', bold: true), NoteRun(tryLine)]),
      ]),
      ...example(_top + introHeight + _gap),
    ];
  }
}

String _box(int page, [int box = 1]) => 'b00000000000${page.toRadixString(16).padLeft(2, '0')}0$box';

Bounds _at(double top, double width, double height) => Bounds(guideLeft, top, width, height);

const String _ifTabs = 'Insert tab, if there are tabs';

/// Every page, a divider before the pages under it.
final List<GuidePage> guidePages = () {
  final picture = pictureBytes();
  final pictureRef = folderRef('hills.png', picture);
  final pdf = pdfBytes();
  final pdfRef = folderRef('packing-list.pdf', pdf);
  const shopping = 'apples\nbread\ncoffee\n';
  final text = utf8.encode(shopping);
  final textRef = folderRef('shopping.txt', text);

  return <GuidePage>[
    GuidePage(
      startPageId,
      'Start here',
      sentences: const [
        'A binder is a set of pages, a page is an open canvas, and everything on a page is a box.',
        'Each page of this guide has a live example, and most end with a line to try; '
            'Ctrl+Z undoes a change on a page (on a Mac, read Ctrl as Cmd).',
      ],
      introHeight: 104,
      example: (top) => [
        note(_box(1), _at(top, _width, 37), [linkLine('Next: ', 'Notes', notesPageId)]),
      ],
      step: const TryStep(
        'hold Ctrl and click the link to Notes below: that page opens.',
        actions: [FollowLink('Next: Notes')],
        expect: PageOpened(notesPageId),
      ),
    ),
    GuidePage(
      notesPageId,
      'Notes: type and format',
      sentences: const [
        'Click an empty spot and type to make a note.',
        'Bold, list and other buttons are on the Home tab, or in the toolbar while you type.',
      ],
      introHeight: 104,
      example: (top) => [
        note(_box(5), _at(top, 400, 87), [
          noteHeading(3, [const NoteRun('Shopping')]),
          noteParagraph([const NoteRun('Before '), const NoteRun('Friday', bold: true)]),
          line('Milk'),
        ]),
      ],
      step: TryStep(
        'click in the word Milk below, then press Bulleted list (Home tab, if there are tabs): '
        'a dot appears in front of it.',
        start: FromTyping(_box(5), 'Milk'),
        actions: const [RunCommand('noted.note.bulletedList')],
        expect: BlockAdded(_box(5), 'bulleted_list'),
      ),
    ),
    GuidePage(
      movePageId,
      'Move and size a box',
      parentId: notesPageId,
      sentences: const [
        'Point at a box and drag the grip above it to move it.',
        'Drag its left, right or bottom edge to size it; a note grows downwards as you type.',
      ],
      introHeight: 83,
      example: (top) => [
        note(_box(6), _at(top + 16, 240, 37), [line('Move me.')]),
      ],
      step: TryStep(
        'drag the grip above the note below to the right: the note moves with it.',
        actions: [DragGrip(_box(6), 200, 0)],
        expect: BoxMovedRight(_box(6)),
      ),
    ),
    GuidePage(
      tablesPageId,
      'Tables, equations and check lists',
      parentId: notesPageId,
      sentences: const [
        'A note can also hold a check list, an equation and a table.',
        'Check list is on the Home tab, Equation and Table on the Insert tab; without tabs, they '
            'show while you type in a note.',
      ],
      introHeight: 104,
      example: (top) => [
        note(_box(7), _at(top, 400, 112), [
          todo('Book the train', done: true),
          todo('Pack the tent'),
          equation('a^2 + b^2 = c^2'),
          line('Add a table here.'),
        ]),
      ],
      step: TryStep(
        'click in the last line below, then press Table (Insert tab, if there are tabs): '
        'a table appears.',
        start: FromTyping(_box(7), 'Add a table here.'),
        actions: const [RunCommand('noted.note.insertTable')],
        expect: BlockAdded(_box(7), 'table'),
      ),
    ),
    GuidePage(
      boxesPageId,
      'Boxes',
      sentences: const [
        'A note is one kind of box, and the pages under this one show others.',
        'New boxes come from the Insert tab, or from the toolbar while no note is being typed in.',
      ],
      introHeight: 83,
      example: (top) => [
        note(_box(8), _at(top, 300, 37), [line('This note is a box.')]),
      ],
      step: const TryStep(
        'click an empty spot well below this note and type Hello: a new note appears there.',
        actions: [TypeText('Hello', at: AtSpot(320, 360))],
        expect: BoxAdded('noted.note', holding: 'Hello'),
      ),
    ),
    GuidePage(
      drawPageId,
      'Drawing and ink',
      parentId: boxesPageId,
      sentences: const [
        'Draw with the Pen, on the Draw tab if there are tabs, and the strokes go into a drawing box.',
        'From a note, press Esc twice, then P for the pen or E for the eraser; Esc puts the tool away.',
      ],
      introHeight: 104,
      example: (top) => [drawing(_box(2, 2), _at(top, 320, 220))],
      step: const TryStep(
        'press Pen and draw a sun above the tree: the sun stays on the page.',
        actions: [RunCommand('noted.drawing.pen'), DrawCircle(290, 182, 15)],
        expect: StrokeAdded(),
      ),
    ),
    GuidePage(
      picturePageId,
      'Picture',
      parentId: boxesPageId,
      sentences: const [
        'A picture is a box of its own, and you drag an edge to size it.',
        'You can also drag a picture file onto the page.',
      ],
      introHeight: 104,
      example: (top) => [image(_box(9), _at(top, 240, 160), pictureRef, 'Two hills and a sun')],
      assets: {pictureRef.file!: picture},
      step: const TryStep(
        'press Image ($_ifTabs) and choose a picture: it appears on the page.',
        actions: [RunCommand('noted.image.insert')],
        expect: BoxAdded('noted.image'),
      ),
    ),
    GuidePage(
      filePageId,
      'Attached file',
      parentId: boxesPageId,
      sentences: const [
        'Any file can sit on a page, as a box that shows its name and size.',
        'Noted keeps its own copy of the file with the page.',
      ],
      introHeight: 104,
      example: (top) => [file(_box(10), _at(top, 320, 64), pdfRef)],
      assets: {pdfRef.file!: pdf},
      step: const TryStep(
        'press File in the toolbar ($_ifTabs) and choose any file: a box with its name appears.',
        actions: [RunCommand('noted.file.insert')],
        expect: BoxAdded('noted.file'),
      ),
    ),
    GuidePage(
      codePageId,
      'Code',
      parentId: boxesPageId,
      sentences: const [
        'A code block keeps text in a fixed-width letter, coloured for the language you pick.',
        'Its Copy button copies all of it.',
      ],
      introHeight: 83,
      example: (top) => [
        code(_box(11), _at(top, 480, 140), 'python', 'for day in ["Fri", "Sat", "Sun"]:\n    print(day)'),
      ],
      step: const TryStep(
        'press Code block ($_ifTabs): an empty code block appears.',
        actions: [RunCommand('noted.code.insert')],
        expect: BoxAdded('noted.code'),
      ),
    ),
    GuidePage(
      textFilePageId,
      'Text file',
      parentId: boxesPageId,
      sentences: const [
        'A text file box edits a plain text file that is kept with the page.',
        'Ctrl+S saves what you typed into the file.',
      ],
      introHeight: 104,
      example: (top) => [textFile(_box(12), _at(top, 480, 200), textRef, shopping)],
      assets: {textRef.file!: text},
      step: const TryStep(
        'press New text file ($_ifTabs): a box with an empty text file appears.',
        actions: [RunCommand('noted.textfile.new')],
        expect: BoxAdded('noted.textfile', holding: 'untitled.txt'),
      ),
    ),
    GuidePage(
      sheetPageId,
      'Sheet',
      parentId: boxesPageId,
      sentences: const [
        'A Sheet box is a small spreadsheet that works out formulas.',
        'It can be exported as CSV or as an Excel file.',
      ],
      introHeight: 83,
      example: (top) => [
        sheet(_box(13), _at(top, 480, 200), [
          ['Item', 'Cost'],
          ['Tent', 80],
          ['Stove'],
          [
            'Total',
            {'f': '=SUM(B2:B3)'},
          ],
        ]),
      ],
      step: TryStep(
        'click the empty cell beside Stove, type 50 and press Enter: the total becomes 130.',
        actions: [TypeText('50', at: AtCell(_box(13), 1, 2), enter: true)],
        expect: CellTyped(_box(13), 1, 2, 50, totalRow: 3, total: 130),
      ),
    ),
    GuidePage(
      flowPageId,
      'Flow',
      parentId: boxesPageId,
      sentences: const [
        'A Flow box holds steps and the links between them.',
        'The same steps can show as a timeline, a flowchart, an org chart or a roadmap.',
      ],
      introHeight: 104,
      example: (top) => [
        flow(_box(14), _at(top, 660, 220), {
          'view': 'flow',
          'layout': 'auto',
          'statuses': [
            {'id': 'todo', 'label': 'Not started', 'order': 'a'},
            {'id': 'done', 'label': 'Done', 'done': true, 'order': 'd'},
          ],
          'items': [
            {'id': 'i1', 'title': 'Pack', 'status': 'done', 'order': 'a'},
            {'id': 'i2', 'title': 'Drive', 'status': 'todo', 'order': 'b'},
            {'id': 'i3', 'title': 'Camp', 'status': 'todo', 'order': 'c'},
          ],
          'links': [
            {'id': 'l1', 'from': 'i1', 'to': 'i2', 'kind': 'leads'},
            {'id': 'l2', 'from': 'i2', 'to': 'i3', 'kind': 'leads'},
          ],
        }),
      ],
      step: TryStep(
        'press the Timeline icon at the top of the box (point at an icon to see its name): the same '
        'steps show as a list.',
        actions: const [Press('flow-view-timeline')],
        expect: FlowShows(_box(14), 'timeline', ['Pack', 'Drive', 'Camp']),
      ),
    ),
    GuidePage(
      planPageId,
      'Plan',
      parentId: boxesPageId,
      sentences: const [
        'A Plan box holds a floor plan: walls, doors, windows and room names.',
        'Its drawing tools show while you edit it.',
      ],
      introHeight: 83,
      example: (top) => [
        plan(_box(15), _at(top, 480, 320), {
          'v': 1,
          'units': 'metric',
          'scaled': true,
          'walls': [
            {
              'id': 'w1',
              'a': [0, 0],
              'b': [4, 0],
            },
            {
              'id': 'w2',
              'a': [4, 0],
              'b': [4, 3],
            },
            {
              'id': 'w3',
              'a': [4, 3],
              'b': [0, 3],
            },
            {
              'id': 'w4',
              'a': [0, 3],
              'b': [0, 0],
            },
          ],
          'openings': [
            {'id': 'd1', 'kind': 'door', 'wall': 'w3', 'offset': 1, 'width': 0.9, 'hinge': 'a', 'swing': 'right'},
            {'id': 'n1', 'kind': 'window', 'wall': 'w1', 'offset': 1.4, 'width': 1.2},
          ],
          'rooms': [
            {
              'id': 'r1',
              'name': 'Study',
              'face': ['w1', 'w2', 'w3', 'w4'],
              'at': [2, 1.5],
            },
          ],
        }),
      ],
      step: TryStep(
        'press Edit plan on the plan: it fills the page, with the tools to draw.',
        actions: const [Press('plan-edit')],
        expect: InFocusView(_box(15)),
      ),
    ),
    GuidePage(
      aroundPageId,
      'Finding your way',
      sentences: const [
        'The page list holds every page of a binder.',
        'The pages under this one show links, search, subpages and templates.',
        'To remove this guide, choose Remove from sidebar in its Binder options menu; its folder stays '
            'on disk until you delete it.',
      ],
      introHeight: 104,
      example: (top) => [
        note(_box(16), _at(top, 300, 87), [
          linkLine('', 'Links between pages', linksPageId),
          linkLine('', 'Search', findPageId),
          linkLine('', 'Templates', templatesPageId),
        ]),
      ],
      step: const TryStep(
        'hold Ctrl and click Search below: that page opens.',
        actions: [FollowLink('Search')],
        expect: PageOpened(findPageId),
      ),
    ),
    GuidePage(
      linksPageId,
      'Links between pages',
      parentId: aroundPageId,
      sentences: const [
        'In a note, Ctrl+K links to a page, a box or a web address.',
        'Hold Ctrl and click a link to follow it.',
      ],
      introHeight: 83,
      example: (top) => [
        note(_box(17), _at(top, 400, 37), [linkLine('The hills are on the ', 'Picture', picturePageId, ' page.')]),
      ],
      step: const TryStep(
        'hold Ctrl and click the word Picture below: the Picture page opens.',
        actions: [FollowLink('Picture')],
        expect: PageOpened(picturePageId),
      ),
    ),
    GuidePage(
      findPageId,
      'Search',
      parentId: aroundPageId,
      sentences: const [
        'Search all pages with Ctrl+Shift+F, or find words on the open page with Ctrl+F.',
        'The keys are in this table.',
      ],
      introHeight: 83,
      example: (top) => [
        note(_box(3), _at(top, 400, 204), [table(sampleKeys)]),
      ],
      step: const TryStep(
        'press Search all pages (the magnifier) and type hills: the Picture page is listed.',
        actions: [RunCommand('app.search'), TypeText('hills')],
        expect: SearchLists(picturePageId),
      ),
    ),
    GuidePage(
      subPageId,
      'Pages, subpages and dividers',
      parentId: aroundPageId,
      sentences: const [
        'Ctrl+N makes a new page.',
        'A page with subpages is called a divider, and it is still an ordinary page.',
      ],
      introHeight: 83,
      example: (top) => [
        note(_box(4), _at(top, 400, 37), [linkLine('This page is under ', 'Finding your way', aroundPageId, '.')]),
      ],
      step: const TryStep(
        'choose File, Page, New subpage: a new page appears under this one in the list.',
        actions: [RunCommand('app.page.newSubpage', menu: 'File', submenu: 'Page')],
        expect: SubpageAdded(subPageId),
      ),
    ),
    GuidePage(
      templatesPageId,
      'Templates',
      parentId: aroundPageId,
      sentences: const [
        'A template is a saved page that new pages start from.',
        'File, Page, Save as template… keeps the open page, and a Development tracker comes with Noted.',
      ],
      introHeight: 104,
      example: (top) => [
        note(_box(18), _at(top, 400, 97), [
          noteHeading(3, [const NoteRun('Weekly notes')]),
          bullet('What was done'),
          bullet('What is next'),
        ]),
      ],
      step: const TryStep(
        'choose File, New page from template…, then Development tracker: a page with a tracker opens.',
        actions: [
          RunCommand('app.page.newFromTemplate', menu: 'File'),
          Press('template-builtin-builtin-development-tracker'),
        ],
        expect: NewPageWith('noted.flow'),
      ),
    ),
    GuidePage(
      encryptedPageId,
      'Encrypted box',
      sentences: const [
        'What is in an encrypted box is saved only in encrypted form, and search and AI apps '
            'can\'t read it.',
        'You open it with its passphrase, unless you let a device remember it, and a forgotten '
            'passphrase can\'t be recovered.',
      ],
      introHeight: 125,
      example: (top) => [
        note(_box(19), _at(top, 400, 58), [
          line('This is an ordinary note. Door codes are the kind of thing an encrypted box is for.'),
        ]),
      ],
      step: const TryStep(
        'press Encrypted box ($_ifTabs) and type a new passphrase twice, then press OK: '
        'an encrypted box appears.',
        actions: [
          RunCommand('noted.encrypted.insert'),
          TypeText('correct horse battery', at: InField('enc-passphrase')),
          TypeText('correct horse battery', at: InField('enc-passphrase-confirm')),
          Press('enc-ok'),
        ],
        expect: BoxAdded('noted.encrypted'),
      ),
    ),
    GuidePage(
      filesPageId,
      'Files and backups',
      sentences: const [
        'A binder is an ordinary folder, with one .canvas file for each page (named by an id, not by '
            'its title) and a folder of attached files beside a page that has them.',
        'Back it up by copying the whole folder; a .zip, to share or to keep the pages and files, '
            'leaves out the inbox.',
        'Pages outside a binder need a backup of their own.',
      ],
      introHeight: 146,
      example: (top) => [
        code(
          _box(20),
          _at(top, 480, 140),
          'plain',
          'Getting started/\n'
              '  $binderFileName\n'
              '  $picturePageId.canvas\n'
              '  $picturePageId.assets/',
        ),
      ],
      step: const TryStep(
        'choose File, Save binder as .zip… and pick a place: one file holds this binder\'s '
        'pages and files.',
        actions: [RunCommand('app.binder.saveZip', menu: 'File')],
        expect: ZipSaved(),
      ),
    ),
    GuidePage(
      syncPageId,
      'Sync and conflicts',
      parentId: filesPageId,
      sentences: const [
        'To use a binder on two computers, keep its folder in one that your cloud storage syncs; '
            'Noted has no server of its own.',
        'If both change the same note and Noted can\'t combine the changes, it keeps both versions '
            'until you choose, as on the note below.',
        'The window that opens shows the two; Silence closes it for now.',
      ],
      introHeight: 125,
      example: (top) => [
        conflicted(
          note(_box(21), _at(top, 400, 37), [line(_meetAt10)], device: 'Laptop', at: conflictTime),
          otherVersion(note(_box(21), _at(top, 400, 37), [line(_meetAt11)], device: 'Desktop', at: conflictTime)),
          device: 'Desktop',
          at: conflictTime,
        ),
      ],
      step: TryStep(
        'press ! Conflict on the note below, then Keep this version: the mark goes away.',
        start: const FromClosedWindow('issues-silence'),
        actions: [Press('issue-chip-${_box(21)}'), const Press('conflict-keep-mine')],
        expect: ConflictSettled(_box(21), _meetAt10),
      ),
    ),
    GuidePage(
      exportPageId,
      'Export and import',
      parentId: filesPageId,
      sentences: const [
        'File, Export… saves the selected box as a file: a note as plain text, Markdown, a web page, '
            'a picture or a PDF.',
        'Import, on the Insert tab if there are tabs, brings in documents and pictures, such as Word, '
            'Excel, CSV, Markdown and PDF files.',
      ],
      introHeight: 125,
      example: (top) => [
        note(_box(23), _at(top, 400, 37), [line('Pack list: tent, stove, map.')]),
      ],
      step: TryStep(
        'click in the note below, then choose File, Export…, press Export and pick a place: the note is '
        'saved as a text file.',
        start: FromTyping(_box(23), 'Pack list'),
        actions: const [
          RunCommand('canvas.exportBox', menu: 'File'),
          Press('export-ok'),
        ],
        expect: const BoxExported('Pack list: tent, stove, map.'),
      ),
    ),
    GuidePage(
      aiPageId,
      'Connecting an AI',
      sentences: const [
        'A page is Guarded unless you or its binder say otherwise: an AI app then sees nothing of it, '
            'except an AI box whose own code you gave it.',
        'An app you connect (Settings, Connect an AI) reads only what you open to it or give it a code '
            'for, writes only where you allow it, such as in that AI box, and never reads what is in an '
            'encrypted box.',
      ],
      introHeight: 100,
      example: (top) => [
        aiBox(_box(22), _at(top, 480, 65), [line('This is an AI box. No code has been made for it.')]),
      ],
      explainingOnly: 'needs an AI app and a code that only the user can make',
    ),
  ];
}();
