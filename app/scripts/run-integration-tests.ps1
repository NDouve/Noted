# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Runs the Windows integration suite (app/integration_test, decision 0088),
  one test file per `flutter test` run, with a scratch APPDATA and
  LOCALAPPDATA.

.DESCRIPTION
  Run it from app/. Without arguments it runs every *_test.dart directly in
  integration_test. integration_test/android is for the Android emulator and is
  never passed on Windows. Each file runs alone, one after another, in its own
  `flutter test <file> -d windows`, never as a folder. The exit code is 1 if
  any file failed (the others still run), and the summary names each file's
  result.

  Arguments: test files and folders (a folder is expanded to its *_test.dart
  files, without any android folder) and `--long` options, which are passed to
  every run. An argument is never the value of the option before it: write
  `--plain-name=<value>` (a bare option that needs a value, a bare `--`,
  --device-id, --help and --version are refused, exit 2). integration_test/android,
  in any spelling (slashes, case, `.` and `..` parts), is refused by name
  (exit 2). Any other argument that starts with a single dash is refused
  (exit 2): PowerShell would take `-d` for an abbreviation of -DryRun and the
  run would do nothing, so the script reads its arguments itself and knows only
  -DryRun. The device is always windows.

  APPDATA and LOCALAPPDATA are always new scratch folders, whether or not
  another Noted is running: the test app takes its data folder from APPDATA
  (the Windows runner's single-instance mutex is keyed on it, so with the real
  one a running Noted would take over the launch) and writes under
  LOCALAPPDATA (the MCP alias store), and a test app must never touch the real
  ones. The pub cache lives under LOCALAPPDATA by default, so PUB_CACHE is
  pointed at the real one (LOCALAPPDATA\Pub\Cache) unless it is already set.
  FLUTTER_SUPPRESS_ANALYTICS=true is set for the run, since a scratch APPDATA
  loses the user's analytics opt-out. Windows known-folder APIs and Credential
  Manager ignore these variables, so a test that calls main() is not isolated
  from secure storage. The variables are restored afterwards, also on failure, and only the
  scratch folders the script made are removed. The tests keep their own data in
  temp folders either way (Env.assertIsolated).

  Before the build, a build/windows/x64/CMakeCache.txt that names a C or C++
  compiler or a linker that no longer exists (a Visual Studio update moves
  them) is deleted, with the CMakeFiles folder beside it, so CMake configures
  again. Nothing else is deleted.

  Nothing of the Flutter tool's own state is copied into the scratch APPDATA.
  `.flutter_tool_state` there holds the bot check, the last used versions and
  notices already shown, all made again when missing. `.dart-tool` there is
  analytics only (id, settings, log), and analytics are off for the run. A
  `flutter config` setting (`.flutter_settings`) is not copied either: Windows
  desktop is on by default.

  Every run keeps a log folder (its path is printed at the start and at the
  end) with one file per test file: the whole output and the exit code. It is
  never removed. It is made under the temp folder, or under
  NOTED_IT_LOG_DIR when that is set. `--reporter=expanded` is passed unless a
  --reporter is given, so the output names each test as it starts.

  For every file with a non-zero exit code the script prints the last test
  started, flutter's exit code (also in hex, with its meaning when known) and
  the Windows "Application Error" and "Windows Error Reporting" events for
  noted.exe since the file started, or that the event log couldn't be read.
  The exit code is flutter's, not noted.exe's: the app's own code is in its
  error event. The output adds hints: the tests that did not complete (the
  first was the one running), a suite that never loaded and a request to close
  the app's window.

.PARAMETER DryRun
  Print the `flutter test` runs that would happen, then "scratch", and stop.

.EXAMPLE
  powershell -File scripts\run-integration-tests.ps1 integration_test\checklist_test.dart
#>
# No param block: with one, PowerShell binds `-d` to -DryRun by prefix.
$DryRun = $false
$TestArgs = @()
foreach ($a in $args) {
  # An unquoted comma makes an array (`--plain-name=a,b`): joined with a space it would change the value.
  if ($a -is [array]) { $a = $a -join ',' }
  if ("$a" -ieq '-DryRun') { $DryRun = $true }
  elseif ("$a" -match '^-[^-]') {
    [Console]::Error.WriteLine("Unknown argument '$a'. The only option is -DryRun; other arguments are test files or --long flutter options (the device is always windows).")
    exit 2
  }
  else { $TestArgs += "$a" }
}

