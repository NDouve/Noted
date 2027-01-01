# Writing a box module

This guide is for people who add a box type to Noted. The decisions behind it
are in `docs/decisions.md` (0034, 0035, 0028, 0009); where this guide and an
active decision differ, the decision wins.

## What a box module is

Everything on a page is a box, including the plain note. A box type is a
module that implements the versioned Box API and can be switched on or off.

Delivery has two stages (0034). Today, in stage 1, modules are **compiled
in**: a new box type is added in source, by contribution or fork. A compiled
module runs with the app's full privileges, so every contribution goes through
a security review. Stage 2 (downloadable, sandboxed boxes) is not built.

A module has two halves:

- A **codec** (`BoxCodec<D>`, in `noted_core`, pure Dart): the type id, the
  data schema and its version, create, decode, encode, the text snapshot, merge,
  AI exposure and permissions. It has no Flutter dependency, so a process
  without a UI can load it.
- A **module** (`BoxModule<D>`, in `noted_canvas`): the widgets. `buildEditor`
  is the live box, `buildView` the read-only one. The module gets a
  `BoxContext<D>` and saves content only with `BoxContext.commit`, which runs the
  data through the codec's `encode` and refreshes the snapshot.

## The template

`packages/boxes/template` is a small working module, a *sticky label*: one text
field and a colour from a fixed palette. Every member is commented.

```
packages/boxes/template/
  pubspec.yaml                    resolution: workspace; depends on noted_core, noted_canvas
  lib/noted_box_template.dart     exports
  lib/src/sticky_label_codec.dart the data side
  lib/src/sticky_label_module.dart the widgets
  test/                           codec, page format, export and canvas tests
  README.md
```

## Creating a module

1. Copy `packages/boxes/template` to `packages/boxes/<name>` and rename the
   package (`noted_box_<name>`) in its `pubspec.yaml`.
