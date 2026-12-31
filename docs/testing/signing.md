# Signing

## Update files
Installed copies take an update only when its `noted-update.json` is signed (Ed25519) by one of two keys built into them, in `app/lib/src/update/update_keys.dart`:

- the key in use: the secret `UPDATE_SIGNING_KEY` of the GitHub environment `release-signing`, which only `main` may use;
- the spare: a file outside GitHub that opens only for the maintainer's Windows account on the PC that made it (DPAPI). If that account or PC is lost, so is the spare.

The Test release workflow signs; a dry run uses a key made for that run.

### Making the keys, once
On GitHub, make the environment `release-signing` (Settings, Environments) with deployment branches: selected branches, `main` only. Then, after `flutter pub get`, with `gh` signed in:

```powershell
.\app\scripts\update-keys.ps1 -SparePath <a new file outside any repository>
```

Commit `update_keys.dart`. Until then no release can be made outside a dry run.

### Withdrawing a bad build
Publish a higher build number. Installed copies never go back to an older one, and removing the release doesn't reach those that have it. Don't delete its tag, so that the number isn't used again.

### Changing to the spare
If the key in use is lost or leaked, store the spare as the secret, on the PC that holds it:

```powershell
Add-Type -AssemblyName System.Security
$spare = [Text.Encoding]::ASCII.GetString([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes('<spare file>'), $null, 'CurrentUser'))
$spare | gh secret set UPDATE_SIGNING_KEY --env release-signing --repo NDouve/noted
Remove-Variable spare
```

Then publish a higher build. Installed copies accept it.

A leaked key stays accepted until a copy has a build without it. That build needs a new spare beside the old one, now in use; no script makes one yet.

## Windows signing
Not set up: the installer and the programs are unsigned, so Windows shows "unknown publisher". This page says what signing through the SignPath Foundation, free for open-source projects, needs. The conditions are those of [signpath.org/terms](https://signpath.org/terms), read on 2026-12-24 (the page calls its code of conduct a draft).

### What the project must meet
| Condition | Noted |
|---|---|
| Already released in the form to be signed | not yet: the first public build comes first, unsigned; the application goes out right after it |
| Maintained and documented | yes |
| Described on its download page | the README and the release notes |
| An uninstaller | the installer makes one |
| An OSI-approved licence, no proprietary code; system libraries may be included | MPL-2.0. Microsoft's Visual C++ runtime files are shipped beside the program as system libraries |
| Others' unsigned libraries may sit in a signed installer, but aren't signed with this certificate | to do in the signing step: sign only Noted's own files |
| Every signed file carries the product name and one product version | not yet: see below |
| A "Code signing policy" section on the home page, linked from the download page, with SignPath's credit line, the roles and their members, and a privacy statement | missing |
| Two-step sign-in for every member, on GitHub and SignPath | the maintainer's to check |
| Every release approved by hand | to set up with the signing step |

The certificate is the Foundation's, so Windows shows "SignPath Foundation" as the publisher. The Foundation may refuse a project. A signature doesn't promise that the blue warning goes away at once: Windows also counts how well known a file and its signer are.

### Product name and version
| File | Product name | Product version |
|---|---|---|
| `noted.exe` | `noted` | as in `app/pubspec.yaml`, like `0.1.0+1` |
| The installer | `Noted`, Inno Setup's default (`AppName`) | like `0.1.0-build1`, Inno Setup's default (`AppVersion`) |
| `noted_mcp.exe` | none | none |

All three have to carry the same two values before applying. `noted.iss` sets neither, and `dart compile exe` gives `noted_mcp.exe` none. The product name and version of `noted.exe` come from `Runner.rc`, whose name must stay (it names the folder that holds stored sign-ins).

### What only the maintainer can do
1. Publish the first build, unsigned.
2. Apply on signpath.org, and turn on two-step sign-in.
3. Install SignPath's GitHub app on the repository, and add its token as an Actions secret.

### What changes in the build
The product name and version above. In `windows-installer.yml`: sign `noted.exe` and `noted_mcp.exe` before the installer is made, then the installer and its uninstaller, and check the signatures before the upload. The SHA-256 sums are made after that.
