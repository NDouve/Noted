# Noted's MCP server

`noted_mcp.exe` lets an AI app that speaks the Model Context Protocol, such as Claude Code or the Claude desktop app, read your Noted pages and read and write its own AI boxes. It is a separate program (invariant 4): it reads the saved page files only, has no key access and no decryption code, and never sees what the running app has on screen. The only files it writes are its own access log, the `Inbox.md` of a binder the user lets AI apps file to (see "Filing to an inbox") and, while Noted is closed, an AI box that allows it, whose page's previous bytes can stay beside it as a conflict copy (see "While Noted is closed"). While Noted runs, everything that needs a **code** goes through the app, which checks the code and decides (see "Codes" and "Writing: the app decides").

The source is `packages/noted_mcp` (version 0.19.0). It is pure Dart and uses the Dart team's `dart_mcp` package over stdio.

## What an AI can see without a code

Each page has an **AI access** value, set in the page settings (binders have one in their settings too):

| Access | What a chat without a code gets |
| --- | --- |
| **Open** | The whole page: listed, found by search, readable, linked. |
| **Privileged** | Nothing, unless the user chose its binder (see "Chosen binders"). The page is invisible: not listed, not found, not searched, and a link to it shows only its text. Asking for it gives the same answer as for a page that doesn't exist. A chat holding a page or binder code that covers it can read it. |
| **Guarded** (the default for new pages and binders) | Nothing, with or without a code. Same answer as a missing page. |

A page follows its parent page, then its binder, then the app default (Guarded). A page can only **tighten** what it inherits (Open, then Privileged, then Guarded); a looser choice is ignored. A top-level page in no binder is the top of its own chain and may choose any value. A page whose recorded parent can't be read (missing, unreadable or looping) starts from Guarded, in a binder too. A stored `page` is read as Open; `off`, `box` and any other value as Guarded.

Whatever the access:
- On a readable page **every box is readable**, AI boxes included; what an AI wrote in them is marked `<ai-written>`.
- **Encrypted boxes** and **boxes this server doesn't know** are always a placeholder (`[encrypted box]`, `[unsupported box]`), never their data or their stored snapshot. A code block or text file box whose saved data isn't exactly the version 1 layout is `[unsupported box]` under its type line; a text file box never shows its file's hash, folder file name, embedded data or the draft's device. A Plan or a Map box shows its stored snapshot only (its data is never decoded); without one it is `[unsupported box]` under its type line. A Sheet box whose saved data isn't version 1 is too, and one with over 4 MiB of data, 200 sheets, 480,000 cells or 120,000 separate blocks of 256 rows is `[sheet too large to read]`.
- A **link to a page the AI can't see** keeps only its text in a note. In a code block, a text file box, a Plan box, a Map box and the cells and formulas of a Sheet box it is left out the same way, from the text and from search: a markdown link keeps its label, and a bare `noted:page/<id>` or `noted:box/<id>` address is cut. So is one with fewer than 16 digits, which Noted may have cut short, anywhere in a plan's, a map's or a sheet's stored snapshot and at the end of a text file's cut preview. Any other text with `noted:` in it stays as written.
- **Locked binders** (a binder file marked as locked or encrypted) are hidden from page AI. An AI box in one stays reachable by its box code.
- Box types disallowed on a page are still read; they can't be written.
- Box ids are only unique per page, so `read_box` takes an optional `page_id`; without it the first matching page (by id) answers.
- The AI sees boxes **by id only**. Page AI never writes page content.
- Every call reads the files afresh. With no code this works with Noted closed.

The grants file described under "Chosen binders" can add to this without a code, and a project binding there can take away.

## Tools

Every tool except `file_to_inbox` takes an optional `code_alias` (see "Code aliases"); `list_pages`, `read_page`, `read_box` and `search` also take an optional `code`. The AI passes the alias the user gave it; no tool asks the AI for a code. Every tool also takes an optional `project_key` (see "Chosen binders").

| Tool | Arguments | Returns |
| --- | --- | --- |
| `list_pages` | `code?` | JSON: each visible page's `id`, `title`, `parent` (its nearest visible ancestor), `access` (`open` or `privileged`) and `location` (Pages or the binder's title). Open pages, plus the pages a page or binder code covers. |
| `read_page` | `page_id`, `code?` | Markdown: the title, then each box from top to bottom and left to right with its type and box id. Notes come out as markdown (headings, styles, lists, check lists, links, equations, tables); drawings as `[drawing]`, images as `[image: alt text] (1200 × 800 px)` (`[image, no description]` without one), files as `[file: name] (2.4 MB)` (an image or file box holding nothing is `[image, empty]` or `[file, empty]`), code blocks as a fenced block (the language after the opening fence, text cut at 256 KiB), text file boxes as `[text file: name]` and a fenced block of the saved preview, or of the unsaved draft under an "Unsaved changes, not yet saved to the file" line (cut at 16 KiB, with the size of the whole), Plan boxes as a fenced block of their stored snapshot (rooms, walls, openings and symbols; cut at 16 KiB the same way), Map boxes likewise (layers and pins), Sheet boxes as a fenced block (see Sheets below), flow boxes as their outline, links as sentences (`B depends on A`), followed by their data in a fenced `json` block. A box's header line adds `label: <label>` and, for a sealed box, `sealed: true` (and "changed after sealing"), then a line with the seal's `from`, `to`, `reason` and source page and box ids; the reason and the source page's title are plain escaped text, and the title is shown only when the code can read that page. An encrypted box's label shows too. |
| `read_box` | `box_id`, `page_id?`, `range?`, `code?` | One box, as `read_page` shows it, or the cells of `range` in a Sheet box (see Sheets below). Without a code: a box on an Open page. With a page or binder code: also a box on a page it covers. With a box code: that AI box only, and nothing about its page (no title, page id or page list). |
| `search` | `query`, `code?` | JSON: visible pages whose title or text holds every word, with a snippet of each match. Put a phrase in quotes. Only whole words match, ignoring case and accents (`tile` does not find `tiles`). At most 32 words and phrases (one given twice counts once) and 1,000 characters; more is refused before any page is searched, here as an error and by the remote connector as `invalid_arguments`. In a code block, a text file box, a Sheet box, a Plan box and a Map box a match says where it is (see Places in search below). |
| `write_box` | `box_id`, `code_alias` (or `code`), `content` (markdown), `mode` (`append`, `replace_ai` or `replace`), `expect_revision?` (every mode), `entry_id?` | Writes to an AI box with its Writer code: asks the running Noted app, or, while Noted is closed and the box allows it, writes the page file itself. The mode must be within the box's Writer permission (see below). An alias or a code is required. When the box is in Size-limit rollover mode and the write leaves it over its limit, the answer says `rollover_due` (the link answer carries `"rollover_due":true`). A successful answer ends with `revision: <hex>`, the revision of the content this write made (see Content revisions below). If a synced change was merged in, the file's revision differs and a write naming this one is `stale`. After an `append` it also covers text that was already in the box, so read the box again before a replace; to chain appends, name the revision the last answer gave. An `append` with an `entry_id` can be sent again safely (see Retried appends). |
| `describe_code` | `code_alias` (or `code`) | JSON: what the code covers: `kind` (`box`, `page` or `binder`), `id`, `role` and `expires`. Asked of the app. |
| `merge_requests` | `code_alias` (or `code`) | Helps with a sync conflict (see "Merging a sync conflict"). JSON: the merges the user asked the page AI for that this page or binder code covers: request id, page id, box id, box type and the two versions as markdown (`mine`, `theirs`, with the computer and time of each), rendered by the server from the saved page file (see below). Needs Noted running. |
| `propose_merge` | `code_alias` (or `code`), `request_id`, `content` (markdown) | Sends the merged markdown for one request. Only a proposal: the user decides in Noted. Needs Noted running. |

### Sheets

A Sheet box is a line for each sheet with its filled range, then cells: tab between columns, with column letters and row numbers, blank rows left out. A cell is as the box shows it, on one line, and its formula follows in `⟦ ⟧`. One answer has at most 16 KiB of cells and 40 columns; `Not shown:` lines name the ranges left out. `read_box` with `range` reads one: `'Budget'!A85:F400`, `'My sheet'!B2`, `A1:C9` (the first sheet) or `'First:Last'!A1:C9` (the sheets from one to the other). A cell's value and formula are cut at 500 characters each, or at 32 KiB when the range is that one cell. A range that can't be read, or of an unknown sheet, is refused with the form and the names of the sheets; for any other box the answer is `This box has no ranges.` A blank `range` is none.

The page file holds no results, so the server works out the formulas it shows, with one allowance of work for all the sheets of a call, and another as large for the repeated headers. A formula past it shows `…` and is counted. A formula Noted doesn't have shows the value of the file it came from, marked `(from the imported file)`. `TODAY()` and `NOW()` use the server's clock.

### Places in search

Every word must be in the title or in one box. A match in these boxes names its place:

| Box | Place | Example |
| --- | --- | --- |
| code block | the line of the code | `box k3 (code, line 12): …` |
| text file | the line of the text shown, or `name` | `box k4 (text file, line 3): …` |
| Sheet | the cell, or the row when the words are in several cells; for a sheet's name, its filled range. `read_box` takes it as `range` | `box k5 (sheet, Budget!B17): …` |
| Plan, Map | the heading the line is under | `box k6 (plan, Rooms): …` |

