# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Checks .github/scripts/crash_report.ps1 with an event log of its own.
# Run with: powershell -File .github/scripts/test/crash_report_test.ps1
# (pwsh works too, also on Linux). Plain checks, no Pester: it isn't there.

$script = Join-Path (Split-Path -Parent $PSScriptRoot) 'crash_report.ps1'
$dir = Join-Path ([IO.Path]::GetTempPath()) ('noted-crash-report-' + [guid]::NewGuid().ToString('N'))
$failures = 0

function Check([string]$what, [bool]$ok, [string]$text) {
  if ($ok) { return }
  $script:failures++
  Write-Host "FAILED: ${what}:`n$text"
}

# The script calls these instead of the machine's own ($fakeLog is Get-Report's).
function Get-Process { }
function Get-WinEvent($FilterHashtable) { & $fakeLog }

function Get-Report([scriptblock]$fakeLog, [string]$folder) {
  $global:LASTEXITCODE = 99
  $out = (& $script -Folder $folder) -join "`n"
  Check 'it ends with 0' ($LASTEXITCODE -eq 0) "$LASTEXITCODE"
  $out
}

function New-Event([string]$source, [string]$message) {
  [pscustomobject]@{ TimeCreated = Get-Date; ProviderName = $source; Id = 1000; Message = $message }
}

try {
  [void](New-Item -ItemType Directory -Path $dir)
  $none = Get-Report { Write-Error 'No events' -ErrorId 'NoMatchingEventsFound' -ErrorAction Stop } $dir
  Check 'nothing to tell' ([regex]::Matches($none, '(?m)^  none$').Count -eq 2) $none

  Set-Content -LiteralPath (Join-Path $dir 'test-trail-noted_mcp-1.log') -Value 'T1 file started', 'T2 start test 1', 'T3 end test 1', 'T4 file ended'
  Set-Content -LiteralPath (Join-Path $dir 'test-trail-noted_mcp-2.log') -Value (@('T1 file started') + (1..60 | ForEach-Object { "T2 start test $_" }))
  Set-Content -LiteralPath (Join-Path $dir 'test-trail-noted_mcp-3.log') -Value 'T1 file started', 'T2 start test 7', 'T3 file started', 'T4 file ended'
  $all = Get-Report { New-Event 'Application Error' "Faulting application flutter_tester.exe`r`nException code: 0xc0000005"; New-Event 'Another' 'not a crash' } $dir
  Check 'a crash is told, with its code' ($all -match 'Application Error \(1000\)' -and $all -match '0xc0000005') $all
  Check 'another program''s event is not' ($all -notmatch 'not a crash') $all
  Check 'a trail that ended is not' ($all -notmatch 'noted_mcp-1\.log') $all
  Check 'a trail that did not is, its end only' ($all -match 'noted_mcp-2\.log' -and $all -match 'start test 60' -and $all -notmatch 'start test 20\b') $all
  Check 'nor is the first of two processes with one id lost' ($all -match 'noted_mcp-3\.log' -and $all -match 'start test 7\b') $all

  $broken = Get-Report { throw 'access denied' } (Join-Path $dir 'missing')
  Check 'what can''t be read is said' ($broken -match 'event log: access denied' -and $broken -match "can't read the trails") $broken
} finally {
  if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
}

if ($failures -gt 0) { exit 1 }
Write-Host 'crash_report.ps1: all checks passed'
exit 0
