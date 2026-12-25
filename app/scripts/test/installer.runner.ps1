# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Installs, upgrades, breaks and removes Noted for real, on a GitHub runner.

.DESCRIPTION
  Refuses to run anywhere else (GITHUB_ACTIONS must be 'true'): it uses the
  account's real %LOCALAPPDATA%\Programs\Noted, Start menu and HKCU.

  With -Prepare it only makes the two changed copies of the staged folder that
  the test installers are built from (stage-old and stage-new in -Work).
  Without it, it runs every row, goes on after a failed one and exits 1 at the
  end if any failed. Marked files stand for the user's notes, settings,
  recovery files, stored keys, the maintainer's own copy (Noted-app), the MCP
  server copy, shortcuts and file associations; they are compared after every
  row. A failed row prints its exit codes, the end of its Setup logs and what
  is in the Programs folder. All logs are kept in <Work>\logs.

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
#>
[CmdletBinding()]
param(
  [switch]$Prepare,
  [string]$Shipped,
  [string]$Older,
  [string]$Newer,
  [string]$StagedFolder,
  [string]$Work
)
if ($env:GITHUB_ACTIONS -ne 'true') {
  Write-Host 'installer.runner.ps1 installs and removes Noted for real, so it runs on a GitHub runner only.'
  exit 1
}

$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
. (Join-Path $scripts 'mcp-install.ps1')                      # Start-CheckedProcess
. (Join-Path $scripts 'build-installer.ps1') -FunctionsOnly   # Invoke-WithoutDialogs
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
  Write-Host "Prepared the test stages in $Work"
  exit 0
}

$Shipped = (Resolve-Path -LiteralPath $Shipped).Path
$Older = (Resolve-Path -LiteralPath $Older).Path
$Newer = (Resolve-Path -LiteralPath $Newer).Path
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
  $all = @(Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId)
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
function Start-Tool([string]$Path, [string]$Arguments) {
  $p = Invoke-WithoutDialogs $Path {
    Start-Process -FilePath $Path -ArgumentList $Arguments -NoNewWindow -PassThru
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

# Starts noted.exe with a data folder of its own, so it opens no real notes.
function Start-Noted([string]$Folder) {
  $data = Join-Path $Work ('data-' + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Force $data)
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $Folder 'noted.exe'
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
  $gone = @($lines | Select-Object -Skip 1 | Where-Object { $_ -and -not (Test-Path -LiteralPath (Join-Path $installed $_)) })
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

function Row([string]$Name, [scriptblock]$Body) {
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
    $changes = Compare-Tree $script:marked (Get-MarkerState)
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
  # Installing again over such a folder keeps them too.
  Install $Shipped
  foreach ($name in $mine) { Assert (Test-Path -LiteralPath (Join-Path $installed $name)) "$name is there after installing again" }
  Assert-NothingBeside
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
