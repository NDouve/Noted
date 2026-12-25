# Glossary

One entry per project term, with the decisions that define it. Use these terms in code names, design notes and reports. `docs/decisions.md` is the spec; where the two differ, the decision wins and this file is corrected.

## Notebook structure

- **Page:** the default unit: one freeform canvas of boxes, saved as one JSON Canvas file `<id>.canvas`. (0006, 0025)
- **Divider:** a page that has subpages. Only a label, not a separate type: a page becomes a divider when it gets its first subpage. (0025)
- **Page tree:** the nesting of pages and dividers, unlimited in depth. (0025)
- **Binder:** an optional environment that holds a page tree, with its own storage location, defaults, colour, templates and settings. Pages outside a binder use app-wide defaults. (0026, 0049)
- **Template:** a saved page or binder layout that new pages start from. (0026, 0034)

## Boxes

- **Box:** everything on a page is a box: a positioned node with a type and its own data. A box's type is permanent once created. (0005)
- **Box module:** the code for one box type, reached only through the versioned Box API, and switchable on or off. Every box type is one, including the note box (invariant 1). (0034)
- **Box API:** the versioned interface between the core and box modules; changes are logged in `packages/noted_core/BOX_API_CHANGELOG.md`.
- **Snapshot:** the read-only text or image each box stores beside its data, shown on devices that can't run its module. (0035)
- **Pass-through:** the core never parses, rewrites or drops the data of a box type it doesn't support, or one a page disallows; that data moves byte for byte (invariant 2). (0035, 0166)
- **Box types allowed:** a page or binder setting that disallows box types; a disallowed type behaves like a switched-off module. (0111, 0166)
- **Flow box:** a box type (`noted.flow`) holding items, statuses, lanes and links in one model, shown as Timeline (with a list column), Flowchart, Org chart or Roadmap, switched in its header. Exports CSV (lossy) and a `.noted-flow.json` file (faithful), and imports both. Its model, merge, ops and text are in `noted_core`, so the MCP server reads and writes it without the module. (0245, 0243)
- **Tracker:** a flow box with the top-level `tracker` mark, used for development work: an Inbox and a Triage, phases (one Active) with an exit line the user confirms, work items with a Type and a Priority, and briefs for several ideas. Its rules are in `noted_core` (`flow_tracker.dart`): they apply to a steward's or AI's writes and to approving a proposal. Sync in general doesn't re-check them; a merge that leaves two Active phases is a conflict. (design 2026-12-13-01 and -02)
- **Proposal (tracker):** what a steward or an AI asks of a tracker instead of changing its structure: a list of flow ops with a reason, kept in the binder file's `trackerProposals` and synced with it. Approving one applies its ops and records its id in the box's `tracker.applied` as one change. `open` and `rejected` are stored in the record; out of date, applied, gone and waiting are derived. It is filed only through the running app, and the steward and AIs read it with the box (`read_box`), in the app and with Noted closed. A `.zip` share leaves it out. Not a commit; not the inbox's entries. (design 2026-12-13-02)
- **Layout mode (flow box):** Auto or Manual, how a flow box's Flowchart is placed. Not a page's managed layout (0255).
- **Roadmap:** the flow box view with one column per top-level item (a phase) and its subtree as rows; each header rolls up the column's leaves. (0243)
- **AI box:** a box type (`noted.ai`) where one AI writes and the conversation with it happens. An AI writes only into its own AI boxes. (0008, 0104)
- **Visual:** a box type (`noted.visual`), "Chart" on the screen: a number, table or chart drawn from a source, which it follows when the data changes. (lane reports design)
- **Source (Visual):** what a Visual reads: a Sheet box on the same page, or a CSV or JSON file kept with the page. (lane reports design)
- **Slicer:** a box type (`noted.slicer`), "Chart filter" on the screen: picks values or a range of one field and filters every Visual on the same page that reads the same source. (lane reports design)
- **Sharebox:** *decided, not built.* An inert container shared between pages: nothing writes to it, the boxes inside keep their home page's permissions, membership is an explicit list, and adding or removing a box asks first. Within one binder first, then across binders.