# The path's segments, lower-cased, with `.`, empty parts and trailing dots and
# spaces dropped and `..` resolved: how Windows reads the name.
function Get-PathSegments([string]$Path) {
  $out = New-Object Collections.Generic.List[string]
  foreach ($p in ($Path -split '[\\/]')) {
    if ($p -ne '..') { $p = $p.TrimEnd('.', ' ').ToLowerInvariant() }
    if ($p -eq '') { continue }
    if ($p -eq '..') { if ($out.Count -gt 0) { $out.RemoveAt($out.Count - 1) }; continue }
    $out.Add($p)
  }
  , $out.ToArray()
}

# True when the path names integration_test/android or something inside it.
function Test-AndroidPath([string]$Path) {
  $seg = Get-PathSegments $Path
  for ($i = 0; $i -lt $seg.Count - 1; $i++) {
    if ($seg[$i] -eq 'integration_test' -and $seg[$i + 1] -eq 'android') { return $true }
  }
  $false
}

# Deletes build/windows/x64/CMakeCache.txt (and CMakeFiles beside it) when it
# names a C or C++ compiler or a linker by a path that doesn't exist any more.
# Returns $true when it deleted.
function Remove-StaleCmakeCache([string]$AppDir) {
  $dir = Join-Path $AppDir 'build\windows\x64'
  $cache = Join-Path $dir 'CMakeCache.txt'
  if (-not (Test-Path -LiteralPath $cache -PathType Leaf)) { return $false }
  $stale = $null
  foreach ($line in @(Get-Content -LiteralPath $cache -Encoding UTF8)) {
    if ($line -match '^(CMAKE_C_COMPILER|CMAKE_CXX_COMPILER|CMAKE_LINKER):[A-Z]+=(.+)$') {
      $path = $Matches[2].Trim().Trim('"')
      # Only a full path can be checked (not NOTFOUND or a bare name).
      if ([IO.Path]::IsPathRooted($path) -and -not (Test-Path -LiteralPath $path)) { $stale = "$($Matches[1]) $path"; break }
    }
  }
  if (-not $stale) { return $false }
  Remove-Item -LiteralPath $cache -Force -ErrorAction Stop
  $files = Join-Path $dir 'CMakeFiles'
  if (Test-Path -LiteralPath $files -PathType Container) { Remove-Item -LiteralPath $files -Recurse -Force }
  Write-Host "Deleted the stale $cache (and CMakeFiles): $stale no longer exists."
  $true
}


# The meaning of an exit code, or '' when not known.
function Get-ExitMeaning([int]$Code) {
  switch ('{0:X8}' -f $Code) {
    '00000001' { 'a test failed, or the tool stopped with an error' }
    '0000004F' { 'no tests ran' }
    '000000FF' { 'an unhandled Dart error in the tool' }
    '40010004' { 'ended by a debugger' }
    '80000003' { 'breakpoint' }
    'C0000005' { 'access violation' }
    'C00000FD' { 'stack overflow' }
    'C0000135' { 'a DLL was not found' }
    'C0000142' { 'a DLL failed to start' }
    'C000013A' { 'stopped by Ctrl+C or by closing the console' }
    'C0000374' { 'heap corruption' }
    'C0000409' { 'fail fast (stack buffer overrun or abort)' }
    'FFFFFFFF' { 'the process was ended from outside (for example Stop-Process)' }
    default { '' }
  }
}

