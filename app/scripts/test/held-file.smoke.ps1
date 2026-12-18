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
    if ($Server) {
      $name = 'noted_mcp.new-' + ('c' * 32) + '.exe'
      [IO.File]::Copy($Server, (Join-Path $root $name))
      $s = [NotedHeldFile]::HoldToAct($f, $name, $true)
      try {
        $r = Get-McpServerVersion $s.Path (Join-Path $root 'probe1') 15
        Expect ($r.Ok -and $r.Name -ceq 'noted') "a server answers while it is held ($($r.Error))"
        Expect ((Rename-McpHold $s 'noted_mcp.exe' $re) -eq 0) 'a rename through the hold of a server works'
        $r = Get-McpServerVersion $s.Path (Join-Path $root 'probe2') 15
        # After the rename the hold has DELETE access, which a Dart server's own open refuses.
        [NotedHeldFile]::ReleaseDelete($s)
        $r = Get-McpServerVersion $s.Path (Join-Path $root 'probe3') 15
        Expect ($r.Ok -and $r.Name -ceq 'noted') "a server answers while it is held for registration ($($r.Error))"
      } finally { $s.Dispose() }
    }
  } finally { $f.Dispose() }
} finally {
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { Write-Host "$failed check(s) failed"; exit 1 }
Write-Host 'held-file smoke: all checks passed'
exit 0