The places are those that hold every word, or, when none does, those that hold one: three for each box, then `and N more`. A match outside them (a code block's language, a plan's or a map's line without a heading) has no place. A Sheet box is searched whole: values as shown, formulas and their results, and the sheets' names. A value kept from the imported file has the same mark as in `read_box`: `120 (from the imported file) =FACT(A1)`. Results that took too much work are counted in a line for the box, with a match or not. One search decodes at most 8 Mi UTF-16 units of sheet data (four full sheets); a sheet it has no room for, or one too large to read, is searched by its stored snapshot (its first rows and columns), without a place. It looks at 16 Mi characters of cells in one sheet box and 64 Mi in all, since a formula can show another cell's long text again: the same line names the first cell that wasn't searched, and a box the search has no room for is searched by its snapshot. A box searched by its snapshot has a line that says so and why, with a match or not; with one it adds that a value may be from an imported file and out of date, since a snapshot has no marks. A line that says something wasn't searched is not a match, so a page can be in the results with only such a line.

### Content revisions

Every box the server renders from a saved file shows `revision: <16 hex characters>` in its first line, next to its label: the first 16 hex characters of the SHA-256 of the canonical JSON (keys sorted) of the box's data **without its `settings`**. It is computed, never stored, so the file is unchanged. It isn't the box's `rev`: a move or a resize changes the `rev` and not the revision, and two boxes with equal content have the same one. Encrypted, unsupported and drawing boxes, code blocks, text file boxes, Plan boxes, Map boxes and Sheet boxes (read-only here), and boxes of a type the page disallows, show none (code blocks, text file boxes and Sheet boxes are decoded for reading only, never for revisions, writes or merges; a Plan or a Map box is never decoded).

`write_box` takes `expect_revision`, the revision the AI read, with every mode (an append too, since server 0.19.0, 0264). The box is compared where it is replaced: with Noted running, the app compares it with the box as the saved file holds it, in the same step as its check of the code (on a page that is open the replacement is written to the file first, over exactly the file it was compared with, and shown on the screen only once it is there; a file a sync client replaced before the app has seen the change is `stale` too, and a refused or failed replacement is never on the screen, saved or kept), so a user edit, another AI's append or a sync arrival between the read and the write makes it `stale`; closed, the server compares it on the exact bytes it replaces, under its hold. A `stale` write changes nothing; its answer names the box's current revision ("now revision X"), or, when the open page has typing that isn't saved yet, says to read again in a moment and names none (the app never answers from the live screen). A retry of an append with the same `entry_id` that had already landed answers "Already written." before `stale`. The app judges a write that names `expect_revision` on one snapshot of the saved page (its parents' headers and the binder file included); the screen is only compared with it, so an unsaved change in the box, or to the page's box types, AI access or parent, is `stale` with no revision. A box that now asks before each write, when the write was not put to the user, is `busy` ("This box now asks before each write. Send it again."), with nothing written; so is a write without `expect_revision`, except on an open page whose file began to ask and whose screen has not taken it in. While Noted is closed, a write whose try is taken back before the commit leaves its entry void. When a page above the box's page can't be understood (damaged, half synced, or saved by a newer Noted), a write that names `expect_revision` is `busy`: "A page above this one can't be read in Noted now, so nothing was changed. Sending this again only helps once it can be read." Otherwise a write without `expect_revision` behaves as before, including being kept in recovery when the app can't save it. A write that names one and can't be saved is not kept in recovery, because a replay would drop its condition. It is answered by what is known: a write refused before anything was published (folder gone, save failed) is `save_failed` with nothing written, and retrying it after reading again is safe; a write held on an open page (another save or a delete is under way) is `busy`, with nothing written. With Noted running, a write that fails before the app's last check, or whose every try to publish the system refused, is void (nothing was published; an append's entry is marked void, and sending it again is safe); any other failure after that check is read back: a file that holds the write is answered as written, and one that can't be read back, or holds something else, says Noted can't tell whether it was written, and the AI reads the box before another try (an append with an `entry_id` stays unfinished, so a retry with the same `entry_id` settles against the file and never writes twice). With Noted closed the server does not read the file back: a failure after it began to replace the page is answered `busy`, "The change may have been saved. Read the box before retrying.", and leaves the entry unfinished (a retry with the same `entry_id` settles against the file); "Nothing was changed" is said only when the page is known to be as it was, and the entry is then void. A write that was published and could not be confirmed says "The change may have been saved. Read the box before retrying.", `save_failed` from the app and `busy` with Noted closed; its entry stays unfinished too. A kept write replayed from recovery is never conditional.

The app's handshake answer lists `"features":["revision1","entry1","alias1","grants1","correct1","revision2"]` (additive; the protocol stays `ai-link/3`). The server sends `expect_revision` only to an app that lists `revision1`, and on an append only to one that lists `revision2`; to an older app a write that names one is refused with `not_supported` and nothing is sent. Server 0.11.0; `revision2` and appends: 0.19.0.

### Retried appends

`write_box` with `append` takes `entry_id`, the AI's own id for the entry: 1 to 64 letters, digits, `-` or `_`. When an answer is lost, or says that the write failed, the AI sends the same append again with the same `entry_id`, and it lands at most once. Any other value, or an `entry_id` with `replace` or `replace_ai`, is `bad_request`. An entry is named by the code, the box and its `entry_id`, so two chats that share a code must not use the same ids. The answer to a retry is one of:

- the normal one: the entry had not landed, and it was written now;
- `Already written. revision: <hex>` (on the link `"duplicate":true`): it had landed before. The revision is the one it landed at, not the box's current one, so it can't be used to replace text that arrived after the entry. Nothing was written and the user is not asked;
- `save_failed`, "Noted kept the change on screen but couldn't save it; don't retry an append.": Noted still holds the entry, or held it and has saved it since. The answer stays this one;
- `save_failed`, or `busy` when Noted asks before each write (nothing is asked then), "Noted can't tell whether this entry was written. Read the box; if it is missing, send it with a new entry_id.": Noted or the server stopped in the middle of the first try and the box has changed since, or a write that names `expect_revision` failed after its replace may have happened. Noted never writes twice on a guess;
- `bad_request`, "This entry_id was used with other content.";
- `busy`, when the log of entries can't be read or written (nothing is written without it), or, with Noted closed, "Open Noted: it may still hold this entry.".

This works by a log on this computer, never by anything in a page: the app writes `ai-entries.jsonl` beside `ai-activity.json`, and the closed server adds its rows to its own access log (`write_entry` lines). Both read both. A row holds the code's id, the box's id, the `entry_id`, the first 16 hex characters of the SHA-256 of the content, a random id of the try, how far it got (`started`, `landed`, `kept`, `void`) and the box's content revisions before and after; never the content. The limits:

- an `entry_id` is remembered for **24 hours**; later it counts as new;
- the log is per computer and not synced: a retry on another computer can land twice;
- an entry the user removed, undid or discarded within the 24 hours still answers as written or kept;
- `ai-entries.jsonl` can be deleted at any time, and an older Noted may trim `write_entry` lines early (and lists them in the box's activity); the entries are then forgotten, as without `entry_id`.

The app lists `entry1` in its handshake `features`. To an older app an append with an `entry_id` is refused with `not_supported` and nothing is sent. Server 0.12.0.

A box code used with `list_pages`, `read_page` or `search` is refused with a `wrong_role` message: a box code reads its own box with `read_box`, not pages.

AI boxes read as markdown (`read_page` shows type `ai`).

## Codes

A code is made in an AI box ("Connect a chat": Writer or Reader) or in the page or binder settings (Reader, for Privileged pages), shown once with a label the user types. It is `noted_<id>_<key>`; Noted stores only a hash. The user gives the code to the chat, and the chat passes it on each call. A box has one Writer code (issuing a new one retires the old) and any number of Readers. A code an older build made for a box is refused, for reads too, when the box's settings list its id as revoked, with or without an entry for it (a page the code names that can't be read answers `busy`). Each code can be revoked, can expire, and must be **approved** once: the first time it is used while Noted runs, Noted asks the user "An app that says it is "<app>" wants to <read|read and write> <the AI box|the page and its subpages|the binder> (code "<label>"). Allow?", with the box's first line or the page or binder title beneath before anything reaches the box. The app name is what the MCP client says (its `clientInfo` name and version): nothing checks it, which is why the question says so; a request with no name reads "An AI app wants to ...".  After that the code stays approved (`approved` in `ai-access.json`) until it is revoked or expires; there is no per-session approval. A box can also ask before each write. Every read and write is logged.

While Noted runs, the server does not check a code itself. With a code it sends an `access` request to the app, which checks the code, its expiry and the approval, logs the use, and answers with a **grant**: for a box code, the one box and its page; for a page or binder code, the ids of the pages the code reads (Privileged pages it covers, minus Guarded ones and locked binders). The server then reads the **saved files** itself and builds the output, so what the AI sees never comes from the live screen. While Noted is closed it works out the same grant itself (see "While Noted is closed").

Failures reach the AI as clear tool errors: `bad_code` (mistyped or revoked), `expired`, `not_approved` ("The user hasn't allowed this connection in Noted."; with Noted closed: "Approve this code in Noted first. Open Noted: it will ask you."; a Deny), `timeout` (a question was shown in Noted and nobody answered in time; nothing was changed: ask again), `wrong_role` (a Reader writing, or a box code used for pages), `no_box`, `conflict`, `locked`, `not_writable`, `not_permitted` ("This box's Writer permission doesn't allow that. Ask the user to change it in the box."), `no_request` (a merge request that expired, was withdrawn or was already answered), `stale` (see Content revisions), `not_supported` (the running Noted is older than the server and can't check `expect_revision` or `entry_id`; nothing is sent), `save_failed`, `busy` (also, with Noted closed, when the request for approval can't be written to the access log), and an unknown code from a newer app (its message and code are kept). `describe_code`, `merge_requests` and `propose_merge` fail with Noted closed with "This needs Noted running: codes are checked by the app. Open Noted and try again."; reading Open pages without a code works either way. A code that is not shaped like a code is refused without contacting anything, and a code never appears in any output, error or log line of the server.

## Merging a sync conflict

When two computers change the same note or AI box and Noted cannot combine them, the user sees both versions and may choose "Ask the page AI to merge". The option is offered only when the page's AI access is Open or Privileged and a page or binder **Reader** code covering the page is approved, not expired or revoked, and was used in the last 15 minutes. The module must be on, the page must allow the box type, and the box must have a recorded other version. Noted then keeps a request in memory (one per box; it is gone after 10 minutes, when the user withdraws it, or when Noted quits). It is not stored.

