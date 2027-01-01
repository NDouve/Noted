# Noted file formats

This document describes the files Noted writes for pages, binders and
attachments, as the code writes and reads them today. It is a description of
behaviour, not a design: where it and the code differ, correct it; where it and
a decision differ, the maintainer decides (0132).

It covers page files (`<page id>.canvas`), binder files (`noted-binder.json`),
attachment files (`<page id>.assets/`) and the way a sync client's conflict
copies of page files are recognised and merged. Recovery entries are covered only in section 11,
and the change-request queue in section 12.
It does not cover template files (`.notedtemplate`), `settings.json`
or the files the AI integration keeps. Only two fields of `binders.json` are covered (section 9).

Source: `packages/noted_core` (`model/page.dart`, `format/page_format.dart`,
`attachments/attachments.dart`, `binder/binder.dart`, `binder/binder_store.dart`,
`merge/conflict_copy.dart`, `format/conflict_names.dart`, `storage/page_store.dart`) and
`packages/boxes/attachments` (`attachment_ref.dart`).

## Contents

1. Principles
2. Page file
3. The `noted` page header
4. Nodes and box records
5. Attachments
6. Binder file
7. Conflict copies
8. Compatibility rules
9. The binder list (`binders.json`)
10. Template files
11. Recovery entries
12. Change-request queue files

## 1. Principles

- Page and binder files are UTF-8 JSON; attachment files are raw bytes. One leading byte order mark is accepted
  when reading. New files are written without one; a page file that starts with one keeps
  it when it is saved. Line endings written are `\n`; readers must
  accept `\r\n` as ordinary JSON whitespace (a sync client or editor may
  have changed them).
