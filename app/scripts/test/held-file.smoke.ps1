# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Smoke test of the held-file primitives of mcp-install.ps1 under PowerShell 7
  (the Pester suite runs them under Windows PowerShell 5.1). Starts no
  program. Works in a folder it creates under the temp folder and removes it.
  Exits 1 on the first thing that is not as expected.

  With -Server <noted_mcp.exe>, a built server (a Dart executable, which opens
  its own file to read its snapshot) is copied into the folder and started, to
  answer `initialize`, while the install holds it: before and after a rename
  through the hold. Needs the program image check of mcp-install.ps1 to pass.

  Run: pwsh -File app\scripts\test\held-file.smoke.ps1 [-Server <noted_mcp.exe>]
#>
param([string]$Server)
$ErrorActionPreference = 'Stop'
if ($Server) { $Server = (Resolve-Path -LiteralPath $Server).Path }
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'mcp-install.ps1')
Initialize-NotedHeldFile

$root = Join-Path ([IO.Path]::GetTempPath()) ("noted-held-smoke-" + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$failed = 0
function Expect([bool]$Ok, [string]$What) {
  if ($Ok) { Write-Host "ok   $What" } else { Write-Host "FAIL $What"; $script:failed++ }
}
function Get-Code([string]$Action, [string]$Path) {
  try {
    if ($Action -eq 'write') { [IO.File]::WriteAllText($Path, 'x') } else { [IO.File]::Move($Path, $Path + '.moved') }
    0
  } catch { $c = Get-HoldErrorCode $_.Exception; if ($c -eq 0) { -2 } else { $c } }
}

# A rename through a hold, tried again while another handle keeps DELETE access
# out (32), for up to $LimitMs. Any other code, and a holder that stays, come
# back as they are. $OnBusy runs after each busy try.
function Rename-WhenFree($Hold, [string]$NewName, [string]$Pattern, [int]$LimitMs = 10000, [scriptblock]$OnBusy) {
  $clock = [Diagnostics.Stopwatch]::StartNew()
  while ($true) {
    $c = Rename-McpHold $Hold $NewName $Pattern
    if ($c -ne 32 -or $clock.ElapsedMilliseconds -ge $LimitMs) { return $c }
    Write-Host "     busy (32) after $($clock.ElapsedMilliseconds) ms, trying again"
    if ($OnBusy) { [void]$OnBusy.Invoke() }
    Start-Sleep -Milliseconds 100
  }
}

# 'answered' only for a line that has serverInfo naming noted; a closed output
# (null line), a timeout or any other answer is described.
function Get-InitializeAnswer([Diagnostics.Process]$P) {
  $task = $P.StandardOutput.ReadLineAsync()
  if (-not $task.Wait(15000)) { return 'no answer' }
  $line = $task.Result
  if (-not $line) { return 'the server closed its output without answering' }
  try { $info = ($line | ConvertFrom-Json).result.serverInfo } catch { return 'the answer is not JSON' }
  if (-not $info) { return 'the answer has no serverInfo' }
  if ([string]$info.name -cne 'noted') { return "the answer names '$($info.name)'" }
  'answered'
}

function Test-ServerStarts([string]$Exe, [string]$Empty) {
  [void][IO.Directory]::CreateDirectory($Empty)
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $Exe
  $psi.Arguments = "--data-dir `"$Empty`" --alias-dir `"$Empty`""
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.EnvironmentVariables['APPDATA'] = $Empty
  $psi.EnvironmentVariables['LOCALAPPDATA'] = $Empty
  try { $p = Start-CheckedProcess $psi } catch { return "not started: $($_.Exception.Message)" }
  try {
    $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}')
    $p.StandardInput.Flush()
    Get-InitializeAnswer $p
  } finally {
    try { $p.StandardInput.Close() } catch { }
    if (-not $p.WaitForExit(5000)) { try { $p.Kill() } catch { } }
  }
}

