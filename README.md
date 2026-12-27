# Noted
An open-source, OneNote-style notebook for Windows, macOS, iPad and Android, built with Flutter. Pages are freeform canvases; everything on a page is a box. Notes are plain files in a folder you choose.

## What works
- Pages and subpages, binders, templates, search, dark mode.
- Note boxes (tables, formulas, equations, links), drawing boxes, image and file boxes.
- Sync on desktop through a folder kept by a cloud client (OneDrive, iCloud Drive, Google Drive, Nextcloud), with conflicts merged box by box and unsaved edits kept in recovery.
- AI boxes that an AI app reads and writes through Noted's MCP server, with per-page access levels.

Mobile builds keep notes on the device. iPad and Android can also pull a OneDrive or WebDAV folder, read-only; iPad can use an iCloud Drive folder.

## Builds
CI (`.github/workflows/ci.yml`) runs analyze and tests and builds Windows on every push and pull request; pushes to `main` also build an Android `.apk`. "Mac builds" (`.github/workflows/mac-builds.yml`) builds macOS on every push and pull request; pushes to `main` also build an unsigned iOS `.ipa`. Download them from each run's Artifacts (kept 14 days). A nightly workflow also builds macOS and the `.ipa`.

`.github/workflows/release.yml`, started by hand, makes a draft test release of a commit whose CI and Mac builds are green: a Windows installer and zip, and with the platforms set to `all` also a macOS zip and an Android `.apk`, none of them signed. Testers follow [docs/testing/tester-guide.md](docs/testing/tester-guide.md).

On iPad, the Noted folder shows in the Files app under On My iPad > Noted, so notes can be copied off by hand.

Licensed under MPL-2.0.
