A test build of Noted {VERSION}, made from commit {COMMIT}. Noted has had little testing by others: keep a backup of your notes. To report a problem, choose **Help > Report a problem** in Noted, or open an [issue](https://github.com/NDouve/Noted/issues). On a phone or tablet, tap the gear (Settings), then **Report a problem**. There you can only copy the report, not save it.

**Windows 10 or 11 (64-bit):** download `Noted-setup-{VERSION}.exe` and follow [Try Noted](https://github.com/NDouve/Noted/blob/{COMMIT}/docs/testing/try-noted.md). It explains the warning Windows shows, what to try, how to report a problem and how to remove Noted.

| File | For |
|---|---|
| `Noted-setup-{VERSION}.exe` | Windows: installs Noted for you only, no administrator needed |
| `Noted-windows-x64-{VERSION}.zip` | Windows, without installing: unzip it and start `noted.exe` |
| `Noted-macos-{VERSION}.zip` | macOS 12 or later. Not signed: macOS blocks it until you allow it in System Settings, Privacy & Security |
| `Noted-android-{VERSION}.apk` | Android 8 or later. Signed with a debug key, which can differ from build to build: a later test build may refuse to install over this one, and removing the app deletes the notes kept on the device |

The Windows and macOS files aren't signed. The Android file's debug key doesn't show who made it. To check that a download is the file made here, compare its SHA-256 with the list below. In PowerShell: `Get-FileHash <file>`.