The chat calls `merge_requests` with the code, merges the two versions (an AI box keeps its `<ai-written>` lines), and calls `propose_merge`. Both need the running app, which checks the code like any access (approved, covers the page; a Reader is enough, because this only proposes) and logs the use in the code's activity. With Noted closed both fail with "This needs Noted running". For `merge_requests` the app answers with a grant only: request id, page, box and each version's computer and time. **`noted_mcp` reads the saved page file's conflict record itself** and renders both versions with the same renderer and checks as `read_box` (a link to a page the AI can't see keeps only its text; the page's access is checked again in the saved settings; encrypted or unsupported boxes and versions over 100 KB are listed as unavailable, never dropped), so what the AI sees never comes from the app or the live editor. `propose_merge` sends the merged markdown to the app, which attaches it to the request (at most 200 KB). Nothing changes until the user clicks "Use the AI's merge" next to both versions; the box then gets the proposal as one undo step. Which blocks count as the AI's is decided by Noted, not by the proposal: a block that says what a block of either version says is that block, unchanged (its AI mark, formulas, links and styles included); a block in neither is new and is marked AI-written in an AI box and plain in a note box. The proposal's own `<ai-written>` lines are ignored. Only note and AI boxes are offered.

## Writer permission

The user chooses, per AI box, what its Writer code may do. A mode outside the permission fails with `not_permitted`; the app enforces it for link writes and the server for closed-app writes.

| Permission | Allowed `write_box` modes |
| --- | --- |
| **Append only** (default; also what a missing or unknown value means) | `append`: add to the end. |
| **Edit** | `append`, `replace_ai`: replace only the text the AI wrote earlier in the box; the user's own text stays. |
| **Full** | `append`, `replace_ai`, `replace`: replace the whole box. Empty content with `replace` empties it. |

## Writing: the app decides

While Noted runs, the server writes no file for a write. `write_box` sends a request to the running Noted app over a local connection, and the app checks the code (it must be the box's Writer code), the approval, the Writer permission, the box's settings and the page, and then edits and saves the box. Reads of Open pages never need the app.

The link (protocol `ai-link/3`):
- The app listens on **127.0.0.1 only** (loopback TCP, a free port) and writes `ai-link.json` in its data folder: `{"format":2,"port":N,"pid":P,"secret":"..."}`. The secret is 32 random bytes (base64url), new at every launch, and the file is deleted on a clean exit. It lives only in that file and in the app's memory; no line on the wire holds it.
- The server reads the file, connects to 127.0.0.1 with a short timeout and reads the app's one-line greeting, the version only: `{"noted":"ai-link/3"}`. It answers with a hello holding a fresh random challenge (`{"noted":"ai-link/3","op":"hello","challenge":"..."}`), and the app returns `{"noted":"ai-link/3","proof":"...","features":["revision1","entry1","alias1","grants1","correct1","revision2"]}` (`features` is absent from an older app): the HMAC-SHA256 of the challenge and the port, keyed by the secret. Only if the proof is right (compared in constant time), all within 2 seconds of connecting, does the server send the request (one JSON line with `op`, the code, the session id and the app name). The proof shows the peer holds this launch's secret, so it is the app that wrote `ai-link.json` and not a stranger on a stale port or one that merely connected earlier; the challenge is new each time, so a proof can't be replayed. A wrong, missing or oversized answer means "not running", and the code is not sent. The app sends nothing but the greeting until a well-formed hello arrives. A greeting that names another `ai-link/N` is a Noted of another version (a real `ai-link/2` app writes a format-1 file): the server connects, reads the greeting and sends nothing, and the AI is told to update so the two match. For a file that is not a usable format 2 (no file, another format or a bad secret) the server likewise reads only the greeting and sends nothing; an `ai-link/3` greeting there means "not running".
- Ops: `write_box`, `access` (read_box, read_page, list_pages or search), `describe_code`, `merge_requests` and `propose_merge`. The app answers with one line, `{"ok":true,...}` or `{"ok":false,"code":"...","message":"..."}`. A request waiting for the user to approve a code waits for the user's answer; an unanswered prompt ends `timeout` after 45 seconds, before MCP clients that give up at 60 seconds do, so a late write cannot happen. Writes to one box are applied in the order they arrive, within one 50 s deadline per request; a write whose code's question is still open answers `busy` (0195).
- The app drops anything that is not this protocol (for example an HTTP request) without answering.
- Only `link_client.dart` in the server opens a socket; the tests check that, and that it connects to the loopback address alone.

Sample `read_page` output, for an Open test page:

```markdown
# Public plans

**note** · box `note`

## Trip plan

Pack the **zebra** tent and _maps_.

- Tickets
  - Train
1. Book
2. Pay
- [x] Passport

See hidden notes, [the child](noted:page/a000000000000002) and [the web](https://example.com).

$$
E = mc^2
$$

| Item | Cost |
| --- | --- |
| Tent | 120 |
| Total | 120 |

**image** · box `img`

[image: A cat on a map] (1200 × 800 px)

**drawing** · box `drw`

[drawing]

**file** · box `file`

[file: Itinerary.pdf] (2.4 MB)

**encrypted** · box `enc`

[encrypted box]

**unsupported** · box `odd`

[unsupported box]
```

## While Noted is closed

The server decides that Noted is **closed** only from a positive signal: the running app holds an exclusive operating-system lock on `noted-running.lock` in its data folder for its whole lifetime (the system drops it on exit or crash), and the server counts Noted as closed only if that file is absent (for reads; a write is refused without it: "Open Noted once, then try again."), or it can open it read-only and take a non-blocking shared lock (released at once; the server never creates or writes the file, and opens no socket for this). If the lock is held, Noted is running: everything above applies and the app decides, and if the link doesn't answer the server says "Noted is running but didn't answer; try again." and never reads codes or writes files itself. When Noted is closed, the server works from the saved files alone. Closed writes in one server process run one after another, each through a random, exclusively created temporary file, and every check (code, approval, permission, type, conflict, locked binder) runs again before the one retry. A write holds the shared lock from before it reads the page until it publishes or gives up, and ends `busy` if it hasn't started changing the page within 5 seconds (0144). As a second guard, if the lock says closed but `ai-link.json` exists and its port greets (a connection that sends no code): with `ai-link/3` it must also answer the hello with a valid proof, unless the file holds no usable format-2 secret, when the greeting alone counts (this guard only refuses a closed write; it never authenticates a request); a greeting that names another `ai-link/N` counts too, because a Noted of another version may be running. Then the server treats Noted as running. A damaged `ai-access.json` answers "Noted can't read its codes. Open Noted to fix it." A missing `ai-access.json` answers "Approve this code in Noted first. Open Noted: it will ask you." Log appends are tried again for about a second if Noted is trimming the log, and a log that still can't be written never fails the request:

**Reads with a code.** It checks the code against `ai-access.json` (read only): the code's shape, the SHA-256 of its key against the stored hash (constant time), the expiry, that the code is **approved**, and that its role and target fit the request. The only hashing in the server is from the `crypto` package: SHA-256 of code keys and, to name them, of an inbox's entries, and HMAC-SHA256 to check the app's link proof with the link secret and to work out and check a project key (PBKDF2). The link secret and a project key are access credentials: they say what a caller may ask for and unlock no data. There are no encryption keys and no decryption. It then computes the same grants as the app: a page or binder code covers the Privileged pages under it, minus Guarded pages (own, inherited or tightened) and pages in locked binders; a box code reaches that one AI box only, with no page title, id or list. Revocation is just the code being gone from the store.

**Approval.** A code that is valid but not approved yet is refused with "Approve this code in Noted first. Open Noted: it will ask you." and a `pending_approval` entry in the log. The next time Noted opens it reads the log and asks the user about each such code once.

**Writes.** A closed-app write needs all of: a Writer code that is valid, approved and unexpired for that box; the box's **Allow writes while Noted is closed (no approval)** switch on (off by default, and ignored while the box asks before each write); the mode within the Writer permission; the box to be an AI box on a page that allows the AI box type; the box not in a sync conflict and holding no version this build can't read; and its page not in a locked binder. Otherwise it is refused and nothing is changed (with the switch off, the AI is told "This box doesn't take writes while Noted is closed. Open Noted and try again, or ask the user to allow it in the box."). The write itself is the same one the app makes (`applyAiWrite`, including `replace_ai`), spliced into the page file so that **every byte outside that box's record stays as it was**; the box gets a new `rev` with the old one as `baseRev` and the computer's name and time, as an edit in the app does, so per-box sync conflicts still work. The new text goes to a temporary file in the same folder, the page is moved aside as `<id>-NOTED-MCP-<hex>.canvas` and compared, and the temporary file is published exclusively. After a publish the aside is removed only after a re-check; in any doubt it stays for Noted's sweep. A page that changed is put back, and the server reads again and retries once, then fails with `busy`. If another writer took the name, the aside stays as a conflict copy and the answer is `busy`. A volume that can't publish exclusively refuses the write untouched. If Noted starts meanwhile, its normal file watching picks the change up. A write is also refused, with "This box's page is in a binder whose file can't be read, so it can't be written until the file is fixed.", when the box's page or any page above it is in a folder listed as a binder whose file is missing, unreadable or damaged.

**The access log.** Each code-based read and write the server handles while Noted is closed, successful or refused, is appended as one line to `ai-mcp-log.jsonl` beside `ai-access.json`:

```json
{"time":"2026-11-01T09:30:00.000Z","code":"<code id>","target":{"kind":"box","id":"aiA","page":"f000000000000001"},"op":"write_box","app":"Claude Code 2.1","label":"Research chat","result":"ok"}
```

`code` is the code's id (never the key), `app` is the cleaned MCP client name, and `result` is `ok`, an error code (`not_permitted`, `expired`, `conflict`, `busy`, ...), `ambiguous` (the page has more than one copy), `binder_unusable` (a binder file of the page or a parent's folder is missing, unreadable or damaged) or `pending_approval`. A request with a code that is malformed, unknown or has a wrong key is refused as `bad_code` and not logged (there is no code to name). The server only appends; Noted merges the entries into the box's activity (marked "while Noted was closed") and may trim the file. A `write_entry` line is a row of the log of entries (see Retried appends), with its keys beside these: it is not a request, the activity doesn't list it, and Noted's trim keeps it for 24 hours.

