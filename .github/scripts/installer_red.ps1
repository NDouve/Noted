# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Shows that the installer's tests fail without the guards they test.

.DESCRIPTION
  For one guard at a time: copies the installer's sources to a folder of its
  own, removes the guard from the copy of noted.iss, builds both installers
  the rows use from it and runs only that guard's rows. The control removes
  nothing, and all its rows must pass. The files in the repository aren't
  changed. Exits 1 when a row that should fail passes, or a control row fails.

  -SmokeOnly   only the check in build-installer.smoke.ps1 (any system)
  -CheckOnly   only that every guard is found once in the sources (any system)
#>
[CmdletBinding()]
param([switch]$SmokeOnly, [switch]$CheckOnly)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$app = Join-Path $repo 'app'
$base = Join-Path $app 'build/installer-test'
$red = Join-Path $base 'red'

$guards = @(
  @{ Id = 'held'; Guard = 'the held check (IsHeld)'; Rows = '3', '4', '11', '17'
    Old = "    Result := True;`n    Sleep(200);`n"; New = "    Sleep(200);`n" }
  @{ Id = 'restore'; Guard = 'the restore after a failure (DeinitializeSetup)'; Rows = '8a', '8b', '19'
    Old = "  if Moved then`n    Undo;`n  TellKept;"; New = '  TellKept;' }
  @{ Id = 'restore-marker'; Guard = 'the restore when the marker fails (CurStepChanged)'; Rows = , '8c'
    Old = "      Undone := True;`n      Undo;`n"; New = "      Moved := False;`n" }
  @{ Id = 'restore-entry'; Guard = 'the restore of the shortcut and uninstall entry'; Rows = '8b', '8c'
    Old = "    RestoreShortcutAndEntry;`n"; New = '' }
  @{ Id = 'link-inside'; Guard = 'the reparse-point skip while cleaning (EmptyFolder)'; Rows = '15', '15b'
    Old = "      if (Kind and ATTR_LINK) <> 0 then`n        MoveToApp(Dir, Item)`n      else if"; New = '      if' }
  @{ Id = 'link-folder'; Guard = 'the reparse-point check of A and P (WhyNotFolder)'; Rows = , '14'
    Old = 'if (Found and ATTR_LINK) <> 0 then'; New = 'if False then' }
  @{ Id = 'previous'; Guard = 'every check of P (WhyNotSetup)'; Rows = '14', '17'
    Old = "  if Result = '' then`n    Result := WhyNotFolder(PreviousDir);`n"; New = '' }
  @{ Id = 'link-uninstall'; Guard = 'the reparse-point check before uninstalling (WhyNotLinks)'; Rows = , '15b'
    Old = "  if Result = '' then`n    Result := WhyNotLinks;`n"; New = '' }
  @{ Id = 'mutex-setup'; Guard = 'SetupMutex'; Rows = , '13'
    Old = "SetupMutex={#SetupMutexName}`n"; New = '' }
  @{ Id = 'mutex-uninstall'; Guard = 'the mutex an uninstall holds'; Rows = , '13c'
    Old = "  CreateMutex('{#SetupMutexName}');`n"; New = '' }
  @{ Id = 'mutex-uninstall-check'; Guard = 'the mutex check of an uninstall'; Rows = , '13b'
    Old = "  if CheckForMutexes('{#SetupMutexName}') then`n    Why := 'Noted is already being installed or removed. Wait until that ends and run this again. Nothing was changed.'`n  else`n    Why := WhyNotUninstall;"
    New = '  Why := WhyNotUninstall;' }
  @{ Id = 'dir'; Guard = 'the /DIR= check'; Rows = , '16'
    Old = '  if not SameText(RemoveBackslash(WizardDirValue), AppDir) then begin'; New = '  if False then begin' }
  @{ Id = 'user-files'; Guard = 'the user''s-file move while cleaning (deleted instead)'; Rows = '7', '7b', '9a'
    Old = "      end else`n        MoveToApp(Dir, Item);"; New = "      end else`n        DeleteOurs(Dir + '\' + Item);" }
  @{ Id = 'downgrade'; Guard = 'the downgrade refusal'; Rows = '10', '10b'
    Old = "  if ComparePackedVersion(OldVersion, NewVersion) <= 0 then`n    Exit;"; New = '  Exit;' }
  @{ Id = 'recovered'; Guard = 'the note that a recovery changed something'; Rows = '10b', '21b'
    Old = "  Recovered := True;`n"; New = '' }
  @{ Id = 'open-file'; Guard = 'the refusal when A can''t be moved (MoveAside)'; Rows = '21', '21b'
    Old = "  if not Moved then`n    Result := 'Another"; New = "  if False then`n    Result := 'Another" }
  @{ Id = 'set-aside'; Guard = 'setting a partly removed version aside (Recover)'; Rows = , '18b'
    Old = '  end else if not Exists(AppDir) then begin'; New = '  end else if False then begin' }
  @{ Id = 'before-text'; Guard = 'the folders named before removing'; Rows = , '12'
    Old = "Note('before: ' + KeptText);"; New = "Note('before: ');" }
)