# What a run's output says: the last test started, the tests the reporter says
# did not complete (test_core prints them in the order they began, so the
# first is the one that was running), why a suite never loaded, and whether the
# app was asked to close its window. Only hints: the exit code decides.
function Get-RunEnd([string[]]$Lines) {
  $last = $null; $load = $null; $closed = $false
  $unfinished = New-Object Collections.Generic.List[string]
  foreach ($line in $Lines) {
    # main.dart's words.
    if ($line -match 'Noted: window close requested') { $closed = $true }
    # test_core's platform_helpers.dart; flutter_tools' integration_test_device.dart and desktop_device.dart.
    if ($line -match '(Connection closed before test suite loaded\.|Unable to start the app on the device\.|The VM Service is not available on the test device\.|Error waiting for a debug connection)') { $load = $Matches[1] }
    if ($line -notmatch '^\s*(?:\d+:)?\d+:\d\d \+\d+(?: ~\d+)?(?: -\d+)?: (.*)$') { continue }
    $name = $Matches[1]
    # test_core's reporter/expanded.dart.
    if ($name -match '^(.*) - did not complete \[E\]\s*$') { $unfinished.Add($Matches[1]); continue }
    if ($name -match '\[E\]\s*$' -or $name -match '^(All tests passed!|Some tests failed\.|All tests skipped\.)') { continue }
    if ($name -notmatch '^loading |\((setUpAll|tearDownAll)\)$') { $last = $name }
  }
  [pscustomobject]@{ LastTest = $last; Unfinished = $unfinished.ToArray(); LoadFailure = $load; CloseRequested = $closed }
}

# The Windows Application log's error events for noted.exe since $Since, and
# why the log couldn't be read ($null when it could).
function Get-NotedErrorEvents([datetime]$Since) {
  $found = @(); $problem = $null
  try {
    $filter = @{ LogName = 'Application'; ProviderName = @('Application Error', 'Windows Error Reporting'); StartTime = $Since }
    $found = @(Get-WinEvent -FilterHashtable $filter -ErrorAction Stop | Where-Object { "$($_.Message)" -match '(?i)\bnoted\.exe\b' })
  } catch {
    # Get-WinEvent's error for a log it read that has no such event.
    if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { $problem = "$($_.Exception.Message)" }
  }
  [pscustomobject]@{ Events = $found; Problem = $problem }
}

# The lines printed for a file that failed. $Code is $null when there is no
# exit code, and $RunError then says why flutter could not be run.
function Get-FailureReport([string]$File, $Code, [string]$RunError, $End, [datetime]$Since) {
  "$File failed."
  "  Last test started: $(if ($End.LastTest) { $End.LastTest } else { 'none' })"
  if ($RunError) { "  No exit code: flutter could not be run: $RunError" }
  elseif ($null -eq $Code) { '  No exit code: flutter gave none.' }
  else {
    $meaning = Get-ExitMeaning $Code
    "  flutter's exit code (not noted.exe's): {0} (0x{1:X8}){2}" -f $Code, $Code, $(if ($meaning) { ": $meaning" })
  }
  if ($End.Unfinished.Count -gt 0) { "  Did not complete: $($End.Unfinished.Count) tests, the first (running when they stopped): $($End.Unfinished[0])" }
  if ($End.LoadFailure) { "  The suite did not load: $($End.LoadFailure)" }
  if ($End.CloseRequested) { '  The app was asked to close its window (the close button, Alt+F4 or WM_CLOSE).' }
  $log = Get-NotedErrorEvents $Since
  if ($log.Problem) { "  The Windows Application log couldn't be read: $($log.Problem)" }
  elseif ($log.Events.Count -eq 0) { '  No Windows error events for noted.exe since the file started.' }
  foreach ($e in $log.Events) {
    "  Windows event: $($e.ProviderName) $($e.Id) at $($e.TimeCreated)"
    foreach ($m in @("$($e.Message)" -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 12)) { "    $m" }
  }
}

