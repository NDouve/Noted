# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Prints what is left of a test process that ended without a word, after a
# failed Windows test step: flutter drops a tester's exit code on Windows.
# - the crash events of the Application log since the job began;
# - the end of each test trail with no "file ended" line
#   (packages/noted_mcp/test/support/test_trail.dart).
# It only informs: whatever goes wrong here is printed, and it ends with 0.
# Tested by .github/scripts/test/crash_report_test.ps1.
param([string]$Folder = $env:RUNNER_TEMP)

$ErrorActionPreference = 'Stop'

try {
  # The runner starts one worker process per job. Without it: the job's time limit.
  $since = (Get-Date).AddMinutes(-45)
  $worker = Get-Process -Name 'Runner.Worker' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($worker -and $worker.StartTime) { $since = $worker.StartTime }
  Write-Output "Crash events since $($since.ToString('HH:mm:ss')):"
  $sources = 'Application Error', 'Windows Error Reporting', '.NET Runtime'
  # Filtered here: a source the machine doesn't know fails the whole query.
  $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since } |
      Where-Object { $sources -contains $_.ProviderName } | Select-Object -First 20)
  if ($events.Count -eq 0) { Write-Output '  none' }
  foreach ($e in $events) {
    Write-Output "- $($e.TimeCreated.ToString('HH:mm:ss')) $($e.ProviderName) ($($e.Id))"
    "$($e.Message)" -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 25 | ForEach-Object { Write-Output "    $_" }
  }
} catch {
  if ("$($_.FullyQualifiedErrorId)" -like 'NoMatchingEventsFound*') { Write-Output '  none' }
  else { Write-Output "  can't read the event log: $($_.Exception.Message)" }
}

try {
  Write-Output 'Test trails without a proper end:'
  $open = 0
  foreach ($f in @(Get-ChildItem -LiteralPath $Folder -Filter 'test-trail-*.log' | Sort-Object LastWriteTime)) {
    $lines = @(Get-Content -LiteralPath $f.FullName -Encoding UTF8)
    # A process id used again puts two processes in one file, so both are counted.
    if (@($lines -match ' file started$').Count -le @($lines -match ' file ended$').Count) { continue }
    $open++
    if ($open -gt 10) { continue }
    Write-Output "- $($f.Name)"
    $lines | Select-Object -Last 40 | ForEach-Object { Write-Output "    $_" }
  }
  if ($open -eq 0) { Write-Output '  none' }
  if ($open -gt 10) { Write-Output "  and $($open - 10) more, in the test-logs artifact" }
} catch {
  Write-Output "  can't read the trails: $($_.Exception.Message)"
}

exit 0
