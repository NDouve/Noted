// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What Dismiss and File say when the binder file's `inboxState` is from a
/// newer Noted.
const String inboxStateNewerText =
    'The inbox state is from a newer Noted. Update Noted.';

/// What Dismiss and File say when the `inboxState` member can't be used.
const String inboxStateUnreadableText =
    "The binder's inbox state can't be read, so Noted leaves it as it is.";

/// What a job says when its binder is gone or the notebook was disposed.
const String inboxUnavailableText = 'That binder is not available.';

/// What a refused page write says when the page's settings can't be read.
const String inboxSettingsUnreadableText =
    "The page's settings can't be read now. Try again.";

/// What the page says while `Inbox.md` is set aside (0131) and tidy puts it back.
const String inboxPutBackText = 'Inbox.md is being put back.';

/// The same while tidy is off: nothing in Noted puts it back.
const String inboxSetAsideText =
    'Inbox.md is set aside under another name. If it stays so, rename it back to Inbox.md.';

/// What the page says when File's box was not found again.
const String inboxBoxGoneText = 'The box is gone; nothing was filed.';

/// What File says when the page can't be read right after the box was written.
const String inboxFiledUnconfirmedText =
    'The box is on the page, but the page could not be read to confirm it. '
    'File it to the same page again when the page can be read.';

/// What File says when the save failed after it may have put the box on the page.
const String inboxFiledUnsureText =
    "The box may be on the page, but the save couldn't be confirmed. "
    'File it to the same page again when the page can be read.';

/// What "Use Inbox.md as the inbox" says when the file is no longer the one it
/// was offered for.
const String inboxAdoptStaleText =
    'Inbox.md has changed, so it was not set as the inbox. Look at it again.';
