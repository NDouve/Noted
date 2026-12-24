# Signing the Windows files

Not set up: the installer and the programs are unsigned, so Windows shows "unknown publisher". This page says what signing through the SignPath Foundation, free for open-source projects, needs.

*Unverified:* taken from search excerpts of `signpath.org/terms.html` on 2026-12-24; the page itself couldn't be opened. Read it before applying.

## What the project must meet
| Condition | Noted |
|---|---|
| An OSI-approved licence, no commercial dual licence | MPL-2.0 |
| No proprietary parts | to check: Microsoft's Visual C++ runtime files are shipped beside the program. Ask SignPath, or leave them unsigned |
| Maintained, and **already released** in the form to be signed | not yet: the first test releases come first, unsigned |
| Described on its download page | the README and the release notes |
| A "Code signing policy" on the home page, with SignPath's own sentence, the team roles and a privacy statement | missing |
| Two-step sign-in for every team member, on GitHub and SignPath | the maintainer's to check |
| Named authors, reviewers and approvers; each release approved by hand | one person can hold all three: to confirm |
| Built from the public source by an automated build | `release.yml` |

The certificate is the Foundation's, so Windows shows "SignPath Foundation" as the publisher. The Foundation may refuse a project. A signature doesn't promise that the blue warning goes away at once: Windows also counts how well known a file and its signer are.

## What only the maintainer can do
1. Publish at least one unsigned test release.
2. Apply on signpath.org, and turn on two-step sign-in.
3. Install SignPath's GitHub app on the repository, and add its token as an Actions secret.

## What changes in the build
In `windows-installer.yml`: sign `noted.exe`, `noted_mcp.exe` and Noted's own DLLs before the installer is made, then the installer and its uninstaller, and check the signatures before the upload. The SHA-256 sums are made after that.
