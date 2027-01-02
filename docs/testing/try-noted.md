# Try Noted on Windows

Noted is a notebook: each page is a large sheet you put boxes on, with text, drawings, pictures and files.

**Noted has had little testing by others: keep a backup of your notes.** They are plain files; "Where your notes are", below, says which folders to copy. If something goes wrong, choose **Help > Report a problem**.

You need Windows 10 or 11 (64-bit). You don't need an administrator password or an account.

## Install

1. On the release's page, download the file that starts with `Noted-setup`.
2. Open it. Windows will probably show a warning first: see below.
3. Choose **Install**, then **Finish**. Noted is in the Start menu.

To update, choose **Update** at the top right of Noted when it is there. Noted saves, closes, installs the newer version and opens again. It asks GitHub for the newest version shortly after it starts, and then once a day while it is open; **Settings > Check automatically** turns that off, and **Help > Check for updates** asks at once. You can also close Noted and install the newer file as above. Your notes and settings stay.

### The blue warning

Windows shows **"Windows protected your PC"** and says the publisher is unknown. It does this for a program without a signature that few people have downloaded. Noted has no signature yet. The warning doesn't mean that Windows found something harmful.

If you got the file from Noted's release page on GitHub, choose **More info**, then **Run anyway**. If you got it anywhere else, delete it.

- If your browser holds the download back, choose to keep it.
- If Windows says **Smart App Control** blocked it, there is no "Run anyway". Don't turn Smart App Control off for this; wait for a signed build.
- On a work or school computer the choice may be missing. Use another computer.

## What to try

The first time, Noted offers its guide: choose **Open the sample**, or later **Help > Getting started** (**Getting started: new copy** opens a fresh one). Then:

- **Write:** make a page with **Ctrl+N**, click an empty spot and type. Make a list and a table. Move the box, and make it wider.
- **Draw and add:** draw something. Drop a picture from a folder onto the page, or paste one.
- **Organise:** make a binder, a page in it, and a page under that page.
- **Find:** press **Ctrl+Shift+F** and search for a word you wrote.

## Known limits

- Two computers can share notes only through a folder that a program such as OneDrive keeps in step.
- Binders can't have passwords yet.

## Where your notes are

- `%APPDATA%\Noted`: your pages, binders, settings, and edits kept for recovery
- `%LOCALAPPDATA%\Noted`: small working files
- `%APPDATA%\org.noted`: only there if you signed in to an account or used encrypted boxes
- Any folder you chose for a page or a binder

To open one, press **Windows+R** and paste it. For a backup, close Noted and copy the first one and the folders you chose.

## Report a problem

1. In Noted, choose **Help > Report a problem**. It shows a short text about your version and settings, and recent errors. It holds no notes, page titles, file names or folder names. Noted never sends it by itself.
2. Copy or save it, and choose **Open the issue page** (you need a GitHub account).
3. Add one or two sentences: what you did, what happened, what you expected.

The issue page is **public**. Leave names and private things out of what you write, and look at a screenshot before you add it.

If Noted doesn't start, open an [issue](https://github.com/NDouve/Noted/issues) with a screenshot of what you see.

## Remove Noted

1. Close Noted.
2. Open **Settings > Apps > Installed apps** (on Windows 10, **Apps & features**), find **Noted**, and choose **Uninstall**.

Your notes stay on your computer. To delete them too, first check that you don't need them. Then:

- Delete the folders `%APPDATA%\Noted`, `%LOCALAPPDATA%\Noted` and `%APPDATA%\org.noted`. They are Noted's own.
- Don't delete a folder you chose yourself if it holds anything else. Delete only what Noted put there:
  - files ending in `.canvas` and folders ending in `.assets`, when the name starts with 16 digits and letters from a to f: your pages, and their pictures and files
  - files whose name starts with `noted-binder` and ends in `.json`: the binder
  - `Inbox.md`, if you used the binder's inbox