# Runs `flutter test` for one file, showing its output and writing all of it
# and the exit code to $Log. Returns the file and the code, $null when there
# is none.
function Invoke-TestFile([string]$File, [string[]]$Options, [string]$Log) {
  $ErrorActionPreference = 'Continue'
  $since = Get-Date
  $code = $null
  $runError = ''
  $lines = New-Object Collections.Generic.List[string]
  $writer = New-Object IO.StreamWriter($Log, $false, (New-Object Text.UTF8Encoding($false)))
  $writer.AutoFlush = $true
  try {
    $report = @($Options | Where-Object { $_ -match '^(?i)--reporter=' })
    $extra = @(if ($report.Count -eq 0) { '--reporter=expanded' })
    $global:LASTEXITCODE = $null
    try {
      # Write-Host keeps flutter's output out of this function's return value.
      & flutter test $File @Options -d windows @extra 2>&1 | ForEach-Object { $t = "$_"; $lines.Add($t); $writer.WriteLine($t); Write-Host $t }
      $code = $LASTEXITCODE
    } catch {
      $runError = "$_"
      [Console]::Error.WriteLine("flutter could not be run: $_")
    }
    if ($null -eq $code) { $writer.WriteLine('exit code: none') }
    else { $writer.WriteLine(('exit code: {0} (0x{1:X8})' -f $code, $code)) }
    if ($code -ne 0) {
      $end = Get-RunEnd $lines.ToArray()
      foreach ($r in @(Get-FailureReport $File $code $runError $end $since)) { $writer.WriteLine($r); Write-Host $r }
    }
  } finally { $writer.Dispose() }
  [pscustomobject]@{ File = $File; Exit = $code }
}