**The narrow writer.** All of this is the only file writing in the server, and it is one small library, `closed_writer.dart`: it can append a line to the log, and replace a page file (`*.canvas`) that sits directly in one of the folders the server's library lists (checked by real path, never through a link) by moving it aside and publishing the new file exclusively, and create a steward's new page file there by exclusive publish, never over an existing file (invariant 4, 0241). It writes a binder's `Inbox.md` the same two ways (see "Filing to an inbox"). Nothing else in the server writes, creates, renames or deletes a file. In the core it imports, only the exclusive publisher and the checked drop (`exclusive_publish.dart`, `drop_verified.dart`) do. The invariant test checks that.

## Which pages it reads

The same folders as the app on this computer, from `%APPDATA%\Noted` (`~/.noted` elsewhere):
- the default `pages` folder;
- the default page folder chosen in Settings (`settings.json`);
- the standalone folders and binders in `binders.json`.

Pass `--data-dir <folder>` to read another app folder (the tests do), and `--alias-dir <folder>` to read the alias store from another folder; without it the executable reads the default one (see "Code aliases"). The library never falls back to the default, so a test that passes no folder resolves no alias.

### A page with more than one copy

Each request counts the page files in every folder it lists, once per file (a folder listed twice, or under two spellings, counts once). A page id with more than one file, in one folder or across folders and binders (locked binders included), is **ambiguous**: the app's choice between the copies lives in its memory only, so the server can't know which is the page. An ambiguous page is served as **Guarded**, whatever its headers say, and so is every page under it. Its AI boxes answer their box codes with "This box's page has more than one copy in Noted's folders, so it can't be read or written until only one is left." (a closed write is refused with the same text before anything is held or written); writes while Noted runs go to the app, which decides with its own choice. Once one copy is left, the page is served as usual.

A file counts for the id it carries even when the server can't use it: a page file counts for the id it parses as, and only that one. A file that doesn't parse counts for the id in its header (the `pageId` field of the page header, found by a lenient scan that works on text cut short and never reads another object's fields) and for the id its name starts with, both (`<id>.canvas`, a sync copy `<id>-DEVICE.canvas`, or the server's own aside file `<id>-NOTED-MCP-<hex>.canvas`, which is why a closed write's leftover aside file, the `busy` case, keeps the page ambiguous until it is resolved); with neither it counts for nothing (a stray file isn't a page). A file refused for a field that is there twice counts for the id of every header it can be read with, and for its name; each of those headers counts for each of those ids. An id is 16 lowercase hex digits. The running-lock file, or a link to it that a sync client left among the page files (Linux and macOS), is not a page file and counts for nothing. A file that can't be read at all and whose name carries no id, a listed folder that can't be listed, and a `binders.json` or `settings.json` that exists but can't be read make every id ambiguous for that request. This clears by itself. A binder whose file is missing, damaged, of a newer format or unreadable still has its page files counted, though none of its binder pages is served. If its folder is also listed as standalone, those pages are served as Guarded and locked, and so is everything under them in other folders (the stricter of the two lists). A folder listed both as standalone and as a binder is counted once, and its pages are served with the stricter of the two accesses, which also reaches the pages under them in other folders; a closed write honours the box types either list disallows.

Known gap: a listed folder that is absent (a drive that is away) counts nothing. If the app chose a copy in it earlier in its session, the server serves the other copy. This is rare, and failing closed on every absent folder would hide all pages while any binder is unplugged.

## Adding it to Claude

**Claude Code.** From the release folder (or `app\scripts` in the repository), run:

```powershell
powershell -ExecutionPolicy Bypass -File register-mcp.ps1
```

It first copies `noted_mcp.exe` to `%LOCALAPPDATA%\Noted\mcp`, so a running chat holds the copy and not the release folder. An older copy is replaced even while chats run it: Windows lets a running exe be renamed but not overwritten, so the running file is renamed aside (`noted_mcp.old-*.exe`) and the new one moved in. A running chat keeps the server it started with; a chat started afterwards gets the new one. The new copy must answer as the Noted server (it is started once, with an empty folder as every folder it reads) before anything is renamed; otherwise the old copy is kept and the script says so. A kept copy is registered only if it answers as the expected version (the package's `noted_mcp.version`, else `-Expect <version>`, else, for an exe the script found in this repository's build output, the server's `pubspec.yaml`; with none of them nothing is installed or registered, and an explicit `-Exe` needs a `noted_mcp.version` beside it or `-Expect`; the same holds for `-NoCopy`); otherwise nothing is registered. Every file the script decides about (the exe, its version file, the installed copy, the old copies) is held open before it is read, and is renamed or deleted only through that hold, never by its name afterwards; a link, a folder or a file with more than one link under an installer name is refused and left alone. The copy stays held open (readable, not replaceable) until both clients are registered. If a refresh fails after the old copy was renamed aside, the script prints the `Move-Item` command that puts it back. A copy held open by another program without sharing cannot be started to be checked, so the same applies, and the message names the hold. Asides are deleted by a later install once no chat runs them. `register-mcp.ps1 -CheckInstalled [-Expect <version>] [-Package <exe>]` checks the installed copy and changes nothing; run from an unzipped package it also compares with that package's `noted_mcp.exe` and `noted_mcp.version`, and with no version to check against it fails. The script needs `mcp-install.ps1` beside it (the package carries both) and stops, changing nothing, without it. It then runs `claude mcp add noted -s user -- <path to the copy>`, replacing an earlier registration, so every project sees the server. Check it with `claude mcp list`. The equivalent by hand is:

```powershell
claude mcp add noted -s user -- "C:\path\to\Noted\noted_mcp.exe"
```

**Claude desktop.** The same script sets `mcpServers.noted` in `claude_desktop_config.json`, the file the app reads, and changes nothing else in it (the text is edited, not rewritten; no BOM; swapped in from a temp file, which is checked afterwards; a config that is a link is not replaced; if another program saved the file in the same instant, its version is kept beside the file as `*.displaced` and named, and if another program replaced the temp file, the script stops with UNRESOLVED CONFLICT, deletes nothing and names both files. Claude desktop can drop the entry by saving its own settings from memory: run the script again after quitting it. It is merged in, and reported, only when the `noted` entry is the same in both and the text parses. If that program changed the `noted` entry itself, saved a blank or invalid file, or saved again, the script stops with the file holding its own entry on the text it read and the other version in the `.displaced` file: compare the two and merge by hand). A Microsoft Store install redirects `%APPDATA%\Claude` into the package, so the app (and Developer > Open App Config File) uses the copy below, and `%APPDATA%\Claude` may not exist. For the Store app that file is `%LOCALAPPDATA%\Packages\Claude_*\LocalCache\Roaming\Claude\claude_desktop_config.json` (its private `%APPDATA%`), for the classic installer `%APPDATA%\Claude\claude_desktop_config.json`; `-DesktopConfig <path>` names the file explicitly. Run it from a normal PowerShell window, not a terminal inside a packaged app. If the file is not valid JSON, or `mcpServers` is not an object, or the file changed or is held open meanwhile, the script leaves it as it is and prints the entry to add by hand, then restart Claude. If you added the server before, delete the old `"env": {"NOTED_TOKEN": ...}` entry from it (the token is no longer used, and the file should not keep it):

```json
{
  "mcpServers": {
    "noted": {
      "command": "C:\\path\\to\\Noted\\noted_mcp.exe",
      "args": []
    }
  }
}
```

There is no token or other secret in the registration: the server's configuration holds nothing to keep private. To give access beyond Open pages, choose binders for every AI app on this computer (see "Chosen binders"), or give one chat a code in the conversation; it passes the code on each call.

Pass `-NoCopy` to register the exe where it is, with a warning; it is registered only after it answers as the Noted server with the expected version. Run the script with `-PrintOnly` to print the snippet and change nothing (it does not copy the exe either, so the entry shows it where it is), or `-SkipDesktop` / `-SkipCode` to leave out Claude desktop or Claude Code. If you move the Noted folder, run it again.

## Building it

`app\scripts\package-windows.ps1` compiles the server with `dart compile exe` into the release folder, next to `noted.exe`, and puts it in the zip with `noted_mcp.version`, `register-mcp.ps1` and `mcp-install.ps1`. It fails, before compiling, when `packages\noted_mcp\pubspec.yaml` has no `version:` line. It also refreshes the copy in `%LOCALAPPDATA%\Noted\mcp`, even while a chat runs it, the same way `register-mcp.ps1` does (see Registering); if the copy cannot be refreshed it says so, keeps the old copy, and the zip is still built. To build it alone:

```powershell
dart compile exe packages\noted_mcp\bin\noted_mcp.dart -o noted_mcp.exe
```

On Linux x64, from the repository's root after `flutter pub get`:

```bash
bash app/scripts/package-mcp-linux.sh
bash app/build/noted_mcp-linux-x64/install-mcp-linux.sh
```

The first compiles the server into `app/build/noted_mcp-linux-x64/`, with `noted_mcp.version` and the install script, and into `noted_mcp-linux-x64.tar.gz` beside it (`--out DIR` puts both elsewhere). It fails, before compiling, when `app/pubspec.yaml` or `packages/noted_mcp/pubspec.yaml` has no `version:` line. The second installs into `${XDG_DATA_HOME:-~/.local/share}/noted/mcp` (`--target DIR` overrides it), for its owner only (folder 0700); give your AI client `noted_mcp` there as its command. The new server must answer as the package's version and is then renamed over the old one, so a running server keeps going; when anything fails, the old version stays. A target that is a symbolic link, another user's, open to others (a folder that exists keeps its mode) or written with `.` or `..` is refused, and so is an incomplete package. A relative `XDG_DATA_HOME` is ignored, with a warning.

## Guarantees and tests

`packages/noted_mcp/test`:
- **`invariant_test.dart`** walks everything the executable can import. It fails on any Flutter, key or encryption library, on `dart:ffi` except in two pinned files (`exclusive_publish.dart` and `dataless.dart`), on any Noted package other than the read-only part of the core (`noted_core_read.dart`), and on any dependency other than `dart_mcp` and `noted_core`. `package:crypto` is allowed, for SHA-256 and HMAC-SHA256 only: the imports are `show sha256` in the core's code format (`ai_code_format.dart`) and inbox format (`inbox_file.dart`), and `show Hmac, sha256` in `ai_link.dart` and `project_binding.dart` (the only libraries that name `Hmac`), and no other digest, MAC or `Random` other than `Random.secure` appears. It scans the source of every Noted library reached and fails on file-writing APIs anywhere except `closed_writer.dart` (which may only append to the log, replace a page file by temp file, move aside and exclusive publish, and create a steward's new page file by exclusive publish, and only be called from `closed_access.dart`), on any socket or HTTP API outside `link_client.dart`, and checks that the link client connects to the loopback address only.
- **`ai_test.dart`** runs the tools against a fake Noted over the link: grants (page and box), box-code isolation (no title or page list), the session id and app name on every request, `write_box` (success and each refusal), `describe_code`, every error code, and Noted not running.
- **`closed_test.dart`** runs the server with Noted not running: code reads (box, page and binder codes, unapproved, expired, revoked), the log (appended, never rewritten, no key), closed-app writes (each mode against each Writer permission, the switch, ask-before-write, type, conflict, locked binder, bytes outside the box unchanged, rev and baseRev, the retry and `busy`), running mode still going to the app, and the narrow writer's path checks.
- **`tools_test.dart`** runs the page tools against pages with each access value (Open, Privileged, Guarded, the legacy values, inheritance and tightening, binders, a locked binder) and checks that hidden pages appear in no output.
- **`local_grants_test.dart`** and **`choose_alias_test.dart`** check the chosen binders: what a call without a code reads, a binder that wasn't chosen against one that isn't there (every tool, compared as text), a damaged, newer or missing grants file, a replaced folder, a bad Reader code, project bindings, changes during a call, and which saved name a call means.
- **`duplicates_test.dart`** checks the pages with more than one copy: hidden from every tool, box codes and the closed write refused, files the server can't use counted by their header or name, and copies arriving under a closed write's hold.
- **`stdio_test.dart`** starts the executable and talks to it as an MCP client.
- **`closed_hold_test.dart`** checks that a closed write holds the running lock until it publishes (0144).
- **`binder_identity_test.dart`** checks that a folder holding another binder than `binders.json` records is left out or Guarded and locked, and refuses closed writes.
- **`no_noted_auth_test.dart`** and **`no_noted_sync_test.dart`** fail if sign-in or sync code is reachable from the server.

