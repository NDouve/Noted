# Noted
An open-source, OneNote-style notebook for Windows, macOS, iPad and Android, built with Flutter. Pages are freeform canvases; everything on a page is a box. Notes are plain files in a folder you choose.

Noted has had little testing by others: keep a backup of your notes. To report a problem, choose **Help > Report a problem** in Noted, or open an [issue](https://github.com/NDouve/Noted/issues). On a phone or tablet, tap the gear (Settings), then **Report a problem**. There you can only copy the report, not save it.

## What works
- Pages and subpages, binders, templates, search, dark mode.
- Note boxes (tables, formulas, equations, links), drawing boxes, image and file boxes.
- Sync on desktop through a folder kept by a cloud client (OneDrive, iCloud Drive, Google Drive, Nextcloud), with conflicts merged box by box and unsaved edits kept in recovery.
- AI boxes that an AI app reads and writes through Noted's MCP server, with per-page access levels.

Mobile builds keep notes on the device. iPad and Android can also pull a OneDrive or WebDAV folder, read-only; iPad can use an iCloud Drive folder.

## Builds
There is no public build yet.

On every push and pull request, CI (`.github/workflows/ci.yml`) runs analyze and tests and builds Windows, and `mac-builds.yml` builds macOS; pushes to `main` also build an Android `.apk` (CI) and an unsigned iOS `.ipa` (`mac-builds.yml`). A manual CI run makes all four. Download them from the run's Artifacts (kept 14 days). A nightly workflow also builds macOS and the `.ipa`.

`.github/workflows/release.yml`, started by hand, makes a draft test release of a commit whose CI is green: a Windows installer and zip, and with the platforms set to `all` also a macOS zip and an Android `.apk`. The Windows and macOS files are not signed. The `.apk` is signed with a debug key. [Try Noted](docs/testing/try-noted.md) says how to install one, what to try and how to remove it.

On iPad, the Noted folder shows in the Files app under On My iPad > Noted, so notes can be copied off by hand.

Licensed under MPL-2.0.
