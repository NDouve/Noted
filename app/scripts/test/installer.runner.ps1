# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Installs, upgrades, breaks and removes Noted for real, on a GitHub runner.

.DESCRIPTION
  Refuses to run anywhere else (GITHUB_ACTIONS must be 'true'): it uses the
  account's real %LOCALAPPDATA%\Programs\Noted, Start menu and HKCU.

  With -Prepare it only makes the changed copies of the staged folders that
  the test installers are built from: stage-old, stage-new and stage-broken
  (its noted.exe ends at once) in -Work, and, with -HookStage, stage-hook-old,
  stage-hook-new and stage-hook-broken, versions 0.1.0+1, +2 and +3 of the
  build with the update test hook.

  Rows U1 and on run Setup in update mode with another process standing in for
  Noted, so they need only the installer. Rows A1 and on click Noted's Update
  button through the test build's hook and need the app's half; a small local
  server stands in for GitHub.

  Without -Prepare, it runs every row, goes on after a failed one and exits 1 at the
  end if any failed. Marked files stand for the user's notes, settings,
  recovery files, stored keys, the maintainer's own copy (Noted-app), the MCP
  server copy, shortcuts and file associations; they are compared after every
  row. A failed row prints its exit codes, the end of its Setup logs and what
  is in the Programs folder. All logs are kept in <Work>\logs.

  Rows O1 and on run the installed old-copies.ps1 as the app does. They change
  the maintainer's copy, shortcuts and server copy on purpose, so they run last
  and compare only the user's own files.

  Rows 1, 2, 6 and 12 run on the installer that ships; most other rows use it
  as the installed version and -Newer (built with test hooks) as the upgrade.

.PARAMETER Shipped
  The installer that is uploaded, built without test hooks.
.PARAMETER Older
  A test installer of version 0.0.9+1, built from stage-old.
.PARAMETER Newer
  A test installer of version 9.9.9+1, built from stage-new.
.PARAMETER StagedFolder
  package-windows.ps1's staged folder.
.PARAMETER Work
  Where the stage copies, logs and scratch folders go.
.PARAMETER HookStage
  (-Prepare) package-windows.ps1 -UpdateTest's staged folder.
.PARAMETER HookOld
  The installer of the test build 0.1.0+1.
.PARAMETER Broken
  A test installer of version 9.9.9+1, built from stage-broken.
.PARAMETER Feed
  A folder with new\ and broken\, each holding the signed noted-update.json, its
  .sig and the test build's installer of 0.1.0+2 and +3.
.PARAMETER Port
  The port the test build was compiled to ask.
#>
[CmdletBinding()]
param(
  [switch]$Prepare,
  [string]$Shipped,
  [string]$Older,
  [string]$Newer,
  [string]$StagedFolder,
  [string]$Work,
  [string]$HookStage,
  [string]$HookOld,
  [string]$Broken,
  [string]$Feed,
  [int]$Port = 47113
)
if ($env:GITHUB_ACTIONS -ne 'true') {
  Write-Host 'installer.runner.ps1 installs and removes Noted for real, so it runs on a GitHub runner only.'
  exit 1
}

$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
. (Join-Path $scripts 'mcp-install.ps1')                      # Start-CheckedProcess
. (Join-Path $scripts 'build-installer.ps1') -FunctionsOnly   # Invoke-WithoutDialogs
. (Join-Path $PSScriptRoot 'ScratchGuard.ps1')                # New-FakeMcpServer
$appFolder = (Resolve-Path (Join-Path $scripts '..')).Path
if (-not $StagedFolder) { $StagedFolder = Join-Path $appFolder 'build\package\Noted' }
if (-not $Work) { $Work = Join-Path $appFolder 'build\installer-test' }

# One file only this copy has, and (in the newer one) one file fewer.
$oldOnly = 'data\old-only.txt'
$newOnly = 'data\new-only.txt'
$dropped = 'data\flutter_assets\NOTICES.Z'

if ($Prepare) {
  foreach ($kind in 'old', 'new') {
    $copy = Join-Path $Work "stage-$kind"
    if (Test-Path -LiteralPath $copy) { Remove-Item -LiteralPath $copy -Recurse -Force }
    [void](New-Item -ItemType Directory -Force $copy)
    Copy-Item (Join-Path $StagedFolder '*') $copy -Recurse
  }
  [IO.File]::WriteAllText((Join-Path $Work "stage-old\$oldOnly"), 'only in the older version')
  [IO.File]::WriteAllText((Join-Path $Work "stage-new\$newOnly"), 'only in the newer version')
  Remove-Item -LiteralPath (Join-Path $Work "stage-new\$dropped") -Force

  function Copy-Stage([string]$From, [string]$Name) {
    $copy = Join-Path $Work $Name
    if (Test-Path -LiteralPath $copy) { Remove-Item -LiteralPath $copy -Recurse -Force }
    [void](New-Item -ItemType Directory -Force $copy)
    Copy-Item (Join-Path $From '*') $copy -Recurse
    $copy
  }
  # A real program that ends at once, whatever it is told: the new version that
  # doesn't start.
  $ends = Join-Path $env:WINDIR 'System32\where.exe'
  $copy = Copy-Stage (Join-Path $Work 'stage-new') 'stage-broken'
  Copy-Item -LiteralPath $ends (Join-Path $copy 'noted.exe') -Force
  if ($HookStage) {
    # The app reads its version from its own copy of pubspec.yaml.
    foreach ($case in @(@('stage-hook-old', 1), @('stage-hook-new', 2), @('stage-hook-broken', 3))) {
      $copy = Copy-Stage (Resolve-Path -LiteralPath $HookStage).Path $case[0]
      $pubspec = Join-Path $copy 'data\flutter_assets\pubspec.yaml'
      $text = [IO.File]::ReadAllText($pubspec)
      if ($text -notmatch '(?m)^version:') { throw "no version: line in $pubspec" }
      [IO.File]::WriteAllText($pubspec, ($text -replace '(?m)^version:[^\r\n]*', "version: 0.1.0+$($case[1])"))
      if ($case[0] -eq 'stage-hook-broken') { Copy-Item -LiteralPath $ends (Join-Path $copy 'noted.exe') -Force }
    }
  }
  Write-Host "Prepared the test stages in $Work"
  exit 0
}

$Shipped = (Resolve-Path -LiteralPath $Shipped).Path
$Older = (Resolve-Path -LiteralPath $Older).Path
$Newer = (Resolve-Path -LiteralPath $Newer).Path
$HookOld = (Resolve-Path -LiteralPath $HookOld).Path
$Broken = (Resolve-Path -LiteralPath $Broken).Path
$Feed = (Resolve-Path -LiteralPath $Feed).Path
$logs = Join-Path $Work 'logs'
[void](New-Item -ItemType Directory -Force $logs)

$programs = Join-Path $env:LOCALAPPDATA 'Programs'
$installed = Join-Path $programs 'Noted'
$previous = "$installed.previous"
$menu = Join-Path ([Environment]::GetFolderPath('Programs')) 'Noted'
$shortcut = Join-Path $menu 'Noted.lnk'
$entryPath = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{6B0E2B52-6D0C-4C1B-9B1E-3A3C5D1F7A94}_is1'
$setupMutex = 'Noted.Setup.6B0E2B52-6D0C-4C1B-9B1E-3A3C5D1F7A94'
$shippedName = [IO.Path]::GetFileNameWithoutExtension($Shipped) -replace '^Noted-setup-', ''
$newerName = [IO.Path]::GetFileNameWithoutExtension($Newer) -replace '^Noted-setup-', ''

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class NotedWindows {
  delegate bool Each(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(Each e, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  // "class|title|visible" of every top-level window of the process.
  public static string[] Of(int pid) {
    var found = new System.Collections.Generic.List<string>();
    EnumWindows((h, l) => {
      uint owner; GetWindowThreadProcessId(h, out owner);
      if (owner == (uint)pid) {
        var c = new StringBuilder(256); GetClassName(h, c, 256);
        var t = new StringBuilder(256); GetWindowText(h, t, 256);
        found.Add(c + "|" + t + "|" + IsWindowVisible(h));
      }
      return true;
    }, IntPtr.Zero);
    return found.ToArray();
  }
}
'@

# ---- Helpers ----

$script:results = @()
$script:rowLogs = @()
$script:rowCount = 0
$script:started = @()
$script:server = $null

function Assert([bool]$Ok, [string]$What) {
  if (-not $Ok) { throw $What }
  Write-Host "    ok: $What"
}

function Wait-Until([scriptblock]$Condition, [int]$Seconds) {
  $end = [DateTime]::UtcNow.AddSeconds($Seconds)
  while ([DateTime]::UtcNow -lt $end) {
    if (& $Condition) { return $true }
    Start-Sleep -Milliseconds 200
  }
  [bool](& $Condition)
}

# The text of a log that Setup may still have open.
function Read-Log([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return '' }
  $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]'ReadWrite, Delete'))
  try { (New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $stream.Dispose() }
}