- In the structures the core owns (the page's top level, nodes, the page
  header, a box's `noted` object and the binder file), Noted keeps every
  value it does not need to change as the exact text it read and writes it
  back unchanged, including unknown fields. A node, header or binder file
  that Noted changes is rewritten compactly. The `data` and `text` of a box
  whose type the app cannot run pass through byte for byte; for a box it can
  run, the box's module re-encodes `data` (section 8).
- Ids (page ids, box ids, revisions) are random 64-bit values written as 16
  lowercase hex digits. Readers must treat them as opaque strings.
- Times are integers: milliseconds since the Unix epoch.

## 2. Page file

A page is one file, `<page id>.canvas`, in a storage folder. It is a JSON
Canvas 1.0 document with one extra top-level field, `noted`.

JSON Canvas fields used:

| Level | Field | Use |
|---|---|---|
| top | `nodes` | Array of nodes, first is bottom-most (JSON Canvas z-order). |
| top | `edges` | Written as `[]` for a new page. Noted does not create or edit edges; an existing array is kept as read. |
| node | `id` | String, unique on the page. |
| node | `type` | Noted writes `"text"` for every box it creates. Nodes of any type (`file`, `link`, `group`) may be present; see "Foreign nodes". |
| node | `x`, `y`, `width`, `height` | Integers (rounded when written). |
| node | `text` | For a Noted box: the read-only snapshot (section 4). |

Not used by Noted: `color`, `label`, edge fields, node `file`/`url`/`subpath`
fields on its own boxes. They are kept untouched on nodes Noted does not own.

Layout as written: two-space indent, one top-level key per line, each node
on its own line (four-space indent), the `noted` header on one line. Nodes
that Noted writes are one line; nodes it keeps verbatim keep the layout they
were read with. Top-level keys keep their order; a missing `nodes` is added
first and a missing `noted` last. A page file with a field twice is not
valid (section 8).

```json
{
  "nodes": [
    {"id":"a41f0c9e22b7d035","type":"text","x":40,"y":40,"width":320,"height":120,"text":"Shopping list\n- milk","noted":{"type":"noted.note","v":1,"rev":"5c0d9e11a3f2b4c8","data":{"document":{"type":"page","children":["..."]}},"device":"DESK-1","at":1793700000000}}
  ],
  "edges": [],
  "noted": {"format":1,"pageId":"7b3e55d0a91c4f26","parentId":null,"title":"Groceries","order":0}
}
```

A new empty page is `nodes: []`, `edges: []` and the header.

If two nodes have the same `id`, the first keeps it; later ones are kept but
treated as foreign nodes with a synthetic id that is never written.

## 3. The `noted` page header

The top-level `noted` object. Required to be readable: `format` (integer) and
`pageId` (string). Everything else is optional on read.

| Field | Type | Meaning |
|---|---|---|
| `format` | integer | Page format version. Currently `1`. |
| `pageId` | string | The page's id. New files are named `<pageId>.canvas`, but readers must not rely on the name: it is not checked against `pageId`. |
| `parentId` | string or null | The parent page's id; `null` for a top-level page. |
| `title` | string | Page title; `""` if absent. |
| `order` | integer | Position among siblings, ascending; `0` if absent. |
| `background` | string | `"dots"`, `"graph"` or `"ruled"`. Absent means plain. A missing value, a non-string or an unknown name reads as plain; the stored value is kept as written until the user picks a background. Choosing plain removes the key. |
| `layout` | string | `"managed"` turns on the managed layout (section 4.1.3). Absent or any other value is freeform; other values are kept as written. Every build that knows it honours it, the phone included. |
| `attachments` | string | `"folder"` or `"embedded"`: where this page stores images and files (section 5). Absent or unknown means follow the parent page, then the binder, then `"folder"`. |
| `boxTypes` | object | `{"<type id>": true\|false}`. `false` means the box type is not allowed on this page: its boxes are shown from their snapshot, read-only, and nothing is deleted. Absent types inherit; non-boolean values read as absent and are kept as written. |
| `ai` | string | Per-page AI access setting (`"open"`, `"privileged"`, `"guarded"`; the older `"page"`, `"off"` and `"box"` are still read). |

Header fields beyond these are kept in file order and written back unchanged.

```json
{"format":1,"pageId":"7b3e55d0a91c4f26","parentId":"0c2f8a6d31e94b57","title":"Week 12","order":3,"background":"dots","attachments":"embedded","boxTypes":{"noted.drawing":false}}
```

## 4. Nodes and box records

### 4.1 Noted boxes

A node is a Noted box when it has numeric `x`, `y`, `width`, `height`, a
string `id`, and a `noted` object with a string `type` and an integer `v`.
Anything else is a foreign node (4.4).

The box's `noted` object:

| Field | Type | Meaning |
|---|---|---|
| `type` | string | Box type id, for example `noted.note`, `noted.drawing`, `noted.image`, `noted.file`, `noted.ai`, `noted.flow`. |
| `v` | integer | Version of the type's data schema this box was saved with. |
| `rev` | string | The content revision (a fresh id on every content write). |
| `baseRev` | string | The `rev` this content was edited from. Absent on a new box. |
| `data` | any JSON | The box type's own data. The core never reads inside it; it is kept as raw text. |
| `device` | string | Computer name that last wrote the content. |
| `at` | integer | When the content was last written. |
| `fixedHeight` | `true` | The user set the box height; a box that normally grows with content scrolls instead. Absent means false. |
| `conflicts` | array | Other versions recorded by a merge (section 7.3). |
| `landed` | object | Marker left by a merge (section 7.4). |
| `layout` | object | The managed layout's place for the box (section 4.1.3). Absent means the box is held. |
| `label` | string | The box label: `"digest"`, `"source"` or `"snapshot"`. An unknown value shows no label and is kept as written until the user picks one. Absent: no label. |
| `seal` | object | The box is sealed (below). |

`seal` is `{"box", "rev", "at", "by", "source"?, "from"?, "to"?, "reason"?,
"rollover"?, "after"?}`: `box` is the sealed box's own id, `rev` the content
revision sealed, `at` when (ms), `by` `"steward"` or `"user"`, `source`
`{"page", "box", "title"?}` the live box it was copied from (its `box` never
equals `seal.box`), `from` and `to` the period covered (ms), `reason` why, and
`rollover` (16 hex) and `after` (16 hex or null) the resume keys of the
rollover that made it. Every key reads as optional and the value is kept byte
for byte, unknown keys included. A box record is sealed when it has a `seal`
whose `box` is absent, unreadable or the record's own `id`; a `seal` of any
other shape seals too. A record whose `seal.box` names another id (a copy
under a new id) is not sealed and shows only its label. No writer changes a
sealed box's record other than its geometry, `layout`, `fixedHeight`, `conflicts` and
`landed`: not its content, `settings`, `label` or `seal`. Codes, owner and
steward levels in a sealed box's `settings` grant nothing. A `rev` other than
`seal.rev` (an older build's edit) shows as "changed after sealing", and the
box stays read-only. In a merge the seal is kept if either side has it, and a
sealed box is never merged by its type: the version whose `rev` equals its
`seal.rev` is kept and the other recorded in `conflicts` (7.2). A copy of a
box (Place both, a template) drops `seal` and keeps `label`; Save a copy
elsewhere keeps both. Older builds keep both fields but don't enforce the
seal.

Writing a box's content sets `v`, `rev`, `data` and the `text` snapshot, sets
`baseRev` to the previous `rev` (removing it when there was none), and sets
`device` and `at`; a stamp that is not known is removed, so the header never
describes older content. Moving or resizing a box changes `x`, `y`, `width`
or `height` only; `rev` is unchanged.

Fields Noted does not know, at either the node level or inside `noted`, are
kept in place. The order of keys is not significant; a new box is written in
the order `type`, `v`, `rev`, `data`, `device`, `at`, and a `baseRev` added
later is appended.

```json
{"id":"e19b7a40c5d83f62","type":"text","x":420,"y":60,"width":300,"height":200,
 "text":"[image: A whiteboard]",
 "noted":{"type":"noted.image","v":1,"rev":"9d1c20b7e4a85f33",
          "data":{"image":{"name":"board.png","size":48213,"hash":"9f86d081884c7d65...","file":"9f86d081884c7d65....png"},"width":1200,"height":800,"alt":"A whiteboard"},
          "device":"LAPTOP-2","at":1793700123456,"baseRev":"31ac5be90d27c648","fixedHeight":true}}
```

(Wrapped here for reading; the file holds each node on one line.)

A flow box (`noted.flow`, `v` 1) holds
`{"view", "zoom", "statuses", "groups", "items", "links", "settings"?, "layout"?, "direction"?}`:
`view` is `timeline`, `flow`, `org` or `roadmap` (a build that doesn't know a
value shows the timeline and keeps it); `settings` is the box's settings
object (4.1.1), at the top level; statuses
`{id, label, color?, done?, order}`, groups (lanes) `{id, name, order}`, items
`{id, title, notes?, status, owner?, start?, end?, progress?, parent?, group?,
color?, shape?, order, pos?, pin?}` and links `{id, from, to, kind, label?}`. Dates
are `yyyy-mm-dd` with `end` inclusive; `order` is a fractional base-36 key;
colours are `#AARRGGBB`. Unknown keys and values at every level are kept. The
data is written in a canonical order, so a box written by this version reads
back to the same bytes.

`layout` is `auto` or `manual` (absent reads as `manual`): in Auto the Flowchart is placed by Noted and `pos` is ignored; in Manual it is drawn from `pos`. `direction` is `lr`, `tb` or `auto` (absent reads as `auto`). `pin: true` on an item (Manual only) keeps it where it is when the Flowchart is arranged. All three are presentation fields: on a merge this side wins, with no conflict. Both new keys are additive and `v` stays 1. A `.noted-flow.json` export always writes `layout` and `direction`; importing a file with no `layout` gives a Manual box.

A flow box can be a development tracker. All of this is additive: the data
version stays 1, and an older build keeps every key below (as an unknown key
at the item or top level, after the known keys, in stored order).

- Top-level `tracker`: `{"v": 1, "applied": [{"id", "at"}]}`. Its presence makes
  the box a tracker; a newer `v` (or one that can't be read) makes the
  structure read-only. `applied` lists the proposals applied to this box (the
  `trackerProposals` of the binder file, below) with the approval time `at`
  (milliseconds since the epoch). An entry leaves it only through Undo. On a
  merge it is merged three-way as a set by `id` (an entry the base held and a
  side lacks stays removed, even when the other side changed its `at`; an
  addition on either side is kept; the later `at` wins when both sides hold
  it). A mark with a newer or unreadable `v`, or an `applied` that is no list,
  merges as one value. A copy of the box keeps `applied` as it is.
- Top-level `review`: `{"at", "by", "text"}`, the last review written. On a
  merge the later `at` wins, with no conflict.
- Items carry, besides the fields above: `kind` (`inbox`, `triage` or
  `phase`), a phase's `state` (`active`, `later` or `done`), `exit` (the exit
  line, plain text), `exitConfirmed` (the 16-hex SHA-256 prefix of the exit text
  the user confirmed: the line counts as confirmed only while it equals the
  hash of the current `exit`), `cap` (whole number, 10 when absent), `type`
  (`feature`, `bug`, `cleanup` or `flake`), `priority` (`p0`, `p1` or `p2`),
  `suggestedPhase` (a phase id) and, on a brief, `brief`
  (`{"goal"?, "outcome"?, "exit"?, "size"?: "S"|"M"|"L", "decision"?:
  "open"|"now"|"later"|"cut"}`; its children are its ideas). All are
  content fields: different changes on two sides conflict.
- A tracker's statuses are Not started, In progress, Blocked, Done (`done`) and
  Cut (`done`); closed means a done status. "Later" and "Done" are views over
  phases in those states, not items.
- A merge whose result has more than one Active phase is a conflict, unless a
  side already had more than one.

A flow box exports to a `.noted-flow.json` file,
`{"format": "noted-flow", "v": 1, "data": <the box's data>}`. Importing one
makes a flow box with the same data; a newer `v`, invalid data or data over a
flow's limits is refused.

### 4.1.1 Box settings

Note boxes (`noted.note`) and AI boxes (`noted.ai`) may hold a `settings`
object in their `data`, beside `document`; flow boxes (`noted.flow`) at the
top level of their data. It carries the box's settings,
configuration and permissions, so they reach every machine with the page
(0239). Its own `v` is read before anything inside it; a `v` other than 1
grants nothing and the object is kept byte for byte. The box's data version
stays 1: an older build ignores `settings`, and its note editor drops it on
edit, which removes grants.

```json
{"v":1,
 "owner":{"kind":"steward","steward":"<steward id>","code":"<code id>"},
 "access":{"codes":[{"id":"<16 hex>","role":"writer","label":"Feedback","hash":"<sha256 of the key>",
                     "created":"ISO","expires":"ISO","box":"<box id>","page":"<page id>"}],
           "revoked":["<code id>"],
           "writerPermission":"append|edit|full","askBeforeWrite":true,"closedWrites":true},
 "steward":{"access":{"<code id>":"read|write|organize"},"autoCommit":["<code id>"],"text":"<sha256 of document>","replaceOthers":{"<steward id>":true}}}
```

| Field | Meaning |
|---|---|
| `owner` | The box's owner: the binder's steward that made it (`steward`, its `steward.id`; absent in boxes older builds made) and the code that made it (`code`). A reader owns the box when its steward holds `code` (live or revoked, bound to the binder) or is `steward`, so rotating the code keeps ownership; the file is never rewritten for that. A box whose owner no steward resolves to is an orphan: the steward's settings offer to assign it (one box, a page or the binder), which writes the new owner and Organize. Absent means the user. |
| `access` | An AI box's codes (the key's hash only), tombstones and Writer settings. A code grants only in the record whose box id is `box` on the page whose id is `page`; any other copy holds it inert, and so does a sealed box (4.1), whose `owner` and `steward` levels grant nothing either. Tombstones are never dropped. |
| `steward` | The box's steward settings: each Organize code's level, and the steward's (`access`: keys are code ids or the steward id; values `read`, `write` or `organize`; the lowest entry among the steward's keys applies; with none, the owner has organize and anyone else read), the legacy `autoCommit` list (each code in it is `write` until `access` names it; setting a level removes it) and, for a note box, the hash of the document as its owning code last wrote it (`text`; it counts only for the steward that owns the box, and goes when the box is given to another steward). `replaceOthers` maps a steward id to `true` where the user lets that steward replace text it didn't write in this note box; anything else is off, and it counts only with `write` or `organize`. Additive: a Noted that doesn't know it keeps it and refuses the replace. |