# Runs every test file alone and returns the exit code: 0, 1 when a file
# failed or flutter could not be run, 2 for a refused argument or nothing to run.
function Invoke-IntegrationRun([string[]]$TestArgs, [bool]$DryRun) {
  $files = New-Object Collections.Generic.List[string]
  $options = New-Object Collections.Generic.List[string]
  $given = $false
  $valueOptions = 'name', 'plain-name', 'tags', 'exclude-tags', 'dart-define', 'dart-define-from-file', 'reporter', 'file-reporter', 'timeout', 'concurrency', 'flavor', 'device-user', 'shard-index', 'total-shards', 'test-randomize-ordering-seed', 'coverage-path', 'coverage-package', 'dds-port', 'debug-logs-dir', 'enable-experiment', 'packages', 'platform', 'wrap-column', 'frontend-server-starter-path'
  $here = (Get-Location).ProviderPath
  # The android check by text and by full path (the current folder may be inside android).
  $isAndroid = {
    param([string]$p)
    if (Test-AndroidPath $p) { return $true }
    try {
      $full = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $here $p }))
      return (Test-AndroidPath $full)
    } catch { return $false }
  }
  $refuseAndroid = { param([string]$a) [Console]::Error.WriteLine("Refused '$a': integration_test/android is for the Android emulator and is never run on Windows.") }
  foreach ($a in $TestArgs) {
    if ($a -match '^-') {
      $eq = $a.IndexOf('=')
      $name = $(if ($eq -ge 0) { $a.Substring(0, $eq) } else { $a }).ToLowerInvariant()
      $val = if ($eq -ge 0) { $a.Substring($eq + 1) } else { $null }
      $bare = $name -replace '^--', ''
      $msg = $null
      if ($a -eq '--') { $msg = "a bare '--' is not accepted" }
      elseif ($bare -eq 'device-id') { $msg = 'the device is always windows' }
      elseif ($bare -eq 'help' -or $bare -eq 'version') { $msg = "'$a' would be passed to every run and no test would run; use Get-Help for this script" }
      elseif ($null -eq $val -and ($valueOptions -contains $bare -or $bare -match '^local-(engine|web-sdk)')) { $msg = "an option's value is part of it: write $name=<value>" }
      if ($a.Contains('"')) { $msg = 'a double quote cannot be passed on safely; leave it out (a value with a space needs no quotes inside the argument)' }
      if ($msg) { [Console]::Error.WriteLine("Refused '$a': $msg."); return 2 }
      if ($val -and (& $isAndroid $val)) { & $refuseAndroid $a; return 2 }
      $options.Add($a)
      continue
    }
    if ([string]::IsNullOrWhiteSpace($a) -or $a.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) {
      [Console]::Error.WriteLine("Refused '$a': not a usable file or folder name.")
      return 2
    }
    if (& $isAndroid $a) { & $refuseAndroid $a; return 2 }
    if (Test-Path -LiteralPath $a -PathType Container) {
      $given = $true
      $base = $a.TrimEnd('\', '/')
      $root = (Resolve-Path -LiteralPath $a).Path.TrimEnd('\')
      foreach ($f in @(Get-ChildItem -LiteralPath $a -Recurse -File -Filter '*_test.dart' | Sort-Object FullName)) {
        $rel = $f.FullName.Substring($root.Length).TrimStart('\')
        if (@((Get-PathSegments $rel) | Select-Object -SkipLast 1) -contains 'android') { continue }
        if (Test-AndroidPath $f.FullName) { continue }
        $files.Add($base + '\' + $rel)
      }
    }
    elseif (($a -match '(?i)\.dart$') -and (Test-Path -LiteralPath $a -PathType Leaf)) { $given = $true; $files.Add($a) }
    else {
      [Console]::Error.WriteLine("Refused '$a': not an existing .dart file or folder (options start with --).")
      return 2
    }
  }
  if (-not $given -and (Test-Path -LiteralPath 'integration_test' -PathType Container)) {
    foreach ($f in @(Get-ChildItem -LiteralPath 'integration_test' -File -Filter '*_test.dart' | Sort-Object Name)) { $files.Add('integration_test\' + $f.Name) }
  }
  $files = @($files | Select-Object -Unique)
  if ($files.Count -eq 0) {
    [Console]::Error.WriteLine('No integration test files found (run it from app/).')
    return 2
  }
  if ($DryRun) {
    foreach ($f in $files) { "flutter test $f $($options -join ' ') -d windows" | Out-Host }
    'scratch' | Out-Host
    return 0
  }
  if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('flutter was not found on PATH: nothing was run.')
    return 1
  }

  Remove-StaleCmakeCache (Get-Location).Path | Out-Null

  $names = 'APPDATA', 'LOCALAPPDATA', 'PUB_CACHE', 'FLUTTER_SUPPRESS_ANALYTICS'
  $old = @{}
  foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
  $tmp = [IO.Path]::GetTempPath()
  $scratchApp = Join-Path $tmp ('noted_it_appdata_' + [guid]::NewGuid().ToString('N'))
  $scratchLocal = Join-Path $tmp ('noted_it_localappdata_' + [guid]::NewGuid().ToString('N'))
  $made = @()
  $results = @()
  $logDir = Join-Path $(if ($env:NOTED_IT_LOG_DIR) { $env:NOTED_IT_LOG_DIR } else { $tmp }) ('noted_it_log_{0}_{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N').Substring(0, 8))
  # The log writer takes a relative path from the process's folder, not from this one.
  $logDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($logDir)
  New-Item -ItemType Directory -Force $logDir | Out-Null
  Write-Host "Logs: $logDir"
  $encoding = $null
  try {
    # flutter writes UTF-8; Windows PowerShell would read it in the console's code page.
    try { $encoding = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false) } catch { }
    if (-not $old['PUB_CACHE'] -and $old['LOCALAPPDATA']) { $env:PUB_CACHE = Join-Path $old['LOCALAPPDATA'] 'Pub\Cache' }
    # A scratch APPDATA has no analytics opt-out of the user's: keep the tool quiet.
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
    foreach ($d in $scratchApp, $scratchLocal) { New-Item -ItemType Directory -Force $d | Out-Null; $made += $d }
    $env:APPDATA = $scratchApp
    $env:LOCALAPPDATA = $scratchLocal
    $n = 0
    foreach ($f in $files) {
      $n++
      $log = Join-Path $logDir ('{0:d2}-{1}.log' -f $n, ($f -split '[\\/]')[-1])
      $results += Invoke-TestFile $f $options.ToArray() $log
    }
  } finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
    if ($encoding) { try { [Console]::OutputEncoding = $encoding } catch { } }
    foreach ($d in $made) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue } }
  }
  Write-Host 'Integration test summary:'
  foreach ($r in $results) {
    $word = if ($null -eq $r.Exit) { 'FAIL (no exit code)' } elseif ($r.Exit -ne 0) { "FAIL (exit $($r.Exit))" } else { 'PASS' }
    Write-Host ('  {0}  {1}' -f $word, $r.File)
  }
  Write-Host "Logs: $logDir"
  if ($results.Count -lt $files.Count -or @($results | Where-Object { $_.Exit -ne 0 }).Count -gt 0) { return 1 }
  0
}

if ($MyInvocation.InvocationName -eq '.') { return }

exit (Invoke-IntegrationRun $TestArgs $DryRun)