function Test-Link([string]$Path) {
  try { [bool]([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) } catch { $false }
}

# relative path -> SHA-256 of every file under a folder (a file held open: its
# length and time). A link is recorded as
# 'link' and not entered; an empty hashtable for a folder that isn't there.
function Get-Tree([string]$Folder) {
  $tree = @{}
  if (-not (Test-Path -LiteralPath $Folder)) { return $tree }
  $todo = New-Object Collections.Generic.Stack[string]
  $todo.Push('')
  while ($todo.Count) {
    $rel = $todo.Pop()
    $dir = $Folder
    if ($rel) { $dir = Join-Path $Folder $rel }
    foreach ($path in [IO.Directory]::GetFileSystemEntries($dir)) {
      $name = [IO.Path]::GetFileName($path)
      if ($rel) { $name = "$rel\$name" }
      if (Test-Link $path) { $tree[$name] = 'link'; continue }
      if ([IO.Directory]::Exists($path)) { $todo.Push($name); continue }
      try { $tree[$name] = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash } catch {
        # Held open, as a running uninstall holds its own list.
        $file = Get-Item -LiteralPath $path -Force
        $tree[$name] = "held, $($file.Length) bytes, $($file.LastWriteTimeUtc.Ticks)"
      }
    }
  }
  $tree
}

# What differs between two trees, or '' (at most eight names).
function Compare-Tree($Before, $After) {
  $changes = @()
  foreach ($k in $Before.Keys) {
    if (-not $After.ContainsKey($k)) { $changes += "missing $k" } elseif ($After[$k] -ne $Before[$k]) { $changes += "changed $k" }
  }
  foreach ($k in $After.Keys) { if (-not $Before.ContainsKey($k)) { $changes += "added $k" } }
  ($changes | Sort-Object | Select-Object -First 8) -join ', '
}

function Assert-Same($Before, [string]$Folder, [string]$What) {
  $changes = Compare-Tree $Before (Get-Tree $Folder)
  Assert ($changes -eq '') "$What is unchanged $changes"
}

# The uninstall entry as name -> kind:value, or $null.
function Get-Entry {
  $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($entryPath)
  if (-not $key) { return $null }
  $found = @{}
  foreach ($name in $key.GetValueNames()) { $found[$name] = "$($key.GetValueKind($name)):$($key.GetValue($name))" }
  $key.Close()
  $found
}

# The processes a process started, and theirs.
function Get-Descendant([int]$Id) {
  # Windows gives process ids out again: a process older than its "parent" is
  # another one's child, such as the runner's own agent, and must not be ended.
  $all = @(Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, CreationDate)
  $born = @{}
  foreach ($p in $all) { $born[[int]$p.ProcessId] = $p.CreationDate }
  $all = @($all | Where-Object {
      $parent = $born[[int]$_.ParentProcessId]
      -not $parent -or -not $_.CreationDate -or $_.CreationDate -ge $parent
    })
  $found = @()
  $next = @($Id)
  while ($next.Count) {
    $children = @($all | Where-Object { $next -contains $_.ParentProcessId } | ForEach-Object { [int]$_.ProcessId } | Where-Object { $found -notcontains $_ -and $_ -ne $Id })
    $found += $children
    $next = $children
  }
  $found
}

function Stop-Tree($Process) {
  if (-not $Process) { return }
  $ids = @(Get-Descendant $Process.Id) + $Process.Id
  foreach ($id in $ids) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
  foreach ($id in $ids) { [void](Wait-Until { -not (Get-Process -Id $id -ErrorAction SilentlyContinue) } 20) }
}

# The one place Setup and Uninstall are started.
function Start-Tool([string]$Path, [string]$Arguments, [string]$Folder = $Work) {
  $p = Invoke-WithoutDialogs $Path {
    Start-Process -FilePath $Path -ArgumentList $Arguments -WorkingDirectory $Folder -NoNewWindow -PassThru
  }
  $null = $p.Handle   # keeps the exit code readable
  $script:started += $p
  $p
}

function New-LogPath([string]$Kind) {
  $path = Join-Path $logs ('{0:d2}-{1:d2}-{2}.log' -f $script:rowCount, ($script:rowLogs.Count + 1), $Kind)
  $script:rowLogs += $path
  $path
}

function Start-Setup([string]$Exe, [string]$More = '') {
  $log = New-LogPath 'setup'
  $p = Start-Tool $Exe "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$log`" $More"
  @{ Process = $p; Log = $log }
}

function Complete-Tool($Run, [string]$Name, [int]$Seconds = 240) {
  if (-not $Run.Process.WaitForExit($Seconds * 1000)) {
    Stop-Tree $Run.Process
    throw "$Name did not end within $Seconds seconds"
  }
  $code = $Run.Process.ExitCode
  Write-Host "    $Name ended with $code"
  @{ Code = $code; Text = (Read-Log $Run.Log) }
}

function Invoke-Setup([string]$Exe, [string]$More = '') {
  Complete-Tool (Start-Setup $Exe $More) ("$([IO.Path]::GetFileName($Exe)) $More".Trim())
}

function Start-Uninstall([string]$More = '') {
  $log = New-LogPath 'uninstall'
  $p = Start-Tool (Join-Path $installed 'unins000.exe') "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$log`" $More"
  @{ Process = $p; Log = $log }
}

# The uninstaller copies itself to TEMP and goes on after the first process
# ends, so a successful one is waited for by its last log line.
function Complete-Uninstall($Run) {
  $log = $Run.Log
  $r = Complete-Tool $Run 'uninstall'
  if ($r.Code -eq 0) {
    $done = Wait-Until { (Read-Log $log).Contains('Noted: after: ') } 60
    Assert $done 'the uninstaller reached its end'
    [void](Wait-Until { -not (Get-Process -Name '_unins*' -ErrorAction SilentlyContinue) } 30)
    $r.Text = Read-Log $log
  }
  $r
}

function Invoke-Uninstall { Complete-Uninstall (Start-Uninstall) }

function Install([string]$Exe) {
  $r = Invoke-Setup $Exe
  Assert ($r.Code -eq 0) "$([IO.Path]::GetFileName($Exe)) installs"
}

function New-Scratch([string]$Kind) {
  $folder = Join-Path $Work ("$Kind-" + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Force $folder)
  $folder
}

# Starts noted.exe with a data folder of its own, so it opens no real notes.
# -Updates is the test build's update folder.
function Start-Noted([string]$Folder, [string]$Data = (New-Scratch 'data'), [string]$Updates = '', [string]$Arguments = '') {
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $Folder 'noted.exe'
  $psi.Arguments = $Arguments
  if ($Updates) { $psi.EnvironmentVariables['NOTED_UPDATE_TEST_DIR'] = $Updates }
  $psi.WorkingDirectory = $data
  $psi.UseShellExecute = $false
  foreach ($name in 'APPDATA', 'LOCALAPPDATA', 'HOME') { $psi.EnvironmentVariables[$name] = $data }
  $p = Start-CheckedProcess $psi
  $script:started += $p
  $p
}

function Start-NotedServer([string]$Folder) {
  $data = Join-Path $Work ('data-' + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Force $data)
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $Folder 'noted_mcp.exe'
  $psi.Arguments = "--data-dir `"$data`" --alias-dir `"$data`""
  $psi.WorkingDirectory = $data
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.EnvironmentVariables['APPDATA'] = $data
  $psi.EnvironmentVariables['LOCALAPPDATA'] = $data
  $p = Start-CheckedProcess $psi
  $script:started += $p
  Start-Sleep -Seconds 1
  Assert (-not $p.HasExited) "the server runs from $Folder"
  $p
}

function Assert-NotedWindow($Process) {
  $seen = Wait-Until { $Process.HasExited -or @([NotedWindows]::Of($Process.Id) | Where-Object { $_ -match '^FLUTTER_RUNNER_WIN32_WINDOW\|' }).Count } 60
  Write-Host "    windows: $(([NotedWindows]::Of($Process.Id)) -join '; ')"
  Assert ($seen -and -not $Process.HasExited) 'noted.exe runs and made its window'
}

function Remove-Link([string]$Path) { if (Test-Link $Path) { [IO.Directory]::Delete($Path) } }

# Removes a folder without entering its links.
function Remove-Folder([string]$Path) {
  if (Test-Link $Path) { Remove-Link $Path; return }
  if (-not (Test-Path -LiteralPath $Path)) { return }
  foreach ($k in @((Get-Tree $Path).GetEnumerator() | Where-Object { $_.Value -eq 'link' } | ForEach-Object { $_.Key })) {
    $link = Join-Path $Path $k
    if ([IO.Directory]::Exists($link)) { [IO.Directory]::Delete($link) } else { [IO.File]::Delete($link) }
  }
  Remove-Item -LiteralPath $Path -Recurse -Force
}

# Noted.previous, .failed-* and .kept-* beside A.
function Get-Beside { @(Get-ChildItem -LiteralPath $programs -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'Noted.*' } | ForEach-Object { $_.Name }) }