# Replaces the one place $Old is in a file. The file may have either line ending.
function Edit-Copy([string]$Path, [string]$Old, [string]$New) {
  $text = [IO.File]::ReadAllText($Path).Replace("`r`n", "`n")
  $at = $text.IndexOf($Old, [StringComparison]::Ordinal)
  if ($at -lt 0 -or $text.IndexOf($Old, $at + 1, [StringComparison]::Ordinal) -ge 0) { throw "not there exactly once in ${Path}: $Old" }
  [IO.File]::WriteAllText($Path, $text.Substring(0, $at) + $New + $text.Substring($at + $Old.Length))
}

# A copy of what build-installer.ps1 and the tests read, in the same layout.
function New-SourceCopy([string]$Id) {
  $to = Join-Path $red $Id
  if (Test-Path -LiteralPath $to) { Remove-Item -LiteralPath $to -Recurse -Force }
  foreach ($file in 'LICENSE', 'app/pubspec.yaml', 'app/scripts/build-installer.ps1', 'app/scripts/mcp-install.ps1',
    'app/scripts/test/installer.runner.ps1', 'app/scripts/test/build-installer.smoke.ps1', 'app/windows/installer/noted.iss',
    'app/windows/runner/resources/app_icon.ico', 'app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png') {
    $target = Join-Path $to $file
    [void](New-Item -ItemType Directory -Force (Split-Path -Parent $target))
    Copy-Item -LiteralPath (Join-Path $repo $file) $target
  }
  $to
}

$table = @()
$wrong = 0
function Add-Result([string]$Guard, [string]$Row, [bool]$AsExpected, [string]$Result) {
  $script:table += "| $Guard | $Row | $($Result.Replace('|', '/')) |"
  if (-not $AsExpected) { $script:wrong++ }
}

# ---- build-installer.smoke.ps1 ----

if (-not $CheckOnly) {
  $copy = New-SourceCopy 'smoke'
  Edit-Copy (Join-Path $copy 'app/scripts/build-installer.ps1') '+ $Names) -join' '+ ($Names -replace ''\\'', ''/'')) -join'
  foreach ($shell in 'pwsh', 'powershell') {
    if (-not (Get-Command $shell -ErrorAction SilentlyContinue)) { Write-Host "$shell is not here"; continue }
    $lines = @(& $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $copy 'app/scripts/test/build-installer.smoke.ps1'))
    $code = $LASTEXITCODE
    $lines | Where-Object { $_ -notmatch '^ok ' } | Write-Host
    $failed = $code -eq 1 -and $lines -contains 'FAIL names have backslashes'
    Add-Result 'backslashes in installed-files.txt' "smoke, names have backslashes ($shell)" $failed $(if ($failed) { 'FAIL' } else { "NOT RED (exit $code)" })
  }
}

