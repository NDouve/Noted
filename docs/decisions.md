# Noted — Decision Log

A dated record of Noted's product and technical decisions. Each entry gives the decision, the reasoning, and the alternatives considered. Entries are listed in the order they were decided. A superseded entry stays in the log with a pointer to the entry that replaced it.

**Status values:** Active · Superseded · Deferred
**Unverified:** marks a claim that hasn't been confirmed against a primary source yet.

---

## 0001 — Framework: Flutter (Dart)
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:** Build with Flutter, using one codebase for Windows, macOS, Linux, iOS/iPadOS and Android.
- **Rationale:** It was the only evaluated option that covers all five platforms from a single codebase, runs without a WebView/Chromium runtime, and has a usable free rich-text editor.
- **Alternatives considered:**

| Option | Reason not chosen |
|---|---|
| WPF | Windows only. |
| Avalonia + Pro Rich Text Editor | The rich-text component is a paid commercial license. |
| Avalonia + community rich-text editors | Pre-1.0 maturity. |
| Tauri / WebView2 stacks, Electron | Requirement: no browser-engine runtime. Measured WebView2 memory use is comparable to Electron's, and WebView2 processes aren't shared across apps. |
| .NET MAUI | No official Linux support; no built-in rich text. |
| Uno Platform | Its Skia rich-edit control is experimental. |
| Flutter + flutter_quill | Frequent breaking changes; AppFlowy moved away from it. |
| Separate native app per platform | Five codebases to maintain. |
| Obsidian with plugins | No public plugin API for live canvas manipulation, JSON Canvas offers only four node types, any plugin can read every file (so per-box isolation can't be enforced), and it runs on Electron. |

## 0002 — Pages are freeform canvases
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:** Every page is a freeform canvas, not a linear or block document. Everything on a page is a box.
- **Rationale:** OneNote-style freedom to place content anywhere, with a single model for every type of content.

## 0003 — Canvas implementation
- **Date:** 2026-10-24
- **Status:** Active; extended by 0083 (zoom anchoring); zoom limits amended by 0224 (Fit all)
- **Decision:** A custom canvas built on Flutter's `InteractiveViewer`:
  - Zoom and pan, with panning bounded to the content plus padding.
  - A "Fit all" control.
  - Bounds use `boundaryMargin`, zoom limits use `minScale`/`maxScale`, and the view is controlled programmatically through `TransformationController`.
- **Rationale:** Bounded panning prevents getting lost on an empty canvas. Existing canvas packages (infinite_canvas, infinite_canvas_viewer, canvas_kit) are early-stage and are used for reference only.

## 0004 — One text editor component: appflowy_editor
- **Date:** 2026-10-24
- **Status:** Active, amended by 0269 and 0282 (code and text file boxes)
- **Decision:** `appflowy_editor` is the editor inside every box that holds text, except code and text file boxes, which use `re_editor` (`code_block_test.dart` and `text_file_test.dart` find its `CodeEditor`).
- **Rationale:**
  - Supports multiple independent instances, focus switching, auto-expanding and fixed-height modes, and tables.
  - Dual-licensed AGPL-3.0 / MPL-2.0, and the MPL option fits 0021.
  - One canvas plus one editor component is simpler than maintaining two editor systems.
- **Notes:** Native format is its own JSON. It imports Markdown and Quill Delta. Markdown round-trip fidelity is unverified.

## 0005 — Special boxes
- **Date:** 2026-10-24
- **Status:** Active; sizing rule superseded by 0039
- **Decision:**
  - Special boxes have a fixed size and scroll internally; resizing a box reveals more of its content.
  - A box's type is permanent once it's created.
  - Types: AI, encrypted, link, meeting (0023), drawing (0016). reMarkable is deferred (0030).
- **Rationale:** Predictable layout, and simple security boundaries: an encrypted box can never become a plain box.

## 0006 — Page file format
- **Date:** 2026-10-24
- **Status:** Active (candidate)
- **Decision:** Use JSON Canvas 1.0. Custom box types are stored as extra fields on standard node types.
- **Rationale:** An open, documented format that stays readable outside the app.
- **Open:** whether the extra-field approach covers every box type.

## 0007 — Local-first storage, no developer backend
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - Notes are plain files.
  - Each device keeps a full local copy of everything it can reach.
  - Storage locations: SharePoint/OneDrive, Google Drive, a local always-on computer, a folder or network share, or WebDAV.
  - Sync drivers are swappable, and integrations are separate from storage.
- **Rationale:** Works offline, with no hosting cost or liability for user data. Users keep their data where they already store it.
- **Alternatives considered:** a hosted cloud service (cost, liability, platform security assessments); peer-to-peer-only sync (devices would have to be online at the same time).

## 0008 — AI connects through MCP
- **Date:** 2026-10-24
- **Status:** Active; AI boxes and writing implemented by 0104 and 0106 (the per-box AI-read and AI-write switches are not built yet)
- **Decision:**
  - Any AI connects through a local MCP server; there is no vendor-specific integration.
  - An AI writes only into its own AI box(es), and conversation with it happens there.
  - Each AI box can be set to AI-write, AI-read, or both, and a page can hold several AI boxes.
- **Rationale:** Not tied to one vendor, with a single defined surface for AI interaction.

## 0009 — Encrypted boxes
- **Date:** 2026-10-24
- **Status:** Active. Extended by 0267. Undo amended by 0368.
- **Decision:** An encrypted box always appears encrypted to any AI, even while it's unlocked on screen. The protection comes from encryption, not from filtering.
  - In memory and on disk, the page model holds encrypted content only as ciphertext. Plaintext exists only in the box's on-screen editor state.
  - The MCP server is a separate executable with no key access and no decryption code. AI sees a placeholder, never ciphertext.
  - Keys are unlocked by passphrase (Argon2id), and per device through OS secure storage plus biometrics/PIN where available. Linux requires the passphrase every time.
  - Boxes relock automatically on timeout and when the app goes to the background. A lost passphrase can't be recovered. *(0368: changing the passphrase ends Undo and Redo of the box's content, with a notice. Its place, size, adding and deletion stay undoable. A copy placed by Place both stays, without an Undo.)*
  - AI-facing output is never built from the live screen.
  - Plaintext never reaches autosave, conflict copies, persisted undo, the search index, logs, crash reports, or thumbnails.
  - Screen capture is mitigated only partially: Windows display affinity and Android secure flags.
- **Rationale:** A filter can be bypassed; encryption can't. A passphrase is used because notes sync across devices, and keys tied to one device couldn't decrypt boxes created on another.
- **Alternatives considered:** a "skip encrypted boxes" filter; reusing the Microsoft/Google password (impossible under OAuth); click-to-unlock; a short PIN as the only key.

## 0010 — Copying from encrypted boxes
- **Date:** 2026-10-24
- **Status:** Active; refined by 0250; extended by 0289 (pending copies dropped on lock).
- **Decision:**
  - Every copy from an encrypted box is a secure copy with a visible countdown and a configurable timed clear.
  - The copy is excluded from clipboard history and cloud clipboard sync, using platform-specific mechanisms on Windows, macOS, KDE, Android and iOS.
  - The clipboard is cleared only if it still holds the app's item, and also on lock and on quit.
- **Rationale:** Limits how long copied secrets remain exposed.

## 0011 — AI content is untrusted
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - AI output is rendered as text; links and commands are never executed automatically.
  - Page content is treated as a possible prompt-injection path into a connected AI.
- **Rationale:** Prompt injection risk.

## 0012 — Integration security
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - Microsoft 365: delegated permissions only, least privilege.
  - Google: the `drive.file` scope; no Gmail integration.
  - OAuth tokens are stored in the OS keychain.
- **Rationale:** Least exposure. Restricted Google scopes trigger a recurring third-party security assessment.

## 0013 — Link boxes are generic
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:** A link box connects to any SharePoint list, Google Sheet, or URL, and the user chooses which field is the unique ID.
- **Rationale:** Works with any list, without hard-coding a particular organization's structure.

## 0014 — Notebook → section → page hierarchy
- **Date:** 2026-10-24
- **Status:** Superseded by 0025

## 0015 — Plain note boxes grow with content
- **Date:** 2026-10-24
- **Status:** Active; sizing superseded by 0039
- **Decision:** Clicking anywhere on a page creates a plain note box, which grows as content is added.

## 0016 — Ink anywhere on the page
- **Date:** 2026-10-24
- **Status:** Active; input rules superseded by 0033; drawing is delivered as a box module (0034)
- **Decision:** Drawing is possible anywhere on a page. A stroke creates a drawing box, or extends an existing one, and the box grows with the stroke. Drawing boxes can overlap other boxes.
- **Requirement:** no skipped or broken strokes, including fast, long strokes and strokes that cause a box to grow.
- **Implementation rules:**
  - The stroke in progress is drawn on a top overlay.
  - The canvas holds the pointer for the whole stroke.
  - Box and page bounds are updated when the stroke is committed, never by a rebuild under the pointer mid-stroke.
- **Input rules:**
  - A stylus inks, a finger pans, and a mouse or trackpad selects.
  - Devices without an active stylus get a draw-mode toggle.
- **Libraries:** perfect_freehand (MIT).

## 0017 — Tables and equations
- **Date:** 2026-10-24
- **Status:** Active; implemented by 0047, 0048 and 0055
- **Decision:** Text boxes support tables, plus inline and block LaTeX equations.
- **Notes:** Tables come from appflowy_editor's table block. Where the equation block's code will come from is open; see 0022.

## 0018 — Platforms and reference test devices
- **Date:** 2026-10-24
- **Status:** Active, extended by 0032 and 0129
- **Decision:**
  - Targets: Windows, macOS, Linux, iOS/iPadOS and Android.
  - Freeform drawing must be validated on a Windows pen tablet, an iPad with stylus, and an Android phone without an active stylus.
  - The macOS build must run on Intel Macs on macOS 12, the current Flutter minimum.
- **Notes:** Windows pen pressure, iPad stylus input rate and prediction, and Android drawing latency in Flutter are unverified.

## 0019 — Encryption scope
- **Date:** 2026-10-24
- **Status:** Active, extended by 0026
- **Decision:** Encrypted boxes are the main way to encrypt content. There is no app-wide encryption.
- **Rationale:** Content inherits the protections of wherever it's stored. Encrypted boxes cover what storage protections don't: AI, and anyone with access to the storage location.

## 0020 — Sync conflict handling, per box
- **Date:** 2026-10-24
- **Status:** Active; implemented by 0051–0053; refined by 0120 (how issues are shown and settled) and 0121 (additions on both sides merge); keeping a version of an encrypted box amended by 0252
- **Decision:**
  - Each box records its revision and the revision it was edited from. When two devices edit the same box from the same revision, the box is marked conflicted.
  - A conflicted box is highlighted, and so is its page tab. Opening it shows both versions side by side, labeled with device and time.
  - Resolution options: keep mine, keep theirs, keep both (the second version is placed as a new, movable box), or edit manually in a merge view.
  - Automatic rules:
    - Moves and resizes: last write wins.
    - Delete on one device versus edit on another: the edit is kept and flagged.
    - Drawing strokes: merged as a union.
    - Encrypted boxes: resolved only after unlocking.
    - AI can't write to a conflicted box.
  - Conflict copies created by cloud providers are detected and merged per box.
- **Rationale:** No silent data loss, and no whole-page conflict copies.

## 0021 — Open source under MPL-2.0
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - Noted is licensed under the Mozilla Public License 2.0.
  - Dependencies must use MPL-compatible licenses (MIT, BSD, Apache-2.0, MPL-2.0). GPL/AGPL code is used as reference only and is never copied.
  - Dependency licenses are audited before each release.
- **Rationale:**
  - Compatible with the editor dependency's license.
  - Keeps changes to Noted's own files open while allowing broader reuse.
  - Includes a patent grant and a warranty disclaimer.
  - Avoids GPL's whole-application copyleft and its friction with app-store distribution.
- **Alternatives considered:** Apache-2.0; GPL-3.0/AGPL-3.0.

## 0022 — Equation block sourcing
- **Date:** 2026-10-24
- **Status:** Superseded by 0048 (verified: the pinned `appflowy_editor` ships no math block; the block is built in-house on `flutter_math_fork`, Apache-2.0)
- **Note:** The AppFlowy application has a math block, but whether it ships in the `appflowy_editor` package is unverified. If it isn't in the package, the block will be built in-house on a permissively licensed renderer, following 0021.

## 0023 — Meeting box
- **Date:** 2026-10-24
- **Status:** Active (supersedes the earlier "pages per recurring meeting" concept)
- **Decision:**
  - A meeting box can be added to any page and links to a single meeting or to a series.
  - Pages are never created automatically for meetings.
  - A page's tab is highlighted while a meeting linked on that page is in progress.
- **Implementation (Microsoft Graph):**
  - The box stores the event ID, or `seriesMasterId` for a series.
  - Highlighting uses `calendarView`, matching occurrences and exceptions by `seriesMasterId`.
  - Permission: `Calendars.ReadBasic` (delegated).
- **Notes:** The Google Calendar equivalent (`recurringEventId`) is unverified.

## 0024 — Overlapping boxes; ink over encrypted boxes
- **Date:** 2026-10-24
- **Status:** Active; ink in an unlocked box amended by 0368
- **Decision:**
  - Boxes may overlap.
  - Ink drawn across an encrypted box is ordinary, unencrypted drawing-box ink that overlaps it.
  - To draw inside an encrypted box, the user clicks into the unlocked box first; those strokes are encrypted with the box. *(Amended by 0368: ink that starts in any unlocked encrypted box is refused, with a notice that offers Lock, clicked into or not. Ink that starts outside and crosses it stays ordinary ink. The eraser works.)*
- **Rationale:** Encrypted content is only ever created by an explicit action.

## 0025 — Page tree with elevation
- **Date:** 2026-10-24
- **Status:** Active (supersedes 0014)
- **Decision:**
  - The page is the default unit.
  - Any page can be elevated to a divider: a full page with its own canvas, plus subpages beneath it.
  - "Divider" is only the label for a page that has subpages, not a separate type.
  - Nesting depth is unlimited.
- **Rationale:** Structure is added only when content grows into it. A divider can hold its own content, for example shared reference material above its subpages.

## 0026 — Optional binders
- **Date:** 2026-10-24
- **Status:** Active (supersedes an earlier same-day version that required a binder at the top level); implemented without passwords, locking or encryption by 0049
- **Decision:** Binders are optional. Standalone pages use app-wide defaults and are stored locally unless configured otherwise. A binder is an environment that holds a page tree:
  - New pages inside a binder take the binder's defaults.
  - A cover page, visible while locked, shows title, description and owner (all editable) and the last-edited date (automatic).
  - Settings, available after unlocking: storage location, defaults, color, templates and password.
  - Each binder has a color applied to its navigation, and its own page templates.
  - Optional password, chosen per binder:
    - **Lock** (default): an in-app lock. The files stay readable at the storage location.
    - **Encrypt:** the files are encrypted at rest, with a warning when the storage is SharePoint or another organizational tenant.
  - A locked binder is invisible to AI. Once it's unlocked, page AI settings apply, and asking an AI to review a page inside a locked binder prompts an unlock.
  - For an encrypted binder, the app passes decrypted page content to the MCP server only while the binder is unlocked, filtered by page AI settings. The MCP server never holds the binder key.
  - Encrypted boxes keep their own keys and stay placeholders to AI even when the binder is unlocked.
- **Rationale:** Single-device local use doesn't need binders. Binders add value in multi-device setups and for projects that need their own environment. Encrypting files on organizational storage stops content inspection: eDiscovery and legal hold, DLP and retention labels, search, and assistant features. Lock mode provides protection without that conflict.

## 0027 — Configuration inheritance and exemptions
- **Date:** 2026-10-24
- **Status:** Active; storage prompt implemented by 0056
- **Decision:**
  - Every page has a configuration: storage location, AI setting, and other settings.
  - A page inherits its parent's configuration (a page, a binder, or the app defaults). An exemption overrides it for that page and everything below, until a lower page has its own exemption.
  - Creating a top-level standalone page prompts for a storage location.
  - Moving a page applies the new parent's configuration. When the storage location changes, the files move (copy, verify, delete). Moves made offline are queued. Exemptions travel with the page.
  - Each page file records its own parent, and each device rebuilds the tree from the pages it can reach.
  - A page stored somewhere a device can't reach is shown greyed out as "on another device".

## 0028 — AI read scope per page
- **Date:** 2026-10-24
- **Status:** Active; the setting implemented by 0100 (now 0109), reading by the MCP server by 0101 and 0110, writing and the AI-authored tag by 0104, 0106 and 0108
- **Decision:**
  - Each page's AI setting is one of:
    - **Off:** no AI boxes, and the page is invisible to MCP.
    - **Box only:** an AI reads and writes only its own boxes.
    - **Whole page:** an AI reads every box and writes only to its own boxes.
  - The setting follows configuration inheritance (0027).
  - AI tokens carry identity only and are revocable. The MCP server checks the page setting on every request.
  - Link and meeting boxes are exposed to AI only as cached values, never fetched live; the MCP server holds no OAuth tokens.
  - Other AI boxes on the page are tagged as AI-authored.
- **Rationale:** Per-page control over what an AI can see, without letting AI access reach into connected services.

## 0029 — Envelope encryption and passphrase scope
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - Each encrypted box has its own random data key, which is wrapped with a passphrase-derived key (Argon2id). Content is encrypted with AES-256-GCM or XChaCha20-Poly1305.
  - Moving a box between passphrase scopes re-wraps only its data key.
  - There is one passphrase per binder, plus an app-wide passphrase for standalone pages. An exemption can carry its own passphrase, which applies to that page and everything below it.
- **Rationale:** Moves are instant and never re-encrypt content.
- **Alternative considered:** re-encrypting content on every move.

## 0030 — reMarkable integration
- **Date:** 2026-10-24
- **Status:** Deferred
- **Note:** Planned as a later phase:
  - Push a blank page to the tablet.
  - Return its handwriting into a reMarkable box.
  - Push typed text back to the tablet.

  reMarkable strokes will use the same stroke model as drawing boxes. The tablet's file format is proprietary, and no Dart parser is known.

## 0031 — Name and description
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - The application and repository are named **Noted**. The Apple App Store listing will use a variant of the name, because "Noted" is already in use there.
  - Description: "Noted is an open-source, OneNote-style notebook for Windows, macOS, Linux, iOS and Android. Pages are freeform canvases: type or draw anywhere, nest subpages under any page, and add special boxes for meetings, linked tasks, any AI, or encrypted text AI can't read. Notes stay as plain files wherever you store them."

## 0032 — macOS reference device
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:** The macOS reference test device is a Mac Pro (Late 2013): Intel Xeon, AMD FirePro graphics, running macOS 12 Monterey, the last officially supported release for that model. macOS testing on this device takes place after the initial prototypes, which run on Windows, iPadOS and Android.
- **Rationale:** It confirms the app installs and runs on older Intel hardware at Flutter's current minimum macOS version (12.0).

## 0033 — Tool-based input rules
- **Date:** 2026-10-24
- **Status:** Active (supersedes the input rules in 0016; stylus rule settled by 0130)
- **Decision:** The action an input performs depends on the selected tool, not on the device, following OneNote's Draw model.
  - **Draw tool:** mouse, trackpad, finger and stylus all draw.
  - **Select or type tool:** mouse, trackpad and finger select or type.
  - A stylus may default to ink in any mode.
- **Rationale:** Drawing with a mouse is a standard workflow. A rule based on device type would block it.

## 0034 — Boxes as modules (two stages)
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:** Base Noted consists of the canvas, the page tree, binders, plain note boxes, storage and sync. Every other box type is a module that can be switched on or off, and all of them implement a single versioned Box API. The API defines:
  - type ID and data fields
  - rendering and editing
  - conflict merge
  - AI exposure
  - required permissions
  - settings
  - snapshot (0035)

  Delivery is in two stages:
  - **Stage 1, compiled modules:** first-party boxes (AI, encrypted, link, meeting, drawing, reMarkable) are compiled modules. New box types are added in source, by contribution or fork, using a published template and guide. Box contributions require security review, because compiled modules run with full app privileges.
  - **Stage 2, downloadable boxes:** a sandboxed plugin host, itself delivered as one more box type, loads box modules at runtime. The planned sandbox is WebAssembly. Each downloadable box declares the permissions it needs, and the user approves them at install. A downloadable box can access only its own data, never encryption keys, encrypted boxes or other boxes, and is subject to the same AI exposure rules as any other box. Installation is from a file or URL initially.
- **Rationale:** Supports both contribution in source and runtime extension. The plain note box is the first module built on the Box API, so the API is proven before external authors rely on it.
- **Constraints:** App Store guideline 2.5.2 restricts downloading code that adds features, so iOS builds may ship without the stage-2 host or with a restricted one. Google Play policy on downloaded executable code may also apply. Whether either covers sandboxed WebAssembly is unverified. Desktop platforms have no store restriction.

## 0035 — Box snapshots and untouched pass-through
- **Date:** 2026-10-24
- **Status:** Active; its rule that a conflict on a box the device can't run waits for a supporting device is superseded by 0120 (keep one version or place both, from snapshots)
- **Decision:**
  - Each box stores a read-only snapshot (text, an image, or both) alongside its data. The snapshot is updated whenever the box is edited on a device that supports it.
  - A device that cannot run a box type shows the snapshot read-only, marked as editable on other devices. This applies to a module that is switched off, a platform without the plugin host, or a box type that isn't installed or comes from a newer app version.
  - The core never parses, rewrites or removes data from box types it doesn't support. That data passes through sync, decryption and re-encryption byte-for-byte.
  - Snapshots follow the encryption of their box and binder, and are never stored in plaintext.
  - A conflict on a box the device can't run keeps both versions until a supporting device resolves it.
- **Rationale:** Content stays visible and is never lost on devices that can't run a given box type.

## 0036 — Prototype sequence and development setup
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - The primary development and test machine is a Windows laptop without pen input. Development uses Claude Code with the local Flutter toolchain.
  - Prototype 1 covers the canvas, the page tree, the Box API, plain note boxes and editor boxes, validated on that machine.
  - Drawing is then added as a box module. Pen and touch validation on a Windows pen tablet, an iPad and an Android phone comes after that.
  - Prototype 1 is built by a single agent. Later phases, whose modules can be built in parallel, use a coordinating agent with separate writer and reviewer agents. Security-critical modules (encryption, the MCP boundary, clipboard handling) are written and reviewed by the most capable model.
- **Rationale:** The core canvas is tightly coupled and most of it can be evaluated without pen hardware. Parallel agents pay off once modules have clear boundaries.

## 0037 — appflowy_editor pinned to an upstream commit
- **Date:** 2026-10-24
- **Status:** Active
- **Decision:**
  - `appflowy_editor` comes from the upstream Git repository (AppFlowy-IO/appflowy-editor) at commit `01eccc6ee36bd07698bd80915289fe7070478cd2`, not from pub.dev.
  - Only the plain note box module depends on it directly; the app gets the editor's localization delegates through that module.
  - Noted returns to a pub.dev release once one includes the fix, and the dependency license audit is re-run then.
- **Rationale:**
  - The latest pub.dev release, 6.2.0, doesn't compile with Flutter 3.47. Flutter added `TextInputClient.onFocusReceived`, and the editor's `DeltaTextInputClient` mixin implements that interface without the new method.
  - The upstream main branch includes the fix. It is versioned 6.1.0 and has diverged from the 6.2.0 release.
  - The license is unchanged: the MPL-2.0 option of the dual license (0004, 0021).
- **Alternatives considered:**

| Option | Reason not chosen |
|---|---|
| Vendor 6.2.0 with a one-line patch | Carries a vendored copy in a new top-level directory until upstream releases. |
| Pin an older Flutter SDK | Changes the development setup and holds Flutter back. |

## 0038 — Page storage location for Prototype 1
- **Date:** 2026-10-24
- **Status:** Active; the default page folder became a setting in 0084; amended by 0161
- **Decision:**
  - Prototype 1 stores pages as `<pageId>.canvas` files in one local folder: `%APPDATA%\Noted\pages` on Windows, `~/.noted/pages` on other platforms.
  - `--dart-define=NOTED_PAGES_DIR=<path>` overrides the folder.
  - The storage locations of 0007 and the storage prompt of 0027 come in later phases.
- **Rationale:** The Documents folder is often redirected into a cloud-synced folder, and sync is out of scope for Prototype 1.
- **Alternatives considered:** the Documents folder.

## 0039 — Box resizing and auto height
- **Date:** 2026-10-24
- **Status:** Active (supersedes the sizing rules in 0005 and 0015)
- **Decision:**
  - Every box, including the plain note box, resizes horizontally and vertically with the same handles: left, right and bottom edges, and bottom corners.
  - A box whose type grows with its content (the plain note box) grows until the user resizes its height. From then on it keeps the set height and scrolls internally when its content overflows.
  - Double-clicking the bottom edge returns the box to growing with its content.
  - Changing only the width keeps a growing box growing.
  - The setting is stored per box as `"fixedHeight": true` in the box's `noted` header; absent means false. Page-level undo restores it together with the box's bounds.
  - Ctrl+wheel over a box that scrolls internally zooms the canvas; the wheel alone scrolls the box.
- **Rationale:** One resize behavior for every box, while a new note still sizes itself to what is typed.
- **Alternatives considered:** plain note boxes that only grow (0015); fixed size and internal scrolling for special boxes only (0005).

## 0040 — Box API 0.2: canvas tools and content diffs
- **Date:** 2026-10-25
- **Status:** Active; extended by 0062 (Box API 0.3)
- **Decision:**
  - The Box API is at version 0.2. While the major version is 0, a module must target the host's exact version.
  - **Canvas tools:** a module can add tools to the canvas, each with an id, label, icon, keyboard shortcut, cursor and toolbar options.
    - While a tool is active, it receives every pointer that goes down on the canvas (any button but the middle one) as a session: start, updates, end or cancel.
    - The session paints its live feedback on an overlay above every box.
    - Boxes receive no pointer input while a tool is active. Wheel, Ctrl+wheel, middle-drag and touchpad gestures still pan and zoom the canvas.
    - Page bounds stay fixed until the session ends (0016).
    - The select/type tool is built in and selected with V or Escape.
  - **Content diffs (`BoxEdit`):** a module can record a change to a box's content in page-level undo as a diff it defines. The core replays the diff through the box's codec without inspecting it, and restores the box's bounds if the edit changed them.
  - **`delete(undoTo:)`:** a tool that empties a box before deleting it passes the box as it was. One undo then restores the box with its content.
- **Rationale:** Drawing is a module (0034), and ink anywhere (0016) needs input across the whole canvas without the core knowing about strokes. Undo as diffs avoids keeping copies of large box content in memory.
- **Alternatives considered:** page undo that stores full copies of box content; a separate undo stack inside each module.

## 0041 — Drawing box data format
- **Date:** 2026-10-25
- **Status:** Active; amended by the build team, run 2026-12-30-02: the merge of `origin` and of unknown fields (0347)
- **Decision:**
  - Type `noted.drawing`, data version 1. The data has three fields:
    - `origin`: `[x, y]`.
    - `strokes`: each stroke has `id`; `tool`; `color` (`#AARRGGBB`); `size` (width in page pixels); `pressure` (whether the device reported pressure); `t0` (start time, milliseconds since the epoch); and `pts`, a flat list of x, y, pressure and time for every point. x and y are content coordinates rounded to 0.1 px, pressure is rounded to 0.01, and time is milliseconds since `t0`.
    - `erased`: the ids of deleted strokes.
  - A point is drawn at: the box's top-left corner, plus `origin`, plus the point, minus the box's internal scroll offset. Growing a box to the left or upward changes only `origin`; strokes are never rewritten.
  - Strokes are kept in order of `t0`, then `id`.
  - Merge: the union of strokes by id, minus every id either side erased. The box's place on the page and its edges are merged together with `origin` (`BoxCodec.mergeFrame`), so ink stays where it was drawn and strokes added on either side are inside the box (0347). Unknown fields are kept; changed differently on both sides, the box is conflicted (`packages/boxes/drawing/test/drawing_unknown_fields_test.dart`, "an unknown key is the side's that changed, added or removed it", "an unknown key both changed differently is a conflict").
  - A drawing box has no text snapshot, and an AI sees only a "Drawing" placeholder. Where its image snapshot is stored is not decided yet (see Open items).
- **Rationale:**
  - The stroke model is meant to be shared with reMarkable strokes (0030).
  - Erased ids keep a union merge (0020) from bringing erased strokes back.
  - Storing strokes relative to an origin keeps growth and box moves from rewriting stroke data.
- **Alternatives considered:**

| Option | Reason not chosen |
|---|---|
| Strokes in page coordinates | Moving a box would rewrite every stroke. |
| No record of erased strokes | A union merge would bring erased strokes back. |

## 0042 — Adding strokes to drawing boxes
- **Date:** 2026-10-25
- **Status:** Active
- **Decision:**
  - A stroke that starts inside a drawing box, or within 32 page pixels of one, is added to the topmost such box, which grows to fit it. Any other stroke starts a new drawing box, which may overlap other boxes (0024).
  - The 32 px join distance is a constant (`joinDistance`), to be tuned through use.
  - A stroke that runs past the edge of a resized drawing box grows the box. Resizing a drawing box only crops the visible area; the rest scrolls with the wheel or a two-finger touchpad scroll, using the select tool.
- **Rationale:** Handwriting of nearby words and shapes stays in one box, and a drawing never loses ink to a resize.
- **Alternatives considered:** a new box for every stroke; adding to a box only when the stroke starts inside it.

## 0043 — Auto-scroll while using a canvas tool
- **Date:** 2026-10-25
- **Status:** Active; amended by the build team, run 2026-12-30-02: sides with nothing further
- **Decision:**
  - The live feedback of a tool session, such as the stroke being drawn, is clipped to the canvas. It never paints over the page tree or other UI.
  - When the pointer is within 40 screen pixels of a canvas edge, or past it, the canvas pans toward that edge. The speed grows with the distance into or past the edge: 600 px/s at the edge, up to 3000 px/s.
  - Towards a side with nothing further on the page, it pans only from an outer band: 16 px for pen and finger where the canvas meets the window's edge, 1 px otherwise (`packages/noted_canvas/test/canvas_tool_test.dart`, "near an edge with nothing further the canvas stays, and so does the ink", "with nothing further a ${kind.name} pans in the outer $outer px at the window, with $sidebar px beside the canvas").
  - While the canvas pans, the session keeps receiving samples at the pointer's position, in page coordinates.
  - During a session, the pan bounds include everything the view has shown in that session, so a stroke can continue into new space.
- **Rationale:** A stroke can carry on past the visible area without lifting the pen, as a text selection does in a document.
- **Alternatives considered:** no auto-scroll, with strokes ending at the canvas edge; auto-scroll at a fixed speed.

## 0044 — Caret handling in the plain note box
- **Date:** 2026-10-25
- **Status:** Active
- **Decision:**
  - `appflowy_editor`'s auto-scroll is switched off in plain note boxes. The note box keeps the caret visible itself: after each selection change in a fixed-height note, if the caret is outside the visible area, the note scrolls once, just enough to show it, with a 4 px margin.
  - The caret is measured from its own block, so this works at any canvas zoom.
  - Arrow up and arrow down, with and without Shift, are replaced with versions that work at any zoom.
  - Trade-off: dragging a text selection past the edge of a fixed-height note doesn't scroll it. The wheel, touchpad, arrow keys and typing do.
- **Rationale:**
  - `appflowy_editor` keeps a 220 px square around the caret in view. In a smaller viewport, its auto-scroller scrolls up and down without end, which froze the app.
  - Its caret rectangle and its document hit test use unscaled sizes on a zoomed canvas, so its auto-scroll aims at the wrong place and its arrow keys skip or repeat lines when zoomed out.
- **Alternatives considered:** keeping appflowy's auto-scroll with a smaller square (it still aims at the wrong place when zoomed); no internal scrolling in notes.
- **Notes:** The zoom problems are to be reported upstream to appflowy-editor.

## 0045 — Two-finger touchpad scrolling over boxes
- **Date:** 2026-10-25
- **Status:** Active
- **Decision:**
  - A box that can scroll its content claims a two-finger touchpad gesture when the gesture starts over it. The box scrolls, and the canvas doesn't pan for that gesture.
  - For a claimed gesture, the canvas only zooms on a pinch.
  - A box that has nothing to scroll doesn't claim the gesture, so the canvas pans as usual.
  - It applies to fixed-height note boxes with overflowing text, and to cropped drawing boxes with hidden ink.
  - It doesn't apply while a canvas tool is active, because boxes then receive no pointer input (0040).
- **Rationale:** A touchpad scroll arrives as pan/zoom gesture events rather than wheel events. Flutter doesn't decide between nested widgets for those, so the canvas panned while a note scrolled. A claim gives the touchpad the same behavior as the wheel.
- **Alternatives considered:** letting the canvas always pan (the box and canvas move together); letting a box take the pinch too (pinch-to-zoom would stop working over boxes).

## 0046 — Page tree management in the sidebar
- **Date:** 2026-10-25
- **Status:** Active
- **Decision:**
  - The sidebar supports creating pages and subpages, renaming, deleting, moving up and down, indenting (under the sibling above) and outdenting (after the parent).
  - Every action is in a page's right-click menu and its "⋯" menu. Items that don't apply are disabled.
  - **Drag-and-drop** onto a row:
    - the top quarter places the page before that row
    - the middle half places it inside, as the row's last subpage, which makes that row a divider (0025)
    - the bottom quarter places it after.
  - Dropping on the empty area below the list moves the page to the end of its location's top level. A drop indicator shows the result.
  - A page can't be moved under itself or one of its own descendants. Subpages move with their page.
  - Moving within a location changes only the page's `parentId` and `order` header values. Siblings are renumbered, and only pages whose parent or order changed are written. The open page changes through its canvas controller.
  - **Delete** asks for confirmation, then shows an Undo snackbar for 10 seconds. Undo writes the deleted page and its subpages back exactly and reopens the page that was open. Only the most recent delete can be undone.
  - Dividers collapse and expand; the state lasts for the session.
- **Rationale:** Structure is added and changed where it is shown, and a mistaken delete can be reversed.
- **Alternatives considered:** a multi-level delete undo history; press-and-hold before a drag starts (it slows down mouse use).

## 0047 — Tables in note boxes
- **Date:** 2026-10-25
- **Status:** Active (implements the table part of 0017)
- **Decision:**
  - Note boxes use `appflowy_editor`'s own table block, inserted with the `/` menu's "Table" item. The box grows to fit the table.
  - In the text snapshot (0035), a table gives one line per row, with cells joined by ` | `.
- **Rationale:** The table block ships with the editor already in use (0004).

## 0048 — Equations in note boxes
- **Date:** 2026-10-25
- **Status:** Active (implements the equation part of 0017; supersedes 0022)
- **Decision:**
  - The pinned `appflowy_editor` has no math block, so the equation components are built in-house against its public block API. No AppFlowy application code is used.
  - Rendering uses `flutter_math_fork` (Apache-2.0; its bundled KaTeX fonts are MIT).
  - **Block equation:**
    - Stored as `{"type":"math_equation","data":{"formula":"<LaTeX>"}}`.
    - Inserted with the `/` menu's "Equation" item, or by typing `$$` and a space.
  - **Inline equation:**
    - Stored as a one-character U+FFFC text run with the attribute `"formula":"<LaTeX>"`.
    - Inserted by typing `$<LaTeX>$`. A formula that is empty, or starts or ends with a space, isn't converted, so amounts like "$5 and $10" stay as text.
  - Clicking an equation opens a dialog with a live preview. Invalid LaTeX shows an error placeholder.
  - In the text snapshot, block equations appear as `$$<LaTeX>$$` and inline ones as `$<LaTeX>$`.
  - Equations also work inside table cells (0055).
  - The note data version stays 1.
- **Rationale:** The editor package has no math block, and `flutter_math_fork` is a maintained renderer under a permitted license (0021).
- **Alternatives considered:** the AppFlowy application's math block (AGPL, not permitted).

## 0049 — Optional binders, without passwords
- **Date:** 2026-10-25
- **Status:** Active (implements 0026 except passwords, locking and encryption); "New binder asks for a folder" superseded by 0084; failed-move rollback amended by 0124; a binder that comes back reopens its page, amended by 0165; the move (copy, verify, delete) superseded by 0186
- **Decision:**
  - **Creating a binder:** "New binder" asks for a folder. A folder that already has a binder file is opened, never overwritten. Otherwise a binder file is created, and any page files already in the folder become its pages.
  - **Cover page:** title, description and owner are editable. It also shows last edited (the latest change to the binder's files), the storage folder, and a color chosen from an 8-color palette. The color is applied to the binder's sidebar entries.
  - **Sidebar:** standalone pages first, then one collapsible section per binder. Every page operation (0046) works inside a section.
  - New pages in a binder are saved in its folder. Subpages are saved in their parent's folder (0027).
  - **Moving into or out of a binder:** dragging a page onto a binder header or into another location moves its file and its subpages' files:
    1. Each file is written to the target folder, read back and compared byte for byte.
    2. Only when every file checks out are the source files deleted.
    3. On any failure, the copies are removed and the sources stay.
  - A listed binder folder that is missing, or has no binder file, is shown greyed as unavailable and is never recreated. "Remove from sidebar" never deletes files.
- **Rationale:** Binders are optional (0026). Verifying every copy before deleting anything means a move can't lose or split a page tree.
- **Alternatives considered:** deleting each source right after its own copy is verified (a failure partway would leave a tree split across two folders).

## 0050 — Binder file and binders.json
- **Date:** 2026-10-25
- **Status:** Active; the damaged-binder display is superseded by 0060; the corrupt-list rename is superseded by 0146; binder-file writes and a missing or foreign binder file amended by 0165; `binders.json` gains `keptCopies` and `heldTitles`, and a binder arriving in a folder recovery keeps edits for isn't listed: 0355
- **Decision:**
  - **The binder file:** `noted-binder.json` in the binder folder: `{"format":1,"binderId":"<16 hex>","title":"…","description":"…","owner":"…","color":"#AARRGGBB","created":<ms since the epoch>}`.
    - It is read and written so unknown fields round-trip byte for byte.
    - A file with a newer format, a missing `binderId` or invalid JSON is shown as "Can't open" and never written.
  - **The binder list:** the binder folders the app knows are listed in `binders.json` in the app settings folder (`%APPDATA%\Noted\binders.json` on Windows, `~/.noted/binders.json` elsewhere), next to the default pages folder: `{"format":1,"binders":["<absolute folder path>", …]}`.
    - Unknown fields are kept.
    - A corrupt list is renamed to `binders.json.bad` before it is replaced.
  - **Watching:** `noted-binder.json` is watched like page files (0051). Cover edits made on another machine reload the sidebar and the open cover; a field with unsaved typing keeps the typing.
    - A damaged or newer file makes the binder "Can't open" without rewriting it.
    - A deleted file makes the binder unavailable, and a readable file brings it back.
- **Rationale:** A binder carries its own description in its folder, so it travels with the folder to other machines and storage locations.
- **Alternatives considered:** keeping binder settings only in the app's settings (they would not travel with the folder).

## 0051 — External file changes and per-box merging
- **Date:** 2026-10-25
- **Status:** Active (implements 0020); refined by 0120 (the manual-edit merge view is removed; the issue sequence replaces the badge) and 0121; unreadable replacements of the open page amended by 0124; mixed foreign and Noted nodes amended by 0128; node order amended by 0132 and 0134; content under an equal revision amended by 0203; a save's expected file text amended by 0207; the frame of a drawing, or of a box without a codec here, in a conflict amended by 0347; amended by 0371
- **Decision:**
  - **Watching:** every storage folder is watched. A changed page file is checked after 300 ms.
    - The app recognises its own writes by their exact text and ignores them.
    - A page that isn't open is re-read into the tree: new, changed, deleted or unreadable files.
    - Before each save of the open page, an unseen change on disk is merged rather than overwritten.
    - A deleted file keeps the open page, which the next save writes again.
  - **Three-way merge** (the open page): base is the page as last read or written by this app, mine is the page in memory, theirs is the file on disk.
    - **Content**, by `rev`: if only one side changed, that side wins. If both changed, the box type's merge is used (drawings merge as a union, 0041). Otherwise the box is conflicted: this device's version is kept and the other is recorded.
    - **Position, size and `fixedHeight`:** last write wins. When both sides changed them, this device's values are kept, because its next save is the later write.
    - **Additions** are kept.
    - **A delete on one side against an edit on the other** keeps the edit and flags it.
    - **Page header fields** are merged field by field.
    - Untouched nodes are written back verbatim.
  - **Conflict record:** a conflicted box records the other version in its `noted` header, as `"conflicts":[{"node":<the other version's whole node, verbatim>,"at":<ms>,"device":"<computer name>"}]`, or `{"deleted":true,"at":<ms>}` when the other side deleted the box. A device that can't run the box carries the field through unchanged.
  - **Conflict view:** a conflicted box has an amber frame and a "Conflict" badge, and its page has an amber dot in the sidebar. The badge opens both versions side by side, labelled with device name and time.
  - **Resolutions:** keep mine, keep the other version, keep both (the other version becomes a new box beside it), or edit manually. Edit manually shows both versions side by side in the box module's own editor; "Use this version" saves that pane as the resolution. Delete conflicts offer keep box or delete box. Each resolution is one undo step.
- **Rationale:** Pages can live in synced folders (0007) without whole-page conflict copies or silent data loss (0020).
- **Alternatives considered:** reloading the file over local edits; making every change made on both sides a conflict, including position (0020 rules last write wins for moves and resizes).

## 0052 — Device and time stamps on box content
- **Date:** 2026-10-25
- **Status:** Active
- **Decision:**
  - Each write of a box's content records `"device":"<computer name>"` and `"at":<ms since the epoch>` in the box's `noted` header. On Windows, the computer name comes from `Platform.localHostname`, falling back to `COMPUTERNAME`.
  - A write without a known device removes both fields, so the header never describes older content.
- **Rationale:** The conflict view labels each version with its device and time (0020, 0051).

## 0053 — Cloud conflict-copy files (OneDrive)
- **Date:** 2026-10-25
- **Status:** Active; extended by 0120 (landed boxes); deletion of a copy amended by 0124 and 0183; verification amended by 0132; other providers amended by 0163; conflict-copy names amended by 0171; the merged header's AI access amended by 0183; "same `rev`: the same version" amended by 0199 (also the same content); the header of an open page's own-copy merge amended by 0200; a page with no base amended by 0209; the original's page id checked by 0218; a copy whose original can't be told amended by 0232; unreadable recorded versions and mutual ancestry amended by 0306
- **Decision:**
  - **Detection:** a file `<stem>-<suffix>.canvas` is a conflict copy when `<stem>.canvas` exists in the same folder and both have the same page id. OneDrive appends `-<COMPUTERNAME>`, then `-<COMPUTERNAME>-<n>`. This naming is *unverified*, so a broader suffix pattern is accepted. *(Amended by 0171: the recognised suffixes now also include Drive for desktop ` (n)`, Nextcloud ` (conflicted copy …)`, older ownCloud `_conflict-…` and Finder-style ` n`, and every combination of suffixes is tried, shortest stem first. A chosen file (0137, 0149) is never a copy and is preferred as the original.)*
  - **Merge**, box by box into the original. There is no common base, so revisions decide:
    - same `rev`: the same version *(amended by 0199: and the same content)*
    - the copy's `baseRev` is the original's `rev`: take the copy
    - the reverse: keep the original
    - otherwise: keep the original and record the copy in `conflicts` (0051).
  - Boxes on only one side are kept, and the page header is the original's, except AI access, which is the stricter of the two (amended by 0183).
  - **Removing the copy:** the merged original is written, read back and verified. Only then is the copy deleted (amended by 0183: it is first kept in recovery, until a later read shows the page still holds it), including when the merge recorded conflicts, because those keep the copy's versions. A failed merge keeps the copy, lists it under "Can't open", and is retried on its next change.
  - Copies found at startup, when a binder opens, or by the watcher all go through the same path. Other providers' naming is not handled yet. *(Amended by 0171: other providers' naming is handled for the cloud names listed there.)*
- **Rationale:** OneDrive keeps both versions of a file edited on two machines before syncing. Merging per box keeps both without leaving a duplicate page.
- **Alternatives considered:** showing the copy as a separate page (duplicate page ids); deleting the copy only when the merge has no conflicts (the copy would be merged again on every scan).

## 0054 — Desktop and Start menu shortcuts
- **Date:** 2026-10-25
- **Status:** Active; extended by 0063 and 0136 (file associations)
- **Decision:** On the development machine, shortcuts named "Noted" on the Desktop and in the Start menu point to the release build, `app\build\windows\x64\runner\Release\noted.exe`, and use its icon. The release exe is rebuilt after each change to the app, so the shortcuts always launch the current build.
- **Rationale:** Hands-on testing of the current build without a terminal.

## 0055 — Formulas and equations in table cells
- **Date:** 2026-10-25
- **Status:** Active; copy behavior extended by 0061; amended by 0161; imported table text starting with `=` kept as text by 0191
- **Decision:**
  - **Equations:** block and inline equations work inside table cells, with the same dialog and rendering as in notes (0048). A block equation replaces the cell's paragraph; emptying or cancelling it reverts the cell to text.
  - **Formulas:** a cell whose text starts with `=` is a formula. It shows its result while the caret is elsewhere and its formula while the caret is in it. Errors show in red.
  - **Evaluator:** in-house, in pure Dart, in the note module.
    - References: `A1` (with optional `$` markers) and `A1:B3` ranges, within the same table.
    - Operators: `+ - * /` and `^` (left-associative; unary minus binds tighter, so `-2^2` is 4, as in Excel), `&`, `%`, comparisons and parentheses.
    - Functions: SUM, AVERAGE, MIN, MAX, COUNT, ROUND, ABS and IF (only the chosen branch is evaluated).
  - **Errors:** `#REF!`, `#DIV/0!`, `#VALUE!`, `#NAME?`, `#NUM!` and `#CYCLE!`, plus `#ERROR!` for a formula that can't be parsed. The evaluator never throws.
  - **Recalculation:** every change to a table recomputes its formulas, in dependency order.
  - **Inserted and deleted rows and columns:** detected by comparing the table's layout before and after the change. References shift, references to a deleted row or column become `#REF!`, and the rewrite is part of the same undo step.
  - **Storage:** the formula stays in the cell's text, and the last computed value is stored with it as `"formulaValue":"<text>"` in the cell paragraph's data, without adding undo steps. The text snapshot shows values, so other JSON Canvas readers and AI see results.
  - While the caret is in a table, column letters and row numbers show around it. They are not part of the document.
  - **Out of scope:** references to other tables or pages, number formatting, sorting, charts, and import or export.
- **Rationale:** Simple calculations inside notes, with results readable outside the app.
- **Alternatives considered:** a third-party formula library (an in-house evaluator keeps the behavior and error values under control); storing only formulas (readers without the app would see no results).

## 0056 — Storage choice for standalone pages
- **Date:** 2026-10-25
- **Status:** Active (implements the storage prompt of 0027); the refusal of cross-folder nesting is superseded by 0059; the prompt when creating a top-level standalone page is superseded by 0084
- **Decision:**
  - Creating a top-level standalone page asks where to store it. The options are:
    - the default folder (preselected, so Enter accepts it)
    - every other standalone folder already in use
    - "Choose another folder…".
  - Subpages and pages in binders inherit their location without asking.
  - Extra standalone folders are remembered as `"standaloneFolders":[…]` in `binders.json` (0050).
    - Their pages join the one "Pages" tree, are watched (0051), and support every page operation.
    - A missing folder stays listed as unavailable.
  - A binder folder can't be chosen. Nesting a page under a page in another standalone folder is refused; pages move between folders only into or out of binders (0049).
- **Rationale:** A standalone page can be stored where the user wants it (0027), without a choice for every subpage.
- **Alternatives considered:** asking for every new page; moving files between standalone folders when nesting (more file moves for a rare case).

## 0057 — Templates, first level
- **Date:** 2026-10-25
- **Status:** Active. Extended by 0263.
- **Decision:**
  - **File:** one JSON file per template, `<templateId>.notedtemplate`: `{"format":1,"templateId":"<16 hex>","kind":"page"|"binder","name":"…","created":<ms>,"extensions":{},…}`.
    - A page template adds `"page":<a complete page file object>`.
    - A binder template adds `"binder":{"title","description","owner","color"}` and `"pages":[<page file objects>]`, linked by `parentId`.
  - `extensions` is reserved for later content such as AI rules and skills. It and any unknown fields are kept verbatim. A newer format or unreadable file is listed and never overwritten.
  - **Storage:** app-wide templates live in `templates/` next to `binders.json`. Each binder's page templates live in `<binder folder>/templates/`. Binder templates are stored app-wide, because they describe a new binder.
  - **Saving:**
    - "Save as template" on a page saves its boxes and their contents, without subpages, to the binder or app-wide.
    - "Save binder as template" saves the binder's settings, color and page tree.
  - **Using:** "New page from template", "New subpage from template" and "New binder from template" create new page, box and binder ids, remap parent links, and drop conflict records. Templates can be deleted from the picker.
  - The format is described in the doc comment of `packages/noted_core/lib/src/template/template.dart`.
- **Rationale:** Repeated page layouts and binder structures can be reused. A plain, documented format leaves room for templates to carry AI rules and skills later.
- **Alternatives considered:** templates as ordinary pages in a special folder (no place for template metadata or extensions).

## 0058 — Dark mode
- **Date:** 2026-10-25
- **Status:** Active; color roles and the border contrast rule superseded by 0071; default theme for new profiles amended by 0167; new-profile default also depends on page and binder data (0170)
- **Decision:**
  - **Theme setting:** Light, Dark or Follow system, saved per device in `settings.json` in the app settings folder (next to `binders.json`, 0050): `{"format":1,"theme":"system"|"light"|"dark"}`.
    - The default is Follow system, which tracks the OS theme while the app runs.
    - Unknown fields are kept. A corrupt file gives the defaults and is left alone until the setting is changed.
    - The setting is changed from a gear menu at the bottom of the sidebar and applies at once.
  - **No hard-coded colors:** every UI color comes from `ThemeData`/`ColorScheme`, with a `NotedColors` theme extension for app-specific roles (default ink, conflict frame and badge, grid labels, formula errors, the debug readout, the eraser ring, muted text).
  - **What it covers:** the canvas, sidebar, box chrome, toolbars, menus and dialogs, the `appflowy_editor` text and blocks (including tables and the `/` menu), equations and the formula grid.
  - **Ink:** strokes stored in the pen's default color (`#FF202124`) draw black in light mode and white in dark mode, in the box, the live stroke and the color swatch. Every other stored color is drawn as stored. Stored values never change with the theme, so no page-format change.
  - **Binder colors:** shown with HSL lightness adjusted until they reach 3:1 contrast against the surface they sit on. The stored value is unchanged. Text next to binder colors uses the theme's text colors.
  - **Contrast:** text meets WCAG AA (4.5:1), and handles, borders and other UI components meet 3:1, in both themes. Greyed rows for inactive pages are exempt, as inactive UI in WCAG.
  - **Box API:** `ToolContext` gives tool sessions the theme's brightness and `NotedColors`, so live feedback matches the theme. This is additive to 0040.
- **Rationale:** Comfortable use in dark environments. Treating the default value as adaptive keeps existing drawings readable in both themes without changing the format.
- **Alternatives considered:** a new "adaptive ink" marker in stroke data (a page-format change); storing the theme in `binders.json` (it describes storage, not appearance).

## 0059 — Moving pages across standalone folders
- **Date:** 2026-10-25
- **Status:** Active (supersedes the refusal of cross-folder nesting in 0056); failed-move rollback amended by 0124; the move algorithm superseded by 0186
- **Decision:**
  - Nesting a page under, or placing it before or after, a page in a different standalone folder moves the page's file and its subpages' files into that folder.
  - It uses the same copy, read-back-and-compare, delete-the-sources algorithm as binder moves (0049). On any failure the copies are removed and the sources stay.
  - Dropping a page on the "Pages" header keeps it in its own folder, at the top level.
- **Rationale:** A page's parent must be in the same location, and moving the files keeps that rule without refusing a natural drag.
- **Alternatives considered:** refusing the move (0056).

## 0060 — Damaged binder file display
- **Date:** 2026-10-25
- **Status:** Active (supersedes the damaged-binder display in 0050); "returns to normal" read by 0165 as the binder's own file
- **Decision:**
  - When a binder's `noted-binder.json` can't be read (invalid JSON, a newer format, or no id), at startup or when the watcher sees it change, the binder stays in the sidebar labelled "Binder file can't be read".
  - Its pages are listed greyed and read-only. A page opens in a read-only view with a banner: no editing, box creation, tools, moving, renaming, deleting or saving.
  - Nothing is written to the binder folder while the file is damaged.
  - When the file becomes readable again, the binder returns to normal. A deleted binder file still makes the binder unavailable (0050).
  - The canvas has a read-only mode for this: every edit, gesture, tool and save is blocked, and boxes are drawn with their module's read-only view.
  - The same read-only view is used for an open page whose standalone folder disappears while the app runs.
- **Rationale:** A damaged binder file shouldn't hide the binder's pages or risk writing over them before the file is fixed.
- **Alternatives considered:** removing the binder's pages from the sidebar until the file is fixed (0050).

## 0061 — Copying formulas in tables
- **Date:** 2026-10-25
- **Status:** Active (extends 0055); duplicate detection superseded by 0065
- **Decision:**
  - A copied formula shifts its relative references the way Excel does. Row and column parts move by the copy's offset, while parts anchored with `$` stay (`$A$1` fixed, `$A1` column fixed, `A$1` row fixed).
  - The two ends of a range shift independently. A reference pushed before row 1 or column A becomes `#REF!`.
  - **When it applies:**
    - appflowy's duplicate row and duplicate column. A duplicate is recognised as new cells whose text equals the neighbour's.
    - copying a whole single formula cell and pasting it at the start of a cell in the same table.
  - Pasting rows, several cells, or text from outside the editor stays verbatim, as does cut and paste.
- **Rationale:** Duplicating a row of formulas should produce the next row's calculation, as in a spreadsheet.
- **Alternatives considered:** copying formulas verbatim (the old behavior).

## 0062 — Box API 0.3
- **Date:** 2026-10-26
- **Status:** Active (extends 0040); extended by 0067 (Box API 0.4)
- **Decision:**
  - The Box API is at version 0.3.
  - `ToolContext` gives tool sessions the theme's brightness and its `NotedColors`, so live feedback such as the stroke being drawn matches the theme (0058). The change is additive and implemented by the canvas.
  - Every Box API version is recorded in `packages/noted_core/BOX_API_CHANGELOG.md`, newest first, with the decision that introduced it.
- **Rationale:** While the major version is 0, any change to the API is a new version (0034, 0040), and a changelog keeps those changes traceable for module authors.

## 0063 — Second-machine package and shortcut script
- **Date:** 2026-10-26
- **Status:** Active (extends 0054); the MCP copy amended by 0133
- **Decision:**
  - `app/scripts/package-windows.ps1` builds the release and writes `app/build/Noted-windows-x64.zip`. The zip holds:
    - the release folder
    - the Visual C++ runtime DLLs the exe and plugins import (`msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll`), copied next to the exe as app-local deployment
    - `install-shortcuts.ps1`
    - a README covering how to run it, the shortcuts, the VC++ 2015–2022 x64 redistributable as a fallback, and where data lives.
  - The zip runs on another Windows PC by unzipping it; nothing is installed. Data stays in that PC's `%APPDATA%\Noted`.
  - `app/scripts/install-shortcuts.ps1` creates "Noted" shortcuts on the Desktop and in the Start menu, with the exe's icon. They point to the `noted.exe` next to the script when run from an unzipped package, or to the repository's release build otherwise.
- **Rationale:** Testing on a second machine, including two-machine sync (0051, 0053), without a development setup there.
- **Alternatives considered:** requiring the VC++ redistributable to be installed first (an extra step on every test machine); an installer (more than testing needs).

## 0064 — Live checks for storage folders
- **Date:** 2026-10-26
- **Status:** Active
- **Decision:**
  - Every storage folder, both standalone folders (0056) and binder folders (0049), is checked while the app runs: every 3 seconds, and whenever a folder watcher reports an error or closes. A folder that can't be watched because it doesn't exist is caught this way.
  - **When a folder disappears:**
    - Pending saves are written first if they still can be.
    - Its location shows "On another device", and its pages stay listed greyed.
    - A page from it that is open stays open read-only, with a banner (0060).
    - Nothing is written to it: saves, moves in or out, renames, deletes, new pages, templates, cover edits and conflict-copy merges are refused. Its watcher stops.
  - **When it comes back:**
    - For a binder, `noted-binder.json` is re-read; a damaged or missing file keeps its existing state (0050, 0060).
    - Its pages are rescanned, its watcher restarts, and conflict copies are merged (0053).
    - The open page is merged three-way with its file (0051) and becomes editable again.
  - A folder that was missing at startup appears without a restart. The app never creates or deletes a storage folder.
- **Rationale:** Storage folders can live on removable or synced drives (0007), so they can go away and come back at any time without losing edits or writing to the wrong place.
- **Alternatives considered:** detecting a folder only at startup (it needed a restart).

## 0065 — Duplicating table rows and columns
- **Date:** 2026-10-26
- **Status:** Active (supersedes the duplicate detection in 0061); background color storage superseded by 0069
- **Decision:**
  - `appflowy_editor` hard-wires its table menu's Duplicate to private code, so the note module supplies its own row and column handle menu (through the table and cell builders' `menuBuilder`).
  - Its "Duplicate row" and "Duplicate column":
    - copy the cells as new nodes with the same content and attributes
    - apply the insert adjustment to every formula in the table
    - shift the copy's relative references by one row or column (0061).
    - All of this is one transaction and one undo step.
  - The menu's other items are kept: insert before and after, delete, background color and clear. Background color offers a short list of colors from the theme, stored as concrete values.
  - Duplicates are no longer recognised by matching cell text. A plain inserted row or column only gets the insert adjustment, and a formula typed by hand is never shifted.
- **Rationale:** Knowing exactly which row or column was duplicated is reliable, while guessing from matching text could shift a formula the user typed by hand.
- **Alternatives considered:** recognising duplicates by matching text (0061); patching `appflowy_editor` (it is pinned to an upstream commit, 0037).

## 0066 — Undo for table changes
- **Date:** 2026-10-26
- **Status:** Active
- **Decision:**
  - `appflowy_editor`'s table measures itself after every build and writes cell `height` and table `colsHeight` through ordinary transactions. The note module's editor state applies any transaction that only sets `height`, `width` or `colsHeight` on table nodes without recording undo, and drops operations with an empty path.
  - A column-border drag becomes one undoable step.
  - **The result:** one Ctrl+Z, and one redo, covers exactly the last table change:
    - typing in a cell (appflowy's usual typing burst)
    - insert, delete, duplicate or clear a row or column
    - background color
    - column resize.
  - Formula rewrites caused by a change stay in its undo step, and storing formula values adds none.
  - The canvas box host builds from the page's current node, so a rebuild for another reason (hover, a menu opening) never hands a module older data than it committed.
- **Rationale:** Undo must reverse what the user did. Measurement is derived from layout and is recomputed after every undo and redo.
- **Alternatives considered:** filtering measurements out after the fact by position in the undo stack (they also stored stale cell positions with them).

## 0067 — Command registry and Box API 0.4
- **Date:** 2026-10-26
- **Status:** Active (extends 0040 and 0062)
- **Decision:**
  - Every action in the core and the box modules is a command: an id (stable and namespaced, for example `canvas.undo` or `noted.drawing.pen`), a label, a default icon, an optional shortcut, observable enabled and checked state, and an action.
  - **One registry per context:** each page canvas builds its own from the canvas commands (select, undo, redo, delete, deselect, zoom in, zoom out, zoom to 100%, Fit all), each module tool exposed as a command that is checked while the tool is active, and the modules' own commands. App menus build a small registry for the page or binder they act on.
  - **Keyboard shortcuts** resolve through the registry. Zoom and Escape also work inside a focused editor, and a read-only page answers only to zoom.
  - **Menus:** the page, binder, Pages header and theme menus are built from commands and invoke them. Gestures (tap, double-click, drag-and-drop) still act directly.
  - **Box API 0.4:** `BoxModule.commands(CommandHost)` returns a module's commands, with `CommandHost` giving the page's controller and the tool selection. It is additive and recorded in `BOX_API_CHANGELOG.md`.
  - **Module commands:**
    - Drawing: pen, eraser, four ink colors and three pen widths.
    - Note: insert table and insert equation, enabled while a note editor has focus.
- **Rationale:** One definition per action keeps shortcuts, menus and the toolbar in step, and lets the toolbar be configured later (0068).
- **Alternatives considered:** a single global registry (commands like undo depend on the open page).

## 0068 — Default toolbar
- **Date:** 2026-10-26
- **Status:** Active; extended by 0073 (look and order of the view controls) and 0074 (page background dropdown); pen options enabled only with the pen superseded by 0075; the layout (one fixed toolbar, its order and its view group) superseded by 0097; amended by the build team, run 2026-12-30-02: tool letters and the selection
- **Decision:**
  - One fixed toolbar runs along the top of the canvas, built only from registry commands (0067). It replaces the floating tool bar and the zoom bar.
  - **Order:** Select, Pen, Eraser (the active tool shown as checked), ink color swatches, pen widths, Undo, Redo, Insert table, Insert equation, Fit all, and the zoom level (clicking it resets to 100%).
  - Colors and widths are always shown, enabled while the pen is active.
  - Disabled commands render disabled, tooltips show the label and shortcut ("Pen (P)"), and the toolbar follows the theme.
  - Clicking it doesn't take focus from a note editor.
  - **Tool letters** (`packages/noted_canvas/test/tool_letter_keys_test.dart`) do nothing at a selected box unless a tool is active ("typed at a selected box picks nothing", "switches the active tool, also at a box selected since"), nor on a page just opened, until Tab reaches a box or a tool is picked ("picks nothing on a page just opened, until Tab reaches a box or a tool is picked"). After the page title, a press on the page turns them on again (`app/test/title_focus_keys_test.dart`, "W-1: words typed after Enter in the page title pick no drawing tool").
  - Picking a tool drops the selection (`tool_letter_keys_test.dart`, "works after a tool was picked in the toolbar at a selected box").
  - The layout is data: an ordered list of groups of command ids (`toolbar_layout.dart`), with unknown ids skipped, so it can become user-editable later. There is no customization yet.
- **Rationale:** The common actions are one click away and always in the same place.
- **Alternatives considered:** keeping the floating tool bar and the zoom bar; showing the pen options only while the pen is active (the toolbar would change width).

## 0069 — Table background colors as theme roles
- **Date:** 2026-10-26
- **Status:** Active (supersedes the background color storage in 0065)
- **Decision:**
  - **Storage:** table row and column backgrounds store a theme role instead of a fixed color, in `appflowy_editor`'s own keys: `"colBackgroundColor"` / `"rowBackgroundColor": "role:accent"`, `"role:secondary"`, `"role:tertiary"` or `"role:alert"`. No color means the key is absent.
  - **Rendering:** a role resolves per theme at 25% alpha (accent → primary, secondary, tertiary, alert → error), so it follows theme changes. A column's color wins over a row's.
  - **Earlier values:** the eight exact fixed values the previous version wrote read as their roles. Any other stored value renders as that fixed color. Opening a note never rewrites a stored value; only picking a color does.
  - The note data version stays 1. Older builds see a role as an unreadable color and show no background.
  - Background colors don't appear in the text snapshot.
- **Rationale:** Colors chosen in one theme stay readable in the other.
- **Alternatives considered:** storing fixed values (they don't follow the theme); a separate attribute key (appflowy's renderer reads its own keys).

## 0070 — Recovery store for edits that can't be saved
- **Date:** 2026-10-26
- **Status:** Active; extended by 0077 (damaged entries in the sidebar); entry layout, identity checks and replay amended by 0124 (the two-file layout below is replaced by one entry file); failed saves of the open page, one recovery owner and kept edits shown as a preview amended by 0137; the quit notice's wording amended by 0155; a refused save's entry base amended by 0207; AI-origin entries amended by 0235
- **Decision:**
  - **Writing an entry:** when a save can't land because its folder (standalone or binder) is unavailable (0064), the page is written at once to `%APPDATA%\Noted\recovery` as two files:
    - `<name>.canvas`: exactly the text a normal save would write, so it can never hold anything a page file wouldn't (invariant 3)
    - `<name>.json`: the target folder, page id, time and base text (the page as last read or written by the app).
    - Writes are atomic, there is one entry per page, and a newer edit replaces it.
  - **On quit,** if entries are pending, a notice says they'll be saved when the folder is back. Quitting is never blocked.
  - **When the folder returns,** while running or at the next launch, each entry is merged three-way with the current file (0051): base is the entry's base, mine is the entry, theirs is the file. Conflicts are recorded as usual.
    - The result is written, read back and verified, and only then is the entry deleted.
    - A page deleted while away is written from the entry.
  - Corrupt or unverifiable entries are kept and reported, and never deleted.
- **Rationale:** An edit made just before a folder disappears is not lost when the app quits before the folder comes back.
- **Alternatives considered:** keeping such edits only in memory (lost on quit); writing them to another storage folder (could put a page in the wrong place).

## 0071 — Design system and theme from tokens
- **Date:** 2026-10-26
- **Status:** Active (supersedes the color roles and the border contrast rule in 0058); ink display in dark mode superseded by 0081; idle box frames in Precision amended by 0167; idle frames and the selected outline amended by 0170; colour values amended by 0359
- **Decision:**
  - **Source:** the Noted design system in `docs/design/` (direction A, "Quiet Utility") defines the look. `docs/design/tokens.json` is the single source of colors, type, spacing, radii, shadows and sizes. The HTML previews there are visual references, not code.
  - **Generated code:** `app/scripts/generate_tokens.dart` writes `packages/noted_canvas/lib/src/design_tokens.g.dart` from `tokens.json`. A test fails if the generated file is out of date.
  - **Theme:** `notedThemeData(brightness)` builds the light and dark `ThemeData` as `docs/design/README.md` ("Mapping to Flutter") lists:
    - `ColorScheme` slots from the color tokens.
    - The other colors are in the `NotedColors` extension: the background and hover fills, `text-disabled`, the conflict colors, the ink and binder palettes, the paper colors, the eraser ring and the debug readout.
    - Spacing, radii, sizes and shadows are in the `NotedMetrics` extension.
    - Text styles are in the `NotedTypography` extension and the `TextTheme`. They come from the type groups, set in Inter with Segoe UI and the system font as fallbacks.
  - **No fixed values:** widgets read colors, radii and sizes only from these.
  - **Ink:** the default ink stays stored as `#FF202124` and is displayed as `ink-default`, which changes with the theme. The pen swatches are the token inks: default, blue, orange, green and purple. Picked ink colors are drawn as stored in both themes.
  - **Binder colors:** the new-binder palette is the five `binder-*` light values. A stored value equal to one of them is displayed as that token's dark value in dark mode. Any other stored value keeps the lightness adjustment from 0058. Stored values never change.
  - **Contrast:**
    - Text pairs meet WCAG AA (4.5:1) in both themes, and tests check the pairs the README lists.
    - Selection borders, handles and focus rings use `accent` and meet 3:1.
    - Idle hairlines (`border`, `border-box`) are decorative and quieter by design. *(Amended by 0170: the idle box frame is `border-box` in both themes and the `box-frame` token is retired; a selected Note has a 2 px `accent` border plus the 3 px halo, and a selected Drawing a 2 px dashed `accent` outline, dash 6 and gap 4.)*
    - Picked ink colors are exempt, as user content.
- **Rationale:** One token file keeps the app, the design references and both themes in step. Generating the Dart code avoids copying values by hand.
- **Alternatives considered:** hand-written theme constants (they drift from the design); 3:1 contrast for every hairline (louder than the design intends).

## 0072 — Bundled Inter font
- **Date:** 2026-10-26
- **Status:** Active
- **Decision:**
  - **Licensing rule:** fonts may also be under SIL OFL 1.1, alongside the dependency licences already allowed (MIT, BSD, Apache-2.0, MPL-2.0). A font ships with its licence file.
  - **Inter:** Inter 4.1 is bundled as app assets in `app/assets/fonts/Inter/`, in regular, medium, semibold and bold, with its `OFL.txt`. It is loaded through `pubspec.yaml` fonts, with no font package. Its licence is registered with Flutter's licence registry and is part of the release package.
- **Rationale:** The design system is set in Inter, and bundling it gives the same type on every platform.
- **Alternatives considered:** a font package that downloads at run time (needs the network and adds a dependency); system fonts only (they differ by platform).

## 0073 — Components restyled to the design guidelines
- **Date:** 2026-10-26
- **Status:** Active (extends 0068); the `FramelessBoxModule` marker superseded by 0079; extended by 0080; the toolbar's view controls at the far right superseded by 0097 (each layout places them); an idle box has a shadow since 0359
- **Decision:** The toolbar, sidebar, boxes, menus and dialog buttons follow the component guidelines in `docs/design/components/`. Icons are Flutter's built-in rounded Material icons (`Icons.*_rounded`), with no icon package.
  - **Toolbar:** 52px high on `surface` with a bottom hairline. Buttons are 36px with `radius-md`; the active tool has an `accent-soft` fill and an `accent` icon. Groups are separated by 1×24px rules.
    - The view controls (Fit all, zoom, page background) sit at the far right; the other groups scroll sideways if the window is narrow.
    - Ink swatches are 28px discs with a 2px `accent` ring when selected. Insert table, Insert equation and Fit all are text buttons.
    - Zoom is an outlined numeric button that resets to 100%.
    - Tooltips read "Label (Shortcut)".
  - **Sidebar:**
    - **Group headers:** uppercase, with an 8px chip in the binder's color (loose pages: `text-muted`).
    - **Rows:** 32px, indented 20px per level. Dividers have a chevron.
    - **Active page:** `accent-soft` fill with semibold `accent` text.
    - **Conflicts:** an 8px `conflict` dot labelled "Has a conflict".
    - **Unavailable and damaged binders:** titles in `text-disabled` with a status line ("On another device", "Binder file can't be read").
  - **Boxes:**
    - **Idle:** a `surface` fill, a 1px `border-box` hairline and `radius-lg`, with no shadow.
    - **Selected:** a 1px `accent` border with the `shadow-selected` ring and 8px square handles on the left, right and bottom edges and the bottom corners. The larger invisible drag areas are unchanged.
    - **Drawing box:** no fill or frame while idle, and a dashed `accent` outline when selected. A module states this by implementing the host-side marker `FramelessBoxModule`. The Box API version is unchanged (0.4).
    - **Conflict:** a 2px `conflict` border with a "Conflict" badge on the top edge.
    - **Read-only pages:** a `conflict-soft` banner saying why and that edits are paused.
  - **Menus:**
    - **Which menus:** page, binder, Pages header, settings and table handle menus share one menu item style.
    - **Layout:** a `surface` container with a hairline, `radius-lg` and the popover shadow. Items are 32px, with a right-aligned shortcut column.
    - **Item states:** destructive items (Delete page, Delete row, Delete column) are in `error`, and disabled items are in `text-disabled`.
    - **The `/` menu:** it follows the colors only; `appflowy_editor` fixes its sizes.
  - **Buttons:**
    - Primary, secondary, ghost and destructive styles come from the theme. A dialog has at most one primary button: the proceeding action.
    - Delete confirmations use a destructive button instead of a primary one. In the conflict view, "Keep mine" (or "Keep box") is primary.
  - **Touch:** after a touch input, controls grow to 44px and sidebar rows and menu items to 40px, and the toolbar wraps. A mouse or pen input returns to desktop sizes.
- **Rationale:** A consistent, quiet interface in both themes, and controls large enough to hit on touch screens.
- **Alternatives considered:** an icon package (a new dependency); sizing for touch on every platform (wastes space with a mouse).

## 0074 — Page backgrounds
- **Date:** 2026-10-26
- **Status:** Active (extends 0068)
- **Decision:**
  - **Setting:** each page has a background: Plain (the default), Dots, Graph or Ruled.
  - **Storage:** it is stored in the page header's `noted` object, for example `"background":"dots"`.
    - A missing value, a non-string or an unknown name reads as Plain. The stored value is kept byte-for-byte through load, save, rename and move until the user picks a background.
    - Choosing Plain removes the key, so a plain page's header is the same as before backgrounds existed.
    - Templates carry the background, because they store the whole page header (0057).
  - **Drawing:**
    - It is drawn on `bg-canvas` under the boxes, including on read-only pages.
    - **Patterns:** Dots are 1.5px `paper-dot` dots. Graph is a 1px `paper-line` square grid. Ruled is 1px `paper-line` horizontal rules with a 1px `paper-margin` line at page x = 64.
    - **Pitch:** `paper-pitch` (20px at 100% zoom), scaling with zoom. The pattern is anchored to the page origin, so it doesn't move while panning.
    - Lines snap to device pixels.
    - **Far zoomed out:** the pattern keeps every second, fourth and so on line or dot until lines are at least 8px apart and dots 12px apart, and never draws more than 20,000 primitives in a frame. The margin line is never thinned.
  - **Exclusions:** the background is decoration. It is not part of box snapshots, the text snapshot or anything AI-facing.
  - **Commands:**
    - "Page background: Plain/Dots/Graph/Ruled" are registry commands, checked when current and disabled on read-only pages.
    - They appear in the page's right-click menu and in a toolbar dropdown in the view group. The dropdown is a command whose `menu` lists the four commands, and its button shows the current background's icon.
    - A change to the open page is one undo step (`PageChange.background` restores the exact stored value) and is autosaved. A page that isn't open is loaded, changed in its header only, and saved.
- **Rationale:** Dot, graph and ruled paper help with handwriting and layout. A header field keeps it per page with no change to boxes.
- **Alternatives considered:** a background box (it would move, select and appear in snapshots); writing `"plain"` explicitly (it would change every plain page's file).

## 0075 — Choosing an ink selects the pen
- **Date:** 2026-10-26
- **Status:** Active (supersedes the pen options being enabled only while the pen is active in 0068)
- **Decision:** The ink color swatches and pen widths are always enabled. Choosing one sets it and switches to the Pen tool, from any tool.
- **Rationale:** Picking an ink means the user wants to draw with it, and a disabled swatch gave no hint how to enable it.
- **Alternatives considered:** keeping the options disabled until the pen is chosen (0068).

## 0076 — Escape leaves a note editor
- **Date:** 2026-10-26
- **Status:** Active (extends 0067)
- **Decision:**
  - In a note editor, Escape first closes what the editor itself has open; a text range selection is collapsed.
  - With nothing of its own to close, Escape leaves the editor and the canvas returns to the Select tool.
- **Rationale:** Escape should always lead back out to the canvas, as it does elsewhere.
- **Alternatives considered:** `appflowy_editor`'s default (Escape only cleared the selection and kept the editor focused).

## 0077 — Damaged recovery entries in the sidebar
- **Date:** 2026-10-26
- **Status:** Active (extends 0070); replay and landing problems added by 0124
- **Decision:** Recovery entries that are corrupt or can't be verified are also listed in the sidebar under "Can't open", with the reason in the tooltip. They are kept and never deleted, as before.
- **Rationale:** A pending edit that can't be restored should be visible where other unreadable files are shown.
- **Alternatives considered:** reporting them only in the log.

## 0078 — Scope of the current phase
- **Date:** 2026-10-26
- **Status:** Active; amended by 0161
- **Decision:**
  - **In scope:**
    - the canvas: zoom, bounded pan, Fit all and page backgrounds
    - the page tree
    - the Box API
    - note boxes, with tables, formulas and equations
    - drawing boxes
    - binders without passwords
    - templates
    - file-based sync with per-box conflicts, including OneDrive conflict copies
    - the recovery store
    - dark mode and the design system in `docs/design`
    - the command registry and the default toolbar
  - **Out of scope until the next phase:**
    - binder passwords and encryption
    - AI and MCP
    - integrations and Microsoft sign-in
    - conflict copies from providers other than OneDrive
    - customizable toolbars
    - reMarkable
  - **Known risk areas for hands-on testing:**
    - typing on a crowded page
    - editing while zoomed
    - dragging and resizing boxes
    - drawing
    - sync between two machines
  - `CLAUDE.md`'s "Current phase" section states the same.
- **Rationale:** The phase description had fallen behind the features already approved and built. Drawing is kept.
- **Alternatives considered:** limiting the phase to the note box only, which would have meant switching off approved, built features.

## 0079 — Box API 0.5: box frame style
- **Date:** 2026-10-26
- **Status:** Active (extends 0067; supersedes the `FramelessBoxModule` marker in 0073)
- **Decision:**
  - The Box API is at version 0.5.
  - **`BoxModule.frameStyle`:** says how the canvas frames a module's boxes.
    - `BoxFrameStyle.framed` is the default: a surface fill and a hairline frame while idle, and an accent border when selected.
    - `BoxFrameStyle.framelessUntilSelected` shows no fill and no frame until the box is selected, then a dashed accent outline. The drawing module uses it.
  - **Commands:** the same version records `Command.menu` (a toolbar dropdown's command ids, 0074) and `Command.readout` (an outlined numeric readout, such as the zoom level).
  - All changes are additive and listed in `BOX_API_CHANGELOG.md`.
- **Rationale:** How a box is framed is part of what a module declares, so it belongs in the versioned API rather than in a check the host makes on the module's class.
- **Alternatives considered:** the host-side marker interface (0073); a check on the box type id (it ties the host to one module).

## 0080 — Conflict view header and box headings
- **Date:** 2026-10-26
- **Status:** Active (extends 0073)
- **Decision:**
  - The conflict view and its manual-edit view show their title on a `conflict-soft` band across the top of the dialog.
  - Inside note boxes, Heading 1 uses the `box-title` style (16/22, semibold). Deeper heading levels use `body-strong`, so they stay above body text and below Heading 1.
- **Rationale:** These complete the BoxFrame and Button guidelines.
- **Alternatives considered:** `appflowy_editor`'s default heading sizes (28px and larger for Heading 1, out of scale with box text).

## 0081 — Swatch inks lifted on the dark canvas
- **Date:** 2026-10-26
- **Status:** Active (supersedes the ink display in dark mode in 0071)
- **Decision:**
  - **What changes:** in dark mode, a stroke stored in one of the swatch inks (blue, orange, green, purple) that would have less than 3:1 contrast against the dark `bg-canvas` is shown with its HSL lightness raised, in 1% steps, until it reaches 3:1. Hue and saturation are kept.
  - **Which inks:** purple and blue are lifted. Orange and green already pass and are shown as stored.
  - **What stays:** the light theme and stored values are unchanged. Default ink still follows the theme (0071). Any other stored color is drawn as stored.
  - **Swatches:** they show the same display color.
  - **Contrast:** every swatch is at least 3:1 against `bg-canvas` in both themes, and a test checks it.
- **Rationale:** Ink drawn in a swatch color should be readable on the dark canvas, the way binder colors are lifted in dark mode, without changing what is stored.
- **Alternatives considered:** fixed dark values in the design tokens (needs a token change in `docs/design`); lifting purple only (blue is also under 3:1).

## 0082 — App icon
- **Date:** 2026-10-26
- **Status:** Superseded by 0096
- **Decision:**
  - **Master:** `docs/design/icon/noted-icon.svg`, with a transparent 1024 px PNG beside it.
  - **Generated files:** `app/scripts/generate_icons.dart` rasterizes the SVG directly, with no new dependency. It writes:
    - the Windows `.ico` (16, 24, 32, 48, 64, 128 and 256 px) to `app/windows/runner/resources/app_icon.ico`
    - the macOS `AppIcon.icns` and the Android and iOS icon sets to `app/icons/`, ready for when those platform projects are added.
    - Every size keeps the transparent background.
  - **Small sizes:** at 32 px and below, the shapes are fitted to the pixel grid (edges on pixel boundaries, whole-pixel stroke widths) and the small mark on the fold is left out, so the 16 px icon is sharp instead of a blurred reduction.
  - **Where it shows:** the Windows icon is the exe's icon resource, so it is the window, taskbar and Alt+Tab icon, the icon of both shortcuts (0054, 0063) and of the exe in the zip.
- **Rationale:** One master keeps every platform's icon the same, and generating from the SVG keeps small sizes crisp.
- **Alternatives considered:** `flutter_launcher_icons` (it scales the PNG down, which blurs 16 px, and it needs the platform projects to exist).

## 0083 — Zoom anchored to the pointer
- **Date:** 2026-10-26
- **Status:** Active (extends 0003); "Limits" amended by 0224
- **Decision:**
  - **Anchor:** Ctrl+mouse wheel and touchpad pinch keep the canvas point under the pointer (for a pinch, under the fingers' current centre) in place after every zoom step.
    - Each step is computed from the current view and the current pointer position.
    - A pinch uses the scale the view had when it started times the gesture's cumulative scale, so a long pinch doesn't drift.
  - **Bounds:** the bounded pan (0003) applies after anchoring and moves the view only by the overshoot on each axis, so there is no sideways jump.
  - **Keyboard:** Ctrl+= and Ctrl+- zoom around the mouse when it is over the canvas, and around the centre of the view otherwise.
  - **Unchanged:** clicking the zoom readout (and Ctrl+0) resets to 100% around the centre, and Fit all is unchanged.
  - **Limits:** at the minimum or maximum zoom, further zoom input does nothing.
- **Rationale:** Zooming toward what you point at is expected on every platform, and drift made pinch zoom unreliable.
- **Alternatives considered:** always zooming around the view centre (the earlier keyboard behaviour); computing a pinch from the start view only (pan overshoot would unwind on the way back).

## 0084 — Instant new pages and binders
- **Date:** 2026-10-26
- **Status:** Active (supersedes the prompt when creating a top-level standalone page in 0056, and "New binder asks for a folder" in 0049; extends 0038); extended by 0087 (binders from templates); amended by 0176; the folder's name after creation amended by 0280
- **Decision:**
  - **New page:** the + next to Pages, the "New page" menu item and Ctrl+N (a registry command that also works while a note or the title is being edited) create the page at once in the default page folder.
    - The page opens with the caret in its title, which is an inline field above the canvas. *(Amended by 0176: in the desktop shell the field is at the top of the canvas column, under the breadcrumb.)* Enter or leaving the field renames the page.
    - There is no dialog. New page from template keeps its template picker and uses the default folder.
    - Subpages keep their parent's location, and pages in a binder stay in the binder.
  - **Default folders:** "Default page folder" and "Default binder folder" are in the gear menu, stored per device in `settings.json` as `"defaultPageFolder"` and `"defaultBinderFolder"`.
    - Out of the box they are `%APPDATA%\Noted\pages` and `%APPDATA%\Noted\binders` (`~/.noted/…` elsewhere). Nothing is asked on first run.
    - The app creates only these built-in folders. A chosen folder that is missing is shown as unavailable and is never recreated (0064).
    - A chosen default page folder joins the standalone folders (0056); pages in the previous default stay listed.
  - **Move to folder…:** in the page's menu. It opens the folder picker and moves the page and its subpages with the verified copy-then-delete move (0049, 0059). A binder folder is refused as the target; pages still move into a binder by dragging. The folder picker for pages appears only here.
  - **New binder:** created at once in a new subfolder of the default binder folder, named after the binder.
    - A taken name gets a number: "New binder 2", "New binder 3" and so on.
    - Characters not allowed in file names are replaced.
    - Its cover opens with the title field focused. Renaming the binder later doesn't rename its folder. (Superseded by 0280: the folder takes the title.)
  - **Folder pickers kept:** "New binder in another folder…" keeps the picker. "Open binder…" opens an existing binder folder with the picker and refuses a folder with no binder file.
- **Rationale:** Creating a page or binder should be one action, with the location chosen once in settings and changed per page only when needed.
- **Alternatives considered:** asking where to store every new top-level page (0056); asking for a folder for every new binder (0049).

## 0085 — Search and Box API 0.6
- **Date:** 2026-10-26
- **Status:** Active (extends 0035 and 0067); "page titles are not searched" superseded by 0089
- **Decision:**
  - **Find on page (Ctrl+F):** a find bar at the top right of the canvas.
    - It shows "3 of 12". Enter, Shift+Enter, F3 and Shift+F3 step between matches, and Esc closes it and clears every highlight.
    - Each step brings the match's box into view, zooming out only if the box doesn't fit and never zooming in.
    - Boxes with matches get a frame, thicker on the current one.
    - Note boxes also mark matches in text, table cells and equations. A formula cell is marked only by its box's frame, since it shows its value.
  - **Search all pages (Ctrl+Shift+F, and a search field at the top of the sidebar):**
    - Results are grouped by page in sidebar order, each with the page path (binder or "Pages", parents, title) and snippets with the matches highlighted.
    - Clicking a result opens the page with the find bar filled in and the clicked match current.
    - Folders and binders that are unavailable or damaged, and page files that can't be read, are listed under "Not searched" with the reason.
    - Search is the last item in the toolbar's view group.
  - **Scope:** every reachable page in the standalone folders and the open binders. Page titles are not searched yet.
  - **Index:**
    - It is in memory only. It is never written to disk and never logged.
    - It is built from the page files on first use, and kept current by the app's saves and by file watching (0051), including deletes, moves and folders that go away or come back.
    - The open page is searched as committed to its model, not from the live editor.
  - **What is searched:** only each box's text snapshot (0035). The core never reads box data, so unsupported boxes and future encrypted boxes are never parsed (invariants 2 and 3). Drawing boxes have no snapshot text and are skipped.
  - **Matching:**
    - Case- and accent-insensitive, using a folding table in pure Dart that covers Latin, Vietnamese, Greek tonos and common ligatures.
    - Every word must appear in the same box, each as a whole word. A phrase in double quotes matches as a whole-word phrase.
  - **Speed:** a benchmark test (500 pages × 20 boxes) checks that the median query is under 300 ms. It measured about 25 ms.
  - **Box API 0.6:** `BoxContext.find` gives a module the find state (`BoxFind`: query, current box and current match), so it can mark matches in its own content by matching its own snapshot. The change is additive and recorded in `BOX_API_CHANGELOG.md`.
  - **Commands:** `canvas.find` and find next or previous, and `app.search`. They are in the registry and work while a note is being edited.
- **Rationale:** Finding text across a notebook is basic note-taking. Searching only the snapshots keeps search outside box data, and keeping the index in memory keeps plaintext off disk.
- **Alternatives considered:** a persistent on-disk index (stores text outside the page files); having the core parse each module's data (breaks invariant 2).

## 0086 — Refreshing Windows' icon cache
- **Date:** 2026-10-26
- **Status:** Active (extends 0054 and 0063)
- **Decision:**
  - **What happened:** after the icon changed (0082), Explorer kept showing the old one on the Desktop, in the Start menu and on the taskbar. The exe already carried the new icon, and any new process read the new icon from it. Explorer was serving the old one from its memory and its cache files (`iconcache_*.db`), which it hadn't rewritten since before the change.
  - **`install-shortcuts.ps1`:** it now deletes and recreates both shortcuts (with `IconLocation` set to the exe), then runs `ie4uinit.exe -show`.
  - **`-ResetIconCache`:** this switch also stops Explorer, deletes `%LOCALAPPDATA%\Microsoft\Windows\Explorer\iconcache*.db` and `IconCache.db`, and starts Explorer again, which rebuilds the cache. It is opt-in, because the taskbar disappears for a moment.
  - The package README describes it.
- **Rationale:** An updated exe should show its new icon without manual cache cleaning.
- **Alternatives considered:** always restarting Explorer (disruptive on every install); renaming the exe so Explorer sees a new file (breaks existing shortcuts and pins).

## 0087 — New binder from template creates at once
- **Date:** 2026-10-26
- **Status:** Active (extends 0057 and 0084; the folder's later name amended by 0280)
- **Decision:**
  - After the template is chosen, "New binder from template…" creates the binder at once, as New binder does (0084).
  - **Where:** in a new subfolder of the default binder folder named after the template ("Project", then "Project 2" and so on, with characters that aren't allowed in file names replaced). There is no folder picker. The folder is then renamed to the title the template holds (0280; `binder_folder_title_test.dart`, "a binder made from a template gets the title the template holds, not the template's name").
  - **After creating:** the cover opens with the title field focused.
  - **If writing fails:** the new empty folder is removed again.
- **Rationale:** Both ways of making a binder behave the same, with the location chosen once in settings.
- **Alternatives considered:** keeping the folder picker for template binders.

## 0088 — Automated hands-on checklist
- **Date:** 2026-10-26
- **Status:** Active; extended by 0090; how the suite is run amended 2027-01-01 (below)
- **Decision:**
  - **Where:** the hands-on checklist is automated with Flutter's `integration_test` (an SDK package, BSD) in `app/integration_test/`, which drives the real `NotedApp` in a Windows window. Run it from `app/` with `flutter test integration_test -d windows`. Plain `flutter test` doesn't run it. *(Amended 2027-01-01: run it from `app/` with `powershell -File scripts\run-integration-tests.ps1`, which gives each file a scratch profile. Plain `flutter test integration_test` is refused on the real APPDATA: `app/test/integration_profile_test.dart`, "every entry point of the integration suite asks first", "no documented command runs the suite on the real profile". The benchmark's command is in `docs/testing/checklist-coverage.md`.)*
  - **Isolation:**
    - Every test builds its `Notebook` and `AppSettings` with all their locations in a per-test temp directory: pages, `binders.json`, `settings.json`, recovery, templates, and binder and extra folders.
    - It asserts at the start that nothing resolves under `%APPDATA%\Noted`. The folder picker is a stub, and the real clipboard is never used.
  - **Mapping:** test names start with the checklist step numbers they cover, and `app/integration_test/step_map.json` maps them.
  - **Coverage file:** `docs/testing/checklist-coverage.md` lists every step as automated, partly automated, superseded and re-tested (naming the decision), or manual only, with the reason.
  - **What stays manual:** steps that need eyes, real touchpad, touch or pen hardware, the Windows shell, a second machine or OneDrive.
  - **Limits:**
    - Text goes into note editors through editor transactions, because synthetic keys don't produce IME text.
    - The OS theme is simulated by overriding the platform brightness.
    - A second device is simulated by writing the page file through a second store.
- **Rationale:** Most of the checklist can be checked on every change without human time, so hands-on testing can focus on what needs eyes and hardware.
- **Alternatives considered:** widget tests only (they don't run the real app window and plugins); driving the app through OS automation (fragile and slow).

## 0089 — Search includes page titles
- **Date:** 2026-10-26
- **Status:** Active (supersedes "page titles are not searched" in 0085)
- **Decision:**
  - **Indexing:** each page's stored title is indexed with its boxes, folded and matched by the same rules (0085).
  - **Matching:** a page matches by title when the title alone has every term or phrase. Title words and box words are never combined into one match. An empty stored title never matches.
  - **Ranking:** pages that match by title come first, then pages with box matches only, in sidebar order within each group. In a page's group the title hit is shown first, with the match highlighted, then the box snippets.
  - **Opening a title result:** it opens the page with the matched part of the inline title marked. The mark is paint only: no selection, no focus and no change to the title. It clears when the title is edited, another page opens, or the search is cleared. Box results open the find bar as before.
  - Find on page (Ctrl+F) still searches box content only.
- **Rationale:** People look for pages by name first, and a title match is usually what they want.
- **Alternatives considered:** combining title and box words for one match (finds pages where the words are unrelated); selecting the matched title text (risks overwriting the title when typing).

## 0090 — Integration suite: accessibility semantics and table handles
- **Date:** 2026-10-26
- **Status:** Active (extends 0088)
- **Decision:**
  - **Semantics:** when a Windows accessibility client (UI Automation) queries the window, the engine turns semantics on mid-test and `testWidgets` reports a handle as leaked. The suite replaces only `PlatformDispatcher.onSemanticsEnabledChanged`, so semantics the platform asks for are ignored. Handles a test opens itself are still counted, so real leaks are still caught.
  - **Table row handles (step 143):** the row handle of a table's first row was not missing. A test that hovers the centre of cell (0,0) lands on the column handle, which covers the middle of a one-line row, so the row handle hides.
    - Users reach the row handle from the table's left edge, so they don't hit this.
    - The test hovers the left of the cell, and a note-package test checks that the row handle opens its menu.
  - **Results:** the suite (49 tests) passed three full runs in a row after both changes.
- **Rationale:** The suite has to fail only on real problems, and every finding is checked against what a user would do.
- **Alternatives considered:** retrying failed tests (hides real failures); turning accessibility off for the app (it must stay available to users).

## 0091 — Canvas performance on large pages
- **Date:** 2026-10-26
- **Status:** Active (extends 0003; extended by 0092 and 0095)
- **Decision:**
  - **Rebuilds:** panning and zooming no longer rebuild the boxes.
    - A box host reads the zoom only when it needs it (dragging or resizing).
    - The canvas hands the same box widgets to its stack until the page, the selection, editing, read-only state or find changes. Theme changes still reach every box.
  - **Benchmark:** `app/integration_test/perf_benchmark.dart` measures a page with 200 note boxes (text, paragraphs, 3×3 formula tables) and 20 drawing boxes.
    - It measures page open, per-keystroke latency and pan and zoom frame times, and prints a summary line. It asserts only loose bounds.
    - It runs in profile mode through `flutter drive` with `perf_driver.dart`, and is not part of the checklist run.
  - **Results (profile mode, UI thread; the raster thread wasn't measured, it reads 0 on this setup):**

    | | Before | After |
    |---|---|---|
    | Pan, average build per frame | 38.7 ms (160 of 450 frames over 16 ms) | 6.4 ms (none over) |
    | Zoom, average build per frame | 32.9 ms | 6.8 ms (none over) |
    | Page open (first frame) | — | about 0.6 s |
    | Typing, key to frame | — | 15.4 ms average |

  - **Typing spikes:** about one typing frame in fifteen takes 80–140 ms, likely garbage collection on a large heap. This is not proven and is left open.
- **Rationale:** A page with hundreds of boxes has to pan and zoom within a 16 ms frame.
- **Alternatives considered:** a repaint boundary around all boxes or around each box (measured slower); building only visible boxes (a larger change; open time is acceptable for now).

## 0092 — Lazy note editors
- **Date:** 2026-10-27
- **Status:** Active (extends 0091)
- **Decision:**
  - **Light view:** a note box builds an `appflowy_editor` editor only while it is being edited. Every other note is drawn by a light, read-only view of the same document, built from the same block builders, text styles and padding, with no editor state, selection or keyboard services.
    - It draws paragraphs, headings, bulleted, numbered and to-do lists, quotes, dividers, equation blocks, inline equations, tables (stored column widths and row heights, formula cells showing their stored value) and Find on page highlights.
    - It must look identical to the editor without a caret. Tests compare the two renderings pixel for pixel in light and dark themes.
    - Box height is measured the same way in both, so switching never resizes the box.
  - **Fallback to the editor:** a note keeps the real editor when the light view can't draw it exactly: other block types (images, unknown types), nested blocks, blocks with an alignment, text direction or background color, a table that hasn't been measured yet, or a formula cell with no stored value. Once the editor has stored the missing measurements or values, the note goes back to the light view.
  - **Entering a note:** a click places the caret on the clicked character at any zoom, then mounts the editor with that selection. A box created by a click starts as an editor. A click on an equation opens its editor. A to-do checkbox toggles without mounting an editor, as an undoable change. On a read-only page a click mounts the non-editable editor, so text can still be selected and copied.
  - **Leaving a note:** when the editor loses focus it is replaced by the light view, except while one of its own menus or dialogs is open.
  - **Undo:** the editor's state and its undo history are kept while the page is open, so undo still works after leaving a note and returning.
  - **Notes with a table:** a table note the user has edited keeps its editor while the page is open. `appflowy_editor`'s table leaves listeners on its nodes when its editor is removed, and mounting a second editor on the same state made row heights change endlessly.
  - **Scope:** the change is inside the note module. It changes neither the Box API nor the page format.
  - **Results (same benchmark as 0091; profile mode, UI thread, 50 keystrokes):** "Before" is one run before the change; "After" is two runs, one figure per run where they differ. The NVIDIA driver changed from 537.13 to 621.01 between the before and after runs, and Windows was updated, so some of the difference may come from the system.

    | | Before | After |
    |---|---|---|
    | Page open, first frame / settled | 618 / 812 ms | 507–516 / 698–706 ms |
    | Typing, key to frame: average, p90, worst | 15.5, 19.8, 26.9 ms | 14.8–15.8, 15.7–17.3, 52.7–56.8 ms |
    | Keystrokes over 50 ms | 0 of 50 | 2 of 50 in each run |
    | Frames over 50 ms while typing (worst) | 4 of 55 (106 ms) | 3 of 59–60 (54–60 ms) |
    | Pan, average build per frame (worst) | 6.7 ms (19.7) | 5.9 ms (9.5–11.9) |
    | Zoom, average build per frame (worst) | 7.7 ms (12.3) | 5.8–5.9 ms (10.1–10.6) |
    | Garbage collections while typing (new / old) | 86 / 16 | 54–56 / 6–10 |

  - **Reading the results:**
    - Opening is about 18% faster.
    - The worst typing frames are about half as long, and there are fewer garbage collections.
    - The remaining ~55 ms frames now coincide with a keystroke about once in 25. Before the change, the longer ~100 ms frames fell between keystrokes.
    - The benchmark's tables have no stored measurements, so its 20 table notes open as editors and switch to the light view after measuring. A saved page, whose tables are measured, opens with fewer editors than the benchmark shows.
- **Rationale:** An editor per note made the cost of a page grow with the number of notes. A page with hundreds of notes should cost about as much as the notes being edited.
- **Alternatives considered:** building only the boxes in view (a canvas change, and an editor still has to be built when a note scrolls into view); drawing the light view from the text snapshot (loses formatting, tables and equations, so it can't look identical); a light view that estimates table row heights (box heights would change when the editor measured them); removing a table note's editor after editing (blocked by the table's leftover listeners).

## 0093 — Continuous integration (GitHub Actions)
- **Date:** 2026-10-27
- **Status:** Active; amended by 0123 (a Linux test job, not blocking yet); per-test annotations, script tests, the nightly macOS build and the retry of runner-starved Mac jobs amended by 0134; a failure of a quarantined test is excused by 0288; the Mac builds have their own workflow since 0356
- **Decision:**
  - **Workflow:** `.github/workflows/ci.yml` runs on every push, every pull request, and by hand. It has read-only repository permissions, and a newer run on the same branch cancels the one still in progress.
  - **Flutter version:** pinned to 3.47.8 stable, the version used for development, through `subosito/flutter-action@v2` with caching. Actions are pinned to major versions.
  - **Jobs:**
    - **Analyze and test** (Windows runner): `flutter pub get` and `flutter analyze` at the workspace root, then `flutter test` in every package with a `test/` directory (`app`, `packages/*`, `packages/boxes/*`), so a new box module's tests run without changing the workflow. A failing package doesn't stop the others; the job fails at the end and names them.
    - **Windows release build** (Windows runner, in parallel with the tests): `app/scripts/package-windows.ps1` builds the release and writes the zip, uploaded as the `Noted-windows-x64` artifact.
    - **macOS release build** (macOS runner): `flutter build macos --release`, unsigned and not notarized, zipped with `ditto` and uploaded as the `Noted-macos` artifact.
  - Artifacts are kept for 14 days.
  - **Not in CI:** `app/integration_test` (the checklist suite and the performance benchmark), which needs an interactive desktop session. It stays a local check.
  - **macOS platform project:** `app/macos/` was created with `flutter create` (organisation `org.noted`, as on Windows). The product name is `Noted` and the bundle id `org.noted.noted`, with no signing team. The App Sandbox is on, plus access to files the user selects (`file_selector`). The icon script also writes the macOS asset catalog icons.
  - The first run on 2026-10-27 passed all three jobs.
- **Rationale:**
  - Every change is analysed, tested and built on the platforms it ships to, without depending on the development machine.
  - The macOS build is the first step on the Apple build path (see Open items): it checks that the app compiles for macOS before anyone runs it there.
  - The tests run on Windows, the only platform they have been run on; a Linux runner is cheaper and can replace it once the tests are shown to be platform independent.
- **Alternatives considered:** gating the release builds on the tests (slower to report build problems); running the tests on Linux (cheaper, untested); signing and notarizing the macOS build (needs an Apple developer account; not needed to check that it builds).

## 0094 — Box module template and author guide
- **Date:** 2026-10-27
- **Status:** Active (implements the template and guide of 0034, stage 1)
- **Decision:**
  - **Template:** `packages/boxes/template` (`noted_box_template`) is a minimal, commented box module, a *sticky label*: one line of text and a colour.
    - It implements every required member of Box API 0.6: the codec (type id `noted.template.sticky-label`, data version 1, API version, fixed sizing, create, decode, encode, text snapshot, `isEmpty`, AI exposure as text, field-by-field three-way merge, no permissions) and the module (`buildEditor`, `buildView`, saving only through `BoxContext.commit`).
    - Optional hooks (settings, tools, commands, frame style, image snapshot, Find on page, resize requests) are listed in a comment and not used. It has no insert command, so a label can be created only in code.
    - The colour is stored by name (`blue`, `orange`, `green`, `purple`) and drawn with the theme's ink colours, so it works in light and dark.
    - Decoding never throws: bad or missing fields take defaults. Keys the module doesn't know, including an unknown colour name, are kept and written back unchanged.
  - **Registration:** the app registers it **switched off** (`enabled: false`), so it is compiled in but its boxes show their snapshot until it is switched on in `main.dart` or with `ModuleRegistry.setEnabled`. A page that is already open must be reopened after switching.
  - **Tests:** codec, merge, a save and load round trip through the page format, byte-for-byte pass-through of unknown data, the snapshot shown when the module is off or not registered, and editing updating the snapshot.
  - **Guide:** `docs/box-modules.md` explains how to create, register, test and switch on a box type, Box API versioning and its changelog, and what the architecture invariants mean for a module author: touch only your own box, keep unknown fields, keep the snapshot accurate and free of secrets, set AI exposure explicitly, keep encrypted plaintext in the editor only, use no developer-run backend, and remember that the MCP server reads saved data only. Where the guide and an active decision differ, the decision wins.
- **Rationale:** 0034 delivers new box types in source using a published template and guide. A small working module that the tests keep compiling shows every part of the API in use, and is a safer starting point than copying the note or drawing module.
- **Alternatives considered:** documenting the API without a module (the example could drift from the API); using the drawing module as the template (too large, and has tools and commands most modules don't need); registering the template switched on (it would appear to users).

## 0095 — A growing note rebuilds only itself
- **Date:** 2026-10-31
- **Status:** Active (extends 0091; resolves its open question about typing spikes)
- **Decision:**
  - **Cause of the slow keystrokes:** when a note grows or shrinks by a line as the user types, it asks the canvas for new bounds. Until now that page change made the canvas create every box's widget again, so all 220 boxes in the benchmark rebuilt in the next frame. The keystroke after each height change took 50–75 ms. The benchmark now records, for each keystroke over 50 ms, whether the note's height changed and whether the other boxes were rebuilt. Every slow keystroke in the "before" runs followed one of those rebuilds.
  - **Change:** the canvas keeps each box's widget while the box shows nothing new: the same node object (the page replaces only the node that changed), the same selected and editing state, and the same read-only state. A box whose node changes is rebuilt alone.
    - Every box is still rebuilt when something they all use changes: the controller, the canvas origin, read-only, or the find model.
    - Panning and zooming still rebuild no boxes (0091).
  - **Test:** a canvas test grows one of three boxes and checks that only that box rebuilds. It also checks that selecting rebuilds the box selected and the one that was, and that turning on read-only rebuilds all three.
  - **Scope:** a canvas change only. It changes neither the Box API nor the page format.
  - **Results (benchmark of 0091; profile mode, UI thread; 200 keystrokes per run, three runs each, alternating; "Before" is main before the change):**

    | | Before | After |
    |---|---|---|
    | Keystrokes over 50 ms | 7, 2, 3 of 200 | 0, 0, 0 of 200 |
    | Typing, key to frame: average / p90 / worst | 13.9–17.0 / 15.6–18.6 / 51.0–74.9 ms | 12.4–13.4 / 14.9–16.2 / 17.7–18.6 ms |
    | Typing frames over 50 ms (worst) | 5–7 per run (55.6–82.6 ms) | none (6.5–9.3 ms) |
    | Note height changes / rebuilds of the other boxes | 7 / 7 per run | 7 / 0 per run |
    | Page open, first frame / settled | 530–710 / 713–966 ms | 498–582 / 689–801 ms |
    | Pan, average build per frame (worst) | 5.7–7.7 ms (8.3–14.5) | 5.6–6.8 ms (8.3–10.2) |
    | Zoom, average build per frame (worst) | 5.7–7.5 ms (8.2–11.6) | 5.5–6.7 ms (8.2–15.3) |
    | Garbage collections while typing (new / old) | 468 / 388 | 424–426 / 386 |

    The first "before" run was slower across the board than the other five. Page open, pan and zoom don't depend on the change; their differences are within run-to-run variation.
- **Rationale:** Typing on a crowded page is a known risk area. A line wrap in one note should cost what that note costs, not what the whole page costs.
- **Alternatives considered:** rebuilding the boxes in view only (still rebuilds dozens of boxes on every wrap); deferring the height change until typing pauses (the box would lag its text); caching inside the note module (other box types would still rebuild, and BoxHost itself would still be rebuilt for every box).

## 0096 — App icon: N with a superscript d
- **Date:** 2026-10-31
- **Status:** Active (supersedes 0082); amended 2026-10-31: at 16 and 20 px the N fills the icon less a 1 px margin
- **Decision:**
  - **Master:** `docs/design/icon/noted-icon.svg`, with a transparent 1024 px PNG beside it: a blue N with a superscript d, all strokes with round caps and joins, painted with one two-stop linear gradient (`gradientUnits="userSpaceOnUse"`), lighter at top left. The background is transparent.
  - **Generated files:** `app/scripts/generate_icons.dart` rasterizes the SVG directly, with no new dependency. It supports solid colours and two-stop linear gradients as fill or stroke paints, interpolated in sRGB and padded beyond the stops. It writes the same files as before:
    - the Windows `.ico` (16, 24, 32, 48, 64, 128 and 256 px) to `app/windows/runner/resources/app_icon.ico`
    - the macOS asset catalog PNGs in `app/macos/Runner/Assets.xcassets/AppIcon.appiconset`
    - the macOS `AppIcon.icns` and the Android and iOS icon sets in `app/icons/`.
    - Every size keeps the transparent background.
  - **Small sizes (32 px and below)** are fitted to the pixel grid:
    - Stroke widths round to whole pixels, and stroke edges fall on pixel boundaries. The N's stems are whole opaque pixel columns at 16, 20, 24 and 32 px.
    - At 16 and 20 px only the N is drawn. The d is dropped because it would be a smudge of one or two pixels.
    - *(Amended)* At 16 and 20 px the N is scaled up to fill the icon square, leaving a clear 1 px margin on every side. Its stroke width scales with the height (3 px at 16, 4 px at 20). The stems are spread apart so the N's outline is as wide as it is tall, which makes it wider than in the master. The first version of this entry kept the master's proportions and centred the N.
    - From 24 px the d is kept. It is snapped to the grid (whole-pixel circle radius) and moved right by whole pixels until a clear pixel column separates it from the N, as far as the icon's edge allows. At these sizes the master's gap between them is under one pixel, so they would otherwise merge.
  - **Test:** `app/test/icon_generator_test.dart` checks the gradient interpolation, that the master renders with its gradient, the N-only rule and the 1 px margin at 16 and 20 px, the d and its clear column at 24, 29, 32 and 48 px, and the whole-pixel stems at 16, 20, 24 and 32 px.
  - **Where it shows:** unchanged from 0082: the exe's icon resource (window, taskbar, Alt+Tab), both shortcuts (0054, 0063) and the exe in the zip.
- **Rationale:** The new master is the maintainer's chosen design. Generating every size from it keeps the platforms consistent, and fitting the small sizes keeps the 16 px taskbar and shortcut icon sharp. Filling the square makes the N as large as the 16 and 20 px slots allow. Keeping the master's proportions would leave the N almost the same size as when centred, because the N is taller than it is wide.
- **Alternatives considered:** keeping the d at 16–20 px (unreadable at that size); keeping the master's proportions at 16–20 px, centred (the first version of this entry; it leaves empty columns either side); an image library to rasterize the SVG (a new dependency, and it would blur the small sizes).

## 0097 — Two built-in toolbar layouts: Tabs and Contextual
- **Date:** 2026-10-31
- **Status:** Active (supersedes the layout part of 0068 and the far-right view controls of 0073); the Image and File placeholders replaced by 0098 and the Link placeholder by 0099; 0378 brings toolbars the user arranges into scope
- **Decision:**
  - **Choice:** Settings (the gear menu) has a Toolbar section with Tabs and Contextual. The choice is saved per device in `settings.json` as `"toolbar":"tabs"|"contextual"` and applies at once, without a restart. A missing, unknown or damaged value means Tabs, the default.
  - **Tabs (OneNote-style):** a 40px row of tabs above the 52px bar. Undo and Redo sit left of the tabs and Search all pages at the right end of the row, always visible. The bar shows the chosen tab's commands; Home is chosen at start.
    - **Home:** paragraph style (Normal, H1, H2, H3); bold, italic, underline, strikethrough, highlight, text colour; bulleted, numbered and check lists, outdent, indent; link, clear formatting.
    - **Insert:** table, equation, link, date and time; image, file, AI box, encrypted box.
    - **Draw:** select, pen, eraser, highlighter, lasso; the ink colours; the pen widths.
    - **View:** zoom out, zoom to 100%, zoom in, Fit all; page background, find on page.
    - On a read-only page a tab whose commands are all left out is hidden, which leaves View.
  - **Contextual:** one 52px bar. Select, Pen and Eraser, then Undo and Redo, at the left; Search, Fit all, the zoom level and the page background at the right. Between them a section filled with `surface-hover` shows the first that applies:
    - the ink colours and widths while the Pen is the active tool;
    - text tools while the caret is in a note: bold, italic, underline, strikethrough, highlight; the three lists, outdent, indent, clear formatting; table and equation;
    - otherwise the insert tools.
    - On touch input the left end and the middle wrap together.
  - **Layouts are data:** `toolbar_layout.dart` describes both as lists of command-id groups with tab labels and section conditions (a command that must be checked, or any of the section's commands enabled). They write to and read from JSON. Commands are only taken from the canvas registry (0067), and ids it doesn't have are skipped.
  - **Placeholders:** text colour, link, image, file, AI box, encrypted box, highlighter and lasso have no command yet. Each gets a disabled command with its label followed by "(coming later)". A module that registers the same id later replaces the placeholder.
  - **New note commands** (through `BoxModule.commands`, no Box API change): paragraph styles, bold, italic, underline, strikethrough, highlight (the editor's own highlight), bulleted, numbered and check lists, outdent, indent, clear formatting (removes bold, italic, underline, strikethrough, code, text colour and highlight; keeps links, formulas and equations) and insert date and time (`2026-10-31 14:05`). They act on the focused note and are enabled only while one has focus. Styles, marks and lists show as checked for the text at the caret. Their tooltips show the editor's own keys.
  - **Accessibility:** a checked text button (the paragraph styles) shows its state visually only. With a toggled semantics flag changing as the caret moved, the Windows app exited without an error during the integration suite.
- **Rationale:** The maintainer approved two built-in layouts. Tabs keep every command one tab away without crowding a single bar. Contextual keeps one short bar by showing only what fits the current task. Keeping both as data lets user-arranged toolbars build on them later; that customisation stays out of scope.
- **Alternatives considered:**
  - The full Home set in the Contextual text section: it overflows a canvas about 1100 px wide.
  - The paragraph style as a dropdown: opening a menu takes focus from the note, which disables the note commands before the choice runs.
  - Leaving table and equation out of the Contextual text section: they insert at the caret, so the insert section, which shows when no note has the caret, could never run them.

## 0098 — Image and file boxes, and where their files are stored
- **Date:** 2026-10-31
- **Status:** Active (page format change approved by the maintainer; Box API 0.7 and the attachments package approved retroactively); amended by 0102 (Delete, alt text below the picture); landing kept files amended by 0124; verification and damaged copies amended by 0132; attachment names checked before use, 0133; conversion verified in the page folder and asking before opening runnable files, 0134; moving and deleting the assets folder amended by 0186; the size guard applied to one import's images together by 0191; the text an AI reads of both boxes amended by 0336; amended by the build team, run 2026-12-30-02: unknown fields; amended by 0371
- **Decision:**
  - **Setting "Store images and files":** on pages and binders, either *In a folder beside the page* (the default) or *In the page file*.
    - It is stored as `"attachments":"folder"|"embedded"` in the page header's `noted` object or in the binder file. An absent value means the page follows its parent.
    - It is inherited like the other settings (0027): the page's own choice, else the nearest parent page's, else the binder's, else folder. The page menu also offers *Same as parent*.
    - An unknown value is kept as written and read as "follow the parent".
  - **Folder mode:** a file is written once to `<page id>.assets/<content hash>.<ext>` beside the page file, where the hash is SHA-256 and the extension is lowercase. The box stores the file's name relative to that folder, its hash, its display name and its size. Because the name is the content hash, two devices adding the same file write the same name, so they can't conflict. A file already there is left alone.
  - **Embedded mode:** the box stores the bytes as base64, with the hash.
  - **Reading:** every box reads both kinds, whatever the current setting.
  - **Size guard:** files over `embedLimitBytes` (5 MB) always go to the folder, even in embedded mode, with a one-line notice.
  - **Converting:** the page menu's *Embed attachments* and *Move attachments to folder* convert every image and file box on the page as one undo step. Over-limit files and files that haven't arrived stay in the folder, and the action reports the over-limit ones by name. Folder files are not deleted by embedding.
  - **Fields Noted doesn't know** stay through an alt text edit and a conversion (`packages/boxes/attachments/test/unknown_fields_test.dart`, "stay through an alt text edit", "stay when a $key box is converted to ${to.name}"). A conversion that would lose a stored value leaves the box as it is and says so (`stored_types_test.dart`, "to ${to.name} that would drop a stored value leaves the $key box as it is, says so and counts it (2026-12-30 discovery-7 R-6)").
  - **The core and the assets folder:** the core never reads box data (invariant 2). It handles the folder by name only:
    - it moves with its page, including between storage folders (copy, then remove the original);
    - saving a template copies it to `<templateId>.assets/<page id>/` beside the template file, and using the template copies it under the new page id; deleting the template removes the copy;
    - deleting a page sets the folder aside in `deleted-attachments` beside `binders.json`; undo puts it back, and it is removed once the delete can no longer be undone;
    - a file that can't be written because the page's folder is away is kept in the recovery folder (0070) as `<page id>.assets/` and read from there. It is moved into place when the recovered page lands.
  - **Missing files:** a box whose folder file isn't there yet shows *Still syncing*. It fills in when the file arrives: the notebook's folder watcher and a watcher on the open page's assets folder notify the boxes.
  - **Image box (`noted.image`):**
    - It is created by Insert → Image (a file dialog), by pasting an image on the canvas, or by dropping an image onto it, at the drop point. Pasting an image while the caret is in a note creates an image box to the right of the note, top-aligned, not inline.
    - It takes PNG, JPEG, GIF (shown as its first frame), WebP and BMP. A new box is the image's pixel size, with the longer side at most 480.
    - The original is kept. It is displayed from a PNG copy downscaled to at most 1600 px on the longer side, cached in the local app data `cache` folder, which is outside the page folders and never synced.
    - Resizing keeps the aspect ratio; holding Shift resizes freely.
    - Alt text is edited in a field over the image's bottom edge, shown on hover or while the box is selected. A click on an image or file box selects it. The text snapshot is `[image: <alt text>]`, and the AI sees only that.
  - **File box (`noted.file`):** created by Insert → File or by dropping any non-image file. It shows an icon for the file type, the name and the size; a double-click opens the file with the system's default app (an embedded file opens from a temporary copy). The snapshot is `[file: <name>]`.
  - **Modules:** both are box modules in `packages/boxes/attachments`. They go through the Box API (0.7: `AttachmentStore`, `fileAffinity`, `createFromFile`, `convertAttachments`, `aspectRatio`, `insertFiles`).
  - **Toolbars:** Image and File are real commands in the Tabs (Insert) and Contextual (insert section) layouts, replacing their placeholders (0097).
  - **Dependencies:** `crypto` (BSD-3-Clause) for SHA-256; `desktop_drop` 0.8.4 (Apache-2.0) for drops, because 0.9 needs a `cross_file` that appflowy_editor doesn't allow yet; `pasteboard` (Apache-2.0) for clipboard images; `url_launcher` (BSD-3-Clause) to open files.
- **Rationale:**
  - A folder beside the page keeps page files small and lets sync clients move large files on their own; content-hash names make concurrent adds safe.
  - Embedding suits a page that must travel as one file.
  - Inheriting the setting matches the other page settings.
  - The size guard keeps page files, which are rewritten on every save, from growing past what sync handles well.
- **Alternatives considered:**
  - Folder only (8/10): simplest, but a page couldn't travel as one file.
  - Embedded only (5/10): every save rewrites large files, and page files grow without limit.
  - One shared folder per binder (6/10): files would be shared between pages, but moving a page out of the binder, templates and deletes would need reference counting.

## 0099 — Links in notes
- **Date:** 2026-10-31
- **Status:** Active (replaces the Link placeholder of 0097); amended by 0136 (Link needs a caret)
- **Decision:**
  - **Link (Ctrl+K)** is a note command, in the Tabs layout (Home and Insert) and the Contextual layout (text and insert sections). It opens a dialog for the address:
    - With text selected, the selection becomes the link.
    - With the caret inside a link, the whole link is edited, and the dialog offers *Remove link*.
    - With a bare caret elsewhere, the address is inserted as linked text.
    - An address without a scheme gets `https://`; `mailto:` and other schemes are kept.
    - Saving with an empty address on an existing link removes it.
  - The link is appflowy_editor's own `href` text attribute, so the note format is unchanged.
  - Ctrl+K replaces appflowy's link menu in notes.
  - **Ctrl+click** (Cmd+click on macOS) on a link opens it with the system's browser or default app, both in the editor and in the light view (0092).
- **Rationale:** Links are common in notes. One dialog covers insert, edit and remove, and uses the storage the editor already has.
- **Alternatives considered:** appflowy's own link menu (a separate overlay with its own styling); opening links on a plain click (it would move the caret instead of letting the user edit the link text).

## 0100 — The page AI setting
- **Date:** 2026-10-31
- **Status:** Superseded by 0109 (Open, Privileged, Guarded); first entry of the AI phase; implemented the setting of 0028
- **Decision:**
  - **Values:** each page has an AI setting:
    - **Off:** invisible to AI.
    - **Box only:** listed, but an AI reads only its own boxes there.
    - **Whole page:** every box can be read.
  - **Storage:** `"ai":"off"|"box"|"page"` in the page header's `noted` object, and the same key in a binder file. An absent value means the page follows its parent. An unknown value is kept as written and read the same way as an absent one.
  - **Inheritance (0027):** the page's own choice, else the nearest parent page's, else its binder's, else **Off**, the app-wide default.
  - **Where it shows:** the page menu has an *AI access* section: *Same as parent (…)*, which shows the value it inherits, then Off, Box only and Whole page. The binder menu has the same section, headed by *App default (Off)*.
  - **Code:** `AiSetting`, `effectiveAiSetting` and the header and binder accessors are in noted_core (`src/ai/ai_setting.dart`).
- **Rationale:** AI access has to be chosen per page and default to nothing. Inheriting it like the other settings lets a whole binder or subtree be opened, or kept closed, with one choice.
- **Alternatives considered:** a default of Box only (it would list every page's title to any connected AI without the user choosing it); an app-wide switch only (too coarse for notebooks that mix private and shared pages).

## 0101 — Read-only MCP server
- **Date:** 2026-10-31
- **Status:** Active (AI phase; implements reading for 0028 and invariant 4; amended by 0103 and 0106: writes go through the running app; amended by 0109 and 0110: Open/Privileged/Guarded and code-based reads; amended by 0331, 0332 and 0336: what a read shows; amended by 0333 and 0337: search)
- **Decision:**
  - **Program:** `packages/noted_mcp`, a separate pure-Dart executable (`noted_mcp.exe`) speaking MCP over stdio with the Dart team's `dart_mcp` (BSD-3-Clause, approved by the maintainer).
  - **Reads:** saved page and binder files only, from the folders the app lists in `%APPDATA%\Noted`:
    - the default `pages` folder;
    - `settings.json`'s default page folder;
    - `binders.json`'s standalone folders and binders.
  - Every call reads the files afresh. It never writes, never creates a folder, and never uses anything from a running app's screen or memory.
  - **Tools:**
    - `list_pages`: id, title, parent, AI setting and folder or binder. The parent is the nearest visible ancestor, so a hidden page in between isn't revealed.
    - `read_page`: markdown. The title, then each box in reading order (top to bottom, then left to right) with its type. Notes are written as markdown, including headings, styles, lists, check lists, links, equations and tables, with a formula cell showing its value. Drawings are `[drawing]`, images `[image: alt]`, files `[file: name]`.
    - `read_box`: one box as `read_page` shows it.
    - `search`: titles, plus the text of Whole page pages, with core search matching and snippets.
  - **Enforced on every call:**
    - Off pages are invisible in every tool. Asking for one gets the same answer as for a missing page, and a `noted:` link to one keeps only its text.
    - Box only pages are listed and their titles searchable, but no box content is returned.
    - Whole page pages are readable in full.
    - Encrypted boxes (an encrypted type, or a header that says so) and boxes of unknown types are always a placeholder, never their data or stored snapshot.
    - Binders whose file is unreadable or marked locked or encrypted are left out whole.
  - **No key access, no decryption code (invariant 4):**
    - The server imports only `noted_core_read.dart`, the read-only part of the core (model, format, binder, tree, search, AI setting), and `dart_mcp`.
    - A test walks its whole import graph. It fails on any Flutter, crypto, key or encryption library, on `dart:ffi`, on any other Noted library, and on any dependency besides `dart_mcp` and `noted_core`.
  - **Hookup:**
    - `noted_mcp.exe` is compiled into the release folder and the zip.
    - `app/scripts/register-mcp.ps1` registers it with Claude Code (`claude mcp add noted -s user`) and prints the Claude desktop `mcpServers` entry.
    - `docs/mcp.md` documents both.
- **Rationale:** A separate, read-only process that knows only saved files can't leak live edits, keys or decrypted content, and enforcing the AI setting on every call keeps the page owner in control.
- **Alternatives considered:**
  - A minimal JSON-RPC implementation written in-house: no dependency, but the protocol would be kept up to date by hand.
  - Serving from the running app: it would break invariant 4 and expose live screen state.
  - Using the stored text snapshot of unsupported boxes: it is the module's own text, but the maintainer requires a placeholder for anything the server can't vouch for.

## 0102 — Image and file boxes: Delete, and the alt text below the picture
- **Date:** 2026-10-31
- **Status:** Active (amends 0098; Box API 0.8, approved by the maintainer)
- **Decision:**
  - **Selecting:** a click on a box's content that doesn't move the focus into it selects the box, as a click on its grip does. This applies to an image, a file and a drawing. The canvas checks two frames after the click, so content that takes the focus (a note opening its editor) keeps it. A click inside a box that is being edited, or one that opens a menu, never selects.
  - **Deleting:** Delete or Backspace removes the selected image or file box through the canvas's Delete command, and undo brings it back. Typing in the alt-text field doesn't delete the box.
  - **Alt text:** the field is a strip below the picture (28 page units) and never covers it. A new image box is the picture's size plus that strip. The picture is fitted inside its area without distortion.
  - **Box API 0.8:** `BoxModule.aspectRatioExtraHeight` (default 0) is a fixed height below the part that keeps `aspectRatio`. While resizing, the canvas keeps `height − extra = width / aspectRatio`, so the picture keeps its shape and the strip its height.
  - **Approvals:** the maintainer approved Box API 0.7 and `packages/boxes/attachments` retroactively, and requires asking before any further Box API change or new package, even an additive one.
- **Rationale:** Images and files should be deleted like any selected box. A caption over the picture hid part of it.
- **Alternatives considered:** letterboxing the picture inside a box that keeps its overall shape (no API change, but resizing could leave empty bands); a delete hook in the Box API (unneeded once a click selects the box).

## 0103 — Invariant 4: the MCP server writes only through the running app
- **Date:** 2026-10-31
- **Status:** Superseded by 0114 (the server may verify codes, keep its own log and write opted-in AI boxes while Noted is closed); was active (approved by the maintainer; supersedes the earlier wording of architecture invariant 4, "a separate executable with no key access and no decryption code" with reading only; amends 0101)
- **Decision:** Architecture invariant 4 reads:
  - The MCP server is a separate executable with no key access and no decryption code.
  - It reads saved page files only. AI-facing output is never built from the live screen.
  - It never writes any file.
  - Its only way to change content is to send a write request to the running Noted app over a local connection.
  - The app decides: it accepts a request only for a box owned by the requesting AI's token, on a page whose AI setting allows writing, and saves it through its normal path. It rejects everything else.
  - If the app isn't running, every write fails.
- **Scope:** AI boxes, AI writing through the app, and AI connections and tokens are in the current phase. Per-AI rules, tiers and lanes are not.
- **Rationale:** An AI has to be able to write into its own box (0008) without the server gaining a way to touch files, keys or other boxes. The app already owns saving, undo, sync and conflicts, so a write that goes through it gets all of them, and a server that can only ask can't bypass them.
- **Alternatives considered:** the server writing page files itself (it would duplicate the save path, race the app's own saves and conflict handling, and break "never writes a file"); writes queued in a file for the app to pick up later (a file write by the server, and no immediate answer).

## 0104 — The AI box
- **Date:** 2026-10-31
- **Status:** Active, amended by 0117 (Writer permissions, `replace_ai`), 0118 (markdown import moved to the core) and 0351 (a new box goes to a free place in view when the middle is taken); earlier, amended: the owner and the *Connected AI* menu are superseded by 0108 (per-box codes); markdown import amended by 0113 (code and raw HTML kept as text). Implements AI writing for 0008 and the AI-authored tag of 0028; new package under delegated authority
- **Decision:**
  - **Module:** `packages/boxes/ai` (`noted_box_ai`), type `noted.ai`, a box type through the Box API like any other. Insert → *AI box* (in both toolbars) adds one at the middle of the view, selected and ready to type in. It is never removed as empty. It can be inserted on a page of any AI setting, but on an Off page no AI can read or write it.
  - **Content:** a note document, stored in the note box's shape (`{"document": …}`), edited with the note box's editor. The user can type in it too.
  - **Owner:** `"owner"` in the box data is the id of the AI connection that owns it (0105), never a token or secret. The *Connected AI* menu on the box picks it from the app's connections, or *None*. An id that isn't a current connection (revoked, or made on another device) owns nothing, so the box is ordinary user text.
  - **AI-written mark:** each block an AI writes has `noted_ai` in its data: an FNV-1a 64-bit fingerprint of the block's type and text, including inline equation formulas and link targets. The mark counts only while it matches, so editing the text, changing the block's type, or typing into a block copied from it ends the mark; bold, a to-do tick or a level change don't. Stale marks are removed before each commit. AI-written blocks show a thin bar beside them, and the box has a small *AI* label.
  - **Writes:** `replace` turns the AI's markdown into the box's whole content; `append` adds it after the existing blocks. Markdown import keeps only text blocks (paragraphs, headings, lists, to-dos, quotes, dividers, tables, equations), so images, fenced code blocks and raw HTML are dropped, and keeps a link's address only for `http`, `https` and `mailto`. An open editor starts over when the box's data changes from outside, so typing can't commit over an AI's write; it keeps the focus, so the box stays being edited.
  - **Snapshot and AI text:** the box's markdown, with each run of AI-written blocks between `<ai-written>` and `</ai-written>` lines; `<` in the text is escaped so the markers can't be forged. Search and the MCP server read this, so another AI sees which text came from an AI.
- **Rationale:** Reusing the note document keeps one editor and one markdown conversion. Tagging blocks by fingerprint needs no clean-up on edit: a changed block simply stops matching.
- **Alternatives considered:** a separate AI-only box the user can't type in (0008 has the conversation happen in the box); a box-level "AI-written" flag (too coarse once the user edits part of it); storing the AI's raw markdown (it would drift from what the editor shows); per-box AI-read and AI-write switches from 0008 (not built in this phase).

## 0105 — AI connections and tokens
- **Date:** 2026-10-31
- **Status:** Superseded by 0108 (per-box codes); implemented the revocable identity tokens of 0028
- **Decision:**
  - **Where:** gear menu → *AI connections*: list, add, rename and revoke.
  - **Token:** adding a connection makes `noted_<id>_<key>`: a random 16-hex-digit id and a random 256-bit key in base64url. It is shown once, with *Copy*, and the dialog can't be dismissed by accident while it shows.
  - **Storage:** `settings.json` (local app settings, never synced and never in page files) holds `"aiConnections"`: `[{id, name, hash, created}]`, where `hash` is the SHA-256 of the key. Tokens are compared in constant time.
  - **Checks:** the app reads the connections from the settings file on every check, so a revocation (here or in another Noted on the same computer) takes effect on the next request. A settings file that can't be read accepts no token; a missing file has no connections.
  - **Revoking:** the connection's requests are rejected at once. Its boxes keep their content and become user-owned text (0104); no page is rewritten.
  - **Registering:** the MCP server reads the token from `NOTED_TOKEN`. `app/scripts/register-mcp.ps1 -Token …` passes it to Claude Code; `docs/mcp.md` documents this and the Claude desktop entry.
- **Rationale:** A token per AI app gives each one its own boxes and lets the user cut one off without touching the others. Keeping only a hash means the settings file can't be used to write as an AI. Reading a connection's own boxes on Box only pages is scoped by the token's id alone (0106).
- **Alternatives considered:** one shared token for every AI (no per-AI ownership or revocation); tokens in page files (they would sync to every device and every reader of the page); OS secure storage for the hashes (unneeded for a hash, and platform-specific).

## 0106 — The AI write path
- **Date:** 2026-10-31
- **Status:** Active, amended by 0110 (ai-link/2, codes instead of tokens, MCP tools 0.3.0) and 0124 (closed-page writes reread and merge); implements invariant 4 as worded in 0103; extends 0101; "Applying" amended by 0195 (a turn per box); "Local link" amended by 0225 (ai-link/3)
- **Decision:**
  - **Local link:** while it runs, the app listens on loopback TCP (`127.0.0.1`, a port chosen by the system) and writes `ai-link.json` (`{"format":1,"port","pid","nonce"}`) in its data folder (`%APPDATA%\Noted`), removed on a clean exit. A client connects to loopback only and reads the greeting line `{"noted":"ai-link/1","nonce":…}`; it sends nothing unless the nonce matches the file. One request per connection, as one JSON line of at most 1 MiB: `{"noted":"ai-link/1","op":"write_box","token":…,"box":…,"mode":"replace"|"append","content":…}`. The app answers with one line, `{"ok":true,"page":…,"box":…}` or `{"ok":false,"code":…,"message":…}`, and closes the connection. Reads time out after 5 s, and at most 8 connections are open at once.
  - **Acceptance:** a write is accepted only if all of these hold, otherwise it gets the code in brackets:
    - the token is valid and not revoked (`bad_token`);
    - the box exists on a page whose AI setting is Box only or Whole page; an Off page answers like a missing box (`no_box`);
    - the box takes AI writes (`not_writable`) and is owned by that token's connection (`not_owner`);
    - the box isn't in a sync conflict (0020) (`conflict`);
    - the page can be edited: not in a locked binder, not read-only (`locked`).
    - Other answers: `bad_request`, `busy` (still loading, or the settings can't be read for a moment; nothing changed) and `save_failed`. A code the client doesn't know is read as a failure, keeping the app's message.
  - **Applying:** writes are handled one at a time. The token is checked again just before the change. On the open page the write replaces the box's data through the canvas, so it shows at once and is one undo step, then is saved. On any other page it is saved through the same store, with a recovery copy if the page's folder is unavailable. Both go through the normal sync and conflict handling.
  - **MCP tools (server 0.2.0):** `list_my_boxes` (the boxes the token's connection owns, on pages that aren't Off) and `write_box(box_id, content, mode)`, where `mode` (`replace` or `append`) is required. The server forwards the write and returns the app's message, as a tool error when the write was refused, or its own "Noted isn't running" message when the app can't be reached. It never writes a file: a source scan of every Noted library it imports fails on any file-writing API, and on any socket API outside the link client.
  - **Box only reading:** on a Box only page, `read_page`, `read_box` and `search` return box content only from that AI's own boxes. Titles stay listed and searchable (0101), and a page with none of that AI's boxes reads as its title and a note. The server identifies the connection by the token's id, as listed in `settings.json`; only the app verifies the key, so reading never needs it, and a token with a listed id and any key reads that connection's boxes. Off pages stay invisible.
- **Rationale:** Loopback TCP works the same on every desktop platform. Dart can't serve a Windows named pipe without native code, and binding a Unix domain socket failed on Windows when tried with the Dart SDK used here. The nonce stops a client from sending a token to another program that took the port. Routing every write through one queue in the app keeps writes, saves and page switches in order.
- **Alternatives considered:**
  - A Windows named pipe: it needs FFI on the app side and an exception to the server's no-FFI rule.
  - Unix domain sockets: binding one failed on Windows (see above).
  - Scoping Box only reads by verifying the full token in the server: it would need the hash and a crypto library in the server, which the invariant test keeps out.

## 0107 — Box API 0.9: AI writes and the view's centre
- **Date:** 2026-10-31
- **Status:** Active (additive; decided by the PM under delegated authority)
- **Decision:**
  - `AiWriteMode` (`replace`, `append`) and `AiWrite` (`connectionId`, `content` as markdown, `mode`) in noted_core.
  - `BoxCodec.aiOwner(data)`, default null: the owning connection's id.
  - `BoxCodec.aiWrite(data, write)`, default null: the data after the write, or null if the type takes no AI writes. The host checks ownership and the page's AI setting first.
  - `CommandHost.viewCentre` (noted_canvas): the middle of the visible view in page coordinates, or null without a view. `CanvasController.insertBox` takes an optional `autofocus`.
  - Recorded in `packages/noted_core/BOX_API_CHANGELOG.md`.
- **Rationale:** The host must ask a box type, not parse its data, to learn who owns it and to apply a write (invariant 2).
- **Alternatives considered:** the app reading the AI box's `"owner"` key directly (the core would parse a module's data); a separate AI-box-only interface outside the Box API (invariant 1).

## 0108 — Per-box AI codes and their safeguards
- **Date:** 2026-11-01
- **Status:** Active, amended by 0115 (approval per code, not per session) and 0117 (Writer permissions, closed-app writes) and 0123 (revoked codes keep their history) (approved by the maintainer; supersedes 0105 and the owner and *Connected AI* parts of 0104); approval wording amended by 0225. Extended by 0264. "Storage" amended by 0239 and 0249: a box's codes and Writer settings are kept in its record in the page file and sync with it; `ai-access.json` keeps this computer's approvals and last use, and an older build's codes and Writer settings until they are moved (`box_settings_in_document_test.dart`, "a code is issued into the box record, shown once saved, and survives a reload", "migration: an older build's codes move into the box on open; an approved code needs no new question" and "an approval on machine A does not approve the code on machine B"). "Migration": keeping `aiConnections` as written is superseded by 0119, which removes it at the next save (`settings_ai_connections_kept_test.dart`)
- **Decision:**
  - **Rules live in the AI box.** Page and binder settings never govern what happens inside an AI box. An AI box is reachable through its own codes whatever its page's AI access (0109).
  - **Connecting:** in an AI box, *Connect a chat* → *Writer* or *Reader* → a label the user types (for example "Feedback – work chat") and an optional expiry (none, 1, 7 or 30 days). Noted shows the code once, titled "Code for <label>", with *Copy*; the dialog can't be dismissed by accident while the code shows, nor while it is being issued.
  - **Codes:** `noted_<16 hex id>_<256-bit key in base64url>`. Only the SHA-256 of the key is stored; keys are compared in constant time. Each code is scoped to one target and one role. A box has at most one Writer: issuing a new Writer retires the old one, after a warning. Any number of Readers. A role or target kind the app doesn't know grants nothing.
  - **Storage:** local and never synced: `ai-access.json` in the app's data folder (`%APPDATA%\Noted`), holding each code's id, target (kind, id, and for a box the page id at issue), role, label, hash, created, last used, expiry and approved sessions, plus each box's *Ask before each write*. Unknown fields and unparseable times are kept as written; an unparseable expiry counts as expired. A missing file has no codes; an unreadable or newer-format file accepts no code and is never overwritten. Writes go through a lock file and an atomic rename. The file is re-read on every check, so a revoke takes effect on the next request.
  - **Safeguards:**
    - Codes work only on this computer: the link listens on loopback only (0106).
    - **Approve new connections:** each `noted_mcp` process makes a random session id (32 bytes). The first time a code is used from a new session, Noted asks "<app> wants to read and write <label>. Allow?" (*read* for a Reader code). *Deny* is the default button. Nothing reaches the box until allowed. Approved sessions are listed under the code and can be revoked; a revoked session is asked again.
    - The app name comes from the MCP client's `clientInfo`; control characters become spaces and Unicode format characters are removed before it is shown, stored or logged.
    - One question is on screen at a time; the others wait. Each code may have one question waiting and all codes together four; more get `busy`. After a *Deny*, new sessions of that code are refused without a question for 30 s. An unanswered question is refused after 45 s.
    - **Ask before each write** (per box, optional): every write shows a question with a short preview of the content.
    - **Activity log:** `ai-activity.json` beside the codes, the last 1000 reads and writes with time, app, connection label, operation and result. Shown in the box's connections panel. An unreadable or newer log is left alone.
    - **Expiry** per code; an expired code is shown as expired and refused.
  - **The box's connections panel** (from the indicator in the box header): each code with label, role, created, last used and expiry; its sessions, each revocable; *Revoke* with a confirmation; the *Ask before each write* switch; the activity list. These work on a read-only page too, since they change only the local store.
  - **The AI sees boxes only by id:** a box code reads and writes that box only, with no page title, page id or page list; links in it become plain text.
  - **Migration:** the app-wide AI connections of 0105 and `NOTED_TOKEN` are removed. An `"aiConnections"` value already in `settings.json` is kept in the file as written but no longer used. An AI box that has an `"owner"` keeps it and its text untouched (invariant 2) and has no writer until a code is issued.
  - **Box API:** unchanged. The host no longer calls `BoxCodec.aiOwner`; `AiWrite.connectionId` carries the id of the Writer code. The app reaches the AI box through `AiModule(access: AiBoxAccess)`, the module's own constructor.
- **Rationale:** Each AI box decides who may read or write it, and the user can see and cut off each chat separately. Keeping codes local and hashed means a synced page file or a copied settings file can't be used to reach a box, and approval per session stops a leaked code from being used silently by another program.
- **Alternatives considered:** keeping app-wide connections that own boxes (one identity could reach every box it owns, and ownership synced in page files); codes stored in the box data (they would sync to every device and every reader of the page); a per-write question always on (too disruptive for routine writes, so it is optional per box).

## 0109 — Page and binder AI access: Open, Privileged, Guarded
- **Date:** 2026-11-01
- **Status:** Active, amended by 0119 (the access-loss note, the pin option) (approved by the maintainer; supersedes 0100); pages under a page with a field twice amended by 0306; Privileged pages of a chosen binder, for AI apps on this computer, amended by 0338
- **Decision:**
  - **Values**, from loosest to strictest:
    - **Open:** any AI using this Noted's MCP server can read the page. No code needed.
    - **Privileged:** only a chat holding a Reader code for the page or a binder above it can read it. Page and binder codes work like box codes (0108): label, hash only, revoke, new-connection approval, activity log, expiry. A code on a binder or page covers everything under it that isn't tightened further. An *Organize* role is planned and not built.
    - **Guarded:** no AI access. The app default, so new pages and binders are Guarded unless set.
  - **Storage:** `"ai":"open"|"privileged"|"guarded"` in the page header's `noted` object and in the binder file, as in 0100.
  - **Migration:** a stored `page` reads as Open; `off` and `box` read as Guarded. Any other value is kept as written and treated as Guarded. Nothing is rewritten until the user picks a value.
  - **Inheritance and tightening:** the effective value starts at the binder's value (any of the three; none means the app default, Guarded). A top-level page outside any binder whose header records no parent may choose any value. Every other page can only tighten: its effective value is the stricter of its own and the inherited one, and looser choices are not offered. A page whose recorded parent can't be read (missing, unreadable or looping) starts from Guarded. Binders have no exemptions above them.
  - **What a page AI reads:** every box of a readable page except encrypted boxes and boxes of unknown types, which stay placeholders. That includes other AIs' boxes, whose `<ai-written>` markers show what an AI wrote (0104). Search covers only what that AI can see. A page AI never writes page content; an AI writes only in its own box. Organizing pages is for a later entry.
  - **Locked binders:** a plain in-app binder lock hides that binder's pages from page AI; AI boxes in them stay reachable by their own codes. Encrypted content is never readable (`noted_mcp` has no keys).
  - **Code:** `AiAccess`, `effectiveAiAccess` (value and source), `inheritedAiAccess` and `allowedOwnAiAccess` in noted_core (`src/ai/ai_access.dart`); `ConfigSource` names where a value comes from.
- **Rationale:** Readable without a code, readable with one, or not at all covers the cases users asked for, and Guarded by default means nothing is exposed without a choice. Tightening only means a parent's choice can't be undone by a page below it.
- **Alternatives considered:** keeping Off, Box only and Whole page (Box only no longer means anything once boxes carry their own codes); letting pages loosen their parent's value, as 0100 did (a single page could escape a Guarded binder); rewriting legacy values on load (it would change files the user hasn't edited, against invariant 2's spirit).

## 0110 — How code checks work: ai-link/2 and MCP server 0.3.0
- **Date:** 2026-11-01
- **Status:** Active, amended by 0116 (closed-app reads, the running lock, the server log) and 0117 (closed-app writes) and 0122 (merge_requests and propose_merge) and 0133 (registering a copy) (approved by the maintainer; amends 0101 and 0106; implements invariant 4 for codes); "Order of checks" amended by 0195; "Link protocol" amended by 0225 (ai-link/3); "Registering" extended by 0272's build (run 2026-12-14-02): `app/scripts/register-mcp.ps1` also sets the server in Claude desktop's config (`docs/mcp.md`)
- **Decision:**
  - **Open pages** are read by `noted_mcp` from saved files, as before; this works with Noted closed.
  - **Anything that needs a code** (box reads and writes, Privileged pages) goes through the running app over the link, so the app checks the code, its expiry, its role and target, and the session's approval, and logs the request. With Noted closed, code-based access fails with "This needs Noted running: codes are checked by the app. Open Noted and try again."
  - **Content comes from saved data only.** For a read, the app returns a grant and `noted_mcp` reads the saved files itself: a box grant `{kind:"box", box, page}` or a pages grant `{kind:"pages", pages:[…]}` with the page ids the code covers (Privileged or Open by effective access, minus Guarded and tightened pages and pages of locked binders). `noted_mcp` also checks each granted page's access in the saved files, so a grant can't widen access.
  - **Link protocol `ai-link/2`:** the transport of 0106 (loopback TCP, `ai-link.json`, nonce greeting, one JSON line of at most 1 MiB per connection, at most 8 connections, 5 s to send the request). Every request carries `code`, `session` and `app` (at most 128 and 200 characters). Operations: `write_box {box, mode, content}` → `{ok:true, box}` (no page id or title); `access {action, target}` → a grant; `describe_code` → kind, id, role and expiry. `read_box` and `read_page` access need a target. Error codes: `bad_request`, `busy`, `bad_code`, `expired`, `not_approved`, `wrong_role`, `no_box`, `not_writable`, `conflict`, `locked`, `save_failed`; a code from a newer app keeps its wire name and message. Anything that isn't an `ai-link/2` JSON object, such as an HTTP request, is closed at once with no answer.
  - **Order of checks in the app:** the code (an unreadable store or a busy lock answers `busy`), expiry, role and target, the session's approval, then the operation. The code is checked again after any question, so a revoke or expiry during a question refuses. Each request has one deadline of 50 s for its questions, the wait for the notebook to load and the per-write question, below the MCP client's 55 s; a client that has gone away gets nothing applied.
  - **Writes:** the 0106 rules without ownership and the page setting: the box exists, takes AI writes and its type is allowed on its page (0111) (`not_writable`), isn't in a sync conflict, and its page can be edited. A write is one undo step and is saved through the normal path.
  - **MCP tools (server 0.3.0):** `list_pages(code?)`, `read_page(page_id, code?)`, `read_box(box_id, page_id?, code?)`, `search(query, code?)`, `write_box(box_id, code, content, mode)` and `describe_code(code)`. `list_my_boxes` and `NOTED_TOKEN` are removed. Box ids are unique per page; `page_id` narrows a read without a box code. A box code on a page tool answers `wrong_role`. Privileged and Guarded pages answer like missing pages to a chat without a covering code.
  - **Registering:** `app/scripts/register-mcp.ps1` registers `noted_mcp.exe` with Claude Code without a token; `docs/mcp.md` documents the tools, codes and the Claude desktop entry.
- **Rationale:** Only the app holds the code store, so only the app can check codes, ask the user and keep the log. Returning grants instead of content keeps one renderer, in the server, reading saved files only, so nothing from the live screen reaches an AI (invariant 4).
- **Alternatives considered:** the app returning rendered content (a second renderer, and a path from the app's state to the AI); `noted_mcp` verifying codes itself (would let code-based reads work with Noted closed; it needs hashing in the server and is listed for the maintainer, not built).

## 0111 — Box types allowed per page and binder
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; extends 0035); merges and undo amended by 0166
- **Decision:**
  - **Setting:** `"boxTypes":{"<type id>": true|false}` in the page header's `noted` object and in the binder file; `false` means not allowed here. An absent type inherits. Unknown keys and non-boolean values are kept as written; a non-boolean value is read as absent.
  - **Inheritance:** like AI access (0109): a binder, or a top-level page outside any binder, may allow or disallow; every other page can only disallow. A type is allowed on a page unless the page or a level above disallows it. The always-on note type can't be disallowed.
  - **Disallowed behaves like a switched-off module (0035)** on that page: its boxes show their saved snapshot, read-only, marked "Not allowed on this page"; its Insert and tool commands are disabled with "(not allowed on this page)" in the tooltip; pasted or dropped files don't create boxes of that type; *Embed* and *Move to folder* (0098) skip them; the conflict dialog for one shows only the two snapshots and offers no manual edit, as for a module the device can't run (choosing a whole version or keeping both still works); AI writes to such a box answer `not_writable`. Nothing is deleted or rewritten, and allowing the type again restores the boxes. The MCP server still reads such boxes; they can't be written.
  - **Code:** `src/model/box_types.dart` in noted_core; the app passes the page's disallowed type ids to `PageCanvas.disallowedTypes`, and `ModuleRegistry` gains `isSwitchable` and an `exclude` set on `moduleForFile` (host-side, not the Box API).
- **Rationale:** Some pages or binders shouldn't hold certain box types (for example AI boxes in a private binder) without the user losing what is already there.
- **Alternatives considered:** deleting or hiding disallowed boxes (data loss, against invariant 2); an app-wide switch only (already exists in 0035 and is too coarse); hiding disallowed boxes from the MCP server too (the setting controls inserting and editing, not confidentiality).

## 0112 — The Page and Binder settings panel
- **Date:** 2026-11-01
- **Status:** Active, amended by 0119 (scroll cue, pin option) and 0136 (settings in row menus, Location) (approved by the maintainer; moves the settings of 0098 and 0109 and page backgrounds out of the right-click menus)
- **Decision:**
  - A **Page settings** button beside the page title and a **Binder settings** button on the binder cover and in the sidebar binder header open one shared panel (a dialog with *Close*).
  - **Sections:**
    - **Background** (pages only).
    - **Images and files:** the inherited storage and its source; for a page, *Embed* or *Move to folder* with the result shown inline.
    - **AI access:** *Same as …* with the inherited value and its source (for example "Same as binder (Privileged)"), then only the values that tighten it; a binder shows *App default (Guarded)* and all three. When Privileged, or when codes exist, a **Codes** list: *Connect a chat* (Reader) → label and expiry → the code once with *Copy*; each code with label, created, last used and expiry, its sessions (revocable) and *Revoke* with a confirmation; the latest activity.
    - **Box types allowed:** each switchable module with *Allowed* / *Not allowed here*, its inherited value and source; on a page, a type disallowed above shows "Not allowed (set by …)" and offers nothing.
  - Each setting shows its inherited value and source. Pages can set a tightening exemption per setting; binders can't.
  - **Right-click menus** keep only page and binder actions (new subpage, rename, move, template, delete); the settings entries are removed.
- **Rationale:** One place for every page and binder setting, showing where each value comes from, replaces settings scattered across context menus.
- **Alternatives considered:** a side sheet (more room, but the panel is short enough for a dialog and matches the AI box dialogs); keeping settings in the context menus (no room to show inherited values, sources or codes).

## 0113 — Follow-ups to run 2026-11-01-01
- **Date:** 2026-11-01
- **Status:** Active, amended by 0118 (import limits) (approved by the maintainer; amends 0097 and 0104)
- **Decision:**
  - **The link** drops anything that isn't the Noted protocol (0110).
  - **Undo in a box:** Ctrl+Z (Cmd+Z) in an open note or AI box with nothing left in the editor's own history runs the page undo; Ctrl+Y and Ctrl+Shift+Z likewise for redo. A page undo that removes the box being edited also ends its editing.
  - **Code and HTML in AI writes:** fenced and indented code blocks and raw HTML blocks become plain paragraphs holding their literal text (one paragraph per block, lines kept); HTML is never interpreted, images stay dropped and the link-scheme allowlist is unchanged. Inline HTML stays text. This amends 0104's markdown import; a code block type is for later.
  - **Single instance (Windows):** a named mutex per data folder (a hash of the resolved `%APPDATA%\Noted`) in the runner. A second launch on the same data finds the first window by a property the first instance sets on it, restores and focuses it, and exits; if the first instance is shutting down, it waits up to 10 s and then starts. Launches on other data folders (tests, scratch data) are unaffected.
  - **Toolbars at narrow widths:** in both layouts the middle of the bar shows the commands that fit, in order, and a trailing **More** menu holds the rest, grouped as in the layout, with live enabled and checked state; choosing one runs it without taking focus from the note. Shortcuts of hidden commands still work. Amends 0097.
  - **AI box polish:** the code stage names the connection and Enter submits; marker bars are 2 px, muted, continuous across consecutive AI-written blocks and stop at each block's own row; icons in the AI dialogs are muted. `docs/design/ai-box.md` records the marker, the header and the dialogs.
- **Rationale:** These close the items the maintainer approved from the last report.
- **Alternatives considered:** sideways-scrolling toolbar groups instead of *More* (hidden commands with no cue); dropping code and HTML (the AI's text was lost); a single-instance guard per Windows session (it blocked test runs and scratch-data instances while the user's Noted was open).

## 0114 — Invariant 4: code checks, an access log and closed-app writes in the MCP server
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; supersedes 0103)
- **Decision:** Architecture invariant 4 reads:
  - The MCP server is a separate executable with no key access and no decryption code.
  - AI-facing output is built from saved data only, never the live screen. Encrypted content is never readable.
  - It may verify AI codes by hash (no keys, no decryption).
  - It writes only two things: (1) its own access log, append only; (2) an AI box's own data in a page file, and only when Noted isn't running and that box allows writes while Noted is closed, within the Writer permission the box grants. It never writes anything else.
  - While Noted is running, every write goes to the app over the local link, and the app decides and saves through its normal path.
- **Rationale:** With checks only in the app (0110), an AI could do nothing with Noted closed. Verifying a hash needs no key and decrypts nothing, and the two narrow writes keep the server from touching anything but its log and one opted-in box.
- **Alternatives considered:** keeping every code check in the app (no AI access with Noted closed); letting the server write any file it reads (no boundary left); queuing closed-app writes for the app to apply later (the AI gets no answer, and the queue is another file the server writes).

## 0115 — Approval per code
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; amends 0108, replacing approval per MCP session); the question's wording amended by 0225; the Reader code that setup makes is approved by Save (0338)
- **Decision:**
  - A code is approved the first time it is used: Noted asks "<app> wants to read and write <label>. Allow?" (*read* for a Reader). The answer is stored on the code (`"approved"` in `ai-access.json`); after that the code needs no question until it is revoked or expires. Per-session approval is gone; an old `"sessions"` value is kept in the file as written and unused.
  - One question per code at a time, with the queue, limits, 30 s pause after a Deny and 50 s request deadline of 0108 and 0110.
  - A code first used while Noted is closed is refused with "Approve this code in Noted first. Open Noted: it will ask you." and the server logs `pending_approval` (0116). When Noted next opens it asks about each such code ("… It asked while Noted was closed."), once per pending use: the time of the user's answer is kept with the code, so a Deny isn't asked again until the code is used again. A live request joining that question waits no longer than its own deadline.
  - The AI box and the settings panel show "Approved <date>" or "Not approved yet" per code.
- **Rationale:** Each `noted_mcp` process is a new session, so approval per session asked again on every restart of the AI app and made approval impossible with Noted closed. A code is the user's own grant, so approving it once is enough.
- **Alternatives considered:** approval per session (asks at every restart; can't work with Noted closed); no approval (a leaked code would be usable at once).

## 0116 — Reading while Noted is closed, and the server's access log
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; amends 0110); amended by 0144 and 0225 (ai-link/3). Extended by 0264.
- **Decision:**
  - **Is Noted running?** The app holds an exclusive OS lock on `noted-running.lock` in its data folder for its whole life (opened without truncating; a few quick retries at start, then every 3 s, with a banner "Noted can't tell AI tools it's running…" while it isn't held). `noted_mcp` treats Noted as running if that lock is held, or if `ai-link.json`'s port answers the nonce greeting. Only when neither holds is Noted closed. When Noted is running but its link doesn't answer, the server answers "Noted is running but didn't answer; try again." and never falls back to the closed path.
  - **Closed-app reads:** `noted_mcp` verifies Reader and Writer codes itself against the saved `ai-access.json`: SHA-256 of the key in constant time, expiry, approval, role and target. It computes the same grants as the app (0110) from saved files: Privileged pages a page or binder code covers (one tree over all standalone folders, one per binder), minus Guarded and tightened pages and locked or unreadable binders; a box code reads that box only, with no page information. A missing store answers the "Open Noted" message; a damaged one "Noted can't read its codes. Open Noted to fix it."
  - **The access log:** `ai-mcp-log.jsonl` beside `ai-access.json`, one JSON line per code-based read or write the server handles while Noted is closed: time, code id (never the key), target, operation, app (cleaned), label and result (`ok`, an error code or `pending_approval`). The server only appends, under a short non-blocking lock with a few retries on a lock violation; it never edits or deletes a line. Noted merges entries whose code belongs to that box, page or binder into its activity lists, marked "while Noted was closed", with the code's current label, and keeps the file to its last 1000 lines under a lock on the same file.
  - **Code:** `src/ai/ai_access_read.dart`, `src/ai/ai_mcp_log.dart` and the hash helpers are in noted_core's read export; only `crypto`'s `sha256` is used. `noted_mcp`'s invariant test allows exactly that.
- **Rationale:** An OS lock is released by the system when the app exits or crashes, so "closed" is decided from a positive signal and can't be produced by a busy or full link. Keeping the server's log in its own append-only file means the server never writes the app's files.
- **Alternatives considered:** deciding "closed" from an unanswered link (an AI's parallel calls or a slow start could make the server write under a running app); the server writing the app's activity log (another file the server would rewrite).

## 0117 — Writer permissions and writes while Noted is closed
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; amends 0104 and 0108; Box API 0.10 approved by the maintainer); write eligibility amended by 0128; how it writes amended by 0131; Noted starting during a write amended by 0144; authorization at publish amended by 0229; which boxes refuse a write amended by 0307; isolates that work out a project phrase allowed by 0309; where the Writer permission and the closed-writes setting are stored amended by 0239 and 0249: in the box's record in the page file; `ai-access.json` holds them only for a box whose older entries have not been moved (`box_settings_in_document_test.dart`, "reload equivalence: issue, revoke and a settings change read back the same in a fresh notebook")
- **Decision:**
  - **Writer permission** per AI box, chosen in its connections panel: **Append only** (default), **Edit** (append, and change its own AI-written text), **Full** (also replace the whole box, and replacing with nothing empties it). Stored locally as `"writerPermission"` per box in `ai-access.json`; absent or unknown reads as Append only. The app enforces it on link writes, before any question and again just before applying; `noted_mcp` enforces it on closed-app writes. A mode it doesn't allow answers `not_permitted`.
  - **Modes** on the wire and in `write_box`: `append`, `replace_ai`, `replace`. **Box API 0.10:** `AiWriteMode.replaceAiText` removes every block whose AI mark still matches it (0104) and puts the new blocks where the first such run was (or at the end), keeping every user-written block in place byte for byte. Because the mark survives bold, a to-do tick or a level change, Edit can replace such a block; once the user changes a block's words or type it is theirs. The panel says so.
  - **Allow writes while Noted is closed (no approval)**, per AI box, off by default (`"closedWrites"`). Turning *Ask before each write* on turns it off, and while Ask is on it can't be turned on. When it is on and Noted isn't running (0116), `noted_mcp` writes that box's own data into the page file itself, if: the Writer code is valid, approved and unexpired for that box; the mode is within the Writer permission; the box is an AI box, not encrypted, of a type allowed on its page (0111), not in a sync conflict, and not in a locked binder. Otherwise nothing changes; with the switch off the AI is told "This box doesn't take writes while Noted is closed. Open Noted and try again, or ask the user to allow it in the box."
  - **How it writes:** the same `applyAiWrite` the app uses, spliced into the page file so that every byte outside that box's record is kept (invariant 2); a new `rev` with the old one as `baseRev` and the computer's name and time, as `commitBox` does, so per-box conflicts (0020, 0053) still work; a temporary file with a random name in the same folder, created exclusively, then a rename. If the page changed between reading and renaming, the server re-reads, re-runs every check, and retries once, then answers `busy`. Writes in one server process are serialized; two separate server processes writing the same page at the same instant can still lose one write. Only page files directly inside a folder the server lists, and not links, can be replaced. If Noted opens meanwhile, its file watching picks the change up, and an unsaved edit to the same box becomes a per-box conflict.
  - **The narrow writer:** one library in `noted_mcp` (`closed_writer.dart`) holds the only file-writing code: appending to the log and replacing a page file. The invariant test fails on any other file, process, isolate or socket API in the server or the core libraries it imports.
- **Rationale:** A user who wants an AI to keep notes while Noted is closed can allow exactly that for one box, with the least power that does the job; everything else about a page stays byte-identical.
- **Alternatives considered:** Edit allowed only on boxes with no user text (no Box API change, but an AI couldn't revise its own text once the user had typed anything); closed-app writes queued for the app (no immediate answer, and another file the server writes); writes allowed on any page box (beyond what the user opted into).

## 0118 — Pure-Dart markdown import
- **Date:** 2026-11-01
- **Status:** Active (dependency approved by the maintainer; amends 0104 and 0113)
- **Decision:**
  - `markdownToNoteBlocks` lives in noted_core (`src/format/note_markdown_import.dart`), built on the Dart team's `markdown` package (BSD-3-Clause), pinned exactly to 7.3.1. The note and AI boxes and `noted_mcp` all use it, so app and server writes give the same blocks. It keeps the rules of 0104 and 0113: text blocks only, code and raw HTML as plain paragraphs, links only for `http`, `https` and `mailto` (after entity decoding), images dropped.
  - **Bounded cost:** blocks over a length, delimiter or nesting limit, and everything after a whole-import budget of about 20,000 markup delimiters, become plain paragraphs holding their literal text; any error from the parser does the same. About 1 MiB of hostile markdown imports in well under a second, and nothing is lost, but past the budget a very large import keeps its markup as literal text.
- **Rationale:** `noted_mcp` can't load Flutter, and appflowy_editor's decoder is Flutter-only. One importer in the core keeps the two writers identical; the limits keep a single write from freezing the app or the server.
- **Alternatives considered:** a hand-written parser (no dependency, more code, and the app would drift from the server unless it switched too); importing on a background isolate only (still unbounded work).

## 0119 — Follow-ups to run 2026-11-01-02
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; amends 0109 and 0112)
- **Decision:**
  - **Pages that lost AI access:** after the 0109 migration, a one-time note "Some pages are no longer open to AI" lists the pages whose own stored value is still the legacy `page` and that are now Guarded or Privileged through inheritance, each with a *Page settings* button. It is shown once (`"aiAccessNoteShown"` in `settings.json`), only when the list isn't empty, only when every binder and folder could be read, and never when `settings.json` couldn't be read (so the app never writes over it by itself).
  - **`aiConnections`** (0105) is removed from `settings.json` on the next settings save; other unknown fields are kept.
  - **Settings panel:** a cue at the bottom edge while content continues; *Codes* and *Activity* sub-headings lighter than section headings; the value equal to the inherited one is offered as a pin, e.g. "Privileged (keep even if the binder changes)", instead of a second identical choice.
  - **Dialogs and toolbars:** focus outlines show only with keyboard focus; in the approval question both buttons have the same weight and *Deny* stays the default; the *More* menu opens below the bar in both layouts.
  - **Not changed:** conflict handling for boxes a device can't run (the maintainer is still deciding); the single-instance guard on macOS and Linux (with the Apple build path).
- **Rationale:** These close the items the maintainer approved from the last report.
- **Alternatives considered:** migrating such pages' Open up to their binder (would widen access the user didn't set there); showing the note at every launch (noise).

## 0120 — Sync issues: how they are shown and settled
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; refines 0020 and 0051, extends 0053, supersedes 0035's rule that a conflict on a box the device can't run waits for a supporting device; amended by 0127; unreadable conflicts amended by 0233; settling amended by 0320)
- **Decision:**
  - **Kinds of issue**, each belonging to one box and kept in the page file until resolved, so it survives restarts and reaches other devices:
    - **Landed:** a box that arrived from another device in a merge (0051's three-way merge or 0053's conflict-copy merge) and overlaps a box the other device couldn't see there (one it didn't have, or had elsewhere). Stored as `"landed":{"at":<ms>,"device":"<name>"}` in the box's `noted` header. A deliberate overlap made on the other device is not an issue. In the three-way merge the marker follows the rule of `conflicts` (the side that changed it wins); a conflict-copy merge keeps it if either side has it. The recovery merge never marks.
    - **Conflict:** both sides changed the box's content, or one deleted it while the other edited it (0051's `conflicts` record, unchanged).
    - **Unreadable conflict:** a conflict on a box this device can't open (module off, type disallowed on the page, 0111, or not installed).
  - **Presentation:** when a page with issues opens, a dialog shows them one after another (reading order, "n of m", Previous and Next). *Silence* (or Esc) folds them into a red circular icon with a count in the page's corner; each affected box then shows a red warning chip in its place (a landed box also a red outline). The icon reopens the sequence; a chip opens that box's issue only; F8 (*Show page issues*) does the same from the keyboard. Silence lasts for the app run. Issues that arrive while the page is open don't interrupt typing: they show the chip and the icon. Read-only pages show none of it. The sidebar marks pages with any issue.
  - **Settling:**
    - Landed: *Place it* selects the box, highlighted red, ready to move; the first move or resize, or *Leave it here*, clears the marker. Undo restores the marker and the position only, keeping content typed since.
    - Conflict: *Keep this version*, *Keep the other version*, *Place both* (the other becomes a new box beside the first, with a new id), or *Ask the page AI to merge* (0122) when available. Keeping the other version takes only its content; position, size and the landed state stay this box's. Delete conflicts: *Keep the box* or *Delete it*.
    - Unreadable conflict: *Keep this version*, *Keep the other version* or *Place both*, shown from the saved snapshots; the box data is never decoded (0035). When the recorded other version isn't a Noted box, only *Keep this version* is offered.
    - Each choice is one undo step and settles one conflict record at a time; a box with several shows the next.
  - The manual-edit merge view of 0051 is removed; asking the page AI, keeping one version and placing both replace it.
  - **Code:** `src/merge/page_issues.dart` in noted_core (`pageIssues`, the landed rules and the resolution helpers), and `page_issues_dialog.dart` in noted_canvas.
- **Rationale:** Issues were easy to miss as a badge and hard to settle one by one. Showing them when the page opens, letting the user put them off without losing them, and offering choices that never read inside data the device can't open keeps nothing hidden and nothing lost.
- **Alternatives considered:** a blocking dialog until everything is settled (stops note-taking); per-device markers that don't sync (the issue would vanish on other devices); keeping the manual-edit merge view (duplicated what keep, place both and the AI merge cover, and needed a working module for both versions).

## 0121 — Additions on both sides merge automatically
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; refines 0020 and 0051); disallowed box types amended by 0166; an edit made outside Noted under the base's revision amended by 0203; a page with no base amended by 0209; amended by the build team, run 2026-12-30-02: attachment records that can't be read
- **Decision:**
  - When both sides changed a box's content, the box type's `merge` (Box API, unchanged) decides; only when it can't is the box conflicted.
  - **Note and AI boxes:** merged when each side is the base's blocks unchanged and in order with blocks only inserted, or with text only appended to the base's last block or prepended to its first (as new runs; base runs and attributes unchanged). Additions at the same place keep mine first; identical additions on both sides are kept once. Anything else is a conflict: any edit, deletion, reorder, attribute or data change of a base block, a sub-item added under a base block, both sides extending the same end of a block with different text, or a base that is only an empty line typed into on both sides. Runs are joined only where an addition meets base text and both are plain. Other top-level keys merge three-way. AI marks stay with the blocks the AI wrote.
  - **Drawings:** the union of 0041. **Image and file boxes:** merged only when both sides ended up identical, otherwise a conflict. Two different records that can't be read are a conflict too (`packages/boxes/attachments/test/unreadable_merge_test.dart`, "in a merge of a page with an $key box"). Sticky labels: per field, unchanged.
  - **Conflict copies (0053)** have no common base, so nothing merges automatically there.
  - Writes an AI made while Noted was closed (0117) bump `rev` like any edit and merge or conflict the same way.
- **Rationale:** Two people adding notes to the same box is the common case and loses nothing when both additions are kept; anything less clear is left to the user.
- **Alternatives considered:** merging text edits at the character level (could produce text neither side wrote, such as "Total: 507"); merging image picture and alt text separately (could pair a picture with another picture's description).

## 0122 — Asking the page AI to merge a conflict
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; amends 0110); unreadable conflicts and the proposal's check at acceptance amended by 0233
- **Decision:**
  - **Available** for a conflict (not a delete conflict) on a note or AI box whose module is on and whose type is allowed on the page, when the page's AI access is Open or Privileged and a page or binder Reader code covering it is approved, unexpired, not revoked and was used over the link in the last 15 minutes. Otherwise the option isn't shown.
  - **Request:** in the app's memory, one per box, withdrawn when the user chooses anything else, moves on or closes, and expiring after 10 minutes.
  - **Link and tools (noted_mcp 0.5.0):** `merge_requests(code)` returns the pending requests the code covers as grants (request id, page, box, type, and each version's device and time); `noted_mcp` reads the saved page's conflict record itself and renders both versions with the same renderer and checks as `read_box` (links to pages the code can't read become text; encrypted boxes refused). `propose_merge(code, request_id, content)` sends the merged markdown to the app (at most 200 KB). Both need Noted running; `no_request` answers a request the code doesn't cover or that is gone. A Reader code is enough, since it only proposes.
  - **Proposal:** shown beside both versions, with the code's label ("Proposed by …"); nothing changes until the user picks *Use the AI's merge*, which applies it as one undo step and settles that conflict record. The AI's own `<ai-written>` lines are ignored: a proposed block that matches a block of either version (as saved, with links reduced as the AI saw them, or after a markdown round trip) is that block verbatim, mark and links included; a block in neither is new, AI-written in an AI box and plain in a note box; a text the versions have in different forms is never marked AI-written if either could be the user's.
- **Rationale:** An AI reading the page can often reconcile two edits better than "keep one". Building what it sees in the server from saved data (invariant 4) and deriving AI marks from the versions keeps the user's text the user's.
- **Alternatives considered:** the app rendering the versions for the AI (a second renderer, and it leaked a link to a Guarded page in review); trusting the AI's markers (it could mark the user's text as its own, and Edit permission could then replace it); offering the merge for any box type (only note and AI boxes have a markdown form).

## 0123 — Revoked codes keep their history; CI on Linux; follow-ups
- **Date:** 2026-11-01
- **Status:** Active (approved by the maintainer; amends 0108, 0115 and 0093); revoked codes pruned and the Linux job blocking per 0126
- **Decision:**
  - **Revoked codes:** revoking a code, or retiring a box's old Writer when a new one is issued, marks it `"revoked": <ISO time>` and blanks its stored hash, instead of deleting it, so no build (including older ones) can verify it. It is listed as "Revoked <date>" without controls, and its activity, in-app and from `ai-mcp-log.jsonl`, stays visible marked revoked. Log lines of codes that were never issued are still dropped.
  - **Approval questions** name what the code reaches, on their own line, labelled and quoted ("Shown in Noted as: "…""): the AI box's first line, or the page or binder title. The name is cleaned like app names, cut at 60 characters by grapheme, and looked up within 2 seconds or left out.
  - **CI:** the test job runs on Windows and on Linux; the Linux job doesn't block yet (`continue-on-error`).
  - **Two server processes** writing the same page at the same instant: left as documented in 0117.
  - **Polish:** a scroll cue in the AI box's connections panel; Deny's focus outline visible in both themes; the access-loss note's *Page settings* as a button; a page that isn't open has its background shown and can be changed from its settings without opening it (0074); the *More* menu opens fully below the bar.
  - **Repository:** `.codex/` (local Codex config) is ignored.
- **Rationale:** A revoked code's history is part of what the user needs to see what an AI did; blanking the hash keeps old builds from accepting it.
- **Alternatives considered:** deleting revoked codes (history lost); keeping the hash with a format bump (older builds would refuse every code, not just revoked ones).

## 0124 — Saves, moves and recovery never overwrite or delete what they can't verify
- **Date:** 2026-11-02
- **Status:** Active (approved by the maintainer through the Codex data-integrity review, findings R-1 to R-7, R-9 and R-10; amends 0049, 0051, 0053, 0059, 0070, 0077, 0098 and 0106; amended by 0127 and 0130; amended by 0131; mobile recovery re-keying amended by 0142); replay's retirement after a landed write amended by 0156; a merged conflict copy's retirement amended by 0183; moves amended by 0186; landing kept files amended by 0206; AI writes to a closed page amended by 0229; old two-file entries amended by 0230; replay of AI writes amended by 0235; conditional AI writes amended by 0342
- **Decision:**
  - **The open page's file (0051):** before every save of the open page, its file is read again, found by path. If it is unreadable, from a newer format, holds a different page, or can't be read for any reason other than not existing, nothing is written: the file stays as it is, the edits go to recovery, and the page becomes read-only with a plain reason and a way out ("Put back a readable version, or open another page"). The block is rechecked by the watcher and the folder timer; when a readable version appears it is merged three-way and the page is editable again, and the block's recovery entry is removed once the merged save reads back. A folder that comes back while the open page waits for it is handled the same way, with or without a recovery entry: a file that is there but unreadable blocks the page, and a missing file puts the page back in place so a file that lands later is merged.
  - **Conflict copies (0053):** a copy is deleted only if its bytes still equal the ones that were merged, and the original is replaced only if it still equals what the merge read. Otherwise the merge is redone, up to five times; then the copy is kept and listed under "Can't open".
  - **AI writes to a closed page (0106):** reread before saving and merged three-way with the loaded page as base; every rule (permission, revocation, conflict, lock, box type) is checked again on the result with nothing awaited between the check and the write. An unreadable or newer file, or a page deleted or moved meanwhile, refuses the write and leaves the file alone; a file that keeps changing answers `busy`; a vanished folder goes to recovery. The closed-app writer in noted_mcp (0117) already compares the bytes it read before and immediately before its rename, and retries once; it was not changed.
  - **Moves (0049, 0059):** when a source can't be deleted, each page is settled on its own. A source is put back only if this move deleted it and the path is empty (claimed with an exclusive create); an existing file is never written over. A page whose source is verified intact loses its destination copy; one whose source is gone stays moved; one whose source exists but can't be verified is kept in both places, and the message names both. Stranded subpages go to the top level of their own location (not between standalone folders, which share one tree). The message always reaches the user, stays on screen when they must act, and gives the OS reason when there is one.
  - **Recovery store (0070):** one file per folder and page, `<id>-<hash of location and id>.entry`, holding the page, its base, folder, page id and time, written to a temporary file and renamed. Location names fold case only on Windows, as the notebook does. An entry is accepted only if its page id, the page's id, the base's id and its file name agree; otherwise it is kept and listed. Leftover temporary files are promoted when newer, removed when an identical or strictly later entry holds them, and otherwise kept and listed. Old two-file entries are migrated without loss; a copy is only ever dropped when an identical or strictly later entry for the same folder and page exists, and an equal time with different content keeps both. Writes, listing, migration and deletion run one at a time, and deleting removes only the generation that was replayed.
  - **Replay (0070, 0077, 0098):** an entry is replayed by its verified page id and retired as soon as its page has landed and been verified. A kept `<id>.assets` folder is its own retry marker: whenever recovery runs (and while the page stays open), its files are copied through a temporary name, checked against the content hash in their names (other names byte for byte), and only the verified files are removed. A different file with the same non-hash name is never replaced. Replay and landing problems are listed under "Can't open", and in the quit notice, with a plain reason, until they succeed.
- **Rationale:** Sync clients replace, lock and delete files at any moment. A save, move or recovery step that acts on a file it hasn't just checked can destroy the only copy of someone's work.
- **Alternatives considered:** saving over an unreadable file (destroys content from a newer app or another device); a recovery manifest with generation files (more files and cleanup for the same guarantee); replaying a whole entry again until its attachments land (not idempotent: brought back deleted boxes and reverted edits).

## 0125 — Automatic cleanup after runs; review cadence
- **Date:** 2026-11-02
- **Status:** Active (approved by the maintainer; amended by 0127: the scripts, hooks, agents and run history moved to a separate private repository)
- **Decision:**
  - **`app/scripts/cleanup-run.ps1`** ends `dart`, `dartvm`, `dartaotruntime` and `flutter_tester` processes of this repository (command line, executable or working directory in the main checkout or a registered worktree) only when they are abandoned: their group (the Dart processes plus a `cmd /c` running flutter or dart) has no living parent. A live bash, sh, PowerShell, pwsh or `cmd /k` window always owns what runs under it, because Git Bash shells show a dead parent even while in use. Nothing in the release folder, and not the script or its parents, is ever ended. It removes folders under `.claude\worktrees\` that git no longer knows (no `.git`, or one pointing at a missing git directory) and that are at least 10 minutes old; anything it can't be sure of is kept. `-WhatIf` lists without acting; every action is logged to `%TEMP%\noted-cleanup-run.log`; its selection logic is tested on Windows CI.
  - **Hooks:** Claude Code runs it on SubagentStop and Stop from `.claude/settings.json`, asynchronously; a failure is a warning, never a stop. The file is added by the maintainer.
  - **Agent rules:** builders give background commands a time limit and stop them before handing back; the PM pulls before reading `next.md`, looks for `codex` where its installers put it, and stops all background work and runs the script before writing the report.
  - **Review cadence** (`docs/runs/README.md`): the Codex run-diff review runs at the end of every run; each `next.md` names one area audit, rotating `area-data-integrity`, `area-invariants`, `area-spec-drift`, `area-dead-code`, with `area-data-integrity` again whenever a run changes storage, sync, recovery or AI writes; the maintainer's PM chat triages new findings into accepted or rejected, and accepted ones are queued by report and R-number.
- **Rationale:** Leftover test processes held worktree files and slowed later runs; cleanup must never touch live work.
- **Alternatives considered:** ending every Dart process of the repository (kills live builders and `flutter run`); treating any shell that mentions flutter as a wrapper (ended a live test run in Git Bash).

## 0126 — Linux CI blocks; formula depth; pruning revoked codes; settling saves in tests
- **Date:** 2026-11-02
- **Status:** Active (approved by the maintainer; amends 0123; amended by 0127; the test bullet amended by 0192)
- **Decision:**
  - **CI:** the Linux test job blocks a push, like Windows.
  - **Formulas:** a run of operators of one level (`A1+A2+…`) is one node and evaluates in a loop, so long flat formulas work and adjust on every platform; real nesting is capped by tree height (256) as well as by parentheses (100), and past it a formula is an error everywhere instead of depending on the stack.
  - **AI link server:** a client that disappears before or during a reply is a closed connection, not an error.
  - **Revoked codes (0123):** a revoked code is removed from `ai-access.json` once neither the app's activity log nor the MCP access log mentions it, at start and whenever the logs are trimmed or change from outside the app. A code never used is removed at the next of those after it is revoked. Nothing is removed while a log can't be read. A removed code fails the same way as a revoked one.
  - **Tests:** `settleSaves` (app/test/support) settles every queued save, binder and settings write inside the fake-time zone before teardown, and fails naming the stuck job instead of hanging.
- **Rationale:** A blocking Linux job catches platform differences before release; results must not depend on the platform's stack size; `ai-access.json` should not grow forever.
- **Alternatives considered:** skipping the Linux-only tests; capping only the `^` chain or the chain length (flat sums of a few hundred terms stopped working); keeping every revoked code (unbounded growth).

## 0127 — Build tooling outside this repository; exclusive publishing; recovery, AI-code and formula fixes
- **Date:** 2026-11-02
- **Status:** Active (approved by the maintainer; amends 0120, 0124, 0125 and 0126); the hash-named kept file rule amended by 0172; the move primitive amended by 0186; exclusive publishing on Android amended by 0193
- **Decision:**
  - **Repository:** the build tooling (agent definitions, run and review history, the review and cleanup scripts and the reviewers' instructions) lives in a separate private repository. This repository holds the app, its spec and its CI. The cleanup script's tests no longer run in this repository's CI.
  - **Exclusive publishing (noted_core):** `publishExclusive` moves a written temporary file to its target only if nothing is there at that moment, with no gap between a check and the move: on Windows a move that doesn't replace, elsewhere a hard link followed by removing the temporary name. It never falls back to replacing; a volume without hard links is an error. On Windows the long-path prefix is added only from 260 characters, and a name Windows would change (a trailing dot or space, a device name) is refused. `PageStore.saveNew` saves a page this way.
  - **Moves (amends 0124):** a source is put back with an exclusive save, no longer by first claiming the path with an empty file. A file that appears at the old place is left alone, and the message says so and where the page is.
  - **Recovery (amends 0124):** a kept file with a name that isn't its content hash lands only through an exclusive publish and is never deleted to retry; if a different file is at that name, both are kept and it is reported. A file named by its hash replaces the target only when the target doesn't hold that hash. *(Amended by 0172: it never replaces the target; one that doesn't hold the hash is kept as `<name>.damaged-<12 hex>` (0132) and the verified copy is published exclusively.)* A recovery entry that listing would reject is never written over (the write goes to the next `_dup<n>` name), and it never counts as holding or superseding another copy.
  - **Conflict copies (amends 0120):** the landed marker is kept when either side has it, also when both sides' conflict records are combined.
  - **Revoked codes (amends 0126):** an unused revoked code is also removed on changes made in the app (revoking it, trimming the activity log), while the MCP access log is locked.
  - **Formulas (amends 0126):** references between cells are evaluated with an explicit worklist instead of recursion, so chains of any length work. Every cell on a reference cycle is `#CYCLE!`, and every result is the same whichever cell is computed first.
- **Rationale:** The public repository is the app; the build process and its history don't need to be. A check followed by a replacing move can still overwrite a file a sync client puts there in between. A table's values must not depend on stack size or on the order cells are computed in.
- **Alternatives considered:** keeping the tooling in this repository; checking for the target and then renaming (leaves a window); claiming the path with an empty file (leaves an empty file behind on failure and still has a window inside the save); recursion with a depth limit (long running totals fail).

## 0128 — Mixed foreign and Noted nodes in merges; closed-app write eligibility; compare-and-swap replace
- **Date:** 2026-11-02
- **Status:** Active (approved by the maintainer; amends 0051 and 0117; amended by 0130: the app now uses compare-and-swap); compare-and-swap leftovers superseded by 0131; conflict-copy verification amended by 0132
- **Decision:**
  - **Merges (amends 0051):** when both sides changed the same node and one side's node is foreign while the other's is a box, nothing is dropped. With mine foreign, mine is kept as it is and theirs is kept under a new id: a box keeps all its data, and a foreign node that isn't a JSON object is kept unchanged. With mine a box, theirs is recorded in the box's conflicts byte for byte. A box kept under a new id that overlaps the other side's node gets the landed marker (0121), in the three-way merge and in the conflict-copy merge alike.
  - **Closed-app writes (amends 0117):** the MCP server checks whether the page allows the box's type against the exact page bytes it replaces, on every attempt. If the page's parent changed since the library was read, the write is tried again with the new parents. A file that now holds a different page is not written.
  - **Compare-and-swap replace (noted_core):** `PageStore.saveIfUnchanged` replaces a page only if the file still holds the expected bytes. It reads the target first and returns "changed" without touching anything if the bytes differ; otherwise it moves the target aside under a unique name, compares again, renames the verified copy to a second unique name and publishes the new file exclusively (0127). A version written in between is never replaced: the result says the file changed, or that a newer file is at the target and which copy was kept. `scan` first puts back what an interrupted replace left: a verified copy is published back if the target is missing and deleted otherwise; an unverified copy is published back, or becomes a `<id>-recovered-<hex>` conflict copy if the target is taken; anything that can't be moved is listed as unreadable. Callers serialise `scan` with these saves. On Linux, macOS and Android a writer that already has the file open and writes in place isn't detected, and the page is briefly absent while it is replaced. The app doesn't use it yet; the conflict-copy merge will.
- **Rationale:** A node only one device can read must not cost the other device's box. Eligibility checked on an earlier read can be out of date by the time the bytes are written. Rereading before a replacing rename still leaves a window in which a synced version is overwritten.
- **Alternatives considered:** keeping only mine when the kinds differ (drops data); flagging the kept copy as conflicted (a foreign node can't carry a conflict record without rewriting it); a plain reread before the rename (leaves a window); deleting an aside copy that wasn't verified (could lose the only copy).

## 0129 — iPad and Android test builds
- **Date:** 2026-11-02
- **Status:** Active (approved by the maintainer; extends 0018; amended by 0130; mobile sync started by 0145; first-load error screen and insets amended by 0162; its touch line amended by 0170; its narrow-window rule amended for desktop by 0178; the iOS folder picker for iCloud Drive and watching iCloud folders added by 0190). The mobile adaptations listed below are built (0130). The Mac builds have their own workflow since 0356.
- **Decision:**
  - **Scope:** iPad and Android test builds for testing pen, touch and layout: sideloaded, notes stored on the device, no mobile sync yet.
  - **Projects:** `app/ios` and `app/android`, id `io.github.ndouve.noted`, minimum iPadOS/iOS 15 (needed by `file_selector`) and Android 8 (API 26). iPad uses all four orientations. Android paste uses pasteboard's file provider, limited to the app's cache folder. Android library plugins that compile against an older SDK than the app (for example `keyboard_height_plugin`, through `appflowy_editor`) are raised to the app's compile SDK at build time.
  - **Icons:** generated from the master by `app/scripts/generate_icons.dart`. iOS gets opaque icons, H1 on white, with corners left to iOS. Android gets an adaptive icon (H1 inside the circular safe zone, which the generator checks, a white background and a monochrome layer) plus fallback PNGs.
  - **Builds:** CI builds them on pushes to `main` and on manual runs, kept 14 days: an unsigned `.ipa` (the archived app zipped into `Payload/`) from both Mac jobs, as `Noted-unsigned-ipa` (Apple Silicon) and `Noted-unsigned-ipa-intel-runner` (Intel, not blocking), and a debug-signed release `.apk` from Linux as `Noted-android-apk`.
  - **Off on mobile (to build):** drag and drop onto the canvas; the AI link server and anything that expects `noted_mcp` (AI boxes still show their content); the single-instance guard; folder watching beyond the app's own storage. Paste stays on.
  - **Storage on mobile (to build):** pages, binders, settings and recovery live in the app's documents and support folders on the device, and the default folders point there.
  - **Touch and pen (to build):** the tool-based input rules (0033) apply; two-finger pan and pinch zoom on the canvas; long-press opens the menus that right-click opens on desktop. Narrow windows show the sidebar as a drawer and the toolbar's More menu; an iPad in landscape keeps the desktop layout. *(Amended by 0170: a touch hold on empty canvas opens no menu; box menus stay reachable through the pick list's More.)* *(Amended by 0178: on desktop the sidebar is a drawer only below 720 px, and a 220 px tree stays inline from 720 px; a phone or tablet keeps the rule above.)*
- **Rationale:** Pen, touch and small-screen behaviour can only be judged on the devices. Sideloading needs no store account, and keeping notes on the device avoids a mobile sync design for now.
- **Alternatives considered:** store or TestFlight distribution (needs a paid account); waiting for mobile sync (delays device testing); a signed `.ipa` (needs a team and certificate in CI).

## 0130 — Mobile storage, pen and touch, compact toolbar; replay, moves and attachment copies that verify before they act
- **Date:** 2026-11-03
- **Status:** Active (mobile work and the stylus rule decided by the maintainer for this run; storage rules from the accepted Codex data-integrity findings; the replay rule after a landed write decided by the PM and awaiting the maintainer's confirmation; amends 0033, 0124, 0128 and 0129); conflict copies, moves and attachment copies amended by 0131; the quit-time trade-off for landed entries amended by 0137; mobile stored folders amended by 0142; the small-screen drawer width amended for desktop by 0178; "Replay"'s retirement after a landed write and its notice, and the matching alternatives, superseded by 0156; "One folder at a time" and "Moves" amended by 0186; copies whose source changed amended by 0210
- **Decision:**
  - **Storage on mobile (0129):** pages and binders live in the app's documents folder (`Noted/`), `settings.json` and recovery in its support folder (`Noted/`), the attachment cache in its cache folder. `NOTED_PAGES_DIR` keeps the desktop layout. If the folders can't be found at launch, a plain screen names the failure. Desktop is unchanged.
  - **Off on mobile (0129):** drag and drop, the AI link server and its running lock, folder watching beyond the app's storage, and the folder picker.
  - **Stylus (settles 0033):** with Select or type picked, a stylus uses the tool whose `stylusRole` is `pen` and its eraser end the tool whose role is `eraser`; a tool the user picked is used as picked. A stylus tap inks a dot, and a stylus over a box inks without selecting it. Fingers, mouse and trackpad use the selected tool. A touch that lands during a pen stroke, or is down when the pen starts, is a resting hand: it doesn't select a box or create a note. On a read-only page, or where drawing isn't allowed, the stylus acts as the selected tool. Box API 0.11 adds `CanvasTool.stylusRole` (default none).
  - **Touch:** two-finger pan and pinch zoom; a pinch stops a box drag. Sidebar rows on touch or pen: a quick swipe scrolls, hold and release opens the row's menu at the press point, hold then move drags. With a mouse, rows drag at once and right-click opens the menu on page rows and binder headers. Read-only rows have neither.
  - **Small screens:** below 1000 px the sidebar is a drawer *(amended by 0178: on desktop, below 720 px; a phone or tablet keeps 1000 px)*; folds are kept, and tapping the open page closes it. The toolbar is compact when the bar is narrower than 800 px: in Tabs the tabs take the row and Undo, Redo and Search join the command bar; in Contextual everything is one row with full-size buttons and the shaded section, and what doesn't fit goes into More. Because the bar's width decides, a window just over 1000 px with the sidebar inline also gets the compact bar. Settings chips wrap, and in a panel narrower than 360 px a box type's name sits above its chips.
  - **Android paste:** `content://` files are read through the platform, up to 50 MB, with sanitized names.
  - **Replay (amends 0124):** replay rereads the page right before publishing and merges again if it changed (up to five times); an absent page is written exclusively. Once replay's write has landed, the entry is retired, even if the file then reads back different (another writer wrote on top; replaying again would bring back what they deleted). If what reads back lacks the entry's own edits (a box it added or changed is missing or back as before, a box it deleted is back, its title change reverted) or can't be read, a one-off notice ("The edits kept for … were saved, but the page changed right after; check it") is listed under "Can't open" and in the quit notice. It is held in memory and cleared when the page is opened, or when the user deletes the page or removes its binder or folder.
  - **Conflict copies (amends 0128):** the merge replaces the original with `saveIfUnchanged`.
  - **One folder at a time:** every scan, compare-and-swap replace and compare-and-delete on a folder runs under that folder's lock, one store call per job, never two locks at once.
  - **Moves (amends 0124):** destinations are written exclusively; if a file is already there, nothing is overwritten, the page stays and the user is told. Every source is checked against what was copied before any is deleted, and each is deleted with compare-and-delete (`PageStore.deleteIfUnchanged`: moved aside, compared, then deleted; a different version is put back or kept). A changed source stays and this move's copy is dropped; an unreadable source stops the move; a source that vanished while its folder is there stays moved; a missing source folder stops the move but keeps the copies already made. Undoing a failed move removes only what it created and puts sources back byte for byte.
  - **Attachment copies (moves, templates, delete and undo):** each file is streamed into a unique temporary file, published exclusively (created exclusively where the volume has no hard links) and verified. A hash-named destination that fails its hash is replaced only if the source holds that hash; any other differing file is kept, its source stays, and the user is told. Only copied and verified source files are removed, each moved aside and compared first. `<hash>.tmp` is a real attachment name; only an unfinished `<hash>.<ext>.tmp` is promoted. The writer's temporary name is `<name>.<micros>-<n>.tmp`; leftovers are put back when complete or kept and reported when a folder is copied or a kept folder lands.
  - **Attachment conversion:** a box that changes while it is converted is tried again up to three times, then left as it was and reported.
- **Rationale:** Pen, touch and narrow screens need their own rules to be tested on the devices. Sync clients replace, lock and delete files at any moment, so every step that deletes or replaces checks the exact bytes first.
- **Alternatives considered:** a stylus that inks only in Draw (makes writing in Select impossible); a touch drag that starts at once (blocks scrolling the sidebar); keeping the recovery entry after a landed write (brings back boxes another writer deleted); retiring it silently (a lossy drive loses recovered edits without a word); stopping a move when a source vanished (drops the only copy); deleting the whole source attachments folder (loses files that arrived after the copy).

## 0131 — One safe write path; collisions keep a conflict copy; the MCP server's replacement
- **Date:** 2026-11-03
- **Status:** Active (approved by the maintainer through the Codex data-integrity and run-diff reviews of 2026-11-03; the MCP amendment to invariant 4 approved by the maintainer; supersedes the compare-and-swap leftover rule of 0128, the "app doesn't use it yet" note of 0128 and 0130's "Conflict copies" bullet; amends 0117 "How it writes", 0124 and 0130 "Moves" and "Attachment copies"); binder files brought under it by 0165; aside re-check added in run 2026-11-15-01; template deletes and the landing of kept files brought under it by 0172; amended by 0185 (the MCP server's aside re-check); the rollback's source check amended by 0210; trade-off extended to old recovery pairs by 0230; when a publication counts as confirmed, and the server's `busy` answer, amended by 0304; amended by 0371
- **Decision:**
  - **Two primitives (noted_core), used by every writer.** *Publish if unchanged:* the target is moved aside under a unique name, the aside is compared with the expected bytes, and the new file is published exclusively. If the aside differs it is put back (never over anything) and the result is "changed". *Delete if unchanged:* a file is deleted only if it still holds the bytes, or the content identity (length and SHA-256), that this operation published or verified; otherwise it is kept and reported. *(Amended by 0172: a template file and the attachment files of its assets folder are deleted the same way, and `PageStore.delete` no longer exists.)*
    - **Re-check before deleting an aside** (run 2026-11-15-01, build team, from the reviewed note `2026-11-15-01-aside-recheck`; Codex area-data-integrity-3 R-1). Both primitives delete a verified aside only after moving it to a fresh name only that call knows (`.cas-verified`), reading it again and comparing it with what was verified, with its size and time unchanged across the read; a delete that depends on another copy checks that copy again in the same step. The unlink follows with no wait. On any doubt the aside is kept: a replace keeps it as `<id>-recovered-<8 hex>.canvas`, a delete puts it back (or keeps a `-recovered-` copy if the target is occupied), and the user is told. A file that arrives at the old name meanwhile is kept the same way. **Limit:** a sync write in the moment between the last check and the unlink is still lost.
  - **A collision keeps a conflict copy.** If another writer has put a file at the target by the time of publishing, the verified aside is never deleted: it is published as `<id>-conflict-<8 hex>.canvas` beside the page, which the per-box conflict-copy merge (0053) picks up. The startup sweep does the same with a verified leftover whose target is occupied, and turns an unverified one into `<id>-recovered-<8 hex>.canvas`. Trade-off: after a crash between publishing and removing the aside, the older version comes back as a conflict copy, so a box deleted in that save can reappear; that is preferred to losing the only copy.
  - **The app.** No page file is overwritten without the check: autosave of the open page merges what arrived and retries; app-mediated AI writes, and closed-page header changes (rename, order, background, AI access, box types, attachment storage) reread, reapply and retry up to five times, then the change is refused with "The page file keeps changing" (a closed page's autosave whose file changed goes to recovery). If a closed page is opened while its header change is written, the open editor takes the change. New pages are created exclusively. Deleting a page compares first: a page whose file changed is kept, and the user is told instead of "Deleted". Undoing a delete when a file is already in the page's place publishes the restored version as `<id>-undo-<8 hex>.canvas`, which is merged box by box; it is never written over the other file and never dropped. The conflict-copy file is removed with delete-if-unchanged after its merge.
  - **Move rollback (amends 0124, 0130).** Each file a move published is remembered with its content identity, and rollback deletes it only while it still holds that; a copy that changed or failed its read-back is kept and the message says copies were kept. Attachment copies use the same primitives instead of their own set-aside step; leftovers in an assets folder are swept back when the folder is copied, never over a newer file, and anything kept is reported.
  - **The MCP server (amends 0117 "How it writes", invariant 4).** The new page text is first written in full to a temporary file whose name doesn't end in `.canvas`. The server checks that the volume can publish exclusively (by publishing the temporary file to a second temporary name) and answers `refused` without touching the page if it can't. It then moves the page aside under `<id>-NOTED-MCP-<hex>.canvas`, compares it with the bytes it checked, and publishes the temporary file exclusively. A page that changed is put back exclusively and the answer is `changed`. If another writer took the page's name meanwhile, the aside, holding the page's previous bytes, stays beside it as a conflict copy, the server never deletes it, and the answer is `busy`. After a successful publish the aside is removed, only after the aside re-check (amended by 0185); if that fails it stays as a conflict copy and the answer is still `done`. `dart:ffi` is reachable in the server only through noted_core's exclusive publisher, and the invariant test checks that.
  - **The MCP log.** The app reads `ai-mcp-log.jsonl` as bytes decoded leniently, so a torn character never hides other entries or pending approvals. The server, under its lock, starts a new line first when the log doesn't end with one; the log stays append only.
- **Rationale:** Every audit since 2026-11-01 found a writer that checked a file and wrote it in a separate step. One mechanism that never replaces and never deletes what it hasn't just verified closes that class of loss, and a collision is better shown as a conflict copy than settled by deleting a version.
- **Alternatives considered:** per-writer checks (each new writer reopened the window); deleting a verified aside on a collision because its bytes are "known" (the in-memory copy isn't durable, and the merge may never include it); the MCP server answering `busy` and deleting its aside (loses the page's previous bytes); writing the MCP's new file in place after an exclusive create (a sync rename in between is truncated); a byte-for-byte fast path that skips the move aside when nothing changed (leaves the window open).

## 0132 — Damaged attachments are kept; node order in merges; conflict-copy verification; deletes that fail part way; file format document
- **Date:** 2026-11-03
- **Status:** Active (the damaged-copy rule and its normalisations approved by the maintainer for this run; Box API 0.12 decided by the PM under delegated authority; the node-order rule decided by the PM and awaiting the maintainer's confirmation; amends 0051, 0053, 0098 and 0128); additions after the last shared node amended by 0134; a delete that fails part way amended by 0155; landing kept files and template deletes amended by 0172; attachments that are not downloaded amended by 0196; verification of a copy with unreadable recorded versions amended by 0306
- **Decision:**
  - **Attachments are checked wherever they are trusted (amends 0098):** before a file is used for display, embedding or opening, and when a file with the same name is already there as one is written, its bytes are hashed (streamed) and compared: on the notebook side with the hash in the file's name, in the box module with the hash the box stores, and the two must agree. Embedded data is compared with its hash when it is decoded. A file smaller than the box's recorded size, or still changing, is "Still syncing". At full size with the wrong hash it is **damaged**: both copies are kept. The damaged file is renamed beside it as `<name>.damaged-<first 12 hex of its actual hash>`, never over anything; the good copy is written under the hash name when its bytes are at hand (or kept as `<name>.kept-<n>` if the name can't be freed); and the user is told by the box's own file name. A missing hash-named file is first looked for among its kept copies and put back if one now holds the right hash. Damaged embedded data is kept in the page byte for byte and is never converted. The box shows that the file is damaged, not "Still syncing", while it is open. A file still syncing is checked again when the folder changes, not on every redraw. Older readers ignore the extra names: they are not hash names and not temporary files. **Box API 0.12** adds the optional `VerifyingAttachmentStore` for this; `AttachmentStore` is unchanged. *(Amended by 0172: kept files landing from the recovery folder, and the attachment files a deleted template leaves, follow the same rule: a damaged copy at a hash name is kept, never replaced or deleted.)*
  - **Node order (amends 0051):** the three-way merge takes the other side's order of the nodes both sides kept when only the other side changed it; when this side changed it, or both did, this side's order stays. Nodes either side added are placed after their predecessor, as before.
  - **Conflict-copy verification (amends 0053, 0128):** the copy's version of a node is never dropped. A node that can't be given an id is kept as it is; nodes are matched one to one, so a version the original holds once and the copy twice is kept twice; a copy node that is recorded in a box's conflicts counts as kept. The merge and the check that allows the copy to be deleted use the same counting, so merging the same copy again adds nothing.
  - **A delete that fails part way:** pages it already deleted are put back exclusively, never over a file that has appeared since, together with their attachments. A page that can't be put back is kept in recovery (an entry already waiting for it is left alone), and attachments that can't go back to their folder land with it.
  - **The file format document:** `docs/file-format.md` describes what Noted writes today, from the code; where it and a decision disagree, the maintainer decides.
- **Rationale:** A file that synced with the wrong content must not be shown, embedded or opened as if it were right, and neither version should be lost to the check. A reorder made on another device is a change like any other. Verification that counts only by presence can approve a merge that dropped a version.
- **Alternatives considered:** deleting a damaged file (loses what might be the only copy); trusting the box's hash on the notebook side (the core never reads box data, invariant 2); re-hashing on every frame (slow for large files); always keeping this side's node order (drops reorders from other editors); verifying conflict copies by presence only (accepted dropped duplicates).

## 0133 — Attachment names are checked before use; the MCP server runs from a copy
- **Date:** 2026-11-04
- **Status:** Active (the attachment name rule and the MCP copy approved by the maintainer for this run; the Box API 0.12 additions decided by the PM under delegated authority; amends 0063, 0098 and 0110). The MCP copy's refresh amended by 0293
- **Decision:**
  - **Attachment names (amends 0098):** a box's `file` value is used as a file name only when it is `<64 lowercase hex>` or `<64 lowercase hex>.<1–10 lowercase letters or digits>`, the only names Noted writes.
    - Every place that turns a box's `file` value into a path checks this first: reading, verifying, display copies (before the cache is looked up), opening, embedding and converting, and the recovery folder's copy.
    - Any other value is a missing file. It is never read, opened, copied or deleted. The box shows *File not found: <name>*, not *Still syncing*, which would fill in by itself. A file box with such a value can't be opened.
    - Copying, moving, deleting and undoing pages, templates and recovery handle the assets folder by listing it and by page id, never by a box's value.
    - The temporary copy that opens an embedded file is named `file.<extension>` when the box's display name is `.`, `..`, empty, ends in a dot or a space, or is a Windows device name (CON, PRN, AUX, NUL, COM1–9, LPT1–9).
    - **Box API 0.12, additive:** `isAttachmentFileName` in noted_core and `attachmentNameInvalid` in the attachments package. There is no version bump, as with `contentHashOfStream` in 0.11.
    - The rule is in `docs/file-format.md`.
  - **The MCP server runs from a copy (amends 0063 and 0110):**
    - `app/scripts/register-mcp.ps1` copies `noted_mcp.exe` to `%LOCALAPPDATA%\Noted\mcp` and registers that copy with Claude Code at user scope. `-NoCopy` registers the exe in place, with a warning that this blocks rebuilding the zip.
    - The copy is refreshed only when no process holds it. It is written to a temporary file, its hash is checked, and it is swapped in atomically. The working copy is never deleted. A held copy is kept, and the script says so.
    - `app/scripts/package-windows.ps1` refreshes the same copy and never fails the zip because of it. When the build-output `noted_mcp.exe` is held, it compiles the server to `app\build\noted_mcp.new.exe` and packages that.
- **Rationale:** A synced page is input the app didn't write. A `file` value with `..`, a drive or an absolute path would otherwise let a page read, show or open any file the user can reach. Claude sessions running the server from the build folder held it, which blocked rebuilding the release.
- **Alternatives considered:**
  - Cleaning up names instead of rejecting them: path rules differ by platform, and the hash form is all Noted writes.
  - A new "not found" attachment state in the canvas API: a Box API change for a display the modules can make themselves.
  - Registering the build output, as before: it blocks rebuilds.

## 0134 — Merge order on top; conversion that verifies in the page folder; asking before running a file; CI for macOS
- **Date:** 2026-11-04
- **Status:** Active (asking before opening runnable files and the macOS workflows approved by the maintainer for this run; the stacking rule decided by the maintainer; conversion counting only the page folder decided by the PM and confirmed by the maintainer in 0135; Box API 0.13 decided by the PM under delegated authority; amends 0093, 0098 and 0132); the retry of cancelled Mac jobs amended by 0356; amended by 0371
- **Decision:**
  - **Node order (amends 0132):** when the other side's order of the shared nodes is taken, each node this side added follows the shared node it followed, except that nodes after the last shared node stay last, on top. Base `[a, b]`, this side `[a, x, b]`, the other side `[b, a]` gives `[b, a, x]`; base `[a, b, c]`, this side `[a, b, c, x]`, the other `[c, a, b]` gives `[c, a, b, x]`.
  - **Moving attachments to the folder (amends 0098):** a box converts only when its file is stored and verified by hash in the page's own assets folder; a copy only in the recovery folder doesn't count (reads still use it). A box that can't be converted keeps its embedded data and is counted in the notice ("1 attachment could not be moved to the folder and stays in the page"); the other boxes still convert. Storing a file never reports a copy it didn't make, never publishes over a file that appeared meanwhile, and never deletes a file it didn't write. A paste or drop whose file can't be stored makes no box and says so. **Box API 0.13** adds the optional `PageFolderAttachmentStore` (`putInPageFolder`, `verifyInPageFolder`).
  - **Asking before running a file (amends 0098's "a double-click opens the file with the system's default app"):** opening a file box's file, or a note link to a local file (`file:`, a drive path or a network path), whose last extension the system would run asks first, naming the file and its type: on Windows the fixed list (`.exe`, `.bat`, `.cmd`, `.com`, `.ps1`, `.vbs`, `.js`, `.lnk`, `.url`, `.msi`, `.scr` and the other script, installer, shortcut and disk-image types) plus every type in PATHEXT; on macOS, Linux and Android their executable, script, bundle and package types. Both the shown name and the stored name are checked. Cancel is the default and is the filled button (an exception to the button rule: the safe choice is the emphasised one). The name is shown with direction-changing and control characters replaced and long names shortened in the middle, keeping the extension; the file box's label is cleaned the same way. A link without a scheme that isn't a path opens as a web address. A link with a control character in its path isn't opened. The check is in noted_canvas (Box API 0.13).
  - **CI (amends 0093):** each failing test's annotation carries its own error, output, file and line; the summary and timeouts are listed first. The Windows job also runs the PowerShell tests of the MCP registration scripts. A scheduled workflow builds the macOS app and the unsigned `.ipa` from `main` every day at about 08:00 UTC (and on demand) and keeps them 14 days. A workflow re-runs a CI run's macOS jobs when they were cancelled without ever getting a runner, at most three times per run, never for a failure, a job that started, or a run that a newer one replaced.
- **Rationale:** a new box is on top, and the other side's reorder shouldn't hide it. A copy that only this machine has is not a durable copy for a synced page. Files in pages come from other machines and people, and a double-click shouldn't run a program unasked. Mac runners are often unavailable during the day, and cancelled Mac builds were being re-run by hand.
- **Alternatives considered:** the plain predecessor rule for every addition (puts a new box under older ones); counting a recovery copy as converted (other devices would get a reference to a missing file); blocking runnable files outright (some are legitimate); retrying every cancelled or failed Mac job (would retry real failures and hand cancels).

## 0135 — Opening the verified attachment; other link schemes ask; local link targets; the quit check times out
- **Date:** 2026-11-04
- **Status:** Active (other schemes asking, and conversion counting only the page folder, decided by the maintainer; treating `noted:` links like other schemes, asking for local targets with `%` or a short name, and the quit check's timeout decided by the PM and awaiting the maintainer's confirmation; amends 0070, 0098, 0132, 0133 and 0134); amended by 0136 (lenient decoding of link targets); `noted:page` and `noted:box` links amended by 0253; opening an attachment amended by 0302 (working copies)
- **Decision:**
  - **Opening an attachment (amends 0098 and 0132):** a file box opens the copy whose bytes verified against the hash in its name: the page-folder copy, else the recovery copy. A copy that is incomplete, damaged, a link or a folder never hides a good one. If no copy verifies, nothing opens: "This file can't be opened: its saved copy is incomplete or damaged" when every copy was read and didn't match, otherwise "This file can't be opened right now. Try again in a moment." No copy is moved, renamed or deleted. The runnable-file question (0134) still comes first.
  - **Other link schemes (amends 0133 and 0134):** only `http:`, `https:` and `mailto:` links open directly. Every other scheme (`ms-msdt:`, `search-ms:`, `shell:`, `javascript:`, unknown ones) asks "Open this link?" with the scheme on its own line, a warning that it opens another program, and Cancel as the filled default; a long scheme is cut at the end. `noted:` links ask too, because Noted doesn't handle them itself yet and the system would pass them to whatever program registered the scheme. The helpers are in noted_canvas (Box API 0.13, additive).
  - **Local link targets (amends 0134):** only an absolute path is a file: a drive (`C:\`, `C:/`), a network path (`\\host`, `//host`) or a leading `/` or `\`. Relative text with a backslash (`x\..\calc`, `docs\plan.pdf`) isn't opened; other text without a scheme opens as a web address, and Ctrl+K saves an absolute path as typed. The runnable check uses the target as the system will see it: fully decoded and with `..` resolved. A local target containing `%`, or whose last name is a Windows short name (`~` and a digit, such as `PAYLOA~1.DIA`), always asks, because the system can decode it again or open it under its long name. The question shows the decoded, resolved name.
  - **Conversion counts only the page folder:** the PM's rule in 0134 is confirmed. A copy only in this machine's recovery folder doesn't count as moved to the folder.
  - **The quit check (amends 0070):** when quitting, listing recovery waits at most 3 seconds. If a folder doesn't respond, Noted quits and says "Recovery could not be checked": the recovery files on disk are left as they are and checked at the next start, and the notices held only in memory (0124) are still listed under "Can't open".
  - **Conflict list:** a recorded version that appears twice in a box's conflicts counts once in "N more versions recorded"; the page data is unchanged.
- **Rationale:** the bytes handed to another program must be the ones that were checked. A link scheme can start any registered program, and pages come from other people. Windows decodes file URLs again and opens short names by their long names, so a check on the text as written can be bypassed. An unresponsive network drive shouldn't hold up quitting, and in-memory notices are lost at quit if they aren't shown.
- **Alternatives considered:** opening a temporary copy of the verified bytes (holds the whole file in memory, and the window is now small); asking only for a fixed list of dangerous schemes (misses unknown ones); refusing `%` and short names outright (some are legitimate); expanding short names with `GetLongPathNameW` (offline paths can't be expanded); quitting without a recovery listing on a timeout (hides the in-memory notices).

## 0136 — Settings in row menus and a Location section; the Deleted bar times out; opening page and binder files; resolved names with bad escapes; Link needs a caret
- **Date:** 2026-11-05
- **Status:** Active (the menus, the Location section and opening files decided by the maintainer; the rest decided by the PM and awaiting the maintainer's confirmation; amends 0054, 0063, 0099, 0112 and 0135); opening a same-id file in a joined folder and inserting links when the note changes amended by 0137; attachments kept where an Undo left them amended by 0217
- **Decision:**
  - **Settings in row menus (amends 0112):** **Page settings…** and **Binder settings…** are items in each sidebar row's ⋯ menu and right-click menu. The sidebar has no settings icons; the button beside the open page's title and the one on the binder cover stay. 0112's "the settings entries are removed" from right-click menus no longer applies.
  - **Location (amends 0112):** Page settings starts with a Location section: the page file's folder in full and selectable; for a binder page, the binder's name; for a subpage, "Same as its parent page". It offers **Show in File Explorer** (Finder on macOS, "Show in file manager" on Linux, hidden on iOS and Android; a folder that isn't available says so) and **Move to folder…** through the move path of 0059. Background is not inherited (0074); storage location, AI access, images and files and the allowed box types show their inherited value and source.
  - **The Deleted bar:** a snack bar with an action closes after its time limit (Flutter keeps it otherwise) and has a close button. When the Deleted bar ends, or the app quits normally, the deleted pages are released and their set-aside attachments removed. Attachments a partial Undo couldn't restore are kept where the message says and never removed automatically, and the bar returns with Undo ("Some pages weren't restored").
  - **Opening page and binder files (extends 0054 and 0063):** a `.canvas` file or `noted-binder.json` passed to Noted opens it. A page file joins its binder (when its folder holds `noted-binder.json`) or its folder as a standalone folder, then opens. A binder file joins its binder and opens the cover. Only an existing file with one of those names is accepted. A file whose page id is already in Noted from another file is refused, and a folder this open added is removed again when the open is refused. On Windows a second launch hands the file to the running Noted. `install-shortcuts.ps1` registers per-user: `.canvas` (made the default only when nothing else is), "Open with" for Noted, and an "Open in Noted" item on `noted-binder.json` only. `.json` files are not given to Noted by default. `-Uninstall` removes what it added. macOS is documented only (`CFBundleDocumentTypes` and `application(_:openFiles:)`). **Open binder…** is also a button in the sidebar header.
  - **Resolved names (amends 0135):** decoding a local link target is lenient. Each valid `%XX` run is decoded and an invalid `%` kept, repeated until nothing changes. The open-file question and every runnable check use that one result, so a bad escape can't make the question name `..`. A name with an invalid UTF-8 byte is also checked without it. Line and paragraph separators are replaced in the name shown.
  - **Link needs a caret (amends 0099):** the Link command (Ctrl+K and the toolbar) is enabled only while a note holds a caret or selection. Each place where inserting a link is skipped writes one fixed line to the debug log, with no link or note content.
- **Rationale:** the sidebar's settings icons were hard to tell apart and the maintainer couldn't find where a page lives. A bar that never closes keeps deleted pages and their files in memory and on disk. Opening a file from the file system is how users expect to reach a page another device made. The question must name what will run.
- **Alternatives considered:** keeping the icons beside the menus (clutter); making Noted the default for all `.json` files (takes over unrelated files); refusing a link with a bad escape (some are legitimate); a sweep of leftover set-aside attachments at launch (a new automatic delete, which needs its own design).

## 0137 — Failed saves never lose edits; opening a same-id file in a joined folder; links when the note changes under the dialog
- **Date:** 2026-11-05
- **Status:** Active (the failed-save behaviour decided by the maintainer and built from the reviewed R-1 v5 design; the merge with one locally fixed pre-merge finding under the maintainer's merge rule; the rest decided by the PM and awaiting the maintainer's confirmation; amends 0070, 0130 and 0136); same-id file naming amended by 0171; a refused save's entry base amended by 0207; opening a same-id file during a delete hold amended by 0216; same-id ranking amended by 0223; "Quit-time trade-off" amended by 0226; kept edits of different bases and moves over a restart amended by 0369; a hanging save: 0371
- **Decision:**
  - **One process owns recovery (amends 0070).** At startup Noted takes an exclusive lock on `recovery.lock` beside the recovery folder and holds it for the life of the process. A second process shows "Noted is already open." and quits. If the lock can't be taken for another reason, Noted runs, but every recovery write and replay is refused with the cause shown, and the lock is tried again on Retry.
  - **A failed save stays on screen (amends 0070).** When a save of the open page fails while its folder exists, the page keeps its edits and shows a bar with Retry, Save a copy elsewhere… and Discard changes. Retries back off from 2 s to 30 s. Each failure keeps the edits as the page's own recovery generation. If recovery fails too, a persistent warning names the cause, offers Save a copy elsewhere, Copy page text and Retry, and stays until a save or a recovery write succeeds.
  - **Leaving is never blocked.** Leaving a page (quitting included) tries its last save for up to 5 s. If the save lands, the page goes. If it doesn't, the save is left behind (its page counts as busy until it ends), and the edits go to recovery with a notice that fades. Only when recovery also fails does Noted ask "Your changes will be lost" (Cancel is the default).
  - **Kept edits are shown, not folded in.** Opening a page that has kept edits replays them first. If that can't land, the page opens as a read-only preview, built in memory and never written, with Retry, Save a copy elsewhere… and Copy page text. Discard kept changes appears only where the edits can't land, and asks first. Recovery entries and the preview hold every box exactly as saved; nothing decrypts, renders to text or logs box content.
  - **Recovery writers never replace each other's edits.** The open page's session writes and deletes only its own generations. Closed writers merge three-way into an existing entry. *(0369: an entry that is re-keyed or moved is combined with one already there only when both have the same base, or that one was made over the incoming page; otherwise the two stay apart and are saved in the order they were made.)* An entry counts as already included only when its boxes, the whole page header and the order of shared boxes all match. Moves keep both recovery keys until each page settles. Deleting a page with kept edits asks first.
  - **Discard changes** raises the session's floor. No save attempt that starts after it publishes. It waits for a save already running, keeps what that save landed, and says so ("A save that was already running finished before Discard, so those changes were kept."). It never writes or deletes a page file; it deletes only its own recovery generations. The page is read-only while Discard waits.
  - **Quit-time trade-off (amends 0130).** If the quit-time retry of deleting an entry whose save already landed also fails, the entry may replay at the next launch, and the quit notice says one recovered page may show boxes deleted since.
  - **Opening a same-id file (amends 0136).** Opening a `.canvas` file in a folder or binder that was already joined, when the scan or watcher hasn't registered it yet (or has listed it only as a duplicate), opens that file. The other file with the same id is listed as the duplicate. The choice lasts for the session: later scans keep it while the file exists, and a chosen file that disappears is given up only after a later folder check confirms it is gone. Nothing is persisted, so after a restart the scan decides again, and opening the file again chooses it again. *(0369: a move that Noted made itself is kept over a restart. The user's choice still isn't.)* A file in a folder this open would join is still refused, as before. Nothing is written, renamed or deleted by the choice. *(Amended by 0171: a same-id file named like a provider copy of a listed original, such as `<id> 2.canvas` or `<id> (1).canvas`, is merged as a copy (0053), not adopted. Opening it from a file association merges it as a copy. A file already chosen under such a name stays the page file.)*
  - **Links when the note changes under the dialog (amends 0136).** After the link dialog closes, the link is applied through the note's current editor. It is applied only if the selection still stands on the same text: the same blocks, the selected text, and the text around it. Otherwise "The note changed while the link dialog was open, so the link wasn't added." is shown, never a silent drop. The link path's diagnostics also go to `%LOCALAPPDATA%\Noted\logs\link.log` on Windows (`~/.noted/logs` on other desktops, the app's private folder on mobile). They are fixed lines with no link or note content, capped at 256 KB.
- **Rationale:** a failed save used to be dropped on leaving the page. A recovery slot that any writer could replace lost edits whenever that writer's content lacked them. Two processes sharing one recovery folder couldn't be made safe. A preview can't fold or lose anything. Opening a file must open that file, not another one with the same id. In a release build a silent failure can't be diagnosed.
- **Alternatives considered:**
  - Blocking navigation until the save lands (an unresponsive drive would trap the user).
  - Folding kept edits into the open editor (earlier versions lost edits this way).
  - Undoing a save that landed after Discard (it can delete the only copy of a page).
  - Persisting the chosen file across launches (a file format change).
  - Joining a backup folder to open its copy (later edits would land in the backup).
  - Applying a link at the saved offsets without checking the text (it can link the wrong words).

## 0138 — Leaving a page freezes it; kept edits open as a preview when the file can't be read; the chosen copy survives read failures; Save a copy names what it left out
- **Date:** 2026-11-05
- **Status:** Active (fixes within 0137 decided by the PM and awaiting the maintainer's confirmation; the Box API addition decided under delegated authority; amends 0137 and 0098); Save a copy's attachment check is amended by 0286
- **Decision:**
  - **Leaving freezes the page (amends 0137).** While leaving a page has to wait (a save running, a failed save, or a busy page), the page is read-only and shows "Noted is saving this page before leaving it." If the page stays (Cancel, or a save that can't land and stays), it becomes editable again, and a sync merge applied while it was frozen is saved. Leaving without a wait freezes nothing.
  - **Kept edits open as a preview whatever the file's state (amends 0137).** Reopening a page with kept edits opens the read-only preview when its file can't be read, holds invalid UTF-8, or isn't there. The reason says which ("the page file can't be read", "the page file isn't there"). With no kept edits, the error is shown as before.
  - **The chosen copy survives read failures (amends 0137).** A same-id file the user chose is given up only when it doesn't exist, or when it reads as a valid page with another id. A file that is locked, half-written or holds invalid text keeps the choice and is checked again later.
  - **Save a copy elsewhere names what it left out (amends 0098).** The copy uses the page's last known folder when its folder has gone away. Each attachment file the page's image and file boxes keep in the folder is checked in the copy. Any file that is missing, differs or was left as a temporary file is named (up to three, then "and N more"). When the page's folder is unavailable and some boxes couldn't be asked (a switched-off or disallowed type, or a newer data version), the message says so. Otherwise it says "Saved a copy to …" as before. Nothing in the original is changed.
  - **Box API 0.14 (additive).** `BoxCodec.folderFiles(data)` returns the file names a box keeps in the page's assets folder, by default none. The host asks it only for boxes that resolve to a supported, enabled and allowed type, and checks only names that are attachment hash names.
- **Rationale:** edits typed while leaving waited on a stalled save could reach neither the save nor recovery. A preview that can't open when the file can't be read hides kept edits exactly when they matter. A sync client briefly holding the chosen copy must not move edits to the other file. A copy that reports success while missing attachments loses data silently. The notebook must not read box-type data itself (invariant 1).
- **Alternatives considered:**
  - Rechecking the session after leaving and saving the newer edits (more timing cases than freezing).
  - Treating every read failure as absence (the reported failure).
  - Decoding image and file data in the notebook (breaks invariant 1).
  - Dropping the per-file check and warning only when the folder is missing (misses partly synced folders).

---

## 0139 — Attachment copies keep a damaged destination file; incomplete moves keep their sources
- **Date:** 2026-11-05
- **Status:** Active (amends 0130 and 0132); amended by 0186
- **Decision:**
  - **Nothing at a copy's target is replaced (amends 0130).** When an attachment copy (page moves, delete set-aside and Undo, put-backs, templates, binder from template, Save a copy elsewhere) finds a hash-named file at its target that is stable but shorter than the source or holds other bytes, that file is moved aside as `<name>.damaged-<12 hex of its bytes>` and checked, and only then is the verified copy published exclusively. A target that is changing or can't be read is left alone, and the source stays.
  - **Incomplete moves fail and keep their sources.** A move of a page's attachments folder that leaves any file behind (different, changing, or still in the source after the verified removal) fails. Every caller keeps what it couldn't move: the delete set-aside records its trash folder whenever it exists, put-backs and Undo keep a folder they couldn't empty, and clean-up never removes such a folder or its parent.
  - **The user is told what was kept.** Every caller names the files kept aside as damaged, the files left because they were changing, and whether the good copy took the name; a good copy that couldn't be published is reported as not used, and where it stays is named.
- **Rationale:** replacing a damaged destination by rename lost its bytes, against 0132's keep-both rule; a partly moved folder could be cleaned away with the trash.
- **Alternatives considered:**
  - Refusing the copy whenever a target exists (blocks moves on a stray partial file).
  - Overwriting after a hash check (the reported loss, and it races a file arriving meanwhile).

## 0140 — Binders found by id; removed binders remembered
- **Date:** 2026-11-05
- **Status:** Active (amends 0050 and 0136; the two judgement calls confirmed by the maintainer)
- **Decision:**
  - **Discovery.** Noted looks for binder files it doesn't list in the default binder folder, the default and chosen page folders, standalone folders and the parents of listed binders (at most 20 places and 1000 folders each, one level deep). A binder found there with a new id is added to the sidebar. The search itself only reads, and its one write is `binders.json`. Adding a found binder opens it as any binder is opened: its conflict copies are merged and its recovery entries replayed. Discovery writes nothing else.
  - **`binders.json` gains two optional fields:** `binderIds` (the id each listed folder holds) and `removedBinders` (ids this device took out of its list, at most 1000, oldest dropped). `format` stays 1, and older builds keep both fields (`docs/file-format.md` §9).
  - **Removed binders stay removed.** A binder removed from the sidebar isn't added again by discovery; Open binder… adds it back.
  - **First launch after the upgrade.** Unlisted binders found then are recorded as removed and shown once as info. The upgrade closes only when every place was listed, every binder file read, and every found id fit under the 1000 cap; until then nothing is added.
  - **Duplicates and moves.** An id found in two folders adds neither and is listed under "Can't open". Binder settings → Location shows "Also in … (not used)" with Show other copy, and a moved binder's header says "Moved to another folder".
  - **Judgement calls:** folders refused for permission are skipped; a pass cut by the limits still adds what it found and shows a note.
- **Rationale:** binders created on another device never appeared, and a removal couldn't be told apart from "never seen".
- **Alternatives considered:**
  - Renaming or re-pointing binder folders automatically (deferred; binder writes are not merged).
  - Listing every binder found at the upgrade (brings back binders removed on older builds).

## 0141 — A failed delete says only what is kept; pages recovery didn't take are held with Undo
- **Date:** 2026-11-05
- **Status:** Active (amends 0132); failed Undos and a failed rollback navigation amended by 0143
- **Decision:**
  - **Each page is checked.** When deleting a page and its subpages fails part way and a deleted page can't be put back, recovery is asked to keep it, and the message says "Recovery holds the content of …" only for the pages it took.
  - **Pages recovery didn't take are held.** They stay in memory with their attachments protected from clean-up, and the message stays on screen with Undo, which writes them back exclusively (a conflict copy beside any file in the way). The message comes back if another one replaces it; closing or swiping it lets them go.
  - **A file that appeared in the page's place** is never written over: the deleted version is published beside it as an `-undo-` conflict copy, or held for Undo if that fails.
  - **Quitting keeps held pages.** Each is written as an exclusive copy beside its place, within the quit time limit; only when that fails or runs out of time is the user asked before they are lost. A page an Undo already restored is never copied or written again.
- **Rationale:** the rollback claimed recovery kept content even when recovery refused or failed, and a page replaced by a sync client during the rollback lost its deleted version.
- **Alternatives considered:**
  - Keeping only recovery's path (recovery can be unavailable).
  - Asking at the moment of the failure (blocks the delete flow; Undo is the existing way back).

---

## 0142 — Mobile folders are stored relative to the documents folder; recovery entries are re-keyed without dropping any
- **Date:** 2026-11-05
- **Status:** Active (the mobile-only format change approved by the maintainer as stage 1 of the OneDrive sync design; built from the reviewed design `2026-11-05-05-mobile-relative-paths`; the details below decided by the PM; amends 0124 and 0130 for mobile recovery); "Re-keying" amended by 0226 (the landed mark); legacy conversion and old metadata temps across forms amended by 0230
- **Decision:**
  - **Stored form.** On phones and tablets a folder inside the app's documents folder is stored as `@documents/<relative path>` in `binders.json` (`binders`, `standaloneFolders`, `binderIds` keys), `settings.json` (`defaultPageFolder`, `defaultBinderFolder`) and the `folder` of recovery entries (`docs/file-format.md` §9). Folders outside it stay absolute. `format` stays 1. Old absolute values are converted when read and written in the new form at the next ordinary save, not at launch.
  - **Old containers.** An absolute path under an earlier app container (the documents path differs in one folder name, the last folder name is the same, `Noted` follows, and the old path no longer exists; a leading `/private` is ignored) is read as the same path in the current container. Other paths stay as written and show unavailable. Android's `/data/data` and `/data/user/0` forms are not matched; Android paths are assumed stable across reinstalls (unverified).
  - **Generations.** A recovery generation is hashed from the folder string as stored in the entry, at every call site, so keeps, replacements and moves agree with the file on mobile.
  - **Re-keying.** At listing, before any replay, an entry written in an old form is copied to a free slot in the new form by an exclusive publish, read back, and only then is the old file removed with delete-if-unchanged. An identical entry at the new key means it was already re-keyed. A different entry, even a later one, never makes it redundant: both are kept and replay merges them. A generation that already landed is not re-keyed, and an old copy that can't be deleted is retired with the entry that replaced it, so its edits are replayed once.
  - **Leftover temps across forms.** Temp settling and legacy conversion compare an old-form file only with files of its own form. Across forms only identity (same page, base and text) removes a file; a later time never supersedes it.
  - **Desktop is unchanged**: absolute paths, the same file bytes and names. Slots are taken with an exclusive publish, falling back to the previous rename only for files of the same form when the volume can't publish exclusively.
- **Rationale:** the iOS container path changes on a sideload reinstall, which made every stored folder point nowhere and orphaned recovery entries, which were then never replayed or reported.
- **Alternatives considered:**
  - A bare relative path (ambiguous with today's working-directory meaning).
  - Rewriting the settings files at launch (more writes; conversion on read is idempotent).
  - Letting a later entry at the new key supersede an old one (it never saw the old edits). Known trade-off, as in 0131: a box deleted in the newer version can reappear when both are merged.

---

## 0143 — Deleted pages stay held until they are written back or let go, even when Undo or the rollback's navigation fails
- **Date:** 2026-11-06
- **Status:** Active (the failed-Undo and rollback-navigation findings accepted by the maintainer; built from the reviewed design `2026-11-06-01-undo-p0s`; the details below decided by the PM; amends 0141)
- **Decision:**
  - **Rule.** Deleted pages that exist only in memory leave memory only once they are written back (their page file or an `-undo-` conflict copy), recovery keeps them, or the user lets them go. An unfinished restoration never counts as letting them go.
  - **A failed delete is preserved first.** When a delete fails part way, the pages recovery didn't take are held before anything else runs: checking kept pages, removing the trash folder, rebuilding the tree, reopening the page and opening a fallback page. A failure in any of those only adds to the message (for example "No page could be opened (…)."), and never stops the pages being held.
  - **Undo keeps its delete until it ends.** While an Undo runs, its delete stays pending (or held), and no newer delete, closing bar or quit discard can let it go. Every Undo is waited for at quit, within the quit time limit. An Undo that can't write every page back, for any reason (the place is unavailable, a write fails, an unexpected error), holds the pages it didn't restore, with 0141's message and Undo. A second Undo of the same delete waits for the first.
  - **Letting held pages go** happens only through the held message's close button or swipe, or the quit question. A Deleted bar timing out, a newer delete and quit's pending-delete discard don't reach a held delete.
  - **An Undo's result never replaces a newer delete's Deleted bar**: it is shown after it.
- **Rationale:** a rollback whose fallback page couldn't be opened, and an ordinary Undo whose page couldn't be written back, both dropped the only copy of the deleted pages without recovery, Undo or a question.
- **Alternatives considered:**
  - Clearing the pending delete before Undo and restoring it on every failure path (each new exit path could lose it again).
  - Giving up the pages after a failed Undo with an error only (they exist nowhere else).

## 0144 — A closed-app MCP write holds Noted's running lock until it publishes; Noted owns the lock before its link or any page
- **Date:** 2026-11-06
- **Status:** Active (finding accepted and the reading of "running" decided by the maintainer's PM chat; built from the reviewed design `2026-11-06-01-mcp-closed-start`; details decided by the build team; amends 0116 and 0117); what "its link answers" means amended by 0225
- **Decision:**
  - **Running** means Noted holds `noted-running.lock`, or its link answers. A missing lock file refuses a closed write ("Open Noted once, then try again.").
  - **The server holds the lock across the write.** A closed write takes the shared lock just before reading the page and releases it after publishing or giving up. One process-wide gate owns every open, lock and close of the file, so a read tool's probe can't drop a write's hold. The app's exclusive lock and the shared lock exclude each other.
  - **A 5 s limit**, from taking the lock to the step that first changes the page (`mayCommit`, just before the move aside), is a timer: when it fires the hold is released and the write ends `busy`. Temp-file operations already under way may finish, and their clean-up run, after Noted has started; they never touch a page file.
  - **Under the hold** the server checks the link again (if it answers, the write goes to the app), re-runs the code, approval, permission and closed-write checks on a fresh `ai-access.json`, and compares `settings.json`, `binders.json`, the binder file and the parent pages' files by bytes, and the page's folder listings. A listed file is re-read if it is new, was unreadable, or its size or modified time changed. Any difference ends the attempt; the retry's own checks refuse it. A replacement that keeps a file's size and modified time is not caught (rare).
  - **Server reads never open the lock file** through a link (identity check on Linux and macOS).
  - **The app** takes its lock before it starts its link, its AI-access polling, the Microsoft start or loads any page. Until it holds the lock it shows only a waiting screen with a notice (after 1 s) and Quit, retries every 250 ms without a limit, and writes nothing. The old banner and the retries after load are removed.
- **Rationale:** "Noted is closed" was decided once and acted on later, so a write could land after Noted had started and opened the page.
- **Alternatives considered:** going ahead after a time limit at start (a write could still land under an open page); starting the link before the lock (an in-flight write could publish while the link answers); re-checking only `ai-access.json` (binder or parent settings changed in between would be missed); turning closed writes off until fixed.

## 0145 — Microsoft sign-in (OneDrive sync stage 2)
- **Date:** 2026-11-06
- **Status:** Active (approved by the maintainer on 2026-11-05: dependencies, packages, scope, redirects; details decided by the build team; amends 0129's "no mobile sync yet"); the keychain clean-up order is superseded by 0147; the reach and the account choice are amended by 0287
- **Decision:**
  - **Flow:** authorization code with PKCE (S256), public client, authority `common`, scope `Files.ReadWrite offline_access openid profile`. iOS, Android and macOS use `flutter_appauth` 13.0.0 (`authorize()` only) with the redirect `io.github.ndouve.noted://auth`; Windows and Linux use the system browser and a loopback listener on 127.0.0.1 and ::1 with `http://localhost:<port>/noted-auth`. The code exchange and refresh are in the pure-Dart package `packages/noted_auth` (`http` 1.6.0, `crypto` 3.0.7).
  - **Tokens:** the refresh token is kept with `flutter_secure_storage` 11.0.0, one key per account; the access token stays in memory. A rotated token is written and read back before the old one is dropped. `invalid_grant` or a storage failure means Sign in again. One refresh runs for concurrent callers. Sign-out removes the stored token and touches nothing on OneDrive.
  - **Backups:** Android excludes the plugin's storage files from backup and device transfer. iOS deletes Noted's keychain items once per install, after saving the `keychainCleaned` flag in `settings.json`.
  - **Client id:** passed as `--dart-define=NOTED_MS_CLIENT_ID`, from the Actions variable in CI; never committed. A build without it shows no sign-in.
  - **Reach:** only from Settings, About Noted, tapping its first line five times ("Microsoft account (preview)").
  - **Boundary:** tests fail if `noted_core` or `noted_mcp` reaches `noted_auth` (invariant 4).
  - **Windows dependency override:** `flutter_secure_storage_windows` is pinned to 4.1.0, because 4.2.x needs `win32` 6, which `file_picker` doesn't allow yet.
- **Rationale:** mobile sync needs a Microsoft account; signing in through the system browser reuses an existing web session.
- **Alternatives considered:** MSAL (no first-party Flutter binding; Android redirect tied to the signing key); platform channels instead of the two plugins (about one more run); the app-folder scope (can't reach the existing folder).

---

## 0146 — An unreadable or damaged binders.json is held: binder changes are refused until it can be read, and the file is never rewritten or renamed
- **Date:** 2026-11-06
- **Status:** Active (option chosen by the maintainer's PM chat; built from the reviewed design `2026-11-06-02-binders-unreadable-v2`; details decided by the build team; supersedes 0050's "A corrupt list is renamed to `binders.json.bad` before it is replaced"); amended by the build team, run 2026-12-30-02: the advice for a damaged list
- **Decision:**
  - **Held list:** when `binders.json` can't be read at launch, the list is held:
    - a lock or other I/O error means locked;
    - invalid JSON or invalid UTF-8 means damaged.
  - **While held:**
    - binders and extra page folders are hidden, and discovery is off;
    - adding or removing a binder or an extra page folder is refused with "Noted can't read its binder list right now. Try again in a moment.";
    - the file is never written, renamed, copied or deleted.
  - **Before the launch read:** the same changes are refused with "Noted is still loading its binder list. Try again in a moment.", until load has opened the listed binders and folders.
  - **Retries:** the file is read again on a timer (2 s, doubling to 60 s), on app resume and on each refused change. A successful read adopts the list in load's order, binders before folders, and then discovery runs.
  - **A missing file during a session:** it counts as absent only when it is seen missing twice at least 30 s apart and its folder still lists. The app then creates `{"format":1,"binders":[],"binderIds":{}}` exclusively, never over anything.
  - **Notices:** the "Can't open" list says why binders are hidden. On mobile, the damaged notice states the fact only, with no remedy. On desktop it says to put back a readable copy of the file, or rename it to start a new list and open the binders and page folders again (`app/test/binder_discovery_test.dart`, "2: a damaged list ($name) is never renamed or replaced, and discovery records nothing").
  - **No `.bad` copy** is made any more.
- **Rationale:** binder list changes were written from lists never filled from the file, so a locked or damaged list was overwritten or renamed away, losing binders and removed ids.
- **Alternatives considered:** an in-memory journal with placeholders, `.bad` copies and a merge (too large); renaming a damaged file automatically (it could move a repaired file aside).

---

## 0147 — iOS keychain clean-up deletes first and blocks sign-in until it is recorded; a failed token rotation means Sign in again
- **Date:** 2026-11-06
- **Status:** Active (findings accepted by the maintainer's PM chat, `run-diff-2` R-1 and R-2; details decided by the build team; supersedes 0145's "after saving the `keychainCleaned` flag"); the clean-up's caller amended by 0177
- **Decision:**
  - **iOS keychain clean-up:**
    - On a first launch, Noted deletes its keychain items first, then saves `keychainCleaned: true` in `settings.json`.
    - Until both have succeeded in this session, the account isn't restored and sign-in is refused with "Noted couldn't prepare sign-in. Try again."
    - A sign-in attempt retries the clean-up first. A failed delete or a failed save leaves the flag unset, so the next launch retries.
    - A `settings.json` that exists but can't be read skips the clean-up, because a reinstall removes that file rather than damaging it. *(Amended by 0177: the clean-up is one app-level step that Microsoft and WebDAV both wait for.)*
  - **Rotation:**
    - If writing or reading back a rotated refresh token fails, the session goes to Sign in again.
    - The access token is not returned, in-memory tokens are dropped, and the stored token is deleted best-effort.
    - Every caller waiting on that refresh gets the same error.
    - A sign-out during the rotation ends signed out, with no token handed out.
- **Rationale:** a clean-up marked done before it ran could restore the previous install's account. A rotation whose storage failed kept the user signed in on a token that might not be stored.
- **Alternatives considered:** saving the flag before deleting (a failed delete was then never retried); keeping the old token after a failed rotation write (it hides the storage failure that 0145 says means Sign in again).

## 0148 — OneDrive sync stage 1: one folder lock, a feed of local writes and a remote merge; closed merges run on the save queue
- **Date:** 2026-11-06
- **Status:** Active (design approved by the maintainer's PM chat; details decided by the build team); folder checks' reads amended by 0157; "One folder lock" amended by 0186 (two locks for a rename)
- **Decision:**
  - **One folder lock.** Every page write, delete and scan in a folder runs under one shared per-folder lock (`FolderLocks`, in noted_core), which the sync engine will share. Nested jobs on the same folder queue, as before.
  - **A feed of local writes.** The notebook reports each page or binder file it publishes or deletes, with the path and the content identity of what it wrote, in the lock's order. Failed writes report nothing. Attachments, templates, files a scan puts back, kept copies and the app-support files are not reported; the sync engine must find those another way.
  - **Remote merge.** A remote version of a page is merged per box with the local file and saved only through the compare-and-swap write, and only to the file the page is saved in. Nothing is written for a page that is read-only, previewed, blocked, busy, or whose file holds another page; types not allowed on the page stay raw. A merge that writes nothing still brings the page's title, place and conflict state up to date.
  - **Closed merges on the save queue.** A merge into a page that isn't open (a remote merge or a OneDrive conflict copy) runs as one job on the save queue, from reading the file to saving it. An open of that page waits for it and shows the merged result; a page that was opened before the job runs is merged in the editor instead.
  - Nothing calls the remote merge yet except tests. No file, name or format is new.
- **Rationale:** the sync engine must never overwrite a change it hasn't seen, and must know exactly what Noted wrote. A page opened between reading and saving a closed merge showed the old page, and its next save dropped the merge.
- **Alternatives considered:** a lock per notebook only (the engine needs the same lock); rereading files to learn what was written (racy and slower); merging bytes in the engine (it would have to parse page content).

## 0149 — A chosen same-id file keeps its page through rescans, damage and replacement
- **Date:** 2026-11-06
- **Status:** Active (decided by the build team from the reviewed chosen-duplicate design, revision 7; amends 0137 and 0138); same-id file naming amended by 0171; a moved chosen file amended by 0186; an automatically chosen copy-shaped file amended by 0215; same-id files during a delete hold amended by 0216; a page that Noted moved: 0369
- **Decision:**
  - **Rescans keep the choice (amends 0137, 0138).** A chosen file that is locked, half-written or invalid during a scan or a check keeps its page, and the other file with that id stays listed as the duplicate. A chosen file seen missing is given up only after a later folder check confirms it, while its folder is present. When the chosen file reads again, the next folder check puts the page back from it. *(Amended by 0171: such names are no longer offered as duplicates to choose, and a chosen file is never treated as a copy of another file.)*
  - **A file that now holds another page.** The choice is given up and the other file with the id takes the page, unless the page is open or busy; then its next save is blocked as "it holds a different page". Opening, reading for AI, search or templates, delete, move and closed-page changes never use a file that holds another page in place of this one.
  - **Noted's own moves carry the choice**, and a move's rollback puts the chosen file back at its own name.
  - **Known gap:** deleting a chosen page that has another copy and then pressing Undo brings it back as an `-undo-` copy beside the other file, not at the chosen file's name. Nothing is overwritten.
- **Rationale:** a sync client briefly holding the chosen file used to move the page, its saves, deletes and moves to the other copy.
- **Alternatives considered:** persisting the choice (0137 keeps it in memory only); treating any read failure as absence (the reported failure).

## 0150 — The MCP server serves a page with more than one copy as Guarded
- **Date:** 2026-11-06
- **Status:** Active (rule decided by the maintainer's PM chat; details decided by the build team); same-id ranking amended by 0223
- **Decision:**
  - **More than one copy.** A page id with more than one page file in the folders and binders Noted lists is Guarded for page AI, whatever its headers say, and so is every page under it. A box code for an AI box on it is refused, and so is a closed-app write to it or under it: "This box's page has more than one copy in Noted's folders, so it can't be read or written until only one is left." Writes while Noted runs go to the app, unchanged.
  - **What counts.** A file that reads as a page counts for its own id. One that can't be parsed counts for the id in its header or its name. One that can't be read at all and carries no id, a folder that can't be listed, or a `settings.json` or `binders.json` that exists but can't be read, makes every page Guarded for that request. A link to Noted's running lock counts for nothing. A folder that is absent counts nothing (known gap: a copy the app chose there is not seen).
  - **A folder listed both as a page folder and as a binder** is counted once, and each page gets the stricter of the two accesses and box-type rules, down to the pages under it.
  - A closed-app write checks every listed folder again under its hold.
- **Rationale:** the app's choice between copies lives only in its memory (0137), so the server could serve the copy the user didn't choose, under that copy's access.
- **Alternatives considered:** the app telling the server its choice over the link (covers only a running app); preferring `<id>.canvas` (the previous behaviour).

## 0151 — Notes are visible in the Files app on iPad
- **Date:** 2026-11-08
- **Status:** Active (decided by the maintainer's PM chat)
- **Decision:**
  - **Keys.** `Info.plist` sets `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` to true. The app's documents folder then shows in the Files app under On My iPad > Noted.
  - **What shows.** Everything under the documents folder: `Noted/pages` (page files, their `<page id>.assets` folders and any temporary or conflict files), `Noted/binders` (the default folder for new binders), `Noted/binders.json`, `Noted/templates` and `Noted/deleted-attachments` (attachments of deleted pages, until the delete can't be undone; left there if the app is killed first or Undo can't restore them). `settings.json`, recovery entries, the recovery lock and the cache are in the support and cache folders and do not show. Sign-in tokens are in the keychain and do not show.
  - **Writable.** Files can also change, move or delete what it shows. The app doesn't watch the folder on a device (0129), so it sees such a change only at its next read, save or launch.
  - **Unchanged.** The sign-in redirect (`CFBundleURLTypes`), the keychain settings and the entitlements.
- **Rationale:** test builds have no other way to get notes off the device.
- **Alternatives considered:** an export command (more to build).

## 0152 — New pages, restores, template pages and copies are published under the folder lock
- **Date:** 2026-11-08
- **Status:** Active (option chosen by the maintainer's PM chat; details decided by the build team; makes 0148's "every page write" true for page files); "Quit" amended by 0155; "A stalled folder" amended by 0157; "A stalled folder" amended by 0186
- **Decision:**
  - **Under the lock.** Each publish of a new page, restored text, a binder-template page, a saved copy and an Undo conflict copy runs with its change-feed event as one job on the folder's lock, and so does the delete in a binder-creation rollback. The can-write check is made again inside the job, so a location that stops being writable during the wait gets nothing.
  - **A stalled folder.** A save that hangs in a folder now also holds up new pages, Undo and moves into that folder until it ends, as it already did for renames and deletes. Other folders and quit aren't held up.
  - **Quit.** A delete rollback waiting on the lock counts as a running Undo, so quit waits for it up to its limit and then asks. An exit copy waiting on the lock is covered the same way.
- **Rationale:** the sync engine relies on a held lock meaning nothing else publishes in that folder.
- **Alternatives considered:** correcting 0148 to leave exclusive publishes outside the lock (the engine couldn't rely on exclusive access); a time limit on the lock (a larger design).

## 0153 — An unusable binder file of a folder listed both ways makes its pages Guarded and locked; the MCP server's stricter rules reach every entry of a page
- **Date:** 2026-11-08
- **Status:** Active (finding accepted by the maintainer's PM chat; details decided by the build team; extends 0150); extended to another binder's file by 0165
- **Decision:**
  - **Box types.** A closed-app write takes the box-type rules of every ancestor in a folder listed both ways, also when the page itself is in another folder, and rechecks those binder files by bytes under its hold.
  - **An unusable binder file.** A binder file that is missing, unreadable, damaged or of a newer format, in a folder also listed as a page folder, makes that folder's pages and everything under them Guarded and locked. A closed-app write to one is refused: "This box's page is in a binder whose file can't be read, so it can't be written until the file is fixed." (log result `binder_unusable`).
  - **Every entry of a file.** Access and locks are reconciled across a file's entries and carried down each tree, repeatedly until nothing changes, so a page's binder entry can't stay more open than its other entry.
  - **Reads by box code** are unchanged: 0111 and 0150 refuse them only for a page with more than one copy.
- **Rationale:** a binder file the server couldn't use dropped its rules, so writes and reads went through that the binder would have refused.
- **Alternatives considered:** refusing only closed writes (reads and listings still served the pages).

## 0154 — OneDrive sync stage 3: a read-only pull on iPad and Android
- **Date:** 2026-11-08
- **Status:** Active (scope decided by the maintainer's PM chat from the approved sync design; details decided by the build team from the reviewed note `2026-11-08-01-sync-stage3`; amends 0064 for this one folder tree); read-only roots per provider amended by 0177; the reach (the hidden Microsoft section of About) amended by 0287; how a local difference is found amended by 0342
- **Decision:**
  - **Where.** Phones and tablets only, behind the hidden Microsoft section of About. A chosen OneDrive folder is copied to `<documents>/Noted/onedrive/<account>/<root item id>/`, listed as a standalone folder, with binders as its immediate subfolders. Its state is in `<support>/onedrive/<account>/<root item id>/`. The top level of OneDrive and a folder that is itself a binder can't be chosen. There is no way yet to choose another folder or stop.
  - **Read-only.** Everything under `<documents>/Noted/onedrive/` is pull-only, computed from the path and not saved: pages list and open, saves, moves, deletes, binder and template changes and conflict-copy merges are refused with "This OneDrive folder is read-only on this device for now.", and reading writes nothing there. Nothing goes back to OneDrive. *(Amended by 0177: `<documents>/Noted/webdav/` is pull-only the same way, with its own provider name in the message.)*
  - **Rounds.** A delta round is folded in full and stored only at its `deltaLink`, then the stored remote tree is compared with the journal by case-folded path, so every poll also retries. Polls: launch, resume, 10 s with a OneDrive page open, 5 minutes otherwise, and *Check now*, foreground only. A folder delta the service refuses falls back to drive-root delta.
  - **Local differences win.** Nothing is replaced or deleted unless the local file equals its last pulled version, checked under the shared folder lock immediately before. A file that differs, or has no pulled version, is left alone and listed.
  - **Deletes.** A remote delete takes effect only if still planned at least 30 seconds later. More than 10 files, more than 20 % of tracked files other than attachments, or a whole binder, asks first: *Remove them here too* or *Keep them here*. A deleted root pauses sync and removes nothing. Attachments are never deleted by a pull.
  - **Moves.** A file with the same item id at a new path is copied, verified, then its old file is removed, with a kept copy in the state folder until a file with its bytes is confirmed. Attachments are copied and their source stays. A binder folder's other files move before its binder file, and a pull-only binder is re-homed when its folder holds no binder file and exactly one new path under the same root holds its id.
  - **Showing changes.** Mobile has no folder watching (0129), so the app reports each round's paths to the notebook, including after a failed round. An open page reloads; a conflict copy is listed as a duplicate.
  - **Remote values are untrusted.** Names that would leave the root are skipped and listed. Paths in the journal are checked when it is read, and an unreadable journal pauses sync and is never overwritten. The token goes only to the Graph origin, and redirects are followed by hand without it.
  - **Folders (amends 0064).** The engine creates a tracked folder below the root and removes one once empty. A working copy removed through Files pauses sync and isn't recreated.
  - **Android** declares `INTERNET` in the release manifest.
- **Rationale:** the first step of mobile sync that shows a PC's notes on a device, without any way to overwrite them.
- **Alternatives considered:** keeping both versions with `-remote-` copies (nothing can merge them while the folder is read-only); deleting attachments with their page (a kept page may still need them, and the engine doesn't parse pages); the design's 30 s poll (a change could take two rounds).

## 0155 — A delete rollback records its pages in recovery before it restores them
- **Date:** 2026-11-09
- **Status:** Active (Codex finding and the recovery choice decided by the maintainer's PM chat; details decided by the build team from the reviewed note `2026-11-09-01-rollback-preserve`; amends 0070 "On quit", 0132 "A delete that fails part way" and 0152 "Quit")
- **Decision:**
  - **Recorded first (amends 0132).** When a delete fails part way, each page it already deleted is written to recovery, in a new entry of its own with no base, before the rollback puts anything back. An older entry of the page is left as it is. If recovery isn't available the page stays in memory only, as before.
  - **Quit waits.** The rollback counts as a running Undo until every page it hasn't put back is in recovery or held with Undo.
  - **Settling.** The rollback's entry is removed only once a read shows the page restored as it was, a published copy holds it, or another readable version of the page is on top of what the rollback put back. Otherwise it stays and replays.
  - **Replay of an entry with no base** into a file that's there is the conflict-copy merge (0053), with no new landed markers and no nested records. Every box of both versions is kept. The deleted version's header isn't kept when a different file is there, and a move of a box both versions hold at the same revision isn't kept.
  - **Quit (amends 0152).** At its time limit, quit asks only about pages that are neither in recovery nor put back; when every page is in recovery it exits without asking.
  - **The quit notice (amends 0070):** "1 page couldn't be saved yet. It is kept safely and will be saved automatically when its folder is available." (plural: "N pages … They are kept … their folder …").
- **Rationale:** a page a rollback held only in memory was lost by a quit after its registration ended, and by any crash or kill during a stalled rollback.
- **Alternatives considered:** holding the page in memory until preserved (lost on a kill); writing entries before every multi-page delete (brings back pages after a crash that followed a successful delete); showing a kept state during the rollback (the outcome message covers it).

## 0156 — Recovered edits overwritten right after landing become a version conflict
- **Date:** 2026-11-09
- **Status:** Active (decided by the maintainer; details decided by the build team from the reviewed note `2026-11-09-01-landed-conflict`; supersedes 0130 "Replay"'s sentences from "Once replay's write has landed…" to "…removes its binder or folder", except for a file that can't be read); "Limits"' landed-text sentence amended by 0158; page-justified retirement amended by 0210; "Limits" amended by 0226 (the landed mark); "A file that's gone" amended by 0235 (AI entries); "Settle, don't retire" amended by 0343 (a version recorded inside another)
- **Decision:**
  - **Settle, don't retire.** After replay's write lands, the page is read back. A recovery entry is deleted only once a read shows every edit it holds is in the file or recorded there as a conflict, or its page is in a published copy.
  - **What is put back.**
    - A box the entry changed that the other writer replaced with an unrelated version: theirs stays displayed and the entry's is recorded as a version conflict.
    - A box the other writer deleted: back, flagged deleted (0020).
    - A box the entry deleted that is back: flagged deleted.
    - Versions recorded in what landed are recorded again without nesting.
    - A conflict the entry settled offline stays settled when the file is put back as the entry's base was. A newer deletion by another writer stands as a flag.
    - Geometry, order and header fields the entry changed are put back as the entry had them, without a record, as the three-way merge does.
  - **A file that can't be read or holds another page:** the edits are published as an `-undo-` copy beside it, and it is listed under "Can't open" naming the copy.
  - **A file that's gone:** the page is written again exclusively.
  - **Not settled yet** (the file stays locked, a write throws, it changes on every try): the entry stays, is listed as waiting rather than failed, and retries without merging again.
  - **Notices.** The one-off notice remains only for an unreadable file and for a foreign node the entry deleted that is back; a recorded conflict is its own indication.
  - **Limits.**
    - A later writer's own position, order or title is replaced with no record, as in any replay merge.
    - The landed text is in memory only, so a restart, or a move of the page, between landing and settling merges again.
    - A box whose content the entry didn't change records no conflict.
    - A box another device merged before saving can show as a conflict, with nothing lost.
    - If the other writer also changed a box the entry settled offline, a settled version shows as a conflict again and a deleted box returns flagged.
- **Rationale:** an entry deleted while its edits were in no file lost them; a conflict keeps both versions and lets the user decide (0120).
- **Alternatives considered:** retiring with a notice (0130; the notice was in memory only); keeping the entry and replaying again (brings back what the other writer deleted, unflagged).

## 0157 — Watcher reads take the folder lock; a stalled folder shows a note; a second New page joins the first
- **Date:** 2026-11-09
- **Status:** Active (the note decided by the maintainer's PM chat; details decided by the build team; amends 0148 "One folder lock" and 0152 "A stalled folder"); "The note" extended by 0159; stamps and a stalled move amended by 0186
- **Decision:**
  - **Reads under the lock (amends 0148).** A folder check's read of a page file runs as a job on that folder's lock, so it never overlaps the notebook's own replace (on Windows an open file can't be renamed). It waits at most 500 ms for its turn, then reads as before; inside a job on that folder it reads directly.
  - **The note (amends 0152).** When New page, Undo of a delete or a move has waited more than 3 seconds for a folder, "Waiting for the folder…" shows at the top of the window until the wait ends. Background work never shows it.
  - **New page.** A New page for a place while one for the same place is pending joins it: one page is made and opened.
- **Rationale:** a stalled folder held these actions with no feedback, and stacked clicks all published when it ended. An unlocked read failed the notebook's own save with a sharing error.
- **Alternatives considered:** retrying the rename (hides the cause); an unbounded wait for the read (a hung folder held every check); a snackbar (it closed other notices, including Undo).

## 0158 — Landed text belongs to one recovery generation
- **Date:** 2026-11-09
- **Status:** Active (the Codex finding and its fix decided by the maintainer's PM chat; details decided by the build team from the reviewed note `2026-11-09-02-rekey-landed`; amends 0156 "Limits"); "Limits" amended by 0226 and 0227
- **Decision:**
  - The settle-without-merging state that 0156 keeps for a landed, unsettled entry moves to another generation only when that generation holds exactly the same page and base: a re-keyed copy written to a fresh slot.
  - A generation that combines entries starts without it and merges again: a move into a location that already holds an entry for the page, or a closed writer folding entries together.
  - The state is pruned to the generations listed, only after a listing that read every entry.
  - **0156's limit, amended:** a restart, a move of the page, or a re-key of its entry (on mobile, or into a combined entry) between landing and settling merges again.
- **Rationale:** a combined entry settled against the text landed for only one of its parts could be deleted while the other part's boxes were in no file.
- **Alternatives considered:** keeping the state when the combined generation is exactly the moved entry (the same rule, stated narrower); a listing failure pruning it too (a briefly unreadable entry would merge again).

## 0159 — The folder-wait note covers every user move and template pages
- **Date:** 2026-11-09
- **Status:** Active (decided by the build team from an accepted Codex finding and the run's task list; extends 0157 "The note")
- **Decision:** A drag before or after a page, Move to folder and a new page from a template count as user actions for 0157's note, like New page, Undo of a delete and the other moves.
- **Rationale:** these paths waited on a stalled folder with no feedback.
- **Alternatives considered:** none.

## 0160 — Picking a box under others; layering commands
- **Date:** 2026-11-09
- **Status:** Active (requested by the maintainer; the Alt+click opener chosen by the maintainer's PM chat; key defaults, details and Box API 0.15 decided by the build team from the reviewed note `2026-11-09-02-box-pick`); a touch hold on empty canvas amended by 0168, that amendment withdrawn by 0170
- **Decision:**
  - **Pick list.** Alt+click (Option+click on macOS) with the Select tool, on a writable page and not on a link, lists every box under the point, topmost first. Each row shows `<Type> · <first words>` (an encrypted box: its type only), with Bring to front and Send to back for that row's box.
    - Hovering or arrowing a row dims the page outside that box and outlines it. A click or Enter selects it. Escape closes the list.
    - On touch, a one-finger hold, opened on release without movement, shows it. A first tap highlights a row and a second selects it. *(Amended by 0170: a hold on empty canvas creates a note, as before 0168; 0168's amendment is withdrawn.)*
    - A hold that turns into a drag stays a drag. A palm, a stylus, a pen stroke or a second finger during the hold opens nothing. A text field's or the note editor's own long-press wins.
    - Ctrl/Cmd+click on a link opens it (0099); Alt+click on a link is a plain click. "On a link" is asked of the topmost box only, through `BoxModule.linkAt` (Box API 0.15, additive).
  - **Layering.** Bring to front, Bring forward, Send backward and Send to back are canvas commands with Undo.
    - Forward and backward move a box past the next box it overlaps.
    - They act on nodes with an id of their own; a node with a positional id isn't restacked.
    - Default keys: Ctrl+Shift+], Ctrl+], Ctrl+[, Ctrl+Shift+[ (Cmd on macOS). They are registry defaults, so they can be made customizable later.
    - They appear on the Draw tab (Tabs) and at the end of the Insert section (Contextual).
  - Z-order is node order in the page file (first is bottom-most), so there is no format change. A reorder merges as any order change (0132, 0134).
  - **A covered selected box** has its outline drawn above the boxes over it.
  - **Not built:** a right-click box menu with these commands. The canvas has no context menu yet; it is left for the maintainer.
  - **Limits:**
    - A box another device adds on top, merged with a local Bring to front, ends under the box brought to front: base `[a,b,c]`, mine `[b,c,a]`, theirs `[a,b,c,x]` gives `[b,c,x,a]`.
    - Keys that need AltGr for `[` `]` don't fire.
    - Where the window manager takes Alt+click (some Linux desktops), the list opens only by touch.
    - A text field's own long-press wins over the hold.
- **Rationale:** a box wholly under another couldn't be reached or brought up.
- **Alternatives considered:** forward and backward by one node (on a sparse page a step usually changes nothing visible); a long-press recognizer on touch (it would take hold-then-drag from the grip).

## 0161 — Baseline scope, 2026-11-14
- **Date:** 2026-11-14
- **Status:** Active (decided by the maintainer). Amends 0078's phase lists, as kept in `CLAUDE.md`; amends 0055's exclusion of table import and 0038's note that other storage locations come in later phases. Its out-of-scope list is amended by 0163, 0269 and 0378; its in-scope list is extended by 0269 and 0271. Import is built in 0191, except Word pages and slides as images.
- **Decision:**
  - **In scope, added:**
    - storage in iCloud Drive, Google Drive and WebDAV alongside OneDrive, for the iPad, Android and browser builds;
    - Google sign-in, for Google Drive only;
    - import: text and markdown files, images, PDF pages as images, a spreadsheet as a table or as an image, a Word document as text or as an image, a slide as an image;
    - export: per box in the formats its module lists, and several boxes together through a print-preview layout;
    - sharing and opening a binder as a plain `.zip` of its folder;
    - the browser version: a static web build, with no server.
  - **Out of scope:** binder passwords and encryption; per-AI rules, tiers and lanes; other integrations, Microsoft sign-in beyond OneDrive sync and Google sign-in beyond Google Drive; Dropbox and other storage providers; conflict copies from providers other than OneDrive; full Word, PowerPoint and Excel boxes; customizable toolbars; reMarkable.
  - Nothing here is built yet.
- **Rationale:** the maintainer's sign-off of the baseline on 2026-11-14.
- **Alternatives considered:** none recorded.

## 0162 — A first load that fails or hangs shows an error screen; system insets on devices
- **Date:** 2026-11-14
- **Status:** Active (decided by the build team, run 2026-11-14-01); amends 0129; the settings hold clarified by 0164
- **Decision:**
  - **Load error.** If the first load throws, or is still running after 30 seconds, the notebook area shows "Noted can't open your notes.", the error text and Retry, instead of a spinner.
    - A load that ends after the 30 seconds clears the screen and opens the page.
    - Retry while that load is still running joins it: the screen says "Still loading." and Retry is off until it ends. A load never runs twice at once.
    - Until a load succeeds: `binders.json` and other settings are not written, AI writes are refused as busy, and OneDrive sync doesn't start. Sync starts when a load succeeds, including after a Retry.
  - **Insets.** On iOS, iPadOS and Android the page, toolbars and sidebar drawer sit inside the system insets (status bar, notch, home indicator). Desktop is unchanged.
  - **Limits:** a load that never ends keeps "Still loading." until the app restarts. The cause of the endless spinner on a fresh Android install was not found (no device); the screen shows its error.
- **Rationale:** a failed launch showed a spinner forever with no way to see why, and top controls sat under the status bar.
- **Alternatives considered:** retrying the load in the background (it would run against a half-built notebook); a second load on Retry while one hangs (two loads would write the same lists).

---

## 0163 — Every in-scope cloud works fully, conflict copies included
- **Date:** 2026-11-14
- **Status:** Active (decided by the maintainer). Amends 0161's out-of-scope list and 0053's "other providers' naming is not handled yet".
- **Decision:**
  - iCloud Drive, Google Drive and WebDAV get the same behaviour as OneDrive, conflict copies included. OneDrive is not a special case.
  - A provider-specific gap is a bug, not a scope question.
  - "Conflict copies from providers other than OneDrive" leaves the out-of-scope list.
  - Nothing is built for it yet; each provider's conflict-copy naming is *unverified* until checked.
- **Rationale:** with these providers in scope (0161), their conflict copies would otherwise appear as stray pages or be left unmerged.
- **Alternatives considered:** keeping other providers' conflict copies out of scope (0161).

## 0164 — The start-up settings hold lasts until the load succeeds
- **Date:** 2026-11-14
- **Status:** Active (decided by the build team, run 2026-11-14-02); clarifies 0162
- **Decision:**
  - The hold on `binders.json` and other settings (0162) stays on until the whole first load has succeeded, including recovery replay and opening the first page, not only until the binder list is read.
  - A settings change made while the hold is on is saved once the load succeeds.
  - **Limits:** app-wide settings (`AppSettings`) are not held: they are written during a pending load as before.
- **Rationale:** the hold was lifted after the list was read, so a load that failed later could still write lists built from a half-loaded notebook (Codex run-diff, 2026-11-14, R-1).
- **Alternatives considered:** dropping a change made during the hold (the user's change would be lost without notice).

## 0165 — Binder files are written from the file on disk; another binder's file is never adopted
- **Date:** 2026-11-14
- **Status:** Active (decided by the build team, run 2026-11-14-02; the MCP server rule approved by the maintainer as an extension of 0153; "stricter" and the reading of 0050 and 0060 settled by the maintainer's PM chat). Brings binder files under 0131; amends 0049 and 0050; extends 0153; held edits amended by 0184; a change that can't be confirmed amended by 0371
- **Decision:**
  - **Writes.** A cover or setting change is recorded as a change to fields, and is applied to the binder file as it is on disk at write time, under the folder lock, through the compare-and-replace primitives (0131). A field the user didn't touch is never written, so another device's change to it is kept.
    - A change to AI access or a box type never loosens what the file on disk holds: if the file is stricter than the value this device changed from, the file's value is kept and a notice says so.
    - A setting the file refuses (gone, unreadable, read-only, another binder) is dropped with a notice. Cover text is kept as "Not saved yet · Discard" and retried until it lands or the user discards it; quit and Remove binder ask before losing it.
    - Temporary files are removed only after their change landed or was dropped, and only while the same binder's file is present and readable at the moment of the delete. Anything else is kept and listed. A temporary file that was put back is removed only through its row's Delete.
  - **Missing file.** A binder file that is missing (with no aside of it being replaced) makes the binder unavailable at once, after the open page's unsaved edits are kept in recovery; nothing is written to the folder first (amended by 0184). While its folder is there, the sidebar says "Binder file is missing" instead of "On another device". When the same binder's file comes back, the binder reopens and the page that was open is opened again.
  - **Copies of the binder file.** Every other `noted-binder*` file in the folder (temporaries, asides, conflict copies, sync-client copies) is listed, never deleted automatically, and kept up to date as files arrive or go. Each row offers Delete; while the binder file is missing, a copy of this binder also offers Put back. Neither is offered in a pull-only folder (0154). Put back publishes a private copy of the verified bytes and then removes the restored copy only if it is unchanged and the binder file still holds exactly the restored bytes.
  - **Another binder's file.** A folder whose binder file has another id than `binders.json` records is listed read-only and locked for AI, with "This folder now holds another binder" and **Use this binder**. Nothing is written there until the user chooses it. A folder with no recorded id adopts what it holds, as before. A file of another binder brings the folder back read-only and locked for AI until the user chooses Use this binder, at launch too (the maintainer's wording, 2026-11-15; amended by 0184).
  - **Held edits** (amended by 0184). When a binder folder is seen to hold another binder's file, a damaged binder file or no binder file, it becomes read-only before anything is written, and the open page's unsaved edits go to recovery. They are saved when the user chooses Use this binder or the binder's own file is readable again. Every write or delete in a binder folder checks its binder file when its turn at the folder comes.
  - **MCP server.** A binder file of another binder than `binders.json` records is unusable, as a missing or damaged one is under 0153, at load and at the recheck before a write.
  - **Limits:** a cover change still pending is lost if the app is killed (there is no recovery entry for binder files). Older builds write binder files from their cache and are not detected. A binder file that keeps changing can leave up to five temporary files, listed until the change lands or is discarded.
- **Rationale:** binder files were written from a cached copy, so another device's change was overwritten; a refused write left the screen showing a value that wasn't saved; and another binder's file at the same path was adopted, taking its AI access (Codex data-integrity review, 2026-11-04, R-2).
- **Alternatives considered:** keeping a copy of an unsaved cover change in the recovery store (a new file kind); adopting another binder's file at once (it would change AI access without the user).

## 0166 — Box types a page disallows are never decoded in merges, edits or undo
- **Date:** 2026-11-14
- **Status:** Active (decided by the build team, run 2026-11-14-02); amends 0111 and 0121; Delete of a disallowed box added in run 2026-11-15-01; amended by 0173 (its menu) and 0174 (its panel line); MCP merge requests: 0213; attachment conversion amended by 0222; refined by 0250; amended by 0371
- **Decision:**
  - A box type disallowed on the page, as this device knows it or in the header of any version a merge reads, is merged as a switched-off module's box (0035): it is never decoded. When both sides changed the box, this device's version is kept and the other is recorded in its conflicts. This holds for sync merges, conflict copies, recovery replay and its preview, and AI merge requests.
  - The canvas never decodes such a box: it shows its saved read-only display, and edits, the pen and the eraser leave it unchanged.
  - Undo and Redo stop at a step that would change the content of such a box, and stay unavailable until the type is allowed again; the step is kept.
  - Deleting such a box, and undoing an add, a delete or a replacement of it, moves its record unchanged and stays available.
  - An AI merge request about such a box is refused, also when the type is disallowed while the request is being built or answered.
  - Code: `CanvasController.disallowedTypes`, pushed by the notebook only.
  - A disallowed box can be selected for Delete only (run 2026-11-15-01): it can't be edited, moved, resized or restacked, and Undo of the Delete restores its record unchanged. Its menu offers Delete as its only change, plus Boxes here…, which only selects (0168). *(Amended by 0173: its menu is a single Delete box row, with no heading and no Pick overlapping box…, also in radial mode.)* *(Amended by 0174: its Details panel is a "Box" header with Delete box only, with no type data and no layering rows.)*
  - **Limits:** a disallowed drawing box shows an empty frame, since drawing boxes have no image snapshot yet (open item).
- **Rationale:** merges, the AI gate and undo decoded a disallowed box through its live module, which could rewrite its data (Codex invariants review, 2026-11-04, R-2; invariant 2).
- **Alternatives considered:** dropping a blocked undo step (Undo would skip to older steps); blocking every undo step on such a box (Undo of a Delete would be lost).

## 0167 — Desktop shell: Light for new profiles, Precision, the menu bar and the contextual panel
- **Date:** 2026-11-15
- **Status:** Active (the maintainer's brief of 2026-11-15; the details decided by the build team (PM), run 2026-11-15-01); amends 0058's default theme and 0071's idle box frames in Precision; amended by 0170, 0174, 0176 and 0181; colour values amended by 0359
- **Decision:**
  - **Default theme:** a new profile, one with neither `settings.json` nor `binders.json`, starts in Light and saves `{"format":1,"theme":"light"}` once. An existing `settings.json` is never written at launch; saved choices, Follow system included, are kept. A profile with `binders.json` but no `settings.json` uses Follow system, as before. A damaged settings file still reads as the defaults of 0058. *(Amended by 0170: a profile with page or binder data in the default pages folder or the built-in binders folder also uses Follow system, and nothing is written; a link there counts as data, as does a folder that can't be listed.)*
  - **Precision:** the dark theme is named Precision. It covers the window, menus, canvas and panel. Its stored value stays `dark`, so saved settings and pages are unchanged. Idle box frames use the new `box-frame` token: 3:1 in Precision; in Light it equals `border-box`, as before (0071). *(Amended by 0170: idle box frames use `border-box` in both themes; the `box-frame` token is retired.)*
  - **Branding:** a compact blue N from the checked-in icon, snapped to device pixels, with a Noted wordmark that is hidden below 600 px. The app icon is unchanged. *(Amended by 0170: the N is the compact path, `M110 330 V74 L270 298 V50` with stroke 56, filled with the master gradient from the `brand-blue-start` and `brand-blue-end` tokens, with no lightness lift.)* *(Amended by 0181: on Windows the brand is in the custom title bar, not the menu bar, and the native caption is gone; elsewhere it stays in the menu bar.)*
  - **Menu bar:** File, Edit, View and Help, built from the command registry with its live enabled state and current shortcuts. Only commands with handlers appear. Help holds Keyboard shortcuts, and About in builds that have it. On Windows and Linux, F10, a lone Alt and Alt+letter enter the bar; on macOS it is pointer-only for now. A chosen item revalidates its target (the page, the cover, the command) before it runs. While the bar or one of its menus has focus, a note being edited keeps its editor and selection. *(Amended by 0170: 36 px high including its bottom rule; items in the maintainer's spec order, with the items the spec doesn't list after them; View › Theme is Appearance, after Toolbar; Paste is labelled `Paste`.)* *(Amended by 0176: the Details toggle is a button at the right end of the bar, bound to the same state as View › Details.)*
  - **Contextual panel:** right of the canvas, inline from 1200 px wide and a dismissible overlay below that; its open state is per session. It shows page controls with no box selected and a box's properties and actions with one. The canvas selects one box at a time, so there is no several-box state *(amended by 0180: a Ctrl+Shift multi-selection has its own state)*. *(Amended by 0170: the panel is named Details, 288 px wide, inline from 1120 px, with a 16% scrim (`overlay-scrim`) when it overlays.)* *(Amended by 0174: its content is the §5 states of the maintainer's UI spec: a 48 px header with a Close ×, no zoom, Find, issues or Binder settings rows, Arrange and Delete disabled while a note is edited, and a read-only state.)*
  - Undo and Redo also take Cmd+Z, Cmd+Shift+Z and Cmd+Y on macOS.
- **Rationale:** the maintainer's desktop UI brief. Writing the theme only for a new profile keeps every existing device as it was.
- **Alternatives considered:** Flutter's `MenuBar` widget (it can't take keyboard focus with no menu open, so F10 couldn't focus File); saving the panel's state in `settings.json` (a settings format addition the brief didn't ask for).

## 0168 — Canvas context menus; a touch hold on empty canvas opens the canvas menu
- **Date:** 2026-11-15
- **Status:** Active (the menus are the maintainer's, from the UI brief of 2026-11-15; the details, the radial setting lasting for the session and the touch rule decided by the build team (PM), run 2026-11-15-01, from the reviewed note `2026-11-15-01-context-menus`); amends 0160's touch behaviour on empty canvas; the radial choice's duration superseded by 0169; amended by 0170 (the touch rule, "Boxes here…", the radial control), 0173 (the entries, selection on activation, read-only), 0175 (the ring) and 0179 (module inserts at the point)
- **Decision:**
  - **Targets.** A right-click, the Menu key or Shift+F10 opens a menu for what is under the point: the topmost box, or empty canvas. The target is recorded when the menu opens and checked again before the chosen entry runs; if the page, the controller, the box or its type changed, nothing runs, and a registry entry runs only while that box is still selected. A change in whether the page can be edited closes an open menu.
    - **A box:** Bring to front, Bring forward, Send backward, Send to back, Boxes here… (the pick list of 0160) and Delete box. On a writable page the box is selected first. A box type the page disallows gets Delete as its only change, under the heading "Not allowed on this page" (0166); Boxes here… stays, since it only selects. *(Amended by 0173: opening a menu selects nothing; choosing an entry selects the box, rechecks the command, then runs it, and a refused entry puts the old selection back. A disallowed box gets one row, Delete box, with no heading and no Boxes here….)* For an unsupported or foreign node, Delete is off. *(Amended by 0170: "Boxes here…" is labelled "Pick overlapping box…".)*
    - **Empty canvas:** New note here, Paste image or file at the point, and the module inserts (image, file, AI box) where their module is on. Placeholder commands are left out. *(Amended by 0170: Paste is labelled `Paste`.)* *(Amended by 0173: Select and type, Pen, Eraser | Insert image, Insert file, Paste | Find on page, Fit all; no New note here and no AI box.)*
    - On a read-only page the same entries show, the edit entries off. *(Amended by 0173: either target lists only Find on page and Fit all.)*
  - Every entry is a command from the registry (0067) or made for that menu, with its live enabled state and current shortcut. Keys inside an open menu reach no canvas or app command. Choosing an entry closes the menu, puts focus back where it was, and runs the command after the frame. A note being edited keeps its editor and selection while a menu is open (0167).
  - **Paste at a point** keeps its page: each file is stored in the page's own attachments folder, and the paste stops before the next box (or before the first, if this happens while the clipboard is read) if the page, its store or its writability changed, or its type became disallowed, and says "The paste stopped; nothing was added to another page." Files already stored for boxes not inserted stay, unreferenced, in that folder.
  - **Radial presentation:** an opt-in ring of the same commands (six slots, a More route to the list), chosen under View › Context menu or the gear menu. The choice lasts for the session only; it is not saved in `settings.json` until the maintainer decides it should be. *(Superseded by 0169: the choice is saved. Amended by 0170: the gear menu has one checkable item, Radial context menu; View › Context menu stays. Amended by 0175: the ring has fixed slots at radius 118 round a Cancel button, Delete is reached through More, and a disallowed box or a read-only page always gets the list.)*
  - **Touch.** A one-finger hold on empty canvas, by 0160's rules for a hold, opens the canvas menu instead of creating a note; a tap still creates one. A hold on a box opens the pick list as before, and each of its rows has a More button that opens that box's menu. This meets 0129's touch requirement for these menus. *(Amended by 0170: a hold on empty canvas opens no menu and creates a note, as before; box menus stay reachable through the pick list's More.)*
  - Code (the module-facing change this once ruled out was made by 0179): `CanvasTargetGuard`, `CanvasController.canDelete`, `PageCanvas.contextMenuStyle`, `PageCanvasState.contextMenuOpen` and `pasteFilesAt` (host-only, additive). No format or module-facing change.
- **Rationale:** the maintainer's desktop UI brief asked for distinct box and canvas menus, revalidated before any change, with an opt-in radial view. Checking the target again closes the window in which a menu could act on another page or box.
- **Alternatives considered:** a hold on empty canvas creating a note as before (no touch route to the canvas menu); saving the radial choice (a settings addition the maintainer hasn't decided); placing module inserts at the point *(built by 0179 as the additive `CommandHost.invocation`, Box API 0.16; `viewCentre` keeps its meaning)*.

## 0169 — The radial context-menu choice is saved in settings.json
- **Date:** 2026-11-15
- **Status:** Active (the maintainer, answer to context menus Q1 of 2026-11-15; built by the build team, run 2026-11-15-02); supersedes 0168's session-only radial choice
- **Decision:** the choice between the list and the radial context menu is saved per device as an optional `"contextMenu"` key in `settings.json` (0058): `"list"` or `"radial"`, written as these explicit strings. A missing, unknown or non-string value reads as the list and is kept as it is; reading never writes. Choosing a style under View › Context menu or the gear menu writes it at once through the existing settings path, and a restart restores it.
- **Rationale:** the maintainer asked for the choice to survive restarts. `settings.json` already keeps unknown keys, so older builds keep the key and ignore it.
- **Alternatives considered:** keeping it for the session only (0168); a separate settings file.

## 0170 — UI spec follow-up, step 1: tokens, sizes, menu order, box outlines, touch hold, profile check
- **Date:** 2026-11-15
- **Status:** Active (the maintainer's UI spec and answers (a), (b) and (c) of 2026-11-15; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0058, 0071, 0129, 0160, 0167 and 0168; the values of `outline-control` and the menu bar's height amended by 0359
- **Decision:**
  - **Tokens:** `outline-control` (`#717B89` light, `#85909E` Precision; 3:1 on surface, `bg-app` and `bg-canvas`), `overlay-scrim` (`#00000029`), `brand-blue-start` (`#2F86C8`), `brand-blue-end` (`#0D4A78`) and `menu-shadow-color`. The `box-frame` token is retired: idle box frames use `border-box` in both themes. The generator reads an 8-digit hex colour as CSS `#rrggbbaa`.
  - **Sizes** (tokens, in `DesignMetrics` and `NotedMetrics`): `title-bar-height` 40, `menu-bar-height` 36 (its bottom rule included), `details-width` 288, `details-header-height` 48, `details-breakpoint` 1120, `context-ring-radius` 118, `compact-tree-width` 220, `status-height` 34. The contextual panel is named Details: 288 px wide, inline from 1120 px, and a 16% scrim over the canvas when it overlays.
  - **Brand:** the compact N, `M110 330 V74 L270 298 V50` with stroke 56 on a 380 px view box, filled with the master gradient from the two brand tokens, with no lightness lift.
  - **Selection:** a selected Note has a 2 px `accent` border plus the 3 px halo; a selected Drawing has a 2 px dashed `accent` outline, dash 6 and gap 4.
  - **Menus:** menu-bar items follow the spec's order and separators; the items the spec doesn't list stay after them (File › Page and Binder, Edit's arrange items, View › Page background, Show page issues, Details, Context menu, Help). View › Theme is Appearance, after Toolbar. `canvas.paste` is labelled Paste. "Boxes here…" is "Pick overlapping box…". The gear menu has one checkable item, Radial context menu, in place of the List and Radial pair; the choice stays saved as `contextMenu`.
  - **Touch:** a one-finger hold on empty canvas opens no menu and creates a note as before 0168. A box's menu is reached through the pick list's More.
  - **New-profile theme:** a profile with neither `settings.json` nor `binders.json` starts in Light only if the default pages folder and the built-in binders folder hold no page or binder data. Each folder is listed once, one level, without following links. A page file (pages folder), a link, or a direct subfolder holding `noted-binder.json` counts as data. A missing folder is no evidence; a folder that can't be listed counts as data. With data, the theme is Follow system and nothing is written.
- **Rationale:** the maintainer's UI spec governs the desktop UI. Reading the profile's data before choosing a default avoids changing the look for someone who already has notes.
- **Alternatives considered:** keeping `box-frame` for Precision (the maintainer chose `border-box`); keeping the touch hold menu (the maintainer chose the earlier behaviour); checking only `settings.json` and `binders.json` for an existing profile.

## 0171 — Conflict-copy names for every in-scope cloud
- **Date:** 2026-11-15
- **Status:** Active (the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-01-cloud-parity` §5, under 0163); amends 0053, 0137 and 0149; the merged header's AI access amended by 0183; a chosen copy-shaped file amended by 0215
- **Decision:**
  - **Names (amends 0053).** A file is also a conflict copy of `<stem>.canvas` (same folder, same page id) when its name adds, before `.canvas`: ` (<n>)` (Drive for desktop), ` (conflicted copy [<words> ]<yyyy-mm-dd> <hhmmss>)` (Nextcloud), `_conflict-<yyyymmdd>-<hhmmss>` (older ownCloud), ` <n>` (Finder-style), or the existing `-<alphanumerics, _ and ->` suffix (OneDrive and Noted's own). These names are *unverified*. Every combination of trailing suffixes is a candidate, shortest stem first, so `<id>-HOST (1).canvas` still finds `<id>.canvas` when `<id>-HOST.canvas` is missing. The table is in `noted_core` `format/conflict_names.dart`, re-exported by `merge/conflict_copy.dart`.
  - **A chosen file is never a copy (amends 0137, 0149).** A file chosen for its page is excluded from copies. When a copy's candidates include the chosen file with the same id, that file is the original, ahead of a shorter stem: `<id> 2 (1).canvas` merges into a chosen `<id> 2.canvas`, not `<id>.canvas`. The watcher and merge paths pass the chosen file to `PageStore.findConflictOriginal` as an optional preferred path. The choice lives for the session only (0137): after a restart a same-id `<id> 2.canvas` or `<id> (1).canvas` next to its original is merged into it and the original's header (title, background) wins, as hyphen names already did; its AI access is the stricter of the two (amended by 0183).
  - **Behaviour change (amends 0137, 0149).** A same-id `<id> 2.canvas` or `<id> (1).canvas` next to a listed original is merged (0053), not listed as a duplicate to choose. Opening it from a file association merges it as a copy instead of adopting it. Such names are no longer offered when a duplicate is chosen. Every version is kept.
  - **Known limits.** Template folders are not handled: a provider's copy of a `.notedtemplate` shows as another template and nothing is merged or deleted. The MCP server keeps its own `nameIds`; a copy that parses counts for its page id, one that reads but doesn't parse for its header id, and one that can't be read and has an unrecognised name makes every id ambiguous, so it only refuses more, never less (0150). Attachments named like a provider copy are ignored (0133).
- **Rationale:** 0163 requires every in-scope cloud to merge conflict copies as OneDrive's are. The providers' naming differs, and the original must stay the file the user chose.
- **Alternatives considered:** a per-provider detector (more code, the same candidate set); excluding chosen files only in the scan (the watcher would still merge into the wrong file); changing the MCP server's `nameIds` now (parked with iCloud).

## 0172 — Kept files land and templates are deleted only through the checked primitives
- **Date:** 2026-11-15
- **Status:** Active (the build team (PM), run 2026-11-15-02, task 6 parts 1 to 3, from the reviewed note `2026-11-15-02-checked-deletes`, revision 3.1; Codex area-invariants R-1 part 4 is decided by 0185); amends 0127 "Recovery", 0131 and 0132; amended by 0185; landing kept files amended by 0206; template rollback amended by 0210; the landing temporary file amended by 0307; the notices of files that stay amended by 0358
- **Decision:**
  - **Landing kept attachments.** A kept file named by its hash is first checked against its own name (a source that doesn't hold it stays), then copied with the attachment copy's per-file path: a target that doesn't hold the hash is set aside as `<name>.damaged-<12 hex>`, the verified copy is published exclusively, a target that is still changing stays and the kept source stays too, and a different file at the name is reported. The damaged copy is posted as a notice, as in a move. Nothing is replaced or deleted by path. A kept file with another name is unchanged: it is published exclusively and never replaced.
  - **Template ids are plain names.** A template file whose `templateId` is not one plain name (letters, digits, `_` and `-`; no separator, no `.` or `..`) is listed as unreadable, and `<id>.assets` and a page's folder in it are used only when each name is plain and the path resolves inside the templates folder, so an id read from a file is never a path.
  - **Template files.** `TemplateStore.delete(path, ContentIdentity)` deletes through `deleteFileIfMatches` with the identity of the bytes the listing read (`ReadableTemplate.identity`); a template that changed since it was listed is not deleted and its assets are left alone. `TemplateStore.scan(sweep:)` puts back the `.cas-old` and `.cas-verified` leftover of a crashed delete only when asked; the notebook asks only where it may write (not in a pull-only, locked or replaced binder, and not while sweeps are off). Without it a leftover is listed as unreadable. A listed template also carries the id recorded for its binder, and a delete is refused when the folder holds another binder by then.
  - **Template assets.** After the file is gone, `<template id>.assets` is cleaned: leftovers of stopped writes are judged as attachments, each file named by its hash that still holds it goes through `deleteFileIfMatches`, anything else (another name, damaged, still changing, changed) stays, and emptied folders are removed bottom-up without recursion. The assets stay whenever a copy of the template might still need them: another readable template with the id, any unreadable template file, a set-aside leftover, or another file named from the id. A file at the deleted path counts too (a copy synced back under that name is a survivor), and so does any template file whose size or modified time changed since the first check, or that can no longer be read (another template replaced by a copy of this one). This is checked after the delete and again before each file delete. What was kept is said in a notice.
  - **One chain and a binder gate.** Listing templates, deleting one, Save as template into a binder and reading a template's assets for a new page run one after another. Before each write in a binder's `templates/` folder (the sweep, the file delete, the assets sweep and deletes, each folder removal, the Save as template file and its assets) the binder must still be the one the operation started with (same section and recorded id), available, unlocked and not pull-only; otherwise nothing more is written and the user is told. Reading the assets for a new page from a binder that changed doesn't sweep. A binder that stops passing the gate after the template file is gone leaves its files and says so ("The template was deleted; the binder changed, so any files that are left were kept.", since 0358) instead of refusing, so the picker drops the template. A replacement inside one step's own awaits remains possible (rare); a delete is still content-checked.
  - **`PageStore.delete` is removed.** It had no production caller; the app deletes through `deleteIfUnchanged`. A test lists every delete and rename by path in the app and packages, so a new one has to be checked or named with its reason.
  - **The MCP server's aside** (Codex area-invariants R-1): decided by 0185.
  - **Known limits.** `PageStore.save` and `TemplateStore.save` still rename over an existing file unchecked (no production caller for the first; the second checks for the name first). The landing temp of a non-hash kept file has a fixed name (until 0307, which gives it a random one); a stale one of an earlier version at a hash name is removed only through `deleteFileIfMatches`.
- **Rationale:** Removing a file by path is a check followed by a delete: a sync client's newer version, another device's edit or a damaged file that 0132 says to keep can be at that name by then. Landing and template deletes were the last app paths doing it.
- **Alternatives considered:** deleting the assets folder recursively as before (loses files a surviving copy needs); sweeping on every listing (writes into read-only or replaced folders); leaving a stale landing target's replacement to a rename (Dart's `rename` removes whatever is at the new path).

## 0173 — UI spec follow-up, step 3: canvas and box menus
- **Date:** 2026-11-15
- **Status:** Active (the maintainer's UI spec of 2026-11-15; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0166 and 0168; amended by 0175 (the list's focus style, margin and hints)
- **Decision:**
  - **Empty canvas:** Select and type (`canvas.select`), Pen, Eraser | Insert image, Insert file, Paste (`canvas.paste` at the point) | Find on page, Fit all. There is no New note here and no AI box. Select and type chooses the tool and creates nothing; the next normal click makes a note. A module command that isn't registered is left out; a registered one that is unavailable is disabled.
  - **Conventional list:** 248 px wide, 4 px inset, 32 px rows, `radius-lg`, no icons, 8 px margin to the canvas edge, scrolling with the focused row kept in view. *(Amended by 0175: the margin and the flip use the canvas rect, the focused row is accent-soft with accent bold text, and rows show no shortcut hints.)* The box list groups the four arrange rows, Pick overlapping box…, Delete box.
  - **Selection:** opening a menu selects and deselects nothing. A box entry is on when `canRestack(target, …)` or `canDelete(target)` allows it, not by the selection. Choosing one checks page, controller and registry, selects the target, looks up the live command and checks it is enabled, then runs it after the frame. If any check fails nothing runs and the selection is put back to what it was at open, if that box still exists. Cancel (Escape, click-away, a close signal) leaves the selection alone. Point commands select nothing.
  - **A note being edited** keeps its editor, selection and focus while any menu is open, for any target, and after a cancel or a refused entry. It leaves editing only when an entry for another box runs (0092).
  - **Disallowed box:** its menu is one row, Delete box, with no heading, in the list even when Radial is chosen. If it can't be deleted, no menu opens.
  - **Read-only page:** either target lists Find on page and Fit all only. A menu with nothing enabled on an empty target opens nothing.
  - **Pick overlapping box…:** the point command has the id `canvas.pickOverlappingBox`, stays unregistered, has no shortcut, and is enabled only on a writable page with the Select tool active, no link under the point and at least two boxes there.
  - Host-only (`noted_canvas`); no Box API, format or module change.
- **Rationale:** the maintainer's UI spec (§6): a menu must not change what is selected until an entry is chosen, and the lists are the ordered, icon-free ones of the spec.
- **Alternatives considered:** keeping New note here (the spec omits it); selecting on open (a cancelled menu would still change the panel and the selection).

## 0174 — UI spec follow-up, step 2: the Details panel
- **Date:** 2026-11-15
- **Status:** Active (the maintainer's UI spec of 2026-11-15; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0167 and 0166
- **Decision:**
  - **Frame:** the Details panel has a 48 px header with the state's title and a Close × (a 36 px target at the trailing edge, in the docked panel and the overlay), a 1 px rule below, and a body with 16 px padding that scrolls on its own. Actions are 32 px high in 36 px rows, outlined with `outline-control`, with the 2 px accent ring on focus. Closing the docked panel returns the focus to where it was, or to the canvas.
  - **Page** (nothing selected), header Page: the title, the binder name if any, a PAGE BACKGROUND dropdown (one button showing the checked choice, opening a menu of Plain, Dots, Graph and Ruled, each its `canvas.pageBackground.<b>` command), Page settings… and Fit all. The zoom, Find, Show page issues and Binder settings… rows are no longer in the panel; they stay in the menu bar and toolbar.
  - **One box**, header "Note box", "Drawing box" or "<Type> box": an ARRANGE 2×2 grid (Bring to front, Bring forward / Send to back, Send backward), each cell enabled by `canRestack`; a separator; Delete box. Arrange and Delete are disabled while a note's editor owns the focus.
  - **Disallowed box** on a writable page, header Box: Delete box only, with no type data (0166).
  - **Read-only page**, header Page: the title, the binder name, a read-only card (`conflict-soft`, with the same reason as the page's banner), Find on page and Fit all. No mutating control is shown at all. This applies whatever is selected.
  - **Several boxes:** not built yet; the canvas has single selection. *(Built by 0180: header "N boxes selected", the types, Clear selection.)*
- **Rationale:** the maintainer's UI spec, §5.
- **Alternatives considered:** keeping the zoom, Find and settings rows in the panel (the spec moved them); showing disabled mutating rows on a read-only page (the spec shows none).

## 0175 — UI spec follow-up, step 4: the radial ring
- **Date:** 2026-11-15
- **Status:** Active (the maintainer's UI spec of 2026-11-15; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0168 and 0173
- **Decision:**
  - **Ring:** six fixed slots clockwise from 12 o'clock, 60° apart, at `context-ring-radius` (118) from the centre. A slot is 132×32 in a 132×40 target, `surface` with a 1 px `outline-control` border, `radius-md`, no icon, text left-aligned with a 10 px inset; the pick slot reads "Pick overlapping" and keeps the full accessible name "Pick overlapping box…". The measured radius, the gaps between slots, the heading and the 6 px dot at the click are gone.
  - **Cancel** (68×36) is the centre and has the initial focus. An active or focused slot has accent text, an `accent-soft` fill and a 2 px accent outline (the outline for the keyboard only). A slot whose command is unavailable is dimmed (`text-disabled`) and stays in place; a command that isn't registered leaves its slot blank.
  - **Entries.** Empty canvas: Select and type, Pen, Insert image, Paste, Find on page, More…. Box: Bring to front, Bring forward, Send backward, Send to back, Pick overlapping box…, More…. Delete is only in More's list.
  - **Keys.** Right and Down go clockwise, Left and Up back, round the slots; from Cancel, clockwise starts at the top and back at the last enabled slot. Tab and Shift+Tab have Cancel in the cycle. Enter on Cancel closes. Escape from the list that More opened returns to More on the ring; Escape on the ring closes it.
  - **Fit.** The main menu is 380×284. Its centre is the click point clamped to the canvas rect inset 8 plus half those bounds; if the rect is too small the list opens. The world target doesn't move.
  - **List.** A disallowed box and a read-only page always open the conventional list (Delete only; Find on page and Fit all), in radial mode too. The list's 8 px margin and its flip use the canvas rect, not the window. The focused row is `accent-soft` with accent bold text and, from the keyboard, a 2 px outline. Rows show no shortcut hints (the spec's list mockups have none; the menu bar keeps them).
  - Host-only (`noted_canvas`); no Box API, format or module change.
- **Rationale:** the maintainer's UI spec (§6) fixes the ring's geometry so slots never move with what is available, and keeps the conventional list for cases the ring can't serve.
- **Alternatives considered:** keeping the measured radius (slots moved with label width); Delete in the ring (the spec puts it behind More); a compacting ring (the spec forbids moving slots).

## 0176 — UI spec follow-up, step 5: toolbar, title and status strip
- **Date:** 2026-11-15
- **Status:** Active (the maintainer's UI spec of 2026-11-15; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0084 and 0167
- **Decision:**
  - **Vertical order, desktop shell:** the menu bar; under it, the tree on the left at full height and, to its right, the toolbar from the tree to the window edge, above both canvas and Details; then the canvas column with the status strip under it, and Details at its right, which runs from the toolbar to the window bottom. This is the shell of `!isMobilePlatform` windows that are not narrow (`isNarrowLayout`).
  - **Title in the canvas:** a header band on `bg-canvas` at the top of the canvas column, left of Details, holds the breadcrumb ("Binder / Page", or "Pages / Page" for a standalone page; `small`, `text-muted`, plain text) at a 32 px left and 16 px top inset, then the page title field (`page-title`), still editable and renaming as before. The save-trouble bar and the read-only banner are full-width bands of the canvas column under the title. The old title row and its page-settings button are gone there; Page settings stays in Details and File › Page.
  - **Status strip:** 34 px high under the canvas column only (Details runs beside it), `surface` with a top `border`, `small` text at a 16 px inset. It shows only state the notebook already has: a short save-trouble line, else "Read-only: <reason>", else nothing. There is no "saved" state (D6).
  - **Details toggle:** a text-only button, "Details", at the right end of the menu bar, 16 px from the window edge, bound to the same state as View › Details: `surface` when closed, `accent-soft` when open, outlined with `outline-control`. It is hidden below 600 px (the width at which the wordmark hides), where the bar has no room; View › Details remains.
  - **Drops:** files dropped on the canvas viewport make boxes; drops on the toolbar, header, strip or Details do not.
  - **Mobile and narrow desktop windows** keep the header row unchanged: the drawer button, the title field and the page-settings button, with the banners above the canvas. They have no breadcrumb or status strip.
  - Host-only: `PageCanvas.header` and `PageCanvas.footer` (`noted_canvas`); no Box API, format or module change.
- **Rationale:** the maintainer's UI spec (§1): chrome rows above the canvas, the title as page content, and a reserved status row.
- **Alternatives considered:** a "Page saved" label (the notebook has no signal to back it); showing the new layout on mobile (it has no menu bar or Details, so the header row is its only route to the tree and Page settings).

## 0177 — WebDAV pull on iPad and Android
- **Date:** 2026-11-16
- **Status:** Active (the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-01-cloud-parity` §4.3 and §11 step 4, under 0163; amends 0147 and 0154); the reach amended by 0287: the WebDAV section shows in About at once, and the OneDrive section is in Accounts; how a local difference is found amended by 0342
- **Decision:**
  - **Where and what.** Phones and tablets only, in About beside the OneDrive section. About is offered whenever the WebDAV controller exists, with or without a Microsoft account; the WebDAV section shows at once when Microsoft is absent, and after the same five-tap reveal as the OneDrive section when it is present. One WebDAV folder, read-only, pulled by the engine of 0154 through a WebDAV driver. WebDAV writes are not built. On desktop the provider's own client folder or a mounted share is a local folder, and 0171 handles its copies.
  - **Connect.**
    - The user gives an `https` address, a user name and an app password. `http` is refused, loopback included; only tests reach a local server. An address holding a user name is refused.
    - `OPTIONS` must list class `1` in `DAV:`, the address must be a collection, and the password must be accepted. The folder is then chosen as for OneDrive (the top level of the address can't be chosen; a folder that is itself a binder can't be chosen).
    - A first full walk of the chosen folder must give every file a `getetag`; otherwise "This server doesn't report file versions." and nothing is saved.
    - A self-signed or otherwise untrusted certificate is refused ("The server's certificate is not trusted."), never skipped.
  - **Saved.**
    - The password is in the keychain or keystore (`SecureTokenStore`). The address, user name, id kind, root id and shown path are in `connection.json` in the state folder, written (atomically) after the password and never holding it.
    - The working copy is `<documents>/Noted/webdav/<account key>/<root key>/` and the state is `<support>/webdav/<account key>/<root key>/`. The account key is the SHA-256 of the origin and user name, the root key of the normalised folder address.
    - One connection at a time. *Disconnect* deletes the password and `connection.json`; the working copy and sync record stay and nothing on the server is touched. A missing password, or a `connection.json` that can't be read, isn't `https`, or isn't where its own keys put it, pauses the sync and is never overwritten.
  - **Read-only (amends 0154).** Everything under `<documents>/Noted/webdav/` is pull-only like OneDrive's, with "This WebDAV folder is read-only on this device for now."; the message names the provider that owns the root. A user's own binder or folder named `webdav` directly under `<documents>/Noted/` falls inside that root and becomes pull-only; renaming or moving it lifts that. Polls, the guard (its question says "WebDAV says …"), showing changes and the 10 s and 5 minute intervals are 0154's, shared with OneDrive through one controller base.
  - **Ids.** An item's id is `DAV:resource-id` if the server gives it for every item and no two share one, else Nextcloud's `oc:fileid` on the same terms, else the path below the root. The kind is fixed at connect. A later round in which an item lacks it is incomplete. Paths are built from the raw `href` split on `/`, each segment decoded on its own; a segment holding `/` or an unusable name is skipped and listed.
  - **Path ids.**
    - A remote move arrives as a delete plus a new file, which 0154's 30 s delay and guard handle.
    - When the new name is unusable (so skipped), the vanished entry of the same kind in the same parent is held back with its whole subtree: a folder for a folder, a file for a file of the same size whose name the mirror would keep (a page, a binder file, or any name in a templates or attachments folder). It stays, and is listed "Removed or renamed on WebDAV; kept here while "<name>" is there, which can't be used", until the unusable item is gone or the vanished one is back.
    - Any other unusable name holds nothing back.
  - **Versions and rounds.** The version is `getetag`, stored in the journal's `c` field; comparisons ignore a leading `W/`, which is enough to see a change, not to write. Every round is a full walk, one `PROPFIND` of depth 1 per folder. It is complete or nothing is applied. It is incomplete on a `response` whose own status isn't 2xx, a 2xx `propstat` without `resourcetype`, a file without `getetag` or length, a folder that doesn't describe itself, an item with no id of the chosen kind, a transport error, or when every child of a folder that held some was skipped. A 404 `propstat` for a property an item lacks is normal.
  - **Caps.** 8 MB per response (read in a stream and abandoned beyond that), folder depth 32, 10 000 folders and 100 000 items per walk. Past any, the round is incomplete and "Too large to sync" is listed.
  - **Download check.** Requests send `Accept-Encoding: identity`. A `GET` streams to `tmp/`; its `ETag` must weakly equal the listed `getetag` and its length must match. With no `ETag` on the `GET`, a `PROPFIND` of depth 0 after it must show the same `getetag`. Anything else is "changed meanwhile": nothing is applied, it is retried next round and listed after three in a row (the count is kept in memory). A length or hash that differs from the listing still counts toward the pause after three mismatches, as for OneDrive. A length that differs under the same version counts toward the pause, on the download and on the compare path; with no `ETag` on the `GET`, the `PROPFIND` decides first whether the version moved, and a moved version is never counted. The pause reads "Downloads keep not matching what WebDAV lists" (run 2026-11-16-01).
  - **Without a server hash.** A local file with the listed size is adopted only when a version-checked download has the same content, so a file published before a kill isn't stuck as "A different file is already here". The result is remembered in memory by item id, version and local content.
  - **Transport.** Basic auth goes only to the folder's origin. Redirects are followed by hand, at most 5 and same origin only; another origin is refused. A 401 pauses with "WebDAV refused the password. Disconnect and connect again." and the refused password is not sent again (no poll, resume or Check now) until a new connection is made; a 429 or 503 waits for `Retry-After`.
  - **Parsing.** The multistatus parser is our own, namespace-aware, with the five predefined entities and numeric references only; `<!DOCTYPE` and `<!ENTITY` are refused.
  - **Keychain clean-up (amends 0147 and 0154).**
    - The first-launch clean-up is one app-level step, started when Noted owns its data whether or not Microsoft is configured. Microsoft's start and sign-in and WebDAV's connect and restore all wait for its result and proceed only on true.
    - A success is kept for the launch, a running call is shared, and a false result is cleared, so the next Microsoft sign-in or WebDAV connect runs it again.
    - 0147's rules are unchanged: the delete runs before the flag is saved and is not repeated when only the flag failed, a sign-in retries a failed step, and an unreadable `settings.json` skips the clean-up and returns true.
    - Only the caller moved. Before, a build without `NOTED_MS_CLIENT_ID` never ran it.
- **Rationale:** 0163 makes WebDAV a full in-scope cloud, and the read-only pull is the stage OneDrive has. A server that reports no versions can't be pulled without risking a stale copy, so it is refused. WebDAV needs the keychain clean-up in builds that have no Microsoft account, and waiting for a flag that an unreadable `settings.json` never sets would block it for good.
- **Alternatives considered:** a hash of the content in place of the version (the server gives none); skipping unchanged folders by their collection ETag (servers differ; it waits for a probe); a user name and password in the address (leaks into keys and logs); trusting a self-signed certificate on request (the credential would reach any server); waiting for the `keychainCleaned` flag (an unreadable settings file never sets it); keeping the clean-up inside `MicrosoftAccount` (a build without Microsoft never ran it).

## 0178 — UI spec follow-up, step 6: the 900 px layout
- **Date:** 2026-11-15
- **Status:** Active (the maintainer decided the layout follows the spec; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0129 and 0130 (the desktop width of the drawer); the 220 px compact tree superseded by 0254 (264 px, resizable 240 to 320 px at every desktop width)
- **Decision:**
  - **Desktop widths** (not `isMobilePlatform`): from 1120 px the tree is 264 px inline and Details is docked and open by default. From 720 to 1119 px the tree is 220 px inline (`compact-tree-width`, not resizable), the desktop header (breadcrumb and title in the canvas column) and the status strip show, and Details is closed by default. Below 720 px the tree is a drawer and the header row of 0176 shows.
  - **Phones and tablets** keep 0130's rule: a drawer below 1000 px, the full-width tree inline from there, and the header row. The threshold is `NotedMetrics.narrowLayoutBelow` (default 1000), which the app sets to 720 on desktop and 1000 on mobile; `isNarrowLayout` compares against it.
  - **Toolbar:** the toolbar's wrapping on touch and its end share (0.4 wide, 0.3 narrow) follow the same threshold. It is compact by the bar's own width (under 800 px, 0130), so at a 900 px window, with the tree inline, it is 679 px and compact; the Undo, Redo and Search buttons stay whole.
  - **Details overlay (720 to 1119 px):** the View › Details item and the Details toggle open a 288 px panel at the right of the content band, between the toolbar and the status strip (the strip stays visible), over a 16% `overlay-scrim` that covers the rest of the canvas column and takes every click and drop. Close has the focus first; Tab and Shift+Tab stay inside the overlay; Escape closes an open menu first, then Details; a click on the scrim closes it and reaches nothing under it. Focus returns to where it was when the overlay opened (the toggle, if it had it).
  - **State:** a page switch closes the overlay and keeps the docked choice; widening to 1120 px closes it and uses the remembered docked state. Nothing is saved.
  - Host-only (`noted_canvas` and the app); no Box API, format or module change.
- **Rationale:** the maintainer's UI spec (§1, §5) and its 900 px reference states: a 220 px tree and the Details overlay at compact widths, as the desktop shell has no drawer button or Page settings in the header. Phones and tablets have no menu bar or Details, so they keep 0130's drawer and header row.
- **Alternatives considered:** changing the drawer width on mobile too (the shell, menu bar and panel are desktop-only, and the spec is a desktop reference); a resizable compact tree (the spec fixes it at 220 px); the overlay over the status strip too (the spec ends the panel above the strip).

## 0179 — Insert at the pointer (Box API 0.16)
- **Date:** 2026-11-15
- **Status:** Active (the maintainer's UI spec of 2026-11-15; the Box API addition decided by the build team (PM) under delegated authority, run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0168; amended by 0351 (a new box goes to a free place in view when the middle is taken)
- **Decision:**
  - **Insert image** and **Insert file** chosen from the empty-canvas context menu put the box at the point the menu opened at. From the toolbar, the menu bar or the keyboard they still insert in the middle of the view.
  - **`CommandHost.invocation`** (`CommandInvocation?`) and **`CommandInvocation`** (`anchor`, the page point; `isCurrent`) are added to the Box API, version 0.16 (`BOX_API_CHANGELOG.md`). The host sets `invocation` only during the synchronous start of a context-menu entry's command (cleared when `run` returns to the host and after a throw), so it is null after the command's first `await` and for any other run.
  - **`isCurrent`** is true while the canvas State that made it is mounted, with the same controller and commands and the same page id, and the page is writable. A module reads `invocation` before its first `await`, and after the picker returns inserts nothing unless `isCurrent` (when `invocation` was null it inserts as before). Inserts still go through `insertFiles` and module affinity (invariant 1).
  - **Additive:** `CommandHost` is implemented host-side only (`PageCanvasState` through `CanvasCommandTarget`, and a test fake); modules only consume it. The minor version rises as it did for `insertFiles` (0.7) and `viewCentre` (0.9): a module that reads `invocation` needs a host of 0.16 or later.
- **Rationale:** the maintainer's UI spec asks for an insert at the right-click point. A picker can stay open while the page changes, so the point comes with a check the module runs after the wait.
- **Alternatives considered:** changing what `viewCentre` returns during a menu command (surprises modules that read it for other reasons); an `at` argument on every command (the registry's `invoke` takes none); a point with no validity check (a late picker could insert on another page).

## 0180 — UI spec follow-up, step 8: multi-select
- **Date:** 2026-11-16
- **Status:** Active (the maintainer's UI spec of 2026-11-15; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`; the additive module-facing member decided by the build team (PM) under delegated authority); amends 0167 and 0174
- **Decision:**
  - **Set:** the controller holds a transient ordered set of boxes, `CanvasController.multiSelection` (an unmodifiable list: empty, or two or more; one box is the ordinary selection). It is not saved and not in Undo. `multiSelection` is module-facing and read-only (additive, no version bump; `BOX_API_CHANGELOG.md`); `toggleMulti`, `clearMulti` and `canToggleMulti` are host-only. With two or more, `selectedId` is null.
  - **Gesture:** Ctrl+Shift+click on a box (Cmd+Shift on macOS, where Ctrl+click stays the secondary click) or Ctrl+Shift+Space (Cmd+Shift+Space) on its focused chrome adds or removes it; the selected box, if any, joins first. It needs no tool, no drag and no menu in the way. A link under the click opens as it does with Ctrl or Cmd alone and nothing toggles. While a box is being edited the toggle is refused and the editor is never closed to make room. The box chrome is keyboard reachable and the count is announced.
  - **Ending it:** an ordinary selection, a drag, an editor taking focus, Escape, a blank click (which makes no box), a read-only change or a new page ends the set; boxes that are removed or disallowed are pruned. A context menu opened on a member keeps the set; choosing a box entry collapses it to that box, and cancelling keeps it.
  - **Commands:** with two or more selected, Delete and the layering commands are off; Paste, insert and drop don't change members and stay on, as do Undo, Redo and Page background. Picking a drawing tool or starting a tool session (stylus inking included) ends the set. Members have a 2 px accent outline (dashed 6/4 for a drawing), no handles, and no drag or resize. Details shows "N boxes selected", the distinct type names joined by " · " in selection order, and Clear selection.
  - No page, file format or data path change.
- **Rationale:** the maintainer's UI spec (§5, "Several boxes"). The set stays outside the page so nothing is saved, and the selection-bound commands read it, so nothing acts on a stale single selection.
- **Alternatives considered:** Shift+click alone (it is the link and text-selection modifier in a note); closing the editor to make room for a toggle; a persistent group (a format change); commands that act on every member (the spec asks for none).

## 0181 — UI spec follow-up, step 9: the custom title bar
- **Date:** 2026-11-16
- **Status:** Active (the maintainer's UI spec of 2026-11-15 and answer (e): native Win32, no dependency; the details by the build team (PM), run 2026-11-15-02, from the reviewed note `2026-11-15-02-ui-followup`); amends 0167; what the bars stand on amended by 0359
- **Decision:**
  - **Windows only:** the runner drops the native caption and keeps the window's resize borders, snap, the window menu and the system animations (`WS_OVERLAPPEDWINDOW` with `WM_NCCALCSIZE` and `WM_NCHITTEST`; no dependency). The frame is off until Dart calls `enable` over the `noted/window` channel, which the app does just before the first frame of its main screen, so the start-up error, already-open and waiting-for-lock screens keep the native caption (they have no title bar). If the runner refuses, the native caption stays. macOS, Linux and mobile keep the native caption.
  - **Title bar:** 40 px, `surface` with a `border` bottom, above the menu bar, drawn over the top of the window by `MaterialApp.builder` while the Navigator keeps the whole window (so global and overlay coordinates agree for popups and the editor's menus). The app reserves the top 40 px: dialogs and routes through `MediaQuery.padding`, the home and its drawer through a spacer. Nothing draws over the bar, and the runner answers the clicks there. The menu bar uses the same `surface`. It holds the compact N and the "Noted" wordmark (one accessible name), placed per the spec's per-scale table, and the minimise, maximise or restore and close buttons, 46 px wide, drawn in Dart with the Segoe Fluent or MDL2 glyphs. Close hovers `#C42B1C` with a white glyph. An inactive window dims the wordmark, mark and glyphs. The menu bar no longer shows the brand on Windows.
  - **Mouse:** the runner owns it. Empty bar is the caption (drag, double-click maximise, snap, window menu); Dart reports the button rects in logical pixels on layout, resize and DPI change, and the runner sends hover, pressed, maximised and active state back.
  - **Open menus:** a press on the caption, a button or the window menu closes the open menu, popup routes (canvas menus, pick lists, popup menus; not dialogs, which may hold typed text), the narrow drawer and the Details overlay first, as a click-away does; the press is not replayed into the app.
  - The keyboard is unchanged: F10, a lone Alt and Alt+letter still enter the menu bar. Close posts `WM_CLOSE`, so the exit checks run.
  - Host-only; no Box API, format or module change.
- **Rationale:** the maintainer's UI spec puts the brand in a 40 px title bar of the app's own; native Win32 keeps the platform behaviours (snap layouts, the window menu) that a frameless window with a package would have to rebuild.
- **Alternatives considered:** a window-management package (a dependency; the maintainer chose native); a frameless window drawn entirely in Dart (loses snap layouts and the native resize edges).

## 0182 — The maintainer's answers for the cloud drivers and the rename-based move
- **Date:** 2026-11-15
- **Status:** Active (the maintainer, answers of 2026-11-15 to the reviewed notes `2026-11-15-01-cloud-parity` and `2026-11-14-02-rename-move`). The WebDAV pull built from them is 0177; the rename-based move and the in-place set-aside are built in 0186; the iCloud driver is built in 0189 and 0190; the Google Drive driver is not built yet.
- **Decision:**
  - **iCloud Drive:** on Apple devices and on Windows (through the iCloud for Windows folder) only; elsewhere such a folder follows the usual read-only rules. On Apple devices the folder is chosen with the folder picker and kept by a bookmark. No iCloud flag is stored; the MCP server recognises an iCloud folder by the dataless flag on its files, with a path rule until that check exists.
  - **Google Drive:** the full `drive` scope under Google's personal-use path (published, unverified, under 100 users); never a paid assessment. For a public release Google's free verification is tried; if Google requires a paid security assessment, the public build uses `drive.file` instead, which cannot see files Noted didn't create (for example binders written through the Drive desktop folder, and Drive's own conflict copies). The scope is one setting in the driver. Sign-in uses `flutter_appauth` on devices if the probe passes, and Noted's own redirect flow in the browser. If a Drive probe fails, the gap is accepted.
  - **WebDAV:** Noted's own small XML parser; in the browser only on servers set up for CORS; servers without locks or strong ETags are pull-only.
  - **Watching:** chosen cloud folders are watched on devices.
  - **A deleted page's attachments folder** that can't be moved to the recovery folder is set aside in place, renamed beside the page, rather than moved (amends 0098 when built).
- **Rationale:** the maintainer's answers to the questions the two notes raised; recorded so the builds that follow use them.
- **Alternatives considered:** the options each note listed (for Google Drive, paying for an assessment, or `drive.file` from the start).

## 0183 — A consumed conflict copy is retired only after a re-check; a merge keeps the stricter AI access
- **Date:** 2026-11-16
- **Status:** Active (the build team: the AI-access rule by the maintainer's PM chat, 2026-11-16; the retirement by the PM, run 2026-11-16-01, from the reviewed note `2026-11-16-01-copy-retire`); amends 0053, 0124 and 0171; unparking a parked retirement amended by 0187; "by rev" amended by 0199 (the rev and the same content); the retirement mark of an own-copy merge amended by 0200; the mark stored in the recovery entry by 0277
- **Decision:**
  - **Retiring a merged copy.** After a conflict copy is merged and verified, the copy is kept as a recovery entry (fresh slot, no base, read back) before it is deleted through the checked delete. The entry is retired only when a later read of the page, under the folder lock, still holds every box of the copy (by rev, a box edited from it, or a recorded conflict version, with the copy's recorded conflicts and landed marker) and AI access at least as strict as the copy's, or as the user's own choice since the merge. Boxes this app deleted, conflicts the user resolved by keeping their own version, and landed markers they dismissed, since the merge are left out. Otherwise the merge is redone from the entry, three rounds, then listed, with one more round after the next change to the file. The re-check waits while the page is open, while a delete can still be undone, and until the copy's own delete has returned; "listed nowhere" is a read of the page's path, not the in-memory listing. A notebook without a recovery folder never retires a copy.
  - **AI access in a merge.** When a conflict copy or a same-id file is merged into its original, the merged header keeps the original's fields except AI access, which is the stricter of the two: Guarded over Privileged over Open; an absent field ranks lowest below the top of the chain and as Guarded at the top; unknown values read as Guarded; a tie keeps the original's value.
- **Rationale:** a sync client can put back the pre-merge original after verification, and deleting the copy then lost its boxes (Codex area-data-integrity 2026-11-16 R-1). A merge must not loosen what an AI may read.
- **Alternatives considered:** keeping the copy as a `-recovered-` page file (rejected: it is itself a conflict-copy name and would be merged and retired again, and synced); storing the mark in the recovery entry (a recovery-format change; the in-memory mark's restart gaps are listed in the note); keeping the original's AI access (the earlier rule).

## 0184 — Held edits: a binder folder that stops holding this binder is read-only before anything is written
- **Date:** 2026-11-16
- **Status:** Active (the build team (PM), run 2026-11-16-01, from the reviewed note `2026-11-15-01-held-edits` revision 3.5; amends 0165); "What the user sees" amended by 0188; the binder of kept edits: 0369
- **Decision:**
  - **Rule.** When a binder folder is seen to hold another binder's file, a damaged binder file or no binder file, it is marked unwritable before anything else. Every job that writes or deletes in a binder folder checks the binder file inside the folder lock, at the start of its own turn. The open page's unsaved edits go to recovery (0070, 0137), never into that folder. Nothing in the folder is written or deleted by this change, and recovery entries are removed only by settling (0156).
  - **The hold.** `BinderSection.hold` is `otherBinder`, `damaged` or `missing`, in memory only; while it is set the binder counts as locked, so the checks made before a job waits for the lock refuse too. It is set by the watcher's read of the binder file under the folder lock (an aside of the file being replaced, with no file, sets nothing), or by a job's gate when the file holds another binder's id; a missing or unreadable file at a job's gate refuses that job only and leaves the verdict to the watcher. It is cleared by a locked read of this binder's own readable id, by Use this binder or by Remove binder. Use this binder is offered as soon as the hold is set.
  - **The gate.** Every write or delete job in a listed binder folder with a recorded id reads and parses `noted-binder.json` in its turn at the folder lock before it runs: saves, deletes and their rollback, moves, closed AI writes, replay, merges, attachment repairs and publishes, and templates and their attachments. Each template step (the file save, the sweep, each asset delete, each folder removal) is its own short turn. Long copies outside the lock are checked just before they start and before their deletes. Inside a lock only synchronous steps run (set or clear the hold, take pending cover typing, end editing, make the page read-only); flushing, capturing and landing run after the job.
  - **Capture.** The pending saves are flushed and refused; then the open page's unsaved edits, if it is in the held folder, are kept as its own recovery generation (0124, 0137), and only then does the binder change state. Entries for a held folder are never re-keyed to another location.
  - **Landing.** When the user chooses Use this binder or the binder's own file is readable again, the open page is merged three-way with the file at its path and saved, closed entries replay under 0156, and the page that was open is opened again. A damaged file replaced by another binder's file turns the hold into `otherBinder`, and nothing lands.
  - **What the user sees.** Another binder: "This folder now holds another binder, so this page is read-only. Your unsaved changes are kept and are saved here if you choose Use this binder." A damaged file: "…can't be read, so this page is read-only. Your unsaved changes are kept until it can be read." A missing file shows the kept notice and the fallback page. The sidebar row says "Changes to N pages kept" under its reason. Remove binder asks first when edits are kept for the folder ("N pages have unsaved changes kept for this folder. They stay kept and are saved if you open this binder again." *(the text since 0369)*); the entries are never deleted. The quit notice for a held folder says the changes are kept and saved when the user chooses Use this binder, or when its binder file can be read; a missing file keeps today's text. A refused operation shows its existing failure message.
  - Host-only additions (`BinderSection.hold` and `heldOther`, `Notebook.heldPagesFor`, `BinderHeldException`); no Box API, file format or dependency change. 0060 and 0064 are unchanged.
  - **Known limits:** sync clients and `PullEngine` take no binder check, so a binder file swapped between a job's gate and its last file operation, during a long unlocked copy, or during a watcher read made outside the lock after 500 ms is not seen; page writes and deletes still check their bytes (0128), so nothing is lost, but the change lands in that folder. Rare. A kill before the capture loses the edits since the last autosave, as today. A folder with no recorded id still adopts what it holds (0165).
- **Rationale:** a binder folder's guards were checked before a job waited for its lock, and the paths for another binder, a damaged file and a missing file saved first, so edits made for this binder were written into a folder that no longer held it (Codex run-diff-9, 2026-11-14, R-2; templates: design-review-10 R-2).
- **Alternatives considered:** an identity check only before the lock (it goes stale while the job waits); setting a hold from a job's gate for a missing or unreadable file (a transient state would hold the folder); holding the folder lock for a whole long copy (it would stall every save of the folder); one lock turn for a whole template operation (folder locks aren't re-entrant, so Use this binder during it would deadlock).

## 0185 — The MCP server re-checks its aside before removing it
- **Date:** 2026-11-16
- **Status:** Active (the maintainer, 2026-11-16, option (a) of run 2026-11-15-02's question; built in run 2026-11-16-01); amends 0131 and 0172; the coordination hook built in run 2026-11-22-01 (0189) and registered for iCloud folders by the app in 0190; the dataless check built in 0190, its native calls pinned as `@Native` leaf functions (the maintainer, 2026-11-23); a publication that can't be confirmed answers `busy` (0304)
- **Decision:**
  - **One checked drop.** The re-check before a verified aside is removed is one shared file importing `dart:io` only, `packages/noted_core/lib/src/storage/drop_verified.dart`, used by the app's checked delete and by the MCP server's closed writer.
  - **The server's aside.** After a successful publish the server removes its aside only after re-checking it: moved to a fresh `.cas-verified` name, read again and compared by bytes with the page's previous bytes, with its size and time unchanged across the read. A file in doubt stays for Noted's sweep, which keeps it as a conflict copy, and the answer is still `done`.
  - **Invariant test.** `invariant_test` allows that file in the server's import graph, with exactly one rename and one delete in it.
  - **Approved for the iCloud driver (not built yet):** the coordination hook among the server's allowed storage files, a second `dart:ffi` importer for the dataless check (0182), and a test that the server registers no coordinator.
  - **Limit:** as for the app's re-check (0131), a writer that reaches the drop name between the last check and the unlink is still lost.
- **Rationale:** OneDrive can follow the page's item to the aside name, so a remote edit could land in the aside, and the server deleted it unchecked (Codex area-invariants R-1; invariant 4). Sharing the app's re-check keeps one implementation.
- **Alternatives considered:** a copy of the re-check inside the closed writer (duplicates the shared primitive); never deleting the aside (every closed write would leave a conflict copy, and its merge would report spurious box conflicts).

## 0186 — A move renames the one copy; a deleted page's attachments are set aside and expire file by file
- **Date:** 2026-11-23
- **Status:** Active (the build team (PM), run 2026-11-22-01, from the reviewed note `2026-11-14-02-rename-move` revision 5.4, with the maintainer's answers in 0182; amends 0049, 0059, 0098, 0124, 0127, 0130, 0139, 0148, 0149, 0152 and 0157); set-aside attachments put back after a kill or kept runs amended by 0217
- **Decision:**
  - **Moves (amends 0049, 0059, 0124 and 0130 "Moves").** Moving a page and its subpages between locations renames each page file and its attachments folder, by a rename that never replaces a file (`moveExclusive`). On one volume nothing is copied or deleted; a taken name stays and is reported; the source check and the copy classification are gone, and a failed move is rolled back by rename. Page files are checked by metadata only (file stamps: volume, file id, size, modification time); a move doesn't read a page's content, except to place the root, on the copy path and when reopening the open page. Where a rename can't be made (another drive, a page not downloaded yet that would leave its cloud's folder, a folder that answers it can't), the move copies and keeps the original, and the page is listed in both places until the user chooses *Delete the original*, which deletes each original only while its copy at the destination still holds what the move put there, checked by its content right before each delete; otherwise both stay.
  - **Attachments (amends 0098, applying 0182).** A page's attachments folder moves with its page, including between storage folders, by the same rename; where it can't be renamed it is copied and the original is kept until *Delete the original*, which removes each original file only while it is unchanged and its copy still holds the same content. Deleting a page renames the folder into `deleted-attachments` beside `binders.json`. Where it can't be renamed there, or it holds files not downloaded yet, it is set aside in place: renamed beside the page to `<page id>.deleted-<12 hex>.assets`, with each file's identity recorded. Undo renames it back, each page into its own folder (into the root's folder when its own is no longer available). Once the delete can no longer be undone, each file of either set-aside is removed only if it is unchanged, no location lists the page and, checked right before each removal from the page folder's names and current file stamps without reading a page, no file there may be the page; a changed, new or not-downloaded file is kept and reported. If the page may be back, nothing more is removed, the check is tried again after a later check of a file that may be the page, and a page listed again gets its folder back. If Noted stops before that, or the expiry is still running 5 s into a quit, the folder is left under its name. Nothing on an expiry path deletes a folder recursively.
  - **Two locks (amends 0130 "One folder at a time" and 0148 "One folder lock").** A rename between two folders with different lock keys (a page move, its rollback, the stray-folder move, a restore from `deleted-attachments`, a hand-off to recovery) and *Delete the original* hold both folders' locks, taken in `FolderLocks.keyOf` order, each waited for at most 5 s; then whatever is held is released and the pair is tried again half a second later (twice for a move, three times for its rollback). A rename within one lock folder takes that lock only. The pull engine's checked delete holds both locks in the same order. Such a rename runs as one job and reports a delete in the old folder and a publish in the new one; a page the move didn't read is published without a content identity, and the feed's consumer reads it. 0184's binder check runs inside each turn.
  - **A stalled folder (amends 0152 and 0157).** A move into or out of a folder whose save hangs waits up to 5 s, lets go and tries once more; if it is still held, the move is refused naming the folder (at its first page) or rolled back (later). A rollback tries three times, never holding one folder more than 5 s while it waits for the other; then it leaves the remaining pages in the new folder, each in one place, and says so.
  - **Stamps (amends 0157).** A file whose stamp still matches the one taken when Noted last read, scanned or saved it isn't read again by a folder check or a watcher event, except the open page's.
  - **Stray attachments folder.** An attachments folder left in a location without its page (another device's move arriving in pieces) is moved to the page's location when it has been quiet for 30 s, nothing in its location may be the page, the page is listed only at its new place and isn't busy, both folders are on one volume, writable and unheld, and it isn't a set-aside; otherwise it stays and, on another volume, is reported.
  - **Primitives (amends 0127, 0139 and 0149).** `moveExclusive` is in its own file, outside the MCP server's import graph; `file_stamp.dart` only reads; `publishExclusive` keeps its behaviour; it and the other checked primitives now run through the coordination hook of 0185, which does nothing while no coordinator is registered. The damaged-destination rule is per file and the damaged file is renamed aside, never deleted; a placeholder at the destination is never hashed. A move carries a file by its name without reading it; a file that holds another page by then is classified at the destination.
  - Host-only additions (`moveExclusive`, `FileStamp` and `fileStamp`, `PageStore.moveTo`, `scan(stamps:)`, `onPublishStamp`, `ContentIdentity.ofFileSync`), recorded in `BOX_API_CHANGELOG.md`; no file format or dependency change.
  - **Known limits:** a kill between the set-aside and the page's own delete leaves the page with its attachments set aside until the user moves them (nothing is deleted); a restore of the page in another location, or still in the cloud, isn't seen by the expiry; a set-aside kept by three runs of the check stays under its name for good, and a page that comes back after that gets no restore; the stray-folder move may churn while another device's move arrives; an Undo that falls back to the root's folder doesn't say so; a page refreshed without a stamped read (a merge that needed no save) leaves its file unstamped, so the stray-folder move in that location waits until the page is next read or saved, or the next launch.
- **Rationale:** a copy-then-delete move and a recursive delete of a deleted page's folder could delete the only copy of a page or its attachments when a sync client changed them mid-operation (Codex design-review 2026-11-16 R-1 and area-data-integrity 2026-11-09 R-1). A rename moves the one copy and never deletes it.
- **Alternatives considered:** keeping copy-then-delete with a stronger source check (still deletes the only copy if the check races a writer); deleting set-asides by folder (the earlier rule); reading every page file at each check (rejected for the cost on large folders; stamps decide when to read).

## 0187 — A parked conflict-copy retirement is unparked by a change to the page's own stored file
- **Date:** 2026-11-23
- **Status:** Active (the build team (PM), run 2026-11-22-01, from the accepted Codex run-diff-2 2026-11-16 R-1); amends 0183
- **Decision:** A retirement that 0183 parked after its three rounds is unparked by the first observed change, from outside Noted, to the page's own stored file: the path the page is stored at in its location, whatever its name (a chosen or non-canonical filename included), not `<page id>.canvas`. Noted's own reads and saves of that file record its text, so they don't count as a change.
- **Rationale:** a page stored under another name never unparked its entry, so a later reversion of the merge was never redone.
- **Alternatives considered:** unparking on any change in the page's folder (unrelated files would use up the extra round).

## 0188 — Held edits: the kept notice ends when the edit lands, and says what the banner says
- **Date:** 2026-11-23
- **Status:** Active (the build team (PM), run 2026-11-22-01, from reviewer-ui items 1–7 of run 2026-11-16-01); amends 0184's "What the user sees"
- **Decision:**
  - The kept-edits bar closes when the edit it reports has landed (Use this binder, the binder file readable again, or a discard), and after the last replay of the folder's entries; a bar shown after the edit already landed closes once it has been seen.
  - The bar and the read-only banner make the same promise. Another binder: "…Your unsaved changes are kept and are saved in this folder if you choose Use this binder."
  - The read-only banner spans the page's width. The sidebar's kept line uses the secondary text colour rather than the disabled one, with more space above it when it stands alone, and a sync pause reason is written in lower case after its label.
- **Rationale:** the bar stayed after the edit had landed, and its promise differed from the banner's.
- **Alternatives considered:** dropping the bar and keeping only the banner (the bar is the only notice when the page isn't open).

## 0189 — iCloud Drive groundwork: the coordination hook on every write site, and the Apple folder channel
- **Date:** 2026-11-23
- **Status:** Active (the build team (PM), run 2026-11-22-01, steps 1, 2 and 4 of the reviewed note `2026-11-15-01-cloud-parity` revision 5.4, under 0182 and 0185); the dataless check and the driver (steps 3, 5, 6 and 7) are built in 0190, and the app now calls the channel; one check per operation: 0358
- **Decision:**
  - **The hook.** `noted_core/lib/src/storage/coordination.dart` adds `coordinated()` and `StorageBusy` (a refusal, with reason `coordination`, `dataless` or `versionsPending`). Every checked primitive (`publishExclusive`, `replaceIfUnchanged`, the checked deletes, `sweepAsideFiles`, `moveExclusive`) runs its file operations through it, naming each file it reads, writes, moves or deletes; `sweepAsideFiles` names each leftover it consumes as a move. With no coordinator registered it runs the operation directly. Nothing registers one yet.
  - **Every write site** in the app and `noted_core` that creates, writes or removes a file or folder in a storage location goes through the hook (folder creates and removes through `createFolderCoordinated` and `removeFolderCoordinated`), or is a temp or outside the storage roots. Four creates are not yet coordinated (the binder folder in `BinderStore.create`, the pull engine's, the cloud sign-in folder and the storage probe); a test fails if a coordinator is registered while any remains.
  - **A refusal is never a failure to fall back from.** Every handler around a primitive or coordinated call catches `StorageBusy` before `FileSystemException` and rethrows it or takes the site's busy path; no copy, create, recovery or direct write runs on it. A refused expiry delete counts as a kept run; a refused binder update returns at once as in use.
  - **`PageStore.save`** (an unchecked write) is removed; `TemplateStore.save` publishes a unique temp with `publishExclusive`. Host-only, in `BOX_API_CHANGELOG.md`.
  - **Apple.** The method channel `noted/cloud_folder` (`go`, `pending`, `failed`, `done`, `cancel`, `reset`) runs one `NSFileCoordinator` per call, in `CloudFolder.swift` on iOS and macOS, with the iCloud entitlements; the app doesn't call it yet.
  - The MCP server registers no coordinator; `invariant_test` checks entries (1) and (3) of 0185.
- **Rationale:** iCloud Drive requires coordinated access, and a refusal must never turn into an uncoordinated write; building the hook first lets the driver register a coordinator without touching each site again.
- **Alternatives considered:** coordinating only inside the driver (every direct write elsewhere would bypass it).

---

## 0190 — iCloud Drive: files not downloaded yet, folder access on Apple devices, and iCloud versions
- **Date:** 2026-11-23
- **Status:** Active (the build team (PM), run 2026-11-23-01, steps 3, 5, 6 and 7 of the reviewed note `2026-11-15-01-cloud-parity` revision 5.5, under 0182 and 0185; the `@Native` wording of the server's dataless check is the maintainer's answer of 2026-11-23); amends 0129; reading a file that may not be downloaded, iCloud versions and conflict-copy retries amended by 0194; attachments and Apple moves amended by 0196; `dart:ffi` in the connector added by 0310; renaming a binder folder (0280) needs access to its parent; one check per operation: 0358
- **Decision:**
  - **Not downloaded (dataless).** On Apple devices a file the system has evicted (`SF_DATALESS`), or a name with only its `.<name>.icloud` stub, is never read, parsed, taken for absent or deleted. It is listed "Still downloading" and its download is requested at open and on each change. A save over it keeps the edit as the page's recovery generation and saves again when the file changes; a kept edit replayed at launch waits the same way. A page whose own file is only a stub is still the page: conflict and recovered copies beside it, and copies of those, wait for it and merge when it arrives. The checked primitives answer busy for it, and also for a present file with a stub beside it, before anything moves. A stubbed name counts as taken.
  - **The MCP server** applies the same rule with no iCloud case: a not-downloaded page counts by the ids in its name, or as unknown, so the server refuses more, never less, and writes nothing new. Its storage files are exactly the exclusive publisher, the checked drop, the coordination hook and the dataless check; `dart:ffi` is imported only by the publisher and the dataless check, whose native calls are exactly the `@Native` leaf functions `lstat` and `lstat$INODE64`, with no allocator.
  - **Folder access on Apple devices (amends 0129).** Folders picked on macOS keep a security-scoped bookmark, and on iOS the folder picker is offered for iCloud Drive folders only; both are kept in `folder-access.json` beside `settings.json` (app state, not the page format). Each is resolved before the first load; one that resolves elsewhere or is refused shows "On another device". Each iCloud folder gets a coordinator and a write test; until the test passes, and whenever it failed or access was lost, the folder is read-only and nothing is swept or landed in it. An entry is removed only when no binder, standalone folder or default folder setting (or a folder inside one) still uses it, and only after a successful load with both settings files readable.
  - **Renaming a binder folder (0280).** Only with access to the folder it is in, and not while it holds a folder Noted has its own access to (`binder_folder_rename_test.dart`, "on a Mac, access to the folder it is in; one inside it that Noted has access to keeps the name"). With a file not downloaded it keeps its name and the files are asked for (same file, "files that aren't downloaded on a Mac: they are asked for, and the folder keeps its name"). After a rename or a find, the folder gets its own bookmark when Noted has access to a folder it is in (no test covers this).
  - **iCloud versions.** Before resolving a conflicting version of a page or binder file, the app saves it beside the file as `<stem>-icloud-<hash>.canvas` or `noted-binder-icloud-<hash>.json`, which 0053 and 0165 then merge or list. A file with unresolved versions is never moved aside or deleted by the app: the step is busy and retried once its versions have landed. An attachment version that matches its name replaces a damaged file; other attachment versions stay in iCloud ("Keep it in iCloud" hides the row for the session); template versions are listed. Versions that can't be kept are listed and nothing is deleted.
  - **Watching.** Changes reported by iCloud reach the notebook like file-watcher events, and the folder check (0064) also runs on iOS.
  - **Known limits:** a stub left beside a downloaded file keeps that file busy until the stub goes; a conflict copy whose merge was refused while versions were pending is merged at the next check of that copy or the next launch, not right after the landing; a new copy can wait behind a stub of the page's usual name even while the page lives at another readable name; "Keep it in iCloud" is not remembered across launches; on an Intel Mac the dataless check is unverified (probe I4), and a failed check makes every file count as not downloaded; whether unresolved versions survive the server's closed-app write is unverified (I5, accepted in 0182's answers); the hand checks I1–I8 are outstanding.
- **Rationale:** an evicted file read by the app is downloaded on the spot (or fails offline), and taking it for absent or deleting it would lose the only copy; an iCloud version resolved without being kept is lost.
- **Alternatives considered:** a per-provider rule (rejected: OneDrive and Drive have dataless files on macOS too); letting the server keep an aside on macOS (rejected in 0182's answers); resolving versions without a copy (loses them).

## 0191 — Document import
- **Date:** 2026-11-23
- **Status:** Active (the build team (PM), run 2026-11-23-01, from the reviewed note `2026-11-23-01-import` revision 2.1, under 0161); amends 0098 for one import's images; Markdown tables split by 0212; amended by the build team, run 2026-12-30-02: CSV delimiter, text encoding, cell formats, Word text
- **Decision:**
  - **What.** Dropping a document on the canvas (desktop) or the Import… command asks how to bring it in: text and markdown files as a note; a Word document (`.docx`) as text; a spreadsheet (`.xlsx`, `.csv`, `.tsv`) as a table or as an image; PDF pages as images (Windows, macOS, iOS and Android, through each system's own PDF renderer); or any of them as a file box, as before. Images go straight in as image boxes. Old binary Office formats stay file boxes.
  - **Each import is a box made by a module through the Box API.** Text, Word documents and tables become note boxes; the app hands the note module the blocks in a file named `<stem>.noted-blocks.json`, which the note module accepts only through the import path (its file affinity stays 0, so a dropped or pasted file of that name is a file box). Images of pages and sheets are PNGs stored through the image module.
  - **Limits on what is imported:** files over 100 MB (50 MB on phones and tablets) are refused before reading; archives and XML are read with size, entry and nesting limits and no DTD; a note box holds at most 256 KiB of text and 2,000 table cells, and a longer import becomes up to 20 boxes side by side; a sheet keeps at most 500 rows and 50 columns, and a table is split by rows, its header repeated; a cell keeps its first 2,048 bytes; a PDF import takes at most 50 pages, chosen by a page range; images are at most 4,096 px a side and 16 megapixels. Anything cut is named in one notice.
  - **One import's images over 5 MB together go to the page's folder** even when the page embeds its files, with 0098's notice (amends 0098's per-file guard).
  - **Text that starts with `=` in an imported table cell** gets an invisible leading zero-width space, so 0055 doesn't evaluate it as a formula.
  - **The page is fixed when the import starts:** if another page is opened, or the page closes, before a box is added, the import stops and says so.
  - **Not built:** Word pages and slides as images (no system renderer on most devices); their choices are shown off.
  - **CSV:** split at the delimiter that gives the most lines the same columns; on a tie the file's own wins. The notice names the one used when another was likely (`app/test/sheet_import_csv_test.dart`, "the one that gives the most lines the same columns", "the one used is named when another is likely, or its name says another").
  - **Text encoding:** UTF-16 with a byte order mark is read as such; other text that isn't UTF-8 is read as Windows-1252, with a notice; a file with NUL characters is refused (`app/test/import_text_test.dart`, "UTF-16 with a byte order mark is read as that", "other bytes are Windows-1252, and that is said", "a file that isn't text is refused").
  - **Cell formats:** dates, times, percentages and leading zeros are shown as in the workbook. A table keeps the numbers its formulas count, and what isn't applied is named (`app/test/import_xlsx_formats_test.dart`, "dates, times, percentages and leading zeros are as the workbook shows them", "a table keeps the numbers its formulas count, an image shows them; what is not applied is named").
  - **Word:** text boxes, footnotes and endnotes keep their text; what a note can't have is named in one notice (`app/test/import_convert_test.dart`, "text boxes, footnotes and endnotes keep their text", "what a note does not have is named in one notice").
  - **Known limits:** Word lists lose their nesting and empty paragraphs are dropped; an interrupted import leaves its stored images unreferenced in the assets folder, as an interrupted paste does; a markdown table cell starting with `=` is still a formula (0118).
- **Rationale:** 0161 puts import in scope; converting to the boxes Noted already has keeps invariant 1 and needs no file format or Box API change and no new dependency.
- **Alternatives considered:** converting through markdown (0118's limits turned large tables into plain text); a per-cell literal flag for `=` text (a note data change, left to the maintainer); a third-party PDF or Office renderer (outside the dependency rules).

---

## 0192 — A test's notebooks are settled before its folder is deleted; the iCloud reload test's crash snapshot
- **Date:** 2026-11-24
- **Status:** Active (the build team (PM), run 2026-11-24-01); amends 0126's test bullet; the watchdog and the hung seed amended by 0198
- **Decision:**
  - **Tests (amends 0126):** every test that owns a notebook deletes its temp folder through `deleteTestFolder` (`app/test/support/notebook_folder.dart`). It first waits until every notebook and cloud sync under the folder reports nothing in flight (saves, file reads and checks, attachment checks, recovery, landing, discovery, queued checks, watcher timers, sync rounds), then deletes, retrying only Windows errors 5, 32 and 145 for at most 20 seconds. A delete that still fails, or work still running after the limit, fails the test and names what was running. `settleSaves` uses the same wait.
  - **App hooks:** `Notebook.inFlightForTest` and `CloudSync.inFlightForTest` report that work; `Notebook.liveForTest` and `CloudSync.liveForTest` are filled only in debug builds; `RecoveryLock.releaseForTest()` closes a lock handle. They change no behaviour.
  - **The iCloud reload test (0190):** its crash snapshot copies a file that was renamed while the snapshot was taken under its new name, as a crash would leave it, and prints each such race with its seed and kill point. Every operation on the test's files is recorded, and a lost marker's failure shows the last operations on its file.
  - **Known limit:** one CI failure of that test (a daemon replace found in no file after a crash) is not explained. It didn't reproduce in about 750 seeded runs; the next failure names its cause.
- **Rationale:** tests failed on Windows CI when a folder was deleted while its notebook was still reading, and fixing each test separately kept moving the failure; a snapshot that a real crash can't produce hides or invents losses.
- **Alternatives considered:** per-test waits (the earlier approach); retrying the delete without settling (hides work still writing into the folder).

## 0193 — Exclusive publishing on Android, where apps can't make hard links
- **Date:** 2026-11-25
- **Status:** Active (the build team (PM), run 2026-11-25-01); amends 0127's exclusive publishing and 0186's move primitive
- **Decision:**
  - **Android (amends 0127):** Android's SELinux policy refuses `link` to apps (EACCES), also in the app's own storage. On Android the app registers a publisher at start (`useRenamePublishOnAndroid`, before device storage and the recovery lock). It tries `link` first; on EACCES or EPERM it moves the temp with `renameat2(RENAME_NOREPLACE)` where bionic provides it (API 30 and up); where that call is missing or answers ENOSYS or EINVAL, it checks the target with `lstat` and renames in one synchronous call. Any other error is reported with its errno. It never replaces and never falls back to replacing. Windows, Linux, macOS and iOS keep 0127's rule, and a volume without hard links is still an error there.
  - **Why the check-then-rename is allowed only there:** in Android's private storage Noted is the only writer. Every write runs in the app's main isolate, so nothing runs between the check and the rename; the recovery lock refuses a second process; the MCP server doesn't run on Android; and `MainActivity` finishes a second instance before its Dart code runs, so one process has one engine. Sync on Android is the app's own pull.
  - **Recovery:** `_moveToFree` moves with the no-replace rename and keeps its check-then-rename only for a volume that refuses that rename, so desktop recovery folders on such volumes keep working.
  - **Tests and CI:** every publish site is tested with `link` forced to fail; the reload-equivalence test runs seeds with the Android publisher; an `android-emulator` CI job (API 34, 30 and 26) installs the debug build fresh, saves a page, force-stops, relaunches and checks the text, and records the `link` errno and the first-launch screen.
- **Rationale:** with `link` refused, every save on Android threw, so the first page couldn't be created and the first launch never finished. The no-replace rename keeps 0127's guarantee where the kernel has it; below API 30 the single-writer argument covers the remaining window.
- **Alternatives considered:** a replacing rename (can overwrite); a copy and delete (not atomic, and deletes a name); refusing to save on Android (the app wouldn't start); taking a file lock around each publish (Noted is already the only writer there).

## 0194 — Reading a stored file that may not be downloaded; iCloud version temps; new iCloud versions; conflict-copy retries
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-25-01, from the reviewed notes `2026-11-25-01-t3a-evicted-reads`, `2026-11-25-01-t3c-resolve-keep` and `2026-11-24-01-t2b-icloud-new-versions`); amends 0190; an open page's own conflict-copy file amended by 0200; conflict-copy retries amended by 0208 and 0228; iCloud versions of a binder's `Inbox.md` added in run 2026-12-31-01; a preview's reopen on a busy file amended by 0231; the connector's reads added by 0310
- **Decision:**
  - **One guarded read (amends 0190's "never read").** The app and the core read a page, binder, template, recovery or attachment file only through `readStored` / `openStoredRead` / `openStoredFile` (`noted_core/lib/src/storage/stored_read.dart`). Each checks first, with metadata only, that the file is downloaded. The answer is the bytes, *not downloaded* (the file's download is asked for, and nothing is read), *missing* (no file and no stub), or a failure. No separate `exists` or `type` check decides that a file is gone. A test (`stored_reads_test.dart`) scans every raw file read in the app and packages and fails on one that isn't routed or allow-listed with a reason. The MCP server keeps its own check (0190) and isn't routed.
  - **What the user sees:** an open page whose file is no longer downloaded becomes read-only, "This page is read-only while its file downloads. Your edits are kept in recovery."; a conflict copy whose page is not downloaded is listed "A copy; its page is still downloading" and merged once it is.
  - **iCloud versions are kept until their bytes are seen (amends 0190's "iCloud versions").** A version is resolved only while its version temp holds its bytes. The temp is removed, with a checked delete, only once those bytes are read back from a regular file after the resolve. Otherwise it is published under a free `-icloud-<hash>` name, through a staged copy, so a version is never let go.
  - **`Inbox.md` versions.** An iCloud version of a binder's `Inbox.md` is saved beside it as `Inbox-icloud-<hash>.md`, a copy the Inbox page reports (`icloud_versions_test.dart`, "T14 the inbox of a binder lands as Inbox-icloud-<h>.md, a copy the inbox merges"). An `Inbox.md` with no binder file beside it is left alone (same file, "T14 an Inbox.md with no binder file beside it is left alone, its version too").
  - **New versions while the app runs.** The Apple folder channel reports that an item gained a version. A metadata-only `withVersions` call lists the versions not seen before, and the app lands only those, with a backstop on a backoff of 1 to 30 minutes. A version that couldn't be kept, for example because its names are taken, is retried when one of those names changes, when its versions change, and on that backoff.
  - **Conflict-copy merges.** A merge is checked before anything is applied to the screen or written. A merge that would drop a node is refused for good, and the copy stays listed. A merge refused for a passing reason is retried when its original is seen and at the folder check. Passing reasons are chosen by error type, never by message text: the folder busy, a sharing violation, files that keep changing, or a read-back that differs because another writer saved. A retried delete of the same copy reuses its recovery entry.
- **Rationale:** a stored file read while it was evicted is downloaded on the spot or read as empty, and a file taken for gone was retired or deleted; a version resolved before its copy landed was lost; versions that arrived while the app ran waited for a relaunch; a copy refused for a passing reason stayed unmerged all session.
- **Alternatives considered:** a check at each call site (each one missed some); resolving versions after copying, without keeping the temp (lost a version that sync replaced at once); retrying by matching error text (language-dependent, and a file name could match it).

## 0195 — AI writes to one box are applied in the order they arrive
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-25-01, from the reviewed note `2026-11-25-01-t3b-ai-write-order`); amends 0106 ("Applying") and 0110 ("Order of checks"); the first known limit amended by 0342
- **Decision:**
  - **A turn per box (amends 0106).** Each write to a box takes its place in that box's line when it arrives: an approved code's write right after the request is read, and a not-yet-approved code's write when its question is answered Allow, in arrival order. It waits for the write ahead of it to finish, within its 50 s deadline, before its lookup, checks and question. A write that gives up never lets a later write overtake an earlier one.
  - **Order of checks (amends 0110).** After the turn: the client is still connected, *Ask before each write* is read as it is now, then the question. While a write of the same code ahead is being asked, a new write of that code answers `busy` at once (0115's one question per code). A per-write question is shown only if at least the lookup time plus 5 s is left; otherwise the write answers `busy`.
  - Writes to other boxes are not held. The MCP server and the link protocol are unchanged.
- **Rationale:** two writes to one box were applied in the order their awaits happened to finish; a replace then an append gave the append's text first, and both answered `ok`.
- **Alternatives considered:** one queue for all boxes (holds unrelated boxes behind a question); ordering by the request id the client sends (clients don't send one).
- **Known limits:** turning *Ask before each write* on during a write's own page lookup doesn't affect that write; a question shows the connection's label as it was when the write arrived.

## 0196 — Attachments that are not downloaded
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-25-01, from the reviewed note `2026-11-24-01-t2a-attachment-download` revision 8 and its build rules); amends 0190 and 0132; Box API 0.17; a folder that can't be listed amended by 0202. The limit "quitting during that wait is untested" no longer holds: a test since run 2026-12-16-01 shows that a quit during the wait returns within the exit budget with the edit in recovery; one check per operation: 0358
- **Decision:**
  - **The attachment store asks for downloads.** On opening a page and on each change, the store asks for the attachments that are not downloaded, at most once per 30 s per file and at once on Retry. The image box and the file box show "Downloading…" or "Can't download" (the platform's message as tooltip) with *Retry*; opening a downloading file says "This file is still downloading. Open it again once it's here." A write over an attachment that is not downloaded is refused as busy, with no kept copy.
  - **Copies never copy what is not here.** Every copy of a page's files — a move across drives, Save a copy, template saves, a new page or binder from a template, a put-back across drives — lists its files first and refuses before copying, or mid-copy, removing only what it created. A refused rollback leaves the files of anything that still stands (a template, a page sync changed).
  - **Apple moves and deletes (amends 0190).** On Apple devices a folder holding a file that is not downloaded, or a folder that is itself evicted, is never renamed, listed into or removed: the move answers busy and leaves those files, named in a notice ("Still downloading, left in …"), and a delete of a page with such a file is refused whole before anything is set aside. A folder rename runs off the UI thread and is named after 2 s.
  - **Box API 0.17 (additive):** `DownloadingAttachmentStore` and `AttachmentDownload`; host-only `moveExclusive` `ask` and `walk`, and `folderWalk`.
- **Rationale:** an evicted attachment read by a copy was downloaded on the spot or copied empty; an iCloud folder rename with an evicted file in it can fail or detach the file.
- **Alternatives considered:** downloading everything before a copy (unbounded wait); copying placeholders (0189's "never copy a placeholder").
- **Known limits:** saves waiting behind a slow folder rename are not guaranteed through a crash; quitting during that wait is untested.

## 0197 — Export one box (desktop)
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-25-01, steps 1 and 2 of the reviewed note `2026-11-24-01-t4-export`); Box API 0.18; PNG export amended by 0202; extended by 0325 (notices)
- **Decision:**
  - **What.** *File → Export…* on desktop exports the one selected box. Formats by box: note and AI box as plain text, Markdown, HTML or PNG; drawing as PNG or SVG; image as its original or PNG; file box as its original; and, where a module gives an image, JPEG and a single-page raster PDF made by the app. An encrypted, disallowed or switched-off box can't be exported. Not on phones and tablets yet.
  - **Writing.** The file is written beside the target as a temp and published without replacing. A file of that name is replaced only after Noted's own "Replace <name>?" and only if it still has the content it had before the question; otherwise the previous file is kept aside and named, with *Put back*. Where hard links don't work (the macOS sandbox grants only the chosen file), a new file is created exclusively and a name that is taken is refused. Noted's own folders are refused as targets. Names are capped so every temp name stays within 255 bytes.
  - **Content.** Markdown escapes literal Markdown syntax, HTML escapes markup and carries a policy that loads nothing; links keep only `http`, `https` and `mailto` targets. Exported rasters are at most 4,096 px a side and 16 MP; an image over 100 MP is refused before decoding. AI-written markers are not exported.
  - **Box API 0.18 (additive):** `ExportFormat`, `ExportedFile`, `ExportContext`, `ExportRefused`, `BoxModule.exportFormats` and `export`, `BoxContext.offscreen`.
  - **Not built:** a device entry point (for the maintainer), Print preview and layouts of several boxes, a vector PDF (needs a dependency outside the delegated set).
- **Rationale:** a box's content could leave Noted only by copy and paste.
- **Alternatives considered:** `package:pdf` (not a Dart- or Flutter-team package); the system print dialog for PDF (not on every platform); overwriting with the save dialog's own confirmation (no check that the file is unchanged).
- **Known limits:** Windows asks twice before replacing (its dialog, then Noted's); an exported HTML page has no title; a large PNG may be decoded in full before it is scaled.

## 0198 — A binder whose file comes back; tests: a watchdog and the Android emulator job
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-25-01); amends 0192's test bullet
- **Decision:**
  - **Watchdog.** Every app test file runs under a watchdog isolate (`app/test/flutter_test_config.dart`) that names the test and its last step when a test has run 180 s and the test isolate hasn't answered for 30 s (`NOTED_WATCHDOG=0` turns it off). It uses `test_api` 0.7.12, pinned, as a dev dependency.
  - **Reload tests on CI.** A manual workflow (`reload-seeds.yml`) runs the iCloud reload test on Windows for a range of seeds, then one seed repeated. In the iCloud reload test a seed whose disposal hangs releases its storage coordinator, so it fails alone.
  - **Android emulator job.** CI installs the debug build on API 34, 30 and 26 emulators, saves a page, force-stops, relaunches and checks the text (0193).
  - **A binder disabled because its file was missing** is read again at the folder check once its file is on disk. A binder removed or replaced while it is being reopened stays as it is, and pages read for a binder removed meanwhile are forgotten.
- **Rationale:** a binder whose file came back stayed disabled until a relaunch; a hung test gave no name or step; one hung seed failed every seed after it.
- **Alternatives considered:** per-test timeouts only (they don't say where a test stopped).

## 0199 — A revision match is the same version only with the same content
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-26-01, from the reviewed note `2026-11-26-01-t3-revision-content`); amends 0053 and 0183; the three-way merge amended by 0203; self-referential base revisions amended by 0303
- **Decision:**
  - Two boxes with a `rev` are the same version only when the rev **and** the content are equal. Content means the type, the data version, the raw text of `data` and the snapshot text, compared byte for byte. Position, size, `conflicts`, the landed marker, device and time don't count. A box without a `rev` is matched on content alone.
  - The rule applies wherever a version decides a conflict-copy merge, a retirement, a settled record or a recovery delete:
    - the conflict-copy merge and its verification;
    - the consumed-copy re-check (0183);
    - lost-edit recording and landed repair;
    - *Keep mine* settling (0120).
  - The three-way merge (0051, `page_merge.dart`) is unchanged: it still treats an equal `rev` as the same version.
  - In a conflict-copy merge, an equal `rev` with other content records the copy's version in `conflicts`, like any other conflict.
  - **Known limit:** resolving such a conflict keeps rev R on both sides, so a later copy between the same two versions can raise it again.
- **Rationale:** another JSON Canvas editor that duplicates a box, or a sync client putting back an older file, keeps a box's revision with other content. Matching on revision alone could retire the only copy of a kept version.
- **Alternatives considered:** leaving it (rare, but a silent loss); comparing whole raw nodes (geometry would stop copies retiring after a move).

## 0200 — An open page saved to its own conflict-copy file: no merge inside a save, the original merged from outside
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-26-01, from the reviewed note `2026-11-26-01-t8-rev4`); amends 0053, 0183 and 0194; the refused own-file merge's state amended by 0208
- **Decision:**
  - **The case.** The open page's file is a conflict copy, for example `<id>-NOTED-MCP-x.canvas`, and its original `<id>.canvas` comes back.
  - **Inside a save.** The save's own check of its file does nothing: no merge, nothing listed or scheduled, and the save's expected bytes are unchanged. The save keeps writing the copy.
  - **From outside a save.** The merge runs from a check that is not part of the save chain: the copy's watcher event, the original's check, or the folder check. On iOS that is the iCloud change and the folder check. On Android it is a pull's file changes or the next launch; OneDrive places there are pull-only and never merge copies.
    - The screen, unsaved edits included, is merged with the original. The screen is the original side, so on an equal revision its header, box order and geometry win (amends 0053's "the page header is the original's"); AI access is still the stricter of the two.
    - The result is written at the original's path through publish-if-unchanged, read back, and its page id checked against the open page. Only then does the page save to the original.
    - The copy is kept in recovery and deleted only if unchanged. Its retirement mark (0183) also holds the screen's own edits since the last save, such as deleted boxes and settled conflicts, so a box deleted before the merge stays deleted.
    - A not-downloaded original is asked for and the merge waits.
  - **A refused own-file merge is not listed** (amends 0194's "the copy stays listed"): listing the page's own file would stop its saves. The page keeps saving to the copy. The original is listed as a duplicate once its own check runs.
  - **No job waits on itself.** No save-chain job waits for the chain's idle or `flush()`, or queues and awaits a chain job; no check job queues a check. Debug and test builds assert this where the wait or the queueing starts. **Known limit:** a job that awaits a future started elsewhere isn't seen.
- **Rationale:** the save of such a page awaited `flush()` on itself and stopped every later save of the page for the session. A merge from outside the save, which writes only checked bytes and closes nothing, can't lose the screen's edits.
- **Alternatives considered:**
  - closing the page, merging it closed and reopening it (could discard the only copy of unsaved edits);
  - deferring the merge to a job queued from the save (it waited on itself again);
  - leaving the case to the next launch.

## 0201 — Share and open a binder as a `.zip` (desktop)
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-26-01, from the reviewed note `2026-11-26-01-t6-binder-zip` revision 3 and its build rules); not on phones and tablets (iOS, Android) yet; the share's name checks amended by 0205; the binder file's `trackerProposals` amended by 0262; the binder file's `inboxState` amended by 0294
- **Decision:**
  - **Entry points:** File → Save binder as .zip… and Open binder from .zip…, and Save as .zip… in a binder row's menu.
  - **What a share holds:** one top folder named after the binder, holding the binder file and its copies, every page file (conflict copies included), every `*.assets` folder except set-asides, and `templates/`. Each file is copied byte for byte and never parsed (invariant 2), except that the binder file and its copies are shared without their top-level `trackerProposals` (amended by 0262), every other byte kept. Noted's own temporaries, links and other files are left out.
  - **Sharing:**
    - It refuses while edits in the binder aren't saved, while a file isn't downloaded, and when a folder can't be read.
    - Page, binder and template files are copied in short folder-locked reads. Attachments are read outside the lock.
    - A metadata-only check under the lock compares every listing and file stamp. A change means another round, up to three, then "This binder kept changing. Try again."
    - The finished zip is published like an export (0197): never replacing, with "Replace <name>?" and *Put back*, and not into Noted's own folders.
    - The key is taken out of the local copy of each file, never out of the binder's folder. A copy of the binder file that can't be read as a binder is left out of the zip and named in the result.
  - **Opening:**
    - The user picks the zip, then a parent folder outside Noted's folders (the default binder folder is allowed).
    - Everything is checked before anything is written. These are refused:
      - absolute paths, drive letters, `.`/`..` and empty components, names Windows can't hold, and names that are not UTF-8;
      - links and other special entries, case twins, duplicate names, and a file that is also a folder;
      - more than 20,000 entries, an archive over 1 GiB, over 2 GiB uncompressed, or a file over 256 MiB;
      - a zip with no binder file, or a binder file that is invalid, has a duplicate key, or is already listed.
    - It extracts into a hidden folder, creating each file exclusively and checking its CRC. The binder file and its copies are written without `trackerProposals`. The binder file is written last, with AI access set to Guarded, then read back and verified.
    - The folder is renamed into place without replacing, adding " (2)" and so on; a busy rename is retried for about 5 s. Then the binder is added through the normal path.
    - On a failure, only files still holding the bytes written are removed; anything else is kept and named.
  - **AI access:** an opened binder is Guarded. A binder shared as Open or Privileged opens as Guarded, and the notice says "AI access was set to Guarded."
  - **Known limits:**
    - opening a share of a binder already listed on this device is refused;
    - a crash during an open leaves the hidden staging folder;
    - pages whose ids are in another binder are listed as duplicates;
    - a file rewritten in place with the same size and time between stamps isn't seen.
- **Rationale:** the scope's "sharing and opening a binder as a plain `.zip` of its folder", without parsing box data, and without an opened archive overwriting, escaping its folder or loosening AI access.
- **Alternatives considered:**
  - `package:archive` (not a Dart or Flutter team package);
  - extracting straight into the chosen folder (a half-extracted binder could be discovered);
  - holding the folder lock for the whole share (design revision 1: it stalled every save, and on Windows an unlocked read made saves fail).

## 0202 — A folder that can't be listed is never treated as empty
- **Date:** 2026-11-26
- **Status:** Active (the build team (PM), run 2026-11-26-01, Codex run-diff 2026-11-26 R-1 and R-2); amends 0196 and 0197
- **Decision:**
  - **Folder walks.** A folder whose listing fails counts as holding a file that isn't downloaded, on every platform, so every guard that reads the walk refuses: the Apple move and delete guards, page copies, templates and the binder share. A folder that is gone (its error code says so and nothing is at its path) is skipped.
  - **Wording.** In page copies, templates, the Apple delete guard and the binder share, when the only problem is a folder that can't be read, the refusal says so ("A folder can't be read, so it was not copied.", "A folder of this page can't be read.", "A folder of this binder can't be read. Nothing was saved."), and no download is asked for. The Apple move guards still ask for it and report the move as busy.
  - **PNG export (amends 0197).** An image box's PNG export goes through the same raster limits as JPEG and PDF. It is passed through unchanged only when its header is valid and within 4,096 px a side and 16 MP. Otherwise it is decoded within the caps, or refused over 100 MP. *Original* is unrestricted.
- **Rationale:** a failed listing let a folder holding an evicted file be renamed; a large PNG bypassed the export caps.
- **Alternatives considered:** refusing only in Apple mode (other platforms would still treat a failed listing as empty); refusing every PNG over the caps (stricter than JPEG and PDF for the same image).

## 0203 — The three-way merge compares content under an equal revision
- **Date:** 2026-11-29
- **Status:** Active (the build team (PM), run 2026-11-29-01, from the reviewed note `2026-11-29-01-t3-merge-same-rev` revision 1.2); amends 0051, 0121 and 0199. Amended by the build team, run 2026-12-20-01: content decides
- **Decision:**
  - **Content decides (amended by the build team, run 2026-12-20-01).** In the three-way merge (0020, 0051) a side changed a box's content when its content differs from the base's: the type, the data version, the raw text of `data` and the snapshot text, byte for byte (0199's rule). Against the base, the `rev` alone doesn't count, so an edit reverted to the base's content on one side counts as unchanged (`page_merge_test.dart`, "mine edited and reverted (new rev, base content), theirs same rev other content: theirs is taken (0203)"), and a layout-only new revision is no content change (0255; `layout_merge_test.dart`, "a layout-only rev on both sides is no content conflict, even without a merging codec"). A box added on both sides, with no base, still compares `rev` and content. Position, size, `conflicts`, the landed marker, device and time don't count.
  - **An edit made outside Noted is never merged away by a codec (amends 0121).** When both sides changed a box and either changed its content while keeping the base's `rev` (a missing `rev` on both counts as kept), the box type's `merge` is not tried: the box is conflicted, this side kept and the other recorded in `conflicts`. Edits made in Noted always mint a new `rev`, so their merges are unchanged.
  - **Known limits:** the recovery check can report a lost edit, and keep the entry listed, when an entry changed only a box's non-content fields and the file's same-rev content is taken (no loss; also true today with a new rev). A snapshot-only outside edit of a box this device can run is taken but not shown, and the next edit in Noted rebuilds the snapshot (also true with a new rev).
- **Rationale:** another JSON Canvas editor can change a box and keep its `rev`; comparing revisions alone dropped that edit with no conflict record. The box type's `merge` sees only `data`, so it would also drop an outside change to the snapshot text, alone or with a reformat of `data`.
- **Alternatives considered:** leaving the merge revision-only (a silent loss); a content-only codec exception keyed on unchanged `data` bytes (misses a text edit with a `data` reformat).

## 0204 — Undo and redo never revert over a change made elsewhere
- **Date:** 2026-12-01
- **Status:** Active (the build team (PM), run 2026-11-30-01, from the reviewed note `2026-11-30-01-t2-undo-outside` revision 3). Extended by 0265. Late steps of an eraser and the first known limit amended by 0370; typing after an undo: 0371.
- **Decision:**
  - **The rule.** A page undo or redo step puts back a value only if the page still holds what this window last left there. When a change made elsewhere has replaced that value, the step is refused: nothing is reverted or written, and Noted says "Not undone: this was changed elsewhere since." (or "Not redone: …"). The other version stays on the page.
  - **"Elsewhere"** is everything that reaches the open page from outside this window: a merge of the page's file (another device, another editor, the MCP server writing while Noted was closed, a conflict copy, the page's own conflict copy) and a header read back after a write to the page while it was closed. This window's own edits, recorded or not (typing in a note box included), and AI writes made through the app are not.
  - **What each step expects.** Each step names the values it puts back, compared by their stored bytes: a whole box (resolving a conflict, AI and attachment replacements, adding or deleting a box); a box's revision and content (a module's edit); its bounds; its landed marker; its place in the z-order; the page background.
  - **Late steps.** A step whose earlier state was captured before the outside change and recorded after it (a drag, an eraser stroke, an eraser that empties and deletes a box) is refused the same way. *(Amended by 0370: an eraser drag gives back what only this window erased.)*
  - **Groups.** Steps made together are refused together, except where they are independent (several boxes' replacements in one step, a drag's bounds and landed marker): then only the changed parts are refused and the rest undoes on the next press.
  - A refused step is dropped; earlier steps on other values still undo. Undo history is still memory only.
  - **Known limits:** after a merge into a box during an eraser drag, that drag's erase of the box can't be undone *(0370: now only the strokes that Noted can't tell were erased here)*; an outside move of a box blocks the undo of its conflict resolution; an outside reorder that keeps a box next to the same neighbour isn't seen.
- **Rationale:** a step that put back a whole box, removed an added box or replayed a content diff could revert another device's or editor's change, or drop a conflict's other version, with no conflict and no notice.
- **Alternatives considered:** conflicting instead of refusing (only boxes and content have a conflict form, and a conflicted undo would need its own undo); storing each step's expected values (would refuse after this window's own typing).

## 0205 — A binder `.zip` share refuses what the open would refuse
- **Date:** 2026-12-01
- **Status:** Active (the build team (PM), run 2026-11-30-01, task 3); amends 0201
- **Decision:** before anything is written, a share runs the open's checks over the names it will put in the zip, in the open's order, after the size and count limits: names that are not UTF-8; names Windows can't hold, reserved names, `.`/`..` and empty components; case twins, a name twice (including two files that give the same name) and a file that is also a folder. It also runs the open's binder-file checks on the copy it zips: a duplicate key, or a file that can't be read as a binder. A refusal uses the open's message ("This .zip can't be opened as a binder: …"), and nothing is left behind.
- **Rationale:** a share could say "Saved" for a zip that every open refuses.
- **Alternatives considered:** leaving out the files with such names (a share that silently isn't the binder); leaving it (rare: Noted's own names are safe).

## 0206 — A kept file leaves recovery only while its copy in the page folder still holds it
- **Date:** 2026-12-01
- **Status:** Active (the build team (PM), run 2026-12-01-01, task 2, from the reviewed note `2026-12-01-01-t2-landing-recheck`, revision 3.1; Codex area-data-integrity R-1); amends 0124 "Replay" and 0172 "Landing kept attachments"
- **Decision:**
  - **Landing kept files:** each kept file in recovery is deleted through `deleteFileIfMatches` with its own identity, and only while its target in the page's assets folder holds the same content, checked synchronously right before the unlink (placeholder, then a regular file, then length, then hash), as 0186 checks a move's copy. A target that changed, is missing or can't be read keeps the kept file, says so ("…a copy in the page folder changed before the kept one could be removed; both are kept" or "…could not be checked; the kept one stays"), and the landing is tried again; a target that isn't downloaded is asked for. The folder is removed only when every file went.
  - Names a crashed delete left as `-recovered-` or `-conflict-` copies in a kept folder are not landed; they keep the folder and are listed.
  - **Landing leftovers:** a complete duplicate temp of an attachment is deleted only while its target holds the same content at the unlink.
  - **Not covered** (same class, queued): recovery entries retired because the page holds them, the sync engine's move keep, a move rollback's `removeCreated`, and `copyAttachmentFile`'s own copy.
- **Rationale:** a check followed by awaits and then a delete by path can remove the only good copy when sync replaces the target in between.
- **Alternatives considered:** a metadata stamp at the unlink (passed by a same-size rewrite with its time put back); re-checking once before the delete (leaves the gap the primitive's final check closes).

## 0207 — A save never puts a page over a file newer than the page
- **Date:** 2026-12-01
- **Status:** Active (the build team (PM), run 2026-12-01-01, task 1, from iCloud reload seed 17); amends 0051, 0070 and 0137
- **Decision:**
  - **Base with the page.** A save's expected file text is captured with the page it saves, in one synchronous step. A queued save carries the text its page was taken against (the page's last-read text when the known file is ahead of it, and "no file" when none was known). A refused save, a leave that times out and a save that fails before writing keep that page in recovery with that base, never with the newest known text.
  - **The open page.** Before a save of the open page expects the known file, a known text the page hasn't taken in is merged into it first (three-way against its last-read version).
  - **A page that is no longer open**, including one that closed while its save was reading the folder, expects exactly the text its page was queued against: a file that moved on refuses the save, and the page is kept in recovery and replayed three-way.
  - An own-copy merge replaces a pending save of the older page with the merged page.
- **Rationale:** a save that paired an older page with a newer expected file passed its check and replaced another writer's change (seed 17: a version copy merged, then a save of the page as it was before the merge landed over it).
- **Alternatives considered:** checking at replay that a base is an ancestor of its page (covers recovery only, not the save); one save per page at a time (a larger change to how saves are chained).

## 0208 — A conflict copy that couldn't be merged keeps a typed pending state with a retry trigger
- **Date:** 2026-12-02
- **Status:** Active (the build team (PM), run 2026-12-01-02, task 3, A1); amends 0194 and 0200; typed duplicate rows amended by 0215; a copy whose first check ends early amended by 0228; a copy whose original can't be told amended by 0232
- **Decision:**
  - Each conflict copy that is not merged yet has one pending state: a kind (transient, versions pending, not downloaded, still downloading, duplicate, permanent), a cause for permanent ones (the copy is bad, the merge would drop data, the original is bad), and the triggers that retry it (the copy changes, the original changes, the folder check, the duplicate resolves). Retries and the download ask go by kind, never by the row's text.
  - After a merge is published, a valid page read back that differs (another writer replaced it) is transient: the copy stays and is merged again at the next folder check or change of the original. A read-back that doesn't parse, is another page's or is of a newer format is "original bad", retried when the original changes. A merge that would drop data is refused before publishing, as before.
  - Transient items are retried with no limit. A missing or unreadable original at read or read-back is transient.
  - A refused own-file merge (0200) is recorded in the same state but stays unlisted, only while that file is the open page's own copy.
- **Rationale:** a changed read-back after a closed page's merge was a permanent error, so the copy left every retry and the live page lacked content a restart merged (Codex diagnose, 2026-12-01).
- **Alternatives considered:** a retry limit that turns transient items permanent (leaves a stuck row with no trigger); excusing any reload superset in the tests (hides real retry failures).

## 0209 — A page with no base merges an arriving file as replay does
- **Date:** 2026-12-02
- **Status:** Active (the build team (PM), run 2026-12-01-02, task 2, B6); amends 0053 and 0121
- **Decision:** when the open page has no base (today only a recovery preview), an arriving file is merged as recovery replay merges a base-less entry: as a conflict copy, the file's header winning and the stricter AI access kept (0053, 0183). A preview is rebuilt from the file and its waiting entries. The base, the known file text and the screen change together only after the merge succeeds; a failed merge changes nothing and the next check or save retries, and a save over a known text it couldn't take in is kept in recovery.
- **Rationale:** the old path moved the base to the arriving file and left its boxes unapplied, so a later save could treat them as taken in.
- **Alternatives considered:** a three-way merge against an empty base (a new no-base rule that kept the screen's header and ignored revisions).

## 0210 — A delete justified by another copy re-checks that copy, and an uncertain copy is kept
- **Date:** 2026-12-02
- **Status:** Active (the build team (PM), run 2026-12-01-02, task 4, B2–B5); amends 0130, 0131, 0156 and 0172; recovery entries across reopenings amended by 0214; "Limits" amended by 0226; amended by 0371
- **Decision:**
  - **Checked deletes** end with a full read of the file being deleted, synchronously before the unlink, so a same-length rewrite with its time put back is kept. This narrows, and does not close, the gap with another process.
  - **Sync move keep:** the keep is deleted only while the new path, the old path, a restored or `-recovered-` copy, or the base blob still holds the snapshot. With no holder the move is cleared and the keep is retained and reported; the sweep keeps every complete keep. A keep set aside under its aside name keeps the move pending.
  - **Attachment copies:** a published copy is checked against the bytes published; when its source changed meanwhile, both are kept and the message names the copy. A move or template rollback deletes a copy only while its source still holds it (and, for templates, while no other copy of the template and no binder change needs it); a copy whose source changed, is missing, not downloaded or unreadable is kept and named.
  - **Recovery entries** that a page justifies are deleted only while the page still holds what was saved, read at the unlink. A refused retirement is retried, never reported as settled; within a session its entry is not replayed again, and it is kept from later saves into recovery.
- **Rationale:** each of these deleted a file because another copy had held the same bytes moments earlier, which another writer can change (independent review, 2026-12-01).
- **Alternatives considered:** quarantine folders and a retention policy (new saved state; for the maintainer); keeping everything until the user removes it (unbounded growth).
- **Limits:** a retained keep or copy stays until the user removes it. After a restart a kept recovery entry is merged again (0137): remembering its settlement needs a recovery-format change.

## 0211 — The MCP server reads and writes only box data versions it supports
- **Date:** 2026-12-02
- **Status:** Active (the build team (PM), run 2026-12-01-02, task 5, C1 and C2); applies invariant 2. Amended by 0331 and 0332 (a separate table of types that are only read)
- **Decision:** the server keeps a table of box types and the data versions it renders (version 1 for every module today). A box outside it is never decoded: reads and search show the existing placeholder, a conflict with an unsupported version is listed as unavailable, and a closed-app write is refused before decoding, both before taking the write hold and again on the bytes it re-reads. A test fails when a module's data version and the table differ.
- **Rationale:** reads, search and the closed write decoded future versions before checking them.
- **Alternatives considered:** a shared gate in `noted_core` (the server can't import the box modules).

## 0212 — Markdown tables are split by the per-note table limit
- **Date:** 2026-12-02
- **Status:** Active (the build team (PM), run 2026-12-02-01, task 6); applies 0191 to Markdown imports
- **Decision:** an imported Markdown table over 0191's per-note limit (2,000 cells or 256 KiB) is cut by rows with its header repeated, before the blocks are grouped into notes, by the same rule as spreadsheet tables. Cell content and styles are kept.
- **Rationale:** Markdown imports produced one table of any size, over the limit (independent review, 2026-12-02).
- **Alternatives considered:** rebuilding the table as plain cells through the spreadsheet path (loses bold, links and other styles).
- **Limits:** a single row over the limit gets a note of its own and can exceed it, as in a spreadsheet; Markdown tables have no column cap, so a table more than 1,000 columns wide, or one cell over 256 KiB, still makes an oversized note.

## 0213 — MCP merge requests never decode a box type the page disallows
- **Date:** 2026-12-02
- **Status:** Active (the build team (PM), run 2026-12-02-01, task 5); applies 0166 to the MCP server
- **Decision:** `merge_requests` lists a conflicted box whose type the page or binder disallows as unavailable ("its box type is not allowed on the page") and never decodes either version. The allowed types are read strictly: a type is disallowed when any copy of the page or of a page above it, including same-folder conflict copies, or its binder disallows it, and a folder listed both as a standalone folder and as a binder passes the union down the tree; when such a binder file can't be read, every switchable type is treated as disallowed. The note type is always on (0111). Reads, `read_box` and search still show such boxes (0111); closed writes to them were already refused.
- **Rationale:** merge requests decoded a disallowed box, which 0166 forbids for AI merge requests.
- **Alternatives considered:** also hiding such boxes from reads and search (contradicts 0111; for the maintainer); using only the first copy of each page (less strict than AI access, which treats several copies as unsure).

## 0214 — A superseded recovery entry follows its page across reopenings while the file holds what was published
- **Date:** 2026-12-02
- **Status:** Active (the build team (PM), run 2026-12-02-01, task 2); amends 0210 ("Recovery entries"); "Limits" amended by 0226
- **Decision:**
  - A recovery entry whose retirement was refused after its save landed (superseded, 0210) stays superseded when its page is left and opened again, as long as the page opens from the exact text that save published; later saves that land and read back as written then carry the mark, so a box deleted after reopening stays deleted.
  - Any other text, whether the page is opened from it or an open page takes it in from outside (a moved, changed, put-back or retitled box or header), drops the mark: the entry is settled under 0156, never retired against that text. A file whose only change is its time keeps the mark.
  - An open page's read-back after merging a conflict copy that isn't a page, is a newer format or holds another page is "original bad" (0208), as for a closed page.
- **Rationale:** reopening lost the mark, so a later local delete was settled as an outside overwrite and the box came back flagged (independent review, 2026-12-02); keeping the mark against outside text let a retirement delete the only copy of an edit.
- **Alternatives considered:** keeping the mark while every published box survives, or survives unchanged (a box the entry deleted, or a header, could come back from outside unflagged).
- **Limits:** memory only; after a restart a kept entry is merged again (0137, 0210).

## 0215 — An original that arrives behind its copies takes its page back
- **Date:** 2026-12-03
- **Status:** Active (the build team (PM), run 2026-12-03-01, task 2, from the reviewed note `2026-12-02-01-t1-original-behind-copies` revision 4 with its written fixes, built under the PM chat's design rule for that run; the automatic-promotion rule decided by the maintainer's PM chat); amends 0149, 0171 and 0208; restart ranking amended by 0223
- **Decision:**
  - **A copy-shaped file in place of its original (amends 0149 and 0171).** When a page is shown from a file named as a copy because its original was away, chosen automatically by a scan or promoted by `_promoteDuplicate`, the original takes the page back when it arrives: the page is re-pointed to the original, the copy files become the page's copies and merge into it. A user's own choice of a copy-shaped file keeps the page for the session (0149). The automatic choice and its pins are memory only.
  - **Open pages.** An open page shown from an automatically chosen copy accepts its arriving original through the own-file merge (0200); a user's choice still refuses it.
  - **Closed merges publish at the original's path.** A closed page's conflict-copy merge writes and reads back at the original's exact path, checked against what it read (0128), and always updates the conflict flag and search afterwards.
  - **Typed rows (amends 0208).** Rows for the copies carry the page id; `duplicateResolved` fires when the original is registered; a page under a delete hold is skipped; a location that is locked keeps the typed rows until it opens.
  - **Backstops.** The changed event, the scan's verdict and each folder check re-run the give-back; the folder check reads a candidate original under its folder's lock (0157).
- **Rationale:** a crash or sync order could leave a page's original arriving after its copies; the copies kept the page and the original was listed as a duplicate, so its content was hidden until a reload (seed 38, `2026-12-02-codex-seed38-diagnose` R-1).
- **Alternatives considered:** letting a user's copy-shaped choice yield too (it overrides an explicit choice); ranking `<id>.canvas` first in every scan (changes 0137/0150 ranking; not taken).
- **Limits:** after a restart the scan picks among same-id files by listing order (0137, 0150): with an ordinary same-id file present, P can show that file's content and the original is listed as a duplicate. Nothing is lost. `PageStore.scan` clears its paths before its reads, so an open during a scan can read the original under the copy's registration (pre-existing).

## 0216 — A pending or held delete keeps its page's id from other files
- **Date:** 2026-12-03
- **Status:** Active (the build team (PM), run 2026-12-03-01, task 3, from the reviewed note `2026-12-01-02-t6-promotion-delete-hold` revision 4 with its written fixes, built under the PM chat's design rule for that run); amends 0137 and 0149 (closes 0149's known gap); publication re-checked by 0220; attachment expiry amended by 0221; restart ranking amended by 0223; what ends the hold amended by 0369
- **Decision:**
  - **The hold.** From the moment a delete of page P starts until it can no longer be undone (the Deleted bar closes, a location handler drops it, or quit) *(0369: a location handler no longer ends it)*, no other file holding P's id is registered, promoted, adopted or merged as P. Such a file is listed as a duplicate. The delete in flight counts as held by its membership in the delete's own record, not by the save chain's busy marks.
  - **Bound to the file it read.** The delete reads and removes the file P was registered at when it started (B, its real path), checked against what it read; a rescan during the delete can't redirect the removal to another file with the same id.
  - **Undo restores at B.** Undo publishes P back at B (or, when B is taken, the path the restore resolves), pins the store to it, and reads it back there; an edit after Undo is saved in P's file, never in the duplicate. A closed-page save queued before the delete writes only at the path it was queued against.
  - **Adoptions undone.** A store adoption of B made for the hold is undone on every exit of the delete when no choice or pin replaced it.
  - **After the hold.** The drain gives up B under 0149's later folder check and promotes the duplicate as usual. The attachment expiry keeps P's set-aside while P is unlisted and a file is listed as P's duplicate or being promoted, without counting against the expiry's kept-run limit. At quit the drain and the expiry share the quit limit; what is left is kept.
- **Rationale:** during the hold a same-id duplicate took P's place; Undo then merged P into it, or the post-Undo edit was saved into it and a restart showed P without it (GPT reliability review B10; `2026-12-02-codex-design-review-4` R-2).
- **Alternatives considered:** letting the hold end when the delete's own location goes away (kept: the location handlers hand the page to the drain, and nothing is lost) *(0369 rejects this: Undo then has nothing to put back, and the page is lost)*; persisting the choice across restarts (a format change, the maintainer's).
- **Limits:** after a restart the choice and pins are gone (0137): with a chosen file B and another file A at `<id>.canvas`, the scan picks by listing order, so P can show A's content with B listed as its duplicate (B keeps P's edits). Recovery replay of a rollback's pages lands at `pathFor(P)` (a 0053 merge). The MCP server can serve A as P during a hold, from saved files. A kept set-aside is retried by a check in the deleted page's own location.

## 0217 — Attachments an Undo couldn't put back are put back later, also after quit and restart
- **Date:** 2026-12-03
- **Status:** Active (the build team (PM), run 2026-12-03-01, task 4, from the reviewed note `2026-12-01-02-t6-undo-attachments-quit` revision 4 part 1 with its written fix, built under the PM chat's design rule for that run; in-place set-asides kept out of the scan by the maintainer's PM chat); amends 0136 and 0186
- **Decision:**
  - **One put-back path.** Undo, the retry, the expiry's restore and a rollback put a page's set-aside attachments back through one path with an explicit target; it holds the page (a delete or move of it is refused with "This page's attachments are being put back. Try again in a moment.") and ends as moved, done, transient or incomplete.
  - **Owed folders are retried.** A put-back that couldn't finish leaves the folder owed: it stays out of the expiry and the stray-folder move, and is retried at every folder check and after a check of the page's file; a retry that keeps getting the same refusal with no file change backs off to folder checks only.
  - **The `deleted-attachments` scan (amends 0186).** At load and at the end of every folder check, folders under `deleted-attachments` whose page is listed are put back. This replaces 0186's "left aside after a kill until the user moves it" and "kept by three runs of the check stays for good" for those folders. In-place `<id>.deleted-<hex>.assets` folders are never scanned: they sync, and their names can't say which device made them.
  - **Only verified end states are remembered.** A folder whose remaining files each have a verified differing target (both sides read) is skipped until its files change; a read, download, lock, rename or move failure stays retryable without a file change. A scan whose listing was slow pauses the next scan for 20 s unless it left something to retry or the listed pages changed.
  - **Notices.** After a put-back: "The images and files of <names> were put back after a delete." Once per session for a folder that can't be put back yet: "…could not be put back yet. They are still saved in <path>." At quit, a dialog lists folders still owed (`deleted-attachments`: put back at the next start once the page is there; in place: not put back automatically).
- **Rationale:** a failed Undo, a kill or quit during a delete left attachments only in a set-aside folder that nothing put back (GPT reliability review B7/B8; `2026-12-02-codex-design-review-4` R-3).
- **Alternatives considered:** a persisted owed record (marker name, JSON per batch or a recovery field; accepted as not built, part 2, the maintainer's PM chat 2026-12-02); scanning in-place set-asides (the maintainer kept them out).
- **Limits:** in-place set-asides after a restart are retained under their names, named in the exit notice at a quit, otherwise found only in a file browser (0151); attachments of an unlisted page are retained but only discoverable in a file browser; a folder can go back beside a newer version of its page that no longer uses its files; copy-and-keep duplicates stay in the set-aside; non-hash names are byte-compared; a permanently differing folder is reported once per session (so at every launch); a backed-off retry waits for the next folder check, and a scan pause can delay a put-back by up to one folder-check interval or 20 s in narrow orderings.

## 0218 — A closed-page conflict merge checks that the original still holds the copy's page
- **Date:** 2026-12-04
- **Status:** Active (the build team (PM), run 2026-12-04-01, task 1, from the reviewed note `2026-12-03-01-t1-merge-original-id` with its written test fixes, approved by the maintainer's PM chat); amends 0053
- **Decision:** right after a closed-page conflict merge reads and parses the original, it checks that the original's page id is the copy's. If not, nothing is merged or written: the copy is kept and listed as pending ("the page file holds another page"), and it is merged when the original holds its page again. A recovery re-check that redoes such a merge keeps its entry with the same problem.
- **Rationale:** a sync client can replace the original with another page's file between the copy being found and the merge reading it; the merge then wrote the copy's boxes under the other page's header (`2026-12-02-codex-area-data-integrity` R-1).
- **Alternatives considered:** relying on the checked write (it compares against the bytes just read, which are the other page's).
- **Limits:** none new; a page file replaced by another page's bytes leaves that page without a file of its own until the bytes return (existing listing).

## 0219 — Legacy recovery migration deletes old files only while they hold what it converted
- **Date:** 2026-12-04
- **Status:** Active (the build team (PM), run 2026-12-04-01, task 2, merged from `run/t4-legacy` with the maintainer's approval (2026-12-04) of removing the four raw-delete entries from the delete-sites test); amends 0070 and 0124; lone files, partner delete and Limits amended by 0230
- **Decision:**
  - Converting an old `.json` + `.canvas` recovery pair deletes each old file only through the checked delete, against the bytes the migration read; a lone old file is read first and deleted the same way. Set-aside old files are swept back before migrating, at listing and before a write.
  - When the first old file was replaced (it now holds other bytes) and its delete was refused, the partner is still removed against the bytes read, so the next start never pairs it with the replacement. A busy folder, an I/O error or a first file left set aside keeps both files, and the next start retries.
- **Rationale:** the migration deleted old files with plain deletes, so a file replaced after conversion was deleted without being preserved (GPT reliability review B1).
- **Alternatives considered:** keeping the plain deletes behind an existence check (still deletes a replacement).
- **Limits:** a replacement made before the migration's first read, or after both files were kept by a transient failure and before the next start, looks like an original pair and is treated as superseded by a later entry. Recognising it needs a persisted marker (a new on-disk state). *(Replaced by 0230's Limits.)*

## 0220 — A conflict-copy publication re-checks the delete hold up to the moment it replaces the file
- **Date:** 2026-12-04
- **Status:** Active (the build team (PM), run 2026-12-04-01, task 3); amends 0216
- **Decision:** a closed-page conflict merge and an open page's own-copy merge re-check 0216's delete hold after taking the folder lock and again synchronously right before the operating system replaces the file. If a hold started while the publication waited, nothing is published, the original is put back, and the copy is kept for after the hold. Other writes are unchanged.
- **Rationale:** the hold was checked only before the write waited for the folder lock and its storage steps, so a delete starting meanwhile let another file holding the page's id receive the merge (`2026-12-03-codex-run-diff` R-1).
- **Alternatives considered:** taking the folder lock when a delete's hold starts (a larger change to the delete).
- **Limits:** after "let go" on a delete that refused an open page's own-copy merge, the original is listed again only at the next rescan or restart. Nothing is lost.

## 0221 — Attachment expiry re-checks for a later duplicate before each file
- **Date:** 2026-12-04
- **Status:** Active (the build team (PM), run 2026-12-04-01, task 4); amends 0216
- **Decision:** before each set-aside attachment file is deleted, the expiry checks again that no file is listed as the deleted page's duplicate or being promoted. If one is, the file is kept and the run stops as busy: it doesn't count against the kept-run limit, and the record is retried at a later check.
- **Rationale:** the check ran only when a record's expiry started; a duplicate arriving in another joined folder during the file loop let the only attachment copies be deleted (`2026-12-03-codex-b10-premerge` R-1, later arrival; `2026-12-04-codex-t4-expiry-premerge` R-1).
- **Alternatives considered:** waiting for every joined folder's check before expiring (delays every expiry).
- **Limits:** files deleted before a duplicate is listed are gone, as before; the record is retried by a check in its own location only; a refusal because the page is busy or listed again still counts as a kept run.

## 0222 — Attachment conversion checks the page's disallowed types before each box
- **Date:** 2026-12-04
- **Status:** Active (the build team (PM), run 2026-12-04-01, task 5); amends 0166
- **Decision:** "Embed attachments" and "Move attachments to folder" re-read the page's disallowed box types before each box, after the previous box's file work. A box whose type became disallowed is left as it is: not decoded, not converted, not counted, and its files are not named in the notice. A box converted before its type became disallowed is not committed.
- **Rationale:** the conversion kept the set of disallowed types from its start, so a type disallowed by sync during a long conversion was still decoded and converted (invariant 2, 0111; `2026-12-03-codex-area-invariants` R-1).
- **Alternatives considered:** cancelling the whole conversion when the settings change.
- **Limits:** a box whose type is disallowed while its own file work is running has already been decoded; its result is discarded, and files its module wrote stay unreferenced in the folder.

## 0223 — Which same-id file in a folder is the page: the session's file, then `<id>.canvas`
- **Date:** 2026-12-04
- **Status:** Active (the build team (PM), run 2026-12-04-01, task 6, the default the maintainer's PM chat chose (option b) on 2026-12-04); amends 0137, 0150, 0215 and 0216; a page that Noted moved: 0369
- **Decision:**
  - When two files in one folder hold the same page id, a scan ranks: a file chosen in this session (0137, 0215's pins, 0216's held file), then the file the page is registered at in this session, then the file named `<id>.canvas` (without case on Windows), then listing order. The others are listed as duplicates, as before; conflict-copy names are still copies.
  - At a fresh launch nothing is registered, so `<id>.canvas` is the page on every filesystem. During a session a rescan, a folder check or a folder coming back keeps the open page on its file. A closed page re-sorts like a reload when its binder or folder comes back.
  - The MCP server already prefers `<id>.canvas`; a page with more than one file stays Guarded (0150).
- **Rationale:** after a restart the listing order decided which file was the page, which differs between NTFS, ext4 and Android, so P could show another file's content (`2026-12-02-codex-design-review-3` R-2).
- **Alternatives considered:** persisting the session's choice (a format change, the maintainer's); keeping listing order.
- **Limits:** a file chosen in a session and not named `<id>.canvas` is forgotten at a restart (0137, 0216) *(0369: unless Noted moved the page there)*: P then shows `<id>.canvas`, with the chosen file, holding its edits, listed as a duplicate. The MCP server compares `<id>.canvas` with case on Windows.


## 0224 — Fit all fits all content, below the manual zoom minimum
- **Date:** 2026-12-04
- **Status:** Active (the build team (PM), run 2026-12-04-02, task 4; the default the maintainer's PM chat chose on 2026-12-04); amends 0003 ("zoom limits") and 0083 ("Limits")
- **Decision:**
  - Fit all computes its scale from the content bounds and may go below the manual minimum, down to a floor of 0.5% (about 200 view widths of content).
  - Manual zoom-out (Ctrl+wheel, Ctrl+-, the toolbar, a pinch) still stops at the manual minimum (10%, or higher where the bounded area fills the view, 0003). From a view below the manual minimum, zooming in works from the current scale; zooming out does nothing. A pinch started there can return to its start scale, never further out.
  - Showing a box (find, reveal) may also go below the manual minimum for a box too large to show whole at it.
  - The zoom readout shows one decimal below 1% ("0.5%"), a whole percent otherwise.
- **Rationale:** content wider than about ten screens could not be fitted, so Fit all did not do what 0003 names (`2026-12-04-codex-area-spec-drift` R-1).
- **Alternatives considered:** lowering the manual minimum too (zoom-out past 10% is rarely wanted and loses the readable floor); no floor (a scale near zero on a page with a far-away stray box).
- **Limits:** a page wider than the floor allows is fitted at 0.5% and is not fully in view.


## 0225 — The AI link proves the app before any code is sent: `ai-link/3`
- **Date:** 2026-12-04
- **Status:** Active (approved by the maintainer on 2026-12-04; details decided by the build team (PM) from the reviewed note `2026-12-04-02-t3-ai-link-handshake`, run 2026-12-04-02, task 3); amends 0106 ("Local link"), 0108 and 0115 (the approval question), 0110 ("Link protocol"), 0116 ("Is Noted running?", "Code") and 0144 (what "its link answers" means). Extended by 0264.
- **Decision:**
  - **File.** `ai-link.json` is `{"format":2,"port","pid","secret"}`: a random 32-byte secret, new at each launch, that is never sent. The app writes it through a temp file and rename and deletes it on exit only while it holds this launch's secret.
  - **Handshake.** The app greets with the version only (`{"noted":"ai-link/3"}`). The client sends a hello with a fresh random 32-byte challenge; the app answers with the HMAC-SHA256 of the challenge and the port, keyed by the secret. The client compares it in constant time and only then sends the request on the same connection. The client gives greeting and proof one 2 s deadline after connecting; the greeting, hello and proof lines are at most 4 KiB, and the request stays at 1 MiB (0110). The app sends nothing but the greeting until one well-formed hello arrives, and drops a connection that sends a request first, a second hello, or bytes before the proof is written.
  - **Versions.** A client never sends a code to another version. With a link file that isn't a usable format 2, the server reads the greeting only and sends nothing: another `ai-link/N` greeting tells the AI that Noted and the AI server are different versions; anything else is "not running".
  - **Second guard (0116).** With the running lock free, Noted counts as running when the link's port greets with another `ai-link/N`, or with `ai-link/3` and a valid proof, or with `ai-link/3` and no usable format-2 secret in the file. The guard only decides that Noted counts as running, so no closed-app read or write happens; it never authenticates a request.
  - **Approval wording.** The question names the client as unverified: `An app that says it is "<name>" wants to …`; with no name it stays `An AI app wants to …`.
  - **Code.** `noted_core`'s `ai_link.dart` may use `crypto`'s `Hmac` and `sha256` (besides the code-hash library); the challenge comes from `ids.dart`'s secure random helper. The MCP server holds no key that unlocks data: the link secret only proves the app.
- **Rationale:** the app greeted every connection with the nonce before any check, so after a crash a process on the port could replay it and receive codes (invariant 4; approved 2026-12-04).
- **Alternatives considered:** the server proving itself to the app (the app does not hold the codes' secrets); keeping the nonce and binding it to the PID (a PID is reused).
- **Limits:** any account that can read the data folder can read the secret (on Linux, other local accounts under the default umask). An `ai-link/2` server with an `ai-link/3` app whose running lock isn't held sees Noted as closed. The proof assumes only the app can listen on its port while it runs, so nothing can relay to the live app; on Windows this needs an exclusive bind (`SO_EXCLUSIVEADDRUSE`), verified at Dart 3.13.7; macOS and Linux are not verified.


## 0226 — A recovery entry records that it landed, so a restart neither merges it again nor brings back an old twin
- **Date:** 2026-12-04
- **Status:** Active (the recovery-format change, a key in the entry, approved by the maintainer on 2026-12-04; details decided by the build team (PM) from the reviewed note `2026-12-04-02-t2-landed-marker`, run 2026-12-04-02, task 2); amends 0137 ("Quit-time trade-off"), 0142 ("Re-keying"), 0156 and 0158 ("Limits"), 0210 and 0214 ("Limits"); "Settle and superseded marks" (re-keys) amended by 0227; "Limits" (consumed conflict-copy marks) amended by 0277
- **Decision:**
  - **The key.** A recovery entry may hold an optional `landed` key (`format` stays 2): `{"done": true}` (its edits are held elsewhere: delete only, never merge) or a settle mark (`out`, `theirs`, `copy`, `superseded`). The parser reads it leniently; the generation hash and verification ignore it; a new generation of the entry starts without it; a re-key carries it. Entries without the key behave as before. The MCP server never reads or writes it.
  - **Writing it.** A mark is published over the entry's current bytes with publish-if-unchanged, inside the store's transaction when called from one; a refused or failed write leaves the entry to merge again after a restart, never a deletion. `done` is terminal: no later mark or clear replaces it.
  - **Settle and superseded marks.** The settle state 0156/0158 keep for a landed entry, and 0214's superseded mark, are written right after they are set and taken back into memory at every listing, before any open, keep or replay. A settle-marked entry stays waiting (preview, never replaced by a keep); a superseded one is not waiting. A mark the app clears is not taken back in the same session; one whose stored page no longer parses keeps the entry waiting and unmerged. A re-key carries the mark. A move carries the settle state only to an exact copy (0158); a combined generation, and a superseded state, start without it. A mark that could not be written is written by a later pass.
  - **Old twins.** When an entry re-keyed on a phone or tablet is retired while an old-form copy can't be deleted, the new-form entry is marked `done` first, then the old copies are deleted with delete-if-unchanged, and the entry goes last. Keeps never take a `done` entry's slot. A `done` entry is deleted only after a full re-key pass that read every old-form file of its page; while one can't be read it stays. A retirement that keeps its entry fails for a caller that set no guard (Discard reports it).
  - **Failed deletes.** An entry whose edits a check showed held elsewhere, whose delete then fails, is marked `done` instead of merging again after a restart. The quit notice warns only for a landed entry not marked `done`, and for a superseded entry still on disk.
- **Rationale:** after a restart a landed or superseded entry was merged again, bringing back boxes deleted since, and an old-form copy left by a failed delete was re-keyed into a new entry and replayed; both needed a persisted record (approved 2026-12-04).
- **Alternatives considered:** a separate marker file per entry (another file to remove, and a second write to keep in step); keeping the state in memory (the gap stays).
- **Limits:** a mark not yet written when the app ends leaves that entry to merge again after a restart. The quit notice still warns for a superseded entry whose mark was written. Consumed conflict-copy marks (0183) stay memory-only. A process without the recovery lock that lists during a mark write can miss the entry for that session. A done entry kept for an unreadable old-form file stays until that file reads or is removed.

## 0227 — A re-keyed recovery entry carries its settle mark in its own write, or waits
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM), run 2026-12-04-03, task 1, from the accepted Codex run-diff-2 2026-12-04 R-1); amends 0158 ("Limits") and 0226 ("Settle and superseded marks"); a move of an entry holding a merged-copy mark amended by 0277; entries of different bases amended by 0369
- **Decision:**
  - When recovery re-keys an entry that holds a settle mark, both when replay finds the page listed in another folder (for example, another device moved it) and on a move in the app into a folder with no entry for the page, the exact copy is written with the mark in the same file write. No unmarked copy of a marked entry exists at any point, including after a crash, a failed rename or a timeout. The source is deleted only after the copy reads back.
  - When the destination already holds a different entry for the page, an automatic re-key of a marked entry waits: the entry stays where it is and is retried on the save backoff, until that other entry has landed or gone. A move in the app still combines into an existing entry, starting without the mark (0226). *(0369: only into one of the same base, or one made over the incoming page; otherwise the two stay apart.)*
  - An unmarked entry is re-keyed as before, except that it is combined only as 0369 says.
- **Rationale:** an automatic re-key into an empty folder wrote an unmarked copy and deleted the marked source, so the next replay merged it again and a box deleted after the landing came back without 0156's conflict (Codex run-diff-2, 2026-12-04, R-1).
- **Alternatives considered:** writing the mark in a second step (an unmarked copy survives a crash or a failed rename); settling the entry in place (it would settle against a file in the wrong folder).
- **Limits:** a waiting entry is not shown as waiting, and waits as long as the other entry stays. A move in the app into a folder that holds an entry for the page combines the marked edits into an unmarked generation, which merges again (0158). *(0369: only where the two may be combined.)*

## 0228 — A conflict copy whose first check ends early keeps a retry
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM), run 2026-12-04-03, task 4, from the reviewed note `2026-12-04-03-t4-copy-first-read`); amends 0194 ("Conflict-copy retries") and 0208; its last two Limits closed by 0232
- **Decision:**
  - A file named as a conflict copy, outside a pull-only location, that is not the open page or any page's file and has no row or pending state yet, gets a typed pending state when its check stops before its text is read. A failed read is transient (or versions pending or not downloaded, by the error's kind). A file not downloaded is still downloading. A file that isn't valid UTF-8 is a bad copy, retried when it changes. The folder check retries the transient kinds. An existing state (a duplicate, a dataless original, a permanent one) is never replaced, and a page shown from a copy-named file is never listed.
  - In a location that can't be written (for example an iCloud root not yet self-tested, or a held binder), such a copy keeps its state and is not merged. When an iCloud root becomes writable after the notebook has loaded, a folder check runs. A bad copy repaired while its location is locked becomes transient again.
  - A retry that throws is logged and skipped; the folder check goes on with the rest.
- **Rationale:** a copy whose first read failed, or that wasn't downloaded yet, had no retry and stayed out of its page until another event or a restart (Codex diagnose, 2026-12-04, R-1).
- **Alternatives considered:** listing every early return, including the merge's own (those already have owners: the copy's change event and the original's arrival); a periodic listing of every folder for new copies (a full listing per folder check).
- **Limits:** a copy whose first check never runs (a dropped event) still waits for another event or a restart. In a pull-only location such a copy still gets no state. A readable copy first checked while its location is locked is listed as a duplicate with no folder-check retry. A read of the original that returns a partial file while it is looked up lets a copy of the open page merge as an ordinary change of the page: the copy becomes the base, the copy's own boxes drop from the live page at the next check of the original, and the copy keeps no pending state until a restart (a defect against 0053 and 0208, open: Codex diagnose 2026-12-05, R-1). *(These last two limits are closed by 0232.)*

## 0229 — An AI write is authorized again at the moment it publishes
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM), run 2026-12-05-01, task 1, from the accepted Codex area-data-integrity 2026-12-05 R-1); amends 0117 and 0124 ("AI writes to a closed page"); its last limit closed by 0235
- **Decision:**
  - An app-mediated AI write to a closed page (append and replace, queued or not) checks the code, its expiry and the Writer permission again inside the publish guard, in the same synchronous step as the replace, after the folder lock, the write check and the temporary file. If anything changed, nothing is published, the temporary file is removed, and the AI gets the usual answer (`bad_code` for a revoked code, `expired`, `not_permitted`). A check that throws refuses with `busy`.
  - An AI write to the open page needs no second check: its gate and its change to the page run with nothing awaited between them, and with Ask before each write the gate runs again after the approval.
  - The closed-app writer in `noted_mcp` reads the saved codes again under its hold, after reading and splicing the page and before replacing it, and refuses a code whose expiry has passed at the moment it commits.
- **Rationale:** a replace checked before the folder lock and the file write still published after its code was revoked, cut to Append only or expired in that wait, removing box content (Codex area-data-integrity, 2026-12-05, R-1).
- **Alternatives considered:** re-checking only before the folder lock (leaves the temporary-file write and the replace unchecked).
- **Limits:** the `noted_mcp` re-read is asynchronous, so a codes file that changes during its temporary-file write isn't seen; only the passing of the expiry it read last is. Noted itself can't start during that hold. A closed-page AI write kept in recovery because its folder was gone is replayed later without checking the code again. *(This last limit is closed by 0235.)*

## 0230 — Legacy recovery migration keeps a page it can't prove an entry holds
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM) from the maintainer's approved option (b), run 2026-12-04-01 report, and option (a), run 2026-12-04-03 report; built in runs 2026-12-04-03 and 2026-12-05-01, task 2, from the reviewed note `2026-12-04-02-t1-legacy-replaced`, revisions 1 to 5); amends 0124 ("Recovery store"), 0142 ("Leftover temps across forms") and 0219; extends 0131's trade-off to old pairs; a timed-out delete's legacy scan amended by 0234
- **Decision:**
  - An old two-file recovery entry (`.canvas` + `.json`) is deleted only while an entry holds its page text: an entry of the same location and page with the same text and the same base, or with the same text and no base. A base-less entry with the exact text holds it whether or not a later entry exists, and whether or not it has landed.
  - A pair that a strictly later entry of the same location and page supersedes (compared by location, so a phone's re-keyed form counts) and that no entry holds is first published as an entry with no base, then deleted. Its replay is a conflict-copy merge: boxes it holds that the page lacks come back, differing boxes are recorded as version conflicts, a page deleted since is recreated. Any other pair is converted with its base, as before.
  - Every delete of an old `.canvas` re-reads its holder in the same step as the unlink (it must still parse, pass the identity check and hold the text and the base); a changed, gone or unreadable holder keeps the old files for the next pass. A lone old `.canvas` is deleted while any entry holds its exact text, re-read the same way for the text only.
  - The `.canvas` goes first on the held and superseded paths; if it was replaced, the `.json` is kept, so the next pass pairs the replacement. The partner delete after a refused first delete (0219) stays only on the converted path.
  - While an old `.canvas` (or one left set aside by an interrupted checked delete) holds an entry's exact text, retiring that entry writes the `done` mark (0226) instead of deleting it, and a closed page's recovery write never takes such an entry's slot; one that can't be read, or a folder that can't be listed, counts as holding (bytes that aren't text don't). A `done` entry is deleted only once no old `.canvas` holds its text and its aliases are retired.
  - A closed page's recovery write folds an entry with no base as replay does (a conflict-copy merge, checked the same way); a failed check refuses the write.
  - A lone old `.json` (no page text), or an unfinished old `.json` temp, is removed when an entry of the same location and page has its base or is strictly later, compared by location.
- **Rationale:** the time rule deleted a pair's page text on the strength of a later entry that said nothing about those bytes, so a `.canvas` replaced at the wrong moment was deleted (Codex r1v3-premerge-2 R-1); and once the later entry retired or was re-keyed, an undeletable pair was converted again with its old base, whose replay could bring back a deleted box or delete one without a conflict (Codex t2-legacy-premerge 2026-12-05, R-1).
- **Alternatives considered:** a persisted "converted" marker per pair (a format change); dropping superseded pairs as before (the reported loss); holding by a base-less entry only after it landed (an entry whose replay was refused left the pair to be converted again).
- **Limits (replace 0219's):** a replacement of a pair that no entry of its page and location supersedes by time is converted with the old `.json`'s base; replay may then delete boxes of that base it lacks. A pair whose only later entry is in the other form is now published without a base, so its session's deletions can come back once. A base-less entry with the pair's exact text that the migration didn't make (a kept conflict copy) holds an unsuperseded pair the same way. A pair converted with its base, then restored by a backup tool after its entry is gone, is converted again with that base. A lone `.canvas` whose holder an outside tool removed is kept and reported at each start, not turned back into an entry.

## 0231 — A preview whose page file is busy when its changes have landed stays shown, read-only
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM), run 2026-12-05-01, task 4); amends 0194
- **Decision:** when a preview's kept changes have landed (by any replay or a discard) and its page file can't be read at the reopen because it is busy, the page stays open from the text that landed (or the preview, if that text isn't known or isn't this page's), read-only, with the reason the open page gets for that state (0194's "read-only while its file downloads" for a file not downloaded; "it couldn't be read" otherwise); the download is asked for, the block is rechecked at once if the file is already there, and the file's next change merges it as for any blocked page. The save backoff is scheduled even when the replay or the reopen throws, and a landing's background retry logs its failure instead of leaving it uncaught.
- **Rationale:** the reopen's error went uncaught and left no page open (the seed 32 failure of the iCloud reload test).
- **Alternatives considered:** catching the error after the preview was disposed (the page vanished and nothing reopened it).

## 0232 — A conflict copy whose original can't be told is kept pending, never merged as the page
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM), run 2026-12-05-01, task 3, from the reviewed note `2026-12-05-01-t3-copy-uncertain-original`, revision 2; the accepted Codex diagnose 2026-12-05 R-1); amends 0053, 0208 and 0228
- **Decision:**
  - Looking up a conflict copy's original tells three answers apart: found, none (no candidate, or one holding another page), and can't tell (a candidate there that can't be read, isn't downloaded, or doesn't decode or parse). The chosen file wins when it reads; an unreadable one before it doesn't end the lookup.
  - A copy whose original can't be told is kept with a transient state (0208), retried at every folder check and when the original changes, and merged as a conflict copy once the original reads. A copy that is a page's own file is left as it is: the page stays where it is and 0215 gives it back.
  - A copy-shaped file named as a copy of the open page's own file, whether that file is there or not (a sync client deleting and renaming it back), is never merged as an ordinary change of the open page: it is kept transient the same way. Another same-id copy-shaped file while the page's own file is there is listed as a duplicate.
  - In a location that can't be written, a readable copy with an original or an uncertain one waits as transient, so the folder check after the unlock merges it.
  - Choosing, promoting and opening a copy as the page treat "can't tell" as none, as the startup scan does: a copy that is the page's only readable file is shown from it and given back under 0215.
  - At lookup, an original that doesn't parse or is of a newer format is transient, not "original bad": a partial read can't be told from damage.
- **Rationale:** a partial read of the original during the lookup let a copy of the open page become the page's merge base; the copy's own boxes then dropped from the live page and the copy kept no retry until a restart (Codex diagnose, 2026-12-05, R-1: iCloud seed 14).
- **Alternatives considered:** changing the startup scan to hide such a copy (hides readable content, and live and reload would differ); classing an unparsable original as "original bad" (retried only when the original changes; a partial read needs the folder check).
- **Limits:** a page whose own file never returns and is never saved again keeps its copy's row until the copy or the page is deleted. A damaged original keeps its copy listed and retried at every folder check.

## 0233 — An AI merge proposal is used only while both versions it was made from are unchanged
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM), run 2026-12-05-02, task 1, from the accepted Codex area-invariants 2026-12-05 R-1 and run-diff-3 2026-12-05 R-1 (its remainder in run-diff-4)); amends 0120 and 0122; the ask's save check and the unreadable conflict's explanation amended by 0237
- **Decision:**
  - A proposal records the identity of both versions it was built from: type, data version, revision, data and snapshot text of the box and of the recorded other version, as saved. *Use the AI's merge* commits only if, in the same step, the box and the recorded version still have exactly that identity, the module is on, the type is allowed on the page and the codec reads the box's data version. Otherwise nothing changes and the dialog says "This box changed on another device. Choose a version instead." (a module switched off or a type disallowed keeps the general message).
  - A proposal on show is dropped as soon as the box or the recorded version no longer matches it; while that box's issue is still shown, the dialog gives that message.
  - The proposal is built only after the open page's changes are saved: if the save before asking fails or leaves changes unsaved, the ask fails.
  - The core's accept-merged step refuses a box saved at a newer data version than its codec reads.
  - **Unreadable conflict (amends 0120):** also a conflict whose box, or whose recorded other version, is saved at a newer data version than this device reads. It is settled from snapshots, never decoded, and the page AI isn't offered (amends 0122). Its explanation says "this device can’t open this box" (was "this kind of box").
- **Rationale:** a proposal stayed usable after sync replaced the box under the same conflict record: accepting it rewrote a newer data version through the older codec (invariant 2), or overwrote an edit synced since, kept only in memory for Undo (Codex area-invariants, 2026-12-05, R-1; Codex run-diff-3, 2026-12-05, R-1).
- **Alternatives considered:** comparing data versions only (an ordinary same-version edit was still overwritten); comparing revision and data only (a snapshot-only or type change passed).

## 0234 — A recovery delete stops if its transaction timed out during the legacy scan
- **Date:** 2026-12-05
- **Status:** Active (the build team (PM), run 2026-12-05-02, task 2, from the accepted Codex run-diff-2 2026-12-05 R-1); amends 0230
- **Decision:** deleting a recovery entry checks again, after its scan for a legacy `.canvas` that holds the entry and before marking, retiring aliases or unlinking, whether its transaction was abandoned; an abandoned transaction changes nothing and the caller's timeout stands.
- **Rationale:** the scan was awaited after the last check, so a delete reported as timed out could still remove the entry (Codex run-diff-2, 2026-12-05, R-1).
- **Alternatives considered:** none; the transaction's documented cancellation already required it.
- **Limits:** a timeout while one alias of a twin is read, after the twin's done mark was published, can still remove that alias (retirement was already decided).

## 0235 — An AI write kept in recovery is authorized again when it is replayed
- **Date:** 2026-12-05
- **Status:** Active (approved by the maintainer, 2026-12-05: option (a) of the run 2026-12-05-01 report, item 3, including the recovery-format addition; built by the build team (PM), run 2026-12-05-02, task 3, from the reviewed note `2026-12-05-02-t3-ai-replay-check`, revision 2, and the pre-merge findings run-diff-5 and run-diff-6); amends 0070 (entry format), 0124 ("Replay"), 0156 and 0229 (removes its last limit); the held row's tooltip amended by 0237; a kept write with a damaged authority amended by 0307
- **Decision:**
  - **Format:** a recovery entry kept for an app-mediated AI write (a closed-page write whose folder was gone) carries an optional `ai` key, written with the entry: the code's id and stored hash, the box and the write mode. It isn't part of the entry's generation. The MCP server never reads recovery.
  - **Kept apart:** such an entry has its own slot. Keeps never fold, replace or delete it, and it never makes the user's own keep refuse. Moves and re-keys copy it exactly, with its key and landed mark, or leave it waiting while the destination holds an entry. Two files count as the same entry only with the same `ai` value.
  - **Checked at replay:** the code (same id and hash, not revoked, not expired, a Writer code for that box, the box's Writer permission allows the mode) before anything is read; the box (there, type allowed on the page, readable at its data version, not conflicted) on the file as read and on the merged page; both again in the publish guard, in the same step as the replace. A refusal publishes nothing and holds the entry; a codes file that can't be read is a transient problem.
  - **Never recreates a page:** an AI entry whose page file is gone (folder there) is held, before or after it landed (amends 0156's exclusive recreation for these entries). Settling an AI entry that already landed (0156's version conflicts and its `-undo-` copy beside an unreadable file) runs without the code and box checks, since it publishes nothing new.
  - **Held:** a held entry isn't a kept edit: the page opens editable and its other kept changes replay. It is listed under "Can't open" as `AI write held: "<page title>"`, with the tooltip "Held because <reason>." followed by what can be done, and a Delete action. **Add to the page**, offered only when the code is the reason, replays it on the user's authority (the box checks and the missing-page rule still apply), after the open page's changes are verifiably saved or kept. **Delete** asks, then removes that generation only. It is checked again at every replay pass that reaches its page (not while the page is open) and when the codes change, so a code whose expiry is extended lands it, on an open page once the page is left.
  - **User discards:** deleting a page asks first while an AI entry of it exists. *Discard kept changes* on a preview also discards its pending AI entries; held ones keep their own row.
- **Rationale:** a closed-page AI write kept in recovery replayed without a check, so a code revoked, expired or cut to Append meanwhile still landed (0229's limit). Folding, moves and the create path were further ways around a check at replay.
- **Alternatives considered:** keeping 0229's limit (option (b) of the report); discarding a withdrawn AI write (could lose the only copy of content the user wanted).
- **Limits:** an older app ignores the key and replays the entry unchecked. Add to the page is remembered only until the app ends: a restart before the write lands leaves it held. An entry published but not yet marked landed when the app ends is held again if its code was withdrawn, although its content is in the page. With a lock problem, an entry held for its box or a missing page isn't known as held after a restart until the lock returns, so its page opens as a preview meanwhile.


## 0236 — A project glossary; build-process guardrails
- **Date:** 2026-12-05
- **Status:** Active (the build team: the maintainer's PM chat)
- **Decision:**
  - **Glossary:** `GLOSSARY.md` at the repository root defines each project term in a line or two, with the decisions that define it; planned terms are marked planned. The build team reads it before planning, design and review, and uses its terms in code names, design notes and reports. Where it and an active decision differ, the decision wins and the glossary is corrected in the same change. Like this file, it holds no personal information.
  - **Build process (in the build repository, 0127):** a hook blocks git commands that discard work or rewrite shared history (force pushes, `reset --hard`, `clean -f`, discarding checkouts and restores, force-deleting `main`, `stash`); builders follow fixed debugging steps (a failing loop first, falsifiable hypotheses, tagged debug logs removed before commit) before a failure goes to a diagnose review; every run report ends with a retro of suggested improvements to the build environment, triaged outside the run.
- **Rationale:** The spec is over 3,000 lines, and some concepts appear under several names in code and reports (the landed mark and the settle mark; the set-aside and the aside), which slows reading and review. Mechanical rules hold better as checks than as prose; unexplained failures cost runs when debugging starts from guesses.
- **Alternatives considered:** definitions only inside this file (hard to find); a glossary section in this file (mixes the spec with an index); a glossary outside the repository (drifts from the code); prose rules without a hook.

## 0237 — An AI merge is asked only while the open page's file holds what the screen shows
- **Date:** 2026-12-06
- **Status:** Active (the build team (PM), run 2026-12-06-01, tasks 1 and 4, from the accepted Codex run-diff 2026-12-06 R-1 and the maintainer's PM chat's wording answers of 2026-12-06); amends 0233 and 0235
- **Decision:**
  - **The ask (amends 0233):** after its save, asking the page AI to merge on the open page fails unless the page as shown is the page its file was last read or written as. A save that failed before the ask, a save queued but not landed, or a read-only preview of kept changes makes it fail. The ask starts no save beyond its existing flush; once a retry lands, the next ask goes through.
  - **Unreadable conflict (amends 0233):** the dialog's title says "this device can’t open"; its explanation no longer repeats it: "This box was changed on both sides. The versions below are the saved previews. Choose one, or keep both."
  - **Held AI write (amends 0235):** the row's tooltip starts with its page: `AI write to "<page title>". Held because <reason>.` followed by what can be done. Add to the page still acts without a question.
- **Rationale:** the ask compared only failures during its own save, so after an earlier failed autosave it built the proposal from the older file (Codex run-diff, 2026-12-06, R-1). A long page title is cut off on the held row.
- **Alternatives considered:** retrying the save from the ask (a new write started by an AI request); checking only for failures since the last success (misses a preview, whose changes were never saved).

## 0238 — A block type applied to a block that already has it keeps the block's attributes
- **Date:** 2026-12-06
- **Status:** Active (the build team (PM), run 2026-12-06-02, task 4, from the maintainer's PM chat's answer of 2026-12-06)
- **Decision:** when a block type command (body text, a heading level, a bulleted, numbered or to-do list) turns a selection into a type, a selected block that already has that type keeps every attribute: a to-do stays ticked, a numbered item keeps its start number, and the AI-written mark (0104), alignment, colour and text direction stay. Only a heading's level changes. A block of another type is rebuilt as before: a new to-do starts unticked and the AI mark ends.
- **Rationale:** a selection over a ticked to-do and a paragraph, made a to-do list, unticked the to-do, and a numbered list lost its start number: the command rebuilt the attributes of blocks whose type didn't change.
- **Alternatives considered:** keeping only the tick and the start number (other attributes the editor adds later would still be lost); leaving blocks of the target type untouched (a heading given another level must change).


## 0239 — The steward
- **Date:** 2026-11-09 (recorded 2026-12-06)
- **Status:** Active (the maintainer, 2026-11-09; in scope since 0240). The build design is pending; each prerequisite below needs its own decision. Amended by 0255 (steward setup and the inbox move into Binder settings; the steward box is retired) and 0262 (pending proposals for a development tracker are kept in the binder file, not private to their user). Extended by 0263 and 0313.
- **Decision:**
  - **What it is:** the outside-the-box AI module (the "AI module" of earlier notes, renamed). An AI chosen and run by the user that organizes a binder: creates pages and boxes, moves and arranges them, summarizes and edits, works in any box it is allowed to, and writes in boxes it creates. Filing only into AI boxes is an interim starting point, not the intended design.
  - **Scope:** binder-only. One steward per binder, set up by a steward box in the binder that holds all its rules. A standalone page that wants one goes in a binder, even a one-page binder. Page-level and multi-binder stewards are later modules.
  - **Personal:** each user's steward follows the binder's rules with only that user's access and cannot suggest anything to another user's steward. It never reads an encrypted box (0009), even one its user can open; it reads binder-encrypted content only while the binder is unlocked in the running app (0026).
  - **Inbox:** one per binder. Each entry carries a tag (type, commitment level, who made it, reason, source) so the steward can tell a decision from a roadmap item, theorycraft, an open question, a run log entry, a finding or a reference.
  - **Commits and proposals:** auto-commit is a setting per box being written to (for example a decisions log or a run report). Pending proposals are private to their user and are not commits; where they are kept is the user's choice, explained when the steward is set up.
  - **Decision logs:** a separate PM decision log box records an AI PM's own calls. It can auto-commit, each entry carries an AI-assigned cost-to-undo the maintainer can overrule, scope changes are never logged there, and only the maintainer can promote an entry into his own log.
  - **Trigger:** from outside Noted, by hand from a chat, on a schedule, or both. Noted has no internal AI.
  - **Writes while Noted is closed:** required. Invariant 4 is to be changed so it no longer limits the steward to its own AI box; the exact wording comes with the steward design, for the maintainer's approval.
  - **Settings live in the document:** box settings, configuration and permissions carry over to every machine (design note `2026-11-09-settings-in-document`, proposed). Each box has an owner; whether others may edit it, and whether others may let an AI write in it, are settings on the box.
- **Rationale:** routing content needs a view across every box of a binder, so the steward is per binder, not per box. Personal stewards keep shared binders from leaking what one user can see to another. An external trigger is needed because Noted has no AI of its own, which is why closed-app writes are required.
- **Alternatives considered:** one steward per box (can't route); a steward per page with inheritance (nesting rules not needed while binders don't nest); steward-to-steward suggestions (a leak path in shared binders); proposals in the binder inbox (visible to other members); writes only while Noted is running (the steward is triggered from outside, often while Noted is closed).
- **Open:** how a user is identified without accounts (invariant 5); that in a shared folder these settings bind only people who use Noted.

## 0240 — The steward and encrypted boxes join this phase
- **Date:** 2026-12-06
- **Status:** Active (approved by the maintainer, 2026-12-06)
- **Decision:** after the stability line, the steward (0239) and encrypted boxes (0009, 0010, 0029) are in this phase's scope, designed and built together, ahead of other modules. The structural cleanup goes on alongside them. Where they meet (the AI read path shows an encrypted box as a placeholder, invariant 3) is designed first, so neither waits on the other. Amends the order in which encrypted boxes came before stewards: they are now built together.
- **Rationale:** the steward is what lets a binder, including this project's own, be organized inside Noted; encrypted boxes are needed alongside it. Their only shared point is already fixed by invariant 3.
- **Alternatives considered:** encrypted boxes first, then the steward (delays the steward with no technical need); the steward alone first (delays encrypted boxes).

## 0241 — Invariant 4: the steward writes while Noted is closed
- **Date:** 2026-12-06
- **Status:** Active (the maintainer: the steward writes beyond its own AI box, including while Noted is closed, 2026-11-09, confirmed 2026-12-06; wording by the PM chat)
- **Decision:** invariant 4 (in `CLAUDE.md`) now allows a third write: a steward's changes in its binder (creating, moving and editing pages and boxes), within the Organize permission the binder's steward box grants, only while Noted isn't running and the binder allows writes while Noted is closed. Keyless and decryption-free stays absolute; closed-app writes stay opt-in per box and per binder; every write keeps publish-if-unchanged and conflict copies.
- **Rationale:** the steward is triggered from outside Noted (a chat or a schedule), often while Noted is closed (0239).
- **Alternatives considered:** steward writes only through the running app (fails the external trigger); a second executable for the steward (two keyless writers instead of one, no gain).

## 0242 — The encryption library
- **Date:** 2026-12-06
- **Status:** Active (the maintainer approved the dependency, 2026-12-06; library chosen by the PM chat)
- **Decision:** `cryptography` 2.9.0 (Apache-2.0, publisher dint.dev), pinned exactly, for 0029's AES-256-GCM or XChaCha20-Poly1305 and Argon2id. Key storage per device uses `flutter_secure_storage`, already a dependency (BSD-3-Clause). Used only by the app and the encrypted box module, never by `noted_mcp` (invariant 4).
- **Rationale:** Dart-team packages only hash; this covers every algorithm 0029 names, on all six platforms, in Dart.
- **Alternatives considered:** `pointycastle` (MIT; older API, slower Argon2); platform-native crypto per OS (six code paths).

## 0243 — The flow box's Roadmap view and steward writes to flow boxes
- **Date:** 2026-12-07
- **Status:** Active (the maintainer asked for both, 2026-12-06; design `2026-12-07-flow-roadmap-and-steward-writes` with its review's rulings, by the build team; rights by 0244)
- **Decision:** A fourth view, `FlowView.roadmap` (`view: "roadmap"`): one column per top-level item (a phase), its subtree as rows indented by depth, and a header rolling up the column's leaves ("4 of 7 done", a bar split by status, Done or Current). The roll-up is computed, never stored; the first open column is current. Collapse and the drill-down from a column into Timeline, Flowchart or Org chart are memory only. The snapshot adds `Roadmap:` lines when a top-level item has children. A steward writes flow boxes with the wire ops: `create_box` with `type: "flow"` and `edit_box` with `ops` (server 0.7.0; link ops `create_flow_box` and `edit_flow_box`), all or nothing, checked again on the bytes being replaced. Every change to an existing item is compare-and-set (`expect`). A flow box's `settings` sit at the top level of its data, merge by rule and never take part in undo. `StewardWrite.ops` (Box API 0.20).
- **Rationale:** One box holds the build order (phases left to right, each with its steps) that the steward sets up and keeps current; compare-and-set keeps a stale read from overwriting the user. An old build reads `roadmap` as Timeline and keeps the value, so the data version stays 1.
- **Alternatives considered:** a separate roadmap box type (two models of the same plan); a stored roll-up (drifts); an ownership hash of the plan deciding full rights (superseded by 0244 before it shipped); per-item ownership markers (a format change).

## 0244 — What the steward can do in a box: Read, Write, Organize
- **Date:** 2026-12-07
- **Status:** Active (the maintainer, 2026-12-07; storage and rules ruled by the PM chat). Replaces the per-box auto-commit of 0239's design; refined by 0250, amended by 0340.
- **Decision:** Every box has a setting per Organize code, "Steward: Read / Write / Organize", stored in the box's settings as `steward.access` (`{"<code id>": "read"|"write"|"organize"}`). Boxes a steward creates are Organize for it; every other box is Read. Read only reads. Write adds and changes content: a note box's append, and replace only while its text is the steward's last write; a flow box's adds and item field changes. Organize also reorders and restructures inside the box (a flow's parent, lane, order and position; its links, statuses and lanes) and moves or resizes the box. No level deletes; deletes stay delete requests in the inbox. An existing auto-commit entry reads as Write. Merges take one side's change, and the more restrictive level when both changed it. A level loosened on another computer is confirmed on each machine before it is used (asked while Noted runs, `pending_approval` while it is closed).
- **Rationale:** One setting the user understands replaces two mechanisms (auto-commit and an edit-check hash); with compare-and-set on every change to an existing item, the level alone decides.
- **Alternatives considered:** keeping auto-commit and the ownership hash; a level per binder instead of per box.

## 0245 — The flow box
- **Date:** 2026-12-06 (recorded 2026-12-07)
- **Status:** Active (the maintainer asked for it and added it to this phase, 2026-12-06; design `2026-12-06-flow-box` revision 2, by the build team)
- **Decision:**
  - **Scope:** one box type, `noted.flow`, for anything that flows: processes, org charts, project timelines and the build order of a project. In this phase, built on its own branch and merged after the steward and encrypted boxes (0240).
  - **One model:** items (with parent, lane, status, dates, progress), statuses with an order, lanes and links, all by id. Views (Timeline with a list column, Flowchart, Org chart, Roadmap of 0243) switch in the box header; `view` and `zoom` are presentation, committed with no undo step. The model, merge, ops and AI text live in `noted_core`, so the MCP server reads and writes flow boxes without the module.
  - **Merge:** per item and per field, three-way; a removal conflicts when the other side newly refers to the removed id; the start and end dates merge as one field, and a merged start after end is a conflict; a merge past a limit is a conflict. Decode never repairs or enforces limits.
  - **Import and export:** CSV is lossy (its columns are listed in the export dialog); a `.noted-flow.json` file is the faithful round trip. Both import. Neither carries the box's owner, codes or steward levels: a file or copy starts as a box nobody's steward may change (`docs/file-format.md`).
  - **AI text:** a full-fidelity snapshot, unknown keys included, built from saved data.
- **Rationale:** the maintainer tracks where projects stand in one place; one model shown several ways keeps a process, its org chart and its timeline from drifting apart.
- **Alternatives considered:** one box type per view (three models of the same plan); CSV as the only export (loses links, notes and layout); a diff hook instead of a full snapshot for the AI (more code, no size gain worth it).
- **Known limits:** a device without the module shows the box's text outline; weekends are Saturday and Sunday.

## 0246 — Steward levels: how they merge, and when ownership counts
- **Date:** 2026-12-07
- **Status:** Active (the build team: the PM, run 2026-12-07-01, from the run's reviews). Refines 0244; refined by 0250, amended by 0340.
- **Decision:**
  - A level merges by its effective value per code: the stored `steward.access` entry, else Organize for the box's owner, else Write for a legacy auto-commit entry, else Read. One side's change wins; when both changed it, the lower level, written explicitly when the merged owner would otherwise imply more.
  - A level value this build doesn't know (from a newer build) reads as Read. It is kept only where unchanged or where both sides agree; when both changed it, it is dropped and the lower known level wins. Other unknown settings keys merge in sorted key order, and a key present on one side only is kept.
  - The owner counts as confirmed Organize only while no level is stored for it; once a level is set, the level confirmed on this machine applies, as for any other box.
  - A steward-owned note whose last-write hash is missing (a conflict settlement drops it) is not trusted: the steward can still append under its level, but replace stays refused. Every box the steward creates starts with the hash set.
  - The binder inbox's size cap counts open entries only, so filing or dismissing entries frees room.
- **Rationale:** each closes a path the run's reviews found by which a grant could widen, a lowered level could come back, or user text could be replaced; the inbox rule makes the "file or dismiss entries" advice true.
- **Alternatives considered:** merging stored entries and legacy auto-commit separately (loses a lowering); keeping an unknown value on a both-changed merge (could widen a grant); trusting ownership after an explicit level (skips the confirmation 0244 requires).
- **Open (the maintainer):** resolved by 0250: steward levels apply to note, flow and AI boxes only; drawing, image and file boxes take none, and the steward can't move them.

## 0247 — Secure copy and locking, as built
- **Date:** 2026-12-07
- **Status:** Active (the build team: the PM, run 2026-12-07-01, from the run's reviews). Refines 0009 and 0010; refined by 0250 and 0295 (a box's own Lock clears only its own copy). Extended by 0267.
- **Decision:**
  - Cut in an encrypted box deletes the selection only after the secure copy reports success; where secure copy is off (Linux, web) or fails, the text stays.
  - The box's own Lock clears the secure copy; the auto-lock timer runs while any passphrase key is held, whether or not a box is on screen.
  - The app keeps track of a secure copy until it is cleared: a failed or unanswerable clear (Android can't read the clipboard in the background) is retried on resume, lock and quit; periodic retries stop after 30 failures, but lock, quit and resume still try. Copies and clears run one at a time. The clear at quit waits at most 5 s.
  - Dialogs opened from an unlocked box (link, equation) close and clear on any lock, copy through the secure copy, and turn off keyboard learning, suggestions and autocorrect.
  - Lock all and Forget saved passphrases are in the Insert group next to Encrypted box.
- **Rationale:** each closes a way decrypted text outlived a lock or left the box unprotected (invariant 3).
- **Alternatives considered:** clearing the clipboard unconditionally at lock (wipes the user's own later copies); dropping tracking after a failed clear (leaves the secret pasteable).
- **Known limit:** on Android, the keyboard's own Copy and Cut buttons write to the clipboard directly, bypassing secure copy.

## 0248 — The steward creates AI boxes and asks for their Writer codes
- **Date:** 2026-12-07
- **Status:** Active (the maintainer: scope and MCP boundary, 2026-12-07). Built in run 2026-12-07-03 as 0249 describes. Amends 0108, 0115 and 0110/0225. Delivery amended by 0272: `request_writer_code` answers an alias, never a code.
- **Decision:**
  - A steward can create an empty AI box (`create_box` with `type: "ai"`) on a page it reaches, owned by it, under the reach, box-type and closed-write rules of note boxes (0239, 0241, 0244). It gets no write level in AI boxes: `noted.ai` stays out of the types a steward writes.
  - A steward can ask the running app for Writer codes for AI boxes it may organize (`request_writer_code`). Noted asks the user once per request. On Allow, the app issues each code through its normal path, approved, and returns it to the caller once. With Noted closed the request is refused.
  - Unchanged: the MCP server mints no codes and writes no `ai-access.json` (invariant 4); revoking is the user's; one Writer code per box; a code appears in no log, error, report or file.
- **Rationale:** the build team writes project notes into AI boxes in the binder. The steward provisions those boxes, but it can't give the agents codes without the user.
- **Alternatives considered:** the server issuing codes (breaks invariant 4); the user issuing each code by hand from each box (one dialog per box, every time a box is added).


## 0249 — How a steward's Writer codes are issued, and the steward levels on AI boxes
- **Date:** 2026-12-08
- **Status:** Active (the build team: the PM, run 2026-12-07-03; design `2026-12-07-02-steward-ai-boxes` revision 3.3). Builds 0248. "Delivery" amended by 0272: Noted saves the new code under the alias the steward names and answers the alias, never the code. "Delivery" and "Issuing mark" amended by 0305: how a code whose publication wasn't confirmed is settled; settling a code that may be in the file amended by 0308
- **Decision:**
  - **Published first.** Each box's new Writer settings (the code's entry, the tombstones of every live Writer of the box, the Writer permission and closed writes) are written straight to the page file by compare-and-swap, whether the page is open or not. Nothing is changed in memory before. An open page takes the published file in as an outside edit, three-way, keeping unsaved edits elsewhere and its header.
  - **Delivery.** A request answers by a cutoff 45 s after it arrives. A box's code is returned if the last check before the publish said yes; a code whose publish then failed is a dud that never landed, and the old Writer stays live. A failed, contended or late publish retires nothing and answers `busy`.
  - **Issuing mark.** While a box's issue is in flight, and until the screen has taken the published file in, the app refuses other settings changes to that box and AI code lookups for it (`busy`).
  - **Tombstones refuse older-build codes** on reads as well as writes, with or without a code entry, in the app and with Noted closed.
  - **Steward levels on AI boxes.** The box's "Steward:" levels are offered on an AI box only to the steward that made it, with Read and Organize; Write is never offered or honoured on an AI box, and another code is held at Read. A level the user sets is stored and confirmed on that machine; another machine confirms it before `move_box` or `request_writer_code` acts on it (0244).
- **Rationale:** committing settings on the open page before its save made two failure classes: a slow save retiring a Writer without delivering its replacement, and a rollback bringing back a Writer a later issue had retired. Publishing first removes both. The level menu lets the user take moving and code requests back from a steward.
- **Alternatives considered:** keeping the commit-then-save shape with a deadline and a guarded rollback (patches symptoms); issuing codes by hand from each box; letting Organize fall back to the owner's implied level (would count as confirmed on another machine, contrary to 0244).

## 0250 — Locks, drafts, copies, the clipboard, a page opened mid-replace, scope discovery: as built
- **Date:** 2026-12-08
- **Status:** Active (the build team: the PM, run 2026-12-08-01, from the run's reviews and the PM chat's answers of 2026-12-07 and 2026-12-08). Refines 0010, 0166, 0244, 0246 and 0247. Extended by 0267.
- **Decision:**
  - **Locking closes every question from an unlocked box.** "Open this file?" and "Open this link?" close on lock, and a launch already past the question is dropped. The table menu inside the box closes too. Because a link's click can't be tied to one box, any encrypted box locking closes a pending question, including one from a plain note. A source test lists every dialog, route and menu reachable from an encrypted box, and fails when a new one isn't wired to the lock.
  - **Open drafts commit before a page closes.** Before a page is captured for saving and closed (switching page, a new page, closing, quitting), each box's inline editor that holds an unsubmitted draft commits it: the flow box's timeline cell, flowchart title and roadmap step. An encrypted box registers none (invariant 3). One editor's failure loses only its own draft. Box API 0.21.
  - **Copies drop owner and steward levels.** A template, and Place both in a conflict, strip the owner, levels and codes from a note, AI or flow box at data version 1 even when its type is disallowed or its data doesn't decode. They edit only the box's top-level `settings` member and keep every other byte. A box of any other type or data version is copied byte for byte (invariant 2). There is no box copy and paste. An imported `.noted-flow.json` already carries no owner or levels (0245).
  - **The secure clipboard is cleared only while it still holds Noted's copy.**
    - **Windows:** under the clipboard lock, the clear checks that Noted's window still owns the clipboard and that its sequence number is still the one recorded after the copy closed the clipboard. When no number could be recorded, ownership alone decides.
    - **macOS:** the change count is compared, then the pasteboard is cleared.
  - **A page opened while its file is briefly absent waits.** Another writer may be replacing the file. The open retries for about 1.5 s, and up to 5 s while a set-aside of the file stands. The open only reads, and the waits never hold the save queue. A newer open, moving the page to another place, removing its binder or folder, or quitting ends the wait. Deleting, renaming or moving the page within its tree while it waits is refused: "That page is still opening. Try again in a moment." A refused action never ends the wait. If the file doesn't come back, the user sees "The page file isn't there. It may have been moved or deleted elsewhere." (or "That binder is not available." / "That folder is not available."), never the raw error, and another page opens.
  - **Encryption scope discovery honours box types allowed.** Choosing a scope's passphrase parameters never uses an encrypted box on a page that disallows encrypted boxes: its own choice, inherited, the binder's, or its own file header. That includes references collected earlier in the session.
  - **Steward levels apply to note, flow and AI boxes only** (0244, 0249). Drawing, image and file boxes take no level, and the steward can't move them. This resolves 0246's open item without a format change.
- **Rationale:** each closes a path the reviews found: decrypted names outliving a lock, typed text lost on a keyboard page switch, a copy granting a steward Organize, Noted erasing another app's clipboard, a raw error on a page mid-sync, and a disallowed box's data steering another box's passphrase.
- **Alternatives considered:** passing a lock signal per link click (no per-click box context); committing drafts on focus loss only (a keyboard switch moves no focus); stripping settings from every unsupported type (breaks invariant 2); clearing the clipboard by sequence number alone (Windows raises it when it closes the clipboard); treating a missing file as deleted at once; levels for drawing, image and file boxes (a format change).
- **Known limits:**
  - **Clipboard:** on macOS the check and the clear are two steps. On Android and iOS ownership is checked in a call before the clear. An app that writes the same text back after every change, or that writes without emptying the clipboard while no sequence number was recorded, leaves Noted's copy in place. Linux and web have no secure copy.
  - **Mid-replace open:** a file that stays away longer than 5 s fails to open.
  - **Scope discovery:** a page left out by box types allowed adds no note to the passphrase dialog.
  - **Open file:** the "Open file" command's own checks, before the page opens, keep their messages.


## 0251 — The encrypted editor opens its input without keyboard learning
- **Date:** 2026-12-08
- **Status:** Active (patching the editor signed off by the maintainer, 2026-12-08; the location and the approach by the build team: the PM, run 2026-12-08-02). Builds on 0247 and 0250. Extended by 0267.
- **Decision:**
  - On every platform the encrypted box's editor attaches its text input with `enableIMEPersonalizedLearning`, `enableSuggestions` and `autocorrect` off, as its link and equation dialogs already did. Plain note boxes keep the editor's default input.
  - Upstream `appflowy_editor` (checked at `cabdd281`) still builds its own `TextInputConfiguration`, so the pinned commit `01eccc6e` (6.1.0) is vendored as `packages/third_party/appflowy_editor`, used under MPL-2.0. It keeps upstream's licence file and files as they are, without the example, test and documentation folders.
  - One patch, listed in `packages/third_party/appflowy_editor/PATCHES.md`: an optional `textInputConfigurationBuilder` on `AppFlowyEditor`, passed to the keyboard service. Null keeps the default. The note and encrypted boxes depend on the package by path.
- **Rationale:** a keyboard that learns from typed text keeps encrypted plaintext outside the editor (invariant 3).
- **Alternatives considered:** moving the pin (upstream has no such option); forking on a hosted git repository (a second place to maintain); the plain note box also turning learning off (not asked for, and it changes typing everywhere).

## 0252 — Keeping a version of an encrypted box asks to unlock it
- **Date:** 2026-12-08
- **Status:** Active (the build team: the PM, run 2026-12-08-02, from the PM chat's answer to report 2026-12-08-01 item 1). Amends 0020. A damaged version: 0371.
- **Decision:** on a conflicted encrypted box, "Keep this version" and "Keep the other version" first ask for the passphrase of the version being kept, unless that version is already unlocked. A cancelled or failed unlock changes nothing. Only the kept side is checked: the discarded version stays as the conflict leaves it.
- **Rationale:** without the check, a user who can't read either version could replace a version they can read with one they can't, while the box is locked.
- **Alternatives considered:** asking for both versions (the discarded one may use an old passphrase the user no longer has); refusing to settle encrypted conflicts while locked without offering to unlock (adds a step for no gain).

## 0253 — Page and box links open in Noted
- **Date:** 2026-12-08
- **Status:** Active (curator stage 1, the maintainer, 2026-12-08; the details by the build team: the PM, run 2026-12-08-02). Amends 0135. Box API 0.22.
- **Decision:**
  - Noted opens `noted:page/<id>` and `noted:box/<id>` itself (16 lowercase hex digits, nothing else). A box link opens the box's page and brings the box into view. A link to a page or box that's gone, or on a binder that isn't available, says so and opens nothing. Every other `noted:` form still gets 0135's question.
  - The note editor's link dialog (Ctrl+K) has **Link to page** and **Link to box** pickers, not shown in an encrypted box. Links use ids, so they survive moves and renames.
  - The steward's `create_box` and `edit_box`, AI writes and file imports keep exactly those two forms in markdown and drop every other `noted:` form. An AI read shows a page or box link only when its page is readable, otherwise its text.
  - Host hooks added in Box API 0.22 (`BOX_API_CHANGELOG.md`), additive; decided by the PM under delegated authority.
- **Rationale:** curator stage 1 needs the steward and the user to link pages and boxes, and links that hand Noted's own addresses to the system go nowhere.
- **Alternatives considered:** links by page title (break on rename); opening a gone link's nearest page (hides that it's gone).

## 0254 — Desktop redesign pass 1: the sidebar
- **Date:** 2026-12-08
- **Status:** Active (commissioned by the maintainer, 2026-12-08; the mismatches with 0178 decided by the PM chat; the details by the build team: the PM, run 2026-12-08-02). Supersedes 0178's compact 220 px tree and the `sidebar-width` token's 220 to 360 px range.
- **Decision:**
  - The sidebar follows `runs/designs/2026-12-08-redesign/01-sidebar/noted-sidebar-spec.md` in the build repository: binder header bands with connected spines, divider and page typography, branch guides, a visual depth cap, the selected, hover, keyboard-focus and collapsed-ancestor states, and keyboard traversal. Standalone pages stay first. Selection and focus stay distinct. Keyboard focus shows only after keyboard use, not after a click.
  - **Width:** 264 px by default, resizable from 240 to 320 px at every desktop width, stored in the app settings. `sidebar-width-min` and `sidebar-width-max` join `docs/design/tokens.json`; `compact-tree-width` is retired. `bg-sidebar` takes the spec's values.
  - **Binder colour:** in the sidebar, the spec's `mix()` roles and its 3:1 accent rule replace the HSL lightness lift. The stored binder colour, as shown in dark mode today, is the input.
  - Moving the keyboard target scrolls the tree only when the row is out of view. Collapsing never changes the open page.
  - Details at compact widths (0178's 1120 px threshold and 288 px overlay) is unchanged until pass 2.
  - Host-only; no Box API, format or module change.
- **Rationale:** the maintainer's redesign package; pass 1 is the sidebar only.
- **Alternatives considered:** keeping 0178's fixed compact tree (the spec resizes at every width); applying the colour roles everywhere at once (pass 2 covers the workspace).

## 0255 — Curator stage 1
- **Date:** 2026-12-08
- **Status:** Active (the maintainer, 2026-12-08; merges signed off 2026-12-09, including managed layout's revision 4.2: undo writes a fresh `rev`, and a box placed on a closed page carries `"estimated": true` until its first measurement). Amends 0239. Built in run 2026-12-08-02 and merged into `main`: 0253, the steward in Binder settings, managed layout, box labels and `rollover_box`. How sealed boxes and managed layout meet: 0257. Amended by 0276 (a steward's pages are managed; `set_page_layout`) and 0294 (the steward inbox box's entries are listed on the Inbox page).
- **Decision:** in scope for Prototype 1:
  - **The steward in Binder settings.** Connection, writes while Noted is closed, the default level, curation settings, rules, activity and the inbox move into a Steward section of Binder settings. The binder's AI access shows there, with an offer to switch Guarded to Privileged. The steward box is retired: an existing one's settings move into the binder file, and the box stays, marked "Moved to Binder settings". Nothing is deleted.
  - **Managed layout**, opt-in per page on desktop: a 12-column grid in 1,152 px, measured rows, pinning; nothing intersects.
  - **Box labels** DIGEST, SOURCE and SNAPSHOT as box metadata; a sealed SNAPSHOT is read-only for everyone.
  - **Page and box links** that open in Noted (0253).
  - **`rollover_box`** by copy, verify and clear, with a per-box rollover setting.
- **Rationale:** the steward curates binders; these are its first tools.
- **Alternatives considered:** keeping the steward box as the settings surface (settings in a box on a page are easy to lose and can't badge the binder).

## 0256 — Boxes belong to the steward, not to the code that made them
- **Date:** 2026-12-08
- **Status:** Active (the maintainer, 2026-12-08: a priority bug from first use; signs off the format change; design `2026-12-08-02-t4b-steward-ownership` revision 3). Amends 0244, 0246 and 0249. Built in run 2026-12-08-02 and merged into `main` (the maintainer, 2026-12-09). The page-read ordering it needed on Windows: 0257.
- **Decision:**
  - A binder's steward has a stable `steward.id`. Its codes are credentials. Every right that ownership or a level grants is evaluated for the steward a code belongs to, never for the code.
  - A box the steward creates records `{"kind":"steward","steward":<id>,"code":<creating code>}`; the `code` key keeps older builds working. An old box owned by a code the steward holds, live or revoked, resolves to the steward when it is read, with no write and no user action.
  - A steward's level on a box is the lowest stored under its id and its codes. A new level is written under every one of them.
  - Revoking a code that owns boxes warns first, with **Replace instead** as the default button. Replace adds a new code to the same steward. Revoking the steward's last live code ends it; the next Connect makes a new steward.
  - Boxes left with no steward can be reassigned from Binder settings and from the box, page and binder menus. Reassigning never deletes anything.
- **Rationale:** revoking or rotating a code silently orphaned every box it made.
- **Alternatives considered:** rewriting every box's owner on first open (writes the user didn't ask for, and races sync); keeping per-code ownership with a transfer step at revoke (misses codes revoked elsewhere).

## 0257 — Steward reads wait for page saves; sealed boxes take no layout change
- **Date:** 2026-12-10
- **Status:** Active (the build team: the PM, run 2026-12-08-02, from the run's reviews). Refines 0255 and 0256. Extended by 0266. Extended by 0276 (the steward's moves bring held boxes into the layout under the same checks).
- **Decision:**
  - **The steward's reads of page and binder files and the app's page writes wait for each other.** A steward or AI-link reading of a page file outside the save queue waits for the queue to go idle and for page writes under way. A page save, closed-page write or delete waits for readings under way, before it takes the folder lock, and goes before readings that start after it. Every wait is bounded (10 s per write, one 10 s budget per walk of readings); past the bound the old behaviour applies, and writes still use publish-if-unchanged.
  - **Sealed boxes take no layout command.** Pin, Area, Move in flow and Return to layout are off on a sealed box, in the app and over MCP. A layout change that still reaches a sealed box (a drag, a reflow, a merge) keeps its `rev`, because the seal certifies the `rev`; `layout` is geometry, which a seal allows to change.
  - **An archive copy placed on a managed page** gets its `layout` before it is sealed.
- **Rationale:** on Windows a file open for reading can't be replaced, so a steward scan running beside a save made the save fail. A fresh `rev` on a sealed box would leave it "changed after sealing" for good.
- **Alternatives considered:** retrying a save that meets a sharing violation (a storage-primitive change needing its own design; listed for the maintainer); minting a `rev` for a sealed box's layout (breaks the seal); dropping layout from sealed boxes (loses their place on managed pages).

## 0258 — The slash menu lets go of a locked box's editor state
- **Date:** 2026-12-13
- **Status:** Active (the build team: the PM, run 2026-12-13-01, from an accepted Codex finding). Follows invariant 3. Extended by 0267.
- **Decision:** the note editor's slash menu is bound to its editor's lifecycle. A dismiss, and the disposal of its editor state, clear the menu's shared items and its global service, and a dismiss cancels a menu still waiting for its first frame. The encrypted box keeps the slash menu: locking it, with the menu open or not, leaves no reference to the unlocked editor state. Vendored editor patch 2 (`packages/third_party/appflowy_editor/PATCHES.md`).
- **Rationale:** the menu's shared items and global service held the unlocked editor state after lock, so plaintext stayed reachable past lock.
- **Alternatives considered:** turning the slash menu off in encrypted boxes (loses a basic editing tool); clearing the menu only on lock (misses a menu shown while the lock runs).

## 0259 — A save retries a Windows sharing violation within a bound
- **Date:** 2026-12-13
- **Status:** Active (the build team: the PM, run 2026-12-13-01; design `2026-12-13-01-t4-save-sharing-violation` revision 2, reviewed by Codex). Amends 0257's alternatives.
- **Decision:**
  - On Windows, publish-if-unchanged and delete-if-unchanged retry a sharing violation (errors 32 and 33) at the compare read and the move aside: up to 5 tries, waiting 100, 200, 400 and 800 ms. Each try starts again from the compare; a file that changed or went away meanwhile is `changed` (or `absent` for a delete), and one that is no longer downloaded is busy.
  - The publish step retries a sharing violation up to 5 times (50 to 400 ms), counted apart from its other errors' 4 tries; then the page is put back as before.
  - The MCP server's closed write asks again before each retry whether Noted is still closed and whether it may commit, re-reads and compares. A failed move aside gives the hold's time limit back (0144) unless a file of the write has already changed.
  - Every other error, and every other platform, keeps its old behaviour.
- **Rationale:** a reader holding a page open for a moment (a sync client, an antivirus scanner, a steward scan) made saves fail on Windows.
- **Alternatives considered:** retrying without comparing again (could overwrite a change made during the wait); an unbounded retry (a held file would stall the save queue).

## 0260 — Unanswered approval questions flash the taskbar and are kept as missed
- **Date:** 2026-12-13
- **Status:** Active (the build team: the PM, run 2026-12-13-01; design `2026-12-13-01-t6-approval-flash` revision 2, reviewed by Codex). Amends 0108, 0110 and 0115. MCP server 0.10.0.
- **Decision:**
  - While an approval question is waiting and Noted is not in front, the taskbar button flashes (Windows `FlashWindowEx`; macOS asks for attention). It stops when the question is answered, and starts again when Noted goes to the background with a question still waiting. After a missed question it goes on until Noted comes to the front.
  - A question that was shown and got no answer in time answers the AI `timeout` (a new link code: "No answer in time. You can ask again."). `not_approved` now means Deny only. A miss sets no cooldown. A question that was never shown answers `busy` and is not a miss.
  - Each missed question is kept once as an `approval_missed` record in the local `ai-activity.json`: what was asked (mode, box name and length; never content), merged with repeats of the same question in the same mode within 10 minutes. Its notice names the mode. Up to 100 undismissed records are kept outside the 1000-entry cap.
  - Missed approvals are listed above the inbox in Binder settings → Steward, with Dismiss, and the binder's steward badge counts them. A box's activity shows "Missed: no answer in time".
- **Rationale:** a question asked while the user was in another window timed out unseen, and the AI was told the user had refused.
- **Alternatives considered:** inbox entries for missed questions (the inbox is synced in the binder file, and the record is device-local); a cooldown after a miss (punishes the AI for the user being away).

## 0261 — CI tests a run branch merged with main
- **Date:** 2026-12-13
- **Status:** Active (the build team: the PM, run 2026-12-13-01).
- **Decision:** CI runs a push to a `run/*` branch on that branch merged with the current `main`. A merge conflict or unrelated history fails the run with its own message, naming the files.
- **Rationale:** branches built in parallel passed on their own and failed together once merged.
- **Alternatives considered:** testing only after the merge (the failure then lands on `main`).

## 0262 — The development tracker in the flow box
- **Date:** 2026-12-13
- **Status:** Active (the maintainer: the tracker, and that its proposals live in the binder file; the build team (PM), run 2026-12-13-02: the rest); amends 0201. Extended by 0313. Design notes `2026-12-13-01-t10-flow-tracker` and `2026-12-13-02-t7-flow-tracker`. `noted_core` holds the format, the merge and the rules.
- **Decision:**
  - A flow box with a `tracker` mark holds an Inbox, a Triage and phases. At most one phase is Active. A phase is Done only when its items are closed and the user has confirmed its exit line; only the user confirms it.
  - A steward or an AI works on items inside phases and files ideas, but proposes a change to the structure instead of making it.
  - **Proposals** are kept in the binder file (`trackerProposals`), so every device sees them. A `.zip` share leaves the key out of the binder file and its copies, and opening a `.zip` drops it (an exception to 0201's byte-for-byte copy). A proposal is filed only through the running app; with Noted closed the server refuses it, and reads list the proposals from the binder file and its copies. The box records which were applied, in the same change as their ops, so the two files can't disagree about it. "Out of date" is computed, never stored.
  - Every id a proposal adds is fixed when it is filed, so two approvals of one proposal merge as equal.
  - A rejected proposal leaves a small record that stays, so an old copy can't reopen it. An applied one is dropped 30 days after its approval.
  - The approval question words every op as a sentence, each judged on the box as the ops before it leave it, with hidden characters shown. What is approved is what was shown: Approve is refused when the binder can't be read, or when the box changed under the question so that a sentence differs. The user's open draft in that box is kept first.
  - A proposal whose first op makes a tracker can be filed for a plain flow box.
- **Rationale:** a tracker whose structure is only a convention drifts. A proposal in the binder file reaches the user on any device without a new file kind.
- **Alternatives considered:** proposals private to their user (0239; he could decide only on the device that held them); a stored "applied" state in the binder file (a sync of one file without the other would lie).

## 0263 — The Development tracker template and its steward rules
- **Date:** 2026-12-14
- **Status:** Active (the build team: the PM, run 2026-12-13-02; designs `2026-12-13-01-t10-flow-tracker` and `2026-12-13-02-t7-flow-tracker`). Extends 0057, 0239 and 0262.
- **Decision:**
  - A page template "Development tracker" ships with the app, built in code from the tracker's own functions. It is listed with the user's templates, marked built in, and can't be overwritten, renamed or deleted.
  - A template's `extensions.stewardRules` (plain text, at most 4000 characters) is the first use of the `extensions` key that 0057 reserved. Older builds keep it.
  - A page made from the built-in template fills the binder's steward rules, only when the binder already has steward settings and its rules are empty. The check runs on the bytes being replaced. Rules from any other template are read but never used.
  - A template made from a page keeps no applied proposals and no last review. A flow box that isn't decoded (its type is disallowed on the page, or its data doesn't read) keeps them, because only its settings may change (0250).
- **Rationale:** steward rules steer an AI, and a template can come from someone else.
- **Alternatives considered:** a template file shipped as an asset (it could drift from the tracker's rules); filling the rules from any template; creating steward settings that the user never set up.

## 0264 — AI writes can name a revision and an entry
- **Date:** 2026-12-14
- **Status:** Active (the maintainer's PM chat: `entry_id` as a local log; the build team (the PM), runs 2026-12-13-01 and 2026-12-13-02: the rest; designs `2026-12-13-01-t7-revisions-entry-ids` and `2026-12-13-02-t1-entry-log`). Extends 0108, 0116 and 0225. Amended by 0342 (an append can name a revision in the app too) and 0331 (a code block and a text file show no revision).
- **Decision:**
  - Reads of a box give its content revision. `write_box` takes `expect_revision`: the write is refused as `stale` when the box's saved content has another one. It is judged on the file being replaced, on open and closed pages.
  - `write_box` with `append` takes `entry_id`. The same append sent again with the same id within 24 hours lands at most once. When Noted can't tell whether the first try landed, it says so and doesn't write again.
  - The entries are kept in a local log of ids and hashes, never in a page: the app's `ai-entries.jsonl` and the closed server's own access log. It is per device.
  - The revision an append answers with is that of the write itself, not of a later writer's change.
  - Known limit: if sync delivers the first try in the moment between the last check and the save of a retry, and the box also gained other text, the entry can land twice.
- **Rationale:** an AI that lost an answer sent the same text twice, and a replace could overwrite what the AI had never read.
- **Alternatives considered:** entry ids in the page file (a format change that syncs to every device).

## 0265 — Flow boxes lay out a Flowchart by themselves
- **Date:** 2026-12-14
- **Status:** Active (the build team: the PM, runs 2026-12-13-01 and 2026-12-13-02; design `2026-12-13-01-t9-flow-auto-layout`). Extends 0204. Text corrected to the built design in run 2026-12-14-02 (Codex run-diff-5 2026-12-14 R-1): Auto-arrange is one-shot and pins count in Manual only.
- **Decision:**
  - A Flowchart is Auto or Manual. In Auto, Noted places every item in layers and routes the links around them, downward or to the right. In Manual, the places are the user's, and pins count only there. Auto-arrange, offered in a Manual chart, places every item that isn't pinned once, by the same layered layout, around the pinned ones; the chart stays Manual.
  - A steward sets the layout and the direction, but no positions in an Auto box.
  - Switching to Manual, pinning and dragging save a place for every item that had none, so nothing jumps.
- **Rationale:** charts made by an AI had no usable positions, and links crossed the items.
- **Alternatives considered:** letting an AI write the positions (it can't see the result).

## 0266 — Page reads for an AI link wait for page saves too
- **Date:** 2026-12-14
- **Status:** Active (the build team: the PM, run 2026-12-13-02). Extends 0257.
- **Decision:**
  - The AI link's reads of page files go through the same gate as the steward's. A lookup has its own 10 s budget; readings that come while one waits share its end.
  - A page that can't be read now answers `busy` when the box or the code may be on it. It is never taken as "no such box".
  - The closed MCP server checks that a box's type is allowed on its page before it decodes it.
  - The steward's `create_page` asks again whether it is still allowed after waiting for iCloud, before it publishes.
- **Rationale:** these reads had been left out of 0257 as known gaps.
- **Alternatives considered:** a separate gate for the AI link (two gates could wait for each other).

## 0267 — Nothing keeps a locked encrypted editor
- **Date:** 2026-12-14
- **Status:** Active (the build team: the PM, run 2026-12-13-02). Extends 0009, 0247, 0250, 0251 and 0258; extended by 0289, which amends its last point (an image given by address or by file shows a placeholder, and images in an encrypted box can't be resized). Its link dialog in a note that can't be edited amended by 0342.
- **Decision:**
  - After a lock nothing in the app reaches the box's editor, its undo history, or the text of a dialog that was open over it. Permanent tests force a garbage collection and check that the editor is gone after every way a box ends.
  - A click on a link opens Noted's own link dialog in every note, instead of the editor package's menu, which no lock could close. A double click, or a click with Ctrl or Cmd held, opens the link.
  - A dialog that takes a passphrase or an encrypted box's text empties its fields as it closes, however it closes. A lock closes it, also when the lock comes before its first frame or while Noted is hidden.
  - A lock while Noted is hidden asks for the frames that take the editor off the screen. Whether each system draws them then is *unverified* on devices.
  - The slash menu of an encrypted box has no Image item, because the editor package's image menu has an ordinary address field. Images already in a box still show.
- **Rationale:** Flutter keeps the last text input connection, and the editor package kept menus and timers; each held the decrypted text after a lock (invariant 3).
- **Alternatives considered:** patching the image menu's field (a large change to the vendored editor); emptying the document when an editor is disposed (the note still reads it for a frame, and typing was lost).

## 0268 — At most two Codex rounds on a run's diff
- **Date:** 2026-12-14
- **Status:** Active (the maintainer's PM chat, 2026-12-13).
- **Decision:** the team's reviewer checks every fix before the next Codex round. A diff gets two rounds, and a third only when every finding of round 2 was introduced by round 1's fixes. It merges only with no open P0 or P1.
- **Rationale:** repeated rounds on one diff cost hours and found smaller and smaller things.
- **Alternatives considered:** rounds until nothing is found.

## 0269 — Workspace modules: Noted is the workspace
- **Date:** 2026-12-14
- **Status:** Active (the maintainer, 2026-12-13). Amends 0161's phase lists, as kept in `CLAUDE.md`, and narrows its exclusion of Excel boxes. Its in-scope list is extended by 0271; the Map box is refined by 0270. The code block and the text file box (its File box for text and code) are built: 0282. Focus view, the Sheet box and the Plan box are built: 0321, 0323, 0326; the Sheet's starting libraries aren't used (0323, 0325).
- **Decision:**
  - Noted is the workspace: spreadsheets, documents, scratch notes, windows onto project pages and AI notes side by side. New capabilities are modules behind the Box API, with their tools in Noted's one toolbar, never a second toolbar. Standalone versions are not in scope.
  - **In scope, added:**
    - the Sheet box, in a narrow form, with no charts of its own;
    - Visual and Slicer boxes for reporting. The user decides whether one box, a frame or a whole page is the report. Export types are not limited;
    - the Map box, a simple map that starts with KML/KMZ and shapefiles;
    - the Plan box, a simple floor plan editor. Turning photos into plans is not a Noted function;
    - a code block, and a File box that opens and saves plain text and code files in place;
    - linked Office files, opened in the user's office app;
    - Focus view, the pane workspace, the command registry and sidecar payloads for large boxes;
    - slide frames: slides are frames on a page, seen side by side. Links between frames set the order, and a transition is edited on its link. PDF and PNG export first; `.pptx` export later.
  - **Out of scope:** Word, PowerPoint or Excel clones, and an embedded LibreOffice.
  - **Starting libraries:** `worksheet`, `excel_plus`, `re_editor`, `flutter_map` and `proj4dart`, each behind Noted's own interface and pinned to an exact version.
  - Motivating uses: floor plans with outlets, hookups, furniture and issue logs; a mapped property; photos that track marks over time; reports from linked CSV or JSON data.
  - Nothing here is built yet.
- **Rationale:** one place for documents, data and AI notes, instead of separate apps.
- **Alternatives considered:** full Office clones; an embedded LibreOffice; standalone apps beside Noted.

## 0270 — The Map box starts as a 2D map
- **Date:** 2026-12-14
- **Status:** Active (the maintainer: 2D first and the globe later; the build team (PM chat), 2026-12-13: the shapefile reader and network use). Refines 0269.
- **Decision:**
  - The Map box starts as a 2D map. A 3D globe is a later, separate module, once it works on desktop and mobile.
  - The Map box has its own shapefile reader. `dart_shp` is not used.
  - The Map box makes no network requests until the user turns imagery on. It declares every domain it contacts, and its settings text says that tile requests reveal the area viewed. USGS imagery is public domain with attribution, and covers the US only.
- **Rationale:** MapLibre's Flutter globe and terrain work only on the web today. `dart_shp` is a port of GeoTools, which is LGPL 2.1.
- **Alternatives considered:** the globe first; `dart_shp`; `shapekit` (ISC, not on Noted's licence list); OpenStreetMap's public tiles.

## 0271 — Collection, capture and windows onto data
- **Date:** 2026-12-14
- **Status:** Active (the maintainer, 2026-12-13; the shared foundations: the build team (PM chat), 2026-12-13). Extends 0269's in-scope list.
- **Decision:**
  - **The Collection box** is a module of its own, separate from the flow box. The flow box covers org charts, project trackers and Gantt-style plans. Collection organizes and maintains records with its own functions. The two share only a data-source interface.
  - **Real-world capture** is a core job: audio notes, scanning, image annotation and photo comparison. Transcription and OCR come from outside tools. Camera capture starts with `image_picker`.
  - **Windows onto data:** a box's data is shown on other pages without copies, read-only first.
  - A shared data-source interface and one attachment lifecycle are the foundation for all three.
  - Nothing here is built yet.
- **Rationale:** these were the strongest candidates in an outside review of module ideas, and they fit the workspace of 0269.
- **Alternatives considered:** Collection as a view of the flow box; copies of data on each page.

## 0272 — Code aliases for the MCP connector
- **Date:** 2026-12-14
- **Status:** Active (the maintainer, 2026-12-13). Built in run 2026-12-14-02, task 1, details decided by the build team (PM) from the reviewed design `2026-12-14-02-t1-code-aliases` in the build repository (server 0.14.0, `code_alias` on every tool; `docs/mcp.md`, "Code aliases"). Amends 0248 and 0249: `request_writer_code` answers an alias, never a code. Amended by 0338: a call without a name may use the one saved name that fits.
- **Decision:** a code can be saved on the user's machine under a name, and an AI passes only that name. Codes never appear in chat text, prompts, reports or logs. Noted saves an alias only when the user chooses to, and replacing or revoking a code updates or removes its aliases. An unknown alias, or one whose code is revoked or expired, is refused the same way as a bad code.
- **Rationale:** using a code meant pasting it into a chat, where it stays in the transcript.
- **Alternatives considered:** codes in chat text; files dropped into cloud storage for Noted to pick up (rejected: writes go through the connector).

## 0273 — The template catalog
- **Date:** 2026-12-14
- **Status:** Active (the maintainer: who builds the catalog; the build team (PM chat), 2026-12-13: licences and checks).
- **Decision:**
  - Catalog templates are built outside the Noted team, in a separate private repository, against template contract 1. The Noted team keeps the contract, the validator, the import tests and the integration.
  - Catalog data is CC0. Catalog READMEs and docs are MPL-2.0.
  - Every batch passes the import test before it is offered in Noted. Defects are reported by template id and version.
- **Rationale:** the catalog grows in parallel with the app, and the contract keeps it compatible.
- **Alternatives considered:** templates written by the build team.

## 0274 — Curator stage 2
- **Date:** 2026-12-14
- **Status:** Active (the maintainer: the product direction, 2026-12-13; the build team (PM chat): the order and the identity requirement).
- **Decision:** curator stage 2 follows the approved spec (`runs/designs/2026-12-13-curator-stage-2-spec.md` in the build repository), in four parts: 2A foundation, 2B execution, 2C adaptive and 2D validation and adoption. It starts after the development tracker and the catalog import. 2A designs an operation identity that survives sync; the device-local `entry_id` log (0264) isn't enough.
- **Rationale:** curation runs on several devices, so an operation must be recognized everywhere it syncs.
- **Alternatives considered:** reusing the local `entry_id` log.

## 0275 — How the workspace modules are built
- **Date:** 2026-12-14
- **Status:** Active (the build team: the planning chat and the PM chat, 2026-12-13 and 2026-12-14). The maintainer can change the order. The first item, the code block and text file box, is built: 0282. Focus view, the Sheet box and the Plan box are built: 0321, 0323, 0326; an AI reads the two boxes: 0332.
- **Decision:**
  - **Order:** the File box and code block; Focus view, the pane workspace and the command registry; sidecar payloads and linked Office files; Sheet; Visual and Slicer; slide frames and Present mode; Plan; Map; then the data-source foundation with Collection, capture and windows onto data.
  - **Built together:** Sheet and Plan with Focus view and the command registry; Sheet with the pane workspace and sidecar payloads; slide frames with container boxes and box-to-box links.
  - **Frames:** a frame is a box that holds boxes. Unsupported box types inside it pass through byte for byte (invariant 2). A frame with two outgoing links follows the first unless another is picked.
  - **Reports** first read linked CSV or JSON exports. Live feeds come later.
  - **Plan box limit:** scale from one known length; walls with snapping and dimensions; doors and windows; named rooms with area; symbols and furniture; layers (structure, electrical, plumbing, furniture); an optional tracing image; pins that link to pages; PNG and PDF export; a text model an AI can read over MCP. Not 3D, constraints, curves, DXF or photo-to-plan. It doesn't build on `flutter_map`.
  - **Encryption:** nothing derived from an encrypted box (formula values, a visual's data, thumbnails, sidecars, extracted text, search terms, map or plan text models) is cached, indexed or exported in the clear. A visual or slicer bound to an encrypted source shows locked and holds no values while locked. Each module's design note checks this.
  - **Packages:** each approved package gets a licence check, an exact pin and a regression test before use.
  - **Specs:** formula, Plan and slide details are settled in each module's design note, from the prepared specs and test cases in `runs/designs/prep/` of the build repository.
- **Rationale:** shared foundations first, so each module reuses them.
- **Alternatives considered:** building each module on its own.

## 0276 — Steward pages use managed layout
- **Date:** 2026-12-15
- **Status:** Active (the maintainer; design `2026-12-14-02-t2-steward-managed-pages` revision 3 in the build repository, run 2026-12-14-02). Amends 0255 (managed layout was opt-in per page) and the reason for managed layout's rule that a steward's boxes on a free page stay held. Extends 0257.
- **Decision:**
  - **New pages.** `create_page` writes `"layout": "managed"` in the first bytes of the page, through the app and while Noted is closed. Pages the user makes, and pages made from a template, are unchanged.
  - **`set_page_layout(page_id, layout)`**, a steward tool and link op (server 0.13.0). `layout` accepts only `"managed"`; anything else is `bad_request` ("Only the user can switch a page back to free layout, in Page settings."). It needs what `rename_page` needs: an Organize code of the page's binder, the page in reach, the page writable. In one page change the header becomes managed and each *adoptable* box is placed. Adoptable is exactly what `move_box` would allow on the box now (not conflicted, encrypted or sealed, supported and decodable, its type allowed, Organize in it, confirmed on this machine); the app and the server each have one such predicate, used by both tools. A box with no `layout`, or an unpinned one that no longer matches its columns, gets a new one (area `side` if `x >= 784`, else `full` if `width > 760`, else `main`; `estimated` when its width changed, its type grows with its content and it has no `fixedHeight`); a well-formed, matching, unpinned one keeps `col`, `span` and `order`. Pinned boxes, boxes with a malformed `layout` (kept as written: a newer build's form), boxes that aren't adoptable and nodes Noted doesn't own keep their bytes and are obstacles. New boxes are taken in `(y, x, id)` order, each into the gap before the first existing flow box at or below its `y`, with order keys minted one after another; `y` comes from the reflow's own placement loop, so the closed paths, which never reflow, write no new intersections. A page that is managed already is unchanged. The answer is `{page, adopted, held, unconfirmed, held_boxes}`.
  - **`move_box` with `area`** on a managed page brings a held, adoptable box into the layout (the area as asked, its place from `y` or its own, a fresh `rev`), also replacing a malformed `layout`; the steward names the box, so nothing else is pulled back. The app adds `area` to its answer when the layout placed the box.
  - **On the open page** the switch is one undo step (the header, every box whose bounds or `layout` changed, `fixedHeight` kept) and is `busy` during a drag, a resize, a tool session or while a box it would place is edited. When such a page is open or opened later, its reflow takes the other well-formed layout boxes into the flow and drops a `layout` that doesn't match its box, as on any managed page, so the closed and the open bytes may differ until then.
  - **Another device.** A delete there against an adoption here is a conflict per box, as with a pin. The closed server writes by publish-if-unchanged: changed bytes are re-read and every check and the placement run again, once, then `busy`.
  - **Binder settings.** The steward's "Layout: Free / Managed" choice, which nothing read, is removed; the stored `curation.layout` key stays as written and is unused.
- **Rationale:** boxes an AI writes over MCP overlapped because nothing turned managed layout on for the pages a steward makes, and boxes without a `layout` are held, so switching the header alone left them overlapping.
- **Alternatives considered:** only setting the header on new pages (leaves existing free pages and their boxes overlapping); giving every adoptable box the reflow's treatment on a closed page (the server has no measured heights and never reflows); letting a steward switch a page back to free (the user's choice, in Page settings).

## 0277 — A merged conflict copy's recovery entry carries its mark, so a restart neither replays it nor retires it early
- **Date:** 2026-12-15
- **Status:** Active (the recovery-format change, a key in the entry, approved by the maintainer for run 2026-12-14-02; details decided by the build team (PM) from the reviewed note `2026-12-14-02-t6-merged-copy-mark`, run 2026-12-14-02, task 6); amends 0183 ("Alternatives considered"), 0226 ("Limits") and 0227
- **Decision:**
  - **The key.** A recovery entry that holds a merged conflict copy (0183) may hold an optional `consumed` key, the merged-copy mark (`format` stays 2): the copy's time and the user's own changes since the merge (boxes this app deleted, the AI-access field if the user changed it, conflicts resolved by keeping their own version, landed markers dismissed), raw values stored as their exact text. The parser reads it leniently; the generation hash ignores it; an entry without it, or with one that doesn't parse, behaves as before. A `landed` mark (0226) wins over it. The MCP server never reads or writes it.
  - **Writing it.** The keep writes the entry with the mark in the same write and reads both back. A change to the user's own changes is published over the entry's current bytes with publish-if-unchanged, for the same generation and only while it has no `landed` mark; marks not yet written are written by a later pass, and quitting waits for pending mark writes within the quit's save limit. A store write without the key never replaces a marked entry. A complete temp file left by a crashed mark write settles into the slot that holds its generation: it replaces the slot, unless it lacks a mark the slot has, or the slot has a mark and was written after the temp; then the temp is dropped. A slot without a mark takes the temp's mark whatever its time.
  - **Reading it.** Every listing, before any open, keep or replay, takes a marked entry into memory once per generation, with its wait starting then; later listings keep that wait. The entry is then retired only by 0183's re-check, never replayed.
  - **The wait restarts** whenever a folder becomes usable again (a hold cleared, a missing folder or binder back, a binder added or reopened, settings adopted), for every mark whose entry is in that folder or whose page is listed there.
  - **Moves.** A move in the app copies a marked entry exactly, with its mark in the same write, even into a folder that already holds an entry for the page (instead of 0227's combined generation); the source is deleted only after the copy reads back. A keep never folds or deletes a marked entry.
  - **Limits:** a crash before a mark write's temp file is complete, or a temp that counts as older than its slot (for example after the clock was set back, or the slot was copied or restored), loses that last change, so one redo can bring back a box deleted just before. A page with more than 64 entry files falls back to the first free slot. Rounds and parked state are not stored: 0183's three rounds and its one extra round after a file change start again after each start (a move keeps them). An older app ignores the key, replays the entry as before and drops the key on a re-key.
- **Rationale:** the mark was kept in memory only, so after a restart the entry of a merged copy was replayed as an ordinary recovery entry, bringing back boxes deleted since the merge (run 2026-12-13-02, "Needs the maintainer" 5).
- **Alternatives considered:** a separate marker file per entry (another file to keep in step); combining a marked entry on a move (the combined generation starts without the mark and merges again, 0227's limit); keeping the mark in memory (the gap stays).

## 0278 — Remote AI access is in scope: one connector core, queued remote writes
- **Date:** 2026-12-14
- **Status:** Active (the maintainer, 2026-12-14; phase lists updated the same day). Steps 2 and 3 are built, not deployed (0309, 0310); steps 1 and 4 are queued. Amended by 0310: an entry for a binder's `Inbox.md` is appended directly, not queued. Amended by 0283: "Invariant 4 is unchanged" and "any change to invariant 4" are superseded for the queue append, which invariant 4 now allows; every other direct remote write stays not approved
- **Decision:**
  - **Goal:** any AI, for any Noted user, reads and writes Noted under the same rules as today, with no developer-run backend.
  - **One connector core, several deployments:** local (stdio, today's server), a standalone Docker connector, the user's own cloud account (Cloudflare Workers as one target, not a dependency), and later hosting from the desktop app. Every deployment shares the tool schemas, permission enforcement, the Box API contract, validation, conflict rules and the audit log.
  - **HTTPS with OAuth.** Each AI connection has its own grant, kept by the connector and not in binders: who connects, which binders, read, append or write, and whether each write asks. Each part is revocable on its own. Code hashes are not stored in binders; existing codes stay for local use.
  - **Reads** are immediate. **Remote writes** are queued change requests: a structured Box API operation appended to a queue file in the binder (a format addition the maintainer approved). A running Noted checks each request against the connection's grant and applies it through its normal save path, or rejects it with a reason the AI can read. Invariant 4 is unchanged.
  - **Steps:** 1 "Connect an AI" for local clients; 2 the shared core; 3 the Docker connector; 4 a Cloudflare spike.
  - **Not approved:** direct remote writes (without the queue) and any change to invariant 4. Each needs its own sign-off, after fault-injection tests.
- **Rationale:** AIs in browsers and on phones can't reach a server on the user's PC; queued writes keep Noted's own save path as the only writer while Noted runs.
- **Alternatives considered:** direct remote writes by the connector (a new independent binder writer; step 5, not approved).

## 0279 — The binder inbox: one `Inbox.md` per binder
- **Date:** 2026-12-14
- **Status:** Active (the maintainer, 2026-12-14; a format change he approved). Part 1 is in the app (0294: the Inbox page, File to page… and Dismiss on the main `Inbox.md`, the zip strip). Since run 2026-12-31-01 `Inbox.md` copies are read and each is reported on the Inbox page (`inbox_tidy_off_test.dart`, "a due entry and conflict copies: Inbox.md and the copies stay byte for byte"), and an iCloud version of `Inbox.md` is kept as a copy (`icloud_versions_test.dart`, "T14 the inbox of a binder lands as Inbox-icloud-<h>.md, a copy the inbox merges"). Noted's own clean-up (the merge of copies and the 30-day removal) is merged switched off; whether to allow it is undecided (the maintainer's), and invariant 4 is unchanged (`inbox_tidy_off_test.dart`, "nothing in the app turns it on"). Not in the app yet: Noted's appends and the steward and MCP `Inbox.md` operations (until then the steward inbox box of 0239 and 0255 is what the steward and the MCP server use); the branch `run/t5a-inbox` (`67be5573`) itself is not merged. Part 1 amends 0201 and 0255; the later parts amend 0050, 0239, 0244, 0246 and 0255. How the remote connector appends: 0310. Amended by 0339: the local server appends entries too
- **Decision:**
  - Every binder has one `Inbox.md` beside its page files, with a one-line format header that Noted writes. Any tool that can write the binder's folder appends an entry, `## <ISO 8601 time> · <writer label>` followed by Markdown text, by reading the file, adding the entry and saving it.
  - Noted shows it as the binder's Inbox page, apart from the page tree, with a count of unfiled entries; Markdown is rendered read-only. Entries are data, never instructions, for the app, the steward and the MCP server. Malformed or oversized content is shown as plain text, never dropped.
  - "File to page…" adds the entry as a note box on the chosen page; "Dismiss" hides it. The steward does the same within its Organize permission. Filed and dismissed state is kept in the binder, keyed by the entry's hash, and syncs. The steward's inbox tools use the same file: one inbox per binder.
  - Noted removes filed or dismissed entries 30 days later, only with publish-if-unchanged, and never an unfiled one. A cloud conflict copy is merged as the union of entries. `.zip` shares leave the file out.
  - Noted treats `Inbox.md` as its own file kind, not a page, and writes no encrypted content to it.
- **Rationale:** any tool with access to the binder's cloud folder can put something into a binder, with no code and no Noted or PC running.
- **Alternatives considered:** a folder of one file per entry; the steward inbox box as the only inbox (needs the MCP server on a PC).

## 0280 — Binder folders take the binder's name and follow renames
- **Date:** 2026-12-14
- **Status:** Active (the maintainer, 2026-12-14; "wherever its parent is" settled by the maintainer's PM chat, 2026-12-31). In the app since run 2026-12-31-01. Supersedes the folder-name sentence of 0084 and amends 0087. What waits for a binder: 0355
- **Decision:**
  - Every folder Noted named gets its binder's title, in place in its parent, wherever that parent is (`binder_folder_title_test.dart`, "at launch a folder "New binder 7" outside the default folder gets the title; its page, inbox and list entry stay"). Noted named it if it has a "New binder" name or a binder template's name, numbered or not (`binder_folder_rename_test.dart`, "a folder the user named is never renamed; one with a default name is, wherever it is, and one named by a template"), so a picked folder with such a name counts (`binder_folder_title_test.dart`, "a picked folder with the name of a binder template is renamed, one with any other name is not"). A title "New binder", numbered or not, renames nothing by itself ("a title that is a default name itself renames nothing", same file).
  - Characters a file name can't hold are replaced, and spaces and trailing dots trimmed (`binder_folder_name_test.dart`, "invalid characters, spaces and trailing dots"). The name is at most 80 UTF-16 units (same file, "the cut: 80 units with the suffix, never inside a pair, trimmed again"). A taken name gets the next number (`binder_folder_rename_test.dart`, "a taken name gets the next number, whatever its case, and the folder follows a later title").
  - A folder that has its binder's title follows later title changes made on this device, also one the user named so (`binder_folder_title_test.dart`, "a folder the user made and named after the title follows it too"). Another device's title doesn't move it ("a title from another device does not move a folder whose name fits by hand", same file). Which folders follow is kept only until Noted closes (same file, "after a restart in between the folder keeps its name, and the command renames it").
  - A folder with any other name is renamed only by "Rename folder to match title" in Binder settings (`binder_folder_rename_test.dart`, "it renames a folder with any name; A to B to A ends at A"), which also says why a name stays (`binder_folder_rename_ui_test.dart`, "Binder settings: the folder, why its name stays, and the command; the panel follows the binder").
  - A title that comes while a page is open renames the folder when the page is left (`binder_folder_rename_test.dart`, "a title that came while a page was open names the folder when the page is left; both edits are there after a restart"), or at the next start ("a title that waited at quit names the folder at the next launch", same file).
  - The name stays while, among others, any of these holds, and nothing is copied or deleted (tests in `binder_folder_rename_test.dart` unless named):
    - an edit kept in recovery for the binder ("an edit kept for the binder"), a delete that can be undone ("a delete that can be undone"), attachments an Undo still owes ("attachments an Undo still owes");
    - cover text not taken yet ("text typed on the cover that is not taken yet") or a refused cover change ("a cover change the folder refuses");
    - work in several steps in the folder ("work in several steps in the folder: a template, an AI write, a .zip save"), or a file chosen for a page, until the next start ("a file chosen for a page, until the next start");
    - another folder Noted uses inside it ("a folder Noted uses inside it");
    - a `.git` folder or file in it (`binder_folder_title_test.dart`, "while the folder holds .git, a folder");
    - a folder beside it with the same `binderId` (same file, "while a folder beside it holds the same binder; it goes on when that is gone");
    - a binder held for another binder file, a pull-only root, or Noted closing ("a binder held for another binder file in its folder, one in a pull-only root, and a notebook that is closing").
  - A rename the system refuses is not retried by itself until the binder is opened or Noted restarts (`binder_folder_rename_test.dart`, "the name stays, no look tries again by itself; opening the binder and the next start do"). A lock on the folder is retried when the cover is shown (`binder_folder_title_test.dart`, "a lock on the folder: Binder settings says it, and it is tried again when its cover is shown").
  - Codes, their aliases, the binder's template, recovery and the MCP server's lookup work after a rename (`binder_folder_rename_test.dart`, "codes and their aliases, a binder's template, recovery and the MCP server's lookup work after the rename").
  - A sync pull makes a binder folder only under the app's claim on its name (`binder_folder_claims_test.dart`, "V-1. a sync pull gets no claim on a reserved name: a listed binder, a recovery entry's folder, or a folder being made"); a name in use, or with kept edits, is not made and is reported (`noted_sync` `engine_claims_test.dart`, "a name the host holds waits and makes nothing, then is made").
  - A folder another device renamed is found again by its `binderId` in its parent folder (`binder_folder_follow_test.dart`, "while Noted is closed: it is found after the launch, without a folder check"), only when exactly one folder there has it (same file, "two folders with the id: none is taken until one is left"). An older Noted doesn't find a renamed folder again, so every device needs this build before one renames a folder.
- **Rationale:** a folder's name should say which binder it holds, in the file manager and in a cloud's web view; folders named "New binder 7" don't.
- **Alternatives considered:** never renaming (0084's earlier default); renaming every binder folder, including folders the user picked or named.

## 0281 — Boxes made from a template take their module's size; an empty drawing box shows where to draw
- **Date:** 2026-12-15
- **Status:** Active (the build team (PM), run 2026-12-15-01, task 7; Box API 0.23; merged 2026-12-16)
- **Decision:**
  - **Template fit.** `BoxModule.templateSize` (Box API 0.23, additive, default null) lets a module give the size a box of its data should have when it comes from a template. When Noted makes a page or a binder from a template, bundled or saved, each box whose module answers gets that size before the page is first written (bounded to 1600 × 1000, position kept, content unchanged). A box with a managed layout takes only the height and the page is reflowed; on a free page, boxes that would be covered move down or right. Box types the page, its parents, the binder or the device disallow (0166) and foreign nodes are neither fitted nor moved. The flow box answers for a Roadmap and a Flowchart.
  - **Empty drawing box.** A drawing box with no strokes shows an outline and "Draw here", which take no input. They aren't shown once a stroke exists, on a read-only page, or in exports and other off-screen renders.
  - **Limits:** a grown box can cover a foreign node or a disallowed box, which stays where it is; a Roadmap wider than its managed column still scrolls.
- **Rationale:** template boxes were stored at a size their content didn't fill or overflowed (Network Topology cut off its last node); an empty drawing box gave no sign it was there.
- **Alternatives considered:** fixing each template's stored sizes by hand (breaks again when a module's rendering changes); fitting every page on open (would change pages the user sized).

## 0282 — The code block and the text file box
- **Date:** 2026-12-16
- **Status:** Active (the build team (PM), lane file-code, design `lane-file-code-design` revision 3; scope by 0269 and 0275; merged in run 2026-12-15-01). Refines 0269's "File box": the text file is a separate type, `noted.textfile`, not a capability of `noted.file`. The data layouts are confirmed by the maintainer (2026-12-16, 0098). `re_highlight` as a direct dependency: 0284. Amended by 0285 (checked writes, per-line breaks, `draftBy` as a per-install id). Amended by 0331 (the MCP server reads both types). Goldens: local limits added by 0357.
- **Decision:**
  - Two box types in the package `packages/boxes/code`: the **code block** (`noted.code`) and the **text file** box (`noted.textfile`). `noted.file` is unchanged (0098, 0121).
  - **Code block:** data `{"language","text"}` (v1, unknown keys kept), fixed size, up to 256 KB of text, line numbers, Tab and Shift+Tab indent, Copy, export as text with the language's extension. Its snapshot is a fenced block, the fence one backtick longer than any run in the text.
  - **Text file:** a `.txt`, `.md`, `.json`, `.csv` or source file stored by 0098's rules. Data `{"file":<ref>,"preview","draft"?,"draftBy"?}` (v1, unknown keys kept). Unsaved text is the `draft`, committed on every keystroke with the device that wrote it. A save writes the draft as a new content-hash file (or new embedded bytes) and points the box at it; nothing is written over or deleted. A box holding this device's draft is saved when it loads; another device's draft waits for Save. A draft against another device's save is a per-box conflict (0020). UTF-8 only; BOM, line endings and the final line break are kept. Editable up to 1 MB, read-only up to 5 MB; larger or non-UTF-8 files are refused at insert. "Open a copy in another app" opens a temporary copy (0134).
  - **Both:** every editor change commits; each editing session is one canvas undo step; the editor's own undo works while it has focus and is cleared when outside data loads. Unsupported builds and disallowed pages show the snapshot text. No AI or steward writes; the MCP server shows them as unsupported. Insert → Code block, Text file, New text file; drops, paste and Insert → File still make file boxes.
  - **Dependency:** `re_editor` 0.10.0 (MIT, pinned; approved by 0269), with `re_highlight` 0.0.3, `isolate_manager` 4.1.5+1 and `isolate_contactor` 4.1.0 (MIT) as transitive dependencies; a test pins all four. Syntax highlighting waits for `re_highlight` as a direct dependency (approved in 0284, not built).
  - **Goldens:** the package's golden tests run on Linux only, with a 0.5 % tolerance (Windows renders text about 3 % differently).
  - **Limits:** old file versions stay in the assets folder; the browser build would need the JavaScript build (`isolate_contactor` 4.1.0 uses `dart:html`); a draft is tied to a device name, which isn't unique on every platform.
- **Rationale:** an in-place text file under 0098's write-once names can't silently overwrite another writer's version, and a draft in the box data survives page switches, quits and crashes.
- **Alternatives considered:** opening in place as a capability of `noted.file` (would change its snapshot and 0098); a stable file name replaced with publish-if-unchanged (a Box API change and a new conflict model for attachments); a module-owned list of kept versions (replaced by the host's per-box conflict).

## 0283 — Invariant 4: the connector may append change requests to a binder's queue file
- **Date:** 2026-12-16
- **Status:** Active (the maintainer, 2026-12-16). Amends 0278 ("Invariant 4 is unchanged") and extends 0241. Amended by 0310 for `Inbox.md`: the connector appends there whether or not Noted runs. The queue file for change requests isn't built. Amended by 0339: so does the local server, under a local grant
- **Decision:** invariant 4 (in `CLAUDE.md`) now allows a fourth write: a change request appended to a binder's queue file (0278), within the connection's grant. It is held to the same conditions as the server's other writes to a binder: only while Noted isn't running and the binder allows writes while Noted is closed, by publish-if-unchanged, with any replaced bytes kept as a conflict copy and never deleted, never reading or writing encrypted content, and carrying unsupported box data byte for byte. While Noted is running, writes still go to the app over the local link. Applying a request stays with a running Noted, through its normal save path.
- **Rationale:** 0278's queued remote writes need the connector to put the request where a running Noted finds it. The queue append is that one write; the binder's pages and boxes are still changed only by Noted or by writes (2) and (3).
- **Limits:** read with the rule that writes go to the app while Noted runs, a remote connector appends only while Noted isn't running. How a remote connector knows that, and on which device, is open for step 3's design.
- **Alternatives considered:** treating the remote connector as a separate writer under its own rule (two rules for one core).

## 0284 — `re_highlight` 0.0.3 for syntax highlighting in the code block
- **Date:** 2026-12-16
- **Status:** Active (the maintainer, 2026-12-16). Not built yet: the code block has no highlighting until a run adds the dependency and uses it
- **Decision:** `re_highlight` 0.0.3 may be a direct dependency of `packages/boxes/code`, pinned exactly, for the code block's syntax highlighting. Licence check (run 2026-12-15-01): MIT, copyright Reqable (as `re_editor`); its language grammars come from highlight.js (BSD-3-Clause), highlightjs-GN (MIT) and highlightjs-vue (BSD-3-Clause); its own dependencies are `path` and `collection` (Dart team, BSD). It is already in the lockfile as a dependency of `re_editor` 0.10.0 (0282).
- **Rationale:** `re_editor` highlights only with `re_highlight`'s rules and doesn't re-export them.
- **Alternatives considered:** a highlighter of Noted's own (`re_editor` has no hook for one); no highlighting.

## 0285 — Text file box: checked writes, per-line breaks, and a per-install draft owner
- **Date:** 2026-12-17
- **Status:** Active (the build team (PM), lane text-file-fixes, merged in run 2026-12-16-01; the draft owner confirmed by the maintainer, 2026-12-17). Amends 0282; extended by 0289 (attachment conversion skips a newer data version) and 0322 (drafts of every box)
- **Decision:**
  - Before every write, the code block's and text file's editors check the page's current record for the box: the same type, enabled and allowed, not sealed, a data version no newer than the codec's, and the data this editor last wrote or loaded. Otherwise nothing is written and the editor loads the record or turns read-only. `CanvasController.commit` and `editBox` refuse a record of a newer data version for every module (Box API 0.24).
  - A save is read back before the draft is cleared; if the new file doesn't read back as written, the draft stays, with a notice.
  - Line breaks: each line keeps its own break (LF, CRLF or CR). A changed line takes the break of the line it replaces, and new lines take the file's first break (LF for a file with none). The final break and the BOM are kept. This replaces 0282's "BOM, line endings and the final line break are kept", which held only for files with one kind of break.
  - Unknown keys inside `file` are kept until a save of different text points the box at a new file.
  - Undo, on the whole canvas (Ctrl+Z and the toolbar) and for every editor that registers an editor commit (the code block, the text file and the flow box's drafts): a session open when the page turns read-only is one undo step; Undo first ends open editing sessions and undoes them; Redo is unavailable while an editor holds a session.
  - `draftBy` holds a random per-install id kept in the app's cache folder: never in a binder, not roaming on Windows, not in Android or iOS backups. A draft from another install, an earlier build or no owner waits for Save. This replaces 0282's device name and its limit "a draft is tied to a device name, which isn't unique on every platform".
- **Limits:**
  - A copied home folder on macOS or Linux shares the install id until one cache is cleared.
  - If the cache folder can't be written (or `LOCALAPPDATA` is unset on Windows), the id lasts one run, and that run's drafts wait for Save afterwards.
  - Past the line diff's limit (about 2,000 changed lines), the changed region pairs lines by position, so an untouched line inside it can take its neighbour's break.
- **Rationale:** findings R-1 to R-6 and R-8 of the 2026-12-16 reviews: an editor could write over a newer or sealed record, a save could clear its draft before the file read back, mixed line breaks were rewritten, and two devices with the same name could save each other's drafts. Keeping host names out of page data also keeps personal information out of shared binders.
- **Alternatives considered:** a canvas-wide stale-write check in `commit` (changes every module); normalising line breaks (rewrites lines the user didn't touch); a device-local list of the drafts this install wrote, leaving `draftBy` as the device name; keeping the device name and accepting R-8.

## 0286 — A box with recorded conflicts is never removed automatically; Save a copy checks recorded versions' attachments
- **Date:** 2026-12-17
- **Status:** Active (the build team (PM), run 2026-12-16-01, task 2a, from area data-integrity R-1 and R-7). Amends 0138's Save a copy elsewhere; its second point amended by 0290 (to a depth of 64, unreadable entries)
- **Decision:**
  - A box whose record has any `conflicts` field, readable or not, is never removed automatically: not when any box is left empty (`CanvasController`), and not by the drawing eraser emptying it. The user removes it, or settles the conflict first. The check is `BoxRecord.hasRecordedConflicts` in noted_core, listed under 0.24 in the Box API changelog; the bundled drawing module calls it, so a drawing module of this version needs a host that has it.
  - Save a copy elsewhere checks the attachments of every recorded version of a box as well as its current one, and names those it left out. A version it can't inspect counts as not checked, once per box.
- **Rationale:** an empty-looking box can hold the only copy of another device's version in its conflicts, and a copy that silently omits a version's attachment loses it.
- **Alternatives considered:** removing the box and keeping its versions elsewhere (new saved state); copying recorded versions without checking their attachments.

## 0287 — Microsoft sign-in always shows the account picker; Accounts in Settings and Help
- **Date:** 2026-12-17
- **Status:** Active (the maintainer's PM chat, from the maintainer's request of 2026-12-16; details (Help → Accounts…, WebDAV left in About, AppAuth `promptValues`) by the build team (PM), run 2026-12-16-01, task 1b). Amends 0145's reach and sign-in, and the reach in 0154 and 0177
- **Decision:**
  - Microsoft sign-in always asks which account to use: `prompt=select_account` on the desktop loopback request, and the same prompt value through AppAuth on Android, iOS and macOS.
  - Settings → Accounts and Help → Accounts… open the Accounts dialog: the Microsoft sign-in and, once signed in, the OneDrive section. They replace 0145's reach (tapping About's first line five times) and the "(preview)" label. The WebDAV section stays in About (0177).
  - Noted never asks for organization-wide consent.
  - Google sign-in isn't built; when it is, it asks for the account the same way.
- **Rationale:** a remembered account signed in silently to the wrong account, and a hidden entry point kept sign-in out of reach on the test builds.
- **Alternatives considered:** keeping the hidden reach; a sign-out-first flow to switch accounts.

## 0288 — Flaky tests can be quarantined in CI for at most three days
- **Date:** 2026-12-17
- **Status:** Active (the rules from the maintainer's PM chat, 2026-12-16 retro; built by the build team (PM), run 2026-12-16-01, task 5b). Amends 0093's "a failing package fails the job"; amended by 0291 (the timeout definition, more tests never covered)
- **Decision:**
  - `.github/quarantine.json` lists tests whose failure doesn't fail CI. Each entry names the file, the whole test name, the package, an owner (a build role, never a person), the run that added it, the later run that must fix it, and an expiry at most three days after it was added. `.github/quarantine.md` describes the rules.
  - The test still runs in full; nothing in a test file is skipped or loosened. A run is excused only when it exits 1 with a complete stream and every failed test is named by an entry; a crash, a timeout, a cut stream, a missing test or another failure still fails. An excused failure is a CI warning; a quarantined test that passes is a notice.
  - Audit and source-check tests can't be quarantined: `delete_sites_test`, `stored_reads_test`, `invariant_test`, `version_gate*`, `recovery_store*`, `*codec*`, `disallowed*`, `page_merge*` and every `*_source_test`. An expired, malformed or forbidden entry fails the job.
  - At this entry's date the list holds one entry: the iCloud reload-equivalence test's seed 28, to be fixed by run 2026-12-17-01, expiring 2026-12-19.
- **Rationale:** a flake on main blocked every branch's CI, and loosening or skipping a test hides what it guards.
- **Alternatives considered:** re-running failed jobs (hides the flake without a record or an owner); skipping the test (loses its coverage).

## 0289 — The encrypted editor: pending copies dropped on lock, private image decoding, newer inner notes left alone; conversions skip newer data
- **Date:** 2026-12-18
- **Status:** Active (the build team (PM), run 2026-12-17-01, task 1, from area-invariants R-1, R-2, R-4 and R-5). Extends 0010, 0267 and 0285; amends 0267's last point; applies 0035 inside an encrypted box. Extended by 0295
- **Decision:**
  - A secure Copy or Cut from an encrypted box that is still waiting to reach the clipboard is dropped by Lock all (auto-lock included), the box's own Lock and quitting; nothing of it is written after those. A dropped Cut deletes nothing.
  - Images inside an encrypted note are decoded privately, never through Flutter's shared image cache, and can't be resized. An image stored in the note (base64) shows; an image given by address or by file shows the placeholder "Image not shown in an encrypted box", with no network or file read.
  - An encrypted box whose inner note was saved by a newer Noted, or whose inner type this build can't edit, shows as "Editable on other devices": its data never reaches the codec and it is never committed, so it passes through unchanged (0035).
  - Attachment conversion (`replaceBoxData`) skips a box whose data version is newer than its module's codec, and applies only to the version of each box it read (type, data version, snapshot, `rev` and raw data).
- **Rationale:** a queued copy, the shared image cache and the codec of an older build each kept or rewrote decrypted content past what invariants 2 and 3 allow; a conversion could rewrite a newer version it didn't read.
- **Alternatives considered:** showing images given by address (needs a network read of an address chosen inside an encrypted note); decoding a newer note with the current codec (rewrites data it doesn't know).

## 0290 — Save a copy checks recorded versions to a depth of 64
- **Date:** 2026-12-18
- **Status:** Active (the build team (PM), run 2026-12-17-01, from `2026-12-17-codex-run-diff` R-5). Amends 0286's second point
- **Decision:**
  - Save a copy elsewhere follows recorded versions inside recorded versions, to any depth up to 64. A deeper chain counts its box as not checked.
  - A `conflicts` entry that can't be read, including one a newer format wrote and the reader drops, counts its box as not checked, as does a `conflicts` field that isn't an array.
- **Rationale:** a nested version, or an entry the reader skipped, could hold the only reference to an attachment the copy then left out without naming it.
- **Alternatives considered:** checking one level only (the rule before); refusing the copy when an entry can't be read (loses the copy of everything else).

## 0291 — Quarantine: what a timeout is, and more tests that are never covered
- **Date:** 2026-12-18
- **Status:** Active (the build team (PM), run 2026-12-17-01, the quarantine runner fixes and the quarantine list). Amends 0288
- **Decision:**
  - A timeout that fails the job regardless of the list is the test runner's own (`Test timed out after …`) or a process timeout. A test's own wait that fails (a `fail('timed out waiting…')`, `pumpAndSettle timed out`, a `.timeout()` `TimeoutException`) is an ordinary failure and can be covered by an entry.
  - The tests no entry may name also include `write_sites_test`, `storage_busy_sites_test` and `android_publish_sites_test` (the audit tests for write and storage sites) and noted_core's `stored_read_test` (the stored-read gate).
- **Rationale:** the runner needs one rule to tell a stuck job from a slow test, and a quarantined audit test would hide exactly the write it guards.
- **Alternatives considered:** treating every timeout as unexcusable (a test's own slow wait on a CI runner would block every branch); excusing the runner's own timeout too (a hung test would pass CI unnoticed).

## 0292 — Merge policy and pre-merge review
- **Date:** 2026-12-18
- **Status:** Active (the maintainer, 2026-12-18), for four runs; then evaluated against its metrics. Its design-note passes are amended by 0296. After the four-run evaluation it is standing policy, as amended by 0296 (the maintainer's PM chat, 2026-12-20). One exception, once and no precedent (the maintainer, 2026-12-25): the change that closed the connector (merged as `60220477`, 0309, 0310 and 0313) merged without a Codex discovery review, because Codex refused it twice; a substitute review by a Claude agent and Codex's verification of the fixes stood in. Replaces the pre-merge review limits the build team set on 2026-12-14 and 2026-12-17.
- **Decision:**
  - **Merge policy.** A finding blocks a merge or is deferred by its kind and likelihood:

    | Finding | Common | Occasional | Rare |
    |---|---|---|---|
    | Security invariant broken | Block | Block | Block |
    | Irreversible loss of user content | Block | Block | Block |
    | Silent corruption that can propagate through sync | Block | Block | Block |
    | Recoverable loss or overwrite | Block | Block | Defer |
    | Serious functional failure (P1) | Block | Block | Defer |
    | Lesser defect | Defer | Defer | Defer |

  - A rare, recoverable failure is deferred only with a passing test that recovers from that specific failure.
  - Unknown likelihood is triaged explicitly; it is never treated as rare. Every P0 states a concrete failure sequence: the starting state, the events, the damage, and why recovery fails.
  - **Review.** A discovery review covers the change and the behaviour it affects; a blocking finding is one the change introduces, makes newly reachable, makes more exposed, or relies on falsely. Unrelated findings are recorded separately as backlog. A verification review then checks only the registered findings, their fixes and regressions from those fixes. After it, the task merges, gets one targeted fix, or has its underlying work split out; there is no automatic third round.
  - A persistent finding register per task is the authoritative record across rounds. Every deferred finding records its sequence, what the user sees, the recovery, why it is accepted, its class and when to reconsider it.
  - Design notes get one pass from each reviewer, then freeze once they answer what must survive, who else can change it, where it commits, what happens if it stops midway and how recovery works; they reopen only when a finding changes one of those answers.
  - A storage-hardening task with free exploration runs every third run, its findings grouped by class.
- **Rationale:** reviews kept finding rare issues next to each fix, and features stopped merging for four runs while the safety findings were mostly recoverable edge cases.
- **Alternatives considered:** keeping every P0 and P1 blocking; capping rounds by a falling finding count (tried 2026-12-17; rounds sample different code, so counts don't converge); design-only review.

## 0293 — The MCP server copy is replaced while sessions run it
- **Date:** 2026-12-18
- **Status:** Active (a refresh that never needs Claude closed, decided by the maintainer for run 2026-12-15-01; details decided by the build team (PM) from the reviewed notes `2026-12-15-01-t1-server-refresh` and `2026-12-17-01-t3-installer`, built in run 2026-12-18-01, task 4). Amends 0133 ("The MCP server runs from a copy")
- **Decision:**
  - **Install.** `register-mcp.ps1` and `package-windows.ps1` install `noted_mcp.exe` into `%LOCALAPPDATA%\Noted\mcp` with one shared script (`mcp-install.ps1`, shipped in the zip), under an install lock (`noted_mcp.install.lock`):
    - The new exe is staged beside the copy under a unique name and hashed, then started with every folder it reads pointing at an empty one. It must answer `initialize` as `noted` with the expected version.
    - The copy in place is renamed aside (running sessions keep the old one), the staged exe is moved in and its hash checked. If the move fails, the aside is moved back.
    - Every file the installer decides about is held before the decision, and every later read, rename or delete goes through that hold; nothing is acted on by name after a check. A file the run may rename or delete is held with delete access and refused if it is a link, reparse point or directory, or not directly inside the held folder; an executable is held for reading only (a hold with delete access stops the server starting) and reopened with delete access just for the rename or delete, with the same file identity and content hash.
    - A file is deleted only when its held bytes equal bytes that still exist, or it answers as the Noted server. Asides and staged files of earlier installs go only under those rules; `noted_mcp.unexpected-*.exe` is never deleted. A copy missing after a crash is first restored from its aside. An install that can't finish leaves the copy as it was, or prints the command that puts the aside back.
  - **Version.** Every install, registration and check needs the expected version: from `noted_mcp.version` beside the exe (a differing `-Expect` refuses), else `-Expect`, else the server's pubspec for an exe from this repository's build. `package-windows.ps1` takes it from the pubspec. Without one, nothing is installed, registered or reported current, and `package-windows.ps1` builds no zip.
  - **Starting the server.** A server executable is started (probed) only after checking from its bytes that it is a program image for this machine (PE32+, AMD64 or ARM64, not a DLL), and only through one launcher that sets the error mode so Windows shows no dialog.
  - **Registration** never points at an exe that failed its probe or hash check, or at a file another program put at the copy's name. The exe is registered in place only with `-NoCopy` (after the same probe) or when there is no `%LOCALAPPDATA%`.
  - **Claude desktop's config** is published over the bytes it read, and checked after publication for the new file's identity and bytes. The replaced bytes are kept as a `.displaced` file, deleted only when they equal the config as read just before the replace; otherwise a competing save is merged in a second round, unless it changed the `noted` entry, which is reported as a conflict and never merged over. A linked config is not replaced; the entry is printed.
  - **Check.** `register-mcp.ps1 -CheckInstalled` says whether the installed copy answers with the expected version and, when a package copy is found, has its bytes.
  - This replaces 0133's "refreshed only when no process holds it … a held copy is kept". The only working copy is still never deleted.
- **Rationale:** Claude sessions keep the server running, so a held copy was never refreshed and a release needed every session closed.
- **Alternatives considered:** versioned folders behind a stable launcher (a new executable that proxies every message); a hash-named copy per build, re-registered each time (rewrites both clients' configs on every build); waiting for sessions to end (the problem this solves).

## 0294 — The binder inbox, part 1: the Inbox page, File to page… and Dismiss
- **Date:** 2026-12-18
- **Status:** Active (the build team (PM), from the reviewed note `2026-12-17-01-t4-inbox-part1`, built in run 2026-12-18-01, task 5). Builds part of 0279; amends 0201 and 0255 (the steward inbox box's entries are listed on the Inbox page; Binder settings keeps the setup and Open the Inbox). Amended by 0339: the local server appends to `Inbox.md` under a local grant; Noted still doesn't. Since run 2026-12-31-01 copies are read and reported; merge and removal are switched off (0279)
- **Decision:**
  - **Built:** the read-only Inbox page with its sidebar row and count; Create Inbox.md, and "Use Inbox.md as the inbox", which adopts a file without the header line, records that in `inboxState` and leaves the file unchanged; File to page… and Dismiss for entries of the binder's main `Inbox.md`; the steward inbox box's open entries listed on the Inbox page.
  - An `Inbox.md` over 16 MB, or not UTF-8, shows a notice and no entries; an oversized or malformed entry shows as plain text.
  - **Not built yet:** the merge of `Inbox.md` copies (switched off, 0279), Noted's own appends, every steward and MCP `Inbox.md` operation (`read_inbox` stays box-only), and 0279's 30-day removal: `Inbox.md` keeps every entry. Pull-only devices have no `Inbox.md`.
  - After its one exclusive create, Noted never writes, appends to or deletes `Inbox.md`. Filed and dismissed state is the binder file's `inboxState`, written only on the user's click, through publish-if-unchanged, and never after the notebook is closed. No record is the only copy of anything: losing one only reopens an entry.
  - Filed and dismissed entries are hidden, with an "n filed · m dismissed" total. An entry whose filed box can't be judged now (busy, not downloaded, or a box type its page, an ancestor or the binder disallows) counts as filed; a box of a disallowed type is never decoded. A read that can't finish is retried, never cached as a verdict.
  - A restriction that arrives while File waits for the folder lock is honoured: the page's, its ancestors' and the binder's allowed types are checked again inside the lock, immediately before the write.
  - **Zip (amends 0201):** the binder file and its copies are shared and opened without their top-level `inboxState`, every other byte kept. `Inbox.md` is not in a share (0201's "other files").
- **Rationale:** the inbox lands without the copy and cleanup machinery whose races kept the full design from merging; showing an entry when unsure means a lost record never hides one.
- **Alternatives considered:** merging the full branch `run/t5a-inbox` (open review findings over three runs); keeping the steward inbox box as the only inbox.

## 0295 — Secure copy: nothing of it outlives the editor
- **Date:** 2026-12-18
- **Status:** Active (the build team (PM), from the reviewed note `2026-12-18-01-t2-secure-copy-lifetime`, run 2026-12-18-01, task 2). Refines 0247; extends 0289
- **Decision:**
  - Each unlocked editor of an encrypted box is one generation, ended by its lock, Lock all, auto-lock, quit, the app going to the background, dispose, or its body being replaced by sync or reload. Ending it cancels its waiting copies, revokes its Cuts, closes its dialogs and stops its private images; nothing of its plaintext is held by pending work afterwards.
  - A copy's text is sent to the platform in one synchronous step and its encoded bytes zeroed. Whether the clipboard still holds Noted's copy is checked natively (Windows and macOS: sequence number or change count and a digest of the text; iOS: change count; Android: the clip's label and time); Dart never reads the clipboard's text back. A check that can't read the clipboard is retried, never taken as "not ours".
  - A box's own Lock clears that box's copy, matched by page and box id, never another box's.
  - **Cut** deletes only what the copy holds, on the current document: it is refused for a selection holding an image or other node without text, an equation, a mention or a link ("Only text can be cut from an encrypted box"; a Copy of such a selection copies its text only), and deletes nothing if the editor changed, the box's data was replaced or the copy failed.
  - Copy and Cut of text holding U+0000 or a lone surrogate are refused ("This text can’t be copied from an encrypted box"), on every platform.
  - A private image is decoded step by step, checking ownership after each step, and is cleared before the next frame on lock.
- **Rationale:** the clipboard queue, platform calls, ownership checks, image decodes and dialogs could hold plaintext, or act on a replaced document, after the box locked.
- **Alternatives considered:** checking ownership by reading the clipboard from Dart (brings the plaintext back into Dart); refusing Copy as well as Cut for mixed selections.

---

## 0296 — Build runs: Codex drafts designs, one pass, then frozen; token-efficient runs
- **Date:** 2026-12-19
- **Status:** Active (the maintainer, 2026-12-18). Amends 0292 (design notes)
- **Decision:**
  - A build task tagged hard, or one that adds or changes an interface, a storage format, a protocol or a security boundary, gets one design draft by Codex, read-only, before its builder starts. The run lead writes the brief (goal, constraints, binding decision IDs, what must not change, the task's context pack); the draft goes to the build repository's `runs/designs/<task>.md`.
  - A reviewer checks the draft against the binding decisions and invariants; its result is recorded in the file as "PM check". Nobody rewrites the draft. A design never overrides a binding decision: where they disagree, the decision is built and the check names the gap.
  - One draft per task, then frozen; reopened only on a blocker, with the reason in the run report. Designs the maintainer supplies with a spec are used as given.
  - This replaces 0292's design-note passes (a reviewer pass and a Codex review per note). 0292's merge policy, its discovery and verification reviews and its registers are unchanged.
  - Runs: at most three tasks; each spec carries a context pack and a complexity tag (routine builders, all reviewers on Sonnet; hard builders on Opus); review findings are fixed in one batched pass per round, and only blocking findings gate a merge; no reviewer re-check after Codex has verified a fix; a third Codex round only with a stated reason.
- **Rationale:** design reviews of hand-written notes took two or more passes per task; a single independent draft checked against the decisions keeps the independent eye at a fraction of the rounds.
- **Alternatives considered:** keeping 0292's design passes; the run lead drafting designs itself.

## 0297 — CI runs the app tests in shards on both operating systems
- **Date:** 2026-12-19
- **Status:** Active (the build team, run 2026-12-19-02); the number of shards and how files are dealt amended 2027-01-01 (below)
- **Decision:**
  - On Windows and on Ubuntu, CI splits the app's tests across a fixed number of shard jobs, plus one job for the packages. A single value, `APP_SHARDS`, sets the number of shards. Today it is 6. *(Amended 2027-01-01: per system, CI runs six app shards (five until run 2027-01-01-01) and three package shards, dealt by measured time (`.github/scripts/shard_times.dart`). A file or package without a time gets a default, and the test step fails when one is in no shard or in two: `.github/scripts/test/shard_tests_test.dart`.)*
  - CI checks that the job matrix matches `APP_SHARDS`. It also checks that every app test file runs in exactly one shard. A shard whose file list fails to build, or comes out empty, fails its job.
  - Nothing is dropped or skipped. Every shard keeps `NOTED_IO_TRACE` on Windows. Both operating systems still block a push. 0261 (a branch is tested merged with `main`) is unchanged.
- **Rationale:** the Windows test job took about an hour (58 minutes in CI run 50461196703), which held up every merge gate and every Finish. Sharding brings it to 18–20 minutes (runs 50511467120 and 50515245954), and Ubuntu from 43 to 13, with the same tests.
- **Alternatives considered:** dropping or skipping slow tests on Windows (rejected: it removes coverage); sharding Windows only (rejected: two code paths for one job).

## 0298 — Conflict settlement: versions before deletions, and nothing settles while a record doesn't read
- **Date:** 2026-12-19
- **Status:** Active (the build team, run 2026-12-19-03); extended by 0320
- **Decision:**
  - When a box has several recorded conflicts, the dialog shows the other versions first and a deletion last. Delete it settles only a plain deletion that is the box's last record, and names the record it settles (`CanvasController.resolveDelete(id, {conflict})`, Box API 0.25, additive).
  - No choice (Keep mine, Keep theirs, Keep both, a merge, Delete it) changes anything while one of the box's recorded entries can't be read, or a record is ambiguous (a deletion that also carries a version). Such a choice records no undo step. The dialog offers only the choices it can carry out.
- **Rationale:** settling a conflict while an entry can't be read, or settling the wrong record, dropped a recorded version (invariant 2; run 2026-12-19-03). In the same run, a steward append that removes a trailing empty paragraph first checks its whole subtree, so a paragraph with content below it is kept (0244). 0120 (one record and one undo step per choice) and 0244 (append keeps user content) still hold.
- **Alternatives considered:** settling the readable records and keeping the unreadable ones aside (rejected: a choice would then mean different things depending on what this build can read); settling whichever record `nextBoxConflict` picks, without naming it (rejected: the dialog could settle a record other than the one shown).

## 0299 — Image alt text edits the version shown
- **Date:** 2026-12-19
- **Status:** Active (the build team, run 2026-12-19-03; amended by the build team, run 2026-12-20-01, to state the code; run 2026-12-30-02: undo); an incoming text that isn't the codec's amended by 0347; amended by 0371
- **Decision:**
  - Typed alt text is one undo step per editing session, which ends on blur, Enter, Escape or an undo (`image_undo_test.dart`, "two sessions are two steps", "${end.key} ends the session: its step is recorded, nothing more is saved", "page Undo with the field focused takes the session back, Redo brings it again"). Undo after an edit merged into a changed box gives back the version received ("Undo after an edit merged into a changed box gives back the box as received").
  - Alt text is committed through the canvas controller. An edit applies against the image version the editor shows. If the box has changed since, the edit is merged (0051, 0203). If the box already holds the same image data at a new revision of its own, the edit is taken as applied: nothing is saved and no revision is minted (`attachment_canvas_test.dart`, "the same edit before the rebuild mints nothing (discovery D-3)"). The same data at the base's revision, or with no revision, is merged.
  - The field is refreshed when a sync brings an unchanged image new alt text.
  - When the edits differ and a recorded entry can't be read, the typed text is not saved and the field resets to the stored text (0124: no recorded version is lost). An edit to a box this build may not edit is refused before its data is decoded.
- **Rationale:** a stale alt-text field overwrote a merged change (run 2026-12-19-03).
- **Alternatives considered:** keeping the typed text aside as a raw entry when an entry can't be read (deferred: it needs a merge-time record of raw entries).

## 0300 — New binder on mobile skips folder names that recovery still holds
- **Date:** 2026-12-19
- **Status:** Active (the build team, run 2026-12-19-03; amended by the build team, run 2026-12-20-01: migration and replay identity; run 2026-12-30-02: dotted names on desktop, what names an entry; run 2026-12-31-01: the reservation check on desktop, 0355)
- **Decision:**
  - Before New binder on a phone or tablet chooses a folder name, it reads every recovery file once, serialized with recovery transactions, and read-only. A name a recovery entry still holds is skipped. The check runs again inside the publish's coordination grant, just before the folder is created; if the reservations changed, nothing is created.
  - A recovery file that can't be read makes the reservations unknown, and New binder is refused with a retry; a malformed file, or one with invalid UTF-8, is ignored and left untouched. A page or base in a newer format also makes them unknown. An entry that can't be resolved refuses New binder until it is discarded.
  - Since run 2026-12-31-01 the check also applies on desktop, to every new folder name (`binder_folder_claims_test.dart`, "New binder takes no folder name an entry may replay into, also after a restart"; `binder_folder_create_test.dart`, "on a desktop a recovery file that can't be read refuses New binder too"). Re-keying and the recovery file format are unchanged (0142, 0189, 0190). Migration and replay name entries the same way as the reservation check, on every platform: only the last extension is taken off, so a name with a second dotted part (`<stem>.backup.entry`) fails the identity check, reserves and replays nothing, and is left (0124; `binder_folder_create_test.dart`, "D-2. a dotted entry (<stem>.backup.entry) reserves nothing, replays nothing and is left", and, for migration, "D-2. a dotted legacy pair (<stem>.backup.json and .canvas) reserves nothing, replays nothing and is left"; on desktop, "desktop: a dotted ${legacy ? 'legacy pair (<stem>.backup.json and .canvas)' : 'entry (<stem>.backup.entry)'} replays nothing, also after a restart, and is left").
  - **What names an entry in recovery** is its generation and the AI authority it was approved under. A check made for one entry doesn't hold for another of the same generation (`recovery_store_test.dart`, "an entry whose file holds another authority since does not verify", "a page check for the delete of one entry does not hold for one of the same generation").
- **Rationale:** a new binder on mobile could take the folder name of a binder whose kept edits were still waiting in recovery, so replay would write them into the wrong binder (run 2026-12-19-03).
- **Alternatives considered:** taking the desktop folder-claim logic along (rejected: the reservation check needs neither its claims nor its publishing changes); checking only before the dialog (rejected: a recovery transaction can start in between).

## 0301 — CI merges one revision of main in every shard
- **Date:** 2026-12-19
- **Status:** Active (the build team, run 2026-12-19-03)
- **Decision:** on a push to a `run/*` branch, a `base` job resolves `main` once and every shard job merges that exact revision into the branch (0261, 0297). `ci_base_test.dart` checks the workflow does this.
- **Rationale:** shards resolving `main` separately could test different merged trees when `main` moved during a run.
- **Alternatives considered:** testing the branch unmerged (rejected: 0261).

## 0302 — Attachments open in other apps from a working copy; edits come back as a new version
- **Date:** 2026-12-21
- **Status:** Active (the build team, run 2026-12-21-01; amended by the build team, run 2026-12-30-02: links, and which edits are listed and imported); amends 0135
- **Decision:**
  - **Opening (amends 0135):** an image or file box never hands another app the hash-named attachment, a recovery copy or a `.kept-N` copy. Noted chooses the verified copy exactly as reading does, and copies its bytes into a working copy in this device's own app data, outside the notebook folder and never under a link. That means any folder from the volume's root down; outside Windows a link directly under `/` is the system's own and is accepted (`working_copies_test.dart`, "a link directly under the root is the system's own, except on Windows; one below it is refused"). The working copy keeps the box's display name, made safe and at most 90 characters (`working_copies_test.dart`, "a save in place leaves the stored file and the other boxes verified; a reopen keeps it"; `open_copy_findings_test.dart`, "R-1: a save in place by the other app leaves the stored attachment as it was"; `working_copies_test.dart`, "copies are never kept in the notebook folder or under a link"). Exports keep their earlier naming rule (`export_names_test.dart`, "the limits of a working copy's name change neither exports nor the old rule"). An embedded file stays embedded (`open_copy_findings_test.dart`, "R-2: opening an embedded file again keeps the copy edited in the other app").
  - **Edits are kept:** opening again reuses this box's copy only while its bytes still match the original; a copy that differs keeps its path and the next open gets a new one (`working_copies_test.dart`, "an unchanged copy is opened again, not made again"; "an edit of the same length with the old time put back is still an edit"). A copy that can't be read or is changing is "busy" and is never reused, changed or dropped (`working_copies_test.dart`, "a file that changes between the looks is busy, and one between two names too").
  - **Import as a new version:** the File box shows "N edited copies, not imported" with a list; Import adds a new File box beside the original as one undo step, with the edit as a new attachment, stored as the page stores files. The original and the working copy stay (0132). The import reads the copy once and stores those bytes; a save in the other app during the import is a later edit, listed again (`working_copy_import_test.dart`, "the bytes checked are the bytes stored: a save during the import is a later edit"). It stops, adds nothing and says so when the copy changed after it was listed, or the original, the page or the allowed box types changed while it waited (`working_copy_import_test.dart`, "import with folder storage: a new box, undone and redone in one step, there after a restart"; `attachment_canvas_test.dart`, "importing adds a file box beside the original as one undo step; undo and redo follow"; `working_copy_import_test.dart`, "a copy saved again after it was listed is not imported"; `attachment_canvas_test.dart`, "a box the page didn't take is not selected or called imported"). An edited copy whose bytes are already a verified attachment of a File box on the page isn't counted, and is counted again once that file is gone or damaged (`attachment_canvas_test.dart`, "an imported copy is shown again once the file of its box is gone, and not when it is back"). Nor is it added when another box came to hold it, verified, while the list was open (`edited_copies_test.dart`, "$kept, while the list is open: nothing is read or added, and the user is told"). Edits are listed and imported also when the original is damaged or gone, or its stored name isn't valid ("$why: its edits are listed and imported, and it stays as it is").
  - **Damaged file:** opening a damaged attachment goes on to a good kept copy; with none, the notice names the copy this open set aside and its folder (`working_copy_import_test.dart`, "opening a box whose file is damaged opens the good copy kept beside it; the user learns where the damaged one is"; an older one is never named: "a damaged copy of before is not named once the file was good again").
  - **Phones and tablets:** iOS and Android make no working copy until a native hand-off exists, and say so (`working_copies_test.dart`, "iOS and Android have no folder, so nothing is copied, and the user is told so").
  - Export never reads or exports a working copy, (`attachment_export_test.dart`, "an edited working copy is never exported or looked at"), and refuses the working-copies folder as a target (`export_roots_test.dart`, "the folder of the working copies in use is refused, wherever it is"). Box API 0.26 adds `WorkingCopyStore` and `CopyEdit` (additive).
- **Rationale:** handing another app the stored file let a save in place change the attachment behind its hash, and an embedded file's temporary copy was overwritten on the next open, losing edits (area review 2026-12-21, R-1, R-2, R-8).
- **Alternatives considered:** a temporary copy overwritten on each open (rejected: loses edits); writing the edit back into the attachment (rejected: breaks hash naming, 0098); a size limit and a dialog for large files (rejected: not needed while copies are never rewritten).

## 0303 — Writes refuse a box of unrecognized shape; a conflict copy never counts as its own ancestor
- **Date:** 2026-12-21
- **Status:** Active (the build team, run 2026-12-21-01; amends 0199); mutual ancestry amended by 0306
- **Decision:**
  - An AI append, a replace of AI text, a steward note append and filing an inbox entry are refused, with the page file unchanged, when the box's `document` isn't an object or its `children` isn't a list. Noted and the MCP server with Noted closed use the same check (`ai_apply_write_test.dart`, "a document that is not an object is refused for append and replace-AI-text, not rebuilt (R-3)" and "children that is not a list is refused for append and replace-AI-text, the record kept"; `steward_closed_test.dart`, "a closed append to a note whose children is not a list is refused and the file is unchanged (R-3)"). A refused filing leaves the entry in the inbox (`steward_binder_review_test.dart`, "a note box whose children is not a list: refused, the page file unchanged, the entry still in the inbox").
  - A box whose base revision is its own revision claims no ancestry: a conflict copy with the same revision and different content is recorded as a conflict, and verification and the consumed-copy recheck don't accept the claim (`conflict_copy_test.dart`, "a self-referential base revision is no ancestry: the copy's content is recorded"; "a self-referential base revision does not let verify or the consumed-copy recheck pass").
- **Rationale:** an append treated a damaged block list as empty and replaced the user's text; a self-referential base let a conflict copy be retired without recording it (area review 2026-12-21, R-3, R-4).
- **Alternatives considered:** repairing the shape before writing (rejected: the core doesn't rewrite data it can't read, invariant 2).

## 0304 — An aside is removed only while the publication is confirmed; volumes without file stamps; `busy` when it can't be confirmed
- **Date:** 2026-12-21
- **Status:** Active (the maintainer: bytes decide on volumes without stamps, and the closed writer answers `busy`; the build team: the rest; runs 2026-12-20-01 to 2026-12-21-02); amends 0131 and 0185 (a closed write whose publication can't be confirmed answers `busy`, not `done`)
- **Decision:**
  - **What confirms a publication.** After a publish, the old bytes set aside are deleted only while the page still holds what was published. The page's file stamp (volume, file id, size, time) is taken before that check and must be the same after it and again right before the delete. For a rollover the archive is checked too, and its own stamp must be unchanged across its read and validation (`rollover_closed_test.dart` and `rollover_app_test.dart`, "VR-1: the archive replaced while its bytes are validated, after the read: the set-aside is kept"). A page swapped for an identical copy meanwhile is not confirmed (`closed_test.dart`, "R-1: the page swapped for an equal copy right after the publication read: unconfirmed, the aside stays").
  - **Volumes that give no file stamps** (no file ids, or a platform without them) are decided by the bytes: an equal page lets the aside go, so a save there leaves no conflict copy (`aside_recheck_test.dart`, group "a volume that gives no file stamps", "equal bytes: replaced, no conflict copy"); different bytes keep it ("different bytes: unconfirmed, the aside is a conflict copy"). "No stamps" is an answer only for a plain, downloaded file; a missing file, a folder, a link or a cloud stub is doubt (`publication_stamp_test.dart`, "no file ids: a plain file has no stamps; missing, a folder, a stub or a link is doubt"). Doubt, or stamps at one check and none at another, keeps the aside (`aside_recheck_test.dart`, "stamp answers: doubt throughout: unconfirmed, the aside stays" and "stamp answers: none, then a stamp: unconfirmed, the aside stays").
  - **With Noted closed,** a write whose publication can't be confirmed answers `busy` and says it may have been saved. The old bytes stay beside the page as a conflict copy, the entry is not recorded as landed, and, where the page is back as it was before the write, a retry with the same `entry_id` adds the text once (`closed_test.dart`, "VR-2: all four final reads of the aside fail, the page replaced during the fourth: busy, never landed, and the retry applies"). Doubt about the aside alone, with the page confirmed, still answers `done` (0185).
  - **Limit:** on a volume without file stamps, a page or rollover archive that sync replaces during its reread isn't noticed, even by an older version.
- **Rationale:** the aside can be the only copy of the old page when a sync client puts another file at the page's name during the cleanup. Keeping it whenever a volume has no stamps would leave a conflict copy after every save on such a drive.
- **Alternatives considered:** treating "no stamps" as doubt (a conflict copy on every save); answering `done` when the publication can't be confirmed (the caller would not retry a write that was lost).

## 0305 — An undelivered Writer code is revoked only when the page is known to lack it
- **Date:** 2026-12-21
- **Status:** Active (the build team, run 2026-12-21-02); amends 0249 ("Delivery" and "Issuing mark"); when a plan ends and what can't tell amended by 0308
- **Decision:**
  - A Writer code whose publication wasn't confirmed is settled later from the page file, which gives one of four answers: it holds the code, it has revoked it (nothing is written and the plan goes), it lacks the code, or it can't tell. A page that is unreadable or truncated, belongs to another page, no longer has the box, disallows the box's type, holds the box in a version this build can't decode, or holds access settings this build can't read in full can't tell.
  - **Can't tell:** nothing is written, and the plan and the issuing mark stay. When the valid page comes back, the replacement is saved under its alias and works (`steward_issue_publish_test.dart`, the "VR-3: a pending plan settled while the file …: nothing is revoked, and the valid page back saves the alias" cases).
  - **Lacks it:** the code is revoked once and the mark goes ("VR-3: a truncated page, then a valid page that lacks the code: the code is revoked once and the mark goes").
  - **The revocation checks the page again as it writes.** If the code is back, or the page can't tell, nothing is revoked ("R-1: the page holding the replacement is restored during the revocation: nothing is revoked, and the valid page saves the alias"). A revocation that isn't confirmed keeps the plan, and the next settlement finishes it ("VR-3: a revocation whose publication fails keeps the plan; the next settlement revokes the code").
- **Rationale:** a page caught half-synced was read as not holding the code; the revocation failed on it and the plan, the only copy of the replacement code, was dropped, leaving no working Writer (Codex verification 2026-12-21, R-3). A page restored during a revocation could have its replacement revoked (Codex verification-5, R-1).
- **Alternatives considered:** a time limit after which the code is revoked anyway (it would revoke a landed code while a sync is slow).
- **Limit:** while a plan is kept, the box answers `busy`; if the box stays deleted, conflicted, sealed or disallowed, that lasts until a restart. Plans and marks are in memory only, so a restart loses an unsaved replacement code.

## 0306 — A page is read exactly as written: byte order mark, repeated fields, unreadable recorded versions, mutual ancestry
- **Date:** 2026-12-22
- **Status:** Active (the build team, run 2026-12-22-01; amended by the build team, run 2026-12-30-02: the mark of a missing file); amends 0053, 0109, 0132 and 0303
- **Decision:**
  - **Byte order mark.** A page file that starts with one byte order mark keeps it through saves, moves, merges and recovery; new pages have none (`page_format_test.dart`, "pageFileText keeps the mark of the text it replaces, once; a new page has none"; `move_copy_path_test.dart`, "a page with a byte order mark moves with its mark, and Delete the original removes it"; `conflict_copy_test.dart` in the app, "a copy is merged into a closed page with a byte order mark: the mark stays, and both retire"). A missing file written again gets the mark its base had, from recovery (`recovery_test.dart`, "a missing file whose kept base is marked is written with the mark") or from the page still open ("the open page whose marked file was deleted while away is written again with the mark, and later saves keep it"). A file with two marks is not a page (`open_files_test.dart`, "a file with one byte order mark opens; with two it is not a page, and nothing is joined").
  - **A field twice.** A page file whose top level or header holds any field twice, or whose node or box header holds a field of the format twice, is unreadable and is never overwritten (`page_format_test.dart`, group "duplicate structural fields"; `recovery_test.dart`, group "a page file with a field twice"). The pages under it are Guarded for AI, and the strictest of its readable headers still sets their box types (`ai_access_test.dart`, group "under a page with a field twice"). Under a page that is unreadable for another reason nothing changes.
  - **A field twice in a recorded version** makes only that version unreadable, not the page (`page_issues_test.dart`, "a field twice in an entry or its recorded node: kept as written, never settled or promoted"). Its revocations can't be checked, so the box refuses every AI code, at any depth of nesting (`box_settings_test.dart`, "with a field twice, inside another recorded version: refused at every depth").
  - **Recorded versions this build can't read are never dropped.** They are compared as the exact text written. A merge that would lose one is refused before anything is written; the edit stays on screen or in recovery (`recovery_test.dart`, "a base-less entry with a recorded version this build can not read, over a page without it: nothing is written, the entry stays"; `merge_no_base_test.dart`, "a merge that would drop a recorded version: the screen keeps the edit, no save goes over the file, the edit is kept"). A conflict copy is retired only when the page holds its unreadable versions too (`conflict_copy_test.dart` in `noted_core`, "a copy whose only extra is an unreadable record is not verified without it").
  - **Mutual ancestry.** Two versions of a box that name each other as base claim no ancestry. When both differ from the base, or there is no base, or a conflict copy is merged, they are a conflict and neither counts as the newer one; a side unchanged from the base still takes the other (`conflict_copy_test.dart` in `noted_core`, "reciprocal base revisions: the original is kept and the copy recorded once, in both orders"; `page_merge_test.dart`, "versions that name each other as base: conflicted, never one side taken or a codec merge").
- **Rationale:** each case could lose the only copy of a box, or hide a revoked code, while the page looked valid (area review 2026-12-21).
- **Alternatives considered:** taking the first or last of two equal fields (either may be the only copy of the data); treating the whole page as unreadable for a damaged recorded version (it would lock readable boxes).
- **Limits:** a steward box holding a recorded version with a field twice can't be deleted, nor can its page be deleted or moved to another binder; deleting that box on the canvas is not saved until Undo. Any box holding such a version refuses AI codes. Noted has no way to clear the version.

## 0307 — AI writes and recovery hold what they can't read
- **Date:** 2026-12-23
- **Status:** Active (the build team, run 2026-12-22-01); amends 0117, 0172 and 0235
- **Decision:**
  - **One rule for refusing AI and steward writes.** A box that is in conflict, or that holds a recorded version this build can't read, takes no AI or steward write, in Noted or in the MCP server with Noted closed (`page_issues_test.dart`, "blocksAiWrite: a conflict, an unreadable recorded version or one with a field twice; not a landed mark or none (area 2 R-6)"). The same rule stops a rollover on the archive page (`rollover_closed_test.dart`, the "an archive page with an unreadable recorded version …" cases). Reading with a code still works when the version is only of a newer format (`settings_in_document_test.dart`, "a recorded version of a newer format: a code in the record reads as before, and its write is refused (area 2 R-6)").
  - **The last paragraph.** An AI append or replace of AI text drops the last paragraph only when it is truly empty; one that carries a formula, a link or anything unreadable stays (`ai_apply_write_test.dart`, the "a last paragraph with … stays through append and replaceAiText, as it was" cases, and "an empty last paragraph is still dropped, whichever way it is written").
  - **A kept AI write with a damaged authority** (the `ai` key of a recovery entry) is never replayed, replaced or cleaned up. It is listed with only Delete (`recovery_store_test.dart`, group "a damaged ai key"; `ai_write_test.dart`, "the row has its sentence and only Delete").
  - **Deleting a page asks about it too.** The question covers damaged AI writes kept for that page and that binder folder, and only what the user agreed to is deleted (`ai_write_test.dart`, "deleting its page asks first, and the write goes with the page" and the "an edit that goes to recovery as the page closes is asked about again …" cases). A page file that is absent for a moment is no evidence that the page moved: in doubt the write is kept (the "deleting a page while the copy in another binder is absent …" cases).
  - **Landing a kept file** whose name is not its hash goes through a new temporary file with a random name, created only if the name is free. A name that is taken is left alone, and only a temporary file that is verified to be a complete duplicate is removed (`recovery_test.dart`, "a taken temp name is left alone and another is drawn" and "a complete crash leftover goes once the file has landed; other bytes or another hash stay"). This replaces the fixed temporary name in 0172's known limits.
- **Rationale:** a write over a box with an unread version, or a retried delete, could remove the only copy of something the user never saw (area review 2 of 2026-12-21).
- **Alternatives considered:** refusing only on a visible conflict, as before; deleting a damaged recovery entry with its page unasked.
- **Limits:** on a full disk each landing try can leave one partial temporary file; it is not shown or shared. After "no" to a second delete question no page is on screen; the page and its entries are kept.

## 0308 — A Writer code that may be in the file is settled from the file, not from the error
- **Date:** 2026-12-23
- **Status:** Active (the build team, run 2026-12-22-01); amends 0249 and 0305
- **Decision:**
  - **"Never installed" needs proof.** From the first try that may have put the page with a new Writer code in place, only a confirmed publication or 0305's settlement ends the plan. The plan is dropped without a revocation only when the system definitely refused every try, nothing is at the page's place and the original was put back (`steward_issue_publish_test.dart`, "R-1: the OS refuses the publication with nothing at the page's place: no tombstone and no alias, the plan goes and the earlier Writer works" and "verification 3 R-8: installed by a try that fails, taken away by sync, the next try refused and the original back: the code is revoked, and stays so when the published version comes back"). A reported collision is settled the same way (the "verification 3 R-9: …" cases).
  - **When it is settled.** Each event that can change the answer (the page readable again, moved, put back, its folder or box types allowed again) starts a settlement; one that arrives during a settlement gives one more pass ("ruling 2: a wake while a run is under way is followed by exactly one more run"). A page file that is there but can't be read, or that refuses the revocation's write, is retried with Noted's normal save retry ("ruling 1: the retry settles the plan once the file is let go, with no event"; "a revocation the coordinator refuses is tried again by the retry, and revokes once"). Any other reason waits for its event, without a retry.
  - **More that can't tell (0305).** Any other stored code entry or revocation in the box that this build can't read means the page can't tell; a readable revocation of the recorded code still decides (the "discovery 2 R-4: …" cases).
  - **The alias.** A code found in the file whose alias can't be saved is revoked ("a held code whose alias cannot be saved is revoked, and stays refused when sync brings the publication back").
  - **The open page.** A settlement never takes the text of another page, or text it can't read, as the open page's last known version, so autosave doesn't overwrite that file (the "discovery 2 R-1: …" cases).
- **Rationale:** a network folder or a sync client can install a file and still report an error, or take it away again; the code was then live in the file with no plan to settle it.
- **Alternatives considered:** keeping plans on disk (a second durable copy of a code; 0305's limit stands); a third answer from the user.
- **Limits:** on Linux, macOS, iOS and Android the publisher doesn't pass on the system's error code, so a real refusal there ends with the new, undelivered code revoked; the earlier Writer keeps working. While a revocation waits, the earlier Writer is answered `busy`. If the page's file is gone and an older kept copy without the code becomes its file, the code is revoked there; when the published page comes back later, no Writer works until a new code is issued (`steward_issue_publish_test.dart`, "0305: the page is gone and the version kept by the publication is its file now: the code is revoked there, and stays so when the published version comes back").

## 0309 — The connector core and the remote server: grants, project phrases, OAuth, one private data folder
- **Date:** 2026-12-25
- **Status:** Active (the build team, run 2026-12-24-01; 0278's steps 2 and 3). `packages/noted_connector` is a new package the maintainer's PM chat approved. Amends 0117 (isolates for project phrases). "One data folder" corrected 2026-12-25: the access log is not in the journal; its place in invariant 4 is 0311. Grants, their folders and the older store completed 2026-12-25 (the build team, run 2026-12-25-01). Not deployed: nothing of it is reachable from the internet yet. Amended by 0338: the isolate that works out a phrase is in `project_keys.dart`, for the local tools too. Its consent and setup pages amended by 0342
- **Decision:**
  - **One core.** The remote tools (`list_pages`, `read_page`, `read_box`, `search`, `file_to_inbox`) live in `noted_mcp` beside the local ones and use the same access rules. The local server's answers don't change (`local_answers_test.dart`). The remote ones take no codes and have no steward tools (`remote_tools_test.dart`, "the tools offered are the four reads and filing, each with an optional project_key and no code").
  - **Grants.** Each connection has its own: per binder nothing, read, or read and file. A connection reads only pages that are Open or Privileged in effect. `file_to_inbox` files to OneDrive only; for folders on the computer it answers `not_filed` (0310). What a hidden binder holds shows in no answer (`remote_tools_test.dart`, the "what a hidden binder holds never shows:" cases). A grant names the folder that was allowed, for that connection alone, and so does each default for new connections; a new default changes no connection (`grant_folder_test.dart`, "a new default there ($permission) gives the connection of before nothing there"). A binder read from another folder is read, and nothing is filed to it (`remote_tools_test.dart`, "a binder read from another folder than the granted one is read, and nothing is filed to it"). With the binder in two folders, each connection is served from its own ("with a copy in the first folder each connection is served from its own, and a page in both from neither"). While several folders hold a binder and a permission's folder is gone, that connection gets no page of any binder ("seed $seed${always ? ', a restart after every step' : ''}: no connection has more, or less, than its own permission").
  - **Taken back at once.** A connection's rights are checked again just before an answer leaves and just before a filing is written (`mcp_test.dart`, "revoked while the page is read: the page is not given" and "revoked just before a filing is written: nothing is written").
  - **Project phrases.** A binder can be bound to a phrase; a chat without it gets what the owner set for that case. The phrase is stored only as a slow hash, with one salt per store. A phrase is worked out only when a call brings one, in an isolate of its own, and the result is kept in memory for the 64 used last (`remote_tools_test.dart`, "is worked out only when one is given, right or wrong alike, and compared with every binding", "is derived for real by default, in an isolate of its own" and "is dropped for the 65th phrase if it is the least recently used"). Those isolates, in `remote_tools.dart` and the connector's `derivations.dart`, are the only exceptions to 0117's ban.
  - **No limits on use.** Nothing is refused, locked or slowed for coming often; only consents that wait for an answer are kept to 64, the oldest going first (`consent_test.dart`, "waiting consents are bounded, and the oldest goes first"). Phrases are worked out two at a time and connections take turns (`derivations_test.dart`, "two at most in the process, and the connections take turns").
  - **A copy counts.** A page that is in two folders is given to no AI, and a folder that can't be read for now still counts as a possible holder (`local_storage_test.dart`, the "a page is not given out while a copy may be in a folder that can't be read for now:" cases). Two folders with one name give out nothing, and nothing can be allowed ("two folders with one name: nothing is served, and nothing can be chosen").
  - **OAuth** in the connector itself: PKCE, a client's metadata document or registration, an owner key printed once by a command and never by the server (`start_test.dart`, "init prints the owner key once on standard output, and the store keeps only its hash"). Repeating a refresh gives the same tokens; using an older one after its successor ends the connection's tokens (`oauth_test.dart`, "a lost answer is given again, after a restart and much later too" and "a token used again after its successor was used ends the connection's tokens").
  - **One data folder**, never in or around a binder's, holds the connections, hashes and receipts in a hash-chained journal. The access log is a file of its own there, append only and in no hash chain: lines cut off its end or changed by someone who can write to the folder don't show (a chain wouldn't show a cut-off end either). A line has a time, ids, the tool's name and an outcome, never a title or text (`access_log_test.dart`, "one line for each thing a call reached: when, which connection, tool, binder and outcome, and nothing else"). A start repairs only what was never confirmed and otherwise stops (`journal_test.dart`, the "refused, with every file as it was:" cases). A store of the older format, whose grants had no folder of their own, is refused and left as it is; there is no migration, because nothing was deployed (the "a store of the older format" cases). In the connector's own code one library writes, and only there; `noted_sync`'s pull engine writes the working copy inside it (0310) (`noted_connector`'s `invariant_test.dart`, "files: only the data folder's library writes, and only there").
  - **The boundary holds.** No encryption, key store, app or Flutter library is reachable from the connector (same file, "no encryption, key store, app or Flutter library is reachable"), and `noted_mcp` reaches neither the connector nor `noted_sync` nor `noted_auth` (its three `no_noted_*_test.dart`).
- **Rationale:** an AI on the web or a phone needs the same rules as a local one, with nothing run by the developer.
- **Alternatives considered:** a separate process for the tools (two of everything to start, stop and update); working the phrase out on every call (about 2 s each); an outside identity service (another account, and somebody else's server in the path).
- **Limits:** the rest of a box too long for one answer can't be read remotely. On Windows the data folder is as private as the folder it is in. The server has no time limit on a slow request body; the proxy in front of it must set one.

## 0310 — The connector reads binders from OneDrive and appends to `Inbox.md` there
- **Date:** 2026-12-25
- **Status:** Active (the maintainer's PM chat for how invariant 4 reads for `Inbox.md`; the build team, run 2026-12-24-01, for the rest). Refusals while filing and the probe's answers: the build team, run 2026-12-25-01. Amends 0278, 0279, 0283, 0190 and 0194. Filing is off by default until it has been checked on a real account. Amended by 0339: the local server files too, into the folder on the computer
- **Decision:**
  - **Invariant 4's fourth write names `Inbox.md`.** It is the binder's queue file for inbox entries: any tool with access to the folder may append to it (0279), and Noted doesn't write it after making it (0294). So the connector files whether or not Noted runs, and the connection's grant stands for the binder's permission. This answers 0283's open question for this file only. A page, a binder file and any other queue write stay under 0283's conditions, and the connector makes none.
  - **The only write.** The connector sends no other write to OneDrive than those of an `Inbox.md`, and never repeats one by itself, except the request for an upload session when its token had run out, which carries no entry (`microsoft_test.dart`, "the two requests of an inbox go to Graph, each only over a version or where nothing is" and "a write is sent once, whatever the answer or a lost connection asks for").
  - **An append loses nobody's text.** It goes in only over the version just read; another writer's change means reading again, up to five times (`filing_test.dart`, "and another program at every step: every entry is there" and "an inbox that changes at every try is left as it is, and the entry can be sent again"). Files that aren't the binder's inbox are left alone (the "invalidInbox" cases), and so are conflict copies ("conflict copies beside it: filed into the main file, the copies untouched").
  - **Once, or said to be unknown.** A receipt is on the disk before the first write request that carries the entry ("the receipt is on the disk before the first write request"). `filed` is answered only after the entry was seen in the file ("a commit that says yes and an inbox without the entry: unknown"). When the answer is lost, the result is `unknown`, and the same `entry_id` finds the entry, files it once or stays `unknown` ("it landed: unknown, and a second call finds it" and "it didn't land: unknown, and a second call files it once"). An entry that may have landed is never written again on a guess ("the user has cleared the inbox since: unknown for good, and never written again").
  - **Off until checked.** `--onedrive-filing` is off by default (`start_test.dart`, "files on OneDrive only when --onedrive-filing asks for it"), because Microsoft doesn't document what happens to an edit between session and commit. `tool/graph_probe.dart` checks it on a real account; a repeated commit must be answered with 404 or 412 (`graph_probe_test.dart`, "a commit repeated $which that is answered with $status doesn't pass"). Work and school accounts are read only (`filing_test.dart`, "the account is one of work or school: not filed, no write request, whatever the switch").
  - **Reads come from a private copy** of the chosen folders' binder files and pages, brought up to date at each call. Out of reach, the copy is served with its age, however old (`onedrive_test.dart`, "the copy is served with its age, however old, and says what isn't in it"). A copy whose last round didn't finish is never served ("a copy whose last round didn't finish is not served, before or after a restart"). A file changed in the copy is not read, and the copy is made anew ("a file of the copy that was changed here is not read, and the copy is made anew").
  - **A refusal isn't an outage.** When Microsoft refuses the sign-in or a chosen folder, nothing is served from an old copy, also after a restart, until that folder was listed again (the "a refusal by Microsoft is kept with the copy" cases). While filing, a refused listing of the folder or a refused sign-in counts the same; a refused commit doesn't, and such a refusal ends what is under way (`filing_refused_test.dart`, "$what to ${request.$1}: $said, and the copy is ${isWithheld ? 'withheld' : 'served'}" and "the filing of another connection to another binder: nothing is sent after it").
  - **Sign-in** by device code from the setup page, with `noted_auth`'s scopes (`onedrive_test.dart`, "shows the code and Microsoft's address, and no secret"). The app id is a setting and none is committed.
  - **The app's sync is unchanged.** `noted_sync`'s pull engine stays read-only; what the connector needs of it is opt-in.
  - **Storage files (0190, 0194).** The connector reads its copy through `readStored`, and calls the system's `umask` through `dart:ffi` for its data folder's rights. `noted_mcp`'s own lists don't change.
  - **Container:** a Linux x64 image, built and run against a scripted client in CI. None is published.
- **Rationale:** filing from anywhere shouldn't need a PC with Noted running, and an append on a condition can't overwrite another writer's text.
- **Alternatives considered:** an unconditional write for work accounts (could lose another writer's text); not serving a copy older than a limit (a chat would lose its pages whenever OneDrive is out of reach).
- **Limits:** while OneDrive is out of reach, a page made Guarded elsewhere stays readable from the copy, and the answer says so. A copy of a page in a folder that isn't chosen isn't seen. The data folder holds the copy and the refresh token in the clear: whoever has it can read, change and delete the whole OneDrive. No condition can span two files, so a change to the binder file in the moment between the last look and the commit isn't noticed. When Noted itself starts to append to `Inbox.md` (0279's later parts), it must also write only over the version it just read, and invariant 4's reason has to be read again.

## 0311 — The remote connector's private data folder in invariant 4
- **Date:** 2026-12-25
- **Status:** Active (the maintainer, 2026-12-25; amends invariant 4)
- **Decision:** invariant 4 says: "The remote connector also writes its own private data folder, never inside a binder: connections, grants, hashes, receipts, its access log, its storage sign-in, and a copy of the binder files and pages it serves. It never writes that copy back." Nothing else in the invariant changes. The connector's `invariant_test.dart`, "files: only the data folder's library writes, and only there", checks that in the connector's own code only the data folder's library writes.
- **Rationale:** a server that keeps connections and reads OneDrive needs a place of its own; the invariant listed only writes to binders and the access log.
- **Alternatives considered:** none recorded.

## 0312 — When the tracker's Review panel calls an item stalled
- **Date:** 2026-12-25 (built earlier, recorded now)
- **Status:** Active (the build team: the PM, run 2026-12-25-01; extends 0262)
- **Decision:** an item is stalled when it is in progress and its start date is more than 14 days before today. In progress means a status that isn't done and has the id `doing` or the label "In progress", in any case. An item without a start date is never stalled, and a recent edit doesn't change it. Only work items count: sections, Inbox, Triage, phases and briefs are left out (`trackerReviewOf`). `tracker_ui_test.dart`, "lists closed, blocked, stalled, the exit line, promotions, briefs and the last review as plain text", shows an item in progress for longer being listed; the 14-day edge and the exclusions have no test of their own.
- **Rationale:** describes what is built; the reasons were not recorded then. The start date is in the item, so every device shows the same list.
- **Alternatives considered:** none recorded.

## 0313 — An encrypted steward box is never decoded, and a refusal says nothing of the box
- **Date:** 2026-12-25
- **Status:** Active (the build team: the PM, run 2026-12-25-01); extends 0239 and 0262
- **Decision:**
  - A steward box marked encrypted, or one with a recorded version so marked, is never decoded. Its settings grant nothing (`steward_settings_test.dart`, the "a steward box marked encrypted, its data readable-looking" cases), and Noted doesn't migrate it (`steward_binder_review_test.dart`, "the box is not migrated: its data isn't read").
  - A flow edit or proposal refused to a steward or an AI carries no title, value or count of the box. A failed `expect` says only that it failed (`flow_refusal_text_test.dart`, "$name: a stale expect says only that it failed, on every path"), and a level that is too low names only the level needed ("a level that is too low names the one needed, not the one stored"). Refusals while Noted is closed name neither a blocking copy nor the code's label (`steward_binder_settings_test.dart`, "a copy that blocks is not named, nor the code's label (settings in the ${migrated ? 'binder file' : 'box'})").
  - A write that waits is refused when a conflicted or sealed migrated steward box revokes its code (`steward_binder_review_test.dart`, "conflicted, the other version revoking" and "sealed").
- **Rationale:** encrypted content must be unreachable whatever its bytes look like (invariants 3 and 4), and an error text is an answer like any other.
- **Alternatives considered:** none recorded.

## 0314 — The saved forms of the Model, chart and photo comparison boxes
- **Date:** 2026-12-26
- **Status:** Active (the maintainer). Not on `main` yet: each box gets its own entry when its lane is merged. Extends 0035.
- **Decision:** these forms are kept as their lanes built them.
  - **Model box** (`lane/model`): the file reference, title, units, hidden parts, kept view, background, measurements, source link, a short description and a small picture. The model stays in its own file, unchanged.
  - **A picture in the page file:** the optional key `noted.picture` holds a small picture of a box, shown where its module is off or missing. It is the image snapshot that 0035 allows.
  - **Chart and chart filter** (`lane/reports`): the title, the source, and the columns and settings or the picks. A chart's saved text holds up to 20 rows of shown values.
  - **Photo comparison** (`lane/photos`): for each photo its file, size, date, caption, scale and line-up points; the marks in the photo's own pixels; the names of followed marks; one unit. The photos are never changed.
- **Rationale:** once a release has written such boxes, changing their form needs a converter.
- **Alternatives considered:** changing a form before its merge; leaving out the picture (a device without the module would show the description in words).

## 0315 — Older versions of page content are kept on each device for 30 days
- **Date:** 2026-12-26
- **Status:** Active (the maintainer). The 30-day store is not built: a task of its own. The full store tried on `lane/safeguards` didn't pass its review and isn't in the app; the task adds to today's merge instead. Protection for the open page is built, in memory only, with limits (0348). The design proposes to amend 0120 and 0204 (a new revision when a conflict is settled or a box is undone); that waits with the store.
- **Decision:** each device keeps older versions of page content for up to 30 days, so that an older file put back by sync doesn't replace newer text, also on a closed page or after a restart. They stay on the device. The design sets the limits.
- **Rationale:** a sync client can put an older file back, and the newer text is then in no other place.
- **Alternatives considered:** protecting only the page that is open, for as long as Noted runs (`lane/bug-pass`).

## 0316 — A drive is asked before a save
- **Date:** 2026-12-26
- **Status:** Active (the maintainer). Built (lane `safeguards`, batch 2)
- **Decision:** Noted asks a folder whether it answers before it saves there. After 3 seconds without an answer the text is kept in recovery.
- **As built** (the build team, 2027-01-02):
  - The question doesn't block the window. It is asked before a save, a folder check, a watcher event, discovery, an open, a delete, an Undo that writes, and a change of a closed page (`app/test/drive_gate_notebook_test.dart`, "ten ticks on a silent drive: no call that blocks, one question; its answer runs one tick", "a watcher event, checkFile and filesChanged on a silent drive: kept once, taken in on its answer", "discovery waits for a silent folder it looks in"; `app/test/drive_gate_actions_test.dart`, "an Undo makes no call that blocks, keeps the page held, and works once it answers", "a title, a background and a layout are on screen at once, with no call that blocks, and saved once it answers", "Noted closes while an open waits: no call that blocks").
  - Edits are kept in recovery and land once the drive answers; the bar says that the drive isn't responding (`app/test/drive_gate_save_test.dart`, "a silent drive: the bar says that it isn't responding").
  - A delete is refused and nothing is deleted later (`app/test/drive_gate_actions_test.dart`, "a delete is refused, makes no call that blocks, and deletes nothing later").
  - Known limits: a drive that stops after it answered can still block the window; moves, templates and some inbox reads don't ask yet; on a phone, a change of a closed page that waits for the drive is lost when the system ends Noted (no test).
- **Rationale:** a save makes file calls that block the window, and a drive that hangs blocks them for as long as it hangs.
- **Alternatives considered:** only a message (it can't be drawn while the window is blocked).

## 0317 — Kept text can be read while its folder is away
- **Date:** 2026-12-26
- **Status:** Active (the maintainer). Built (lane `safeguards`, batch 2). Extends 0349's line that says edits are kept
- **Decision:** while a page's folder is missing, the edits kept in recovery can be opened to read.
- **As built** (the build team, 2027-01-02): the line opens a read-only view of the page with its kept edits (`app/test/kept_page_view_test.dart`, "1 after a restart without the folder, the line opens the one page kept"). *Copy text* copies the selection or the whole page ("5 text is selected with a finger and copied with the button, or all of it"). An encrypted box shows only its saved snapshot and can't be unlocked there ("6 an encrypted box shows its saved snapshot, with no way to unlock it").
- **Rationale:** after a restart without the folder, the text is on the device and can't be seen.
- **Alternatives considered:** only a line that says edits are kept.

## 0318 — After a page is named with Enter, typing starts a note
- **Date:** 2026-12-26
- **Status:** Active (the maintainer). Built (lane `safeguards`, batch 2). Extends 0084
- **Decision:** after Enter in a page's title field, typing starts a note on the page.
- **As built** (the build team, 2027-01-02): the first character starts it (`app/test/title_then_type_test.dart`, "one character makes a note and goes into it"); with an input method, the committed text ("composed text makes the note when it is committed"). One Undo removes the note ("one undo takes the note away"). A page that doesn't allow the type takes no typing (`packages/noted_canvas/test/type_to_start_test.dart`, "a page that does not allow the type takes no typing"). Box API 0.36 has `BoxModule.dataForTypedText`; only the note gives it.
- **Rationale:** the words typed there now go nowhere.
- **Alternatives considered:** leaving it as it is.

## 0319 — In a read-only folder, "Discard kept changes" appears by itself
- **Date:** 2026-12-26
- **Status:** Active (the maintainer). Built in run 2026-12-30-02. Extends 0137; retries are in 0349.
- **Decision:** after a minute of failed saves in a read-only folder, *Discard kept changes* is offered without pressing Retry first (`app/test/kept_retry_test.dart`, "after a start in a read-only folder, Discard kept changes is offered once a minute has passed"). It still asks before it discards anything. As built, any write of the page's kept edits that keeps failing counts, not only one in a read-only folder.
- **Rationale:** edits can't land in such a folder, and the way out was shown only after a Retry.
- **Alternatives considered:** offering it only after Retry.

## 0320 — A version recorded inside another one is settled after it
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM chat's rules, built in run 2026-12-26-02). Amends 0120's settling; extends 0249, 0298 and 0313. Extended by 0343 (recovery).
- **Decision:** a version recorded in a conflict can itself hold recorded versions.
  - **Settling carries them over.** After *Keep this version*, *Keep the other version*, *Place both* or an accepted AI merge, the versions inside the settled one take its place on the box and are settled next (`page_issues_test.dart`, "$name: is the next one to settle, also after a save and reopen"). A version of an unknown type, a newer one or an encrypted one is carried byte for byte ("$name: one of a newer version, an unknown type or an encrypted box is carried byte for byte").
  - **Not carried over:** a version recorded on the box already, compared by content and not by `rev` alone ("$name: already recorded on the box: not added again; the same rev with other content is"); one a box on the page holds, where this box can take in what it revokes ("one placed as its own box before is not recorded again"); one that stays or is placed ("the version that stays or is placed is not recorded again"); a plain deletion ("$name: a plain deletion inside holds nothing and is dropped").
  - **Once settled, not offered again:** the settled version is also taken out of the versions still open ("$name, then $name2: a version settled once is not offered again, in either order"), unless the box can't take in what it revokes ("settings that can't be read here: the settled version stays recorded inside the others").
  - **One this build can't read** holds the choice back, at any depth ("$name: one this build can't read holds the choice back, at any depth"). 64 levels are read; deeper counts as unreadable ("$name: 64 levels are read, deeper is unreadable").
  - **What a version restricts counts at every depth; what it grants never does.** This holds for a steward's settings (`steward_settings_test.dart`, "inside another recorded version: what it restricts counts at any depth, what it grants never does") and for a box's codes (`box_settings_test.dart`, "a revocation in a version inside another recorded one refuses the code, at any depth" and "a code only a version inside another lists grants nothing"). A version that isn't carried over because another box holds it leaves its revocations on the box, or waits if the box can't take them ("$name: what it revokes stays revoked, nothing it grants is granted, and it isn't asked about").
  - **Known limits:** where the kept box can't take in settings (its type can't be opened here, it is sealed, or its settings are unreadable), the revocation of the version dismissed directly is dropped, as before, or, if another version records it too, it is asked again. A version of a type Noted doesn't own, recorded twice, can cost one more *Keep this version* (`page_issues_test.dart`, "F settled, and F again with the live box recorded inside: one more Keep this version leaves none").
- **Rationale:** a choice could drop versions it had not shown, and with them revocations, so a revoked code could work again.
- **Alternatives considered:** comparing by `rev` alone: two contents can have the same `rev` (0199).

## 0321 — Focus view: one box over the whole canvas area
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Sheet lane). Builds the Focus view of 0269 and 0275.
- **Decision:** a box can be shown alone over the canvas area, for editing.
  - It is transient: nothing is saved and no undo step is made (`focus_view_test.dart`, "changes nothing on the page, in Undo or on disk, and the view comes back").
  - F11 enters and leaves. Escape leaves it too, and the box keeps its editor and caret; the next Escape leaves the editor ("F11 and Escape; the first Escape keeps the editor, the next leaves it"). On macOS the key is Cmd+Shift+Enter (no test).
  - It also ends when the user searches all pages (`focus_view_app_test.dart`, "Ctrl+Shift+F shows the search field: it leaves Focus view"), finds or opens something in another box (`focus_view_test.dart`, "a find step or a reveal in another box; one in this box doesn't") or adds a box. A box a steward adds doesn't end it ("a box added by the user; one a steward adds doesn't").
  - The page's warnings stay visible ("a notice stays, and one that comes or goes moves nothing").
- **Rationale:** any box can fill the window for editing.
- **Alternatives considered:** an overlay route, or moving the widget: both deactivate the open editor, and a second widget is a second copy of its draft.

## 0322 — An open editor's draft is kept when the page or its type closes
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Sheet lane). Extends 0285's rule for the text file box to every box.
- **Decision:** what is typed and not yet in the page goes into it before the page turns read-only (`editor_commit_test.dart`, "is made before the page turns read-only, once, and nothing after") and before the box's type is disallowed ("is made before its type is disallowed, and no other type's is"). *Discard changes* throws it away with the rest (`draft_read_only_test.dart`, "Discard changes throws it away with the rest"). Except a number typed in a plan, which is dropped (0327).
- **Rationale:** no typed text is lost.
- **Alternatives considered:** none recorded.

## 0323 — The Sheet box: data, limits and what search sees
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Sheet lane). Builds the Sheet box of 0269 and 0275; amends 0269's starting libraries (`worksheet` isn't used). Amended by 0334 (the data and the engine are in `noted_core`). Amended by 0332 and 0333 (a search over MCP looks through the cells, within limits, not only the snapshot).
- **Decision:** `noted.sheet`, data version 1, package `packages/boxes/sheet`.
  - Limits: 2 MiB encoded, 120,000 filled cells, 50 sheets, 32,767 characters a cell, 1,000 styles (`sheet_commands_test.dart`, "the real caps").
  - Unknown keys and values are kept (`sheet_codec_test.dart`, "unknown keys and values are kept at every level") until the cell is emptied (`sheet_commands_test.dart`, "every action that empties a cell takes its unknown keys, and undo brings them back").
  - Two different edits are a conflict of the whole box (0020), never a mixed sheet (`sheet_drafts_test.dart`, "a page that changes another cell disallows the type: both are kept, and nothing is read after").
  - The snapshot is the first 60 rows and 20 columns (`sheet_snapshot_test.dart`, "the window, and where it cuts"), at most 16 KiB ("it stays under 16 KiB"). Search finds only that part, and the settings say so (`sheet_registration_test.dart`, "list it, with what search finds of it").
- **Rationale:** at the limit, one save writes 2 MiB and the host reads it again, so the limit stays there until sidecar payloads exist (0269).
- **Alternatives considered:** the `worksheet` package, which 0269 named to start from: it has no accessibility semantics and keeps its own copy of the cells, so Noted would lose control of undo and outside changes.

## 0324 — Sheet formulas run on Noted's own engine
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Sheet lane).
- **Decision:** the formula engine is Noted's own code and follows the specification written for it. Its 524 examples all pass (`formula_vectors_test.dart`, "all 524 vectors are here, each id once" and "$id: $formula").
  - Limits: 8,192 characters a formula (`formula_parse_test.dart`, "8,192 characters"), 64 levels ("64 levels of parentheses and calls"), 50,000 formulas (`calculation_test.dart`, "120,000 populated cells and 50,000 formulas") and 50,000,000 units of work a calculation ("the defaults").
  - Over the limit of work, no result is shown rather than some ("a running sum over formulas ends over the limit").
- **Rationale:** the work of a calculation is bounded, whatever the file holds.
- **Alternatives considered:** none recorded.

## 0325 — Spreadsheet files: what is lost is said
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Sheet lane). Extends 0197's export; amends 0269's starting libraries (`excel_plus` isn't used).
- **Decision:** import and export of Excel and CSV files are Noted's own code.
  - After an import, what the file holds and Noted can't is listed (`sheet_import_flow_test.dart`, "an xlsx makes one sheet box, and what didn't come over is listed and copied"). After an export, what was left out is said (`export_flow_test.dart`, "comes from a Sheet box whose CSV leaves a sheet out").
  - In a CSV file, text that a spreadsheet program would run as a formula is written so that it doesn't (`csv_writer_test.dart`, "the guard: every text a spreadsheet would run, formula results too, and no number").
- **Rationale:** what a file loses must be reported, and what is pasted or opened in Excel must not run there.
- **Alternatives considered:** the `excel_plus` package, which 0269 named to start from: it reads a file with no limit on size, entries or depth, and drops what it doesn't model without saying so.

## 0326 — The Plan box: one floor plan per box
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Plan lane). Builds the Plan box of 0275. Extended by 0335 (the rooms in the snapshot).
- **Decision:** `noted.plan`, data version 1, package `packages/boxes/plan`. A box holds one plan, drawn in Focus view (`plan_view_test.dart`, "Edit plan enters Focus view") and shown whole on the page ("an outside change is shown whole").
  - **Units:** positions and lengths are in meters, saved to 0.000000001 m (`plan_precision_test.dart`, "is saved to 0.000000001 m, half away from zero"; confirmed by the maintainer). Feet and inches are labelled to 1/16 in (`plan_units_test.dart`, "in feet and inches goes to the nearest 1/16 in and carries"). A setting gives the units of new plans and changes no plan there is (`new_box_units_test.dart`, "it decides what Insert makes, and changes no plan there is").
  - **Unknown data:** unknown keys are kept at every level (`plan_codec_test.dart`, "an unknown key stays with its item and its level through every kind of edit"). An item this version can't use is kept, shown as a problem, and can only be deleted ("${list.name}: $name"; "can't be edited or selected by its id").
  - **Limits:** 1,000 walls, 1,000 openings, 500 rooms, 2,000 symbols, 200 pins (`plan_limits_test.dart`, "${list.name}: $cap, then no more, and an over-full plan can shrink"), 4,000 joints ("crossings and T-joints: 4,000, then no more"), 1 MB of data ("1 MB of data, counted as it is written") without the tracing image's bytes (`plan_image_test.dart`, "has bytes that count for nothing and are written by no edit"). A saved plan with a list or joints over a limit, or with more than 4,000 problems, is shown and isn't checked (`plan_view_test.dart`, "says when a plan is too large to check"); it takes only deletions and changes to its layers, units and display (`plan_unchecked_test.dart`, "an unchecked plan takes deletes, layers, units and display, and nothing else").
  - **Rooms** are the closed areas between walls. A name follows its walls (`plan_rooms_test.dart`, "is kept through $what"). After a split or a merge it is unassigned, never moved to another room ("is unassigned by a split, and the user puts it on one half"; "is unassigned by a merge").
  - **Edits:** each is one undo step, or is refused with a reason and changes nothing (`plan_random_test.dart`, "random edits: valid or refused, undone to the byte, and no name moves by itself"). A plan with values that can't be saved takes no edit until they are removed, in one step that can't be undone (`plan_codec_test.dart`, "stops every edit until its items are removed, in one step"). A plan emptied by the user stays until the box is deleted (`plan_empty_test.dart`, "a plan whose items are all deleted stays when the focus leaves it, and one undo brings them back").
  - **Conflicts** are per box, never a mixed plan (0020; `plan_codec_test.dart`, "two different edits of a plan are a conflict, never a plan mixed of both").
  - **The snapshot** has the room names, lengths and counts (`plan_snapshot_test.dart`, "everything a plan holds, in order"), and no ids, coordinates, page links or image name ("has no id, address or coordinate, and no name of the image").
- **Rationale:** an inch is exactly 0.0254 m, so at 0.000000001 m every multiple of 1/64 in is exact, and so is every metric length.
- **Alternatives considered:** 10,000 walls: the longest check of an edit no longer fits a frame. Rooms with outlines of their own: they drift from the walls. Constraints between walls: outside 0275.

## 0327 — A typed number in a plan is written only when the user submits it
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, run 2026-12-27-01). Applies 0322 to the Plan box.
- **Decision:** a name typed in a plan is written when its field ends (`plan_details_test.dart`, "writes a name when $name"; Escape drops it). A typed number is written when the user submits it: with Enter, its button, or by moving on to something else in the app ("writes on Enter and on losing the focus, once"). It is dropped when the page turns read-only, the box's type is disallowed or Focus view is left ("writes a name and drops a number when $name").
  - **A change from elsewhere to something else** leaves the field open, and both land (`plan_draft_test.dart`, "something else is changed elsewhere: it stays open, and both land").
  - **A change to the same thing** ends the field. A name is kept as a conflict with the other version ("what it is for $what elsewhere: both versions are kept"). A number isn't written, and a message shows what was typed ("what it is for $what elsewhere$how: it ends, and that is said").
  - **The name of a new room** never goes to another room than the one it was typed in (the group "a new room's name goes on the room it was begun in, never on another:").
- **Rationale:** the approved design of the Plan box: leaving keeps typed text, and a number changes the plan's geometry only when the user submits it.
- **Alternatives considered:** writing every typed value, however its field ends (the first fix in this run): it went against that design.

## 0328 — A pin in a plan holds a page link and nothing else
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Plan lane). Follows 0253.
- **Decision:** a pin stores a `noted:page/` link (`plan_commands_test.dart`, "pins link to a page and nothing else"); the page's title is looked up when shown (`plan_pins_test.dart`, "is read again for a page that is changed, not for each edit"). A page that is missing, unavailable or not allowed gives one message, "This page isn't available." (`plan_pins_test.dart`, "says the same, as soon, whatever the reason it doesn't open").
- **Rationale:** a stored title goes stale, and would name a page where it may not be read.
- **Alternatives considered:** storing the title.

## 0329 — A plan is exported as an image of its visible layers
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Plan lane).
- **Decision:** a plan is exported as PNG, JPEG or PDF (`plan_export_app_test.dart`, "a plan is exported as PNG, JPEG and PDF, with a notice of its hidden layer"), without its hidden layers (`plan_picture_test.dart`, "leaves a hidden layer out") and with a scale bar or "Unscaled" ("has the scale, or that there is none"). The notice names the hidden layers that hold something ("has a notice of the hidden layers that hold something") and counts the labels that had no room ("has a notice of the labels without room, as the picture has it").
- **Rationale:** what an export leaves out is said, as for the other boxes (0197).
- **Alternatives considered:** a PDF of lines instead of an image: later. Choosing hidden layers: needs a dialog in the app.

## 0330 — A plan has one tracing image, an attachment of the page
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the Plan lane). Follows 0098.
- **Decision:** a plan can have one image to trace over, stored as an attachment (`plan_image_app_test.dart`, "an image is added, removed and brought back, saved, and read again"). It follows the page when its files are embedded or moved back out ("the page's files are embedded with it, and moved back to the folder") and into a page made from a template ("a page made from a template has the image, with its own file").
  - Scaling the plan scales the image with it (`plan_image_test.dart`, "that scales the plan takes it along, whatever is locked, and is refused when it can't").
  - Its size is read from the file's header first; over 100 megapixels it isn't decoded or shown (`plan_tracing_test.dart`, "of a huge picture ends at its header, before a pixel is decoded").
- **Rationale:** the image is kept as an image box keeps its file, so undoing its removal finds the file.
- **Alternatives considered:** the image as an item on a layer: it would take part in selecting and snapping.

## 0331 — The MCP server reads code blocks and text files
- **Date:** 2026-12-27
- **Status:** Active (the maintainer: AI may read both types, 2026-12-16; the build team: the PM, from the mcp-code-read and ai-reads lanes: the rest). Amends 0282 ("the MCP server shows them as unsupported") and 0264 (these types show no revision).
- **Decision:** an AI that may read a page gets the text of its code blocks and text file boxes. No AI or steward writes to them (`code_read_test.dart`, group "regression pin: closed writes refuse every read-only type and the sheet"; `steward_code_types_test.dart`).
  - The two types, and those of 0332, are in a read table of their own, apart from the table that gates writes, revisions and merges, so no write path opens (`version_gate_test.dart`, "new behaviour: the code block, text file box, plan, map and sheet are rendered, and the two tables are disjoint").
  - A code block is a fenced block with its language. A text file is its name, a line when it has unsaved changes, and the draft or else the preview, fenced (`code_read_test.dart`, "read_page, read_box and search show both types, with no revision").
  - Only the version 1 layouts are read; anything else is `[unsupported box]` ("an unknown key reads as [unsupported box] under the type line").
  - Embedded bytes, the hash, the assets file's name and `draftBy` are never shown ("base64, hash, assets file name and draftBy never leave, the text does").
  - Page and binder AI access applies as for every box (`code_read_test.dart`, group "new behaviour: access"); a type the page disallows is still read (0111; "a type the page disallows is still read (0111)"). A box with a curator seal is read with `sealed: true` ("a curator seal reads as sealed: true, text shown"; the maintainer, 2026-12-17).
  - A `noted:` address the caller can't follow is left out (0253; for the types of 0332 `plan_read_test.dart`, "to a page the AI can't see are left out of the text and of search").
- **Rationale:** AI can read code and text files on pages it may read, without any write path.
- **Alternatives considered:** listing the types in the write table (opens `set_box_label`, `move_box` and adoption); the stored snapshot (no mark for unsaved changes, no strict layout check); leaving them unreadable.

## 0332 — The MCP server reads Sheet, Plan and Map boxes
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the ai-reads lane; the search limit: the maintainer's PM chat). Extends 0331. Follows 0275. The Map box isn't merged yet: the server's reader for it is.
- **Decision:** none of the three can be written by an AI (`code_read_test.dart`, group "regression pin: closed writes refuse every read-only type and the sheet"; with Noted running, `steward_code_types_test.dart`).
  - A plan and a map show their stored snapshot, fenced; their data is never decoded (`plan_read_test.dart`, "read_page, read_box and search show the stored snapshot, fenced, with no revision and no decode", and for a map "is shown as its stored snapshot, fenced, with no revision and no decode").
  - A sheet is decoded and calculated by the app's own engine under an allowance of work. It shows its sheets with their used ranges, then values with formulas beside them (`sheet_text_test.dart`, "an answer: the sheets, a part and what is left"), in at most 16 KiB of cells ("16 KiB of cells and 40 columns") with the ranges left out named; a range of one cell gives up to 32 KiB of its value and of its formula ("long cells are cut, and one cell asked for is given up to 32 KiB"). `read_box` takes an optional `range` for the rest (`sheet_read_test.dart`, "what isn't shown is named, and its range gives it").
  - A formula past the allowance shows `…` ("show … and are counted, and the rest go on"). A repeated header has an allowance of its own and takes nothing from the cells asked for ("when it is shown, however heavy its formulas are").
  - A value kept from an imported file is marked, in reads ("a repeated header marks imported values and counts formulas without a result") and in search (`search_places_test.dart`, group "a value kept from the imported file is marked, as read_box marks it,").
  - One search decodes at most 8 Mi UTF-16 units of sheets; the others are searched by their snapshot ("one search decodes 8 Mi units of sheets, four full ones; those it has no room for are searched by their snapshot").
- **Rationale:** the workspace modules (0275) hold what an AI is asked about.
- **Alternatives considered:** the sheet's snapshot only (cut or out-of-date values, no formulas); a new tool for ranges.

## 0333 — A search over MCP names the place
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the ai-reads lane). Extends 0331 and 0332.
- **Decision:** a hit in a code block, text file, sheet, plan or map names the box and, where it has one, its line, cell or heading (`plan_read_test.dart`, "is found under its headings, or without a place"); hits in other types are unchanged (`search_places_test.dart`, "each type in its form, beside a note as before"). A sheet that wasn't searched whole gets a line that says what wasn't, with a match or not ("results left out are told, with a match in the box or not").
- **Rationale:** a miss in a sheet searched in part would read as "not there".
- **Alternatives considered:** none recorded.

## 0334 — The sheet's data model and engine are in noted_core
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the ai-reads lane). Amends 0323 (the package holds the editor only).
- **Decision:** the Sheet box's version 1 data and formula engine are a second library of `noted_core`, `sheet.dart`. The sheet package keeps the editor and exports the names it did. The server still depends only on `dart_mcp` and `noted_core` (`invariant_test.dart`, "the package depends on dart_mcp and noted_core only").
- **Rationale:** the server calculates sheets with the app's own engine (0332) and may depend on no box package.
- **Alternatives considered:** a dependency of the server on the sheet package, which would loosen that guard.

## 0335 — A plan's text says which rooms its doors, windows and symbols are in
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM, from the ai-reads lane). Extends 0326 (the snapshot).
- **Decision:** a plan's snapshot names the rooms an opening joins (`plan_snapshot_test.dart`, "an opening joins") and the room a symbol is in ("a symbol is in, or on the wall of"). It says nothing where that isn't certain ("nothing, where that isn't certain or there is no room"). When it would take too much work or leave items out, the rooms are left out and a line says so ("unless that is too much work, or leaves items out"); a list of rooms with symbols without a label that is too long is left out whole, and a line says so ("and a list that is written whole or not at all is said to be left out").
- **Rationale:** an AI couldn't tell which rooms a door joins.
- **Alternatives considered:** none recorded.

## 0336 — An AI reads what a flow link means, a picture's size and a file's size
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM). Amends 0098 (an image box and a file box as text for AI).
- **Decision:** in `read_page` and `read_box`:
  - A flow's link of a known kind is a sentence: `B depends on A`, `A leads to B`, `A reports to B`. A link with a label only, or of an unknown kind, keeps its arrow (`flow_read_test.dart`, "read_page and read_box say each link as a sentence; a label link and an unknown kind keep the arrow").
  - A picture is `[image: description] (1200 × 800 px)`, or `[image, no description]`; a file is `[file: name] (2.4 MB)` (`tools_test.dart`, group "image and file boxes say what they hold", "the description or name, and the size"). A box that holds nothing says `empty` ("a box without a picture or a file is empty"), and a size that isn't known is left out ("a size that is missing, zero, negative or no number is left out").
  - A description and a name are one line without control characters ("a description or name stays on one line, without control or bidirectional characters"), and an address the caller can't follow is left out (0253; "a link to a page the AI can't read never reaches it from a description or name").
  - What is saved and exported of a flow keeps the arrows (`flow_data_test.dart`, "links are sentences for AI only: the snapshot, which is saved and exported, keeps its arrows"), and a search matches and shows the old text ("search matches and shows the old text, not the new words").
- **Rationale:** a dependency was read backwards from its arrow, and `[image: ]` didn't say that the picture has no description.
- **Alternatives considered:** none recorded.

## 0337 — A search over MCP takes at most 32 words and phrases, and 1,000 characters
- **Date:** 2026-12-27
- **Status:** Active (the build team: the PM).
- **Decision:** a longer search is refused with the limit and without its words, before a page is looked at (`tools_test.dart`, group "takes at most 32 words and phrases and 1,000 characters:"). A word given twice counts once. Locally the refusal comes before a grant, so nothing is logged for it (`closed_test.dart`, "a search that is refused for its query asks for no grant, so nothing is logged"). The connector refuses before the key, the storage and the library, and logs it as `invalid_arguments` (`remote_tools_test.dart`, "a search that is refused for its query is so before the key, the storage and the library").
- **Rationale:** every box is looked through for each word, so a query without a limit has no limit on its work.
- **Alternatives considered:** none recorded.

## 0338 — Local grants: AI apps on this computer read the binders the user chose, without a code
- **Date:** 2026-12-29
- **Status:** Active (the maintainer, 2026-12-23, for reads without a name in the binders he chose; the maintainer's PM chat for Privileged and Open pages; the build team, run 2026-12-27-03, for the rest). Amends 0109, 0115, 0272 and 0309
- **Decision:**
  - **One choice for every AI app on this computer.** Settings, Connect an AI, This computer gives each binder Nothing, Read, or Read and file to Inbox (`connect_ai_dialog_test.dart`, "what the screen saves is what the AI server reads by, with no name in the call"). The choice is `local-grants.json`, beside the saved names, on this device only. Only Noted writes it; a file inside a binder grants nothing (`local_grants_test.dart` in `noted_mcp`, "a grant inside a binder means nothing").
  - **Amends 0109, for a local grant only:** a call without a code also reads the Privileged pages of a chosen binder; Guarded pages stay unread (same file, "its Privileged pages are read by every read tool, its Guarded one by none"). Open pages stay readable by any local AI as before, except in a binder bound to a project phrase with fallback nothing, for a call without the phrase.
  - **A code still stands behind each such read.** Setup makes, approves and saves a Reader code for the binder before it allows it (`local_ai_service_test.dart`, "Read makes a saved, approved Reader for the binder first and publishes last"). **Amends 0115:** this one code is approved by Save, without a question. Taking a binder away publishes first and then revokes the Reader ("Nothing publishes first and revokes the Reader after").
  - **No usable file means no grants,** and every tool answers as if there were none (`noted_mcp`'s `local_grants_test.dart`, "no grants at all, as before there were any"). A binder that isn't chosen answers like one that isn't there, apart from its Open pages and calls with a code ("a binder that was not chosen answers every tool exactly as one that is not there").
  - **A grant names a folder** by path, binder id and the folder's identity. It follows a rename in the same parent folder (`local_grant_rights_test.dart`, "another name in the same folder: still read"); a moved or replaced folder is chosen again ("another folder with the new name: not read"). A drive without folder ids can't be chosen (`local_ai_service_test.dart`, "a folder on a drive without folder ids is refused, with the reason").
  - **A call that needs a code and has none** uses the one saved name that fits its target in a chosen binder; with several it answers `choose_alias` and does nothing (`choose_alias_test.dart`, "one name fits: it is used, as if it had been given" and "several fit: their names, sorted, and nothing is written"). A name or code that was given is never replaced ("a name or a code that was given and is wrong is never replaced").
  - **Project phrases** work as in 0309 and count for a call with a code too (`noted_mcp`'s `local_grants_test.dart`, "fallback nothing: without its phrase it is not there, for every tool, with a code too"). **Amends 0309:** the isolate that works a phrase out is in `project_keys.dart`, used by the local and the remote tools.
  - **Taken back at once.** The grants are looked at again before an answer leaves (same file, "$name during a read: the answer has none of the Privileged pages"). A write that rests on them is compared with them in the last step before the save, by the server (`grants_revision_test.dart`, "write_box with $kind: withdrawn after the last check, nothing is written") and by Noted (`ai_link_grants_test.dart`, "changed during the save of a closed page: nothing is written"). A write kept for recovery is held when they changed (`ai_kept_grants_test.dart`, "the binder is disconnected while the folder is away: held, also after a restart, and the user can add it").
- **Rationale:** a new AI app needed a name or a code for every binder; one choice in Noted, on the device, replaces that without giving a synced file any power.
- **Alternatives considered:** a grant per AI app (the app's name is only what it says of itself); limiting Open pages to chosen binders (changes what Open means); following a folder wherever it goes (a copy could take its place).
- **Limits:** outside Windows the identity is the inode alone, so a replacement that got the same inode isn't noticed. A Noted from before this entry replays a kept AI write without looking at the grants; it still checks the Writer code.

## 0339 — The local server files entries to `Inbox.md` under a local grant
- **Date:** 2026-12-29
- **Status:** Active (the maintainer's PM chat, 2026-12-27, for invariant 4, with 0310 as the precedent; the build team, run 2026-12-27-03, for the rest). Amends invariant 4, 0283, 0294 and 0310
- **Decision:**
  - **Invariant 4's exception for `Inbox.md`** now reads "the remote connector, or the local server under a local grant, may append an `Inbox.md` entry whether or not Noted runs". Nothing else in the invariant changes. Noted still never writes the file after making it (0294).
  - **Who may.** `file_to_inbox` files to a binder with Read and file to Inbox, with Noted open or closed (`local_filing_test.dart`, "files with Noted ${open ? 'open' : 'closed'}: the inbox is made, and the entry is in it once"); the grant stands for the binder's closed-write permission. A Guarded binder can be filed to and nothing is read there ("a Guarded binder that may be filed to: nothing is read there, and entries go in").
  - **An append loses nobody's text.** It goes in only over the version just read, by publish-if-unchanged (`local_filing_test.dart`, group "someone else at each step of the write"). Text written into the file moved aside stays beside it as a conflict copy ("text written into the file moved aside keeps that file as a copy"). The writer makes nothing in a folder other than the one chosen (`closed_writer_folder_test.dart`, "the folder isn't the one the user chose: nothing is made in it").
  - **Once, or said to be unknown.** A receipt is on the disk before the entry is sent (`local_filing_test.dart`, "a full disk at any of its lines: nothing is sent without its receipt"); a missing `Inbox.md` is made, with its header alone, before that. The same `entry_id` is shared by all AI apps here ("for all apps: another app with the same id and text has it filed already"), for 90 days once finished ("a receipt counts for 90 days once finished"). An entry that may have landed is never sent again on a guess (`local_filing_rules_test.dart`, group "an entry whose fate can't be known is never sent again").
  - **Receipts are lines of the access log,** with ids and hashes and never the text or title (`local_filing_test.dart`, "holds a line before sending and one with the outcome, and never the text, the title, the phrase or a name"). Noted's trim keeps them (`inbox_receipt_log_test.dart`, "kept in a trim: an unfinished one for good, a finished one for 90 days, of each entry the last").
  - **Taken back while on its way:** the grant is looked at again before each write (`local_filing_test.dart`, group "taken back while the entry is on its way").
- **Rationale:** filing on the first try, without a running Noted, needs one writer of the file per computer that can say what became of an entry.
- **Alternatives considered:** Noted files over the link while it runs (two writers of one file, and 0294 would have to change); sending an entry again when its fate is unknown (files it twice).
- **Limits:** when Noted itself starts to append to `Inbox.md`, 0310's last limit applies here too.

## 0340 — A steward may replace text it didn't write, where the user allows it
- **Date:** 2026-12-29
- **Status:** Active (the maintainer, for the right and its key in the page format, relayed by the PM chat, 2026-12-26; the build team, runs 2026-12-27-03 and 2026-12-29-01, for the rest). Amends 0244 and 0246
- **Decision:** (test names are in `app/test/steward_correct_app_test.dart` unless another file is named)
  - **The right.** The user lets one steward replace text it didn't write in one note box. It is off until the user switches it on, and no tool can (`packages/noted_mcp/test/steward_correct_test.dart`, "no tool can switch the right on: every tool, with the key wherever it takes one"). It is stored as `steward.replaceOthers` in the box's settings and counts only with Write or Organize ("lowered to Read it counts for nothing, and is not offered"). Switched on on another computer, it is asked about here first ("switched on elsewhere: asked by name once; Deny refuses, Allow replaces").
  - **How it merges and copies.** Against the common version, the side that switched it wins; with no common version it is on only where both sides have it on (`packages/noted_core/test/steward_correct_test.dart`, group "merges"). A copy of a box loses it (the same file, group "a copy loses it"). *Save a copy elsewhere* takes nothing but the right, and leaves a box it can't change byte for byte (the same file, "left byte for byte: nothing to take, sealed, encrypted, another type or data version, settings or data that do not read"; "Save a copy elsewhere: nothing but the right goes: a tracker keeps its review and applied proposals, boxes their ids, levels and seals (R-18)").
  - **Whose text it is.** The mark of the last write counts only for the steward that owns the box (`packages/noted_core/test/steward_correct_test.dart`, "a mark is its own only in a box whose text belongs to it"), and goes when the box goes to another steward (the same file, "a box that goes to another steward loses the mark; one that stays keeps it"). Replaced text doesn't become the steward's own ("off: refused as today; on: replaced, kept first, and not marked as its own").
  - **The call.** Replacing text it didn't write names the revision it read; without one, or with an older one, nothing is written ("missing and stale"). It works only while Noted runs (`packages/noted_mcp/test/steward_correct_test.dart`, group "Noted closed"). A box being edited, with unsaved changes, encrypted, sealed or conflicted is refused (group "the revision and the box as it is").
  - **No previous version, no replacement.** The old text is kept in Noted's private folder on this device and read back before the new one is saved (group "the history"). It is there for 30 days (`app/test/steward_history_test.dart`, "30 days: not shown from then on, and deleted by expire") and goes as soon as Noted sees the box encrypted or sealed (`app/test/steward_correct_app_test.dart`, "deleted at once when the box is encrypted or sealed, of that box alone"). *Restore* is one undo step, and keeps the text that was there ("puts the text back as one undo step, saves it, keeps the settings and what was there").
  - **Only its own files.** The store deletes or shows only a file it can show to be its own (`app/test/steward_history_test.dart`, "a temporary file a stop left: a whole record is dropped at the next start, anything else stays (R-20)" and "a record whose file became one of another page or box is not read (R-21)").
  - **A denial is the user's.** A replace that waits for a confirmation nobody was asked about answers `busy`, and the next try asks ("a closed page, Write and the right given elsewhere, and the level could not be read: busy, and the next try asks (R-23)").
- **Rationale:** a steward could correct only its last write, so an error in the user's own notes stayed. A right per box, a revision and a kept version make that safe to allow.
- **Alternatives considered:** a right per binder (too wide for replacing the user's words); replacing while Noted is closed (the server would write the history, which invariant 4 doesn't allow); marking the replaced text as the steward's own (the next replace would need no right).
- **Limits:** a box that an earlier version of Noted gave to another steward keeps the old mark, so that text counts as the new steward's; telling it apart needs another saved key. A record cut short by a crash stays in the private folder, unlisted. When no part of Noted can ask the user, the answer can still be `notApproved`, as for every steward write.

## 0341 — The core may only shrink: a size limit and an ownership count
- **Date:** 2026-12-29
- **Status:** Active (the maintainer, for the check, approved 2026-12-27; the build team, run 2026-12-29-02, for the rest)
- **Decision:** (test names are in `app/test/core_size_source_test.dart`; its lists are in `app/test/core_size_limits.dart`)
  - **Size.** A non-test Dart source file has at most 1,500 lines ("1,500 lines pass, 1,501 fail, listed or not ending in a break"). Generated and third-party files are exempt, and so are hidden folders (except `.github/scripts`), and test and build folders directly under a package ("tests, generated, third-party, build and hidden files are exempt"; "test and build folders inside a package are counted"). `notebook.dart` counts together with its `part` files ("a part counts with the notebook library").
  - **The list.** A file that was over the limit is listed with its exact count. It may shrink, and then its number is lowered in the same commit ("a listed file has its exact count"). At 1,500 lines it leaves the list ("a listed file at 1,500, or gone, leaves the list").
  - **Ownership.** The private fields of `Notebook` that more than one method writes are listed by name, and no field joins them ("a second writing method fails and is named"; "the list and the number are exact and sorted"). A write is an assignment or a call that changes a collection ("each form of write counts"). The sources are parsed, so layout changes nothing ("formatting, comments and CRLF do not change the count").
  - **No mixin or base class.** `Notebook` takes no mixin and no superclass but `ChangeNotifier`, because a field moved there would leave the count without getting an owner ("a mixin on Notebook fails"; "a base class, or another superclass, fails").
  - **The first counts:** 14 files, of which `notebook.dart` with its parts has 34,077 lines; 141 of 272 fields.
  - **Exception.** The run that merges a `lane/*` branch that existed on 2026-12-27 may raise a number to the merged value, and says so in its report.
  - `analyzer` (Dart team, BSD-3-Clause), a dev dependency of `app` at an exact version, parses the sources. It doesn't ship.
- **Rationale:** saving, recovery, conflicts, binders, deletes, templates and AI access sit in one class and its library. A field that many methods write has no owner that keeps it right. A limit stops the growth now; the split into owners follows in later runs.
- **Alternatives considered:** a scanner of our own instead of a parser (depends on formatting).
- **Limits:** the sources are parsed, not resolved: a write through a local alias (`final m = _f; m.clear()`) or a tear-off isn't seen, while a write to a field of the same name on another object counts, and so does a call with a mutator's name, whatever the field's type. A field made public or moved into a holder object leaves the count.

## 0342 — What the pull reads again, what AI writes answer, links in a read-only note, and the connector's pages
- **Date:** 2026-12-30
- **Status:** Active (the build team: the PM chat's rules, built in run 2026-12-29-03; the link dialog in a read-only note is the maintainer's, 2026-12-27). Amends 0124, 0154, 0177, 0195, 0264, 0267 and 0309.
- **Decision:**
  - **A pulled file is read again (amends 0154 and 0177).** A local file of its base's size and time, other than an attachment, is read in full once per app run and again hourly, within 8 MB per round. A change that kept the size and time is listed, not overwritten (`packages/noted_sync/test/engine_local_test.dart`, "is listed by the next run of the app, and nothing is changed", "is listed once the last full read is an hour old; until then the file is not read again", "the bytes read per round are limited, and every file has its turn" and "a page is read again after an hour, an attachment is not"). A file larger than the limit is read alone ("a file larger than the limit is still read, alone").
  - **An append can name a revision (amends 0264).** In the app too, an append that names a stale revision is refused and writes nothing (`app/test/ai_write_test.dart`, "open page: an append that names a stale revision is refused, and writes nothing (0264)" and "closed page: an append that names a stale revision is refused with the file's revision, and writes nothing").
  - ***Ask before each write* turned on late (amends 0195).** If it is on when a write is judged and the person wasn't asked, the write answers `busy` and writes nothing; the retry is asked (`app/test/ai_write_test.dart`, "ask turned on after the authority decided ($kind): busy with the ask text, no row, nothing written, and the retry is asked"). 0195's first known limit becomes: only a write that names no revision, to an open page whose file began to ask before the screen took it in, can still miss it.
  - **A write that names a revision is never kept for later (amends 0124).** When its folder vanishes it is refused, not kept in recovery (`app/test/ai_write_test.dart`, "a conditional $mode whose folder is gone at the publish: save_failed, nothing is kept for recovery, the file is unchanged").
  - **Links in a note that can't be edited (amends 0267).** One click shows the address with Open link, Copy link and Close; a double click opens the link (`packages/boxes/note/test/note_link_click_test.dart`, "read-only: one click (${kind.name}) shows the address, with nothing that changes the note" and "read-only: a double click (${kind.name}) opens the link once and no dialog").
  - **The connector's consent and setup pages (amends 0309)** say what holds where the binder is now and which filing permission is kept for its first folder (`packages/noted_connector/test/grant_folder_test.dart`, "the setup page says at the default and at each connection where it was allowed and where it is" and "the consent page says what a new connection keeps for the first folder, and it files there when the binder is back"). A folder on OneDrive is named by its last known name, or said to be unknown, never by its key (`packages/noted_connector/test/folder_names_test.dart`, "the first folder $what: both pages name it, also after a restart" and "one that an older version removed has no name, and the pages say so").
- **Rationale:** an edit that keeps a file's size and time would go unseen, a conditional write kept for later could land over newer text, and a setting turned on during a write would be missed.
- **Alternatives considered:** reading every file in full each round (long rounds on a phone); keeping a conditional write in recovery (its condition can't be judged there).

## 0343 — A version shown without what it records isn't held
- **Date:** 2026-12-30
- **Status:** Active (the build team: the PM chat's rules, built in run 2026-12-29-03). Extends 0320; amends 0156's "Settle, don't retire".
- **Decision:** a recovery entry whose box records a version that itself records others.
  - **Held only whole.** Where the file's box shows that version, the entry counts as in the file only if the box also holds what the version records, at every depth. What is missing is recorded directly on the box, once (`packages/noted_core/test/landed_edits_test.dart`, "a recorded version that records another: shown bare in the file, the nested record survives" and "two levels down, and the file shows the second version: the third is recorded once"; `app/test/recovery_test.dart`, "a recorded version shown without the one it records").
  - **One this build can't read.** While the shown version records such an entry, that version is recorded whole, as written (`landed_edits_test.dart`, "run-diff-7 R-3: an entry this build can't read inside the shown version is kept by its bytes").
  - **A plain deletion inside the shown version goes**, as in 0320 ("the shown version recorded a plain deletion: the merge that leaves it out loses nothing"). One recorded on the box itself stays ("a deletion recorded on the box itself, or what the shown version records unreadably, is still a loss").
- **Rationale:** dropping the entry once its outer version is on the page would leave the versions inside it in no file.
- **Alternatives considered:** recording the shown version again whole (asks about a version already on screen).

## 0344 — An encrypted box that Focus view hides holds nothing readable
- **Date:** 2026-12-30
- **Status:** Active (the build team: the PM chat's run file, built in run 2026-12-30-01). Extends 0321 for encrypted boxes.
- **Decision:** when Focus view shows another box, an open encrypted box seals what was typed and lets go of its editor; it opens again when it is shown.
  - **Released.** Editor, selection, undo and any prompt or copy still waiting go at once, also in a hidden window, and a waiting Cut deletes nothing (`packages/boxes/encrypted/test/editor_released_test.dart`, "released when Focus view shows another box: $name"; `focus_hidden_test.dart`, "the passphrase dialog goes away in a hidden window too", "a waiting ${cut ? 'Cut' : 'copy'} is dropped and nothing is deleted"). The box that comes back has a fresh editor with no undo ("hidden and shown before the next frame: a fresh editor, no undo").
  - **Locked meanwhile, it stays locked** ("Lock all while hidden: it stays locked, even with the key back").
  - **Text still waiting** (10 ms, phone or tablet) is sealed first, except over a synced body, below (`focus_hidden_test.dart`, "$what is sealed as another box is shown (${platform.name})").
  - **Never over sync.** A body that sync brought and the box hasn't drawn is not written over; what was typed in the last 10 ms on a phone or tablet is then dropped ("a synced body not built yet is never written over: $how").
  - Box API 0.30: a box can ask whether another one is shown in its place (`packages/noted_canvas/test/focus_view_test.dart`, "a box knows whether another one is shown in its place").
- **Rationale:** an editor off screen is plaintext outside "the on-screen editor state" of invariant 3.
- **Alternatives considered:** keeping the hidden editor (breaks invariant 3); locking the box (asks for the passphrase again on every change of box).

## 0345 — A box marked encrypted is closed to AI in the app too
- **Date:** 2026-12-30
- **Status:** Active (the build team: the PM chat's run file, built in run 2026-12-30-01). Applies invariants 2 and 3.
- **Decision:** the mark (an `encrypted` or `cipher` field in the box's settings, or a type whose name contains `encrypt`) counts whatever the box's type, on the box or on a version it records.
  - **No AI read or write**, on an open or a closed page, also when the mark lands while the user is asked or the write is under way (`app/test/ai_write_test.dart`, "a mark that syncs in while the user is asked stops the write ($where)", "a mark that lands during $name is not written over$how ($where)", "$what: $kind neither reads nor writes ($where)", "a code in the box\'s settings is not read ($where)"). Without the mark the code works again ("the code works again once the mark is gone ($where)").
  - **The closed server** takes no grant from a box with a marked version, at any depth (`packages/noted_mcp/test/settings_in_document_test.dart`, "at any depth ("$key"): no code in the settings reads or writes").
  - **The merge** never reads a marked version of another type with that type's codec. In a three-way merge, a version that only gained the mark, over an unchanged one, is taken byte for byte; where both sides changed, one is recorded beside the other (`packages/noted_core/test/encrypted_mark_merge_test.dart`, "the incoming version only gained the mark: taken byte for byte", "both sides changed from a marked base: the codec merges nothing").
- **Rationale:** the server refused such a box and the app didn't.
- **Alternatives considered:** checking the type alone (misses a newer version's encrypted types).

## 0346 — The Sheet box: names, commands and pastes while sync changes the box
- **Date:** 2026-12-30
- **Status:** Active (the build team: the PM chat's run file, built in run 2026-12-30-01). Extends 0322 and 0323.
- **Decision:**
  - **A typed sheet name that can be used** goes into the page before a version without its sheet, or with another name for it, replaces the box: one conflict keeps both (`packages/boxes/sheet/test/sheet_name_sync_test.dart`, "$what: one conflict keeps both versions, before the next build"). A field the user hasn't changed takes the new name ("takes the new name; a name typed then replaces it, with no conflict").
  - **A name that can't be used** keeps the field open on Enter ("on Enter, for a sheet that sync brought, stays open with the reason"). When the user leaves the field it closes with the reason ("closes with the reason when the keyboard leaves, and adds no box"). When sync or the host (a locked or left page) closes it, the text goes to a new box and a notice says so; Discard changes drops it ("its sheet $what by sync: the text goes to a box below, as typed", "kept in a box since $what, it says so"; `app/test/draft_read_only_test.dart`, "a sheet name that can't be used, its page $how: ${how == 'discarded' ? 'gone too' : 'its text is kept'}").
  - **A command acts only on what is on screen.** Until a synced change is drawn, commands and keys change nothing ("Delete sheet, its sheet deleted, leaves the next one").
  - **A paste that waited for the clipboard** writes nothing when its cells, or the cells that were cut, changed meanwhile (`sheet_move_test.dart`, "writes no $what when $where changed", "refuses each paste that waits when the cut sheet changed"). A cut clears its cells only when the clipboard has them ("clears the cells only when the clipboard has them").
  - Box API 0.31: an editor can say how its draft is kept when a merge or the host closes it (`packages/noted_canvas/test/editor_commit_test.dart`, "a page that is left, or turns read-only: the same, each asked in its turn"). The notebook checks the merge again after the draft went in, and refuses one that would lose a recorded version (`draft_read_only_test.dart`, "a remote version, and the merge would lose a recorded version: it is refused").
- **Rationale:** a synced change could take typed text, or send a command to another sheet.
- **Alternatives considered:** holding sync back while a name is typed (the page would go stale); dropping a refused name with a notice in every case (loses typed text, against 0322).

## 0347 — Merging: a box's frame goes with its content, and a text from outside is never merged away
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02). Amends 0041, 0051 and 0299; extends 0203.
- **Decision:**
  - **A drawing's place, edges and `origin` are merged together** (Box API 0.32: `BoxCodec.mergeFrame`, `fitsFrame`), so ink stays where it was drawn and strokes added on either side are inside the box (`packages/boxes/drawing/test/drawing_page_merge_test.dart`, "both grew left: the outer edge", "growth against a move: the ink moves with the box"). Two moves are not added up: one is taken whole ("moves on both sides, each along another axis: one move is taken whole (2026-12-30 discovery-7 R-3)").
  - **Exception to 0051:** in a conflict, a drawing keeps each version with its own frame ("a conflict keeps each version as it is, with its own frame (2026-12-30 discovery-7 R-1)"). So does a box without a codec here, since its data may depend on its place; other boxes still take a move made on the other side (`packages/noted_core/test/merge_frame_test.dart`, "a box that conflicts still takes a move made on the other side, unless its data may depend on it (0051)").
  - **A snapshot text that isn't from the box's codec is never merged away or refitted**, whatever the revision: the box becomes a conflict ("merging the content: a conflict, also under a revision of its own", "a side with no revision and a text of its own is not merged (2026-12-30 discovery-7 R-2)", "fitting a frame: the content keeps its record, the other side is recorded"). There is no conflict when both sides made the same edit, or when the new frame needs no change of data ("the same edit on both sides: kept once, with its text", "fitting a frame that needs no other data keeps the text and takes the frame").
  - **Fields in another order** are no change (`app/test/merge_field_order_test.dart`, "files that already differ in order alone: the file is taken, nothing is saved").
  - **Place both** puts a version clear of the boxes in its way, worked out from the page alone, so two devices get the same page (`packages/noted_core/test/page_issues_test.dart`, "of any box in the way, the same whatever their order", "two devices end with the same page, nothing lost and nothing to save").
- **Rationale:** with content and frame chosen apart, ink moved or fell outside its box; a merge through the codec replaced a text written by another program.
- **Alternatives considered:** last write wins for every frame, as 0051 had it (moves ink); merging an outside text when its side has a revision of its own (the text is replaced).
- **Limit:** edits of one box by two app versions that write its snapshot text differently are a conflict.

## 0348 — An older file put back on the open page doesn't replace newer text
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02). The part of 0315 that is built.
- **Decision:** for the open page, Noted remembers which box versions its own saves replaced or settled.
  - **In memory only**, as revisions and hashes, at most 200 per box; no box data is held (`packages/noted_core/test/replaced_versions_test.dart`, "the limit holds with many recorded versions settled at once").
  - **When a file brings such a version back**, the newer content stays and the older one is recorded as a conflict (`app/test/older_file_back_test.dart`, "put back when all is saved: the newer text stays, the older is recorded", "a recorded version settled here with Keep this version, then put back: the newer text stays", "put back after another page was open"). An encrypted box is compared by its sealed bytes ("an encrypted box: its newer bytes stay and the older ones are recorded").
  - **The file's place is taken** (`replaced_versions_test.dart`, "the box moved there: the move and the newer text are both kept"), except for a box without a codec here ("the box moved there, and no codec here to tell whether its data depends on its place: each keeps its own") and a drawing whose ink changed (`packages/boxes/drawing/test/drawing_page_merge_test.dart`, "grown $side since: the ink stays and is inside the box").
  - **A file whose box already records the newer version** is taken as it is: the older one is shown and both are kept, so devices come to rest (`replaced_versions_test.dart`, "a file whose box records the newer version is taken as it is", "the same file again and again, nothing typed: both texts are kept", "any number of devices come to rest").
  - **A read-only page** takes the file as it is (`older_file_back_test.dart`, "a read-only page takes the file as it is").
- **Rationale:** a sync client can put an older file in place of a newer one, and the newer text was then in no file.
- **Alternatives considered:** giving versions an order (settling one conflict dropped the protection of another); a store on disk (0315, a task of its own).
- **Limits:** the older version replaces newer text, with no record, in these cases:
  - after a restart, or on a page that isn't open;
  - a version from another device was taken since, and nothing was written here after it (`replaced_versions_test.dart`, "over a version from elsewhere the file is taken as it is (known limit)");
  - another device's version arrived after the user typed and before that save; the version open before the typing is then not remembered;
  - the older version has no revision (a box another program wrote and Noted hasn't saved yet);
  - more than 200 versions of the box were replaced since.

  A choice made on another device can come back as a conflict until it is settled here or Noted restarts.

## 0349 — Saving: when autosave runs, open titles, unfinished saves and kept edits
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02). Extends 0137, 0250 and 0319. Extended by 0371.
- **Decision:**
  - **Autosave** runs 0.5 s after the last change and at most 5 s after the first unsaved one (`app/test/autosave_while_typing_test.dart`, "is due once, a pause after the latest change", "is due at the longest wait when the changes never pause"). While a save runs, the next one waits and holds everything since ("piles up no saves while one is slow, and the next one holds it all").
  - **A page title being typed is an open draft** (0250): it is saved when the window closes or the app hides; an empty one leaves the title as it was (`app/test/typed_names_on_exit_test.dart`, "a page title being typed is saved when the window closes", "a page title being typed is saved when the app hides", "an empty title leaves the page's title when the window closes, and is put back on focus loss").
  - **Discard changes** asks first, with Cancel as the default (`app/test/save_trouble_bar_test.dart`, "asks before it throws the text away; Enter and Escape are Cancel").
  - **Unfinished saves.** A whole page left in a save's temporary file is listed, with Keep both and Delete (`app/test/unfinished_save_test.dart`, "a save cut short while the page was set aside").
    - Only one that holds what the page holds goes without asking ("one that holds what the page holds is removed"). Delete asks first ("Delete asks first, and deletes only that save").
    - Keep both adds what only the save has ("adds the box only the save has, and both versions of one that differs"). Beside a damaged page it makes a page of its own ("a whole save whose page is damaged; Keep both makes a page of it beside the damaged file").
    - Encrypted boxes are carried byte for byte ("an encrypted box is byte-equal in the listed save, the page and after Keep both").
    - Without the recovery lock, or in a folder that is download only, nothing is offered or removed ("without the recovery lock", "in a folder that is download only").
  - **Kept edits** that can't land are tried again with growing waits (`app/test/kept_retry_test.dart`, "they land once the folder can be written to, once, and nothing is tried after", "while the folder stays read-only the waits grow to the longest"). A page file that keeps changing never brings up *Discard kept changes* ("a page file that keeps changing: never offered, however long").
  - **A binder whose folder is away** shows how many pages have kept changes, also after a restart, and the question that removes it says so (`app/test/kept_line_after_restart_test.dart`, "the line shows after a restart without the folder, and goes when the text has landed", "removing the binder says that its changes are kept, and Cancel keeps it").
- **Rationale:** steady typing put off every save, a title was lost on quitting, and a save cut short left the only copy of an edit in a file nobody saw.
- **Alternatives considered:** adding an unfinished save to its page by itself (it can bring back discarded text or a deleted page).

## 0350 — A note's editing session is one page undo step
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02). Extends 0204.
- **Decision:**
  - **One step per session.** What was typed in a note between entering and leaving it is undone and redone from the page as one step (`packages/boxes/note/test/note_page_undo_test.dart`, "an edit made in a note that was left is undone and redone from the page", "two notes edited in turn are undone in turn"). A session that ends as it began leaves none ("typing and undoing all of it leaves no step").
  - **An emptied note** that goes when it is left can be brought back ("Ctrl+Z until the note is gone, then Ctrl+Y brings its text back").
  - **Never over a change from outside** (0204): "an outside change during a session: both stay, and undo takes neither back", "an outside change after a session: undo is refused with a message".
  - **The Undo and Redo commands** use the steps of the editor the user is in, then the page's (Box API 0.33: `EditorHistorySlot`, `recordContentStep(undone:)`; `packages/noted_canvas/test/editor_history_test.dart`, "the Undo and Redo commands use the attached history before the page").
  - **Encrypted boxes record no page step** (invariant 3; `packages/boxes/encrypted/test/encrypted_module_test.dart`, "an editing session is never a page undo step: the page history holds nothing of it"), and a lock takes the editor's own steps from the toolbar at once ("a lock takes the editor history from the toolbar at once").
  - **AI boxes:** undo puts back the text with its AI marks (`packages/boxes/ai/test/ai_undo_test.dart`, "undo from the page puts back the text, its AI mark, and keeps the owner").
- **Rationale:** text typed in a note could not be undone once the note was left, and the Undo button removed a new note while it was being typed in.
- **Alternatives considered:** none recorded.

## 0351 — Keyboard, focus and caret: opening and adding boxes with keys, and the page follows the caret
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02). Tool letters: 0068.
- **Decision:**
  - **Enter on a selected box opens it** (`app/test/keyboard_box_test.dart`, "Enter on the strip of a note opens it with the caret at its end"). A locked encrypted box is only selected (`packages/boxes/encrypted/test/keyboard_open_test.dart`, "Enter only selects a locked box, with and without its key at hand").
  - **Edit > Insert** has Note and the toolbar's box commands, and opens what it adds (`keyboard_box_test.dart`, "Edit › Insert has Note and the box commands of the toolbar", "a note added with keys only is open for typing, clear of the others"; Box API 0.33: `insertNote`). If the user has started typing elsewhere meanwhile, the keyboard stays there (`app/test/insert_waiting_keyboard_test.dart`, "$command: another note typed in while it waits keeps the keyboard"). A box that a steward or sync adds never takes it (`app/test/insert_keyboard_test.dart`, "a box a steward or a sync inserts takes no keyboard").
  - **New boxes** go beside each other in view, not on top of each other (`packages/noted_canvas/test/new_box_place_test.dart`, "boxes inserted one after another lie beside each other, each in view").
  - **Focus view** gives a note the caret, except on a read-only page (`keyboard_box_test.dart`, "F11 on a selected note puts the caret in it, and Escape leads back out", "Focus view on a read-only page opens no editor").
  - **Tab** never stops on the menu bar; F10 enters it (`app/test/menu_bar_tab_stop_test.dart`, "${back ? 'Shift+Tab' : 'Tab'} goes round the window and never stops on the menu bar", "F10 still enters the bar, and Escape leads back to the page").
  - **The page follows the caret** as the user types or moves it, just enough (Box API 0.33: `showArea`; `packages/boxes/note/test/note_page_follow_test.dart`, "the page follows what is typed past the bottom, at zoom $zoom", "a caret key brings the caret in, just enough"). A click, a pan or a change from outside moves nothing ("a click, Select all and a ticked box move nothing", "nothing moves while the user pans", "a change from outside moves nothing").
  - **Deleting a selection** in a note leaves the caret in a line of text (`packages/boxes/note/test/note_delete_selection_test.dart`, "Delete $what: the caret is in a line, and typing goes there").
- **Rationale:** typed text went to the wrong place or nowhere, and boxes couldn't be added or opened without a mouse.
- **Alternatives considered:** none recorded.

## 0352 — What remembers the keyboard's place holds no box's editor
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02). Applies invariant 3.
- **Decision:** what remembers where the keyboard was on a page refers to it weakly. Once a box is locked or deleted, or its page is left, nothing there holds its editor, also while the window is hidden or inactive, or a dialog or context menu is open (`packages/boxes/encrypted/test/focus_released_test.dart`, "nothing keeps the note when $name while $away").
- **Rationale:** a remembered focus node keeps the whole editor, with its plaintext, in memory.
- **Alternatives considered:** none recorded.
- **Limits:** with a screen reader, or another accessibility tool that turns Flutter's semantics on, a dialog open over the page holds the editor and its text after the box locks or is deleted, until the dialog closes. The holder is Flutter's semantics tree. Measured in widget tests, not in the running app; not fixed, and not covered by a test.

## 0353 — Paste and clipboard: what is pasted, when Noted's own copy is used, and what a cut may delete
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02). Extends 0250 and 0346.
- **Decision:** tests are in `packages/boxes/note/test/note_copy_paste_test.dart` unless another file is named.
  - **From another program,** a note takes the HTML's blocks, as one undo step ("$name: a clipboard with only HTML pastes its blocks, one Undo takes them back"). HTML with less text than the plain text is not used ("HTML with less text than the plain text is not used"). Tab-separated cells become a table ("become a table, one Undo takes it back, Ctrl+Shift+V keeps the lines"). A picture of copied cells doesn't replace them ("a picture of copied cells beside them is not pasted instead of them"). Nothing in the HTML is fetched ("nothing in the HTML is fetched"). Ctrl+Shift+V pastes the text alone ("Ctrl+Shift+V pastes the text alone").
  - **Noted's own copy** (blocks, links, formulas) is used only while the clipboard still holds it. The same text copied by another program is that program's copy, except as under Limits ("with its link", "as plain text"). This is told by the clipboard's change number; only Linux and the browser have none (`app/test/clipboard_files_test.dart`, "only Linux and a browser have no number of the last clipboard change"). There the HTML decides, and with neither number nor HTML Noted's copy is pasted (`note_copy_paste_test.dart`, "where the clipboard has no number, by its HTML", "and without a number or HTML the copy of the note is pasted").
  - **A cut deletes only what the clipboard has.**
    - Text alone goes once the clipboard has it ("text alone goes, also when the clipboard has no number after the write (guard)").
    - Text with a picture, equation, link, table or divider goes only when the clipboard is known to hold Noted's copy; otherwise all of it stays ("text with an image goes, and a paste has both, ${hasNumber ? 'while another program owns the clipboard' : 'where the clipboard has no number'}", "text with $what stays when the clipboard $why after the write", "text with an image stays when the clipboard's text can't be read back").
    - A Sheet cut with formulas follows the same rule and says so (`packages/boxes/sheet/test/sheet_move_test.dart`, "leaves a formula, and says so ($how)", "clears what the text has whole (guard)").
  - **An encrypted note keeps no copy of its own** (`packages/boxes/encrypted/test/copy_not_kept_test.dart`, "Ctrl+${key.keyLabel} in an encrypted note keeps nothing, also after it locks").
- **Rationale:** a paste could bring Noted's older copy in place of what another program copied, and a cut could delete a picture or formula that was on no clipboard.
- **Alternatives considered:** comparing the text alone (another program's copy of the same words passes for Noted's); refusing every such cut when no change number can be read (refused cuts whose copy was on the clipboard).
- **Limits:** another program's copy of the same words pastes Noted's older one in two cases; one Undo takes it back, and Ctrl+Shift+V gives the text:
  - there is no change number, and the other copy has no HTML ("and without a number or HTML the copy of the note is pasted") or its HTML can't be read ("without a number, and with HTML that can't be read, Noted's older link is pasted: one Undo takes it back, and a paste as plain text gives the text");
  - it came without readable HTML in the moment between Noted's copy and the reading of the number ("copied without HTML before the number of the first copy was read, Noted's older link is pasted: one Undo takes it back, and a paste as plain text gives the text").

## 0354 — Noted opens with the page last open
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-30-02)
- **Decision:** the id of the page last open is kept in `settings.json` (`lastPage`), and that page opens at the next start (`app/test/last_page_test.dart`, "the page last open is open again").
  - If its binder is away, another existing page opens and no empty one is made; it opens again once the binder is back ("its binder is away: another page there is, no empty one, and it is open again once the binder is back"). A page that is gone or damaged gives the first page ("a page that is gone, or whose file is damaged, gives the first page").
  - A start writes no settings ("a start writes no settings, and settings that could not be read are never written over").
- **Rationale:** each start opened the first page, or made an empty one while a binder was away.
- **Alternatives considered:** none recorded.

## 0355 — What waits for a binder while its folder is away or renamed
- **Date:** 2026-12-31
- **Status:** Active (the build team: the PM, built in run 2026-12-31-01)
- **Decision:**
  - A typed page title is held while its folder is away or its page can't be written, and given when it can be (`binder_folder_follow_test.dart`, "it is given to it when the folder is back, and goes with the binder when that is removed, which asks first"; "given to a page that can be saved nowhere it stays saved", same file). Removing the binder asks first (the first of these).
  - Held titles are saved on this device, in `binders.json` `heldTitles`, and come back after a restart (same file, "it comes back after a restart and is given when the folder is back"), as does a title still in its field when the app hides (`typed_names_on_exit_test.dart`, "a page title being typed is saved on this device when the app hides while its folder is away, and comes back after a restart"). Closing Noted asks only when they could not be saved (`binder_folder_follow_test.dart`, "closing Noted asks only when it could not be saved on this device, naming each title").
  - A page renamed elsewhere meanwhile keeps that title (same file, "it comes back after a restart and leaves the page the newer title it got meanwhile"). A page deleted elsewhere is said once; its title is used if the page comes back (same file, "once its page is deleted on another device it is said once, and the rename and a .zip go through").
  - A held title stops a `.zip` of its binder (same file, "until it is given, its binder has unsaved edits: a .zip of it is refused, and no other binder has them") but not a folder rename (same file, "while its page is there and not read it stops a .zip but no rename, which keeps it").
  - Edits recovery keeps for a renamed folder go with the binder to its new folder (same file, "edits kept for pages that are in the folder it is in now go with it, and land there once"), never into a copy of it (same file, "an edit kept while the only other folder is a copy that was there before: it is not put into the copy"), also after a restart, the copies seen being kept in `binders.json` `keptCopies` (same file, "an edit kept while the only other folder is a known copy: not put into the copy after a restart either"). With no usable record they wait ("no record, or one that can't be read: the edit waits, also for a folder that was only renamed", same file).
  - While something waits for a binder whose own folder is missing, opening any folder that holds it, a copy too, asks, then lists the binder there with what waits (same file, "the user opens the copy that is all there is: asked, then the edit and a cover change go in").
  - A cover change that waited lands in the renamed folder (same file, "a cover change that waited for the folder lands in the new one").
  - Waiting cover changes are kept in memory only. Closing Noted asks about each one it still can't write; if Noted is killed they are lost.
  - A binder arriving in a folder recovery keeps edits for isn't listed by itself (`binder_kept_hold_test.dart`, "an arriving binder in a folder edits are kept for is not listed, in this session and after a restart"). A row offers "Open it…", which puts the edits back into it (same file, "Open it: asks and says the edits go back into it, and does as Open binder"), and "Discard kept edits…" (same file, "Discard: asks, deletes what was there when it asked and nothing else, and the binder is listed").
- **Rationale:** what the user typed or the app kept for a binder must reach that binder, not a copy of it or another binder in its old folder, and must not be dropped silently.
- **Alternatives considered:** none recorded.

## 0356 — The Mac builds have their own workflow
- **Date:** 2027-01-01
- **Status:** Active (the build team, lanes `tooling` and `tooling-2`); amends 0093, 0129 and 0134
- **Decision:**
  - `mac-builds.yml` builds the macOS app on every push and pull request, and the unsigned `.ipa` on pushes to `main`; started by hand it builds both. `ci.yml` holds analyze, the tests and the Windows and Android builds. A run of `ci.yml` by hand also starts the Mac builds (`.github/scripts/test/ci_base_test.dart`, "one job of ci.yml calls mac-builds.yml", "the call of mac-builds.yml is for manual runs only").
  - `retry-cancelled-mac.yml` starts a cancelled Mac job again only when GitHub's own annotation says that no runner took it (`.github/scripts/test/retry_cancelled_mac_test.sh`). GitHub runs it only from `main`.
  - A merge may rest on a CI that succeeded except for Mac jobs that got no runner. A release needs a green Mac build of the same commit; the release workflow reads CI runs only, so whoever starts it looks at the Mac run.
- **Rationale:** a missing Mac runner made the whole of CI look red and hid whether the tests had passed.
- **Alternatives considered:** keeping the Mac jobs in `ci.yml` as jobs that may fail (a real Mac failure would then be hidden too).

## 0357 — Golden pictures: one shared rule with local limits
- **Date:** 2027-01-01
- **Status:** Active (the build team, lanes `tooling` and `tooling-2`); adds to 0282, whose 0.5 % stays in force
- **Decision:**
  - The rule for golden pictures that packages share is in `packages/noted_canvas/test/support/goldens.dart`: at most 0.5 % of the pixels may differ, at most 30 pixels may be lost in any 16 px square, and at most 40 in one connected group. A pixel is lost when its colour isn't near it in the other picture. Today the code package uses it. The app and the drawing, note, plan and sheet packages still have comparators of their own, with a share of the whole picture only; taking the shared rule is left for later.
  - With the shared rule a lost mark of about 8 px fails where it is, however large the picture (`packages/noted_canvas/test/goldens_test.dart`, "lost pixels in one square, though apart", "a connected line", "the share of the picture, with lost pixels spread thin", "a wide picture catches the 8 px pin"), and text rasterised a little differently passes (same file, "glyphs rasterised a fraction of a pixel aside pass").
  - **Limit:** a shift of 1 px, a mark of 5 px, a thin line of 40 px and a changed character or two in small text are not seen. So exact words, values and positions are tested with finders, not with pictures.
- **Rationale:** a share of the whole picture lets a small mark disappear from a large one, and a stricter share fails on another machine's text.
- **Alternatives considered:** none recorded.

## 0358 — One check per operation over several files
- **Date:** 2027-01-01
- **Status:** Active (the build team, lane `folder-access`); extends 0189, 0190 and 0196; amends 0172's notices
- **Decision:**
  - An operation over several files takes its coordination check once and hands it to every step, rollback and clean-up (`app/test/operation_check_source_test.dart`, "an operation of the notebook takes one check and hands it to every step"). It takes it with its write gate, before its first step.
  - When the check no longer holds, the rest is busy: nothing more is moved or deleted, and what is unfinished is kept and said. A retry is a new operation (`app/test/operation_check_every_step_test.dart`, "by copy, the last attachment fails"; `app/test/operation_check_every_step_copies_test.dart`, "delete a template").
  - Attachments of a copied page are removed only once that page is known to be gone (`operation_check_every_step_test.dart`, "Delete the original").
  - A conflict copy merged into a page that isn't open is deleted only under the merge's check (`operation_check_every_step_copies_test.dart`, "a conflict copy is merged"). The page on screen is saved by its own save, with a check of its own; the cited test has the other page open, so it does not show that part.
- **Rationale:** access to a folder can be lost and given again between two steps. With a check per step, the second half of an operation could run on a folder that changed in between.
- **Alternatives considered:** none recorded.

## 0359 — Professional Studio colours and quiet box depth
- **Date:** 2026-12-31
- **Status:** Active (the maintainer, 2026-12-31); amends 0071 and 0167 (colour values), 0073 (an idle box had no shadow), 0170 (the values of `outline-control`; the menu bar's height) and 0181 (what the bars stand on)
- **Decision:**
  - Both themes take the approved values, which are in `docs/design/tokens.json` (`packages/noted_canvas/test/design_tokens_test.dart`, "design_tokens.g.dart is up to date with docs/design/tokens.json"). Every colour pair keeps its contrast (`packages/noted_canvas/test/token_contrast_test.dart`, the tests named VIS-01).
  - An idle framed box has the shadow `0 3px 6px` (8 % in light, 30 % in dark), and a selected one its ring painted over it (`packages/noted_canvas/test/box_frame_test.dart`, "the ring is its token's colour all round, not darkened by the shadow"). Drawings, pictures and Focus view have none (same file, "a frameless box has no shadow, idle or selected", "Focus view shows the box without a shadow").
  - Exports are drawn in a light paper theme: the page, boxes, menus and buttons are white, and the fills that show structure stay (`app/test/export_paper_test.dart`, "an export's picture has no box frame or shadow"; `design_tokens_test.dart`, "the paper theme is the light one with its main grounds white and its secondary fills kept").
  - The title bar and the menu bar stand on `bg-app`. The menu bar's height is a minimum and grows with the text.
  - Stored ink, binder colours and content don't change.
- **Rationale:** overlapping boxes are told apart; the values are fitted to the approved pictures.
- **Alternatives considered:** edges only; the binder's colour in the box header; a shadow of 0, 1 or 2 px at 10 % and 18 %.

## 0360 — The Windows installer
- **Date:** 2026-12-31
- **Status:** Active (scope by the maintainer, 2026-12-30; details by the build team, lane `release`)
- **Decision:**
  - Noted installs per user, without administrator rights (`app/scripts/test/installer.runner.ps1`, "1 fresh install (the shipped installer)").
  - On an upgrade the program folder is moved aside whole, and moved back on any failure (same file, rows 8 and 9, "the old version is back"). The user's own files in it are kept ("7 the user's files in the installed folder survive an upgrade and an uninstall", "7b a user file whose name the new version takes is kept beside it").
  - Setup never closes Noted: it refuses while Noted runs ("3 refuses while the app runs"). It never touches notes, settings, the AI server's copy or older unzipped copies.
- **Rationale:** a stopped or failed setup must leave a Noted that opens, and a file the user put there isn't the installer's to delete.
- **Alternatives considered:** none recorded.

## 0361 — Test releases
- **Date:** 2026-12-31
- **Status:** Active (scope by the maintainer, 2026-12-30; details by the build team, lane `release`)
- **Decision:** `release.yml` is started by hand for a commit whose CI is green (`.github/scripts/test/release_check_test.sh`, "no CI run", "a cancelled test job"). It is a dry run by default. It makes a release only from `main` (same file, "not on main"), as a draft unless publishing is ticked. A build number is used once and only rises (same file, "the same build of another version", "a higher build released").
- **Rationale:** an installed copy takes the highest build it is offered, so a number that is used again or goes back would leave copies behind.
- **Alternatives considered:** none recorded.

## 0362 — Signed updates
- **Date:** 2026-12-31
- **Status:** Active (scope by the maintainer, 2026-12-30; details by the build team, lane `release`)
- **Decision:**
  - An installed copy takes only a higher build whose update file is signed (Ed25519) with one of two keys compiled into it (`app/test/update/update_file_test.dart`, "a file signed with the key in use is accepted, with its fields", "the spare key is accepted", "another key, and a signature over the file without its prefix, are refused", "an equal, older or lower version is refused"). The setup must have the size and hash that file names (`app/test/update/update_feed_test.dart`, "the setup is downloaded with its exact size and hash").
  - The key in use is a secret that only a run from `main` can use; the spare is kept outside GitHub. A file changed on a release, without the key, isn't installed.
  - **Limit:** a newer version that is held back can't be detected.
- **Rationale:** the place the files are downloaded from shouldn't be enough to make a copy install something.
- **Alternatives considered:** none recorded.

## 0363 — The Update button
- **Date:** 2026-12-31
- **Status:** Active (scope by the maintainer, 2026-12-30; details by the build team, lane `release`)
- **Decision:**
  - Nothing installs without the click. Noted then saves through its normal exit (`app/test/update/app_update_test.dart`, "the click saves, writes return.json, starts the setup and asks to close").
  - Anything unsaved stops the update, an older kept edit included (same file, "something unsaved stops it before anything is started"; `app/test/update/update_exit_test.dart`, "a save that fails is not saved, also once the edits are kept in recovery").
  - The old version stays until the new one has started once (`app/scripts/test/installer.runner.ps1`, "U13 the old version stays until the trial file is gone"), and comes back if it doesn't start (same file, "U12 a new version that doesn't start: the old one is back and opens").
- **Rationale:** an update must cost neither an edit nor a working Noted.
- **Alternatives considered:** none recorded.

## 0364 — One Noted per PC
- **Date:** 2026-12-31
- **Status:** Active (scope by the maintainer, 2026-12-30; details by the build team, lane `release`)
- **Decision:**
  - Only after a click (`app/test/update/old_copies_ui_test.dart`, "the band asks, Show lists copies and what opens them, and closing answers it"), shortcuts and page files are pointed at the installed copy, and Noted's own files leave the older copies under `Noted-app` (`app/scripts/test/old-copies.tests.ps1`, "finds them on the Desktop, in the Start menu, Startup and the taskbar, and moves them", "removes a whole copy of a package").
  - A running copy, a copy with a link in it and one an AI client has registered stay (same file, "leaves the whole copy when it has a link in it, and does not follow it" and the tests beside it).
  - An update refreshes an installed AI server and never installs one (same file, "makes no folder when asked to upgrade a server that was never installed").
- **Rationale:** an old copy opened by an old shortcut reads newer pages with an older Noted.
- **Alternatives considered:** none recorded.

## 0365 — An older Noted says so to the holder of a code
- **Date:** 2026-12-31
- **Status:** Active (the build team, lane `release`)
- **Decision:**
  - The MCP server answers "This Noted is older than the binder. Update Noted." only to the holder of a key that matches a stored, unrevoked, unexpired record: when something in the record is newer than this build reads, or when an app with fewer features refuses a code the server takes (`packages/noted_mcp/test/older_than_binder_test.dart`, "a newer record the app refuses: the key holder is told to update, others are not", "an older app refuses a code this server reads: told to update").
  - Everyone else is answered as before (same file, "an older app refuses a revoked or expired code: the bad-code answer").
- **Rationale:** the answer for a wrong code sent the holder of a good one looking for a mistake in the code, and a different answer for a wrong code would tell a guesser something.
- **Alternatives considered:** none recorded.

## 0366 — Tooltips and menus in the accessibility tree
- **Date:** 2027-01-01
- **Status:** Active (the build team, lane `app-stops`)
- **Decision:** every control with a tooltip owns one semantics node (`app/test/tooltip_source_test.dart`, "every tooltip of the app and its boxes has a node of its own"; `app/test/tooltip_ax_tree_test.dart`, "every tooltip of the window is taken"), and no tooltip or menu stays above the open drawer that hides its control (`app/test/drawer_ax_tree_test.dart`, "a tooltip that shows when the drawer opens goes", "the drawer opened by a command while a menu is open closes the menu").
- **Rationale:** on Windows a tooltip shown without a node of its own made the engine refuse the accessibility update, and a screen reader reading the old tree then stopped the app.
- **Alternatives considered:** none recorded.

## 0367 — Closing the window goes through Dart
- **Date:** 2027-01-01
- **Status:** Active (the build team, lane `app-stops`)
- **Decision:**
  - The Windows runner never closes the window itself: it hands the close to Dart (`app/test/close_request_test.dart`, "a close handed over by the runner is an exit request the app answers", "the Windows runner hands WM_CLOSE over before the engine sees it"; `app/test/window_channel_test.dart`, "takeClose asks the runner for the close and is called for each one").
  - A second request while one is being answered is cancelled and runs nothing (`app/test/exit_requests_test.dart`, "a second request while one is answered is cancelled and runs nothing").
  - **Limit:** the native half has no automated test.
- **Rationale:** a window that closes before the app has answered loses what it was still saving.
- **Alternatives considered:** none recorded.

## 0368 — Encrypted boxes: the pen is refused, and a passphrase change ends Undo of the content
- **Date:** 2026-12-30
- **Status:** Active (the maintainer, 2026-12-30; details by the build team: the PM, run 2027-01-01-01). Amends 0009 and 0024.
- **Decision:**
  - **Ink that starts in an unlocked encrypted box is refused**, with a notice that offers Lock, whether or not the box was clicked into (`app/test/encrypted_ink_test.dart`, "${kind.name}: a stroke in ${touched ? 'the box clicked into' : 'an unlocked box nobody touched'} draws nothing, and says so once"). Ink that starts outside and crosses the box, and ink over a locked box, stay ordinary ink ("drawn as before: a crossing stroke, and any stroke over a locked box"). The eraser works ("the eraser still erases over the box"). A note or a locked box that lies over the unlocked one takes the ink as before ("a drawing over the box is looked through, a note or a locked box over it is not").
  - A box sealed by a sync while its text is still on the screen refuses ink until it locks ("sealed by a sync with its text still on the screen: refused until it locks").
  - **A passphrase change ends Undo and Redo of the box's content**, the editor's own included, also when it arrives by sync (`packages/boxes/encrypted/test/stale_box_test.dart`, "the editor's own Undo and Redo end with it; the text, the caret and the next steps don't"). A notice says so ("only the editor had ${undone ? 'a Redo' : 'an Undo'}: the change says so"). Moving, sizing, adding and deleting the box stay undoable (`packages/noted_core/test/page_history_outside_test.dart`, "the content steps of that box go; its adding, its moves and other boxes' steps stay").
  - A copy that Place both made stays, without an Undo (`packages/boxes/encrypted/test/stale_box_test.dart`, "Place both before it: its step goes, and the copy stays under its own passphrase with no Undo").
  - **Limits:** undoing the box's own adding takes text that came by sync along; Redo brings it back. When a passphrase change came by sync and only page steps of the content existed, no notice comes then; Undo says "Not undone: this was changed elsewhere since." and changes nothing.
  - Box API 0.35 has `BoxModule.privateEditor` and `commitEndingContentHistory`.
- **Rationale:** ink over an unlocked box was saved readable, beside text that is encrypted; an undo step could bring the old passphrase back.
- **Alternatives considered:** encrypting the ink with the box (a format change, for later); refusing only in a box that was clicked into (the same ink, in the same place, would be readable or not by chance).

## 0369 — Kept edits, moved pages and deleted pages stay where they belong
- **Date:** 2026-12-30
- **Status:** Active (the maintainer, 2026-12-30; details by the build team: the PM, run 2027-01-01-01). Amends 0137, 0149, 0184, 0216, 0223 and 0227.
- **Decision:**
  - **Kept on this device, never synced:** a mark that a kept edit landed (0226), the binder a kept edit is of, and the moves Noted made. All three are optional fields; an entry without the binder is used as before (`app/test/kept_entry_binder_test.dart`, "an entry without the key is used as before").
  - **Kept edits stay with their binder** (amends 0184). Another binder in the same folder gets none of them, also after a restart ("removed, then after a restart the other binder is opened: it gets nothing, and its own gets the box"). Use this binder still saves them there ("Use this binder gives it what was kept, also when that is saved only after a restart"). Discarding one binder's kept edits leaves another's (`app/test/kept_owner_test.dart`, "both binders are removed, and a copy of the page is listed elsewhere: discarding the edits of the one leaves the other's${restarted ? ', also after a restart' : ''}"). Code that reads kept edits asks for the owner in one place (`app/test/kept_owner_source_test.dart`).
  - **Kept edits of different bases stay apart** (amends 0137 and 0227). When a page changes folder, its kept edit is combined with one already there only when both have the same base, or that one was made over the incoming page; otherwise both stay and are saved in the order they were made (`app/test/newer_entry_lost_test.dart`, "re-keyed, and the base of the newer one holds more than the older one: nothing it left alone is lost").
  - **A page that Noted moved is the one shown after a restart** (amends 0137, 0149 and 0223; `app/test/moved_copy_restart_test.dart`, "edits after a copy-path move are shown after a restart (binder: $binder)"), also when it was moved more than once or its binder's folder was renamed ("a page $how, its originals left behind, is shown from where it is after a restart"). `binders.json` holds the moves in `movedPages`, with earlier folders in `also`, for the last 1,000 pages (the cap has no test). A file the user chose is still not kept over a restart; until Noted closes it stays the page's file, also when another binder's folder comes back (`app/test/chosen_file_binder_back_test.dart`, "the original chosen $how stays the page when the binder $binder comes back", "the choice ends when Noted closes").
  - **Undo of a deleted page survives its folder going away** (amends 0216): neither a folder check nor removing the binder ends it, and it works when the place is back (`app/test/delete_undo_offered_test.dart`, "a binder, $when", "the binder is removed from Noted while Undo is offered: it says so, and works once it is added again"). Until the Deleted bar closes, another file with the page's id stays a duplicate and doesn't become the page.
  - **Limits:** if Noted ends after a save that took over 3 s, while recovery's folder hangs, the next start can show older text and a deleted box; the newer text is kept as a conflict (`app/test/start_list_failed_test.dart`). A binder folder renamed in the instant a saved edit's copy is being deleted isn't followed: the binder is missing until it is removed and the folder opened; no edit is lost (read from the code, no test).
- **Rationale:** each of these lost text, or saved it in the wrong place, in a test.
- **Alternatives considered:** asking at every start which binder kept edits are of (the device knows it); keeping a user's choice of file over a restart (not asked for).

## 0370 — Undo of an eraser drag when the drawing changed elsewhere
- **Date:** 2026-12-30
- **Status:** Active (the maintainer, 2026-12-30; details by the build team: the PM, run 2027-01-01-01). Amends 0204 ("Late steps" and its first known limit).
- **Decision:**
  - Undo gives back the strokes that only this window erased. A stroke the other device erased too stays erased, and the other device's change stays (`packages/boxes/drawing/test/drawing_eraser_both_devices_test.dart`, "of several strokes, those they did not erase come back").
  - A drawing emptied by the drag and changed elsewhere isn't deleted (`packages/boxes/drawing/test/drawing_outside_undo_test.dart`, "a box emptied after a merge into it stays, and Undo gives back every stroke").
  - A stroke for which Noted can't know who erased it stays erased, with 0204's notice (`packages/boxes/drawing/test/drawing_eraser_both_devices_test.dart`, "taken whole without S: it may be erased there, so Undo is refused"). A change that arrives after the drag and before Undo is refused as before.
  - **Limit:** saved during the drag, the box's layout changed here, and the same strokes erased elsewhere without that save: Undo brings them back. Erased again, they stay gone (`app/test/eraser_undo_test.dart`, "saved during the drag, the layout changed here, and the same stroke erased elsewhere: erased again, it stays gone").
- **Rationale:** 0204 refused the whole Undo, and the erased ink was lost.
- **Alternatives considered:** giving every erased stroke back (it reverses the other device's erase).

## 0371 — What happens to typed text, files and answers that don't arrive
- **Date:** 2027-01-01
- **Status:** Active (the build team: the PM chat and the PM, lane `data-safety`, merged in run 2027-01-01-01). Extends 0137 and 0349; amends 0051, 0098, 0131, 0134, 0165, 0166, 0210, 0252 and 0299.
- **Decision:**
  - **A version that arrives while someone types:** what is typed is committed first. If both changed the same text, the typed text is in the box and the newer version is its conflict (`packages/noted_canvas/test/editor_commit_test.dart`, "only the draft that collides is written; the others stay open"). A box deleted elsewhere comes back with the text (`packages/boxes/note/test/note_stale_commit_test.dart`, "typed in the frame after another device deleted the box: it is kept"). Exception: a newer version that is sealed stays, and the typed text is its conflict (`packages/noted_canvas/test/commit_over_replacement_test.dart`, "a replacement that is sealed stays as certified, with the edit recorded once ($data)"). The same holds for alt text (amends 0299).
  - **A save that hangs:** after 3 s its edits are kept in recovery, and later ones as they would be saved (`app/test/slow_save_test.dart`, "its edits are kept after 3 seconds, and later ones as they would be saved"). When it lands, nothing stays kept ("a save that returns late from the ${stop.name}: the edits land once, and nothing stays kept").
  - **A save whose answer was lost:** when both sides changed the title, or a box's position, width or order, theirs stays, and Noted says so once (`app/test/publish_answer_sites_test.dart`, "unknown again, $name: title, places and order are theirs, told once with both titles"). Box contents keep both (no test cited).
  - **A binder change that can't be confirmed** is called "may have been saved", never not saved (`app/test/binder_writes_test.dart`, "a setting published in doubt is told as \"may have been saved\", never as not saved").
  - **Embedded files:** a file is dropped from a page for a folder's file only after that one was read in full (`app/test/attachment_source_test.dart`, "other bytes of the same length and time after the last hash (run diff 2026-12-21 R-2)"). A kept edit with the last copy stays (`app/test/locked_read_test.dart`, "a slow look at a page that loses the file meanwhile: the entry with the last copy stays").
  - **A box this device can't read** makes no new kept copy when sync changes it ("newer versions of a box that arrive by sync leave no copies").
  - **Keep the other version** of an encrypted box is refused when that version is damaged, and both stay (`packages/boxes/encrypted/test/stale_box_test.dart`, "Keep the other version, its body damaged, with $how: both versions stay (area R-3)").
  - **Typing after an undo ends Redo** of that text (`packages/boxes/note/test/note_stale_commit_test.dart`, "typing after the undo ends Redo: what is typed stays").
  - Box API 0.34 has `BoxCodec.attachments` and `embedAttachment`.
- **Rationale:** each case lost text, a file or another device's change without a word.
- **Alternatives considered:** a longest autosave wait of 3 s (the lane's proposal; 0349's 5 s is what is built).

## 0372 — A page above that is missing or can't be read counts as Guarded
- **Date:** 2027-01-02
- **Status:** Active (the build team: the PM, lane `ai-gaps`, batch 2). Extends 0109 to a page that loses its file while Noted runs.
- **Decision:** when the file of a page above is gone or can't be read, that page counts as Guarded for AI access, so the pages under it do too. That ends only when its own file's header is the one in use: not while the file's version can't be merged into the open page (`app/test/parent_gone_test.dart`, "a file that can't be merged into the open page"). A page on screen over a file that was never there counts as Guarded as well ("over a file that was never there").
- **Rationale:** the last header read may have said Open while the file that is there now, or was there last, says Guarded.
- **Alternatives considered:** keeping the last header read until the file is back.

## 0373 — A folder scan never undoes a newer check
- **Date:** 2027-01-02
- **Status:** Active (the build team: the PM, lane `ai-gaps`, batch 2). Extends 0372.
- **Decision:** a scan that is listed after a newer check of the same file doesn't undo what that check found (`app/test/parent_gone_test.dart`, "a scan of the binder that lands after a newer check of a file Guarded"). Of two scans of one folder, only the one begun last can let a page go from being Guarded under 0372 ("the first is listed after a newer check, the second has begun", "no check between, the second counts: guarded after open, the first listed last", "no check between, the second counts: open after guarded").
- **Rationale:** a scan reads files first and is listed later. What it read can be older than what Noted knows.
- **Alternatives considered:** none recorded.

## 0374 — Filing receipts are kept beside the access log while it is shortened
- **Date:** 2027-01-02
- **Status:** Active (the build team: the PM, lane `ai-gaps`, batch 2). Extends 0339.
- **Decision:** before Noted shortens the access log it writes the receipts that count to a file beside it, and deletes that file afterwards. Stopped at the tested points of the overwrite, each receipt still reads as it was (`app/test/access_log_trim_test.dart`, "stopped anywhere of the overwrite, every receipt that counts is still read as it was (lines of one length)"). When that file is needed and can't be written, the log isn't shortened ("no copy can be written: no trim"). In one file the last row of an entry counts, also when the clock was set back (the same test with "the clock set back"); between the two files, the time (`packages/noted_core/test/inbox_receipt_log_test.dart`, "between the files the newer by its time counts").
- **Rationale:** a lost receipt lets the same entry be filed twice.
- **Alternatives considered:** going by the time everywhere; a clock set back would bring an older state back.
- **Known limit:** a shortening that is cut off can still lose a row that isn't a filing receipt.

## 0375 — Disconnect all finds the Readers that setup made by a mark
- **Date:** 2027-01-02
- **Status:** Active (the build team: the PM, lane `ai-gaps`, batch 2). Extends 0338.
- **Decision:** a Reader code that the setup of a local AI app makes is marked in this device's saved codes. *Disconnect all* and the next save in the dialog go by the mark, so they also revoke a Reader whose saved name was removed and whose label was changed (`app/test/local_ai_service_test.dart`, "Disconnect all revokes a Reader whose saved name was removed and whose label was changed", "the next save revokes a Reader whose saved name was removed and whose label was changed"). A Reader of an earlier Noted has no mark: without a saved name it isn't revoked, and *Disconnect all* names it, if it is a binder's, hasn't expired and still has the label setup gave it ("a Reader of an earlier Noted without a saved name is kept and named by Disconnect all, not by a save").
- **Rationale:** names and labels can be changed in the settings. A Reader found by them could stay after *Disconnect all*.
- **Alternatives considered:** going by the saved name or the label.

## 0376 — `describe_code` knows an Organize code
- **Date:** 2027-01-02
- **Status:** Active (the build team: the PM, lane `ai-gaps`, batch 2). Extends 0110.
- **Decision:** while Noted runs, `describe_code` answers an approved Organize code with its binder and the role `organize`. A code that isn't approved yet, is wrong or is revoked reads as no code (`app/test/steward_app_test.dart`, "describe_code tells an approved Organize code as what it is, and any other as no code"). An expired one is told that it expired, approved or not ("an expired Organize code given directly is told it expired, approved or not; any other stays no code").
- **Rationale:** it was answered as no code, though the steward tools accept it.
- **Alternatives considered:** saying that a code waits for approval; that would tell whoever holds it that it exists.

## 0377 — The first public build is unsigned; what is signed later
- **Date:** 2027-01-02
- **Status:** Active (the maintainer, 2026-11-14 and 2026-12-30). Related: 0360 to 0363.
- **Decision:** the first public Windows build is unsigned, and its page says what Windows shows. The application to the SignPath Foundation goes out right after it; once it is granted, later Windows builds are signed. Noted goes to the Microsoft Store only if it takes off. macOS and Linux builds stay unsigned. Android builds will be signed with one permanent key, before the first Android tester; until then CI's are debug-signed (0129). `docs/testing/signing.md` lists what Windows signing still needs. Signed update files (0362) are separate. No test covers this entry.
- **Rationale:** the Foundation signs open-source projects for free, but only ones that are already released. An Android build with the permanent key can't be installed over a debug-signed one.
- **Alternatives considered:** none recorded.

## 0378 — The redesign is approved and in scope
- **Date:** 2027-01-02
- **Status:** Active (the maintainer, 2026-12-31 and 2027-01-01). Amends 0161: customizable toolbars leave its out-of-scope list. Amends 0097: toolbars the user arranges are no longer out of scope. Its first part is 0359.
- **Decision:** the redesign is in scope, as designed (`runs/designs/2026-12-31-redesign/` in the build repository): the colours and depth (0359), the left navigation, the inspector and AI Workspace, toolbars with named presets the user builds, the context menu, box headers, settings by scope, Drafting mode, and phone and tablet layouts. The rules for stability, security and data stay as they are. All of it is needed before the first public Windows build, except Drafting, the Curator's levels and rules, and phone and tablet; the first two stay off until they are whole. The steward's tools for the title and header colour of an existing box are needed for that build. Toolbars that run scripts stay out of scope. Each part gets its own entry when it is built; only 0359 is built. No test covers this entry.
- **Rationale:** the maintainer's sign-off of the redesign on 2026-12-31.
- **Alternatives considered:** none recorded.

## Open items
- **Apple build path:** resolved: CI builds the macOS app and an unsigned `.ipa` on GitHub's macOS runners (0093, 0134).
- **Equation block sourcing:** resolved (0048).
- **File format:** whether JSON Canvas extra fields are sufficient, and how faithfully appflowy_editor round-trips Markdown.
- **MCP:** the full tool and resource list. Linking an AI to a box: resolved (0108). Code checks and opted-in writes with Noted closed: resolved (0114–0117).
- **Cloud conflict copies:** OneDrive copies are merged (0053). Other in-scope providers must behave the same (0163); their naming is handled by 0171, except in template folders, which are not yet. *(Amended by 0171.)*
- **Per-AI overrides:** different rules for different AIs on the same page (deferred).
- **Drawing box image snapshots:** where a drawing box's image snapshot (0035) is stored in the page format (0041).

## Risks to test early
- Text editing while the canvas is zoomed (known Flutter selection issues under scale transforms).
- Nested scrolling vs. canvas panning:
  - Wheel over a special box scrolls the box.
  - Ctrl+wheel zooms.
  - One finger scrolls, two fingers pan.
- Page-level undo for box move, resize and delete.
- Performance with many editor instances on one page.
- Plugin support on each desktop platform.
- Install size and the non-native look.
- Ink anywhere vs. text selection and pan gestures.
- Stylus pressure and latency on each platform.
- Background sync limits on mobile.

## First prototypes, in order
1. Canvas, page tree, Box API, and plain note and editor boxes, on the Windows development machine. Covers typing on a crowded page, editing while zoomed, and box drag and resize.
2. Drawing box module with the tool-based input rules (0033), on the development machine using a mouse.
3. Pen and touch ink on a Windows pen tablet, an iPad and an Android phone. Pass condition: zero skipped or broken strokes on fast, long lines, including while a drawing box grows.
4. Microsoft sign-in for OneDrive sync on iPad and Android (system browser + PKCE).
5. One AI box through a local MCP server, tested under each page AI setting, with an encrypted box on the same page that appears only as a placeholder.
6. reMarkable (later phase).
