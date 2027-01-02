# Noted

Noted is an open-source, OneNote-style notebook built with Flutter (Dart) from one codebase for Windows, macOS, Linux, iOS/iPadOS and Android. Pages are freeform canvases, and everything on a page is a box.

## Source of truth

- **`docs/decisions.md` is the spec.** Read the entries relevant to a task before starting it.
- Active entries are binding. Superseded entries are history: don't reintroduce them.
- If a task conflicts with an active entry, stop and ask the maintainer. Don't work around the conflict.
- Items marked *unverified* must be checked against a primary source before you rely on them.

## Working rules

- **Don't change scope without the maintainer's sign-off.** Discuss first, then build what was agreed.
- Ask before:
  - adding a dependency (check its license against the rule below)
  - changing the page file format
  - changing the Box API
  - creating a new top-level directory or package
- Make small, focused commits with clear messages. Don't change the git author identity that's already configured.
- Before every commit, run `flutter analyze` and `flutter test` and fix what they report.
- Non-test Dart files stay at or under 1,500 lines, and no new field of `Notebook` gets a second writing method. `app/test/core_size_source_test.dart` enforces both; its lists only shrink.
- Never commit personal information: no real names other than the maintainer's handle, no email addresses, device serials, employer details or account identifiers.
- Build tooling and run history live in a separate private repository.

## Writing

Docs, READMEs, UI text and reports: say it once, in the fewest words that stay exact. No marketing, no restating, no explaining what the reader already knows. Describe only what is built; planned features go in the roadmap, not the README.

## "Curate" means updating `docs/decisions.md`