## Steward tools (server 0.9.0)

A binder's steward (0239) uses its Organize code, issued from the binder's steward box. Every tool needs it as `code`. A steward box marked encrypted, or one with a recorded version so marked, is never decoded: while Noted is closed its own codes answer `bad_code`, and a code in the binder file it was moved to answers `busy` (`steward_info` says why).

Each box gives each steward a level, set in the box's menu ("Steward: Read / Write / Organize"): Read by default, Organize in a box the steward made. Write adds and changes content; Organize also reorders and restructures inside the box and moves or resizes the box. No level deletes anything. A level loosened on another computer is asked about on this one before it is used (`pending_approval` while Noted is closed).

| Tool | Does |
|---|---|
| `steward_info` | The rules, whether it writes while Noted is closed, its inbox, and the boxes it may write with their level (`confirmed: false` when not yet confirmed here) and each box's `revision` (task 7: the value `write_box` takes as `expect_revision`, and `edit_box` with `replace`); `replace_others: true` where the user allowed replacing text the steward didn't write |
| `list_binder` | The pages it reaches: Open or Privileged in effect, not locked. Without a code: the visible pages of the chosen binders (see "Chosen binders") |
| `read_inbox(status?)` | Its own entries and those addressed to it |
| `add_inbox_entry`, `update_inbox_entry`, `request_delete` | Inbox entries; a delete request is a button for the user, nothing is deleted |
| `create_page`, `rename_page`, `move_page` | Pages it reaches; a move never loosens access or box types. A page `create_page` makes has managed layout from its first bytes |
| `set_page_layout(page_id, layout)` | Switches a page it reaches to managed layout (`layout` is only `"managed"`; the user switches back, in Page settings) and brings in the boxes it may move: each adoptable box (what `move_box` allows) gets an area (`side` if `x >= 784`, else `full` if `width > 760`, else `main`) and its place in the flow by `(y, x, id)`, and no two of them intersect in the bytes written, also while Noted is closed (heights are then estimates until the page is opened). Pinned boxes, boxes with a layout this build can't read, sealed, encrypted and other boxes it may not move keep their bytes. Answer: `adopted`, `held` (Noted boxes still without a layout), `unconfirmed` (skipped: the level isn't confirmed on this computer) and `held_boxes` (ids `move_box` with `area` can bring in). A managed page is unchanged. With Noted running it is `busy` during a drag, a pen stroke or while one of those boxes is edited; an older app answers "Noted is older than its AI server and can't change a page's layout. Update Noted." Server 0.13.0 |
| `create_box(type?, content \| ops, view?, x?, y?, width?, height?, area?)` | A note box from markdown, a flow box (`type: "flow"`) from flow ops, shown as a roadmap by default (720 × 420), or an empty AI box (`type: "ai"`, 360 × 160; no `content`, `ops` or `view`). On a managed-layout page the box goes to `area` (`main` by default, `side` or `full`; `x` and the width are ignored, `y` is a hint at its place in the flow) and is placed below every box in its columns, a note with an estimated height that the app measures at open. The steward owns an AI box it makes (Organize) but cannot write its text: `edit_box` on it is `not_writable` |
| `request_writer_code(page_id, box_id, alias, label, permission, closed_writes)` or `request_writer_code(boxes)` | Asks the user, in Noted, to issue Writer codes for AI boxes the steward made (up to 12 in one request). `permission` (`append`, `edit` or `full`) and `closed_writes` (true or false) are required, per box. The user sees each box, label and setting and answers Allow or Deny. Each code replaces the box's earlier Writer codes and is approved on this machine. Needs Noted running |
| `edit_box(content, mode \| ops, expect_revision?)` | A note box (Write): `append`, or `replace` while its text is what the steward last wrote (other text: see "Replacing text the steward didn't write"). A flow box: its ops, all or none; Write adds items, links, statuses and lanes, changes item fields and sets the direction (`setDirection`), Organize also moves items and changes links, statuses and lanes; every change to an existing item carries `expect` with the values read; a removal is refused |
| `move_box(x?, y?, width?, height?, area?)` | Moves or resizes a box (Organize). On a managed-layout page a box the layout places keeps its layout: `area` sets its column area and `y` its place in the flow (`x`, `width`, `height` are ignored). `area` also brings a box with no layout (one the user dragged out, or one `set_page_layout` skipped) into the layout, replacing a malformed one: that area, its place from `y` or its own, one undo step; the answer names the `area` when the layout placed the box, and an app that doesn't is reported as older, but only for a box the saved page holds without a well-formed layout: an older app moving a layout box answers without `area` and is not older ("Noted is older than its AI server and didn't place the box in the layout. Update Noted.") |
| `rollover_box(page_id, box_id, reason, archive_page)` | Organize, on a note or AI box whose rollover setting allows it (`steward`, or `size` once over its limit; the user sets it in the box's menu; default: Steward-controlled for an AI box whose Writer is append-only, else Off). Copies the box's entries to a sealed SNAPSHOT box on the archive page (same binder), checks the copy from a fresh read, then removes exactly those entries from the live box. Entries added meanwhile stay; the box's id, codes and settings don't change. A crash leaves at worst a duplicate copy. A rollover refused after the copy may leave it on the archive page, and the answer says so; a code revoked in between answers `bad_code` while Noted runs, and `busy` with Noted closed. `steward_info` marks boxes over their size limit with `rollover_due`, and so does a write to one. Needs Noted 0.9 or later while Noted runs |

`create_box` and `edit_box` take `label` (`digest`, `source`, `snapshot` or `none`), which needs Organize in the box; `edit_box` with a label and no `content` or `mode` only labels. A label with an `expect_revision` is refused before anything is sent, and so is a `replace` without `content`; an empty `content` empties the box. Only the box's `noted.label` changes (file-format 4.1). While Noted runs, the label goes over the link as its own op, `set_box_label`: before an edit, so a refused label writes no content (a failed edit after it says "The label was set; the content wasn't written."), and after a create, so a refused label leaves the new box without it. An app without the op answers that it doesn't know it, and the server says "Update Noted to set labels." While Noted is closed, the server writes the label in the same write.

**Replacing text the steward didn't write.** Text is the steward's own when it last wrote it and still owns the box. For other text, the user allows it per steward and box: right-click the box, *Let NAME replace text I wrote* (*Stop NAME replacing text I wrote* ends it at any level), or *Steward: allow replacing text I wrote* on the Insert tab; no tool can. A steward with Write or Organize then replaces any text of that note box with `mode: "replace"` and the `expect_revision` it read. Without one the answer asks for it; with another one it is `stale` and names the current revision. While Noted runs, a replace of the steward's own text that names a revision is compared the same way. Replacing other text works only while Noted runs: closed, the server answers that Noted must be open for this. Switched on on another computer, Noted asks the user here first. A box being edited, with changes not saved yet (also ones waiting in recovery), encrypted, sealed or conflicted is refused. Before the replacement is saved, Noted keeps the old text on this device; the user puts it back with *Previous versions* in the same menu, for 30 days. The replaced text doesn't become the steward's own, so the next replace needs the right and the revision again. With an app that can't compare it, a call with `expect_revision` is not sent.

A sealed box (file-format 4.1) refuses `edit_box` (text, ops and label) and `write_box` with "This box is sealed, so it can only be read.", checked again on the exact bytes about to be replaced. Codes, the owner and steward levels in a sealed box's settings grant nothing, so `move_box` on it is `not_permitted` and `steward_info` doesn't list it.

A flow box is laid out by Noted: send items, links, lanes (groups) and an optional direction, never positions. In an Auto box (every box a steward creates is Auto, and `setLayout {layout: "auto"}` with Write turns it on, never off) an op that carries `pos` is refused with "This flow box lays itself out. Leave positioning to Noted: send items, links, lanes (groups) and an optional direction."; in a Manual box `pos` stays Organize, also on `addItem`. `pin` is the user's and is always refused; `create_box` with `pos` or `pin` is refused too. The AI text of a flow box always has a `Layout: auto \| manual · direction` line; its snapshot has it only when `layout` or `direction` is stored.

In a tracker (a flow box with a `tracker` member) `edit_box` also takes `propose {reason, ops}`: the ops are not applied but filed as a proposal in the binder file (Write; one `propose` per call; at most 50 open ones per binder, 64 KiB each; no removal and no exit confirmation). The answer holds the proposal's `proposal` id, and the same ops filed again answer the same id. The user approves or rejects it in Noted. With Noted closed `propose` is refused: "Open Noted to file a proposal, or add an inbox entry (add_inbox_entry)." Reading a tracker (`read_box`, `read_page`) lists its open proposals and those decided in the last 30 days with their state (open, out of date, applied, rejected) and, for out of date, why; `steward_info` counts them (`proposals`). Both read the binder file and its copies, work with Noted running or closed, and show nothing for a box the reader may not read; proposal text goes through the same link filter as the box text.

Flow ops are at most 1 MiB. A malformed list, an id in use or an `expect` that no longer holds is `bad_request`; a level too low is `not_permitted`, naming the level needed. Neither says what the box holds: "Item expectation failed.", "Status expectation failed." and "Flow expectation failed." name no value (read the box again). A retry that answers "id in use" means the earlier call landed. While Noted runs, flow writes go over the link as `create_flow_box` and `edit_flow_box`; an app without them answers that it doesn't know the op, and the server says Noted is older.

While Noted runs, the app decides and saves. While Noted is closed, the server checks the code against the steward box and the local approval and writes only when the steward box allows closed writes and the code was approved under that setting; otherwise the answer is `pending_approval`.

`request_writer_code` never answers a code (see "Code aliases"): the answer is `{codes: [{page, box, alias}], use}`, the alias saved on this computer. Each code is issued by publishing the page file first (nothing is changed in memory before), so an alias in the answer names a code the app found in the published file and saved under that alias; the box's earlier Writer codes stop working only once the published file holds the new one. A box whose publish isn't confirmed by the cutoff is answered `Not confirmed: check in Noted.`, with no alias. A box that changed while the user was asked, whose page could not be published, or that the app did not get to before the request's cutoff (45 s after it arrives, 5 s before the app's 50 s deadline) is `{page, box, refused, message}` instead (`busy` for a stall or the cutoff: ask again) and its earlier Writer code stays live. While a code is being issued for a box, changes to its settings and reads and writes with its codes answer `busy`. Refusals before any question: `not_permitted` (not a box the steward made, or one set to Read), `no_box`, `not_writable` (box type not allowed, or ask-before-write on with `closed_writes`), `conflict`, `bad_request`, `busy`. A Deny is `not_approved`, and the same code is not asked again for 30 seconds. A question still unanswered at the request's cutoff is closed and the request ends `timeout` with no cooldown; one still queued is never shown and the request ends `busy`. A stored Organize on a box that was loosened on another computer and not yet confirmed here is asked about first (a refusal is `not_permitted`). An app without the op answers that it is older.

