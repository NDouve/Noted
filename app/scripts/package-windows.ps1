# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Packages the Windows release build as a zip that runs on another PC by
  copying it over.

.DESCRIPTION
  Builds the release (unless -SkipBuild), copies it into
  app\build\package\Noted, adds the Visual C++ runtime DLLs the exe and
  plugins import (msvcp140.dll, vcruntime140.dll, vcruntime140_1.dll,
  app-local deployment from this machine's System32), the MCP
  server (noted_mcp.exe, compiled from packages\noted_mcp), the shortcut
  and MCP registration scripts and a README, and writes
  app\build\Noted-windows-x64.zip.

  It also copies noted_mcp.exe to %LOCALAPPDATA%\Noted\mcp, the copy that
  register-mcp.ps1 registers with Claude, so sessions do not hold the build
  output. The copy is replaced even while Claude sessions run it: the running
  file is renamed aside (noted_mcp.old-*.exe, deleted by a later install once
  nothing runs it) and the new one moved in; running sessions keep the old
  server, new ones start the new one. The new copy is checked (hash, and it
  must answer as the server of the version in packages\noted_mcp\pubspec.yaml)
  before anything is renamed. If the copy cannot be refreshed, the old one is
  kept (with a message) and the zip is still built. If a process holds the exe
  in the build output,
  the server is compiled to app\build\noted_mcp.new.exe instead and the held
  file is left alone.

  If a running noted.exe holds the release exe in the build output (the build
  cannot replace it, and the process is never stopped), the build runs in a
  temporary detached worktree of HEAD (uncommitted changes are not included),
  its outputs are copied to app\build\package\Release-fresh, and the worktree
  is removed. The zip is written to the usual path.
.PARAMETER LocalAppData
  The %LOCALAPPDATA% whose Noted\mcp gets the copy (default: the environment's).
.PARAMETER UpdateTest
  The build the installer test updates from: NOTED_UPDATE_TEST
  (<base64 public key>|http://127.0.0.1:<port>) is built in, the folder is staged
  in app\build\package-test\Noted, and no zip or MCP copy is made. Never for a
  build that is given to anyone; without this switch the script refuses to run
  while NOTED_UPDATE_TEST is set, and to package a build that has the hook (one
  this switch left in the build output, with -SkipBuild).
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File app\scripts\package-windows.ps1
#>
[CmdletBinding()]
param(
  [switch]$SkipBuild,
  [string]$LocalAppData = $env:LOCALAPPDATA,
  [switch]$UpdateTest
)

$ErrorActionPreference = 'Stop'

# The test hook trusts another key and server, so it gets in only on request.
if ($env:NOTED_UPDATE_TEST -and -not $UpdateTest) {
  throw 'NOTED_UPDATE_TEST is set: a build that ships must not have it. Unset it, or pass -UpdateTest for a test build.'
}
if ($UpdateTest -and (-not $env:NOTED_UPDATE_TEST -or $SkipBuild)) {
  throw '-UpdateTest needs NOTED_UPDATE_TEST and a build of its own (no -SkipBuild).'
}

. (Join-Path $PSScriptRoot 'mcp-install.ps1')

$app = Resolve-Path (Join-Path $PSScriptRoot '..')
$release = Join-Path $app 'build\windows\x64\runner\Release'
$stage = Join-Path $app 'build\package\Noted'
if ($UpdateTest) { $stage = Join-Path $app 'build\package-test\Noted' }
$zip = Join-Path $app 'build\Noted-windows-x64.zip'

# True while a process has the file open (a running exe): opening it for write
# with no sharing fails then.
function Test-FileHeld([string]$Path) {
  try { [IO.File]::Open($Path, 'Open', 'Write', 'None').Dispose(); return $false } catch { return $true }
}

# Throws unless the build in $Release is one that may ship. A -UpdateTest build
# lands in the same folder, where -SkipBuild would find it. Its hook is known by
# two strings only update_test_hook.dart has. The binder's file name is in every
# build: an app.so without it was not read as it should be, and proves nothing.
function Assert-NoUpdateTestHook([string]$Release) {
  $so = Join-Path $Release 'data\app.so'
  $again = 'Run package-windows.ps1 without -SkipBuild, which builds it again.'
  # Latin-1: a character for each byte.
  try { $text = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($so)) }
  catch { throw "$so can't be checked for the update test hook ($($_.Exception.GetBaseException().Message)). $again" }
  foreach ($marker in 'NOTED_UPDATE_TEST_DIR', 'noted-update-test-hook') {
    if ($text.IndexOf($marker, [StringComparison]::Ordinal) -ge 0) {
      throw "The build in $Release holds the update test hook, which trusts a test key: it must not ship. $again"
    }
  }
  if ($text.IndexOf('noted-binder.json', [StringComparison]::Ordinal) -lt 0) {
    throw "$so can't be checked for the update test hook: it has none of the app's own strings. $again"
  }
}

# The version the MCP server must report (V): the version: line of its
# package's pubspec.yaml in $AppFolder's repository. It throws when there is
# none: no server is compiled, installed or packaged without a version to check
# it against.
function Get-McpPackageVersion([string]$AppFolder) {
  Get-McpExpectedVersion -Exe '' -Pubspec (Join-Path $AppFolder '..\packages\noted_mcp\pubspec.yaml')
}

$mcpDone = $false
$version = $null
$mcpVersion = $null
if (-not $SkipBuild) {
  # A running noted.exe in the build output blocks the build (the linker cannot
  # replace it) and the process must not be killed. Then build HEAD in a
  # temporary detached worktree and take the outputs from there; the running
  # exe and the build output it runs from are left alone.
  $tree = $null
  $buildApp = $app.Path
  $pushed = $false
  $releaseExe = Join-Path $release 'noted.exe'
  if ((Test-Path $releaseExe) -and (Test-FileHeld $releaseExe)) {
    $repoRoot = [IO.Path]::GetFullPath(((git -C $app rev-parse --show-toplevel) | Select-Object -First 1).Trim())
    $appFull = [IO.Path]::GetFullPath($app.Path)
    if (-not $appFull.StartsWith($repoRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "$appFull is not inside the repository at $repoRoot" }
    $appRel = $appFull.Substring($repoRoot.TrimEnd('\').Length + 1)
    $tree = Join-Path ([IO.Path]::GetTempPath()) ('noted-pkg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    Write-Host "A process holds $releaseExe (the app is running). Building HEAD in a temporary worktree at $tree instead; the running app is not touched."
    if (git -C $repoRoot status --porcelain --untracked-files=no) {
      Write-Host 'Note: uncommitted changes are NOT in this package; it is built from the last commit (HEAD).'
    }
  }
  try {
    if ($tree) {
      git -C $repoRoot worktree add --detach $tree HEAD
      if ($LASTEXITCODE -ne 0) { throw "git worktree add failed ($LASTEXITCODE)" }
      $buildApp = Join-Path $tree $appRel
    }
    Push-Location $buildApp
    $pushed = $true
    # Microsoft sign-in is built in only when NOTED_MS_CLIENT_ID is set (the
    # id is never committed); without it the build hides sign-in.
    $defines = @()
    if ($env:NOTED_MS_CLIENT_ID) { $defines += "--dart-define=NOTED_MS_CLIENT_ID=$env:NOTED_MS_CLIENT_ID" }
    # The commit the build is made from: NOTED_COMMIT when it is set (CI names
    # its clean checkout, before the tools touch a tracked file), else HEAD, with
    # a "+" for uncommitted changes (the temporary worktree has none).
    $builtFrom = "$env:NOTED_COMMIT".Trim()
    if (-not $builtFrom) {
      $builtFrom = "$(git -C $buildApp rev-parse --short=8 HEAD)".Trim()
      if ($builtFrom -and (git -C $buildApp status --porcelain --untracked-files=no)) { $builtFrom += '+' }
    }
    if ($builtFrom) { $defines += "--dart-define=NOTED_COMMIT=$builtFrom" }
    if ($UpdateTest) {
      # From a file: flutter is a batch file, and cmd would read the | in it.
      $defineFile = Join-Path ([IO.Path]::GetTempPath()) ('noted-define-' + [guid]::NewGuid().ToString('N') + '.json')
      [IO.File]::WriteAllText($defineFile, (@{ NOTED_UPDATE_TEST = $env:NOTED_UPDATE_TEST } | ConvertTo-Json))
      $defines += "--dart-define-from-file=$defineFile"
    }
    flutter build windows --release @defines
    if ($LASTEXITCODE -ne 0) { throw "flutter build failed ($LASTEXITCODE)" }
    if ($tree) {
      # The outputs go to a folder nothing runs from; the usual release folder
      # (and the zip below) stay the paths the rest of the script uses.
      $fresh = Join-Path $app 'build\package\Release-fresh'
      if (Test-Path $fresh) { Remove-Item $fresh -Recurse -Force }
      New-Item -ItemType Directory -Force $fresh | Out-Null
      Copy-Item (Join-Path $buildApp 'build\windows\x64\runner\Release\*') $fresh -Recurse
      $release = $fresh
      # Also from the worktree, before it is removed: the MCP server and the version.
      $mcpSource = Join-Path $buildApp '..\packages\noted_mcp\bin\noted_mcp.dart'
      # The version is read before compiling, from the worktree, which is
      # removed below.
      $mcpVersion = Get-McpPackageVersion $buildApp
      dart compile exe $mcpSource -o (Join-Path $fresh 'noted_mcp.exe')
      if ($LASTEXITCODE -ne 0) { throw "dart compile exe failed ($LASTEXITCODE)" }
      $mcpDone = $true
      $version = (Select-String -Path (Join-Path $buildApp 'pubspec.yaml') -Pattern '^version:\s*(.+)$').Matches[0].Groups[1].Value
    }
  } finally {
    if ($pushed) { Pop-Location }
    if ($tree) {
      if (Test-Path $tree) { git -C $repoRoot worktree remove --force $tree }
      if ($LASTEXITCODE -ne 0 -and (Test-Path $tree)) { Write-Host "Could not remove the temporary worktree $tree; remove it with: git worktree remove --force `"$tree`"" }
      git -C $repoRoot worktree prune
    }
  }
}
if (-not (Test-Path (Join-Path $release 'noted.exe'))) {
  throw "No release build at $release"
}
if (-not $UpdateTest) { Assert-NoUpdateTestHook $release }

# The MCP server (invariant 4): a separate executable next to
# noted.exe, so a registration made from the release folder keeps working.
$mcpSource = Join-Path $app '..\packages\noted_mcp\bin\noted_mcp.dart'
$mcpRelease = Join-Path $release 'noted_mcp.exe'
$mcpBuilt = $mcpRelease
if (Test-Path $mcpRelease) {
  try {
    [IO.File]::Open($mcpRelease, 'Open', 'Write', 'None').Dispose()
  } catch {
    # Something runs the build-output exe. Compile elsewhere so the build
    # and the zip still work; the held file stays as it is.
    $mcpBuilt = Join-Path $app 'build\noted_mcp.new.exe'
    Write-Host "A process holds $mcpRelease (a Claude session registered to it?). Compiling to $mcpBuilt instead. Register the copy in %LOCALAPPDATA%\Noted\mcp (register-mcp.ps1) so sessions stop holding the build output."
  }
}
if (-not $mcpDone) {
  $mcpVersion = Get-McpPackageVersion $app.Path
  dart compile exe $mcpSource -o $mcpBuilt
  if ($LASTEXITCODE -ne 0) { throw "dart compile exe failed ($LASTEXITCODE)" }
}

if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item (Join-Path $release '*') $stage -Recurse
if ($mcpBuilt -ne $mcpRelease) { Copy-Item $mcpBuilt (Join-Path $stage 'noted_mcp.exe') -Force }

# The version the server must report travels with it: register-mcp.ps1, run
# from the unzipped folder, refuses a noted_mcp.exe that reports another one.
[IO.File]::WriteAllText((Join-Path $stage 'noted_mcp.version'), $mcpVersion)

# The copy Claude sessions run, replaced even while sessions run it. Not
# refreshing it is not a failure. The expected version is the one the server's
# package declares, read from the tree the server was compiled in.
if (-not $UpdateTest) {
  try {
    Install-McpServer (Join-Path $stage 'noted_mcp.exe') $LocalAppData $mcpVersion | Out-Null
  } catch {
    Write-Host "MCP copy not refreshed: $($_.Exception.Message)"
  }
}

# The exe and the plugin DLLs import these; a PC without the Visual C++
# 2015-2022 runtime would not start the app without them.
$runtime = 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll'
foreach ($dll in $runtime) {
  $src = Join-Path $env:WINDIR "System32\$dll"
  if (-not (Test-Path $src)) { throw "Missing ${src}: install the VC++ 2015-2022 x64 redistributable on this machine" }
  Copy-Item $src $stage
}

Copy-Item (Join-Path $PSScriptRoot 'install-shortcuts.ps1') $stage
Copy-Item (Join-Path $PSScriptRoot 'register-mcp.ps1') $stage
# register-mcp.ps1 dot-sources it and stops without it.
Copy-Item (Join-Path $PSScriptRoot 'mcp-install.ps1') $stage
# The installed app runs it (one Noted per PC); it dot-sources mcp-install.ps1.
Copy-Item (Join-Path $PSScriptRoot 'old-copies.ps1') $stage

if (-not $version) { $version = (Select-String -Path (Join-Path $app 'pubspec.yaml') -Pattern '^version:\s*(.+)$').Matches[0].Groups[1].Value }
$commit = (git -C $app rev-parse --short HEAD) 2>$null
@"
Noted $version ($commit) for Windows x64

Run
  1. Copy this folder anywhere (for example C:\Users\<you>\Apps\Noted).
  2. Double-click noted.exe.

Shortcuts
  Right-click install-shortcuts.ps1 > Run with PowerShell, or run:
    powershell -ExecutionPolicy Bypass -File install-shortcuts.ps1
  It creates "Noted" on the Desktop and in the Start menu, pointing to
  noted.exe in this folder. Run it again after moving the folder.
  If a shortcut or the taskbar still shows an old icon after an update, run
  it with -ResetIconCache (Explorer restarts and rebuilds its icon cache).

AI (MCP server)
  noted_mcp.exe lets an AI app read your pages. A page whose AI access is
  Open (page settings) can be read by any AI using this server, with no
  code. Privileged pages need a code for the page or its binder; Guarded
  pages (the default) are closed to every AI. An AI writes only into an AI
  box it holds the Writer code for, within the box's Writer permission
  (Append only, Edit or Full): through Noted while Noted is running, and,
  only if you turned on "Allow writes while Noted is closed" for that box,
  straight into the page file while it is closed. The server's only other
  file is its own access log (ai-mcp-log.jsonl) beside the code store.
  Codes are made in Noted (in the AI box, "Connect a chat", or in the page
  or binder settings); give the code to the chat, which passes it on each
  call. You approve each code once, the first time it is used; if that is
  while Noted is closed, the chat is told to open Noted and Noted asks you
  then. There is no token: add the server to
  Claude Code and Claude desktop from PowerShell (it sets mcpServers.noted in
  the desktop app's config file and changes nothing else in it):
    powershell -ExecutionPolicy Bypass -File register-mcp.ps1
  It registers a copy of noted_mcp.exe in %LOCALAPPDATA%\Noted\mcp, so
  updating this folder is not blocked by a chat that is using the server.
  Run it again after an update to refresh the copy: it is replaced even
  while a chat uses the server (that chat keeps the old server until it
  ends; new chats start the new one).
  register-mcp.ps1 needs mcp-install.ps1 beside it: keep both files together.
  See docs/mcp.md in the source.

Runtime
  The Visual C++ runtime DLLs the app needs (msvcp140.dll,
  vcruntime140.dll, vcruntime140_1.dll) are included next to noted.exe.
  If Windows still reports a missing DLL, install the Microsoft Visual C++
  2015-2022 Redistributable (x64) from Microsoft and start again.

Data
  Pages are stored in %APPDATA%\Noted\pages unless you choose another
  folder; binders.json, settings.json and templates are in %APPDATA%\Noted.
  Nothing is copied from the machine that built this package.
"@ | Set-Content -Encoding utf8 (Join-Path $stage 'README.txt')

if ($UpdateTest) {
  Write-Host "Staged the update test build in $stage"
  return
}
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path $stage -DestinationPath $zip
Write-Host "Wrote $zip"