# Ends what a row started and removes what it installed.
function Reset-Machine {
  foreach ($p in $script:started) { try { if (-not $p.HasExited) { Stop-Tree $p } } catch { } }
  $script:started = @()
  Get-Process -Name '_unins*' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  # What a setup or the app started itself: an update's setup left waiting, and
  # every Noted under Programs.
  Get-CimInstance Win32_Process | Where-Object {
    $_.CommandLine -match '/NOTEDUPDATE=|/NOTEDRECOVER=' -or ($_.Name -eq 'noted.exe' -and "$($_.ExecutablePath)".StartsWith("$programs\", [StringComparison]::OrdinalIgnoreCase))
  } | ForEach-Object {
    $id = $_.ProcessId
    Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
    [void](Wait-Until { -not (Get-Process -Id $id -ErrorAction SilentlyContinue) } 20)
  }
  Remove-RunOnce
  $end = [DateTime]::UtcNow.AddSeconds(20)
  while ($true) {
    try {
      foreach ($name in @('Noted') + (Get-Beside)) { Remove-Folder (Join-Path $programs $name) }
      Remove-Folder $menu
      break
    } catch { if ([DateTime]::UtcNow -gt $end) { throw }; Start-Sleep -Milliseconds 500 }
  }
  [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($entryPath, $false)
}

# What must hold for a complete install of a version.
function Assert-Installed([string]$Name) {
  $lines = @([IO.File]::ReadAllLines((Join-Path $installed 'installed-files.txt')))
  Assert ($lines[0] -match '^# Noted \d+\.\d+\.\d+\.\d+$') "the list starts with its version ($($lines[0]))"
  $names = @($lines | Select-Object -Skip 2)
  Assert ($lines[1] -ceq "# sha256 $(Get-InstalledFileListHash $names)") "its second line matches the rest ($($lines[1]))"
  $gone = @($names | Where-Object { $_ -and -not (Test-Path -LiteralPath (Join-Path $installed $_)) })
  Assert ($gone.Count -eq 0) "every listed file is there $($gone -join ', ')"
  $target = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut).TargetPath
  Assert ($target -eq (Join-Path $installed 'noted.exe')) "the shortcut points at noted.exe in A ($target)"
  $entry = Get-Entry
  Assert ($null -ne $entry -and $entry['DisplayVersion'] -eq "String:$Name") "the uninstall entry says $Name"
  Assert ($entry['DisplayName'] -eq 'String:Noted' -and $entry['Publisher'] -eq 'String:Noted') 'the uninstall entry names Noted'
}

function Assert-NothingBeside { Assert (@(Get-Beside).Count -eq 0) "no Noted.previous, .failed or .kept folder $((Get-Beside) -join ', ')" }

# A, the shortcut and the uninstall entry, to compare after a refusal or a failure.
function Get-State {
  $state = @{ A = Get-Tree $installed; Entry = Get-Entry; Link = $null }
  if (Test-Path -LiteralPath $shortcut) { $state.Link = (Get-FileHash -LiteralPath $shortcut).Hash }
  $state
}

function Assert-State($State) {
  Assert-Same $State.A $installed 'the installed version'
  $entry = Get-Entry
  if ($null -eq $entry) { $entry = @{} }
  $old = $State.Entry
  if ($null -eq $old) { $old = @{} }
  $changes = Compare-Tree $old $entry
  Assert ($changes -eq '') "the uninstall entry is as before $changes"
  $link = $null
  if (Test-Path -LiteralPath $shortcut) { $link = (Get-FileHash -LiteralPath $shortcut).Hash }
  Assert ($link -eq $State.Link) 'the shortcut is as before'
}

function Assert-Refused($Result, [string]$Text) {
  Assert ($Result.Code -ne 0) "it refuses (exit code $($Result.Code))"
  Assert ($Result.Text.Contains($Text)) "the log says: $Text"
}

# Starts $Newer, waits until it stops at a hook point and kills it there.
function Stop-SetupAt([string]$Point) {
  $hook = New-HookFolder
  $run = Start-Setup $Newer "/HOOK=$Point /HOOKDIR=`"$hook`""
  $there = Wait-Until { (Test-Path -LiteralPath (Join-Path $hook 'paused')) -or $run.Process.HasExited } 120
  Assert ($there -and -not $run.Process.HasExited) "the setup stopped at $Point"
  Stop-Tree $run.Process
}

function New-HookFolder {
  $hook = Join-Path $Work ('hook-' + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Force $hook)
  $hook
}

# ---- Update helpers ----

$runOnceKey = 'Software\Microsoft\Windows\CurrentVersion\RunOnce'
$trial = Join-Path $installed '.update-trial'

function Get-RunOnce {
  $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($runOnceKey)
  if (-not $key) { return '' }
  try { [string]$key.GetValue('Noted.Update', '') } finally { $key.Close() }
}

function Remove-RunOnce {
  $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($runOnceKey, $true)
  if (-not $key) { return }
  try { $key.DeleteValue('Noted.Update', $false) } finally { $key.Close() }
}

# Runs $Body with these environment variables, so that what it starts, and what
# that starts in turn, opens no real notes.
function Invoke-WithEnvironment([hashtable]$Set, [scriptblock]$Body) {
  $old = @{}
  foreach ($name in $Set.Keys) {
    $old[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $Set[$name])
  }
  try { & $Body } finally {
    foreach ($name in $old.Keys) { [Environment]::SetEnvironmentVariable($name, $old[$name]) }
  }
}

# One attempt as Noted makes it: R, U in it, and the setup in U.
function New-Attempt([string]$Setup) {
  $root = New-Scratch 'r'
  $folder = Join-Path $root ([guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Force $folder)
  Copy-Item -LiteralPath $Setup (Join-Path $folder 'setup.exe')
  @{ R = $root; U = $folder; Data = New-Scratch 'data' }
}

# Another process in Noted's place: it runs until its input is closed.
function Start-StandIn {
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $env:WINDIR 'System32\findstr.exe'
  $psi.Arguments = 'x'
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $p = Start-CheckedProcess $psi
  $script:started += $p
  $p
}

function Start-Update($Attempt, [int]$NotedPid, [string]$More = '') {
  $log = New-LogPath 'update'
  $arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$log`" /NOTEDUPDATE=`"$($Attempt.U)`" /NOTEDPID=$NotedPid $More"
  $set = @{ APPDATA = $Attempt.Data; LOCALAPPDATA = $Attempt.Data; HOME = $Attempt.Data; NOTED_UPDATE_TEST_DIR = $Attempt.R }
  $p = Invoke-WithEnvironment $set { Start-Tool (Join-Path $Attempt.U 'setup.exe') $arguments $Attempt.U }
  @{ Process = $p; Log = $log }
}

# What the setup wrote in U\ready, or '' when it ended without it.
function Wait-Ready($Attempt, $Run) {
  $ready = Join-Path $Attempt.U 'ready'
  [void](Wait-Until { (Test-Path -LiteralPath $ready) -or $Run.Process.HasExited } 120)
  if (Test-Path -LiteralPath $ready) { [IO.File]::ReadAllText($ready).Trim() } else { '' }
}

function Write-Signal([string]$Path, [string]$Word) {
  [IO.File]::WriteAllText("$Path.tmp", $Word)
  Move-Item -LiteralPath "$Path.tmp" -Destination $Path
}

# The stand-in's normal exit: it says closing, then ends.
function Close-StandIn($Attempt, $StandIn, [string]$Word = 'install') {
  Write-Signal (Join-Path $Attempt.U 'closing') $Word
  $StandIn.StandardInput.Close()
  Assert ($StandIn.WaitForExit(20000)) 'the stand-in ended'
}

# A ready update with $Setup, its stand-in still running.
function Start-Ready([string]$Setup, [string]$More = '') {
  $attempt = New-Attempt $Setup
  $standIn = Start-StandIn
  $run = Start-Update $attempt $standIn.Id $More
  Assert ((Wait-Ready $attempt $run) -eq 'ok') 'setup says it is ready'
  @{ Attempt = $attempt; StandIn = $standIn; Run = $run }
}

function Get-Result($Attempt) {
  $path = Join-Path $Attempt.R 'result.json'
  if (-not (Test-Path -LiteralPath $path)) { return '' }
  $said = [IO.File]::ReadAllText($path) | ConvertFrom-Json
  "$($said.result) $($said.build)"
}

function Get-NotedFromA {
  @(Get-CimInstance Win32_Process -Filter "Name='noted.exe'" | Where-Object { $_.ExecutablePath -eq (Join-Path $installed 'noted.exe') })
}

function Assert-OldStarted {
  Assert (Wait-Until { @(Get-NotedFromA | Where-Object { $_.CommandLine -match '--after-update' }).Count -eq 1 } 30) 'the Noted in the installed folder was started with --after-update'
}

# The old version is back whole and nothing of the update is left.
function Assert-NothingLeft {
  Assert-NothingBeside
  Assert (-not (Test-Path -LiteralPath $trial)) 'no trial file'
  Assert ((Get-RunOnce) -eq '') 'no RunOnce value'
}

# Runs the RunOnce command as a sign-in does: Windows deletes the value first.
function Invoke-RunOnce {
  $value = Get-RunOnce
  Assert ($value -match '^"([^"]+\\setup\.exe)" (/VERYSILENT /SUPPRESSMSGBOXES /NOTEDRECOVER=1)$') "the RunOnce value runs the recovery ($value)"
  $exe = $Matches[1]
  $arguments = $Matches[2]
  Remove-RunOnce
  $log = New-LogPath 'recover'
  $p = Start-Tool $exe "$arguments /LOG=`"$log`""
  [void](Complete-Tool @{ Process = $p; Log = $log } 'the recovery')
}

# GitHub's list and the files, from a folder, until Stop-Feed. A file named
# offline there drops every request; requests.log names what was asked for.
function Start-Feed([string]$Folder) {
  $listener = New-Object Net.HttpListener
  $listener.Prefixes.Add("http://127.0.0.1:$Port/")
  $listener.Start()
  $shell = [PowerShell]::Create()
  [void]$shell.AddScript({
      param($listener, $folder)
      while ($listener.IsListening) {
        try { $context = $listener.GetContext() } catch { break }
        try {
          $path = $context.Request.Url.AbsolutePath
          [IO.File]::AppendAllText((Join-Path $folder 'requests.log'), "$path`n")
          if (Test-Path -LiteralPath (Join-Path $folder 'offline')) { $context.Response.Abort(); continue }
          $name = if ($path -eq '/repos/NDouve/noted/releases') { 'releases.json' } else { [IO.Path]::GetFileName($path) }
          $file = Join-Path $folder $name
          if (Test-Path -LiteralPath $file -PathType Leaf) {
            $bytes = [IO.File]::ReadAllBytes($file)
            $context.Response.ContentLength64 = $bytes.Length
            $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
          } else { $context.Response.StatusCode = 404 }
          $context.Response.Close()
        } catch { }
      }
    }).AddArgument($listener).AddArgument($Folder)
  [void]$shell.BeginInvoke()
  $script:server = @{ Listener = $listener; Shell = $shell }
}

function Stop-Feed {
  if (-not $script:server) { return }
  $script:server.Listener.Close()
  $script:server.Shell.Dispose()
  $script:server = $null
}

# A folder for the server with the one release in $Source.
function New-Release([string]$Source) {
  $folder = New-Scratch 'feed'
  Copy-Item (Join-Path $Source '*') $folder
  $setup = @(Get-ChildItem -LiteralPath $folder -Filter 'Noted-setup-*.exe')[0].Name
  $assets = @(foreach ($name in $setup, 'noted-update.json', 'noted-update.json.sig') {
      @{ name = $name; browser_download_url = "http://127.0.0.1:$Port/files/$name" }
    })
  $release = @{ tag_name = 'v' + ($setup -replace '^Noted-setup-|\.exe$', ''); draft = $false; assets = $assets }
  [IO.File]::WriteAllText((Join-Path $folder 'releases.json'), (ConvertTo-Json -InputObject @($release) -Depth 5))
  $folder
}

# Two pages, so that "the same page" is not simply the first one.
function New-SeededData {
  $data = New-Scratch 'data'
  $pages = Join-Path $data 'Noted\pages'
  [void](New-Item -ItemType Directory -Force $pages)
  foreach ($case in @(@('first', 0), @('second', 1))) {
    $page = '{"nodes": [], "noted": {"format": 1, "pageId": "seeded-' + $case[0] + '", "parentId": null, "title": "Seeded ' + $case[0] + '", "order": ' + $case[1] + '}}'
    [IO.File]::WriteAllText((Join-Path $pages "seeded-$($case[0]).canvas"), $page)
  }
  $data
}

# An edit kept because its folder is gone: something that isn't saved. The name
# is the one recovery_store.dart gives this folder and page: with another, the
# file counts as damaged and not as a waiting edit.
function Add-KeptEdit([string]$Data) {
  $recovery = Join-Path $Data 'Noted\recovery'
  [void](New-Item -ItemType Directory -Force $recovery)
  $entry = @{
    format = 2; folder = 'C:\noted-folder-that-is-gone'; pageId = 'kept-page'; time = '2026-01-01T00:00:00.000Z'; base = $null
    page = '{"nodes": [], "noted": {"format": 1, "pageId": "kept-page", "parentId": null, "title": "Kept", "order": 0}}'
  }
  [IO.File]::WriteAllText((Join-Path $recovery 'kept-page-1469da57a053691d.entry'), (ConvertTo-Json -InputObject $entry))
}

# The test hook's state, or $null.
function Get-HookState([string]$Updates) {
  try { [IO.File]::ReadAllText((Join-Path $Updates 'test-state.json')) | ConvertFrom-Json } catch { $null }
}

function Wait-HookState([string]$Updates, [scriptblock]$Want, [int]$Seconds, [string]$What) {
  $ok = Wait-Until { $state = Get-HookState $Updates; $state -and (& $Want $state) } $Seconds
  $last = Get-HookState $Updates
  if (-not $ok) { Write-Host "    last state: $($last | ConvertTo-Json -Compress)" }
  Assert $ok $What
  $last
}

# The test build installed and running on its second page, its server up.
function Start-Hooked([string]$Source, [switch]$KeptEdit) {
  Install $HookOld
  $data = New-SeededData
  if ($KeptEdit) { Add-KeptEdit $data }
  $updates = New-Scratch 'r'
  $serve = New-Release (Join-Path $Feed $Source)
  Start-Feed $serve
  $second = Join-Path $data 'Noted\pages\seeded-second.canvas'
  $p = Start-Noted $installed -Data $data -Updates $updates -Arguments "`"$second`""
  @{ Process = $p; Data = $data; R = $updates; Serve = $serve }
}

function Wait-Offered($App) {
  $state = Wait-HookState $App.R { param($s) $s.state -eq 'offered' -and $s.page -eq 'seeded-second' } 90 'the update is offered, on the second page'
  Assert ($state.version -eq '0.1.0-build1') "the old version runs ($($state.version))"
}

function Send-Click($App) { [IO.File]::WriteAllText((Join-Path $App.R 'click'), 'click') }

# After the click, Noted stays as it was and shows a sentence like $Sentence.
function Assert-StaysOpen($App, [string]$Sentence, $State) {
  Send-Click $App
  [void](Wait-HookState $App.R { param($s) $s.state -eq 'failed' -and $s.message -like $Sentence } 90 "it says: $Sentence")
  Assert (-not $App.Process.HasExited) 'the same Noted still runs'
  Assert-State $State
  Assert-NothingLeft
}

# ---- Markers ----

$appData = Join-Path $env:APPDATA 'Noted'
$localData = Join-Path $env:LOCALAPPDATA 'Noted'
$keysData = Join-Path $env:APPDATA 'org.noted\noted'
$ownCopy = Join-Path $env:LOCALAPPDATA 'Noted-app\Noted'
$ownLinks = @((Join-Path ([Environment]::GetFolderPath('Programs')) 'Noted.lnk'), (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Noted.lnk'))
$markedFiles = @(
  (Join-Path $appData 'pages\marked.canvas'), (Join-Path $appData 'settings.json'), (Join-Path $appData 'binders.json'),
  (Join-Path $localData 'recovery\marked.json'), (Join-Path $keysData 'marked.secure'))
$classKeys = 'Noted.Page\shell\open\command', '.canvas', '.canvas\OpenWithProgids', 'Applications\noted.exe\shell\open\command'

function New-Marker {
  foreach ($file in $markedFiles) {
    [void](New-Item -ItemType Directory -Force (Split-Path -Parent $file))
    [IO.File]::WriteAllText($file, "marked $([guid]::NewGuid())")
  }
  # The maintainer's own copy is complete, so that it can be started (row 5).
  [void](New-Item -ItemType Directory -Force $ownCopy)
  Copy-Item (Join-Path $StagedFolder '*') $ownCopy -Recurse -Force
  $mcp = Join-Path $localData 'mcp'
  [void](New-Item -ItemType Directory -Force $mcp)
  if (-not (Test-Path -LiteralPath (Join-Path $mcp 'noted_mcp.exe'))) { Copy-Item (Join-Path $StagedFolder 'noted_mcp.exe') $mcp }
  $shell = New-Object -ComObject WScript.Shell
  foreach ($path in $ownLinks) {
    [void](New-Item -ItemType Directory -Force (Split-Path -Parent $path))
    $link = $shell.CreateShortcut($path)
    $link.TargetPath = Join-Path $ownCopy 'noted.exe'
    $link.Save()
  }
  foreach ($name in $classKeys) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Software\Classes\$name")
    $key.SetValue('', "marked $name")
    $key.Close()
  }
}

function Get-MarkerState {
  $state = @{}
  foreach ($file in $markedFiles + $ownLinks) {
    $state[$file] = if (Test-Path -LiteralPath $file) { (Get-FileHash -LiteralPath $file).Hash } else { 'gone' }
  }
  foreach ($folder in $ownCopy, (Join-Path $localData 'mcp')) {
    $tree = Get-Tree $folder
    foreach ($k in $tree.Keys) { $state["$folder\$k"] = $tree[$k] }
  }
  foreach ($name in $classKeys) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Software\Classes\$name")
    $state["HKCU classes $name"] = if ($key) { [string]$key.GetValue('') } else { 'gone' }
    if ($key) { $key.Close() }
  }
  $state
}

# A folder of somebody else's files, for the rows with links.
function New-Foreign {
  $folder = Join-Path $Work ('foreign-' + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Force (Join-Path $folder 'sub'))
  [IO.File]::WriteAllText((Join-Path $folder 'keep.txt'), 'not Noted''s')
  [IO.File]::WriteAllText((Join-Path $folder 'sub\keep.txt'), 'not Noted''s either')
  $folder
}

# ---- Rows ----

function Row([string]$Name, [scriptblock]$Body, [switch]$OldCopies) {
  $script:rowCount++
  $script:rowLogs = @()
  Write-Host ''
  Write-Host "== $Name"
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $failure = $null
  try {
    Reset-Machine
    & $Body
  } catch { $failure = "$($_.Exception.Message) [line $($_.InvocationInfo.ScriptLineNumber)]" }
  try {
    $before = $script:marked
    $after = Get-MarkerState
    if ($OldCopies) {
      $before = @{}; $now = @{}
      foreach ($file in $markedFiles) { $before[$file] = $script:marked[$file]; $now[$file] = $after[$file] }
      $after = $now
    }
    $changes = Compare-Tree $before $after
    if ($changes) { $failure = (@($failure, "THE USER'S FILES CHANGED: $changes") | Where-Object { $_ }) -join '; ' }
  } catch { $failure = (@($failure, "the markers could not be read: $($_.Exception.Message)") | Where-Object { $_ }) -join '; ' }
  if ($failure) {
    Write-Host "    FAILED: $failure"
    foreach ($folder in @('Noted') + (Get-Beside)) {
      $path = Join-Path $programs $folder
      if (-not (Test-Path -LiteralPath $path)) { Write-Host "    -- $path is not there"; continue }
      Write-Host "    -- $path (link: $(Test-Link $path))"
      if (-not (Test-Link $path)) {
        $names = @((Get-Tree $path).Keys | Sort-Object)
        # The app's assets are many; its own files and the marker are first.
        $names | Where-Object { $_ -notmatch 'flutter_assets' } | Select-Object -First 60 | ForEach-Object { Write-Host "       $_" }
        Write-Host "       $($names.Count) files in all"
      }
    }
    Write-Host "    -- shortcut: $(Test-Path -LiteralPath $shortcut); uninstall entry: $($null -ne (Get-Entry))"
    foreach ($log in $script:rowLogs) {
      Write-Host "    -- end of $log"
      @((Read-Log $log) -split "`r?`n") | Select-Object -Last 45 | ForEach-Object { Write-Host "       $_" }
    }
  } else { Write-Host '    passed' }
  $script:results += New-Object psobject -Property @{ Row = $Name; Ok = -not $failure; Failure = $failure; Seconds = [int]$watch.Elapsed.TotalSeconds }
}

Write-Host "Shipped $Shipped ($shippedName), newer $Newer ($newerName), older $Older"
New-Marker
$script:marked = Get-MarkerState
Write-Host "$($script:marked.Count) marked files, shortcuts and keys"

Row '1 fresh install (the shipped installer)' {
  # A hook parameter does nothing: the shipped installer has no hooks.
  $r = Invoke-Setup $Shipped '/HOOK=fail-file'
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $shippedName
  Assert-NothingBeside
  foreach ($name in 'install-shortcuts.ps1', 'README.txt') { Assert (-not (Test-Path -LiteralPath (Join-Path $installed $name))) "$name is not installed" }
  Assert (Test-Path -LiteralPath (Join-Path $installed 'LICENSE')) 'LICENSE is installed'
  foreach ($view in 'Registry64', 'Registry32') {
    $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
    Assert ($null -eq $hklm.OpenSubKey($entryPath)) "no uninstall entry in HKLM ($view)"
  }
  foreach ($base in $env:ProgramFiles, ${env:ProgramFiles(x86)}) { Assert (-not (Test-Path -LiteralPath (Join-Path $base 'Noted'))) "nothing in $base" }
}

Row '2 the installed app starts (the shipped installer)' {
  Install $Shipped
  Assert-NotedWindow (Start-Noted $installed)
}

Row '3 refuses while the app runs' {
  Install $Shipped
  $state = Get-State
  $app = Start-Noted $installed
  Assert-NotedWindow $app
  Assert-Refused (Invoke-Setup $Newer) 'Noted is running. Close it and run this again. Nothing was changed.'
  Assert-State $state
  Assert-NothingBeside
  Assert (-not $app.HasExited) 'the app still runs'
}

Row '4 refuses while the AI server runs from the installed folder' {
  Install $Shipped
  $state = Get-State
  $server = Start-NotedServer $installed
  Assert-Refused (Invoke-Setup $Newer) 'An AI app is using Noted''s AI server. Close that app and run this again. Nothing was changed.'
  Assert-State $state
  Assert-NothingBeside
  Assert (-not $server.HasExited) 'the server still runs'
}

Row '5 installs while the app and the server run from another folder' {
  Install $Shipped
  $app = Start-Noted $ownCopy
  Assert-NotedWindow $app
  $server = Start-NotedServer $ownCopy
  $copied = Start-NotedServer (Join-Path $localData 'mcp')
  Install $Newer
  Assert-Installed $newerName
  Assert (-not $app.HasExited -and -not $server.HasExited -and -not $copied.HasExited) 'all three still run'
}

Row '6 upgrades (older to shipped to newer)' {
  Install $Older
  Assert (Test-Path -LiteralPath (Join-Path $installed $oldOnly)) 'the older version has its own file'
  Install $Shipped
  Assert-Installed $shippedName
  Assert (-not (Test-Path -LiteralPath (Join-Path $installed $oldOnly))) 'the file the new version dropped is gone'
  Assert-NothingBeside
  Assert (Test-Path -LiteralPath (Join-Path $installed $dropped)) 'the shipped version has a file the newer one drops'
  Install $Newer
  Assert-Installed $newerName
  Assert (-not (Test-Path -LiteralPath (Join-Path $installed $dropped))) 'that file is gone too'
  Assert-NothingBeside
  $extra = @([IO.Directory]::GetFiles($installed, 'unins*') | ForEach-Object { [IO.Path]::GetFileName($_) } | Where-Object { $_ -notmatch '^unins000\.' })
  Assert ($extra.Count -eq 0) "one uninstaller $($extra -join ', ')"
}

Row '7 the user''s files in the installed folder survive an upgrade and an uninstall' {
  Install $Shipped
  $mine = 'mine.txt', 'data\mine.txt', 'my folder\deep\mine.txt'
  foreach ($name in $mine) {
    [void](New-Item -ItemType Directory -Force (Split-Path -Parent (Join-Path $installed $name)))
    [IO.File]::WriteAllText((Join-Path $installed $name), "the user's $name")
  }
  Install $Newer
  Assert-NothingBeside
  foreach ($name in $mine) { Assert ([IO.File]::ReadAllText((Join-Path $installed $name)) -eq "the user's $name") "$name is there after the upgrade" }
  $r = Invoke-Uninstall
  Assert ($r.Code -eq 0) 'it uninstalls'
  $left = @((Get-Tree $installed).Keys | Sort-Object)
  Assert (($left -join '|') -eq (@($mine | Sort-Object) -join '|')) "only the user's files are left ($($left -join ', '))"
  Assert ($r.Text.Contains('Files that didn''t come with Noted are still in')) 'the uninstaller says files are left'
  Assert ($null -eq (Get-Entry)) 'the uninstall entry is gone'
  # Without Noted's list the folder is the user's own: installing again keeps
  # it whole beside the new one.
  $before = Get-Tree $installed
  Install $Shipped
  Assert-Installed $shippedName
  $beside = @(Get-Beside)
  Assert ($beside.Count -eq 1 -and $beside[0] -like 'Noted.kept-*') "one kept folder after installing again ($($beside -join ', '))"
  Assert-Same $before (Join-Path $programs $beside[0]) 'the folder that was kept'
}

Row '7b a user file whose name the new version takes is kept beside it' {
  Install $Shipped
  [IO.File]::WriteAllText((Join-Path $installed $newOnly), 'the user''s')
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $newerName
  $beside = @(Get-Beside)
  Assert ($beside.Count -eq 1 -and $beside[0] -like 'Noted.kept-*') "one kept folder ($($beside -join ', '))"
  $kept = Join-Path $programs $beside[0]
  Assert ((@((Get-Tree $kept).Keys) -join '|') -eq $newOnly) 'it holds only that file'
  Assert ([IO.File]::ReadAllText((Join-Path $kept $newOnly)) -eq 'the user''s') 'with its content'
}

foreach ($case in @(
    @{ Name = '8a the last file fails'; Hook = 'fail-file'; Rollback = $true; Start = $true },
    @{ Name = '8b the shortcut fails'; Hook = 'fail-shortcut'; Rollback = $true; Start = $true },
    @{ Name = '8c the marker fails after Inno has finished'; Hook = 'fail-marker'; Rollback = $false; Start = $false },
    @{ Name = '19 Cancel while files are copied'; Hook = 'cancel'; Rollback = $true; Start = $false })) {
  Row "$($case.Name): the old version is back" {
    Install $Shipped
    [IO.File]::WriteAllText((Join-Path $installed 'mine.txt'), 'the user''s')
    $state = Get-State
    $r = Invoke-Setup $Newer "/HOOK=$($case.Hook)"
    Assert ($r.Code -ne 0) "it fails (exit code $($r.Code))"
    if ($case.Rollback) { Assert ($r.Text.Contains('Rolling back changes.')) 'Inno rolled back' }
    if ($case.Hook -eq 'cancel') { Assert ($r.Code -eq 5 -and $r.Text.Contains('User canceled the installation process.')) 'Inno took it as Cancel' }
    Assert ($r.Text.Contains('Noted wasn''t installed. The version you had is still there.') -or $r.Text.Contains('Noted: the old version is back')) 'it says the old version is there'
    Assert-State $state
    Assert-NothingBeside
    if ($case.Start) { Assert-NotedWindow (Start-Noted $installed) }
  }
}

Row '8d a first install that fails leaves nothing' {
  $r = Invoke-Setup $Newer '/HOOK=fail-file'
  Assert ($r.Code -ne 0) "it fails (exit code $($r.Code))"
  Assert (-not (Test-Path -LiteralPath $installed)) 'no installed folder'
  Assert (-not (Test-Path -LiteralPath $menu)) 'no Start menu folder'
  Assert ($null -eq (Get-Entry)) 'no uninstall entry'
  Assert-NothingBeside
}

foreach ($case in @(
    @{ Name = '9a stopped before the first file'; Point = 'pause-first'; DropList = $false },
    @{ Name = '9b stopped before the last file'; Point = 'pause-last'; DropList = $false },
    @{ Name = '9c stopped with files there but no list'; Point = 'pause-last'; DropList = $true })) {
  Row "$($case.Name), then run again" {
    Install $Shipped
    [IO.File]::WriteAllText((Join-Path $installed 'mine.txt'), 'the user''s')
    $before = Get-Tree $installed
    Stop-SetupAt $case.Point
    Assert-Same $before $previous 'the old version in Noted.previous'
    Assert (-not (Test-Path -LiteralPath (Join-Path $installed '.setup-complete'))) 'the new one has no marker'
    if ($case.DropList) {
      Remove-Item -LiteralPath (Join-Path $installed 'installed-files.txt') -Force
      Assert (Test-Path -LiteralPath (Join-Path $installed 'noted.exe')) 'the unfinished folder has files and no list'
    }
    Install $Newer
    Assert-Installed $newerName
    Assert-NothingBeside
    $listed = @([IO.File]::ReadAllLines((Join-Path $installed 'installed-files.txt')))
    $extra = @((Get-Tree $installed).Keys | Where-Object { $listed -notcontains $_ -and $_ -notmatch '^unins000\.(exe|dat|msg)$' })
    Assert (($extra -join '|') -eq 'mine.txt') "besides Noted only the user's file is there ($($extra -join ', '))"
  }
}

Row '10 a silent downgrade is refused' {
  Install $Newer
  $state = Get-State
  Assert-Refused (Invoke-Setup $Shipped) 'The Noted you have is newer than this one, so this one wasn''t installed. Nothing was changed.'
  Assert-State $state
  Assert-NothingBeside
}

Row '10b a downgrade refused after a recovery does not say nothing was changed' {
  Install $Shipped
  Stop-SetupAt 'pause-clean'
  $before = Get-Tree $installed
  $r = Invoke-Setup $Shipped
  Assert-Refused $r 'The Noted you have is newer than this one, so this one wasn''t installed.'
  Assert (-not $r.Text.Contains('Nothing was changed')) 'it does not say nothing was changed'
  Assert-Same $before $installed 'the newer version'
  Assert-NothingBeside
}

foreach ($case in @(
    @{ Name = '21 a file of Noted''s is open in another program'; Recovery = $false },
    @{ Name = '21b the same after a recovery'; Recovery = $true })) {
  Row "$($case.Name): refused" {
    Install $Shipped
    if ($case.Recovery) { Stop-SetupAt 'pause-clean' }
    $before = Get-Tree $installed
    $open = [IO.File]::Open((Join-Path $installed 'LICENSE'), 'Open', 'Read', 'Read')
    try { $r = Invoke-Setup $Newer } finally { $open.Dispose() }
    Assert-Refused $r "Another program is using $installed. Close it and run this again."
    Assert ($r.Text.Contains('Nothing was changed') -ne $case.Recovery) 'it says nothing was changed only when that is so'
    Assert-Same $before $installed 'the installed version'
    Assert-NothingBeside
  }
}

Row '11 uninstall is refused while the app or the server runs' {
  Install $Shipped
  $state = Get-State
  $app = Start-Noted $installed
  Assert-NotedWindow $app
  Assert-Refused (Invoke-Uninstall) 'Noted is running. Close it and run this again. Nothing was changed.'
  Assert-State $state
  Stop-Tree $app
  $server = Start-NotedServer $installed
  Assert-Refused (Invoke-Uninstall) 'An AI app is using Noted''s AI server.'
  Assert-State $state
  Assert (-not $server.HasExited) 'the server still runs'
}

Row '12 uninstall (the shipped installer)' {
  Install $Shipped
  $r = Invoke-Uninstall
  Assert ($r.Code -eq 0) 'it uninstalls'
  Assert (-not (Test-Path -LiteralPath $installed)) 'the installed folder is gone'
  Assert (-not (Test-Path -LiteralPath $menu)) 'the Start menu folder is gone'
  Assert ($null -eq (Get-Entry)) 'the uninstall entry is gone'
  Assert-NothingBeside
  $start = $r.Text.IndexOf('Noted: before: ')
  $end = $r.Text.IndexOf('Noted: after: ')
  Assert ($start -ge 0 -and $end -gt $start) 'it says what is kept before and after'
  $said = @{ before = $r.Text.Substring($start, $end - $start); after = $r.Text.Substring($end) }
  foreach ($when in 'before', 'after') {
    foreach ($folder in $appData, $localData, $keysData) { Assert ($said[$when].Contains($folder)) "it names $folder $when removing" }
  }
}

Row '12b uninstall after an upgrade, with no stored keys folder' {
  Install $Shipped
  Install $Newer
  $aside = "$keysData.aside"
  [IO.Directory]::Move($keysData, $aside)
  try { $r = Invoke-Uninstall } finally { [IO.Directory]::Move($aside, $keysData) }
  Assert ($r.Code -eq 0) 'it uninstalls'
  Assert (-not (Test-Path -LiteralPath $installed)) 'the installed folder is gone'
  Assert (-not (Test-Path -LiteralPath $menu)) 'the Start menu folder is gone'
  Assert ($r.Text.Contains($appData) -and -not $r.Text.Contains($keysData)) 'it does not name a stored keys folder that is not there'
}

Row '13 a second setup is refused while a setup runs' {
  Install $Shipped
  $hook = New-HookFolder
  $run = Start-Setup $Newer "/HOOK=pause-last /HOOKDIR=`"$hook`""
  Assert (Wait-Until { Test-Path -LiteralPath (Join-Path $hook 'paused') } 120) 'the first setup is installing'
  $before = Get-Tree $installed
  $aside = Get-Tree $previous
  Assert-Refused (Invoke-Setup $Shipped) 'Noted is already being installed or removed. Wait until that ends and run this again. Nothing was changed.'
  Assert-Same $before $installed 'the folder being installed'
  Assert-Same $aside $previous 'the old version set aside'
  [IO.File]::WriteAllText((Join-Path $hook 'go'), 'go')
  Assert ((Complete-Tool $run 'the first setup').Code -eq 0) 'the first setup ends well'
  Assert-Installed $newerName
  Assert-NothingBeside
}

Row '13b uninstall is refused while a setup runs' {
  Install $Shipped
  $state = Get-State
  $held = New-Object Threading.Mutex($false, $setupMutex)
  try { Assert-Refused (Invoke-Uninstall) 'Noted is already being installed or removed.' } finally { $held.Dispose() }
  Assert-State $state
}

Row '13c setup is refused while an uninstall runs' {
  Install $Newer
  $hook = New-HookFolder
  $point = 'pause-uninstall'
  $run = Start-Uninstall "/HOOK=$point /HOOKDIR=`"$hook`""
  Assert (Wait-Until { Test-Path -LiteralPath (Join-Path $hook 'paused') } 120) 'the uninstall has begun'
  # From here on, so that the list it holds open reads the same both times.
  $state = Get-State
  Assert-Refused (Invoke-Setup $Newer) 'Noted is already being installed or removed. Wait until that ends and run this again. Nothing was changed.'
  Assert-State $state
  Assert-NothingBeside
  [IO.File]::WriteAllText((Join-Path $hook 'go'), 'go')
  Assert ((Complete-Uninstall $run).Code -eq 0) 'the uninstall ends well'
  Assert (-not (Test-Path -LiteralPath $installed)) 'the installed folder is gone'
}

Row '14 refuses when the installed folder or Noted.previous is a link' {
  $foreign = New-Foreign
  $before = Get-Tree $foreign
  foreach ($place in $installed, $previous) {
    [void](New-Item -ItemType Junction -Path $place -Value $foreign)
    Assert-Refused (Invoke-Setup $Newer) "$place is a link to another folder."
    Assert (Test-Link $place) 'the link is still there'
    Assert-Same $before $foreign 'the folder it points at'
    Remove-Link $place
  }
  Assert ($null -eq (Get-Entry)) 'no uninstall entry'
}

Row '15 a link inside the installed folder is moved, not followed' {
  $foreign = New-Foreign
  $before = Get-Tree $foreign
  Install $Shipped
  $link = Join-Path $installed 'data\linked'
  [void](New-Item -ItemType Junction -Path $link -Value $foreign)
  Install $Newer
  Assert (Test-Link $link) 'the link is in the new version'
  Assert-Same $before $foreign 'the folder it points at (upgrade)'
  Assert-NothingBeside
  Assert ((Invoke-Uninstall).Code -eq 0) 'it uninstalls'
  Assert (Test-Link $link) 'the link is still there'
  Assert-Same $before $foreign 'the folder it points at (uninstall)'
}

Row '15b one of Noted''s own folders replaced by a link' {
  Install $Shipped
  $elsewhere = Join-Path $Work ('moved-' + [guid]::NewGuid().ToString('N'))
  Copy-Item -LiteralPath (Join-Path $installed 'data') $elsewhere -Recurse
  $before = Get-Tree $elsewhere
  Remove-Item -LiteralPath (Join-Path $installed 'data') -Recurse -Force
  [void](New-Item -ItemType Junction -Path (Join-Path $installed 'data') -Value $elsewhere)
  Assert-Refused (Invoke-Uninstall) "$(Join-Path $installed 'data') is a link to another folder."
  Assert-Same $before $elsewhere 'the folder it points at (uninstall)'
  Install $Newer
  Assert-Installed $newerName
  Assert (-not (Test-Link (Join-Path $installed 'data'))) 'the new version has its own data folder'
  Assert-Same $before $elsewhere 'the folder it points at (upgrade)'
}

Row '16 /DIR= elsewhere is refused' {
  Install $Shipped
  $state = Get-State
  $other = Join-Path $Work 'other place'
  Assert-Refused (Invoke-Setup $Newer "/DIR=`"$other`"") 'Noted can only be installed in'
  Assert (-not (Test-Path -LiteralPath $other)) 'nothing was made there'
  Assert-State $state
  Assert-NothingBeside
}

Row '17 refuses while the app runs, with Noted.previous there' {
  Install $Shipped
  Stop-SetupAt 'pause-last'
  $before = Get-Tree $installed
  $old = Get-Tree $previous
  $app = Start-Noted $previous
  Assert-NotedWindow $app
  Assert-Refused (Invoke-Setup $Newer) 'Noted is running. Close it and run this again. Nothing was changed.'
  Assert-Same $before $installed 'the unfinished version'
  Assert-Same $old $previous 'the old version'
  Stop-Tree $app
  Install $Newer
  Assert-Installed $newerName
  Assert-NothingBeside
}

Row '18 stopped while cleaning up, then setup, then uninstall' {
  Install $Shipped
  $whole = (Get-Tree $installed).Count
  Stop-SetupAt 'pause-clean'
  Assert (Test-Path -LiteralPath (Join-Path $installed '.setup-complete')) 'the new version is complete'
  $left = Get-Tree $previous
  Assert (-not $left.ContainsKey('.setup-complete') -and $left.ContainsKey('installed-files.txt')) 'the old one lost its marker first and still has its list'
  Assert ($left.Count -lt $whole -and $left.Count -gt 2) "it is partly cleaned ($($left.Count) of $whole files)"
  Install $Newer
  Assert-Installed $newerName
  Assert-NothingBeside
  Assert ((Invoke-Uninstall).Code -eq 0) 'it uninstalls'
  Assert (-not (Test-Path -LiteralPath $installed)) 'the installed folder is gone'
  Assert (-not (Test-Path -LiteralPath $menu)) 'the Start menu folder is gone'
}

Row '18b stopped while cleaning up, then uninstall, then setup' {
  Install $Shipped
  Stop-SetupAt 'pause-clean'
  $left = Get-Tree $previous
  Assert ((Invoke-Uninstall).Code -eq 0) 'the new version uninstalls'
  Assert (-not (Test-Path -LiteralPath $installed)) 'the installed folder is gone'
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $newerName
  $beside = @(Get-Beside)
  Assert ($beside.Count -eq 1 -and $beside[0] -like 'Noted.kept-*') "the partly removed version is set aside ($($beside -join ', '))"
  $kept = Join-Path $programs $beside[0]
  Assert-Same $left $kept 'what was left of the old version'
  Assert ($r.Text.Contains("What was left of it is in $kept.")) 'it says where'
}

Row '20 neither folder complete: refused, both left' {
  Install $Shipped
  Stop-SetupAt 'pause-last'
  Remove-Item -LiteralPath (Join-Path $previous '.setup-complete') -Force
  $before = Get-Tree $installed
  $old = Get-Tree $previous
  Assert-Refused (Invoke-Setup $Newer) 'neither folder holds a complete Noted'
  Assert-Same $before $installed 'the unfinished version'
  Assert-Same $old $previous 'the old version'
}

# ---- A folder that Noted's setup didn't make ----

# Files by name and text in $Folder.
function Add-File([string]$Folder, [hashtable]$Files) {
  foreach ($name in $Files.Keys) {
    $path = Join-Path $Folder $name
    [void](New-Item -ItemType Directory -Force (Split-Path -Parent $path))
    [IO.File]::WriteAllText($path, $Files[$name])
  }
}

# The folder that held $Before is kept whole as the one folder beside A, and
# the log names it.
function Assert-KeptWhole($Before, [string]$Text) {
  $beside = @(Get-Beside)
  $there = @($(foreach ($name in @('Noted') + $beside) { (Get-Tree (Join-Path $programs $name)).Values }))
  $lost = @($Before.Keys | Where-Object { $there -notcontains $Before[$_] } | Sort-Object)
  Assert ($lost.Count -eq 0) "none of its files was deleted $($lost -join ', ')"
  Assert ($beside.Count -eq 1 -and $beside[0] -like 'Noted.kept-*') "one kept folder ($($beside -join ', '))"
  $kept = Join-Path $programs $beside[0]
  Assert-Same $Before $kept 'the folder that was kept'
  Assert ($Text -match ("wasn't put there by Noted's setup\. It was kept as it was:\s+" + [regex]::Escape($kept))) 'it says so and where'
}

$foreignList = "holiday.txt`r`nphotos\one.txt`r`n"
# What a right second line of that list would be.
$foreignHash = "# sha256 $(Get-InstalledFileListHash 'holiday.txt', 'photos\one.txt')"
$foreignFiles = @{ 'holiday.txt' = 'the user''s holiday'; 'photos\one.txt' = 'the user''s photo'; 'other.txt' = 'the user''s other file' }
foreach ($case in @(
    @{ Name = '22 with an unrelated installed-files.txt'; More = @{ 'installed-files.txt' = $foreignList } },
    @{ Name = '22b with a list, .setup-complete and unins000.dat of its own'; More = @{ 'installed-files.txt' = $foreignList; '.setup-complete' = 'the user''s mark'; 'unins000.dat' = 'the user''s data' } },
    @{ Name = '22c with a list and .update-trial of its own'; More = @{ 'installed-files.txt' = $foreignList; '.update-trial' = 'the user''s trial' } },
    @{ Name = '22d with a list whose first line is only nearly Noted''s'; More = @{ 'installed-files.txt' = "# Noted 1.0.0`r`n$foreignHash`r`n$foreignList" } },
    @{ Name = '22h with a list that has Noted''s first line and no second'; More = @{ 'installed-files.txt' = "# Noted 1.0.0.0`r`n$foreignList" } },
    @{ Name = '22e with .setup-complete and unins000.dat and no list'; More = @{ '.setup-complete' = 'the user''s mark'; 'unins000.dat' = 'the user''s data' } },
    @{ Name = '22f with no list'; More = @{} })) {
  Row "$($case.Name): a folder Noted didn't make is kept whole" {
    Add-File $installed $foreignFiles
    Add-File $installed $case.More
    $before = Get-Tree $installed
    $r = Invoke-Setup $Newer
    Assert ($r.Code -eq 0) 'it installs'
    Assert-Installed $newerName
    Assert-KeptWhole $before $r.Text
  }
}

Row '22g a Noted unpacked from the zip into the installed folder is kept whole' {
  [void](New-Item -ItemType Directory -Force $installed)
  Copy-Item (Join-Path $StagedFolder '*') $installed -Recurse
  Add-File $installed @{ 'mine.txt' = 'the user''s' }
  $before = Get-Tree $installed
  Assert (-not $before.ContainsKey('installed-files.txt')) 'it has no list'
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $newerName
  Assert-KeptWhole $before $r.Text
}

Row '23 a Noted.previous without a list: removed when empty, else kept whole' {
  Install $Shipped
  [void](New-Item -ItemType Directory -Force $previous)
  Install $Shipped
  Assert-NothingBeside
  Add-File $previous $foreignFiles
  $before = Get-Tree $previous
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $newerName
  Assert-KeptWhole $before $r.Text
}

Row '23b the same while a file in it is open: refused and named, kept by the next setup' {
  Install $Shipped
  Add-File $previous $foreignFiles
  $state = Get-State
  $before = Get-Tree $previous
  $open = [IO.File]::Open((Join-Path $previous 'holiday.txt'), 'Open', 'Read', 'Read')
  try { $r = Invoke-Setup $Newer } finally { $open.Dispose() }
  Assert-Refused $r "Another program is using $previous. Close it and run this again."
  Assert-Same $before $previous 'the folder that couldn''t be renamed'
  Assert ($r.Text -match ("It was kept as it was:\s+" + [regex]::Escape($previous))) 'it says where it is'
  Assert-State $state
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $newerName
  Assert-KeptWhole $before $r.Text
}

Row '24 an unfinished version whose list isn''t Noted''s is kept whole when the old one goes back' {
  Install $Shipped
  Stop-SetupAt 'pause-last'
  Add-File $installed $foreignFiles
  Add-File $installed @{ 'installed-files.txt' = $foreignList }
  $before = Get-Tree $installed
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $newerName
  Assert-KeptWhole $before $r.Text
}

Row '24b an installed Noted whose list got a line of the user''s is kept whole' {
  Install $Shipped
  Add-File $installed @{ 'my-notes.txt' = 'the user''s notes' }
  [IO.File]::AppendAllText((Join-Path $installed 'installed-files.txt'), "my-notes.txt`r`n")
  $before = Get-Tree $installed
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0) 'it installs'
  Assert-Installed $newerName
  Assert-KeptWhole $before $r.Text
  $kept = Join-Path $programs (@(Get-Beside)[0])
  Assert ([IO.File]::ReadAllText((Join-Path $kept 'my-notes.txt')) -ceq 'the user''s notes') 'the user''s file is as it was'
  Assert ([IO.File]::ReadAllText((Join-Path $kept 'installed-files.txt')).EndsWith("`r`nmy-notes.txt`r`n")) 'the edited list is as it was'
  Assert-NotedWindow (Start-Noted $installed)
}

# ---- Update mode, installer only ----

foreach ($case in @(
    @{ Name = 'U1 killed with the old version moved (step 2)'; Point = 'pause-first' },
    @{ Name = 'U2 killed while files land (step 3)'; Point = 'pause-last' },
    @{ Name = 'U3 killed before the new version has started (step 4)'; Point = 'pause-trial' })) {
  Row "$($case.Name), then the RunOnce command" {
    Install $Shipped
    [IO.File]::WriteAllText((Join-Path $installed 'mine.txt'), 'the user''s')
    $before = Get-Tree $installed
    $hook = New-HookFolder
    $u = Start-Ready $Newer "/HOOK=$($case.Point) /HOOKDIR=`"$hook`""
    Close-StandIn $u.Attempt $u.StandIn
    Assert (Wait-Until { (Test-Path -LiteralPath (Join-Path $hook 'paused')) -or $u.Run.Process.HasExited } 120) "setup stopped at $($case.Point)"
    Assert (-not $u.Run.Process.HasExited) 'and still runs'
    Assert-Same $before $previous 'the old version in Noted.previous'
    if ($case.Point -eq 'pause-trial') {
      Assert ((Test-Path -LiteralPath $trial) -and (Test-Path -LiteralPath (Join-Path $installed '.setup-complete'))) 'the new version has its trial file and marker'
    }
    Stop-Tree $u.Run.Process
    Invoke-RunOnce
    Assert-Installed $shippedName
    Assert-Same $before $installed 'the old version'
    Assert-NothingLeft
    Assert (@(Get-NotedFromA).Count -eq 0) 'recovery starts nothing'
  }
}

Row 'U4 after step 4 a setup by hand puts the old one back first, and the RunOnce command then only goes' {
  Install $Shipped
  $hook = New-HookFolder
  $u = Start-Ready $Newer "/HOOK=pause-trial /HOOKDIR=`"$hook`""
  Close-StandIn $u.Attempt $u.StandIn
  Assert (Wait-Until { Test-Path -LiteralPath (Join-Path $hook 'paused') } 120) 'setup stopped with the new version complete'
  Stop-Tree $u.Run.Process
  $r = Invoke-Setup $Newer
  Assert ($r.Code -eq 0 -and $r.Text.Contains('Noted: an earlier setup stopped while installing')) 'the old one was put back, then installed over'
  Assert-Installed $newerName
  Assert (-not (Test-Path -LiteralPath $trial)) 'no trial file'
  $after = Get-Tree $installed
  Invoke-RunOnce
  Assert-Same $after $installed 'the installed version'
  Assert-NothingLeft
}

Row 'U5 the recovery waits while Noted runs' {
  Install $Shipped
  $before = Get-Tree $installed
  $hook = New-HookFolder
  $u = Start-Ready $Newer "/HOOK=pause-last /HOOKDIR=`"$hook`""
  Close-StandIn $u.Attempt $u.StandIn
  Assert (Wait-Until { Test-Path -LiteralPath (Join-Path $hook 'paused') } 120) 'setup stopped while installing'
  Stop-Tree $u.Run.Process
  $app = Start-Noted $previous
  Assert-NotedWindow $app
  Invoke-RunOnce
  Assert ((Get-RunOnce) -ne '') 'the value is there for the next sign-in'
  Assert-Same $before $previous 'the old version'
  Stop-Tree $app
  Invoke-RunOnce
  Assert-Same $before $installed 'the old version'
  Assert-NothingLeft
}

Row 'U6 closing says abort: nothing changes and the old one opens' {
  Install $Shipped
  $state = Get-State
  $u = Start-Ready $Newer
  Close-StandIn $u.Attempt $u.StandIn 'abort'
  [void](Complete-Tool $u.Run 'the update')
  Assert ((Get-Result $u.Attempt) -eq 'unsaved 1') "result.json says unsaved ($(Get-Result $u.Attempt))"
  Assert-OldStarted
  Assert-State $state
  Assert-NothingLeft
}

foreach ($case in @(
    @{ Name = 'U7 Noted calls the update off'; Cancel = $true },
    @{ Name = 'U8 Noted ends without closing'; Cancel = $false })) {
  Row "$($case.Name): nothing changes and nothing starts" {
    Install $Shipped
    $state = Get-State
    $u = Start-Ready $Newer
    if ($case.Cancel) { Write-Signal (Join-Path $u.Attempt.U 'cancel') 'cancel' } else { $u.StandIn.StandardInput.Close() }
    [void](Complete-Tool $u.Run 'the update')
    if ($case.Cancel) { Assert (-not $u.StandIn.HasExited) 'the stand-in still runs' }
    Assert ((Get-Result $u.Attempt) -eq '') 'no result.json'
    Assert (@(Get-NotedFromA).Count -eq 0) 'no Noted was started'
    Assert-State $state
    Assert-NothingLeft
  }
}

foreach ($case in @(
    @{ Name = 'U9 the last file fails'; Hook = 'fail-file' },
    @{ Name = 'U10 Cancel while files are copied'; Hook = 'cancel' },
    @{ Name = 'U11 the marker fails'; Hook = 'fail-marker' })) {
  Row "$($case.Name): the old version is back and opens" {
    Install $Shipped
    $state = Get-State
    $u = Start-Ready $Newer "/HOOK=$($case.Hook)"
    Close-StandIn $u.Attempt $u.StandIn
    [void](Complete-Tool $u.Run 'the update')
    Assert ((Get-Result $u.Attempt) -eq 'not-installed 1') "result.json says not-installed ($(Get-Result $u.Attempt))"
    Assert-OldStarted
    Assert-State $state
    Assert-NothingLeft
  }
}

Row 'U12 a new version that doesn''t start: the old one is back and opens' {
  Install $Shipped
  $state = Get-State
  $u = Start-Ready $Broken
  Close-StandIn $u.Attempt $u.StandIn
  $r = Complete-Tool $u.Run 'the update'
  Assert ($r.Text.Contains('Noted: the new version didn''t start')) 'the log says so'
  Assert ((Get-Result $u.Attempt) -eq 'not-started 1') "result.json says not-started ($(Get-Result $u.Attempt))"
  Assert-OldStarted
  Assert-State $state
  Assert-NothingLeft
}

Row 'U13 the old version stays until the trial file is gone' {
  Install $Shipped
  $u = Start-Ready $Newer
  Close-StandIn $u.Attempt $u.StandIn
  Assert (Wait-Until { (Read-Log $u.Run.Log).Contains('Noted: waiting for the new version') } 120) 'setup waits for the new version'
  Assert ((Test-Path -LiteralPath (Join-Path $previous '.setup-complete')) -and (Get-RunOnce) -ne '') 'the old version and the RunOnce value are there'
  # What the new version does once it has started (it may have done so already).
  Remove-Item -LiteralPath $trial -Force -ErrorAction SilentlyContinue
  [void](Complete-Tool $u.Run 'the update')
  Assert ((Get-Result $u.Attempt) -eq 'updated 1') "result.json says updated ($(Get-Result $u.Attempt))"
  Assert-Installed $newerName
  Assert-NothingLeft
  Assert (@(Get-NotedFromA).Count -eq 1) 'one Noted runs from the installed folder'
}

Row 'U14 refused while another Noted window is open' {
  Install $Shipped
  $state = Get-State
  $other = Start-Noted $installed
  Assert-NotedWindow $other
  $attempt = New-Attempt $Newer
  $standIn = Start-StandIn
  $run = Start-Update $attempt $standIn.Id
  Assert ((Wait-Ready $attempt $run) -eq 'busy-window') 'ready says busy-window'
  [void](Complete-Tool $run 'the update')
  Assert (-not $other.HasExited -and -not $standIn.HasExited) 'both still run'
  Assert-State $state
  Assert-NothingLeft
}

foreach ($case in @(
    @{ Name = 'U15 the AI server runs from the installed folder'; Word = 'busy-server'; Mutex = '' },
    @{ Name = 'U16 the setup mutex is held'; Word = 'busy-setup'; Mutex = $setupMutex },
    @{ Name = 'U17 the setup mutex of every sign-in is held'; Word = 'busy-setup'; Mutex = "Global\$setupMutex" },
    @{ Name = 'U18 the setup is not newer'; Word = 'refused'; Mutex = '' })) {
  Row "$($case.Name): refused before the close" {
    Install $Shipped
    $state = Get-State
    $held = $null
    if ($case.Mutex) { $held = New-Object Threading.Mutex($false, $case.Mutex) }
    if ($case.Word -eq 'busy-server') { $server = Start-NotedServer $installed }
    try {
      $setup = if ($case.Word -eq 'refused') { $Shipped } else { $Newer }
      $attempt = New-Attempt $setup
      $standIn = Start-StandIn
      $run = Start-Update $attempt $standIn.Id
      $ready = Wait-Ready $attempt $run
      Assert ($ready -eq $case.Word) "ready says $($case.Word) ($ready)"
      [void](Complete-Tool $run 'the update')
      Assert (-not $standIn.HasExited) 'the stand-in still runs'
      if ($case.Mutex) { Assert-Refused (Invoke-Setup $Newer) 'Noted is already being installed or removed.' }
    } finally { if ($held) { $held.Dispose() } }
    Assert-State $state
    Assert-NothingLeft
  }
}

Row 'U19 a trial file with no old version is only deleted, by setup and by uninstall' {
  Install $Shipped
  [IO.File]::WriteAllText($trial, '0.1.0.1')
  Install $Newer
  Assert-Installed $newerName
  Assert-NothingLeft
  [IO.File]::WriteAllText($trial, '9.9.9.1')
  Assert ((Invoke-Uninstall).Code -eq 0) 'it uninstalls'
  Assert (-not (Test-Path -LiteralPath $installed)) 'the installed folder is gone'
}

# ---- The Update button (needs the app's half) ----

Row 'A1 the button updates, and the new version runs on the same page' {
  $app = Start-Hooked 'new'
  try {
    Wait-Offered $app
    Send-Click $app
    [void](Wait-HookState $app.R { param($s) $s.version -eq '0.1.0-build2' -and $s.started -and $s.pid -ne $app.Process.Id -and $s.page -eq 'seeded-second' } 240 'the new version runs on the same page')
    Assert ($app.Process.HasExited) 'the old one has ended'
    Assert (Wait-Until { -not (Test-Path -LiteralPath $previous) -and (Get-RunOnce) -eq '' } 120) 'the old version is cleaned away'
    Assert-Installed '0.1.0-build2'
    Assert-NothingLeft
  } finally { Stop-Feed }
}

Row 'A2 a new version that doesn''t start: the old one is back, running, and says so' {
  $app = Start-Hooked 'broken'
  try {
    Wait-Offered $app
    Send-Click $app
    [void](Wait-HookState $app.R { param($s) $s.version -eq '0.1.0-build1' -and $s.pid -ne $app.Process.Id -and $s.message -eq 'Not updated: the new version didn''t start, so you have the old one back.' } 240 'the old version runs and says why')
    Assert (Wait-Until { (Get-RunOnce) -eq '' } 60) 'no RunOnce value'
    Assert-Installed '0.1.0-build1'
    Assert-NothingLeft
  } finally { Stop-Feed }
}

Row 'A3 something unsaved keeps Noted open' {
  $app = Start-Hooked 'new' -KeptEdit
  try {
    Wait-Offered $app
    Assert-StaysOpen $app 'Not updated: some of your changes aren''t saved yet.' (Get-State)
  } finally { Stop-Feed }
}

foreach ($case in @(
    @{ Name = 'A4 offline at the click'; File = 'offline'; Text = 'offline' },
    @{ Name = 'A5 a signature refused at the click'; File = 'noted-update.json.sig'; Text = ([Convert]::ToBase64String((New-Object byte[] 64))) })) {
  Row "$($case.Name): nothing changes" {
    $app = Start-Hooked 'new'
    try {
      Wait-Offered $app
      [IO.File]::WriteAllText((Join-Path $app.Serve $case.File), $case.Text)
      Assert-StaysOpen $app '?*' (Get-State)
    } finally { Stop-Feed }
  }
}

Row 'A6 a second Noted window at the click' {
  $app = Start-Hooked 'new'
  try {
    Wait-Offered $app
    $other = Start-Noted $installed -Updates (New-Scratch 'r')
    Assert-NotedWindow $other
    Assert-StaysOpen $app 'Not updated: another Noted window is open.' (Get-State)
  } finally { Stop-Feed }
}

# ---- Old copies and the AI server (old-copies.ps1, as the installed app runs it) ----
# These rows change the maintainer's copy, its shortcuts and the server copy on
# purpose, so they run last and compare only the user's own files (-OldCopies).

$mcpDir = Join-Path $localData 'mcp'
$mcpCopy = Join-Path $mcpDir 'noted_mcp.exe'
$taskbarLink = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar\Noted (old).lnk'
$pageCommand = 'Software\Classes\Noted.Page\shell\open\command'
$withCommand = 'Software\Classes\Applications\noted.exe\shell\open\command'

# Runs the installed script as the app does and returns its JSON.
function Invoke-OldCopies([string]$Mode) {
  $system = [Environment]::GetFolderPath('System')
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $system 'WindowsPowerShell\v1.0\powershell.exe'
  $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path $installed 'old-copies.ps1')`" $Mode"
  $psi.WorkingDirectory = $system
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  # pwsh's module folders would not load in Windows PowerShell.
  $psi.EnvironmentVariables.Remove('PSModulePath')
  $p = Start-CheckedProcess $psi
  $script:started += $p
  $errors = $p.StandardError.ReadToEndAsync()
  $out = New-Object IO.MemoryStream
  $copy = $p.StandardOutput.BaseStream.CopyToAsync($out)
  if (-not $p.WaitForExit(180000)) { Stop-Tree $p; throw "old-copies.ps1 $Mode did not end" }
  [void]$copy.Wait(30000)
  $bytes = $out.ToArray()
  $text = [Text.Encoding]::UTF8.GetString($bytes)
  Write-Host "    $Mode -> $text"
  Assert ($p.ExitCode -eq 0) "old-copies.ps1 $Mode ends with 0 ($($p.ExitCode): $($errors.Result))"
  Assert ($bytes.Length -gt 1 -and $bytes[0] -eq 0x7B) 'it writes JSON with no byte order mark'
  $text | ConvertFrom-Json
}

function Set-ClassValue([string]$Path, [string]$Value) {
  $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($Path)
  $key.SetValue('', $Value)
  $key.Close()
}
function Get-ClassValue([string]$Path) {
  $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Path)
  if (-not $key) { return '' }
  try { [string]$key.GetValue('') } finally { $key.Close() }
}
function Get-LinkTarget([string]$Lnk) { (New-Object -ComObject WScript.Shell).CreateShortcut($Lnk).TargetPath }

# The maintainer's copy as a package leaves it, with a shortcut in three places
# and two associations that open it.
function New-OldSetUp([string]$Setup = $Shipped) {
  Install $Setup
  Remove-Folder $ownCopy
  [void](New-Item -ItemType Directory -Force $ownCopy)
  Copy-Item (Join-Path $StagedFolder '*') $ownCopy -Recurse
  $shell = New-Object -ComObject WScript.Shell
  foreach ($path in $ownLinks + $taskbarLink) {
    [void](New-Item -ItemType Directory -Force (Split-Path -Parent $path))
    $link = $shell.CreateShortcut($path)
    $link.TargetPath = Join-Path $ownCopy 'noted.exe'
    $link.Arguments = '--kept'
    $link.Save()
  }
  foreach ($path in $pageCommand, $withCommand) { Set-ClassValue $path ('"' + (Join-Path $ownCopy 'noted.exe') + '" "%1"') }
}

function Move-OldCopies {
  $list = Invoke-OldCopies '-List'
  Invoke-OldCopies "-Move -Token $($list.token)"
}

# The AI server's stored copy: a fake that answers with $Version, or not at all.
function Set-Server([string]$Version, [string]$Mode = 'answer') {
  Remove-Folder $mcpDir
  [void](New-Item -ItemType Directory -Force $mcpDir)
  $fakes = Join-Path ([IO.Path]::GetTempPath()) ('noted-old-' + [guid]::NewGuid().ToString('N'))
  try {
    $fake = Join-Path $fakes 'fake.exe'
    New-FakeMcpServer $fake $Version 'runner' $Mode
    Copy-Item -LiteralPath $fake $mcpCopy
  } finally { Remove-Item -LiteralPath $fakes -Recurse -Force -ErrorAction SilentlyContinue }
}
function Restore-Server {
  foreach ($p in $script:started) { try { if (-not $p.HasExited) { Stop-Tree $p } } catch { } }
  Remove-Folder $mcpDir
  [void](New-Item -ItemType Directory -Force $mcpDir)
  Copy-Item (Join-Path $StagedFolder 'noted_mcp.exe') $mcpDir
}
function Assert-ServerIsInstalled {
  Assert ((Get-FileHash -LiteralPath $mcpCopy).Hash -eq (Get-FileHash -LiteralPath (Join-Path $installed 'noted_mcp.exe')).Hash) 'the stored server is the installed one'
}

function Get-LeftWhy($Answer, [string]$Path) { @($Answer.left | Where-Object { $_.path -eq $Path } | ForEach-Object { $_.why }) -join ',' }

Row -OldCopies 'O1 the old copy is listed, and removed with its shortcuts and associations moved' {
  New-OldSetUp
  $programsBefore = Get-Tree $installed
  $server = Get-Tree $mcpDir
  $copy = Get-Tree $ownCopy
  $list = Invoke-OldCopies '-List'
  Assert (@($list.copies).Count -eq 1 -and $list.copies[0].path -eq $ownCopy) 'the old copy is listed'
  $where = (@($list.opens | Where-Object { $_.kind -eq 'shortcut' } | ForEach-Object { $_.where }) | Sort-Object) -join ','
  Assert ($where -eq 'desktop,startmenu,taskbar') "its three shortcuts are listed, not the installer's ($where)"
  Assert (@($list.opens | Where-Object { $_.kind -eq 'association' }).Count -eq 2) 'its two associations are listed'
  Assert-Same $copy $ownCopy 'the listed copy'
  $answer = Invoke-OldCopies "-Move -Token $($list.token)"
  Assert ($answer.result -eq 'done' -and @($answer.moved).Count -eq 5 -and @($answer.left).Count -eq 0) 'all of it is moved, nothing left'
  Assert (-not (Test-Path -LiteralPath $ownCopy)) 'every file of the package is Noted''s own, so the folder is gone'
  $new = Join-Path $installed 'noted.exe'
  foreach ($path in $ownLinks + $taskbarLink) {
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
    Assert ($link.TargetPath -eq $new -and $link.Arguments -eq '--kept' -and $link.WorkingDirectory -eq $installed) "$path opens A, its arguments kept"
  }
  foreach ($path in $pageCommand, $withCommand) { Assert ((Get-ClassValue $path) -eq ('"' + $new + '" "%1"')) "$path opens A" }
  Assert-Same $programsBefore $installed 'the installed version'
  Assert-Same $server $mcpDir 'the server copy'
  $after = Invoke-OldCopies '-List'
  Assert (@($after.copies).Count -eq 0 -and @($after.opens).Count -eq 0) 'nothing is found afterwards'
}

Row -OldCopies 'O2 a running old copy is left whole, and goes once it has ended' {
  New-OldSetUp
  $running = Start-Noted $ownCopy
  Assert-NotedWindow $running
  $copy = Get-Tree $ownCopy
  $answer = Move-OldCopies
  Assert ((Get-LeftWhy $answer $ownCopy) -eq 'open') 'left: is open'
  Assert-Same $copy $ownCopy 'the running copy'
  Assert (-not $running.HasExited) 'it still runs'
  Assert ((Get-LinkTarget $ownLinks[1]) -eq (Join-Path $installed 'noted.exe')) 'its shortcut is moved all the same'
  Stop-Tree $running
  $answer = Move-OldCopies
  Assert (@($answer.removed).Count -eq 1 -and -not (Test-Path -LiteralPath $ownCopy)) 'the rerun removes it'
}

Row -OldCopies 'O3 a link keeps the copy; a user''s file keeps its folder' {
  New-OldSetUp
  $foreign = New-Foreign
  $outside = Get-Tree $foreign
  $link = Join-Path $ownCopy 'data\linked'
  [void](New-Item -ItemType Junction -Path $link -Value $foreign)
  $mine = Join-Path $ownCopy 'data\mine.txt'
  [IO.File]::WriteAllText($mine, 'mine')
  $copy = Get-Tree $ownCopy
  $answer = Move-OldCopies
  Assert ((Get-LeftWhy $answer $ownCopy) -eq 'link') 'left: has a link in it'
  Assert-Same $copy $ownCopy 'the copy with a link'
  Assert-Same $outside $foreign 'what the link points to'
  Remove-Link $link
  $answer = Move-OldCopies
  Assert ((Get-LeftWhy $answer $ownCopy) -eq 'files') 'left: the user''s files'
  $left = (@((Get-Tree $ownCopy).Keys) | Sort-Object) -join ','
  Assert ($left -eq 'data\mine.txt') "only the user's file stays ($left)"
  # A copy that is itself a link is not listed, though all of a package is
  # behind it.
  Remove-Folder $ownCopy
  $elsewhere = New-Scratch 'elsewhere'
  Copy-Item (Join-Path $StagedFolder '*') $elsewhere -Recurse
  $package = Get-Tree $elsewhere
  [void](New-Item -ItemType Junction -Path $ownCopy -Value $elsewhere)
  try {
    Assert (@((Invoke-OldCopies '-List').copies).Count -eq 0) 'a linked folder is not a copy'
    Assert-Same $package $elsewhere 'what it points to'
  } finally { Remove-Link $ownCopy }
}

# How a removal gets there, and that it stops, is old-copies.tests.ps1's: no
# program can hold noted.exe so that it passes for not running and yet stays.
Row -OldCopies 'O4 what a removal stopped at noted.exe leaves is found again and finished' {
  New-OldSetUp
  Get-ChildItem -LiteralPath $ownCopy -Recurse -File -Force | Where-Object { $_.FullName -ne (Join-Path $ownCopy 'noted.exe') } | Remove-Item -Force
  Assert ((@((Get-Tree $ownCopy).Keys) -join ',') -eq 'noted.exe') 'only noted.exe is left, in its folders'
  Assert (@((Invoke-OldCopies '-List').copies).Count -eq 1) 'it is found again'
  $answer = Move-OldCopies
  Assert (@($answer.removed).Count -eq 1 -and -not (Test-Path -LiteralPath $ownCopy)) 'the rerun finishes it'
}

Row -OldCopies 'O5 the server is updated while a session runs the old one; none, newer and silent are left' {
  Install $Shipped
  try {
    Remove-Folder $mcpDir
    Assert ((Invoke-OldCopies '-RefreshServer').result -eq 'none') 'none is installed'
    Assert (-not (Test-Path -LiteralPath $mcpDir)) 'and none was made'

    Set-Server '0.0.1'
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $mcpCopy
    $psi.Arguments = '--no-isolation-check'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $session = Start-CheckedProcess $psi
    $script:started += $session
    $session.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize"}')
    Assert ($session.StandardOutput.ReadLineAsync().Wait(10000)) 'a session runs the old server'
    Assert ((Invoke-OldCopies '-RefreshServer').result -eq 'updated') 'it is updated'
    Assert-ServerIsInstalled
    Assert (-not $session.HasExited) 'the session still runs'
    Assert ((Invoke-OldCopies '-RefreshServer').result -eq 'current') 'and is current now'
    Stop-Tree $session

    foreach ($case in @(@('99.0.0', 'answer', 'current'), @('0.0.1', 'silent', 'left'))) {
      Set-Server $case[0] $case[1]
      $before = Get-Tree $mcpDir
      Assert ((Invoke-OldCopies '-RefreshServer').result -eq $case[2]) "version $($case[0]) that would $($case[1]) is $($case[2])"
      Assert-Same $before $mcpDir 'the server copy'
    }
  } finally { Restore-Server }
}

Row -OldCopies 'O6 a copy whose server an AI app has registered in place stays' {
  New-OldSetUp
  $registration = @{ mcpServers = @{ noted = @{ command = (Join-Path $ownCopy 'noted_mcp.exe'); args = @() } } } | ConvertTo-Json -Depth 4
  foreach ($config in (Join-Path $env:APPDATA 'Claude\claude_desktop_config.json'), (Join-Path $env:USERPROFILE '.claude.json')) {
    $saved = if (Test-Path -LiteralPath $config) { , [IO.File]::ReadAllBytes($config) }
    try {
      [void](New-Item -ItemType Directory -Force (Split-Path -Parent $config))
      [IO.File]::WriteAllText($config, $registration)
      $copy = Get-Tree $ownCopy
      $answer = Move-OldCopies
      Assert ((Get-LeftWhy $answer $ownCopy) -eq 'opened') "registered in $(Split-Path -Leaf $config): left, still opened"
      Assert-Same $copy $ownCopy 'the registered copy'
    } finally {
      if ($saved) { [IO.File]::WriteAllBytes($config, $saved) } else { Remove-Item -LiteralPath $config -Force -ErrorAction SilentlyContinue }
    }
  }
  $answer = Move-OldCopies
  Assert (@($answer.removed).Count -eq 1) 'without the registration it goes'
}

Row -OldCopies 'O7 the running app lists the old copy, removes nothing by itself, and removes it when asked' {
  New-OldSetUp $HookOld
  $copy = Get-Tree $ownCopy
  $app = Start-Hooked 'new'
  try {
    Wait-Offered $app
    Assert-Same $copy $ownCopy 'the old copy, before anyone asked'
    $answers = Join-Path $app.R 'test-oldcopies.json'
    [IO.File]::WriteAllText((Join-Path $app.R 'oldcopies'), 'ask')
    Assert (Wait-Until { Test-Path -LiteralPath $answers } 240) 'the app answers'
    $text = [IO.File]::ReadAllText($answers)
    Write-Host "    $text"
    $answer = $text | ConvertFrom-Json
    Assert (@($answer.list.copies).Count -eq 1 -and $answer.list.copies[0].path -eq $ownCopy) 'it read the list'
    Assert ($answer.move.result -eq 'done' -and @($answer.move.removed).Count -eq 1 -and @($answer.move.left).Count -eq 0) 'and the move, with nothing left'
    Assert (-not (Test-Path -LiteralPath $ownCopy)) 'the old copy is gone'
    Assert ((Get-LinkTarget $ownLinks[1]) -eq (Join-Path $installed 'noted.exe')) 'its shortcut opens the installed one'
    Assert (-not $app.Process.HasExited) 'the app still runs'
  } finally { Stop-Feed }
}

Row -OldCopies 'O8 an update brings an older AI server along' {
  Set-Server '0.0.1'
  $app = Start-Hooked 'new'
  try {
    Wait-Offered $app
    Send-Click $app
    $state = Wait-HookState $app.R { param($s) $s.version -eq '0.1.0-build2' -and $s.refresh } 300 'the new version runs and has looked at the server'
    Assert ($state.refresh -eq 'updated') "the server was updated ($($state.refresh))"
    Assert-ServerIsInstalled
  } finally {
    Stop-Feed
    Restore-Server
  }
}

try { Reset-Machine } catch { Write-Host "Clean-up after the last row failed: $($_.Exception.Message)" }

Write-Host ''
Write-Host '== Results'
foreach ($r in $script:results) {
  $word = if ($r.Ok) { 'pass' } else { 'FAIL' }
  Write-Host ("{0}  {1,3}s  {2}{3}" -f $word, $r.Seconds, $r.Row, $(if ($r.Failure) { " -- $($r.Failure)" }))
}
$failed = @($script:results | Where-Object { -not $_.Ok }).Count
Write-Host "$($script:results.Count) rows, $failed failed"
if ($failed) { exit 1 }
exit 0