## Code aliases (0272, server 0.14.0)

A user saves a code in Noted under a name (an alias); the AI passes the name as `code_alias` and never sees the code.

- **Store.** `aliases.json` in the server's own folder: `%LOCALAPPDATA%\Noted\mcp` on Windows, `~/Library/Application Support/Noted/mcp` on macOS, `${XDG_DATA_HOME:-~/.local/share}/noted/mcp` elsewhere; `--alias-dir` overrides it. Format `{"format":1,"aliases":{"<name>":{"code":"...","created":"..."}}}`, no byte-order mark; unknown keys are kept. Another format, or a file that can't be read, resolves nothing and is never overwritten. The file is restricted to the current user (an ACL on Windows, mode 600 elsewhere, folder 700). Names are 1 to 64 letters, digits, spaces, `-`, `_` or `.`, don't start with `noted_`, and match exactly after trimming.
- **Writers.** Only the app writes. A writer holds `aliases.json.lock` from the read to the rename, writes a restricted temporary file and renames it once; stale temporary files are removed under the lock. The app's sweep after its load takes the lock and does this even when no alias needs removing, because such a file holds every code.
- **The server only reads.** It resolves `code_alias` in one place, before the tool runs, retrying sharing violations for up to 1 s. Given both `code` and `code_alias`, the call is `bad_request`. A wrong-typed `code`, `code_alias` or `alias` is refused with a fixed text. An alias that resolves to nothing is replaced by a fresh well-formed code nobody holds, so the answer looks like a revoked code, and a name is never echoed or logged. When the call used an alias, an `expired` answer reads as `bad_code`. `bad_code` says: "The code or alias is not valid: it may be mistyped, revoked or expired. Ask the user to check it in Noted. Don't ask for a code in the chat."
- **Saving and removing** are in Noted: "Save for a local AI as..." beside each new code, and Remove beside each saved name in the connections lists. Revoking or retiring a code removes its aliases.
- **`request_writer_code`** names an `alias` for each box (required). The code never crosses the link: Noted saves it under the alias and the answer holds `alias`, to be passed as `code_alias`. The app lists `alias1` in its handshake `features`. A new server with an older app refuses the request and sends nothing ("Update Noted"); an older server with this app sends no alias and is refused ("Update the AI server"). If the alias can't be saved, Noted revokes the new code with a page write of its own and says so; if that fails too, the answer says a code nobody holds is left, to revoke in Noted.

## Chosen binders

The user can choose binders for the AI apps on this computer. The choice is a file, `local-grants.json`, in the folder of the code aliases. Only Noted writes it; the server reads it on every call. A file inside a binder grants nothing. A file that is missing, unreadable, of a newer format or not exactly the format gives no grants at all, and every tool then answers as if there were none.

- **A grant** holds the binder's id, its folder, the folder's identity (on Windows the volume and the folder's own id there, elsewhere the folder's inode), the permission, and the alias of a Reader code made for it. A folder counts when its path, its binder's id and its identity are the grant's. Elsewhere than on Windows a replacement that got the same inode isn't noticed. A volume that gives no such id (FAT, exFAT) can't be chosen.
- **Setup** is in Noted: Settings, Connect an AI, This computer. Each binder gets Nothing, Read, or Read and file to Inbox, with a project phrase if wanted. Save makes and approves a Reader code for a binder before it allows it, and revokes the code after the binder is taken away. The code's label is `AI apps on this computer`; the pattern of its alias (`Local reader` and 16 hex digits) is reserved, so no other code can be saved under one. A folder renamed since keeps its choice while it stays in the same parent folder. One that was moved or replaced gives nothing until it is allowed there again; its phrase is still asked for. The same screen has Disconnect all and copies the client configuration, which names the installed server only while that is the very file packaged with this Noted; otherwise it says to run `register-mcp.ps1`. A damaged file grants nothing and asks for no phrase; Start over keeps it beside a new, empty one.
- **Reads without a code** (`list_pages`, `read_page`, `read_box`, `search`) also cover the Privileged pages of a chosen binder. That Reader code stands behind each one, with the checks and the log entry of a code the AI gives; if it is refused, the Open pages are left. While Noted runs it is asked, and if it doesn't answer, the call gets the error a call with a code gets. Guarded pages stay unread. Links in an answer show the pages the call may read.
- **`list_binder` without a code** gives the visible pages of the chosen binders: `id`, `title`, `parent`, `order` and `binder` (its title).
- **A call that needs a code and has none** uses the saved alias that fits its target: approved, not expired or revoked, allowed to do it, in a chosen binder, on a page that isn't Guarded. With several, nothing is done and the answer is `{"status": "choose_alias", "aliases": [...]}`: pass one as `code_alias`. With none, or when the target's box id is on several pages, the answer is that of a call without a code. An alias or a code that was given is never replaced, and the aliases of the Reader codes above are never offered.
- **`project_key`**: a binder can be bound to a project's phrase. Without the right one the binder is either not there for any tool, also with a code, or read-only: nothing is changed and no code is issued. A wrong phrase and none get the same answer. The file holds a salted verifier, never the phrase.
- **Before an answer leaves**, the file, the folders, which binder each holds and whether it is locked, and the Reader codes are looked at again. If something changed, a read is answered anew; after three tries it is answered without grants, with every binding still in force. A change that rests on the choice (an alias picked for the call, or a code of a bound binder) carries its revision, compared again in the last step before the save, by Noted or, while it is closed, by the server; if it is another, nothing is changed and the answer says to try again. The request names it in `grants`, only to an app that lists `grants1` in its handshake `features`; an older app is sent nothing.
- A binder that wasn't chosen answers like one that isn't there, except for its Open pages and with a code. No phrase, code or alias is in an answer (aliases only in `choose_alias`) or in the log.