When the maintainer says **curate**, update `docs/decisions.md` and nothing else.
- Keep it factual, neutral and app-focused, with no personal context, opinions or discussion history.
- Append new entries in chronological order using the next number, each with: date, status, decision, rationale, and alternatives considered.
- The status says who decided: the maintainer, or the build team (the PM or the maintainer's PM chat). The maintainer reviews build-team entries monthly and keeps or supersedes them.
- Never delete an entry. Mark a replaced entry superseded and point it to the entry that replaces it.

## Licensing

- Noted is licensed under MPL-2.0. Put the MPL-2.0 header (Exhibit A) at the top of every new source file.
- Dependencies must be MIT, BSD, Apache-2.0 or MPL-2.0.
- Fonts may also be SIL OFL 1.1; ship the font's licence file with it.
- Never copy GPL or AGPL code, including code from the AppFlowy application. You may read it for reference only.

## Architecture invariants (never violate)

1. **Every box type goes through the Box API**, including the plain note box. Box types are modules that can be switched on or off, and the API is versioned.
2. **The core never parses, rewrites or drops data from box types it doesn't support.** That data passes through load, save, sync and encryption byte-for-byte. Unsupported boxes render from their saved read-only snapshot.
3. **Encrypted content exists as plaintext only in the on-screen editor state of an unlocked box.** Plaintext never reaches the page model, disk, autosave, undo history that persists past lock, search indexes, logs, crash reports, thumbnails or conflict copies.
4. **The MCP server is a separate executable with no key access and no decryption code.**
   - AI-facing output is built from saved data only, never the live screen. Encrypted content is never readable.
   - It may verify AI codes by hash (no keys, no decryption).
   - It writes only four things: (1) its own access log, append only; (2) an AI box's own data in a page file, within the Writer permission the box grants; (3) a steward's changes in its binder (creating, moving and editing pages and boxes), within the Organize permission the binder's steward settings grant; (4) a change request appended to a binder's queue file, or an entry appended to its inbox file `Inbox.md` (made with its header line alone when missing), within the connection's grant (0278, 0283, 0310, 0339). Writes (2), (3) and (4) happen only when Noted isn't running and the box (2) or binder (3, 4) allows writes while Noted is closed, except that the remote connector, or the local server under a local grant, may append an `Inbox.md` entry whether or not Noted runs: Noted doesn't write that file after making it, and the grant stands for the binder's permission. Every such write uses publish-if-unchanged; if another writer replaces a file during the write, its previous bytes are kept as a conflict copy beside it, and the server never deletes them. An `Inbox.md` write on OneDrive instead goes only over the version just read, or where there is no file, and makes no copy. It never reads or writes encrypted content, carries unsupported box data byte for byte (invariant 2), and never writes anything else.
   - The remote connector also writes its own private data folder, never inside a binder: connections, grants, hashes, receipts, its access log, its storage sign-in, and a copy of the binder files and pages it serves. It never writes that copy back.
   - While Noted is running, every write except that `Inbox.md` entry goes to the app over the local link, and the app decides and saves through its normal path.
5. **There is no developer-run backend.** All data stays on the user's devices and in their chosen storage.

## Current phase: Prototype 1, the AI phase

**In scope:**
- the canvas (zoom, bounded pan, Fit all, page backgrounds)
- the page tree (pages that become dividers once they have subpages)
- the Box API
- note boxes, using `appflowy_editor` (tables, formulas, equations), and drawing boxes
- image and file boxes, with their files in a folder beside the page or embedded in it
- links in notes (Ctrl+K)
- binders without passwords
- templates
- file-based sync with per-box conflicts (every in-scope cloud's conflict copies)
- the recovery store
- dark mode and the design system in `docs/design`
- the command registry and two built-in toolbar layouts (Tabs and Contextual), switchable in settings
- search (find on page and search all pages)
- the MCP server (`packages/noted_mcp`, a separate executable) and page and binder AI access (Open, Privileged, Guarded; Guarded by default; pages inherit and can only tighten)
- AI boxes, AI writing through the app, and per-box codes (Writer and Reader, with new-connection approval, ask before each write, an activity log and expiry); Privileged pages and binders use Reader codes
- the steward (one per binder, set up in Binder settings with its inbox and Organize permission; the steward box is retired), which creates AI boxes and, after the user allows it in Noted, gets their Writer codes, and encrypted boxes, designed and built together
- curator stage 1: managed layout (opt-in per page for the user; always on for pages a steward creates, and `set_page_layout` switches a page on, 0276), box labels (DIGEST, SOURCE, SNAPSHOT), page and box links that open in Noted, and `rollover_box` with a per-box rollover setting (0255)
- box settings, configuration and permissions stored in the document
- the Page settings and Binder settings panel (background, images and files, AI access, box types allowed)
- module availability per page and binder (a disallowed box type behaves like a switched-off module)
- iPad and Android test builds (sideloaded, notes stored on the device)
- Microsoft sign-in and OneDrive sync for the iPad and Android builds, through Microsoft Graph (in progress; `runs/designs/2026-11-05-onedrive-sync.md` in the build repository)
- storage in iCloud Drive, Google Drive and WebDAV alongside OneDrive, for the iPad, Android and browser builds
- every in-scope cloud works fully, conflict copies included: iCloud Drive, Google Drive and WebDAV behave as OneDrive does, and a provider-specific gap is a bug (0163)
- Google sign-in, for Google Drive only
- import: text and markdown files, images, PDF pages as images, a spreadsheet as a table or as an image, a Word document as text or as an image, a slide as an image
- export: per box in the formats its module lists, and several boxes together through a print-preview layout
- sharing and opening a binder as a plain `.zip` of its folder
- the browser version (a static web build, no server)
- the flow box (`noted.flow`): one model of items, statuses and links, shown as Timeline, Flowchart, Org chart and Roadmap, and written by the steward, with CSV and JSON import and PNG, CSV, JSON and text export (built on its own branch; merged after the steward and encrypted boxes, 0240, 0245)
- code aliases for the MCP connector (0272)
- the workspace modules (0269, 0275): the Sheet box (narrow, no charts), Visual and Slicer boxes, the Map box (2D first, 0270), the Plan box, the code block and File box, linked Office files, Focus view, the pane workspace and sidecar payloads, and slide frames
- the Collection box, real-world capture and read-only windows onto data, on a shared data-source interface (0271)
- curator stage 2 (0274), after the development tracker and the catalog import
- the binder inbox (`Inbox.md`, one per binder, any tool with access to the binder's folder can append; the maintainer, 2026-12-14)
- binder folders named after their binders, following renames (the maintainer, 2026-12-14)
- remote AI access (the maintainer, 2026-12-14): one connector core with several deployments (local, a standalone Docker connector, the user's own cloud account such as Cloudflare Workers, later hosting from the desktop app); HTTPS with OAuth; a revocable grant per AI connection; immediate reads; remote writes as queued change requests that a running Noted applies through its normal save path; "Connect an AI" setup for local clients. Direct remote writes wait for their own sign-off
- the Windows installer and updates from inside Noted (the maintainer, 2026-12-30)
- the redesign (the maintainer, 2026-12-31): Professional Studio colours and depth (0359), the left navigation, the inspector and AI Workspace, toolbars with presets the user builds, the context menu, box headers, settings by scope, Drafting mode, and phone and tablet layouts. Drafting, the Curator's levels and rules, and phone and tablet don't hold up the first public Windows build

**Out of scope until the maintainer starts the next phase:**
- binder passwords and binder encryption
- per-AI rules, tiers and lanes
- other integrations, Microsoft sign-in for anything beyond OneDrive sync, and Google sign-in for anything beyond Google Drive
- Dropbox and other storage providers
- Word, PowerPoint and Excel clones, and an embedded LibreOffice
- the Map box's 3D globe (a later module, 0270)
- reMarkable
- scripted toolbars

**Dev loop:** run the app on Windows with `flutter run -d windows`. Test interactively with a mouse and keyboard. Check typing on a page crowded with boxes, editing while zoomed, dragging and resizing boxes, drawing, and sync between two machines. These are the known risk areas.