Unknown keys are kept. Merges never conflict over `settings`: codes and
tombstones merge as sets (a removal or revocation from either side wins), and
a scalar both sides changed takes the restrictive value, and so does a
steward level both sides changed (an absent entry counts as read). For each
steward in `replaceOthers` the side that switched it wins; both changed, or no
common version: off. Settling a conflicted box keeps off what any of its
versions switched off. A copy of
a box (keep both, a template) loses its codes, owner, levels, `autoCommit` and `replaceOthers`
and keeps its tombstones; *Save a copy elsewhere* loses only `replaceOthers`, and
keeps that too in the content of a sealed box, an encrypted one and one of another data version (their readable recorded versions still lose it), and in data, settings or recorded versions it can't read. Approval, the activity log, last use and the steward
levels confirmed on this machine (`stewardApprovals[].levelsConfirmed`:
`{page, box, level}`) and, per steward, `stewardLevelsConfirmed` (`{binder, steward, page, box, level}`, which takes the place of those rows) and `stewardReplaceConfirmed` (`{binder, steward, page, box}`: `replaceOthers` confirmed here) stay local to each machine in `ai-access.json`. Two merged records whose owners name the same steward or code give each key of the group the same level (the lowest).

### 4.1.2 Steward inbox entries

An entry in a steward inbox box (`noted.steward.inbox`) may also hold
`filing` (`{page, box}`: a File in progress), `route` (`{page, box?}`),
`deferUntil` (an ISO time; hidden from the badge until then) and `outcome`
(`handled`, with `status` `dismissed`). Merges take each of these keys
three-way; a filed entry drops `filing`. A block that File appended to a note
box carries `"stewardEntry":"<entry id>"` in its `data`, so a File that is
resumed never appends twice.

### 4.1.3 Managed layout