## Filing to an inbox

`file_to_inbox(entry_id, text, title?, binder?, project_key?)` adds one entry to the `Inbox.md` of a binder that was given Read and file to Inbox, without a code or an alias, whether or not Noted runs. The arguments and answers are those of the remote connector's tool. The server writes the file itself: Noted doesn't write it after making it.

- **Once.** `entry_id` is the AI's own id for the entry, shared by all AI apps on this computer. A retry with the same text answers `already_filed`, also after the entry was moved or deleted; with other text it files nothing. A finished id is remembered for 90 days, an unfinished one for good.
- **Answers:** `filed`, `already_filed`, `not_filed` (nothing was added, with the reason), `unknown` (it can't be told; call again with the same `entry_id`), `read_only`, `no_such_binder` (also for a binder that wasn't chosen), `ambiguous_binder` (two binders of that name, or a binder in two folders), `choose_binder`, `no_filing_access`, `invalid_arguments`.
- **What is written.** The file is read, moved aside, compared, and the new version published only where no file is; then it is read again. If it changed, that is repeated, up to five times. Bytes another program wrote meanwhile stay, at worst beside it as `Inbox-NOTED-MCP-<hex>.md`. A missing `Inbox.md` is made first. If a server ended between the two steps, the next filing puts the file it moved aside back, and a retry of the entry that was under way answers `unknown` if the entry isn't there; with several such files and no `Inbox.md` it files nothing.
- **What is left alone**, with `not_filed`: an `Inbox.md` without Noted's header that wasn't chosen as the inbox, of a newer Noted, not UTF-8, over 16 MB, not downloaded, a link or a folder, or named in other case.
- **Access** is looked at again in the last step before each write and before the answer: the choice, the folder, copies of the binder in other folders, the binder file, and the Reader code with its expiry. If it was taken back before a write, that write isn't made. A Guarded binder can be filed to; nothing is read there.
- **Receipts** are lines of the access log (`op` `inbox_receipt`): ids, hashes, the entry's time, line ending and label (the name the AI app gives, else `Local AI`), never its text or title. One is on the disk before the entry is sent; if it can't be written, no entry is filed (a missing `Inbox.md` may have been made by then, with its header alone). Noted keeps them when it trims the log.
- **One filing at a time** on this computer, under the log's lock. A lock that can't be had in five seconds is `not_filed`, or `unknown` when an earlier call may have added the entry.

## The remote connector (`noted_connector`)

`packages/noted_connector` is a second executable, for an AI that isn't on this computer, such as Claude on the web. It serves `list_pages`, `read_page`, `read_box`, `search` and `file_to_inbox` over HTTP (Streamable HTTP, 2025-11-25) behind OAuth, from binder folders in one folder of its computer or on OneDrive. It takes no codes and has no steward tools. `noted_mcp` is unchanged by it and never reaches it.

**What an AI sees.** Pages that are Open or Privileged in effect, in the binders its connection was given; no code is asked for. Guarded pages and locked binders are never served.

**Copies and folders that can't be read.** A page that more than one folder holds is given to no AI, and a folder counts for this even when its binder file is missing, not downloaded or not readable for now. Such a folder serves nothing itself. A folder that can't be listed may hold a copy of any page, so meanwhile no page is given: `list_pages` answers `ok` with none. An answer comes from one state of all the folders: they are read until two passes over all of them in a row are the same. Folders that never hold still answer `unavailable`. Two folders or two files with one name, and a page file with a backslash in its name, answer `storage_unavailable`. Meanwhile no binder can be allowed. A file that isn't downloaded is never fetched.

When two folders hold one binder, each connection keeps the one it was allowed in. A permission whose folder is gone gives nothing while several others hold the binder, and that connection then gets no page of any binder. While setup can't tell which of several folders a new permission is for, it names them and where each connection has the binder, and no other connection can be allowed it until one folder is left. The consent page allows no connection while such a permission is among those that new connections get. A permission for a folder whose binder file can't be read gives nothing until it can. A project phrase can be set as long as one of the folders can be read.