try {
  $f = [NotedHeldFile]::HoldFolder($root)
  try {
    $bytes = [byte[]](1..200)
    $id = [NotedHeldFile]::CreateBytes($f, 'noted_mcp.new-' + ('a' * 32) + '.exe', $bytes)
    $h = [NotedHeldFile]::HoldToAct($f, 'noted_mcp.new-' + ('a' * 32) + '.exe', $true)
    Expect ($h.Identity -ceq $id) 'the hold has the identity of the file that was written'
    Expect ($h.ReadAll().Length -eq 200) 'the hold reads what was written'
    # Another handle can read but not write or rename while it is held.
    $w = Get-Code 'write' $h.Path
    Expect ($w -ne 0) "a write by path is refused ($w)"
    $m = Get-Code 'move' $h.Path
    Expect ($m -ne 0 -and (Test-Path -LiteralPath $h.Path)) "a rename by path is refused ($m)"
    # Rename through the hold; a rename onto an existing name is error 183.
    $other = 'noted_mcp.new-' + ('b' * 32) + '.exe'
    [void][NotedHeldFile]::CreateBytes($f, $other, $bytes)
    $re = '^noted_mcp\.(exe|(new|old|unexpected)-[0-9a-f]{32}\.exe)$'
    Expect ((Rename-McpHold $h $other $re) -eq 183) 'a rename onto an existing name fails with 183'
    Expect ((Rename-McpHold $h 'noted_mcp.exe' $re) -eq 0) 'a rename through the hold works'
    Expect (Test-Path -LiteralPath (Join-Path $root 'noted_mcp.exe')) 'the new name exists'
    Expect ((Rename-McpHold $h '..\x.exe' $re) -ne 0) 'a name with a separator is refused'
    Expect ((Remove-McpHold $h) -eq 0) 'a delete through the hold works'
    Expect (-not (Test-Path -LiteralPath (Join-Path $root 'noted_mcp.exe'))) 'the name is gone at once'
    # Another handle that shares no delete, as a scanner or a program reading its
    # own file opens one: the rename waits for it, and reports one that stays.
    $busy = 'noted_mcp.new-' + ('e' * 32) + '.exe'
    $aside = 'noted_mcp.old-' + ('e' * 32) + '.exe'
    [void][NotedHeldFile]::CreateBytes($f, $busy, $bytes)
    $bh = [NotedHeldFile]::HoldToAct($f, $busy, $true)
    try {
      $other = [IO.File]::Open($bh.Path, 'Open', 'Read', 'ReadWrite')
      try {
        $code = Rename-WhenFree $bh $aside $re 300
        Expect ($code -eq 32) "a holder that stays is reported (code $code)"
        $code = Rename-WhenFree $bh $aside $re 10000 { $other.Dispose() }
        Expect ($code -eq 0) "a rename waits for a holder that goes (code $code)"
      } finally { $other.Dispose() }
    } finally { $bh.Dispose() }
    if ($Server) {
      $name = 'noted_mcp.new-' + ('c' * 32) + '.exe'
      [IO.File]::Copy($Server, (Join-Path $root $name))
      $s = [NotedHeldFile]::HoldToAct($f, $name, $true)
      try {
        $r = Get-McpServerVersion $s.Path (Join-Path $root 'probe1') 15
        Expect ($r.Ok -and $r.Name -ceq 'noted') "a server answers while it is held ($($r.Error))"
        Expect ((Rename-McpHold $s 'noted_mcp.exe' $re) -eq 0) 'a rename through the hold of a server works'
        [NotedHeldFile]::ReleaseDelete($s)
        $r = Get-McpServerVersion $s.Path (Join-Path $root 'probe3') 15
        Expect ($r.Ok -and $r.Name -ceq 'noted') "a server answers while it is held for registration ($($r.Error))"
      } finally { $s.Dispose() }
      # V-1: the installed copy of a chat that is running (stdin open) goes aside
      # through its hold, and the server keeps running.
      $run = 'noted_mcp.new-' + ('d' * 32) + '.exe'
      [IO.File]::Copy($Server, (Join-Path $root $run))
      $empty = Join-Path $root 'probe4'
      [void][IO.Directory]::CreateDirectory($empty)
      $psi = New-Object Diagnostics.ProcessStartInfo
      $psi.FileName = (Join-Path $root $run)
      $psi.Arguments = "--data-dir `"$empty`" --alias-dir `"$empty`""
      $psi.UseShellExecute = $false
      $psi.CreateNoWindow = $true
      $psi.RedirectStandardInput = $true
      $psi.RedirectStandardOutput = $true
      $psi.RedirectStandardError = $true
      $psi.EnvironmentVariables['APPDATA'] = $empty
      $psi.EnvironmentVariables['LOCALAPPDATA'] = $empty
      $p = Start-CheckedProcess $psi
      try {
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}')
        $p.StandardInput.Flush()
        $line = Get-InitializeAnswer $p
        Expect ($line -eq 'answered') "a running server answered initialize ($line)"
        $rh = [NotedHeldFile]::HoldToAct($f, $run, $true)
        try {
          $aside = 'noted_mcp.old-' + ('d' * 32) + '.exe'
          # The running image does not refuse a rename; a handle on the new file
          # from outside (not told apart here) can, for a moment.
          $code = Rename-WhenFree $rh $aside $re
        } finally { $rh.Dispose() }
        Expect ($code -eq 0) "a running server's copy is renamed aside through its hold (code $code)"
        Expect (-not $p.HasExited) 'the server keeps running after its file was renamed'
      } finally {
        try { $p.StandardInput.Close() } catch { }
        if (-not $p.WaitForExit(5000)) { try { $p.Kill() } catch { } }
      }
      # R-1: while the sweep runs, a session can start the copy just installed.
      $inst = Join-Path $root 'inst'
      $ver = (Get-McpServerVersion $Server (Join-Path $root 'probe5') 15).Version
      $script:sweepStart = $null
      $script:InstallHook = { param($s)
        if ($s -eq 'sweep') { $script:sweepStart = Test-ServerStarts (Join-Path $inst 'Noted\mcp\noted_mcp.exe') (Join-Path $root 'probe6') }
      }
      try { $got = Install-McpServer $Server $inst -ExpectVersion $ver -ProbeRoot $root -ProbeTimeout 20 6>$null } finally { $script:InstallHook = $null }
      Expect ($got -and $script:sweepStart -eq 'answered') "the installed copy starts while the sweep runs ($script:sweepStart)"
    }
  } finally { $f.Dispose() }
} finally {
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { Write-Host "$failed check(s) failed"; exit 1 }
Write-Host 'held-file smoke: all checks passed'
exit 0