2. Add the directory to `workspace:` in the root `pubspec.yaml`, and a path
   dependency on it to `app/pubspec.yaml`. (A new package under
   `packages/boxes` needs the maintainer's approval first.)
3. **Change the type id.** It is namespaced (`noted.note`, `noted.drawing`;
   the template uses `noted.template.sticky-label`) and permanent once boxes of
   the type exist in anyone's pages. Two modules cannot share one.
4. Replace the data class, `decode`, `encode`, `snapshotText`, `isEmpty`,
   `aiExposure` and `merge`, then the widgets.
5. Put the MPL-2.0 header at the top of every source file. Dependencies must be
   MIT, BSD, Apache-2.0 or MPL-2.0; adding one needs the maintainer's approval.
6. Keep the code against the current Box API version (`boxApiVersion`, see
   below).

## Registering a module

In `app/lib/main.dart`, `buildModules()` builds the `ModuleRegistry`:

```dart
..register(const StickyLabelModule(), enabled: false);
```

`ModuleRegistry.register(module, {enabled, alwaysOn, isDefault})`:

- `enabled` (default true): whether the type is switched on. A box of a type
  that is off is shown from its snapshot, read-only, marked "Editable on other
  devices", and its data is left untouched (0035).
- `alwaysOn`: the type cannot be switched off (the note box).
- `isDefault`: the type a click on empty canvas creates. Exactly one module,
  the note box, has it.

Registering fails if the codec's `apiVersion` can't run on this host, or its
type id is already taken.

To switch a type on, set `enabled: true` in `main.dart`, or call
`ModuleRegistry.setEnabled(typeId, true)` at run time. A page that is already
open resolved its boxes earlier, so reopen the page after changing it.

A module can add canvas tools, commands (which also feed the toolbar and
shortcuts), a settings panel, a frame style and Find on page highlighting. All
are optional hooks on `BoxModule` and `BoxContext`; the template lists them in
a comment and uses none. Without a command, a module's boxes can only be
created in code.

A module can also list the formats its box exports in (`exportFormats`, from
`text`, `markdown`, `html`, `png`, `svg`, `csv`, `json` and `original`; none
turns Export off for the box) and make each file in `export`, from the box's
saved data. A listed format may carry the module's own label and extension
under one of these ids. A
module that lists `png` gets JPEG and PDF from the host. For a picture of its
read-only view it calls `ExportContext.renderView()`; the view is then built
with `BoxContext.offscreen` true, so keep it out of anything that tracks the
boxes the user works in. To tell the user why an export can't be made, throw a
`ExportRefused` with the message from `export`; any other exception gets the
host's generic "This box can't be exported."

The flow box exports PNG, CSV, a `.noted-flow.json` file and text. CSV is
lossy: it carries `id, name, status, owner, start, end, progress, group,
parent, depends_on`, and not notes, colours, shapes, positions, leads, reports
and label links, link labels, status colours and `done`, or unknown keys. The
`.noted-flow.json` file carries everything, ids included; importing it gives
the same data.

The plan box exports PNG: the whole plan with its visible layers, over a legend
with the scale and the layers' names. What is left out is in the notice
(`ExportedFile.notice`).

The visual box exports PNG and CSV. It works its result out first, from the
other boxes in `ExportContext.page` or its own file, and holds it until the
picture is drawn. The CSV has every row of the result, also those the chart
leaves out. The slicers that filter it are in the notice. Without a chart it
throws an `ExportRefused` that says why.

The slicer box, "Chart filter" on the screen, lists no export format of its
own. An empty one is kept (its codec has no `isEmpty`), so it can ask for a
chart and still be there when the chart is added.

A codec takes a steward's writes through `stewardWrite` (Box API 0.19): a
`StewardWrite` with markdown `content` for a note box, or with `ops` (the flow
wire ops, Box API 0.20) for a flow box. Return null for a write the type
doesn't take. The host checks the box's steward level first
(`stewardRefusalFor`).

A module may size its boxes from a template with `templateSize(data,
current)` (Box API 0.23): the frame that fits the data, or null to keep
`current`. The host calls it once for each box of a page it has just made from
a template (`fitTemplateBoxes`, after `instantiatePage` or `instantiateBinder`
and before the first save), for every template, and never on a saved page. The
answer may grow or shrink the frame and is bounded to 1600 x 1000. A box with
a managed layout takes only the height (its `x` and width belong to its
columns); on any other box the width and height change, the position is kept
and the boxes that would be covered move down or right. The flow box answers
for a Roadmap and a Flowchart; a module that has no opinion keeps the default.

A type whose saved text Noted works out (`savedTextIsDerived`) from other boxes of
the page too answers `savedTextReads(data, boxId: …, typeId: …)` (Box API 0.35)
with true for those. A merge that combines changed ones keeps no text worked out
from others: it stores `snapshotText(data)`, so that must not claim to be
complete. A chart's says `Values not worked out yet` until a device shows it.

A type whose data names other boxes of its page answers `withBoxIds(data, ids)`
(Box API 0.35): the data with each id in `ids` replaced by its new one and
nothing else changed, or null (the default) when it names none of them. The
host calls it when the boxes of a page get new ids, as in a page made from a
template. A chart and its filters name their Sheet box.

## Testing a module

Copy the template's tests and adapt them. They check:

- **The codec**: create, encode, decode, snapshot, `isEmpty`, AI exposure and
  merge; bad data decodes to safe values.
- **Unknown data**: keys the module doesn't know are written back unchanged
  after an edit, and an untouched box is written back byte-for-byte.
- **A save and load round trip** through `readPage` and `writePage`.
- **Off and missing**: with the module switched off or not registered, the
  canvas shows the snapshot (`UnsupportedBoxView`) and the page text is
  unchanged on save.
- **The widgets**: pump a `PageCanvas` with a `CanvasController`; editing
  commits, and the box's snapshot text follows.

Run `flutter analyze` at the repository root and `flutter test` in the package
before every commit.

## Box API versions

The Box API version is `boxApiVersion` (`BoxApiVersion`, in `noted_core`).
While the major version is 0, a module must target the host's exact version;
from 1.0, any host with the same major version and an equal or newer minor
version can run it. A codec returns the version it was written against from
`apiVersion`, and the registry enforces it.

Changes to the API are listed, newest first, in
`packages/noted_core/BOX_API_CHANGELOG.md`. Changing the Box API needs the
maintainer's approval. A module's own data has a separate version,
`dataVersion`: bump it when `encode`'s output changes shape, and keep `decode`
reading every older version. A box saved by a newer `dataVersion` than the
module knows is shown from its snapshot and not rewritten.

## What the invariants mean for a module author

- **Touch only your own box.** A module sees its own box's data through its
  `BoxContext`. It never parses, reads or changes another box's data, and never
  reads the page file. One exception, for reading: a box that shows what another
  box on the page holds reads it through `PageBoxes` (`CanvasController.boxes`,
  in an export `ExportContext.page`), only the boxes it says on screen it uses,
  and never changes the data object it gets. `PageBoxes.changes` comes at most once
  per microtask turn, which can be several times in a frame: coalesce your own work
  per frame.
- **Keep unknown fields.** The core passes the data of box types it can't run
  through load, save, sync and encryption byte-for-byte. Your module owes the
  same to its own data: when `decode` finds keys it doesn't know (written by a
  newer version of your module on another device), keep them and write them
  back unchanged from `encode`. Decode defensively: a missing or mistyped field
  takes a default, and bad data must not crash the page.
- **The snapshot is what everyone else sees.** `snapshotText` (0035) is shown on
  devices where your module is off or missing, and is what search indexes. The
  MCP server renders notes, AI boxes, images, files, drawings and flow boxes itself and shows
  any other type as `[unsupported box]`. Keep it accurate after every change. It must not contain
  secrets or anything the user would not want visible without your module.
- **AI exposure is explicit.** `aiExposure` has no default. Return `AiText` for
  ordinary content, `AiPlaceholder` when the AI should know a box exists but not
  what is in it, and `AiHidden` for nothing at all. Nothing calls it yet: the MCP server renders boxes itself.
- **Encrypted content (invariant 3).** Encrypted content exists as plaintext only
  in the on-screen editor state of an unlocked box. It must never reach the
  page model, disk, autosave, a persistent undo history, search indexes, logs,
  crash reports, thumbnails or conflict copies. A module that handles such
  content must follow this; binder encryption itself is not part of the current
  phase.
- **No network backend (invariant 5).** All data stays on the user's devices and
  in their chosen storage. A module must not depend on a developer-run service.
  Declare any permission it needs in `permissions`.
- **The MCP server reads saved data only (invariant 4).** It is a separate
  executable with no key access and no decryption code, and AI-facing output is
  never built from the live screen. This is another reason the codec stays
  free of Flutter.