A page with `"layout": "managed"` in its header (section 3) lays out the boxes
that have a `noted.layout`, on a grid with its origin at (0, 0): 12 columns of
74 px with 24 px gutters (column `c` starts at `x = 98c`; `span` columns are
`74*span + 24*(span-1)` wide), a 24 px vertical gap and `y` on an 8 px unit.
The areas are FULL (column 0, span 12, 1,152 px), MAIN (0, 8, 760 px) and SIDE
(8, 4, 368 px). Positions are stored: `x`, `y`, `width` and `height` are always
the box's real place, so the phone, older builds and other JSON Canvas apps
read them as they are.

```json
"layout":{"col":0,"span":8,"order":"h3k9xq2z","pinned":true}
```

| Key | Meaning |
|---|---|
| `col`, `span` | Integers: `col` 0 to 11, `span` 1 to 12, `col + span` at most 12. `x` and `width` follow them. |
| `order` | The box's place in the flow: one or more of `0-9a-z`, compared by UTF-16 code unit, a prefix first, ties by the box id. A new key is a fractional midpoint between its neighbours plus a random four-character suffix. |
| `pinned` | `true` holds the box where it is while keeping `col`, `span` and `order` for Unpin. |
| `estimated` | `true` marks a height a writer guessed (a note created by the steward or an AI where the height cannot be measured: a closed page in the app, the MCP server with Noted closed; also a steward's `set_page_layout` or `move_box` with an area, for a note or AI box that has no `fixedHeight` and whose width changed). The first measurement when the page opens may shrink the box as well as grow it, then removes the key as a layout change under a fresh `rev`. Without it, the first measurement after a page opens only grows the height. Older builds keep the key as written, like every unknown key in `layout`. |

Unknown keys inside `layout` are kept.

- **Present** (and well-formed): the layout placed the box and owns its position. The reflow gives it `x` and `width` from its columns and `y` from the flow: boxes are taken in `(order, id)` and each gets the smallest `y` on the grid at least 24 px below every such box already placed in a column it shares, keeping a 24 px gap from every other node. Row heights are the stored `height`s.
- **Absent or malformed** (not an object, `col` or `span` out of range, `col + span` over 12, or `order` not a valid key): the box is held. The layout never moves it, and the value is kept as written. Held boxes, pinned boxes and nodes Noted doesn't own are obstacles to the flow.
- **Mismatch:** a layout box whose `x` or `width` differs from its columns by more than 1 px was moved by something that doesn't know the layout (an older build or another app). The next reflow drops the whole `layout` object, unknown keys included, so the box becomes held instead of being snapped back.
- A drag or resize of a box that has a `layout` removes it, on any page.
- Every change to `layout` that a build makes (pin, unpin, a hold by drag or resize, an area change, Return to layout, the steward's move, removing a mismatched layout) also writes a new `rev` with the old one as `baseRev`, so a build that doesn't know the layout takes the whole record. The reflow's own `y` moves write no `rev`. A sealed box is the exception: its `rev` stays, because the seal certifies it, and it gets no layout command (only the reflow and a drag move it, as geometry).
- Which boxes the reflow moves depends on saved bytes only, not on the build or the box's module: a box whose type the page's `boxTypes`, a parent page's or the binder's disallows is never changed (0166); it keeps its turn in the flow at its stored `x`, `y` and height, and later boxes flow below it. A box with its module off, and not disallowed, gets only its `y` changed.

### 4.2 The snapshot

`text` holds a read-only text rendering of the box's content, written by the
box type each time it saves (for example `[image: <alt text>]`,
`[file: <name>]`, a note's text). It exists so the page stays readable in
other JSON Canvas apps, and so Noted can show a box it cannot run. A
drawing's snapshot is the empty string. Editing `text` outside Noted has no effect on the box's
data and is overwritten at the next content write.

### 4.3 Unsupported boxes

If a box's type has no installed module, the module is switched off, the
type is not allowed on the page (`boxTypes`), `v` is newer than the module
understands, or the module's decoder throws on `data`, the box is shown from
`text` read-only. Its `data` and `text` are written back byte for byte. Other
parts of the node can still change while it is unsupported: geometry,
`fixedHeight`, `conflicts`, `landed` and `label`.

Not every bad `data` makes a box unsupported. The image and file modules
return nothing for a missing or malformed reference and the box is still run
live, showing a message such as "This file can't be shown".

### 4.4 Foreign nodes

A node without a usable `noted` object (a node from another JSON Canvas app,
or a Noted header that is malformed) is a foreign node. It is shown read-only
and written back exactly as read. A node that is not a JSON object is also
kept. The page header and top-level fields other than `nodes` and `noted`
(including `edges`) are likewise kept verbatim.

## 5. Attachments

Image (`noted.image`) and file (`noted.file`) boxes hold a file. The file is
described in the box's `data` and is stored in one of two ways, chosen by the
`attachments` setting (page header, then parent pages, then the binder file,
then `"folder"`). Every box reads both forms whatever the current setting is.

Where the reference sits: an image box's `data` is
`{"image":<ref>,"width":<px>,"height":<px>,"alt":"<text>"}` and a file box's
`data` is `{"file":<ref>}`. Other keys in `data` and in the reference are kept, but
re-encoded and written after the known keys when the box is saved. The
reference (`<ref>`) has these fields:

| Field | Meaning |
|---|---|
| `name` | Display name, with extension. |
| `size` | Size in bytes. |
| `hash` | Lowercase hex SHA-256 of the file's bytes. |
| `file` | Folder mode: the file's name; the app joins it onto the page's assets folder to find the file. New files are written as `<hash>[.<ext>]` (see Folder mode). |
| `data` | Embedded mode: the file's bytes, base64. |

A reference with both `file` and `data` is read from `data`. One with neither,
or with no `hash`, is not a readable attachment. A missing `name` defaults to
the `file` value (or `"file"`) and a missing `size` to the embedded length.

### Folder mode

The file is written once to `<page id>.assets/<hash>.<ext>` beside the page
file. `<ext>` is the original extension lowercased; it is left out (the name
is just `<hash>`) when the original has none, has more than 10 characters or
has any character other than letters and digits. `file` holds that name
relative to the assets folder, so a page that gets a new id keeps working
boxes. Because the name is the content hash, two devices adding the same file
write the same name and cannot conflict. An existing file with that name and
the right hash is left alone. One that is changing or can't be read is left
alone too, and the source stays. A stable one that fails its hash is moved
aside as `<name>.damaged-<12 hex of its actual hash>`, and the good copy takes
the name, or stays as `<name>.kept-<n>` if the name can't be freed. Neither is
deleted.

```json
{"name":"Plan.pdf","size":48213,"hash":"9f86d081884c7d65...","file":"9f86d081884c7d65....pdf"}
```

A `file` value is used only if it is exactly `<64 lowercase hex>` or
`<64 lowercase hex>.<1 to 10 lowercase letters or digits>`. Any other value (a
path, `..`, a drive letter, a UNC path, an uppercase extension, an empty
string) is treated as a missing file: the box shows it as not found, and the
app never reads, opens, copies or deletes anything for it.

If the file has not arrived yet (for example the sync client has not
delivered it), the box shows "Still syncing" until it appears; a file the storage holds but hasn't downloaded shows "Downloading…" or "Can't download" with Retry (0196).

### Embedded mode

The bytes are stored in the box as base64 together with the same `name`,
`size` and `hash`:

```json
{"name":"Plan.pdf","size":48213,"hash":"9f86d081884c7d65...","data":"JVBERi0xLjcK..."}
```

Files larger than 5 MiB (5 * 1024 * 1024 bytes) are always stored in the
folder, even when the setting is `"embedded"`. The whole page file is
rewritten on every save, and base64 adds a third to the size.

### The setting

`"attachments":"folder"|"embedded"` appears in the page header and in the
binder file (section 6). Absent or unknown values mean "follow the parent";
an unknown value is kept as written.

## 6. Binder file

A binder is a folder holding pages and one file, `noted-binder.json`, with
the binder's metadata. The file is a single JSON object on one line, followed
by `\n`.

| Field | Type | Meaning |
|---|---|---|
| `format` | integer | Binder format version. Currently `1`. Required. |
| `binderId` | string | The binder's id. Required, non-empty. |
| `title` | string | `""` if absent. |
| `description` | string | `""` if absent. |
| `owner` | string | `""` if absent. |
| `color` | string | `#AARRGGBB`. A new binder takes the next colour of a built-in palette; if absent, the first palette colour is shown. A stored colour that is not in the palette is kept. |
| `created` | integer | When the binder was created. Optional. |
| `attachments` | string | `"folder"` or `"embedded"`: the default for pages in the binder (section 5). |
| `boxTypes` | object | `{"<type id>": true\|false}`, as in the page header. Only `false` restricts a type; `true` is stored but has no effect. |
| `ai` | string | The binder's AI access setting, as in the page header. |
| `steward` | object | The binder's steward settings, below. Absent until a steward is connected or a steward box is migrated. |
| `trackerProposals` | array | What stewards and AIs asked of the binder's trackers (flow boxes with a `tracker` member), kept here so every device sees them. Below. Optional. |

`trackerProposals` holds records
`{"id", "page", "box", "by": {"steward", "code", "label"}, "at", "reason",
"ops", "state": "open"|"rejected", "decidedAt"?}` (times in milliseconds since
the epoch; `ops` are flow wire ops with every id fixed when the proposal was
filed), and tombstones `{"id", "state": "rejected", "decidedAt"}`. A record that
is applied has no state of its own: its `id` is in the box's `tracker.applied`.
"Out of date" is computed from the box, never stored. Records merge by `id`
across the binder file and its copies: a rejected record beats an open one, the
earlier `decidedAt` is kept, and a tombstone beats a full record. A full record
whose proposal was applied is dropped 30 days after the approval; a rejected
one becomes a tombstone after 30 days and stays. One proposal is at most 64 KiB
and a binder holds at most 50 open ones. A record this build can't read is
kept byte for byte, not shown and not merged; a binder file copy holding one
the file lacks is kept. The member is
additive (the binder format stays 1), and an older build keeps it with every
other unknown key. A `.zip` share and an open of one leave `trackerProposals` out of the binder file and its copies (0201, 0262).

`steward` holds `id` (the id codes are bound to: a migrated box's id, or a
fresh id), `rules` (a note document), `codes` and `revoked` (as in the steward
box: each code stores its hash only, bound to `id` and `binderId`),
`closedWrites`, `defaultLevel` (`read` or `write`; written into boxes only by
"Apply to existing boxes", never read when a code is verified), `curation`
(`stage`, `stageClose` `user`\|`steward`, `layout` `free`\|`managed` (stored and never read: a steward's pages are managed, 0276),
`rollover` `steward`\|`size`\|`off`), `inbox` (`{page, box}`) and, after a
migration, `migratedFrom` (`box`, `rulesHash`, `closedWrites`, `retired`).
Unknown keys in `steward` and `curation` are kept. The steward box named by
`migratedFrom.box` is never written by migration; its revocations and
closed-writes-off (in any version) still restrict the settings, its codes and
rules are not used. Copies of the binder file beside it (`noted-binder*.json`)
with the same `binderId` restrict the settings too; one that can't be read
blocks every Organize code until it is readable or deleted.

```json
"steward":{"id":"<16 hex>","rules":{"type":"page","children":[]},"codes":[],"revoked":[],"closedWrites":false,"defaultLevel":"read","curation":{"stage":null,"stageClose":"user","layout":"free","rollover":"steward"},"inbox":{"page":"<page id>","box":"<box id>"},"migratedFrom":{"box":"<box id>","rulesHash":"<sha256>","closedWrites":false,"retired":false}}
```

Other fields are kept in order and written back unchanged. A binder with
`"locked":true`, or an `encryption` or `password` field, is hidden from page AI.

```json
{"format":1,"binderId":"c04e91b7a25d3f68","title":"Project Atlas","description":"Planning notes","owner":"","color":"#FF2563EB","created":1793600000000,"attachments":"folder"}
```

A change to the file reads it, applies the change to those bytes, writes the
result to `noted-binder.json.<microseconds>-<n>.tmp`, and replaces the file
only if it still holds the bytes that were read (the file is set aside to
`noted-binder.json.<pid>-<hex>-<hex>.cas-old`, compared, and the new file
published without replacing; section 8). Nothing is written when the file is
missing, invalid, from a newer format, or holds another `binderId`. A binder
is created by publishing the new file without replacing, so an existing file is
never overwritten. Files beside the binder file whose names start with
`noted-binder` (temporary files, set-aside files, conflict copies and
`noted-binder.json.tmp` from older builds) are never deleted by sweeps: a
set-aside copy of the binder file is put back when the binder file is missing,
and the others are listed for the user. A temporary file is removed only by its own change (after it landed,
after a refused or skipped setting, or after the user discards a cover change)
and only while the same binder's file is present and readable, checked at the
moment of the delete. The exceptions are the temporary file that creating a
binder wrote and never published, and a part-written temporary file left by a
write that failed. The first is deleted only if it still holds the bytes
written; the second only if it holds a prefix of the bytes that write sent (or
nothing), and any other content is kept as a copy. Putting a copy back
publishes a private temporary file with the copy's verified bytes, never the
copy itself, and then removes the restored copy only if it is unchanged and the
binder file still holds exactly the restored bytes.

The file is not valid, and is never written to, when the JSON is invalid,
`binderId` is missing or empty, `format` is missing or not an integer, or
`format` is greater than the version this build supports. Such a binder is
listed as unreadable and left alone.

## 7. Conflict copies

### 7.1 Naming

When a sync client keeps both versions of a page file edited on two machines,
it saves the second as a copy with a suffix before the extension. OneDrive
appends a hyphen and the computer name, and a number if that name is taken:
`<stem>-<COMPUTERNAME>.canvas`, `<stem>-<COMPUTERNAME>-1.canvas`. This naming
is not verified (0171). Noted also accepts ` (<n>)` (Drive for desktop), ` (conflicted copy [<words> ]<yyyy-mm-dd> <hhmmss>)` (Nextcloud), `_conflict-<yyyymmdd>-<hhmmss>` (older ownCloud) and ` <n>` (Finder-style), in any combination (`format/conflict_names.dart`). Noted's
own copies use the same shape: `<id>-conflict-<hex>`, `<id>-recovered-<hex>`,
`<id>-undo-<hex>`, `<id>-icloud-<hash>` (an iCloud version, 0194) and, from the MCP server, `<id>-NOTED-MCP-<hex>`.

A file `<stem>-<suffix>.canvas` is treated as a conflict copy of
`<stem>.canvas` when all of these hold:

- the name ends, before `.canvas`, in one or more of the suffixes above (every combination is tried, shortest stem first); for a hyphen suffix, the text after the hyphen (taken from any hyphen in the
  stem, shortest stem first) consists of letters, digits, `_` and `-`, starting
  with a letter or digit (page ids and computer names can both contain
  hyphens, so every hyphen is tried);
- `<stem>.canvas` exists in the same folder and can be read as a page;
- both files hold the same `pageId`.

A copy of a copy belongs to the file at the end of the chain. A file with a
hyphenated name that does not satisfy these is an ordinary page file (and, if
it repeats an existing page id, is reported as a duplicate; which of the two
is reported is not defined).

### 7.2 Merge

Noted merges the copy into the original box by box, then removes the copy
once the merged original has been written and read back correctly. With no
common base, what each side did is derived from revisions. For a box on both
sides:

- equal `rev` and equal content (type, `v`, `data` text and snapshot; 0199): the original is kept; an equal `rev` with other content is a conflict;
- the copy's `baseRev` equals the original's `rev`: the copy edited it
  further, so the copy's box is taken;
- the original's `baseRev` equals the copy's `rev`: the original is newer and
  is kept;
- if either side has no `rev`, boxes with the same type, `v`, `data` and
  snapshot count as the same;
- otherwise both changed it: the original is kept and the copy's version is
  recorded in `conflicts`.

A box sealed on either side (4.1) is decided before these rules: the side
whose `rev` equals its `seal.rev` is kept (the original if both or neither),
the other is recorded in `conflicts` when it differs, and the result keeps a
seal.

A box only one side has is kept (without a base there is no telling it was
deleted). The page header and other top-level fields are the original's.

A box's `layout` is chosen apart from its content, with `x`, `y` and `width`
following the winner: a side without a `layout` (a hold) wins, else a side with
`pinned`, else the original. With a base (the open page's merge and the
recovery replay), `layout` is one value that moves with `x` and `width`: the
side that changed it brings them; if both did, the same order of winners
applies (original means mine); where `layout` is the same on both sides,
`x`/`width`, `y` and `height` merge separately, three-way. A drawing whose
content is in conflict there, or a box of a type the app can't run, combines
nothing: the version kept and the one recorded each have their own bounds,
`layout`, fixed height and label. Where a merge would rewrite the content of a
box whose `text` isn't the one its type gives here for its `data` (written
outside Noted, or by another version of it), the box is in conflict instead:
one version keeps its content byte for byte and the other is recorded in
`conflicts`. For a drawing the version kept also keeps its whole frame, as
above; for other types the bounds, `layout`, fixed height and label are still
merged. A box deleted on one
side and moved only in `y` (by a reflow) on the other stays deleted.

When the same node id differs and one side is a foreign node:

- the original is a box and the copy's node is foreign: the copy's node is
  recorded in the box's `conflicts` (as a `node` entry, 7.3);
- the original is foreign: the original is kept, and the copy's node is added
  beside it under a new id (a box added this way may get a `landed` marker,
  7.4). A copy's node that is not a JSON object cannot take an id and is
  added as it is.

### 7.3 `conflicts`

A box with unresolved other versions has `"conflicts":[...]` in its `noted`
object, in the order recorded. Entries are either of:

```json
{"node":{"id":"e19b7a40c5d83f62","type":"text","x":420,"y":60,"width":300,"height":200,"text":"...","noted":{"type":"noted.note","v":1,"rev":"..."}},
 "at":1793700456789,"device":"LAPTOP-2"}
```

```json
{"deleted":true,"at":1793700456789}
```

`node` is the other version's whole node, kept as raw text; `device` is
present when the merge recorded it from that version's box (the in-app
three-way merge does; a conflict-copy merge writes entries without `device`);
`at` is when the other version was saved or detected. `deleted` records that the other
side deleted the box while this one was edited. Conflict records of both
sides are combined, without duplicates. The field is removed when the last
entry is settled. A device that cannot run the box carries the field
unchanged.

### 7.4 `landed`

```json
"landed":{"at":1793700456789,"device":"LAPTOP-2"}
```

Set on a box that arrived from the other file in a merge and overlaps a box
the other file could not see in that place. `device` is present when known.
It stays until the user places the box. In a conflict-copy merge it is kept
if either side has it.

## 8. Compatibility rules

- **Newer page format.** A page whose header `format` is greater than the
  version the app supports (currently 1) is not opened for editing. It is
  listed as unreadable with the reason that it comes from a newer version,
  and the file is never written, moved over or deleted by the app. The same
  holds for a binder file with a newer `format`.
- **Unreadable files.** A page file with invalid JSON, no `noted` header, or
  a header without `format` and `pageId`, or a `nodes` value that is not an
  array, is unreadable and is never overwritten. When two files hold the same
  `pageId` and neither is a conflict copy of the other, one is used and the
  other is reported as a duplicate and not used; which one is reported is
  not defined.
- **A field twice.** A page file is unreadable, and never overwritten, when
  its top level or its header holds any field twice, or a node or its `noted`
  object holds a field of this document twice. Names are compared decoded:
  `"n\u006fdes"` is `nodes`. `data` is not looked into. The pages under such a
  page are Guarded for AI, and the strictest of its readable headers still
  sets their box types. In a `conflicts` entry or its recorded node, a field
  twice makes only that entry unreadable: it is kept as written.
- **Unknown fields are kept.** At the top level, in the page header, in each
  node, in a box's `noted` object, and in the binder file, unknown fields
  keep their position and original text. Inside the `data` of a box the app
  can run, the box module decides: the image and file modules keep unknown
  keys of `data` and of an attachment reference, re-encoded and written after
  the known keys (section 5). An image, file or drawing box whose `data` holds
  a number too large to write back (`1e999`), in any field, is shown as an
  unsupported box: read-only, its `data` kept byte for byte. A node, a
  header or a binder file that the app changes is rewritten compactly (no
  spaces between the keys and values it writes; values kept verbatim keep
  their own layout).
- **Unsupported boxes** are shown read-only from their `text` snapshot, and
  their `data` and `text` are written back byte for byte (4.3). A box type
  being switched off, not allowed on the page, or newer than the app is not
  an error and deletes nothing.
- **Foreign nodes** are kept and written back exactly (4.4).
- **Labels and seals** (4.1) are optional `noted` fields, so the page format
  stays 1. Older builds keep them on every save, move and content write but
  don't enforce a seal; a content write they make leaves `rev` other than
  `seal.rev`, which a newer build shows as changed after sealing.
- **Missing optional header values** read as their defaults: no parent, empty
  title, order `0`, plain background, freeform layout, attachments follow the
  parent. Unknown
  values of `background`, `attachments`, `boxTypes` entries and `ai` are read
  as the default (or, for `ai`, as the strictest value) and are kept as
  written until the user changes them.
- **Atomic writes.** Pages and binder files are written to a temporary file
  and then published without replacing (a hard link; on Android a no-replace rename, 0193); a file being replaced is first set aside and compared (section 6). A half-written file is never left in place of a page.

## 9. The binder list (`binders.json`)

This device's own list of binders and standalone folders, kept beside its settings. It is local to the device and is never synced. Beyond the fields the app has always
written (`format` 1, `binders`, `standaloneFolders`), it holds two optional fields that record which binder each folder held, so the app can find binders another
device made and remember the ones this device removed. `format` stays 1.

- `binderIds`: an object from a folder path, as written in `binders`, to the `binderId` of the binder file found there (16 lowercase hex characters). Written for listed binders only; it may be `{}`. A file with no `binderIds` was written by an older build: on the first launch of a build that finds binders, every binder this device does not list is recorded as removed instead of added.
- `removedBinders`: an array of binder ids this device took out of its list (at most 1000, oldest dropped first). Discovery never lists such a binder again; opening its folder by hand does, and clears the id.

Both are optional. An older build keeps fields it does not know, so it keeps both; a `binderIds` key whose path has left `binders` (an older build removed that binder) is read as a removal. Discovery reads shared storage and never writes a file or folder there.

A file that is locked or damaged is never rewritten, renamed or copied. While it can't be read, binders and extra page folders are hidden and binder and folder changes are refused; the app reads it again and carries on once it can. A file that stays missing is created again as `{"format":1,"binders":[],"binderIds":{}}`, never over another file.

**Phones and tablets (iOS, iPadOS, Android).** The app's folders live inside an app container whose path can change when the app is reinstalled or restored, so a folder inside the app's documents folder is written as `@documents/<path relative to that folder, with forward slashes>` (for example `@documents/Noted/binders/Work`). This applies to the strings in `binders`, `standaloneFolders` and the keys of `binderIds` here, to `defaultPageFolder` and `defaultBinderFolder` in `settings.json`, and to the `folder` field of recovery entries. Folders outside the documents folder stay absolute. When reading, `@documents/...` is joined to the current documents folder (a `..` segment is refused, and the string is kept as written); an absolute path of the form `<old container>/Documents/Noted/...` (an old container that differs from the current one in one folder name, and where the old path no longer exists) is read as the same path in the current container. `format` stays 1. The strings are converted when a file is next saved, not at launch. Desktop builds write absolute paths only, as before.

## 10. Template files

A template is one JSON file, `<templateId>.notedtemplate` (decision 0057; the code documents the fields in `template.dart`): `format`, `templateId`, `kind` (`page` or `binder`), `name`, `created`, `extensions`, and the page object or the binder settings and pages. Unknown fields are kept verbatim.

`extensions` is an object kept verbatim, with one key this build reads:

| Key | Meaning |
|---|---|
| `stewardRules` | Text of steward rules, plain text, at most 4000 characters (longer, empty or not a string: ignored). Never read as markdown. The app fills it into the steward rules of a binder only from its own bundled "Development tracker" template, when the binder already has steward settings and its rules are empty. A template from a file is never used to fill rules. |

An older build keeps `extensions` and every other field it does not know. A template made from a page keeps no `tracker.applied`, `review`, codes, owner or levels in its boxes. A flow box that isn't decoded (its type is disallowed on the page, or its data doesn't read) loses only its codes, owner and levels, and keeps `tracker.applied` and `review`. A version recorded in `noted.conflicts` stays as it was stored; making a page from the template drops it.

## 11. Recovery entries (`.entry`)

An edit that couldn't be saved is kept as one JSON file in the app's recovery folder (`recovery`, next to `binders.json`; decisions 0066, 0124). The file is `format` 2:

| Key | Meaning |
|---|---|
| `format` | `2`. |
| `folder` | The folder the page belongs in (on a phone `@documents/...`, section 9). |
| `pageId`, `time` | The page and when the entry was written (UTC, ISO 8601). |
| `base` | The page file as last read or written, the base of the three-way merge; null if unknown. |
| `page` | Exactly the text a normal save of the page writes. |
| `landed` | Optional. `{"done":true}` (the edits are held elsewhere; the entry is only deleted) or a settle mark (`out`, `theirs`, `copy`, `superseded`; decision 0226). |
| `ai` | Optional. The authority of an AI write that couldn't be saved (decision 0229): `{"code":"<code id>","hash":"<the code's stored hash>","box":"<box id>","mode":"<mode>"}`, no text empty; the mode is `append`, `replaceAi` or `replace`. An entry whose `ai` key is there but is anything else is never replayed, replaced or cleaned up: it is listed as a held AI write until the user deletes it or its page. |
| `consumed` | Optional, the merged-copy mark (decision 0183): the entry holds a conflict copy that a merge consumed. It is retired by a re-check of the page file and never replayed. |

`consumed` is `{"copyTime":<ms>,"own":{"deleted":["<node id>"],"ai":{"value":"<raw text>"|null},"resolved":{"<box id>":["<raw text of a conflict entry>"]},"dismissed":["<box id>"]}}`. `own` holds the user's own changes of the page since the merge, which a redo leaves as they are: the nodes they deleted, their AI access (`ai` is present exactly when they changed it; a null `value` means they removed the field), the recorded versions they resolved away and the boxes whose landed marker they dismissed. Raw values are the exact text they were read as (section 1). The key is not part of the entry's generation. A `landed` mark of the same entry beats it. An entry without the key, or with a key that can't be read, is an ordinary entry. A build that doesn't know the key ignores it, and keeps it when it writes a `landed` mark.

## 12. Change-request queue files

**Not applied by the app yet.** `noted_connector` writes the request files (`--change-requests`, `docs/mcp.md`). No Noted reads them or writes a results file today, so a request stays waiting. Source: `packages/noted_core/lib/src/format/request_queue.dart`.

Both files lie directly in a binder folder and are UTF-8, one JSON object a line, each line ending in LF (CRLF is read). Neither is a page or a binder file, and a queue file is only ever added to.

| File | Written by | Holds |
|---|---|---|
| `noted-requests-<yyyy-mm>.jsonl` (month in UTC) | connectors, appending | requests |
| `noted-request-results-<device>.jsonl` (16 hex digits) | the Noted of that device (not built) | results |

The first line is the header: `{"noted":"requests","format":1,"binderId":"<id>"}` or the same with `"request-results"`. A file without it, of a higher `format` or of another `binderId` is neither read nor added to.

```json
{"id":"<32 hex>","connection":"<id>","label":"<name>","at":"<time>","op":"write_box","page":"<id>","box":"<id>","mode":"append","content":"<markdown>","revision":"<16 hex>","ask":true}
{"id":"<32 hex>","at":"<time>","state":"applied","revision":"<16 hex>"}
{"id":"<32 hex>","at":"<time>","state":"rejected","why":"stale"}
```

- `id` is the first 32 hex digits of the SHA-256 of the JSON `["noted-request", connection, entry_id]`.
- `op` is `write_box`, or `withdraw` with `target`, the id of an earlier request of the same connection, which is then never applied (nothing writes it yet). Another value is kept, to be rejected as `not_supported`.
- `mode` is `append`, `replace_ai` or `replace`. `revision` is the box's content revision as the AI read it: required for both replaces.
- `ask`: whether each change is to be asked about. Missing counts as true.
- `why` is one of `stale`, `no_such_box`, `not_permitted`, `not_allowed`, `declined`, `conflict`, `not_supported`, `too_old`. Anyone who can write in the folder can write these files: another `why`, or a revision of another shape, is passed on to no AI, and `label` is only what the line claims.
- A line that isn't JSON, misses a field or is over 64 KiB is skipped and left. A last line without LF is still arriving: it isn't read, and nothing is added after it. Unknown fields are ignored and kept.
- Two lines with one `id` count as one when they differ only in `at` and `label`; otherwise neither is applied (`conflict`). Of two results, `applied` wins.
- A conflict copy is any `.jsonl` file whose name holds the name of a month's or a device's file without its ending. Copies are read too, joined by `id`, and not merged or deleted.
- A writer that was interrupted can leave the month's file set aside (`<name>.<unique>.cas-old` or `.cas-verified`). Its lines count as read. Where the month's file is missing it is put back; beside one it is removed when every line of it is in that file, and otherwise published as a conflict copy.
- A queue file that is over the limit, newer or not one of these can't be judged, so no new request is queued in that binder; the same past 32 MiB read from one folder's queue files.
- Limits: `content` 32 KiB, a line 64 KiB, a file 4 MiB, 200 requests without a result in a binder. At a limit nothing is queued; nothing is cut off.

Cleaning up is left to the app: a month's file may go when its month is over and every request in it has been finished for 90 days.