**Filing** works for binders on a personal OneDrive, when the server is started with `--onedrive-filing`: see [Filing on OneDrive](#filing-on-onedrive). Otherwise no inbox is written, and `file_to_inbox` answers `not_filed` with the reason: for a binder folder of this computer, a work or school account, without that option, and for another account than the one the option was given for. The one exception is an `entry_id` that was filed to OneDrive before filing was switched off: it still answers `already_filed`, or `unknown` while it isn't known whether it landed. The AI's instructions, setup and the consent page say what this server can do now, apart from what you allowed.

### Starting it

```powershell
dart compile exe packages\noted_connector\bin\noted_connector.dart -o noted_connector.exe
noted_connector init --data-dir DIR
noted_connector --data-dir DIR --binder-root DIR --public-origin https://noted.example.com [--change-requests=NOTEDDATA|no-noted-here] [--listen 127.0.0.1] [--port 8787]
noted_connector --data-dir DIR --storage onedrive --public-origin https://noted.example.com [--onedrive-filing [--onedrive-filing-account MARK]]   # NOTED_MS_CLIENT_ID is set
noted_connector health [--port 8787]
```

- `init` makes the data folder and prints the owner key once. The connector keeps only its hash. `replace-owner` prints a new one and ends the owner's sessions; connections stay. Both need the server stopped. `init` takes a new or empty folder.
- It speaks plain HTTP and listens on this computer only unless told otherwise. A tunnel or a proxy with a certificate gives it its public address and must pass the `Host` header on: another `Host` gets 421.
- The data folder holds the connections, the hashes and the access log. It must be outside the binder folder and can't be a binder's folder or in one; a folder that isn't right is refused before anything is made in it, the lock included. On macOS and Linux the connector makes it for its owner only (0700, files 0600) and refuses to start when others can open it. On Windows the rights of the folder above apply, so keep it in your user profile. The start says which folder it uses.
- One server at a time uses a data folder. A start stops when the disk doesn't keep a second one out, as some network disks don't. `health` ends with 0 when a server on this computer answers.
- A stop takes no new request and saves no further change, gives the running ones a moment to end, then lets the data folder go. A filing it cuts off is settled when the AI calls again with the same `entry_id`.

### Setting it up

At `/setup`, signed in with the owner key (30 minutes): choose the storage, what each binder gives new connections (nothing, read, or read and file), and optionally a project phrase per binder, with what a chat without it gets. Each connection can be given more or less, renamed or revoked. What takes access away is confirmed in a second step that says what stops. A change holds from the connection's next call; an answer or a filing that was under way when access was taken back is not given or written. Setup says when all pages of a binder are Guarded.

In Claude, add a custom connector with the address `https://noted.example.com/mcp`. The consent page shows who asks, who confirmed the name, where the answer goes, when it was asked and what the AI gets. Allow only what you started yourself, just now: someone could send you a link that began in their own Claude account. That such an answer isn't accepted there is up to Claude, which checks the `state` it gave out.

Claude's own callback and callbacks on this computer (Claude Code) are allowed; another app's callback address is added in setup.

### Change requests

A connection can ask for a change to an AI box. Nothing of a page is written: the request is a line in a queue file in the binder's folder (`docs/file-format.md`, section 12), for Noted to apply. **No Noted applies requests yet**, so what is queued stays waiting. Without the option below there are no such tools and nothing of this runs.

**The option**, for binder folders on this computer's disk:

| Start with | When | Then |
|---|---|---|
| `--change-requests=<Noted's data folder>` | Noted is installed on this computer | A request is added only while Noted doesn't run: the server takes the shared lock on `noted-running.lock` and holds it through the write, 5 seconds at most. While Noted holds it, or when it can't be told (no lock file too), the answer is `not_queued` |
| `--change-requests=no-noted-here` | No Noted runs on this computer | Nothing is asked. Refused at the start when Noted's usual data folder has a lock file |

It is refused with `--storage onedrive`: any device may have such a binder open, and the server can't know. If you say `no-noted-here` and a Noted does run over that folder, it and the server may change a queue file at the same time; what is then to be expected is a conflict copy beside the file, which is read too, not lost text.

**In a container** the lock works only where the folder is a mount of the same Linux host. Through a virtual machine (Docker on Windows or a Mac) a lock isn't seen: use only `no-noted-here` there, and only when that is true.

**The grant** is made on the setup page, for each connection and binder it may read: *nothing*, *May ask to add* (`append`) or *May ask to change* (every mode), and *Ask me each time*, on by default. Every connection, old and new, starts with nothing. Taking the read permission away takes it too. In a binder with a project phrase, only a call with the phrase may ask.

**The tools** are offered only to a connection that may ask somewhere.

- `request_change {page_id, box_id, mode, content, expect_revision?, entry_id, project_key?}`. Answers `queued`, `already_queued`, `not_queued` with the reason, `unknown`, or why the box takes no such request.
- `request_status {entry_id, project_key?}`. Answers `waiting`, `applied` with the revision, `rejected` with the reason, `not_queued`, `unknown`.

**What a request must meet**, checked on the files as read and again right before the write:

1. The grant stands.
2. The binder is in the folder that was allowed, in one folder only, and isn't locked.
3. The page is Open or Privileged, in one file, without a conflict copy beside it.
4. AI boxes are allowed there. The box is an AI box, not encrypted or sealed, without an open conflict.
5. The binder and the box allow writes while Noted is closed, and the box doesn't ask before each write.
6. The grant and the box's Writer permission cover the mode.
7. With `expect_revision`, the box still has that revision.

What fails at 1 to 4 answers `no_such_box` (`unknown` for a retry and for `request_status`). 5 to 7 answer `not_allowed`, `not_permitted` and `stale`.

The same `entry_id` is never queued twice. The server keeps a receipt before it sends, without the content, for 90 days after a result was seen; one without a result is kept. The access log has a line before a request is sent and one with the outcome, with the box, never the content or the `entry_id`. A retry of a request that was seen landed is answered as such whatever Noted's lock, points 5 to 7 or a queue file or folder it can't judge show then. One that landed, or may have, never answers `not_queued`. A queue file that can't be judged (`docs/file-format.md`, section 12) makes new requests of that binder `not_queued`.

### Binders on OneDrive

The server needs an app registration of your own at Microsoft, for personal and work accounts, with public client flows allowed. Its id goes in `NOTED_MS_CLIENT_ID`; there is no app secret.

In setup, choose OneDrive as the storage, sign in, then choose the binder folders. The sign-in shows a code to enter at Microsoft's page, on any device. The refresh token is stored in the data folder, each new one on disk before the old one is dropped. A work or school account can be read, but nothing will be filed there.

**Keep the data folder and its backups private.** Anyone who can open it can read the copies. With the sign-in in it they can also read, change and delete everything in this OneDrive, whether filing is on or off.

- **The copy.** The chosen folders are copied to `cache` in the data folder: the binder files and pages, never attachments. All of them are copied, whatever connections were given, because a page that is in two folders must be known. A copy of a page in a folder that isn't chosen isn't seen: a restriction set only there doesn't hold here. The server's copy takes twice the size of the binder's page files on the disk. Nothing in it is written back to OneDrive.
- **A call** first asks OneDrive for changes and waits at most three minutes. A page that got a restriction on OneDrive is read no more from then on.
- **Out of reach.** The answer comes from the copy, however old, and says when it was made and that later changes, new restrictions included, aren't in it. A copy whose last round didn't finish is never served: the call answers `storage_unavailable`. So does every call while Microsoft takes no sign-in, until the owner signs in again.
- **Refused.** When Microsoft refuses to list a chosen folder, or the sign-in for it, every call answers `storage_unavailable`, also offline and after a restart, until a later listing of that folder for its copy: the others may hold a copy of a page that is restricted in it. A refusal met while filing counts too, and ends the calls that run. Too many requests, a fault at Microsoft and no network aren't refusals. The refusal is written beside the folder's copy as soon as Microsoft's answer is here; when that can't be done (a full disk), the copy is deleted instead. When neither can be done, nothing is served while the server runs, and each refresh tries both again. The refusal is then known only until a restart: a server doesn't start in a data folder it can't write, but one that starts and still can't reach OneDrive serves the old copy, with its age.
- **Several folders** are read as they were at one moment. A folder counts as unchanged between two looks only when OneDrive names no item in it, not even a removed one. A page that passes through a folder in between without OneDrive ever naming it isn't noticed.
- **Removed on OneDrive, removed here**, however many at once: the server has nobody to ask.
- **Sign-out**, another account, or a folder that isn't chosen any more ends what is served from it at once, then deletes its copy. Only files the server made are deleted; anything else stays and is named in setup. Another account starts with no folders, permissions or project phrases, and so does another storage; the same account signed in again goes on with its own.

### Filing on OneDrive

`--onedrive-filing` is off by default, because Microsoft doesn't document every answer it relies on. Check them on your account first, from `packages/noted_connector`, with a scratch folder that has no `Inbox.md`: `dart run tool/graph_probe.dart "FOLDER"`. With `--data-dir DIR` before the folder it goes on only with the account that data folder is signed in to, and with `--account MARK` only with the account and drive of that mark (below), which is how `deploy/noted` runs it. It asks you to sign in and writes only that folder's `Inbox.md`, over nothing but its own. It can't delete a file, so near the end it asks you to delete and rename that one by hand. It stops at the first check that fails: leave filing off then.

`--onedrive-filing-account MARK` keeps filing to the one account and drive that passed, looked at again right before each write, also after a new sign-in and a restart. MARK is a hash of the two, which `deploy/noted` keeps from the probe and always gives. Without it, filing is on for whichever personal account is signed in: run the probe again when you change the account.

- **What is written.** Only the `Inbox.md` directly in the folder of a binder the connection may file to. Each filing reads it from OneDrive, adds one entry and replaces it only if it is still the version that was read, up to five times. A missing one is made first. Copies of it are never touched, and don't stop a filing.
- **What is left alone**, with `not_filed`: an `Inbox.md` that isn't the binder's inbox (no header, and not chosen in Noted), of a newer Noted, not UTF-8, full (16 MB), not a file, or named in other case.
- **The answers.** `filed` and `already_filed` are given only after the entry was seen in the file or its receipt says so. `not_filed` means nothing of it was or will be written. `unknown` means it may have been: the AI calls again with the same `entry_id`, which adds nothing twice. An entry that isn't in a file others have changed since stays `unknown`, and the user looks.
- **Access that is taken back** (a revoked connection, a removed binder, sign-out, another account) holds until the last request, the one that changes the inbox, is sent.
- **A binder that moved.** Each permission, and each default for new connections, is for the folder the binder was in when the owner gave it. A connection files only there. Where the binder is read from another chosen folder, that connection only reads, until the binder is back in that same folder or the owner allows filing for it where the binder is now. A new folder with the old one's name isn't it. A new default changes no connection. Setup and the consent page name both folders, what holds now, and the filing permission that is kept for the first one. They name a folder that is empty, gone or not chosen any more by its last known name: a new name is known once one of these pages was opened. A removed folder's name is kept in the data folder while something is allowed in it.
- **Right before the commit** the server reads the folder's binder file on OneDrive once more. Unless it is the one the call was decided by, byte for byte, nothing is written. No condition can span two files: a change to the binder file in the moment between that look and the commit isn't noticed.
- **Out of reach**, nothing is filed: restrictions made meanwhile can't be known.
- **Receipts.** The data folder keeps one per filing until its connection is revoked. A receipt has the entry's text only while the outcome is open, but the text stays on the disk longer, with no fixed end. The first start after the filing moves the journal's old rows to `state.v1.previous.jsonl`; that file is replaced only by a start that follows another change, so without one it stays. A damaged journal that was kept (`state.v1.damaged-1.jsonl` and so on) is never deleted. Revoking the connection removes the receipt, not these. They can keep a removed folder's name in the same way.

### In a container

On Linux x64 with Docker Engine 28 or later, `packages/noted_connector/deploy/noted install` does all of this, with a tunnel, checks, backups and updates: [its page](../packages/noted_connector/deploy/README.md) says how, and [STATES.md](../packages/noted_connector/deploy/STATES.md) what each command does in each state.

By hand, for Linux x64. No image is published; build it from the root of the repository:

```sh
docker build --platform linux/amd64 -f packages/noted_connector/Dockerfile -t noted_connector .
docker volume create noted-data
docker run --rm --log-driver none --network none \
  --read-only --cap-drop ALL --security-opt no-new-privileges --memory 512m \
  -v noted-data:/data noted_connector init --data-dir /data
docker run -d --name noted --restart unless-stopped --stop-timeout 30 \
  --read-only --cap-drop ALL --security-opt no-new-privileges --memory 512m \
  --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
  -v noted-data:/data -p 127.0.0.1:8787:8787 -e NOTED_MS_CLIENT_ID=ID \
  noted_connector --data-dir /data --storage onedrive --public-origin https://noted.example.com --listen 0.0.0.0
```

`--onedrive-filing`, and `--onedrive-filing-account MARK` with it, go at the end.

It runs as user 10001, who owns the volume, and has no shell. The volume holds the connections, the refresh token and the copies in the clear. Whoever has it or a backup of it can read, change and delete everything in this OneDrive: keep it on a disk of the computer, and don't share it. For `replace-owner`, stop the container and run it as `init` above. A request's body has 30 seconds to arrive whole, however it trickles; then the answer is 408 and the connection is closed.

### How it protects itself
- **Tokens.** An access token lasts an hour, a code five minutes and one use. PKCE (S256) and the `resource` are required. A refresh gives a new pair; repeating the last refresh gives the same pair, and using an older one ends the connection's tokens. Only hashes are stored.
- **The journal.** Every change is a row in a hash chain, flushed before it counts. A start repairs only what was never confirmed (one torn last line) and keeps the damaged file; anything else that doesn't fit stops the start and changes nothing, not even that line. A store of the older format, whose permissions named no folder of their own, is refused and left as it is: start with a new data folder.
- **Microsoft.** With OneDrive it contacts `login.microsoftonline.com` and `graph.microsoft.com`, and without a token the addresses Graph gives for a file's content. Only the first gets the refresh token, and only the second the access token. The sign-in allows writing any file; the server sends no other write than those of an `Inbox.md`, and never repeats one by itself.
- **The other address it contacts** is a client's metadata address: HTTPS, public addresses only, all checked and then connected to in turn without asking the name again, no redirects, 64 KiB, 5 seconds.
- **The access log** (`access-log.jsonl`) has the time, connection, tool, binder and outcome of each tool call, refused ones too, never what was sent, a page's text, a phrase or a token. The binder is the one that was read. A call that can't be logged gives nothing.
- **Project phrases** are worked out two at a time, connections taking turns; nothing is refused for coming often.
- **A long answer** is cut to what Claude takes and names the boxes that are cut or missing, to be read with `read_box`. The rest of a single box that is too long can't be read here.

Tests, in `packages/noted_connector/test`: `client_test.dart` runs a client from its first 401 to a filing and through a restart, `security_test.dart` the races and the search for secrets in every output, `invariant_test.dart` pins which library may open a socket or write a file, and `onedrive_test.dart` and `filing_test.dart` run against a fake Microsoft. `slow_test.dart` sends bodies that never end. `.github/scripts/connector_container.sh`, a CI job, runs `container_client.dart` against the container without a network. `deploy/deploy_test.sh` runs every command of `deploy/noted` against a fake `docker`, stopped at each step too, and `deploy/deploy_container.sh`, a CI job, against the real one.