# ---- installer.runner.ps1 ----

if (-not $SmokeOnly) {
  $control = @{ Id = 'control'; Guard = 'none (control)'; Rows = @($guards | ForEach-Object { $_.Rows } | Sort-Object -Unique) }
  foreach ($g in @($control) + $guards) {
    Write-Host ''
    Write-Host "######## $($g.Id): $($g.Guard), rows $($g.Rows -join ', ')"
    $copy = New-SourceCopy $g.Id
    if ($g.Old) { Edit-Copy (Join-Path $copy 'app/windows/installer/noted.iss') $g.Old $g.New }
    $runner = Join-Path $copy 'app/scripts/test/installer.runner.ps1'
    Edit-Copy $runner 'function Row([string]$Name, [scriptblock]$Body) {' "function Row([string]`$Name, [scriptblock]`$Body) {`n  if (`$env:RED_ROWS.Split(',') -notcontains `$Name.Split(' ')[0].TrimEnd(':')) { return }"
    foreach ($row in $g.Rows) {
      if ([IO.File]::ReadAllText($runner) -notmatch "(?m)(Row|Name =) ['`"]$row ") { throw "no row $row" }
    }
    if ($CheckOnly) { continue }

    $lines = @()
    $problem = ''
    try {
      $build = Join-Path $copy 'app/scripts/build-installer.ps1'
      $setups = Join-Path $copy 'setups'
      & $build -Stage (Join-Path $app 'build/package/Noted') -OutputDir $setups -Fast
      $shipped = @(Get-ChildItem -LiteralPath $setups -Filter '*.exe')[0].FullName
      & $build -Stage (Join-Path $base 'stage-new') -OutputDir $setups -Version '9.9.9+1' -TestHooks -Fast
      $newer = Join-Path $setups 'Noted-setup-9.9.9-build1.exe'
      $env:RED_ROWS = $g.Rows -join ','
      & pwsh -NoProfile -File $runner -Shipped $shipped -Older $shipped -Newer $newer -StagedFolder (Join-Path $app 'build/package/Noted') -Work (Join-Path $copy 'work') |
        ForEach-Object { Write-Host $_; $lines += "$_" }
    } catch { $problem = "$($_.Exception.Message)"; Write-Host "    $problem" }

    foreach ($row in $g.Rows) {
      $line = @($lines | Where-Object { $_ -cmatch "^(pass|FAIL) +\d+s  $row[ :]" }) | Select-Object -Last 1
      if (-not $line) { Add-Result $g.Guard $row $false "DID NOT RUN $problem"; continue }
      $failed = $line.StartsWith('FAIL', [StringComparison]::Ordinal)
      $why = if ($line.Contains(' -- ')) { $line.Substring($line.IndexOf(' -- ') + 4) } else { '' }
      if (-not $g.Old) { Add-Result $g.Guard $row (-not $failed) $(if ($failed) { "FAILS WITH EVERY GUARD: $why" } else { 'pass' }) }
      else { Add-Result $g.Guard $row $failed $(if ($failed) { "FAIL: $why" } else { 'NOT RED' }) }
    }
    # Two uncompressed installers and a payload each time.
    foreach ($big in 'setups', 'app/build') { Remove-Item -LiteralPath (Join-Path $copy $big) -Recurse -Force -ErrorAction SilentlyContinue }
  }
  if ($CheckOnly) { Write-Host "$($guards.Count) guards and their rows found"; exit 0 }
}

Write-Host ''
$text = @('| Guard removed | Row | Result |', '|---|---|---|') + $table
$text | Write-Host
if ($env:GITHUB_STEP_SUMMARY) { [IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, ($text -join "`n") + "`n") }
Write-Host "$wrong not as expected"
if ($wrong) { exit 1 }
exit 0
