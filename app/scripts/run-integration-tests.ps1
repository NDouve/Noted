# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Runs the integration suite (app/integration_test, decision 0088) on
  Windows, with a scratch APPDATA when another Noted is already running.

.DESCRIPTION
  The Windows runner (windows/runner/main.cpp) takes a single-instance mutex
  keyed on the data folder (%APPDATA%\Noted). The test app inherits the
  APPDATA of `flutter test`, so with the maintainer's Noted open, the test
  app would find that mutex, hand over to the running Noted and exit before
  Dart starts: the suite hangs or fails with no test output. The runner
  decides this in native code, so the harness (Dart) can't change it; this
  launcher does. It computes the same key as the runner, and when the mutex
  exists (or can't be opened), sets APPDATA to a new scratch folder for the
  run and removes it afterwards. The tests keep all their data in their own
  temp folders either way (Env.assertIsolated), so nothing real is touched.

  Run it from app/. Arguments the script doesn't know go to
  `flutter test integration_test -d windows`.

.PARAMETER DryRun
  Print which APPDATA would be used ("real" or "scratch") and stop.

.EXAMPLE
  powershell -File scripts\run-integration-tests.ps1 integration_test\checklist_test.dart
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$TestArgs
)

# The runner's DataFolderKey: FNV-1a 64 over the UTF-16 code units (low byte,
# then high byte) of the lower-cased full path of the data folder, as 16 hex
# digits.
function Get-DataFolderKey([string]$AppData, [string]$HomeDir) {
  if ($AppData) { $dir = Join-Path $AppData 'Noted' }
  else { if (-not $HomeDir) { $HomeDir = '.' }; $dir = Join-Path $HomeDir '.noted' }
  $path = [IO.Path]::GetFullPath($dir)
  while ($path.Length -gt 3 -and $path.EndsWith('\')) { $path = $path.Substring(0, $path.Length - 1) }
  # Only A-Z: the runner's towlower runs in the C locale and leaves other letters alone.
  $path = [regex]::Replace($path, '[A-Z]', { param($m) $m.Value.ToLowerInvariant() })
  $mod = [Numerics.BigInteger]::Pow(2, 64)
  $prime = [Numerics.BigInteger]::Parse('1099511628211')
  $h = [Numerics.BigInteger]::Parse('1469598103934665603')
  foreach ($c in $path.ToCharArray()) {
    $u = [int]$c
    $h = [Numerics.BigInteger]::Remainder(([Numerics.BigInteger]($h -bxor ([Numerics.BigInteger]($u -band 0xff)))) * $prime, $mod)
    $h = [Numerics.BigInteger]::Remainder(([Numerics.BigInteger]($h -bxor ([Numerics.BigInteger](($u -shr 8) -band 0xff)))) * $prime, $mod)
  }
  $bytes = $h.ToByteArray()
  $hex = ''
  for ($i = 7; $i -ge 0; $i--) { $hex += ('{0:x2}' -f $(if ($i -lt $bytes.Length) { $bytes[$i] } else { 0 })) }
  $hex
}

# True when a Noted holds the single-instance mutex for [Key], or something
# holds it that can't be opened (the runner treats both as "already running").
function Test-NotedRunning([string]$Key) {
  $m = $null
  try {
    if ([Threading.Mutex]::TryOpenExisting("Local\Noted.SingleInstance.v1.$Key", [ref]$m)) { return $true }
    return $false
  } catch [UnauthorizedAccessException] {
    return $true
  } finally {
    if ($m) { $m.Dispose() }
  }
}

if ($MyInvocation.InvocationName -eq '.') { return }

$key = Get-DataFolderKey $env:APPDATA $env:HOME
$scratch = $null
if (Test-NotedRunning $key) {
  $scratch = Join-Path ([IO.Path]::GetTempPath()) ('noted_it_appdata_' + [guid]::NewGuid().ToString('N'))
  Write-Host 'Another Noted is running: using a scratch APPDATA for this run.'
}
if ($DryRun) {
  if ($scratch) { 'scratch' } else { 'real' }
  return
}

$oldAppData = $env:APPDATA
try {
  if ($scratch) {
    New-Item -ItemType Directory -Force $scratch | Out-Null
    $env:APPDATA = $scratch
  }
  $targets = if ($TestArgs) { $TestArgs } else { @('integration_test') }
  & flutter test @targets -d windows
  exit $LASTEXITCODE
} finally {
  $env:APPDATA = $oldAppData
  if ($scratch -and (Test-Path $scratch)) { Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue }
}