## AI access

- **Page AI access:** each page and binder is Open, Privileged or Guarded (the default). Pages inherit and can only tighten. (0109)
- **AI code:** a per-box or per-page secret given to one chat: a Writer or Reader code, stored as a hash only, with approval, an activity log and an optional expiry. (0108, 0109, 0117)
- **Writer permission:** what a Writer code may do in its AI box: append only, or full replace. (0117)
- **Content revision:** the hash of a box's data without its settings (the first 16 hex characters of a SHA-256), shown to AIs on reads as `revision` and sent back as `expect_revision` on a replacing write; not the `rev` (a move or resize changes the `rev`, not the content revision). (0020, 0199)
- **Organize permission:** what a binder's steward settings (in Binder settings, stored in the binder file) let its steward do in that binder: create, move and edit pages and boxes, create AI boxes and ask for their Writer codes. *Being built.* (0239, 0241) Not to be confused with Organize, the highest steward level in one box (see Steward level).
- **AI link:** the local connection between the MCP server and the running app; `ai-link/3` checks the app with a challenge-response before any code is sent. (0110, 0225)
- **Steward:** an AI the user runs from outside Noted that organizes one binder: creates, moves and edits pages and boxes within the Organize permission its binder's steward settings grant, including while Noted is closed. One per binder; personal to each user; set up in Binder settings. The steward box is retired: an existing one is migrated into the binder file and shows "Moved to Binder settings". *Being built.* (0239, 0241)
- **Steward level:** what a steward may do in one box: Read, Write or Organize; never delete. Stored per Organize code in the box's settings; confirmed per machine when loosened elsewhere. (0244) Levels apply to note, flow and AI boxes only (0249, 0250).
- **Inbox:** a binder's one inbox of tagged entries (type, commitment level, who made it, reason, source), kept in a steward inbox box and handled in Binder settings (File, Route, Defer, Mark handled). *Being built.* (0239)

## Encryption

- **Encrypted box:** a box type whose content is ciphertext everywhere except in its own unlocked editor; to any AI it is a placeholder, even while unlocked on screen (invariant 3). *Being built.* (0009, 0010, 0029, 0240, 0242)
- **Binder encryption:** a binder password set to *Encrypt*: the binder's files are encrypted at rest. Different from an encrypted box: an unlocked encrypted binder's pages follow page AI access, while encrypted boxes inside it keep their own keys and stay placeholders. A binder password set to *Lock* is an in-app lock only. *Not built this phase.* (0026)

## Saving, sync and recovery

- **Publish-if-unchanged:** the one way to replace a file: move the target aside under a unique name, compare it with the expected bytes, publish the new file exclusively; if the aside differs, put it back and report "changed". (0131, 0200)
- **Delete-if-unchanged:** the one way to delete a file: only if it still holds the bytes, or the length and SHA-256, this operation published or verified; otherwise keep it and report. (0131)
- **Set-aside:** the uniquely named file that publish-if-unchanged, a move or a deletion leaves while it works; never deleted unverified. (0131, 0186)
- **Conflict copy:** a file `<stem>-<suffix>.canvas` beside `<stem>.canvas` with the same page id, made by a cloud client or by Noted; merged per box, never silently dropped. (0053, 0163, 0171, 0228)
- **Recovery entry:** a machine-local file holding a page's edits that couldn't be saved; replayed and merged later, never deleted until its edits are held elsewhere. (0124, 0137)
- **Generation:** one version of a recovery entry, identified by a hash of its content. (0124, 0142)
- **Landed mark:** the optional `landed` key in a recovery entry recording that its edits are held elsewhere (`done`) or how it settled, so a restart neither merges it again nor brings back an old copy. (0226)
- **Merged-copy mark:** the optional `consumed` key in a recovery entry that holds a merged conflict copy; it records that the entry is retired by a re-check of the page file, never replayed (0183, 0277).
- **Delete hold:** the state of a deleted page while its Undo is possible; nothing may publish over it or promote a duplicate in its place. (0216)
